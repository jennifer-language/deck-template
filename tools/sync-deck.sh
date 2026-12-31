#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# Write the shared CI layer from this template into one or more decks.
#
# What is shared, and how each entry is treated, is listed in tools/shared-files.
# Every shared file is copied verbatim and its sha256 recorded in the deck's
# tools/shared.lock, which tools/check-shared.sh then holds the deck to in CI.
# The deck's own files - src/, docs/, examples/, tools/check-examples.sh,
# tools/check-extra.sh, extra workflows - are never touched, except where
# shared-files says to seed, merge or import into one.
#
# It overwrites, so it refuses a deck that is not a git repository, or that
# has uncommitted changes in a file it would write (a file git ignores counts
# as one), unless given --force. Every deck is checked before the first is
# written. Run with --dry-run first to see what it would do.
#
# This script belongs to the template only. tools/init-deck.sh runs it with
# --lock to record the lock of a new deck, which then deletes it.
#
# Usage: tools/sync-deck.sh [--dry-run] [--force] <deck-dir>...
#        tools/sync-deck.sh [--dry-run] --lock <deck-dir>   (write the lock only)
set -euo pipefail
shopt -s extglob

template="$(cd "$(dirname "$0")/.." && pwd -P)"
list="${template}/tools/shared-files"

die() { echo "error: $*" >&2; exit 1; }

dry_run=0; force=0; lock_only=0; targets=()
for arg in "$@"; do
    case "$arg" in
        --dry-run) dry_run=1 ;;
        --force)   force=1 ;;
        --lock)    lock_only=1 ;;
        -*)        die "unknown option $arg" ;;
        *)         targets+=("$arg") ;;
    esac
