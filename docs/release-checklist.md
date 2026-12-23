# Proposed 1.0 release checklist

A reliable meeting should survive a Mac save, a Manta edit and a return trip through Partner. Use disposable notebooks and keep independent backups outside the sync folder. Record the app commit, macOS version, Partner version, firmware, file format and result for each run. Keep personal notes out of issues and CI.

## Device results

The first device test covered single-line replacement. On December 20, 2026, InkRelay 0.6.0 (a934830) also passed a three-page continuation check on a Manta (N5, file format `20260016`, macOS 27.3). Partner and firmware versions were not recorded.

- The Mac created a meeting with 60 numbered items on white pages. On the Manta, the tester changed the status in item 42 and drew a star below item 60.
- The returned file contained the expected text change and all 60 numbers in order. The notebook ID, page IDs, backgrounds and page dimensions matched the original.
- On a disposable copy, a manual save changed item 43 and an autosave changed item 58. Reopening confirmed both Mac edits and the Manta edit. Both non-text path records on page three matched byte for byte. Pixels outside the text regions were unchanged. The independent verifier accepted the returned and resaved files.
- The Manta reflowed page two and removed the optional Mac style data on pages two and three. Page one rendered identically. This check did not cover individual stroke erasing after the second Mac save.

### Erasing after a Mac text edit

