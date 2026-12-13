#!/bin/bash
# Phase 3: Writes 4 files (manifest, execute script, reversal script, backup). No user files moved.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/utils.sh"

set -e

TIMESTAMP=$(get_timestamp)
MANIFEST_FILE=""
EXECUTE_SCRIPT=""
REVERSAL_SCRIPT=""
BACKUP_FILE=""
MOVES_FILE=""   # --moves: explicit "source|destination" list
FLATTEN=0       # --flatten: place every file individually, ignore folders

declare -a MAPPING_RULES=()

load_default_mappings()
{
    MAPPING_RULES=(
        # Documents
        "*.pdf|Documents/"
        "*.doc|Documents/"
        "*.docx|Documents/"
        "*.txt|Documents/"
        "*.pages|Documents/"
        "*.rtf|Documents/"

        # Spreadsheets
        "*.xls|Documents/Spreadsheets/"
        "*.xlsx|Documents/Spreadsheets/"
        "*.csv|Archives/Data/"
        "*.numbers|Documents/Spreadsheets/"

        # Images
        "*.jpg|Media/Images/Photos/"
        "*.jpeg|Media/Images/Photos/"
        "*.png|Media/Images/"
        "*.gif|Media/Images/"
        "*.heic|Media/Images/Photos/"
        "*.webp|Media/Images/"
        "*.svg|Media/Images/Diagrams/"

        # Audio
        "*.mp3|Media/Audio/"
        "*.m4a|Media/Audio/"
        "*.wav|Media/Audio/"
        "*.aac|Media/Audio/"
        "*.flac|Media/Audio/"

        # Video
        "*.mp4|Media/Video/"
        "*.mov|Media/Video/"
        "*.avi|Media/Video/"
        "*.mkv|Media/Video/"

        # Archives
        "*.zip|Archives/"
        "*.tar|Archives/"
        "*.gz|Archives/"
        "*.tar.gz|Archives/"
        "*.dmg|Archives/Software/"
        "*.pkg|Archives/Software/"

        # Code
        "*.py|Projects/Code/"
        "*.js|Projects/Code/"
        "*.sh|Projects/Code/"
        "*.html|Projects/Code/"
        "*.css|Projects/Code/"

        # Fonts
        "*.ttf|Archives/Fonts/"
        "*.otf|Archives/Fonts/"
        "*.woff|Archives/Fonts/"
    )
}

load_mapping_file()
{
    local mapping_file="$1"

    if [[ ! -f "$mapping_file" ]]
    then
        log_warn "Mapping file not found: $mapping_file"
        log_info "Using default mappings"
        load_default_mappings
        return
    fi

    log_info "Loading custom mappings from: $mapping_file"

    MAPPING_RULES=()

    while IFS='|' read -r pattern destination
    do
        [[ "$pattern" =~ ^# ]] && continue
        [[ -z "$pattern" ]] && continue

        MAPPING_RULES+=("$pattern|$destination")
    done < "$mapping_file"

    log_success "Loaded ${#MAPPING_RULES[@]} mapping rules"
}

# ----------------------------------------------------------------------------
# Rule matching
#
# A mapping rule is "pattern|destination". There are three kinds of pattern:
#
#   *.pdf            A filename glob. Any glob works: "Screenshot*.png",
#                    "*invoice*", "IMG_????.jpg".
#   TAX NOTICE.pdf   An exact filename (just a glob with no wildcards).
#   Buddy/           A trailing slash means a top-level FOLDER inside a source
#                    directory. The whole folder moves as one unit, with
#                    everything inside it (including hidden files) intact.
#
# The first matching rule wins. Matching ignores letter case because APFS,
# the default macOS file system, does too: "Photo.JPG" and "photo.jpg" are the
# same file there.
#
# A destination is normally relative to --target ("Media/Images/"). It may
# also be absolute ("/Users/me/Movies/") or start with "~/" so a rule can send
# things outside the target, for example screen recordings to ~/Movies.
# ----------------------------------------------------------------------------

# macOS puts a NARROW NO-BREAK SPACE (U+202F) before AM/PM in the names of
# screenshots and screen recordings, e.g. "Screenshot 2026-09-26 at 11.13.30 AM.png".
# It looks exactly like a space but is a different character, so a rule typed
# with an ordinary space would never match. Both it and the ordinary no-break
# space (U+00A0) are folded to a plain space before matching. Raw UTF-8 byte
# sequences are used instead of $' ' because bash only understands \u
# escapes when it was started in a UTF-8 locale.
readonly NARROW_NBSP=$'\xe2\x80\xaf'
readonly NBSP=$'\xc2\xa0'

# Print the destination of the first rule of the given kind ("file" or
# "folder") whose pattern matches name. Prints nothing when no rule matches.
match_rule()
{
    local name="$1"
    local kind="$2"

    name="${name//$NARROW_NBSP/ }"
    name="${name//$NBSP/ }"

    # nocasematch makes the [[ == ]] glob comparison below case-insensitive.
    # Remember whether it was already on so we can put it back as we found it.
    local nocasematch_was_on=0
    shopt -q nocasematch && nocasematch_was_on=1
    shopt -s nocasematch

    local rule pattern destination result=""
    for rule in "${MAPPING_RULES[@]}"
    do
        pattern="${rule%%|*}"
        destination="${rule#*|}"

        # Folder rules end in "/", file rules don't. Skip the other kind.
        if [[ "$kind" == "folder" ]]
        then
            [[ "$pattern" == */ ]] || continue
            pattern="${pattern%/}"
        else
            [[ "$pattern" == */ ]] && continue
        fi

        pattern="${pattern//$NARROW_NBSP/ }"
        pattern="${pattern//$NBSP/ }"

        # $pattern is deliberately unquoted: that is what makes bash treat it
        # as a glob. Quoting it would force a literal string comparison.
        if [[ "$name" == $pattern ]]
        then
            result="$destination"
            break
        fi
    done

    (( nocasematch_was_on )) || shopt -u nocasematch

    echo "$result"
}

# Turn a rule destination into an absolute directory path ending in "/".
resolve_destination()
{
    local destination="$1"
    local target_root="$2"

    case "$destination" in
        "~/"*) destination="${HOME}/${destination#\~/}" ;;
        /*)    ;;
        *)     destination="${target_root}/${destination}" ;;
    esac

    [[ "$destination" == */ ]] || destination="${destination}/"
    echo "$destination"
}

