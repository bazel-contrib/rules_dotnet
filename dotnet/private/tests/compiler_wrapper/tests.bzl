"""Tests that the scripts an assembly's actions run follow the execution platform.

The compiler and the copies run where the action does, so a Linux target built
on a Windows host needs `.bat` scripts, and a Windows target built on Linux
needs `.sh` scripts.
"""

load("@bazel_skylib//lib:dicts.bzl", "dicts")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _actions(env, mnemonic):
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]
    if not actions:
        fail("Expected a {} action, found none".format(mnemonic))
    return actions

def _script_test_impl(ctx):
    env = analysistest.begin(ctx)

    actions = _actions(env, ctx.attr.mnemonic)
    asserts.equals(
        env,
        sorted(ctx.attr.expected_scripts),
        sorted([a.argv[0].rpartition("/")[2] for a in actions]),
        "The scripts the {} actions run: {}".format(ctx.attr.mnemonic, [a.argv for a in actions]),
    )
    return analysistest.end(env)

def _icu_test_impl(ctx):
    env = analysistest.begin(ctx)

    for action in _actions(env, ctx.attr.mnemonic):
        asserts.equals(
            env,
            ctx.attr.expect_icu,
            "--icu=" in " ".join(action.argv),
            "Whether the {} action tells the wrapper about the ICU: {}".format(ctx.attr.mnemonic, action.argv),
        )
    return analysistest.end(env)

_ATTRS = {
    "mnemonic": attr.string(mandatory = True),
}

def _config_settings(target, execution, extra = {}):
    return dicts.add({
        "//command_line_option:extra_execution_platforms": [str(Label(execution))],
        "//command_line_option:platforms": [str(Label(target))],
        # Without the worker the compile runs through the wrapper script.
        str(Label("//dotnet/settings:use_compiler_worker")): False,
    }, extra)

def _script_test(target, execution):
    return analysistest.make(
        _script_test_impl,
        attrs = dicts.add(_ATTRS, {"expected_scripts": attr.string_list(mandatory = True)}),
        config_settings = _config_settings(target, execution),
    )

# A plain filegroup of Linux libraries, as a user might set the flag to, rather
# than `:hermetic_icu`, which selects nothing on Windows.
_FAKE_ICU = {str(Label("//dotnet/settings:icu")): str(Label(":fake_icu"))}

def _icu_test(target, execution):
    return analysistest.make(
        _icu_test_impl,
        attrs = dicts.add(_ATTRS, {"expect_icu": attr.bool(mandatory = True)}),
        config_settings = _config_settings(target, execution, _FAKE_ICU),
    )

windows_exec_linux_target_test = _script_test(":linux_x86_64", ":windows_x86_64")
linux_exec_windows_target_test = _script_test(":windows_x86_64", ":linux_x86_64")
windows_exec_linux_target_icu_test = _icu_test(":linux_x86_64", ":windows_x86_64")
linux_exec_windows_target_icu_test = _icu_test(":windows_x86_64", ":linux_x86_64")
