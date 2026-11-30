# Configurable MSTest Dependencies Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Allow `csharp_mstest_test` consumers to supply their own `MSTest.TestFramework`, `MSTest.TestAdapter`, and `Microsoft.Testing.Platform` targets via repo-wide `label_flag`s or per-target macro kwargs, unblocking MSTest 4.x in the Agrifirm monorepo.

**Architecture:** Add three public `label_flag`s in `RulesDotnet/dotnet/settings/BUILD.bazel` defaulting to the existing `@paket.rules_dotnet_nuget_packages//...` targets, and update `csharp_mstest_test` in `RulesDotnet/dotnet/private/rules/csharp/mstest_test.bzl` to accept optional per-target overrides that fall back to those flags. Configure the three flags in the Agrifirm monorepo's `.bazelrc` to point to `@nuget.net10.0//...`.

**Tech Stack:** Bazel Starlark (`label_flag`, `analysistest`), `rules_dotnet`, MSTest 3.x / 4.x.

**Spec:** `RulesDotnet/docs/superpowers/specs/2026-11-30-configurable-mstest-deps-design.md`

## Global Constraints

- Follow `RulesDotnet`'s existing `label_flag` convention in `dotnet/settings/BUILD.bazel` (same style as `icu`).
- Pop `mstest_testframework`, `mstest_testadapter`, and `microsoft_testing_platform` in `csharp_mstest_test` before forwarding `**kwargs` to `csharp_test`.
- Keep `@paket.rules_dotnet_nuget_packages//mstest.testframework`, `@paket.rules_dotnet_nuget_packages//mstest.testadapter`, and `@paket.rules_dotnet_nuget_packages//microsoft.testing.platform` as defaults for full backwards compatibility.
- Do not modify `RulesDotnet/paket.dependencies` or `RulesDotnet/dotnet/gazelle`.

## Review Focus

- Relative label passed to a per-target kwarg (e.g. `mstest_testframework = ":custom_framework"`): must resolve in the caller's package (never wrapped in `Label(...)` inside `mstest_test.bzl`), verified in Task 1's per-target override test.
- Overriding only one of the three kwargs while leaving the others unset: the other two must still resolve from `//dotnet/settings:*`, verified in Task 1's partial-override test.
- Explicitly passing `None` for a kwarg (e.g. `mstest_testframework = None`): must fall back to the `label_flag` rather than inserting `None` into `deps`, verified in Task 1's explicit-`None` test.
- `label_flag` override via `--//dotnet/settings:mstest_testframework=...`: must replace the default dep on targets that do not set a per-target kwarg, verified in Task 1's `analysistest` with `config_settings`.
- MSTest 4.2.3 compatibility with `shim.cs` and `implicit_usings = True`: verified in Task 2 by building `//common/...` and running `datareplication_mstest_test`.

---

### Task 1: Configurable MSTest deps in `RulesDotnet`

**Files:**
- Modify: `RulesDotnet/dotnet/settings/BUILD.bazel`
- Modify: `RulesDotnet/dotnet/private/rules/csharp/mstest_test.bzl:10-31`
- Create: `RulesDotnet/dotnet/private/tests/mstest_test/deps_test.bzl`
- Modify: `RulesDotnet/dotnet/private/tests/mstest_test/BUILD.bazel`

**Interfaces:**
- Produces:
  - `@rules_dotnet//dotnet/settings:mstest_testframework` (`label_flag`, default `@paket.rules_dotnet_nuget_packages//mstest.testframework`)
  - `@rules_dotnet//dotnet/settings:mstest_testadapter` (`label_flag`, default `@paket.rules_dotnet_nuget_packages//mstest.testadapter`)
  - `@rules_dotnet//dotnet/settings:microsoft_testing_platform` (`label_flag`, default `@paket.rules_dotnet_nuget_packages//microsoft.testing.platform`)
  - `csharp_mstest_test(mstest_testframework = None, mstest_testadapter = None, microsoft_testing_platform = None, **kwargs)`

- [ ] **Step 1: Write failing tests in `RulesDotnet/dotnet/private/tests/mstest_test/`**

Create `RulesDotnet/dotnet/private/tests/mstest_test/deps_test.bzl` using `@bazel_skylib//lib:unittest.bzl` (`analysistest`) with:
- `mstest_flag_override_test`: an `analysistest.make` rule with `config_settings = {"//dotnet/settings:mstest_testframework": "//dotnet/private/tests/mstest_test:custom_mstest_framework"}` that asserts `custom_mstest_framework` appears in the `CSharpCompile` action inputs of `target_under_test`.
- `mstest_kwarg_override_test`: an `analysistest.make` rule that asserts `custom_mstest_framework` appears in the `CSharpCompile` action inputs of `target_under_test`.

