#nullable enable

using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Reflection.PortableExecutable;
using System.Text.RegularExpressions;

namespace FSharpCompilerWorker
{
    /// <summary>
    /// Rewrites a reference assembly so that it no longer depends on where in a
    /// source file things are declared.
    ///
    /// fsc stores the position of every declaration in the F# signature and
    /// optimization data, and names generated classes and methods after the line
    /// they come from, so adding a comment to a library changes its reference
    /// assembly and recompiles every dependant. Here every position becomes line 1,
    /// column 0 of the same file, and the generated members are left out.
    ///
    /// The names fsc gives to the steps of a pipeline in an inline function keep
    /// their line: they become names in the assemblies that inline it.
    /// </summary>
    /// <remarks>
    /// The data is read and written by the compiler's own code, and only
    /// when writing back what was read gives the original bytes. Whatever does not
    /// fit leaves the compiler's reference assembly alone. That decision depends on
    /// the compiler and the assembly only, so it is the same on every machine.
    ///
    /// Roslyn leaves positions out of a reference assembly; fsc does not, and
    /// this stands in for it doing the same.
    /// </remarks>
    internal sealed class ReferenceNormalizer
    {
        private const BindingFlags Any =
            BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static | BindingFlags.Instance;

        private static readonly Regex ClosureName = new(@"@\d+(-\d+)?[TD]*$", RegexOptions.CultureInvariant);

        private static readonly Regex InlineName = new(@"^<.*>__debug@\d+(-\d+)?$", RegexOptions.CultureInvariant);

        private readonly TextWriter _log;
        private readonly Assembly _service;
        private readonly Type _option;
        private readonly Type _list;
        private readonly Type _range;
        private readonly Type _entity;
        private readonly Type _entityRef;
        private readonly Type _valRef;
        private readonly Type _ccu;
        private readonly Type _function;
        private readonly FieldInfo _entityName;
        private readonly Dictionary<Type, FieldInfo[]> _plans = new();
        private readonly Dictionary<int, object> _origins = new();

        private object? _globals;
        private IEnumerable<object>? _ccus;

        private ReferenceNormalizer(Assembly service, Type captureOption, TextWriter log)
        {
            _log = log;
            _service = service;
            var function = captureOption.GetGenericArguments()[0];
            var core = captureOption.Assembly;
            _function = function.GetGenericTypeDefinition();
            _option = captureOption.GetGenericTypeDefinition();
            _list = Need(core.GetType("Microsoft.FSharp.Collections.FSharpList`1"));
            _range = Type("FSharp.Compiler.Text.Range");
            _entity = Type("FSharp.Compiler.TypedTree+Entity");
            _entityRef = Type("FSharp.Compiler.TypedTree+EntityRef");
            _valRef = Type("FSharp.Compiler.TypedTree+ValRef");
            _ccu = Type("FSharp.Compiler.TypedTree+CcuThunk");
            _entityName = Need(_entity.GetField("entity_logical_name@", Any));

            // Called with every compilation's imports, before the compiler writes
            // anything. The globals are all that outlives the compilation.
            var imports = function.GetGenericArguments()[0];
            var globals = Need(imports.GetMethod("GetTcGlobals", Any));
            var ccus = Need(imports.GetMethod("GetCcusInDeclOrder", Any));
            Action<object> capture = i =>
            {
                _globals = globals.Invoke(i, null);
                _ccus = ((IEnumerable)ccus.Invoke(i, null)!).Cast<object>();
            };
            var action = Delegate.CreateDelegate(typeof(Action<>).MakeGenericType(imports), capture.Target, capture.Method);
            var convert = Need(core.GetType("Microsoft.FSharp.Core.FuncConvert"))
                .GetMethods(Any)
                .First(m => m.Name == "ToFSharpFunc" && m.GetParameters()[0].ParameterType.GetGenericTypeDefinition() == typeof(Action<>));
            Capture = Some(function, convert.MakeGenericMethod(imports).Invoke(null, new object[] { action })!);
        }

        /// <summary>The compiler's <c>tcImportsCapture</c> argument.</summary>
        public object Capture { get; }

        /// <summary>
        /// Why this compiler is not understood, once a reference assembly has
        /// shown it, after which none is rewritten; otherwise null.
        /// </summary>
        public string? Unavailable { get; private set; }

