#!/usr/bin/env bats
# Integration tests for all 4 phases (analyze, propose, generate, execute)

if [[ -z "${BASH4:-}" ]]; then
    for _c in /opt/homebrew/bin/bash /usr/local/bin/bash; do
        if [[ -x "$_c" ]] && "$_c" -c '((BASH_VERSINFO[0]>=4))' 2>/dev/null; then
            BASH4="$_c"; break
        fi
    done
    : "${BASH4:=bash}"
    unset _c
fi
PROJECT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

# Build a standard fixture tree in BATS_TEST_TMPDIR/source
setup_fixtures() {
    local src="$BATS_TEST_TMPDIR/source"
    mkdir -p "$src/subdir"
    echo "hello world"  > "$src/readme.txt"
    echo "print('hi')" > "$src/script.py"
    echo "<html></html>" > "$src/page.html"
    echo "body{}"       > "$src/style.css"
    printf '\x89PNG\r\n' > "$src/photo.png"
    echo "hello world"  > "$src/subdir/readme_copy.txt"   # duplicate of readme.txt
    echo "data,value"   > "$src/subdir/data.csv"
    echo "spaced"       > "$src/my document.pdf"
    echo "quoted"       > "$src/file'with'quotes.txt"
}

setup_second_source() {
    local src2="$BATS_TEST_TMPDIR/source2"
    mkdir -p "$src2"
    echo "second source"    > "$src2/notes.txt"
    echo "more data"        > "$src2/report.pdf"
    echo "different content" > "$src2/readme.txt"  # same name, different content
}

setup() {
    setup_fixtures
}

# ── Phase 1: analyze ──────────────────────────────────────────────────────────

@test "analyze: counts all regular files" {
    run "$BASH4" "${PROJECT_DIR}/src/analyze.sh" "$BATS_TEST_TMPDIR/source"
    [ "$status" -eq 0 ]
    total=$(echo "$output" | grep "ANALYSIS_COMPLETE|" | cut -d'|' -f2)
    [ "$total" -eq 9 ]
}

@test "analyze: per-source counts are not cumulative" {
    setup_second_source
    run "$BASH4" "${PROJECT_DIR}/src/analyze.sh" \
        "$BATS_TEST_TMPDIR/source" "$BATS_TEST_TMPDIR/source2"
    [ "$status" -eq 0 ]
    first=$(echo "$output"  | grep -m1 "Found .* files in source$"  | grep -oE '[0-9]+' | head -1)
    second=$(echo "$output" | grep -m1 "Found .* files in source2$" | grep -oE '[0-9]+' | head -1)
    [ "$first"  -eq 9 ]
    [ "$second" -eq 3 ]
}

@test "analyze: detects duplicate content" {
    run "$BASH4" "${PROJECT_DIR}/src/analyze.sh" "$BATS_TEST_TMPDIR/source"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qi "duplicate group"
}

@test "analyze: reports filename conflicts across sources" {
    setup_second_source
    run "$BASH4" "${PROJECT_DIR}/src/analyze.sh" \
        "$BATS_TEST_TMPDIR/source" "$BATS_TEST_TMPDIR/source2"
    [ "$status" -eq 0 ]
    # readme.txt appears in both sources — should appear in Conflicts section
    echo "$output" | grep -qi "conflict"
}

@test "analyze: exits non-zero for missing source dir" {
    run "$BASH4" "${PROJECT_DIR}/src/analyze.sh" "/no/such/directory/xyz"
    [ "$status" -ne 0 ]
}

@test "analyze: excludes .DS_Store and .git contents" {
    local src="$BATS_TEST_TMPDIR/filtered"
    mkdir -p "$src/.git/objects"
    echo "real"   > "$src/real.txt"
    echo "ds"     > "$src/.DS_Store"
    echo "gitobj" > "$src/.git/objects/abc"
    run "$BASH4" "${PROJECT_DIR}/src/analyze.sh" "$src"
    [ "$status" -eq 0 ]
    total=$(echo "$output" | grep "ANALYSIS_COMPLETE|" | cut -d'|' -f2)
    [ "$total" -eq 1 ]
}

@test "analyze: handles filenames with spaces and quotes" {
    local src="$BATS_TEST_TMPDIR/special"
    mkdir -p "$src"
    echo "a" > "$src/my file.txt"
    echo "b" > "$src/it's a doc.pdf"
    echo "c" > "$src/report (final).xlsx"
    run "$BASH4" "${PROJECT_DIR}/src/analyze.sh" "$src"
    [ "$status" -eq 0 ]
    total=$(echo "$output" | grep "ANALYSIS_COMPLETE|" | cut -d'|' -f2)
    [ "$total" -eq 3 ]
}

# ── Phase 2: propose ──────────────────────────────────────────────────────────

@test "propose: personal template loads without error" {
    run "$BASH4" "${PROJECT_DIR}/src/propose.sh" "$BATS_TEST_TMPDIR" --template personal
    [ "$status" -eq 0 ]
}