In `RulesDotnet/dotnet/private/tests/mstest_test/BUILD.bazel`, add:
- `csharp_library` wrapper targets `:custom_mstest_framework`, `:custom_mstest_adapter`, `:custom_testing_platform` (each with a tiny empty `.cs` file and `exports = ["@paket.rules_dotnet_nuget_packages//..."]` so they have distinct output DLLs while re-exporting MSTest).
- `csharp_mstest_test(name = "MSTestExplicitNoneTest", srcs = ["mstesttest.cs"], target_frameworks = ["net9.0"], mstest_testframework = None)`
- `csharp_mstest_test(name = "MSTestPartialOverrideTest", srcs = ["mstesttest.cs"], target_frameworks = ["net9.0"], mstest_testframework = ":custom_mstest_framework")`
- `csharp_mstest_test(name = "MSTestFullOverrideTest", srcs = ["mstesttest.cs"], target_frameworks = ["net9.0"], mstest_testframework = ":custom_mstest_framework", mstest_testadapter = ":custom_mstest_adapter", microsoft_testing_platform = ":custom_testing_platform")`
- `mstest_flag_override_test(name = "mstest_flag_override_test", target_under_test = ":MSTestTest")`
- `mstest_kwarg_override_test(name = "mstest_kwarg_override_test", target_under_test = ":MSTestPartialOverrideTest")`

- [ ] **Step 2: Run tests in `RulesDotnet` to verify they fail**

Run (from `RulesDotnet/`): `bazel test //dotnet/private/tests/mstest_test/...`
Expected: FAIL because `mstest_testframework` is not accepted by `csharp_test` / `//dotnet/settings:mstest_testframework` does not exist.

- [ ] **Step 3: Add `label_flag`s in `RulesDotnet/dotnet/settings/BUILD.bazel`**

Add three public `label_flag` rules at the end of `RulesDotnet/dotnet/settings/BUILD.bazel`:
- `mstest_testframework` -> `build_setting_default = "@paket.rules_dotnet_nuget_packages//mstest.testframework"`
- `mstest_testadapter` -> `build_setting_default = "@paket.rules_dotnet_nuget_packages//mstest.testadapter"`
- `microsoft_testing_platform` -> `build_setting_default = "@paket.rules_dotnet_nuget_packages//microsoft.testing.platform"`

- [ ] **Step 4: Update `csharp_mstest_test` in `RulesDotnet/dotnet/private/rules/csharp/mstest_test.bzl`**

Change signature to:
```starlark
def csharp_mstest_test(
        mstest_testframework = None,
        mstest_testadapter = None,
        microsoft_testing_platform = None,
        **kwargs):
```
Use `microsoft_testing_platform or Label("//dotnet/settings:microsoft_testing_platform")` (and the same for `mstest_testadapter` and `mstest_testframework`), preserving caller-relative labels without wrapping user values in `Label(...)`, and remove the `# TODO: This should be user configurable` comment.

- [ ] **Step 5: Run tests in `RulesDotnet` to verify they pass**

Run (from `RulesDotnet/`): `bazel test //dotnet/private/tests/mstest_test/...`
Expected: All targets PASS.

- [ ] **Step 6: Commit in `RulesDotnet`**

```bash
git -C RulesDotnet add dotnet/settings/BUILD.bazel dotnet/private/rules/csharp/mstest_test.bzl dotnet/private/tests/mstest_test/
git -C RulesDotnet commit -m "feat(mstest): make MSTest dependencies configurable via label_flags and kwargs"
```

---

### Task 2: Configure Agrifirm monorepo `.bazelrc` and verify `//common/...`

**Files:**
- Create: `.bazelrc` (in monorepo root)

**Interfaces:**
- Consumes: `@rules_dotnet//dotnet/settings:mstest_testframework`, `@rules_dotnet//dotnet/settings:mstest_testadapter`, `@rules_dotnet//dotnet/settings:microsoft_testing_platform` from Task 1.

- [ ] **Step 1: Create `.bazelrc` in monorepo root**

Add:
```
common --@rules_dotnet//dotnet/settings:mstest_testframework=@nuget.net10.0//mstest.testframework
common --@rules_dotnet//dotnet/settings:mstest_testadapter=@nuget.net10.0//mstest.testadapter
common --@rules_dotnet//dotnet/settings:microsoft_testing_platform=@nuget.net10.0//microsoft.testing.platform
```

- [ ] **Step 2: Run Gazelle and build all `//common/...` targets**

Run: `bazel run //:gazelle && bazel build //common/...`
Expected: Exit code 0; all 98 targets in `//common/...` build cleanly (including `//common/Agrifirm.Common.UnitTests/DataReplication:datareplication_mstest_test`).

- [ ] **Step 3: Run `datareplication_mstest_test` to verify MSTest 4.2.3 runtime execution**

Run: `bazel test //common/Agrifirm.Common.UnitTests/DataReplication:datareplication_mstest_test`
Expected: PASS.
