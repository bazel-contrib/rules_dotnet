# Roslyn Analyzer Version Selection Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Select the highest NuGet `analyzers/dotnet/roslyn<major>.<minor>/<lang>/` folder compatible with the active .NET SDK's Roslyn compiler version at Bazel analysis time instead of always picking the lowest version at repository fetch time.

**Architecture:** A pure Starlark helper (`roslyn_analyzers.bzl`) maps .NET SDK feature bands (`6.0.1xx`..`10.0.4xx`) to Roslyn `(major, minor)` versions and filters analyzer files by path. `nuget_archive.bzl` emits all valid `roslyn<major>.<minor>/<lang>/*.dll` files into the per-language analyzer `filegroup`s, and `imports.bzl` filters `ctx.files.analyzers_{csharp,fsharp,vb}` against `get_toolchain(ctx).dotnetinfo.sdk_version`.

**Tech Stack:** Bazel Starlark, `@bazel_skylib//lib:unittest.bzl`, `rules_dotnet` `nuget_resolution` test harness.

**Spec:** [2026-12-01-roslyn-analyzer-version-selection-design.md](../specs/2026-12-01-roslyn-analyzer-version-selection-design.md)

## Global Constraints

- Do not modify `dotnet/repositories.bzl`, `dotnet/toolchain.bzl`, or `dotnet/private/sdk/versions.bzl`.
- No subprocesses during repository fetch; all logic is pure Starlark.
- Map all 19 SDK feature bands present in `versions.bzl`: `6.0.1xx`..`6.0.4xx` → `(4, 0)`..`(4, 3)`, `7.0.1xx`..`7.0.4xx` → `(4, 4)`..`(4, 7)`, `8.0.1xx`..`8.0.4xx` → `(4, 8)`..`(4, 11)`, `9.0.1xx`..`9.0.3xx` → `(4, 12)`..`(4, 14)`, `10.0.1xx`..`10.0.4xx` → `(5, 0)`..`(5, 3)`.
- Unversioned `analyzers/dotnet/<lang>/*.dll` and `analyzers/dotnet/<assembly>.dll` remain untouched and are always kept.
- For unknown or empty `sdk_version`, fall back to the lowest valid `roslyn<major>.<minor>` folder to preserve compatibility with custom toolchains.
- When `sdk_version` is known and every `roslyn<major>.<minor>` folder is newer than the SDK's Roslyn version, select no `roslyn*` files (never load an incompatible analyzer).

## Review Focus

- SDK version strings with prerelease suffixes (e.g. `"10.0.100-rc.1.25451.107"`): feature band parsing must strip any `-...` suffix before computing patch band `int(patch) // 100`.
- Mixed unversioned and Roslyn-versioned analyzers in the same NuGet package (e.g. `analyzers/dotnet/cs/Base.dll` alongside `analyzers/dotnet/roslyn4.4/cs/Gen.dll`): unversioned DLLs must stay alongside the winning Roslyn folder's DLLs.
- Multi-digit version numbers (`roslyn4.9` vs `roslyn4.10` vs `roslyn10.0`): ordering must compare `(major, minor)` integers, never strings.
- Paths with an external repo prefix (`external/<repo>/analyzers/dotnet/roslyn4.4/cs/Gen.dll` vs `analyzers/dotnet/roslyn4.4/cs/Gen.dll` — `File.path` vs `File.short_path`): path parsing must locate the `analyzers/dotnet/` marker regardless of leading repo segments.
- Invalid or non-numeric `roslyn*` folder names (e.g. `analyzers/dotnet/roslynfoo/cs/Bad.dll` or `analyzers/dotnet/roslyn4.0/NoLang.dll`): must be ignored rather than crashing Starlark parsing or being selected.

---

### Task 1: Pure Starlark Roslyn version mapping & analyzer selector

**Files:**
- Create: `RulesDotnet/dotnet/private/rules/nuget/roslyn_analyzers.bzl`
- Modify: `RulesDotnet/dotnet/private/rules/nuget/BUILD.bazel`
- Create: `RulesDotnet/dotnet/private/tests/nuget_resolution/roslyn_analyzers_test.bzl`
- Modify: `RulesDotnet/dotnet/private/tests/nuget_resolution/BUILD.bazel`

**Interfaces:**
- Consumes: none (pure Starlark)
- Produces (exported from `//dotnet/private/rules/nuget:roslyn_analyzers.bzl`):
  - `roslyn_version_for_sdk(sdk_version: str) -> tuple[int, int] | None`
  - `parse_roslyn_folder(folder: str) -> tuple[int, int] | None`
  - `select_roslyn_analyzers(files: list[File | str], sdk_version: str, path_fn = None) -> list[File | str]` (when `path_fn` is `None`, treats items as `str` if `type(x) == "string"` else `x.path`)