done
(( ${#targets[@]} > 0 )) || die "usage: tools/sync-deck.sh [--dry-run] [--force] <deck-dir>..."

# The entries of tools/shared-files, as "kind path [args...]".
entries() {
    grep -vE '^[[:space:]]*(#|$)' "$list"
}

# Every path is one inside a deck: a sync writes and deletes them.
while read -r kind path _; do
    [[ "$path" != /* && "/$path/" != */../* && -n "$path" ]] ||
        die "tools/shared-files: \"$kind $path\" does not name a path inside the deck"
done < <(entries)

is_template() { grep -q '^name = "@myscope/mydeck"' "$1/deck.toml" 2>/dev/null; }

# Where the files came from: the template's commit when it has one.
describe_source() {
    local rev
    if rev="$(git -C "$template" describe --always --dirty 2>/dev/null)"; then
        printf 'template %s, synced %s\n' "$rev" "$(date -u +%Y-%m-%d)"
    else
        printf 'template (no git), synced %s\n' "$(date -u +%Y-%m-%d)"
    fi
}

lock_text() {
    local deck="$1" kind path
    echo "# tools/shared.lock - written by the template's tools/sync-deck.sh. Do not"
    echo "# edit: tools/check-shared.sh fails CI when a file below differs from it."
    echo "# source: $(describe_source)"
    while read -r kind path _; do
        case "$kind" in
            shared) (cd "$deck" && sha256sum "$path") || return 1 ;;
            optional) [[ ! -f "${deck}/${path}" ]] || (cd "$deck" && sha256sum "$path") || return 1 ;;
        esac
    done < <(entries)
}

# Writes the lock unless only its `# source:` line, which has the date, would
# change.
write_lock() {
    local deck="$1" text lock="$1/tools/shared.lock"
    text="$(lock_text "$deck")" || die "${deck} lacks a shared file"
    if [[ -f "$lock" ]] &&
        cmp -s <(grep -v '^# source: ' "$lock") <(grep -v '^# source: ' <<<"$text"); then
        return 0
    fi
    if (( dry_run )); then
        echo "  would write ${lock}"
    else
        printf '%s\n' "$text" > "$lock"
        echo "  wrote ${lock}"
    fi
}

# --lock: record what is there now. Used on a deck that was just made from a
# copy of the template, whose shared files are the template's by construction.
if (( lock_only )); then
    for deck in "${targets[@]}"; do
        ! is_template "$deck" || die "${deck} is the template, which has no lock"
        write_lock "$deck"
    done
    exit 0
fi

# Only the template is a source: a deck that kept this script by mistake must
# not push its own copies around.
is_template "$template" ||
    die "${template} is not the template - sync from the template repository"

sha() { sha256sum "$1" | cut -d' ' -f1; }

# make_plan <deck>: what a sync would do there, as text in `plan` and as the
# paths it touches in `writes`.
make_plan() {
    local deck="$1" kind path args src dst
    plan=(); writes=()

    # A deck that was synced before and has no copy of an optional file has
    # opted out of it; a deck synced for the first time gets it.
    local first=0
    [[ -f "${deck}/tools/shared.lock" ]] || first=1

    while read -r kind path args; do
        src="${template}/${path}"
        dst="${deck}/${path}"
        case "$kind" in
            shared)
                if [[ ! -f "$dst" ]]; then
                    plan+=("add      $path"); writes+=("$path")
                elif ! cmp -s "$src" "$dst"; then
                    plan+=("update   $path"); writes+=("$path")
                fi
                ;;
            optional)
                if [[ ! -f "$dst" ]]; then
                    (( first )) && { plan+=("add      $path"); writes+=("$path"); }
                elif ! cmp -s "$src" "$dst"; then
                    plan+=("update   $path"); writes+=("$path")
                fi
                ;;
            seed)
                if [[ ! -f "$dst" ]]; then
                    plan+=("add      $path"); writes+=("$path")
                elif [[ " $args " == *" $(sha "$dst") "* ]]; then
                    plan+=("replace  $path (an unmodified older template copy)"); writes+=("$path")
                fi
                ;;
            merge)
                if [[ ! -f "$dst" ]]; then
                    plan+=("add      $path"); writes+=("$path")
                else
                    local n
                    n="$(grep -vE '^[[:space:]]*(#|$)' "$src" | grep -cvxFf "$dst" || true)"
                    (( n == 0 )) || { plan+=("append   $path ($n line(s))"); writes+=("$path"); }
                fi
                ;;
            import)
                # `@AGENTS.md` means nothing in a deck that opted out of AGENTS.md
                if [[ "$args" == @* && ! -f "${deck}/${args#@}" &&
                      " ${writes[*]} " != *" ${args#@} "* ]]; then
                    :
                elif [[ ! -f "$dst" ]]; then
                    plan+=("add      $path"); writes+=("$path")
                elif ! grep -qxF -- "$args" "$dst"; then
                    plan+=("import   $path ($args)"); writes+=("$path")
                fi
                ;;
            retired)
                [[ ! -e "$dst" ]] || { plan+=("remove   $path"); writes+=("$path"); }
                ;;
            *)
                die "tools/shared-files: unknown kind '$kind' for $path"
                ;;
        esac
    done < <(entries)

}

# Overwriting is only safe where the old content can be got back. Prints why it
# is not, or nothing. An ignored file has no old content in git at all.
refusal() {
    local deck="$1" dirty
    if ! git -C "$deck" rev-parse --git-dir >/dev/null 2>&1; then
        echo "${deck} is not a git repository, so nothing written could be undone - commit it to git first, or pass --force"
    elif (( ${#writes[@]} > 0 )); then
        dirty="$(git -C "$deck" status --porcelain --ignored -- "${writes[@]}")"
        [[ -z "$dirty" ]] || printf '%s\n' "${deck} has uncommitted changes in files the sync writes:" \
            "$dirty" "commit or stash them first, or pass --force"
    fi
}

sync_one() {
    local deck="$1" kind path args src dst why
    make_plan "$deck"
    echo "=== ${deck}"
    if (( ${#plan[@]} == 0 )); then
        echo "  already in sync"
    else
        printf '  %s\n' "${plan[@]}"
    fi
    if (( dry_run )); then
        why="$(refusal "$deck")"
        if [[ -n "$why" ]] && (( ! force )); then
            sed '1s/^/  would refuse: /; 2,$s/^/    /' <<<"$why"
        elif (( ${#plan[@]} == 0 )); then
            write_lock "$deck"
        fi
        return 0
    fi

    while read -r kind path args; do
        src="${template}/${path}"
        dst="${deck}/${path}"
        [[ " ${writes[*]} " == *" ${path} "* ]] || continue
        case "$kind" in
            shared | optional | seed)
                mkdir -p "$(dirname "$dst")"
                cp --preserve=mode "$src" "$dst"
                ;;
            merge)
                if [[ -f "$dst" ]]; then
                    # a last line without a newline would be glued to the first new one
                    [[ -z "$(tail -c1 "$dst")" ]] || echo >> "$dst"
                    grep -vE '^[[:space:]]*(#|$)' "$src" | grep -vxFf "$dst" >> "$dst" || true
                else
                    cp --preserve=mode "$src" "$dst"
                fi
                ;;
            import)
                if [[ -f "$dst" && -s "$dst" ]]; then
                    # After the title, if the file opens with one.
                    if head -1 "$dst" | grep -q '^#'; then
                        sed -i "1a\\
\\
${args}" "$dst"
                    else
                        sed -i "1i\\
${args}\\
" "$dst"
                    fi
                elif [[ -f "$src" ]]; then
                    cp --preserve=mode "$src" "$dst"
                else
                    # The template's own copy is a local, uncommitted file
                    # (CLAUDE.md), so a fresh checkout has none: write a stub
                    # that holds the required line.
                    printf '# %s\n\n%s\n' "$path" "$args" > "$dst"
                fi
                grep -qxF -- "$args" "$dst" || die "${dst}: could not add the line $args"
                ;;
            retired)
                rm -f "$dst"
                ;;
        esac
    done < <(entries)

    write_lock "$deck"
}

decks=()
for target in "${targets[@]}"; do
    deck="$(cd "$target" 2>/dev/null && pwd -P)" || die "no such directory: $target"
    [[ "$deck" != "$template" ]] || die "refusing to sync the template into itself"
    compgen -G "${deck}/deck.@(toml|yaml|yml|json)" >/dev/null ||
        die "${deck} has no deck manifest - is it a deck?"
    if (( ! dry_run && ! force )); then
        make_plan "$deck"
        why="$(refusal "$deck")"
        [[ -z "$why" ]] || die "$why"
    fi
    decks+=("$deck")
done
for deck in "${decks[@]}"; do
    sync_one "$deck"
done

if (( dry_run )); then
    echo ""
    echo "dry run - nothing was written"
else
    echo ""
    echo "next, in each deck:"
    echo "  tools/check-all.sh"
    echo "  tools/check-docs.sh --todo     # gaps to seed docs/.cheatsheet-todo with"
    echo "  tools/check-coverage.sh --todo # gaps to seed tools/.coverage-todo with"
fi
