"""Tests for reading the metadata files that ship inside a `.nupkg`."""

load("@bazel_skylib//lib:sets.bzl", "sets")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//dotnet/private:common.bzl",
    "FRAMEWORK_COMPATIBILITY",
    "TRANSITIVE_FRAMEWORK_COMPATIBILITY",
    "get_nearest_compatible_target_framework",
    "nuget_framework_to_tfm",
)
load("//dotnet/private:xml.bzl", "xml")
load("//dotnet/private/rules/nuget:package.bzl", "deps_by_tfm", "framework_references_by_tfm")
load(
    "//dotnet/private/rules/nuget:package_metadata.bzl",
    "parse_dotnet_tool_settings",
    "parse_framework_list",
    "parse_framework_list_metadata",
    "parse_nuspec",
    "parse_package_overrides",
    "referenced_libs",
)

_NUSPEC = """\
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd">
  <metadata minClientVersion="2.12">
    <id>NUnitLite</id>
    <version>3.14.0</version>
    <description>Supported platforms:
- .NET Framework 3.5+ &amp; later</description>
    <!-- A comment mentioning <dependency id="NotReal" /> -->
    <!-- <![CDATA[ and a CDATA section holding <dependency id="AlsoNotReal" /> ]]> -->
    <dependencies>
      <group targetFramework=".NETFramework3.5">
        <dependency id="NUnit" version="[3.14.0]" />
      </group>
      <group targetFramework=".NETStandard2.0">
        <dependency id="NUnit" version="[3.14.0]" />
        <dependency id="NETStandard.Library" version="2.0.0" />
      </group>
      <group targetFramework=".NETCoreApp3.1">
        <dependency id="NUnit" version="[3.14.0]" />
      </group>
      <group targetFramework="net7.0">
        <dependency id="NUnit" version="[3.14.0]" />
      </group>
      <group targetFramework="MonoAndroid10" />
    </dependencies>
  </metadata>
</package>
"""

_TOOL_NUSPEC = """\
<?xml version="1.0" encoding="utf-8"?>
<package>
  <metadata>
    <id>CSharpier</id>
    <packageTypes>
      <packageType name="DotnetTool" />
    </packageTypes>
  </metadata>
</package>
"""

_FRAMEWORK_REFERENCES_NUSPEC = """\
<package>
  <metadata>
    <id>WpfControls</id>
    <frameworkReferences>
      <group targetFramework="net6.0-windows7.0">
        <frameworkReference name="Microsoft.WindowsDesktop.App.WPF" />
      </group>
      <group targetFramework=".NETCoreApp3.1">
        <frameworkReference name="Microsoft.WindowsDesktop.App.WPF" />
        <frameworkReference name="Microsoft.AspNetCore.App" />
      </group>
      <group targetFramework="net8.0-android34.0">
        <frameworkReference name="Microsoft.Android" />
      </group>
    </frameworkReferences>
  </metadata>
</package>
"""

_REFERENCES_NUSPEC = """\
<package>
  <metadata>
    <id>xunit.extensibility.core</id>
    <references>
      <group>
        <reference file="xunit.core.dll" />
      </group>
      <group targetFramework=".NETStandard2.0">
        <reference file="Xunit.Core.dll" />
        <reference file="xunit.assert.dll" />
      </group>
      <group targetFramework="net8.0" />
    </references>
  </metadata>
</package>
"""

_LEGACY_REFERENCES_NUSPEC = """\
<package>
  <metadata>
    <id>Legacy</id>
    <references>
      <reference file="Legacy.dll" />
    </references>
  </metadata>
</package>
"""

_WINDOWSDESKTOP_FRAMEWORK_LIST = """\
<FileList TargetFrameworkIdentifier=".NETCoreApp" FrameworkName="Microsoft.WindowsDesktop.App">
  <File Type="Analyzer" Path="analyzers/dotnet/cs/System.Windows.Forms.Analyzers.CSharp.dll" Language="cs" AssemblyName="System.Windows.Forms.Analyzers.CSharp" AssemblyVersion="10.0.15.0" FileVersion="10.0.1526.53008" Profile="WindowsForms" />
  <File Type="Managed" Path="ref/net10.0/System.Drawing.dll" AssemblyName="System.Drawing" AssemblyVersion="10.0.0.0" FileVersion="10.0.1526.53008" Profile="WindowsForms" />
  <File Type="Managed" Path="ref/net10.0/System.Drawing.Common.dll" AssemblyName="System.Drawing.Common" AssemblyVersion="10.0.0.0" FileVersion="10.0.1526.53008" Profile="WindowsForms;WPF" />
  <File Type="Managed" Path="ref/net10.0/WindowsFormsIntegration.dll" AssemblyName="WindowsFormsIntegration" AssemblyVersion="10.0.0.0" FileVersion="10.0.1526.53008" />
</FileList>
"""

