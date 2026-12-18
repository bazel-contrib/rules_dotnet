"""Compiles each assembly to ReadyToRun in the target that defines it.

A ReadyToRun publish puts the framework and project SDK of its binary in the
configuration, and every target below the binary compiles its own assemblies
against that runtime pack and its own dependencies. A netstandard2.0 library
in a net10.0 publish is compiled against net10.0, once for every publish of
that framework that ships it.
"""

load("@bazel_skylib//lib:dicts.bzl", "dicts")
load("//dotnet/private:common.bzl", "FRAMEWORK_COMPATIBILITY", "get_highest_compatible_runtime_identifier", "runtime_frameworks", "shared_framework_of_runtime_pack")
load("//dotnet/private:providers.bzl", "DotnetAssemblyRuntimeInfo", "DotnetRuntimePackInfo", "DotnetToolPackInfo")
load("//dotnet/private/sdk:frameworks.bzl", "base_framework")
load("//dotnet/private/sdk:packs.bzl", "NETCORE_FRAMEWORK", "RUNTIME_PACK_LOOKUP_TABLE")
load("//dotnet/private/sdk/runtime_packs:runtime_pack.bzl", "runtime_pack_of_frameworks")
load(
    "//dotnet/private/transitions:common.bzl",
    "FRAMEWORK_COMPATABILITY_TRANSITION_OUTPUTS",
    "NO_READY_TO_RUN",
    "READY_TO_RUN_FRAMEWORK",
    "READY_TO_RUN_SHARED_FRAMEWORKS",
)

DotnetReadyToRunToolsInfo = provider(
    doc = "What the targets below a ReadyToRun publish compile their images with.",
    fields = {
        "crossgen2": "DotnetToolPackInfo: crossgen2, for the execution platform.",
        "framework": "struct: The framework, as `ready_to_run_framework` returns it.",
        "shared_frameworks": "list[string]: The shared frameworks beyond Microsoft.NETCore.App that `framework` carries.",
        "narrowed_frameworks": "dict[string, struct]: `framework` narrowed to each combination of `shared_frameworks`, by `_frameworks_id`.",
    },
)

def native_target(runtime_identifier):
    """Splits a runtime identifier into --targetos/--targetarch.

    Both crossgen2 and ilc take the target this way, which is what lets either
    of them cross-compile.

    Args:
        runtime_identifier: The runtime identifier to compile for.

    Returns:
        The (os, arch) pair.
    """
    parts = runtime_identifier.split("-")

    if len(parts) < 2 or parts[0] not in ("linux", "osx", "win"):
        fail("Cannot compile native code for {}".format(runtime_identifier))

    return ("windows" if parts[0] == "win" else parts[0], parts[-1])

def ready_to_run_framework(runtime_pack_info, frameworks = None):
    """The framework a ReadyToRun image resolves against: a runtime pack.

    Args:
        runtime_pack_info: The DotnetRuntimePackInfo of the runtime pack.
        frameworks: The shared frameworks beyond Microsoft.NETCore.App to
            resolve against, or None for every one the pack carries. An image
            only needs those its assembly runs on, and fewer keep crossgen2's
            inputs small. The key stays the whole pack's, so that a publish of
            the pack still finds the image.

    Returns:
        A struct of `runtime_identifier`, `libs`, the assemblies in the order
        crossgen2 takes them, `files`, the same as a depset, `references`, the
        same as `_framework_references` passes them to crossgen2, and `key`,
        which tells frameworks apart without comparing their assemblies.
    """
    key = " ".join([runtime_pack_info.runtime_identifier] + ["{}/{}".format(pack.name, pack.version) for pack in runtime_pack_info.assembly_runtime_infos])

    if frameworks != None:
        runtime_pack_info = runtime_pack_of_frameworks(runtime_pack_info, frameworks)

    libs = [lib for pack in runtime_pack_info.assembly_runtime_infos for lib in pack.libs]

    return struct(
        runtime_identifier = runtime_pack_info.runtime_identifier,
        libs = libs,
        files = depset(libs),
        references = _framework_references(runtime_pack_info),
        key = key,
    )

