/// App-schema classifier with mandatory `PROTECT` guardrails for sensitive files, keys, wallets & VHDs.
module sm.classifier;

import std.algorithm.searching : canFind;
import std.string : toLower;

enum Disposition : string
{
    migrate = "migrate",
    merge = "merge",
    skipDuplicate = "skip_duplicate",
    protect = "protect",
    reviewRare = "review_rare",
    deleteJunk = "delete_junk",
}

struct ClassificationResult
{
    string category;
    Disposition disposition = Disposition.migrate;
    string suggestedSubpath;
    string reason;
}

private bool anyContains(string hay, const(string)[] needles) @safe pure nothrow
{
    foreach (n; needles)
        if (hay.canFind(n))
            return true;
    return false;
}

/// Classifies a file using relative path, file name, and lowercase extension.
/// Mandatory `PROTECT` checks ALWAYS run first and override junk/migrate rules.
ClassificationResult classifyPath(string relPath, string fileName, string extLower, ulong sizeBytes) @safe pure
{
    const rp = relPath.toLower();
    const fn = fileName.toLower();

    // 1. Mandatory sensitive / encrypted container protection (highest priority)
    static immutable string[] sensitiveExts = [".pem", ".key", ".p12", ".pfx", ".kdbx", ".vhdx", ".vhd"];
    static immutable string[] sensitiveKeywords = [
        "seed", "backup phrase", "recovery phrase", "recovery key",
        "wallet", "metamask", "bitshares", "private key", "openledger",
    ];
    foreach (ext; sensitiveExts)
    {
        if (extLower == ext)
            return ClassificationResult("Credentials / Vault", Disposition.protect,
                "Archive/Credentials-And-Keys", "Protected sensitive/encrypted file — never auto-deleted.");
    }
    if (anyContains(fn, sensitiveKeywords))
        return ClassificationResult("Credentials / Vault", Disposition.protect,
            "Archive/Credentials-And-Keys", "Protected keyword match — review & store in Bitwarden.");

    // 2. App-schema recognizers (recordings, captures, music, mobile backups)
    if (anyContains(rp, ["overwolf\\game summary", "overwolf/game summary"]))
        return ClassificationResult("Overwolf / Game Summary", Disposition.merge,
            "Videos/Screen Captures/Overwolf/Outplayed", "Merge legacy Game Summary into Outplayed (same schema).");
    if (anyContains(rp, ["overwolf\\outplayed", "overwolf/outplayed"]))
        return ClassificationResult("Overwolf / Outplayed", Disposition.merge,
            "Videos/Screen Captures/Overwolf/Outplayed", "Merge into existing Outplayed folder.");
    if (anyContains(rp, ["overwolf\\fuze.tv", "overwolf/fuze.tv"]))
        return ClassificationResult("Overwolf / Fuze.tv", Disposition.migrate,
            "Videos/Screen Captures/Overwolf/Fuze.tv", "Keep Overwolf app subfolder grouping.");
    if (anyContains(rp, ["\\obs\\", "/obs/", "obs studio"]))
        return ClassificationResult("OBS", Disposition.merge,
            "Videos/Screen Captures/OBS", "Preserve hand-organized OBS subfolder tree.");
    if (anyContains(rp, ["shadowplay", "nvidia"]))
    {
        if (extLower == ".mp4" || extLower == ".mkv" || extLower == ".avi")
            return ClassificationResult("ShadowPlay", Disposition.migrate,
                "Videos/Screen Captures/ShadowPlay", "Screen capture video -> ShadowPlay.");
    }
    if (anyContains(rp, ["medal.tv", "medal\\"]))
        return ClassificationResult("Medal.tv", Disposition.merge,
            "Videos/Screen Captures/Medal.tv", "Merge Medal.tv clips.");
    if (anyContains(rp, ["steelseries"]))
        return ClassificationResult("SteelSeries Moments", Disposition.migrate,
            "Videos/Screen Captures/SteelSeries Moments", "SteelSeries capture schema.");
    if (anyContains(rp, ["gamebar", "captures\\"]) && (extLower == ".mp4" || extLower == ".png"))
        return ClassificationResult("GameBar", Disposition.merge,
            "Videos/Screen Captures/GameBar", "Merge Windows GameBar capture.");
    if (anyContains(rp, ["baronreplays", "baron replays"]))
        return ClassificationResult(extLower == ".lpr" ? "BaronReplays" : "Baron Replays Video",
            Disposition.migrate,
            extLower == ".lpr" ? "Replays/BaronReplays" : "Videos/Screen Captures/Baron Replays",
            "Split BaronReplays data vs rendered video.");
    if (anyContains(rp, ["playstv", "plays.tv"]))
        return ClassificationResult("PlaysTV", Disposition.migrate,
            "Videos/Screen Captures/PlaysTV", "Preserve PlaysTV clip schema.");
    if (anyContains(rp, ["mobilesync\\backup", "mobilesync/backup"]))
        return ClassificationResult("iOS Backup", Disposition.migrate,
            "Backups/iOS", "iOS MobileSync backup — compare hashes before deleting any subelement.");
    if (anyContains(rp, ["sound recordings"]))
        return ClassificationResult("Sound Recordings", Disposition.migrate,
            "Documents/Sound recordings", "Voice recordings belong in Documents\\Sound recordings.");
    if (anyContains(rp, ["#music library", "music library"]))
        return ClassificationResult("Music Library", Disposition.migrate,
            "Music/#Music Library", "Preserve music library structure for player relink.");
    if (anyContains(rp, ["#camera", "dcim"]))
        return ClassificationResult("Camera", Disposition.migrate,
            "Videos/Camera", "Camera media archive.");

    // 3. Presets / LUTs / Rare / Extinct tooling (keep for review)
    static immutable string[] rareKeywords = [
        "nulldc", "skinspotlights", "resource hacker", "reshack", "bios",
        "preset", "lut", "icc", "capture one", "emulator",
    ];
    if (anyContains(rp, rareKeywords) || extLower == ".icc" || extLower == ".cube" || extLower == ".cop")
        return ClassificationResult("Rare / Presets", Disposition.reviewRare,
            "Archive/Apps/Presets-And-Rare", "Preserve rare tools, presets, ICC profiles, or emulation assets.");

    // 4. Outdated installers, drivers, caches
    static immutable string[] junkKeywords = [
        "geforce", "nvidia", "realtek", "intel", "amd-catalyst", "vcredist",
        "dxsetup", "crashdumps", "\\temp\\", "/temp/", "\\cache\\", "/cache/",
    ];
    static immutable string[] installerExts = [".exe", ".msi", ".iso", ".cab"];
    if (anyContains(rp, junkKeywords))
        return ClassificationResult("Driver / Cache / Redist", Disposition.deleteJunk,
            "", "Outdated driver, cache, or redistributable candidate for deletion.");
    foreach (ext; installerExts)
    {
        if (extLower == ext && anyContains(rp, ["downloads"]))
            return ClassificationResult("Downloaded Installer", Disposition.deleteJunk,
                "", "Routine old installer in Downloads — candidate for deletion unless rare.");
    }

    return ClassificationResult("General", Disposition.migrate, "", "Standard file migration.");
}

