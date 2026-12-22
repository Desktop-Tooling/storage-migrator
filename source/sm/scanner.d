/// Recursive filesystem scanner (reparse-point safe, bracket-path safe) & drive capacity probing.
module sm.scanner;

import std.file : dirEntries, DirEntry, exists, SpanMode;
import std.path : buildPath, extension, relativePath;
import std.string : toLower;

struct FileRecord
{
    string fullPath;
    string relPath;
    string rootPath;
    bool isSource;
    ulong sizeBytes;
    long mtimeTicks;
    string extLower;
}

struct DriveCapacity
{
    string rootLabel;
    ulong totalBytes;
    ulong freeBytes;
    ulong usedBytes() const @safe pure nothrow
    {
        return totalBytes >= freeBytes ? (totalBytes - freeBytes) : 0;
    }
}

struct ScanResult
{
    string rootPath;
    FileRecord[] files;
    ulong totalBytes;
    string[] warnings;
}

private bool isReparsePoint(ref DirEntry de) @trusted
{
    version (Windows)
    {
        import core.sys.windows.winnt : FILE_ATTRIBUTE_REPARSE_POINT;
        return (de.linkAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
    }
    else
    {
        return de.isSymlink;
    }
}

/// Scans `root` recursively using shallow iteration so reparse points/junctions never loop.
ScanResult scanDirectory(string root, bool isSource, bool skipReparsePoints = true) @trusted
{
    ScanResult res;
    res.rootPath = root;
    if (!root.length || !exists(root))
    {
        res.warnings ~= "Directory not found: " ~ root;
        return res;
    }

    string[] queue = [root];
    while (queue.length > 0)
    {
        const cur = queue[$ - 1];
        queue.length--;
        try
        {
            foreach (DirEntry de; dirEntries(cur, SpanMode.shallow, false))
            {
                if (skipReparsePoints && isReparsePoint(de))
                    continue;
                if (de.isDir)
                {
                    queue ~= de.name;
                    continue;
                }
                if (!de.isFile)
                    continue;
                FileRecord r;
                r.fullPath = de.name;
                r.rootPath = root;
                r.isSource = isSource;
                try
                {
                    r.relPath = relativePath(de.name, root);
                }
                catch (Exception)
                {
                    r.relPath = de.name;
                }
                r.sizeBytes = de.size;
                r.mtimeTicks = de.timeLastModified.stdTime;
                r.extLower = extension(de.name).toLower();
                res.totalBytes += r.sizeBytes;
                res.files ~= r;
            }
        }
        catch (Exception e)
        {
            res.warnings ~= "Skipped " ~ cur ~ ": " ~ e.msg;
        }
    }
    return res;
}

/// Queries total and free disk bytes for the volume containing `path`.
DriveCapacity queryDriveCapacity(string path) @trusted
{
    DriveCapacity cap;
    cap.rootLabel = path;
    version (Windows)
    {
        import core.sys.windows.windef : BOOL, ULARGE_INTEGER;
        import core.sys.windows.winbase : GetDiskFreeSpaceExW;
        import std.path : rootName;
        import std.utf : toUTF16z;

        const rn = rootName(path);
        const probe = rn.length ? rn : path;
        cap.rootLabel = probe;
        ULARGE_INTEGER freeAvail, total, totalFree;
        if (GetDiskFreeSpaceExW(probe.toUTF16z, &freeAvail, &total, &totalFree))
        {
            cap.totalBytes = total.QuadPart;
            cap.freeBytes = freeAvail.QuadPart;
        }
    }
    else
    {
        import core.sys.posix.sys.statvfs : statvfs, statvfs_t;
        import std.string : toStringz;
        statvfs_t sv;
        if (statvfs(path.toStringz, &sv) == 0)
        {
            cap.totalBytes = cast(ulong) sv.f_blocks * cast(ulong) sv.f_frsize;
            cap.freeBytes = cast(ulong) sv.f_bavail * cast(ulong) sv.f_frsize;
        }
    }
    return cap;
}

string formatBytesHuman(ulong b) @safe pure
{
    import std.format : format;
    if (b >= 1_099_511_627_776UL)
        return format("%.2f TB", cast(double) b / 1_099_511_627_776.0);
    if (b >= 1_073_741_824UL)
        return format("%.2f GB", cast(double) b / 1_073_741_824.0);
    if (b >= 1_048_576UL)
        return format("%.1f MB", cast(double) b / 1_048_576.0);
    if (b >= 1_024UL)
        return format("%.1f KB", cast(double) b / 1_024.0);
    return format("%u B", b);
}
