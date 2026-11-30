# Multiple Dependencies in `dotnet_resolve` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Allow `# gazelle:dotnet_resolve <namespace> <label> [<label>...]` to map a C# namespace to multiple Bazel dependencies and emit all of them into `deps`.

**Architecture:** Change `dotnetconfig.Config.resolves` from `map[string]string` to `map[string][]string`, deep-copying slices in `NewChild()` and returning `([]string, bool)` from `ResolveOverride`. Update `gazelle.Resolver.resolveOverride` and `Resolve` to iterate over all returned labels and add each to `deps`.

**Tech Stack:** Go, Bazel (`rules_go`), `bazel-gazelle`.

**Spec:** `docs/superpowers/specs/2026-11-28-dotnet-resolve-multiple-deps-design.md`

## Global Constraints

- Syntax is `# gazelle:dotnet_resolve <namespace> <label> [<label>...]` (whitespace-separated on one line, at least 2 fields).
- Full backward compatibility with existing single-label `dotnet_resolve` directives.
- A later `dotnet_resolve` directive for the same namespace (same file or child directory) replaces the previous label list; labels never accumulate across directives.
- Child configs created via `Config.NewChild()` must never mutate parent configs.
- Emitted `deps` remain deduplicated and deterministically sorted.

## Review Focus

- **Caller mutating slice returned by `ResolveOverride`:** Mutating the returned slice must not corrupt `Config`'s internal map entry (tested in Task 1).
- **Empty or whitespace-only directive values:** `AddResolve("")`, `AddResolve("   ")`, and `AddResolve("MediatR   ")` must return an error without mutating existing overrides (tested in Task 1).
- **Child overriding multi-label parent entry with a single label (and vice versa):** Parent's label slice must stay intact after child overrides the same namespace (tested in Task 1 & Task 2).
- **Duplicate labels in a directive or overlapping with existing `deps`:** `Resolve` must emit each label once, sorted (tested in Task 2).
- **Sub-namespace / `using static` import matching a multi-label parent override:** Importing `MediatR.Pipeline` with `# gazelle:dotnet_resolve MediatR @a//m @a//c` must emit both labels (tested in Task 2).

---

### Task 1: Store and inherit multiple labels per namespace in `dotnetconfig`

**Files:**
- Modify: `dotnet/gazelle/dotnetconfig/config.go:20-23,64,83,97-103,125-139`
- Test: `dotnet/gazelle/dotnetconfig/config_test.go:153-200`

**Interfaces:**
- Consumes: none
- Produces:
  - `func (c *Config) AddResolve(value string) error` — parses `<namespace> <label> [<label>...]` via `strings.Fields`; errors if `len(parts) < 2`; replaces `c.resolves[parts[0]]` with a copy of `parts[1:]`.
  - `func (c *Config) ResolveOverride(namespace string) ([]string, bool)` — returns a defensive copy of the labels slice and `true` if present, or `nil, false`.
  - `func (c *Config) NewChild() *Config` — deep-copies `c.resolves` map and every `[]string` value slice.

- [ ] **Step 1: Update existing tests and add failing tests in `dotnet/gazelle/dotnetconfig/config_test.go`**

Update `TestNewChildInheritsAndIsolates` and `TestAddResolveValidation` for the `([]string, bool)` signature, and add assertions covering:
- Single label (`AddResolve("Acme.Widget @acme//widget")` -> `[]string{"@acme//widget"}`, `true`)
- Multiple labels (`AddResolve("MediatR @nuget.net10.0//mediatr @nuget.net10.0//mediatr.contracts")` -> `[]string{"@nuget.net10.0//mediatr", "@nuget.net10.0//mediatr.contracts"}`, `true`)
- Replacement semantics on same namespace (`AddResolve("MediatR @other//mediatr")` replaces the 2-label list with `[]string{"@other//mediatr"}`)
- Validation errors for `""`, `"   "`, `"justonefield"`, `"MediatR   "` without mutating previously stored overrides
- Child inheriting multi-label override, overriding it with a single label, and verifying parent still has both labels
- Mutating the slice returned by `ResolveOverride` does not mutate the config's stored slice

- [ ] **Step 2: Run `dotnetconfig_test` to verify it fails**

Run (in `RulesDotnet/`): `bazel test //dotnet/gazelle/dotnetconfig:dotnetconfig_test`
Expected: FAIL (compile error due to `ResolveOverride` returning `string` instead of `[]string` and `AddResolve` rejecting `>2` fields).