        /// <summary>
        /// A normalizer for the compiler in <paramref name="service"/>, or null
        /// and the reason when it is not understood.
        /// </summary>
        public static ReferenceNormalizer? TryCreate(Assembly service, Type captureOption, out string? unavailable)
        {
            // A compilation redirects the console to its own output, so hold on
            // to where it goes now: the worker's log.
            var log = Console.Error;
            try
            {
                unavailable = null;
                return new ReferenceNormalizer(service, captureOption, log);
            }
            catch (Exception e)
            {
                log.WriteLine($"Reference assemblies keep their source positions: {e}");
                unavailable = Describe(e);
                return null;
            }
        }

        /// <summary>Replaces the reference assembly at <paramref name="path"/>, or leaves it as it is.</summary>
        public void Normalize(string path)
        {
            var original = File.ReadAllBytes(path);
            byte[]? normalized = null;
            try
            {
                normalized = Rewrite(path, original);
            }
            catch (Exception e) when (IsNotUnderstood(e))
            {
                // The compiler's own code is not what this was written against,
                // which no other assembly will change.
                _log.WriteLine($"{path} keeps its source positions, and so will every other: {e}");
                Unavailable = Describe(e);
            }
            catch (Exception e) when (e.GetBaseException() is not OutOfMemoryException)
            {
                _log.WriteLine($"{path} keeps its source positions: {e}");
            }

            if (normalized != null)
            {
                File.WriteAllBytes(path, normalized);
            }
        }

        /// <summary>
        /// Whether <paramref name="e"/> comes from looking up or calling the
        /// compiler's code rather than from the compiler running it.
        /// </summary>
        private static bool IsNotUnderstood(Exception e) =>
            e is MissingMemberException or TypeLoadException or TargetParameterCountException or InvalidCastException ||
            (e is ArgumentException && e.TargetSite?.DeclaringType?.Namespace?.StartsWith("System", StringComparison.Ordinal) == true);

        private static string Describe(Exception e) => $"{e.GetType().Name}: {e.Message}";

        /// <summary>Lets go of the last compilation.</summary>
        public void Forget()
        {
            _globals = null;
            _ccus = null;
        }

        private byte[]? Rewrite(string path, byte[] original)
        {
            if (_globals is not { } globals || _ccus is not { } ccus)
            {
                _log.WriteLine($"{path} keeps its source positions: the compiler did not hand over its imports");
                return null;
            }

            // Writing it anew would lose a strong name signature.
            using var pe = new PEReader(new MemoryStream(original));
            var header = pe.PEHeaders.CorHeader!;
            if (header.StrongNameSignatureDirectory.Size != 0)
            {
                _log.WriteLine($"{path} keeps its source positions: it has a strong name");
                return null;
            }

            var module = OpenModule(path, original);
            var resources = Get(module, "Resources");
            var resourceList = Call(resources, "AsList")!;

            var imports = Type("FSharp.Compiler.CompilerImports");
            var available = ccus.ToLookup(c => (string)Get(c, "AssemblyName"), StringComparer.Ordinal);
            var name = Path.GetFileNameWithoutExtension(path);
            var declared = new HashSet<string>(StringComparer.Ordinal);
            object? self = null;

            // The signature data first: the optimization data refers to it.
            foreach (var (kind, pickler) in new[]
                     {
                         ("Signature", Static(Type("FSharp.Compiler.TypedTreePickle"), "get_pickleCcuInfo")!),
                         ("Optimization", Pickler(Need(Type("FSharp.Compiler.Optimizer").GetMethod("p_CcuOptimizationInfo", Any)))),
                     })
            {
                var found = ((IEnumerable)Static(imports, $"GetResourceNameAnd{kind}DataFuncs", resourceList)!).Cast<object>().ToList();
                if (found.Count != 1)
                {
                    _log.WriteLine($"{path} keeps its source positions: it has {found.Count} {kind.ToLowerInvariant()} data resources");
                    return null;
                }

                var readers = Get(found[0], "Item2");
                var readA = Get(readers, "Item1");
                var readB = Field(readers, "Item2");
                var local = Static(Type("FSharp.Compiler.AbstractIL.IL+ILScopeRef"), "get_Local")!;
                var unresolved = Static(imports, $"Get{kind}Data", path, local, null, readA, readB)!;
                var data = Get(unresolved, "RawData");

                // Writing a type looks through its abbreviations, so it needs the
                // assemblies the compilation referenced, and this one itself. A copy
                // of another assembly's entry with these contents stands in for it.
                self ??= Call(available["FSharp.Core"].First(), "CloneWithFinalizedContents", Get(data, "mspec"))!;
                var scope = Static(_ccu, "CreateDelayed", name)!;
                Call(scope, "Fixup", self);
                foreach (var thunk in (IEnumerable)Get(unresolved, "FixupThunks"))
                {
                    var assembly = (string)Get(thunk, "AssemblyName");
                    var target = assembly == name ? self : available[assembly].FirstOrDefault();
                    if (target != null)
                    {
                        Call(thunk, "Fixup", target);
                    }
                }

                // fsc's reader and writer of this data do not agree on everything:
                // the signature data of a derived unit of measure, such as
                // `float<m/s>`, is written back differently from how it was read,
                // with the compilers of SDK 10.0.401 and 11.0.100.
                var before = Pickle(path, globals, scope, pickler, data);
                if (!before.A.AsSpan().SequenceEqual(Bytes(readA)) ||
                    !before.B.AsSpan().SequenceEqual(readB == null ? Array.Empty<byte>() : Bytes(Get(readB, "Value"))))
                {
                    _log.WriteLine($"{path} keeps its source positions: its {kind.ToLowerInvariant()} data is not written back as it was read");
                    return null;
                }

                ErasePositions(data, declared);
                var after = Pickle(path, globals, scope, pickler, data);
                resourceList = NewList(resourceList.GetType().GetGenericArguments()[0], ((IEnumerable)resourceList).Cast<object>().Select(r =>
                    (bool)Static(imports, $"Is{kind}DataResource", r)! ? WithContent(r, after.A)
                    : (bool)Static(imports, $"Is{kind}DataResourceB", r)! ? WithContent(r, after.B)
                    : r));
            }

            var types = WithoutGenerated(Get(module, "TypeDefs"), declared);

            // The compiler's reader takes every IL-only assembly for one that
            // prefers 32 bits.
            return Write(path, globals, With(
                module,
                ("Is32Bit", header.Flags.HasFlag(CorFlags.Requires32Bit)),
                ("Is32BitPreferred", header.Flags.HasFlag(CorFlags.Prefers32Bit)),
                ("Resources", Static(Type("FSharp.Compiler.AbstractIL.IL"), "mkILResources", resourceList)),
                ("TypeDefs", types)));
        }

