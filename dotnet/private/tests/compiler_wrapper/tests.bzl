"""Tests that the scripts an assembly's actions run follow the execution platform.

The compiler and the copies run where the action does, so a Linux target built
on a Windows host needs `.bat` scripts, and a Windows target built on Linux
needs `.sh` scripts.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dotnet/private/tests:utils.bzl", "only_action")

def _script_test_impl(ctx):
    env = analysistest.begin(ctx)

    action = only_action(env, ctx.attr.mnemonic)
    asserts.equals(
        env,
        ctx.attr.expected_script,
        action.argv[0].rpartition("/")[2],
        "The script the {} action runs: {}".format(ctx.attr.mnemonic, action.argv),
    )
    return analysistest.end(env)

def _script_test(target, execution):
    return analysistest.make(
        _script_test_impl,
        attrs = {
            "expected_script": attr.string(mandatory = True),
            "mnemonic": attr.string(mandatory = True),
        },
        config_settings = {
            "//command_line_option:extra_execution_platforms": [str(Label(execution))],
            "//command_line_option:platforms": [str(Label(target))],
            # Without the worker the compile runs through the wrapper script.
            str(Label("//dotnet/settings:use_compiler_worker")): False,
        },
    )

windows_exec_linux_target_test = _script_test(":linux_x86_64", ":windows_x86_64")
linux_exec_windows_target_test = _script_test(":windows_x86_64", ":linux_x86_64")
