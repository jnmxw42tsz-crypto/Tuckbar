# Tuckbar 1.3 validation record

**Candidate 1.3, build 4 · 16 December 2026**

Apple silicon, macOS 27.2.1 (26B131), one physical display, Swift 6.2 and the macOS 26.0 SDK.

**The second row has not yet been verified against a real ChatGPT blue-dot or WeChat red-dot notification.** For applications whose original indicators matter, use **Keep in Menu Bar**. A successful test with a helper establishes how Tuckbar responds to a given signal. Each third-party app decides which signals it makes available.

## Running applications

The [Native checks](../Tests/Integration/README.md#optional-checks-with-running-apps) inspected existing controls without opening conversations or sending actions to those apps. Counts below refer to menu bar buttons. The report omits message counts, screenshots and individual meter readings.

| App and version | What happened on this Mac | Still open |
| --- | --- | --- |
| ChatGPT.app 26.1212.32238, `com.openai.codex` | One button before filtering. With the second row open and reopened, Tuckbar showed the bundled symbol. No verified live image or explicit blue label was available in the observed idle state. | Observe appearance and clearing, including after relaunch. The separate `com.openai.chat` client was unavailable. |
| WeChat 4.1.5, `com.tencent.xinWeChat` | One button before filtering. The app supplied a static symbol and no verified live image or explicit red label in the observed idle state. Reopening the row did not invent a dot. | Observe a real dot-only cycle and a separately confirmed number changing and clearing. |
| iStat Menus 6.71, `com.bjango.istatmenus.status` | Three native slots at every tested stage. Across ten filtered samples, three stable controls advertised actions. One sample lacked direct links and was excluded from title comparisons. At least one accessible title changed. The controller excluded iStat from the row. | The meters exposed no comparable value or value-description fields. No real iStat popup was opened. The agent process had no native buttons to test. |

A separate check confirmed that the installed ChatGPT and WeChat bundles both supplied valid static symbols to the production loader.

The combined pin shortcut took each chat app through **one original button → hidden → one pinned button → hidden → one restored button**. Pinned apps contributed nothing to either the row or tray total. The original visibility returned after the check. An additional 12-minute observation of available menu and Dock metadata produced 281 samples with no verified dot transition. An idle reading cannot establish how a future notification will be represented.

## Checks with controlled inputs

The [integration suites](../Tests/Integration/README.md) exercised Tuckbar’s controller, drawer and visibility code with separately running version 1.0 helper apps. These use temporary preferences. The test row ignores input and is transparent. Its controls can be inspected and activated by the test itself. Native test menus may be visible.

| Area | Result |
| --- | --- |
| Live icons | Matched the original host control to the exact control supplied by the helper. Its image changed from clear to blue to red to clear while hidden. Both an indexed image array and a single data value worked. In one optimized run, 161 valid host samples showed zero helper slots after filtering. |
| Image loss and reset | Two buttons from one helper and a late button from a second stayed independent. Removing an image, exposing competing sources, disabling the option or exiting the owner restored the fallback. Reopening and relaunching retrieved current images. |
| Press and secondary menu | The native and drawer menu and popover each opened once. A secondary menu received only the secondary action. Refusal produced one hint and no primary action. A menu held open for about 2.8 seconds never retriggered. In one optimized run both helpers stayed hidden in 191 complete samples over all five actions. |
| Registration and removal | An immediate button, a first button delayed by 12 seconds, and a second button from an already hidden app appeared once each. A removal required two consistent reads. The surviving handle stayed fixed and the returning control appeared once. The same cycle passed after pinning and unpinning. |
| Crowded bar | Two test apps initially shared a collapsed rectangle without a usable host control. The click test now requires separate real controls at both ends of the test. In a separate crowded-bar run, Tuckbar recovered a verified owner control from a registered placeholder and dispatched one action. It never clicks an overlapping rectangle. |
| Native exceptions | Both fixture buttons stayed independently actionable when pinned. The controller restored saved preferences, handled pause and resume, recovered after the owner relaunched and allowed unpinning from the all-pinned options menu. |
| Absent native button | A running helper supplied a control without a native slot. Two checks confirmed the missing slot. The pin menu provided a localized warning. Unpinning while paused recovered one control and one action on resume. |

The click checks use AppKit button actions and a secondary mouse event. They sample the host before, during and after interaction. They cannot exclude a flash shorter than the sampling interval. A helper that exposes neither a usable slot nor an unambiguous control cannot establish a click target.

## Automated and release checks

- `bash test.sh` passed 4,165 assertions across geometry, grouping, discovery, badge policy and state, direct actions, the tray symbol, static symbols, status images and row artwork. Separate checks covered 26 drawer badge updates and 19 status transitions.
- Synthetic sequences covered duplicate buttons, colored dots with zero numeric contribution, explicit counts, the `99+` cap, stale replies from old processes, disappearing metadata and a changed number label before the pixels redraw. An explicit clear blocks a conflicting alternate source.
- `bash build.sh` produced an arm64 app with a verified local signature and the MIT notice. The [release checks](RELEASING.md) exercise local archive handling and simulate the external distribution tools. The local app uses an ad hoc signature.

## Before wider distribution

Follow the [manual checks](../CONTRIBUTING.md#check-the-affected-behavior) for actual notification cycles and a supervised iStat click. Physical display switching and disconnection remain untested. Automated geometry cases include shifted display origins and changing available space.

The signed download and upgrade procedure requires two builds signed by the same Developer ID team and another supported Mac. Signing for distribution, Apple notarization, installation of a downloaded build and preservation of Accessibility access across an upgrade remain unverified. Until those checks are complete, the prepared package contains source only.