        private object OpenModule(string path, byte[] content)
        {
            var reader = Type("FSharp.Compiler.AbstractIL.ILBinaryReader");
            var open = Need(reader.GetMethod("OpenILModuleReaderFromBytes", Any));
            var optionsType = open.GetParameters()[2].ParameterType;
            var options = New(
                optionsType,
                ("pdbDirPath", null),
                ("reduceMemoryUsage", Case(optionsType, "reduceMemoryUsage", "Yes")),
                ("metadataOnly", Case(optionsType, "metadataOnly", "No")),
                ("tryGetMetadataSnapshot", Function(Need(optionsType.GetProperty("tryGetMetadataSnapshot", Any)).PropertyType)));
            return Need(Need(open.ReturnType.GetProperty("ILModuleDef")).GetValue(open.Invoke(null, new object[] { path, content, options })));
        }

        private byte[]? Write(string path, object globals, object module)
        {
            var writer = Type("FSharp.Compiler.AbstractIL.ILBinaryWriter");
            var write = Need(writer.GetMethod("WriteILBinaryInMemory", Any));
            var optionsType = write.GetParameters()[0].ParameterType;
            object Empty(string name) => Need(Need(optionsType.GetProperty(name, Any)).PropertyType.GetProperty("Empty", Any)).GetValue(null)!;

            // Without a signature hash the writer takes the MVID from the content.
            var fields = new List<(string Name, object? Value)>
            {
                ("ilg", Get(globals, "ilg")),
                ("outfile", Path.GetFileName(path)),
                ("pdbfile", null),
                ("portablePDB", false),
                ("embeddedPDB", false),
                ("embedAllSource", false),
                ("embedSourceList", Empty("embedSourceList")),
                ("allGivenSources", Empty("allGivenSources")),
                ("sourceLink", ""),
                ("checksumAlgorithm", Case(optionsType, "checksumAlgorithm", "Sha256")),
                ("signer", null),
                ("emitTailcalls", false),
                ("deterministic", true),
                ("dumpDebugInfo", false),
                ("referenceAssemblyOnly", true),
                ("referenceAssemblyAttribOpt", null),
                ("referenceAssemblySignatureHash", null),
                ("pathMap", Get(globals, "pathMap")),
            };

            // F# 11 added these, for debug information only.
            if (optionsType.GetProperty("methodCustomDebugInfoRows", Any) is { } rows)
            {
                var emptyMap = Need(_list.Assembly.GetType("Microsoft.FSharp.Collections.MapModule")!.GetMethod("Empty"))
                    .MakeGenericMethod(rows.PropertyType.GetGenericArguments()).Invoke(null, null);
                fields.Add(("moduleCustomDebugInfoRows", Empty("moduleCustomDebugInfoRows")));
                fields.Add(("methodCustomDebugInfoRows", emptyMap));
            }

            var options = New(optionsType, fields.ToArray());
            var identity = Function(write.GetParameters()[2].ParameterType);

            // The writer reports a reference it cannot place, such as one to a
            // class left out above, and then writes the assembly all the same.
            var threadState = Type("FSharp.Compiler.DiagnosticsLogger+DiagnosticsThreadStatics");
            var loggerProperty = Need(threadState.GetProperty("DiagnosticsLogger", Any));
            var loggerType = Type("FSharp.Compiler.DiagnosticsLogger+CapturingDiagnosticsLogger");
            var logger = loggerType.GetConstructors(Any).Single(c => !c.IsStatic).Invoke(new object?[] { "reference", null });
            var previous = loggerProperty.GetValue(null);
            loggerProperty.SetValue(null, logger);
            try
            {
                var written = (byte[])Get(write.Invoke(null, new[] { options, module, identity })!, "Item1");
                if (((IEnumerable)Get(logger, "Diagnostics")).Cast<object>().Any())
                {
                    _log.WriteLine($"{path} keeps its source positions: a class left out of it is in use");
                    return null;
                }

                return written;
            }
            finally
            {
                loggerProperty.SetValue(null, previous);
            }
        }

