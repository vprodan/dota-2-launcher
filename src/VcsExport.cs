// .NET startup hook for the stock Source2Viewer-CLI (ValveResourceFormat, VRF). It uses VRF's own
// classes, already loaded in the CLI process, to read facts out of the game's files:
//
//   DOTNET_STARTUP_HOOKS=VcsExport.dll VCS_MODE=<mode> VCS_OUTPUT=<new dir> ... Source2Viewer-CLI --version
//
// The app uses VCS_MODE=invoker (below) and VCS_MODE=shaders with VCS_MODULES; the experiments use
// VCS_MODE=shaders with VCS_STATICS. The other modes and switches are research tools for maintainers
// (reading what the game files hold when the engine table or the rules need work); the app never sets them.
//
// VCS_MODE=shaders (default): VCS_PACKAGES=<shaders_vulkan_dir.vpk>[;...] (read in place), or
//   VCS_SOURCE=<dir of extracted .vcs>. Writes VCS_OUTPUT/modules/<sha256>.spv (each
//   distinct SPIR-V module once) and VCS_OUTPUT/bindings.tsv (one row per static/dynamic combo that
//   has a shader). Optional VCS_MODULES limits which modules are written: "none" = only bindings.tsv,
//   or a file with one sha256 per line. Default: all. With VCS_STATICS=1 also statics.tsv: the
//   settings of every static combo that has a shader (what `--shader_list_combos` prints for a .vcs file).
//   With VCS_INPUTS=1 also vsinputs.tsv (vertex shader combo -> input signature index) and
//   vssigs.tsv (each signature's elements in order: name, semantic, D3D semantic name and index).
//   With VCS_RENDERSTATE=1 also renderstates.tsv: each pixel shader combo's blend, depth-stencil and
//   rasterizer state as VRF prints them. With VCS_DYNAMICS=1 also dynamics.tsv: every combo's dynamic
//   settings.
// VCS_MODE=materials: VCS_PACKAGES=<pak01_dir.vpk>[;<pak01_dir.vpk>...]. Writes materials.tsv: for every
//   material, the static combo of each program of its shader that the material selects (what
//   `--shader_list_combos` prints for a material), and whether that combo was compiled.
// VCS_MODE=particles: VCS_PACKAGES as above. Writes particles.tsv: for every renderer of every
//   particle system, its class, the values of the settings in ParticleKeys and how many textures it
//   names; and particlemodels.tsv: the models each model renderer draws and its override material.
// VCS_MODE=meshes: VCS_PACKAGES as above. Writes meshes.tsv (models) and meshes2.tsv (separate mesh
//   files): one row per vertex buffer of every mesh: its stride and its input layout fields
//   (semantic, index, DXGI format, offset, slot, slot type, instance step rate), in order.
//   Also drawcalls.tsv (every draw call: material, vertex buffers, the mesh's bone weights per vertex,
//   morphs, compressed normals, draw flags) and matgroups.tsv (each model's material groups, by position).
//   VCS_MODE=materials with VCS_MATPARAMS=1 also writes matparams.tsv (every material's int, texture, float
//   and vector parameters; about 140 MB).
//
// The hook exits the process itself: 0 = all files read, 3 = some failed (see stderr), 1 = none read
// (invoker: entries reused from the previous export count as read; no entries at all is 1 too).
// VRF has no public raw-bytecode API and is loaded at run time, so this uses reflection and
// `dynamic`; member names are from VRF 21.1.
using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;

internal static class StartupHook
{
    private static object Get(object o, string name) =>
        o.GetType().GetProperty(name)?.GetValue(o) ?? o.GetType().GetField(name)?.GetValue(o)
        ?? throw new MissingMemberException(o.GetType().FullName, name);

    private static Assembly Vrf => Assembly.Load("ValveResourceFormat");

    private static Type VrfType(string name) => Vrf.GetType(name, throwOnError: true)!;

    private static object? CallStatic(string type, string method, params object?[] args)
    {
        var t = VrfType(type);
        var m = t.GetMethods(BindingFlags.Public | BindingFlags.Static).First(x => x.Name == method
            && x.GetParameters().Length == args.Length
            && x.GetParameters().Zip(args).All(p => p.Second == null || p.First.ParameterType.IsInstanceOfType(p.Second)));
        return m.Invoke(null, args);
    }

    private static string Tsv(string? s) => (s ?? "").Replace('\t', ' ').Replace('\n', ' ').Replace('\r', ' ');

    public static void Initialize()
    {
        string mode = Environment.GetEnvironmentVariable("VCS_MODE") ?? "shaders";
        string output = Path.GetFullPath(Environment.GetEnvironmentVariable("VCS_OUTPUT") ?? "vcs-export");
        Directory.CreateDirectory(output);
        var (ok, failed) = mode switch
        {
            "shaders" => Shaders(output),
            "materials" => WithMaterialParams(output, () => ForEachResource(output, "materials.tsv", "vmat_c", MaterialsHeader, Material)),
            "particles" => WithParticleModels(output, () => ForEachResource(output, "particles.tsv", "vpcf_c", ParticlesHeader, Particle)),
            "invoker" => Invoker(output),
            "meshes" => WithDrawCalls(output, () => Add(ForEachResource(output, "meshes.tsv", "vmdl_c", MeshesHeader, Meshes), ForEachResource(output, "meshes2.tsv", "vmesh_c", MeshesHeader, Meshes))),
            _ => (0, 1),
        };
        if (mode is not ("shaders" or "materials" or "particles" or "meshes" or "invoker")) Console.Error.WriteLine($"VCS_EXPORT unknown VCS_MODE {mode}");
        Environment.Exit(ok == 0 ? 1 : failed > 0 ? 3 : 0);
    }

    // ---- shaders: SPIR-V modules, bindings and (optionally) static combo settings ----

