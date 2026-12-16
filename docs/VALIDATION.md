# Tuckbar 1.3 validation record

**Candidate 1.3, build 4 · 16 December 2026**

These checks cover an earlier release on Apple silicon running macOS 27.2.1. See [compatibility](COMPATIBILITY.md) for the current version.

## Running applications

Real menu bar buttons supplied some static artwork and numeric badge data. The tests also verified pinning, automatic restoration and the exclusion of live iStat meters. The original state returned after the checks. Live ChatGPT blue-dot and WeChat red-dot transitions remain unverified. Use **Keep in Menu Bar** for apps where the original indicator matters.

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

The signed download and upgrade procedure requires two builds signed by the same Developer ID team and another supported Mac. Signing for distribution, Apple notarization, installation of a downloaded build and preservation of Accessibility access across an upgrade remain unverified.
