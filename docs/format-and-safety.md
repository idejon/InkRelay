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

An export adds a fresh active header and footer. **Old blocks remain in the file**, including prior text and identifiers. Exporting or erasing content does not redact it. Repeated updates grow the file. InkRelay does not compact unknown records.

## Meeting notes

[WritingGuide](../Sources/MantaKit/WritingGuide.swift) checks the paper layer for regularly spaced horizontal lines and finds a starting position below existing content. Opening a page places the insertion point without creating a file record. While editing, the preview hides the selected text raster and draws live text over the original paper. The stored page is unchanged until the edit is applied.

The editor and renderer use TextKit at the same logical width. One point maps to four device pixels before zoom. [WritingSession](../Sources/InkRelay/WritingSession.swift) manages selection, typing and list commands. [Typography](../Sources/InkRelay/Typography.swift) measures the block and produces a grayscale raster. A block that exceeds the page or would cover another main-layer object stays in the editor for correction.

[MeetingText](../Sources/MantaKit/MeetingText.swift) writes the string, including literal list markers, to a rectangular text record. The native record has one nominal font size. A separate, unreferenced block just before the path table stores bounded JSON style runs indexed by record and UTF-16 range. The reader checks coverage and restricts fonts, sizes and tones. Missing or invalid style data falls back to plain text. A device rewrite can drop this block. Removing an InkRelay block retires its reserved rectangle and clears its pixels without renumbering other paths.

New meetings carry a small unreferenced `IRMEET01` block immediately before the final footer. InkRelay preserves this marker when it writes the next generation of a meeting. It allows repeated saves of text and new pages with the existing backup and conflict checks. An imported notebook without the marker, including a meeting whose footer the tablet replaced, requires a new copy for these operations. The marker is a format convention and supplies no authentication.

## Safety boundaries

- Standard, portrait N5 pages only. Unknown recognition state, vector layouts or hidden main layers can prevent editing. Some unsupported pages display an error while other pages remain accessible.
- Existing single-line text replacements can be saved in place. New record geometry is inferred, so insertion into an imported notebook requires a separate export. The app has no freehand drawing tool.
- Moving or erasing a rectangle changes pixels. Old stroke geometry would become misleading, so an ink export drops `TOTALPATH` for the entire affected page, including other layers. Untouched pages retain their path tables. The app refuses ink operations on pages with active text boxes. Treat ink exports as disposable. Review headings and links separately because their coordinates are not moved.
- Recognition uses the selected area without the paper template. The original handwriting remains when placing a transcription. Vision can misread text or be unavailable. Check the result before applying it.

## Local file coordination

The editor checks the open file's modification date every three seconds. A change triggers a byte comparison. It reloads only if there is no pending edit, draft or recognition operation. A changed timestamp with identical content is harmless. Updates that preserve timestamps can evade polling.

On save, [Storage.swift](../Sources/MantaKit/Storage.swift) takes an advisory lock and compares the file against the original bytes, even when the timestamp did not change. It writes and checks a backup, stages the edited file beside the destination, verifies it, checks the original once more and uses a same-volume rename. The replacement file is owner-only. Custom attributes and permissions are not preserved.

An external writer can ignore the lock or race the last check. A disconnected tablet may also upload later. Wait for one device to finish before editing on another. No network service or cloud conflict resolver runs inside InkRelay.

## Recovery

1. Stop editing on both devices. Preserve copies of both versions outside the synced directory.
2. Use **File → Show Backups**. Backups live in `~/Library/Application Support/InkRelay/Backups` with unique names. Sort by modification date.
3. Copy the relevant backup into an unsynced folder and open the copy. Verify all pages. Keep the backup in place until recovery is complete.
4. Use **Export Copy** with a fresh name and import that copy into Partner. Check it on the tablet before retiring any older version.

Backups are local files and are not automatically pruned. Treat them as confidential and manage disk use accordingly.
