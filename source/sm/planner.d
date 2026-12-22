/// Migration plan builder, capacity budget projector, Markdown/KDL exporter & verified executor.
module sm.planner;

import sm.classifier;
import sm.dedupe;
import sm.scanner;
import std.file : copy, exists, getSize, mkdirRecurse, remove, write;
import std.format : format;
import std.path : baseName, buildPath, dirName;

struct PlannedItem
{
    FileRecord record;
    ClassificationResult classification;
    bool isDuplicate;
    string duplicateCanonical;
    string targetPath;
}

struct MigrationPlan
{
    string sourceRoot;
    string targetRoot;
    DriveCapacity targetCapacity;
    PlannedItem[] items;
    DedupeSummary dedupe;

    ulong bytesToMigrate;
    ulong bytesSkippedAsDuplicate;
    ulong bytesToDeleteJunk;
    ulong bytesProtected;
    ulong bytesReviewRare;
    ulong projectedTargetFreeBytes;
    bool fitsOnTarget = true;

    size_t countMigrate;
    size_t countMerge;
    size_t countDuplicates;
    size_t countProtected;
    size_t countRare;
    size_t countJunk;
}

struct ExecutionReport
{
    bool dryRun = true;
    size_t copied;
    size_t verified;
    size_t skippedDupes;
    size_t deleted;
    size_t protectedKept;
    string[] errors;
}

/// Computes target capacity projections and combines dedupe + classification into a plan.
MigrationPlan buildMigrationPlan(
    string sourceRoot,
    string targetRoot,
    const(FileRecord)[] sourceFiles,
    const(FileRecord)[] targetFiles,
    DriveCapacity targetCap
) @trusted
{
    MigrationPlan plan;
    plan.sourceRoot = sourceRoot;
    plan.targetRoot = targetRoot;
    plan.targetCapacity = targetCap;

    FileRecord[] combined;
    combined.reserve(sourceFiles.length + targetFiles.length);
    combined ~= sourceFiles;
    combined ~= targetFiles;
    plan.dedupe = deduplicateFiles(combined);

    foreach (ref f; sourceFiles)
    {
        PlannedItem pi;
        pi.record = f;
        pi.classification = classifyPath(f.relPath, baseName(f.fullPath), f.extLower, f.sizeBytes);
        if (pi.classification.disposition == Disposition.protect)
        {
            // Sensitive files ALWAYS stay protected, never skipped silently or auto-deleted.
            plan.bytesProtected += f.sizeBytes;
            plan.countProtected++;
        }
        else if (f.fullPath in plan.dedupe.duplicateSourcePaths)
        {
            pi.isDuplicate = true;
            pi.classification.disposition = Disposition.skipDuplicate;
            if (auto cp = f.fullPath in plan.dedupe.canonicalForSource)
                pi.duplicateCanonical = *cp;
            plan.bytesSkippedAsDuplicate += f.sizeBytes;
            plan.countDuplicates++;
        }
        else if (pi.classification.disposition == Disposition.deleteJunk)
        {
            plan.bytesToDeleteJunk += f.sizeBytes;
            plan.countJunk++;
        }
        else if (pi.classification.disposition == Disposition.reviewRare)
        {
            plan.bytesReviewRare += f.sizeBytes;
            plan.countRare++;
            plan.bytesToMigrate += f.sizeBytes;
        }
        else
        {
            plan.bytesToMigrate += f.sizeBytes;
            if (pi.classification.disposition == Disposition.merge)
                plan.countMerge++;
            else
                plan.countMigrate++;
        }

        const sub = pi.classification.suggestedSubpath.length
            ? buildPath(targetRoot, pi.classification.suggestedSubpath, baseName(f.fullPath))
            : buildPath(targetRoot, f.relPath);
        pi.targetPath = sub;
        plan.items ~= pi;
    }

    if (targetCap.totalBytes > 0)
    {
        if (targetCap.freeBytes >= plan.bytesToMigrate)
        {
            plan.projectedTargetFreeBytes = targetCap.freeBytes - plan.bytesToMigrate;
            plan.fitsOnTarget = true;
        }
        else
        {
            plan.projectedTargetFreeBytes = 0;
            plan.fitsOnTarget = false;
        }
    }
    return plan;
}

