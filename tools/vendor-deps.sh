#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# Populate vendor/ with this deck's `[decks]` dependencies before anything that
# has to load them - lint, the suites, the examples.
#
# jvc is the real resolver and does this properly, but the interpreter image CI
# runs in does not ship it, and installing a deck manager to fetch a handful of
# sources costs more than it saves. When the image carries jvc, replace the body
# of this script with `jvc install`. A deck with no dependencies - most of them
# - has nothing to do here, so the workflows call this unconditionally.
#
# What it does: for every `[decks]` entry, find the version to use, clone its
# repository at that tag and copy its `src/` into vendor/<scope>/<deck>/, which
# is the layout the interpreter's @scope/package resolver reads. Test overlays
# are not vendored - a consumer's tree carries library code only, exactly as
# jvc would install it.
#
# Where the version comes from:
#   - an entry with a `[sources]` git URL: the highest tag there satisfying
#     the constraint, as jvc reads a git source;
#   - any other: the registry's `/v1/resolve`, which applies the constraint
#     and pins a commit; the clone must match that commit. The registry is
#     $JVC_REGISTRY, else https://registry.jennifer-lang.dev, as for jvc.
#
# Limitations, stated rather than hidden:
#   - For a `[sources]` entry only `^X.Y.Z`, `~X.Y.Z` (both also with fewer
#     numbers), `>=X.Y.Z`, `X.Y.Z`, `=X.Y.Z` and `*` constraints are
#     understood, and any other is an error; the registry understands every
#     range jvc does.
#   - Repositories are read over https only.
#   - Only direct dependencies are vendored, not theirs.
#
# Usage: tools/vendor-deps.sh
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=tools/deck-lib.sh
source tools/deck-lib.sh
deck_load

# Neither a manifest nor a registry reply may name a local path or a transport
# that runs a command.
export GIT_ALLOW_PROTOCOL=https

# Emit "name<TAB>constraint<TAB>url" per runtime dependency, whichever of the
# four manifest formats the deck uses.
deck_requirements() {
    python3 - "$DECK_MANIFEST" <<'PY'
import json, re, sys, pathlib

path = pathlib.Path(sys.argv[1])
text = path.read_text()

def yaml_maps(text, wanted):
    """The two-level `key: value` maps under the wanted top-level keys - all a
    manifest needs, so a runner without PyYAML can still read one."""
    out, cur = {}, None
    for raw in text.splitlines():
        line = raw.split(' #')[0].rstrip()
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        if not line.startswith(' '):
            key = line.split(':')[0].strip()
            cur = key if key in wanted else None
            if cur:
                out[cur] = {}
            continue
        m = re.match(r'^\s+("?[^":]+"?|"[^"]+")\s*:\s*(.+)$', line)
        if cur and m:
            out[cur][m.group(1).strip().strip('"\'')] = m.group(2).strip().strip('"\'')
    return out

if path.suffix == ".json":
    doc = json.loads(text)
elif path.suffix in (".yaml", ".yml"):
    try:
        import yaml
        doc = yaml.safe_load(text)
    except ImportError:
        doc = yaml_maps(text, {"decks", "sources"})
else:
    try:
        import tomllib
    except ImportError:
        if "decks" not in text:
            sys.exit(0)
        sys.exit(f"error: reading [decks] from {path} needs Python 3.11 or later")
    try:
        doc = tomllib.loads(text)
    except tomllib.TOMLDecodeError as e:
        sys.exit(f"error: {path}: {e}")

# A name becomes a directory, which is replaced, so it has jvc's form: folded
# to lowercase, `@scope/deck`.
NAME = re.compile(r"@[a-z](?:-?[a-z0-9])*/[a-z][a-z0-9]*")

def table(section):
    entries = doc.get(section) or {}
    if not isinstance(entries, dict):
        sys.exit(f"error: {path}: [{section}] is not a table")
    out = {}
    for name, value in entries.items():
        folded = name.strip().lower()
        if not NAME.fullmatch(folded):
            sys.exit(f"error: {path}: [{section}] {name!r} is not a deck name (@scope/deck)")
        if not isinstance(value, str) or not value.isprintable():
            sys.exit(f"error: {path}: [{section}] {name} is not a one-line string")
        out[folded] = value.strip()
    return out

decks, sources = table("decks"), table("sources")
for name, constraint in decks.items():
    url = sources.get(name, "")
    if name in sources and not url.startswith("https://"):
        sys.exit(f"error: {path}: [sources] {name} is {url!r}; use an https:// URL")
    print("\t".join([name, constraint or "*", url]))
PY
}

