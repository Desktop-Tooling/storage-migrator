/// CLI & GUI entry point for `storage-migrator`.
module app;

import prohelp.config : InterceptConfig;
import prohelp.intercept : interceptHelp;
import sm.dedupe;
import sm.host;
import sm.planner;
import sm.scanner;
import sm.versioninfo;
import std.file : write;
import std.json : JSONValue;
import std.stdio : stderr, writeln;
import std.string : endsWith, strip, toLower;
import tgc.gcobj;

private immutable string embeddedHelpKdl = import("help.kdl");

version (Windows)
{
    import core.sys.windows.windows : AttachConsole, ATTACH_PARENT_PROCESS,
        GetStdHandle, GetFileType, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE,
        STD_ERROR_HANDLE, FILE_TYPE_UNKNOWN;
    import core.stdc.stdio : freopen, stdout, stderrC = stderr, stdinC = stdin;

    private void attachParentConsoleIfPresent() @trusted nothrow
    {
        if (AttachConsole(ATTACH_PARENT_PROCESS))
        {
            if (GetFileType(GetStdHandle(STD_OUTPUT_HANDLE)) == FILE_TYPE_UNKNOWN)
                freopen("CONOUT$", "w", stdout);
            if (GetFileType(GetStdHandle(STD_ERROR_HANDLE)) == FILE_TYPE_UNKNOWN)
                freopen("CONOUT$", "w", stderrC);
            if (GetFileType(GetStdHandle(STD_INPUT_HANDLE)) == FILE_TYPE_UNKNOWN)
                freopen("CONIN$", "r", stdinC);
        }
    }
}

int main(string[] args)
{
    version (SmWindowed)
    {
        if (args.length <= 1 || args[1] == "gui" || args[1] == "--gui")
            return runWindowedApp();
        version (Windows)
            attachParentConsoleIfPresent();
    }
    else
    {
        if (args.length <= 1 || args[1] == "gui" || args[1] == "--gui")
            return runHeadlessSmoke();
    }

    auto helpCfg = InterceptConfig.fromContent(embeddedHelpKdl, "help.kdl");
    auto helpResult = interceptHelp(args, helpCfg);
    if (helpResult.consumed)
        return helpResult.exitCode;

    const cmd = args[1].strip().toLower();
    if (cmd == "version" || cmd == "--version")
    {
        writeln(appVersionLine());
        return 0;
    }
    if (cmd == "smoke")
        return runHeadlessSmoke();

    if (cmd == "scan" && args.length >= 3)
    {
        bool asJson = false;
        foreach (a; args[3 .. $])
            if (a == "--json") asJson = true;
        auto res = scanDirectory(args[2], true);
        auto cap = queryDriveCapacity(args[2]);
        if (asJson)
        {
            writeln(JSONValue([
                "root": JSONValue(res.rootPath),
                "fileCount": JSONValue(res.files.length),
                "totalBytes": JSONValue(res.totalBytes),
                "driveTotalBytes": JSONValue(cap.totalBytes),
                "driveFreeBytes": JSONValue(cap.freeBytes),
                "warningCount": JSONValue(res.warnings.length),
            ]).toPrettyString());
        }
        else
        {
            writeln("Files: ", res.files.length, " | Size: ", formatBytesHuman(res.totalBytes),
                " | Drive free: ", formatBytesHuman(cap.freeBytes));
        }
        return 0;
    }

    if (cmd == "dedupe" || cmd == "plan" || cmd == "apply")
    {
        string src, dst, outPath;
        bool asJson = false;
        bool execute = false;
        bool deleteVerified = false;
        for (size_t i = 2; i < args.length; i++)
        {
            if (args[i] == "--source" && i + 1 < args.length) src = args[++i];
            else if (args[i] == "--target" && i + 1 < args.length) dst = args[++i];
            else if (args[i] == "--out" && i + 1 < args.length) outPath = args[++i];
            else if (args[i] == "--json") asJson = true;
            else if (args[i] == "--execute") execute = true;
            else if (args[i] == "--delete-verified") deleteVerified = true;
        }
        if (!src.length || !dst.length)
        {
            stderr.writeln("Provide --source <dir> and --target <dir>.");
            return 2;
        }
        auto sScan = scanDirectory(src, true);
        auto dScan = scanDirectory(dst, false);
        auto cap = queryDriveCapacity(dst);
        auto plan = buildMigrationPlan(src, dst, sScan.files, dScan.files, cap);

        if (cmd == "dedupe")
        {
            if (asJson)
            {
                JSONValue[] clArr;
                foreach (ref cl; plan.dedupe.clusters)
                {
                    clArr ~= JSONValue([
                        "sha256": JSONValue(cl.sha256Hex),
                        "sizeBytes": JSONValue(cl.sizeBytes),
                        "kind": JSONValue(cast(string) cl.kind),
                        "canonicalPath": JSONValue(cl.canonicalPath),
                        "renamedMatch": JSONValue(cl.renamedMatch),
                        "duplicateCount": JSONValue(cl.duplicatePaths.length),
                        "reclaimableBytes": JSONValue(cl.reclaimableBytes),
                    ]);
                }
                writeln(JSONValue([
                    "totalFiles": JSONValue(plan.dedupe.totalFiles),
                    "sizeCandidates": JSONValue(plan.dedupe.sizeCandidates),
                    "partialCandidates": JSONValue(plan.dedupe.partialCandidates),
                    "fullHashedFiles": JSONValue(plan.dedupe.fullHashedFiles),
                    "totalReclaimableBytes": JSONValue(plan.dedupe.totalReclaimableBytes),
                    "clusters": JSONValue(clArr),
                ]).toPrettyString());
            }
            else
            {
                writeln("Clusters: ", plan.dedupe.clusters.length,
                    " | Reclaimable: ", formatBytesHuman(plan.dedupe.totalReclaimableBytes));
            }
            return 0;
        }

        if (cmd == "plan")
        {
            const content = outPath.toLower.endsWith(".kdl") ? exportPlanKdl(plan) : exportPlanMarkdown(plan);
            if (outPath.length)
            {
                write(outPath, content);
                writeln("Wrote plan: ", outPath);
            }
            else
            {
                writeln(content);
            }
            return 0;
        }

        auto rep = executePlan(plan, !execute, deleteVerified);
        writeln(JSONValue([
            "dryRun": JSONValue(rep.dryRun),
            "copied": JSONValue(rep.copied),
            "verified": JSONValue(rep.verified),
            "skippedDupes": JSONValue(rep.skippedDupes),
            "deleted": JSONValue(rep.deleted),
            "protectedKept": JSONValue(rep.protectedKept),
            "errorCount": JSONValue(rep.errors.length),
        ]).toPrettyString());
        return rep.errors.length == 0 ? 0 : 1;
    }

    stderr.writeln("unknown command: ", cmd);
    return 1;
}
