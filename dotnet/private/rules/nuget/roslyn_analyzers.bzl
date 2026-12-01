"""Roslyn-version-aware selection of NuGet analyzer assemblies.

NuGet packages may ship multiple compiler-versioned analyzer folders under
`analyzers/dotnet/roslyn<major>.<minor>/<language>/`. MSBuild's
`ResolvePackageAssets` picks the highest Roslyn version folder that is less
than or equal to the active compiler's Roslyn version.

This module maps .NET SDK feature bands (`<major>.<minor>.<band>xx`) to the
Roslyn `(major, minor)` version shipped in that SDK band, and selects the
matching analyzer files at Bazel analysis time.
"""

# Official .NET SDK feature band -> Roslyn (Microsoft.CodeAnalysis) version.
# Each feature band corresponds 1:1 to a Visual Studio / Roslyn minor release.
_SDK_FEATURE_BAND_TO_ROSLYN = {
    (6, 0, 1): (4, 0),
    (6, 0, 2): (4, 1),
    (6, 0, 3): (4, 2),
    (6, 0, 4): (4, 3),
    (7, 0, 1): (4, 4),
    (7, 0, 2): (4, 5),
    (7, 0, 3): (4, 6),
    (7, 0, 4): (4, 7),
    (8, 0, 1): (4, 8),
    (8, 0, 2): (4, 9),
    (8, 0, 3): (4, 10),
    (8, 0, 4): (4, 11),
    (9, 0, 1): (4, 12),
    (9, 0, 2): (4, 13),
    (9, 0, 3): (4, 14),
    (10, 0, 1): (5, 0),
    (10, 0, 2): (5, 1),
    (10, 0, 3): (5, 2),
    (10, 0, 4): (5, 3),
    (11, 0, 1): (5, 12),
}

_ANALYZER_LANGUAGES = {
    "cs": True,
    "fs": True,
    "vb": True,
}

def roslyn_version_for_sdk(sdk_version):
    """Maps a .NET SDK version string to its bundled Roslyn `(major, minor)` tuple.

    Args:
      sdk_version: SDK version string such as `"10.0.401"` or `"10.0.100-rc.1.25451.107"`.

    Returns:
      A `(major, minor)` tuple of ints, or `None` if `sdk_version` is empty or
      not a recognized feature band.
    """
    if not sdk_version:
        return None

    base = sdk_version.split("-", 1)[0]
    parts = base.split(".")
    if len(parts) != 3:
        return None
    if not (parts[0].isdigit() and parts[1].isdigit() and parts[2].isdigit()):
        return None

    major = int(parts[0])
    minor = int(parts[1])
    band = int(parts[2]) // 100

    return _SDK_FEATURE_BAND_TO_ROSLYN.get((major, minor, band))

def parse_roslyn_folder(folder):
    """Parses a `roslyn<major>.<minor>` folder name into an integer tuple.

    Args:
      folder: Folder segment directly under `analyzers/dotnet/`.

    Returns:
      A tuple of ints (e.g. `(4, 10)`) if `folder` is a valid `roslyn<int>.<int>`
      folder name, or `None` otherwise.
    """
    if not folder.startswith("roslyn"):
        return None

    raw = folder[len("roslyn"):]
    if not raw:
        return None

    parts = raw.split(".")
    if len(parts) < 2:
        return None

    parsed = []
    for part in parts:
        if not part.isdigit():
            return None
        parsed.append(int(part))

    return tuple(parsed)

def _extract_roslyn_version_from_path(path):
    """Returns `(is_roslyn_path, version_tuple_or_None)` for an analyzer file path.

    Recognizes paths containing `analyzers/dotnet/<roslyn_dir>/<lang>/<file>`
    regardless of any leading external repository prefix.
    """
    marker = "analyzers/dotnet/"
    idx = path.find(marker)
    if idx == -1:
        return (False, None)

    rel = path[idx + len(marker):]
    parts = rel.split("/")

    # `analyzers/dotnet/<roslyn>/<lang>/<file.dll>` -> 3 segments after marker.
    if len(parts) == 3 and parts[0].startswith("roslyn"):
        version = parse_roslyn_folder(parts[0])
        if version != None and parts[1] in _ANALYZER_LANGUAGES:
            return (True, version)
        return (True, None)

    # `analyzers/dotnet/<roslyn>/<file.dll>` without a language folder is invalid.
    if len(parts) == 2 and parts[0].startswith("roslyn"):
        return (True, None)

    return (False, None)

def select_roslyn_analyzers(files, sdk_version, path_fn = None):
    """Filters analyzer files to the highest Roslyn folder compatible with `sdk_version`.

    Unversioned analyzers (`analyzers/dotnet/<lang>/*.dll` or files outside
    `analyzers/dotnet/roslyn*/`) are always preserved. Among valid
    `analyzers/dotnet/roslyn<major>.<minor>/<lang>/*.dll` buckets:
    - When `sdk_version` maps to a Roslyn version `max_v`, selects the highest
      bucket with `version <= max_v` (or none if all buckets are newer).
    - When `sdk_version` is empty or unrecognized, falls back to the lowest
      valid bucket for compatibility with custom toolchains.

    Args:
      files: List of `File` objects or path strings.
      sdk_version: Active toolchain's `sdk_version` string.
      path_fn: Optional callable `item -> str`. Defaults to `item` for strings
        and `item.path` for `File` objects.

    Returns:
      Filtered list preserving input element types.
    """
    unversioned = []
    by_version = {}

    for item in files:
        if path_fn != None:
            path = path_fn(item)
        elif type(item) == "string":
            path = item
        else:
            path = item.path

        is_roslyn, version = _extract_roslyn_version_from_path(path)
        if not is_roslyn:
            unversioned.append(item)
        elif version != None:
            by_version.setdefault(version, []).append(item)

    if not by_version:
        return unversioned

    max_roslyn = roslyn_version_for_sdk(sdk_version)
    if max_roslyn == None:
        chosen = sorted(by_version.keys())[0]
        return unversioned + by_version[chosen]

    compatible = [v for v in by_version.keys() if v <= max_roslyn]
    if not compatible:
        return unversioned

    chosen = sorted(compatible)[-1]
    return unversioned + by_version[chosen]
