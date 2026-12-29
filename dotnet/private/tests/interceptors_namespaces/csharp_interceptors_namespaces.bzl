"Tests for the interceptors_namespaces attribute on the C# rules."

load(
    "@nuget_fixtures//a_package_allows_its_interceptors_namespace:package_info.bzl",
    "INTERCEPTORS_NAMESPACES",
)
load("//dotnet:defs.bzl", "csharp_binary", "csharp_library", "csharp_test")

# buildifier: disable=bzl-visibility
load("//dotnet/private/rules/nuget:package.bzl", "nuget_package")
load("//dotnet/private/tests:utils.bzl", "action_args_test")

_PACKAGE = "a_package_allows_its_interceptors_namespace"

_EXPECTED_FEATURE_ARG = "/features:InterceptorsNamespaces=My.First.Namespace;My.Second.Namespace"

# buildifier: disable=function-docstring
# buildifier: disable=unnamed-macro
def csharp_interceptors_namespaces():
    csharp_library(
        name = "library_with_interceptors_namespaces",
        srcs = ["interceptors_namespaces.cs"],
        target_frameworks = ["net6.0"],
        interceptors_namespaces = ["My.First.Namespace", "My.Second.Namespace"],
        tags = ["manual"],
    )

    action_args_test(
        name = "library_with_interceptors_namespaces_test",
        target_under_test = ":library_with_interceptors_namespaces",
        action_mnemonic = "CSharpCompile",
        expected_partial_args = [_EXPECTED_FEATURE_ARG],
    )

    csharp_library(
        name = "library_without_interceptors_namespaces",
        srcs = ["interceptors_namespaces.cs"],
        target_frameworks = ["net6.0"],
        tags = ["manual"],
    )

    action_args_test(
        name = "library_without_interceptors_namespaces_test",
        target_under_test = ":library_without_interceptors_namespaces",
        action_mnemonic = "CSharpCompile",
        expected_nonexistent_partial_args = [_EXPECTED_FEATURE_ARG],
    )

    csharp_binary(
        name = "binary_with_interceptors_namespaces",
        srcs = ["interceptors_namespaces.cs"],
        target_frameworks = ["net6.0"],
        interceptors_namespaces = ["My.First.Namespace", "My.Second.Namespace"],
        tags = ["manual"],
    )

    action_args_test(
        name = "binary_with_interceptors_namespaces_test",
        target_under_test = ":binary_with_interceptors_namespaces",
        action_mnemonic = "CSharpCompile",
        expected_partial_args = [_EXPECTED_FEATURE_ARG],
    )

    csharp_test(
        name = "test_with_interceptors_namespaces",
        srcs = ["interceptors_namespaces.cs"],
        target_frameworks = ["net6.0"],
        interceptors_namespaces = ["My.First.Namespace", "My.Second.Namespace"],
        tags = ["manual"],
    )

    action_args_test(
        name = "test_with_interceptors_namespaces_test",
        target_under_test = ":test_with_interceptors_namespaces",
        action_mnemonic = "CSharpCompile",
        expected_partial_args = [_EXPECTED_FEATURE_ARG],
    )

    # Reads the namespace back out of the archive, as a hub repository does.
    nuget_package(
        version = "Fixture_{}".format(_PACKAGE),
        library_name = "fixture.{}".format(_PACKAGE),
        archive = "@nuget_fixtures//{}".format(_PACKAGE),
        packages = {},
        interceptors_namespaces = INTERCEPTORS_NAMESPACES,
        tags = ["manual"],
    )

    csharp_library(
        name = "library_with_a_package",
        srcs = ["interceptors_namespaces.cs"],
        target_frameworks = ["net6.0"],
        interceptors_namespaces = ["My.First.Namespace"],
        tags = ["manual"],
        deps = [":Fixture_{}".format(_PACKAGE)],
    )

    action_args_test(
        name = "library_with_a_package_test",
        target_under_test = ":library_with_a_package",
        action_mnemonic = "CSharpCompile",
        expected_partial_args = ["/features:InterceptorsNamespaces=My.First.Namespace;Fixture.Generated"],
    )
