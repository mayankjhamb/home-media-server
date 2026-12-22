#!/usr/bin/env bash
# Builds the release zip that home users download.
#
# Usage: tools/build-release.sh <version> <output-dir>
#   <version>     digits and dots only, for example 1.0.0 (no leading "v")
#   <output-dir>  folder for the results; it is created if missing.
#                 A relative path is taken from the folder you call the script in.
#
# Makes:
#   <output-dir>/home-media-server-<version>.zip         top folder: home-media-server/
#   <output-dir>/home-media-server-<version>.zip.sha256  check with: shasum -a 256 -c (or sha256sum -c)
#
# Only files that are committed (HEAD) go in, so local files such as
# config/settings.json can never get into the zip.
#
# Links: some Markdown files link to files that are not in the zip (for example
# CONTRIBUTING.md or tests/e2e/README.md). Inside the zip only, each such
# relative link is rewritten to the same file on GitHub at the release tag:
#   https://github.com/mayankjhamb/home-media-server/blob/v<version>/<path>
# So these Markdown files in the zip are NOT byte-identical to git. Every other
# file is byte-identical, and the script checks that. The files in the
# repository are never changed. A relative link that is still broken after
# this (its target is not in the repository either) makes the build fail.
#
# Works with bash 3.2 (macOS) and bash 5 (ubuntu-latest). Needs git, unzip, awk
# and sha256sum or shasum.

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

# The whole string is tested, so a line break or any other character is refused.
version_re='^[0-9]+(\.[0-9]+)*$'
if ! [[ "$version" =~ $version_re ]]; then
    fail "version must be digits and dots only, for example 1.0.0 (got '$version')"
fi

for tool in git unzip awk; do
    command -v "$tool" >/dev/null 2>&1 || fail "'$tool' is not installed"
done

repo_root="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

# Make the output folder absolute now, against the caller's folder, before any "cd".
mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd)"

cd "$repo_root"

REPO_URL='https://github.com/mayankjhamb/home-media-server'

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
LC_ALL=C sort -o "$list" "$list"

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

