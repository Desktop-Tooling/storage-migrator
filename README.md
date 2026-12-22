# Storage Migrator

Cross-drive 3-stage hash deduplicator, app-schema classifier, and safe migration planner built in D + Dew/DUI + `tgc`.

## Features

- **3-stage progressive deduplication**: exact byte size bucket → 64 KiB head/tail partial SHA-256 → full streaming SHA-256 (detects both exact and renamed duplicates across drives).
- **App-schema classifier**: recognizes OBS, Overwolf (`Outplayed`, `Game Summary` merge hint, `Fuze.tv`), ShadowPlay, Medal.tv, GameBar, SteelSeries Moments, BaronReplays, PlaysTV, iOS MobileSync backups, Music Library, Sound recordings, and Camera folders.
- **Mandatory sensitive-file protection**: keys, certs, wallet backups, seed phrases, `.vhdx`/`.vhd`, and `.kdbx` files are unconditionally flagged `PROTECT` and never auto-deleted.
- **Capacity projection & plan export**: Before/After drive headroom bars (`CapacityBar` + `MetricStatCard`), Markdown and KDL export, and verified copy-then-delete executor (dry-run by default).
- **OS-synced Light/Dark themes** and standardized 3-card **Updates & Diagnostics** backed by `app-essentials`.

## Build & Test

```powershell
dub test --compiler=ldc2
dub build --compiler=ldc2 --config=application
$env:VELLO_BRIDGE_DIR = "path\to\vello_bridge\target\release"
dub build --compiler=ldc2 --config=windowed
```

## License

MIT — see [LICENSE](LICENSE).
