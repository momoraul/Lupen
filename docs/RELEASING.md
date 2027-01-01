# Releasing Lupen

Lupen ships as a notarized DMG with Sparkle auto-updates. The whole pipeline
is one script — `Tools/release.sh` — once the one-time setup below is done.

## One-time setup

### 1. Apple Developer ID
- Join the Apple Developer Program.
- Create a **Developer ID Application** certificate; install it in your login
  keychain. Confirm: `security find-identity -v -p codesigning`.

### 2. Notarization credentials
Save a keychain profile so the script can notarize non-interactively:

```bash
xcrun notarytool store-credentials "lupen-notary" \
  --apple-id "you@example.com" --team-id "<TEAMID>" \
  --password "<app-specific-password>"
```

(`<app-specific-password>` is created at appleid.apple.com → Sign-In & Security.)

### 3. Sparkle EdDSA signing key
Sparkle verifies every update with an EdDSA signature. Generate the keypair
once (the private key is stored in your keychain, never committed):

```bash
# sign_update / generate_keys live in Sparkle's artifact bundle after an
# SPM resolve, e.g.:
SPARKLE_BIN="$(find ~/Library/Developer/Xcode/DerivedData -path '*/artifacts/sparkle/Sparkle/bin' | head -1)"
"$SPARKLE_BIN/generate_keys"          # creates the keypair; prints the PUBLIC key
"$SPARKLE_BIN/generate_keys -p"       # re-print the PUBLIC key (base64) any time
```

The public key is **injected into the app's Info.plist at build time**, not
committed to `Config/Shared.xcconfig` (that's the repo's existing design — the
key lives in the build, not the source). `release.sh` reads it from
`SPARKLE_PUBLIC_KEY` and passes `INFOPLIST_KEY_SUPublicEDKey=…` to the archive.
Without it the app ships no key and Sparkle refuses every update. The private
key stays in your keychain (and, on CI, a `SPARKLE_PRIVATE_KEY` secret).

### 4. appcast hosting (GitHub Pages)
`Config/Shared.xcconfig` points the app at
`https://momoraul.github.io/Lupen/appcast.xml`. Enable **GitHub Pages** for the
repo serving from `docs/` (Settings → Pages → Source: `docs/`), so
`docs/appcast.xml` is published at that URL. Host the DMG as a **GitHub Release
asset** (large binaries don't belong in Pages) and point each appcast
`<enclosure url>` at the release asset.

## Cutting a release

### Why the order matters

Three published values are derived from the DMG's bytes: the appcast's
`sparkle:edSignature` and `length`, and the Homebrew cask's `sha256`. A rebuild
is never byte-identical (timestamps, notarization ticket), so **every one of
them changes**. Commit them before the DMG is uploaded and you have a window in
which a second `release.sh` run silently invalidates all three — Homebrew then
fails its checksum and Sparkle rejects the signature.

So: **upload first, derive the digests from the uploaded asset, commit last.**
`release.sh` refuses to run twice for the same version (see step 2).

### Steps

1. Bump `MARKETING_VERSION` in `Config/Shared.xcconfig`, and
   **`CURRENT_PROJECT_VERSION` by 1** — Sparkle compares build numbers, so
   without the bump existing installs never see the update. Add a Changelog
   entry in `README.md`. Merge this to `main` before continuing; the `v<version>`
   tag must land on that commit.
2. Run the pipeline **once** (fill the CONFIG block in the script or export the
   vars):

   ```bash
   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
   NOTARY_PROFILE="lupen-notary" \
   SPARKLE_PUBLIC_KEY="<base64-public-key>" \
   APPCAST_BASE_URL="https://github.com/momoraul/Lupen/releases/download/v0.3.0" \
   Tools/release.sh
   ```

   It archives → signs → notarizes → staples → builds the DMG → signs it for
   Sparkle → emits an `<item>` snippet under `build/appcast/`.

   After a successful run the script refuses to run again for that version
   (`item-<version>.xml` is its marker) and tells you so. That refusal means you
   do not need it again — use the DMG and item file it already produced. Only
   `FORCE=1 Tools/release.sh` overrides it, and then every digest below must be
   re-derived from the new DMG.
3. Create the **GitHub Release** and upload the DMG, *before* touching the
   appcast or the cask:

   ```bash
   GH_HOST=github.com gh release create v<version> build/appcast/Lupen-<version>.dmg \
     --title "Lupen v<version>" \
     --target "$(git rev-parse origin/main)" \
     --notes "<changelog summary>"
   ```

   `--target` takes a branch name or the **full 40-character SHA**; an
   abbreviated SHA fails with `HTTP 422 Release.target_commitish is invalid`.
   Passing it explicitly keeps the tag on the release commit instead of whatever
   lands on `main` next.
4. Cross-check three values before committing anything. If they disagree, the
   pipeline ran twice — stop and re-derive rather than publishing a mismatch:

   ```bash
   GH_HOST=github.com gh release view v<version> --json assets --jq '.assets[]|{name,size,digest}'
   shasum -a 256 build/appcast/Lupen-<version>.dmg
   grep -o 'length="[0-9]*"' build/appcast/item-<version>.xml
   ```

   The uploaded `digest` must equal the local `shasum` (that value is the cask's
   `sha256`), and the uploaded `size` must equal the item's `length`.
5. Paste the emitted `<item>` into `docs/appcast.xml` (newest first), fixing the
   `<enclosure url>` to the release asset URL if needed, and commit/publish.
6. (If a Homebrew cask exists) bump its `version` + `sha256` to the digest
   confirmed in step 4, and commit/push.
7. Verify end to end: `brew update && brew upgrade --cask lupen && lupen --version`.
   Homebrew checks the `sha256` itself, so a successful install is real evidence
   the published digest matches.

Existing users get the update via Sparkle; new users download the DMG or
`brew install --cask`.

### Exposing the `lupen` CLI (one-time, with the first CLI release)

The app binary doubles as the `lupen` command line. To put it on a brew
user's PATH automatically, add a `binary` stanza to the cask **once the
shipped DMG actually contains the CLI** (do NOT add it before then — it
would symlink a CLI-less binary and `lupen` would just open the GUI):

```ruby
binary "#{appdir}/Lupen.app/Contents/MacOS/Lupen", target: "lupen"
```

DMG-only users run `lupen install-cli` instead. The CLI updates with the app
(same bundle), so there's nothing extra to ship per release after this.

## Packaging gotchas
- **"notary profile not found" can be a lie.** The preflight check discards
  `notarytool`'s output, so an expired **Apple Developer Program License
  Agreement** (HTTP 403 `A required agreement is missing or has expired`) looks
  identical to a missing keychain profile. Read the raw error before touching
  the profile: `xcrun notarytool history --keychain-profile lupen-notary`. On a
  403, accept the agreement at developer.apple.com — the EU DSA trader
  declaration may be gating it.
- **Hardened Runtime** + `--timestamp` are required for notarization (the
  script sets them).
- The Sparkle framework's XPC services inside the bundle must be signed — the
  Developer ID export handles this; if you sign manually, sign them too.
- Keep `sparkle:minimumSystemVersion` at `26.0` so the update isn't offered to
  unsupported systems.
- Lupen opens no sockets (zero-network), so there's no ATS/entitlement work.

## Moving to CI later
Once local releases are smooth, a `release.yml` (triggered on a `v*` tag) can
do the same steps on a macOS runner — you'd move the Developer ID cert
(base64), the notary credentials, and the Sparkle private key into GitHub
Secrets. Start local; automate when the manual flow is boring.