- [ ] **Step 1: Write the failing unit tests in `RulesDotnet/dotnet/private/tests/nuget_resolution/roslyn_analyzers_test.bzl` and wire them in `RulesDotnet/dotnet/private/tests/nuget_resolution/BUILD.bazel`**

Test cases using `@bazel_skylib//lib:unittest.bzl`:
- `test_roslyn_version_for_sdk_feature_bands`: asserts `"6.0.100"` → `(4, 0)`, `"6.0.428"` → `(4, 3)`, `"7.0.100"` → `(4, 4)`, `"8.0.100"` → `(4, 8)`, `"8.0.404"` → `(4, 11)`, `"9.0.100"` → `(4, 12)`, `"9.0.300"` → `(4, 14)`, `"10.0.100"` → `(5, 0)`, `"10.0.401"` → `(5, 3)`.
- `test_roslyn_version_for_sdk_prerelease_and_unknown`: asserts `"10.0.100-rc.1.25451.107"` → `(5, 0)`, `""` → `None`, `"unknown"` → `None`, `"5.0.100"` → `None`.
- `test_select_highest_compatible_version_whole_folder`: given `roslyn3.11/cs/{One,Two}.dll`, `roslyn4.0/cs/One.dll`, `roslyn4.4/cs/{One,Two}.dll`, `roslyn5.0/cs/One.dll`:
  - with `"8.0.100"` (Roslyn `4.8`): selects `roslyn4.4/cs/{One,Two}.dll`.
  - with `"10.0.401"` (Roslyn `5.3`): selects `roslyn5.0/cs/One.dll`.
- `test_select_multi_digit_version_ordering`: given `roslyn4.9/cs/A.dll`, `roslyn4.10/cs/B.dll`, `roslyn10.0/cs/C.dll`:
  - with `"8.0.300"` (Roslyn `4.10`): selects `roslyn4.10/cs/B.dll`.
  - with `"8.0.200"` (Roslyn `4.9`): selects `roslyn4.9/cs/A.dll`.
- `test_select_none_when_all_newer_than_sdk`: given `roslyn4.12/cs/New.dll` and `"8.0.100"` (Roslyn `4.8`): returns `[]`.
- `test_select_keeps_unversioned_and_handles_external_prefix`: given `external/pkg/analyzers/dotnet/cs/Base.dll`, `external/pkg/analyzers/dotnet/roslyn3.11/cs/Old.dll`, `external/pkg/analyzers/dotnet/roslyn4.4/cs/New.dll` and `"10.0.401"`: returns `[Base.dll, roslyn4.4/cs/New.dll]`.
- `test_select_unknown_sdk_falls_back_to_lowest`: given `roslyn3.8/cs/A.dll`, `roslyn4.4/cs/B.dll` and `""`: returns `[roslyn3.8/cs/A.dll]`.
- `test_select_ignores_invalid_roslyn_folders`: given `analyzers/dotnet/roslynfoo/cs/Bad.dll`, `analyzers/dotnet/roslyn4.0/NoLang.dll`, `analyzers/dotnet/roslyn4.0/cs/Good.dll` and `"10.0.401"`: returns `[roslyn4.0/cs/Good.dll]`.

- [ ] **Step 2: Run the new unit test to verify it fails**

Run (from `RulesDotnet/`): `bazel test //dotnet/private/tests/nuget_resolution:roslyn_analyzers_test`
Expected: FAIL because `roslyn_analyzers.bzl` does not exist yet.

- [ ] **Step 3: Implement `RulesDotnet/dotnet/private/rules/nuget/roslyn_analyzers.bzl` and add `bzl_library(name = "roslyn_analyzers")` in `RulesDotnet/dotnet/private/rules/nuget/BUILD.bazel`**

Implement:
- `_SDK_FEATURE_BAND_TO_ROSLYN` dict mapping `(major, minor, band)` to `(roslyn_major, roslyn_minor)` for all 19 bands in `versions.bzl`.
- `roslyn_version_for_sdk(sdk_version)`: strip `-...` prerelease suffix, split on `.`, require 3 numeric parts, compute `band = int(parts[2]) // 100`, look up `(int(parts[0]), int(parts[1]), band)`.
- `parse_roslyn_folder(folder)`: returns `(int(major), int(minor))` for `"roslyn<digits>.<digits>"` (2+ numeric segments allowed, compared as tuple of ints), else `None`.
- `select_roslyn_analyzers(files, sdk_version, path_fn = None)`: split each file's path at `"analyzers/dotnet/"`; if the remainder has 3 segments (`<roslyn_folder>/<lang>/<file>`), group by `parse_roslyn_folder(seg0)` (ignoring `None` or non-language segments); otherwise keep as unversioned. Pick max version `<= max_roslyn` (or min version when `max_roslyn == None`) and return `unversioned + winning_bucket`.