_LEGACY_NUSPEC = """\
<package>
  <metadata>
    <id>Legacy</id>
    <dependencies>
      <dependency id="NUnit" version="3.0.0" />
    </dependencies>
  </metadata>
</package>
"""

_FRAMEWORK_LIST = """\
<FileList TargetFrameworkIdentifier=".NETCoreApp" FrameworkName="Microsoft.NETCore.App">
  <File Type="Analyzer" Path="analyzers/dotnet/cs/Gen.dll" AssemblyName="Gen" AssemblyVersion="6.0.6.21309" />
  <File Type="Managed" Path="ref/net6.0/Microsoft.CSharp.dll" AssemblyName="Microsoft.CSharp" AssemblyVersion="6.0.0.0" />
  <File Type="Managed" Path="ref/net6.0/System.Xml.dll" AssemblyName="System.Xml" AssemblyVersion="4.0.0.0" />
</FileList>
"""

_PACKAGE_OVERRIDES = """\
Microsoft.CSharp|4.4.0
Microsoft.Win32.Primitives|4.3.0

"""

_TOOL_SETTINGS = """\
<?xml version="1.0" encoding="utf-8"?>
<DotNetCliTool Version="1">
  <Commands>
    <Command Name="csharpier" EntryPoint="CSharpier.dll" Runner="dotnet" />
  </Commands>
</DotNetCliTool>
"""

# The dependencies NUnitLite 3.14.0 resolves to for every framework, as
# generated by the paket2bazel tool this replaced.
_NUNITLITE_DEPS = {
    "net10.0": ["NUnit"],
    "net11": [],
    "net20": [],
    "net30": [],
    "net35": ["NUnit"],
    "net40": ["NUnit"],
    "net403": ["NUnit"],
    "net45": ["NUnit"],
    "net451": ["NUnit"],
    "net452": ["NUnit"],
    "net46": ["NUnit"],
    "net461": ["NUnit"],
    "net462": ["NUnit"],
    "net47": ["NUnit"],
    "net471": ["NUnit"],
    "net472": ["NUnit"],
    "net48": ["NUnit"],
    "net481": ["NUnit"],
    "net5.0": ["NUnit"],
    "net6.0": ["NUnit"],
    "net7.0": ["NUnit"],
    "net8.0": ["NUnit"],
    "net9.0": ["NUnit"],
    "netcoreapp1.0": [],
    "netcoreapp1.1": [],
    "netcoreapp2.0": ["NUnit", "NETStandard.Library"],
    "netcoreapp2.1": ["NUnit", "NETStandard.Library"],
    "netcoreapp2.2": ["NUnit", "NETStandard.Library"],
    "netcoreapp3.0": ["NUnit", "NETStandard.Library"],
    "netcoreapp3.1": ["NUnit"],
    "netstandard": [],
    "netstandard1.0": [],
    "netstandard1.1": [],
    "netstandard1.2": [],
    "netstandard1.3": [],
    "netstandard1.4": [],
    "netstandard1.5": [],
    "netstandard1.6": [],
    "netstandard2.0": ["NUnit", "NETStandard.Library"],
    "netstandard2.1": ["NUnit", "NETStandard.Library"],
} | {
    # Declared ahead of their release, they take the newest group too.
    "net{}.0".format(major): ["NUnit"]
    for major in range(11, 21)
}

_TFMS = {
    ".NETStandard2.0": "netstandard2.0",
    ".NETStandard1.6": "netstandard1.6",
    ".NETFramework4.7.2": "net472",
    ".NETFramework4.5": "net45",
    ".NETFramework4.0.3": "net403",
    ".NETFramework,Version=v4.6.1": "net461",
    ".NETCoreApp3.1": "netcoreapp3.1",
    ".NETCoreApp5.0": "net5.0",
    ".NETCoreApp10.0": "net10.0",
    "net472": "net472",
    "net9.0": "net9.0",
    "netstandard": "netstandard",
    "MonoAndroid10": None,
    "Xamarin.iOS10": None,
    ".NETPortable0.0-Profile259": None,
    ".NETFramework0.0": None,
    "uap10.0": None,
    "": None,
}

