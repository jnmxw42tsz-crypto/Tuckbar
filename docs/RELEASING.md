# Releasing Tuckbar

The **1.4.4 pre-release (build 22)** includes Apple silicon and universal app ZIPs, a source ZIP from the tag and a SHA-256 file for each archive. Both apps use ad hoc signatures. State in the release notes that macOS may block the first launch because the apps lack Developer ID signing and Apple notarization.

## Check the tag and source

1. Review the files intended for publication, including the [MIT license](../LICENSE), artwork and test fixtures. Keep private test records and signing material out of the commit.
2. Check the version and build in [Info.plist](../Resources/Info.plist). Keep the bundle identifier stable and increment the build number for a revised binary. Record [build 22 checks](COMPATIBILITY.md#tuckbar-144-build-22) separately from earlier builds.
3. Tag the reviewed commit `v1.4.4-build22`. For a new build of an existing version, append `-buildN` to the version tag, with `N` equal to `CFBundleVersion`. Use a clean checkout of that tag on a Mac with Git and recent Xcode Command Line Tools. Keep published tags fixed.

Run the following from the checkout root.

```sh
(
  set -eu
  tag=v1.4.4-build22
  bash Tools/release.sh source "$tag"
  cd "build/releases/Tuckbar-$tag-source"
  shasum -a 256 -c "Tuckbar-$tag-source.zip.sha256"
  cat REVISION.txt
)
```

The [release script](../Tools/release.sh) checks the tag against the current commit, exports the source and runs the tests and build on the extracted files. It checks a temporary app archive and discards that app. Compare the recorded commit, version, build and deployment target with the candidate.

## Package the ad hoc apps

Use the verified source ZIP from the preceding step. Start in the checkout root. The following commands create a fresh output directory and leave the installed app alone. Run them in Bash.

```bash
(
  set -euo pipefail
  name=Tuckbar-v1.4.4-build22
  cd build/releases
  mkdir "$name-adhoc"
  ditto -x -k "$name-source/$name-source.zip" "$name-adhoc"
  cd "$name-adhoc/$name"
  for arch in arm64 universal
  do
    zip="Tuckbar-1.4.4-build22-macOS-$arch.zip"
    if [ "$arch" = arm64 ]; then
      bash build.sh --arm64-only
      app=build/arm64/Tuckbar.app
    else
      bash build.sh
      app=build/Tuckbar.app
    fi
    ditto -c -k --norsrc --keepParent "$app" "../$zip"
    ditto -x -k "../$zip" "../verify-$arch"
    extracted="../verify-$arch/Tuckbar.app"
    diff -qr "$app" "$extracted"
    cmp LICENSE "$extracted/Contents/Resources/LICENSE"
    if [ "$arch" = arm64 ]; then
      bash Tools/verify-universal.sh "$extracted" --arm64-only
    else
      bash Tools/verify-universal.sh "$extracted"
    fi
    (cd .. && shasum -a 256 "$zip" > "$zip.sha256" && shasum -a 256 -c "$zip.sha256")
  done
)
```

The [bundle check](../Tools/verify-universal.sh) verifies signatures and deployment targets for the requested architectures and checks for known screen capture references. The ad hoc procedure runs locally. The separate `binary` mode of the release script submits a Developer ID build to Apple.

## Verify and publish

- Run the [compatibility check](COMPATIBILITY.md#check-another-build) against the app extracted from the final ZIP. Repeat the affected desktop checks on that build. Record native results and any skipped checks. Rosetta is an optional developer check only on macOS 27 or earlier. Do not require a translated run for Apple silicon releases.
- Quit the previous version before replacing it in Applications. Confirm the new copy opens, preferences survive and the original icons return on quit. If macOS prompts again, [renew Accessibility access](GUIDE.md#troubleshooting) for the installed copy and record the result.
- Create a GitHub pre-release for the reviewed tag. Attach `Tuckbar-1.4.4-build22-macOS-arm64.zip`, `Tuckbar-1.4.4-build22-macOS-universal.zip` and `Tuckbar-v1.4.4-build22-source.zip` plus each matching `.sha256` file. Each checksum must use just the adjacent ZIP filename. Describe the supported modes and any untested cases. Check both README files against the asset names and tag.
- After publication, download all six files into a fresh folder and verify the three checksums there. Compare the downloaded ZIPs with the reviewed copies and the source tree with the tag. A successful checksum check leaves first launch from a browser download to be tested.

## Compare two builds on one Mac

Build two revisions in separate folders with `bash build.sh`. Set `previous` and `candidate` to the paths of the two resulting app bundles. These read-only checks leave the installed app and its permissions alone.

```sh
for app in "$previous" "$candidate"
do
  codesign --verify --all-architectures --strict --verbose=2 "$app"
  codesign -dr - "$app"
  plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist"
  plutil -extract CFBundleVersion raw "$app/Contents/Info.plist"
done
```

Both signatures should verify. The bundle identifier should stay the same and the build number should increase. An ad hoc signature can identify each build by a different code hash. A matching bundle identifier alone cannot establish whether macOS will retain Accessibility access.

## Prepare a Developer ID candidate

This separate procedure is for a future release with Developer ID signing. Only proceed when the maintainer has authorized distribution and submission to Apple.

- Check the tagged `LICENSE` and review any third-party notices needed for new dependencies or artwork.
- Commit the public ten-character Developer Team ID on its own line in `Tools/ReleaseTeamID`. Keep the same team and bundle identifier for upgrades. Make these changes before tagging.
- On the signing Mac, select the full Developer ID Application identity for that team and an existing `notarytool` Keychain profile. Set `TUCKBAR_SIGN_ID` to the full identity name, including the team in parentheses. Set `TUCKBAR_NOTARY_PROFILE` to the profile name. Keep all signing material and account credentials outside the repository.
- Set `tag` to the approved release tag and use it in the source procedure above. Check that `notarytool`, `stapler` and `syspolicy_check` are available.

**The next command uses the signing identity and uploads a signed ZIP to Apple.** Run it only on a trusted checkout after reviewing the tagged build scripts.

```sh
bash Tools/release.sh binary "${tag:?Set tag to the approved Developer ID release tag}" --submit-to-apple
```

The script verifies the signing identity, team, hardened runtime and secure timestamp for each architecture, then waits for an accepted notarization result. It staples the ticket to the app, rebuilds the ZIP, extracts that final archive and verifies both signatures, the ticket and distribution policy. It calculates SHA-256 over the final ZIP. Signed builds include a timestamp and may differ between runs.

Set `submission_id` to the ID printed by the script and review the notary log for warnings. Keep the log private. A missing ticket, rejected submission or failed verification stops the release. Review any failed submission before retrying.

```sh
xcrun notarytool log "$submission_id" --keychain-profile "$TUCKBAR_NOTARY_PROFILE"
(
  cd "build/releases/Tuckbar-$tag-binary"
  shasum -a 256 -c ./*.sha256
  cat REVISION.txt
)
```

See Apple’s guides to [distribution signing](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac), [notarization and stapling](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) and [testing downloaded packages](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution).

## Check the download and upgrade on a second Mac

Use two approved signed candidates with increasing build numbers, the same team, and the same bundle identifier. On a separate supported Mac, download both archives through a browser from a private test location. Keep the ZIPs and checksum files. Copy this record into the release notes for the test run and replace each pending result with the observed outcome.

- Test date and macOS version — ___
- Previous tag and build → candidate tag and build — ___
- Prompts seen on first launch and after upgrade — ___
- Recovery steps needed and remaining blockers — ___

| Check | Expected result | Result |
| --- | --- | --- |
| Verify both downloads | Run `shasum -a 256 -c` with each matching checksum file. Each reports `OK`. | Pending |
| Install the first build | Extract the app, move it to Applications and open it normally. macOS accepts the download. | Pending |
| Grant Accessibility access | Review the request, enable Tuckbar and confirm a row button opens once. Quit and confirm hidden icons return. If no group was hidden, record the mode and check that the originals stayed visible. | Pending |
| Upgrade in place | Replace the closed app with the second build at the same path. Reopen it and record whether macOS asks for access again. | Pending |
| Check recovery | If prompted again, renew Accessibility access for the installed copy and confirm grouping resumes. If access persisted, record that outcome. | Pending |
| Check compatibility | Complete the [manual functional checks](../CONTRIBUTING.md#check-the-affected-behavior) on the upgraded build. Record any unsupported cases. | Pending |