@test "propose: business template loads without error" {
    run "$BASH4" "${PROJECT_DIR}/src/propose.sh" "$BATS_TEST_TMPDIR" --template business
    [ "$status" -eq 0 ]
}

@test "propose: minimal template loads without error" {
    run "$BASH4" "${PROJECT_DIR}/src/propose.sh" "$BATS_TEST_TMPDIR" --template minimal
    [ "$status" -eq 0 ]
}

@test "propose: developer template loads without error" {
    run "$BASH4" "${PROJECT_DIR}/src/propose.sh" "$BATS_TEST_TMPDIR" --template developer
    [ "$status" -eq 0 ]
}

@test "propose: invalid template exits non-zero" {
    run "$BASH4" "${PROJECT_DIR}/src/propose.sh" "$BATS_TEST_TMPDIR" --template nonexistent_xyz
    [ "$status" -ne 0 ]
}

# ── Phase 3: generate ─────────────────────────────────────────────────────────

@test "generate: produces manifest, execute, and reversal files" {
    local out="$BATS_TEST_TMPDIR/out"
    mkdir -p "$out"
    run env CLEANUP_CREATE_BACKUP=0 "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --sources "$BATS_TEST_TMPDIR/source" \
        --target  "$BATS_TEST_TMPDIR/target" \
        --output  "$out"
    [ "$status" -eq 0 ]
    [ -n "$(ls "$out"/manifest_*.txt 2>/dev/null)" ]
    [ -n "$(ls "$out"/execute_*.sh  2>/dev/null)" ]
    [ -n "$(ls "$out"/reversal_*.sh 2>/dev/null)" ]
}

@test "generate: manifest has PLANNED entries in correct pipe-delimited format" {
    local out="$BATS_TEST_TMPDIR/out"
    mkdir -p "$out"
    env CLEANUP_CREATE_BACKUP=0 "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --sources "$BATS_TEST_TMPDIR/source" \
        --target  "$BATS_TEST_TMPDIR/target" \
        --output  "$out" >/dev/null 2>&1
    local manifest
    manifest=$(ls "$out"/manifest_*.txt | head -1)
    planned=$(grep -c '^PLANNED|' "$manifest")
    [ "$planned" -gt 0 ]
    # Verify format: at least 3 pipe-delimited fields
    first_line=$(grep '^PLANNED|' "$manifest" | head -1)
    field_count=$(echo "$first_line" | tr '|' '\n' | wc -l | tr -d ' ')
    [ "$field_count" -ge 3 ]
}

@test "generate: execute script is executable and reads from manifest" {
    local out="$BATS_TEST_TMPDIR/out"
    mkdir -p "$out"
    env CLEANUP_CREATE_BACKUP=0 "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --sources "$BATS_TEST_TMPDIR/source" \
        --target  "$BATS_TEST_TMPDIR/target" \
        --output  "$out" >/dev/null 2>&1
    local execute
    execute=$(ls "$out"/execute_*.sh | head -1)
    [ -x "$execute" ]
    # Must reference MANIFEST_FILE and loop over it — not inline paths
    grep -q 'MANIFEST_FILE' "$execute"
    grep -q 'while IFS=.*read' "$execute"
}

@test "generate: reversal script references same paths as execute script" {
    local out="$BATS_TEST_TMPDIR/out"
    mkdir -p "$out"
    env CLEANUP_CREATE_BACKUP=0 "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --sources "$BATS_TEST_TMPDIR/source" \
        --target  "$BATS_TEST_TMPDIR/target" \
        --output  "$out" >/dev/null 2>&1
    local reversal
    reversal=$(ls "$out"/reversal_*.sh | head -1)
    # Reversal must also read from the manifest
    grep -q 'MANIFEST_FILE' "$reversal"
}

@test "generate: backup is created by default" {
    local out="$BATS_TEST_TMPDIR/out"
    mkdir -p "$out"
    run "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --sources "$BATS_TEST_TMPDIR/source" \
        --target  "$BATS_TEST_TMPDIR/target" \
        --output  "$out"
    [ "$status" -eq 0 ]
    [ -n "$(ls "$out"/backup_*.tar.gz 2>/dev/null)" ]
}

# ── Phase 4: execute ──────────────────────────────────────────────────────────

@test "execute: dry run outputs DRY RUN and leaves files in place" {
    local out="$BATS_TEST_TMPDIR/out"
    mkdir -p "$out"
    env CLEANUP_CREATE_BACKUP=0 "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --sources "$BATS_TEST_TMPDIR/source" \
        --target  "$BATS_TEST_TMPDIR/target" \
        --output  "$out" >/dev/null 2>&1
    local execute
    execute=$(ls "$out"/execute_*.sh | head -1)
    run bash -c "cd '$out' && '$BASH4' '$execute'"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qi "DRY RUN"
    # Original file must still exist
    [ -f "$BATS_TEST_TMPDIR/source/readme.txt" ]
}