# 3. Rewrite links that point outside the zip (see the top of this file).
#    The awk program reads one Markdown file and prints it again. In mode
#    "rewrite" it changes links; in mode "check" it changes nothing. Both write
#    one report line per finding: REWRITE or BROKEN, file, line, target.
#    Web links (http, https, mailto) and same-page links (#...) are left alone.
#    Text inside fenced code blocks is left alone.
link_awk="$work_dir/links.awk"
cat > "$link_awk" <<'AWK'
function load(file, files, dirs,    l, n, p, i, d) {
    while ((getline l < file) > 0) {
        files[l] = 1
        n = split(l, p, "/")
        d = ""
        for (i = 1; i < n; i++) { d = d (i > 1 ? "/" : "") p[i]; dirs[d] = 1 }
    }
    close(file)
}
# Resolves "." and "..". Gives "" for the kit folder itself, "<outside>" if the path leaves it.
function norm(path,    n, p, i, k, part, out) {
    n = split(path, p, "/")
    k = 0
    for (i = 1; i <= n; i++) {
        if (p[i] == "" || p[i] == ".") continue
        if (p[i] == "..") { if (k == 0) return "<outside>"; k--; continue }
        part[++k] = p[i]
    }
    out = ""
    for (i = 1; i <= k; i++) out = out (i > 1 ? "/" : "") part[i]
    return out
}
BEGIN {
    load(inzip, zfile, zdir)
    load(tracked, tfile, tdir)
    dir = md
    if (dir ~ /\//) sub(/\/[^\/]*$/, "", dir); else dir = "."
}
/^[ \t]*(```|~~~)/ { fence = !fence; print; next }
fence { print; next }
{
    rest = $0
    out = ""
    while (match(rest, /\]\([^)]+\)/)) {
        before = substr(rest, 1, RSTART - 1)
        inner = substr(rest, RSTART + 2, RLENGTH - 3)
        rest = substr(rest, RSTART + RLENGTH)

        target = inner
        title = ""
        sub(/^[ \t]+/, "", target)
        if (match(target, /[ \t]+"[^"]*"[ \t]*$/)) {
            title = substr(target, RSTART)
            target = substr(target, 1, RSTART - 1)
        }
        gsub(/^<|>$/, "", target)

        newinner = inner
        if (target != "" && target !~ /^(https?:|mailto:|#)/) {
            anchor = ""
            file = target
            i = index(file, "#")
            if (i > 0) { anchor = substr(file, i); file = substr(file, 1, i - 1) }
            sub(/\?.*$/, "", file)
            r = norm(dir == "." ? file : dir "/" file)
            if (r == "" || (r in zfile) || (r in zdir)) {
                # good: it is in the zip
            } else {
                # An image link starts with "![". GitHub page links do not work as pictures.
                image = 0
                j = 0
                tmp = before
                while ((i = index(tmp, "[")) > 0) { j += i; tmp = substr(tmp, i + 1) }
                if (j > 1 && substr(before, j - 1, 1) == "!") image = 1

                if (mode == "rewrite" && !image && ((r in tfile) || (r in tdir))) {
                    url = base "/" ((r in tfile) ? "blob" : "tree") "/v" ver "/" r anchor
                    newinner = url title
                    print "REWRITE\t" md "\t" NR "\t" target "\t" url >> report
                } else {
                    print "BROKEN\t" md "\t" NR "\t" target >> report
                }
            }
        }
        out = out before "](" newinner ")"
    }
    print out rest
}
AWK

run_links() {    # run_links <mode> <path of the file in the kit> <report file>   (file text on stdin)
    awk -v mode="$1" -v md="$2" -v report="$3" -v inzip="$list" -v tracked="$all_tracked" \
        -v base="$REPO_URL" -v ver="$version" -f "$link_awk"
}

rewrite_report="$work_dir/rewrite-report.txt"
: > "$rewrite_report"
rewritten="$work_dir/rewritten.txt"      # paths of the Markdown files that were changed
: > "$rewritten"
mkdir -p "$work_dir/new"

while IFS= read -r path; do
    case "$path" in *.md) ;; *) continue ;; esac
    mkdir -p "$work_dir/new/$(dirname "$path")"
    git cat-file blob "HEAD:$path" > "$work_dir/orig.md"
    run_links rewrite "$path" "$rewrite_report" < "$work_dir/orig.md" > "$work_dir/new/$path"
    if cmp -s "$work_dir/orig.md" "$work_dir/new/$path"; then
        rm -f "$work_dir/new/$path"
    else
        printf '%s\n' "$path" >> "$rewritten"
    fi
done < "$list"

# 4. Build the zip with git. The changed Markdown files go into a throwaway
#    commit that lives only in a temporary object folder, so nothing is written
#    to the repository. File dates are the date of HEAD, so the result is repeatable.
zip_name="$PREFIX-$version.zip"
zip_path="$out_dir/$zip_name"
rm -f "$zip_path" "$zip_path.sha256"

files=()
while IFS= read -r path; do
    files+=("$path")
done < "$list"

real_objects="$(cd "$(git rev-parse --git-path objects)" && pwd)"
mkdir -p "$work_dir/objects"
head_date="$(git show -s --format=%cI HEAD)"

release_commit="$(
    export GIT_OBJECT_DIRECTORY="$work_dir/objects"
    export GIT_ALTERNATE_OBJECT_DIRECTORIES="$real_objects"
    export GIT_INDEX_FILE="$work_dir/index"
    export GIT_AUTHOR_NAME='build-release' GIT_AUTHOR_EMAIL='build-release@localhost'
    export GIT_COMMITTER_NAME='build-release' GIT_COMMITTER_EMAIL='build-release@localhost'
    export GIT_AUTHOR_DATE="$head_date" GIT_COMMITTER_DATE="$head_date"
    git read-tree HEAD
    while IFS= read -r path; do
        blob="$(git hash-object -w --no-filters "$work_dir/new/$path")"
        mode="$(git ls-tree HEAD -- "$path" | cut -d' ' -f1)"
        git update-index --cacheinfo "$mode,$blob,$path"
    done < "$rewritten"
    tree="$(git write-tree)"
    git commit-tree "$tree" -p HEAD -m "release $version" </dev/null
)"

GIT_OBJECT_DIRECTORY="$work_dir/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$real_objects" \
    git archive --format=zip --prefix="$PREFIX/" -o "$zip_path" "$release_commit" -- "${files[@]}"

# 5. Check the finished zip.
bad_zip() {
    rm -f "$zip_path"
    fail "$@"
}

in_zip="$work_dir/in-zip.txt"
unzip -Z1 "$zip_path" | grep -v '/$' | sed "s|^$PREFIX/||" | LC_ALL=C sort > "$in_zip"

if unzip -Z1 "$zip_path" | grep -v "^$PREFIX/" | grep -q .; then
    bad_zip "something in the zip is outside the top folder $PREFIX/"
fi

bad="$(forbidden_in_zip < "$in_zip")"
if [ -n "$bad" ]; then
    echo "$bad" >&2
    bad_zip 'the zip holds files that must not be released (see the list above)'
fi

cmp -s "$list" "$in_zip" || bad_zip 'the zip does not hold exactly the chosen files'

while IFS= read -r need; do
    grep -Fxq "$need" "$in_zip" || bad_zip "expected file is not in the zip: $need"
done <<EOF
$REQUIRED
EOF

# Every file must be the same bytes as in git, except the rewritten Markdown
# files, which must be exactly what step 3 made. Also look for links again.
check_report="$work_dir/check-report.txt"
: > "$check_report"
identical=0
while IFS= read -r path; do
    unzip -p "$zip_path" "$PREFIX/$path" > "$work_dir/from-zip"
    if grep -Fxq "$path" "$rewritten"; then
        cmp -s "$work_dir/from-zip" "$work_dir/new/$path" || bad_zip "rewritten file is wrong in the zip: $path"
    else
        got="$(git hash-object --no-filters "$work_dir/from-zip")"
        want="$(git rev-parse "HEAD:$path")"
        [ "$got" = "$want" ] || bad_zip "file in the zip differs from git: $path"
        identical=$((identical + 1))
    fi
    case "$path" in
        *.md) run_links check "$path" "$check_report" < "$work_dir/from-zip" > /dev/null ;;
    esac
done < "$in_zip"

if [ -s "$check_report" ]; then
    echo 'Relative links in the zip that point to nothing:' >&2
    awk -F'\t' '{ print "  " $2 " line " $3 ": (" $4 ")" }' "$check_report" >&2
    bad_zip 'broken relative links; fix the Markdown file, then build again'
fi

# 6. Checksum file, in the format "sha256sum -c" and "shasum -a 256 -c" read.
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

# 7. Report.
echo "Files in $zip_name (inside $PREFIX/):"
sed 's/^/  /' "$in_zip"
echo
if [ -s "$rewrite_report" ]; then
    echo 'Links rewritten inside the zip (their target is not in the zip):'
    awk -F'\t' '{ print "  " $2 " line " $3 ": (" $4 ") -> " $5 }' "$rewrite_report"
    echo
fi
echo "Files: $(wc -l < "$in_zip" | tr -d ' ') ($identical the same bytes as git, $(wc -l < "$rewritten" | tr -d ' ') Markdown with rewritten links)"
echo "Size:  $(wc -c < "$zip_path" | tr -d ' ') bytes"
echo "Zip:   $zip_path"
echo "SHA:   $zip_path.sha256"
echo "       $(cut -d' ' -f1 "$zip_path.sha256")"
echo "Links rewritten: $(wc -l < "$rewrite_report" | tr -d ' ')"
echo 'Broken relative links left: 0'