string exportPlanMarkdown(in MigrationPlan plan) @safe
{
    string o = "# Migration Plan\n\n";
    o ~= format("- **Source:** `%s`\n", plan.sourceRoot);
    o ~= format("- **Target:** `%s`\n", plan.targetRoot);
    o ~= format("- **Files scanned:** %u (size candidates: %u, partial: %u, full-hashed: %u)\n",
        plan.dedupe.totalFiles, plan.dedupe.sizeCandidates, plan.dedupe.partialCandidates, plan.dedupe.fullHashedFiles);
    o ~= format("- **To migrate/merge:** %s (%u migrate, %u merge, %u rare)\n",
        formatBytesHuman(plan.bytesToMigrate), plan.countMigrate, plan.countMerge, plan.countRare);
    o ~= format("- **Duplicates skipped:** %s (%u files, %u clusters)\n",
        formatBytesHuman(plan.bytesSkippedAsDuplicate), plan.countDuplicates, plan.dedupe.clusters.length);
    o ~= format("- **Protected (never auto-deleted):** %s (%u files)\n",
        formatBytesHuman(plan.bytesProtected), plan.countProtected);
    o ~= format("- **Junk candidates:** %s (%u files)\n",
        formatBytesHuman(plan.bytesToDeleteJunk), plan.countJunk);
    if (plan.targetCapacity.totalBytes > 0)
    {
        o ~= format("- **Target free before → after:** %s → %s (%s)\n",
            formatBytesHuman(plan.targetCapacity.freeBytes),
            formatBytesHuman(plan.projectedTargetFreeBytes),
            plan.fitsOnTarget ? "FITS" : "INSUFFICIENT SPACE");
    }
    o ~= "\n## Actions\n\n| Disposition | Category | Size | Relative Path |\n| --- | --- | ---: | --- |\n";
    const limit = plan.items.length > 200 ? 200 : plan.items.length;
    foreach (ref pi; plan.items[0 .. limit])
    {
        o ~= format("| `%s` | %s | %s | `%s` |\n",
            cast(string) pi.classification.disposition,
            pi.classification.category,
            formatBytesHuman(pi.record.sizeBytes),
            pi.record.relPath);
    }
    return o;
}

private string kdlEsc(string s) @safe pure nothrow
{
    string o;
    foreach (c; s)
    {
        if (c == '\\') o ~= `\\`;
        else if (c == '"') o ~= `\"`;
        else o ~= c;
    }
    return o;
}

string exportPlanKdl(in MigrationPlan plan) @safe
{
    string o = "// storage-migrator plan\n";
    o ~= format("plan source=\"%s\" target=\"%s\" fits=%s {\n",
        kdlEsc(plan.sourceRoot), kdlEsc(plan.targetRoot), plan.fitsOnTarget ? "true" : "false");
    o ~= format("  summary migrate-bytes=%u dup-bytes=%u junk-bytes=%u protect-bytes=%u projected-free=%u\n",
        plan.bytesToMigrate, plan.bytesSkippedAsDuplicate, plan.bytesToDeleteJunk,
        plan.bytesProtected, plan.projectedTargetFreeBytes);
    foreach (ref pi; plan.items)
    {
        o ~= format("  item disposition=\"%s\" category=\"%s\" bytes=%u path=\"%s\" target=\"%s\"\n",
            cast(string) pi.classification.disposition,
            kdlEsc(pi.classification.category),
            pi.record.sizeBytes,
            kdlEsc(pi.record.relPath),
            kdlEsc(pi.targetPath));
    }
    o ~= "}\n";
    return o;
}

