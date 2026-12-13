#!/bin/bash
# Phase 4 wrapper: pre-flight checks, runs generated execute script, post-flight verification.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/utils.sh"

set -e

verify_manifest_integrity()
{
    local manifest_file="$1"
    local sidecar="${manifest_file}.sha256"
    local manifest_dir
    manifest_dir=$(dirname "$manifest_file")

    if [[ ! -f "$sidecar" ]]
    then
        log_warn "No integrity sidecar found (${sidecar}). Skipping verification."
        log_warn "This is expected for manifests generated before this version."
        return 0
    fi

    # Run shasum -c from the manifest directory so the relative path in the
    # sidecar (written by generate_plan.sh) resolves correctly.
    if (cd "$manifest_dir" && shasum -a 256 -c "$(basename "$sidecar")" > /dev/null 2>&1)
    then
        log_success "Manifest integrity verified"
        return 0
    else
        log_error "Manifest integrity check FAILED: $(basename "$manifest_file")"
        log_error "The manifest may have been modified after generation."
        log_error "Do not proceed. Re-run generate_plan.sh to create a fresh manifest."
        return 1
    fi
}

verify_backup_exists()
{
    local backup_pattern="$1"

    # Array glob avoids unquoted word-splitting on the pattern.
    local -a matches=( "${backup_pattern}"*.tar.gz )
    if [[ -f "${matches[0]:-}" ]]
    then
        log_success "Backup verified: ${matches[0]}"
        return 0
    fi

    log_warn "No backup file found matching: ${backup_pattern}*.tar.gz"
    return 1
}

verify_manifest_exists()
{
    local manifest_file="$1"

    if [[ ! -f "$manifest_file" ]]
    then
        log_error "Manifest not found: $manifest_file"
        return 1
    fi

    local planned_count
    planned_count=$(grep -cE '^(PLANNED|PLANNED_DIR|TRASH)\|' "$manifest_file" 2>/dev/null || true)
    log_info "Manifest contains $planned_count planned moves and trash items"
    return 0
}

# Check every planned item against the file system.
#   PLANNED / PLANNED_DIR: done when the item is at its destination AND gone
#     from its source. Checking the destination alone would wrongly count a
#     move that was skipped because something already sat at the destination.
#   TRASH: done when the item is gone from its original location.
verify_execution()
{
    local manifest_file="$1"

    log_info "Verifying execution..."

    local expected=0
    local found=0
    local missing=0
    local trash_expected=0
    local trash_done=0

    while IFS='|' read -r status source dest notes
    do
        case "$status" in
            PLANNED|PLANNED_DIR)
                [[ -z "$dest" ]] && continue
                expected=$((expected + 1))

                if [[ -e "$dest" && ! -e "$source" && ! -L "$source" ]]
                then
                    found=$((found + 1))
                else
                    missing=$((missing + 1))
                    log_warn "Not moved: $source"
                fi
                ;;
            TRASH)
                trash_expected=$((trash_expected + 1))
                if [[ ! -e "$source" && ! -L "$source" ]]
                then
                    trash_done=$((trash_done + 1))
                else
                    missing=$((missing + 1))
                    log_warn "Not moved to Trash: $source"
                fi
                ;;
        esac
    done < "$manifest_file"

    echo ""
    echo "Verification Results:"
    echo "  Expected: $expected moves, $trash_expected to Trash"
    echo "  Done:     $found moves, $trash_done to Trash"
    echo "  Missing:  $missing"

    if [[ $missing -eq 0 ]]
    then
        log_success "All files moved successfully!"
        return 0
    else
        log_warn "Some files were not moved. Check the log for details."
        return 1
    fi
}

# True if the folder holds nothing but Finder bookkeeping files:
# .DS_Store (window layout) and .localized (display-name marker).
# AppleDouble "._name" files are deliberately NOT treated as disposable:
# they can hold the only copy of a file's metadata, so a folder containing
# one is left in place.
only_finder_metadata()
{
    local dir="$1"
    local entry

    while IFS= read -r -d '' entry
    do
        case "${entry##*/}" in
            .DS_Store|.localized) ;;
            *) return 1 ;;
        esac
    done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)

    return 0
}

