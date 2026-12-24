using System.Buffers.Binary;
using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;

var rules = new (string Prefix, string Folder)[]
{
    ("GrabbySlappy.Sounds.", "Sounds"),
    ("GrabbySlappy.Leash.", "LeashFiles"),
    ("GrabbySlappy.Ui.", "HeartUi"),
};

return args switch
{
    ["list", var dll] => List(dll),
    ["restore", var dll, var source] => Restore(dll, source),
    ["compare", var official, var built] => Compare(official, built),
    _ => Usage(),
};

static int Usage()
{
    Console.Error.WriteLine("usage: AssetRestore list <dll> | restore <official dll> <source folder> | compare <official dll> <built dll>");
    return 2;
}

static List<(string Name, byte[] Data)> Read(string path)
{
    using var stream = File.OpenRead(path);
    using var pe = new PEReader(stream);
    var metadata = pe.GetMetadataReader();
    var directory = pe.PEHeaders.CorHeader?.ResourcesDirectory ?? default;
    var resources = new List<(string, byte[])>();
    if (directory.Size == 0)
        return resources;
    var block = pe.GetSectionData(directory.RelativeVirtualAddress).GetContent(0, directory.Size).AsSpan();
    foreach (var handle in metadata.ManifestResources)
    {
        var resource = metadata.GetManifestResource(handle);
        if (!resource.Implementation.IsNil)
            continue;
        var offset = checked((int)resource.Offset);
        var length = BinaryPrimitives.ReadInt32LittleEndian(block.Slice(offset, 4));
        resources.Add((metadata.GetString(resource.Name), block.Slice(offset + 4, length).ToArray()));
    }
    return resources;
}

static int List(string dll)
{
    foreach (var (name, data) in Read(dll))
        Console.WriteLine($"{data.Length}\t{name}");
    return 0;
}

int Restore(string dll, string source)
{
    var wanted = rules.ToDictionary(rule => rule.Folder, _ => new HashSet<string>(StringComparer.Ordinal));
    var written = 0;
    var same = 0;
    var tracked = 0;
    var unmapped = new List<string>();
    foreach (var (name, data) in Read(dll))
    {
        var rule = rules.FirstOrDefault(r => name.StartsWith(r.Prefix, StringComparison.Ordinal));
        if (rule.Prefix is null)
        {
            unmapped.Add(name);
            continue;
        }
        var file = name[rule.Prefix.Length..];
        if (file.Length == 0 || file != Path.GetFileName(file) || file.StartsWith('.') || file.Contains('\\'))
        {
            Console.Error.WriteLine($"unsafe resource name: {name}");
            return 1;
        }
        if (rule.Folder == "HeartUi" && File.Exists(Path.Combine(source, "PropUi", file)))
        {
            tracked++;
            continue;
        }
        var folder = Path.Combine(source, rule.Folder);
        Directory.CreateDirectory(folder);
        var target = Path.Combine(folder, file);
        wanted[rule.Folder].Add(file);
        if (File.Exists(target) && File.ReadAllBytes(target).AsSpan().SequenceEqual(data))
        {
            same++;
            continue;
        }
        File.WriteAllBytes(target, data);
        written++;
    }
    var removed = 0;
    foreach (var (folder, files) in wanted)
    {
        var path = Path.Combine(source, folder);
        if (!Directory.Exists(path))
            continue;
        foreach (var file in Directory.GetFiles(path))
        {
            if (files.Contains(Path.GetFileName(file)))
                continue;
            File.Delete(file);
            removed++;
        }
    }
    Console.WriteLine($"restored {written}, unchanged {same}, removed {removed}, from tracked source {tracked}, not mapped {unmapped.Count}");
    foreach (var name in unmapped)
        Console.WriteLine($"  not mapped: {name}");
    return 0;
}

static int Compare(string official, string built)
{
    var want = Read(official).ToDictionary(r => r.Name, r => r.Data, StringComparer.Ordinal);
    var have = Read(built).ToDictionary(r => r.Name, r => r.Data, StringComparer.Ordinal);
    var missing = want.Keys.Where(name => !have.ContainsKey(name)).Order(StringComparer.Ordinal).ToList();
    var different = want.Keys.Where(name => have.TryGetValue(name, out var data) && !data.AsSpan().SequenceEqual(want[name])).Order(StringComparer.Ordinal).ToList();
    var extra = have.Keys.Where(name => !want.ContainsKey(name)).Order(StringComparer.Ordinal).ToList();
    foreach (var name in missing)
        Console.WriteLine($"  missing: {name}");
    foreach (var name in different)
        Console.WriteLine($"  different: {name}");
    foreach (var name in extra)
        Console.WriteLine($"  extra: {name}");
    Console.WriteLine($"official {want.Count}, built {have.Count}, missing {missing.Count}, different {different.Count}, extra {extra.Count}");
    return missing.Count > 0 ? 1 : 0;
}
