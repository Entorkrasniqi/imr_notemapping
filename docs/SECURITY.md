# ScriptumOS — Security

## 1. Threat model

ScriptumOS is a single-user app that keeps everything on one Mac and talks to
no server (except the one-time import, §6). So the realistic risks are not
other users or the network but:

1. **Files you open.** You will add PDFs, Word and PowerPoint files and EPUBs
   from all over. A file can be malformed or hostile — a zip bomb, a path
   that tries to escape its folder, XML that tries to read a local file, a
   web page that tries to call out.
2. **Your own data.** Losing it (a bad write, a bad migration, a deleted
   folder), or someone with access to the Mac reading it.
3. **Secrets in the repository.** Signing keys and the old Supabase
   credentials.

Not in scope: attackers on the network, other accounts, billing fraud — none of
those exist any more.

## 2. The sandbox

App Sandbox and Hardened Runtime are on. The entitlements
(`macos/Config/NoteMap.entitlements`) are:

| Entitlement | Why |
| --- | --- |
| `app-sandbox` | Confines the app to its container. |
| `files.user-selected.read-only` | Read access to files you pick or drop in; it can't modify your originals. |
| `network.client` | Needed by the one-time Supabase import. It is **also present for the EPUB web view**; whether that view works without it has not been tested, so don't remove the entitlement when the importer goes without testing EPUB first. |

Because `network.client` is on, the sandbox does **not** stop the app from
making connections. What stops the readers from doing so is in the code
(§3), not in the sandbox.

## 3. Opening files safely

- **Type by contents.** `FileIdentifier` looks at the first bytes (PDF, PNG,
  JPEG, GIF, WebP signatures; a zip must contain the right inner file;
  text must be valid UTF-8 with no NUL bytes), not the file name. A renamed zip
  or a binary named `.txt` is refused. Old binary `.doc`/`.ppt`, SVG and
  anything unknown are refused with a message. Maximum 512 MB per file.
- **Copy in, never modify.** Files are copied into the library under names the
  library generates; the original is never touched. Ids and extensions are
  validated before they become part of a path.
- **Zip safety** (`ZipArchive`, used for Word, PowerPoint, EPUB): an entry
  whose path is absolute, contains `..`, a backslash or a NUL is never
  written (zip-slip); a limit on entry count (20,000), total unpacked size
  (512 MiB) and any one entry (64 MiB by default) stops zip bombs; encrypted
  and zip64 archives are refused. Tests include hostile archives.
- **XML safety.** Every XML parse (EPUB package, Word, PowerPoint) is
  configured to never load external entities, so a document can't pull a
  local file into what you read. Tests try exactly that.
- **EPUB web view.** JavaScript is turned off for page content; a content
  rule list blocks `http`, `https`, `ws` and `ftp` loads; the view may read
  only the book's own unpacked folder (`loadFileURL(allowingReadAccessTo:)`);
  clicking a chapter link navigates inside the book, and clicking an external
  link opens it in your browser rather than in the view. A test confirms the
  book's own `<script>` does not run.
- **Links.** Only `http`, `https` and (in documents) `mailto` addresses are
  clickable. Link records refuse credentials in the address
  (`https://user:pass@host`, a common phishing shape), non-web schemes
  (`javascript:`, `file:`), and over-long addresses.
- **Markdown.** Raw HTML is shown as text, never rendered; images are not
  fetched; only safe links are clickable.
- **PDF.** Rendered by Apple's PDFKit. Password-protected files ask for the
  password.

## 4. Your data

- **Atomic saves and a versioned schema** (`database.md` §3–4): a failed save
  writes nothing, and a database from a newer app version is refused rather
  than modified.
- **Daily backups** of the database, 14 kept (`database.md` §5). Attached
  files are not in those backups; use Time Machine.
- **No encryption of its own.** The library is as private as your Mac:
  protect it with FileVault and a login password.
- **Deleting is real.** Removing a file or a board deletes the stored copy.
  There is no trash.

## 5. Secrets

- Nothing secret is built into the app.
- `.env*`, `*.pem`, `*.p12`, `*.key` and `macos/Config/Supabase.xcconfig` are
  gitignored, blocked by the pre-commit hook even if force-added, and the
  full history is scanned by `gitleaks` in CI.
- **The old Supabase project.** It is still live. Its address and public
  (anon) key are in `.env.local`, which is gitignored. The anon key is public
  by design — what protects the data there is the database's row-level
  security and your password. If you stop using the project, delete it in the
  Supabase dashboard rather than leaving it running.
- Release signing secrets (`DEVOPS.md` §6) live only in GitHub's `release`
  environment.

## 6. The one-time import

`File ▸ Import from Supabase…` signs in with the email and password you type,
reads your rows and files, and signs out (revoking that session). It never
writes to Supabase. The password is held in memory while the import runs, cleared
afterwards, and never saved. It's the only code path that uses the network on purpose.

## 7. Distribution

Builds you make yourself are signed "to run locally". Anything given to other
people should be signed with a Developer ID and notarized (`DEVOPS.md` §5) so
macOS can verify it hasn't been tampered with.

## 8. Known gaps

- **EPUB without `network.client` is untested** (§2), so the sandbox can't
  currently be tightened to "no network".
- **Hosted leftovers.** The Vercel site, Stripe account and Supabase project
  are not turned off by removing the code; they still exist and are still
  reachable (`DEVOPS.md` §8).
- **PowerPoint and Word readers drop what they can't draw** (images, text
  boxes, animations). That is a fidelity limit, not a safety one, but don't
  rely on the reader to show everything in a file.
- **No encryption at rest** beyond FileVault.

## 9. Reporting a vulnerability

It's a personal project. If you find a problem, open an issue on the
repository or message the owner directly; don't include real documents or
credentials.
