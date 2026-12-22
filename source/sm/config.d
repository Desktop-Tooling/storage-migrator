/// Persistent KDL configuration & OS dark/light theme sync for `storage-migrator`.
module sm.config;

import std.file : exists, mkdirRecurse, readText, write;
import std.format : format;
import std.path : buildPath, dirName;
import std.process : environment;
import std.string : indexOf, lineSplitter, strip;

struct SmConfig
{
    string sourceDir;
    string targetDir;
    bool darkMode = true;
    bool autoCheckUpdates = true;
    bool verboseLogging = false;
}

bool detectOsDarkMode() @trusted
{
    version (Windows)
    {
        import core.sys.windows.windef : DWORD, HKEY;
        import core.sys.windows.winnt : KEY_READ;
        import core.sys.windows.winreg : HKEY_CURRENT_USER, RegCloseKey, RegOpenKeyExW, RegQueryValueExW;
        import core.sys.windows.winerror : ERROR_SUCCESS;
        enum DWORD REG_DWORD_VAL = 4;

        HKEY hKey;
        wstring subKey = "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"w;
        if (RegOpenKeyExW(HKEY_CURRENT_USER, subKey.ptr, 0, KEY_READ, &hKey) == ERROR_SUCCESS)
        {
            scope (exit) RegCloseKey(hKey);
            DWORD val = 0;
            DWORD size = DWORD.sizeof;
            DWORD type = 0;
            wstring valueName = "AppsUseLightTheme"w;
            if (RegQueryValueExW(hKey, valueName.ptr, null, &type, cast(ubyte*) &val, &size) == ERROR_SUCCESS
                && type == REG_DWORD_VAL)
            {
                return val == 0;
            }
        }
        return true;
    }
    else
    {
        return true;
    }
}

string configFilePath() @trusted
{
    version (Windows)
    {
        auto base = environment.get("APPDATA", environment.get("USERPROFILE", "."));
        return buildPath(base, "Desktop-Tooling", "storage-migrator", "config.kdl");
    }
    else
    {
        auto base = environment.get("XDG_CONFIG_HOME", buildPath(environment.get("HOME", "."), ".config"));
        return buildPath(base, "storage-migrator", "config.kdl");
    }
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

private string kdlUnesc(string s) @safe pure nothrow
{
    string o;
    bool esc = false;
    foreach (c; s)
    {
        if (esc) { o ~= c; esc = false; }
        else if (c == '\\') esc = true;
        else o ~= c;
    }
    return o;
}

private string quotedValue(string line) @safe pure nothrow
{
    const a = line.indexOf('"');
    if (a < 0) return null;
    const b = line.indexOf('"', a + 1);
    if (b <= a) return null;
    return kdlUnesc(line[a + 1 .. b]);
}

SmConfig loadConfig() @trusted
{
    SmConfig cfg;
    cfg.darkMode = detectOsDarkMode();
    version (Windows)
    {
        cfg.sourceDir = exists(`B:\Backups`) ? `B:\Backups` : "";
        cfg.targetDir = exists(`A:\`) ? `A:\` : "";
    }
    const path = configFilePath();
    if (!exists(path))
        return cfg;
    try
    {
        foreach (raw; readText(path).lineSplitter)
        {
            const line = raw.strip;
            if (!line.length || (line.length >= 2 && line[0] == '/' && line[1] == '/'))
                continue;
            if (line.indexOf("source-dir ") == 0) cfg.sourceDir = quotedValue(line);
            else if (line.indexOf("target-dir ") == 0) cfg.targetDir = quotedValue(line);
            else if (line.indexOf("dark-mode ") == 0) cfg.darkMode = line.indexOf("true") > 0;
            else if (line.indexOf("auto-check-updates ") == 0) cfg.autoCheckUpdates = line.indexOf("true") > 0;
            else if (line.indexOf("verbose-logging ") == 0) cfg.verboseLogging = line.indexOf("true") > 0;
        }
    }
    catch (Exception) {}
    return cfg;
}

bool saveConfig(in SmConfig cfg) @trusted
{
    try
    {
        const path = configFilePath();
        mkdirRecurse(dirName(path));
        write(path, format(
            "// storage-migrator config\n"
            ~ "source-dir \"%s\"\n"
            ~ "target-dir \"%s\"\n"
            ~ "dark-mode %s\n"
            ~ "auto-check-updates %s\n"
            ~ "verbose-logging %s\n",
            kdlEsc(cfg.sourceDir),
            kdlEsc(cfg.targetDir),
            cfg.darkMode ? "true" : "false",
            cfg.autoCheckUpdates ? "true" : "false",
            cfg.verboseLogging ? "true" : "false"
        ));
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}
