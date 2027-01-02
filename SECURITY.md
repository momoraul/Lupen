# Security policy

Lupen reads your local Claude Code transcripts, which contain whatever
you've ever typed into Claude — including prompts, file paths, code,
and any attachments you pasted in. That makes Lupen's security posture
the single most important thing about the app, more than features or
performance. The notes below describe the model so you can verify
independently and report issues with the right context.

## 1. What Lupen reads

Lupen only reads files under:

- `~/.claude/projects/**/*.jsonl` — Claude Code's per-session transcript log
- `~/.claude/sessions/*.json` — which sessions are open and whether they are
  working or waiting, read from the first time a window lists them until Lupen
  quits. The `.key` files beside them hold credentials and are never opened.
- The `.git/HEAD` file of the folders those sessions run in — the branch name,
  read only while **Settings ▸ Floating Sessions** shows branches (off by
  default).
- The `.git/logs/HEAD` file of the folders a session worked in — titles and
  times of the commits made there, read when a session overview is put together.
  Folders for which macOS would ask you first (Desktop, Documents, Downloads,
  iCloud Drive, other volumes) are left out.
- `$CODEX_HOME` or `~/.codex` — of what Codex keeps there, only the
  `sessions/**/rollout-*.jsonl` transcripts, the session titles in
  `session_index.jsonl` and, while **Settings ▸ Floating Sessions** lists Codex
  (off by default), the names of the files in `thread-writer-locks/` and whether
  Codex holds them.
- `~/.claude/settings.json` — only the statusline entry, to tell whether it is
  connected to Lupen. Lupen changes that entry when you connect or disconnect it
  under **Settings ▸ Statusline**, and no other.
- Folders you add yourself under **Settings ▸ Session Sources**, read like
  `~/.claude/projects/` or `~/.codex`.

Lupen runs no git command and opens no other file in those folders, except the
`.git` file through which a worktree names its repository.

Transcripts are opened **read-only**. macOS reports changes to them through
file system events. Those can come late, so Lupen also looks every few seconds
at the size and date of the transcripts that changed last, and of no other file.

Lupen does not read:

- Other Claude Code state (agents, your skills, commands, conversations outside
  `projects/`)
- Browser cookies, any other app's data, or anything in the macOS Keychain
  except the one key Lupen makes for replies (see §2)
- Codex's credentials and settings (`auth.json`, `config.toml`)
- Any path other than those above, Lupen's own support folder and its reply
  plugin (see §2)

## 2. What Lupen writes

Lupen writes only to its own data and preference locations:

- `~/Library/Application Support/Lupen/` — snapshot cache (a binary blob
  that lets Lupen launch incrementally instead of re-parsing every JSONL
  on every start). Format is internal and version-tagged; mismatched
  versions trigger a full re-parse instead of crashing.
- `~/Library/Application Support/Lupen/Logs/` — diagnostic logs written via
  `LoggerService`.
  Includes parse-rejection counts and timing summaries, **never** raw
  prompt or response content.
- `~/Library/Preferences/com.momoraul.lupen.plist` — the standard macOS
  preferences file. Boolean toggles, picker selections, window
  positions.
- `~/.claude/lupen/*.json` — Lupen's own settings: the titles you gave
  sessions, the ones you hid, and which groups and cards are open.
- `~/.claude/lupen/ratelimit-samples.jsonl` — append-only log of the
  rate-limit signals Claude Code's `statusline-tap` writes to Lupen.
  This file is created and rotated by Lupen itself; it never leaves
  your machine.

Lupen does not write back into `~/.claude/projects/`. The transcript
log stays read-only from Lupen's side.

### Replying to a session (off by default)

**Settings ▸ Floating Sessions ▸ Install Reply Plugin** adds one folder,
`~/.claude/skills/lupen-bridge/`, and **Remove** deletes it again. Nothing is
written there before you press the button, and `settings.json` is not touched.
At launch Lupen upgrades older, unmodified installations using the existing
public key. The private key stays in the Keychain. Removing the plugin stops
automatic updates. Open sessions normally reload the plugin automatically.

The folder is a Claude Code plugin that every session you open loads. Twice a
second it looks for a message in `~/Library/Application Support/Lupen/replies/`
(readable by you alone) and enters it as your next prompt. The files are deleted
as soon as they are read.

