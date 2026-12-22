/// DUI layout for `storage-migrator`: KPI strip, CapacityBar, Planner, Duplicates, Protected & Junk, Settings.
module sm.ui;

import app_essentials;
import dew;
import dui;
import sm.classifier;
import sm.config;
import sm.dedupe;
import sm.planner;
import sm.scanner;
import sm.versioninfo;
import std.format : format;

struct SmSession
{
    SmConfig cfg;
    AppEssentials essentials;
    MigrationPlan plan;
    bool hasPlan;

    State!size_t activePage; // 0=Planner, 1=Duplicates, 2=Protected & Junk, 3=Settings
    State!size_t selectedRow;
    State!bool darkMode;
    State!bool autoCheckUpdates;
    State!bool verboseLogging;
    State!string sourceDir;
    State!string targetDir;
    State!string statusMsg;
    State!ulong rev;

    void bump() @safe { rev = rev.value + 1; }

    void delegate() @safe onScanCompare;
    void delegate() @safe onExportMd;
    void delegate() @safe onExportKdl;
    void delegate() @safe onDryRun;
    void delegate() @safe onToggleTheme;
    void delegate() @safe onCheckUpdates;
    void delegate() @safe onInstallUpdate;
    void delegate() @safe onCopyDebug;
    void delegate() @safe onExportDebugDump;
    void delegate() @safe onOpenLogFile;
    void delegate() @safe onOpenLogsFolder;
}

void bindSmStates(ref DuiApp app, ref SmSession s) @trusted
{
    app.bind(s.activePage);
    app.bind(s.selectedRow);
    app.bind(s.darkMode);
    app.bind(s.autoCheckUpdates);
    app.bind(s.verboseLogging);
    app.bind(s.sourceDir);
    app.bind(s.targetDir);
    app.bind(s.statusMsg);
    app.bind(s.rev);
}

private Widget buildTopBar(ref SmSession s) @trusted
{
    auto sp = &s;
    const p = s.activePage.value;
    return hintSurface(
        HStack(
            VectorIcon(lucideLayers(), 18),
            Label(APP_NAME, LabelStyle.headline),
            Container().width(8).height(1),
            StyledButton("Planner", p == 0 ? ButtonVariant.secondary : ButtonVariant.plain,
                () @trusted { sp.activePage = 0; }),
            StyledButton("Duplicates", p == 1 ? ButtonVariant.secondary : ButtonVariant.plain,
                () @trusted { sp.activePage = 1; }),
            StyledButton("Protected & Junk", p == 2 ? ButtonVariant.secondary : ButtonVariant.plain,
                () @trusted { sp.activePage = 2; }),
            Spacer(),
            ThemeToggleButton(s.darkMode.value, sp.onToggleTheme),
            StyledButton("Settings", p == 3 ? ButtonVariant.secondary : ButtonVariant.plain,
                () @trusted { sp.activePage = 3; })
        )
        .spacing(6)
        .paddingXY(12, 6)
        .width(Length.percent(100))
        .height(StandardTopBarHeight)
        .alignItems(AlignItems.Center),
        SurfaceRole.toolbar, true
    );
}

private Widget buildKpiHeader(ref SmSession s) @trusted
{
    const filesVal = s.hasPlan ? format("%u", s.plan.dedupe.totalFiles) : "0";
    const dupsVal = s.hasPlan ? format("%u", s.plan.countDuplicates) : "0";
    const reclaimVal = s.hasPlan ? formatBytesHuman(s.plan.bytesSkippedAsDuplicate + s.plan.bytesToDeleteJunk) : "0 B";
    const protVal = s.hasPlan ? format("%u", s.plan.countProtected) : "0";

    auto kpis = HStack(
        MetricStatCard("Files Scanned", filesVal, s.hasPlan ? format("%u full-hashed", s.plan.dedupe.fullHashedFiles) : "Ready"),
        MetricStatCard("Duplicates", dupsVal, s.hasPlan ? format("%u clusters", s.plan.dedupe.clusters.length) : "Stage 1–3 SHA-256"),
        MetricStatCard("Reclaimable", reclaimVal, "Dupes + junk"),
        MetricStatCard("Protected", protVal, "Never auto-deleted")
    ).spacing(10).width(Length.percent(100)).alignItems(AlignItems.Stretch);

    CapacitySegment[] segs;
    if (s.hasPlan && s.plan.targetCapacity.totalBytes > 0)
    {
        const tot = cast(double) s.plan.targetCapacity.totalBytes;
        segs = [
            CapacitySegment("Used", cast(double) s.plan.targetCapacity.usedBytes / tot, ColorRgba(100, 116, 139)),
            CapacitySegment("Net Migration", cast(double) s.plan.bytesToMigrate / tot, ColorRgba(59, 130, 246)),
            CapacitySegment("Free", cast(double) s.plan.projectedTargetFreeBytes / tot, ColorRgba(34, 197, 94)),
        ];
    }
    else
    {
        segs = [
            CapacitySegment("Used", 0.45, ColorRgba(100, 116, 139)),
            CapacitySegment("Net Migration", 0.15, ColorRgba(59, 130, 246)),
            CapacitySegment("Free", 0.40, ColorRgba(34, 197, 94)),
        ];
    }

    const capRight = (s.hasPlan && s.plan.targetCapacity.totalBytes > 0)
        ? format("%s free -> %s free (%s)",
            formatBytesHuman(s.plan.targetCapacity.freeBytes),
            formatBytesHuman(s.plan.projectedTargetFreeBytes),
            s.plan.fitsOnTarget ? "Fits" : "Low space")
        : "Run Scan & Compare to project drive headroom";

    return VStack(
        kpis,
        Card(
            HStack(
                Label("Target Drive Headroom", LabelStyle.headline),
                Spacer(),
                Label(capRight, LabelStyle.caption)
            ).width(Length.percent(100)).alignItems(AlignItems.Center),
            CapacityBar(segs, 10f)
        )
    ).spacing(10).width(Length.percent(100)).alignItems(AlignItems.Stretch);
}

