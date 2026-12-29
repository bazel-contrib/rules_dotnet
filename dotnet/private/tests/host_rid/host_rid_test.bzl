"""Tests that the transitions take the host's RID from //dotnet:host_rid.

The flag's default is the only place that reads the host's constraints, so the
rules' implementations do not depend on the host. Which RID they pick still
does, through the flag's value. A .NET target is built for the target platform
instead, where that has a RID, unless the host's is a more specific one.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//dotnet:defs.bzl", "csharp_binary")

# buildifier: disable=bzl-visibility
load("//dotnet/private:providers.bzl", "DotnetBinaryInfo")

# buildifier: disable=bzl-visibility
load("//dotnet/private/transitions:bootstrap_tool_transition.bzl", "bootstrap_tool_transition")

# buildifier: disable=bzl-visibility
load("//dotnet/private/transitions:tfm_transition.bzl", "tfm_transition")

_RidInfo = provider(doc = "The //dotnet:rid a probe was configured with.", fields = ["rid"])

def _probe_impl(ctx):
    return [_RidInfo(rid = ctx.attr._rid[BuildSettingInfo].value)]

_PROBE_ATTRS = {
    "target_frameworks": attr.string_list(),
    "_rid": attr.label(default = "//dotnet:rid"),
}

_tfm_probe = rule(
    implementation = _probe_impl,
    attrs = _PROBE_ATTRS,
    cfg = tfm_transition,
)

_bootstrap_probe = rule(
    implementation = _probe_impl,
    attrs = _PROBE_ATTRS,
    cfg = bootstrap_tool_transition,
)

# A RID that constraints_to_rid never returns, so that the flag cannot pass for
# the host's RID on any CI machine.
_OTHER_HOST_RID = "linux-musl-x64"

_OTHER_HOST = {str(Label("//dotnet:host_rid")): _OTHER_HOST_RID}

def _host_rid_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, _OTHER_HOST_RID, analysistest.target_under_test(env)[_RidInfo].rid)
    return analysistest.end(env)

_host_rid_test = analysistest.make(_host_rid_test_impl, config_settings = _OTHER_HOST)

def _binary_rid_test_impl(ctx):
    env = analysistest.begin(ctx)
    binary = analysistest.target_under_test(env)[DotnetBinaryInfo]
    asserts.equals(env, ctx.attr.rid, binary.runtime_pack_info.runtime_identifier)
    return analysistest.end(env)

def _make_binary_rid_test(platform):
    return analysistest.make(
        _binary_rid_test_impl,
        attrs = {"rid": attr.string(mandatory = True)},
        config_settings = _OTHER_HOST | {
            "//command_line_option:platforms": [str(platform)],
        },
    )

_target_platform_rid_test = _make_binary_rid_test(Label("//dotnet/private/tests/publish:linux_arm64"))

# The host's RID is a more specific one of this platform.
_specific_host_rid_test = _make_binary_rid_test(Label("//dotnet/private/tests/publish:linux_x86_64"))

def host_rid_test_suite(name):
    """Checks which targets get the RID //dotnet:host_rid is set to.

    A target that names no platform and a bootstrap tool do. A binary gets the
    RID of the platform it is built for, unless the host's is a more specific
    one of that platform.

    Args:
        name: The name of the test suite.
    """
    _tfm_probe(
        name = "tfm_probe",
        target_frameworks = ["net8.0"],
        tags = ["manual"],
    )
    _bootstrap_probe(
        name = "bootstrap_probe",
        target_frameworks = ["net8.0"],
        tags = ["manual"],
    )
    _host_rid_test(
        name = "tfm_transition_test",
        target_under_test = ":tfm_probe",
    )
    _host_rid_test(
        name = "bootstrap_tool_transition_test",
        target_under_test = ":bootstrap_probe",
    )
    csharp_binary(
        name = "platform_app",
        srcs = ["Main.cs"],
        target_frameworks = ["net8.0"],
        tags = ["manual"],
    )
    _target_platform_rid_test(
        name = "target_platform_rid_test",
        rid = "linux-arm64",
        target_under_test = ":platform_app",
    )
    _specific_host_rid_test(
        name = "specific_host_rid_test",
        rid = _OTHER_HOST_RID,
        target_under_test = ":platform_app",
    )
    native.test_suite(
        name = name,
        tests = [
            ":bootstrap_tool_transition_test",
            ":specific_host_rid_test",
            ":target_platform_rid_test",
            ":tfm_transition_test",
        ],
    )