def _framework_references(runtime_pack_info):
    """How each pack of a runtime pack is passed to crossgen2.

    crossgen2 takes every reference as a pattern, and expands it by listing the
    reference's directory. In a sandbox each entry there is a symlink to
    resolve, so passing each of a pack's assemblies costs the square of the
    pack's size. A pack whose assemblies are every DLL in their directory is
    passed as `<directory>/*.dll` instead, which makes no difference to what
    crossgen2 resolves against.

    A pack missing assemblies that another pack shadows keeps passing each,
    since outside a sandbox the pattern would match the shadowed copies, as
    does a pack whose assemblies span directories or whose names the pattern
    would not match on a case-sensitive file system.

    Args:
        runtime_pack_info: The DotnetRuntimePackInfo of the runtime pack.

    Returns:
        A list with a struct per pack, in the order crossgen2 takes them, of
        `files`, the assemblies to pass, and `directory`, whether to pass the
        directory of the one file in `files` instead.
    """
    references = []

    # `_without_shadowed_assemblies` keeps the packs in order and only drops
    # assemblies, so a pack with as many as it ships is complete.
    for (pack, shipped) in zip(runtime_pack_info.assembly_runtime_infos, runtime_pack_info.all_assembly_runtime_infos):
        libs = list(pack.libs)
        directories = {lib.dirname: None for lib in libs}

        if libs and len(libs) == len(shipped.libs) and len(directories) == 1 and all([lib.basename.endswith(".dll") for lib in libs]):
            references.append(struct(files = libs[:1], directory = True))
        else:
            references.append(struct(files = libs, directory = False))

    return references

def _frameworks_id(frameworks):
    return ",".join(sorted(frameworks))

def _narrowed_framework(tools, frameworks):
    """The tools' framework narrowed to the shared frameworks an assembly runs on."""
    return tools.narrowed_frameworks[_frameworks_id([framework for framework in frameworks if framework in tools.shared_frameworks])]

def _mapped_path(file):
    """The path of `file` as `--experimental_output_paths=strip` passes it to an action."""
    if file.is_source:
        return file.path

    (output_dir, _configuration, rest) = file.path.split("/", 2)

    return "{}/cfg/{}".format(output_dir, rest)

def ready_to_run_references(libs, deps):
    """What an assembly is compiled against besides the framework.

    The assemblies of its target and of everything that target depends on, so
    that changing the application recompiles none of its dependencies. crossgen2
    leaves methods needing any other reference to the JIT.

    Sorted by their path-mapped paths, so that neither the order of the graph
    nor the configurations of the references change the command line.

    Args:
        libs: The target's own assemblies.
        deps: The depset of the DotnetAssemblyRuntimeInfo it depends on.

    Returns:
        A struct of `files`, a tuple, and the same as a depset in `depset`.
    """
    return _references(libs, deps.to_list())

def _references(libs, dep_infos):
    by_path = {file.path: file for file in libs}

    for dep in dep_infos:
        for file in dep.libs:
            by_path[file.path] = file

    files = tuple(sorted(by_path.values(), key = _mapped_path))

    return struct(files = files, depset = depset(files))

def _directory_assemblies(file):
    return file.dirname + "/*.dll"

def crossgen2_args(actions, framework, references):
    """The arguments every crossgen2 invocation starts with.

    The framework comes first, so that it takes precedence over a package
    shipping an assembly of the same name. The references can exceed any
    command line limit, so they go in a parameter file, one per action: Bazel
    only applies path mapping to a parameter file it writes itself.

    Args:
        actions: The `ctx.actions` to create the arguments with.
        framework: The framework, from `ready_to_run_framework`.
        references: The Files to resolve against besides the framework.

    Returns:
        The Args, which the caller adds the output and the inputs to.
    """
    (target_os, target_arch) = native_target(framework.runtime_identifier)

    args = actions.args()
    args.add("--targetos:" + target_os)
    args.add("--targetarch:" + target_arch)
    args.add("-O")
    for reference in framework.references:
        if reference.directory:
            args.add_all(reference.files, map_each = _directory_assemblies, format_each = "-r:%s")
        else:
            args.add_all(reference.files, format_each = "-r:%s")
    args.add_all(references, format_each = "-r:%s")
    args.set_param_file_format("multiline")
    args.use_param_file("@%s", use_always = True)

    return args

