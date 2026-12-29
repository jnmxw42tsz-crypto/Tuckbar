#!/bin/bash
# Local release tests use an isolated miniature repository and no Apple account.
set -euo pipefail
umask 077
unset CDPATH TUCKBAR_SIGN_ID TUCKBAR_NOTARY_PROFILE TEST_BAD_TEAM_ARCH TEST_STATUS TEST_BAD_TICKET
unset TEST_OMIT_ARCH TEST_WRONG_MINIMUM_ARCH TEST_STRIP_EXECUTE TEST_CAPTURE_REFERENCE
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")/.."
root=$PWD
minimum=$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)
[[ "$minimum" == 12.0 && "$(plutil -extract LSMinimumSystemVersion raw Tests/Fixtures/Info.plist)" == "$minimum" ]] ||
    { echo 'Tuckbar and the QA fixtures must both declare macOS 12.0.' >&2; exit 1; }
build_number=$(plutil -extract CFBundleVersion raw Resources/Info.plist)
work=$(mktemp -d "${TMPDIR:-/tmp}/tuckbar-release.XXXXXXXX")
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
# Discard inherited repository paths, author details and command-line config.
# The fixture has no hooks, signing helpers, remotes or permitted transports.
for key in "${!GIT_@}"; do unset "$key"; done
export HOME="$work/home" TMPDIR="$work/tmp/" XDG_CONFIG_HOME="$work/config"
export CLANG_MODULE_CACHE_PATH="$work/cache" GIT_CEILING_DIRECTORIES="$work"
export GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=
mkdir -p "$HOME" "$TMPDIR" "$XDG_CONFIG_HOME" "$work/empty-template"
mkdir -p "$work/Example project/Tools" "$work/Example project/Resources" "$work/bin"
cd "$work/Example project"
git init -q --template="$work/empty-template"
[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]]
cp "$root/Tools/release.sh" Tools/
cp "$root/Resources/Info.plist" Resources/
echo '/build/' > .gitignore
echo 'test -f Resources/Info.plist && test ! -e .git && test ! -e build' > test.sh
cat > build.sh <<'BUILD'
set -eu
contents="$1/Tuckbar.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Resources/Info.plist "$contents"
cp LICENSE "$contents/Resources/"
echo 'int main(void) { return 0; }' > "$1/main.c"
if [[ -n "${TEST_CAPTURE_REFERENCE:-}" ]]; then
    echo 'const char *unexpected = "CGRequestScreenCaptureAccess";' >> "$1/main.c"
fi
minimum=$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)
slices=()
for arch in arm64 x86_64; do
    [[ "$arch" != "${TEST_OMIT_ARCH:-}" ]] || continue
    target=$minimum
    if [[ "$arch" == "${TEST_WRONG_MINIMUM_ARCH:-}" ]]; then target=13.0; fi
    /usr/bin/clang -arch "$arch" -mmacosx-version-min="$target" "$1/main.c" -o "$1/$arch"
    slices+=("$1/$arch")