    private static (int, int) Shaders(string output)
    {
        string modules = Path.Combine(output, "modules");
        Directory.CreateDirectory(modules);
        string? only = Environment.GetEnvironmentVariable("VCS_MODULES");
        HashSet<string>? wanted = string.IsNullOrEmpty(only) ? null
            : only == "none" ? new HashSet<string>() : new HashSet<string>(File.ReadAllLines(only).Select(l => l.Split('\t')[0]));
        bool listStatics = Environment.GetEnvironmentVariable("VCS_STATICS") == "1";
        bool listInputs = Environment.GetEnvironmentVariable("VCS_INPUTS") == "1";
        bool listStates = Environment.GetEnvironmentVariable("VCS_RENDERSTATE") == "1";
        bool listDynamics = Environment.GetEnvironmentVariable("VCS_DYNAMICS") == "1";

        var o = new ShaderSinks { Modules = modules, Wanted = wanted };
        int ok = 0, failed = 0;
        using var bindings = new StreamWriter(Path.Combine(output, "bindings.tsv"));
        bindings.WriteLine("vcs\tstatic_id\tdynamic_id\tsha256\tbytes");
        using var statics = listStatics ? new StreamWriter(Path.Combine(output, "statics.tsv")) : null;
        statics?.WriteLine("vcs\tstatic_id\tstatic_values");
        using var vsInputs = listInputs ? new StreamWriter(Path.Combine(output, "vsinputs.tsv")) : null;
        vsInputs?.WriteLine("vcs\tstatic_id\tdynamic_id\tsignature");
        using var vsSigs = listInputs ? new StreamWriter(Path.Combine(output, "vssigs.tsv")) : null;
        using var states = listStates ? new StreamWriter(Path.Combine(output, "renderstates.tsv")) : null;
        using var dynamics = listDynamics ? new StreamWriter(Path.Combine(output, "dynamics.tsv")) : null;
        dynamics?.WriteLine("vcs\tstatic_id\tdynamic_id\tdynamic_values");
        states?.WriteLine("vcs\tstatic_id\tdynamic_id\tblend\tdepth_stencil\trasterizer");
        vsSigs?.WriteLine("vcs\tsignature\telement\tname\tsemantic\td3d_name\td3d_index");
        (o.Bindings, o.Statics, o.VsInputs, o.VsSigs, o.States, o.Dynamics) = (bindings, statics, vsInputs, vsSigs, states, dynamics);

        // A list of "sha256 <tab> vcs" lines (modules.txt from fozsynth derive) also says which files hold
        // them, so only those files are read.
        HashSet<string>? files = string.IsNullOrEmpty(only) || only == "none" ? null
            : new HashSet<string>(File.ReadAllLines(only).Select(l => l.Split('\t')).Where(f => f.Length > 1).Select(f => f[1]), StringComparer.Ordinal);
        if (files != null && files.Count == 0) files = null;
        foreach (var (rel, open) in ShaderFiles())
        {
            if (files != null && !files.Contains(rel)) continue;
            try
            {
                using var stream = open();
                ShaderFile(rel, stream, o);
                ok++;
            }
            catch (Exception e)
            {
                failed++;
                Console.Error.WriteLine($"VCS_EXPORT_FAILED\t{rel}\t{e.GetBaseException().GetType().Name}: {e.GetBaseException().Message}");
            }
        }
        Console.WriteLine($"VCS_EXPORT files_ok={ok} files_failed={failed} rows={o.Rows} modules={o.Written.Count} statics={o.StaticRows}");
        return (ok, failed);
    }

    /// Where one shader file's facts go (null = not wanted); shared by the shaders and invoker modes.
    private sealed class ShaderSinks
    {
        public TextWriter? Bindings, Statics, VsInputs, VsSigs, States, Dynamics;
        /// invoker mode: one row per distinct module of the file with its SPIR-V facts (Reflect)
        public TextWriter? Reflection;
        public string? Modules;               // folder for <sha256>.spv files, null = none
        public HashSet<string>? Wanted;       // modules to write (null = all)
        public HashSet<string> Written = new(StringComparer.Ordinal);
        public long Rows, StaticRows;
    }

    /// One .vcs file: its bindings and, if wanted, settings, input signatures, render states and modules.
    private static void ShaderFile(string rel, Stream stream, ShaderSinks o)
    {
        var programType = VrfType("ValveResourceFormat.CompiledShader.VfxProgramData");
        var read = programType.GetMethod("Read", new[] { typeof(string), typeof(Stream) })
            ?? throw new MissingMethodException(programType.FullName, "Read(string, Stream)");
        var mappingType = VrfType("ValveResourceFormat.CompiledShader.ComboConfigMapping");
        string file = Path.GetFileName(rel);
        var program = Activator.CreateInstance(programType)!;
        var reflected = new HashSet<string>(StringComparer.Ordinal);
        try
        {
            read.Invoke(program, new object[] { file, stream });
            object? mapping = o.Statics != null ? Activator.CreateInstance(mappingType, program) : null;
            object? dynMapping = o.Dynamics != null ? Activator.CreateInstance(mappingType, program, true) : null;
            if (o.VsSigs != null)
                foreach (var sig in (Array)Get(program, "VsInputSignatures"))
                {
                    int e = 0;
                    foreach (var el in (Array)Get(sig!, "Elements"))
                        o.VsSigs.WriteLine(FormattableString.Invariant($"{rel}\t{Get(sig!, "Index")}\t{e++}\t{Get(el!, "Name")}\t{Get(el!, "Semantic")}\t{Get(el!, "D3DSemanticName")}\t{Get(el!, "D3DSemanticIndex")}"));
                }
            foreach (DictionaryEntry entry in (IDictionary)Get(program, "StaticComboEntries"))
            {
                // Static combos are stored compressed; Unserialize() decodes one.
                var combo = entry.Value!.GetType().GetMethod("Unserialize", Type.EmptyTypes)!.Invoke(entry.Value, null)!;
                var shaderFiles = (Array)Get(combo, "ShaderFiles");
                var hashes = new string?[shaderFiles.Length];
                var sizes = new int[shaderFiles.Length];
                foreach (var state in (Array)Get(combo, "DynamicComboRenderStates"))
                {
                    int index = (int)Get(state!, "ShaderFileId");
                    if (index < 0) continue; // -1: this dynamic combo has no shader
                    if (hashes[index] == null)
                    {
                        var code = (byte[])Get(shaderFiles.GetValue(index)!, "Bytecode"); // VfxShaderFileVulkan
                        hashes[index] = Convert.ToHexString(SHA256.HashData(code)).ToLowerInvariant();
                        sizes[index] = code.Length;
                        if (o.Modules != null && o.Written.Add(hashes[index]!) && (o.Wanted == null || o.Wanted.Contains(hashes[index]!)))
                            File.WriteAllBytes(Path.Combine(o.Modules, hashes[index] + ".spv"), code);
                        if (o.Reflection != null && reflected.Add(hashes[index]!))
                            o.Reflection.WriteLine($"{hashes[index]}\t{string.Join("\t", Reflect(code))}");
                    }
                    long dynamicId = (long)Get(state!, "DynamicComboId");
                    if (o.Dynamics != null)
                    {
                        var ds = (int[])mappingType.GetMethod("GetConfigState")!.Invoke(dynMapping, new object[] { dynamicId })!;
                        var dv = (string)CallStatic("ValveResourceFormat.CompiledShader.ShaderUtilHelpers", "FormatComboState", Get(program, "DynamicComboArray"), ds)!;
                        o.Dynamics.WriteLine(FormattableString.Invariant($"{rel}\t{entry.Key}\t{dynamicId}\t{dv}"));
                    }
                    if (o.States != null && state!.GetType().Name == "VfxRenderStateInfoPixelShader")
                    {
                        string Text(string member) { var v = state.GetType().GetProperty(member)?.GetValue(state); return v == null ? "" : v.ToString()!.Replace("\t", " ").Replace("\n", " "); }
                        // blend state of render target 0: a2c, enable, sRGB write, src, dst, op, src alpha, dst alpha, op alpha, write mask
                        string blend = "";
                        var b = state.GetType().GetProperty("BlendStateDesc")?.GetValue(state);
                        if (b != null)
                        {
                            string At(string m) { var v = b.GetType().GetProperty(m)!.GetValue(b)!; return v.GetType().GetProperty("Item")!.GetValue(v, new object[] { 0 })!.ToString()!; }
                            blend = string.Join(",", new[] { b.GetType().GetProperty("AlphaToCoverageEnable")!.GetValue(b)!.ToString()!,
                                At("BlendEnable"), At("SrgbWriteEnable"), At("SrcBlend"), At("DestBlend"), At("BlendOp"),
                                At("SrcBlendAlpha"), At("DestBlendAlpha"), At("BlendOpAlpha"), At("RenderTargetWriteMask") });
                        }
                        o.States.WriteLine(FormattableString.Invariant($"{rel}\t{entry.Key}\t{dynamicId}\t{blend}\t{Text("DepthStencilStateDesc")}\t{Text("RasterizerStateDesc")}"));
                    }
                    if (o.VsInputs != null && ((Array)Get(combo, "VsInputSignatureIndices")).Length > 0)
                    {
                        var sigIndex = combo.GetType().GetMethod("GetVsInputSignatureIndex")!.Invoke(combo, new object[] { dynamicId });
                        o.VsInputs.WriteLine(FormattableString.Invariant($"{rel}\t{entry.Key}\t{dynamicId}\t{sigIndex}"));
                    }
                    o.Bindings?.WriteLine(FormattableString.Invariant($"{rel}\t{entry.Key}\t{dynamicId}\t{hashes[index]}\t{sizes[index]}"));
                    o.Rows++;
                }
                // Like the CLI's listing: only static combos that have at least one shader.
                if (o.Statics != null && hashes.Any(h => h != null))
                {
                    var state = (int[])mappingType.GetMethod("GetConfigState")!.Invoke(mapping, new[] { entry.Key })!;
                    var values = (string)CallStatic("ValveResourceFormat.CompiledShader.ShaderUtilHelpers", "FormatComboState",
                        Get(program, "StaticComboArray"), state)!;
                    o.Statics.WriteLine(FormattableString.Invariant($"{rel}\t{entry.Key}\t{values}"));
                    o.StaticRows++;
                }
            }
        }
        finally { (program as IDisposable)?.Dispose(); }
    }

