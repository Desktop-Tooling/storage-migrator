/// Version metadata for `storage-migrator` (single source of truth: root `VERSION`).
module sm.versioninfo;

import std.string : strip;

enum string APP_ID = "storage-migrator";
enum string APP_NAME = "Storage Migrator";
enum string APP_REPO = "Desktop-Tooling/storage-migrator";
enum string APP_VERSION = import("VERSION").strip;

string appVersionLine() @safe pure nothrow
{
    return APP_NAME ~ " v" ~ APP_VERSION;
}
