# Gazelle: `# gazelle:dotnet_interceptors_namespaces` Directive

## Intent & Why

NuGet packages that ship C# interceptor source generators (such as `Microsoft.Extensions.Configuration.Binder.SourceGeneration`) fail compilation with `CS9137` under `rules_dotnet` unless `interceptors_namespaces` is set on the target. Maintaining `interceptors_namespaces` manually across `BUILD.bazel` files violates the Gazelle-driven workflow.

## Goals

- Add `# gazelle:dotnet_interceptors_namespaces <ns>[,<ns>...]` directive to `RulesDotnet/dotnet/gazelle`.
- Inherit configured namespaces down the directory tree; a child directive replaces the parent's list (an empty directive value clears the list).
- Emit `interceptors_namespaces` (sorted, deduplicated) on generated C# rules (`csharp_library`, `csharp_binary`, and test rules) when configured.
- Update existing rules in `BUILD.bazel` via `mergeScalarAttrs` when configured (respecting `# keep`), while leaving hand-written `interceptors_namespaces` untouched when the directive is unconfigured.

## Non-Goals & Anti-Goals

- **Non-goal:** Automatic detection of interceptor namespaces from NuGet `deps`.
- **Anti-goal:** Deleting hand-written `interceptors_namespaces` in packages where the directive is not configured.

## Constraints

- Pure Go inside `RulesDotnet/dotnet/gazelle`, matching existing `dotnet_target_frameworks` (comma-separated, replacing) and `dotnet_nullable`/`dotnet_implicit_usings` (configured flag + `mergeScalarAttrs`) conventions.

## Approaches Considered

1. **Approach A (Chosen): Comma-separated replacing directive + `mergeScalarAttrs`**
   - Non-breaking when unconfigured; updates existing targets (and clears attribute when explicitly set to empty) while respecting `# keep`.
2. **Approach B: `interceptors_namespaces` in `MergeableAttrs`**
   - Rejected because it would wipe manually maintained `interceptors_namespaces` (without `# keep`) in packages where the directive is unused.

## Design Details

- **`dotnetconfig/config.go`:**
  - Add `DotnetInterceptorsNamespaces = "dotnet_interceptors_namespaces"`.
  - Add `interceptorsNamespaces []string` and `interceptorsNamespacesConfigured bool` to `Config` (cloned in `NewChild()`).
  - Add `InterceptorsNamespaces() ([]string, bool)` and `SetInterceptorsNamespaces(value string)` (splits on `,`, trims whitespace, deduplicates, sorts, sets `configured = true`).
- **`configure.go`:**
  - Register `DotnetInterceptorsNamespaces` in `KnownDirectives()` and handle it in `Configure()` via `cfg.SetInterceptorsNamespaces(d.Value)`.
- **`generate.go`:**
  - In `setNullableAndImplicitUsingsAttrs` (or a sibling helper called for library, test, and binary rules and `mergeScalarAttrs`): when `ns, configured := cfg.InterceptorsNamespaces(); configured`, set `interceptors_namespaces` if `len(ns) > 0` and mark `"interceptors_namespaces": true` in the `mergeable` map passed to `rule.MergeRules` (so an explicit empty directive removes the existing attribute unless `# keep` is present, and a non-empty directive updates it).
