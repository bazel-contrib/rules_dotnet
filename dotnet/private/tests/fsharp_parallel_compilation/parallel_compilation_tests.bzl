"""Analysis tests of the F# compiler's parallel compilation in each compilation mode."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest")
load("//dotnet/private/tests:utils.bzl", "ACTION_ARGS_TEST_ARGS", "action_args_test_impl")

def _in_mode(mode):
    return analysistest.make(
        action_args_test_impl,
        attrs = ACTION_ARGS_TEST_ARGS,
        config_settings = {"//command_line_option:compilation_mode": mode},
    )

action_args_opt_test = _in_mode("opt")
action_args_fastbuild_test = _in_mode("fastbuild")
