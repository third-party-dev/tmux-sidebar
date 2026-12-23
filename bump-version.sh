#!/bin/sh
# Set the tmux-sidebar version in every file that records it.
#
#   ./bump-version.sh major|minor|patch   bump the current version
#   ./bump-version.sh X.Y.Z[-pre]         set an explicit version
#   ./bump-version.sh                     print the current version
#
# With -n or --dry-run, before or after the version, only show the change.
#
# Edits src/rust/Cargo.toml, src/rust/Cargo.lock and src/sh/tmux-sidebar.sh.
# It does not commit, tag or push.
set -eu

die() { echo "bump-version.sh: $*" >&2; exit 1; }
usage() { sed -n '2,11s/^# \{0,1\}//p' "$0"; }

DRY_RUN=
for arg do
    shift
    case $arg in
        -h|--help) usage; exit 0;;
        -n|--dry-run) DRY_RUN=1;;
        *) set -- "$@" "$arg";;
    esac
done
[ $# -le 1 ] || { usage >&2; exit 1; }

cd "$(dirname "$0")"
TOML=src/rust/Cargo.toml
LOCK=src/rust/Cargo.lock
SH=src/sh/tmux-sidebar.sh

OLD=$(awk -F'"' '/^version *=/ {print $2; exit}' "$TOML")
[ -n "$OLD" ] || die "cannot read the version from $TOML"
[ $# -eq 1 ] || { echo "$OLD"; exit 0; }

case $1 in
    major|minor|patch)
        NEW=$(echo "$OLD" | awk -F. -v part="$1" '
            !/^[0-9]+\.[0-9]+\.[0-9]+$/ { exit 1 }
            part == "major" { printf "%d.0.0\n", $1 + 1 }
            part == "minor" { printf "%d.%d.0\n", $1, $2 + 1 }
            part == "patch" { printf "%d.%d.%d\n", $1, $2, $3 + 1 }') ||
            die "current version $OLD is not X.Y.Z; give the new version explicitly";;
    *)
        NEW=$1
        n='(0|[1-9][0-9]*)'
        printf '%s' "$NEW" | awk -v re="^$n[.]$n[.]$n(-[0-9A-Za-z.-]+)?\$" \
            'NR > 1 || $0 !~ re { bad = 1 } END { exit bad || NR != 1 }' ||
            die "not a version: $NEW";;
esac
[ "$NEW" != "$OLD" ] || die "version is already $OLD"

# Check every file up front, and in a dry run too, so that it shows whether the bump would work.
DENIED=
for f in "$TOML" "$LOCK" "$SH"; do
    [ -w "$f" ] || DENIED="$DENIED $f"
done
if [ -n "$DENIED" ]; then
    {
        echo "bump-version.sh: WARNING: $(id -un) cannot write these files, so the bump will fail:"
        ls -l $DENIED | sed 's/^/  /'
        echo "  groups of this shell: $(id -Gn)"
        echo "  If a group you were just added to is missing there, log in again or use: sg GROUP -c '$0 $1'"
    } >&2
    [ -n "$DRY_RUN" ] || die "version is still $OLD, nothing changed"
fi
[ -z "$DRY_RUN" ] || { echo "$OLD -> $NEW (dry run, nothing changed)"; exit 0; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/bump-version.XXXXXX") || die "cannot create a temp directory"
trap 'rm -rf "$TMP"' EXIT
trap 'exit 1' HUP INT TERM

# Write all three new files first, so that a failure changes nothing.
awk -v v="$NEW" '
    !done && /^version *=/ { sub(/"[^"]*"/, "\"" v "\""); done = 1 }
    { print }
    END { exit !done }' "$TOML" > "$TMP/toml" || die "no version line in $TOML"
awk -v v="$NEW" '
    ours && /^version *=/ { sub(/"[^"]*"/, "\"" v "\""); done = 1 }
    { ours = ($0 == "name = \"tmux-sidebar\""); print }
    END { exit !done }' "$LOCK" > "$TMP/lock" || die "no tmux-sidebar entry in $LOCK"
awk -v v="$NEW" '
    !done && /^TMUXSB_VERSION=/ { sub(/=[^ \t#]*/, "=" v); done = 1 }
    { print }
    END { exit !done }' "$SH" > "$TMP/sh" || die "no TMUXSB_VERSION line in $SH"

# cat, not mv: keeps each file's mode and owner
cat "$TMP/toml" > "$TOML"
cat "$TMP/lock" > "$LOCK"
cat "$TMP/sh" > "$SH"

echo "$OLD -> $NEW"
echo "next:"
echo "  git add $TOML $LOCK $SH"
echo "  git commit -m 'Release $NEW'"
echo "  git tag v$NEW"