    /// The .vcs files to read: from the shader packages in VCS_PACKAGES (no extraction to disk),
    /// named <package>/<path in package>, or else every .vcs below the folder VCS_SOURCE.
    private static IEnumerable<(string rel, Func<Stream> open)> ShaderFiles()
    {
        var packages = (Environment.GetEnvironmentVariable("VCS_PACKAGES") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries);
        if (packages.Length == 0)
        {
            string source = Path.GetFullPath(Environment.GetEnvironmentVariable("VCS_SOURCE") ?? ".");
            var files = Directory.GetFiles(source, "*.vcs", SearchOption.AllDirectories);
            Array.Sort(files, StringComparer.Ordinal);
            foreach (var file in files)
                yield return (Path.GetRelativePath(source, file).Replace('\\', '/'), () => File.OpenRead(file));
            yield break;
        }
        // One order over all packages, by name, the same as for extracted folders: the order of the
        // rows matters to readers that take the first file a module appears in.
        var opened = packages.Select(vpk => (package: Path.GetFileName(Path.GetDirectoryName(Path.GetFullPath(vpk)))!, open: OpenPackage(vpk, "vcs"))).ToList();
        try
        {
            var all = opened.SelectMany(p => p.open.entries.Select(e => (rel: $"{p.package}/{e.path}", p.open.pkg, p.open.readEntry, e.entry)))
                .OrderBy(e => e.rel, StringComparer.Ordinal).ToList();
            foreach (var e in all)
                yield return (e.rel, () => new MemoryStream(ReadEntry(e.pkg, e.readEntry, e.entry)));
        }
        finally { foreach (var p in opened) ((IDisposable)p.open.pkg).Dispose(); }
    }

    private static (object pkg, List<(object entry, string path)> entries, MethodInfo readEntry) OpenPackage(string vpk, string extension)
    {
        var packageType = Assembly.Load("ValvePak").GetType("ValvePak.Package", throwOnError: true)!;
        var readEntry = packageType.GetMethods().First(m => m.Name == "ReadEntry" && m.GetParameters().Length == 3);
        dynamic pkg = Activator.CreateInstance(packageType)!;
        pkg.Read(vpk);
        IDictionary all = pkg.Entries;
        var entries = !all.Contains(extension) ? new List<(object, string)>()
            : ((IEnumerable)all[extension]!).Cast<object>()
                .Select(e => (e, (string)((dynamic)e).GetFullPath()))
                .OrderBy(e => e.Item2, StringComparer.Ordinal).ToList();
        return ((object)pkg, entries, readEntry);
    }

    private static byte[] ReadEntry(object pkg, MethodInfo readEntry, object entry)
    {
        var args = new object?[] { entry, null, true };
        readEntry.Invoke(pkg, args);
        return (byte[])args[1]!;
    }

    // ---- resources inside the game's packages ----

    private delegate void ResourceHandler(TextWriter output, string package, string path, dynamic block, object loader);

    /// Reads every resource of one type in the packages of VCS_PACKAGES and hands it to the handler.
    private static (int, int) ForEachResource(string output, string fileName, string extension, string header, ResourceHandler handle)
    {
        var packages = (Environment.GetEnvironmentVariable("VCS_PACKAGES") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries);
        var resourceType = VrfType("ValveResourceFormat.Resource");
        var loaderType = VrfType("ValveResourceFormat.IO.GameFileLoader");
        int ok = 0, failed = 0;
        using var writer = new StreamWriter(Path.Combine(output, fileName));
        writer.WriteLine(header);
        foreach (var vpk in packages)
        {
            string package = Path.GetFileName(Path.GetDirectoryName(Path.GetFullPath(vpk)))!; // dota, core
            var (pkg, list, readEntry) = OpenPackage(vpk, extension);
            // The loader finds gameinfo.gi above the package and mounts the game's other packages
            // (shaders among them), as the CLI does for a material inside a package.
            var loader = Activator.CreateInstance(loaderType, new object?[] { null, vpk, null })!;
            try
            {
                foreach (var (entry, path) in list)
                {
                    try
                    {
                        using var stream = new MemoryStream(ReadEntry(pkg, readEntry, entry));
                        dynamic resource = Activator.CreateInstance(resourceType)!;
                        try
                        {
                            resource.Read(stream, false);
                            handle(writer, package, path, resource.DataBlock, loader);
                        }
                        finally { ((IDisposable)resource).Dispose(); }
                        ok++;
                    }
                    catch (Exception e)
                    {
                        failed++;
                        Console.Error.WriteLine($"VCS_EXPORT_FAILED\t{package}/{path}\t{e.GetBaseException().GetType().Name}: {e.GetBaseException().Message}");
                    }
                }
            }
            finally
            {
                (loader as IDisposable)?.Dispose();
                ((IDisposable)pkg).Dispose();
            }
        }
        Console.WriteLine($"VCS_EXPORT {fileName} resources_ok={ok} resources_failed={failed}");
        return (ok, failed);
    }

    private static (int, int) Add((int, int) a, (int, int) b) => (a.Item1 + b.Item1, a.Item2 + b.Item2);
    private static (int, int) WithDrawCalls(string output, Func<(int, int)> run)
    {
        using var w = new StreamWriter(Path.Combine(output, "drawcalls.tsv"));
        w.WriteLine("package\tresource\tmesh\tmaterial\tbuffers\tbone_weights\tmorph\tcompressed\tflags\tbones");
        using var g = new StreamWriter(Path.Combine(output, "matgroups.tsv"));
        g.WriteLine("package\tresource\tgroup\tindex\tmaterial");
        DrawCalls = w; MaterialGroups = g;
        try { return run(); } finally { DrawCalls = null; MaterialGroups = null; }
    }

    // ---- meshes: vertex buffer layouts ----

    private const string MeshesHeader = "package\tresource\tmesh\tbuffer\tstride\tfields";
    private static TextWriter? DrawCalls, MaterialGroups;

