"""Repository rule that fetches one NuGet package and generates targets for its contents.

The rule lists the files of the extracted package, sorts them into NuGet's
asset groups, and writes a `BUILD.bazel` that resolves each group for the
configured target framework and runtime identifier through the macros in the
second half of this file.
"""

load(
    "@bazel_skylib//rules:common_settings.bzl",
    "BuildSettingInfo",
)
load(
    "@bazel_tools//tools/build_defs/repo:utils.bzl",
    "read_netrc",
    "read_user_netrc",
    "use_netrc",
)
load(
    "//dotnet/private:common.bzl",
    "COR_FRAMEWORKS",
    "FRAMEWORK_COMPATIBILITY",
    "NET_FRAMEWORKS",
    "STD_FRAMEWORKS",
    "get_nearest_compatible_target_framework",
)
load("//dotnet/private:portable_rids.bzl", "rids_by_preference", "to_portable_rid")
load("//dotnet/private:providers.bzl", "NuGetPortableAssetsInfo")
load(
    "//dotnet/private/rules/nuget:dotnet_tool.bzl",
    "DotnetToolInfo",
)
load(
    "//dotnet/private/rules/nuget:package_metadata.bzl",
    "parse_dotnet_tool_settings",
    "parse_framework_list_metadata",
    "parse_nuspec",
    "parse_package_overrides",
)
load("//dotnet/private/sdk:frameworks.bzl", "framework_platform", "normalize_platform_framework")
load(
    "//dotnet/private/sdk:rids.bzl",
    "RUNTIME_GRAPH",
)

# Bounds the directory walk in `_list_files`, which Starlark cannot write as a
# while loop. No package comes close.
_MAX_DIRECTORIES = 1000000

def _list_files(ctx, root = "."):
    """Lists every file under `root`, by its path relative to `root`.

    Args:
      ctx: The repository context.
      root: The directory to list, relative to the repository root.

    Returns:
      The sorted paths, separated by forward slashes on every platform.
    """
    files = []
    pending = [(ctx.path(root), "")]

    for _ in range(_MAX_DIRECTORIES):
        if not pending:
            break

        (directory, prefix) = pending.pop()

        for entry in directory.readdir():
            path = prefix + entry.basename
            if entry.is_dir:
                pending.append((entry, path + "/"))
            else:
                files.append(path)

    return sorted(files)

# Spellings some packages ship in place of the canonical moniker.
_NON_STANDARD_TFMS = {
    "netstandard20": "netstandard2.0",
    "netstandard21": "netstandard2.1",
}

def _normalize_tfm(folder):
    """Maps a package folder name onto the target framework it names.

    NuGet matches these folders case insensitively, and packages do ship
    `lib/Net45` or `lib/NetCore45`.

    Args:
      folder: The folder name as it appears in the package.

    Returns:
      The target framework, or None when it is not one rules_dotnet configures on.
    """
    tfm = normalize_platform_framework(folder.lower())
    tfm = _NON_STANDARD_TFMS.get(tfm, tfm)

    return tfm if tfm in FRAMEWORK_COMPATIBILITY else None

# `lib/<tfm>/<assembly>.dll` and `ref/<tfm>/<assembly>.dll`.
def _process_group_with_tfm(groups, group_name, file):
    parts = file.split("/")

    # A file sitting directly under the group folder names no framework.
    if len(parts) < 3:
        return

    folder = parts[1]
    tfm = _normalize_tfm(folder)

    if tfm == None:
        # A framework rules_dotnet cannot configure on: a platform specific TFM
        # other than `-windows`, such as `net8.0-android` or
        # `net8.0-windows10.0.19041.0`, a portable profile, a Xamarin target. A
        # package whose every folder lands here is incompatible.
        groups["unsupported_tfms"][folder] = True
        return

    # Registered before the file is looked at, so that a `_._` placeholder still
    # claims the framework: it says the package brings nothing for it, not that
    # it does not support it.
    group = groups[group_name].setdefault(tfm, [])

    if file.endswith("_._"):
        return

    # NuGet matches file extensions case insensitively.
    lower = file.lower()

    # lib/<tfm>/<locale>/<assembly>.resources.dll: exactly one folder, the
    # locale, between the framework folder and the satellite assembly.
    if group_name == "lib" and len(parts) == 4 and lower.endswith(".resources.dll"):
        groups["resource_assemblies"].setdefault(tfm, []).append(file)
        return

    # Like NuGet, only a DLL directly in the framework folder is an assembly. One
    # in a subfolder is something else.
    if lower.endswith(".dll") and len(parts) == 3:
        group.append(file)

# A package supports a framework when it brings anything for it, assemblies or
# not. MSBuild props and targets named after the package count, and one that
# resolves through those simply brings no assemblies.
def _record_build_compatibility(groups, msbuild_files, file):
    parts = file.split("/")

    if parts[-1].lower() not in msbuild_files:
        return

    if len(parts) == 2:
        groups["build_compat"]["any"] = True
    elif len(parts) == 3:
        tfm = _normalize_tfm(parts[1])
        if tfm != None:
            groups["build_compat"]["tfms"][tfm] = True

# `build/<tfm>/<ref|lib>/<assembly>.dll`.
def _process_build_file(groups, file):
    parts = file.split("/")

    if len(parts) < 3:
        return

    if parts[1].lower() == ".netframework":
        # `build/.NETFramework/v4.0/Profile/Client/`: a subset profile whose
        # assemblies duplicate the full framework's.
        if len(parts) > 4 and parts[3].lower() == "profile":
            return

        # `build/.NETFramework/<version>/<assembly>.dll`: no `ref`/`lib`
        # segment, and the assemblies are references.
        tfm = _normalize_tfm(parts[2].replace("v", "net").replace(".", ""))
        file_type = "ref"
    else:
        tfm = _normalize_tfm(parts[1])
        file_type = parts[2]

    if tfm == None or file_type not in ["lib", "ref"]:
        return

    # See https://github.com/bazel-contrib/rules_dotnet/issues/405
    if not file.endswith(".dll") or file.endswith(".resources.dll"):
        return

    groups["build"].setdefault(tfm, {"lib": [], "ref": []})[file_type].append(file)

