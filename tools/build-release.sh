#!/usr/bin/env bash
# Builds the release zip that home users download.
#
# Usage: tools/build-release.sh <version> <output-dir>
#   <version>     digits and dots only, for example 1.0.0 (no leading "v")
#   <output-dir>  folder for the results; it is created if missing
#
# Makes:
#   <output-dir>/home-media-server-<version>.zip         top folder: home-media-server/
#   <output-dir>/home-media-server-<version>.zip.sha256  check with: shasum -a 256 -c (or sha256sum -c)
#
# Only files that are committed (HEAD) go in, so local files such as
# config/settings.json can never get into the zip.
# Works with bash 3.2 (macOS) and bash 5 (ubuntu-latest). Needs git, unzip, awk
# and sha256sum or shasum.
#
# Environment: STRICT_LINKS=1 makes broken links an error instead of a warning.

set -euo pipefail

PREFIX='home-media-server'

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 <version> <output-dir>" >&2
    exit 2
fi

version="$1"
out_dir="$2"

if ! printf '%s' "$version" | grep -Eq '^[0-9]+(\.[0-9]+)*$'; then
    fail "version must be digits and dots only, for example 1.0.0 (got '$version')"
fi

for tool in git unzip awk; do
    command -v "$tool" >/dev/null 2>&1 || fail "'$tool' is not installed"
done

repo_root="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
cd "$repo_root"

# What goes in. Top-level files and folders only; everything else stays out.
INCLUDE_FILES='README.md LICENSE CHANGELOG.md'
INCLUDE_DIRS='scripts config organizer theme docs'