    private static void Meshes(TextWriter output, string package, string path, dynamic block, object loader)
    {
        object? blockObject = block;
        string kind = blockObject?.GetType().Name ?? "";
        var meshes = new List<(string name, object mesh)>();
        if (kind == "Model")
        {
            foreach (var m in (IEnumerable)block.GetEmbeddedMeshes()) meshes.Add(((string)Get(m!, "Name"), Get(m!, "Mesh")));
            // material groups (skins): the same draw calls with other materials, position by position
            foreach (var grp in (IEnumerable)block.GetMaterialGroups())
            {
                dynamic gr = grp!;
                string gname = gr.Item1; string[] mats = gr.Item2;
                for (int k = 0; k < mats.Length; k++) MaterialGroups?.WriteLine($"{package}\t{path}\t{Tsv(gname)}\t{k}\t{Tsv(mats[k])}");
            }
        }
        else if (kind == "Mesh") meshes.Add(("", blockObject!));
        var kvx = VrfType("ValveResourceFormat.Serialization.KeyValues.KVObjectExtensions");
        var getArray = kvx.GetMethods().First(m => m.Name == "GetArray" && !m.IsGenericMethod && m.GetParameters().Length == 2);
        var getInt = kvx.GetMethods().First(m => m.Name == "GetInt32Property" && m.GetParameters().Length == 3);
        var materialOf = VrfType("ValveResourceFormat.ResourceTypes.Mesh").GetMethod("GetMaterialName")!;
        var compressedOf = VrfType("ValveResourceFormat.ResourceTypes.Mesh").GetMethod("IsCompressedNormalTangent")!;
        foreach (var (name, mesh) in meshes)
        {
            // draw calls: material, the vertex buffers they read, and the mesh facts the engine
            // turns into per-draw shader options (bone weights per vertex, morphs, compressed normals)
            var data = Get(mesh, "Data");
            int boneWeights = BoneWeights(data), bones = Bones(data);
            bool morph = HasMorph(data, mesh);
            foreach (var so in (IEnumerable)getArray.Invoke(null, new[] { data, "m_sceneObjects" })!)
                foreach (var dc in (IEnumerable)getArray.Invoke(null, new[] { so!, "m_drawCalls" })!)
                {
                    var buffers = new List<string>();
                    foreach (var vb in (IEnumerable)getArray.Invoke(null, new[] { dc!, "m_vertexBuffers" })!)
                        buffers.Add(getInt.Invoke(null, new[] { vb!, "m_hBuffer", (object)0 })!.ToString()!);
                    DrawCalls?.WriteLine($"{package}\t{path}\t{name}\t{materialOf.Invoke(null, new[] { dc })}\t{string.Join(",", buffers)}\t{boneWeights}\t{morph}\t{compressedOf.Invoke(null, new[] { dc })}\t{Tsv(DrawFlags(dc!))}\t{bones}");
                }
            dynamic vbib = Get(mesh, "VBIB");
            int i = 0;
            foreach (var vb in (IEnumerable)vbib.VertexBuffers)
            {
                var fields = new List<string>();
                foreach (var f in (Array)Get(vb!, "InputLayoutFields"))
                    fields.Add(FormattableString.Invariant($"{Get(f!, "SemanticName")}:{Get(f!, "SemanticIndex")}:{Get(f!, "Format")}:{Get(f!, "Offset")}:{Get(f!, "Slot")}:{Get(f!, "SlotType")}:{Get(f!, "InstanceStepRate")}"));
                output.WriteLine(FormattableString.Invariant($"{package}\t{path}\t{name}\t{i++}\t{Get(vb!, "ElementSizeInBytes")}\t{string.Join(",", fields)}"));
            }
        }
    }


    /// m_skeleton.m_nBoneWeightCount of a mesh (0 when it has no skeleton).
    private static int BoneWeights(object data)
    {
        foreach (var (k, v) in Children(data))
            if (k == "m_skeleton")
                foreach (var (k2, v2) in Children(v!))
                    if (k2 == "m_nBoneWeightCount") return int.Parse(Value(v2), CultureInfo.InvariantCulture);
        return 0;
    }

    /// Number of bones in the mesh's m_skeleton (0 without one).
    private static int Bones(object data)
    {
        foreach (var (k, v) in Children(data))
            if (k == "m_skeleton")
                foreach (var (k2, v2) in Children(v!))
                    if (k2 == "m_bones") { dynamic a = v2; return a.IsArray ? ((ICollection)a.Elements).Count : 0; }
        return 0;
    }

    /// Whether a mesh has morph targets (m_morphSet named, or an embedded morph block).
    private static bool HasMorph(object data, object mesh)
    {
        foreach (var (k, v) in Children(data))
            if (k == "m_morphSet" && Value(v).Length > 0) return true;
        try { return Get(mesh, "MorphData") != null; } catch { return false; }
    }

    /// The draw call's flag fields (m_nFlags and any m_b* booleans) as name=value pairs.
    private static string DrawFlags(object dc)
    {
        var parts = new List<string>();
        foreach (var (k, v) in Children(dc))
            if (k == "m_nFlags" || k.StartsWith("m_b", StringComparison.Ordinal)) parts.Add($"{k}={Value(v)}");
        return string.Join(",", parts);
    }

    // ---- materials: the static combo each material selects ----

    private const string MaterialsHeader = "package\tmaterial\tshader\tprogram\tvcs\tstatic_id\tcompiled";

    // VCS_QUALITY=<n>: the user's shader quality (video.txt, setting.shaderquality). The material's static combo is
    // resolved with S_SHADER_QUALITY at that level: the shaders' own rules strip what needs quality 1 (hero's specular
    // cube map and warps, global_lit_simple's specular and normal-map combos) when it is resolved at 0, the default
    // (FINDINGS 2026-11-25, "Why fozsynth derive --quality 1 loses coverage"). Unset or 0: exactly as before.
    private static readonly int ShaderQuality = int.TryParse(Environment.GetEnvironmentVariable("VCS_QUALITY"), out var q) && q > 0 ? q : 0;
    private static readonly Dictionary<string, byte>? QualityParams = ShaderQuality > 0
        ? new Dictionary<string, byte> { ["S_SHADER_QUALITY"] = (byte)ShaderQuality } : null;
    /// Appended to a material's version in the manifest at a level above 0 (":q1"), so an export made at another
    /// level is never reused for a material, and the manifest names the level (the app checks it before deriving).
    private static readonly string QualityTag = ShaderQuality > 0 ? $":q{ShaderQuality}" : "";