        private (byte[] A, byte[] B) Pickle(string path, object globals, object scope, object pickler, object data)
        {
            var pickle = Type("FSharp.Compiler.TypedTreePickle");
            var buffers = Need(pickle.GetMethod("pickleObjWithDanglingCcus", Any)).MakeGenericMethod(data.GetType()).Invoke(
                null,
                new[] { false, path, globals, scope, pickler, data })!;
            byte[] Take(string item)
            {
                var buffer = Get(buffers, item);
                var bytes = ((ReadOnlyMemory<byte>)Call(buffer, "AsMemory")!).ToArray();
                ((IDisposable)buffer).Dispose();
                return bytes;
            }

            return (Take("Item1"), Take("Item2"));
        }

        /// <summary>Visits everything the data holds and moves each position to the start of its file.</summary>
        private void ErasePositions(object root, HashSet<string> declared)
        {
            var seen = new HashSet<object>(ReferenceEqualityComparer.Instance);
            var pending = new Stack<object>();

            void Push(object? value)
            {
                if (value != null && !IsLeaf(value.GetType()) && seen.Add(value))
                {
                    pending.Push(value);
                }
            }

            // Returns the value to store back when a struct changed.
            bool Visit(object value)
            {
                var changed = false;
                foreach (var field in Plan(value.GetType()))
                {
                    var content = field.GetValue(value);
                    if (content == null)
                    {
                        continue;
                    }

                    if (field.FieldType == _range)
                    {
                        field.SetValue(value, Origin(content));
                        changed = true;
                    }
                    else if (field.FieldType.IsValueType)
                    {
                        if (Visit(content))
                        {
                            field.SetValue(value, content);
                            changed = true;
                        }
                    }
                    else
                    {
                        Push(content);
                    }
                }

                return changed;
            }

            Push(root);
            while (pending.TryPop(out var value))
            {
                if (value is Array array)
                {
                    var element = value.GetType().GetElementType()!;
                    if (element.IsValueType)
                    {
                        if (element.IsPrimitive || element.IsEnum)
                        {
                            continue;
                        }

                        for (var i = 0; i < array.Length; i++)
                        {
                            var item = array.GetValue(i)!;
                            if (element == _range)
                            {
                                array.SetValue(Origin(item), i);
                            }
                            else if (Visit(item))
                            {
                                array.SetValue(item, i);
                            }
                        }
                    }
                    else
                    {
                        foreach (var item in array)
                        {
                            Push(item);
                        }
                    }

                    continue;
                }

                if (value.GetType() == _entity)
                {
                    declared.Add((string)_entityName.GetValue(value)!);
                }

                Visit(value);
            }
        }