unittest
{
    auto p1 = classifyPath(`rjamd\Downloads\Leghorn.pem`, "Leghorn.pem", ".pem", 1700);
    assert(p1.disposition == Disposition.protect);

    auto p2 = classifyPath(`rjamd\Downloads\MetaMask Secret Backup Phrase.txt`, "MetaMask Secret Backup Phrase.txt", ".txt", 90);
    assert(p2.disposition == Disposition.protect);

    auto p3 = classifyPath(`Videos\Overwolf\Game Summary\LOL\clip.mp4`, "clip.mp4", ".mp4", 1024);
    assert(p3.disposition == Disposition.merge);
    assert(p3.suggestedSubpath == "Videos/Screen Captures/Overwolf/Outplayed");

    auto p4 = classifyPath(`rjamd\Documents\Sound recordings\call.m4a`, "call.m4a", ".m4a", 5000);
    assert(p4.disposition == Disposition.migrate);
    assert(p4.suggestedSubpath == "Documents/Sound recordings");

    auto p5 = classifyPath(`rjamd\Downloads\Realtek_audio_driver.exe`, "Realtek_audio_driver.exe", ".exe", 9999);
    assert(p5.disposition == Disposition.deleteJunk);

    // Even if a sensitive file is inside Downloads/temp, PROTECT MUST win!
    auto p6 = classifyPath(`rjamd\Downloads\temp\wallet_backup.kdbx`, "wallet_backup.kdbx", ".kdbx", 4096);
    assert(p6.disposition == Disposition.protect);
}
