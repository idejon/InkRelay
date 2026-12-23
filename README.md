<img src="docs/inkrelay.png" width="82" alt="InkRelay notebook icon" align="right">

# InkRelay

[![macOS](https://github.com/idejon/InkRelay/actions/workflows/ci.yml/badge.svg)](https://github.com/idejon/InkRelay/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache%202.0-13786d)](LICENSE)

Edit a Supernote Manta notebook on a Mac, then pick up the pen again on the tablet.

InkRelay reads native `.note` files. Start typing on the page, format a heading or turn selected paragraphs into a list. InkRelay updates both the text record and the pixels the tablet displays. The SwiftUI app runs locally. Supernote Partner handles file transport if you use a synced folder.

**Developer preview.** Start with a duplicate of a standard Manta notebook. This build targets N5 portrait pages in file format `20260016`. Unknown formats are rejected. Always keep a backup outside the sync folder.

![InkRelay editing synthetic meeting notes on macOS](docs/editor.png)

## Build and run

Build with Xcode 26 or later. Xcode 16.4, with Swift 6.1, does not compile it. The app has no third-party runtime dependencies.

The build is for the Mac that makes it, Apple silicon or Intel. It is not a universal app. InkRelay needs macOS 15 or later. That is the oldest version the tests run on: CI runs them on macOS 26 on both, and on macOS 15 on Apple silicon. CI does not launch the packaged app on Intel or on macOS 15. Nothing has been run on macOS 14, and from 0.6.6 the app does not open there.

```sh
git clone https://github.com/idejon/InkRelay.git
cd InkRelay
swift test -c release
./scripts/deploy.sh
open "$HOME/Applications/InkRelay.app"
```

The script generates the icon and signs the local build ad hoc. There is no Developer ID or notarization requirement to compile the project locally.

### Updating without duplicate Spotlight results

Quit InkRelay and run `./scripts/deploy.sh` again. Deployment moves the signed build out of `.build`, replaces the previous copy at the same path and asks Launch Services and Spotlight to refresh InkRelay. If registration is unavailable during a remote build, double-click [refresh-spotlight.command](scripts/refresh-spotlight.command) in Finder from your Mac login session. The command retries registration without building or opening any notebooks.

By default deployment uses `~/Applications`. To keep an existing installation somewhere else, set `git config --local inkrelay.installDirectory "/path/to/containing folder"` before deploying. For a retired location you have already emptied, use `git config --local --add inkrelay.previousDirectory "/path/to/old folder"`. Deployment requests removal of stale registrations only at those empty app paths. It leaves installations in other folders alone.

For packaging without installation, use `./scripts/build-app.sh`. Avoid launching the temporary `.build/InkRelay.app` if you also have an installed copy.

## Pick up where you left off

InkRelay reopens the last saved notebook at the last page number by default. On the first launch after upgrading, it tries the most recent notebook macOS knows about. Opening a specific notebook in Finder takes priority. **Export Copy** keeps the original as the startup notebook. A new meeting becomes the startup notebook after its first save.

Turn off **InkRelay → Settings → On Launch → Reopen the last notebook and page** to clear the location. **File → Forget Supernote Folder** also clears it. InkRelay keeps the file location, a bookmark when available, notebook ID and page number in `~/Library/Application Support/InkRelay/Startup.json`. Unsaved work uses a separate local recovery draft.

If the file moved, became inaccessible or was replaced by another notebook, use **Open Notebook** on the welcome screen. If pages were deleted, InkRelay limits the remembered page number to the last available page.

Choose **File → Open Recent** to switch notebooks. Press **⌘F** to search typed text across the open notebook. Select a result to jump to the first match in that block. The search ignores case and accents and shows up to 500 matching blocks. Handwriting and retired text records are excluded.

## Take meeting notes

1. Choose **New Meeting** (⌘N) and start typing. On a notebook page, **Text** places the cursor below existing ink when space permits or resumes typing at the end of a page with one InkRelay text block.
2. Click to move the cursor, or drag across text to select it. Text wraps automatically. On regularly ruled templates, new text follows the line spacing. You can also drag across blank paper to set a narrower width.
3. Use the toolbar to style a selection or change what you type next. It includes headings, font, size, grayscale ink, bold (⌘B), italic (⌘I), underline (⌘U), strikethrough and alignment.
4. Choose bullets, numbers or a checklist. **Return** continues the list and keeps a bullet you typed as `-` or `*`. Press **Return** before an item’s text to add an empty item above it, or on an empty item to end the list. A numbered list that counts up by one stays in order when you add or remove an item. Numbers you chose yourself are left alone. Use **Tab** and **Shift-Tab** to indent and outdent. Use the checkmark button to toggle a task.
5. Click elsewhere, switch pages or press ⌘Return to apply the current edit. Delete all the text in an InkRelay text block to remove it. **Add Page** (⇧⌘N) opens a blank page ready for typing.
6. Press **⌘S** to save to the open notebook, including formatted text and new pages. For a new meeting, choose a filename and location the first time.

### Continue onto the next page

Keep typing at the end of a block. When the page fills, InkRelay inserts a matching page immediately after it and puts the cursor there. A long paste can add several pages. List markers and formatting carry over. A page break replaces one line ending between paragraphs. A paragraph too long for a page can split across a wrapped line.

Each page stays independently editable. Shortening a paragraph leaves the next page where it is. Later pages retain their original contents. The current page’s built-in template takes precedence over the **+** button’s default.

Turn off **InkRelay → Settings → Writing → Continue typing on a new page** to keep breaks manual. When a block overflows during a selection or with automatic continuation off, choose **Continue on New Page** in the formatting bar. For unsupported backgrounds, overlapping ink or a paste that needs more than 16 new pages, the draft stays in the editor. Adjust the placement or paste in smaller sections.

### Choose page templates

Click the template name in the bottom bar, such as **White**, or choose **Page → Page Template**. Right-clicking a thumbnail targets that page.

- **Change one page.** Select a background under its page number. Existing text and ink stay at their original positions. If the new rules have different spacing, existing lines may no longer align. Undo restores the previous background.
- **Add one page.** Open the arrow beside **+** and choose a template. The new page goes at the end.
- **Set a default.** Choose **New Page Template** for **+**, ⇧⌘N and Insert Before or After. The setting starts at White each time you open a notebook. It leaves your Manta preferences alone.
- **Get more choices.** Make a sampler notebook on the Manta with one page per favorite built-in template. Sync it, then choose **Load Templates from Notebook…** and select that file. InkRelay reads the sampler without saving to it. Loaded choices last while the current notebook is open. On reopening, the menu shows White and supported backgrounds in use on its pages.

A notebook contains the backgrounds it uses and may omit others in the tablet’s catalog. InkRelay leaves MyStyle and the device template library alone. For custom PNG or [PDF backgrounds](https://support.supernote.com/en_US/Tools-Features/using-pdfs-as-templates), hidden backgrounds and unfamiliar formats, change the template on the Manta. Test on a duplicate before syncing important notes.

### Organize pages

Use **⌥⌘←** and **⌥⌘→** to move between pages. Right-click or Control-click a thumbnail in **Pages** to insert a blank page before or after it, or choose **Delete Page…**. The command applies to the thumbnail you clicked, even when you are viewing a different page. For the current page, use the **Page** menu or right-click blank paper. The toolbar **+** button and ⇧⌘N still append a blank page at the end.

Check the page number in the confirmation dialog before deleting. InkRelay keeps at least one page. Use **⌘Z**, **⇧⌘Z** or the undo and redo arrows to reverse page changes, including after autosave, while the notebook is open. Deleting a page removes it from the active notebook. Earlier file data and backups can still contain the page.

### Move typed text

Click in a typed block, then choose **Move Text** beside the undo and redo arrows. The same action appears if a save or page change would place a new block over handwriting, or any block over another block.

- Drag the highlighted block, or click a blank spot to place its top-left corner.
- Pull the right handle to resize. To move and resize together, drag across a new area starting outside the block. Text wraps to the new width.
- An occupied destination leaves the draft in place. Try another spot or press **Esc** to cancel the move and keep typing.

### Handwriting on typed text

Pen marks made on the Manta inside a text block stay where they were drawn when you edit the block on the Mac. Ticks beside list items, underlines and lines struck through words are kept. Only the text is drawn again, around and over them. While the block is open for typing, the marks stay visible under the text.

- The marks do not follow the text. The Mac and the Manta lay text out differently, so a tick can end up beside another line after an edit. When you delete or move a block, its marks stay on the page.
- A block that stays in place can grow over handwriting, which is kept under the text. A new block needs blank paper. So does a moved block, except where it overlaps the place it is leaving.
- The part of a mark that was hidden behind a letter is not in the page image, so it cannot be kept. If the text moves, the mark can show small gaps there. The stroke itself is still stored in the notebook.
- Where a mark touches letters that the Manta drew, a sliver of those letters beside the mark can stay on the page. The same can happen to a letter within a few pixels of a very small mark, such as a dot.
- In a notebook last saved by InkRelay 0.6.6 or earlier, text typed on the Mac is stored in the same pixel values as pen ink. InkRelay then goes by the bounds of each pen stroke. A mark that touches no letter is kept exactly. Where a mark touches letters, the touching letters stay with it until the Manta draws the text again.

InkRelay 0.6.6 and earlier removed handwriting inside a block when the block was edited. 0.7.0 keeps it. This was checked on synthetic pages and on one notebook that came back from a Manta with six black pen marks inside a block. How the Manta shows a page after such an edit, and marks made with other pens, are [not yet confirmed](docs/release-checklist.md#handwriting-on-a-text-block).

The arrows undo and redo live typing, formatting, moves and applied page edits. **⌘Z** and **⇧⌘Z** do the same while the notebook window is in front. A search field, a sheet, a save panel, another window or a character still being composed keeps its own undo. The **Edit** menu’s Undo and Redo items are unchanged. They follow the text you are typing in, so they can be dimmed while the keys still work. A full drag counts as one action. Undoing an earlier page edit returns you to that page. For handwriting, use **Ink** and review the limitations below.

### Page zoom and full screen

**Writing** starts at 125% of Fit Page in a window and 160% in full screen, limited to the available width. Use the green window button to enter full screen. The Pages sidebar starts hidden there. Toggle it with **⌥⌘S** or the sidebar button. InkRelay remembers the two sidebar positions separately during your session.

Use the zoom menu at the bottom right, pinch on the trackpad, or choose a command from **View**.

| Shortcut | View |
| --- | --- |
| ⌘0 | Fit Page for a complete overview |
| ⌘1 | Fit Width for the largest page without horizontal scrolling |
| ⌘2 | Writing for automatic sizing |
| ⌘+ / ⌘− | Zoom in or out by 10 percentage points |

Zoom changes only the Mac view. The Manta page stays at 1920 × 2560 pixels, with the same line breaks and text positions. Typing scrolls the current line into view.

### Autosave

Autosave is **on by default**. After the first change, InkRelay saves the open file within 30 seconds, including text still being typed. Use **InkRelay → Settings** (⌘,) or the **Autosave** menu in the status bar to turn it off or choose 5, 15, 30, 60, 120 or 300 seconds. The status bar shows the last successful autosave or explains why a change is still unsaved.

InkRelay checks for local changes while you work and compares the open file again when you return to the app. If the file changes on disk while you are editing, saving pauses. Use **Export Copy** to preserve your edits before reloading. Moving, duplicating or erasing ink pauses autosave because it removes stroke history for that page. On pages with editable text, the Ink panel explains why these tools are locked. Use the Manta to erase individual strokes. Choose **Save** to confirm or **Export Copy** to keep a separate version.

InkRelay verifies each new backup, recovery notebook and exported copy before it appears with its final filename. If a write fails, check available disk space and folder permissions before retrying. On a full or read-only volume the save is refused, the notebook keeps its earlier contents and your typing stays in the editor. Use **Export Copy** to put your edits on another volume. From 0.6.6, **Export Copy** and the first save of a new meeting also work on ExFAT and FAT32 volumes, the usual formats of SD cards and USB drives. This was tested on disk images, not on a real card or drive. Where the volume itself cannot refuse a name that is in use, the new name is held by an empty file for a moment before the verified notebook takes its place. A file that another program puts under that name in that moment would be replaced. A save that fails after its backup was written removes that backup while the original is unchanged, so retries do not pile up copies.

A question that would discard work or save flattened ink over the original has no default button. Click its action to confirm or press **Esc** to cancel. Autosave waits while the question is open.

Before a saved or exported notebook takes its name, InkRelay asks the drive to store it. On a volume that cannot wait for the drive, the file is handed over without that wait. The backup of the previous version is handed to its drive first. Sudden power loss has not been tested.

To experiment without changing the synced file, duplicate it first. **Export Copy** leaves the original open with its current autosave setting. View local backups under **File → Browse Backups & Drafts…**.

Backups older than 30 days move to the Trash when InkRelay opens. The five most recent backups of each notebook always stay. A duplicate under another name counts as its own notebook. A backup that does not open as a notebook is left where it is. Change the period or choose **Forever** under **InkRelay → Settings → Backups**. Hidden temporary files left by an interrupted write are removed once they are a day old.

**Device testing** covers single-line replacement and a [three-page numbered list](docs/release-checklist.md#device-results) created on the Mac. The tablet edit and added handwriting survived a second Mac save. The Manta changed the layout of the edited text and removed Mac-specific formatting data on both pages it modified. Keep a separate Mac copy if exact typography matters. Page deletion and template changes still need device testing.

### Recover a meeting

InkRelay periodically saves a private recovery draft while changes are pending, even for an unnamed meeting or when notebook autosave is off. A checkpoint is scheduled two seconds after the first change. InkRelay also tries to capture the latest edits before each manual save, autosave and first export of an untitled meeting. The most recent keystrokes can be lost if the app stops before the next checkpoint finishes.

After an interruption, InkRelay offers the **Backups & Drafts** browser. You can also open it from **File**. Select a version to preview pages. Unsaved text appears separately because it may be too long to fit on the page. Choose **Restore as New Notebook**, review the contents and save with a new filename. The original stays in place. Cancel leaves recovery drafts available for later.

![Previewing a synthetic meeting in the recovery browser](docs/recovery.png)

Backups and recovery data may contain confidential text and older notebook content. They stay in your Mac account under `~/Library/Application Support/InkRelay/`. A backup that moved to the Trash stays readable there until the Trash is emptied, by you or by the Finder’s own setting. A backup you put back keeps its date and moves again the next time InkRelay opens. Copy it elsewhere or choose **Forever** first. A successful save or explicit discard clears the active recovery draft. Read the [recovery guide](docs/format-and-safety.md#recovery) for limitations.

## Try a round trip

On the first open or save dialog, InkRelay explains why it needs access before looking inside Supernote Partner’s protected container.

- **Use Note Folder** lets InkRelay locate the current user’s folder under `~/Library/Containers/com.ratta.supernote/Data/Library/Application Support/com.ratta.supernote/<account>/Supernote/Note`. macOS may show its own permission dialog. If automatic discovery fails or multiple accounts match, choose the **Note** folder inside **Supernote**. You can drag it from Finder into the picker.
- **Individual Files Only** skips automatic discovery. **Cancel** dismisses the request without saving a new preference.
- **File → Choose Supernote Folder…** remembers a specific folder on this Mac. **File → Forget Supernote Folder** clears the remembered location and switches to individual files. macOS controls access separately and may ask again, especially after an app update.

Selecting a folder does not change any notebooks.

1. Duplicate a disposable notebook on the Manta. Put a short text box on the main layer away from handwriting. Close it and let sync finish.
2. Open the downloaded duplicate in InkRelay. Click the text, change the line without formatting it and press ⌘Return. Check the page before saving.
3. **Save** backs up the original and replaces the local file. **Export Copy** creates a separate notebook with a fresh active file ID. Export keeps the original open.
4. Wait for Partner to finish transferring the file. On the Manta, check the visible line and tap into the box. Type a few more words. Close the notebook and sync again.
5. When the local file changes, InkRelay reloads a clean document. If you have a draft or applied edits, you can export them or reload the external version.

Use one writer at a time. InkRelay cannot see pending remote edits, merge conflicting notebooks, or confirm cloud delivery. [Recovery and sync details](docs/format-and-safety.md#recovery).

## What works today

| Tool | Behavior | Limits |
| --- | --- | --- |
| Plain text | Edit an existing main-layer text box and keep other path records intact | A plain single-line edit reuses the original bounds. The text in the rectangle is drawn again. [Handwriting in it is kept](#handwriting-on-typed-text). |
| Meetings | Type paragraphs, lists and individual sentences in separate blocks | Experimental. Blocks must fit the page and stay clear of other blocks. A new or moved block needs blank paper. Paste inserts plain text. |
| Ink | Drag a rectangle, then erase or click a destination to move or duplicate | Main-layer pixels only. Saving ink edits flattens stroke history on edited pages after confirmation. Pages with native text boxes are protected. |
| Recognize | Select handwriting, review Apple Vision's transcription, then copy or place it on blank paper | Experimental. Recognition depends on local Vision support and handwriting quality. Place the transcript on a page before saving. |
| Review | Browse thumbnails, zoom, undo and redo text and page changes | Standard portrait pages with built-in RLE backgrounds. No PDF, custom PNG template, or real-time recognition support. |

The file limit is 256 MiB. There is no Notability conversion, cloud login, network client, or telemetry in the app.

## Engineering notes

The first device experiment changed the encoded text, yet the tablet still showed the old sentence. A second experiment also replaced the rendered rectangle. The tablet displayed the edit, accepted a longer sentence and returned it in a new record. The original record was still present.

That result shaped the [Swift codec](Sources/MantaKit) and its [regression tests](Tests/MantaKitTests). The reader follows the final footer and matches active text rectangles. The writer rebuilds the latest same-page edit from a known boundary, reopens the result and compares the decoded pixels and path records. The [long meeting test](Tests/MantaKitTests/RecoveryTests.swift) checks that 120 autosaves on one page take about the same space as one final save. Test notebooks are generated in memory. The screenshot above also uses synthetic data.

- [File layout, safety decisions and limitations](docs/format-and-safety.md)
- [Proposed 1.0 release checklist](docs/release-checklist.md)
- [Build, test and contribute](CONTRIBUTING.md)
- [Report a problem without sharing a notebook](SECURITY.md)

## Credits and license

Written by [Jon Ide](https://github.com/idejon). Licensed under [Apache 2.0](LICENSE).

- [troussos / Supernote Editor](https://github.com/troussos/supernote-editor) provides the **snformat** backend used for independent interoperability checks. Its [format research](https://github.com/troussos/supernote-editor/blob/56fbfaf0b04f0fb84dbb117f311fc1eeea034762/docs/FORMAT.md) informed the Swift reader and raster codec.
- [jya-dev / supernote-tool](https://github.com/jya-dev/supernote-tool) provides the foundational Supernote format research acknowledged by that project.

InkRelay implements its own native text writer in Swift. The optional Python verifier runs separately. See [NOTICE](NOTICE) for attribution. InkRelay is independent of Ratta and Supernote.
