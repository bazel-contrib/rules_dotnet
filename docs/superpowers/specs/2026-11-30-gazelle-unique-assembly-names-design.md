# Gazelle: Collision-Driven Unique C# Assembly Names (`out`)

## Intent & Why

In .NET / `rules_dotnet`, every `csharp_library`, `csharp_binary`, and `csharp_*_test` compiles to `<assembly_name>.dll` where `assembly_name = target_name if out == "" else out`. Because Gazelle names targets after their directory basename (`models`, `extensions`, `configuration`, `middleware`), two targets in different packages (such as `//common/Agrifirm.Common/Models:models` and `//common/Agrifirm.Common/DataReplication/Models:models`) both produce `models.dll`, causing compilation failures (`CS0246`) and runtime output collisions when referenced together.

## Goals

- Emit **no** `out` attribute when a target's default assembly name (`name`) is unique across the workspace (zero boilerplate).
- When two or more C# targets in the workspace collide on their default assembly name (case-insensitively, matching .NET and macOS/Windows filesystems), automatically set a unique `out` attribute during `Resolve()`:
  1. **Namespace-first:** use the target's single declared C# namespace (e.g. `Agrifirm.Common.DataReplication.Models`) when it has exactly one namespace and that name does not itself collide with any other target.
  2. **Package-path fallback:** when a colliding target has 0 or multiple namespaces, or its single namespace also collides with another target (e.g. split targets in the same namespace or a sibling test), fall back to a deterministic dot-joined Bazel package path (`pkg` with `/` → `.`, plus `.name` when the last path segment differs case-insensitively from `name`).
- Be 100% **idempotent** across repeated `gazelle` runs (never oscillate between adding and removing `out`).
- Keep `internals_visible_to` (both cross-package consumers and sibling tests) automatically in sync with the computed `out` assembly name.
- Respect `# keep` on `out` (via `"out": true` in `ResolveAttrs`).

## Non-Goals & Anti-Goals

- **Non-goal:** Changing `rules_dotnet`'s default `assembly_name` in `csharp_assembly.bzl`.
- **Non-goal:** Emitting `out` on non-colliding targets.
- **Anti-goal:** Oscillating `out` on consecutive Gazelle runs (adding `out` on run 1, seeing no collision on run 2 and deleting it).

## Approaches Considered

1. **Approach A (Chosen): Collision-only `out` in Gazelle (namespace-first, package-path fallback)**
   - Minimal boilerplate (only colliding targets get `out`), clean .NET namespace names by default, guaranteed unique fallback via Bazel package path.
   - Trade-off: adding a second same-named directory elsewhere in the repo later will cause the existing directory's target to gain `out` on the next Gazelle run.
2. **Approach B: Always emit namespace-based `out` on every C# target**
   - Rejected because it adds `out = "..."` boilerplate to every `BUILD.bazel` even when no collision exists.

## Design Details

- **`constants.go` & `lang.go`:**
  - Add `asmNameLanguageName = "csharp_asm_name"` and `nsCandidateLanguageName = "csharp_asm_ns"` for `RuleIndex` collision lookups.
  - Add `"out": true` to `csharpKindInfo.ResolveAttrs` in `lang.go`.
- **`resolve.go` (`Imports`):**
  - For every C# rule (`isCsharpKind(kind)`), record its metadata (`own`, `pkg`, `name`, `keepOut`) in `r.targets[consumerKey{pkg, name}]`.
  - Always index `strings.ToLower(ru.Name())` under `asmNameLanguageName` (guarantees idempotency across runs: once `out` is written on run 1, run 2 still detects the same default-name collision).
  - When a rule has a single declared namespace (`len(own) == 1`), index `strings.ToLower(own[0])` under `nsCandidateLanguageName` so namespace collisions are also detected in O(1).
- **`resolve.go` (`effectiveAssemblyName` & `Resolve`):**
  - `effectiveAssemblyName(c, ix, key) (asmName string, needsOut bool)`:
    - If the target has a `# keep` `out` (or is hand-written with explicit `out`), preserve it.
    - Query `asmNameLanguageName` for `strings.ToLower(key.name)`. If ≤ 1 rule matches, return `(key.name, false)`.
    - Otherwise (collision): if `len(own) == 1` and `strings.ToLower(own[0])` has ≤ 1 match across `nsCandidateLanguageName` and 0 matches in `asmNameLanguageName` (excluding self), return `(own[0], true)`.
    - Otherwise return `(packagePathAssemblyName(key.pkg, key.name), true)`.
  - In `Resolve()`:
    - Compute `(asmName, needsOut)` for `from`. If `needsOut`, `ru.SetAttr("out", asmName)`; else `ru.DelAttr("out")` (letting `PostResolve` remove stale `out` unless `# keep`).
    - When populating `internals_visible_to` (for both cross-package consumers and sibling tests passed via `resolveInput.siblingTests`), resolve each consumer's assembly name via `effectiveAssemblyName` so `internals_visible_to` always matches `out`.
