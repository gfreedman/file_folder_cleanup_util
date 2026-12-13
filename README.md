# File Folder Cleanup Utility

**[gfreedman.github.io/file_folder_cleanup_util](https://gfreedman.github.io/file_folder_cleanup_util/)**

A safe, interactive tool for consolidating and reorganizing files across multiple folders. Designed to work with **Claude Code** to provide a conversational approach to file organization.

## Philosophy

1. **Safety first** — Every operation can be reversed. Backups are created before any changes.
2. **Transparency** — You see exactly what will happen before it happens (dry-run by default).
3. **Minimal friction** — 2 approval prompts total: one to generate scripts, one to execute.

## Features

- Scans folders to identify duplicates (SHA-256), large files, and naming conflicts
- Choose from built-in templates or define your own folder structure
- Creates a `.tar.gz` backup and a reversal script before any file moves
- Dry-run preview of every planned move
- Complete manifest audit trail

## Requirements

- macOS (uses BSD `find`, `stat`, `shasum`)
- Bash 4+ (macOS ships with 3.2 — see Setup below)
- Claude Code CLI (for the recommended workflow)

## Setup

### With Claude Code

No manual setup needed. Claude Code detects your Bash version automatically and runs `brew install bash` if an upgrade is required — before doing anything else.

### Standalone

Install Bash 4+ once:

```bash
brew install bash
```

If Homebrew is not installed, get it at [brew.sh](https://brew.sh).

## Quick Start

### With Claude Code (recommended)

Clone the repo, open Claude Code in the folder, and describe what you want:

```
You: Help me consolidate my Desktop and Downloads into Documents
```

Claude handles the four phases, asks for approval twice, and reports when done.

**Output directory**: Claude writes generated files to `~/tmp-cleanup/` by default — outside your source directories and outside any cloud-synced folder (iCloud Drive, Dropbox, etc.). The backup tarball contains all your source files and should not be uploaded to cloud storage.

### Standalone

```bash
# Phase 1 — scan (read-only)
bash src/analyze.sh ~/Desktop ~/Downloads

# Phase 2 — propose a structure (read-only)
bash src/propose.sh ~/Documents --template personal

# Phase 3 — generate scripts + backup (1st approval)
bash src/generate_plan.sh \
    --sources ~/Desktop,~/Downloads \
    --target ~/Documents \
    --output ~/tmp-cleanup

# Phase 4 — preview, then execute (2nd approval)
bash src/execute.sh ~/tmp-cleanup/execute_<timestamp>.sh --dry-run
bash src/execute.sh ~/tmp-cleanup/execute_<timestamp>.sh --execute
```

`--execute` asks you to type `yes` before anything moves. Where there is no terminal to type into (Claude Code's shell, a script), add `--yes` to confirm up front: `--execute --yes`. Without it, the run stops with a clear error and moves nothing. `--yes` never skips the missing-backup check and never removes emptied folders. The reversal script accepts `--yes` too.

**Important**: Set `--output` to a directory that is not inside any source directory and not inside a cloud-synced folder. The tool will exit with an error if the output path is inside a source directory.

### How files are placed

- **Loose files** at the top of each source are placed by rules (`--mapping`, or the built-in defaults).
- **Subfolders move whole**, with everything inside them intact. A folder rule (a pattern ending in `/`) picks where a folder goes; otherwise it lands in the target under its own name. Use `--flatten` for the old behavior of placing every file individually.
- **macOS packages** (`.app`, Pages/Numbers/Keynote documents, Photos libraries, ...) are always moved whole and are placed by file rules.
- **Hidden items and symbolic links** at the top of a source are left where they are.

Rules are `pattern|destination`, one per line. Patterns are case-insensitive globs:

```text
*.pdf|Documents/                  # by extension
Screenshot*.png|Media/Images/Screenshots/
*invoice*|Financial/Receipts/     # anywhere in the name
Rhys School Work/|Personal/Kids/Rhys/   # trailing slash = a whole folder
*.mov|~/Movies/                   # destinations may be absolute or start with ~/
```

### Reorganizing inside an existing structure

```bash
bash src/generate_plan.sh --target ~/Documents --output ~/tmp-cleanup \
    --moves moves.txt \
    --trash trash.txt
```

- `--moves`: one `source|destination` pair per line (full paths, `~/` allowed), for merges and renames inside the target that rules can't express.
- `--trash`: one path per line to send to the macOS **Trash** via Finder, so *Put Back* works. Nothing is permanently deleted and the Trash is never emptied. Items on a different volume from your home folder are skipped.

### Safety guarantees

- **Nothing is overwritten.** Collisions (including names that differ only in letter case or Unicode form, which APFS treats as the same) are flagged as `CONFLICT` in the manifest and left alone. The execute and reversal scripts re-check before every move.
- **Nothing is permanently deleted.** Removals go to the Trash.
- **Folder cleanup only removes folders the migration emptied.** Source folders, the target, your home folder and its top-level folders are never removed.

## How It Works

```
PHASE 1: ANALYZE (read-only)
  Inventory files · Detect duplicates via SHA-256 · Flag large files · Find conflicts
                          ↓
PHASE 2: PROPOSE (read-only)
  Choose or define target folder structure (template, auto-suggest, or custom)
                          ↓
PHASE 3: GENERATE (writes 4 files — 1st approval)
  manifest.txt    — complete audit trail of every planned move
  execute.sh      — the migration script
  reversal.sh     — one-command undo
  backup.tar.gz   — backup of everything that will move or go to the Trash
                          ↓
PHASE 4: EXECUTE (2nd approval)
  Dry-run preview → confirm → trash, then move → verify each item → remove folders it emptied
```

## Configuration

### Structure Templates

Built-in templates in `templates/`:

- `structure_personal.txt` — Personal, Home, Financial, Professional, Media, Projects, Archives
- `structure_business.txt` — Clients, Projects, Admin, Resources, Marketing, Assets, Archive
- `structure_minimal.txt` — Documents, Media, Projects, Downloads, Archives
- `structure_developer.txt` — Projects, Reference, Media, Downloads, Config, Data, Archives

### Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `CLEANUP_LARGE_FILE_THRESHOLD` | `104857600` (100 MB) | Flag files larger than this |
| `CLEANUP_DRY_RUN` | `1` | Set to `0` to skip dry-run step |
| `CLEANUP_CREATE_BACKUP` | `1` | Set to `0` to skip backup (not recommended) |
| `CLEANUP_OUTPUT_DIR` | Current directory | Where to write manifest, scripts, and backup |

## Conflict Resolution

| Situation | Behavior |
|-----------|----------|
| Two source files map to the same destination path | Second file marked `CONFLICT` in manifest and skipped |
| Identical content across sources (same SHA-256) | Both appear in analysis report; each is still planned for its destination |
| Destination file already exists at target | Skipped by execute script with a log entry |

The tool never silently overwrites a file.

## Reversal

Two independent recovery paths are generated before any file moves:

```bash
# Option A: reversal script (moves every file back to its original path)
bash ~/tmp-cleanup/reversal_<timestamp>.sh

# Option B: full restore from backup archive
tar -xzf ~/tmp-cleanup/backup_<timestamp>.tar.gz -C /
```

## Known Limitations

- **Symlinks are skipped.** All phases use `find -type f`. Symlinks in source directories are not moved. Move them manually after migration if needed.
- **macOS only.** Uses BSD `stat`, `shasum`, and `find` syntax. Not compatible with Linux GNU coreutils.
- **Bash 4+ required.** macOS ships Bash 3.2. Claude Code handles this automatically; standalone users run `brew install bash` once.

## File Structure

```
file_folder_cleanup_util/
├── README.md
├── LICENSE
├── CONTRIBUTING.md
├── CLAUDE.md                 # Claude Code instructions
├── cleanup.sh                # Main entry point (orchestrates all 4 phases)
├── src/
│   ├── utils.sh              # Shared utilities, validation, logging
│   ├── analyze.sh            # Phase 1: read-only scan
│   ├── propose.sh            # Phase 2: structure proposal
│   ├── generate_plan.sh      # Phase 3: script + backup generation
│   └── execute.sh            # Phase 4: execution wrapper
├── templates/
│   ├── structure_personal.txt
│   ├── structure_business.txt
│   ├── structure_minimal.txt
│   └── structure_developer.txt
├── tests/
│   ├── run_tests.sh
│   ├── test_utils.bats
│   └── test_phases.bats
├── .github/
│   └── workflows/test.yml
└── docs/
    └── index.html            # GitHub Pages site
```

## License

MIT — see [LICENSE](LICENSE).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).
