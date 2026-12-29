#!/bin/bash
# Produce a checked archive from a tagged commit. Nothing is published.
set -euo pipefail
unset CDPATH
cd "$(dirname "$0")/.."
export LC_ALL=C TZ=UTC

fail() { printf 'Release stopped. %s\n' "$*" >&2; exit 1; }
usage() {
    echo 'Usage: bash Tools/release.sh source vX.Y[.Z][-buildN]' >&2
    echo '       bash Tools/release.sh binary vX.Y[.Z][-buildN] --submit-to-apple' >&2
    exit 64
}

mode=${1:-}
tag=${2:-}
case "$mode" in
    source) [[ $# == 2 ]] || usage ;;
    binary) [[ $# == 3 && "${3:-}" == --submit-to-apple ]] || usage ;;
    *) usage ;;
esac
[[ "$tag" =~ ^v[0-9]+\.[0-9]+(\.[0-9]+)?(-build[1-9][0-9]*)?$ ]] || usage
[[ -e .git ]] || fail 'Run from a Git checkout of Tuckbar.'
commit=$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}") || fail "Missing tag $tag."
[[ "$(git rev-parse HEAD)" == "$commit" ]] || fail "Check out $tag before packaging."
changes=$(git status --porcelain --untracked-files=all)
[[ -z "$changes" ]] || fail 'Commit or set aside local changes and untracked files first.'

name="Tuckbar-$tag"
output="$PWD/build/releases"
[[ ! -L build && ! -L "$output" ]] || fail 'Use a local build directory without symlinks.'
destination="$output/$name-$mode"
[[ ! -e "$destination" && ! -L "$destination" ]] || fail "Output already exists at $destination."
mkdir -p "$output"
work=$(mktemp -d "$output/.tuckbar.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/result"

# Release the tagged files, including the tests. Reject accidental build outputs,
# signing material and links before extracting the archive.
git ls-tree -rz "$commit" > "$work/tree"
while IFS=$'\t' read -r -d '' entry path; do
    case "$entry" in
        '100644 blob '*|'100755 blob '*) ;;
        *) fail "Unexpected link or submodule in the release tree ($path)." ;;
    esac
    case "/$path" in
        */build/*|*/.build/*|*.app/*|*.dSYM/*|*.zip|*.pkg|*.dmg|*.o|*/.DS_Store|*/._*|\
        */.env|*/.env.*|*.p12|*.key|*.p8|*.pem|*.mobileprovision|*.provisionprofile)
            fail "Unexpected tracked file in the release tree ($path)." ;;
    esac
done < "$work/tree"

git -c core.autocrlf=false archive --format=zip -9 --prefix="$name/" -o "$work/source.zip" "$commit"
unzip -tq "$work/source.zip"
ditto -x -k "$work/source.zip" "$work"
src="$work/$name"
plist="$src/Resources/Info.plist"
identifier=local.tuckbar.MenuDrawer
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == "$identifier" ]] || fail 'Wrong bundle identifier.'
versionTag=${tag%-build*}
[[ "v$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$versionTag" ]] || fail 'Tag and app version differ.'
build=$(plutil -extract CFBundleVersion raw "$plist")
[[ "$build" =~ ^[1-9][0-9]*$ ]] || fail 'Expected a positive build number.'
[[ "$tag" == "$versionTag" || "$tag" == "$versionTag-build$build" ]] || fail 'Tag and app build differ.'
[[ -s "$src/LICENSE" ]] || fail 'Include the project LICENSE in the release tag.'
[[ -s "$src/Tools/verify-universal.sh" ]] || fail 'Include Tools/verify-universal.sh in the release tag.'
minimum=$(plutil -extract LSMinimumSystemVersion raw "$plist")

