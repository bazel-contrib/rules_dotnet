"""Unit tests for Roslyn-version-aware analyzer selection."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load(
    "//dotnet/private/rules/nuget:roslyn_analyzers.bzl",
    "parse_roslyn_folder",
    "roslyn_version_for_sdk",
    "select_roslyn_analyzers",
)

def _roslyn_version_for_sdk_feature_bands_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(env, (4, 0), roslyn_version_for_sdk("6.0.100"))
    asserts.equals(env, (4, 3), roslyn_version_for_sdk("6.0.428"))
    asserts.equals(env, (4, 4), roslyn_version_for_sdk("7.0.100"))
    asserts.equals(env, (4, 8), roslyn_version_for_sdk("8.0.100"))
    asserts.equals(env, (4, 11), roslyn_version_for_sdk("8.0.404"))
    asserts.equals(env, (4, 12), roslyn_version_for_sdk("9.0.100"))
    asserts.equals(env, (4, 14), roslyn_version_for_sdk("9.0.300"))
    asserts.equals(env, (5, 0), roslyn_version_for_sdk("10.0.100"))
    asserts.equals(env, (5, 3), roslyn_version_for_sdk("10.0.401"))

    return unittest.end(env)

def _roslyn_version_for_sdk_prerelease_and_unknown_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(env, (5, 0), roslyn_version_for_sdk("10.0.100-rc.1.25451.107"))
    asserts.equals(env, None, roslyn_version_for_sdk(""))
    asserts.equals(env, None, roslyn_version_for_sdk("unknown"))
    asserts.equals(env, None, roslyn_version_for_sdk("5.0.100"))

    return unittest.end(env)

def _select_highest_compatible_version_whole_folder_test_impl(ctx):
    env = unittest.begin(ctx)

    files = [
        "analyzers/dotnet/roslyn3.11/cs/One.dll",
        "analyzers/dotnet/roslyn3.11/cs/Two.dll",
        "analyzers/dotnet/roslyn4.0/cs/One.dll",
        "analyzers/dotnet/roslyn4.4/cs/One.dll",
        "analyzers/dotnet/roslyn4.4/cs/Two.dll",
        "analyzers/dotnet/roslyn5.0/cs/One.dll",
    ]

    asserts.equals(
        env,
        [
            "analyzers/dotnet/roslyn4.4/cs/One.dll",
            "analyzers/dotnet/roslyn4.4/cs/Two.dll",
        ],
        select_roslyn_analyzers(files, "8.0.100"),
    )
    asserts.equals(
        env,
        ["analyzers/dotnet/roslyn5.0/cs/One.dll"],
        select_roslyn_analyzers(files, "10.0.401"),
    )

    return unittest.end(env)

def _select_multi_digit_version_ordering_test_impl(ctx):
    env = unittest.begin(ctx)

    files = [
        "analyzers/dotnet/roslyn4.9/cs/A.dll",
        "analyzers/dotnet/roslyn4.10/cs/B.dll",
        "analyzers/dotnet/roslyn10.0/cs/C.dll",
    ]

    asserts.equals(
        env,
        ["analyzers/dotnet/roslyn4.10/cs/B.dll"],
        select_roslyn_analyzers(files, "8.0.300"),
    )
    asserts.equals(
        env,
        ["analyzers/dotnet/roslyn4.9/cs/A.dll"],
        select_roslyn_analyzers(files, "8.0.200"),
    )

    return unittest.end(env)

def _select_none_when_all_newer_than_sdk_test_impl(ctx):
    env = unittest.begin(ctx)

    files = ["analyzers/dotnet/roslyn4.12/cs/New.dll"]
    asserts.equals(env, [], select_roslyn_analyzers(files, "8.0.100"))

    return unittest.end(env)

def _select_keeps_unversioned_and_handles_external_prefix_test_impl(ctx):
    env = unittest.begin(ctx)

    files = [
        "external/pkg/analyzers/dotnet/cs/Base.dll",
        "external/pkg/analyzers/dotnet/roslyn3.11/cs/Old.dll",
        "external/pkg/analyzers/dotnet/roslyn4.4/cs/New.dll",
    ]

    asserts.equals(
        env,
        [
            "external/pkg/analyzers/dotnet/cs/Base.dll",
            "external/pkg/analyzers/dotnet/roslyn4.4/cs/New.dll",
        ],
        select_roslyn_analyzers(files, "10.0.401"),
    )

    return unittest.end(env)

def _select_unknown_sdk_falls_back_to_lowest_test_impl(ctx):
    env = unittest.begin(ctx)

    files = [
        "analyzers/dotnet/roslyn4.4/cs/B.dll",
        "analyzers/dotnet/roslyn3.8/cs/A.dll",
    ]
    asserts.equals(
        env,
        ["analyzers/dotnet/roslyn3.8/cs/A.dll"],
        select_roslyn_analyzers(files, ""),
    )

    return unittest.end(env)

def _select_ignores_invalid_roslyn_folders_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(env, None, parse_roslyn_folder("roslynfoo"))
    asserts.equals(env, None, parse_roslyn_folder("roslyn4"))
    asserts.equals(env, (4, 10), parse_roslyn_folder("roslyn4.10"))

    files = [
        "analyzers/dotnet/roslynfoo/cs/Bad.dll",
        "analyzers/dotnet/roslyn4.0/NoLang.dll",
        "analyzers/dotnet/roslyn4.0/cs/Good.dll",
    ]
    asserts.equals(
        env,
        ["analyzers/dotnet/roslyn4.0/cs/Good.dll"],
        select_roslyn_analyzers(files, "10.0.401"),
    )

    return unittest.end(env)

roslyn_version_for_sdk_feature_bands_test = unittest.make(_roslyn_version_for_sdk_feature_bands_test_impl)
roslyn_version_for_sdk_prerelease_and_unknown_test = unittest.make(_roslyn_version_for_sdk_prerelease_and_unknown_test_impl)
select_highest_compatible_version_whole_folder_test = unittest.make(_select_highest_compatible_version_whole_folder_test_impl)
select_multi_digit_version_ordering_test = unittest.make(_select_multi_digit_version_ordering_test_impl)
select_none_when_all_newer_than_sdk_test = unittest.make(_select_none_when_all_newer_than_sdk_test_impl)
select_keeps_unversioned_and_handles_external_prefix_test = unittest.make(_select_keeps_unversioned_and_handles_external_prefix_test_impl)
select_unknown_sdk_falls_back_to_lowest_test = unittest.make(_select_unknown_sdk_falls_back_to_lowest_test_impl)
select_ignores_invalid_roslyn_folders_test = unittest.make(_select_ignores_invalid_roslyn_folders_test_impl)

def roslyn_analyzers_test_suite(name):
    unittest.suite(
        name,
        roslyn_version_for_sdk_feature_bands_test,
        roslyn_version_for_sdk_prerelease_and_unknown_test,
        select_highest_compatible_version_whole_folder_test,
        select_multi_digit_version_ordering_test,
        select_none_when_all_newer_than_sdk_test,
        select_keeps_unversioned_and_handles_external_prefix_test,
        select_unknown_sdk_falls_back_to_lowest_test,
        select_ignores_invalid_roslyn_folders_test,
    )
