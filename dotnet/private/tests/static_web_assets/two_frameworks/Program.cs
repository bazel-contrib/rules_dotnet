using System;
using System.IO;

// Only the application that has the `.razor` files serves the Blazor scripts.
public static class Program
{
    public static int Main()
    {
        var manifest = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "two_frameworks.staticwebassets.endpoints.json"));
        if (!manifest.Contains("\"app.css\""))
        {
            Console.Error.WriteLine("app.css is not served");
            return 1;
        }

        if (manifest.Contains("\"_framework/"))
        {
            Console.Error.WriteLine("the scripts of an application in deps are served");
            return 1;
        }

        return 0;
    }
}