    private static void Material(TextWriter output, string package, string path, dynamic block, object loader)
    {
        if (((object)block)?.GetType().Name != "Material") return;
        string shaderName = block.ShaderName;
        LastShader = shaderName;
        dynamic shader = ((dynamic)loader).LoadShader(shaderName);
        object? features = shader.Features;
        if (features == null) // a tools shader that is not in the install; the CLI skips these too
        {
            Console.Error.WriteLine($"VCS_EXPORT_SKIPPED\t{package}/{path}\tshader {shaderName} not in the install");
            return;
        }
        var featureState = CallStatic("ValveResourceFormat.IO.ShaderDataProvider", "GetMaterialFeatureState", (object)block);
        foreach (dynamic program in (IEnumerable)shader)
        {
            string type = program.VcsProgramType.ToString();
            if (type is "Features" or "PixelShaderRenderState") continue;
            var entries = (IDictionary)program.StaticComboEntries;
            if (entries.Count == 0) continue;
            var resolved = CallStatic("ValveResourceFormat.IO.ShaderDataProvider", "ResolveStaticConfiguration",
                features, (object)program, featureState, QualityParams)!;
            long id = (long)resolved.GetType().GetField("Item2")!.GetValue(resolved)!;
            string abbrev = (string)CallStatic("ValveResourceFormat.CompiledShader.ShaderUtilHelpers", "ComputeVcsProgramType", (object)program.VcsProgramType)!;
            string vcs = Path.GetFileName((string?)program.FilenamePath ?? "");
            output.WriteLine(FormattableString.Invariant(
                $"{package}\t{Tsv(path)}\t{Tsv(shaderName)}\t{abbrev}\t{Tsv(vcs)}\t{id}\t{(entries.Contains(id) ? 1 : 0)}"));
        }
        if (MaterialParams != null)
        {
            // the material's own parameters (the engine sets some per-draw options from them)
            foreach (var (kind, dict) in new (string, IDictionary)[] { ("int", (IDictionary)block.IntParams), ("tex", (IDictionary)block.TextureParams),
                         ("intattr", (IDictionary)block.IntAttributes), ("float", (IDictionary)block.FloatParams), ("vec", (IDictionary)block.VectorParams) })
                foreach (DictionaryEntry e in dict)
                    MaterialParams.WriteLine(FormattableString.Invariant($"{package}\t{Tsv(path)}\t{kind}\t{Tsv((string)e.Key)}\t{Tsv(Convert.ToString(e.Value, CultureInfo.InvariantCulture))}"));
            if (((IDictionary)block.DynamicParams).Count > 0 || ((IDictionary)block.DynamicTextureParams).Count > 0)
                foreach (DictionaryEntry e in (IDictionary)block.DynamicParams)
                    MaterialParams.WriteLine($"{package}\t{Tsv(path)}\tdyn\t{Tsv((string)e.Key)}\t");
        }
    }
    private static TextWriter? MaterialParams;
    private static (int, int) WithMaterialParams(string output, Func<(int, int)> run)
    {
        if (Environment.GetEnvironmentVariable("VCS_MATPARAMS") != "1") return run();
        using var w = new StreamWriter(Path.Combine(output, "matparams.tsv"));
        w.WriteLine("package\tmaterial\tkind\tname\tvalue");
        MaterialParams = w;
        try { return run(); } finally { MaterialParams = null; }
    }

    // ---- particles: the settings of every renderer ----

    // Renderer settings that select static combos of the particle shaders (names from libparticles).
    private static readonly string[] ParticleKeys =
    {
        "m_bBlendFramesSeq0", "m_bSaturateColorPreAlphaBlend", "m_bMaxLuminanceBlendingSequence0",
        "m_nHSVShiftControlPoint", "m_bRefract", "m_bRefractSolid", "m_nRefractBlurRadius", "m_nOutputBlendMode",
        "m_nOrientationType", "m_bFogParticles", "m_bAnimateInFPS", "m_bTintByFOW", "m_bTintByGlobalLight",
    };

    private static readonly string ParticlesHeader =
        "package\tparticle\trenderer\tclass\t" + string.Join("\t", ParticleKeys) + "\ttextures_nested\ttexture_top";

    private static string Value(dynamic v)
    {
        string type = v.ValueType.ToString();
        if (type == "Boolean") return v.ToBoolean() ? "true" : "false";
        if (v.IsArray || v.IsCollection) return "{}";
        return Tsv((string)v.ToString(CultureInfo.InvariantCulture));
    }

    private static IEnumerable<(string key, object value)> Children(object node)
    {
        foreach (object kv in (IEnumerable)node) { dynamic d = kv; yield return ((string)d.Key, (object)d.Value); }
    }

    /// Texture references below a renderer: every m_hTexture key inside its nested blocks.
    private static int Textures(object o)
    {
        dynamic node = o;
        int n = 0;
        if (node.IsArray) { foreach (object e in (IEnumerable)node.Elements) n += Textures(e); }
        else if (node.IsCollection)
        {
            foreach (var (key, value) in Children((object)node)) { if (key == "m_hTexture") n++; n += Textures((object)value); }
        }
        return n;
    }

    private static TextWriter? ParticleModels;
    private static (int, int) WithParticleModels(string output, Func<(int, int)> run)
    {
        using var w = new StreamWriter(Path.Combine(output, "particlemodels.tsv"));
        w.WriteLine("package\tparticle\trenderer\tmodel\toverride_material");
        ParticleModels = w;
        try { return run(); } finally { ParticleModels = null; }
    }

    private static void Particle(TextWriter output, string package, string path, dynamic block, object loader)
    {
        if (((object)block)?.GetType().Name != "ParticleSystem") return;
        dynamic data = block.Data; // as stored (not upgraded), the same tree the decompiled text shows
        if (!data.ContainsKey("m_Renderers")) return;
        dynamic renderers = data["m_Renderers"];
        if (!renderers.IsArray) return;
        int index = 0;
        foreach (dynamic r in (IEnumerable)renderers.Elements)
        {
            string cls = r.ContainsKey("_class") ? Value(r["_class"]) : "";
            var values = ParticleKeys.Select(k => r.ContainsKey(k) ? Value(r[k]) : "");
            int nested = 0;
            foreach (var (key, value) in Children((object)r)) nested += Textures((object)value);
            int top = r.ContainsKey("m_hTexture") ? 1 : 0;
            if (cls == "C_OP_RenderModels" && ParticleModels != null)
            {
                // models a model renderer draws, and the material it draws them with instead of their own
                string over = r.ContainsKey("m_hOverrideMaterial") ? Value(r["m_hOverrideMaterial"]) : "";
                if (r.ContainsKey("m_ModelList") && r["m_ModelList"].IsArray)
                    foreach (dynamic e in (IEnumerable)r["m_ModelList"].Elements)
                        if (e.IsCollection && e.ContainsKey("m_model"))
                            ParticleModels.WriteLine($"{package}\t{Tsv(path)}\t{index}\t{Value(e["m_model"])}\t{over}");
            }
            output.WriteLine(FormattableString.Invariant(
                $"{package}\t{Tsv(path)}\t{index}\t{cls}\t{string.Join("\t", values)}\t{nested}\t{top}"));
            index++;
        }
    }

    // ---- invoker: everything the Invoker derivation reads, in one file, re-read only where the game changed ----
    //
    // VCS_MODE=invoker VCS_OUTPUT=<dir> VCS_SHADER_PACKAGES=<shaders_vulkan_dir.vpk;...>
    //   VCS_PACKAGES=<pak01_dir.vpk;...> VCS_MAP_PACKAGES=<maps/x.vpk;...> [VCS_QUALITY=<shader quality>]
    // Writes <dir>/invoker-export.bin and <dir>/invoker-export.manifest. A package's directory stores a
    // CRC32 per entry; the manifest lists every entry read with that CRC ("kind <tab> key <tab> version").
    // On the next run only new or changed entries are read again, the others are copied from the previous
    // export; when nothing changed nothing is written (prints "VCS_EXPORT invoker unchanged").
    // A material's version also names its shader and the CRCs of that shader's files, since the
    // static combo it selects is resolved against them.
    //
    // File: "INVX" + u32 version, then sections in a fixed order (the order of the TSV tables an
    // unpublished Python prototype read): u8 kind, string key, string version, u32 raw length, u32 stored length, payload
    // (zlib when stored < raw). Payload: varint string count, strings, then rows until the end: u8 table,
    // varint field count, varint string index per field. Strings: varint byte length + UTF-8.
    // Kinds and tables (each row is the line VCS_MODE=shaders/materials/particles/meshes writes):
    //   S shader file:   b bindings, s statics, i vsinputs, g vssigs, d dynamics, m modules (sha256,
    //                    entry point, vertex inputs, outputs, stage inputs, descriptors; see Reflect)
    //   M material:      r materials.tsv row
    //   P particle:      r particles.tsv row, o particlemodels.tsv row
    //   G model/mesh of the pak01 packages, H of the map packages: v meshes.tsv row, c drawcalls, g matgroups

