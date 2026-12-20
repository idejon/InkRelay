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

`Notebook.applying` returns a new immutable snapshot. A plain single-line edit to an existing native box replaces one field, recalculates the nested lengths and redraws the reserved region with Core Text. The Mac font is a substitute. Spacing can change when the Manta lays out the line again. Avoid text over drawings.

The writer appends the new bitmap, layer descriptor, path table, page descriptor, footer and tail. Absolute offsets outside that branch remain valid. A second read checks the page count, page metadata, every edited-plane pixel and the complete path table before the snapshot can be saved. The optional [snformat check](../scripts/verify-interop.sh) separately validates the container and raster encoding. It does not prove that the tablet will accept every new text record.

### Page order and history

[PageEdits.swift](../Sources/MantaKit/PageEdits.swift) rebuilds the active, one-based page list. A new page gets a unique ID, an empty main layer and the selected background. White is the default. Surviving pages keep their original addresses, layers and text records. Deleting a page removes its references from the new footer. Historical blocks remain in the file, so deletion does not securely erase data or reclaim space.

The four-digit page numbers in heading, keyword and link indexes follow the surviving pages. This follows the index rules in [Supernote Editor](https://github.com/troussos/supernote-editor/blob/56fbfaf0b04f0fb84dbb117f311fc1eeea034762/snformat/edit_ops.py). The writer also adjusts matching keyword page numbers and the last-opened page. Review links that pointed to a deleted page on the tablet. InkRelay preserves the optional `DIRTY` field verbatim.

Each history entry records the page to show for undo and redo. An undo after autosave can restore a shorter file. Only snapshots derived from the same in-memory notebook can bypass the append-only prefix check. Both file identity and the full on-disk byte comparisons remain required.

An export adds a fresh active header and footer. **Old blocks remain in the file**, including prior text and identifiers. Exporting or erasing content does not redact it. Repeated updates grow the file. InkRelay does not compact unknown records.

### Page backgrounds

[PaperTemplate](../Sources/MantaKit/PaperTemplate.swift) follows the shared template layout documented by [Supernote Editor](https://github.com/troussos/supernote-editor/blob/56fbfaf0b04f0fb84dbb117f311fc1eeea034762/docs/FORMAT.md). The picker uses live portrait pages whose visible background references the same bitmap as the footer’s `STYLE_*` entry. It requires a built-in N5 name, zero `PAGESTYLEMD5`, a simple `BGLAYER` descriptor and a complete 1920 × 2560 RATTA_RLE decode. Legacy InkRelay white pages retain their existing style reference. New native white backgrounds use the transparent N5 run encoding.

Loading another notebook keeps only verified style names and compressed paper data in memory. Applying a choice reuses a matching shared bitmap or appends one if absent. Conflicting entries are rejected. The writer appends a background descriptor and a page descriptor, then updates the selected page reference in a new footer. Other page addresses and existing template data stay intact. A second read checks the template, metadata, main pixels, path records and typography. Existing text stays in place. New typing uses the refreshed writing guide.

The app never writes to MyStyle or updates the Manta’s defaults. Custom PNG and PDF styles have different storage requirements. They are excluded from selection and replacement. Confirm the tablet displays the changed page, retains other pages sharing the old style and can edit the result before using this feature on important notes.

## Meeting notes

[WritingGuide](../Sources/MantaKit/WritingGuide.swift) checks the paper layer for regularly spaced horizontal lines and finds a starting position below existing content. Opening a page places the insertion point without creating a file record. While editing, the preview hides the selected text raster and draws live text over the original paper. The stored page is unchanged until the edit is applied.

The editor and renderer use TextKit at the same logical width. One point maps to four device pixels before zoom. [WritingSession](../Sources/InkRelay/WritingSession.swift) manages selection, typing and list commands. [Typography](../Sources/InkRelay/Typography.swift) measures the block and produces a grayscale raster. A block that exceeds the page or would cover another main-layer object stays in the editor for correction.

[MeetingText](../Sources/MantaKit/MeetingText.swift) writes the string, including literal list markers, to a rectangular text record. The native record has one nominal font size. A separate, unreferenced block just before the path table stores bounded JSON style runs indexed by record and UTF-16 range. The reader checks coverage and restricts fonts, sizes and tones. Missing or invalid style data falls back to plain text. A device rewrite can drop this block. Removing an InkRelay block retires its reserved rectangle and clears its pixels without renumbering other paths.

InkRelay retains the optional `IRMEET01` marker on meetings for compatibility with older releases. All supported open notebooks use the same save path and keep their active file identifier. Only exporting a new file assigns a new identifier.

## Safety boundaries

- Standard, portrait N5 pages only. Unknown recognition state, vector layouts or hidden main layers can prevent editing. Some unsupported pages display an error while other pages remain accessible.
- New text records use inferred geometry. Test a duplicate on the tablet before editing important notebooks. The app has no freehand drawing tool.
- Moving or erasing a rectangle changes pixels. Old stroke geometry would become misleading, so a saved ink edit drops `TOTALPATH` for the entire affected page, including other layers. Untouched pages retain their path tables. The app refuses ink operations on pages with active text boxes. Autosave pauses until the user confirms a manual save or undoes the ink changes. Review headings and links separately because their coordinates are not moved.
- Recognition uses the selected area without the paper template. The original handwriting remains when placing a transcription. Vision can misread text or be unavailable. Check the result before applying it.

## Scheduling and saving

[Autosave](../Sources/InkRelay/Autosave.swift) schedules a single timer when the first unsaved change arrives. The default interval is 30 seconds. Subsequent typing does not reset that timer. Changing the interval reschedules pending work. Switching documents or quitting attempts an immediate save if autosave is enabled. New meetings need an initial save location.

The timer and ⌘S use the same verified save path. InkRelay builds a new snapshot from the live text, validates the active rectangle and updates the editor baseline only after a successful write. This preserves the text selection and native typing undo history. Each text session owns a separate AppKit undo manager. The toolbar checks it first, so undo can reverse an edit even when that edit cannot be written to the notebook. Moves register one inverse placement on drop. The editor checks the destination against the main layer and other text rectangles, excluding the current block, both on drop and on write.

The document history keeps a single checkpoint for a text session across repeated autosaves and tracks the affected page. Opening another document, saving a new meeting for the first time, or confirming a flattened ink save clears document history. Unplaced OCR results, unfinished input method composition and changes that require ink confirmation are excluded from autosave. Check the status bar after a failed write. Correct the problem and press ⌘S to retry.

## Local file coordination

The editor checks the open file's modification date every three seconds. A change triggers a byte comparison. It reloads only if there is no pending edit, draft or recognition operation. A changed timestamp with identical content is harmless. Updates that preserve timestamps can evade polling.

On save, [Storage.swift](../Sources/MantaKit/Storage.swift) takes an advisory lock and compares the file against the original bytes, even when the timestamp did not change. It writes and checks a backup, stages the edited file beside the destination, verifies it, checks the original once more and uses a same-volume rename. The replacement file is owner-only. Custom attributes and permissions are not preserved.

An external writer can ignore the lock or race the last check. A disconnected tablet may also upload later. Wait for one device to finish before editing on another. No network service or cloud conflict resolver runs inside InkRelay.

## Recovery

1. Stop editing on both devices. Preserve copies of both versions outside the synced directory.
2. Use **File → Show Backups**. Backups live in `~/Library/Application Support/InkRelay/Backups` with unique names. Sort by modification date.
3. Copy the relevant backup into an unsynced folder and open the copy. Verify all pages. Keep the backup in place until recovery is complete.
4. Use **Export Copy** with a fresh name and import that copy into Partner. Check it on the tablet before retiring any older version.

Each manual save keeps a backup. Within one open session, autosave keeps the first pre-save backup and the most recent rollback point. An older intermediate backup is removed only if it still matches the corresponding bytes of the notebook. Treat these files as confidential and monitor disk use, especially if you choose short intervals.
