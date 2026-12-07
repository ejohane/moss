# Moss

Moss is notes that come back to you. It is a native macOS app for the notes a
working day produces: quick jots, meeting notes, longer writing, and the small
promises hidden inside them ("I'll send Ana the draft Friday"). Moss keeps them
as ordinary Markdown files in a folder you choose, then brings the right ones
back when they matter.

Moss has three modes:

- **Today**: today's meetings with their notes and people, open promises that are
  due, and the jots worth seeing again.
- **Jot**: capture a thought from anywhere in a second, exactly as typed.
  `@person`, `#topic`, and `[]` promises are recognised without extra steps.
- **Write**: a calm, focused editor for longer notes.

Principles:

- **Local-first Markdown.** Your notes are plain `.md` files in a folder you own.
  No account, no server, no lock-in. Delete Moss and your notes are untouched.
- **AI that never edits your words.** AI may link, summarise and suggest, but text
  a person wrote is never rewritten. Edits are proposed, never applied silently.
- **Every action is a command.** Everything the app does is a named command with
  arguments, logged with who did it and why, and undoable. The `moss` CLI runs
  the same commands, so scripts and agents work with your notes the same way the
  app does.

## Install and update

Run this one line in Terminal (no developer tools needed):

```sh
curl -fsSLo "$HOME/Downloads/Moss-install.sh" https://raw.githubusercontent.com/ejohane/moss/main/script/install.sh && sh "$HOME/Downloads/Moss-install.sh"
```

This saves the installer script in Downloads, then runs it. The installer
downloads the latest release, verifies its checksum, Apple signing identity and
notarization, installs Moss in `~/Applications`, and opens it. Quit Moss first if
it is already running. Set `MOSS_INSTALL_DIR` to a writable absolute path to
choose a different location.

The installer also links the `moss` CLI into `~/.local/bin` when that folder
exists (or when you run it with `MOSS_LINK_CLI=1`); otherwise it prints the
command to do so. **Settings → Install Command-Line Tool** does the same from
inside the app. The link points into the app bundle, so updating Moss updates
the CLI.

