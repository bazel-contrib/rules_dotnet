using System;
using System.IO;

// The script of a package in `deps` wins over the one the rules add.
public static class Program
{
    public static int Main()
    {
        var framework = Path.Combine(AppContext.BaseDirectory, "wwwroot", "_framework");

        var script = File.ReadAllText(Path.Combine(framework, "blazor.web.js"));
        if (script.Trim() != "// from the package")
        {
            Console.Error.WriteLine($"blazor.web.js is not the package's, but has {script.Length} characters");
            return 1;
        }

        // Not the files on disk: an earlier build can leave some behind.
        var manifest = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "scripts.staticwebassets.endpoints.json"));
        if (!manifest.Contains("\"_framework/blazor.server.js\""))
        {
            Console.Error.WriteLine("blazor.server.js is not served");
            return 1;
        }

        if (manifest.Contains("\"_framework/blazor.server.js.map\""))
        {
            Console.Error.WriteLine("blazor.server.js.map is served");
            return 1;
        }

        return 0;
    }
}
