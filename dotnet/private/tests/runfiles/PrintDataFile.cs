using Bazel;
using System;
using System.IO;

public static class PrintDataFile
{
    public static void Main()
    {
        var path = Runfiles.Create().Rlocation("rules_dotnet/dotnet/private/tests/runfiles/nested_folder/data-file");
        Console.Write(File.ReadAllText(path));
    }
}