private Widget buildPlannerTab(ref SmSession s) @trusted
{
    auto sp = &s;
    auto controls = Card(
        HStack(
            Label("Source:", LabelStyle.headline).width(70),
            boundTextField(s.sourceDir, "Source backup folder...").flexGrow(1),
            Label("Target:", LabelStyle.headline).width(70),
            boundTextField(s.targetDir, "Destination archive root...").flexGrow(1)
        ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center),
        HStack(
            StyledButton("Scan & Compare", ButtonVariant.accent, sp.onScanCompare),
            StyledButton("Export Markdown", ButtonVariant.bordered, sp.onExportMd, !s.hasPlan),
            StyledButton("Export KDL", ButtonVariant.bordered, sp.onExportKdl, !s.hasPlan),
            StyledButton("Dry-Run Verify", ButtonVariant.secondary, sp.onDryRun, !s.hasPlan),
            Spacer(),
            Label(s.statusMsg.value, LabelStyle.secondary)
        ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center)
    );

    const(char)[][][] tableRows;
    if (s.hasPlan)
    {
        const lim = s.plan.items.length > 60 ? 60 : s.plan.items.length;
        foreach (ref pi; s.plan.items[0 .. lim])
        {
            const(char)[][] row = [
                cast(string) pi.classification.disposition,
                pi.classification.category,
                formatBytesHuman(pi.record.sizeBytes),
                pi.record.relPath,
            ];
            tableRows ~= row;
        }
    }

    const(char)[][] cols = ["Action", "Category", "Size", "Relative Path"];
    Widget tableCard = tableRows.length
        ? DataTable(cols, tableRows, s.selectedRow)
        : Card(Label("No scan data yet", LabelStyle.headline),
            Label("Enter a source backup directory and destination root, then click Scan & Compare.", LabelStyle.secondary));

    return ScrollView(
        VStack(
            buildKpiHeader(s),
            controls,
            tableCard
        ).spacing(12).padding(16).width(Length.percent(100)).alignItems(AlignItems.Stretch)
    ).flexGrow(1).width(Length.percent(100));
}

private Widget buildDuplicatesTab(ref SmSession s) @trusted
{
    Widget[] cards;
    if (!s.hasPlan || !s.plan.dedupe.clusters.length)
    {
        cards ~= Card(
            Label("No duplicate clusters found", LabelStyle.headline),
            Label("Run Scan & Compare on the Planner tab to detect exact and renamed cross-drive duplicates.", LabelStyle.secondary)
        );
    }
    else
    {
        const lim = s.plan.dedupe.clusters.length > 50 ? 50 : s.plan.dedupe.clusters.length;
        foreach (ref cl; s.plan.dedupe.clusters[0 .. lim])
        {
            const shortHash = cl.sha256Hex.length >= 12 ? cl.sha256Hex[0 .. 12] : cl.sha256Hex;
            cards ~= Card(
                HStack(
                    Badge(cast(string) cl.kind, BadgeVariant.secondary),
                    cl.renamedMatch ? Badge("Renamed", BadgeVariant.accent) : Badge("Exact Name", BadgeVariant.outline),
                    Spacer(),
                    Label(format("Save %s · SHA %s", formatBytesHuman(cl.reclaimableBytes), shortHash), LabelStyle.caption)
                ).spacing(6).width(Length.percent(100)).alignItems(AlignItems.Center),
                Label("Keep: " ~ cl.canonicalPath, LabelStyle.body),
                Label(format("%u duplicate match(es)", cl.duplicatePaths.length), LabelStyle.secondary)
            );
        }
    }
    return ScrollView(
        VStack(cards).spacing(8).padding(16).width(Length.percent(100)).alignItems(AlignItems.Stretch)
    ).flexGrow(1).width(Length.percent(100));
}