# `buildTransitive/<tfm>/<assembly>.dll`.
#
# `buildTransitive` is the transitively flowing variant of `build`, and some
# packages ship their assemblies there instead of under `lib` (`MSTest.
# TestAdapter` has no `lib/` folder at all). They are merged into the lib
# group in _group_package_files and resolve like `lib/<tfm>` assemblies.
# Only a DLL sitting directly under the framework folder counts; platform
# specific subfolders such as `buildTransitive/net6.0/winui` are not
# portable, and props/targets are not assemblies.
def _process_build_transitive_file(groups, file):
    parts = file.split("/")

    if len(parts) != 3:
        return

    tfm = _normalize_tfm(parts[1])

    if tfm == None:
        return

    # See https://github.com/bazel-contrib/rules_dotnet/issues/405
    if not file.endswith(".dll") or file.endswith(".resources.dll"):
        return

    groups["buildTransitive"].setdefault(tfm, []).append(file)

# `typeproviders/<fsharp version>/<tfm>/<assembly>.dll`.
def _process_typeprovider_file(groups, file):
    if not file.endswith(".dll"):
        return

    parts = file.split("/")

    if len(parts) < 3:
        return

    tfm = _normalize_tfm(parts[2])

    if tfm == None:
        return

    groups["typeproviders"].setdefault(tfm, []).append(file)

# See https://learn.microsoft.com/en-us/nuget/guides/analyzers-conventions.
# `dotnet` is the only framework name the convention defines.
#
#   analyzers/dotnet/<assembly>.dll
#   analyzers/dotnet/<language>/<assembly>.dll
#   analyzers/dotnet/roslyn<version>/<language>/<assembly>.dll
def _process_analyzer_file(groups, file):
    if (not file.endswith(".dll")) or file.endswith("resources.dll"):
        return

    parts = file.split("/")

    if len(parts) == 3:
        groups["analyzers"]["dotnet"].append(file)
    elif len(parts) == 4:
        _add_language_analyzer(groups, parts[2], file)
    elif len(parts) == 5:
        groups["analyzers_by_roslyn"].setdefault(parts[3], {}).setdefault(parts[2], []).append(file)

def _add_language_analyzer(groups, language, file):
    group = groups["analyzers"].get("dotnet/%s" % language)

    # A folder naming something other than a language rules_dotnet compiles.
    if group != None:
        group.append(file)

def _roslyn_order(folder):
    """Orders a `roslyn<major>.<minor>` folder by version rather than by name.

    Args:
      folder: The folder name as it appears under `analyzers/dotnet`.

    Returns:
      A sort key. Folders that do not name a Roslyn version order after every
      one that does, so they are only reached when nothing else is on offer.
    """
    if not folder.startswith("roslyn"):
        return [1]

    order = [0]

    for part in folder[len("roslyn"):].split("."):
        if not part.isdigit():
            return [1]

        order.append(int(part))

    return order

# The Roslyn an analyzer was built against. The SDK takes the newest version the
# running compiler can load; rules_dotnet does not know that version, so it takes
# the lowest, which every compiler can load.
# See https://github.com/dotnet/sdk/issues/20355.
def _resolve_roslyn_analyzers(groups):
    for (language, by_version) in groups["analyzers_by_roslyn"].items():
        lowest = sorted(by_version.keys(), key = _roslyn_order)[0]

        for file in by_version[lowest]:
            _add_language_analyzer(groups, language, file)

def _process_portable_runtimes_file(group, parts, file):
    """Records a `runtimes` file for a RID-less restore, which keeps every RID folder as spelled.

    A `_._` under `lib` is kept: it still claims its framework for its RID.
    """
    if parts[2] == "native" and len(parts) > 3 and not file.endswith("_._"):
        group["native"].append(file)

    # As with `lib/<tfm>/`, only a file directly in the framework folder counts.
    if parts[2] == "lib" and len(parts) == 5:
        tfm = _normalize_tfm(parts[3])
        lower = file.lower()

        if tfm != None and (file.endswith("_._") or (lower.endswith(".dll") and not lower.endswith(".resources.dll"))):
            group["lib"][file] = tfm

def _folding_rank(source_rid, portable_rid):
    """Ranks the RID folders that fold onto one portable RID; the highest wins.

    The folder naming the portable RID itself is the one NuGet would pick for
    it. Among version-qualified folders, the longest fallback chain wins, then
    the name, so the winner does not depend on the order of the archive.
    """
    return (source_rid == portable_rid, len(RUNTIME_GRAPH[source_rid]), source_rid)

# `runtimes/<rid>/native/<file>` and `runtimes/<rid>/lib/<tfm>/<assembly>.dll`.
def _process_runtimes_file(groups, file):
    parts = file.split("/")

    if len(parts) < 3:
        return

    source_rid = parts[1]

    _process_portable_runtimes_file(groups["portable_runtimes"], parts, file)

    if source_rid not in RUNTIME_GRAPH:
        return

    # rules_dotnet configures only on portable RIDs, so assets under a
    # version-qualified RID such as `ubuntu.16.04-x64` fold onto the nearest
    # portable ancestor. Only one folder's assets can sit there.
    rid = to_portable_rid(source_rid)

    group = groups["runtimes"]
    entry = group.get(rid)

    if entry != None and entry["rid"] != source_rid:
        if _folding_rank(source_rid, rid) <= _folding_rank(entry["rid"], rid):
            return
        entry = None

    if entry == None:
        entry = {
            "rid": source_rid,
            "native": [],
            "lib": {},
        }
        group[rid] = entry

    if parts[2] == "native":
        entry["native"].append(file)

    if parts[2] == "lib":
        if len(parts) < 5:
            return

        tfm = _normalize_tfm(parts[3])

        if tfm == None:
            return

        # Registered before the file is looked at, so that a `_._` placeholder
        # still claims the RID/TFM combination: it says the package brings
        # nothing here, not that it says nothing about the RID.
        files = entry["lib"].setdefault(tfm, [])

        # As with `lib/<tfm>/`, only a DLL directly in the framework folder is an
        # assembly.
        lower = file.lower()
        if len(parts) == 5 and lower.endswith(".dll") and not lower.endswith(".resources.dll"):
            files.append(file)

# `tools/<tfm>/any/...`
def _process_tools_file(groups, file):
    parts = file.split("/")

    if len(parts) < 4 or parts[2] != "any":
        return

    # Keyed by the framework the folder names rather than by the folder itself,
    # so that a tool is looked up the same way every other group is.
    tfm = _normalize_tfm(parts[1])

    if tfm != None:
        groups["tools"].setdefault(tfm, []).append(file)