        private bool IsLeaf(Type type)
        {
            if (type == typeof(string) || type.IsPrimitive || type.IsEnum || type == _ccu)
            {
                return true;
            }

            if (type.IsArray)
            {
                return false;
            }

            for (var t = type; t != null; t = t.BaseType)
            {
                if (t == typeof(Delegate) || (t.IsGenericType && t.GetGenericTypeDefinition() == _function))
                {
                    return true;
                }
            }

            return false;
        }

        private FieldInfo[] Plan(Type type)
        {
            if (!_plans.TryGetValue(type, out var plan))
            {
                var fields = new List<FieldInfo>();
                for (var t = type; t != null && t != typeof(object); t = t.BaseType)
                {
                    fields.AddRange(t.GetFields(Any | BindingFlags.DeclaredOnly).Where(f => !f.IsStatic && !IsLeaf(f.FieldType)));
                }

                // What a reference is bound to is declared elsewhere in the same
                // data, or belongs to another assembly.
                if (type == _entityRef || type == _valRef)
                {
                    fields.Remove(Need(type.GetField("binding@", Any)));
                }

                plan = fields.ToArray();
                _plans.Add(type, plan);
            }

            return plan;
        }

        private object Origin(object range)
        {
            var file = (int)Get(range, "FileIndex");
            if (!_origins.TryGetValue(file, out var origin))
            {
                var start = Static(Type("FSharp.Compiler.Text.PositionModule"), "mkPos", 1, 0)!;
                origin = Static(Type("FSharp.Compiler.Text.RangeModule"), "mkFileIndexRange", file, start, start)!;
                _origins.Add(file, origin);
            }

            return origin;
        }

        /// <summary>
        /// Leaves out the closure classes, at every depth, and the methods a debug
        /// build makes of the inline functions it calls.
        /// </summary>
        /// <remarks>
        /// Both are named after a source line and called from method bodies only,
        /// which a reference assembly does not have. A dependant cannot name them:
        /// F# reserves the <c>@</c>, and the signature data does not list them, or
        /// they are kept.
        /// </remarks>
        private object WithoutGenerated(object types, HashSet<string> declared)
        {
            var il = Type("FSharp.Compiler.AbstractIL.IL");
            var kept = new List<object>();
            var changed = false;
            foreach (var type in (Array)Call(types, "AsArray")!)
            {
                var name = (string)Get(type!, "Name");
                var access = (TypeAttributes)Get(type!, "Attributes") & TypeAttributes.VisibilityMask;
                if (access is TypeAttributes.NestedAssembly or TypeAttributes.NestedPrivate &&
                    ClosureName.IsMatch(name) && !declared.Contains(name))
                {
                    changed = true;
                    continue;
                }

                var nested = Get(type!, "NestedTypes");
                var newNested = WithoutGenerated(nested, declared);
                var methods = Get(type!, "Methods");
                var allMethods = (Array)Call(methods, "AsArray")!;
                var keptMethods = allMethods.Cast<object>().Where(m => !InlineName.IsMatch((string)Get(m, "Name"))).ToList();
                if (ReferenceEquals(nested, newNested) && keptMethods.Count == allMethods.Length)
                {
                    kept.Add(type!);
                    continue;
                }

                var newMethods = Static(il, "mkILMethodsFromArray", ToArray(allMethods.GetType(), keptMethods))!;
                var with = Need(type!.GetType().GetMethod("With", Any));
                kept.Add(with.Invoke(type, with.GetParameters().Select(p => p.Name switch
                {
                    "nestedTypes" => Some(nested.GetType(), newNested),
                    "methods" => Some(methods.GetType(), newMethods),
                    _ => null,
                }).ToArray())!);
                changed = true;
            }

            return changed
                ? Static(il, "mkILTypeDefsFromArray", ToArray(Type("FSharp.Compiler.AbstractIL.IL+ILTypeDef").MakeArrayType(), kept))!
                : types;
        }

        private static Array ToArray(Type type, List<object> items)
        {
            var array = Array.CreateInstance(type.GetElementType()!, items.Count);
            for (var i = 0; i < items.Count; i++)
            {
                array.SetValue(items[i], i);
            }

            return array;
        }

        private object WithContent(object resource, byte[] content)
        {
            if (((string)Get(resource, "Name")).Contains("Compressed", StringComparison.Ordinal))
            {
                using var buffer = new MemoryStream();
                using (var deflate = new DeflateStream(buffer, CompressionLevel.Optimal))
                {
                    deflate.Write(content);
                }

                content = buffer.ToArray();
            }

