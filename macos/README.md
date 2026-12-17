# ScriptumOS for Mac

ScriptumOS is a native macOS app (SwiftUI + AppKit) for mind-mapping: boards
you pan and zoom, with rich-text notes you move, resize and connect with
arrows, and a files sidebar for the papers, documents and links you're working
from. It's built as a **universal binary** (Apple Silicon and Intel) and runs
on macOS 13 Ventura or later (the arrow-key shortcuts in the files list need
macOS 14). The window is at least 900 pt wide.

The app ships as `ScriptumOS.app` (bundle id `com.scriptumos.ScriptumOS`).
The Xcode project, target, scheme, and source folders are still named
`NoteMap`.

It is a **personal, offline, single-user app**: there is no account and no
server. Everything lives on your Mac. The only time it talks to the network is
the one-time import below; nothing you open in the reader loads from the web.

## Where your data is

The app is sandboxed, so its library is inside its container:

```
~/Library/Containers/com.scriptumos.ScriptumOS/Data/Library/Application Support/ScriptumOS/
  library.sqlite        boards, notes, arrows, file records
  Files/<board>/<file>  attached PDFs, images, documents
  Backups/              library-YYYY-MM-DD.sqlite, one per day, last 14 kept
```

**File ▸ Show Library in Finder** opens that folder. To restore a backup,
quit the app and copy a `Backups/library-….sqlite` over `library.sqlite`
(delete `library.sqlite-wal` and `library.sqlite-shm` next to it). Backups
cover the database only; attached files are covered by Time Machine.

## Setup

Open `NoteMap.xcodeproj` in Xcode 16 or later, pick the **NoteMap** scheme and
**My Mac**, and press Run. There is nothing to configure.

To install it in Applications with a shortcut on your Desktop (run again after
code changes to update it):

```sh
sh macos/scripts/install.sh
```

## Files and reading

Each board has a files sidebar on the left (**Files** in the toolbar, or
⌃⌘S, collapses it). Add files with the sidebar's buttons, **File ▸ Add Files to
Board…** (⇧⌘O), or by dragging them in; add a web address with the link button.
Double-click a file (or press Return) to read it in a tab beside the board;
selecting text works as in any app, so a quote can be copied into a note.

| Kind | Shown as |
| --- | --- |
| PDF | PDFKit: page count, zoom, find (with highlights), password prompt |
| Images (PNG, JPEG, GIF, WebP) | fit / actual size / zoom |
| Text, Markdown | text; Markdown is rendered (headings, lists, code, links; raw HTML is shown as text, images as their description) |
| Word (.docx) | headings, bold/italic/underline, bulleted and numbered lists, links, tables. Images show as “[image]”; text boxes, headers, footers and footnotes are left out |
| PowerPoint (.pptx) | each slide's title, bullets, tables and speaker notes, in presentation order. Layout, images and animations aren't shown ("Open in Default App" for those) |
| EPUB | chapter by chapter with the book's own styling; scripts are off and nothing loads from the internet |
| Links | open in your browser |

A file's kind is decided by its **contents**, not its name, so a PDF named
`.txt` is still a PDF, and a renamed zip is refused. Old binary `.doc`/`.ppt`,
SVG, and anything else unrecognised is turned away with a message. Files are
**copied** into the library (the original is never touched); removing one from
the board deletes the copy. Limit: 512 MB per file.

## Code in notes

Code sits in a shaded box, in a monospaced font, with its syntax colored (Java,
Python, JavaScript, TypeScript, Swift, C++ and C). Three ways to make one:

- **Paste it.** Text that looks like code becomes a code box by itself; ⌘Z
  turns it back into plain text. A short one-line snippet pasted into a sentence
  stays in the sentence.