def compile_ready_to_run(actions, crossgen2, framework, references, assembly, image):
    """Compiles one assembly to a ReadyToRun image.

    Args:
        actions: The `ctx.actions` to declare the action with.
        crossgen2: The DotnetToolPackInfo of crossgen2.
        framework: The framework, from `ready_to_run_framework`.
        references: What else the assembly resolves against, from
            `ready_to_run_references`.
        assembly: The File to compile.
        image: The File to write the image to.
    """
    args = crossgen2_args(actions, framework, references.files)
    args.add(image, format = "--out:%s")
    args.add(assembly)

    actions.run(
        executable = crossgen2.tool,
        arguments = [args],
        inputs = depset([assembly], transitive = [references.depset, framework.files, crossgen2.files]),
        outputs = [image],
        mnemonic = "Crossgen2",
        progress_message = "Compiling %{output} to ReadyToRun",
        execution_requirements = {"supports-path-mapping": "1"},
    )

def compile_ready_to_run_images(actions, tools, label, libs, deps, framework_references = []):
    """Compiles a target's own assemblies to ReadyToRun, when a publish asked for them.

    Each is compiled against Microsoft.NETCore.App and the shared frameworks it
    runs on: those the target and its dependencies reference.

    Args:
        actions: The `ctx.actions` to declare the actions with.
        tools: What to compile with, from `get_ready_to_run_tools`, or None
            when no publish asked.
        label: The label of the target, whose package the images go in.
        libs: The target's own assemblies.
        deps: The depset of the DotnetAssemblyRuntimeInfo the target depends on.
        framework_references: The target's own `framework_references`, as its
            DotnetAssemblyRuntimeInfo carries them.

    Returns:
        A list with a struct per assembly, carrying the `assembly` compiled, its
        `image`, the `framework` key it was compiled against, and the tuple of
        `references` it was compiled against besides that.
    """
    if tools == None or not libs:
        return []

    dep_infos = deps.to_list()
    references = _references(libs, dep_infos)
    framework = _narrowed_framework(tools, runtime_frameworks(struct(framework_references = framework_references), dep_infos))
    images = []

    for assembly in libs:
        image = actions.declare_file("{}/r2r/{}".format(label.name, assembly.basename))
        compile_ready_to_run(actions, tools.crossgen2, framework, references, assembly, image)
        images.append(struct(
            assembly = assembly,
            image = image,
            framework = framework.key,
            references = references.files,
        ))

    return images

def get_ready_to_run_tools(ctx):
    """The tools to compile the target's ReadyToRun images with.

    Args:
        ctx: The rule context, of a rule with `READY_TO_RUN_ATTRS`.

    Returns:
        The DotnetReadyToRunToolsInfo, or None when no publish asked for images.
    """
    tools = ctx.attr._ready_to_run_tools

    return tools[DotnetReadyToRunToolsInfo] if DotnetReadyToRunToolsInfo in tools else None

def with_ready_to_run_images(ctx, runtime_info):
    """Adds the ReadyToRun images of a compiled target's assemblies, when a publish asked for them.

    Args:
        ctx: The rule context, of a rule with `READY_TO_RUN_ATTRS`.
        runtime_info: The DotnetAssemblyRuntimeInfo of the target's compile.

    Returns:
        The DotnetAssemblyRuntimeInfo, with `ready_to_run` set if a publish asked.
    """
    tools = get_ready_to_run_tools(ctx)

    if tools == None:
        return runtime_info

    return DotnetAssemblyRuntimeInfo(
        name = runtime_info.name,
        version = runtime_info.version,
        libs = runtime_info.libs,
        pdbs = runtime_info.pdbs,
        xml_docs = runtime_info.xml_docs,
        native = runtime_info.native,
        data = runtime_info.data,
        resource_assemblies = runtime_info.resource_assemblies,
        appsetting_files = runtime_info.appsetting_files,
        content_files = runtime_info.content_files,
        nuget_info = runtime_info.nuget_info,
        framework_references = getattr(runtime_info, "framework_references", None) or [],
        deps = runtime_info.deps,
        direct_deps_depsjson_fragment = runtime_info.direct_deps_depsjson_fragment,
        ready_to_run = compile_ready_to_run_images(ctx.actions, tools, ctx.label, runtime_info.libs, runtime_info.deps, getattr(runtime_info, "framework_references", None) or []),
    )