The plugin sends absolute paths as text prefixed with `Path: `. It does not
attach file contents. A leading `!` is blocked. For a slash command, the plugin
checks the session's command list and runs only an exact match from a user
skill or plugin. Built-in commands such as `/clear` and MCP commands stay in
the terminal. A skill can take actions under the session's permissions, just
as it can when invoked from the terminal.

Claude Code treats such a prompt as your own words, so a "yes" sent this way can
approve an action. A program that could write messages could approve things in
your name, a Claude session included. Each message is therefore signed with a
P-256 key made at installation:

- The private key is a login-Keychain item that macOS opens only for the app
  that made it. The plugin folder holds the public key, and the plugin has
  `/usr/bin/openssl` verify every message before it is used.
- A message counts for one session in one terminal, once, for 15 seconds. If the
  session does not take it within 5 seconds, Lupen withdraws it. Lupen sends
  nothing on its own and never retries.

This does not protect against a program that edits the plugin folder itself, or
one that can type into your terminal. Either could act in your name without
Lupen. The published releases run with Apple's Hardened Runtime, which keeps
other programs from loading code into Lupen and reaching its key that way. A
build you make from source does not.

## 3. Network behaviour: zero

Lupen makes **zero network requests** during normal operation. You can
verify this several ways:

- `Lupen.app/Contents/Info.plist` carries no `NSAppTransportSecurity`
  block, no `NSAllowsArbitraryLoads`, no domain exceptions. Lupen
  doesn't ask macOS for permission to call any HTTPS server because
  the app never opens a socket.
- Run any outbound-traffic monitor (Little Snitch, LuLu, or
  `lsof -i -P` while Lupen is running) — you will see no Lupen-owned
  TCP/UDP connections.
- Signed and notarised builds are scanned by Apple for unexpected
  network behaviour as part of notarisation.

The one exception is the **optional** Sparkle auto-updater (see §4).

## 4. Updates (Sparkle, opt-in)

Lupen ships with [Sparkle 2](https://sparkle-project.org) wired up so
you can choose to receive updates automatically. When automatic
checks are **enabled** (Preferences → Updates):

- Sparkle fetches a signed AppCast feed (`appcast.xml`) from the
  release host on a configurable cadence.
- If an update is available and downloads are also enabled, Sparkle
  fetches the signed DMG.
- Every update is verified against an EdDSA public key embedded in
  Lupen's binary at build time. An update with a mismatched signature
  is rejected and never installed.

You can turn both toggles off in Preferences; the app then makes no
network requests at all. The toggles default to your previous choice
across launches.

## 5. No telemetry, analytics, or crash reporting

Lupen does not include any third-party telemetry, analytics SDK, or
crash-reporting service. There is no first-party endpoint either.

The diagnostic counters you see in Window → Diagnostics are tallied
locally and never uploaded.

## 6. Dependencies

Lupen's runtime is pure Apple frameworks (AppKit, SwiftUI, Foundation,
Observation, Combine) plus two SPM dependencies:

- **Sparkle 2** (MIT License) — auto-update framework. Source:
  <https://github.com/sparkle-project/Sparkle>.
- **GRDB.swift** (MIT License) — SQLite toolkit backing the on-disk
  cache. Source: <https://github.com/groue/GRDB.swift>.

Both are pinned to exact hashes in
`Lupen.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
so builds across machines resolve identically.

No other third-party SDKs, no embedded binaries, no dynamic
libraries beyond what macOS ships.

## 7. Reporting a vulnerability

If you find a security issue, please report it privately. Two
channels:

- Open a [GitHub Security Advisory](https://github.com/momoraul/Lupen/security/advisories/new)
  on the repository (preferred — keeps the discussion auditable).
- Email the maintainer at `huni@live.com` if you'd rather not
  use GitHub Security Advisories.

Please include:

- A description of the issue and the threat it represents
- The smallest reproducer you can manage (a sanitised JSONL snippet,
  or a sequence of menu actions)
- The Lupen version (`Lupen ▸ About Lupen`) and macOS version
  (`sw_vers -productVersion`)

The maintainer will acknowledge within **48 hours**, work with you on
a fix, and credit you in the release notes (or keep you anonymous —
your call). Please do **not** open a public issue for security
problems until a fix has shipped.

## 8. Supported versions

Security fixes ship in the latest minor release. The previous minor
release also receives security fixes for 30 days after a new minor
ships, to give Homebrew users a smooth upgrade window.

| Version | Security fixes |
|---------|---------------|
| 0.x (latest minor) | Yes |
| 0.x (previous minor, ≤ 30 days old) | Yes |
| Earlier | No — please upgrade |