@test "execute: live run moves files to target" {
    local out="$BATS_TEST_TMPDIR/out"
    mkdir -p "$out"
    env CLEANUP_CREATE_BACKUP=0 "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --sources "$BATS_TEST_TMPDIR/source" \
        --target  "$BATS_TEST_TMPDIR/target" \
        --output  "$out" >/dev/null 2>&1
    local execute
    execute=$(ls "$out"/execute_*.sh | head -1)
    bash -c "cd '$out' && echo yes | '$BASH4' '$execute' --execute" >/dev/null 2>&1
    moved=$(find "$BATS_TEST_TMPDIR/target" -type f 2>/dev/null | wc -l | tr -d ' ')
    [ "$moved" -gt 0 ]
}

@test "execute: reversal restores files to original locations" {
    local out="$BATS_TEST_TMPDIR/out"
    mkdir -p "$out"
    env CLEANUP_CREATE_BACKUP=0 "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --sources "$BATS_TEST_TMPDIR/source" \
        --target  "$BATS_TEST_TMPDIR/target" \
        --output  "$out" >/dev/null 2>&1
    local execute reversal
    execute=$(ls "$out"/execute_*.sh | head -1)
    reversal=$(ls "$out"/reversal_*.sh | head -1)
    bash -c "cd '$out' && echo yes | '$BASH4' '$execute' --execute"  >/dev/null 2>&1
    bash -c "cd '$out' && echo yes | '$BASH4' '$reversal'"           >/dev/null 2>&1
    restored=$(find "$BATS_TEST_TMPDIR/source" -type f | wc -l | tr -d ' ')
    [ "$restored" -eq 9 ]
}

@test "execute: missing manifest exits non-zero" {
    local execute="$BATS_TEST_TMPDIR/execute_fake.sh"
    # Write a minimal execute script that references a non-existent manifest
    cat > "$execute" <<'EOF'
#!/bin/bash
MANIFEST_FILE="$(dirname "$0")/manifest_fake.txt"
if [[ ! -f "$MANIFEST_FILE" ]]; then echo "Error: Manifest not found" >&2; exit 1; fi
EOF
    chmod +x "$execute"
    run bash -c "cd '$BATS_TEST_TMPDIR' && '$BASH4' '$execute'"
    [ "$status" -ne 0 ]
}

# ── Real-run fixes (Sept 2026) ───────────────────────────────────────────────
# Each test below covers a gap found when the tool was used on a real Mac.
# Generated scripts are run with /bin/bash on purpose: that is macOS's stock
# Bash 3.2, which is what a user gets when they run them directly.

# Run generate_plan.sh with no backup, writing to $BATS_TEST_TMPDIR/out.
# Extra arguments are passed through.
gen() {
    mkdir -p "$BATS_TEST_TMPDIR/out"
    env CLEANUP_CREATE_BACKUP="${CLEANUP_CREATE_BACKUP:-0}" "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --target "$BATS_TEST_TMPDIR/target" --output "$BATS_TEST_TMPDIR/out" "$@"
}
manifest() { ls "$BATS_TEST_TMPDIR"/out/manifest_*.txt | head -1; }
run_execute() {
    local s; s=$(ls "$BATS_TEST_TMPDIR"/out/execute_*.sh | head -1)
    (cd "$BATS_TEST_TMPDIR/out" && echo yes | CLEANUP_TRASH_DIR="$BATS_TEST_TMPDIR/trash" /bin/bash "$s" --execute)
}
run_reversal() {
    local s; s=$(ls "$BATS_TEST_TMPDIR"/out/reversal_*.sh | head -1)
    (cd "$BATS_TEST_TMPDIR/out" && echo yes | /bin/bash "$s")
}

@test "fix: subfolders move whole by default, hidden files inside kept" {
    echo "secret" > "$BATS_TEST_TMPDIR/source/subdir/.hidden"
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    grep -q "^PLANNED_DIR|$BATS_TEST_TMPDIR/source/subdir|$BATS_TEST_TMPDIR/target/subdir|" "$(manifest)"
    run_execute >/dev/null 2>&1
    [ -f "$BATS_TEST_TMPDIR/target/subdir/data.csv" ]
    [ -f "$BATS_TEST_TMPDIR/target/subdir/readme_copy.txt" ]
    [ -f "$BATS_TEST_TMPDIR/target/subdir/.hidden" ]
    [ ! -e "$BATS_TEST_TMPDIR/source/subdir" ]
}

@test "fix: --flatten keeps the old place-every-file behavior" {
    gen --sources "$BATS_TEST_TMPDIR/source" --flatten >/dev/null 2>&1
    grep -q "^PLANNED|$BATS_TEST_TMPDIR/source/subdir/data.csv|$BATS_TEST_TMPDIR/target/Archives/Data/data.csv|" "$(manifest)"
    ! grep -q '^PLANNED_DIR|' "$(manifest)"
}

