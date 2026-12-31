#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# Run the whole gate locally, in the order .github/workflows/test.yml runs it.
#
# Every check runs even after one fails, so a single pass reports everything;
# the exit status is 1 if any did. One CI step is left out because it changes
# the working tree: tools/vendor-deps.sh (run it once, and again when the
# dependencies change).
#
# The jennifer-tiny job runs too when the deck claims jennifer-tiny and a
# binary of the same version is there; otherwise it is reported as skipped.
# `JENNIFER` and `JENNIFER_TINY` name the binaries.
#
# Usage: tools/check-all.sh
set -uo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=tools/deck-lib.sh
source tools/deck-lib.sh
deck_load

JENNIFER="${JENNIFER:-jennifer}"
JENNIFER_TINY="${JENNIFER_TINY:-jennifer-tiny}"
failed=()

step() {
    local name="$1"
    shift
    echo "=== ${name}"
    "$@" || failed+=("$name")
}

suites() {
    local suite rc=0 list
    mapfile -t list < <(deck_test_suites)
    if (( ${#list[@]} == 0 )); then
        echo "error: this deck has no test suites" >&2
        return 1
    fi
    for suite in "${list[@]}"; do
        $JENNIFER test "$suite" < /dev/null || rc=1
    done
    return "$rc"
}

# Why the jennifer-tiny steps cannot run here; nothing when they can.
tiny_missing() {
    local have want
    if ! command -v "$JENNIFER_TINY" >/dev/null 2>&1; then
        echo "no $JENNIFER_TINY on PATH"
        return
    fi
    have="$("$JENNIFER_TINY" version)"
    want="$($JENNIFER version)"
    [[ "$have" == "$want" ]] || echo "$JENNIFER_TINY is $have, the interpreter $want"
}

mapfile -t sources < <(deck_all_sources)
mapfile -t units < <(deck_lint_units)

echo "$DECK_NAME $DECK_VERSION - $DECK_MANIFEST, $DECK_SHAPE shape, tiny=$DECK_TINY"
step "shared"    tools/check-shared.sh
step "format"    $JENNIFER fmt -l "${sources[@]}"
step "lint"      $JENNIFER lint "${units[@]}"
step "headers"   tools/check-headers.sh
step "overlays"  tools/check-overlays.sh
step "src"       tools/check-src.sh
step "coverage"  tools/check-coverage.sh
step "docs"      tools/check-docs.sh
step "identity"  tools/check-identity.sh
step "suites"    suites
step "examples"  tools/check-examples.sh
if [[ -x tools/check-extra.sh ]]; then
    step "extra" tools/check-extra.sh
fi

if [[ "$DECK_TINY" == yes ]]; then
    why="$(tiny_missing)"
    if [[ -z "$why" ]]; then
        step "tiny examples" env JENNIFER="$JENNIFER_TINY" tools/check-examples.sh
        step "tiny suites"   env JENNIFER="$JENNIFER_TINY" tools/check-tiny.sh
    else
        echo "=== tiny: skipped, CI runs it ($why)"
    fi
fi

echo ""
if (( ${#failed[@]} > 0 )); then
    echo "failed: ${failed[*]}" >&2
    exit 1
fi
echo "the gate is green"
