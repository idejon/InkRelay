# How InkRelay edits a notebook

## The two representations

A Manta text edit has two audiences. The page renderer reads a raster from the layer. The tablet's text editor can open a structured record in the page's path table. A file can parse correctly while the two disagree. Testing both was the key to the first successful device round trip.

This document describes observations from one format version. Supernote has not endorsed this implementation.

## Read path

1. Check the 24-byte signature and the final `tail` marker. Read the final little-endian 32-bit address. Every referenced block starts with a 32-bit byte length.
2. Resolve the current footer, file header and page metadata. Seek directly to block addresses. Device edits leave prior generations in the file.
3. Decode visible `RATTA_RLE` planes at 1920 × 2560. Preserve native color codes for writing. Grayscale previews approximate the device's markers.
4. Read `TOTALPATH` as a count followed by length-prefixed records. Leave unrecognized paths opaque. The current rectangular text record has type 100, five geometry points and a length-prefixed field list at byte 479. The list contains independently Base64-encoded fields. Bounds are field 4, size is 10 and text is 12, indexed from zero.
5. For each rectangle in `DISABLE`, use the last matching text record. Reject unresolved or duplicate reserved rectangles. This rule is inferred from a moved and subsequently edited box. More firmware variants need device testing.

See [Blocks.swift](../Sources/MantaKit/Blocks.swift), [TextBox.swift](../Sources/MantaKit/TextBox.swift) and [Raster.swift](../Sources/MantaKit/Raster.swift).

## Write path