# Where a single file should go. Unmatched files land in the target root.
get_destination()
{
    local source_path="$1"
    local target_root="$2"

    local filename
    filename=$(basename "$source_path")

    local destination
    destination=$(match_rule "$filename" file)

    if [[ -n "$destination" ]]
    then
        echo "$(resolve_destination "$destination" "$target_root")${filename}"
    else
        echo "${target_root}/${filename}"
    fi
}

# Where a whole top-level folder should go. An unmatched folder keeps its name
# and lands in the target root, e.g. ~/Downloads/Taxes -> ~/Documents/Taxes.
get_folder_destination()
{
    local folder_name="$1"
    local target_root="$2"

    local destination
    destination=$(match_rule "$folder_name" folder)

    if [[ -n "$destination" ]]
    then
        echo "$(resolve_destination "$destination" "$target_root")${folder_name}"
    else
        echo "${target_root}/${folder_name}"
    fi
}

# ----------------------------------------------------------------------------
# Collision detection
#
# The execute script refuses to overwrite anything, but a collision is far
# better caught here, at plan time, where it shows up in the manifest as a
# CONFLICT the user can review, than as a skipped move later.
# ----------------------------------------------------------------------------

# Destination key -> the source already planned to go there.
declare -A DESTINATION_MAP=()

# APFS treats two names as the same file if they differ only in letter case,
# or only in Unicode normalization ("é" stored as one character vs. "e" plus
# a combining accent, which is how macOS often writes names). Fold both
# differences into one comparison key so such pairs are caught as collisions.
conflict_key()
{
    local path="$1"

    # Only names with non-ASCII characters can differ in normalization, so
    # the common all-ASCII case skips starting an iconv process.
    if [[ "$path" == *[![:ascii:]]* ]]
    then
        # UTF-8-MAC is macOS's decomposed form. Converting from it composes
        # accents onto their letters, so both spellings come out identical.
        path=$(printf '%s' "$path" | iconv -f UTF-8-MAC -t UTF-8 2>/dev/null) || true
    fi

    echo "${path,,}"
}

# Decide the status of one move and print its manifest line.
#   kind: "file" (manifest status PLANNED) or "folder" (PLANNED_DIR)
emit_move()
{
    local kind="$1"
    local source_path="$2"
    local dest_path="$3"

    local status="PLANNED"
    [[ "$kind" == "folder" ]] && status="PLANNED_DIR"
    local notes=""

    # The manifest is one line per entry with "|" between fields, so a path
    # containing "|" or a newline can't be written safely. Flag it instead;
    # the "?" substitution only affects how it is displayed.
    if [[ "$source_path$dest_path" == *[$'|\n']* ]]
    then
        local shown_source="${source_path//[$'|\n']/?}"
        local shown_dest="${dest_path//[$'|\n']/?}"
        echo "CONFLICT|${shown_source}|${shown_dest}|Path contains '|' or a line break; move this one by hand"
        return
    fi

    local key
    key=$(conflict_key "$dest_path")

    # -e is false for a symbolic link whose target is missing, so -L is
    # checked as well: overwriting a link is still overwriting something.
    if [[ -e "$dest_path" || -L "$dest_path" ]]
    then
        status="CONFLICT"
        notes="Destination already exists; it will not be overwritten"
    elif [[ "$kind" == "folder" && "$dest_path/" == "$source_path/"* ]]
    then
        status="CONFLICT"
        notes="Destination is inside the folder being moved"
    elif [[ -n "${DESTINATION_MAP[$key]:-}" ]]
    then
        status="CONFLICT"
        notes="Conflicts with: ${DESTINATION_MAP[$key]}"
    else
        DESTINATION_MAP[$key]="$source_path"
    fi

    if [[ "$kind" == "file" ]]
    then
        local file_size
        file_size=$(get_file_size "$source_path")
        if [[ $file_size -gt $LARGE_FILE_THRESHOLD ]]
        then
            notes="${notes}Large file: $(format_bytes "$file_size")"
        fi
    fi

    echo "$status|$source_path|$dest_path|$notes"
}

# ----------------------------------------------------------------------------
# Trash list (--trash FILE)
#
# One path per line. Each is written to the manifest as a TRASH entry, which
# the execute script sends to the macOS Trash (never deletes outright, never
# empties the Trash). Anything inside a trashed folder is left out of the move
# plan, since it is going to the Trash along with its folder.
# ----------------------------------------------------------------------------
declare -a TRASH_PATHS=()