def _xml_test_impl(ctx):
    env = unittest.begin(ctx)
    package = xml.parse(_NUSPEC)
    metadata = xml.child(package, "metadata")

    asserts.equals(env, "package", xml.local_name(package))
    asserts.equals(env, "2.12", xml.attr(metadata, "minClientVersion"))
    asserts.equals(env, "", xml.attr(metadata, "nope"))
    asserts.equals(
        env,
        5,
        len(xml.children(xml.child(metadata, "dependencies"), "group")),
        "elements inside a comment or a CDATA section are not elements",
    )

    return unittest.end(env)

_xml_test = unittest.make(_xml_test_impl)

def _parse_nuspec_test_impl(ctx):
    env = unittest.begin(ctx)
    nuspec = parse_nuspec(_NUSPEC)

    asserts.false(env, nuspec.is_dotnet_tool)
    asserts.equals(
        env,
        {
            "net35": ["NUnit"],
            "net7.0": ["NUnit"],
            "netcoreapp3.1": ["NUnit"],
            "netstandard2.0": ["NUnit", "NETStandard.Library"],
        },
        nuspec.dependency_groups,
        "groups for unsupported frameworks are dropped",
    )

    asserts.equals(env, {}, nuspec.framework_reference_groups, "a package without framework references has none")
    asserts.equals(
        env,
        {
            "net6.0-windows": ["Microsoft.WindowsDesktop.App.WPF"],
            "netcoreapp3.1": ["Microsoft.WindowsDesktop.App.WPF", "Microsoft.AspNetCore.App"],
        },
        parse_nuspec(_FRAMEWORK_REFERENCES_NUSPEC).framework_reference_groups,
        "groups for unsupported frameworks are dropped",
    )

    asserts.true(env, parse_nuspec(_TOOL_NUSPEC).is_dotnet_tool)
    asserts.equals(
        env,
        {"": ["NUnit"]},
        parse_nuspec(_LEGACY_NUSPEC).dependency_groups,
        "dependencies outside a group apply to every framework",
    )

    return unittest.end(env)

_parse_nuspec_test = unittest.make(_parse_nuspec_test_impl)

def _referenced_libs_test_impl(ctx):
    env = unittest.begin(ctx)
    references = parse_nuspec(_REFERENCES_NUSPEC).reference_groups

    asserts.equals(
        env,
        {
            "": ["xunit.core.dll"],
            "net8.0": [],
            "netstandard2.0": ["xunit.core.dll", "xunit.assert.dll"],
        },
        references,
        "an empty group is kept, as it lets a project reference nothing",
    )
    asserts.equals(env, {"": ["legacy.dll"]}, parse_nuspec(_LEGACY_REFERENCES_NUSPEC).reference_groups)
    asserts.equals(env, {}, parse_nuspec(_NUSPEC).reference_groups)

    asserts.equals(
        env,
        {
            "net452": ["lib/net452/xunit.core.dll"],
            "net6.0": ["lib/net6.0/xunit.core.dll", "lib/net6.0/xunit.assert.dll"],
            "net8.0": [],
        },
        referenced_libs(
            {
                "net452": ["lib/net452/xunit.core.dll", "lib/net452/xunit.runner.dll"],
                "net6.0": ["lib/net6.0/xunit.core.dll", "lib/net6.0/xunit.assert.dll", "lib/net6.0/xunit.runner.dll"],
                "net8.0": ["lib/net8.0/xunit.core.dll"],
            },
            references,
        ),
        "the nearest group decides, then the one for every framework",
    )
    asserts.equals(
        env,
        {"net8.0": ["lib/net8.0/a.dll"]},
        referenced_libs({"net8.0": ["lib/net8.0/a.dll"]}, {}),
        "a manifest without references does not limit them",
    )
    asserts.equals(
        env,
        {"netstandard2.0": ["lib/netstandard2.0/a.dll", "typeproviders/fsharp41/netstandard2.0/tp.dll"]},
        referenced_libs(
            {"netstandard2.0": [
                "lib/netstandard2.0/a.dll",
                "lib/netstandard2.0/b.dll",
                "typeproviders/fsharp41/netstandard2.0/tp.dll",
            ]},
            {"": ["a.dll"]},
        ),
        "type providers are not in lib, so the manifest does not limit them",
    )

    # A folder's framework does not decide which group its consumers get.
    actual = referenced_libs(
        {"netstandard2.0": ["lib/netstandard2.0/a.dll", "lib/netstandard2.0/b.dll"]},
        {"net462": [], "net8.0": ["b.dll"], "netstandard2.0": ["a.dll"]},
    )
    for (tfm, expected) in {
        "net461": ["lib/netstandard2.0/a.dll"],
        "net48": [],
        "net6.0": ["lib/netstandard2.0/a.dll"],
        "net8.0": ["lib/netstandard2.0/b.dll"],
        "net9.0-windows": ["lib/netstandard2.0/b.dll"],
        "netstandard2.1": ["lib/netstandard2.0/a.dll"],
    }.items():
        asserts.equals(env, expected, actual[tfm], tfm)
    asserts.false(env, "net45" in actual, "net45 cannot use netstandard2.0")

    return unittest.end(env)