Or download `Moss.zip` from the [latest release](https://github.com/ejohane/moss/releases/latest),
unzip it, and move **Moss.app** into `~/Applications` before opening it. The
universal app supports Apple Silicon and Intel Macs running macOS 14 or newer.

Published apps are Developer ID signed and notarized. Moss checks for updates
hourly and offers to download and install them when you choose; use
**Moss → Check for Updates…** to check now. Update checks contact GitHub only;
note contents are never sent. Notes stay in your folder, outside the app bundle.
Local development builds never update themselves.

On first use of Today, Moss asks to read your calendar. It reads today's
meetings and never writes to your calendar.

## The `moss` CLI

```
moss: notes that come back to you. Every action is a command, the same one the app runs.

Usage
  moss jot "text"                      save a jot exactly as typed (@person #topic [] promise)
  moss today [--json]                  what matters right now
  moss meetings import <image>         add meetings from a calendar screenshot
  moss meetings preview <image>        show what a screenshot contains, add nothing
  moss meeting upsert --title T --start 2026-12-07T14:00 [--end …] [--attendees "A, B"]
  moss promise list [--due today|week|someday] [--status open|done|all]
  moss promise done <id>               also: snooze, dismiss, reopen, accept
  moss search <words>
  moss log [--limit 20]                every change, with who and why
  moss undo [<id>]                     reverse any logged action (latest if no id)
  moss commands [--json]               every command with its arguments, for agents
  moss run <command> '<json args>'     call any command directly

Global flags
  --json  structured output     --dry-run  show the action without applying it
  --vault <folder>  (default ~/Moss)   --actor cli|agent   --reason "why"
  --no-garden  skip linking and promise detection after a jot

Agents: set MOSS_ACTOR=agent. Agent changes are logged with the calling process and can be undone.
Agents cannot change text a person wrote; use `moss note propose_edit` to suggest an edit.
```

The CLI uses the folder the app is using; `MOSS_VAULT` or `--vault` overrides it.

## Your notes folder

```
Moss/
  jots/          quick captures, one Markdown file each
  notes/         longer writing from Write mode
  meetings/      one note per meeting
  people/        a page per person, linked from @mentions
  topics/        a page per #topic
  .moss/
    index.sqlite   search and link index (rebuildable from the Markdown)
    sidecar/       Moss's own metadata kept beside, never inside, your text
    log/           the action log: every change, who made it, and how to undo it
    config.toml    profile and AI provider settings (safe to edit by hand)
```

Everything under `.moss/` can be rebuilt or deleted; the Markdown files are the
source of truth.

## AI providers and profiles

AI is optional. With it off, Moss uses on-device heuristics only. A profile
decides which provider may run:

- **Work**: GitHub Copilot through the [Copilot CLI](https://github.com/github/copilot-cli)
  only (`brew install copilot-cli`, then run `copilot` once to sign in). Any other
  provider is refused while the Work profile is on; this is enforced in code, not
  in a prompt.
- **Home**: Anthropic, OpenAI, or a local model via Ollama (or any
  OpenAI-compatible endpoint).

API keys live in the macOS Keychain (set them in Settings) or in the environment
variables `ANTHROPIC_API_KEY` and `OPENAI_API_KEY`. Keys are never written to
`config.toml`. Ollama needs no key.

## Build from source

Requirements: macOS 14 or newer and the Swift 6.2 toolchain (Xcode 26).

```sh
swift build
swift test
./.build/debug/moss --vault /tmp/moss-try jot "hello"
./script/build_and_run.sh --verify
```

`build_and_run.sh --verify` builds a release `dist/Moss.app` (ad-hoc signed,
updates disabled), launches it, and checks that the process starts. Install the
same bundle into `/Applications` with:

```sh
./script/build_and_run.sh --install
```

To build a universal app without launching it:

```sh
MOSS_UNIVERSAL=1 ./script/package_app.sh
```

The bundle contains the app at `Contents/MacOS/Moss` and the CLI at
`Contents/Helpers/moss` (separate folders, because macOS volumes are
case-insensitive). The app icon is drawn by `swift script/make_icon.swift`;
alternative directions are in `Resources/AppIcon/alternatives/`.

## Releases

Every push to `main` runs `.github/workflows/release.yml`: tests, universal build,
Developer ID signing, Apple notarization, signature validation, a launch check,
Sparkle update signing, and publication. The release version is
`0.1.<workflow run number>`; the build number is that same run number. No manual
version edit or tag is necessary. A failed run leaves the previous release
available. Workflow dispatch can retry a release from `main`. A run from an older
commit never replaces the current update feed.

GitHub Releases hosts `Moss.zip`, its SHA-256 checksum, and `appcast.xml` for
Sparkle. **The repository must be public** for the install script and the update
feed to work. Signing credentials are Actions secrets and never belong in source
control. The Apple secret names keep the Lattice naming convention:

- `LATTICE_MACOS_CODESIGN_CERTIFICATE_BASE64`: exported Developer ID Application `.p12`, base64 encoded.
- `LATTICE_MACOS_CODESIGN_CERTIFICATE_PASSWORD`: password for that export.
- `LATTICE_CODESIGN_IDENTITY`: full `Developer ID Application: …` identity.
- `LATTICE_NOTARY_KEY_ID`, `LATTICE_NOTARY_ISSUER_ID`, `LATTICE_NOTARY_PRIVATE_KEY`: Apple notarization API credentials.
- `MOSS_SPARKLE_PRIVATE_KEY`: Moss's own Sparkle Ed25519 signing key, base64 encoded.

`Config/sparkle-public-key.txt` is the matching public key embedded in the app.
The private key is stored in the macOS login Keychain by Sparkle's
`generate_keys` under account `moss`. Keep it stable across releases: a different
key means installed copies reject every later update.

CI (`.github/workflows/ci.yml`) runs on pull requests: build, tests, release
checks, a CLI smoke test, a universal ad-hoc app build, and a launch check.

## Verification

Step-by-step secret setup and release verification are in
[docs/release.md](docs/release.md).