def _process_key_and_file(groups, key, file):
    if key == "lib" or key == "ref":
        _process_group_with_tfm(groups, key, file)
    elif key == "analyzers":
        _process_analyzer_file(groups, file)
    elif key == "contentFiles":
        groups["contentFiles"]["any"].append(file)
    elif key == "staticwebassets":
        groups["staticwebassets"].append(file)
    elif key == "typeproviders":
        _process_typeprovider_file(groups, file)
    elif key == "runtimes":
        _process_runtimes_file(groups, file)
    elif key == "build":
        _process_build_file(groups, file)
    elif key == "buildTransitive":
        _process_build_transitive_file(groups, file)
    elif key == "tools":
        _process_tools_file(groups, file)

def _new_groups():
    """The empty groups a package's files are sorted into, keyed by top level folder."""
    return {
        # Format: analyzers/dotnet[/<roslyn version>][/<language>]/<assembly>.dll
        "analyzers": {
            "dotnet": [],
            "dotnet/cs": [],
            "dotnet/fs": [],
            "dotnet/vb": [],
        },
        # See: https://devblogs.microsoft.com/nuget/nuget-contentfiles-demystified/
        # NB: Only the any group is supported at the moment
        "contentFiles": {
            "any": [],
        },
        # Files the package serves, at their paths below its base path:
        # `_content/<id>` unless its manifest says otherwise. See the
        # `build/Microsoft.AspNetCore.StaticWebAssets.props` a Razor class
        # library ships.
        "staticwebassets": [],
        # Format: lib/<TFM>/<assembly>.dll
        "lib": {},
        # Resource assemblies: https://learn.microsoft.com/en-us/nuget/create-packages/creating-localized-packages
        # Format: lib/<TFM>/<locale>/<assembly>.resources.dll
        "resource_assemblies": {},
        # Format: ref/<TFM>/<assembly>.dll
        "ref": {},
        # See https://github.com/fsharp/fslang-design/blob/main/tooling/FST-1003-loading-type-provider-design-time-components.md
        # Format: typeproviders/<fsharp version>/<TFM>/<assembly>.dll
        "typeproviders": {},
        # See https://docs.microsoft.com/en-us/nuget/create-packages/supporting-multiple-target-frameworks#architecture-specific-folders
        # Format: runtimes/<RID>/native/<file> OR runtimes/<RID>/lib/<TFM>/<assembly>.dll
        # Keyed by portable RID.
        "runtimes": {},
        # The same files for a RID-less restore: every RID folder, unfolded.
        # `lib` maps a file to its framework.
        "portable_runtimes": {
            "native": [],
            "lib": {},
        },
        # See: https://learn.microsoft.com/en-us/nuget/concepts/msbuild-props-and-targets#framework-specific-build-folder
        # Format: build/<TFM>/ref/<assembly>.dll OR build/<TFM>/lib/<assembly>.dll
        # NB: Only the assemblies are picked up; the MSBuild props and targets
        #     that packages ship here are not run.
        "build": {},
        # Assemblies some packages ship under buildTransitive/<TFM>/ instead
        # of lib/<TFM>/ (`MSTest.TestAdapter` has no lib/ folder at all).
        # They are merged into the lib group below.
        # Format: buildTransitive/<TFM>/<assembly>.dll
        "buildTransitive": {},
        # See: https://github.com/dotnet/sdk/blob/master/documentation/general/tool-nuget-package-format.md
        # Format: tools/<TFM>/any/...
        # NB: Dotnet requires portable assemblies in the tools folder, so RID is always 'any'
        "tools": {},
        # Bookkeeping rather than assets: analyzers still keyed by the Roslyn
        # they were built against, the `lib`/`ref` folder names that do not name
        # a framework rules_dotnet can target, and the frameworks the package
        # supports through MSBuild assets rather than assemblies.
        "analyzers_by_roslyn": {},
        "unsupported_tfms": {},
        "build_compat": {
            "any": False,
            "tfms": {},
        },
        # The files `package_info.bzl` is read from, by kind, or None.
        "metadata": {
            "framework_list": None,
            "nuspec": None,
            "package_overrides": None,
            "static_web_assets_manifest": None,
        },
    }

def _group_package_files(id, all_files):
    """Sorts a package's files into the groups the BUILD file is generated from.

    Args:
      id: The package id, which names its MSBuild props and targets.
      all_files: Every file in the extracted package.

    Returns:
      A struct of the groups, ready to be turned into targets.
    """
    groups = _new_groups()
    msbuild_files = ["%s.props" % id.lower(), "%s.targets" % id.lower()]

    # From .NET 11, a package lists its static web assets in a manifest of their
    # own, which says where they are served from.
    metadata_kinds = {
        "build/%s.packageassets.json" % id.lower(): "static_web_assets_manifest",
        # A runtime pack's RuntimeList.xml lists its assemblies as a targeting
        # pack's FrameworkList.xml does.
        "data/frameworklist.xml": "framework_list",
        "data/runtimelist.xml": "framework_list",
        "data/packageoverrides.txt": "package_overrides",
    }

    for file in all_files:
        (key, in_folder, _) = file.partition("/")

        if in_folder:
            _process_key_and_file(groups, key, file)

            if key == "build" or key == "buildTransitive":
                _record_build_compatibility(groups, msbuild_files, file)

        lower = file.lower()
        kind = metadata_kinds.get(lower)
        if kind != None:
            groups["metadata"][kind] = file
        elif not in_folder and lower.endswith(".nuspec"):
            groups["metadata"]["nuspec"] = file

    _resolve_roslyn_analyzers(groups)

    # The runtime group comes from `lib` alone. `ref` never contributes to it,
    # and never constrains which `lib` entry is picked.
    libs = dict(groups["lib"])

    for (tfm, files) in groups["typeproviders"].items():
        libs[tfm] = libs.get(tfm, []) + files

    # Assemblies under `buildTransitive/<tfm>/` stand in for `lib/<tfm>` ones,
    # so they join the lib group and resolve through it — the runtime ships
    # them next to the binary and the compile group falls back to them when
    # the package ships no `ref/` folder.
    for (tfm, files) in groups["buildTransitive"].items():
        libs[tfm] = libs.get(tfm, []) + files

    # RID bound assemblies stand in for the whole lib group when one applies,
    # so they are kept apart and resolved first. A RID that ships only one kind
    # of asset must not shadow a less specific RID shipping the other.
    rid_libs = {rid: entry["lib"] for (rid, entry) in groups["runtimes"].items() if entry["lib"]}
    native = {rid: entry["native"] for (rid, entry) in groups["runtimes"].items() if entry["native"]}

    return struct(
        # The F# compiler probes the package layout for a type provider's
        # design time assembly, so every one is staged whatever framework it
        # was published for.
        typeproviders = [
            file
            for files in groups["typeproviders"].values()
            for file in files
        ],
        analyzers = groups["analyzers"],
        build_compat_tfms = groups["build_compat"]["tfms"].keys(),
        build_libs = _build_assemblies(groups["build"], "lib"),
        build_refs = _build_assemblies(groups["build"], "ref"),
        compatible_with_anything = (
            groups["build_compat"]["any"] or len(groups["contentFiles"]["any"]) > 0
        ),
        content_files = groups["contentFiles"]["any"],
        metadata = groups["metadata"],
        static_web_assets = groups["staticwebassets"],
        libs = libs,
        native = native,
        portable_runtimes = groups["portable_runtimes"],
        refs = groups["ref"],
        resource_assemblies = groups["resource_assemblies"],
        rid_libs = rid_libs,
        tools = groups["tools"],
        unsupported_tfms = groups["unsupported_tfms"].keys(),
    )