_referenced_libs_test = unittest.make(_referenced_libs_test_impl)

def _selected(env, deps, tfm):
    """What a select over `deps` gives a configuration for `tfm`, as Bazel picks it.

    A `tfm_*` condition holds where every framework it is compatible with is,
    and of the conditions that hold, the one whose frameworks include all the
    others' wins. Any other outcome is an ambiguous select, which fails.
    """
    compatible = TRANSITIVE_FRAMEWORK_COMPATIBILITY[tfm]
    holding = [
        condition.split(":tfm_")[1]
        for condition in deps
        if ":tfm_" in condition and sets.is_subset(TRANSITIVE_FRAMEWORK_COMPATIBILITY[condition.split(":tfm_")[1]], compatible)
    ]
    if not holding:
        return deps["//conditions:default"]

    winners = [
        framework
        for framework in holding
        if all([sets.is_subset(TRANSITIVE_FRAMEWORK_COMPATIBILITY[other], TRANSITIVE_FRAMEWORK_COMPATIBILITY[framework]) for other in holding])
    ]
    asserts.equals(env, 1, len(winners), "one branch wins for {} among {}".format(tfm, holding))

    return deps[str(Label("//dotnet:tfm_{}".format(winners[0])))]

def _deps_by_tfm_test_impl(ctx):
    env = unittest.begin(ctx)
    packages = {"netstandard.library": "netstandard.library", "nunit": "nunit"}

    actual = deps_by_tfm(parse_nuspec(_NUSPEC).dependency_groups, packages)

    # Every framework gets what its nearest group says, though most have no
    # branch of their own.
    for (tfm, ids) in _NUNITLITE_DEPS.items():
        asserts.equals(env, ["//{}".format(id.lower()) for id in ids], _selected(env, actual, tfm), tfm)

    asserts.equals(
        env,
        sorted([
            # The first of a family, and those bridging to .NET Standard.
            "net11",
            "net451",
            "net46",
            "net461",
            "netcoreapp2.0",
            "netcoreapp3.0",
            "netstandard",
            # Where the nearest group changes.
            "net35",
            "net45",
            "netcoreapp3.1",
            "netstandard2.0",
        ]),
        sorted([condition.split(":tfm_")[1] for condition in actual if ":tfm_" in condition]),
        "the frameworks that resolve unlike their only predecessor",
    )

    # Groups that change along the line, and frameworks that resolve to
    # nothing in between, keep their branches.
    shifting = deps_by_tfm(
        {
            "net462": [],
            "net6.0": ["A"],
            "net8.0": ["A", "B"],
            "netstandard2.0": ["C"],
        },
        {"a": "a", "b": "b", "c": "c"},
    )
    for tfm in FRAMEWORK_COMPATIBILITY:
        nearest = get_nearest_compatible_target_framework(tfm, ["net462", "net6.0", "net8.0", "netstandard2.0"])
        expected = {None: [], "net462": [], "net6.0": ["//a"], "net8.0": ["//a", "//b"], "netstandard2.0": ["//c"]}[nearest]
        asserts.equals(env, expected, _selected(env, shifting, tfm), tfm)

    asserts.equals(
        env,
        {},
        {
            condition: labels
            for (condition, labels) in deps_by_tfm(
                parse_nuspec(_NUSPEC).dependency_groups,
                {},
            ).items()
            if labels
        },
        "dependencies that the group did not resolve are dropped",
    )

    return unittest.end(env)

