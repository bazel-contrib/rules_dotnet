# Configurable MSTest dependencies for `csharp_mstest_test`

## Intent & Why

`csharp_mstest_test` currently hardcodes `@paket.rules_dotnet_nuget_packages//mstest.testframework`, `mstest.testadapter`, and `microsoft.testing.platform` (MSTest 3.11.1). Consumers that use MSTest 4.x (e.g. `Assert.AreSequenceEqual` in MSTest 4.2.3) cannot use their own NuGet packages because MSTest 4.x renamed the assembly (`MSTest.TestFramework.dll` vs `Microsoft.VisualStudio.TestPlatform.TestFramework.dll`), so adding a consumer package to `deps` causes `CS0433` duplicate-type errors.

This change makes the three MSTest dependencies configurable so consumers can supply their own versions, either repository-wide or per test target, while preserving full backwards compatibility.

## Goals, Non-Goals, Anti-Goals

- **Goals:**
  - Allow consumers to override `mstest_testframework`, `mstest_testadapter`, and `microsoft_testing_platform` repository-wide via Bazel `label_flag`s in `@rules_dotnet//dotnet/settings`.
  - Allow per-target overrides via optional keyword arguments on `csharp_mstest_test`.
  - Keep existing defaults (`@paket.rules_dotnet_nuget_packages//...`) unchanged when neither flag nor kwarg is set.
  - Verify the Agrifirm monorepo builds `//common/...` with MSTest 4.2.3 configured in `.bazelrc`.
- **Non-goals:**
  - Upgrading the bundled MSTest version in `RulesDotnet/paket.dependencies`.
  - Adding new Gazelle directives or changing Gazelle's generated `csharp_mstest_test` rules.
  - Applying the same pattern to `csharp_nunit_test` or `csharp_xunit_test` in this change (can follow the same pattern later).
- **Anti-goals:**
  - Breaking existing `csharp_mstest_test` targets that do not set flags or kwargs.
  - Polluting every generated `BUILD.bazel` file with explicit MSTest labels for the common repo-wide case.

## Constraints

- Must follow `RulesDotnet`'s existing `label_flag` convention in `dotnet/settings/BUILD.bazel` (as used by `icu`).
- `csharp_mstest_test` is a Starlark macro in `dotnet/private/rules/csharp/mstest_test.bzl` forwarding `**kwargs` to `csharp_test`; the three new kwargs must be popped before forwarding so `csharp_test` does not receive unknown attributes.
- Must remain compatible with `dotnet/private/rules/common/mstest/shim.cs` and `global_usings.cs` on both MSTest 3.x (default) and MSTest 4.x.

## Approaches Considered

1. **`label_flag`s only (repo-wide via `.bazelrc`)**: Clean and zero `BUILD.bazel`/Gazelle churn, but cannot mix MSTest versions across targets in one build.
2. **Per-target macro kwargs + Gazelle directive**: Explicit per target, but adds boilerplate to every `BUILD.bazel` and requires Gazelle changes.
3. **Hybrid — `label_flag` defaults + optional per-target kwargs (Chosen)**: `csharp_mstest_test` accepts optional `mstest_testframework`, `mstest_testadapter`, and `microsoft_testing_platform` kwargs that each default to the corresponding `label_flag` in `//dotnet/settings`. Repo-wide consumers set 3 lines in `.bazelrc` with zero `BUILD.bazel` churn, while per-target overrides remain possible.

## Design

### 1. `RulesDotnet/dotnet/settings/BUILD.bazel`

Add three public `label_flag`s:

```starlark
label_flag(
    name = "mstest_testframework",
    build_setting_default = "@paket.rules_dotnet_nuget_packages//mstest.testframework",
    visibility = ["//visibility:public"],
)

label_flag(
    name = "mstest_testadapter",
    build_setting_default = "@paket.rules_dotnet_nuget_packages//mstest.testadapter",
    visibility = ["//visibility:public"],
)

label_flag(
    name = "microsoft_testing_platform",
    build_setting_default = "@paket.rules_dotnet_nuget_packages//microsoft.testing.platform",
    visibility = ["//visibility:public"],
)
```

### 2. `RulesDotnet/dotnet/private/rules/csharp/mstest_test.bzl`

Pop optional override kwargs in `csharp_mstest_test(**kwargs)`, defaulting each to its `//dotnet/settings` `label_flag`:

```starlark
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
```

### 3. Monorepo consumer configuration (`.bazelrc`)

Configure the three flags in the monorepo `.bazelrc` to point at `@nuget.net10.0//mstest.testframework`, `@nuget.net10.0//mstest.testadapter`, and `@nuget.net10.0//microsoft.testing.platform`.

## Left to the Builder

- Exact test structure in `RulesDotnet/dotnet/private/tests/mstest_test/` (verify default, per-target kwarg override, and `label_flag` override).
- Verifying `bazel test` on both `RulesDotnet` MSTest tests and `//common/...` in the monorepo.