# Assemblies under `build` resolve through their own select and are unioned
# into the compile or runtime group: the SDK adds them alongside a package's own
# assemblies, not in place of them.
def _build_assemblies(build, kind):
    return {tfm: entry[kind] for (tfm, entry) in build.items() if entry[kind]}

_PACKAGE_INFO_TEMPLATE = """\
"GENERATED"

DEPENDENCY_GROUPS = {dependency_groups}

FRAMEWORK_LIST = {framework_list}

FRAMEWORK_LIST_METADATA = {framework_list_metadata}

FRAMEWORK_REFERENCE_GROUPS = {framework_reference_groups}

TARGETING_PACK_OVERRIDES = {targeting_pack_overrides}

TOOLS = {tools}

STATIC_WEB_ASSETS_BASE_PATH = {static_web_assets_base_path}
"""

def _static_web_assets_base_path(manifest):
    """The base path a package's static web asset manifest serves it from.

    MSBuild gives every asset of a project the same base path, so any asset
    speaks for all of them.

    Args:
      manifest: The content of the manifest.

    Returns:
      The base path, `/` for the root, or empty if the manifest lists nothing.
    """
    for asset in json.decode(manifest).get("Assets", {}).values():
        return asset.get("BasePath", "")

    return ""

def _dotnet_tools(ctx, tool_files, prefix):
    """Reads the commands a dotnet tool package declares.

    Args:
      ctx: The repository context.
      tool_files: The package's `tools` group.
      prefix: The directory the package is extracted into.

    Returns:
      Tool name to target framework to its `entrypoint` and `runner`.
    """
    tools = {}

    for (tfm, files) in tool_files.items():
        for file in files:
            if not file.endswith("DotnetToolSettings.xml"):
                continue

            for command in parse_dotnet_tool_settings(ctx.read(prefix + file), file):
                tools.setdefault(command["name"], {})[tfm] = {
                    "entrypoint": command["entrypoint"],
                    "runner": command["runner"],
                }

    return tools

def _write_package_info(ctx, groups, prefix):
    """Writes the package metadata that the hub repository loads.

    Reading it here keeps the work lazy: a package nothing depends on is never
    fetched, let alone parsed.
    """
    files = groups.metadata

    dependency_groups = {}
    framework_reference_groups = {}
    tools = {}

    if files["nuspec"]:
        nuspec = parse_nuspec(ctx.read(prefix + files["nuspec"]))
        dependency_groups = nuspec.dependency_groups
        framework_reference_groups = nuspec.framework_reference_groups

        # Packages that are not dotnet tools sometimes ship helper executables
        # under `tools/`, which are not meant to be run through `dotnet tool`.
        if nuspec.is_dotnet_tool:
            tools = _dotnet_tools(ctx, groups.tools, prefix)

    framework_list = {}
    framework_list_metadata = {"analyzer_profiles": {}, "file_versions": {}, "profiles": {}}
    if files["framework_list"]:
        metadata = parse_framework_list_metadata(ctx.read(prefix + files["framework_list"]))
        framework_list = metadata.assemblies
        framework_list_metadata = {
            "analyzer_profiles": metadata.analyzer_profiles,
            "file_versions": metadata.file_versions,
            "profiles": metadata.profiles,
        }

    targeting_pack_overrides = {}
    if files["package_overrides"]:
        targeting_pack_overrides = parse_package_overrides(ctx.read(prefix + files["package_overrides"]))

    # A package built by an SDK older than .NET 11 has no manifest and serves
    # its static web assets from MSBuild's default.
    static_web_assets_base_path = ""
    if files["static_web_assets_manifest"]:
        static_web_assets_base_path = _static_web_assets_base_path(ctx.read(prefix + files["static_web_assets_manifest"]))

    ctx.file(prefix + "package_info.bzl", _PACKAGE_INFO_TEMPLATE.format(
        dependency_groups = json.encode(dependency_groups),
        framework_list = json.encode(framework_list),
        framework_list_metadata = json.encode(framework_list_metadata),
        framework_reference_groups = json.encode(framework_reference_groups),
        targeting_pack_overrides = json.encode(targeting_pack_overrides),
        tools = json.encode(tools),
        static_web_assets_base_path = json.encode(static_web_assets_base_path),
    ))

def _file_dict(group):
    """Renders a group as the Starlark dict literal the BUILD file passes on.

    `_._` placeholders are dropped. They say the package brings nothing under a
    key, which the key being present at all already records.
    """
    entries = [
        ' "%s": [%s],\n' % (
            key,
            ",".join(["\n   \"%s\"" % file for file in files if not file.endswith("_._")]),
        )
        for (key, files) in group.items()
    ]

    return "{\n%s}" % "".join(entries)

def _filegroup(name, files):
    return "filegroup(name = \"%s\", srcs = [%s])" % (
        name,
        ",".join(["\n  \"%s\"" % file for file in files]),
    )

def _create_rid_tfm_select(name, tfms, rid_tfms):
    if not tfms and not rid_tfms:
        return None

    rids = [
        ' "%s": %s,\n' % (rid, _file_dict(files_by_tfm))
        for (rid, files_by_tfm) in rid_tfms.items()
    ]

    return "rid_tfm_filegroup(\"%s\", %s, {\n%s})" % (name, _file_dict(tfms), "".join(rids))