# Folders that must never be removed, even when empty: each source folder
# itself (e.g. ~/Downloads stays, even if the migration emptied it), the
# target folder, your home folder, anything directly inside it (Desktop,
# Documents, Music, ...), and the root of the disk. Extra arguments are the
# source and target folders read from the manifest.
is_protected_dir()
{
    local dir="$1"
    shift
    local source_dir

    [[ "$dir" == "/" || "$dir" == "$HOME" || "$(dirname "$dir")" == "$HOME" ]] && return 0

    for source_dir in "$@"
    do
        [[ "$dir" == "$source_dir" ]] && return 0
    done

    return 1
}

# Remove the folders this migration emptied, and only those.
#
# Start from the original parent folder of every item that was moved or
# trashed, and walk upward, removing each folder that is now empty and
# stopping at the first one that still has something in it (or is
# protected, see is_protected_dir).
#
# Why not simply "find ... -empty -delete" over each source folder: that also
# removes the source folder itself once empty (deleting ~/Downloads!), and it
# removes empty folders that have nothing to do with this migration, such as
# the empty folders inside a git repository that git expects to find.
#
# Finder bookkeeping files are removed first so they don't keep a folder
# alive; the folder itself is then removed with rmdir, which refuses to
# remove a folder that has anything else in it. So no user file can be lost.
cleanup_empty_directories()
{
    local manifest_file="$1"

    log_info "Removing folders emptied by this migration..."

    local -a protected_dirs=()
    local -A start_dirs=()
    local legacy_manifest=0
    local status source dest notes

    while IFS='|' read -r status source dest notes
    do
        case "$status" in
            SOURCE_DIR|TARGET_DIR)
                protected_dirs+=("${source%/}")
                ;;
            SOURCE_DIRS)
                # Older manifests put every source on one space-separated
                # line, which can't be split reliably when a folder name
                # contains a space.
                legacy_manifest=1
                ;;
            PLANNED|PLANNED_DIR|TRASH)
                [[ -n "$source" ]] && start_dirs["$(dirname "$source")"]=1
                ;;
        esac
    done < "$manifest_file"

    # Without a reliable list of source folders we can't be sure which folders
    # must be kept, so leave everything in place rather than guess.
    if [[ "$legacy_manifest" -eq 1 && ${#protected_dirs[@]} -le 1 ]]
    then
        log_warn "This manifest was made by an older version; skipping folder cleanup to be safe."
        return 0
    fi

    local removed=0
    local dir
    for dir in "${!start_dirs[@]}"
    do
        while [[ -d "$dir" && ! -L "$dir" ]] \
            && ! is_protected_dir "$dir" "${protected_dirs[@]}" \
            && only_finder_metadata "$dir"
        do
            find "$dir" -mindepth 1 -maxdepth 1 \
                \( -name '.DS_Store' -o -name '.localized' \) \
                -type f -delete 2>/dev/null || true

            rmdir "$dir" 2>/dev/null || break
            log_info "Removed empty folder: $dir"
            removed=$((removed + 1))

            dir=$(dirname "$dir")
        done
    done

    log_success "Cleanup complete: $removed empty folder(s) removed"
}

main()
{
    log_header "PHASE 4: EXECUTE MIGRATION"

    local execute_script=""
    local mode="dry-run"
    local manifest_file=""
    local skip_backup_check=0
    local assume_yes=0

    while [[ $# -gt 0 ]]
    do
        case "$1" in
            --dry-run)
                mode="dry-run"
                shift
                ;;
            --execute)
                mode="execute"
                shift
                ;;
            --manifest)
                manifest_file="$2"
                shift 2
                ;;
            --skip-backup-check)
                skip_backup_check=1
                shift
                ;;
            --yes)
                # Confirm the move up front instead of at a prompt. Needed
                # when nobody is at a keyboard (Claude Code's shell tool, a
                # script): there, the prompt gets no answer.
                assume_yes=1
                shift
                ;;
            -*)
                log_error "Unknown option: $1"
                exit 1
                ;;
            *)
                execute_script="$1"
                shift
                ;;
        esac
    done

    if [[ -z "$execute_script" ]]
    then
        log_error "Usage: $0 <execute_script.sh> [--dry-run|--execute [--yes]]"
        exit 1
    fi

    if [[ ! -f "$execute_script" ]]
    then
        log_error "Execute script not found: $execute_script"
        exit 1
    fi

    # Infer manifest from the execute script's timestamp suffix.
    if [[ -z "$manifest_file" ]]
    then
        local base_name
        base_name=$(basename "$execute_script" .sh | sed 's/execute_//')
        manifest_file="$(dirname "$execute_script")/manifest_${base_name}.txt"

        if [[ ! -f "$manifest_file" ]]
        then
            log_warn "Could not find manifest file. Skipping verification."
            manifest_file=""
        fi
    fi

    echo "Execute script: $execute_script"
    echo "Mode: $mode"
    [[ -n "$manifest_file" ]] && echo "Manifest: $manifest_file"
    echo ""

    if [[ "$mode" == "execute" ]]
    then
        log_info "Running pre-flight checks..."

        if [[ $skip_backup_check -eq 0 ]]
        then
            local backup_pattern
            backup_pattern=$(dirname "$execute_script")/backup_
            if ! verify_backup_exists "$backup_pattern"
            then
                echo ""
                # --yes deliberately does NOT answer this one: running without
                # a backup is a separate decision from approving the moves.
                # With no terminal, read returns 1 and confirm stays empty,
                # so this falls through to the abort below with a message
                # (the "|| true" stops set -e from exiting silently first).
                local confirm=""
                read -r -p "No backup found. Continue anyway? [y/N]: " confirm || true
                if [[ "$confirm" != "y" && "$confirm" != "Y" ]]
                then
                    log_info "Aborted. Create a backup first."
                    exit 0
                fi
            fi
        fi

        if [[ -n "$manifest_file" ]]
        then
            verify_manifest_exists "$manifest_file"
            verify_manifest_integrity "$manifest_file"
        fi

        echo ""
    fi

    log_info "Running execute script..."
    echo ""

    # The script's exit code is captured explicitly. Before, set -e ended
    # this wrapper the moment the script failed, with no message, so a run
    # that stopped early looked the same as one that never started.
    local exit_code=0
    if [[ "$mode" == "dry-run" ]]
    then
        bash "$execute_script" || exit_code=$?
    elif [[ $assume_yes -eq 1 ]]
    then
        bash "$execute_script" --execute --yes || exit_code=$?
    else
        bash "$execute_script" --execute || exit_code=$?
    fi

    if [[ $exit_code -ne 0 ]]
    then
        echo ""
        log_error "The execute script stopped early (exit code $exit_code)."
        log_error "Read the messages above. If any files were moved, the reversal script can put them back."
        exit "$exit_code"
    fi

    if [[ "$mode" == "execute" && $exit_code -eq 0 ]]
    then
        echo ""

        if [[ -n "$manifest_file" ]]
        then
            verify_execution "$manifest_file"
        fi

        if [[ -n "$manifest_file" ]]
        then
            echo ""
            # Removing emptied folders is never assumed, not even with --yes:
            # it is a separate change the user should choose. With no
            # terminal, read returns 1 and the answer counts as "no".
            local cleanup=""
            if [[ $assume_yes -eq 1 ]]
            then
                log_info "Leaving emptied folders in place (--yes covers the moves only)."
            else
                read -r -p "Remove folders emptied by this migration? [y/N]: " cleanup || true
            fi
            if [[ "$cleanup" == "y" || "$cleanup" == "Y" ]]
            then
                cleanup_empty_directories "$manifest_file"
            fi
        fi
    fi

    log_header "EXECUTION COMPLETE"

    if [[ "$mode" == "dry-run" ]]
    then
        echo "This was a dry run. No files were moved."
        echo ""
        echo "To execute for real:"
        echo "  $0 $execute_script --execute"
    fi
}

main "$@"
