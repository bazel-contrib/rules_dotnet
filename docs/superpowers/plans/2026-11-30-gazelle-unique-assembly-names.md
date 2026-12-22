# Gazelle Unique C# Assembly Names (`out`) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Automatically generate unique `out` assembly names in `RulesDotnet/dotnet/gazelle` only when two or more C# targets collide on their default assembly name, using the C# namespace first and falling back to the Bazel package path, while keeping `internals_visible_to` in sync.

**Architecture:** Index every C# rule's lowercase default name (`csharp_asm_name`) and single-namespace candidate (`csharp_asm_ns`) during `Imports()`, store per-target assembly metadata on `Resolver`, compute a deterministic `effectiveAssemblyName` during `Resolve()` to set/clear `out` (registered in `ResolveAttrs`), and reuse `effectiveAssemblyName` when populating `internals_visible_to` for cross-package consumers and sibling tests.

**Tech Stack:** Go, `bazel-gazelle` (`rule`, `resolve`, `label`, `config`), `go test`.

**Spec:** `RulesDotnet/docs/superpowers/specs/2026-11-30-gazelle-unique-assembly-names-design.md`

## Global Constraints

- Pure Go inside `RulesDotnet/dotnet/gazelle`.
- Zero `out` boilerplate when no collision exists.
- Case-insensitive collision detection (`strings.ToLower`).
- 100% idempotent across repeated Gazelle runs (no add/remove oscillation).
- Respect `# keep` on `out` via `"out": true` in `ResolveAttrs`.
- Keep existing `generate_test.go` and `resolve_test.go` tests green.

## Review Focus

- Case-insensitive collision (`Models` vs `models`) must be treated as a collision (macOS/Windows/.NET) → pinned in Task 2.
- Idempotency across consecutive Gazelle runs: a rule that already has `out = "Agrifirm.Common.Models"` on disk must still detect the collision on `ru.Name()` and keep `out` → pinned in Task 2.
- When two colliding targets ALSO share the same C# namespace (or have 0 or 2+ namespaces), both must fall back to unique package-path assembly names → pinned in Task 2.
- When a consumer (cross-package or sibling test) gets a collision-disambiguated `out`, any provider granting `internals_visible_to` to it must emit that `out` value (not the bare `name`) → pinned in Task 2.
- Existing `TestImportsIndexesBinaryNamespaces` / `TestImportsIndexesHandWrittenLibraryFromDisk` / `TestImportsRespectsAliasMap`: synthetic rules without `consumerInfoKey` or with `srcs` must remain consistent with indexed specs → verified in Task 2.

---

### Task 1: Add Constants, `ResolveAttrs`, and `siblingTests` Plumbing

**Files:**
- Modify: `RulesDotnet/dotnet/gazelle/constants.go`
- Modify: `RulesDotnet/dotnet/gazelle/lang.go`
- Modify: `RulesDotnet/dotnet/gazelle/generate.go`
- Modify: `RulesDotnet/dotnet/gazelle/resolve.go` (add `siblingTests []string` to `resolveInput`)

**Interfaces:**
- Produces:
  - `constants.go`: `asmNameLanguageName = "csharp_asm_name"`, `nsCandidateLanguageName = "csharp_asm_ns"`
  - `lang.go`: `csharpKindInfo.ResolveAttrs["out"] = true`
  - `resolve.go`: `resolveInput.siblingTests []string`
  - `generate.go`: populates `resolveInput.siblingTests` on generated `csharp_library` when sibling tests exist (keeping `lib.SetAttr("internals_visible_to", ivt)` for pre-resolve compatibility)

- [ ] **Step 1: Add constants, `"out": true` in `ResolveAttrs`, and `siblingTests` in `resolveInput` / `generate.go`**

- Update `constants.go`, `lang.go`, `resolve.go`, and `generate.go`.

- [ ] **Step 2: Run full gazelle test suite to verify existing tests stay green**

Run (from `RulesDotnet/`): `GOCACHE=/tmp/go-build GOMODCACHE=/tmp/go-mod go test -count=1 ./dotnet/gazelle/...`
Expected: PASS.

---

### Task 2: Collision Detection, `out` Generation, and `internals_visible_to` Sync

**Files:**
- Modify: `RulesDotnet/dotnet/gazelle/resolve.go`
- Test: `RulesDotnet/dotnet/gazelle/resolve_test.go`