READY_TO_RUN_ATTRS = {
    "_ready_to_run_tools": attr.label(
        doc = """What the target compiles its ReadyToRun images with.

Resolves to nothing unless a publish of the target asked for images, so that
no other build analyses the packs.""",
        default = Label("//dotnet/private/rules/ready_to_run:tools"),
    ),
}

_PINNED = ["//dotnet:target_framework"] + ["//dotnet:framework_compatible_%s" % framework for framework in FRAMEWORK_COMPATIBILITY.keys()]

def _pin_framework_impl(settings, _attr):
    framework = settings[READY_TO_RUN_FRAMEWORK]

    # Only a target built directly has no framework.
    if not framework:
        return {key: settings[key] for key in _PINNED}

    return dicts.add(
        {"//dotnet:target_framework": framework},
        FRAMEWORK_COMPATABILITY_TRANSITION_OUTPUTS[framework],
    )

# Puts the tools on the published binary's framework, whatever the target's, so
# that the targets below one publish share them.
_pin_framework = transition(
    implementation = _pin_framework_impl,
    inputs = [READY_TO_RUN_FRAMEWORK] + _PINNED,
    outputs = _PINNED,
)

def _runtime_pack_impl(settings, _attr):
    shared_frameworks = settings[READY_TO_RUN_SHARED_FRAMEWORKS]
    target_framework = settings["//dotnet:target_framework"]
    by_rid = RUNTIME_PACK_LOOKUP_TABLE.get(shared_frameworks, {}).get(base_framework(target_framework), {})
    pack = by_rid.get(get_highest_compatible_runtime_identifier(settings["//dotnet:rid"], by_rid.keys()))

    if not pack:
        fail("No runtime pack to compile ReadyToRun images against for {}/{}/{}".format(
            shared_frameworks,
            target_framework,
            settings["//dotnet:rid"],
        ))

    return dicts.add({"//dotnet/private/sdk/runtime_packs:runtime_pack": pack}, NO_READY_TO_RUN)

_runtime_pack_transition = transition(
    implementation = _runtime_pack_impl,
    inputs = [READY_TO_RUN_SHARED_FRAMEWORKS, "//dotnet:target_framework", "//dotnet:rid"],
    outputs = ["//dotnet/private/sdk/runtime_packs:runtime_pack"] + NO_READY_TO_RUN.keys(),
)

def _ready_to_run_tools_impl(ctx):
    runtime_pack_info = ctx.attr._runtime_pack[0][DotnetRuntimePackInfo]
    shared_frameworks = [
        framework
        for framework in [shared_framework_of_runtime_pack(pack.name) for pack in runtime_pack_info.assembly_runtime_infos]
        if framework != NETCORE_FRAMEWORK
    ]

    # Every combination, here rather than in each target below the publish.
    combinations = [[]]
    for framework in shared_frameworks:
        combinations = combinations + [combination + [framework] for combination in combinations]

    return [DotnetReadyToRunToolsInfo(
        crossgen2 = ctx.attr._crossgen2_pack[DotnetToolPackInfo],
        framework = ready_to_run_framework(runtime_pack_info),
        shared_frameworks = shared_frameworks,
        narrowed_frameworks = {
            _frameworks_id(combination): ready_to_run_framework(runtime_pack_info, combination)
            for combination in combinations
        },
    )]

ready_to_run_tools = rule(
    _ready_to_run_tools_impl,
    doc = """What the targets below a ReadyToRun publish compile their images with.

The target framework and project SDK are the published binary's.""",
    attrs = {
        "_runtime_pack": attr.label(
            default = Label("//dotnet/private/sdk/runtime_packs:runtime_pack"),
            cfg = _runtime_pack_transition,
            providers = [DotnetRuntimePackInfo],
        ),
        "_crossgen2_pack": attr.label(
            default = Label("//dotnet/private:crossgen2_pack"),
            providers = [DotnetToolPackInfo],
        ),
    },
    provides = [DotnetReadyToRunToolsInfo],
    cfg = _pin_framework,
)
