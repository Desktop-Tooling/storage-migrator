/// 3-stage progressive cross-drive SHA-256 deduplicator:
///   Stage 1: exact byte size grouping
///   Stage 2: partial SHA-256 over LE64(size) + first 64 KiB + last 64 KiB
///   Stage 3: full streaming SHA-256 (1 MiB reusable buffer) on collisions only
module sm.dedupe;

import sm.scanner;
import std.digest : toHexString, LetterCase;
import std.digest.sha : SHA256;
import std.path : baseName;
import std.stdio : File, SEEK_END;
import std.string : toLower;

enum DuplicateKind : string
{
    alreadyInDestination = "already_in_destination",
    internalSourceDuplicate = "internal_source_duplicate",
    crossDestinationDuplicate = "cross_destination_duplicate",
}

struct DuplicateCluster
{
    string sha256Hex;
    ulong sizeBytes;
    DuplicateKind kind;
    string canonicalPath;
    string[] duplicatePaths;
    ulong reclaimableBytes;
    bool renamedMatch;
}

struct DedupeSummary
{
    size_t totalFiles;
    size_t sizeCandidates;
    size_t partialCandidates;
    size_t fullHashedFiles;
    DuplicateCluster[] clusters;
    ulong totalReclaimableBytes;
    bool[string] duplicateSourcePaths;
    string[string] canonicalForSource;
}

enum size_t PARTIAL_CHUNK = 64 * 1024;
enum size_t STREAM_CHUNK = 1024 * 1024;

/// Computes Stage 2 fingerprint: SHA-256(LE64(size) + head 64 KiB + tail 64 KiB).
string computePartialSha256(string path, ulong sizeBytes) @trusted
{
    SHA256 sha;
    sha.start();
    ubyte[8] szBuf;
    foreach (i; 0 .. 8)
        szBuf[i] = cast(ubyte)((sizeBytes >> (i * 8)) & 0xff);
    sha.put(szBuf[]);

    auto f = File(path, "rb");
    ubyte[] buf = new ubyte[](PARTIAL_CHUNK);
    if (sizeBytes <= PARTIAL_CHUNK * 2)
    {
        for (;;)
        {
            auto chunk = f.rawRead(buf);
            if (!chunk.length) break;
            sha.put(chunk);
        }
    }
    else
    {
        auto head = f.rawRead(buf);
        sha.put(head);
        f.seek(-cast(long) PARTIAL_CHUNK, SEEK_END);
        auto tail = f.rawRead(buf);
        sha.put(tail);
    }
    return toHexString!(LetterCase.lower)(sha.finish()).idup;
}

/// Computes Stage 3 full streaming SHA-256 with a reusable buffer.
string computeFullSha256(string path, ubyte[] sharedBuf = null) @trusted
{
    SHA256 sha;
    sha.start();
    auto f = File(path, "rb");
    ubyte[] buf = sharedBuf.length ? sharedBuf : new ubyte[](STREAM_CHUNK);
    for (;;)
    {
        auto chunk = f.rawRead(buf);
        if (!chunk.length) break;
        sha.put(chunk);
    }
    return toHexString!(LetterCase.lower)(sha.finish()).idup;
}

