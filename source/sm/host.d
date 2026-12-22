/// Headless smoke + GPU windowed (GLFW + Vello) host for `storage-migrator`.
module sm.host;

import app_essentials;
import dew;
import dui;
import sm.config;
import sm.planner;
import sm.scanner;
import sm.ui;
import sm.versioninfo;
import std.file : write;
import std.format : format;
import std.path : buildPath;
import std.stdio : stderr, writeln;

void initSession(ref SmSession s) @trusted
{
    s.cfg = loadConfig();
    s.darkMode = State!bool(s.cfg.darkMode);
    s.autoCheckUpdates = State!bool(s.cfg.autoCheckUpdates);
    s.verboseLogging = State!bool(s.cfg.verboseLogging);
    s.sourceDir = State!string(s.cfg.sourceDir);
    s.targetDir = State!string(s.cfg.targetDir);

    BuildInfo bi;
    bi.appId = APP_ID;
    bi.appName = APP_NAME;
    bi.appVersion = APP_VERSION;
    bi.toolkit = "D + dui / dew / tgc";
    bi.repoSlug = APP_REPO;
    bi.issuesUrl = "https://github.com/" ~ APP_REPO ~ "/issues";
    s.essentials = new AppEssentials(bi, s.cfg.verboseLogging);
}

void wireActions(ref SmSession s) @trusted
{
    auto sp = &s;
    sp.onScanCompare = () @trusted {
        sp.cfg.sourceDir = sp.sourceDir.value;
        sp.cfg.targetDir = sp.targetDir.value;
        saveConfig(sp.cfg);
        auto src = scanDirectory(sp.cfg.sourceDir, true);
        auto dst = scanDirectory(sp.cfg.targetDir, false);
        auto cap = queryDriveCapacity(sp.cfg.targetDir);
        sp.plan = buildMigrationPlan(sp.cfg.sourceDir, sp.cfg.targetDir, src.files, dst.files, cap);
        sp.hasPlan = true;
        sp.statusMsg = format("Scanned %u files · %u dup clusters", sp.plan.dedupe.totalFiles, sp.plan.dedupe.clusters.length);
        sp.bump();
    };
    sp.onExportMd = () @trusted {
        if (!sp.hasPlan) return;
        const p = buildPath(sp.cfg.targetDir, "migration-plan.md");
        try { write(p, exportPlanMarkdown(sp.plan)); sp.statusMsg = "Exported " ~ p; }
        catch (Exception e) { sp.statusMsg = "Export failed: " ~ e.msg; }
        sp.bump();
    };
    sp.onExportKdl = () @trusted {
        if (!sp.hasPlan) return;
        const p = buildPath(sp.cfg.targetDir, "migration-plan.kdl");
        try { write(p, exportPlanKdl(sp.plan)); sp.statusMsg = "Exported " ~ p; }
        catch (Exception e) { sp.statusMsg = "Export failed: " ~ e.msg; }
        sp.bump();
    };
    sp.onDryRun = () @trusted {
        if (!sp.hasPlan) return;
        auto r = executePlan(sp.plan, true, false);
        sp.statusMsg = format("Dry-run: %u copy, %u dup skip, %u protected kept", r.copied, r.skippedDupes, r.protectedKept);
        sp.bump();
    };
    sp.onCheckUpdates = () @trusted { if (sp.essentials !is null) sp.essentials.checkForUpdates(); sp.bump(); };
    sp.onInstallUpdate = () @trusted { if (sp.essentials !is null) sp.essentials.installUpdate(); sp.bump(); };
    sp.onCopyDebug = () @trusted { if (sp.essentials !is null) sp.essentials.copyDebugInfo(); sp.bump(); };
    sp.onExportDebugDump = () @trusted {
        if (sp.essentials !is null) sp.statusMsg = "Exported debug dump: " ~ sp.essentials.exportDebugDumpFile();
        sp.bump();
    };
    sp.onOpenLogFile = () @trusted { if (sp.essentials !is null) sp.essentials.openLogFile(); };
    sp.onOpenLogsFolder = () @trusted { if (sp.essentials !is null) sp.essentials.openLogsFolder(); };
}

