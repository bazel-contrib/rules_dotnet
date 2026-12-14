"""Tests that the script that runs the compiler follows the execution platform.

The compiler runs where the action does, so a Linux target built on a Windows
host needs the `.bat`, and a Windows target built on Linux needs the `.sh`.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dotnet/private/tests:utils.bzl", "only_action")

def _wrapper_test_impl(ctx):
    env = analysistest.begin(ctx)

    compile = only_action(env, "CSharpCompile")
    asserts.equals(
        env,
        ctx.attr.expected_wrapper,
        compile.argv[0].rpartition("/")[2],
        "The script the compile runs through: {}".format(compile.argv),
    )
    return analysistest.end(env)

def _wrapper_test(target, execution):
    return analysistest.make(
        _wrapper_test_impl,
        attrs = {"expected_wrapper": attr.string(mandatory = True)},
        config_settings = {
            "//command_line_option:extra_execution_platforms": [str(Label(execution))],
            "//command_line_option:platforms": [str(Label(target))],
            # Without the worker the compile runs through the wrapper script.
            str(Label("//dotnet/settings:use_compiler_worker")): False,
        },
    )

windows_exec_linux_target_test = _wrapper_test(":linux_x86_64", ":windows_x86_64")
linux_exec_windows_target_test = _wrapper_test(":windows_x86_64", ":linux_x86_64")