/// Runs the 3-stage cross-drive deduplication over source + target file lists.
DedupeSummary deduplicateFiles(const(FileRecord)[] allFiles) @trusted
{
    DedupeSummary sum;
    sum.totalFiles = allFiles.length;

    // Stage 1: exact byte size grouping
    size_t[][ulong] bySize;
    foreach (i, ref f; allFiles)
    {
        if (f.sizeBytes == 0)
            continue;
        bySize[f.sizeBytes] ~= i;
    }

    size_t[] stage1Indices;
    foreach (sz, idxs; bySize)
    {
        if (idxs.length >= 2)
            stage1Indices ~= idxs;
    }
    sum.sizeCandidates = stage1Indices.length;

    // Stage 2: partial 64 KiB head/tail SHA-256
    size_t[][string] byPartial;
    foreach (idx; stage1Indices)
    {
        const ref f = allFiles[idx];
        try
        {
            const fp = computePartialSha256(f.fullPath, f.sizeBytes);
            byPartial[fp] ~= idx;
        }
        catch (Exception)
        {
        }
    }

    size_t[] stage2Indices;
    foreach (fp, idxs; byPartial)
    {
        if (idxs.length >= 2)
            stage2Indices ~= idxs;
    }
    sum.partialCandidates = stage2Indices.length;

    // Stage 3: full streaming SHA-256
    ubyte[] streamBuf = new ubyte[](STREAM_CHUNK);
    size_t[][string] byFull;
    foreach (idx; stage2Indices)
    {
        const ref f = allFiles[idx];
        try
        {
            const h = computeFullSha256(f.fullPath, streamBuf);
            byFull[h] ~= idx;
            sum.fullHashedFiles++;
        }
        catch (Exception)
        {
        }
    }

    foreach (hashHex, idxs; byFull)
    {
        if (idxs.length < 2)
            continue;

        // Prefer a destination file (!isSource) as canonical keeper; else earliest source.
        size_t canonIdx = idxs[0];
        bool hasDest = false;
        bool hasSrc = false;
        foreach (idx; idxs)
        {
            if (!allFiles[idx].isSource)
            {
                if (!hasDest)
                    canonIdx = idx;
                hasDest = true;
            }
            else
            {
                hasSrc = true;
            }
        }

        DuplicateCluster cl;
        cl.sha256Hex = hashHex;
        cl.sizeBytes = allFiles[canonIdx].sizeBytes;
        cl.canonicalPath = allFiles[canonIdx].fullPath;
        if (hasDest && hasSrc)
            cl.kind = DuplicateKind.alreadyInDestination;
        else if (hasSrc)
            cl.kind = DuplicateKind.internalSourceDuplicate;
        else
            cl.kind = DuplicateKind.crossDestinationDuplicate;

        const canonName = baseName(cl.canonicalPath).toLower();
        foreach (idx; idxs)
        {
            if (idx == canonIdx)
                continue;
            const ref f = allFiles[idx];
            cl.duplicatePaths ~= f.fullPath;
            cl.reclaimableBytes += f.sizeBytes;
            if (baseName(f.fullPath).toLower() != canonName)
                cl.renamedMatch = true;
            if (f.isSource)
            {
                sum.duplicateSourcePaths[f.fullPath] = true;
                sum.canonicalForSource[f.fullPath] = cl.canonicalPath;
            }
        }
        sum.totalReclaimableBytes += cl.reclaimableBytes;
        sum.clusters ~= cl;
    }

    return sum;
}

unittest
{
    import std.file : exists, mkdirRecurse, rmdirRecurse, tempDir, write;
    import std.path : buildPath;

    const root = buildPath(tempDir(), "sm_dedupe_ut");
    () { try { if (exists(root)) rmdirRecurse(root); } catch (Exception) {} }();
    mkdirRecurse(buildPath(root, "src"));
    mkdirRecurse(buildPath(root, "dst"));
    scope (exit)
    {
        () { try { rmdirRecurse(root); } catch (Exception) {} }();
    }

    const payloadA = "The quick brown fox jumps over the lazy dog 0123456789!";
    const payloadB = "The quick brown fox jumps over the lazy dog 9876543210!"; // same size, different bytes!
    write(buildPath(root, "dst", "keep.txt"), payloadA);
    write(buildPath(root, "src", "renamed_dup.txt"), payloadA); // renamed cross-drive duplicate
    write(buildPath(root, "src", "keep.txt"), payloadA); // exact cross-drive duplicate
    write(buildPath(root, "src", "unique_same_size.txt"), payloadB);

    auto srcScan = scanDirectory(buildPath(root, "src"), true);
    auto dstScan = scanDirectory(buildPath(root, "dst"), false);
    FileRecord[] combined = srcScan.files ~ dstScan.files;
    auto sum = deduplicateFiles(combined);

    assert(sum.clusters.length == 1);
    assert(sum.clusters[0].kind == DuplicateKind.alreadyInDestination);
    assert(sum.clusters[0].duplicatePaths.length == 2);
    assert(sum.clusters[0].renamedMatch);
    assert(sum.clusters[0].reclaimableBytes == payloadA.length * 2);
}
