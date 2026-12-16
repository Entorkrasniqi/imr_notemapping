# ScriptumOS — DevOps

## 1. At a glance

```
edit → commit ─ pre-commit hook: no secret files, gitleaks scan
        │
        ▼ push / pull request
   GitHub Actions
     ├─ Mac app      unit tests + a universal (Intel + Apple Silicon) Release build   [macos/** changes only]
     └─ Secret scan  gitleaks over the whole git history
        │
        ▼ push a tag  mac-vX.Y.Z
   Release Mac app   archive → (sign + notarize, if the secrets exist) → GitHub Release zip
```

There is no server to deploy and no database to migrate. The old web app, its
Vercel project and its Supabase migrations are gone from the tree; they live
at the git tag **`web-final`**.

## 2. Working locally

You need Xcode 16 or later. If `xcode-select` points at the Command Line
Tools (they can't build apps), prefix commands with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

```sh
open macos/NoteMap.xcodeproj          # then Run, scheme NoteMap, My Mac
sh macos/scripts/install.sh           # universal Release build → /Applications + a Desktop shortcut
```

### Git hooks

`.githooks/pre-commit` refuses to commit secret files (`.env*`,
`Supabase.xcconfig`, `.p12`, `.pem`, `.key`) even if they were force-added,
and scans the staged changes with `gitleaks` (install: `brew install
gitleaks`; without it the hook warns and CI still scans). Turn the hook on
once per clone:

```sh
git config core.hooksPath .githooks
```

Bypass once with `git commit --no-verify`.

## 3. Continuous integration

| Workflow | When | What |
| --- | --- | --- |
| `mac.yml` | Push to `master` or a pull request that changes `macos/**` | Unit tests, then a universal Release build that fails if the binary isn't both `x86_64` and `arm64`. macOS runners are the expensive ones, so it only runs for Mac changes. |
| `secrets.yml` | Every push to `master` and every pull request | `gitleaks` over the full history. |
| `release-mac.yml` | A `mac-v*` tag, or by hand | See §5. |

Dependabot opens a weekly pull request for GitHub Actions updates. The app
has no third-party packages.

## 4. Tests

```sh
cd macos
xcodebuild test -project NoteMap.xcodeproj -scheme NoteMap -destination 'platform=macOS' \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 60
```

Always pass the timeout flags: without them a stuck test hangs the run. On a
busy Mac the whole suite can take many minutes before the first test starts;
run it in the background and read the log.

What is covered (`macos/NoteMapTests/`):

- **Data layer** (`LibraryStoreTests`): round trips, atomic saves, cascades,
  reopening, backups, newer-schema refusal. Mutation-checked: removing the
  transaction or turning foreign keys off makes these fail.
- **Importer** (`SupabaseImporterTests`): against a stub server — paging,
  token refresh, older schemas, idempotence, rollback.
- **Editor and model** (`TiptapConverterTests`, `EditorControllerTests`,
  `ModelTests`, `EdgeGeometryTests`): the Tiptap fixtures are in the exact
  shape Tiptap's `getJSON()` produced; edge routing matches React Flow's
  output.
- **Files**: type detection and link rules (`FileLogicTests`), the zip reader
  including hostile archives (`ZipAndEpubTests`), `FilesModelTests`,
  `DocxRendererTests`, `PowerPointDeckTests`, Markdown rendering.
- **Rendering** (`ReaderRenderTests`, `TextViewLayoutTests`): draws the real
  sidebar, readers and a whole board window off-screen, reads the pixels back
  with OCR, and saves PNGs to
  `~/Library/Containers/com.scriptumos.ScriptumOS/Data/tmp/ScriptumOS-snapshots/`
  so you can look at them. They need a GUI session. GitHub's macOS runners
  have one, but these tests have not been run in CI yet; if they prove flaky
  there, `-skip-testing:NoteMapTests/ReaderRenderTests` in `mac.yml` is the
  lever.

The Word, PowerPoint and EPUB fixtures in `NoteMapTests/Fixtures/` are real
files made by python-docx / python-pptx and a hand-built EPUB.
`macos/scripts/make-test-fixtures.py` regenerates them (it needs those two
Python packages).

## 5. Releasing the Mac app

Push a tag to build a release:

```sh
git tag mac-v1.0.0 && git push origin mac-v1.0.0
```

`release-mac.yml` archives a universal build and — when the Developer ID
secrets exist — signs it, notarizes it with Apple, and staples the ticket. The
zip is attached to a GitHub Release.

Without the signing secrets the release is still built but unsigned, and
macOS makes each person approve it once (System Settings → Privacy &
Security → Open Anyway). Signing needs a paid Apple Developer account. For a
personal app you can skip all of this: `install.sh` builds and installs it on
your own Mac.

## 6. Secrets and configuration

The app needs **no** secrets to build or run.

| Secret | Lives in | Used by |
| --- | --- | --- |
| `DEVELOPER_ID_P12`, `DEVELOPER_ID_P12_PASSWORD`, `APPLE_TEAM_ID`, `APPLE_ID`, `APPLE_APP_PASSWORD` | GitHub, `release` environment | `release-mac.yml`, optional |

`DEVELOPER_ID_P12` is the Developer ID Application certificate exported from
Keychain Access as a `.p12`, base64-encoded (`base64 -i cert.p12 | pbcopy`).
`APPLE_APP_PASSWORD` is an app-specific password from appleid.apple.com, not
the Apple ID password.

`.env.local` in the repository root (if it's still there) holds the old
Supabase project's address and public key. Only **File ▸ Import from
Supabase…** reads it. It is gitignored, blocked by the pre-commit hook and
covered by the history scan. Delete it once the import is done.

## 7. One-time setup

1. `git config core.hooksPath .githooks` and `brew install gitleaks`.
2. On GitHub: create a `release` environment if you want signed releases and
   add the secrets above.

## 8. Not covered yet

- **Hosted leftovers.** Removing the code did not switch anything off. The
  Vercel deployment, the Stripe account and webhook, and the Supabase project
  are still running until you turn them off. Keep Supabase until you have
  imported and checked your boards.
- **Auto-update.** There is none; to update, run `install.sh` again or install
  a new release.
- **Crash reports.** None are collected; look in
  `~/Library/Logs/DiagnosticReports`.
