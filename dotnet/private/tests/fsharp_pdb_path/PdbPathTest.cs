using System;
using System.IO;
using System.Linq;
using System.Reflection.PortableExecutable;
using NUnit.Framework;

namespace FSharpPdbPathTests;

[TestFixture]
public sealed class PdbPathTest
{
    // fsc reserves room in the PE image for the CodeView entry from the
    // absolute pdb path, before the pathmap shortens it. Rooted at the execution
    // root, the reservation grows with the length of that root and moves every
    // debug directory entry after it; rooted where the rules put it, it does
    // not. The worker and the wrapper script compile in directories of
    // different length wherever Bazel sandboxes the latter, so the two builds
    // only agree when the reservation does not follow the directory.
    [Test]
    public void TheDebugDirectoryDoesNotFollowTheExecRoot()
    {
        var worker = DebugDirectory("WORKER_DLL");
        var wrapper = DebugDirectory("WRAPPER_DLL");

        Assert.That(worker.CodeViewPath, Is.EqualTo(wrapper.CodeViewPath));
        Assert.That(Path.IsPathRooted(worker.CodeViewPath), Is.False, worker.CodeViewPath);
        Assert.That(
            wrapper.Layout,
            Is.EqualTo(worker.Layout),
            "The debug directory entries (type, size, file offset) of the wrapper's build differ from the worker's");
    }

    // With path mapping both builds have the same output path, so they are the
    // same bytes; without it the configurations name the output differently.
    [Test]
    public void TheWorkerAndTheWrapperBuildTheSameAssembly()
    {
        var worker = DebugDirectory("WORKER_DLL");
        var wrapper = DebugDirectory("WRAPPER_DLL");
        if (worker.CodeViewPath != wrapper.CodeViewPath)
        {
            Assert.Ignore($"The builds have different pdb paths: {worker.CodeViewPath}, {wrapper.CodeViewPath}");
        }

        Assert.That(File.ReadAllBytes(wrapper.Dll), Is.EqualTo(File.ReadAllBytes(worker.Dll)));
    }

    private static (string Dll, string CodeViewPath, string[] Layout) DebugDirectory(string variable)
    {
        string? dll = Environment.GetEnvironmentVariable(variable);
        Assert.That(dll, Is.Not.Null.And.Not.Empty, $"Expected {variable}");

        string path = Path.GetFullPath(dll!);
        using var stream = File.OpenRead(path);
        using var pe = new PEReader(stream);
        var entries = pe.ReadDebugDirectory();
        var codeView = pe.ReadCodeViewDebugDirectoryData(entries.Single(e => e.Type == DebugDirectoryEntryType.CodeView));

        return (
            path,
            codeView.Path,
            entries.Select(e => $"{e.Type} {e.DataSize} {e.DataPointer}").ToArray());
    }
}
