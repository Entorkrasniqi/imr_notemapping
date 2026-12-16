# ScriptumOS — notes for coding agents

A native macOS app in `macos/` (SwiftUI + AppKit, no third-party packages).
The old Next.js/Supabase web app is gone from the tree; it lives at the git
tag `web-final`. Read `docs/architecture.md` first.

## Build and test

- Use Xcode's toolchain: prefix commands with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (the active
  developer directory may be the Command Line Tools, which can't build apps).
- Project, target and scheme are named `NoteMap`; the product is
  `ScriptumOS.app`.
- Tests, **always with timeouts** (a stuck test otherwise hangs the run):
  `cd macos && xcodebuild test -project NoteMap.xcodeproj -scheme NoteMap -destination 'platform=macOS' -test-timeouts-enabled YES -default-test-execution-time-allowance 60`
- The suite is slow on a busy Mac (minutes before the first test starts).
  Run it in the background with output to a log file and poll; macOS has no
  `timeout` command, and a `grep` pipe holds back output until `xcodebuild`
  exits.
- New `.swift` files in `macos/NoteMap/` and `macos/NoteMapTests/` are picked
  up automatically (the project uses synchronized folders); don't edit the
  `.pbxproj` for them.

## Rules that matter

- **Data layer.** Only `Persistence/` touches SQLite. Every save is one
  transaction. Schema changes: **append** to `LibraryStore.migrations`, never
  edit an entry that has shipped (`docs/database.md`).
- **Files are untrusted input.** File kind is decided from contents, zip and
  XML are read with the bounded `ZipArchive` and external entities off, and
  the EPUB web view has JavaScript and network loads disabled
  (`docs/SECURITY.md` §3). Don't loosen these without a test.
- **Don't change `network.client`** in `Config/NoteMap.entitlements` without
  testing EPUB first (`docs/SECURITY.md` §2).
- **Verify UI by looking.** `ReaderRenderTests` draws views off-screen and
  saves PNGs to the app container's `tmp/ScriptumOS-snapshots/`; open them.
  A test that passes on text alone has missed real layout bugs before.
- Never touch the production Supabase project. It is the user's backup of the
  old data until they say otherwise.
- Don't commit or push unless asked.