**Interfaces:**
- Consumes: `asmNameLanguageName`, `nsCandidateLanguageName`, `resolveInput.siblingTests` (from Task 1)
- Produces:
  - `packagePathAssemblyName(pkg, name string) string`
  - `(*Resolver).effectiveAssemblyName(c *config.Config, ix *resolve.RuleIndex, key consumerKey) (string, bool)`
  - `Resolver.Imports`: indexes `csharp_asm_name` (lowercase `ru.Name()`) and `csharp_asm_ns` (lowercase `own[0]` when `len(own) == 1`) for C# rules carrying `consumerInfo` (or `namespaces`), and stores `targetAsmInfo` in `r.targets`
  - `Resolver.Resolve`: sets/deletes `out` via `effectiveAssemblyName`, and resolves both cross-package `internals_visible_to` and `input.siblingTests` via `effectiveAssemblyName`

- [ ] **Step 1: Write failing tests in `RulesDotnet/dotnet/gazelle/resolve_test.go`**

Add tests:
1. `TestResolveOutOmittedWhenUnique`
2. `TestResolveOutNamespaceOnCollisionAndCaseInsensitive` (`common/Agrifirm.Common/Models:models` vs `common/Agrifirm.Common/DataReplication/Models:models`, plus case-insensitive `Models` vs `models`)
3. `TestResolveOutIdempotentAcrossRuns` (rules already having `out = "Agrifirm.Common.Models"` on disk still keep `out` on second `Imports` + `Resolve`)
4. `TestResolveOutFallsBackToPackagePathOnNamespaceCollisionOrMultiNamespace` (two colliding targets sharing the same namespace, and colliding targets with 0 or 2 namespaces)
5. `TestResolveOutSyncsInternalsVisibleToForCrossPackageAndSiblingTests` (colliding consumer `requests` gets `out = "Agrifirm.Common.Mail.Models.Requests"` and provider `utilities` gets `internals_visible_to = ["Agrifirm.Common.Mail.Models.Requests"]`; colliding sibling test also uses its disambiguated `out`)

- [ ] **Step 2: Run new `TestResolveOut*` tests to verify RED**

Run (from `RulesDotnet/`): `GOCACHE=/tmp/go-build GOMODCACHE=/tmp/go-mod go test -v ./dotnet/gazelle -run TestResolveOut`
Expected: FAIL.

- [ ] **Step 3: Implement `Imports` assembly-name indexing, `effectiveAssemblyName`, `packagePathAssemblyName`, and `Resolve` updates in `RulesDotnet/dotnet/gazelle/resolve.go`**

- Store `targets map[consumerKey]targetAsmInfo` on `Resolver` (`own []string`, `explicitOut string`, `keepOut bool`, `handWritten bool`).
- Only index `csharp_asm_name` / `csharp_asm_ns` when `hasConsumer` or `len(namespaces) > 0` (so synthetic rules without namespaces/srcs like `TestImportsIndexesBinaryNamespaces` stay unaffected, and update `TestImportsIndexesHandWrittenLibraryFromDisk` / `TestImportsRespectsAliasMap` expected specs accordingly).
- In `effectiveAssemblyName(c, ix, key)`:
  - If `ti.keepOut || (ti.handWritten && ti.explicitOut != "")`: return `(ti.explicitOut, ti.explicitOut != "")`.
  - Check `ix.FindRulesByImportWithConfig(c, {Lang: asmNameLanguageName, Imp: strings.ToLower(key.name)}, languageName)`. If `len(matches) <= 1`: return `(key.name, false)`.
  - If `len(ti.own) == 1`: check `nsLower := strings.ToLower(ti.own[0])` has `<= 1` match in `nsCandidateLanguageName` and `0` non-self matches in `asmNameLanguageName`. If unique, return `(ti.own[0], true)`.
  - Otherwise return `(packagePathAssemblyName(key.pkg, key.name), true)`.
- In `Resolve()`:
  - Call `effectiveAssemblyName(c, ix, consumerKey{pkg: from.Pkg, name: from.Name})`. If `needsOut`, `ru.SetAttr("out", asmName)`; else `ru.DelAttr("out")`.
  - For `internals_visible_to`: resolve `input.siblingTests` via `effectiveAssemblyName` (replacing the pre-resolve bare sibling test names when `len(input.siblingTests) > 0`), and resolve cross-package matched consumers via `effectiveAssemblyName`.

- [ ] **Step 4: Run full gazelle test suite (`-count=1`) to verify GREEN**

Run (from `RulesDotnet/`): `GOCACHE=/tmp/go-build GOMODCACHE=/tmp/go-mod go test -count=1 ./dotnet/gazelle/...`
Expected: PASS on all 4 packages.
