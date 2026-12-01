"""Every NuGet resolution test.

A test is one declaration: the files a package ships, the framework and runtime
identifier to build at, and what should come out. Each one carries its own
layout and gets its own package in the fixture repository, so nothing has to be
published to add a case.

Everything that turns these into targets lives in `internal/`.
"""

load("//dotnet/private/tests/nuget_resolution/internal:declaration.bzl", "nuget_resolution_test")

TESTS = [
    nuget_resolution_test(
        name = "a_rid_assembly_replaces_the_lib_group_on_linux",
        files = [
            "lib/netstandard2.0/A.dll",
            "ref/netstandard2.0/A.dll",
            "ref/netcoreapp3.0/A.dll",
            "runtimes/unix/lib/netcoreapp2.1/A.dll",
            "runtimes/win/lib/netcoreapp2.1/A.dll",
        ],
        target_framework = "net6.0",
        runtime_identifier = "linux-x64",
        # The compile group and the runtime group are resolved independently:
        # one lands on the netcoreapp3.0 reference assembly, the other on the
        # unix specific implementation.
        expected_libs = ["runtimes/unix/lib/netcoreapp2.1/A.dll"],
        expected_refs = ["ref/netcoreapp3.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_rid_assembly_replaces_the_lib_group_on_windows",
        files = [
            "lib/netstandard2.0/A.dll",
            "ref/netstandard2.0/A.dll",
            "ref/netcoreapp3.0/A.dll",
            "runtimes/unix/lib/netcoreapp2.1/A.dll",
            "runtimes/win/lib/netcoreapp2.1/A.dll",
        ],
        target_framework = "net6.0",
        runtime_identifier = "win-x64",
        expected_libs = ["runtimes/win/lib/netcoreapp2.1/A.dll"],
        expected_refs = ["ref/netcoreapp3.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "the_lib_group_stands_when_no_rid_assembly_fits_the_framework",
        files = [
            "lib/netstandard2.0/A.dll",
            "ref/netstandard2.0/A.dll",
            "runtimes/unix/lib/netcoreapp2.1/A.dll",
            "runtimes/win/lib/netcoreapp2.1/A.dll",
        ],
        # Nothing under `runtimes` is consumable from netstandard2.1, so the
        # portable assembly is what is left.
        target_framework = "netstandard2.1",
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["ref/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "an_older_rid_assembly_still_replaces_a_newer_lib_one",
        files = [
            "lib/netstandard2.0/A.dll",
            "ref/netstandard2.0/A.dll",
            "runtimes/win/lib/netstandard1.3/A.dll",
        ],
        target_framework = "netstandard2.1",
        runtime_identifier = "win-x64",
        expected_libs = ["runtimes/win/lib/netstandard1.3/A.dll"],
        expected_refs = ["ref/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_mixed_case_framework_folder_is_matched",
        # `HtmlAgilityPack` ships `lib/Net45`. NuGet matches folder names case
        # insensitively and a case sensitive lookup drops it.
        files = [
            "lib/Net45/A.dll",
            "lib/netstandard2.0/A.dll",
        ],
        target_framework = "net472",
        expected_libs = ["lib/Net45/A.dll"],
        expected_refs = ["lib/Net45/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_mixed_case_folder_does_not_shadow_a_nearer_one",
        files = [
            "lib/Net45/A.dll",
            "lib/netstandard2.0/A.dll",
        ],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_rid_placeholder_brings_nothing_on_its_own_rid",
        # `_._` says the package brings nothing on that RID, which is not the
        # same as saying nothing about it.
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/win/lib/netstandard2.0/_._",
        ],
        runtime_identifier = "win-x64",
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_rid_placeholder_does_not_apply_off_its_rid",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/win/lib/netstandard2.0/_._",
        ],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "the_ref_folder_beats_a_nearer_lib_folder",
        files = [
            "ref/netstandard2.0/A.dll",
            "lib/net8.0/A.dll",
            "lib/netstandard2.0/A.dll",
        ],
        expected_libs = ["lib/net8.0/A.dll"],
        expected_refs = ["ref/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "the_ref_folder_is_used_when_it_fits",
        files = [
            "ref/net8.0/R.dll",
            "lib/net8.0/M.dll",
            "lib/netstandard2.0/A.dll",
        ],
        expected_libs = ["lib/net8.0/M.dll"],
        expected_refs = ["ref/net8.0/R.dll"],
    ),
    nuget_resolution_test(
        name = "the_ref_folder_falls_back_to_lib_when_nothing_fits",
        files = [
            "ref/net8.0/R.dll",
            "lib/net8.0/M.dll",
            "lib/netstandard2.0/A.dll",
        ],
        # `ref` is preferred as a group, but net6.0 cannot use the only entry
        # in it, so the compile group comes from `lib` after all.
        target_framework = "net6.0",
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "an_architecture_qualified_rid_beats_a_libc_qualified_one",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/linux-musl/lib/netstandard2.0/Musl.dll",
            "runtimes/linux-x64/lib/netstandard2.0/LinuxX64.dll",
        ],
        # Neither RID is a specialisation of the other and both apply here.
        runtime_identifier = "linux-musl-x64",
        expected_libs = ["runtimes/linux-x64/lib/netstandard2.0/LinuxX64.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "an_architecture_qualified_rid_beats_an_os_qualified_one",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/unix-x64/lib/netstandard2.0/UnixX64.dll",
            "runtimes/linux/lib/netstandard2.0/Linux.dll",
        ],
        expected_libs = ["runtimes/unix-x64/lib/netstandard2.0/UnixX64.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "the_most_specific_rid_wins_where_it_applies",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/win/lib/netstandard2.0/Win.dll",
            "runtimes/win-x64/lib/netstandard2.0/WinX64.dll",
        ],
        runtime_identifier = "win-x64",
        expected_libs = ["runtimes/win-x64/lib/netstandard2.0/WinX64.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_less_specific_rid_covers_the_rest",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/win/lib/netstandard2.0/Win.dll",
            "runtimes/win-x64/lib/netstandard2.0/WinX64.dll",
        ],
        runtime_identifier = "win-arm64",
        expected_libs = ["runtimes/win/lib/netstandard2.0/Win.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "the_nearest_runtimes_framework_is_chosen_before_the_rid",
        # `win` ships net8.0 and `win-x64` ships netstandard2.0, so the
        # framework and the RID pull in opposite directions. The framework wins.
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/win/lib/net8.0/Win80.dll",
            "runtimes/win-x64/lib/netstandard2.0/WinX64.dll",
        ],
        runtime_identifier = "win-x64",
        expected_libs = ["runtimes/win/lib/net8.0/Win80.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "the_search_continues_when_the_nearest_runtimes_framework_is_too_new",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/win/lib/net8.0/Win80.dll",
            "runtimes/win-x64/lib/netstandard2.0/WinX64.dll",
        ],
        target_framework = "net6.0",
        runtime_identifier = "win-x64",
        expected_libs = ["runtimes/win-x64/lib/netstandard2.0/WinX64.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_package_of_only_rid_assemblies_resolves_on_a_covered_platform",
        # `Microsoft.Management.Infrastructure.Runtime.Unix` is shaped like
        # this: RID specific assemblies and nothing portable to fall back on.
        files = ["runtimes/unix/lib/netstandard1.6/Unix.dll"],
        expected_libs = ["runtimes/unix/lib/netstandard1.6/Unix.dll"],
    ),
    nuget_resolution_test(
        name = "a_package_of_only_rid_assemblies_brings_nothing_elsewhere",
        files = ["runtimes/unix/lib/netstandard1.6/Unix.dll"],
        runtime_identifier = "win-x64",
    ),
    nuget_resolution_test(
        name = "rid_assemblies_split_across_platforms_resolve_on_a_covered_one",
        files = [
            "runtimes/linux/lib/netstandard1.6/Linux.dll",
            "runtimes/osx/lib/netstandard1.6/Osx.dll",
        ],
        expected_libs = ["runtimes/linux/lib/netstandard1.6/Linux.dll"],
    ),
    nuget_resolution_test(
        name = "rid_assemblies_split_across_platforms_bring_nothing_elsewhere",
        files = [
            "runtimes/linux/lib/netstandard1.6/Linux.dll",
            "runtimes/osx/lib/netstandard1.6/Osx.dll",
        ],
        runtime_identifier = "win-x64",
    ),
    nuget_resolution_test(
        name = "build_reference_assemblies_add_to_the_packages_own",
        # What `NETStandard.Library` ships. The SDK adds these alongside a
        # package's own assemblies rather than in place of them.
        files = [
            "lib/netstandard2.0/A.dll",
            "build/net8.0/ref/R.dll",
        ],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["build/net8.0/ref/R.dll", "lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "msbuild_only_frameworks_do_not_shadow_a_compatible_lib",
        # What `Microsoft.Bcl.AsyncInterfaces` ships. The `netcoreapp2.0`
        # targets only warn, and NuGet still compiles against the
        # `netstandard2.1` assembly.
        files = [
            "buildTransitive/net461/fixture.msbuild_only_frameworks_do_not_shadow_a_compatible_lib.targets",
            "buildTransitive/netcoreapp2.0/fixture.msbuild_only_frameworks_do_not_shadow_a_compatible_lib.targets",
            "lib/net462/A.dll",
            "lib/netstandard2.0/A.dll",
            "lib/netstandard2.1/A.dll",
        ],
        expected_libs = ["lib/netstandard2.1/A.dll"],
        expected_refs = ["lib/netstandard2.1/A.dll"],
    ),
    nuget_resolution_test(
        name = "msbuild_only_frameworks_do_not_shadow_a_compatible_lib_on_net_framework",
        files = [
            "buildTransitive/net461/fixture.msbuild_only_frameworks_do_not_shadow_a_compatible_lib_on_net_framework.targets",
            "buildTransitive/netcoreapp2.0/fixture.msbuild_only_frameworks_do_not_shadow_a_compatible_lib_on_net_framework.targets",
            "lib/net462/A.dll",
            "lib/netstandard2.0/A.dll",
            "lib/netstandard2.1/A.dll",
        ],
        target_framework = "net461",
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "an_msbuild_only_framework_does_not_shadow_a_lib_it_cannot_consume_itself",
        # `netcoreapp2.0` cannot consume `netstandard2.1`, but net8.0 can, and
        # NuGet picks the `lib` folder without looking at `build`.
        files = [
            "buildTransitive/netcoreapp2.0/fixture.an_msbuild_only_framework_does_not_shadow_a_lib_it_cannot_consume_itself.targets",
            "lib/netstandard2.1/A.dll",
        ],
        expected_libs = ["lib/netstandard2.1/A.dll"],
        expected_refs = ["lib/netstandard2.1/A.dll"],
    ),
    nuget_resolution_test(
        name = "an_msbuild_only_net_framework_does_not_shadow_a_netstandard_lib",
        files = [
            "build/net45/fixture.an_msbuild_only_net_framework_does_not_shadow_a_netstandard_lib.targets",
            "lib/netstandard2.0/A.dll",
        ],
        target_framework = "net472",
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_netstandard_lib_still_serves_frameworks_below_the_newest_lib",
        # What `Microsoft.Extensions.*` 10.x ships. On net6.0 NuGet compiles
        # against `netstandard2.0`; the `netcoreapp2.0` targets only add an
        # "unsupported framework" warning, which is not run here.
        files = [
            "buildTransitive/net461/fixture.a_netstandard_lib_still_serves_frameworks_below_the_newest_lib.targets",
            "buildTransitive/net462/_._",
            "buildTransitive/net8.0/_._",
            "buildTransitive/netcoreapp2.0/fixture.a_netstandard_lib_still_serves_frameworks_below_the_newest_lib.targets",
            "lib/net462/A.dll",
            "lib/net8.0/A.dll",
            "lib/netstandard2.0/A.dll",
        ],
        target_framework = "net6.0",
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "msbuild_only_frameworks_still_make_a_package_compatible",
        files = [
            "build/netcoreapp2.0/fixture.msbuild_only_frameworks_still_make_a_package_compatible.targets",
            "lib/net462/A.dll",
        ],
    ),
    nuget_resolution_test(
        name = "an_msbuild_only_framework_brings_nothing_where_no_lib_fits",
        files = [
            "buildTransitive/netcoreapp2.0/fixture.an_msbuild_only_framework_brings_nothing_where_no_lib_fits.targets",
            "lib/netstandard2.1/A.dll",
        ],
        target_framework = "netcoreapp2.2",
    ),
    nuget_resolution_test(
        name = "an_msbuild_only_framework_does_not_cover_older_frameworks",
        files = [
            "buildTransitive/netcoreapp2.0/fixture.an_msbuild_only_framework_does_not_cover_older_frameworks.targets",
            "lib/netstandard2.1/A.dll",
        ],
        target_framework = "netcoreapp1.0",
        expect_incompatible = True,
    ),
    nuget_resolution_test(
        name = "msbuild_only_frameworks_do_not_make_a_ref_only_package_compatible",
        # NuGet calls this compatible with nothing to reference, but the MSBuild
        # assets that would make it usable are never run here, so it stays an
        # error instead of a build that is silently missing the assembly.
        files = [
            "build/net6.0/fixture.msbuild_only_frameworks_do_not_make_a_ref_only_package_compatible.targets",
            "ref/net8.0/A.dll",
        ],
        target_framework = "net6.0",
        expect_incompatible = True,
    ),
    nuget_resolution_test(
        name = "analyzers_are_split_by_language",
        files = [
            "lib/netstandard2.0/A.dll",
            "analyzers/dotnet/Any.dll",
            "analyzers/dotnet/cs/Csharp.dll",
            "analyzers/dotnet/fs/Fsharp.dll",
            "analyzers/dotnet/vb/Vb.dll",
        ],
        expected_analyzers = ["analyzers/dotnet/Any.dll"],
        expected_analyzers_csharp = ["analyzers/dotnet/cs/Csharp.dll"],
        expected_analyzers_fsharp = ["analyzers/dotnet/fs/Fsharp.dll"],
        expected_analyzers_vb = ["analyzers/dotnet/vb/Vb.dll"],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "the_highest_compatible_roslyn_analyzers_are_used_whole",
        # An analyzer folder can be qualified by the Roslyn it was built
        # against. The highest folder compatible with the active SDK's Roslyn
        # compiler is chosen, and all of its assemblies are needed.
        files = [
            "lib/netstandard2.0/A.dll",
            "analyzers/dotnet/roslyn3.8/cs/One.dll",
            "analyzers/dotnet/roslyn3.8/cs/Two.dll",
            "analyzers/dotnet/roslyn4.0/cs/One.dll",
            "analyzers/dotnet/roslyn4.0/cs/Two.dll",
        ],
        expected_analyzers_csharp = [
            "analyzers/dotnet/roslyn4.0/cs/One.dll",
            "analyzers/dotnet/roslyn4.0/cs/Two.dll",
        ],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "roslyn_folders_are_ordered_by_version_not_by_name",
        # `roslyn99.0` is newer than any current SDK and must be skipped, while
        # `roslyn3.10` sorts before `roslyn3.9` as a string yet is the higher
        # compatible version across every supported .NET SDK (6.0+ / Roslyn 4.0+).
        files = [
            "lib/netstandard2.0/A.dll",
            "analyzers/dotnet/roslyn99.0/cs/NinetyNine.dll",
            "analyzers/dotnet/roslyn3.10/cs/ThreeTen.dll",
            "analyzers/dotnet/roslyn3.9/cs/ThreeNine.dll",
        ],
        expected_analyzers_csharp = ["analyzers/dotnet/roslyn3.10/cs/ThreeTen.dll"],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_roslyn_folder_naming_no_language_brings_no_analyzers",
        # `analyzers/dotnet/<roslyn version>/<assembly>.dll` has the shape of a
        # language qualified path without naming a language.
        files = [
            "lib/netstandard2.0/A.dll",
            "analyzers/dotnet/roslyn4.0/A.dll",
        ],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "type_providers_are_referenced_and_shipped",
        # F# design time components live outside `lib` and the compiler loads
        # them, so they belong to both groups.
        files = [
            "lib/netstandard2.0/A.dll",
            "typeproviders/fsharp41/netstandard2.0/TP.dll",
        ],
        expected_libs = [
            "lib/netstandard2.0/A.dll",
            "typeproviders/fsharp41/netstandard2.0/TP.dll",
        ],
        expected_refs = [
            "lib/netstandard2.0/A.dll",
            "typeproviders/fsharp41/netstandard2.0/TP.dll",
        ],
    ),
    nuget_resolution_test(
        name = "satellite_assemblies_are_their_own_group",
        files = [
            "lib/netstandard2.0/A.dll",
            "lib/netstandard2.0/de/A.resources.dll",
            "lib/netstandard2.0/it/A.resources.dll",
        ],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
        expected_resource_assemblies = [
            "lib/netstandard2.0/de/A.resources.dll",
            "lib/netstandard2.0/it/A.resources.dll",
        ],
    ),
    nuget_resolution_test(
        name = "a_dll_in_a_subfolder_of_the_framework_folder_is_not_an_assembly",
        # Microsoft.TestPlatform.TestHost ships native Windows DLLs beside its
        # assemblies. Referencing them fails the compile with CS0009.
        files = [
            "lib/net8.0/testhost.dll",
            "lib/net8.0/x64/msdia140.dll",
            "lib/net8.0/x86/msdia140.dll",
        ],
        target_framework = "net8.0",
        expected_libs = ["lib/net8.0/testhost.dll"],
        expected_refs = ["lib/net8.0/testhost.dll"],
    ),
    nuget_resolution_test(
        name = "a_dll_in_a_subfolder_of_a_rid_framework_folder_is_not_an_assembly",
        files = [
            "lib/net8.0/A.dll",
            "runtimes/win-x64/lib/net8.0/A.dll",
            "runtimes/win-x64/lib/net8.0/x64/msdia140.dll",
        ],
        target_framework = "net8.0",
        runtime_identifier = "win-x64",
        expected_libs = ["runtimes/win-x64/lib/net8.0/A.dll"],
        expected_refs = ["lib/net8.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_dll_in_a_subfolder_of_the_ref_framework_folder_is_not_an_assembly",
        files = [
            "lib/net8.0/A.dll",
            "ref/net8.0/A.dll",
            "ref/net8.0/x64/native.dll",
        ],
        target_framework = "net8.0",
        expected_libs = ["lib/net8.0/A.dll"],
        expected_refs = ["ref/net8.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_satellite_assembly_sits_exactly_one_folder_below_the_framework_folder",
        # Only `de` is a locale folder. A resources DLL directly in the framework
        # folder is an ordinary assembly, and one two folders down is neither.
        files = [
            "lib/net8.0/A.dll",
            "lib/net8.0/B.resources.dll",
            "lib/net8.0/de/A.resources.dll",
            "lib/net8.0/x64/de/A.resources.dll",
            "lib/net8.0/x64/native.dll",
        ],
        target_framework = "net8.0",
        expected_libs = [
            "lib/net8.0/A.dll",
            "lib/net8.0/B.resources.dll",
        ],
        expected_refs = [
            "lib/net8.0/A.dll",
            "lib/net8.0/B.resources.dll",
        ],
        expected_resource_assemblies = ["lib/net8.0/de/A.resources.dll"],
    ),
    nuget_resolution_test(
        name = "assembly_extensions_match_case_insensitively",
        files = [
            "lib/net8.0/A.DLL",
            "lib/net8.0/de/A.Resources.Dll",
            "runtimes/win-x64/lib/net8.0/A.DLL",
        ],
        target_framework = "net8.0",
        runtime_identifier = "win-x64",
        expected_libs = ["runtimes/win-x64/lib/net8.0/A.DLL"],
        expected_refs = ["lib/net8.0/A.DLL"],
        expected_resource_assemblies = ["lib/net8.0/de/A.Resources.Dll"],
    ),
    nuget_resolution_test(
        name = "native_libraries_are_keyed_by_rid_alone_on_linux",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/linux-x64/native/libx.so",
            "runtimes/win-x64/native/x.dll",
        ],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_native = ["runtimes/linux-x64/native/libx.so"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "native_libraries_are_keyed_by_rid_alone_on_windows",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/linux-x64/native/libx.so",
            "runtimes/win-x64/native/x.dll",
        ],
        runtime_identifier = "win-x64",
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_native = ["runtimes/win-x64/native/x.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_native_placeholder_is_not_shipped",
        # `_._` marks a RID the package deliberately brings nothing for. It is
        # a marker, not a library to copy next to the binary.
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/linux-x64/native/_._",
        ],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_native_placeholder_shadows_a_less_specific_rid",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/linux/native/libx.so",
            "runtimes/linux-x64/native/_._",
        ],
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_rid_with_only_assemblies_does_not_shadow_native_libraries",
        # NuGet picks native and RID bound assemblies independently, each from
        # the most specific RID that ships that kind of asset.
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/linux/native/libx.so",
            "runtimes/linux-x64/lib/netstandard2.0/A.dll",
        ],
        expected_libs = ["runtimes/linux-x64/lib/netstandard2.0/A.dll"],
        expected_native = ["runtimes/linux/native/libx.so"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_rid_with_only_native_libraries_does_not_shadow_assemblies",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/linux/lib/netstandard2.0/A.dll",
            "runtimes/linux-x64/native/libx.so",
        ],
        expected_libs = ["runtimes/linux/lib/netstandard2.0/A.dll"],
        expected_native = ["runtimes/linux-x64/native/libx.so"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_targeting_pack_declares_its_metadata",
        # No assemblies of its own: what it contributes is the assembly
        # versions it declares and the packages it supersedes.
        files = [
            "lib/net48/_._",
            "data/FrameworkList.xml",
            "data/PackageOverrides.txt",
        ],
        target_framework = "net48",
        contents = {
            "data/FrameworkList.xml": """<?xml version="1.0" encoding="utf-8"?>
<FileList Name="Fixture">
  <File Type="Managed" AssemblyName="System.Fixture" AssemblyVersion="4.0.0.0" />
  <File Type="Managed" AssemblyName="System.Fixture.Extra" AssemblyVersion="4.1.0.0" />
  <File Type="Native" AssemblyName="Native.Fixture" AssemblyVersion="1.0.0.0" />
</FileList>
""",
            "data/PackageOverrides.txt": "System.Fixture|4.0.0\nSystem.Fixture.Extra|4.1.0\n",
        },
        expected_framework_list = {
            "system.fixture": "4.0.0.0",
            "system.fixture.extra": "4.1.0.0",
        },
        expected_targeting_pack_overrides = {
            "system.fixture": "4.0.0",
            "system.fixture.extra": "4.1.0",
        },
    ),
    nuget_resolution_test(
        name = "a_lib_placeholder_brings_nothing_at_its_own_framework",
        # `lib/<tfm>/_._` says the package supports the framework and has
        # nothing to ship for it, which is not the same as not supporting it.
        files = [
            "lib/netstandard2.0/A.dll",
            "lib/net8.0/_._",
        ],
    ),
    nuget_resolution_test(
        name = "a_bare_lib_placeholder_is_not_an_unsupported_framework",
        # `lib/_._` names no framework at all: the package supports everything
        # and ships nothing, which must not read as supporting nothing.
        files = ["lib/_._"],
    ),
    nuget_resolution_test(
        name = "a_lib_placeholder_does_not_shadow_a_lower_framework",
        files = [
            "lib/netstandard2.0/A.dll",
            "lib/net8.0/_._",
        ],
        target_framework = "net6.0",
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_version_qualified_rid_folds_onto_its_portable_one",
        # rules_dotnet configures on portable RIDs only, so assets under a
        # distribution release fold onto the nearest portable ancestor.
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/ubuntu.16.04-x64/lib/netstandard2.0/Ubuntu.dll",
        ],
        runtime_identifier = "ubuntu-x64",
        expected_libs = ["runtimes/ubuntu.16.04-x64/lib/netstandard2.0/Ubuntu.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_version_qualified_rid_does_not_apply_below_its_portable_one",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/ubuntu.16.04-x64/lib/netstandard2.0/Ubuntu.dll",
        ],
        runtime_identifier = "linux-x64",
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "the_portable_rid_folder_beats_a_version_qualified_one",
        # NuGet never picks `ubuntu.16.04-x64` for `ubuntu-x64`; the fold is
        # only a stand in for when the package ships nothing closer.
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/ubuntu-x64/lib/netstandard2.0/Portable.dll",
            "runtimes/ubuntu.16.04-x64/lib/netstandard2.0/Ubuntu.dll",
        ],
        runtime_identifier = "ubuntu-x64",
        expected_libs = ["runtimes/ubuntu-x64/lib/netstandard2.0/Portable.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "build_lib_assemblies_add_to_the_packages_own",
        files = [
            "lib/netstandard2.0/A.dll",
            "build/net8.0/lib/L.dll",
        ],
        expected_libs = ["build/net8.0/lib/L.dll", "lib/netstandard2.0/A.dll"],
        expected_refs = ["lib/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_non_standard_netstandard_spelling_is_rewritten",
        # Some packages ship `netstandard20` rather than `netstandard2.0`.
        files = ["lib/netstandard20/A.dll"],
        expected_libs = ["lib/netstandard20/A.dll"],
        expected_refs = ["lib/netstandard20/A.dll"],
    ),
    nuget_resolution_test(
        name = "content_files_are_exposed",
        files = [
            "lib/netstandard2.0/A.dll",
            "contentFiles/any/any/config.json",
        ],
        expected_content_files = ["contentFiles/any/any/config.json"],
    ),
    nuget_resolution_test(
        name = "tools_are_grouped_by_framework",
        # A tool folder holds a whole payload, not just assemblies, and a
        # package can offer the tool for more than one framework.
        files = [
            "tools/net8.0/any/Tool.dll",
            "tools/net8.0/any/Tool.runtimeconfig.json",
            "tools/net8.0/any/DotnetToolSettings.xml",
            "tools/netcoreapp3.1/any/Tool.dll",
            "tools/netcoreapp3.1/any/DotnetToolSettings.xml",
        ],
        expected_tools = {
            "net8.0": [
                "tools/net8.0/any/Tool.dll",
                "tools/net8.0/any/Tool.runtimeconfig.json",
                "tools/net8.0/any/DotnetToolSettings.xml",
            ],
            "netcoreapp3.1": [
                "tools/netcoreapp3.1/any/Tool.dll",
                "tools/netcoreapp3.1/any/DotnetToolSettings.xml",
            ],
        },
    ),
    nuget_resolution_test(
        name = "a_mixed_case_tools_folder_is_keyed_by_the_framework_it_names",
        # The folder spelling is the package's; the key is the framework, the
        # same way `lib/Net45` resolves.
        files = [
            "tools/NetCoreApp3.1/any/Tool.dll",
            "tools/NetCoreApp3.1/any/DotnetToolSettings.xml",
        ],
        expected_tools = {
            "netcoreapp3.1": [
                "tools/NetCoreApp3.1/any/Tool.dll",
                "tools/NetCoreApp3.1/any/DotnetToolSettings.xml",
            ],
        },
    ),
    nuget_resolution_test(
        name = "a_tools_folder_naming_no_targetable_framework_is_dropped",
        # Nothing could ever resolve to it, so it is not offered at all rather
        # than offered and failing when the tool is run.
        files = [
            "tools/net8.0/any/Tool.dll",
            "tools/net8.0-android/any/Android.dll",
        ],
        expected_tools = {"net8.0": ["tools/net8.0/any/Tool.dll"]},
    ),
    nuget_resolution_test(
        name = "only_the_any_tools_folder_is_collected",
        # `dotnet tool` runs portable assemblies, so `any` is the only RID
        # folder it looks at, and the payload always sits under one.
        files = [
            "tools/net8.0/any/Tool.dll",
            "tools/net8.0/win-x64/Tool.exe",
            "tools/net8.0/Stray.dll",
        ],
        expected_tools = {"net8.0": ["tools/net8.0/any/Tool.dll"]},
    ),
    nuget_resolution_test(
        name = "a_package_of_only_untargetable_frameworks_is_incompatible",
        files = ["lib/net8.0-android/A.dll"],
        expect_incompatible = True,
    ),
    nuget_resolution_test(
        name = "a_package_of_only_windows_frameworks_is_incompatible_with_a_plain_one",
        files = ["lib/net8.0-windows7.0/A.dll"],
        expect_incompatible = True,
    ),
    # NuGet ranks a package's assets for a Windows specific framework by
    # release first: net8.0-windows, net8.0, net7.0-windows, net7.0.
    nuget_resolution_test(
        name = "a_windows_framework_takes_its_own_assets",
        files = [
            "lib/net8.0/A.dll",
            "lib/net8.0-windows7.0/A.dll",
        ],
        target_framework = "net8.0-windows",
        expected_refs = ["lib/net8.0-windows7.0/A.dll"],
        expected_libs = ["lib/net8.0-windows7.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_windows_framework_takes_an_older_release_s_windows_assets",
        files = [
            "lib/net6.0/A.dll",
            "lib/net6.0-windows7.0/A.dll",
        ],
        target_framework = "net8.0-windows",
        expected_refs = ["lib/net6.0-windows7.0/A.dll"],
        expected_libs = ["lib/net6.0-windows7.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_windows_framework_takes_a_newer_release_over_older_windows_assets",
        # A select could not rank these two for net9.0-windows.
        files = [
            "lib/net8.0-windows7.0/A.dll",
            "lib/net9.0/A.dll",
        ],
        target_framework = "net9.0-windows",
        expected_refs = ["lib/net9.0/A.dll"],
        expected_libs = ["lib/net9.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_plain_framework_passes_over_windows_assets",
        files = [
            "lib/net6.0/A.dll",
            "lib/net8.0-windows7.0/A.dll",
        ],
        target_framework = "net9.0",
        expected_refs = ["lib/net6.0/A.dll"],
        expected_libs = ["lib/net6.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_later_windows_version_is_not_targetable",
        # Needs the Windows SDK projections, which are not supported.
        files = [
            "lib/net8.0/A.dll",
            "lib/net8.0-windows10.0.19041.0/A.dll",
        ],
        target_framework = "net8.0-windows",
        expected_refs = ["lib/net8.0/A.dll"],
        expected_libs = ["lib/net8.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_package_resolves_in_the_default_configuration",
        files = [
            "lib/Net45/A.dll",
            "lib/netstandard2.0/A.dll",
        ],
        default_configuration = True,
        expected_libs = ["lib/netstandard2.0/A.dll"],
    ),
    # An app that runs on any runtime - a .NET tool package - takes the
    # RID-agnostic assemblies, and every runtime's assets for the host to pick
    # from, the way a RID-less `dotnet publish` lists them.
    nuget_resolution_test(
        name = "a_portable_app_takes_every_runtimes_native_libraries",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/linux-x64/native/libx.so",
            "runtimes/osx-arm64/native/libx.dylib",
            "runtimes/win-x64/native/x.dll",
            # Nothing to load, as for the configured runtime.
            "runtimes/linux-arm64/native/_._",
        ],
        portable = True,
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_runtime_targets = {
            "runtimes/linux-x64/native/libx.so": "linux-x64 native",
            "runtimes/osx-arm64/native/libx.dylib": "osx-arm64 native",
            "runtimes/win-x64/native/x.dll": "win-x64 native",
        },
    ),
    nuget_resolution_test(
        name = "a_portable_app_keeps_the_rid_agnostic_assembly_beside_the_rid_ones",
        # The layout `a_rid_assembly_replaces_the_lib_group_on_linux` resolves
        # to the unix assembly alone.
        files = [
            "lib/netstandard2.0/A.dll",
            "ref/netstandard2.0/A.dll",
            "ref/netcoreapp3.0/A.dll",
            "runtimes/unix/lib/netcoreapp2.1/A.dll",
            "runtimes/win/lib/netcoreapp2.1/A.dll",
        ],
        target_framework = "net6.0",
        portable = True,
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_runtime_targets = {
            "runtimes/unix/lib/netcoreapp2.1/A.dll": "unix runtime",
            "runtimes/win/lib/netcoreapp2.1/A.dll": "win runtime",
        },
    ),
    nuget_resolution_test(
        name = "a_portable_app_skips_dlls_in_a_subfolder_of_a_rid_framework_folder",
        files = [
            "lib/net8.0/A.dll",
            "runtimes/win-x64/lib/net8.0/A.dll",
            "runtimes/win-x64/lib/net8.0/x64/msdia140.dll",
        ],
        target_framework = "net8.0",
        portable = True,
        expected_libs = ["lib/net8.0/A.dll"],
        expected_runtime_targets = {
            "runtimes/win-x64/lib/net8.0/A.dll": "win-x64 runtime",
        },
    ),
    nuget_resolution_test(
        name = "each_runtime_of_a_portable_app_takes_its_own_nearest_framework",
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/unix/lib/netcoreapp2.0/A.dll",
            "runtimes/unix/lib/netcoreapp2.1/A.dll",
            "runtimes/win/lib/netcoreapp2.0/A.dll",
            # Too new for net6.0, so win stays on netcoreapp2.0 although unix
            # has a nearer framework than that.
            "runtimes/win/lib/net8.0/A.dll",
            # No framework net6.0 can use.
            "runtimes/osx/lib/net8.0/A.dll",
        ],
        target_framework = "net6.0",
        portable = True,
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_runtime_targets = {
            "runtimes/unix/lib/netcoreapp2.1/A.dll": "unix runtime",
            "runtimes/win/lib/netcoreapp2.0/A.dll": "win runtime",
        },
    ),
    nuget_resolution_test(
        name = "a_rid_placeholder_claims_its_framework_in_a_portable_app",
        # The win folder's nearest framework holds a placeholder, so win
        # brings nothing rather than the netstandard2.0 assembly.
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/win/lib/net6.0/_._",
            "runtimes/win/lib/netstandard2.0/A.dll",
            "runtimes/unix/lib/netstandard2.0/A.dll",
        ],
        portable = True,
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_runtime_targets = {
            "runtimes/unix/lib/netstandard2.0/A.dll": "unix runtime",
        },
    ),
    nuget_resolution_test(
        name = "a_portable_app_keeps_a_version_qualified_rid_as_the_package_spells_it",
        # Not folded onto linux-x64, as a RID-less `dotnet publish` keeps it.
        files = [
            "lib/netstandard2.0/A.dll",
            "runtimes/ubuntu.16.04-x64/lib/netstandard2.0/Ubuntu.dll",
            "runtimes/ubuntu.16.04-x64/native/libu.so",
        ],
        portable = True,
        expected_libs = ["lib/netstandard2.0/A.dll"],
        expected_runtime_targets = {
            "runtimes/ubuntu.16.04-x64/lib/netstandard2.0/Ubuntu.dll": "ubuntu.16.04-x64 runtime",
            "runtimes/ubuntu.16.04-x64/native/libu.so": "ubuntu.16.04-x64 native",
        },
    ),
    nuget_resolution_test(
        name = "a_portable_app_takes_build_lib_assemblies_too",
        files = [
            "lib/netstandard2.0/A.dll",
            "build/net8.0/lib/L.dll",
            "runtimes/win/lib/netstandard2.0/A.dll",
        ],
        portable = True,
        expected_libs = ["build/net8.0/lib/L.dll", "lib/netstandard2.0/A.dll"],
        expected_runtime_targets = {
            "runtimes/win/lib/netstandard2.0/A.dll": "win runtime",
        },
    ),
    nuget_resolution_test(
        name = "a_package_of_only_rid_assemblies_gives_a_portable_app_no_rid_agnostic_one",
        files = [
            "runtimes/linux/lib/netstandard1.6/Linux.dll",
            "runtimes/osx/lib/netstandard1.6/Osx.dll",
        ],
        portable = True,
        expected_runtime_targets = {
            "runtimes/linux/lib/netstandard1.6/Linux.dll": "linux runtime",
            "runtimes/osx/lib/netstandard1.6/Osx.dll": "osx runtime",
        },
    ),
    nuget_resolution_test(
        name = "build_transitive_assemblies_are_added_to_the_lib_group",
        # What `MSTest.TestFramework` looks like at one framework: its own
        # assembly under `lib/net8.0/` plus `TestFramework.Extensions.dll`
        # under `buildTransitive/net8.0/`. Both end up next to the binary and
        # the compile group falls back to both (same as the Task 3
        # workaround's refs = libs).
        files = [
            "lib/net8.0/A.dll",
            "buildTransitive/net8.0/T.dll",
        ],
        expected_libs = ["buildTransitive/net8.0/T.dll", "lib/net8.0/A.dll"],
        expected_refs = ["buildTransitive/net8.0/T.dll", "lib/net8.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "a_package_of_only_build_transitive_assemblies_resolves",
        # What `MSTest.TestAdapter` looks like: no `lib/` folder at all. The
        # assemblies are the package's payload, so the compile group falls
        # back to them the same way it falls back to `lib` assemblies.
        files = [
            "buildTransitive/netstandard2.0/A.dll",
            "buildTransitive/net8.0/A.dll",
        ],
        expected_libs = ["buildTransitive/net8.0/A.dll"],
        expected_refs = ["buildTransitive/net8.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "build_transitive_assemblies_resolve_by_framework_compatibility",
        # A net6.0 build cannot use the net8.0 assemblies and lands on
        # netstandard2.0, through the same nearest-compatible-framework walk
        # as every other group.
        files = [
            "buildTransitive/netstandard2.0/A.dll",
            "buildTransitive/net8.0/A.dll",
        ],
        target_framework = "net6.0",
        expected_libs = ["buildTransitive/netstandard2.0/A.dll"],
        expected_refs = ["buildTransitive/netstandard2.0/A.dll"],
    ),
    nuget_resolution_test(
        name = "only_portable_build_transitive_assemblies_are_collected",
        # `MSTest.TestAdapter` ships `winui`/`uwp` subfolders and a
        # `_localization` folder under `buildTransitive/`; neither is a
        # portable framework folder.
        files = [
            "buildTransitive/net8.0/A.dll",
            "buildTransitive/net8.0/winui/W.dll",
            "buildTransitive/_localization/de/A.resources.dll",
        ],
        expected_libs = ["buildTransitive/net8.0/A.dll"],
        expected_refs = ["buildTransitive/net8.0/A.dll"],
    ),
]
