"""Tests for what a ReadyToRun image is compiled against."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load("//dotnet/private/rules/ready_to_run:ready_to_run.bzl", "ready_to_run_framework", "ready_to_run_references")

def _stripped_references(app_configuration, lib_configuration):
    """The references of an application and a library it depends on, built in two configurations.

    Returned as `--experimental_output_paths=strip` passes them to crossgen2.
    """
    app = struct(path = "bazel-out/{}/bin/app/app.dll".format(app_configuration), is_source = False)
    lib = struct(path = "bazel-out/{}/bin/lib/lib.dll".format(lib_configuration), is_source = False)
    package = struct(path = "external/package/lib/package.dll", is_source = True)

    references = ready_to_run_references([app], depset([struct(libs = (lib,)), struct(libs = (package,))]))

    return [
        file.path.replace(app_configuration, "cfg").replace(lib_configuration, "cfg")
        for file in references.files
    ]

def _order_independent_of_configurations_test_impl(ctx):
    """The same image in two configurations has one command line under path mapping.

    Otherwise it is compiled once per configuration, which happens when the
    configurations of its references sort the other way round.
    """
    env = unittest.begin(ctx)

    expected = [
        "bazel-out/cfg/bin/app/app.dll",
        "bazel-out/cfg/bin/lib/lib.dll",
        "external/package/lib/package.dll",
    ]
    asserts.equals(env, expected, _stripped_references("k8-fastbuild-ST-aaaaaaaaaaaa", "k8-fastbuild-ST-ffffffffffff"))
    asserts.equals(env, expected, _stripped_references("k8-fastbuild-ST-ffffffffffff", "k8-fastbuild-ST-aaaaaaaaaaaa"))

    return unittest.end(env)

order_independent_of_configurations_test = unittest.make(_order_independent_of_configurations_test_impl)

def _file(path):
    (dirname, _, basename) = path.rpartition("/")
    return struct(path = path, dirname = dirname, basename = basename, is_source = True)

def _pack(*paths):
    return struct(name = "Pack", version = "1.0.0", libs = [_file(path) for path in paths])

def _passed_references(shipped, kept):
    """What crossgen2 is passed for a runtime pack's packs, as `-r:` would take them."""
    framework = ready_to_run_framework(struct(
        runtime_identifier = "linux-x64",
        assembly_runtime_infos = kept,
        all_assembly_runtime_infos = shipped,
    ))

    return [
        "{}/*.dll".format(reference.files[0].dirname) if reference.directory else [file.path for file in reference.files]
        for reference in framework.references
    ]

def _framework_references_test_impl(ctx):
    """A pack is passed as its directory only when that is every assembly crossgen2 would find there."""
    env = unittest.begin(ctx)

    netcore = _pack("external/netcore/lib/a.dll", "external/netcore/lib/b.dll")
    aspnetcore = _pack("external/aspnetcore/lib/c.dll", "external/aspnetcore/lib/d.dll")
    asserts.equals(
        env,
        ["external/netcore/lib/*.dll", "external/aspnetcore/lib/*.dll"],
        _passed_references([netcore, aspnetcore], [netcore, aspnetcore]),
        "complete packs, in order",
    )

    # Outside a sandbox the directory still holds what another pack shadows.
    shadowed = _pack("external/netcore/lib/a.dll")
    asserts.equals(
        env,
        [["external/netcore/lib/a.dll"], "external/aspnetcore/lib/*.dll"],
        _passed_references([netcore, aspnetcore], [shadowed, aspnetcore]),
        "a pack with shadowed assemblies",
    )

    asserts.equals(
        env,
        [["external/pack/lib/a.dll", "external/pack/other/b.dll"]],
        _passed_references([_pack("external/pack/lib/a.dll", "external/pack/other/b.dll")], [_pack("external/pack/lib/a.dll", "external/pack/other/b.dll")]),
        "a pack spanning directories",
    )

    # `*.dll` is case sensitive on Linux.
    upper = _pack("external/pack/lib/a.dll", "external/pack/lib/B.DLL")
    asserts.equals(
        env,
        [["external/pack/lib/a.dll", "external/pack/lib/B.DLL"]],
        _passed_references([upper], [upper]),
        "a pack with an upper-case extension",
    )

    return unittest.end(env)

framework_references_test = unittest.make(_framework_references_test_impl)

def ready_to_run_test_suite(name):
    unittest.suite(
        name,
        order_independent_of_configurations_test,
        framework_references_test,
    )
