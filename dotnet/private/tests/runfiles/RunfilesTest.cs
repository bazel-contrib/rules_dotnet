using NUnit.Framework;
using Bazel;
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;

[TestFixture]
public sealed class RunfilesTest
{
    [Test]
    public void ShouldBeAbleToReadDataFile()
    {
        var runfiles = Runfiles.Create();
        var dataFilePath = runfiles.Rlocation("rules_dotnet/dotnet/private/tests/runfiles/nested_folder/data-file");
        var data = File.ReadAllLines(dataFilePath)[0];
        Assert.AreEqual("SOME CRAZY DATA!", data);
    }

    [TestCase(true, false)]
    [TestCase(false, false)]
    [TestCase(false, true)]
    // Like a launcher that another copied launcher starts.
    [TestCase(true, true)]
    public void LauncherShouldFindRunfilesInDirectory(bool setRunfilesDir, bool staleManifest)
    {
        var extension = OperatingSystem.IsWindows() ? ".bat" : ".sh";
        var launcher = Runfiles.Create().Rlocation("rules_dotnet/dotnet/private/tests/runfiles/print_data_file/net6.0/print_data_file.dll" + extension);
        var runfiles = Environment.GetEnvironmentVariable("TEST_SRCDIR");
        var root = Path.Combine(Environment.GetEnvironmentVariable("TEST_TMPDIR"), $"{setRunfilesDir}-{staleManifest}");
        var copy = Path.Combine(root, Path.GetFileName(launcher));
        var tree = setRunfilesDir ? Path.Combine(root, "tree") : copy + ".runfiles";
        Directory.CreateDirectory(tree);
        File.Copy(launcher, copy);
        File.Copy(Path.Combine(runfiles, "_repo_mapping"), Path.Combine(tree, "_repo_mapping"));
        foreach (var directory in Directory.GetDirectories(runfiles))
        {
            Directory.CreateSymbolicLink(Path.Combine(tree, Path.GetFileName(directory)), directory);
        }

        if (staleManifest)
        {
            // What Bazel writes in and beside the directory, but with the paths of a machine that is gone.
            var gone = Path.Combine(root, "gone").Replace('\\', '/');
            var entries = Directory.EnumerateFiles(runfiles, "*", SearchOption.AllDirectories)
                .Select(file => Path.GetRelativePath(runfiles, file).Replace('\\', '/'))
                .Select(path => $"{path} {gone}/{path}");
            var manifest = string.Join("\n", entries) + "\n";
            File.WriteAllText(Path.Combine(tree, "MANIFEST"), manifest);
            File.WriteAllText(tree + "_manifest", manifest);
        }

        var start = new ProcessStartInfo(copy) { RedirectStandardOutput = true, WorkingDirectory = root };
        foreach (var name in new[] { "JAVA_RUNFILES", "RUNFILES_DIR", "RUNFILES_MANIFEST_FILE", "RUNFILES_MANIFEST_ONLY" })
        {
            start.Environment.Remove(name);
        }
        if (setRunfilesDir)
        {
            start.Environment["RUNFILES_DIR"] = tree;
        }

        using var process = Process.Start(start);
        var output = process.StandardOutput.ReadToEnd();
        process.WaitForExit();
        Assert.AreEqual(0, process.ExitCode);
        Assert.AreEqual("SOME CRAZY DATA!", output.Trim());
    }
}
