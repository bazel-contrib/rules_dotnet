# Multiple dependencies in `dotnet_resolve` directive

## Intent & Why
Under `rules_dotnet`'s default `strict_deps = True`, a single C# namespace can require multiple compile-time Bazel dependencies (for example, `using MediatR;` requires both `@nuget.net10.0//mediatr` and `@nuget.net10.0//mediatr.contracts` due to `[TypeForwardedTo]`). Today `# gazelle:dotnet_resolve` only accepts a single label per namespace.

## Goals, Non-Goals, Anti-Goals
- **Goals:**
  - Allow `# gazelle:dotnet_resolve <namespace> <label> [<label>...]` with one or more space-separated Bazel labels on a single line.
  - Emit all mapped labels into `deps` whenever an import matches the namespace (exact match or enclosing parent namespace).
  - Preserve full backward compatibility with existing single-label `dotnet_resolve` directives.
- **Non-Goals:**
  - Accumulating labels across repeated `# gazelle:dotnet_resolve` directives for the same namespace.
  - Automatic detection of `[TypeForwardedTo]` assemblies from NuGet packages.
- **Anti-Goals:**
  - Silently mutating parent directory configs when a child directory overrides `dotnet_resolve`.
  - Breaking deterministic sorting or deduplication of `deps`.

## Constraints
- Directive parsing splits on whitespace (`strings.Fields`), so a directive must have at least 2 fields (`<namespace>` and at least one `<label>`).
- Child configs created via `Config.NewChild()` must deep-copy the `resolves` map and its slices so child mutations cannot leak into parents.
- A later `dotnet_resolve` directive for the same namespace (in the same file or a child directory) replaces the previous label list.

## Approaches Considered
1. **Approach A (Chosen): Change `resolves` to `map[string][]string` and update `ResolveOverride` to return `([]string, bool)`.**
   - Clean, minimal change with no duplicate API. Changes `Config.ResolveOverride`'s return signature, which only has one caller (`dotnet/gazelle/resolve.go`).
2. **Approach B: Keep `ResolveOverride() (string, bool)` and add `ResolveOverrides() ([]string, bool)`.**
   - Avoids a Go API signature change in `dotnetconfig`, but leaves behind a confusing, unused method that silently drops extra labels.

**Decision:** Approach A, because `dotnetconfig` is an internal package for the Gazelle extension and a single clean API avoids dead code.

## Decided Details
- **Syntax:** `# gazelle:dotnet_resolve <namespace> <label1> [<label2> ...]`
- **Resolution:** Matching an import (exact or parent namespace) adds every configured label to the target's `deps` set (which `Resolve` already deduplicates and sorts).
- **Override semantics:** Last directive wins; a child directory's directive for the same namespace replaces the parent's labels.

## Left to the Builder
- Exact error message wording for `AddResolve` when `len(parts) < 2` (e.g., `expected "<namespace> <label> [<label>...]"`) and updating doc comments in `config.go` / `configure.go` if needed.
- Unit test structure in `dotnetconfig/config_test.go` and `resolve_test.go` covering multi-label directives, single-label compatibility, validation errors, parent-namespace matching, and parent/child isolation.