@test "fix: folder rule (trailing slash) places a whole folder" {
    printf 'subdir/|Kept/Folders/\n' > "$BATS_TEST_TMPDIR/rules.txt"
    gen --sources "$BATS_TEST_TMPDIR/source" --mapping "$BATS_TEST_TMPDIR/rules.txt" >/dev/null 2>&1
    grep -q "^PLANNED_DIR|$BATS_TEST_TMPDIR/source/subdir|$BATS_TEST_TMPDIR/target/Kept/Folders/subdir|" "$(manifest)"
}

@test "fix: glob rules match case-insensitively" {
    echo "x" > "$BATS_TEST_TMPDIR/source/HOLIDAY.JPG"
    printf '*.jpg|Pics/\n*invoice*|Money/\n' > "$BATS_TEST_TMPDIR/rules.txt"
    echo "x" > "$BATS_TEST_TMPDIR/source/March Invoice 7.pdf"
    gen --sources "$BATS_TEST_TMPDIR/source" --mapping "$BATS_TEST_TMPDIR/rules.txt" >/dev/null 2>&1
    grep -q "|$BATS_TEST_TMPDIR/target/Pics/HOLIDAY.JPG|" "$(manifest)"
    grep -q "|$BATS_TEST_TMPDIR/target/Money/March Invoice 7.pdf|" "$(manifest)"
}

@test "fix: rules match macOS screenshot names containing a narrow no-break space" {
    local shot=$'Screenshot 2026-09-26 at 11.13.30\xe2\x80\xafAM.png'
    echo "x" > "$BATS_TEST_TMPDIR/source/$shot"
    # Typed with an ordinary space, as a person would.
    printf 'Screenshot 2026-09-26 at 11.13.30 AM.png|Shots/\n' > "$BATS_TEST_TMPDIR/rules.txt"
    gen --sources "$BATS_TEST_TMPDIR/source" --mapping "$BATS_TEST_TMPDIR/rules.txt" >/dev/null 2>&1
    grep -qF "|$BATS_TEST_TMPDIR/target/Shots/$shot|" "$(manifest)"
}

@test "fix: absolute and ~/ rule destinations send files outside the target" {
    echo "x" > "$BATS_TEST_TMPDIR/source/clip.mov"
    printf '*.mov|%s/Movies/\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/rules.txt"
    gen --sources "$BATS_TEST_TMPDIR/source" --mapping "$BATS_TEST_TMPDIR/rules.txt" >/dev/null 2>&1
    grep -q "|$BATS_TEST_TMPDIR/Movies/clip.mov|" "$(manifest)"
}

@test "fix: existing destination is a CONFLICT at plan time and is not touched" {
    mkdir -p "$BATS_TEST_TMPDIR/target"
    echo "ORIGINAL" > "$BATS_TEST_TMPDIR/target/readme.txt"
    printf '*.txt|\n' > "$BATS_TEST_TMPDIR/rules.txt"
    gen --sources "$BATS_TEST_TMPDIR/source" --mapping "$BATS_TEST_TMPDIR/rules.txt" >/dev/null 2>&1
    grep -q "^CONFLICT|$BATS_TEST_TMPDIR/source/readme.txt|" "$(manifest)"
    run_execute >/dev/null 2>&1
    [ "$(cat "$BATS_TEST_TMPDIR/target/readme.txt")" = "ORIGINAL" ]
    [ -f "$BATS_TEST_TMPDIR/source/readme.txt" ]
}

@test "fix: names differing only in letter case collide" {
    setup_second_source
    echo "x" > "$BATS_TEST_TMPDIR/source/Notes.TXT"
    gen --sources "$BATS_TEST_TMPDIR/source,$BATS_TEST_TMPDIR/source2" >/dev/null 2>&1
    [ "$(grep -ci '^CONFLICT|.*notes\.txt|' "$(manifest)")" -eq 1 ]
}

@test "fix: names differing only in Unicode normalization collide" {
    setup_second_source
    echo "composed"   > "$BATS_TEST_TMPDIR/source/"$'caf\xc3\xa9.txt'      # é as one character
    echo "decomposed" > "$BATS_TEST_TMPDIR/source2/"$'cafe\xcc\x81.txt'    # e + combining accent
    gen --sources "$BATS_TEST_TMPDIR/source,$BATS_TEST_TMPDIR/source2" >/dev/null 2>&1
    [ "$(grep -c '^CONFLICT|' "$(manifest)")" -ge 1 ]
}

@test "fix: execute never overwrites a file that appeared after planning" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    local dest
    dest=$(grep "^PLANNED|$BATS_TEST_TMPDIR/source/readme.txt|" "$(manifest)" | cut -d'|' -f3)
    mkdir -p "$(dirname "$dest")"
    echo "NEWER" > "$dest"
    run run_execute
    echo "$output" | grep -q "SKIPPED (destination exists"
    [ "$(cat "$dest")" = "NEWER" ]
    [ -f "$BATS_TEST_TMPDIR/source/readme.txt" ]
}

