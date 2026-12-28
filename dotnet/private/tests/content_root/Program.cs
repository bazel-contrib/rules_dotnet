using System;
using Microsoft.AspNetCore.Builder;

// Exits with zero when the `appsettings.json` that the web host reads from its
// content root is the expected one.
public static class Program
{
    public static int Main(string[] args)
    {
        var builder = WebApplication.CreateBuilder();
        var source = builder.Configuration["Source"];
        if (source == args[0])
        {
            return 0;
        }

        Console.Error.WriteLine(
            $"expected Source '{args[0]}', got '{source}' with the content root {builder.Environment.ContentRootPath}");
        return 1;
    }
}