    private sealed class Item
    {
        public char Kind; public string Key = ""; public string Version = "";
        public Func<(string version, byte[] payload)>? Build;
    }

    private sealed class Payload
    {
        private readonly Dictionary<string, int> ids = new(StringComparer.Ordinal);
        private readonly List<string> strings = new();
        private readonly MemoryStream rows = new();
        public void Lines(char table, string text)
        {
            foreach (var line in text.Split('\n'))
            {
                string l = line.TrimEnd('\r');
                if (l.Length == 0) continue;
                var fields = l.Split('\t');
                rows.WriteByte((byte)table);
                Varint(rows, fields.Length);
                foreach (var f in fields)
                {
                    if (!ids.TryGetValue(f, out int id)) { id = strings.Count; ids[f] = id; strings.Add(f); }
                    Varint(rows, id);
                }
            }
        }
        public byte[] ToArray()
        {
            var m = new MemoryStream();
            Varint(m, strings.Count);
            foreach (var s in strings) Str(m, s);
            rows.Position = 0; rows.CopyTo(m);
            return m.ToArray();
        }
    }

    private static void Varint(Stream s, long v)
    {
        ulong u = (ulong)v;
        while (u >= 0x80) { s.WriteByte((byte)(u | 0x80)); u >>= 7; }
        s.WriteByte((byte)u);
    }
    private static void Str(Stream s, string v) { var b = System.Text.Encoding.UTF8.GetBytes(v); Varint(s, b.Length); s.Write(b, 0, b.Length); }
    private static long ReadVarint(BinaryReader r)
    {
        long v = 0; int shift = 0; byte b;
        do
        {
            if (shift > 63) throw new InvalidDataException("varint too long");
            b = r.ReadByte(); v |= (long)(b & 0x7f) << shift; shift += 7;
        } while ((b & 0x80) != 0);
        return v;
    }
    /// Exactly n bytes, or an exception (BinaryReader.ReadBytes returns fewer at the end of the stream).
    private static byte[] ReadExactly(BinaryReader r, long n)
    {
        if (n < 0 || n > int.MaxValue) throw new InvalidDataException($"bad length {n}");
        var b = r.ReadBytes((int)n);
        if (b.Length != n) throw new EndOfStreamException($"{n} bytes expected, {b.Length} left");
        return b;
    }
    private static string ReadStr(BinaryReader r) => System.Text.Encoding.UTF8.GetString(ReadExactly(r, ReadVarint(r)));

    private static byte[] Zlib(byte[] raw)
    {
        var m = new MemoryStream();
        using (var z = new System.IO.Compression.ZLibStream(m, System.IO.Compression.CompressionLevel.Fastest, true)) z.Write(raw, 0, raw.Length);
        return m.ToArray();
    }
    private static bool zlibBroken;
    private static byte[] Store(byte[] raw)
    {
        if (zlibBroken || raw.Length < 64) return raw;
        try { var z = Zlib(raw); return z.Length < raw.Length ? z : raw; }
        catch (Exception) { zlibBroken = true; return raw; } // trimmed out of this CLI build: store as is
    }

    private static (int, int) Invoker(string output)
    {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        string bin = Path.Combine(output, "invoker-export.bin"), manifestPath = Path.Combine(output, "invoker-export.manifest");
        string[] List(string v) => (Environment.GetEnvironmentVariable(v) ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries);
        string Package(string vpk) => Path.GetFileName(Path.GetDirectoryName(Path.GetFullPath(vpk)))!;

        // previous manifest and sections
        var previous = new Dictionary<string, string>(StringComparer.Ordinal);
        if (File.Exists(manifestPath))
            foreach (var line in File.ReadLines(manifestPath))
            {
                var f = line.Split('\t');
                if (f.Length == 3) previous[f[0] + "\t" + f[1]] = f[2];
            }

        var packageType = Assembly.Load("ValvePak").GetType("ValvePak.Package", throwOnError: true)!;
        var readEntry = packageType.GetMethods().First(m => m.Name == "ReadEntry" && m.GetParameters().Length == 3);
        var opened = new List<object>();
        object Open(string vpk) { dynamic p = Activator.CreateInstance(packageType)!; p.Read(vpk); opened.Add((object)p); return (object)p; }
        List<(object entry, string path, uint crc)> Entries(object pkg, string ext)
        {
            IDictionary all = ((dynamic)pkg).Entries;
            if (!all.Contains(ext)) return new();
            return ((IEnumerable)all[ext]!).Cast<object>().Select(e => (e, (string)((dynamic)e).GetFullPath(), (uint)((dynamic)e).CRC32))
                .OrderBy(e => e.Item2, StringComparer.Ordinal).ToList();
        }
        string Hex(uint crc) => crc.ToString("x8", CultureInfo.InvariantCulture);
        int ok = 0, failed = 0;
        // the version recorded for an entry: a failed one gets a version no entry has, so the next run reads it again
        string Recorded(string version, bool good) { if (good) return version; failed++; return version + ":failed"; }
        var items = new List<Item>();
        var loaders = new Dictionary<string, object>();
        try
        {
            // shaders: one order over all packages by "<package>/<path>", as ShaderFiles()
            var shaderEntries = List("VCS_SHADER_PACKAGES").Select(vpk => (package: Package(vpk), pkg: Open(vpk)))
                .SelectMany(p => Entries(p.pkg, "vcs").Select(e => (rel: $"{p.package}/{e.path}", p.pkg, e.entry, e.crc)))
                .OrderBy(e => e.rel, StringComparer.Ordinal).ToList();
            foreach (var e in shaderEntries)
            {
                var (rel, pkg, entry) = (e.rel, e.pkg, e.entry);
                items.Add(new Item { Kind = 'S', Key = rel, Version = Hex(e.crc), Build = () =>
                {
                    var o = new ShaderSinks { Bindings = new StringWriter(), Statics = new StringWriter(), VsInputs = new StringWriter(),
                                              VsSigs = new StringWriter(), Dynamics = new StringWriter(), Reflection = new StringWriter() };
                    using (var stream = new MemoryStream(ReadEntry(pkg, readEntry, entry))) ShaderFile(rel, stream, o);
                    var p = new Payload();
                    p.Lines('g', o.VsSigs.ToString()!); p.Lines('s', o.Statics.ToString()!); p.Lines('b', o.Bindings.ToString()!);
                    p.Lines('i', o.VsInputs.ToString()!); p.Lines('d', o.Dynamics.ToString()!); p.Lines('m', o.Reflection.ToString()!);
                    return (Hex(e.crc), p.ToArray());
                } });
            }
            // the shader files' CRCs by file name, for the materials' versions
            var shaderCrcs = shaderEntries.GroupBy(e => Path.GetFileName(e.rel)).ToDictionary(g => g.Key, g => string.Join(",", g.Select(x => Hex(x.crc))), StringComparer.Ordinal);
            var stemDigest = new Dictionary<string, string>(StringComparer.Ordinal);
            string Digest(string stem)
            {
                if (stemDigest.TryGetValue(stem, out var d)) return d;
                var text = string.Join(";", shaderCrcs.Where(kv => kv.Key.StartsWith(stem + "_vulkan_", StringComparison.Ordinal)).OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv => kv.Key + "=" + kv.Value));
                return stemDigest[stem] = Convert.ToHexString(SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(text))).Substring(0, 16).ToLowerInvariant();
            }