- [ ] **Step 4: Run unit tests to verify they pass**

Run (from `RulesDotnet/`): `bazel test //dotnet/private/tests/nuget_resolution:roslyn_analyzers_test`
Expected: PASS.

---

### Task 2: Wire `nuget_archive.bzl` and `imports.bzl`, update `nuget_resolution` tests

**Files:**
- Modify: `RulesDotnet/dotnet/private/rules/nuget/nuget_archive.bzl:310-370,630-660`
- Modify: `RulesDotnet/dotnet/private/rules/nuget/imports.bzl:1-65`
- Modify: `RulesDotnet/dotnet/private/rules/nuget/BUILD.bazel` (add `:roslyn_analyzers` to `imports` and `nuget_archive` deps)
- Modify: `RulesDotnet/dotnet/private/tests/nuget_resolution/tests.bzl:269-312`

**Interfaces:**
- Consumes: `select_roslyn_analyzers` and `parse_roslyn_folder` from `//dotnet/private/rules/nuget:roslyn_analyzers.bzl`.
- Produces: `DotnetAssemblyCompileInfo.analyzers_{csharp,fsharp,vb}` in `imports.bzl` containing only the unversioned + highest compatible Roslyn-versioned analyzers for the active toolchain's `sdk_version`.

- [ ] **Step 1: Update `nuget_resolution` expectations in `RulesDotnet/dotnet/private/tests/nuget_resolution/tests.bzl`**

Update lines 269-300:
- Rename `the_lowest_roslyn_analyzers_are_used_whole` → `the_highest_compatible_roslyn_analyzers_are_used_whole`: given `roslyn3.8/cs/{One,Two}.dll` and `roslyn4.0/cs/{One,Two}.dll` (on the repo's default .NET SDK >= 6.0), expect `roslyn4.0/cs/{One,Two}.dll`.
- Update `roslyn_folders_are_ordered_by_version_not_by_name`: given `roslyn10.0/cs/Ten.dll`, `roslyn4.10/cs/FourTen.dll`, `roslyn4.9/cs/FourNine.dll`, expect `roslyn4.10/cs/FourTen.dll` (the highest version `<=` the repo's SDK Roslyn version, excluding `roslyn10.0`).
- Keep `a_roslyn_folder_naming_no_language_brings_no_analyzers` unchanged.

- [ ] **Step 2: Update `nuget_archive.bzl` and `imports.bzl`**

In `RulesDotnet/dotnet/private/rules/nuget/nuget_archive.bzl`:
- In `_process_analyzer_file(groups, file)`: for `len(parts) == 5`, if `parse_roslyn_folder(parts[2]) != None`, call `_add_language_analyzer(groups, parts[3], file)` directly (keep all valid `roslyn<major>.<minor>/<lang>/*.dll` files in `groups["analyzers"]["dotnet/<lang>"]`).
- Remove `_roslyn_order`, `_resolve_roslyn_analyzers`, and the `"analyzers_by_roslyn"` bucket.

In `RulesDotnet/dotnet/private/rules/nuget/imports.bzl`:
- Load `select_roslyn_analyzers` from `//dotnet/private/rules/nuget:roslyn_analyzers.bzl`.
- In `_import_library(ctx)`: read `sdk_version = get_toolchain(ctx).dotnetinfo.sdk_version` and filter `ctx.files.analyzers_csharp`, `ctx.files.analyzers_fsharp`, `ctx.files.analyzers_vb` with `select_roslyn_analyzers(..., sdk_version)` before passing them to `DotnetAssemblyCompileInfo`.

- [ ] **Step 3: Run all `nuget_resolution` tests in `RulesDotnet` and verify `arable-service` target**

Run (from `RulesDotnet/`): `bazel test //dotnet/private/tests/nuget_resolution/...`
Expected: All tests PASS.

Run (from monorepo root): `bazel build //arable-service/Modules/FieldRecording/ArableService.FieldRecording/Application/RequestHandlers/NotificationHandlers:notificationhandlers`
Expected: Build succeeds with 0 errors (`LoggerMessageGenerator` now runs from `roslyn4.4` instead of `roslyn3.11`).