- **Type** three backticks and a space, or a language name and Return
  (```` ```java ````).
- **Select lines** and press the `</>` button or ⌥⌘C. The same turns them back.

To carry on below a box, press **Tab** at the end of its last line of code.
(Return on two blank lines, or ↓ at the very end of the note, do the same.)

Inside a box, the language menu in the toolbar corrects a wrong guess, Return
keeps the indentation, Tab (anywhere else) and ⇧Tab indent by four spaces, and
autocorrect and bold/color formatting are off.

## Importing your boards from the old web app

**File ▸ Import from Supabase…** copies every board, note, arrow and file from
the hosted Supabase project the web app used. It is read-only toward Supabase,
keeps the original ids, and is safe to run again (boards already in the library
are skipped, so nothing you edited locally is overwritten). The `NoteMap/Import/`
folder exists only for this; delete it (and the menu item) once you've
imported and checked your boards.

## Building for Intel and Apple Silicon

Release builds are universal (`arm64` + `x86_64`); Debug builds only compile
for the Mac you're on. To produce a universal app:

```sh
xcodebuild -project NoteMap.xcodeproj -scheme NoteMap -configuration Release \
  -derivedDataPath build archive -archivePath build/ScriptumOS.xcarchive
lipo -archs build/ScriptumOS.xcarchive/Products/Applications/ScriptumOS.app/Contents/MacOS/ScriptumOS
# → x86_64 arm64
```

Or use **Product ▸ Archive** in Xcode.

### Giving it to other people

The project signs with "Sign to Run Locally", which is fine on your own Mac.
Other Macs will block an app that isn't signed with a Developer ID and
notarized. Once you have an Apple Developer account:

1. In the NoteMap target's **Signing & Capabilities**, choose your team.
2. Archive, then use **Distribute App ▸ Direct Distribution** in the Organizer.
   This signs with Developer ID and notarizes in one step.

Until then, testers can open the app with right-click ▸ Open (on macOS 15 and
later: System Settings ▸ Privacy & Security ▸ Open Anyway).

## How it works

- **`Persistence/`** — `LibraryStore`, an actor over SQLite (the copy that ships
  with macOS, no dependencies). Every save is one transaction, so a failure
  writes nothing. The schema is versioned with `PRAGMA user_version`; to change
  it, append a migration to `LibraryStore.migrations` and never edit one that
  has shipped.
- **`Files/`** — the sidebar (`FilesSidebar`, `FilesModel`), the tabbed reader
  (`ReaderPane`) and one viewer per kind. File kinds are detected in
  `FileFormat.swift`; `ZipArchive` is a small, bounded zip reader (no
  encryption/zip64, zip-slip and size-bomb protection) that Word, PowerPoint and
  EPUB all go through. `DocxRenderer`, `PowerPointDeck` and `EpubBook` read the
  Office/EPUB XML directly: Apple's own .docx importer drops paragraph styles,
  and Quick Look can't preview a .pptx inside a sandboxed app (it falls back to
  one small picture of the first slide).
- **`Board/`** — the canvas and `BoardStore`, which tracks which notes changed
  and saves only those, 400 ms after the last edit (and on leaving a board or
  quitting).
- **`Editor/TiptapConverter.swift`** converts a note's stored Tiptap JSON to the
  text the native editor edits, and back. Notes stay in that format on disk, so
  notes imported from the web app open exactly as they were. Anything the
  editor can't edit (tables, mentions, …) passes through untouched.
- **`Board/EdgeGeometry.swift`** routes arrows. Edges store the handle ids
  React Flow used on the web (`right-0.5`, `top-left`, …), so imported arrows
  attach to the same points.

## Notes on behaviour

- **Trackpad**: two-finger scrolling pans and pinching zooms. A mouse wheel
  zooms, and ⌘-scroll always does.
- **New note**: press ⌘↩ or ⌘N, or double-click the canvas. While a note is
  open, ⌘↩ saves and closes it, so ⌘↩ again starts the next one.
- **Deleting a note**: hover over it and click the ✕ in its corner (or select it
  and press Delete). ⌘Z brings it back.
- **Undo on the canvas** restores positions, sizes, and which notes exist, but
  keeps any text you've typed since.
- **Paste from other apps** keeps bold, italic, underline, strikethrough,
  alignment, and the toolbar's own colors, and drops other fonts and sizes.
  Code is pasted as its exact text (see "Code in notes").
  Copy and paste between notes keeps everything.

## Tests

```sh
xcodebuild test -project NoteMap.xcodeproj -scheme NoteMap -destination 'platform=macOS' \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 60
```

(The timeout flags keep a stuck test from hanging the run.) Besides unit tests,
`ReaderRenderTests` draws the real sidebar and readers off-screen, reads the
pixels back with OCR to check the text is actually visible, and saves PNGs to
the app container's temp folder (`…/Data/tmp/ScriptumOS-snapshots/`) so you can
look at them. The Word, PowerPoint and EPUB fixtures in `NoteMapTests/Fixtures/`
are real files made by python-docx / python-pptx and a hand-built EPUB;
`scripts/make-test-fixtures.py` regenerates them.

The Tiptap fixtures in `NoteMapTests/` are in the exact shape Tiptap's
`getJSON()` produced for the old web app's editor (they were checked against
its real schema before the web app was retired; that code is at the git tag
`web-final`), and the edge-routing expectations were captured from React
Flow's own `getSmoothStepPath`.
