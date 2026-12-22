"""
Rules for compiling and running MSTest tests.

This rule is a macro that has the same attributes as `csharp_test`
"""

load("//dotnet/private/rules/common:embed_sources.bzl", "embed_sources_or_flag")
load("//dotnet/private/rules/csharp:test.bzl", "csharp_test")

def csharp_mstest_test(
        mstest_testframework = None,
        mstest_testadapter = None,
        microsoft_testing_platform = None,
        **kwargs):
    deps = kwargs.pop("deps", []) + [
        microsoft_testing_platform or Label("//dotnet/settings:microsoft_testing_platform"),
        mstest_testadapter or Label("//dotnet/settings:mstest_testadapter"),
        mstest_testframework or Label("//dotnet/settings:mstest_testframework"),
    ]

    srcs = kwargs.pop("srcs", []) + [
        Label("//dotnet/private/rules/common/mstest:shim.cs"),
    ]
    if kwargs.get("implicit_usings") == True:
        srcs = srcs + [
            Label("//dotnet/private/rules/common/mstest:global_usings.cs"),
        ]

    csharp_test(
        embed_sources = embed_sources_or_flag(kwargs.pop("embed_sources", None)),
        srcs = srcs,
        deps = deps,
        **kwargs
    )