            var storage = Static(Type("FSharp.Compiler.IO.ByteStorage"), "FromByteArray", content)!;
            return With(resource, ("Location", Static(Type("FSharp.Compiler.AbstractIL.IL+ILResourceLocation"), "NewLocal", storage)));
        }

        private static byte[] Bytes(object reader) => (byte[])Call(Call(reader, "Invoke", new object?[] { null })!, "ToArray")!;

        // Reflection over F# records, unions, options, lists and functions.

        private Type Type(string name) => _service.GetType(name, throwOnError: true)!;

        private static T Need<T>(T? value)
            where T : class => value ?? throw new MissingMemberException(typeof(T).Name);

        private static object? Field(object target, string name) =>
            Need(target.GetType().GetProperty(name, Any)).GetValue(target);

        private static object Get(object target, string name) => Need(Field(target, name));

        private static object? Call(object target, string name, params object?[] arguments) =>
            Need(target.GetType().GetMethods(Any).FirstOrDefault(m => m.Name == name && m.GetParameters().Length == arguments.Length))
                .Invoke(target, arguments);

        private static object? Static(Type type, string name, params object?[] arguments) =>
            Need(type.GetMethod(name, Any)).Invoke(null, arguments);

        private static object Case(Type record, string property, string name)
        {
            var union = Need(record.GetProperty(property, Any)).PropertyType;
            return Need(Need(union.GetProperty(name, Any)).GetValue(null));
        }

        private object Some(Type type, object value) => Activator.CreateInstance(_option.MakeGenericType(type), value)!;

        private object NewList(Type type, IEnumerable<object> items)
        {
            var list = _list.MakeGenericType(type);
            var result = Need(list.GetProperty("Empty", Any)).GetValue(null)!;
            foreach (var item in items.Reverse())
            {
                result = Static(list, "Cons", item, result)!;
            }

            return result;
        }

        /// <summary>The identity where the types agree, and otherwise a function that returns null, which is F#'s None.</summary>
        private object Function(Type function)
        {
            var arguments = function.GetGenericArguments();
            var body = Need(typeof(ReferenceNormalizer).GetMethod(arguments[0] == arguments[1] ? nameof(Same) : nameof(Nothing), Any))
                .MakeGenericMethod(arguments[0] == arguments[1] ? new[] { arguments[0] } : arguments);
            var converter = typeof(Converter<,>).MakeGenericType(arguments);
            return Need(function.GetMethod("FromConverter", Any)).Invoke(null, new object[] { body.CreateDelegate(converter) })!;
        }

        /// <summary>The F# function value of a method that writes one object.</summary>
        private object Pickler(MethodInfo write)
        {
            var parameters = write.GetParameters().Select(p => p.ParameterType).ToArray();
            var action = write.CreateDelegate(typeof(Action<,>).MakeGenericType(parameters));
            return Need(_list.Assembly.GetType("Microsoft.FSharp.Core.FuncConvert"))
                .GetMethods(Any)
                .Single(m => m.Name == "FromAction" && m.GetGenericArguments().Length == 2)
                .MakeGenericMethod(parameters)
                .Invoke(null, new object[] { action })!;
        }

        private static T Same<T>(T value) => value;

        private static TResult? Nothing<T, TResult>(T value) => default;

        /// <summary>Creates an F# record, and fails when its fields are not exactly the ones given.</summary>
        private static object New(Type record, params (string Name, object? Value)[] fields)
        {
            var constructor = record.GetConstructors(Any).Single(c => !c.IsStatic);
            var parameters = constructor.GetParameters();
            if (parameters.Length != fields.Length)
            {
                throw new MissingMemberException(record.Name);
            }

            return constructor.Invoke(parameters.Select(p => fields.Single(f => f.Name == p.Name).Value).ToArray());
        }

        private static object With(object record, params (string Name, object? Value)[] changes)
        {
            var constructor = record.GetType().GetConstructors(Any).Single(c => !c.IsStatic);
            return constructor.Invoke(constructor.GetParameters()
                .Select(p => changes.Any(c => Same(c.Name, p.Name)) ? changes.Single(c => Same(c.Name, p.Name)).Value : FieldIgnoringCase(record, p.Name!))
                .ToArray());

            static bool Same(string a, string? b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
        }

        private static object? FieldIgnoringCase(object record, string name) =>
            Need(record.GetType().GetProperties(Any).SingleOrDefault(p => string.Equals(p.Name, name, StringComparison.OrdinalIgnoreCase)))
                .GetValue(record);
    }
}