load_trash_list()
{
    local trash_file="$1"
    local line

    while IFS= read -r line || [[ -n "$line" ]]
    do
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" == "~/"* ]] && line="${HOME}/${line#\~/}"
        TRASH_PATHS+=("${line%/}")
    done < "$trash_file"
}

is_trashed()
{
    local path="$1"
    local trashed

    for trashed in "${TRASH_PATHS[@]}"
    do
        [[ "$path" == "$trashed" || "$path" == "$trashed/"* ]] && return 0
    done
    return 1
}

# Only items on the same volume as your home folder are trashed. On a network
# volume there is no Trash: Finder offers to "Delete Immediately" instead,
# which is a permanent delete. Items elsewhere are left for you to handle.
emit_trash_entries()
{
    local home_device
    home_device=$(stat -f %d "$HOME")
    local path
    for path in "${TRASH_PATHS[@]}"
    do
        if [[ "$path" == *[$'|\n']* ]]
        then
            echo "SKIPPED|${path//[$'|\n']/?}||Path contains '|' or a line break; trash this one by hand"
        elif [[ ! -e "$path" && ! -L "$path" ]]
        then
            echo "SKIPPED|$path||Listed for Trash but not found"
        elif [[ "$(stat -f %d "$path")" != "$home_device" ]]
        then
            echo "SKIPPED|$path||On a different volume from your home folder; trash it in Finder yourself"
        else
            echo "TRASH|$path||"
        fi
    done
}

# ----------------------------------------------------------------------------
# Explicit moves (--moves FILE)
#
# One "source|destination" pair per line, both full paths ("~/" allowed).
# This is for reorganizing inside an existing structure, e.g. merging
# Documents/Financial/Statements into Documents/Financial/Banking, where
# rules about file types aren't enough. A source may be a file or a folder;
# a folder moves as one unit. Every pair gets the same collision checks as
# rule-based moves.
# ----------------------------------------------------------------------------
emit_explicit_moves()
{
    local moves_file="$1"
    local source_path dest_path

    while IFS='|' read -r source_path dest_path || [[ -n "$source_path" ]]
    do
        [[ -z "$source_path" || "$source_path" == \#* ]] && continue
        [[ "$source_path" == "~/"* ]] && source_path="${HOME}/${source_path#\~/}"
        [[ "$dest_path" == "~/"* ]] && dest_path="${HOME}/${dest_path#\~/}"
        source_path="${source_path%/}"
        dest_path="${dest_path%/}"

        if [[ -z "$dest_path" ]]
        then
            echo "SKIPPED|$source_path||No destination given in the moves file"
        elif is_trashed "$source_path"
        then
            continue
        elif [[ -L "$source_path" ]]
        then
            echo "SKIPPED|$source_path|$dest_path|Symbolic link; left in place"
        elif [[ -d "$source_path" ]]
        then
            emit_move folder "$source_path" "$dest_path"
        elif [[ -f "$source_path" ]]
        then
            emit_move file "$source_path" "$dest_path"
        else
            echo "SKIPPED|$source_path|$dest_path|Source not found"
        fi
    done < "$moves_file"
}

# ----------------------------------------------------------------------------
# Packages
#
# Some macOS "files" are really folders that Finder presents as a single item:
# apps, Pages/Numbers/Keynote documents, Photos libraries and so on. Moving
# the pieces of one separately destroys it. So a package is always moved as
# one unit, and it is placed by FILE rules ("*.app|Archives/Software/")
# because to the user it looks like a file, not a folder.
# ----------------------------------------------------------------------------
readonly -a PACKAGE_GLOBS=(
    '*.app' '*.bundle' '*.framework' '*.plugin' '*.kext' '*.appex'
    '*.pages' '*.numbers' '*.key' '*.rtfd'
    '*.photoslibrary' '*.photolibrary' '*.aplibrary' '*.musiclibrary'
    '*.tvlibrary' '*.imovielibrary' '*.fcpbundle' '*.logicx' '*.band'
    '*.xcodeproj' '*.xcworkspace' '*.playground' '*.xcarchive' '*.dSYM'
    '*.workflow' '*.wflow' '*.pkg' '*.mpkg' '*.sparsebundle'
)

is_package_dir()
{
    local name="${1##*/}"
    name="${name,,}"
    local glob

    for glob in "${PACKAGE_GLOBS[@]}"
    do
        # Unquoted on purpose so it is matched as a glob.
        [[ "$name" == ${glob,,} ]] && return 0
    done
    return 1
}

# ----------------------------------------------------------------------------
# Source folders (--sources)
#
# By default only the top level of each source is planned: loose files are
# placed by file rules, and each subfolder moves whole, placed by folder rules
# (or into the target root under its own name). This keeps folders like
# "Rhys School Work" together instead of scattering their contents.
#
# With --flatten the old behavior applies: every file at every depth is placed
# individually by file rules, and subfolder structure is not kept.
# ----------------------------------------------------------------------------
emit_source_top_level()
{
    local source_dir="$1"
    local target_dir="$2"
    local entry name

    while IFS= read -r -d '' entry
    do
        name="${entry##*/}"

        # Hidden items (.DS_Store, .localized, app folders such as .claude)
        # are system or app bookkeeping, not documents. Leave them in place.
        [[ "$name" == .* ]] && continue
        is_trashed "$entry" && continue

        if [[ -L "$entry" ]]
        then
            echo "SKIPPED|$entry||Symbolic link; left in place"
        elif [[ -d "$entry" ]] && is_package_dir "$entry"
        then
            emit_move folder "$entry" "$(get_destination "$entry" "$target_dir")"
        elif [[ -d "$entry" ]]
        then
            # A source folder that holds the target (e.g. target
            # ~/Downloads/Sorted) must not be moved into itself.
            if [[ "$target_dir/" == "$entry/"* ]]
            then
                echo "SKIPPED|$entry||Contains the target folder; left in place"
            else
                emit_move folder "$entry" "$(get_folder_destination "$name" "$target_dir")"
            fi
        elif [[ -f "$entry" ]]
        then
            emit_move file "$entry" "$(get_destination "$entry" "$target_dir")"
        fi
    done < <(find "$source_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null | sort -z)
}

emit_source_flattened()
{
    local source_dir="$1"
    local target_dir="$2"
    local source_path

    # Build "-iname '*.app' -o -iname '*.pages' ..." so find can prune
    # packages: it lists each package once and does not descend into it.
    local -a package_tests=()
    local glob
    for glob in "${PACKAGE_GLOBS[@]}"
    do
        (( ${#package_tests[@]} )) && package_tests+=(-o)
        package_tests+=(-iname "$glob")
    done

    # The listing is read fresh from disk rather than from analyze.sh's
    # export: the export can be stale (it is auto-detected from a shared
    # scratch folder) and it lists the insides of packages, which must
    # never be moved one file at a time.
    #
    # -type f matches only regular files. Symlinks are intentionally excluded
    # to avoid following links out of the source tree. sort -z gives a stable
    # order, so which file "wins" a name collision is the same on every run.
    while IFS= read -r -d '' source_path
    do
        is_trashed "$source_path" && continue

        if [[ -d "$source_path" ]]
        then
            # A package: moved whole, placed by file rules.
            emit_move folder "$source_path" "$(get_destination "$source_path" "$target_dir")"
        else
            emit_move file "$source_path" "$(get_destination "$source_path" "$target_dir")"
        fi
    done < <(find "$source_dir" \
                \( -type d \( "${package_tests[@]}" \) -prune -print0 \) \
                -o \( -type f "${FIND_EXCLUDES[@]}" -print0 \) 2>/dev/null | sort -z)
}

generate_manifest()
{
    local manifest_file="$1"
    local target_dir="$2"
    shift 2
    local source_dirs=("$@")

    log_info "Generating manifest: $manifest_file"

    {
        echo "# ============================================================================"
        echo "# FILE REORGANIZATION MANIFEST"
        echo "# Generated: $(date)"
        echo "# ============================================================================"
        echo "#"
        echo "# This manifest documents all planned file moves."
        echo "# Review carefully before executing."
        echo "#"
        echo "# FORMAT: STATUS | SOURCE | DESTINATION | NOTES"
        echo "#"
        echo "# STATUSES:"
        echo "#   PLANNED      - File will be moved"
        echo "#   PLANNED_DIR  - Folder will be moved as one unit, contents intact"
        echo "#   TRASH        - Item will be moved to the macOS Trash (never emptied)"
        echo "#   CONFLICT     - Not moved: destination exists or collides; resolve by hand"
        echo "#   SKIPPED      - Not moved: see notes (symbolic link, not found, ...)"
        echo "#"
        echo "# Nothing is ever overwritten or permanently deleted."
        echo "#"
        echo "# ============================================================================"
        echo ""
        echo "TARGET_DIR|$target_dir"
        # One line per source so paths containing spaces stay intact.
        local source_dir
        for source_dir in "${source_dirs[@]}"
        do
            echo "SOURCE_DIR|$source_dir"
        done
        echo "GENERATED|$(get_timestamp)"
        echo ""
        echo "# ============================================================================"
        echo "# PLANNED MOVES"
        echo "# ============================================================================"
        echo ""
    } > "$manifest_file"

    {
        # Trash entries come first; the execute script also processes them
        # before any moves.
        emit_trash_entries

        [[ -n "$MOVES_FILE" ]] && emit_explicit_moves "$MOVES_FILE"

        for source_dir in "${source_dirs[@]}"
        do
            if [[ "$FLATTEN" -eq 1 ]]
            then
                emit_source_flattened "$source_dir" "$target_dir"
            else
                emit_source_top_level "$source_dir" "$target_dir"
            fi
        done
    } >> "$manifest_file"

    log_success "Manifest generated with $(grep -cE '^(PLANNED|PLANNED_DIR|TRASH|CONFLICT|SKIPPED)\|' "$manifest_file" || true) entries"

    local conflicts
    conflicts=$(grep -c '^CONFLICT|' "$manifest_file" || true)
    if [[ "$conflicts" -gt 0 ]]
    then
        log_warn "$conflicts conflict(s) will NOT be moved. Search the manifest for CONFLICT to review them."
    fi
}

# Reads manifest at runtime (not inlined paths) — avoids shell injection and keeps the script small.
#
# The generated script must also run under /bin/bash 3.2 (what macOS ships),
# because users run it directly. So it avoids Bash 4 features such as
# associative arrays and ${var,,}.
generate_execute_script()
{
    local script_file="$1"
    local manifest_file="$2"
    local manifest_basename
    manifest_basename=$(basename "$manifest_file")

    # Validate before interpolating into the generated shell script.
    if [[ ! "$manifest_basename" =~ ^[A-Za-z0-9._-]+$ ]]
    then
        log_error "Manifest filename contains unexpected characters: $manifest_basename"
        log_error "Ensure CLEANUP_OUTPUT_DIR contains only alphanumeric characters, dots, dashes, or underscores."
        exit 1
    fi

    log_info "Generating execute script: $script_file"

    # 'HEADER' is quoted (no interpolation) — variables like $moved are for the
    # generated script's runtime, not expand-time. MANIFEST_READER is unquoted
    # so $manifest_basename interpolates now, embedding the filename at generation time.
    cat > "$script_file" << 'HEADER'
#!/bin/bash
# Auto-generated by generate_plan.sh. Dry-run by default; pass --execute to move files.
#
# Safety guarantees:
#   * Nothing is ever overwritten. A move whose destination already exists is
#     skipped and reported.
#   * Nothing is permanently deleted. TRASH entries go to the macOS Trash,
#     and this script never empties the Trash.

set -e
# Counters use $(( n + 1 )) rather than (( n++ )) because under set -e,
# (( 0 )) evaluates as false and exits 1 the first time a counter increments from zero.

DRY_RUN=1

if [[ "${1:-}" == "--execute" ]]
then
    DRY_RUN=0
    echo "*** EXECUTE MODE - Files will be moved ***"
    echo ""

    # Confirmation. "--execute --yes" confirms up front, for runs where
    # nobody is at a keyboard, such as Claude Code's shell tool (used only
    # after the user has approved in the conversation). There is deliberately
    # no environment variable for this: one left set in a shell profile
    # would silently skip the prompt on every future run.
    #
    # Why the explicit check on read: when stdin is not a terminal and holds
    # no answer, read hits end-of-file and returns 1. Under set -e that used
    # to kill this script on the spot, with no message and nothing moved,
    # which looked like a hang or a silent success. Now it says what
    # happened and how to confirm.
    if [[ "${2:-}" == "--yes" ]]
    then
        echo "Confirmed with --yes."
    else
        if ! read -r -p "Are you sure? Type 'yes' to proceed: " confirm
        then
            echo "Aborted: no answer received (end of input, e.g. no terminal attached). Nothing was moved." >&2
            echo "To confirm without a prompt, run again with: --execute --yes" >&2
            exit 1
        fi
        if [[ "$confirm" != "yes" ]]
        then
            echo "Aborted. Nothing was moved."
            exit 0
        fi
    fi
else
    echo "*** DRY RUN MODE - No files will be moved ***"
    echo "Run with --execute to perform actual moves"
    echo ""
fi

moved=0
trashed=0
skipped=0
failed=0

# The log goes next to this script (the --output folder, with the manifest,
# backup and reversal script), never into whatever folder the user happens
# to be in. It lists every personal file path that moved, so writing it to
# the current directory once dropped it inside a git repo, one "git add"
# away from being pushed. cd + pwd turns a relative $0 into a full path, so
# the "Log file:" line printed at the end is one the user can open.
#
# CDPATH is cleared for the cd: if a user has CDPATH set, cd prints the
# folder it switched to, and that text would end up inside log_file.
log_file="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/execution_log_$(date +%Y-%m-%d_%H-%M-%S).txt"

# Create the log readable by its owner only (600). Other accounts on the Mac
# have no business seeing a list of this user's personal file paths. The
# umask applies only inside the ( ) subshell.
(umask 077 && : >> "$log_file")

log()
{
    echo "$1"
    echo "$(date '+%Y-%m-%d %H:%M:%S') | $1" >> "$log_file"
}

# Send one file or folder to the Trash.
#
# Finder is asked to do it, which is what makes "Put Back" in the Trash work.
# (Moving an item into ~/.Trash yourself skips the bookkeeping Put Back
# needs.) The first time, macOS may ask to let Terminal control Finder.
#
# If Finder isn't available (no GUI session, or permission refused), the item
# is moved into ~/.Trash directly: still recoverable, just without Put Back.
# CLEANUP_TRASH_DIR overrides the Trash location; the automated tests use it
# so they never touch the real Trash.
move_to_trash()
{
    local item="$1"

    if [[ -z "${CLEANUP_TRASH_DIR:-}" ]] && command -v osascript > /dev/null 2>&1
    then
        # The path is handed to AppleScript as an argument (item 1 of argv),
        # never pasted into the script text, so quotes or backslashes in a
        # filename can't change what the script does.
        if osascript -e 'on run argv' \
                     -e 'tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)' \
                     -e 'end run' "$item" > /dev/null 2>&1
        then
            [[ ! -e "$item" && ! -L "$item" ]] && return 0
        fi
    fi

    local trash_dir="${CLEANUP_TRASH_DIR:-$HOME/.Trash}"
    local name
    name=$(basename "$item")
    local dest="$trash_dir/$name"

    # Never overwrite something already in the Trash: add a unique suffix.
    if [[ -e "$dest" || -L "$dest" ]]
    then
        dest="$trash_dir/$name $(date +%H-%M-%S)-$$"
    fi

    mkdir -p "$trash_dir" || return 1
    mv -n "$item" "$dest" 2> /dev/null || true

    # Success means the item is gone from where it was. (Checking for it
    # inside ~/.Trash isn't reliable: macOS privacy protection can stop
    # Terminal from looking inside the Trash even though moving into it works.)
    [[ ! -e "$item" && ! -L "$item" ]]
}

HEADER

    cat >> "$script_file" << MANIFEST_READER

MANIFEST_FILE="\$(dirname "\$0")/${manifest_basename}"

if [[ ! -f "\$MANIFEST_FILE" ]]
then
    echo "Error: Manifest not found: \$MANIFEST_FILE" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Pass 1: Trash. Done before any moves so an item inside a folder that is
# about to move is dealt with at the path the manifest recorded.
# ---------------------------------------------------------------------------
while IFS='|' read -r status source dest notes
do
    [[ "\$status" != "TRASH" ]] && continue
    [[ -z "\$source" ]] && continue

    if [[ ! -e "\$source" && ! -L "\$source" ]]
    then
        log "SKIPPED (not found): \$source"
        skipped=\$(( skipped + 1 ))
    elif [[ "\$DRY_RUN" -eq 1 ]]
    then
        echo "[DRY RUN] Would move to Trash: \$source"
    elif move_to_trash "\$source"
    then
        log "TRASHED: \$source"
        trashed=\$(( trashed + 1 ))
    else
        log "FAILED (Trash): \$source"
        failed=\$(( failed + 1 ))
    fi
done < "\$MANIFEST_FILE"

# ---------------------------------------------------------------------------
# Pass 2: Moves. PLANNED is a single file; PLANNED_DIR is a whole folder,
# moved as one unit so everything inside it (hidden files included) stays
# together.
# ---------------------------------------------------------------------------
while IFS='|' read -r status source dest notes
do
    [[ "\$status" != "PLANNED" && "\$status" != "PLANNED_DIR" ]] && continue
    [[ -z "\$source" || -z "\$dest" ]] && continue

    basename_file="\$(basename "\$source")"

    # The source must still be there, and still be the same kind of thing.
    if [[ "\$status" == "PLANNED_DIR" ]]
    then
        [[ -d "\$source" && ! -L "\$source" ]] && source_ok=1 || source_ok=0
    else
        [[ -f "\$source" ]] && source_ok=1 || source_ok=0
    fi

    if [[ "\$source_ok" -ne 1 ]]
    then
        log "SKIPPED (not found): \$source"
        skipped=\$(( skipped + 1 ))
        continue
    fi

    # Never overwrite. -e alone misses a symbolic link whose target is gone,
    # hence -L too. On APFS this check ignores letter case, so "Photo.jpg"
    # counts as existing when "photo.jpg" is already there.
    if [[ -e "\$dest" || -L "\$dest" ]]
    then
        log "SKIPPED (destination exists, not overwritten): \$dest"
        skipped=\$(( skipped + 1 ))
        continue
    fi

    if [[ "\$DRY_RUN" -eq 1 ]]
    then
        if [[ "\$status" == "PLANNED_DIR" ]]
        then
            echo "[DRY RUN] Would move folder: \$basename_file/"
        else
            echo "[DRY RUN] Would move: \$basename_file"
        fi
        continue
    fi

    if ! mkdir -p "\$(dirname "\$dest")"
    then
        log "FAILED (could not create folder): \$(dirname "\$dest")"
        failed=\$(( failed + 1 ))
        continue
    fi

    # -n refuses to overwrite even if something appeared at \$dest after the
    # check above. macOS's mv exits 0 when -n makes it decline, so success is
    # confirmed by looking at the file system rather than the exit code.
    mv -n "\$source" "\$dest" 2> /dev/null || true

    if [[ -e "\$dest" && ! -e "\$source" ]]
    then
        log "MOVED: \$source -> \$dest"
        moved=\$(( moved + 1 ))
    else
        log "FAILED: \$source"
        failed=\$(( failed + 1 ))
    fi
done < "\$MANIFEST_FILE"

MANIFEST_READER

    cat >> "$script_file" << 'FOOTER'

echo ""
echo "=============================================="
echo "EXECUTION COMPLETE"
echo "=============================================="
echo ""

if [[ "$DRY_RUN" -eq 1 ]]
then
    echo "This was a DRY RUN. No files were moved."
    echo "Run with --execute to perform actual moves."
else
    echo "Moved:    $moved"
    echo "Trashed:  $trashed (in the Trash, not deleted)"
    echo "Skipped:  $skipped"
    echo "Failed:   $failed"
    echo ""
    echo "Log file: $log_file"
fi
FOOTER

    chmod +x "$script_file"

    log_success "Execute script generated"
}

# LIFO order: reversal must process manifest bottom-up so children are restored
# before their parent directories are checked/removed.
generate_reversal_script()
{
    local script_file="$1"
    local manifest_file="$2"
    local manifest_basename
    manifest_basename=$(basename "$manifest_file")

    if [[ ! "$manifest_basename" =~ ^[A-Za-z0-9._-]+$ ]]
    then
        log_error "Manifest filename contains unexpected characters: $manifest_basename"
        exit 1
    fi

    log_info "Generating reversal script: $script_file"

    cat > "$script_file" << REVERSAL_SCRIPT
#!/bin/bash
# Auto-generated reversal script. Moves files back to original locations (LIFO order).
# Like the execute script, it never overwrites anything: if something now
# occupies an original location, that item is reported and left where it is.

set -e

echo "=============================================="
echo "REVERSAL SCRIPT"
echo "=============================================="
echo ""
echo "This will move files back to their original locations."

# Same confirmation rules as the execute script: "--yes" confirms up front
# (no environment variable, on purpose); with no answer, say so and stop
# instead of exiting silently under set -e.
if [[ "\${1:-}" == "--yes" ]]
then
    echo "Confirmed with --yes."
else
    if ! read -r -p "Are you sure? Type 'yes' to proceed: " confirm
    then
        echo "Aborted: no answer received (end of input, e.g. no terminal attached). Nothing was moved back." >&2
        echo "To confirm without a prompt, run again with: --yes" >&2
        exit 1
    fi
    if [[ "\$confirm" != "yes" ]]
    then
        echo "Aborted. Nothing was moved back."
        exit 0
    fi
fi

echo ""

MANIFEST_FILE="\$(dirname "\$0")/${manifest_basename}"

if [[ ! -f "\$MANIFEST_FILE" ]]
then
    echo "Error: Manifest not found: \$MANIFEST_FILE" >&2
    exit 1
fi

reverse_lines()
{
    # Three-way portability shim: macOS ships tail -r, Linux ships tac,
    # awk is the universal fallback when neither is available.
    if command -v tac &> /dev/null
    then
        tac "\$1"
    elif tail -r /dev/null &> /dev/null
    then
        tail -r "\$1"
    else
        awk '{a[NR]=\$0} END {for(i=NR;i>=1;i--) print a[i]}' "\$1"
    fi
}

restored=0
blocked=0
failed=0
trashed=0

while IFS='|' read -r status source dest notes
do
    [[ "\$status" =~ ^# ]] && continue

    # Trashed items can't be pulled back from here; see the note at the end.
    if [[ "\$status" == "TRASH" ]]
    then
        trashed=\$(( trashed + 1 ))
        continue
    fi

    [[ "\$status" != "PLANNED" && "\$status" != "PLANNED_DIR" ]] && continue
    [[ -z "\$source" ]] && continue

    basename_file="\$(basename "\$source")"
    source_dir="\$(dirname "\$source")"

    # Nothing at the destination means this item was never moved (or was
    # already put back). Nothing to do.
    [[ -e "\$dest" || -L "\$dest" ]] || continue

    if [[ -e "\$source" || -L "\$source" ]]
    then
        echo "Not restored (something new is at the original location): \$source"
        blocked=\$(( blocked + 1 ))
        continue
    fi

    mkdir -p "\$source_dir"
    # See the execute script: mv -n exits 0 even when it declines, so check.
    mv -n "\$dest" "\$source" 2> /dev/null || true

    if [[ -e "\$source" && ! -e "\$dest" ]]
    then
        echo "Restored: \$basename_file"
        restored=\$(( restored + 1 ))
    else
        echo "Failed to restore: \$source"
        failed=\$(( failed + 1 ))
    fi
done < <(reverse_lines "\$MANIFEST_FILE")

echo ""
echo "Restored: \$restored"
[[ "\$blocked" -gt 0 ]] && echo "Not restored because the original location is occupied: \$blocked"
[[ "\$failed" -gt 0 ]] && echo "Failed: \$failed"
if [[ "\$trashed" -gt 0 ]]
then
    echo ""
    echo "\$trashed item(s) were sent to the Trash by this migration."
    echo "To restore them: open the Trash, select them, and choose File > Put Back."
fi
echo ""
echo "Reversal complete!"
REVERSAL_SCRIPT

    chmod +x "$script_file"

    log_success "Reversal script generated"
}

# Back up exactly what the plan touches: every file or folder that will be
# moved or trashed, read from the manifest. (Backing up whole source folders
# would miss --moves sources and include things that aren't moving.)
#
# The paths are handed to tar as a NUL-separated list (--null -T) so that
# names containing spaces, quotes or leading dashes pass through untouched.
# tar strips the leading "/" from each path; restore with:
#   tar -xzf backup_<timestamp>.tar.gz -C /
generate_backup()
{
    local backup_path="$1"
    local manifest_file="$2"

    if [[ "$CREATE_BACKUP" -ne 1 ]]
    then
        log_info "Backup creation skipped (CREATE_BACKUP=0)"
        return
    fi

    local backup_file="${backup_path}.tar.gz"
    local list_file="${backup_path}.list"

    local status source_path dest_path notes
    : > "$list_file"
    while IFS='|' read -r status source_path dest_path notes
    do
        case "$status" in
            PLANNED|PLANNED_DIR|TRASH) printf '%s\0' "$source_path" >> "$list_file" ;;
        esac
    done < "$manifest_file"

    if [[ ! -s "$list_file" ]]
    then
        log_info "Nothing to back up: the plan moves no files"
        rm -f "$list_file"
        return
    fi

    # With iCloud "Optimize Mac Storage", files can be "dataless": listed on
    # disk but stored only in iCloud. Reading one for the backup makes macOS
    # download it first, which can be slow and use a lot of disk space.
    local dataless_count
    dataless_count=$(xargs -0 -J % find % -flags +dataless -print < "$list_file" 2>/dev/null | wc -l | tr -d ' ')
    if [[ "$dataless_count" -gt 0 ]]
    then
        log_warn "$dataless_count file(s) are stored only in iCloud and will be downloaded to back them up."
    fi

    log_info "Creating backup: $backup_file"

    local tar_errors="${backup_path}.errors"
    local tar_status=0
    tar -czf "$backup_file" \
        --exclude='.DS_Store' \
        --exclude='.localized' \
        --exclude='._*' \
        --null -T "$list_file" 2> "$tar_errors" || tar_status=$?

    # The list is our own temporary file, not user data.
    rm -f "$list_file"

    if [[ "$tar_status" -eq 0 ]]
    then
        rm -f "$tar_errors"
        local backup_size
        backup_size=$(format_bytes "$(get_file_size "$backup_file")")
        log_success "Backup created: $backup_file ($backup_size)"
    else
        # Show why (e.g. "Operation not permitted" from macOS privacy
        # protection) instead of a bare failure. The full list stays in
        # the .errors file.
        log_error "Failed to create backup. First problems reported by tar:"
        head -5 "$tar_errors" >&2
        log_error "Full list: $tar_errors"
        return 1
    fi
}

usage()
{
    cat << 'EOF'
Usage: generate_plan.sh --target DIR [--sources DIR1,DIR2] [options]

Writes a manifest, an execute script, a reversal script and a backup.
No user files are moved by this step.

Required:
  --target DIR       Where files are organized into (e.g. ~/Documents)
  --sources LIST     Comma-separated folders to empty (e.g. ~/Desktop,~/Downloads).
                     Optional when --moves is given.

Options:
  --output DIR       Where to write the generated files (default: current dir).
                     Must not be inside a source or a cloud-synced folder.
  --mapping FILE     Rules, one "pattern|destination" per line. Patterns are
                     filename globs (*.pdf, Screenshot*.png) or, with a
                     trailing slash, top-level folder names (Taxes/).
  --moves FILE       Explicit moves, one "source|destination" per line, for
                     reorganizing inside an existing structure.
  --trash FILE       Paths to send to the macOS Trash, one per line.
                     Nothing is permanently deleted.
  --flatten          Place every file at every depth individually by rules,
                     instead of moving subfolders whole (the default).
  --analysis FILE    Accepted for compatibility; no longer used.
  -h, --help         Show this help.
EOF
}

# Absolute path of a directory, without a trailing slash. A directory that
# doesn't exist yet (e.g. a new target) is made absolute relative to $PWD.
absolute_dir()
{
    local dir="${1%/}"
    [[ -z "$dir" ]] && dir="/"

    if [[ -d "$dir" ]]
    then
        (cd "$dir" && pwd)
    elif [[ "$dir" == /* ]]
    then
        echo "$dir"
    else
        echo "$PWD/$dir"
    fi
}

main()
{
    local target_dir=""
    local source_dirs=()
    local mapping_file=""
    local analysis_file=""

    # Read by generate_manifest.
    MOVES_FILE=""
    FLATTEN=0
    local trash_file=""

    while [[ $# -gt 0 ]]
    do
        case "$1" in
            --target)
                target_dir="$2"
                shift 2
                ;;
            --sources)
                IFS=',' read -ra source_dirs <<< "$2"
                shift 2
                ;;
            --mapping)
                mapping_file="$2"
                shift 2
                ;;
            --moves)
                MOVES_FILE="$2"
                shift 2
                ;;
            --trash)
                trash_file="$2"
                shift 2
                ;;
            --flatten)
                FLATTEN=1
                shift
                ;;
            --analysis)
                analysis_file="$2"
                shift 2
                ;;
            --output)
                OUTPUT_DIR="$2"
                shift 2
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                usage
                exit 1
                ;;
        esac
    done

    # Printed after option parsing so --help output stays clean.
    log_header "PHASE 3: GENERATE PLAN"

    if [[ -z "$target_dir" ]]
    then
        log_error "Target directory required (--target)"
        exit 1
    fi

    if [[ ${#source_dirs[@]} -eq 0 && -z "$MOVES_FILE" ]]
    then
        log_error "Source directories required (--sources dir1,dir2), unless --moves is given"
        exit 1
    fi

    local list_file
    for list_file in "$MOVES_FILE" "$trash_file"
    do
        if [[ -n "$list_file" && ! -f "$list_file" ]]
        then
            log_error "File not found: $list_file"
            exit 1
        fi
    done

    # Validate each source directory (same guards as analyze.sh)
    for source_dir in "${source_dirs[@]}"
    do
        if ! validate_directory "$source_dir"
        then
            exit 1
        fi
        if ! validate_not_system_dir "$source_dir"
        then
            exit 1
        fi
        # macOS privacy protection (TCC) guards Desktop, Documents and
        # Downloads. When the terminal app hasn't been given access, listing
        # them fails with "Operation not permitted", and without this check
        # the plan would quietly come out empty.
        if ! ls "$source_dir" > /dev/null 2>&1
        then
            log_error "Cannot read $source_dir: macOS is blocking access."
            log_error "Allow your terminal app in System Settings > Privacy & Security > Files and Folders"
            log_error "(or Full Disk Access), then run this again."
            exit 1
        fi
    done

    # Record absolute paths in the manifest so the generated scripts work
    # no matter which directory they are run from.
    target_dir=$(absolute_dir "$target_dir")
    local i
    for i in "${!source_dirs[@]}"
    do
        source_dirs[$i]=$(absolute_dir "${source_dirs[$i]}")
    done

    OUTPUT_DIR="${OUTPUT_DIR:-.}"

    # Guard: output directory must not be inside any source directory.
    # If it were, the manifest/scripts/backup would be picked up by the migration.
    local abs_output
    abs_output=$(cd "$OUTPUT_DIR" 2>/dev/null && pwd) || true
    if [[ -n "$abs_output" ]]
    then
        for source_dir in "${source_dirs[@]}"
        do
            if [[ "$abs_output" == "$source_dir" || "$abs_output" == "$source_dir/"* ]]
            then
                log_error "Output directory ($OUTPUT_DIR) is inside source directory ($source_dir)."
                log_error "Set --output to a location outside your source directories."
                exit 1
            fi
        done
    fi

    # --analysis is still accepted so existing commands keep working, but the
    # plan is always built from a fresh look at the disk (see
    # emit_source_flattened for why).
    if [[ -n "$analysis_file" ]]
    then
        log_info "--analysis is no longer needed; the plan reads the folders directly"
        analysis_file=""
    fi

    # Warn if output is cloud-synced — backup contains all source files.
    warn_if_cloud_synced "$OUTPUT_DIR"
    MANIFEST_FILE="${OUTPUT_DIR}/manifest_${TIMESTAMP}.txt"
    EXECUTE_SCRIPT="${OUTPUT_DIR}/execute_${TIMESTAMP}.sh"
    REVERSAL_SCRIPT="${OUTPUT_DIR}/reversal_${TIMESTAMP}.sh"
    BACKUP_FILE="${OUTPUT_DIR}/backup_${TIMESTAMP}"

    echo "Configuration:"
    echo "  Target:  $target_dir"
    echo "  Sources: ${source_dirs[*]}"
    echo "  Output:  $OUTPUT_DIR"
    if [[ "$FLATTEN" -eq 1 ]]
    then
        echo "  Mode:    flatten (every file placed individually)"
    else
        echo "  Mode:    keep folders (subfolders move whole)"
    fi
    [[ -n "$MOVES_FILE" ]] && echo "  Moves:   $MOVES_FILE"
    [[ -n "$trash_file" ]] && echo "  Trash:   $trash_file"
    echo ""

    if [[ -n "$mapping_file" ]]
    then
        load_mapping_file "$mapping_file"
    else
        load_default_mappings
    fi

    [[ -n "$trash_file" ]] && load_trash_list "$trash_file"

    generate_manifest "$MANIFEST_FILE" "$target_dir" "${source_dirs[@]}"

    # Lock manifest against modification and write a SHA-256 sidecar.
    # The sidecar is written with a path relative to OUTPUT_DIR so integrity
    # checks succeed even if the directory is renamed after generation.
    (cd "$OUTPUT_DIR" && shasum -a 256 "$(basename "$MANIFEST_FILE")") > "${MANIFEST_FILE}.sha256"
    chmod 444 "$MANIFEST_FILE"
    log_success "Manifest locked: $(basename "${MANIFEST_FILE}.sha256") written"

    generate_execute_script "$EXECUTE_SCRIPT" "$MANIFEST_FILE"
    generate_reversal_script "$REVERSAL_SCRIPT" "$MANIFEST_FILE"
    generate_backup "$BACKUP_FILE" "$MANIFEST_FILE"

    log_header "GENERATION COMPLETE"

    echo "Generated files:"
    echo "  Manifest:  $MANIFEST_FILE"
    echo "  Execute:   $EXECUTE_SCRIPT"
    echo "  Reversal:  $REVERSAL_SCRIPT"
    if [[ "$CREATE_BACKUP" -eq 1 ]]
    then
        echo "  Backup:    ${BACKUP_FILE}.tar.gz"
    fi
    echo ""
    echo "Next steps:"
    echo "  1. Review the manifest to ensure moves are correct"
    echo "  2. Run execute script in dry-run mode: bash $EXECUTE_SCRIPT"
    echo "  3. If satisfied, run with --execute: bash $EXECUTE_SCRIPT --execute"
    echo ""
}

main "$@"