def _create_ref_select(name, ref_tfms, lib_tfms, msbuild_only_tfms, default_to_empty):
    # A package with no `lib` or `ref` folders at all -- one that ships only
    # MSBuild assets -- has nothing to be incompatible with, so it stays a group
    # that resolves to nothing.
    if not ref_tfms and not lib_tfms:
        return None

    return "ref_tfm_filegroup(\"%s\", %s, %s, %s, [%s])" % (
        name,
        default_to_empty,
        _file_dict(ref_tfms),
        _file_dict(lib_tfms),
        ", ".join(["\"%s\"" % tfm for tfm in sorted(msbuild_only_tfms)]),
    )

def _create_group(name, package, build_tfms, unsupported):
    """Emits the compile or runtime group, unioning in any `build` assemblies."""
    parts = []
    srcs = []

    if package:
        parts.append(package)
        srcs.append(":%s_package" % name)
    elif unsupported:
        # The package ships assemblies, just not for a framework rules_dotnet
        # can target. That is an incompatible package, not one that brings
        # nothing.
        parts.append("unsupported_frameworks(\"%s_package\", [%s])" % (
            name,
            ",".join(["\n  \"%s\"" % tfm for tfm in sorted(unsupported)]),
        ))
        srcs.append(":%s_package" % name)

    if build_tfms:
        parts.append("tfm_filegroup(\"%s_build\", True, %s)" % (name, _file_dict(build_tfms)))
        srcs.append(":%s_build" % name)

    parts.append(_filegroup(name, srcs))

    return "\n".join(parts)

def _create_portable_assets(groups):
    """Emits the `portable_assets` target.

    Its RID-agnostic assemblies are the `lib` and `build` groups that `libs`
    falls back to when no RID-bound assembly applies.
    """
    libs = []

    if groups.libs or groups.rid_libs:
        libs.append(":libs_package_lib")

    if groups.build_libs:
        libs.append(":libs_build")

    return "portable_assets(\"portable_assets\", %s, %s, %s)" % (
        json.encode(libs),
        json.encode(groups.portable_runtimes["native"]),
        json.encode(groups.portable_runtimes["lib"]),
    )

_BUILD_HEADER = """\
load("{}", "portable_assets", "ref_tfm_filegroup", "rid_filegroup", "rid_tfm_filegroup", "tfm_filegroup", "tool_filegroup", "unsupported_frameworks")

package(default_visibility = ["//visibility:public"])

exports_files(glob(["**"]))

""".format(Label("//dotnet/private/rules/nuget:nuget_archive.bzl"))

def _render_build_file(groups, all_files, nupkg_name):
    """Renders the BUILD file that exposes each group of a package's files.

    Args:
      groups: The package's files, from `_group_package_files`.
      all_files: Every file in the package.
      nupkg_name: The name of the `.nupkg` in the package.

    Returns:
      The content of the BUILD file.
    """
    targets = [
        _create_group(
            "libs",
            _create_rid_tfm_select("libs_package", groups.libs, groups.rid_libs),
            groups.build_libs,
            [],
        ),
        _create_group(
            "refs",
            _create_ref_select(
                "refs_package",
                groups.refs,
                groups.libs,
                groups.build_compat_tfms,
                groups.compatible_with_anything,
            ),
            groups.build_refs,
            groups.unsupported_tfms,
        ),
        # A package can ship satellite assemblies for some of its frameworks and
        # not others, so this group falls back to empty rather than to an error.
        "tfm_filegroup(\"resource_assemblies\", True, %s)" % _file_dict(groups.resource_assemblies) if groups.resource_assemblies else _filegroup("resource_assemblies", []),
        _filegroup("analyzers", groups.analyzers["dotnet"]),
        _filegroup("analyzers_csharp", groups.analyzers["dotnet/cs"]),
        _filegroup("analyzers_fsharp", groups.analyzers["dotnet/fs"]),
        _filegroup("analyzers_vb", groups.analyzers["dotnet/vb"]),
        _filegroup("data", []),
        "rid_filegroup(\"native\", %s)" % _file_dict(groups.native) if groups.native else _filegroup("native", []),
        _create_portable_assets(groups),
        _filegroup("content_files", groups.content_files),
        _filegroup("typeproviders", groups.typeproviders),
        _filegroup("static_web_assets", groups.static_web_assets),
        _filegroup("files", all_files),
        "tool_filegroup(\"tools\", %s)" % _file_dict(groups.tools) if groups.tools else _filegroup("tools", []),
        "exports_files([\"%s\"])" % nupkg_name,
    ]

    return _BUILD_HEADER + "\n".join(targets)

def _write_repository(ctx, id, nupkg_name, all_files, prefix = ""):
    """Turns an extracted package into the metadata and targets it is consumed through.

    Args:
      ctx: The repository context.
      id: The package id.
      nupkg_name: The name of the `.nupkg` in the repository.
      all_files: Every file in the package, relative to the package it is
        written into.
      prefix: The directory the targets are written into, empty for the
        repository root. Several packages can then share one repository.
    """
    groups = _group_package_files(id, all_files)

    _write_package_info(ctx, groups, prefix)
    ctx.file(prefix + "BUILD.bazel", _render_build_file(groups, all_files, nupkg_name))

def _auth(netrc, urls):
    return use_netrc(netrc, urls, {
        "type": "basic",
        "login": "<login>",
        "password": "<password>",
    })

def _get_package_urls(ctx, sources, auth, package_id, package_version):
    """Returns the URLs a package version can be downloaded from, in feed order.

    Args:
      ctx: The repository context.
      sources: The feeds to download from.
      auth: The credentials for the feeds' own URLs.
      package_id: The package id.
      package_version: The normalized package version.

    Returns:
      The candidate URLs.
    """
    urls = []

    for source in {source: None for source in sources}:
        if not source.endswith("index.json"):
            # A V2 feed: {source}/package/{id}/{version}
            urls.append("{}/package/{}/{}".format(source, package_id, package_version))
            continue

        # A V3 feed serves packages from the base address its service index
        # names: {base}/{lower id}/{lower version}/{lower id}.{lower version}.nupkg
        ctx.download(source, auth = auth, output = "index.json")
        index = json.decode(ctx.read("index.json"))
        ctx.delete("index.json")

        for resource in index.get("resources", []):
            if resource.get("@type") == "PackageBaseAddress/3.0.0":
                base = resource["@id"]
                urls.append("{base}{id}/{version}/{id}.{version}.nupkg".format(
                    base = base if base.endswith("/") else base + "/",
                    id = package_id.lower(),
                    version = package_version.lower(),
                ))

    if not urls:
        fail("None of the sources of {} {} serves packages: {}".format(package_id, package_version, sources))

    return urls