# What must never go in, even though it is inside an included folder.
is_excluded() {
    case "$1" in
        scripts/.state|scripts/.state/*) return 0 ;;
        config/settings.json|config/settings.test.json) return 0 ;;
        organizer/tests|organizer/tests/*) return 0 ;;
        docs/_research-notes.md|docs/agent-factory.md) return 0 ;;
        __pycache__/*|*/__pycache__/*|.pytest_cache/*|*/.pytest_cache/*) return 0 ;;
        *.pyc) return 0 ;;
    esac
    return 1
}

# Files that must be in the zip. The build fails if one is missing.
REQUIRED='README.md
LICENSE
CHANGELOG.md
config/settings.example.json
config/naming-rules.md
config/encoding.reference.md
scripts/00-preflight.ps1
scripts/01-install.ps1
scripts/02-windows-tuning.ps1
scripts/03-configure-jellyfin.ps1
scripts/04-warm-cache.ps1
scripts/05-backup.ps1
scripts/06-healthcheck.ps1
scripts/07-convert-heic.ps1
scripts/lib/Common.ps1
organizer/README.md
organizer/organize.py
organizer/requirements.txt
theme/README.md
theme/netflix.css
docs/01-install-guide.md
docs/02-client-setup.md
docs/03-performance-tuning.md
docs/04-troubleshooting.md'

# Paths that must not be in the zip (checked again on the finished zip).
forbidden_in_zip() {
    grep -E '(^|/)(settings\.json|settings\.test\.json|__pycache__|\.pytest_cache|\.state)(/|$)|^organizer/tests(/|$)|^docs/(_research-notes|agent-factory)\.md$|^(\.claude|\.github|tests)(/|$)|^(CLAUDE|CONTRIBUTING|SECURITY|CODE_OF_CONDUCT)\.md$' || true
}

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/build-release.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

# 1. Choose the files, from the committed tree only.
list="$work_dir/files.txt"
: > "$list"
all_tracked="$work_dir/tracked.txt"
git ls-tree -r --name-only HEAD > "$all_tracked"

while IFS= read -r path; do
    keep=no
    for f in $INCLUDE_FILES; do
        [ "$path" = "$f" ] && keep=yes
    done
    for d in $INCLUDE_DIRS; do
        case "$path" in "$d"/*) keep=yes ;; esac
    done
    [ "$keep" = yes ] || continue
    if is_excluded "$path"; then
        continue
    fi
    printf '%s\n' "$path" >> "$list"
done < "$all_tracked"

[ -s "$list" ] || fail 'no files chosen; is this the kit repository?'

missing=0
while IFS= read -r need; do
    if ! grep -Fxq "$need" "$list"; then
        echo "ERROR: expected file is missing from the commit: $need" >&2
        missing=1
    fi
done <<EOF
$REQUIRED
EOF
[ "$missing" -eq 0 ] || fail 'expected files are missing; nothing was built'

# 2. Warn about uncommitted changes: they are NOT in the zip.
if ! git diff --quiet HEAD -- $INCLUDE_FILES $INCLUDE_DIRS 2>/dev/null; then
    echo 'WARNING: there are uncommitted changes in packaged files. The zip uses the last commit (HEAD).' >&2
fi

# 3. Build the zip with git, so file dates are the commit date and the result is repeatable.
mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd)"
zip_name="$PREFIX-$version.zip"
zip_path="$out_dir/$zip_name"
rm -f "$zip_path" "$zip_path.sha256"

files=()
while IFS= read -r path; do
    files+=("$path")
done < "$list"

git archive --format=zip --prefix="$PREFIX/" -o "$zip_path" HEAD -- "${files[@]}"

# 4. Check the finished zip.
in_zip="$work_dir/in-zip.txt"
unzip -Z1 "$zip_path" | grep -v '/$' | sed "s|^$PREFIX/||" | LC_ALL=C sort > "$in_zip"

if unzip -Z1 "$zip_path" | grep -v "^$PREFIX/" | grep -q .; then
    rm -f "$zip_path"
    fail "something in the zip is outside the top folder $PREFIX/"
fi

bad="$(forbidden_in_zip < "$in_zip")"
if [ -n "$bad" ]; then
    rm -f "$zip_path"
    echo "$bad" >&2
    fail 'the zip holds files that must not be released (see the list above)'
fi

if ! LC_ALL=C sort "$list" | cmp -s - "$in_zip"; then
    rm -f "$zip_path"
    fail 'the zip does not hold exactly the chosen files'
fi

while IFS= read -r need; do
    grep -Fxq "$need" "$in_zip" || { rm -f "$zip_path"; fail "expected file is not in the zip: $need"; }
done <<EOF
$REQUIRED
EOF

# 5. Checksum file, in the format "sha256sum -c" and "shasum -a 256 -c" read.
(
    cd "$out_dir"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$zip_name" > "$zip_name.sha256"
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$zip_name" > "$zip_name.sha256"
    else
        rm -f "$zip_name"
        echo 'ERROR: neither sha256sum nor shasum is installed' >&2
        exit 1
    fi
)

# 6. Look for links in the packaged Markdown files that point outside the zip.
#    Web links (http, https, mailto) and same-page links (#...) are not checked.
normalize() {
    # Resolves "." and ".." in a relative path. Prints "<outside>" if it leaves the kit.
    printf '%s\n' "$1" | awk -F/ '{
        n = 0
        for (i = 1; i <= NF; i++) {
            if ($i == "" || $i == ".") continue
            if ($i == "..") { if (n == 0) { print "<outside>"; exit } n--; continue }
            part[++n] = $i
        }
        out = ""
        for (i = 1; i <= n; i++) out = out (i > 1 ? "/" : "") part[i]
        print out
    }'
}

broken=0
links="$work_dir/links.txt"
while IFS= read -r md; do
    case "$md" in *.md) ;; *) continue ;; esac
    # One line per link: "<line number><TAB><target>". Fenced code blocks are skipped.
    git show "HEAD:$md" | awk '
        /^[ \t]*(```|~~~)/ { fence = !fence; next }
        fence { next }
        {
            line = $0
            while (match(line, /\]\([^)]+\)/)) {
                target = substr(line, RSTART + 2, RLENGTH - 3)
                line = substr(line, RSTART + RLENGTH)
                sub(/^[ \t]+/, "", target)
                sub(/[ \t]+"[^"]*"$/, "", target)
                gsub(/^<|>$/, "", target)
                print NR "\t" target
            }
        }' > "$links"
    dir="$(dirname "$md")"
    while IFS="$(printf '\t')" read -r lineno target; do
        case "$target" in
            http://*|https://*|mailto:*|'#'*|'') continue ;;
        esac
        target="${target%%#*}"
        target="${target%%\?*}"
        if [ "$dir" = . ]; then joined="$target"; else joined="$dir/$target"; fi
        resolved="$(normalize "$joined")"
        # A link is good if it is a packaged file or a packaged folder.
        if [ -n "$resolved" ] && [ "$resolved" != '<outside>' ]; then
            if grep -Fxq "$resolved" "$in_zip" || grep -q "^$resolved/" "$in_zip"; then
                continue
            fi
        elif [ -z "$resolved" ]; then
            continue    # link to the kit folder itself
        fi
        if [ "$broken" -eq 0 ]; then
            echo
            echo 'Links to files that are not in the zip:'
        fi
        echo "WARNING: broken link in $md line $lineno: ($target)"
        broken=$((broken + 1))
    done < "$links"
done < "$in_zip"

# 7. Report.
echo
echo "Files in $zip_name (inside $PREFIX/):"
sed 's/^/  /' "$in_zip"
echo
echo "Files: $(wc -l < "$in_zip" | tr -d ' ')"
echo "Size:  $(wc -c < "$zip_path" | tr -d ' ') bytes"
echo "Zip:   $zip_path"
echo "SHA:   $zip_path.sha256"
echo "       $(cut -d' ' -f1 "$zip_path.sha256")"
echo "Broken links: $broken"

if [ "$broken" -gt 0 ] && [ "${STRICT_LINKS:-0}" = 1 ]; then
    fail "STRICT_LINKS=1 and $broken broken link(s) were found"
fi