int runHeadlessSmoke() @trusted
{
    writeln(appVersionLine());
    SmSession s;
    initSession(s);
    wireActions(s);

    DuiApp app;
    bindSmStates(app, s);
    s.onToggleTheme = () @trusted {
        s.darkMode = !s.darkMode.value;
        app.theme.setMode(s.darkMode.value ? ThemeMode.dark : ThemeMode.light);
        s.bump();
    };

    app.init((ref UiBuilder ui) { return buildSmRoot(s); }, new SoftwareBackend(1160, 740));
    app.theme.reset(ThemeMode.dark);
    app.dew.resize(1160, 740);
    app.frame();
    const darkCmds = app.dew.list.cmds.length;

    app.theme.reset(ThemeMode.light);
    s.darkMode = false;
    app.frame();
    const lightCmds = app.dew.list.cmds.length;

    s.activePage = 1;
    app.frame();
    const dupCmds = app.dew.list.cmds.length;

    s.activePage = 2;
    app.frame();
    const protCmds = app.dew.list.cmds.length;

    s.activePage = 3;
    app.frame();
    const settingsCmds = app.dew.list.cmds.length;

    writeln("smoke OK: dark=", darkCmds, " light=", lightCmds, " dup=", dupCmds, " prot=", protCmds, " settings=", settingsCmds);
    return (darkCmds > 10 && lightCmds > 10 && dupCmds > 5 && protCmds > 5 && settingsCmds > 10) ? 0 : 1;
}