def fetch_package_into(ctx, id, version, urls, integrity, prefix):
    """Downloads a .nupkg and extracts it under `prefix` in the repository.

    Args:
      ctx: The repository context. When it has a `netrc` attribute it is used
        for authentication, otherwise the user's netrc.
      id: The package id.
      version: The normalized package version.
      urls: The download URLs of the `.nupkg`, tried in order.
      integrity: The expected sha512 as an SRI string, or "" to skip the check.
      prefix: The directory to extract into, relative to the repository root,
        with a trailing slash; "" for the root itself.

    Returns:
      A struct with `nupkg` (the name of the `.nupkg` inside `prefix`) and
      `files` (every extracted path, relative to `prefix`, sorted).
    """
    netrc = read_netrc(ctx, ctx.attr.netrc) if getattr(ctx.attr, "netrc", None) else read_user_netrc(ctx)

    # The nupkg name must be the lowercased id and version: the hub's
    # nuget_package targets address it as `<library_name.lower()>.<version.lower()>.nupkg`
    # (package.bzl), and the unpinned hub calls this with the lock file's
    # original-casing id.
    nupkg_name = "%s.%s.nupkg" % (id.lower(), version.lower())

    ctx.download(urls, output = prefix + nupkg_name, integrity = integrity, auth = _auth(netrc, urls))
    ctx.extract(archive = prefix + nupkg_name, output = prefix, type = "zip")

    all_files = _list_files(ctx, prefix if prefix else ".")

    # `find <prefix>` prints paths relative to the repository root, so they
    # still carry the prefix; consumers expect them relative to the prefix
    # (see the docstring above).
    all_files = [_sanitize_path(f) for f in all_files]
    if prefix:
        relative = []
        for f in all_files:
            if not f.startswith(prefix):
                fail("extracted file %s is not under the expected prefix %s" % (f, prefix))
            relative.append(f[len(prefix):])
        all_files = relative

    return struct(nupkg = nupkg_name, files = all_files)

def _nuget_archive_impl(ctx):
    if ctx.attr.urls:
        # The urls are recorded in the lock file; no feed index download is
        # needed to derive them. `sources` still feeds auth resolution.
        urls = ctx.attr.urls
    else:
        netrc = read_netrc(ctx, ctx.attr.netrc) if ctx.attr.netrc else read_user_netrc(ctx)

        # A V3 feed's packages can be served from another host than its service
        # index, so each is matched against the netrc on its own.
        urls = _get_package_urls(ctx, ctx.attr.sources, _auth(netrc, ctx.attr.sources), ctx.attr.id, ctx.attr.version)

    package = fetch_package_into(ctx, ctx.attr.id, ctx.attr.version, urls, ctx.attr.sha512, "")

    _write_repository(ctx, ctx.attr.id, package.nupkg, package.files)

    # Without a checksum the package is whatever the feed serves today.
    return ctx.repo_metadata(reproducible = bool(ctx.attr.sha512))

nuget_archive = repository_rule(
    _nuget_archive_impl,
    doc = """Downloads one NuGet package and exposes its contents as targets.

Prefer the `paket` module extension or `nuget_repo`, which declare an archive
per package and wire up the dependencies between packages.

Every file of the package is exported by its path in the package, and
`:files` groups all of them. The other targets resolve the package's assets
for the target framework and runtime identifier being built.""",
    attrs = {
        "sources": attr.string_list(
            doc = """The feeds to download the package from, tried in order.

A URL ending in `index.json` is a NuGet V3 service index; any other URL is a
NuGet V2 feed.""",
        ),
        "netrc": attr.label(
            doc = "A netrc file with the credentials for the feeds. Defaults to the user's netrc file.",
        ),
        "id": attr.string(
            doc = "The package id.",
        ),
        "version": attr.string(
            doc = "The package version, normalized the way NuGet names its files: `6.0.0` rather than `6.0`.",
        ),
        "sha512": attr.string(
            doc = """The subresource integrity of the `.nupkg`, e.g. `sha512-<base64>`.

Empty to download the package without verifying it.""",
        ),
        "urls": attr.string_list(
            doc = "The download URLs of the .nupkg, e.g. recorded in a lock file. When set, no feed index is downloaded to derive URLs; `sources` then only feeds authentication.",
        ),
    },
)

# What follows runs when the generated BUILD file is loaded: the macros it
# calls to resolve each group for the configured framework and RID.

def _tfm_alias(name, targets_by_tfm, default_target):
    """Resolves a TFM keyed mapping through the `tfm_*` config settings.

    Args:
      name: The name of the alias to create.
      targets_by_tfm: The target each target framework resolves to.
      default_target: The target a configuration matching no TFM falls back to.

    Returns:
      The alias.
    """

    # `net9.0-windows` matches the branches of both `net9.0` and
    # `net8.0-windows`, which select cannot rank, so every .NET Core framework
    # gets a branch, resolved as NuGet would.
    if any([framework_platform(tfm) for tfm in targets_by_tfm]):
        resolved = {}
        for tfm in COR_FRAMEWORKS:
            nearest = get_nearest_compatible_target_framework(tfm, targets_by_tfm.keys())
            if nearest != None:
                resolved[tfm] = targets_by_tfm[nearest]
        targets_by_tfm = {tfm: target for (tfm, target) in targets_by_tfm.items() if tfm not in COR_FRAMEWORKS} | resolved

    std = []
    net = []
    cor = []

    for (tfm, target) in targets_by_tfm.items():
        if tfm in COR_FRAMEWORKS:
            cor.append((tfm, target))
        elif tfm in STD_FRAMEWORKS:
            std.append((tfm, target))
        elif tfm in NET_FRAMEWORKS:
            net.append((tfm, target))
        else:
            fail("unknown framework %s" % tfm)

    # A netstandard candidate and a net/netcoreapp one can both be compatible
    # without either encapsulating the other. Splitting them into a filegroup
    # per family and choosing between those with an alias resolves the conflict.
    if std and (net or cor):
        native.alias(
            name = "%s_std" % name,
            actual = select(
                {str(Label("//dotnet:tfm_" + tfm)): target for (tfm, target) in std} |
                {"//conditions:default": default_target},
            ),
            visibility = ["//visibility:public"],
        )

        if net:
            native.alias(
                name = "%s_net" % name,
                actual = select(
                    {str(Label("//dotnet:tfm_" + tfm)): target for (tfm, target) in net} |
                    {"//conditions:default": ":%s_std" % name},
                ),
                visibility = ["//visibility:public"],
            )

        if cor:
            native.alias(
                name = "%s_cor" % name,
                actual = select(
                    {str(Label("//dotnet:tfm_" + tfm)): target for (tfm, target) in cor} |
                    {"//conditions:default": ":%s_std" % name},
                ),
                visibility = ["//visibility:public"],
            )

        return native.alias(
            name = name,
            actual = select({
                # targeting net(core)
                str(Label("//dotnet:tfm_netcoreapp1.0")): (":%s_cor" % name) if cor else (":%s_std" % name),
                # targeting netframework
                str(Label("//dotnet:tfm_net11")): (":%s_net" % name) if net else (":%s_std" % name),
                # targeting netstandard
                "//conditions:default": (":%s_std" % name),
            }),
            visibility = ["//visibility:public"],
        )

    return native.alias(
        name = name,
        actual = select(
            {str(Label("//dotnet:tfm_" + tfm)): target for (tfm, target) in targets_by_tfm.items()} |
            {"//conditions:default": default_target},
        ),
        visibility = ["//visibility:public"],
    )