            var resourceType = VrfType("ValveResourceFormat.Resource");
            var loaderType = VrfType("ValveResourceFormat.IO.GameFileLoader");
            // one resource through a handler (the same handlers as the TSV modes), its lines as payload rows
            (byte[] payload, bool ok) Resource(string vpk, object pkg, object entry, string path, ResourceHandler handle, char table0, params (char table, StringWriter w)[] extra)
            {
                var main = new StringWriter();
                bool good = true;
                if (!loaders.TryGetValue(vpk, out var loader)) loaders[vpk] = loader = Activator.CreateInstance(loaderType, new object?[] { null, vpk, null })!;
                (DrawCalls, MaterialGroups, ParticleModels) = (extra.FirstOrDefault(x => x.table == 'c').w, extra.FirstOrDefault(x => x.table == 'g').w, extra.FirstOrDefault(x => x.table == 'o').w);
                try
                {
                    using var stream = new MemoryStream(ReadEntry(pkg, readEntry, entry));
                    dynamic resource = Activator.CreateInstance(resourceType)!;
                    try { resource.Read(stream, false); handle(main, Package(vpk), path, resource.DataBlock, loader); }
                    finally { ((IDisposable)resource).Dispose(); }
                }
                catch (Exception e)
                {
                    good = false;
                    Console.Error.WriteLine($"VCS_EXPORT_FAILED\t{Package(vpk)}/{path}\t{e.GetBaseException().GetType().Name}: {e.GetBaseException().Message}");
                }
                finally { (DrawCalls, MaterialGroups, ParticleModels) = (null, null, null); }
                var p = new Payload();
                p.Lines(table0, main.ToString());
                foreach (var (table, w) in extra) p.Lines(table, w.ToString());
                return (p.ToArray(), good);
            }

            var resourcePackages = List("VCS_PACKAGES").Select(vpk => (vpk, pkg: Open(vpk))).ToList();
            var mapPackages = List("VCS_MAP_PACKAGES").OrderBy(v => Path.GetFileName(v), StringComparer.Ordinal).Select(vpk => (vpk, pkg: Open(vpk))).ToList();
            foreach (var (vpk, pkg) in resourcePackages)
                foreach (var (entry, path, crc) in Entries(pkg, "vmat_c"))
                {
                    string key = $"{Package(vpk)}:{path}";
                    string crcHex = Hex(crc);
                    // the shader is known from the previous run; a changed material is read anyway
                    string version = crcHex;
                    if (previous.TryGetValue("M\t" + key, out var pv) && pv.StartsWith(crcHex + ":", StringComparison.Ordinal))
                    {
                        var stem = pv.Split(':')[1];
                        version = $"{crcHex}:{stem}:{Digest(stem)}{QualityTag}";
                    }
                    items.Add(new Item { Kind = 'M', Key = key, Version = version, Build = () =>
                    {
                        LastShader = "";
                        var (payload, good) = Resource(vpk, pkg, entry, path, Material, 'r');
                        string stem = Path.GetFileNameWithoutExtension(LastShader);
                        return (Recorded($"{crcHex}:{stem}:{Digest(stem)}{QualityTag}", good), payload);
                    } });
                }
            foreach (var (vpk, pkg) in resourcePackages)
                foreach (var (entry, path, crc) in Entries(pkg, "vpcf_c"))
                    items.Add(new Item { Kind = 'P', Key = $"{Package(vpk)}:{path}", Version = Hex(crc), Build = () =>
                    {
                        var (payload, good) = Resource(vpk, pkg, entry, path, Particle, 'r', ('o', new StringWriter()));
                        return (Recorded(Hex(crc), good), payload);
                    } });
            foreach (var (kind, packages) in new[] { ('G', resourcePackages), ('H', mapPackages) })
                foreach (var ext in new[] { "vmdl_c", "vmesh_c" })
                    foreach (var (vpk, pkg) in packages)
                        foreach (var (entry, path, crc) in Entries(pkg, ext))
                            items.Add(new Item { Kind = kind, Key = $"{(kind == 'H' ? Path.GetFileName(vpk) : Package(vpk))}:{path}", Version = Hex(crc), Build = () =>
                            {
                                var (payload, good) = Resource(vpk, pkg, entry, path, Meshes, 'v', ('c', new StringWriter()), ('g', new StringWriter()));
                                return (Recorded(Hex(crc), good), payload);
                            } });

            Console.WriteLine($"VCS_EXPORT invoker listed {items.Count} entries in {clock.ElapsedMilliseconds} ms");
            if (previous.Count == items.Count && items.All(i => previous.TryGetValue(i.Kind + "\t" + i.Key, out var v) && v == i.Version) && File.Exists(bin))
            {
                Console.WriteLine($"VCS_EXPORT invoker unchanged entries={items.Count} ms={clock.ElapsedMilliseconds}");
                return (items.Count > 0 ? 1 : 0, 0);
            }

            // sections of the previous export, to copy where unchanged
            var old = new Dictionary<string, (string version, byte[] stored, uint raw)>(StringComparer.Ordinal);
            if (File.Exists(bin))
                try
                {
                    using var r = new BinaryReader(File.OpenRead(bin));
                    if (r.ReadUInt32() == 0x58564e49 && r.ReadUInt32() == 1)
                        while (r.BaseStream.Position < r.BaseStream.Length)
                        {
                            char kind = (char)r.ReadByte(); string key = ReadStr(r), version = ReadStr(r);
                            uint raw = r.ReadUInt32(), stored = r.ReadUInt32();
                            old[kind + "\t" + key] = (version, ReadExactly(r, stored), raw);
                        }
                }
                catch (Exception e) { Console.Error.WriteLine($"VCS_EXPORT previous export unreadable ({e.Message}), reading everything"); old.Clear(); }