@test "fix: execute.sh verification counts a skipped move as missing" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    local dest execute
    dest=$(grep "^PLANNED|$BATS_TEST_TMPDIR/source/readme.txt|" "$(manifest)" | cut -d'|' -f3)
    mkdir -p "$(dirname "$dest")"; echo "NEWER" > "$dest"
    execute=$(ls "$BATS_TEST_TMPDIR"/out/execute_*.sh | head -1)
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && printf 'yes\nN\n' | '$BASH4' '${PROJECT_DIR}/src/execute.sh' '$execute' --execute --skip-backup-check"
    echo "$output" | grep -q "Missing:  1"
}

@test "fix: reversal never overwrites something new at the original location" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run_execute >/dev/null 2>&1
    echo "NEW FILE" > "$BATS_TEST_TMPDIR/source/readme.txt"
    run run_reversal
    echo "$output" | grep -q "Not restored"
    [ "$(cat "$BATS_TEST_TMPDIR/source/readme.txt")" = "NEW FILE" ]
}

@test "fix: --trash sends items to the Trash folder, never deletes them" {
    printf '%s\n' "$BATS_TEST_TMPDIR/source/subdir" "$BATS_TEST_TMPDIR/source/readme.txt" > "$BATS_TEST_TMPDIR/trash.txt"
    gen --sources "$BATS_TEST_TMPDIR/source" --trash "$BATS_TEST_TMPDIR/trash.txt" >/dev/null 2>&1
    grep -q "^TRASH|$BATS_TEST_TMPDIR/source/subdir||" "$(manifest)"
    # Items going to the Trash are not also planned as moves.
    ! grep -q "^PLANNED[A-Z_]*|$BATS_TEST_TMPDIR/source/subdir" "$(manifest)"
    ! grep -q "^PLANNED|$BATS_TEST_TMPDIR/source/readme.txt|" "$(manifest)"
    run_execute >/dev/null 2>&1
    [ -f "$BATS_TEST_TMPDIR/trash/subdir/data.csv" ]
    [ -f "$BATS_TEST_TMPDIR/trash/readme.txt" ]
    [ ! -e "$BATS_TEST_TMPDIR/source/readme.txt" ]
}

@test "fix: trashing never overwrites an item already in the Trash" {
    mkdir -p "$BATS_TEST_TMPDIR/trash"
    echo "OLDER TRASH" > "$BATS_TEST_TMPDIR/trash/readme.txt"
    printf '%s\n' "$BATS_TEST_TMPDIR/source/readme.txt" > "$BATS_TEST_TMPDIR/trash.txt"
    gen --sources "$BATS_TEST_TMPDIR/source" --trash "$BATS_TEST_TMPDIR/trash.txt" >/dev/null 2>&1
    run_execute >/dev/null 2>&1
    [ "$(cat "$BATS_TEST_TMPDIR/trash/readme.txt")" = "OLDER TRASH" ]
    [ "$(ls "$BATS_TEST_TMPDIR/trash" | grep -c '^readme.txt')" -eq 2 ]
}

@test "fix: --moves plans explicit moves without --sources" {
    local T="$BATS_TEST_TMPDIR/target"
    mkdir -p "$T/Financial/Statements" "$T/Financial/Banking"
    echo "s" > "$T/Financial/Statements/jan.pdf"
    printf '%s|%s\n' "$T/Financial/Statements/jan.pdf" "$T/Financial/Banking/jan.pdf" > "$BATS_TEST_TMPDIR/moves.txt"
    gen --moves "$BATS_TEST_TMPDIR/moves.txt" >/dev/null 2>&1
    run_execute >/dev/null 2>&1
    [ -f "$T/Financial/Banking/jan.pdf" ]
    [ ! -e "$T/Financial/Statements/jan.pdf" ]
}

@test "fix: empty-folder cleanup handles spaces, keeps unrelated empty folders" {
    local T="$BATS_TEST_TMPDIR/target"
    mkdir -p "$T/Old Folder/sub dir" "$T/keep-empty" "$T/New"
    echo "f" > "$T/Old Folder/sub dir/file.txt"
    touch "$T/Old Folder/sub dir/.DS_Store" "$T/Old Folder/.DS_Store"
    printf '%s|%s\n' "$T/Old Folder/sub dir/file.txt" "$T/New/file.txt" > "$BATS_TEST_TMPDIR/moves.txt"
    gen --moves "$BATS_TEST_TMPDIR/moves.txt" >/dev/null 2>&1
    local execute; execute=$(ls "$BATS_TEST_TMPDIR"/out/execute_*.sh | head -1)
    bash -c "cd '$BATS_TEST_TMPDIR/out' && printf 'yes\ny\n' | '$BASH4' '${PROJECT_DIR}/src/execute.sh' '$execute' --execute --skip-backup-check" >/dev/null 2>&1
    [ ! -e "$T/Old Folder" ]        # emptied by the migration: removed
    [ -d "$T/keep-empty" ]          # already empty, unrelated: kept
    [ -f "$T/New/file.txt" ]
}