def _empty_filegroup(name):
    native.filegroup(name = name, srcs = [], visibility = ["//visibility:public"])

    return ":%s" % name

# This function is public because it's used by the nuget_archive repository rule.
# buildifier: disable=function-docstring
def tfm_filegroup(name, default_to_empty, tfms):
    default_name = "%s_default" % name
    default_target = (
        _empty_filegroup(default_name) if default_to_empty else unsupported_frameworks(default_name, tfms.keys())
    )

    return _tfm_filegroup(name, tfms, default_target)

def _tfm_filegroup(name, tfms, default_target):
    for (tfm, files) in tfms.items():
        native.filegroup(
            name = "%s_%s_files" % (name, tfm),
            srcs = files,
            visibility = ["//visibility:public"],
        )

    return _tfm_alias(name, {tfm: ":%s_%s_files" % (name, tfm) for tfm in tfms}, default_target)

def _rid_chain(name, targets_by_rid, fallback):
    """Resolves RID bound targets through a chain of single condition selects.

    Several of a package's RIDs can be compatible with the one being built --
    `linux-musl` and `linux-x64` both are when building `linux-musl-x64` -- and
    neither `rid_*` config setting is a specialisation of the other, so Bazel
    cannot pick between them. One condition per select states the order.

    Args:
      name: Prefix for the aliases to create.
      targets_by_rid: The target each runtime identifier resolves to.
      fallback: The target to resolve to when no RID matches.

    Returns:
      The label of the head of the chain.
    """
    ordered = rids_by_preference(targets_by_rid.keys())
    target = fallback

    for index in range(len(ordered) - 1, -1, -1):
        alias_name = "%s_%d" % (name, index)
        native.alias(
            name = alias_name,
            actual = select({
                str(Label("//dotnet:rid_" + ordered[index])): targets_by_rid[ordered[index]],
                "//conditions:default": target,
            }),
            visibility = ["//visibility:public"],
        )
        target = ":%s" % alias_name

    return target

# This function is public because it's used by the nuget_archive repository rule.
# buildifier: disable=function-docstring
def rid_tfm_filegroup(name, tfms, rid_tfms):
    # The runtime group never decides compatibility: a package that supports the
    # framework being built but ships no assembly for it brings nothing, which
    # is not an error. `refs` carries that check.
    lib_name = "%s_lib" % name

    if tfms:
        tfm_filegroup(lib_name, True, tfms)
    else:
        _empty_filegroup(lib_name)

    lib_target = ":%s" % lib_name

    if not rid_tfms:
        return native.alias(name = name, actual = lib_target, visibility = ["//visibility:public"])

    # NuGet picks the nearest TFM among the ones shipped under `runtimes` and
    # only then picks between the RIDs offering it.
    rids_by_tfm = {}

    for (rid, files_by_tfm) in rid_tfms.items():
        for (tfm, files) in files_by_tfm.items():
            native.filegroup(
                name = "%s_%s_%s_files" % (name, rid, tfm),
                srcs = files,
                visibility = ["//visibility:public"],
            )
            rids_by_tfm.setdefault(tfm, {})[rid] = ":%s_%s_%s_files" % (name, rid, tfm)

    targets_by_tfm = {}

    for (tfm, targets_by_rid) in rids_by_tfm.items():
        # Falling through to the next TFM that has RID bound assemblies keeps
        # the search going across both dimensions: a package shipping
        # `runtimes/win/lib/net8.0` and `runtimes/linux/lib/netstandard2.0`
        # still resolves to the Linux assembly on Linux.
        next_tfm = get_nearest_compatible_target_framework(
            tfm,
            [candidate for candidate in rids_by_tfm.keys() if candidate != tfm],
        )

        native.alias(
            name = "%s_rid_%s" % (name, tfm),
            actual = _rid_chain(
                "%s_rid_%s_chain" % (name, tfm),
                targets_by_rid,
                ":%s_rid_%s" % (name, next_tfm) if next_tfm else lib_target,
            ),
            visibility = ["//visibility:public"],
        )
        targets_by_tfm[tfm] = ":%s_rid_%s" % (name, tfm)

    return _tfm_alias(name, targets_by_tfm, lib_target)

def _no_assembly_fallback(name, default_to_empty, provided_tfms, msbuild_only_tfms):
    """What the compile group resolves to when no `ref` or `lib` folder fits.

    NuGet picks compile assets from `ref` and `lib` independently of `build`, so
    a framework the package covers only with MSBuild assets never competes with
    an assembly folder: Microsoft.Bcl.AsyncInterfaces ships
    `buildTransitive/netcoreapp2.0` next to `lib/netstandard2.1`, and net8.0
    lands on the latter. Such a framework only decides whether a build nothing
    else fits is an empty package or an incompatible one.

    Args:
      name: The name of the target to create.
      default_to_empty: Whether the package is compatible with any framework.
      provided_tfms: The frameworks the package ships assemblies for.
      msbuild_only_tfms: The frameworks the package supports through MSBuild
        assets.

    Returns:
      The label of the fallback.
    """
    if default_to_empty:
        return _empty_filegroup(name)

    unsupported = unsupported_frameworks(
        "%s_unsupported" % name,
        {tfm: True for tfm in provided_tfms + msbuild_only_tfms}.keys(),
    )

    if not msbuild_only_tfms:
        return unsupported

    empty = _empty_filegroup("%s_msbuild_only" % name)
    _tfm_alias(name, {tfm: empty for tfm in msbuild_only_tfms}, unsupported)

    return ":%s" % name