/// Executes a migration plan. Refuses to delete any `Disposition.protect` item under all circumstances.
ExecutionReport executePlan(in MigrationPlan plan, bool dryRun = true, bool deleteVerifiedSource = false) @trusted
{
    ExecutionReport rep;
    rep.dryRun = dryRun;

    foreach (ref pi; plan.items)
    {
        if (pi.classification.disposition == Disposition.protect)
        {
            rep.protectedKept++;
            continue;
        }
        if (pi.classification.disposition == Disposition.skipDuplicate)
        {
            rep.skippedDupes++;
            continue;
        }
        if (pi.classification.disposition == Disposition.deleteJunk)
            continue;

        if (dryRun)
        {
            rep.copied++;
            continue;
        }
        try
        {
            mkdirRecurse(dirName(pi.targetPath));
            copy(pi.record.fullPath, pi.targetPath);
            rep.copied++;

            const srcSz = getSize(pi.record.fullPath);
            const dstSz = getSize(pi.targetPath);
            if (srcSz != dstSz)
            {
                rep.errors ~= "Size mismatch after copy: " ~ pi.record.relPath;
                continue;
            }
            const srcHash = computeFullSha256(pi.record.fullPath);
            const dstHash = computeFullSha256(pi.targetPath);
            if (srcHash != dstHash)
            {
                rep.errors ~= "SHA-256 mismatch after copy: " ~ pi.record.relPath;
                continue;
            }
            rep.verified++;
            if (deleteVerifiedSource)
            {
                remove(pi.record.fullPath);
                rep.deleted++;
            }
        }
        catch (Exception e)
        {
            rep.errors ~= pi.record.relPath ~ ": " ~ e.msg;
        }
    }
    return rep;
}

unittest
{
    import std.file : rmdirRecurse, tempDir;
    const root = buildPath(tempDir(), "sm_plan_ut");
    () { try { if (exists(root)) rmdirRecurse(root); } catch (Exception) {} }();
    const src = buildPath(root, "src");
    const dst = buildPath(root, "dst");
    mkdirRecurse(src);
    mkdirRecurse(dst);
    scope (exit)
    {
        () { try { rmdirRecurse(root); } catch (Exception) {} }();
    }

    write(buildPath(src, "unique.txt"), "hello unique migration world");
    write(buildPath(src, "dup.txt"), "duplicate bytes across drives");
    write(buildPath(dst, "already_here.txt"), "duplicate bytes across drives");
    write(buildPath(src, "secret.pem"), "do-not-delete-ever");

    auto ss = scanDirectory(src, true);
    auto ds = scanDirectory(dst, false);
    DriveCapacity cap;
    cap.rootLabel = "DST";
    cap.totalBytes = 10_000;
    cap.freeBytes = 5_000;

    auto plan = buildMigrationPlan(src, dst, ss.files, ds.files, cap);
    assert(plan.countDuplicates == 1);
    assert(plan.countProtected == 1);
    assert(plan.countMigrate == 1);
    assert(plan.fitsOnTarget);
    assert(plan.projectedTargetFreeBytes == 5_000 - "hello unique migration world".length);

    auto md = exportPlanMarkdown(plan);
    assert(md.length > 50);
    auto kdl = exportPlanKdl(plan);
    assert(kdl.length > 50);

    auto dry = executePlan(plan, true, true);
    assert(dry.copied == 1);
    assert(dry.deleted == 0);
    assert(dry.protectedKept == 1);

    auto realRun = executePlan(plan, false, true);
    assert(realRun.errors.length == 0);
    assert(realRun.verified == 1);
    assert(realRun.deleted == 1);
    assert(realRun.protectedKept == 1);
    assert(exists(buildPath(src, "secret.pem"))); // Protected file MUST remain untouched!
    assert(!exists(buildPath(src, "unique.txt"))); // Verified migrated file removed.
    assert(exists(buildPath(dst, "unique.txt")));
}