On December 20, 2026, two separate three-page returns passed the [erase-and-mark comparison](../CONTRIBUTING.md#check-erasing-after-a-mac-edit). The notebook IDs distinguished the original meeting from a copy with new instructions typed on page three.

- The original meeting returned with a shortened star tip and a new dot. After another text edit on a disposable copy, InkRelay 0.6.1 (4c2fc9d) preserved all four non-text records and the pixels outside the text through manual save and autosave.
- The Mac-edited copy returned with a shortened right tip and a dot below the star. On the last page 179 ink pixels disappeared and 49 appeared. One original non-text record was unchanged, four bytes changed in the other, and seven more records appeared. The Manta retained all 60 items including the Mac instructions, the page IDs, the templates and the first two page images.
- On a disposable copy of that return, manual save and autosave each preserved all nine non-text records byte for byte and every pixel outside the text. The independent verifier accepted both the returned and resaved files.

This confirms that a Manta ink edit survived a Mac text edit in each direction. The shortened tip alone cannot establish whole-stroke deletion. For that check, draw two separated single-stroke lines and confirm one disappears completely while the other remains. The next section records that check.

### Templates and whole-stroke erasing

On December 21, 2026, a three-page notebook passed two returns on a Manta (N5, file format `20260016`) with system version Chauvet 3.31.45, Partner 2.6.2 (288) and macOS 27.3. The notebook was made on the Mac on December 20. The Mac edits on December 21 used InkRelay 0.6.4 (a61fc6e). They ran through the app's editor and save code in a test process. Nothing was typed in the app's window.

- The notebook had a 9 mm ruled page with text, a weekly calendar page and a white page with instructions. The tester saw those three backgrounds on the Manta and drew two separate lines on page three.
- The first return began with every byte of the file that was sent. The notebook ID, page IDs and templates matched, and pages one and two were identical. Page three gained two stroke records and two separate marks. Nothing was erased and the text pixels were unchanged. The Manta removed the optional Mac style data on page three.
- On a disposable copy, InkRelay replaced the instructions on page three. After a manual save and reopening, both stroke records matched byte for byte and the pixels outside the text were unchanged.
- The tester erased the upper line with the stroke eraser, added a dot and reported that the line disappeared completely. The second return began with every byte of the Mac-edited file. All 5,615 pixels of the upper line were blank and all 5,904 pixels of the lower line were unchanged. One mark of 72 pixels appeared on blank paper. The lower line's record matched byte for byte. The erased line's record stayed in the table at the same length with different bytes, and two records were added.
- The Manta kept the new instructions, redrew them in its own typeface on the same four lines and removed the Mac style data again. Pages one and two matched the Mac-edited file.
- The second return passed the [erase-and-mark comparison](../CONTRIBUTING.md#check-erasing-after-a-mac-edit). On two disposable copies of it, two manual saves and two autosaves each preserved all four non-text records byte for byte and every pixel outside the text. The independent verifier accepted every sent, returned and resaved file.

This confirms whole-stroke erasing on the Manta after a Mac text edit. It did not cover the tablet template library, headings, links, inserted or deleted pages, moving or resizing text, or whether Partner kept one logical notebook.

### Handwriting on a text block

On December 22, 2026, a three-page notebook typed with InkRelay 0.6.6 came back from the Manta (system version Chauvet 3.31.45, Partner 2.6.2 (288), macOS 27.3). On page two the tester had changed one list item, underlined a heading and ticked five lines with the black pen.

- The Manta redrew the block on page two in its own typeface, made its rectangle shorter, removed the Mac style data and added six stroke records. Most of the ink lay inside the block's rectangle. 261 ink pixels lay to the left of it.
- **Found in 0.6.6.** Typing in that block on the Mac removed the underline and the ticks from the page image inside the rectangle. The six stroke records stayed byte for byte and the 261 pixels outside were unchanged. So the notebook still listed strokes that the page no longer showed.
- **Fixed in 0.7.0.** [How it works](format-and-safety.md#handwriting-inside-a-text-block). On a copy of the returned file, the editor and edit code of 0.7.0 typed a line into the block on each page, twice, in a test process. Nothing was typed in the app's window. On page two all 3,079 pen pixels of the six strokes inside the block were still pen pixels, and none was lighter than before. None of the tablet's text was left, the stroke records matched byte for byte and no pixel outside the block changed.
- The same run on five other files from earlier device checks, one of them a handwritten page with 261 strokes around a text block, lost no ink, left no old text and changed nothing outside the blocks. None of those pages had ink inside a block.
- From 0.7.0 InkRelay draws text in pixel values of its own, so every page it writes differs from 0.6.6 in those values.

Not confirmed on the Manta yet: how it shows a page edited this way, whether typed text looks as it did before, whether one of the kept strokes can be erased as a whole, and what happens to marks that cross letters or were made with the grey pen or the marker.

## Verify on a physical Manta

Repeat the following on the release candidate. Wait for sync to finish after each handoff.

- [ ] Create a meeting on the Mac with a heading, a wrapped paragraph, nested bullets, a numbered list and accented text. On the tablet, check the displayed text, edit the middle of a list, add ink and sync back. Reopen and edit again on the Mac. Check line breaks, word order and text placement in both viewing and editing modes.
- [ ] Open a notebook whose block was edited on the Mac after it was marked on the tablet. Check that the typed text is as dark as before and that the marks are where they were drawn. Erase one mark with the stroke eraser. Draw a line through a word with the pen, the grey pen and the marker, and tick a line that was typed on the Mac. Sync back, edit the blocks on the Mac again and compare the marks.
- [ ] Start on the tablet with handwriting and a text block. Move, resize and edit the text on the Mac. Verify untouched strokes remain individually erasable on the Manta. Check for hidden or duplicate text after reopening.
- [ ] Change one of two pages sharing a ruled background. Insert a calendar page and delete a middle page. Confirm order, thumbnails, headings, links and backgrounds on both devices. Check that the other ruled page and the tablet template library stayed unchanged.
- [ ] Test automatic saves and manual saves. Confirm one logical notebook remains in Partner. Verify an exported copy can be edited separately. Keep unverified write operations experimental or disabled if any round trip loses content.
- [ ] Continue a numbered list across three pages, with a handwritten page after it. Check numbering, wrapping, page order, backgrounds and independently erasable strokes on the Manta. Edit the second page there, sync back and resume typing on the Mac.

## Automated coverage

- [x] Compare 120 autosaves on page 50 with a single final edit. Verify text, pixels, size and backup count.
- [x] Recover an untitled meeting, a formatted draft and an overflowing block into separate documents. Retain the warning for flattened ink.
- [x] Verify a failed backup leaves the source intact. Detect a same-timestamp file replacement with an unsaved draft.
- [x] Find live typed text across pages, skip retired entries and verify selection after a Unicode match.
- [x] Open 400 seeded mutations of a synthetic notebook on every run. Each is refused or read without a trap. An accepted edit, and a second edit on the same page, only append. A local run of 20,000 mutations on December 21, 2026 found no crash.
- [x] Check reader limits at the last accepted value and the next: 5,000 pages, 256 MiB, 150,000 paths, 50,000 tags, 2 MiB of metadata, 64 MiB in a block, 65,536 bytes of text and a 96-byte template name. Refuse repeated, missing and out-of-range references while other pages stay readable.
- [x] Re-edit multiline text after a simulated device rewrite removes Mac style data. Check the surrounding ink and opaque path records after autosave.
- [x] Check automatic continuation, keyboard focus after Return, Unicode line breaks, numbering after repeated saves, opt-out, undo, redo and draft recovery.
- [x] Verify an in-place update with unchanged size and modification time on reactivation, both with and without a local edit.
- [x] Compare across 256 KiB boundaries, reject symlinks and length mismatches, and confirm failed or truncated writes leave no incomplete notebook.
- [x] Exercise 12 checkpoints and autosaves on page 50 of a 100-page synthetic notebook. Restore a backup separately and compare the source bytes.
- [x] Fail five saves into a read-only folder and interrupt one replacement write. Confirm that no backup or staging file remains. Keep the backup when the file changes or disappears during the save.
- [x] Fill an APFS volume and mount one read-only, each on a scratch disk image. Refuse the save, keep the notebook's bytes, leave no backup or staging file, and save once there is room. Keep the typing in the editor and offer it as a recovery draft. Save a notebook on an ExFAT volume with its backup on the startup disk. Write a new notebook on ExFAT and FAT32 volumes, and refuse a name that is in use there. Remove the empty recovery folder that a failed first checkpoint leaves. These tests are skipped on a Mac that cannot mount a disk image. In CI that is a failure.
- [x] Insert a line break before an item’s text. Insert and remove numbered items, reverse one insertion with a single undo, and restore a marker after deleting part of it. Leave hand-numbered, zero-padded, nested and neighboring lists as written.
- [x] Check that the discard and flattened-save questions give their action no key equivalent and that canceling keeps the draft and its recovery copy. Hold autosave while a discard or page deletion question is open, including a second question above the first. These tests answer the question in code. No key is pressed in a real dialog.
- [x] Record the order of a save: the backup handed to its drive, every byte of the replacement written, then the flush, then the rename. Fail the hand-off or the flush and confirm the original stays with no copies. Report a drive error without falling back to `fsync`. Power loss is not simulated.
- [x] Undo and redo a page change through the ⌘Z and ⇧⌘Z route, with typing undone first. Leave the key to AppKit for another text field, a sheet, another window, no window, text being composed and nothing to undo. Take no other key.
- [x] Expire backups by age while keeping the newest five per notebook ID and name, including notebooks that share a name, a duplicate under another name, earlier unnamed backups and copies dated in the future. Never choose a copy that does not open. Remove day-old staging files, unreferenced recovery baselines and empty session folders. Keep the session in use, recent files and folders, links, other names and sessions whose manifest is unreadable or a link.

## Large notebook results

On December 20, 2026, three paired [benchmark runs](../CONTRIBUTING.md#large-notebook-benchmark) compared 0.6.0 (d94c3f8) with 0.6.1 on the same Apple silicon Mac running macOS 27.3. Each run started with a 42,339,124-byte synthetic notebook. The table reports the median of the three runs. Each run used its median operation time and the test process’s peak resident memory.

| Measurement | 0.6.0 | 0.6.1 |
| --- | ---: | ---: |
| Insert one character | 0.142 ms | 0.140 ms |
| Recovery checkpoint | 12.04 ms | 6.45 ms |
| Autosave | 65.58 ms | 59.68 ms |
| Peak resident memory | 293.3 MiB | 247.5 MiB |

Both versions added 493,135 bytes and retained two backups totaling 85,165,603 bytes. These measurements exclude UI rendering and device sync. Saves still run on the main actor, so slower drives or larger files can interrupt typing.

On December 21, 2026, three runs of the same benchmark on the same Mac compared 0.6.3 (5492d07) with 0.6.4, which waits for the drive before a save takes the notebook’s name. The median autosave rose from 60.1 ms to 96.3 ms. Inserting a character (0.146 ms) and the recovery checkpoint (6.6 ms) did not change. The cost depends on the drive, and no other drive was measured.

### Autosave time by notebook size

On December 21, 2026, three runs of the [save latency benchmark](../CONTRIBUTING.md#large-notebook-benchmark) measured 0.6.4 (6165c58) and 0.6.5 on the same Mac, one after the other in turn. Each run autosaved each synthetic notebook 40 times. The table reports the median of the three runs in milliseconds. An autosave runs on the main thread, so typing waits for all of it.

| Pages | Size as saved | 0.6.4 autosave, median | 0.6.5 autosave, median | 0.6.5 autosave, 95th percentile | File work | Wait for the drive | Recovery baseline |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2 | 1.3 MB | 19.8 | 19.9 | 21.0 | 4.7 | 3.8 | 0.4 |
| 10 | 4.7 MB | 26.2 | 24.5 | 26.3 | 8.4 | 5.8 | 0.7 |
| 40 | 17.4 MB | 51.1 | 42.5 | 46.6 | 24.0 | 15.8 | 2.5 |
| 100 | 42.8 MB | 102.3 | 75.8 | 81.5 | 53.7 | 34.0 | 6.6 |
| 300 | 127.4 MB | 296.9 | 212.6 | 228.9 | 181.6 | 121.4 | 18.9 |

- From the third autosave of a session, 0.6.4 checked the rolling backup with two SHA-256 passes over the notebook, one of them over the backup file. 0.6.5 compares the file number, length and times of that backup instead and does not read it. The autosave is 8.6 ms (17%) shorter at 17.4 MB, 26.5 ms (26%) shorter at 42.8 MB and 84.3 ms (28%) shorter at 127.4 MB. Up to 4.7 MB the difference is under 2 ms.
- Only the autosave columns time the app's own save. The last three columns were timed in 0.6.5, one step at a time, on a second notebook of the same size, so they come from different saves.
- An autosave in 0.6.5 grows by about 1.5 ms for each megabyte. The slowest single autosave in these runs took 258 ms.
- File work is the wait for the drive plus the copies and comparisons of the notebook. The wait, timed alone, is 19% of the autosave time for the smallest notebook and rises with size to 57% for the largest.
- The benchmark saves straight after typing, so each autosave also writes the recovery baseline. The earlier benchmark checkpoints first, so its 96.3 ms does not include that copy.
- Applying a text edit, timed alone, takes 9 to 10 ms. The file work, the recovery baseline and the edit leave about 6 ms of each autosave unexplained up to 42.8 MB and 3 ms at 127.4 MB.
- When 0.6.4 was measured the same way, the wait for the drive at 127.4 MB was 97 ms and the file work 153 ms. The steps now follow each other without a pause for a digest. Whether that is the cause was not tested.

In 0.6.5 a notebook of a few megabytes holds typing for 20 to 25 ms at each autosave, and for 31 ms at most in these runs. A 43 MB notebook holds it for about 75 ms and a 127 MB notebook for about 215 ms. Saving stays on the main thread. Only this Mac's internal drive was measured, and nothing was measured in the app's window.

Separate local tests used a read-only directory and process file-size limits to interrupt backup and replacement writes. All three left the original byte-identical. After the fix, failed writes left no partial files. Sudden power loss remains untested. [Full and read-only volumes](#full-and-read-only-volumes) records later tests on real volumes.

## Interrupted saves and templates

On December 20, 2026, an instrumented 0.6.2 background build ran with isolated settings and temporary notebooks on macOS 27.3. A test driver stopped the child process at each boundary, sent SIGKILL and launched a fresh process to inspect recovery.

| Interruption | Observed on relaunch |
| --- | --- |
| Typing after the first checkpoint | An untitled meeting reopened through recovery on page two with its bold text. |
| Before backup, after backup, before replacement | The original stayed byte-identical. The recovery draft included the final edit made since the timer fired. |
| After replacement, before cleanup | The new file and the offered draft contained the same final text. |
| During cleanup, after autosave, after explicit draft cleanup | No incomplete draft was offered. The saved files reopened correctly. |

The independent verifier accepted all 11 saved or recovered notebooks. This exercise used the packaged editor and storage code with a background test entry point. Repeat with the normal Finder launch and discard dialog before release. A forced quit does not simulate power loss.

The local template test changed backgrounds on a three-page Manta sample, inserted and removed pages, then checked foreground pixels, paths and untouched page references. A separate new meeting rendered with ruled paper, a weekly calendar and white paper in that order. Physical confirmation is pending.

## Full and read-only volumes

On December 21, 2026, thirteen tests ran the save code of 0.6.5 against scratch disk images on macOS 27.3: a 24 MB APFS volume and a 40 MB ExFAT volume, mounted where Finder does not show them. The notebook was a synthetic one of 0.85 MB. Nothing ran in the app's window. The results below are from that run, except where 0.6.6 is named. Those are from December 22, 2026, when the tests for a new file were rewritten and a 40 MB FAT32 volume was added.

| Situation | Result |
| --- | --- |
| Notebook and backups on a full APFS volume | Three saves in a row were refused for lack of space. The notebook kept its bytes, with no backup and no staging file. Once the space was freed, the same save went through with one backup. |
| Room for the backup but not for the replacement | The backup was written, the replacement was refused and the backup was removed again. |
| Full notebook volume, backups on the startup disk | The backup was written on the startup disk, the replacement was refused and the backup was removed again. |
| Full backup volume, notebook on the startup disk | The backup copy was refused. Nothing was written beside the notebook. |
| Notebook on a read-only APFS volume | Three saves in a row were refused. Each wrote its backup on the startup disk and removed it again. The notebook kept its bytes. An export to the startup disk succeeded. |
| Backups on a read-only volume | The backup copy was refused. Nothing was written beside the notebook. |
| Notebook on an ExFAT volume, backups on the startup disk | Two saves in a row succeeded, each with its backup. |
| New file on an ExFAT volume | Refused by 0.6.5, with nothing left behind. Written by 0.6.6. See the first finding below. |

Five of the tests went through the app's workspace, which is the code behind the window:

- With the notebook, backups and recovery drafts all on a full volume, three autosaves in a row failed without a dialog and the typing stayed in the editor. The status read “Local recovery unavailable • The file couldn’t be saved because there isn’t enough space.” A manual save gave the same reason. Once the space was freed, the next autosave stored the text.
- With only the notebook's volume full, a second workspace on the same folders was offered the typing as a recovery draft.
- With only the recovery drafts on a full volume, the status reported that recovery was unavailable and the save still succeeded.
- On a read-only volume the status read “Unsaved • The operation couldn’t be completed. Read-only file system”. Exporting wrote the typing to a separate notebook with a new ID on the startup disk.
- In 0.6.5 the first save of a new meeting onto an ExFAT volume was refused with “The operation couldn’t be completed. Operation not supported”. The meeting stayed open and unsaved, and saving it to the startup disk then succeeded. In 0.6.6 that first save succeeds. The next autosave replaced the file and kept its backup on the startup disk.

The tests check the outcomes. They do not check the wording, which is what this Mac showed in English.

**Found in 0.6.5 and fixed in 0.6.6.** A new notebook could not take its name on an ExFAT volume. InkRelay gives a new file its name with a rename that refuses a name already in use, and the volume answers that it does not support that. **Export Copy**, the first save of a new meeting and a backup folder on such a volume failed and left no file behind. A notebook that was already on the volume saved normally, because its backup goes to the startup disk and the replacement uses an ordinary rename. FAT16 and FAT32 volumes refused a new file the same way in a run by hand on macOS 27.3. On the macOS 15.8 and 26.7 images that CI uses, a FAT32 volume has that rename and did not need the change.

From 0.6.6, on a volume that gives that answer, InkRelay reserves the name by creating an empty file, which the volume refuses when the name is in use, and then moves the finished notebook onto it. On 40 MB ExFAT and FAT32 disk images, an export took a free name, a second export to that name was refused and left the first file as it was, a save kept its backup on the volume, and a new meeting was saved and then autosaved. For a moment the name is held by an empty file, which is the one case where something other than a complete notebook appears under a notebook name. If InkRelay stops in that moment, the empty file is left there. FAT16 has no test.

**Found and fixed in 0.6.5.** Each recovery checkpoint that failed before its first draft was stored left an empty session folder behind. Three failed checkpoints on a full volume left three. The folder is now removed when the checkpoint fails. Earlier versions removed such a folder only at a later launch, once it was a day old.

Not covered: the app's window, macOS versions other than 27.3, a FAT16 volume, a volume that fills, turns read-only or is removed while a notebook is open, backup previews and restored copies with a large notebook, a network volume, an SD card or USB drive in place of a disk image, and sudden power loss.

## Protect the user's work

- [ ] Force quit the packaged app during typing and at multiple stages of a save. Recover an untitled meeting, then verify discard clears its local draft.
- [ ] In the packaged app, press Return and Space on each discard question, on **Save flattened ink?** and on **Discard this recovery draft?** in the Backups & Drafts browser. Confirm that neither key discards anything, with and without keyboard navigation turned on in System Settings.
- [ ] In the packaged app, press ⌘Z and ⇧⌘Z after adding, deleting and retemplating a page with no text typed. Check that ⌘Z still edits the search field and the save panel’s name field, and that **Edit → Undo** still undoes typing.
- [ ] Age a backup past the retention period, launch the packaged app and confirm the backup appears in the Trash and can be put back. Confirm **Forever** leaves it in place.
- [ ] Review backup previews and restored copies with a large notebook. Exercise disk-full, read-only, interrupted writes and backup failures. Confirm there is always a readable original or verified backup.
- [ ] Simulate a Partner update during an edit, including an identical modification timestamp. Keep both versions recoverable. Test offline edits on two devices and a delayed upload after reconnecting. Explain the limits of local conflict detection.
- [ ] Verify a drawing operation that flattens stroke history always requires confirmation. Keep it out of autosave. Decide whether destructive ink tools should ship as opt-in features.

## Validate the Mac build

- [ ] Cold launch from Finder and Spotlight, then double-click a different notebook. Check first-save behavior, disabled restoration, unavailable folders, changed permissions, duplicate filenames and a shorter synced notebook. Verify with an actual protected Partner folder.
- [ ] Run a long meeting with a large, ink-heavy notebook. Measure typing latency during autosave, peak memory, file growth and backup space. Test keyboard-only navigation, VoiceOver, dark mode, full screen and a small laptop display.
- [ ] Run the [automated checks](../CONTRIBUTING.md) on the minimum supported and current macOS versions. Include malformed and unsupported files, undo after autosave, repeated deployment and the independent format verifier. The minimum is macOS 15 from 0.6.6. CI runs the test suite there on Apple silicon. The packaged app, the deployment test and the format verifier have not run on macOS 15.
- [ ] For downloadable builds, use [Developer ID signing and notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). Download the actual release on a clean Mac, verify launch, upgrade and rollback, then publish compatibility limits and recovery steps with the artifact.

## After the core workflow is stable

Consider handwriting search. Treat simultaneous editing, third-party format conversion and editing custom PDF backgrounds as separate projects.
