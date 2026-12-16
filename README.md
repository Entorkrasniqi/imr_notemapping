# ScriptumOS

A personal, local-first mind-mapping app for macOS. Boards are an infinite
canvas of rich-text notes joined by arrows, with a files sidebar (PDF, Word,
PowerPoint, EPUB, images, text, Markdown, links) and a reader beside the
canvas. Everything is stored on your Mac; there is no account and no server.

The app lives in [`macos/`](macos/README.md): SwiftUI + AppKit, no
third-party dependencies, universal binary (Apple Silicon and Intel),
macOS 13 or later.

```sh
open macos/NoteMap.xcodeproj        # Run: scheme NoteMap, My Mac
sh macos/scripts/install.sh         # build and install to /Applications
```

## Docs

- [`macos/README.md`](macos/README.md) — building, where your data is, the
  files sidebar, importing from the old web app
- [`docs/architecture.md`](docs/architecture.md) — how the app is put together
- [`docs/database.md`](docs/database.md) — the SQLite library, backups,
  migrations
- [`docs/SECURITY.md`](docs/SECURITY.md) — sandbox, opening untrusted files
- [`docs/DEVOPS.md`](docs/DEVOPS.md) — tests, CI, releases
- [`docs/roadmap.md`](docs/roadmap.md) — what's done and what's next

## The old web app

This repository used to be a Next.js + Supabase + Stripe web app. It was
retired in December 2026. The last commit that contains it is the tag
`web-final`:

```sh
git checkout web-final
```

`research_notes/` and `reports/` are market research from the web-app days.