# The versions a constraint admits, as "lowest upper": upper is exclusive, `-`
# for none. The same ranges as jvc: `^` keeps the leftmost non-zero number, `~`
# the minor one (the major one when no minor is given).
constraint_bounds() {
    local constraint="$1" n='(0|[1-9][0-9]{0,17})'
    if [[ "$constraint" == "*" || "$constraint" == any ]]; then
        echo "0.0.0 -"
    elif [[ "$constraint" =~ ^\>=($n\.$n\.$n)$ ]]; then
        echo "${BASH_REMATCH[1]} -"
    elif [[ "$constraint" =~ ^=?$n\.$n\.$n$ ]]; then
        local major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"
        echo "$major.$minor.$patch $major.$minor.$((patch + 1))"
    elif [[ "$constraint" =~ ^([~^])$n(\.$n(\.$n)?)?$ ]]; then
        local op="${BASH_REMATCH[1]}" major="${BASH_REMATCH[2]}" upper
        local minor="${BASH_REMATCH[4]}" patch="${BASH_REMATCH[6]}"
        if [[ -z "$minor" || ( "$op" == "^" && "$major" != 0 ) ]]; then
            upper="$((major + 1)).0.0"
        elif [[ "$op" == "~" || "$minor" != 0 || -z "$patch" ]]; then
            upper="$major.$((minor + 1)).0"
        else
            upper="0.0.$((patch + 1))"
        fi
        echo "$major.${minor:-0}.${patch:-0} $upper"
    else
        deck_die "constraint \"$constraint\" is not supported for a [sources] entry; use ^X.Y.Z, ~X.Y.Z, >=X.Y.Z, X.Y.Z or *"
    fi
}

# not_above <a> <b>: version a is at most version b.
not_above() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$1" ]]; }

# The highest tag satisfying the constraint. Tags are the candidate versions a
# git-sourced deck offers, which is how jvc reads a git remote too.
pick_tag() {
    local url="$1" constraint="$2" bounds lowest upper tags tag best=""
    bounds="$(constraint_bounds "$constraint")" || exit 1
    read -r lowest upper <<<"$bounds"
    tags="$(git ls-remote --tags --refs -- "$url" \
        | sed -E 's#.*refs/tags/##' \
        | sed -E 's/^v//' \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' \
        | sort -V)" || true
    [[ -n "$tags" ]] || deck_die "no release tags at $url"

    while read -r tag; do
        not_above "$lowest" "$tag" || continue
        [[ "$upper" == - ]] || ! not_above "$upper" "$tag" || continue
        best="$tag"
    done <<<"$tags"
    [[ -n "$best" ]] || deck_die "no tag at $url satisfies '$constraint' (have: $(tr '\n' ' ' <<<"$tags"))"
    printf '%s\n' "$best"
}

REGISTRY="${JVC_REGISTRY:-https://registry.jennifer-lang.dev}"
REGISTRY="${REGISTRY%/}"