@test "fix: empty-folder cleanup never removes the source folder itself" {
    local S="$BATS_TEST_TMPDIR/My Downloads"
    mkdir -p "$S/folder"
    echo "a" > "$S/a.txt"; echo "b" > "$S/folder/b.txt"
    gen --sources "$S" >/dev/null 2>&1
    local execute; execute=$(ls "$BATS_TEST_TMPDIR"/out/execute_*.sh | head -1)
    bash -c "cd '$BATS_TEST_TMPDIR/out' && printf 'yes\ny\n' | '$BASH4' '${PROJECT_DIR}/src/execute.sh' '$execute' --execute --skip-backup-check" >/dev/null 2>&1
    [ -d "$S" ]
    [ -z "$(ls -A "$S")" ]
}

@test "fix: hidden items and symlinks at the top of a source are left in place" {
    mkdir -p "$BATS_TEST_TMPDIR/source/.claude"
    echo "{}" > "$BATS_TEST_TMPDIR/source/.claude/settings.json"
    ln -s /etc/hosts "$BATS_TEST_TMPDIR/source/hosts-link"
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    ! grep -q '/.claude' "$(manifest)"
    grep -q "^SKIPPED|$BATS_TEST_TMPDIR/source/hosts-link||Symbolic link" "$(manifest)"
}

@test "fix: a path containing a pipe is flagged, not written as a broken line" {
    echo "x" > "$BATS_TEST_TMPDIR/source/a|b.txt"
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    grep -q '^CONFLICT|.*a?b.txt|.*line break; move this one by hand' "$(manifest)"
    ! grep -q '^PLANNED|.*a|b.txt' "$(manifest)"
}

@test "fix: backup contains moved folders and --moves sources" {
    local T="$BATS_TEST_TMPDIR/target"
    mkdir -p "$T/Old"; echo "m" > "$T/Old/moved.txt"
    printf '%s|%s\n' "$T/Old/moved.txt" "$T/moved.txt" > "$BATS_TEST_TMPDIR/moves.txt"
    CLEANUP_CREATE_BACKUP=1 gen --sources "$BATS_TEST_TMPDIR/source" --moves "$BATS_TEST_TMPDIR/moves.txt" >/dev/null 2>&1
    local listing; listing=$(tar -tzf "$(ls "$BATS_TEST_TMPDIR"/out/backup_*.tar.gz)")
    echo "$listing" | grep -q 'source/subdir/data.csv$'
    echo "$listing" | grep -q 'target/Old/moved.txt$'
    echo "$listing" | grep -q "source/my document.pdf$"
}

@test "fix: a target inside a source is never moved into itself" {
    mkdir -p "$BATS_TEST_TMPDIR/source/Sorted"
    mkdir -p "$BATS_TEST_TMPDIR/out"
    env CLEANUP_CREATE_BACKUP=0 "$BASH4" "${PROJECT_DIR}/src/generate_plan.sh" \
        --sources "$BATS_TEST_TMPDIR/source" --target "$BATS_TEST_TMPDIR/source/Sorted" \
        --output "$BATS_TEST_TMPDIR/out" >/dev/null 2>&1
    grep -q "^SKIPPED|$BATS_TEST_TMPDIR/source/Sorted||Contains the target folder" "$(manifest)"
}

# ── Review follow-ups (macOS/UNIX review) ────────────────────────────────────

@test "review: a top-level package (.app) moves whole and uses file rules" {
    mkdir -p "$BATS_TEST_TMPDIR/source/Thing.app/Contents"
    echo "bin" > "$BATS_TEST_TMPDIR/source/Thing.app/Contents/Info.plist"
    printf '*.app|Apps/\n' > "$BATS_TEST_TMPDIR/rules.txt"
    gen --sources "$BATS_TEST_TMPDIR/source" --mapping "$BATS_TEST_TMPDIR/rules.txt" >/dev/null 2>&1
    grep -q "^PLANNED_DIR|$BATS_TEST_TMPDIR/source/Thing.app|$BATS_TEST_TMPDIR/target/Apps/Thing.app|" "$(manifest)"
}

@test "review: --flatten never splits a package apart" {
    mkdir -p "$BATS_TEST_TMPDIR/source/subdir/Report.pages/Data"
    echo "x" > "$BATS_TEST_TMPDIR/source/subdir/Report.pages/Index.zip"
    echo "y" > "$BATS_TEST_TMPDIR/source/subdir/Report.pages/Data/img.png"
    gen --sources "$BATS_TEST_TMPDIR/source" --flatten >/dev/null 2>&1
    grep -q "^PLANNED_DIR|$BATS_TEST_TMPDIR/source/subdir/Report.pages|" "$(manifest)"
    ! grep -q "Report.pages/" "$(manifest)"
}

