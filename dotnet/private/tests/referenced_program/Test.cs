using System;
using System.IO;

// Checks the two things `WebApplicationFactory` needs of the program it starts.
public static class Test
{
    public static int Main()
    {
        var program = typeof(App).Assembly.GetName().Name;
        var depsJson = Path.Combine(AppContext.BaseDirectory, program + ".deps.json");
        if (!File.Exists(depsJson))
        {
            Console.Error.WriteLine($"{depsJson} does not exist");
            return 1;
        }

        var variable = "ASPNETCORE_TEST_CONTENTROOT_" + program.ToUpperInvariant().Replace(".", "_");
        var contentRoot = Environment.GetEnvironmentVariable(variable);
        if (contentRoot != ".")
        {
            Console.Error.WriteLine($"{variable} is '{contentRoot}'");
            return 1;
        }

        return 0;
    }
}