`Notebook.applying` returns a new immutable snapshot. A plain single-line edit to an existing native box replaces one field, recalculates the nested lengths and redraws the text in the reserved region with Core Text. The Mac font is a substitute. Spacing can change when the Manta lays out the line again. Handwriting in the region is kept. See [Handwriting inside a text block](#handwriting-inside-a-text-block).

The writer appends the new bitmap, layer descriptor, path table, page descriptor, footer and tail. Absolute offsets outside that branch remain valid. A second read checks the page count, page metadata, every edited-plane pixel and the complete path table before the snapshot can be saved. The optional [snformat check](../scripts/verify-interop.sh) separately validates the container and raster encoding. It does not prove that the tablet will accept every new text record.

### Repeated saves

Each open starts with an immutable copy of every byte read from disk. After a content edit, InkRelay keeps the page number and starting offset of the replacement blocks in memory. A consecutive edit to that page rebuilds its complete main layer, typography, path table, page metadata and footer from the latest state, using the same starting offset. Each undo snapshot retains its own complete bytes. A change on another page, a structural edit, a template change, an export with a new identity or a fresh open establishes a new boundary.

This bounds growth during continuous typing. It does not compact previously saved history or arbitrary device data. The save path still validates the original file against the most recent on-disk baseline, even when the new version is shorter. When a save returns, InkRelay notes which file its rolling backup is: the volume, file number, length, modification time and change time. The backup is removed only while all five still match. Its contents are not read again. A backup that was edited, replaced, renamed or given new attributes after that save stays.

### Page order and history

[PageEdits.swift](../Sources/MantaKit/PageEdits.swift) rebuilds the active, one-based page list. A new page gets a unique ID, an empty main layer and the selected background. White is the default. Surviving pages keep their original addresses, layers and text records. Deleting a page removes its references from the new footer. Historical blocks remain in the file, so deletion does not securely erase data or reclaim space.

The four-digit page numbers in heading, keyword and link indexes follow the surviving pages. This follows the index rules in [Supernote Editor](https://github.com/troussos/supernote-editor/blob/56fbfaf0b04f0fb84dbb117f311fc1eeea034762/snformat/edit_ops.py). The writer also adjusts matching keyword page numbers and the last-opened page. Review links that pointed to a deleted page on the tablet. InkRelay preserves the optional `DIRTY` field verbatim.

Each history entry records the page to show for undo and redo. An undo after autosave can restore a shorter file. Only snapshots derived from the same in-memory notebook can bypass the append-only prefix check. Both file identity and the full on-disk byte comparisons remain required.

An export adds a fresh active header and footer. **Old blocks remain in the file**, including prior text and identifiers. Exporting or erasing content does not redact it. Edits across pages and sessions can still grow the file.

### Page backgrounds

[PaperTemplate](../Sources/MantaKit/PaperTemplate.swift) follows the shared template layout documented by [Supernote Editor](https://github.com/troussos/supernote-editor/blob/56fbfaf0b04f0fb84dbb117f311fc1eeea034762/docs/FORMAT.md). The picker uses live portrait pages whose visible background references the same bitmap as the footer’s `STYLE_*` entry. It requires a built-in N5 name, zero `PAGESTYLEMD5`, a simple `BGLAYER` descriptor and a complete 1920 × 2560 RATTA_RLE decode. Legacy InkRelay white pages retain their existing style reference. New native white backgrounds use the transparent N5 run encoding.

Loading another notebook keeps only verified style names and compressed paper data in memory. Applying a choice reuses a matching shared bitmap or appends one if absent. Conflicting entries are rejected. The writer appends a background descriptor and a page descriptor, then updates the selected page reference in a new footer. Other page addresses and existing template data stay intact. A second read checks the template, metadata, main pixels, path records and typography. Existing text stays in place. New typing uses the refreshed writing guide.

The app never writes to MyStyle or updates the Manta’s defaults. Custom PNG and PDF styles have different storage requirements. They are excluded from selection and replacement. Confirm the tablet displays the changed page, retains other pages sharing the old style and can edit the result before using this feature on important notes.

## Meeting notes

[WritingGuide](../Sources/MantaKit/WritingGuide.swift) checks the paper layer for regularly spaced horizontal lines and finds a starting position below existing content. Opening a page places the insertion point without creating a file record. While editing, the preview hides the text of the selected block, leaves any handwriting in its rectangle and draws live text over the paper. The stored page is unchanged until the edit is applied.

The editor and renderer use TextKit at the same logical width. One point maps to four device pixels before zoom. [WritingSession](../Sources/InkRelay/WritingSession.swift) manages selection, typing and list commands. [MeetingLists](../Sources/InkRelay/MeetingLists.swift) holds the list rules. [Typography](../Sources/InkRelay/Typography.swift) measures the block and produces a grayscale raster. A block that exceeds the page or would cover another block stays in the editor for correction. So does a new or moved block that would cover handwriting.

[MeetingText](../Sources/MantaKit/MeetingText.swift) writes the string, including literal list markers, to a rectangular text record. The native record has one nominal font size. A separate, unreferenced block just before the path table stores bounded JSON style runs indexed by record and UTF-16 range. The reader checks coverage and restricts fonts, sizes and tones. Missing or invalid style data falls back to plain text. A device rewrite can drop this block. Removing an InkRelay block retires its reserved rectangle and clears its text pixels without renumbering other paths.

Because markers are plain text, the editor keeps numbers in order itself. An edit that adds or removes a paragraph break renumbers the items below it at the same indent. So does an edit that takes a numbered line out of its list by removing its marker or changing its level. Typing a marker back onto the line above an item pushes the items below again when the new marker takes the number of the next one. Any other marker typed by hand changes no other line. The correction is registered with the edit that caused it, and one undo reverses both in the tests. It applies only where the list counted up by one before the edit. Zero-padded numbers, a number replaced by another, deeper levels and a list that the edit merely came to touch are left as written. Outdenting a nested item into its parent list keeps the item’s own number. Return before an item’s text inserts an empty sibling above it with the same marker style. Undo and redo restore the exact text without renumbering. Items below a change made while an input method is composing are not renumbered.

InkRelay retains the optional `IRMEET01` marker on meetings for compatibility with older releases. All supported open notebooks use the same save path and keep their active file identifier. Only exporting a new file assigns a new identifier.

## Handwriting inside a text block

Text and pen strokes share the main layer. The path table lists every stroke, but nothing in the file says which pixels of a text block's rectangle are text. InkRelay 0.6.6 and earlier redrew the whole rectangle, which removed any handwriting inside it. From 0.7.0, [Handwriting.swift](../Sources/MantaKit/Handwriting.swift) separates the two before a block is redrawn, moved or removed, and leaves the handwriting where it is.

What follows was observed on one Manta with system version Chauvet 3.31.45, using the black pen at two widths, in the files of the [device checks](release-checklist.md#device-results).

**Pixel codes.** The black pen writes `0x61` inside a line and sixteen codes ending in `F` at its soft edges. Text drawn by the tablet has `0x61` inside the letters and codes from the whole range at their edges. About one of those edge pixels in twenty ends in `F` by chance, and the straight side of a letter can land on one such code along its whole length. Through 0.6.6, InkRelay drew text in `0x61` and the codes ending in `F`, the same values as the pen. From 0.7.0 it draws text in sixteen codes ending in `B`, from `0x0B` for black to `0xFB`. None of them is a pen code, so text drawn by 0.7.0 or later is told from handwriting pixel by pixel, however the two overlap.

**Stroke records.** A pen stroke's path record holds its bounds on the page at offsets 100, 104, 116 and 120, its weight at 8 and its layer at 44. Text boxes, titles and links are rectangles and hold -1 at offset 124. A pass of an eraser is a record too, with a negative number at offset 40 where a pen has 5000. A stroke erased on the tablet keeps its record. The number after its point data, at offset 236 plus 15 for each point, changes from 0 to -99. That change was seen on one erased stroke. A record that is too short to hold that number, or holds any other value there, counts as not understood. In the ten notebook files examined from the device checks, every stroke record on the main layer had ink inside its bounds. Records for another layer, erased strokes and eraser passes had none.

**Splitting a rectangle.** The first rule that applies decides:

1. InkRelay drew the block and the rectangle has not changed since. The handwriting is the stored layer described below.
2. The text is in InkRelay's own codes. Every pixel in another code is handwriting.
3. The text came from the tablet or from 0.6.6 or earlier. A connected mark that fills the recorded bounds of a stroke is that stroke. If no mark fills them, everything drawn inside those bounds is kept.

For text from the tablet, rule 3 has two additions. A connected mark with no pixel in a text-only code is kept, whatever the records say. Where a stroke and letters form one mark, each pixel goes to whichever is nearer, a soft pen edge or a soft text edge, and a tie goes to the pen. Text from 0.6.6 or earlier has no codes of its own, so letters that touch a stroke stay with it. A stroke only a few pixels across, such as a dot, is filled by anything drawn within its reach, so part of a letter right beside it can be kept as well.

A path record that is not a rectangle, a stroke or an eraser pass could have ink anywhere. On a page with such a record, rule 3 keeps everything drawn in the rectangle. The old text then stays on the page, and the new text is drawn over it. The same happens when the strokes that reach into the rectangle cover more than 32 pages' worth of pixels between them, which is the limit on tracing. Records that repeat the same bounds are traced once.

**Drawing over handwriting.** New text is drawn over the handwriting left in its rectangle. Blank text pixels change nothing. Where both are drawn, the darker one shows and the pixel gets a pen code, so it still counts as handwriting later. A handwriting pixel is never made lighter. Pixels of the white pen stay white.

**The stored layer.** Rule 2 cannot bring back a soft pen pixel that was under a darker letter. To stop repeated edits on the Mac from wearing handwriting down, InkRelay stores the handwriting it kept in a rectangle after drawing the block: run-length encoded, with a SHA-256 of the rectangle as written. The entry sits in the typography block in front of the path table, under the key -1 minus the record index. Older builds carry it along without reading it. It is used only while the rectangle still has that hash. It is left out when it would pack to more than 512 KiB, or when the typography block would pass its limit of 1 MiB with it. The tablet drops the block when it rewrites the page. From then on the codes decide, and a handwriting pixel that lay under a darker letter at that moment keeps the darker tone.

**Placement.** A block that keeps its origin and width may grow over handwriting. Everything on the main layer that is not inside a text box counts as handwriting here, including ink inside a heading or link rectangle. A new or moved block needs blank paper, except where it overlaps the rectangle it is leaving. No block may overlap another.

**Not known.** Whether the tablet shows text in the codes ending in `B` as it shows its own text. The tablet draws its own text in codes from the whole range, which is the reason to expect it. The codes of the other pens, the marker and the grey and white inks on the main layer were not observed. The grey, white and marker codes named in the [format research](../NOTICE) are treated as pen codes. If one of those pens draws soft edges in other codes, a mark made with it on text from the tablet could lose part of its edge. Under rule 2, a pen that drew in codes ending in `B` would be taken for text and removed. No pen was seen to do so. The part of a stroke hidden behind a letter is not in the page image and cannot be kept when the letter moves.

## Safety boundaries

- Standard, portrait N5 pages only. Unknown recognition state, vector layouts or hidden main layers can prevent editing. Some unsupported pages display an error while other pages remain accessible.
- New text records use inferred geometry. Test a duplicate on the tablet before editing important notebooks. The app has no freehand drawing tool.
- Moving or erasing a rectangle changes pixels. Old stroke geometry would become misleading, so a saved ink edit drops `TOTALPATH` for the entire affected page, including other layers. Untouched pages retain their path tables. The app refuses ink operations on pages with active text boxes. Autosave pauses until the user confirms a manual save or undoes the ink changes. Review headings and links separately because their coordinates are not moved.
- Recognition uses the selected area without the paper template. The original handwriting remains when placing a transcription. Vision can misread text or be unavailable. Check the result before applying it.

## Scheduling and saving

[Autosave](../Sources/InkRelay/Autosave.swift) schedules a single timer when the first unsaved change arrives. The default interval is 30 seconds. Subsequent typing does not reset that timer. Changing the interval reschedules pending work. Switching documents or quitting attempts an immediate save if autosave is enabled. New meetings need an initial save location.

The timer and ⌘S use the same verified save path. InkRelay builds a new snapshot from the live text, validates the active rectangle and updates the editor baseline only after a successful write. This preserves the text selection and native typing undo history. Each text session owns a separate AppKit undo manager. The toolbar checks it first, so undo can reverse an edit even when that edit cannot be written to the notebook. A key monitor sends ⌘Z and ⇧⌘Z down the same route when the editor window has the keyboard, no sheet is attached, the first responder is the page’s text view with no marked text or not a text view at all, and there is something to undo or redo. Otherwise the key passes through unchanged. The Edit menu’s Undo and Redo items are left as AppKit provides them. The window handles `undo:` itself, and a replacement was not confirmed to keep working in a modal save panel. The items follow the first responder’s undo manager, so they can be dimmed while the keys work. Moves register one inverse placement on drop. The editor checks the destination against the main layer and other text rectangles, excluding the current block, both on drop and on write.

The document history keeps a single checkpoint for a text session across repeated autosaves and tracks the affected page. Opening another document, saving a new meeting for the first time, or confirming a flattened ink save clears document history. Unplaced OCR results, unfinished input method composition and changes that require ink confirmation are excluded from autosave. Autosave also waits while a confirmation question is open, including the page deletion question and a second question opened above the first. Choosing Discard therefore cannot follow a save of the text being discarded, and a confirmed page deletion is not refused because a save changed the notebook underneath it. Questions that discard work or save flattened ink over the original give their action no key equivalent. Escape cancels. Check the status bar after a failed write. Correct the problem and press ⌘S to retry.

### Continuing a text block

[PageContinuation.swift](../Sources/InkRelay/PageContinuation.swift) measures attributed text with the same TextKit layout used for rendering. It prefers paragraph boundaries and checks that a wrapped line ends on a composed character boundary. Each new page borrows the current page’s validated built-in background and uses the normal writing guide. Native page dimensions remain 1920 × 2560. The algorithm reads only the current block and never pulls text back from later pages.

The workspace applies the entire edit to a temporary notebook value before publishing one history entry. A failed page insertion, unsupported template or rejected text block leaves the live draft intact. Each operation accepts up to 32,000 UTF-16 units and inserts at most 16 pages. The normal per-block byte and typography limits also apply. Continuing is a local edit. The next save still checks the original on disk.

## Local file coordination

The editor polls modification time, byte count and file number every three seconds. Changes trigger a byte comparison. A different notebook ID or a change while editing pauses saves. A clean notebook with the same ID reloads automatically. When the app becomes active, the editor also checks file contents even if all three attributes match. In-place changes between checks can still go unnoticed. A save checks the actual bytes independently.

On save, [Storage.swift](../Sources/MantaKit/Storage.swift) takes an advisory lock and compares the file against the original bytes, even when the timestamp did not change. It writes and checks a backup, stages the edited file beside the destination, verifies it, checks the original once more and uses a same-volume rename. If staging, the last check or the rename fails, the staged file is removed. The new backup is removed too when the original still matches the bytes that were read. It stays when the file changed or can no longer be read. The replacement file is owner-only. Custom attributes and permissions are not preserved.

Before the rename, the staged replacement is flushed with `F_FULLFSYNC`, which asks the drive to store everything it holds and waits for it. A volume that cannot do that gets `fsync`. An I/O error from the drive fails the save instead. A failed flush leaves the original. The backup of the previous version is written first and handed to its drive with `fsync`, as is its folder entry, so the flush of the replacement is expected to store both when they share a drive. That has not been tested. On separate drives the backup is not known to be stored when the rename happens. After the rename the notebook’s folder is flushed with `fsync`. That call does not wait for the drive, so after power loss the previous complete version can still appear under the name. An exported copy is flushed like a replacement, because exporting is the first save of a new meeting. Recovery checkpoints are not flushed. They run every few seconds, and power loss can cost the latest draft. The tests fix the order of these steps. Power loss itself has not been tested.

The verifier compares an already parsed snapshot to the local file in chunks of at most 256 KiB, checking the length, file identity and change time as well as the bytes. Backups, recovery notebooks and exports use a private sibling file while writing. After a byte comparison, an exclusive rename publishes a new file without replacing an existing one. ExFAT volumes have no such rename, and on macOS 27 neither do FAT volumes. There InkRelay reserves the name by creating an empty file, which the volume refuses when the name is in use. It checks that the file under that name is still the empty one it made, then moves the finished file onto it. A sync client can see the empty file in that moment, and a file that another program puts under the name between the check and the move would be replaced. If InkRelay stops between those steps, or the move fails and the empty file cannot be removed, the empty file stays under that name and can be deleted. A volume that refuses the exclusive rename for any other reason fails the write as before. A failed write or verification removes the temporary file. Abrupt process termination can leave a hidden temporary file, which the backup browser ignores. InkRelay removes a file named `.inkrelay-` followed by a UUID once it is a day old: beside a notebook when that notebook is opened, and in the backup and recovery folders at launch. Links, folders and other names are left alone.

An external writer can ignore the lock or race the last check. A disconnected tablet may also upload later. Wait for one device to finish before editing on another. No network service or cloud conflict resolver runs inside InkRelay.

## Recovery

1. Stop editing on both devices. Preserve copies of both versions outside the synced directory.
2. Open **File → Browse Backups & Drafts…**. Select the version by name and time. The preview shows the committed page and any unfinished text separately.
3. Choose **Restore as New Notebook**. Review all pages, fix text placement if necessary and save to a fresh filename outside the sync folder. Verify the result before importing it into Partner.
4. If needed, use **File → Show Backups in Finder**. Earlier UUID-only backups appear under **Earlier backup** in the browser.

[DraftStore](../Sources/InkRelay/Recovery.swift) writes into a session directory under `~/Library/Application Support/InkRelay/Recovery`. Each checkpoint writes and verifies a new baseline only when the notebook revision changes. It atomically replaces a small manifest with the baseline identifier, page, draft text, location, formatting and ink warning. A crash before replacement leaves the previous manifest usable. A newly created baseline can remain unreferenced if a write is interrupted. Invalid manifests are skipped. Checkpoints wait for input method composition to finish and have a 16 MiB manifest limit. Keep the recovery directory private.

Before writing a notebook, InkRelay attempts another checkpoint to cover edits since the timer fired. Failure to create that checkpoint still allows a save to a writable destination. If the app stops after the final rename but before cleanup, the recovery browser may also offer the just-saved content. Compare the saved notebook before restoring a separate copy.

Cleanup removes the draft manifest first. The browser skips missing, empty, oversized and symlinked baseline files. A forced quit can leave an unreferenced baseline in the private draft folder or a hidden `.inkrelay-*` staging file beside a destination. Neither is offered as a complete recovery draft. At launch, [Housekeeping](../Sources/InkRelay/Housekeeping.swift) removes both from session folders once they are a day old. It skips the session in use and the baseline a readable manifest names. A folder whose manifest cannot be read, or is a link, is not touched at all. An empty session folder goes once it is a day old.

Recovery is separate from notebook autosave. It cannot recover edits made before the first successful checkpoint or changes made after the latest one. A recovered draft stays local until a successful save or deliberate discard. Discarding a recovery draft does not remove backups.

Each manual save keeps a backup. Within one open session, autosave keeps the first pre-save backup and the most recent rollback point. An older intermediate backup is removed only if it still matches the corresponding bytes of the notebook. Treat these files as confidential and monitor disk use, especially if you choose short intervals.

At launch, backups older than the period in Settings move to the Trash. The default is 30 days. The five most recent backups of each notebook stay whatever their age, and **Forever** keeps every backup. Backups are grouped by the notebook’s `FILE_ID`, read from each copy, together with the name the notebook had when it was saved. Two notebooks with the same name do not share a group. A notebook duplicated in the Finder keeps its `FILE_ID` but has another name, so it has five of its own, and so does a notebook after it is renamed. A backup that does not open as a notebook is never moved. A backup dated in the future stays and takes none of the five places. A backup put back from the Trash keeps its date, so it moves again at the next launch. The pass runs once per launch on the main actor and opens the copies only when at least one is past the period.