private Widget buildProtectedTab(ref SmSession s) @trusted
{
    Widget[] protRows;
    Widget[] junkRows;
    if (s.hasPlan)
    {
        foreach (ref pi; s.plan.items)
        {
            if (pi.classification.disposition == Disposition.protect && protRows.length < 30)
                protRows ~= Label(format("[PROTECT] %s — %s", pi.record.relPath, pi.classification.reason), LabelStyle.body);
            else if ((pi.classification.disposition == Disposition.deleteJunk || pi.classification.disposition == Disposition.reviewRare) && junkRows.length < 30)
                junkRows ~= Label(format("[%s] %s (%s)", cast(string) pi.classification.disposition, pi.record.relPath, formatBytesHuman(pi.record.sizeBytes)), LabelStyle.secondary);
        }
    }

    auto protCard = Card(
        HStack(Label("Protected Sensitive Files", LabelStyle.title3), Spacer(), Badge("Never Auto-Deleted", BadgeVariant.destructive)),
        protRows.length ? VStack(protRows).spacing(4) : Label("No sensitive/wallet/key files flagged in current scan.", LabelStyle.tertiary)
    );
    auto junkCard = Card(
        Label("Rare Assets & Junk Candidates", LabelStyle.title3),
        junkRows.length ? VStack(junkRows).spacing(4) : Label("No rare or junk candidates flagged in current scan.", LabelStyle.tertiary)
    );

    return ScrollView(
        VStack(
            Alert("Bitwarden Reminder", "Always vault seed phrases, private keys, and wallet backups into Bitwarden before reorganizing or removing source copies."),
            protCard,
            junkCard
        ).spacing(12).padding(16).width(Length.percent(100)).alignItems(AlignItems.Stretch)
    ).flexGrow(1).width(Length.percent(100));
}

private Widget buildSettingsPage(ref SmSession s) @trusted
{
    UpdatesDiagnosticsModel dm;
    dm.appName = APP_NAME;
    dm.currentVersion = APP_VERSION;
    dm.buildId = APP_VERSION;
    dm.toolkit = "dui / dew + sha256";
    dm.daemonStatus = "standalone";
    if (s.essentials !is null)
    {
        auto snap = s.essentials.snapshot();
        dm.installChannel = snap.installChannel;
        dm.updatePolicy = snap.updatePolicy;
        dm.updateStatus = snap.updateStatus;
        dm.statusMessage = snap.statusMessage;
        dm.latestVersion = snap.latestVersion;
        dm.managedCommand = snap.managedCommand;
        dm.releaseNotesUrl = snap.releaseNotesUrl;
        dm.canApply = snap.canApply;
        dm.busy = snap.busy;
        dm.osVersion = snap.osVersion;
        dm.configDir = snap.configDir;
        dm.dataDir = snap.dataDir;
        dm.executablePath = snap.executablePath;
        dm.logFilePath = snap.logFilePath;
        dm.logsDir = snap.logsDir;
        dm.debugPreview = snap.debugReportMarkdown;
    }
    UpdatesDiagnosticsActions acts;
    acts.onCheckForUpdates = s.onCheckUpdates;
    acts.onInstallUpdate = s.onInstallUpdate;
    acts.onCopyDebugInfo = s.onCopyDebug;
    acts.onExportDebugDump = s.onExportDebugDump;
    acts.onOpenLogFile = s.onOpenLogFile;
    acts.onOpenLogsFolder = s.onOpenLogsFolder;

    return ScrollView(
        VStack(
            PageHeader("Updates & Diagnostics", "Version checks, redacted debug summary, and rotating application logs."),
            UpdatesDiagnosticsSection(dm, acts, s.autoCheckUpdates, s.verboseLogging)
        ).spacing(14).padding(20).width(Length.percent(100)).alignItems(AlignItems.Stretch)
    ).flexGrow(1).width(Length.percent(100));
}

Widget buildSmRoot(ref SmSession s) @trusted
{
    Widget body;
    switch (s.activePage.value)
    {
        case 1: body = buildDuplicatesTab(s); break;
        case 2: body = buildProtectedTab(s); break;
        case 3: body = buildSettingsPage(s); break;
        default: body = buildPlannerTab(s); break;
    }
    return hintSurface(
        VStack(
            buildTopBar(s),
            body
        ).spacing(0).width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch),
        SurfaceRole.window
    );
}
