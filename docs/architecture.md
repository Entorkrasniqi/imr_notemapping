# ScriptumOS — Architecture

## 1. What it is

A personal, local-first mind-mapping app for macOS. You make **boards**: an
infinite canvas of rich-text **notes** joined by **arrows**. Each board also
has a **files sidebar** — PDFs, Word and PowerPoint files, EPUBs, images,
text, Markdown and web links — with a reader beside the canvas, so you can
read a source and take notes on it side by side.

There is no server, no account and no sync. One person, one Mac. Everything
lives in one folder (see `database.md`).

It used to be a Next.js + Supabase + Stripe web app with a thin native
client. That was retired in December 2026; the last commit that has it is the
git tag **`web-final`** (`git checkout web-final`).

## 2. Tech stack and why

| Choice | Why |
| --- | --- |
| Swift, SwiftUI + AppKit | Native feel, no runtime to ship. AppKit where SwiftUI can't do the job (the canvas, text editing, PDF/web views). |
| System SQLite (`import SQLite3`) | A single-file database with real transactions, shipped with macOS. No dependencies. |
| No third-party packages | Nothing to update or audit; the sandbox profile stays small. |
| PDFKit, WebKit | Apple's own PDF and web engines, for PDF and EPUB. |
| Tiptap JSON for note content | The format the old web app stored, so imported notes open unchanged. |
| App Sandbox + Hardened Runtime | Limits what a bad file or a bug can reach (see `SECURITY.md`). |

Deployment target macOS 13; builds are universal (Apple Silicon and Intel).

## 3. Shape

```
macos/NoteMap/
  App/          AppModel (which screen is showing, owns the library),
                NoteMapApp (window, menu commands, import sheet)
  Dashboard/    The board list
  Board/        BoardStore (one open board), CanvasView (the canvas),
                EdgeGeometry (arrow routing), BoardView (sidebar + reader + canvas)
  Editor/       The note editor and TiptapConverter
  Files/        The files sidebar, reader tabs and one viewer per file kind
  Persistence/  LibraryStore (actor over SQLite), SQLiteDatabase (thin wrapper)
  Model/        Plain data: notes, arrows, JSONValue, note content helpers
  Theme/        Light / dark / blueprint
  Import/       One-time import from the old Supabase project (temporary)
```

State flows one way. `AppModel` holds the `LibraryStore` and the open
`BoardStore`. `BoardStore` and `FilesModel` are `@MainActor` observable
objects the views read; they call the `LibraryStore` actor to read and write.
Nothing outside `Persistence/` touches SQLite.

## 4. Data flow

**Opening a board.** `BoardStore.load()` asks `LibraryStore.loadBoardContents`
for the notes and arrows; `FilesModel.load()` lists the board's files.

**Editing.** Moving, resizing, creating or deleting a note, and editing its
text, mark rows dirty in `BoardStore`. 400 ms after the last change the dirty
rows are written in **one transaction** (`LibraryStore.apply`), so a failed
save writes nothing. Leaving the board and quitting also flush
(`AppDelegate` waits for pending saves). Undo history is in memory and is not
persisted.

**Notes.** A note's content is a Tiptap document stored as JSON text.
`TiptapConverter` turns it into attributed text for the editor and back;
anything the editor can't edit (tables, mentions, …) passes through
untouched. Images live inside the note as base64 (capped at 8 MiB each).
Code blocks are stored as `codeBlock` nodes with a `language`; their boxes and
syntax colors (`Editor/CodeSupport.swift`) are drawn on screen only and never
saved.

**Arrows.** Stored with the React Flow handle ids the web app used
(`right-0.5`, `top-left`, …) so imported arrows attach at the same points.

## 5. Files and readers

Adding a file: `FileIdentifier.identify` reads the file's **contents** (not
its name) to decide what it is, then `LibraryStore.addFile(copying:)` copies it
into `Files/<board>/<id>.<ext>` — a name the library generates — and records
it. Removing it deletes the copy.

| Kind | Reader | Notes |
| --- | --- | --- |
| PDF | PDFKit (`PDFReaderView`) | Find, zoom, password prompt |
| Image | `ImageReaderView` | Fit / actual size / zoom |
| Text, Markdown | `NSTextView` (`TextReaderView`, `MarkdownRenderer`) | Markdown is parsed by us; raw HTML is shown as text |
| Word | `DocxRenderer` | Reads styles and numbering itself |
| PowerPoint | `PowerPointDeck` | Slide text, bullets, tables, notes, in presentation order |
| EPUB | `EpubBook` + `WKWebView` | Unpacked to the cache; JavaScript off; no network loads |
| Link | the default browser | |

`ZipArchive` is the one zip reader behind Word, PowerPoint and EPUB.

Two choices worth knowing about. Apple's own `.docx` importer ignores
paragraph styles (headings and bullets came out as plain lines), so Word is
rendered by `DocxRenderer`. And Quick Look can't preview a `.pptx` inside a
sandboxed app — it shows one small picture of slide 1 — so PowerPoint is read
directly and shows text only.

## 6. Tests

About 150 XCTest cases in `macos/NoteMapTests/`: the data layer (including
mutation-checked atomic saves and foreign keys), the importer against a stub
server, file detection, the zip/Word/PowerPoint/EPUB/Markdown readers, the
files model, and off-screen renders of the real views that are read back with
OCR. See `DEVOPS.md` §4.

## 7. What we are not doing

- **Sync, accounts, sharing, billing.** Out of scope for a personal app.
- **Windows, Linux, iOS.** Mac only.
- **Editing files.** The sidebar is for reading; the originals are never
  modified.
- **Reproducing Office layout.** Word and PowerPoint show their text and
  structure, not exact pages or slides.
