"""Analysis tests that an F# compile runs the F# compiler worker, persistent or not.

Whether Bazel may keep the worker running is an execution requirement, which a
Starlark `Action` does not expose, so these check only the executable.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dotnet/private/tests:utils.bzl", "only_action")

def _runs_the_worker_impl(ctx):
    env = analysistest.begin(ctx)
    compile = only_action(env, "FSharpCompile")
    asserts.true(
        env,
        "fsharp_compiler_worker" in compile.argv[0],
        "The compile does not run the F# compiler worker: {}".format(compile.argv[0]),
    )
    return analysistest.end(env)

def _with_worker_setting(value):
    return analysistest.make(
        _runs_the_worker_impl,
        config_settings = {str(Label("//dotnet/settings:use_compiler_worker")): value},
    )

fsharp_worker_with_setting_on_test = _with_worker_setting(True)
fsharp_worker_with_setting_off_test = _with_worker_setting(False)
