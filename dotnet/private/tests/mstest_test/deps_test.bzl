"""Analysis tests verifying configurable MSTest dependencies."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _mstest_deps_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    compile_actions = [a for a in actions if a.mnemonic == "CSharpCompile"]
    asserts.equals(env, 1, len(compile_actions))

    if len(compile_actions) == 1:
        input_paths = [f.path for f in compile_actions[0].inputs.to_list()]
        for expected in ctx.attr.expected_input_substrings:
            matches = [p for p in input_paths if expected in p]
            asserts.true(
                env,
                len(matches) > 0,
                "expected compile input containing %r, got: %r" % (expected, input_paths),
            )
        for unexpected in ctx.attr.unexpected_input_substrings:
            matches = [p for p in input_paths if unexpected in p]
            asserts.equals(
                env,
                0,
                len(matches),
                "unexpected compile input containing %r: %r" % (unexpected, matches),
            )

    return analysistest.end(env)

_COMMON_ATTRS = {
    "expected_input_substrings": attr.string_list(default = []),
    "unexpected_input_substrings": attr.string_list(default = []),
}

mstest_kwarg_override_test = analysistest.make(
    _mstest_deps_test_impl,
    attrs = _COMMON_ATTRS,
)

mstest_flag_override_test = analysistest.make(
    _mstest_deps_test_impl,
    attrs = _COMMON_ATTRS,
    config_settings = {
        str(Label("//dotnet/settings:mstest_testframework")): str(Label("//dotnet/private/tests/mstest_test:custom_mstest_framework")),
        str(Label("//dotnet/settings:mstest_testadapter")): str(Label("//dotnet/private/tests/mstest_test:custom_mstest_adapter")),
        str(Label("//dotnet/settings:microsoft_testing_platform")): str(Label("//dotnet/private/tests/mstest_test:custom_testing_platform")),
    },
)
