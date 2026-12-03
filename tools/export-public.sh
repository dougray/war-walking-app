#!/bin/sh
# Makes or updates the public copy of WarWalker: the tracked files at HEAD
# (minus the export-ignore paths in .gitattributes: lab CI, private design
# docs, release notes), committed in a separate repository, so this
# repository's history is never published.
#
#   tools/export-public.sh [dest] ["commit message"]   default dest: ~/Projects/war-walking-app
#
# Refuses to run unless the working tree is clean and both the secret scan
# (gitleaks) and the personal-string denylist (private/denylist.txt) pass.
# It never pushes; publishing is a separate, deliberate step.
set -e
cd "$(dirname "$0")/.."
SRC=$(pwd)
DEST=${1:-"$HOME/Projects/war-walking-app"}
VERSION=$(sed -n 's/.*versionName = "\(.*\)".*/\1/p' android/app/build.gradle.kts | head -1)
MESSAGE=${2:-"WarWalker $VERSION"}

die() { echo "export-public: $*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || die "commit or stash your changes first"
[ -f private/denylist.txt ] || die "private/denylist.txt is missing; refusing to export without the personal-string check"
command -v gitleaks >/dev/null || die "gitleaks not installed (brew install gitleaks)"
[ -e "$DEST/.git" ] || die "$DEST is not a git checkout of the public repo"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
git archive HEAD | tar -x -C "$TMP"

# Check exactly what will be published.
export DENYLIST="$SRC/private/denylist.txt"
echo "Scanning the export..."
patterns=$(mktemp)
grep -v '^[[:space:]]*#' "$DENYLIST" | grep -v '^[[:space:]]*$' > "$patterns"
hits=$(cd "$TMP" && grep -rIil -F -f "$patterns" . || true)
rm -f "$patterns"
[ -z "$hits" ] || { echo "$hits" >&2; die "denylist matched in the files above; fix before exporting"; }
gitleaks dir --no-banner --redact --config .gitleaks.toml "$TMP" || die "gitleaks found something"

cd "$DEST"
[ -z "$(git status --porcelain)" ] || die "$DEST has uncommitted changes"
# Replace the working tree with the export (keeping .git).
find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
(cd "$TMP" && tar -cf - .) | tar -xf -
git add --all .
if git diff --cached --quiet; then
  echo "Public copy already matches HEAD; nothing to commit."
else
  git -c user.name="$(git -C "$SRC" config user.name)" -c user.email="$(git -C "$SRC" config user.email)" \
      commit -q -m "$MESSAGE"
  echo "Committed in $DEST: $(git log --oneline -1)"
fi
echo "Not pushed. Review it, then publish deliberately."