version (SmWindowed)
{
    import glfw3.api;
    import std.utf : encode;

    version (Windows)
    {
        import core.sys.windows.windows : GetModuleHandleA, HWND;
        extern (C) HWND glfwGetWin32Window(GLFWwindow* window);
    }

    private struct SmQueuedKey { int key; int act; int mods; }
    private struct SmCbCtx
    {
        double scrollOx = 0, scrollOy = 0;
        bool hasScroll = false;
        uint[64] chars;
        size_t charCount = 0;
        SmQueuedKey[64] keys;
        size_t keyCount = 0;
    }

    private extern (C) void smScrollCb(GLFWwindow* w, double ox, double oy) nothrow @nogc
    {
        auto ctx = cast(SmCbCtx*) glfwGetWindowUserPointer(w);
        if (ctx is null) return;
        ctx.scrollOx += ox; ctx.scrollOy += oy; ctx.hasScroll = true;
    }

    private extern (C) void smCharCb(GLFWwindow* w, uint codepoint) nothrow @nogc
    {
        auto ctx = cast(SmCbCtx*) glfwGetWindowUserPointer(w);
        if (ctx is null || ctx.charCount >= ctx.chars.length) return;
        ctx.chars[ctx.charCount++] = codepoint;
    }

    private extern (C) void smKeyCb(GLFWwindow* w, int key, int scancode, int act, int mods) nothrow @nogc
    {
        auto ctx = cast(SmCbCtx*) glfwGetWindowUserPointer(w);
        if (ctx is null || ctx.keyCount >= ctx.keys.length) return;
        ctx.keys[ctx.keyCount++] = SmQueuedKey(key, act, mods);
    }

    int runWindowedApp() @trusted
    {
        if (!glfwInit()) { stderr.writeln("glfwInit failed"); return 1; }
        scope (exit) glfwTerminate();

        glfwWindowHint(GLFW_CLIENT_API, GLFW_NO_API);
        enum int winW = 1200;
        enum int winH = 780;
        auto window = glfwCreateWindow(winW, winH, "Storage Migrator", null, null);
        if (window is null) return 1;
        scope (exit) glfwDestroyWindow(window);

        auto gpu = new VelloRenderBackend();
        version (Windows)
        {
            gpu.attach(cast(void*) glfwGetWin32Window(window), cast(void*) GetModuleHandleA(null), winW, winH);
        }
        if (!gpu.attached) return 1;
        scope (exit) gpu.shutdown();

        SmSession s;
        initSession(s);
        wireActions(s);
        s.essentials.onRequestQuit = () @trusted { glfwSetWindowShouldClose(window, 1); };

        DuiApp app;
        bindSmStates(app, s);
        s.onToggleTheme = () @trusted {
            s.darkMode = !s.darkMode.value;
            s.cfg.darkMode = s.darkMode.value;
            saveConfig(s.cfg);
            app.theme.setMode(s.darkMode.value ? ThemeMode.dark : ThemeMode.light);
            s.bump();
        };

        app.init((ref UiBuilder ui) { return buildSmRoot(s); }, gpu);
        app.theme.reset(s.cfg.darkMode ? ThemeMode.dark : ThemeMode.light);

        SmCbCtx ctx;
        glfwSetWindowUserPointer(window, &ctx);
        glfwSetScrollCallback(window, &smScrollCb);
        glfwSetCharCallback(window, &smCharCb);
        glfwSetKeyCallback(window, &smKeyCb);

        bool mouseWasDown = false;
        double lastMx = -1, lastMy = -1;
        while (!glfwWindowShouldClose(window))
        {
            glfwWaitEventsTimeout(0.033);
            int fw, fh;
            glfwGetFramebufferSize(window, &fw, &fh);
            if (fw <= 0 || fh <= 0) continue;
            float sx = 1f, sy = 1f;
            glfwGetWindowContentScale(window, &sx, &sy);
            app.dew.syncFromFramebuffer(fw, fh, ScaleFactor(sx, sy));

            double mx = 0, my = 0;
            glfwGetCursorPos(window, &mx, &my);
            if (ctx.hasScroll)
            {
                WheelEvent wev;
                wev.x = cast(float) mx; wev.y = cast(float) my;
                wev.dx = cast(float)(ctx.scrollOx * 48.0);
                wev.dy = cast(float)(-ctx.scrollOy * 108.0);
                ctx.scrollOx = 0; ctx.scrollOy = 0; ctx.hasScroll = false;
                app.wheel(wev);
            }
            if (ctx.charCount > 0)
            {
                foreach (ci; 0 .. ctx.charCount)
                {
                    char[4] cbuf;
                    const n = encode(cbuf, cast(dchar) ctx.chars[ci]);
                    TextInputEvent tev;
                    tev.text = cbuf[0 .. n].idup;
                    app.textInput(tev);
                }
                ctx.charCount = 0;
            }
            if (ctx.keyCount > 0)
            {
                foreach (ki; 0 .. ctx.keyCount)
                {
                    const qk = ctx.keys[ki];
                    if (qk.act != GLFW_PRESS && qk.act != GLFW_REPEAT && qk.act != GLFW_RELEASE) continue;
                    string kname;
                    switch (qk.key)
                    {
                        case GLFW_KEY_ENTER: case GLFW_KEY_KP_ENTER: kname = "Enter"; break;
                        case GLFW_KEY_BACKSPACE: kname = "Backspace"; break;
                        case GLFW_KEY_ESCAPE: kname = "Escape"; break;
                        case GLFW_KEY_TAB: kname = "Tab"; break;
                        case GLFW_KEY_LEFT: kname = "ArrowLeft"; break;
                        case GLFW_KEY_RIGHT: kname = "ArrowRight"; break;
                        case GLFW_KEY_DELETE: kname = "Delete"; break;
                        case GLFW_KEY_SPACE: kname = "Space"; break;
                        default: continue;
                    }
                    KeyEvent kev;
                    kev.key = kname;
                    kev.phase = qk.act == GLFW_RELEASE ? KeyPhase.Up : KeyPhase.Down;
                    kev.shift = (qk.mods & GLFW_MOD_SHIFT) != 0;
                    kev.ctrl = (qk.mods & GLFW_MOD_CONTROL) != 0;
                    kev.alt = (qk.mods & GLFW_MOD_ALT) != 0;
                    kev.meta = (qk.mods & GLFW_MOD_SUPER) != 0;
                    app.key(kev);
                }
                ctx.keyCount = 0;
            }
            const down = glfwGetMouseButton(window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS;
            if (down != mouseWasDown || mx != lastMx || my != lastMy)
            {
                PointerEvent ev;
                ev.x = cast(float) mx; ev.y = cast(float) my;
                ev.kind = PointerKind.Mouse;
                ev.phase = (down != mouseWasDown)
                    ? (down ? PointerPhase.Down : PointerPhase.Up)
                    : PointerPhase.Move;
                ev.button = PointerButton.Left;
                ev.pressed = down;
                ev.primary = true;
                app.pointer(ev);
                if (down != mouseWasDown) app.requestRebuild();
            }
            mouseWasDown = down;
            lastMx = mx;
            lastMy = my;
            app.frame();
        }
        return 0;
    }
}
