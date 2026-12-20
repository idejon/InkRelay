# Proposed 1.0 release checklist

A reliable meeting should survive a Mac save, a Manta edit and a return trip through Partner. Use disposable notebooks and keep independent backups outside the sync folder. Record the app commit, macOS version, Partner version, firmware, file format and result for each run. Keep personal notes out of issues and CI.

## Verify on a physical Manta

Only the single-line replacement has completed a documented device round trip. Repeat the following on the release candidate. Wait for sync to finish after each handoff.

- [ ] Create a meeting on the Mac with a heading, a wrapped paragraph, nested bullets, a numbered list and accented text. On the tablet, check the displayed text, edit the middle of a list, add ink and sync back. Reopen and edit again on the Mac. Check line breaks, word order and text placement in both viewing and editing modes.
- [ ] Start on the tablet with handwriting and a text block. Move, resize and edit the text on the Mac. Verify untouched strokes remain individually erasable on the Manta. Check for hidden or duplicate text after reopening.
- [ ] Change one of two pages sharing a ruled background. Insert a calendar page and delete a middle page. Confirm order, thumbnails, headings, links and backgrounds on both devices. Check that the other ruled page and the tablet template library stayed unchanged.
- [ ] Test automatic saves and manual saves. Confirm one logical notebook remains in Partner. Verify an exported copy can be edited separately. Keep unverified write operations experimental or disabled if any round trip loses content.
- [ ] Continue a numbered list across three pages, with a handwritten page after it. Check numbering, wrapping, page order, backgrounds and independently erasable strokes on the Manta. Edit the second page there, sync back and resume typing on the Mac.

## Automated coverage

- [x] Compare 120 autosaves on page 50 with a single final edit. Verify text, pixels, size and backup count.
- [x] Recover an untitled meeting, a formatted draft and an overflowing block into separate documents. Retain the warning for flattened ink.
- [x] Verify a failed backup leaves the source intact. Detect a same-timestamp file replacement with an unsaved draft.
- [x] Find live typed text across pages, skip retired entries and verify selection after a Unicode match.
- [x] Check automatic continuation, keyboard focus after Return, Unicode line breaks, numbering after repeated saves, opt-out, undo, redo and draft recovery.
- [x] Verify an in-place update with unchanged size and modification time on reactivation, both with and without a local edit.

## Protect the user's work

- [ ] Force quit the packaged app during typing and at multiple stages of a save. Recover an untitled meeting, then verify discard clears its local draft.
- [ ] Review backup previews and restored copies with a large notebook. Exercise disk-full, read-only, interrupted writes and backup failures. Confirm there is always a readable original or verified backup.
- [ ] Simulate a Partner update during an edit, including an identical modification timestamp. Keep both versions recoverable. Test offline edits on two devices and a delayed upload after reconnecting. Explain the limits of local conflict detection.
- [ ] Verify a drawing operation that flattens stroke history always requires confirmation. Keep it out of autosave. Decide whether destructive ink tools should ship as opt-in features.

## Validate the Mac build

- [ ] Cold launch from Finder and Spotlight, then double-click a different notebook. Check first-save behavior, disabled restoration, unavailable folders, changed permissions, duplicate filenames and a shorter synced notebook. Verify with an actual protected Partner folder.
- [ ] Run a long meeting with a large, ink-heavy notebook. Measure typing latency during autosave, peak memory, file growth and backup space. Test keyboard-only navigation, VoiceOver, dark mode, full screen and a small laptop display.
- [ ] Run the [automated checks](../CONTRIBUTING.md) on the minimum supported and current macOS versions. Include malformed and unsupported files, undo after autosave, repeated deployment and the independent format verifier.
- [ ] For downloadable builds, use [Developer ID signing and notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). Download the actual release on a clean Mac, verify launch, upgrade and rollback, then publish compatibility limits and recovery steps with the artifact.

## After the core workflow is stable

Consider handwriting search. Treat simultaneous editing, third-party format conversion and editing custom PDF backgrounds as separate projects.
