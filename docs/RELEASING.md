# Releasing Tuckbar

**1.4 build 5** targets macOS 12.0 and later. Use a Mac with Git and recent Xcode Command Line Tools that can build both `arm64` and `x86_64`. The app and test fixtures declare the same minimum. Test helpers run on the build Mac’s architecture.

**Current release scope is source only.** The [MIT license](../LICENSE) covers Tuckbar’s code, original artwork and packaged app. Keep the copyright and permission notice with each copy. The build includes it in `Contents/Resources/LICENSE`. Local builds use an ad hoc signature. Publishing a GitHub release is a separate manual step.

## Prepare the source ZIP

1. Review the files being released, including artwork and test fixtures. Set `CFBundleShortVersionString` to the release version and increment `CFBundleVersion` in [Info.plist](../Resources/Info.plist). Keep the bundle identifier `local.tuckbar.MenuDrawer` stable.
2. Commit the reviewed changes and create a tag named `v` followed by the exact version. Use a fresh checkout of that tag with no local changes or untracked files. Never move an existing release tag.
3. From the checkout root, run the following commands.

```sh
tag="v$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
git show --no-patch --oneline "$tag"
bash Tools/release.sh source "$tag"
(
  cd "build/releases/Tuckbar-$tag-source"
  shasum -a 256 -c "Tuckbar-$tag-source.zip.sha256"
  cat REVISION.txt
)
```

The [release script](../Tools/release.sh) checks the tag against HEAD, exports the commit with Git and extracts the ZIP. It runs `bash test.sh` and `bash build.sh` on those extracted files. It also compresses and extracts the local app in a temporary directory without launching it. Both copies must pass signature, architecture, metadata and license checks. The source ZIP contains only the tracked project files. The temporary app is discarded.

Keep the ZIP, its SHA-256 file and `REVISION.txt` together. Confirm the recorded commit, build number, architectures and minimum macOS version match the release. For a repeatability check, generate the ZIP again in another clean checkout of the same commit with the same Git version and compare the two files with `cmp`. Existing output directories are never intentionally replaced.

For a quick offline check of the release scripts, run `bash Tests/ReleaseTests.sh`. It creates a private Git fixture, signs a tiny local test executable ad hoc and simulates the distribution tools. A passing test provides no evidence of Apple acceptance.

## Check compatibility before announcing support

Build the extracted source with `bash build.sh`, then run `bash Tests/Compatibility.sh build/Tuckbar.app`. The diagnostic checks both signatures and deployment targets and reports the mode selected on this Mac. Record native and Rosetta results separately in the [compatibility matrix](COMPATIBILITY.md). A Rosetta pass cannot establish native Intel or older macOS behavior.

- On macOS 12 through 26, expect `classic`. On an M2 Mac running Tahoe 26.3.1, test automatic and manual divider placement, then pin an icon inside the group. Check that the tray, pinned apps, system controls and meters remain accessible. If the layout cannot be verified, Tuckbar should keep or restore the originals.
- On macOS 27 or later, expect `hosted` when the [private interface](../Sources/MenuVisibility.m) is available. Otherwise the diagnostic reports `LIMITED` and exits with status 2. In `mirror` mode, confirm the originals stay visible.

On each test Mac, [open a menu and popover, pause grouping and quit](../CONTRIBUTING.md#check-the-affected-behavior). Record any skipped desktop checks as pending. Keep the [1.3 results](VALIDATION.md) separate.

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

A consistent identity helps identify updates, but permission continuity needs a live check. Keep the public release source-only until the maintainer reviews these results.