- [ ] **Step 3: Implement multi-label storage in `dotnet/gazelle/dotnetconfig/config.go`**

1. Update `DotnetResolve` doc comment to `"# gazelle:dotnet_resolve <namespace> <label> [<label>...]"`.
2. Change `Config.resolves` from `map[string]string` to `map[string][]string` (and initialize as `map[string][]string{}` in `New`).
3. In `NewChild()`, allocate a new `map[string][]string` of `len(c.resolves)` and clone each slice (`append([]string(nil), v...)`) instead of shallow `maps.Clone` (drop unused `"maps"` import).
4. In `AddResolve(value string) error`: require `len(parts) >= 2` (else return `fmt.Errorf("expected \"<namespace> <label> [<label>...]\", got %q", value)`) and store `append([]string(nil), parts[1:]...)`.
5. In `ResolveOverride(namespace string) ([]string, bool)`: if present, return `append([]string(nil), labels...), true`; else `nil, false`.

- [ ] **Step 4: Run `dotnetconfig_test` to verify it passes**

Run (in `RulesDotnet/`): `bazel test //dotnet/gazelle/dotnetconfig:dotnetconfig_test`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add dotnet/gazelle/dotnetconfig/config.go dotnet/gazelle/dotnetconfig/config_test.go
git commit -m "feat(gazelle): support multiple labels in dotnetconfig AddResolve"
```

---

### Task 2: Emit all labels from `dotnet_resolve` in `gazelle` resolver

**Files:**
- Modify: `dotnet/gazelle/resolve.go:84-88,140-149`
- Test: `dotnet/gazelle/resolve_test.go:88-101`

**Interfaces:**
- Consumes: `func (c *dotnetconfig.Config) ResolveOverride(namespace string) ([]string, bool)` (from Task 1)
- Produces:
  - `func (r *Resolver) resolveOverride(cfg *dotnetconfig.Config, imp string) ([]string, bool)`

- [ ] **Step 1: Add failing tests in `dotnet/gazelle/resolve_test.go`**

Add tests alongside `TestResolveOverride`:
- `TestResolveOverrideMultipleLabels`:
  - Directive: `# gazelle:dotnet_resolve MediatR @nuget.net10.0//mediatr @nuget.net10.0//mediatr.contracts`
  - Exact import `"MediatR"` produces `deps = ["@nuget.net10.0//mediatr", "@nuget.net10.0//mediatr.contracts"]`.
  - Sub-namespace import `"MediatR.Pipeline"` also produces `deps = ["@nuget.net10.0//mediatr", "@nuget.net10.0//mediatr.contracts"]`.
  - Duplicate labels in the directive or pre-existing in `r.SetAttr("deps", ...)` are deduplicated and sorted.
- `TestResolveOverrideChildReplacesParent`:
  - Root has `# gazelle:dotnet_resolve MediatR @a//mediatr @a//mediatr.contracts`.
  - Child package `src/app` has `# gazelle:dotnet_resolve MediatR @custom//mediatr`.
  - Resolving `"MediatR"` in `src/app` yields `["@custom//mediatr"]`, while resolving in a sibling package `src/other` still yields `["@a//mediatr", "@a//mediatr.contracts"]`.

- [ ] **Step 2: Run `gazelle_test` to verify it fails**

Run (in `RulesDotnet/`): `bazel test //dotnet/gazelle:gazelle_test`
Expected: FAIL (compile error in `resolve.go` because `cfg.ResolveOverride` now returns `([]string, bool)`).

- [ ] **Step 3: Update `resolveOverride` and `Resolve` in `dotnet/gazelle/resolve.go`**

1. Change `resolveOverride(cfg *dotnetconfig.Config, imp string) ([]string, bool)` to return the slice from `cfg.ResolveOverride(ns)` on the first matching namespace/parent prefix.
2. In `Resolve(...)`, iterate over the returned `overrides` slice and insert each label into `deps[override] = true`.

- [ ] **Step 4: Run all Gazelle tests to verify they pass**

Run (in `RulesDotnet/`): `bazel test //dotnet/gazelle/...`
Expected: PASS (all targets in `//dotnet/gazelle/...` green).

- [ ] **Step 5: Commit**

```bash
git add dotnet/gazelle/resolve.go dotnet/gazelle/resolve_test.go
git commit -m "feat(gazelle): emit all labels from multi-dep dotnet_resolve directive"
```
