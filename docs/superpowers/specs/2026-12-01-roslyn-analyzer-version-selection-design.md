# Roslyn-versiebewuste analyzerselectie in `rules_dotnet`

## Intent en achtergrond

NuGet-packages zoals `Microsoft.Extensions.Logging.Abstractions` leveren meerdere Roslyn-versiespecifieke analyzer/source-generator-mappen mee (`analyzers/dotnet/roslyn3.11/cs/`, `roslyn4.0/cs/`, `roslyn4.4/cs/`). Vandaag kiest `nuget_archive.bzl` tijdens repository fetch de **laagste** versie (`roslyn3.11`), omdat de actieve SDK-versie op dat moment onbekend is. Daardoor draaien op moderne SDKs (zoals .NET 10 / Roslyn 5.x) verouderde generators die C# 10+ syntax zoals file-scoped namespaces niet begrijpen (met `CS0759`/`CS8795` als gevolg).

MSBuild's `ResolvePackageAssets` kiest daarentegen altijd de **hoogste** `roslyn<major>.<minor>`-map die kleiner of gelijk is aan de Roslyn-versie van de gebruikte compiler.

## Doelen, non-doelen en anti-doelen

- **Doelen:**
  - Selecteer per taal (`cs`, `fs`, `vb`) en per NuGet-package op analysis time de hoogste `analyzers/dotnet/roslyn<major>.<minor>/<lang>/`-map met versie `<= roslyn_version(sdk_version)`, naast eventuele ongeversioneerde `analyzers/dotnet/<lang>/`- en `analyzers/dotnet/`-analyzers.
  - Ondersteun alle ondersteunde .NET SDK feature bands (`6.0.1xx` t/m `10.0.4xx`) en meerdere toolchains in één workspace, zonder SDK-re-fetch of extra subprocessen.
- **Non-doelen:**
  - Aanpassen van `repositories.bzl`, `toolchain.bzl`, of regenereren van `versions.bzl`.
  - Wijzigen van niet-Roslyn-geversioneerde analyzer-conventies of `analyzers/dotnet/<assembly>.dll`.
- **Anti-doelen:**
  - Een nieuwe `roslyn*`-analyzer laden op een oudere SDK die hem niet ondersteunt (zou `csc` laten crashen).
  - Subprocessen draaien tijdens repository fetch.

## Constraints

- `nuget_archive` draait tijdens repository fetch en kent de actieve toolchain niet.
- `import_library` in `imports.bzl` heeft al toegang tot `get_toolchain(ctx).dotnetinfo.sdk_version`.

## Overwogen aanpakken

1. **Aanpak A — Roslyn-versie uitlezen uit de SDK (`csc.deps.json` / `csc -version`) + selectie op analysis time:**
   - Vereist aanpassingen aan `repositories.bzl` en `toolchain.bzl` (waardoor alle SDK-repos opnieuw opgehaald worden).
2. **Aanpak B — Roslyn-versie afleiden uit `sdk_version` via een feature-band-mappingtabel + selectie op analysis time in `imports.bzl` (gekozen):**
   - `DotnetToolchainInfo` bevat `sdk_version` al, dus `repositories.bzl` en `toolchain.bzl` blijven onaangeroerd.
   - Een pure Starlark-helper (`dotnet/private/rules/nuget/roslyn_analyzers.bzl`) mapt de SDK feature band (`<major>.<minor>.<band>xx`) 1-op-1 naar de meegeleverde Roslyn-versie (`6.0.1xx`→`4.0` t/m `10.0.4xx`→`5.3`).
   - `nuget_archive.bzl` bewaart alle `analyzers/dotnet/roslyn<v>/<lang>/*.dll` in de `analyzers_<lang>`-filegroup; `imports.bzl` filtert ze op analysis time op basis van `sdk_version`.
   - *Afweging:* Geen wijzigingen in SDK-fetch of toolchain-providers, 100% pure Starlark, eenvoudig unit-testbaar; de tabel heeft per nieuwe .NET SDK feature band één extra regel nodig.
3. **Aanpak C — `highest` kiezen in `nuget_archive.bzl`:**
   - Breekt op oudere SDKs met nieuwere NuGet-packages.

## Besloten onderdelen van het ontwerp

- **Feature-band mapping (`dotnet/private/rules/nuget/roslyn_analyzers.bzl`):**
  - Mapt alle 19 feature bands uit `versions.bzl`:
    - `6.0.1xx`..`6.0.4xx` → `(4, 0)`..`(4, 3)`
    - `7.0.1xx`..`7.0.4xx` → `(4, 4)`..`(4, 7)`
    - `8.0.1xx`..`8.0.4xx` → `(4, 8)`..`(4, 11)`
    - `9.0.1xx`..`9.0.3xx` → `(4, 12)`..`(4, 14)`
    - `10.0.1xx`..`10.0.4xx` → `(5, 0)`..`(5, 3)`
  - Bij een onbekende/lege `sdk_version` (bv. custom toolchain) valt de selectie veilig terug op de **laagste** geldige `roslyn*`-versie (behoudt bestaande compatibiliteit).
- **NuGet-archief (`nuget_archive.bzl`):**
  - Alle `analyzers/dotnet/roslyn<v>/<lang>/*.dll` (met geldig `roslyn<int>.<int>`-segment en geldige taalmap `cs`/`fs`/`vb`) worden opgenomen in `groups["analyzers"]["dotnet/<lang>"]`. De oude fetch-time `lowest`-selectie in `_resolve_roslyn_analyzers` vervalt.
- **Analysis-time selectie (`imports.bzl`):**
  - `select_roslyn_analyzers(files, sdk_version)` filtert `ctx.files.analyzers_csharp`, `analyzers_fsharp` en `analyzers_vb`:
    - Bestanden buiten `analyzers/dotnet/roslyn*/<lang>/` blijven altijd behouden.
    - Onder `analyzers/dotnet/roslyn<v>/<lang>/` wordt de **hoogste** versie `v <= roslyn_version(sdk_version)` gekozen en gaan alle DLLs uit die map mee. Als geen versie `<= roslyn_version` bestaat, worden geen `roslyn*`-DLLs meegenomen.

## Wat nog open is voor de implementatie

- Bijwerken en uitbreiden van de unit tests in `dotnet/private/tests/nuget_resolution/tests.bzl` voor zowel de nieuwe `nuget_archive`-groepering als `select_roslyn_analyzers` (verschillende SDK-versies, multi-digit versies `4.9` vs `4.10` vs `10.0`, geen compatibele versie, onbekende `sdk_version`-fallback).