_deps_by_tfm_test = unittest.make(_deps_by_tfm_test_impl)

def _framework_references_by_tfm_test_impl(ctx):
    env = unittest.begin(ctx)

    actual = framework_references_by_tfm(parse_nuspec(_FRAMEWORK_REFERENCES_NUSPEC).framework_reference_groups)

    # Every framework gets its nearest group, without ambiguous select branches.
    for (tfm, expected) in {
        "net8.0-windows": ["Microsoft.WindowsDesktop.App.WPF"],
        "net6.0-windows": ["Microsoft.WindowsDesktop.App.WPF"],
        "net5.0-windows": ["Microsoft.WindowsDesktop.App.WPF", "Microsoft.AspNetCore.App"],
        "net8.0": ["Microsoft.WindowsDesktop.App.WPF", "Microsoft.AspNetCore.App"],
        "netcoreapp3.1": ["Microsoft.WindowsDesktop.App.WPF", "Microsoft.AspNetCore.App"],
        "netcoreapp3.0": [],
        "net48": [],
    }.items():
        asserts.equals(env, expected, _selected(env, actual, tfm), tfm)

    asserts.equals(env, {"//conditions:default": []}, framework_references_by_tfm({}))

    # Without a Windows specific group, Windows specific frameworks need no branches.
    plain = framework_references_by_tfm({"net6.0": ["Microsoft.AspNetCore.App"]})
    asserts.equals(env, [], [condition for condition in plain if "-windows" in condition])
    asserts.equals(env, ["Microsoft.AspNetCore.App"], _selected(env, plain, "net9.0-windows"))

    return unittest.end(env)

_framework_references_by_tfm_test = unittest.make(_framework_references_by_tfm_test_impl)

def _framework_test_impl(ctx):
    env = unittest.begin(ctx)

    for (framework, expected) in _TFMS.items():
        asserts.equals(env, expected, nuget_framework_to_tfm(framework), framework)

    asserts.equals(
        env,
        "net45",
        get_nearest_compatible_target_framework("net48", ["netstandard2.0", "net45"]),
        "a framework of the same family wins over a compatible one",
    )
    asserts.equals(
        env,
        "netstandard2.0",
        get_nearest_compatible_target_framework("net10.0", ["netstandard2.0", "net48"]),
        ".NET Framework is not compatible with .NET",
    )
    asserts.equals(
        env,
        None,
        get_nearest_compatible_target_framework("net20", ["netstandard2.0"]),
    )

    return unittest.end(env)

_framework_test = unittest.make(_framework_test_impl)

def _package_files_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        {"microsoft.csharp": "6.0.0.0", "system.xml": "4.0.0.0"},
        parse_framework_list(_FRAMEWORK_LIST),
        "only managed assemblies are part of the framework list",
    )
    metadata = parse_framework_list_metadata(_WINDOWSDESKTOP_FRAMEWORK_LIST)
    asserts.equals(
        env,
        {"system.drawing": "WindowsForms", "system.drawing.common": "WindowsForms;WPF"},
        metadata.profiles,
        "an assembly in no profile is only part of the whole framework",
    )
    asserts.equals(env, "10.0.1526.53008", metadata.file_versions["system.drawing"])
    asserts.equals(
        env,
        {"analyzers/dotnet/cs/System.Windows.Forms.Analyzers.CSharp.dll": "WindowsForms"},
        metadata.analyzer_profiles,
    )

    asserts.equals(
        env,
        {"microsoft.csharp": "4.4.0", "microsoft.win32.primitives": "4.3.0"},
        parse_package_overrides(_PACKAGE_OVERRIDES),
    )
    asserts.equals(
        env,
        [{"entrypoint": "CSharpier.dll", "name": "csharpier", "runner": "dotnet"}],
        parse_dotnet_tool_settings(_TOOL_SETTINGS, "DotnetToolSettings.xml"),
    )

    return unittest.end(env)

_package_files_test = unittest.make(_package_files_test_impl)

def package_metadata_test_suite(name):
    unittest.suite(
        name,
        _deps_by_tfm_test,
        _framework_references_by_tfm_test,
        _framework_test,
        _package_files_test,
        _parse_nuspec_test,
        _referenced_libs_test,
        _xml_test,
    )
