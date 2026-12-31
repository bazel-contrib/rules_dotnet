using System;
using System.IO;

public static class ContentFiles
{
    public static int Main()
    {
        var framework = Path.Combine(AppContext.BaseDirectory, "wwwroot", "_framework");

        var script = File.ReadAllText(Path.Combine(framework, "blazor.web.js"));
        if (script.Trim() != "// from content_files")
        {
            Console.Error.WriteLine($"blazor.web.js is not the content file, but has {script.Length} characters");
            return 1;
        }

        var manifest = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "content_files.staticwebassets.endpoints.json"));
        foreach (var name in new[] { "blazor.server.js", "blazor.server.js.map", "blazor.web.js.map" })
        {
            if (!manifest.Contains($"\"_framework/{name}\""))
            {
                Console.Error.WriteLine($"{name} is not served");
                return 1;
            }
        }

        return 0;
    }
}
