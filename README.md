# SmartMediaRenamer

[![License: AGPL v3](https://img.shields.io/badge/License-AGPL%20v3-blue.svg)](LICENSE)

A cross-platform, metadata-based photo and video renamer for file-based media archives. Organize incoming files without rewriting embedded metadata or re-encoding media.

**Version:** 1.0.0 · **Platforms:** Linux (Bash), Windows (PowerShell) or Docker

## Why this project exists

This tool grew out of a migration from Picasa and Advanced Renamer to a self-hosted photo archive using Immich. The goal was to retain control over filenames and directory structure independently of the photo management application. Immich is not required.

## Features

- Recursive input scanning and metadata extraction using [ExifTool](https://exiftool.org/).
- Shared JSON configuration for Linux and Windows.
- Date-based filenames and separate image/video directory trees.
- Camera model fallback and configurable QuickTime timezone interpretation.
- Preservation of already normalized filenames.
- Recursive, case-insensitive filename lookup in existing image and video archives.
- Collision routing into separate numbered duplicate directories instead of overwriting files.
- Dry-run mode and persistent logs.
- No intentional changes to media bytes or embedded metadata; filesystem access and modification times are intentionally set.

## Requirements

- Linux: Bash 4.4+ (Bash 5 recommended), Python 3, ExifTool, GNU coreutils and findutils. On Debian/Ubuntu: `sudo apt install libimage-exiftool-perl python3`.
- Windows: Windows PowerShell 5.1 or PowerShell 7 and ExifTool. Install `exiftool.exe` on PATH or place it and its required supporting files in `exiftool/` next to the script. ExifTool is not bundled.

## Quick start

Download the repository and edit `config.json` before running either script. All five configured directories must already exist. Use disposable test copies first. Keep input, output, duplicates and archive roots separate; the two archive roots may be identical.

### Linux

```bash
bash media_rename.sh --dry-run
bash media_rename.sh
```

### Windows

```powershell
Unblock-File -Path .\media_rename.ps1
.\media_rename.ps1 -DryRun
.\media_rename.ps1
```

### Docker Compose

The docker compose executes as dry-run by default; edit `.env` with the five existing media directories and your local timezone):

```bash
cp .env.example .env
docker compose run --build --rm media-renamer
```

Both services need write access to the configured media directories to create and remove temporary marker files that detect overlapping folders. These mounts are not read-only. Dry-run does not intentionally move media or change timestamps. To move files and update timestamps, explicitly use the live service:

```bash
docker compose --profile live run --build --rm media-renamer-live
```

**Without the dry-run flag, the tool moves files out of INPUT.** Review the dry-run log before running live. Dry-run creates a log, reads metadata, and briefly creates and removes empty overlap markers; it does not intentionally move files or set their timestamps.

## Configuration

`config.json` contains `paths.linux`, `paths.windows`, `useFallback` and `pathRules`. The supplied paths are examples, not directories created automatically.

| Path key | Purpose |
| --- | --- |
| `input` | Incoming media, scanned recursively |
| `output` | Newly organized media, awaiting review |
| `finalImages` | Existing image archive, searched recursively |
| `finalVideo` | Existing video archive, searched recursively |
| `duplicates` | Files with filename collisions, awaiting manual review |

Example path rule:

```json
{"keyword":"a57","model":"Galaxy A57 5G","quicktime":"utc"}
```

Rules match case-insensitive substrings of the full source path, in configuration order. Camera fallback uses the first matching nonempty model when metadata lacks a model and fallback is enabled. QuickTime rules are independent of `useFallback`: `utc` converts applicable video dates to local time, `local` leaves them as recorded, and an empty string supplies no timezone rule. Unmatched videos default to UTC with a warning. Set both hosts to the intended local timezone.

## Naming and timestamps

New filenames use `YYYY_MM_DD HH_MM_SS_<camera>_<original-name>`. An `IMG_` or `VID_` marker is inserted only when the original name starts with `20` and does not already contain the corresponding marker (case-insensitive). Other original names are retained as the suffix.

| Input | Example output |
| --- | --- |
| `DSC_0002.JPG` | `2016_06_05 08_51_58_D2203_DSC_0002.JPG` |
| `20261204_113528.dng` | `2026_12_04 11_35_28_Galaxy A57 5G_IMG_20261204_113528.dng` |
| `IMGP1858.PEF` | `2012_04_29 10_07_50_PENTAX K10D_IMGP1858.PEF` |

A valid existing date prefix in the same format (years 2000–2099, followed by an underscore) preserves the entire filename. A usable metadata or fallback date is still required.

Naming date priority: `DateTimeOriginal`, `CreateDate`, `MediaCreateDate`, then filesystem creation/birth time and modification time if fallback is enabled. Filesystem access and modification time use `DateTimeOriginal`, `CreateDate`, then the filesystem fallback; they can therefore differ from the filename date. Creation time is not explicitly set, but filesystem moves may affect it. Reading files may also affect access time.

The camera model comes from metadata, then a configured fallback, then `UnknownCamera`. Dates outside 2000–2099 are skipped.

## Archive and collision handling

```text
INPUT/ --> OUTPUT/images/YYYY/MM_DD/filename
       --> OUTPUT/video/YYYY/MM_DD/filename
       --> DUPLICATES/<output-name>_2/images/YYYY/MM_DD/filename
       --> DUPLICATES/<output-name>_3/... (if needed)
```

FINAL roots are indexed before processing and are not destinations. A matching basename anywhere in the corresponding FINAL archive, or an occupied target path in OUTPUT, routes the incoming file to DUPLICATES. Numbered duplicate paths are checked until a free destination is found. Dry-run also tracks planned destinations.

This is **filename collision detection, not content deduplication**. Different files can share a filename, and identical files with different names may not be detected. Review duplicates and manually move approved output into your archive. Do not modify the archive concurrently with a run.

## Command-line options

| Linux | Windows | Purpose |
| --- | --- | --- |
| `--dry-run` | `-DryRun` | Preview |
| `--config FILE` | `-Config FILE` | Alternate JSON |
| `--input PATH` | `-Input PATH` | Input override |
| `--output PATH` | `-Output PATH` | Output override |
| `--final-images PATH` | `-FinalImages PATH` | Image archive override |
| `--final-video PATH` | `-FinalVideo PATH` | Video archive override |
| `--final PATH` | `-Final PATH` | Shared archive override |
| `--duplicates PATH` | `-Duplicates PATH` | Duplicate root override |
| `--use-fallback true\|false` | `-UseFallback true\|false` | Toggle fallback |
| `--help` | `-Help` | Usage |

Both scripts also accept positional paths in order: INPUT, OUTPUT, FINAL, DUPLICATES. Named options override positional values, which override JSON defaults. Specific FINAL options override the shared FINAL option. The default configuration is loaded from the script directory.

## Supported extensions

Images and RAW: JPG, JPEG, PNG, HEIC, HEIF, TIF, TIFF, WEBP, GIF, BMP, DNG, CR2, CR3, NEF, ARW, PEF, RAF.

Video: MP4, MOV, AVI, MKV, MTS, M2TS, 3GP, WEBM, MPG, MPEG, WMV.

Extensions are case-insensitive. Metadata availability depends on the file and ExifTool. Unsupported files remain in INPUT. XMP sidecars are not moved or paired automatically.

## Logging and validation

Logs are written to `logs/` next to the scripts, including planned or actual destinations, collision matches, warnings and summary counts. Review `failed` and `skipped` as well as the process exit status.

The pre-release Linux V16 and Windows V17 scripts were tested on the same 31-media-file fixture on 2026-12-10. Each run moved 23 files to OUTPUT and 8 to DUPLICATES, skipped one unsupported file and reported zero failures. Before/after SHA-256 and modification-time checks passed on both platforms. The release packaging changes filenames, version labels and example configuration paths only.

## Limitations and safety

- Not a backup tool. Keep independent backups and verify mount availability before running.
- No built-in checksum verification, content deduplication, rollback or concurrency lock.
- Timestamp updates occur before moves; a failed move may leave changed filesystem timestamps.
- Access and creation time preservation was not independently validated; cross-filesystem behavior may differ.
- The full production archive and repeated OUTPUT collisions were not retested on these exact pre-release versions. Not every supported extension or timezone edge case has been tested.
- Logs contain full local paths and filenames. Do not publish personal logs or configuration files.

## Roadmap / Future enhancements

- **Customizable metadata-driven filename templates:** Future versions are planned to support user-defined naming conventions using additional metadata fields available through ExifTool, such as lens model, ISO, focal length, camera manufacturer, GPS coordinates or video resolution. The goal is to configure filename templates in the shared JSON file without modifying either script. This is not implemented in v1.0.0.

- **Undo / rollback:** Record completed operations in a structured journal, including original paths, filenames and filesystem timestamps, to support safe reversal of a previous run. Validate destination conflicts and file identity before restoring files; never overwrite existing files.
- **Web-based interface:** Provide an optional browser-based interface for configuration, dry-run previews, live execution, progress and log review, and rollback. Explore a standalone Docker deployment alongside Immich or other self-hosted photo managers, with authenticated access and restricted filesystem permissions. No Immich dependency is planned.

These are planned enhancements, not features available in v1.0.0.

## Development and contributions

Developed through AI-assisted coding and hands-on testing against a real photo archive. Bug reports and suggestions are welcome; include anonymized filenames, platform, relevant metadata and dry-run output. See [CHANGELOG.md](CHANGELOG.md) for release history.

## License

Licensed under the GNU Affero General Public License, version 3 only (AGPL-3.0-only). See [LICENSE](LICENSE). Distributed without warranty to the extent permitted by applicable law.

ExifTool is a separately installed external tool and is not bundled in this release; its own license applies.