# Ask the registry for the version a constraint selects. Prints
# "version<TAB>ref<TAB>url<TAB>commit", or stops with the registry's reason.
registry_pin() {
    local name="$1" constraint="$2" reply
    reply="$(curl -sS --max-time 30 -G "$REGISTRY/v1/resolve" \
        --data-urlencode "name=$name" --data-urlencode "constraint=$constraint" \
        -w '\n%{http_code}')" || deck_die "could not reach the registry at $REGISTRY"
    RESOLVE_REPLY="$reply" python3 - "$name" "$constraint" "$REGISTRY" <<'PY'
import json, os, sys

name, constraint, registry = sys.argv[1:4]
lines = os.environ["RESOLVE_REPLY"].rstrip("\n").split("\n")
status, body = lines[-1], "\n".join(lines[:-1])
try:
    doc = json.loads(body)
except ValueError:
    doc = {}
if status != "200" or not doc.get("found"):
    why = doc.get("error") or "HTTP " + status
    sys.exit(f"error: {registry} cannot resolve {name} {constraint}: {why}")
if doc.get("kind") != "git":
    sys.exit(f"error: {name} {doc.get('version')} is a {doc.get('kind')!r} release; only git is supported")
pin = [doc.get(k) or "" for k in ("version", "ref", "url", "commit")]
if not all(pin):
    sys.exit(f"error: {registry} gave an incomplete pin for {name}: {body}")
print("\t".join(pin))
PY
}

# Read first, looped over after: a failure in a process substitution would be
# taken for the end of the list.
requirements="$(deck_requirements)"

count=0
while IFS=$'\t' read -r name constraint url; do
    [[ -n "$name" ]] || continue

    scope="${name#@}"; scope="${scope%%/*}"
    slug="${name##*/}"
    commit=""
    if [[ -n "$url" ]]; then
        tag="$(pick_tag "$url" "$constraint")" || exit 1
        refs=("$tag" "v$tag")
        echo "--- ${name} ${constraint} -> ${tag} (${url})"
    else
        pin="$(registry_pin "$name" "$constraint")" || exit 1
        IFS=$'\t' read -r tag ref url commit <<<"$pin"
        [[ "$url" == https://* ]] || deck_die "$REGISTRY names \"$url\" as the repository of $name; only https:// is read"
        refs=("$ref")
        echo "--- ${name} ${constraint} -> ${tag} (${url} at ${ref}, from the registry)"
    fi

    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    cloned=no
    for r in "${refs[@]}"; do
        if git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$r" -- "$url" "$tmp/src" 2>/dev/null; then
            cloned=yes
            break
        fi
    done
    [[ "$cloned" == yes ]] || deck_die "could not clone $url at ${refs[*]}"
    # The registry pins the commit the tag named when it was published; a tag
    # moved since then is someone else's code under that version.
    if [[ -n "$commit" ]]; then
        got="$(git -C "$tmp/src" rev-parse HEAD)"
        [[ "$got" == "$commit" ]] \
            || deck_die "$name $tag: $url has $ref at $got, but the registry pinned $commit"
    fi

    [[ -d "$tmp/src/src" ]] || deck_die "$name at $tag has no src/ directory"
    # Copied as it is, a link would point out of vendor/.
    special="$(find "$tmp/src/src" ! -type d ! -type f -printf 'src/%P ')"
    [[ -z "$special" ]] || deck_die "$name at $tag holds something other than files in src/: $special"
    dest="vendor/${scope}/${slug}"
    rm -rf "$dest"
    mkdir -p "$dest"
    # The whole src/ subtree, so a topics deck keeps its src/topics/.
    cp -R "$tmp/src/src/." "$dest/"
    find "$dest" \( -name '*_test.j' -o -name '.no-overlay' \) -delete
    rm -rf "$tmp"
    trap - EXIT

    echo "    vendored $(find "$dest" -name '*.j' | wc -l) modules into ${dest}/"
    count=$((count + 1))
done <<<"$requirements"

if (( count == 0 )); then
    echo "no [decks] dependencies in $DECK_MANIFEST - nothing to vendor"
else
    echo "vendored $count dependency/dependencies"
fi