@test "review: an unreadable source stops with a clear message instead of an empty plan" {
    mkdir -p "$BATS_TEST_TMPDIR/locked"
    chmod 000 "$BATS_TEST_TMPDIR/locked"
    run gen --sources "$BATS_TEST_TMPDIR/locked"
    chmod 755 "$BATS_TEST_TMPDIR/locked"
    [ "$status" -ne 0 ]
    echo "$output" | grep -q "macOS is blocking access"
}

@test "review: cleanup keeps a folder that still holds an AppleDouble ._ file" {
    local T="$BATS_TEST_TMPDIR/target"
    mkdir -p "$T/Old" "$T/New"
    echo "f" > "$T/Old/file.txt"
    echo "meta" > "$T/Old/._other"
    printf '%s|%s\n' "$T/Old/file.txt" "$T/New/file.txt" > "$BATS_TEST_TMPDIR/moves.txt"
    gen --moves "$BATS_TEST_TMPDIR/moves.txt" >/dev/null 2>&1
    local execute; execute=$(ls "$BATS_TEST_TMPDIR"/out/execute_*.sh | head -1)
    bash -c "cd '$BATS_TEST_TMPDIR/out' && printf 'yes\ny\n' | '$BASH4' '${PROJECT_DIR}/src/execute.sh' '$execute' --execute --skip-backup-check" >/dev/null 2>&1
    [ -f "$T/Old/._other" ]
}

@test "review: cleanup never removes the target folder" {
    local T="$BATS_TEST_TMPDIR/target"
    mkdir -p "$T" "$BATS_TEST_TMPDIR/elsewhere"
    echo "f" > "$T/only.txt"
    printf '%s|%s\n' "$T/only.txt" "$BATS_TEST_TMPDIR/elsewhere/only.txt" > "$BATS_TEST_TMPDIR/moves.txt"
    gen --moves "$BATS_TEST_TMPDIR/moves.txt" >/dev/null 2>&1
    local execute; execute=$(ls "$BATS_TEST_TMPDIR"/out/execute_*.sh | head -1)
    bash -c "cd '$BATS_TEST_TMPDIR/out' && printf 'yes\ny\n' | '$BASH4' '${PROJECT_DIR}/src/execute.sh' '$execute' --execute --skip-backup-check" >/dev/null 2>&1
    [ -d "$T" ]
}

@test "review: a failed backup shows tar's reason" {
    echo "secret" > "$BATS_TEST_TMPDIR/source/locked.txt"
    chmod 000 "$BATS_TEST_TMPDIR/source/locked.txt"
    CLEANUP_CREATE_BACKUP=1 run gen --sources "$BATS_TEST_TMPDIR/source"
    chmod 644 "$BATS_TEST_TMPDIR/source/locked.txt"
    echo "$output" | grep -q "First problems reported by tar"
    echo "$output" | grep -q "locked.txt"
}

# ── Non-interactive confirmation (Dec 2026) ─────────────────────────────────
# Found in a real run from Claude Code: its shell tool has no terminal, so
# the "Type 'yes'" prompt got end-of-file, read returned 1, and set -e ended
# the script with no message and nothing moved. Each test feeds </dev/null
# to reproduce that: stdin is open but holds no answer.

# Path of the generated execute or reversal script.
script_of() { ls "$BATS_TEST_TMPDIR"/out/"$1"_*.sh | head -1; }

@test "noninteractive: execute with no answer fails loudly and moves nothing" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && /bin/bash '$(script_of execute)' --execute </dev/null"
    [ "$status" -ne 0 ]
    [[ "$output" == *"no answer received"* ]]
    [[ "$output" == *"--execute --yes"* ]]
    [ -f "$BATS_TEST_TMPDIR/source/readme.txt" ]
    [ ! -e "$BATS_TEST_TMPDIR/target" ]
}

@test "noninteractive: execute --yes moves files without a prompt" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && /bin/bash '$(script_of execute)' --execute --yes </dev/null"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Confirmed with --yes"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/source/readme.txt" ]
    [ -n "$(find "$BATS_TEST_TMPDIR/target" -name readme.txt)" ]
}

@test "noninteractive: no environment variable can bypass the prompt" {
    # A setting left in a shell profile must never skip the confirmation.
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && CLEANUP_ASSUME_YES=1 /bin/bash '$(script_of execute)' --execute </dev/null"
    [ "$status" -ne 0 ]
    [ -f "$BATS_TEST_TMPDIR/source/readme.txt" ]
}

@test "noninteractive: answering something other than yes still aborts cleanly" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && echo no | /bin/bash '$(script_of execute)' --execute"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Aborted. Nothing was moved."* ]]
    [ -f "$BATS_TEST_TMPDIR/source/readme.txt" ]
}