# This function is public because it's used by the nuget_archive repository rule.
# buildifier: disable=function-docstring
def ref_tfm_filegroup(name, default_to_empty, ref_tfms, lib_tfms, msbuild_only_tfms = []):
    # `ref` is consulted as a group before `lib`, but is not the last word:
    # a package shipping only `ref/net8.0` still compiles against its
    # `lib/netstandard2.0` assembly on net6.0.
    lib_name = "%s_lib" % name

    if lib_tfms:
        _tfm_filegroup(lib_name, lib_tfms, _no_assembly_fallback(
            "%s_default" % lib_name,
            default_to_empty,
            ref_tfms.keys() + lib_tfms.keys(),
            msbuild_only_tfms,
        ))
    elif default_to_empty:
        _empty_filegroup(lib_name)
    else:
        # Reference assemblies with no implementation next to them: whatever
        # MSBuild assets the package ships for other frameworks are not run
        # here, so they do not make the package usable there.
        unsupported_frameworks(lib_name, ref_tfms.keys())

    if not ref_tfms:
        return native.alias(
            name = name,
            actual = ":%s" % lib_name,
            visibility = ["//visibility:public"],
        )

    for (tfm, files) in ref_tfms.items():
        native.filegroup(
            name = "%s_ref_%s_files" % (name, tfm),
            srcs = files,
            visibility = ["//visibility:public"],
        )

    return _tfm_alias(
        name,
        {tfm: ":%s_ref_%s_files" % (name, tfm) for tfm in ref_tfms},
        ":%s" % lib_name,
    )

def _unsupported_frameworks_impl(ctx):
    fail(ctx.attr.message)

_unsupported_frameworks_rule = rule(
    implementation = _unsupported_frameworks_impl,
    attrs = {"message": attr.string()},
)

# This function is public because it's used by the nuget_archive repository rule.
# buildifier: disable=function-docstring
def unsupported_frameworks(name, frameworks):
    # Tagged manual: the target exists only to be reached through a `select()`,
    # and a wildcard build must not fail on a package it is not resolving.
    _unsupported_frameworks_rule(
        name = name,
        tags = ["manual"],
        message = "{} does not support the target framework being built. It provides: [{}].".format(
            native.repository_name(),
            ", ".join(sorted(frameworks)),
        ),
        visibility = ["//visibility:public"],
    )

    return ":%s" % name

# This function is public because it's used by the nuget_archive repository rule.
# buildifier: disable=function-docstring
def rid_filegroup(name, files_per_rid):
    fallback = _empty_filegroup("%s_none" % name)
    targets_by_rid = {}

    for (rid, files) in files_per_rid.items():
        native.filegroup(
            name = "%s_%s_files" % (name, rid),
            srcs = files,
            visibility = ["//visibility:public"],
        )
        targets_by_rid[rid] = ":%s_%s_files" % (name, rid)

    return native.alias(
        name = name,
        actual = _rid_chain("%s_chain" % name, targets_by_rid, fallback),
        visibility = ["//visibility:public"],
    )

def _rid(target):
    # A file target's name is its path in the package, `runtimes/<rid>/...`,
    # which is also its deps.json key and its path in a publish.
    return target.label.name.split("/")[1]

def _runtime_targets(targets, asset_type):
    return [
        struct(path = target.label.name, file = file, rid = _rid(target), asset_type = asset_type)
        for target in targets
        for file in target.files.to_list()
    ]

def _portable_assets_impl(ctx):
    target_framework = ctx.attr._target_framework[BuildSettingInfo].value
    runtime_targets = _runtime_targets(ctx.attr.native, "native")

    libs_by_rid = {}
    for (target, tfm) in ctx.attr.rid_libs.items():
        libs_by_rid.setdefault(_rid(target), {}).setdefault(tfm, []).append(target)

    # Each RID takes the nearest framework among its own folders, whatever the
    # other RIDs or `lib` offer.
    for by_tfm in libs_by_rid.values():
        nearest = get_nearest_compatible_target_framework(target_framework, by_tfm.keys())

        if nearest != None:
            runtime_targets += _runtime_targets(
                [target for target in by_tfm[nearest] if not target.label.name.endswith("_._")],
                "runtime",
            )

    return [NuGetPortableAssetsInfo(
        libs = ctx.files.libs,
        runtime_targets = sorted(runtime_targets, key = lambda asset: asset.path),
    )]

_portable_assets_rule = rule(
    implementation = _portable_assets_impl,
    doc = "A package's assets for an app that runs on any runtime, at the configured framework.",
    attrs = {
        "libs": attr.label_list(
            doc = "The RID-agnostic runtime assemblies, already resolved for the framework.",
            allow_files = True,
        ),
        "native": attr.label_list(
            doc = "Every file under `runtimes/<rid>/native/`.",
            allow_files = True,
        ),
        "rid_libs": attr.label_keyed_string_dict(
            doc = "Every assembly or `_._` under `runtimes/<rid>/lib/<tfm>/`, to its framework.",
            allow_files = True,
        ),
        "_target_framework": attr.label(default = Label("//dotnet:target_framework")),
    },
)

# This function is public because it's used by the nuget_archive repository rule.
# buildifier: disable=function-docstring
def portable_assets(name, libs, native, rid_libs):
    _portable_assets_rule(
        name = name,
        libs = libs,
        native = native,
        rid_libs = rid_libs,
        visibility = ["//visibility:public"],
    )

def _tool_filegroup_impl(ctx):
    return [
        DotnetToolInfo(
            files_by_tfm = ctx.attr.tfms,
        ),
    ]

_tool_filegroup_rule = rule(
    implementation = _tool_filegroup_impl,
    attrs = {
        "tfms": attr.string_keyed_label_dict(
            doc = "A mapping of target frameworks to tool filegroups.",
            mandatory = True,
        ),
    },
)

# This function is public because it's used by the nuget_archive repository rule.
# buildifier: disable=function-docstring
def tool_filegroup(name, tools_by_tfm):
    for tfm, files in tools_by_tfm.items():
        native.filegroup(
            name = "%s_%s" % (name, tfm),
            srcs = files,
            visibility = ["//visibility:public"],
        )

    return _tool_filegroup_rule(
        name = name,
        tfms = {tfm: ":%s_%s" % (name, tfm) for tfm in tools_by_tfm.keys()},
    )

# Exposed so a package's targets can be produced from a fixture rather than a
# download. See `//dotnet/private/tests/nuget_resolution`.
write_repository_for_testing = _write_repository
