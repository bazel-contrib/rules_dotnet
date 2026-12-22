# Gazelle `dotnet_interceptors_namespaces` Directive Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `# gazelle:dotnet_interceptors_namespaces <ns>[,<ns>...]` to `RulesDotnet/dotnet/gazelle` so Gazelle generates and maintains `interceptors_namespaces` on C# targets.

**Architecture:** Store `interceptorsNamespaces` + `interceptorsNamespacesConfigured` in `dotnetconfig.Config` with child-clone inheritance and replacing semantics (empty clears), register the directive in `configure.go`, and apply it during rule generation and `mergeScalarAttrs` in `generate.go` so existing rules are updated while respecting `# keep` and leaving unconfigured packages untouched.

**Tech Stack:** Go, `bazel-gazelle` (`rule`, `config`, `merger`), `go test`.

**Spec:** `RulesDotnet/docs/superpowers/specs/2026-11-30-gazelle-interceptors-namespaces-design.md`

## Global Constraints

- Pure Go inside `RulesDotnet/dotnet/gazelle`.
- Comma-separated, trimmed, deduplicated, sorted values; child directive replaces parent (empty value clears).
- When unconfigured, existing hand-written `interceptors_namespaces` on disk must NOT be modified or deleted.
- `# keep` on `interceptors_namespaces` in an existing rule must be respected.

## Review Focus

- Child calling `SetInterceptorsNamespaces("")` must clear its own list and keep `configured == true` without mutating the parent's slice → pinned in Task 1.
- Duplicate or whitespace-padded entries (e.g. `"B, A, B, "`) must normalize to sorted `["A", "B"]` → pinned in Task 1.
- Existing rule with hand-written `interceptors_namespaces` in a package where the directive is NOT configured must preserve it → pinned in Task 2.
- Existing rule with `interceptors_namespaces` in a package where a child directive sets `# gazelle:dotnet_interceptors_namespaces` (empty) must have the attribute removed (unless `# keep`) → pinned in Task 2.
- Existing rule with `# keep` on `interceptors_namespaces` must not be overwritten by a directive → pinned in Task 2.

---

### Task 1: Add `dotnet_interceptors_namespaces` to `dotnetconfig` and `configure.go`

**Files:**
- Modify: `RulesDotnet/dotnet/gazelle/dotnetconfig/config.go`
- Modify: `RulesDotnet/dotnet/gazelle/configure.go`
- Test: `RulesDotnet/dotnet/gazelle/dotnetconfig/config_test.go`

**Interfaces:**
- Produces:
  - `dotnetconfig.DotnetInterceptorsNamespaces = "dotnet_interceptors_namespaces"`
  - `(*dotnetconfig.Config).InterceptorsNamespaces() ([]string, bool)`
  - `(*dotnetconfig.Config).SetInterceptorsNamespaces(value string)`

- [ ] **Step 1: Write failing test `TestInterceptorsNamespaces` in `RulesDotnet/dotnet/gazelle/dotnetconfig/config_test.go`**

Assert:
- Unconfigured `New("/repo").InterceptorsNamespaces()` returns `(nil, false)`.
- `SetInterceptorsNamespaces("B.Ns, A.Ns, B.Ns, ")` returns `([]string{"A.Ns", "B.Ns"}, true)`.
- `child := root.NewChild()` inherits `([]string{"A.Ns", "B.Ns"}, true)`.
- `child.SetInterceptorsNamespaces("C.Ns")` replaces child to `([]string{"C.Ns"}, true)` without changing `root`.
- `child2 := root.NewChild(); child2.SetInterceptorsNamespaces("")` returns `(nil, true)` without changing `root`.

- [ ] **Step 2: Run `dotnetconfig` tests to verify RED**

Run (from `RulesDotnet/`): `GOCACHE=/tmp/go-build go test -v ./dotnet/gazelle/dotnetconfig -run TestInterceptorsNamespaces`
Expected: FAIL (`InterceptorsNamespaces` / `SetInterceptorsNamespaces` undefined).

- [ ] **Step 3: Implement in `dotnetconfig/config.go` and wire in `configure.go`**

- Add `DotnetInterceptorsNamespaces = "dotnet_interceptors_namespaces"`, fields `interceptorsNamespaces []string` and `interceptorsNamespacesConfigured bool`, clone in `NewChild()`, `InterceptorsNamespaces()`, and `SetInterceptorsNamespaces(value string)` (split on `,`, trim, skip empty, deduplicate, `sort.Strings`, set `configured = true`).
- Register `dotnetconfig.DotnetInterceptorsNamespaces` in `KnownDirectives()` and handle it in `Configure()` in `configure.go`.

- [ ] **Step 4: Run `dotnetconfig` tests to verify GREEN**

Run (from `RulesDotnet/`): `GOCACHE=/tmp/go-build go test -v ./dotnet/gazelle/dotnetconfig`
Expected: PASS.

---

### Task 2: Emit & Merge `interceptors_namespaces` in `generate.go`

**Files:**
- Modify: `RulesDotnet/dotnet/gazelle/generate.go:38-95`
- Test: `RulesDotnet/dotnet/gazelle/generate_test.go`

**Interfaces:**
- Consumes: `(*dotnetconfig.Config).InterceptorsNamespaces() ([]string, bool)` (from Task 1)
- Produces: `interceptors_namespaces` attribute on generated `csharp_library`, `csharp_binary`, and test rules when configured, and `mergeScalarAttrs` merging into existing rules (including removal on explicit empty value and `# keep` preservation).

- [ ] **Step 1: Write failing test `TestGenerateInterceptorsNamespaces` in `RulesDotnet/dotnet/gazelle/generate_test.go`**

Subtests:
1. `fresh generation sets sorted interceptors_namespaces on library, test, and binary`
2. `explicit directive updates existing rule`
3. `empty child directive clears existing interceptors_namespaces`
4. `unconfigured directive preserves existing hand-written interceptors_namespaces`
5. `keep comment prevents directive from overwriting existing interceptors_namespaces`

- [ ] **Step 2: Run `TestGenerateInterceptorsNamespaces` to verify RED**

Run (from `RulesDotnet/`): `GOCACHE=/tmp/go-build GOMODCACHE=/tmp/go-mod go test -v ./dotnet/gazelle -run TestGenerateInterceptorsNamespaces`
Expected: FAIL.

- [ ] **Step 3: Implement `interceptors_namespaces` handling in `RulesDotnet/dotnet/gazelle/generate.go`**

- In `setNullableAndImplicitUsingsAttrs(r, cfg)` (or renamed/extended `setConfiguredCsharpAttrs(r, cfg)`):
  - If `ns, isConfigured := cfg.InterceptorsNamespaces(); isConfigured`:
    - If `len(ns) > 0`: `r.SetAttr("interceptors_namespaces", ns)`.
    - Always mark `configured["interceptors_namespaces"] = true` so `rule.MergeRules` in `mergeScalarAttrs` updates existing rules (or removes the attr when `ns` is empty, while respecting `# keep`).

- [ ] **Step 4: Run full gazelle test suite to verify GREEN**

Run (from `RulesDotnet/`): `GOCACHE=/tmp/go-build GOMODCACHE=/tmp/go-mod go test -count=1 ./dotnet/gazelle/...`
Expected: PASS on all 4 packages.