done
if [[ ${#slices[@]} == 1 ]]; then
    cp "${slices[0]}" "$contents/MacOS/Tuckbar"
else
    lipo -create "${slices[@]}" -output "$contents/MacOS/Tuckbar"
fi
/usr/bin/codesign --force --sign - "$1/Tuckbar.app"
BUILD

revision=0
snapshot() {
    revision=$((revision+1))
    tag="v0.$revision${1:-}"
    plutil -replace CFBundleShortVersionString -string "${tag#v}" Resources/Info.plist
    git add .
    git -c user.name=Fixture -c user.email=test@example.invalid commit --no-gpg-sign -qm "$tag"
    git tag --no-sign "$tag"
    output="build/releases/Tuckbar-$tag"
}
run_release() {
    bash Tools/release.sh "$@" > "$work/log" 2>&1
}
reject() {
    local reason=$1
    shift
    if run_release "$@" || ! grep -Fq "$reason" "$work/log"; then
        cat "$work/log" >&2
        echo "Expected a refusal mentioning $reason." >&2
        exit 1
    fi
}
accept() {
    run_release "$@" || { cat "$work/log" >&2; exit 1; }
    (cd "$output-$1" && shasum -a 256 -c ./*.sha256 >/dev/null)
    grep -Fxq "Commit $(git rev-parse HEAD)" "$output-$1/REVISION.txt"
    grep -Fxq 'Architectures arm64 x86_64' "$output-$1/REVISION.txt"
    grep -Fxq "Minimum macOS $minimum" "$output-$1/REVISION.txt"
}

# Replace every distribution tool before exercising the opt-in path. The fake
# ticket only proves the final ZIP was recreated after stapling.
cat > "$work/bin/codesign" <<'SIGN'
#!/bin/bash
set -eu
case "$1" in
    --force)
        [[ "$2 $3 $4 $5 $6" == "--sign $TUCKBAR_SIGN_ID --options runtime --timestamp" ]]
        /usr/bin/codesign --force --sign - "$7" ;;
    --display)
        [[ "$3" == --arch && ( "$4" == arm64 || "$4" == x86_64 ) ]]
        echo "Authority=$TUCKBAR_SIGN_ID"
        if [[ "$4" == "${TEST_BAD_TEAM_ARCH:-}" ]]; then echo TeamIdentifier=1111111111
        else echo TeamIdentifier=0000000000; fi
        echo 'Identifier=local.tuckbar.MenuDrawer'
        echo 'Timestamp=test-only'
        echo 'CodeDirectory flags=0x10000(runtime)' ;;
    --verify) /usr/bin/codesign "$@" ;;
    *) exit 1 ;;
esac
SIGN
cat > "$work/bin/xcrun" <<'NOTARY'
#!/bin/bash
set -eu
case "$1 $2" in
    '--find notarytool'|'--find stapler') exit 0 ;;
    'notarytool submit')
        [[ -s "$3" && "$4 $5 $6 $7 $8" == '--keychain-profile fixture --wait --output-format plist' ]]
        printf '{"id":"test-only","status":"%s"}\n' "${TEST_STATUS:-Accepted}" ;;
    'stapler staple')
        touch "$3/Contents/Resources/test-ticket"
        /usr/bin/codesign --force --sign - "$3"
        # Only the re-extracted release bundle can catch this late change.
        if [[ -n "${TEST_STRIP_EXECUTE:-}" ]]; then chmod a-x "$3/Contents/MacOS/Tuckbar"; fi ;;
    'stapler validate')
        [[ -f "$3/Contents/Resources/test-ticket" ]] || exit 1
        [[ -z "${TEST_BAD_TICKET:-}" ]] || { echo 'Bad test ticket' >&2; exit 1; } ;;
    *) exit 1 ;;
esac
NOTARY
cat > "$work/bin/syspolicy_check" <<'POLICY'
#!/bin/bash
[[ "$1" == distribution && "$2" == */verify/Tuckbar.app && -s "$2/Contents/Resources/LICENSE" ]]
POLICY
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"
for tool in codesign xcrun syspolicy_check; do
    [[ "$(command -v "$tool")" == "$work/bin/$tool" ]]
done

snapshot
reject 'Usage' binary "$tag"
for suffix in -build -build0 -build01 -build-1 -build1x -build1-build2; do
    reject 'Usage' source "$tag$suffix"
done
reject 'Missing tag' source v99.99
git tag --no-sign v99.98
reject 'Tag and app version differ' source v99.98
touch untracked
reject 'local changes' source "$tag"
mv untracked "$work/"
reject 'LICENSE' source "$tag"
reject 'LICENSE' binary "$tag" --submit-to-apple
echo 'Test fixture only' > LICENSE
snapshot
reject 'Include Tools/verify-universal.sh' source "$tag"
cp "$root/Tools/verify-universal.sh" Tools/
snapshot .1

# A new build of the same version can have its own tag and source archive.
(
    wrong="$tag-build${build_number}0"
    git tag --no-sign "$wrong"
    reject 'Tag and app build differ' source "$wrong"
    tag="$tag-build$build_number"
    git tag --no-sign "$tag"
    output="build/releases/Tuckbar-$tag"
    accept source "$tag"
    grep -Fxq "Tag $tag" "$output-source/REVISION.txt"
    [[ -s "$output-source/Tuckbar-$tag-source.zip" ]]
)

# Exercise the actual verifier on signed Mach-O fixtures without starting
# either slice. Opting into an arm64 build must not relax the release default.
check_verifier() {
    local expected=$1 reason=$2 status=0
    shift 2
    bash Tools/verify-universal.sh "$@" > "$work/verification" 2>&1 || status=$?
    if [[ $status != "$expected" ]] || ! grep -Fq -- "$reason" "$work/verification"; then
        cat "$work/verification" >&2
        echo "Expected verifier status $expected mentioning '$reason' for $*, got $status." >&2
        exit 1
    fi
}
universal="$work/Universal app/Tuckbar.app"
arm="$work/Arm app/Tuckbar.app"
intel="$work/Intel app/Tuckbar.app"
bash build.sh "${universal%/*}"
TEST_OMIT_ARCH=x86_64 bash build.sh "${arm%/*}"
TEST_OMIT_ARCH=arm64 bash build.sh "${intel%/*}"
check_verifier 0 'arm64 x86_64' "$universal"
check_verifier 0 'arm64' "$arm" --arm64-only
check_verifier 1 'Expected a universal executable' "$arm"
check_verifier 1 'Expected a universal executable' "$intel"
check_verifier 1 'Expected an arm64-only executable' "$intel" --arm64-only
check_verifier 1 'Expected an arm64-only executable' "$universal" --arm64-only
check_verifier 64 'Usage'
check_verifier 64 'Usage' ''
check_verifier 64 'Usage' --arm64-only
check_verifier 64 'Usage' --unknown
check_verifier 64 'Usage' "$universal" --unknown
check_verifier 64 'Usage' "$arm" --arm64-only --arm64-only

# Local signing seals resources too. Catch a verifier that only checks CPU
# type or bypasses the common signature and privacy checks for thin apps.
echo 'changed after signing' >> "$arm/Contents/Resources/LICENSE"
if bash Tools/verify-universal.sh "$arm" --arm64-only > "$work/verification" 2>&1; then
    echo 'An arm64-only app with a modified sealed resource passed verification.' >&2
    exit 1
fi
TEST_OMIT_ARCH=x86_64 TEST_WRONG_MINIMUM_ARCH=arm64 bash build.sh "$work/Wrong target"
check_verifier 1 "Expected arm64 deployment target MACOS $minimum" "$work/Wrong target/Tuckbar.app" --arm64-only
TEST_OMIT_ARCH=x86_64 TEST_CAPTURE_REFERENCE=1 bash build.sh "$work/Capture reference"
check_verifier 1 'Unexpected screen capture reference' "$work/Capture reference/Tuckbar.app" --arm64-only
echo 'Universal and arm64-only bundle checks passed without launching the fixtures.'

mkdir -p build
touch build/ignored
for arch in arm64 x86_64; do
    TEST_OMIT_ARCH=$arch reject 'Expected a universal executable' source "$tag"
    TEST_WRONG_MINIMUM_ARCH=$arch reject "Expected $arch deployment target MACOS $minimum" source "$tag"
done
TEST_CAPTURE_REFERENCE=1 reject 'Unexpected screen capture reference' source "$tag"
accept source "$tag"
reject 'Output already exists' source "$tag"
mv "$output-source" "$work/first"
accept source "$tag"
cmp "$work/first/Tuckbar-$tag-source.zip" "$output-source/Tuckbar-$tag-source.zip"
reject 'Check out' source v0.1
reject 'ReleaseTeamID' binary "$tag" --submit-to-apple
echo '0000000000' > Tools/ReleaseTeamID
snapshot
reject 'Developer ID Application identity' binary "$tag" --submit-to-apple
export TUCKBAR_SIGN_ID='Developer ID Application: Test Fixture (0000000000)'
reject 'profile name' binary "$tag" --submit-to-apple
export TUCKBAR_NOTARY_PROFILE=fixture
for arch in arm64 x86_64; do
    TEST_BAD_TEAM_ARCH=$arch reject "Unexpected distribution signature for $arch" binary "$tag" --submit-to-apple
done
TEST_STATUS=Invalid reject 'did not accept' binary "$tag" --submit-to-apple
TEST_STRIP_EXECUTE=1 reject 'Missing Tuckbar executable or execute permission' binary "$tag" --submit-to-apple
TEST_BAD_TICKET=1 reject 'Bad test ticket' binary "$tag" --submit-to-apple
[[ ! -e "$output-binary" ]]
accept binary "$tag" --submit-to-apple
[[ -s "$output-binary/Tuckbar-$tag-$build_number-universal.zip" ]]
touch accidental.p12
snapshot
reject 'Unexpected tracked file' source "$tag"
mv accidental.p12 "$work/"
plutil -replace CFBundleIdentifier -string example.unrelated Resources/Info.plist
snapshot
reject 'Wrong bundle identifier' source "$tag"
echo 'Release checks passed with local signing and simulated distribution tools.'
