# ScriptumOS — Roadmap

## Where things stand

The project started as a web app (Next.js, Supabase, Stripe) with a thin
native client. In December 2026 it became a **Mac-only, local-first desktop
app for personal use**; the web app was retired. Its last commit is the git
tag `web-final`, and the old phase-by-phase plan lives in that tag's
`docs/roadmap.md`.

### Done

- **Local data layer.** SQLite library in the app's container, atomic saves,
  versioned schema, daily backups (`database.md`).
- **No backend.** Login, Stripe, the Pro plan and the board limit are gone.
- **One-time import** from the hosted Supabase project (`NoteMap/Import/`).
- **Files sidebar and readers.** PDF, images, text, Markdown, Word,
  PowerPoint, EPUB and links, in tabs beside the canvas (`architecture.md` §5).
- **Web app retired.** Web code, Stripe, web CI and the Supabase migrations
  were removed; docs and CI rewritten for the Mac app.

### To do, in order

1. **Run the import** (`File ▸ Import from Supabase…`) with your own
   password, and check every board, note, arrow and file against the web app.
   The importer has only been tested against a stub server, never the real
   project.
2. **Then remove the importer:** delete `macos/NoteMap/Import/`,
   `SupabaseImporterTests.swift`, `StubURLProtocol.swift` (if nothing else
   uses it) and the menu item, delete `.env.local`, and drop the
   `Config/Supabase.xcconfig` line from `macos/.gitignore`.
3. **Decide on `network.client`.** Test the EPUB reader with that entitlement
   removed (a sandboxed web view often needs it). If EPUB still renders,
   remove the entitlement and the app can't connect out at all; if not, keep it
   and say so in `SECURITY.md`.
4. **Switch off the hosted leftovers** when you're ready: the Vercel
   deployment, the Stripe account and webhook, then the Supabase project last
   (it is your only off-site copy of the old data until the import is
   checked).

### Ideas, not committed to

- Show images in Word documents and slide thumbnails in PowerPoint files.
- Full-text search across a board's files.
- Export a board (notes and arrows) to Markdown or PDF.
- Auto-update, and signing/notarization, if the app is ever shared.

## Git convention

Small commits with a type prefix: `feat:`, `fix:`, `docs:`, `test:`, `ci:`,
`chore:`. Mac-only changes use the same prefixes; CI runs the Mac workflow
only for changes under `macos/`.