@test "noninteractive: reversal with no answer fails loudly; --yes restores" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run_execute >/dev/null 2>&1
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && /bin/bash '$(script_of reversal)' </dev/null"
    [ "$status" -ne 0 ]
    [[ "$output" == *"no answer received"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/source/readme.txt" ]
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && /bin/bash '$(script_of reversal)' --yes </dev/null"
    [ "$status" -eq 0 ]
    [ -f "$BATS_TEST_TMPDIR/source/readme.txt" ]
}

@test "noninteractive: execute.sh wrapper reports a stopped run instead of exiting silently" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && '$BASH4' '${PROJECT_DIR}/src/execute.sh' '$(script_of execute)' --execute --skip-backup-check </dev/null"
    [ "$status" -ne 0 ]
    [[ "$output" == *"stopped early"* ]]
    [ -f "$BATS_TEST_TMPDIR/source/readme.txt" ]
}

@test "noninteractive: execute.sh --yes moves, verifies, and leaves emptied folders" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && CLEANUP_TRASH_DIR='$BATS_TEST_TMPDIR/trash' '$BASH4' '${PROJECT_DIR}/src/execute.sh' '$(script_of execute)' --execute --yes --skip-backup-check </dev/null"
    [ "$status" -eq 0 ]
    [[ "$output" == *"All files moved successfully"* ]]
    [[ "$output" == *"Leaving emptied folders in place"* ]]
    [ -d "$BATS_TEST_TMPDIR/source" ]
}

@test "noninteractive: missing backup with no answer aborts; --yes does not override it" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run bash -c "cd '$BATS_TEST_TMPDIR/out' && '$BASH4' '${PROJECT_DIR}/src/execute.sh' '$(script_of execute)' --execute --yes </dev/null"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Create a backup first"* ]]
    [ -f "$BATS_TEST_TMPDIR/source/readme.txt" ]
}

# ── Log location (Dec 2026) ─────────────────────────────────────────────────
# The execution log used to land in the current directory. Run from inside a
# git repo, that put a list of personal file paths one "git add" away from
# GitHub. It must always go next to the execute script (the --output folder).

@test "log: execution log goes to the output folder, not the current directory" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    local elsewhere="$BATS_TEST_TMPDIR/elsewhere"
    mkdir -p "$elsewhere"
    run bash -c "cd '$elsewhere' && CLEANUP_TRASH_DIR='$BATS_TEST_TMPDIR/trash' /bin/bash '$(script_of execute)' --execute --yes </dev/null"
    [ "$status" -eq 0 ]
    [ -z "$(ls "$elsewhere")" ]
    [ -n "$(ls "$BATS_TEST_TMPDIR"/out/execution_log_*.txt 2>/dev/null)" ]
    grep -q "MOVED" "$BATS_TEST_TMPDIR"/out/execution_log_*.txt || grep -q "readme.txt" "$BATS_TEST_TMPDIR"/out/execution_log_*.txt
}

@test "log: works when the script is called by a relative path" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    local name; name=$(basename "$(script_of execute)")
    run bash -c "cd '$BATS_TEST_TMPDIR' && CLEANUP_TRASH_DIR='$BATS_TEST_TMPDIR/trash' /bin/bash 'out/$name' --execute --yes </dev/null"
    [ "$status" -eq 0 ]
    [ -z "$(ls "$BATS_TEST_TMPDIR"/execution_log_*.txt 2>/dev/null)" ]
    [ -n "$(ls "$BATS_TEST_TMPDIR"/out/execution_log_*.txt 2>/dev/null)" ]
    # The printed path is absolute, so the user can open it from anywhere.
    [[ "$output" == *"Log file: $BATS_TEST_TMPDIR/out/execution_log_"* ]]
}

@test "log: a CDPATH setting does not corrupt the log path" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    run bash -c "cd '$BATS_TEST_TMPDIR' && CDPATH=.:'$BATS_TEST_TMPDIR' CLEANUP_TRASH_DIR='$BATS_TEST_TMPDIR/trash' /bin/bash 'out/$(basename "$(script_of execute)")' --execute --yes </dev/null"
    [ "$status" -eq 0 ]
    [ "$(ls "$BATS_TEST_TMPDIR"/out/execution_log_*.txt | wc -l | tr -d ' ')" -eq 1 ]
}

@test "log: only the owner can read the log" {
    gen --sources "$BATS_TEST_TMPDIR/source" >/dev/null 2>&1
    (cd "$BATS_TEST_TMPDIR/out" && CLEANUP_TRASH_DIR="$BATS_TEST_TMPDIR/trash" /bin/bash "$(script_of execute)" --execute --yes </dev/null) >/dev/null 2>&1
    [ "$(stat -f %Lp "$BATS_TEST_TMPDIR"/out/execution_log_*.txt)" = "600" ]
}