if [[ "$mode" == binary ]]; then
    [[ -s "$src/Tools/ReleaseTeamID" ]] || fail 'Pin the signing team in Tools/ReleaseTeamID.'
    team=$(cat "$src/Tools/ReleaseTeamID")
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail 'Invalid signing team.'
    identity=${TUCKBAR_SIGN_ID:-}
    profile=${TUCKBAR_NOTARY_PROFILE:-}
    [[ "$identity" == "Developer ID Application: "?*" ($team)" ]] || fail 'Specify a Developer ID Application identity for the pinned team.'
    [[ -n "$profile" && "$profile" != -* ]] || fail 'Specify a notarytool keychain profile name.'
    xcrun --find notarytool >/dev/null
    xcrun --find stapler >/dev/null
    command -v syspolicy_check >/dev/null
fi

verify_bundle() {
    cmp "$plist" "$1/Contents/Info.plist"
    cmp "$src/LICENSE" "$1/Contents/Resources/LICENSE"
    bash "$src/Tools/verify-universal.sh" "$1"
}

verify_identity() {
    local arch details
    verify_bundle "$1"
    for arch in arm64 x86_64; do
        details=$(codesign --display --verbose=4 --arch "$arch" "$1" 2>&1)
        grep -Fxq "Identifier=$identifier" <<< "$details" &&
        grep -Fxq "TeamIdentifier=$team" <<< "$details" &&
        grep -Fxq "Authority=$identity" <<< "$details" &&
        grep -q '^Timestamp=' <<< "$details" &&
        grep -Eq 'flags=0x[[:xdigit:]]+\([^)]*runtime' <<< "$details" || fail "Unexpected distribution signature for $arch."
    done
}

# Build the exact files recipients will extract, without using the existing local app.
(cd "$src" && bash test.sh && bash build.sh "$work/local")
app="$work/local/Tuckbar.app"
verify_bundle "$app"

if [[ "$mode" == source ]]; then
    # Rehearse app packaging offline. Only the source ZIP leaves the temporary directory.
    ditto -c -k --keepParent "$app" "$work/local.zip"
    ditto -x -k "$work/local.zip" "$work/verify"
    verify_bundle "$work/verify/Tuckbar.app"
    zip="$name-source.zip"
    mv "$work/source.zip" "$work/result/$zip"
else
    zip="$name-$build-universal.zip"
    codesign --force --sign "$identity" --options runtime --timestamp "$app"
    verify_identity "$app"

    # The temporary upload is never a release artifact. Staple the app, then repackage.
    ditto -c -k --keepParent "$app" "$work/submission.zip"
    echo 'Submitting the signed build to Apple for notarization.'
    result=0
    xcrun notarytool submit "$work/submission.zip" --keychain-profile "$profile" \
        --wait --output-format plist > "$work/response.plist" || result=$?
    request=$(plutil -extract id raw "$work/response.plist") || fail 'No submission ID was returned.'
    printf 'Review the Apple notary log for submission %s.\n' "$request"
    [[ "$result" == 0 && "$(plutil -extract status raw "$work/response.plist")" == Accepted ]] || fail 'Apple did not accept this build.'
    xcrun stapler staple "$app"
    ditto -c -k --keepParent "$app" "$work/result/$zip"
    ditto -x -k "$work/result/$zip" "$work/verify"
    unpacked="$work/verify/Tuckbar.app"
    verify_identity "$unpacked"
    xcrun stapler validate "$unpacked"
    syspolicy_check distribution "$unpacked"
fi

(
    cd "$work/result"
    shasum -a 256 "$zip" > "$zip.sha256"
    shasum -a 256 -c "$zip.sha256"
    printf 'Tag %s\nCommit %s\nBundle %s\nBuild %s\n' "$tag" "$commit" "$identifier" "$build" > REVISION.txt
    printf 'Architectures arm64 x86_64\nMinimum macOS %s\n' "$minimum" >> REVISION.txt
)
mv "$work/result" "$destination"
printf 'Verified %s/%s\n' "$destination" "$zip"