            string tmp = bin + ".new";
            int reused = 0, read = 0;
            var manifest = new System.Text.StringBuilder();
            using (var w = new BinaryWriter(File.Create(tmp)))
            {
                w.Write(0x58564e49u); w.Write(1u); // "INVX", format 1
                foreach (var item in items)
                {
                    string id = item.Kind + "\t" + item.Key, version;
                    byte[] stored; uint raw;
                    if (old.TryGetValue(id, out var o) && o.version == item.Version) { (version, stored, raw) = o; reused++; }
                    else
                    {
                        byte[] payload;
                        try { (version, payload) = item.Build!(); if (!version.EndsWith(":failed", StringComparison.Ordinal)) ok++; }
                        catch (Exception e)
                        {
                            version = Recorded(item.Version, false); payload = new Payload().ToArray();
                            Console.Error.WriteLine($"VCS_EXPORT_FAILED\t{item.Key}\t{e.GetBaseException().GetType().Name}: {e.GetBaseException().Message}");
                        }
                        raw = (uint)payload.Length; stored = Store(payload); read++;
                    }
                    w.Write((byte)item.Kind); Str(w.BaseStream, item.Key); Str(w.BaseStream, version);
                    w.Write(raw); w.Write((uint)stored.Length); w.Write(stored);
                    manifest.Append(item.Kind).Append('\t').Append(item.Key).Append('\t').Append(version).Append('\n');
                }
            }
            File.Move(tmp, bin, true);
            File.WriteAllText(manifestPath, manifest.ToString());
            Console.WriteLine($"VCS_EXPORT invoker entries={items.Count} read={read} reused={reused} failed={failed} bytes={new FileInfo(bin).Length} ms={clock.ElapsedMilliseconds}");
            return (ok + reused, failed); // reused entries count as read; all failed or no entries: exit 1
        }
        finally
        {
            foreach (var l in loaders.Values) (l as IDisposable)?.Dispose();
            foreach (var p in opened) ((IDisposable)p).Dispose();
        }
    }

    private static string LastShader = "";

    /// SPIR-V facts the derivation needs, as text: entry point name; vertex inputs "loc:f3,..."; outputs
    /// and stage inputs "loc.comp:f3,..."; descriptors "set.binding.type.count,..." (Vulkan descriptor
    /// type, -1 unknown; count 0 = runtime array). Same rules as the prototype's reflection step.
    private static string[] Reflect(byte[] code)
    {
        int n = code.Length / 4;
        var w = new uint[n];
        Buffer.BlockCopy(code, 0, w, 0, n * 4);
        string entry = "main"; bool haveEntry = false;
        var set = new Dictionary<uint, uint>(); var binding = new Dictionary<uint, uint>();
        var loc = new Dictionary<uint, uint>(); var comp = new Dictionary<uint, uint>();
        var builtin = new HashSet<uint>(); var bufBlock = new HashSet<uint>();
        var types = new Dictionary<uint, (uint op, uint[] a)>(); var consts = new Dictionary<uint, uint>();
        var vars = new List<(uint id, uint ptr, uint sc)>(); var varIndex = new Dictionary<uint, int>();
        for (int i = 5; i < n;)
        {
            uint op = w[i] & 0xffff; int len = (int)(w[i] >> 16);
            if (len == 0) break;
            var a = new uint[Math.Max(0, Math.Min(len - 1, n - i - 1))];
            Array.Copy(w, i + 1, a, 0, a.Length);
            if (op == 15 && !haveEntry && a.Length > 2)
            {
                var bytes = new List<byte>();
                for (int k = 2; k < a.Length; k++) for (int s = 0; s < 4; s++) bytes.Add((byte)(a[k] >> (8 * s)));
                int z = bytes.IndexOf(0);
                entry = System.Text.Encoding.UTF8.GetString(bytes.ToArray(), 0, z < 0 ? bytes.Count : z); haveEntry = true;
            }
            else if (op == 71 && a.Length > 1)
            {
                uint t = a[0], d = a[1];
                if (d == 34 && a.Length > 2) set[t] = a[2];
                else if (d == 33 && a.Length > 2) binding[t] = a[2];
                else if (d == 30 && a.Length > 2) loc[t] = a[2];
                else if (d == 31 && a.Length > 2) comp[t] = a[2];
                else if (d == 11) builtin.Add(t);
                else if (d == 3) bufBlock.Add(t);
            }
            else if (((op >= 19 && op <= 30) || op == 32) && a.Length > 0) types[a[0]] = (op, a.Skip(1).ToArray());
            else if (op == 43 && a.Length > 1) consts[a[1]] = a.Length > 2 ? a[2] : 0;
            else if (op == 59 && a.Length > 2)
            {
                if (varIndex.TryGetValue(a[1], out int at)) vars[at] = (a[1], a[0], a[2]);
                else { varIndex[a[1]] = vars.Count; vars.Add((a[1], a[0], a[2])); }
            }
            i += len;
        }
        // type lookups limited to the ops each prototype function collected
        (uint op, uint[] a)? T(uint id, params uint[] ops) => types.TryGetValue(id, out var x) && (ops.Length == 0 || ops.Contains(x.op)) ? x : null;
        uint Pointee(uint ptr) { var p = types[ptr]; return p.a[1]; }
        string Scalar(uint t, uint[] ops)
        {
            int size = 1;
            var v = T(t, ops);
            if (v != null && v.Value.op == 23) { size = (int)v.Value.a[1]; t = v.Value.a[0]; }
            var s = T(t, ops);
            uint sop = s?.op ?? 0; var ar = s?.a ?? Array.Empty<uint>();
            return (sop == 22 ? "f" : ar.Length > 1 && ar[1] == 1 ? "i" : "u") + size.ToString(CultureInfo.InvariantCulture);
        }
        uint[] inputOps = { 21, 22, 23, 32 }, ioOps = { 21, 22, 23, 32, 28 };
        var vin = new SortedDictionary<uint, string>(); var vout = new SortedDictionary<(uint, uint), string>(); var fin = new SortedDictionary<(uint, uint), string>();
        var desc = new SortedDictionary<(uint, uint), string>();
        foreach (var (id, ptr, sc) in vars)
        {
            if (set.ContainsKey(id))
            {
                uint t = Pointee(ptr); long cnt = 1;
                while (T(t) is { } x && (x.op == 28 || x.op == 29)) { cnt *= x.op == 28 ? (consts.TryGetValue(x.a[1], out var c) ? c : 1) : 0; t = x.a[0]; }
                int k = -1;
                if (T(t) is { } y)
                {
                    if (y.op == 26) k = 0;
                    else if (y.op == 27) k = 1;
                    else if (y.op == 25) { uint dim = y.a[1], sampled = y.a[5]; k = dim == 5 && sampled == 1 ? 4 : dim == 5 && sampled == 2 ? 5 : sampled == 1 ? 2 : 3; }
                    else if (y.op == 30) k = sc == 12 || bufBlock.Contains(t) ? 7 : 6;
                }
                desc[(set[id], binding.TryGetValue(id, out var b) ? b : 0)] = $"{k}.{cnt}";
            }
            if (builtin.Contains(id) || !loc.TryGetValue(id, out var l)) continue;
            if (sc == 1)
            {
                vin[l] = Scalar(Pointee(ptr), inputOps);
                fin[(l, comp.TryGetValue(id, out var c1) ? c1 : 0)] = Scalar(Pointee(ptr), ioOps);
            }
            else if (sc == 3) vout[(l, comp.TryGetValue(id, out var c3) ? c3 : 0)] = Scalar(Pointee(ptr), ioOps);
        }
        return new[] { entry, string.Join(",", vin.Select(x => $"{x.Key}:{x.Value}")),
                       string.Join(",", vout.Select(x => $"{x.Key.Item1}.{x.Key.Item2}:{x.Value}")),
                       string.Join(",", fin.Select(x => $"{x.Key.Item1}.{x.Key.Item2}:{x.Value}")),
                       string.Join(",", desc.Select(x => $"{x.Key.Item1}.{x.Key.Item2}.{x.Value}")) };
    }
}
