# Releasing Tuckbar

Tuckbar 1.4.2 (build 8) is a **GitHub pre-release** with a universal app ZIP and its SHA-256 checksum. Both README files also link to the source archive for the same tag. The app uses an ad hoc signature and has no Developer ID signature or Apple notarization. Explain this in the release notes because macOS may block the download.

## Check the tag and source

1. Review the files intended for publication, including the [MIT license](../LICENSE), artwork and test fixtures. Keep private test records and signing material out of the commit.
2. Check the version and build in [Info.plist](../Resources/Info.plist). Keep the bundle identifier stable and increment the build number for a revised binary. The [build 7 desktop checks](COMPATIBILITY.md#tuckbar-142-build-7) apply only to that build.
3. Tag the reviewed commit `v1.4.2`. Use a clean checkout of that tag on a Mac with Git and recent Xcode Command Line Tools. Keep published tags fixed.

Run the following from the checkout root.

```sh
(
  set -eu
  tag=v1.4.2
  bash Tools/release.sh source "$tag"
  cd "build/releases/Tuckbar-$tag-source"
  shasum -a 256 -c "Tuckbar-$tag-source.zip.sha256"
  cat REVISION.txt
)
```

The [release script](../Tools/release.sh) checks the tag against the current commit, exports the source and runs the tests and build on the extracted files. It checks a temporary app archive and discards that app. Compare the recorded commit, version, build and deployment target with the candidate.

## Package the ad hoc app

Use the verified source ZIP from the preceding step. Start from the same checkout root. The commands create a fresh output folder and leave the installed app untouched.

```sh
(
  set -eu
  name=Tuckbar-v1.4.2
  zip=Tuckbar-1.4.2-macOS-universal.zip
  cd build/releases
  mkdir "$name-adhoc"
  ditto -x -k "$name-source/$name-source.zip" "$name-adhoc"
  cd "$name-adhoc/$name"
  bash build.sh
  ditto -c -k --norsrc --keepParent build/Tuckbar.app "../$zip"
  ditto -x -k "../$zip" ../verify
  diff -qr build/Tuckbar.app ../verify/Tuckbar.app
  cmp LICENSE ../verify/Tuckbar.app/Contents/Resources/LICENSE
  bash Tools/verify-universal.sh ../verify/Tuckbar.app
  cd ..
  shasum -a 256 "$zip" > "$zip.sha256"
  shasum -a 256 -c "$zip.sha256"
)
```

The [bundle check](../Tools/verify-universal.sh) verifies the signatures and deployment targets of both `arm64` and `x86_64` and checks for known screen capture references. The separate `binary` mode of the release script submits a Developer ID build to Apple. The ad hoc procedure above runs locally.

## Verify and publish

- Run the [compatibility check](COMPATIBILITY.md#check-another-build) against the app extracted from the final ZIP. Repeat the affected desktop checks on that build. Record native and Rosetta results separately.
- Test an upgrade with the previous version closed. Confirm the new copy opens, preferences survive and the original icons return on quit. If macOS requests access again, follow the [permission troubleshooting steps](../README.md#troubleshooting).
- Create a GitHub pre-release for the reviewed tag. Attach only `Tuckbar-1.4.2-macOS-universal.zip` and `Tuckbar-1.4.2-macOS-universal.zip.sha256`. Describe the supported modes and any untested cases. Check both README files against the asset names and tag.
- After publication, download both assets into a fresh folder and verify the checksum there. Compare the downloaded ZIP with the reviewed copy. Check the tag’s source archive separately. A successful checksum check leaves first launch from a browser download to be tested.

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

## Prepare a signed candidate

Only proceed when the maintainer has authorized distribution and submission to Apple.

- Check the tagged `LICENSE` and review any third-party notices needed for new dependencies or artwork.
- Commit the public ten-character Developer Team ID on its own line in `Tools/ReleaseTeamID`. Keep the same team and bundle identifier for upgrades. Make these changes before tagging.
- On the signing Mac, select the full Developer ID Application identity for that team and an existing `notarytool` Keychain profile. Set `TUCKBAR_SIGN_ID` to the full identity name, including the team in parentheses. Set `TUCKBAR_NOTARY_PROFILE` to the profile name. Keep all signing material and account credentials outside the repository.
- Run the source procedure above. Check that `notarytool`, `stapler` and `syspolicy_check` are available.

**The next command uses the signing identity and uploads a signed ZIP to Apple.** Run it only on a trusted checkout after reviewing the tagged build scripts.

```sh
bash Tools/release.sh binary "$tag" --submit-to-apple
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
| Check recovery | If prompted again, confirm the installed copy and follow the [permission troubleshooting steps](../README.md#troubleshooting). Confirm grouping resumes. If access persisted, record that outcome. | Pending |
| Check compatibility | Complete the [manual functional checks](../CONTRIBUTING.md#check-the-affected-behavior) on the upgraded build. Record any unsupported cases. | Pending |
