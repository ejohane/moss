# Releasing Moss

Every push to `main` publishes a signed, notarized release through
`.github/workflows/release.yml`. This page lists the one-time setup and how to
check a release. Run the commands from the repository root on the Mac that holds
the signing credentials.

## 1. Make the repository public

The install script downloads `https://github.com/ejohane/moss/releases/latest/…`
and installed apps read `…/releases/latest/download/appcast.xml`. Both require a
public repository:

```sh
gh repo edit ejohane/moss --visibility public --accept-visibility-change-consequences
```

## 2. Apple signing and notarization secrets

Moss uses the same Developer ID Application certificate (team `TRA7965NM5`) and
notarization API key as Jot. GitHub secrets cannot be read back, so set them from
the local backups made for Jot (see Jot's README, "Releases"): the encrypted
export `~/Library/Application Support/Jot Release Setup/Jot-Developer-ID.p12`,
its password and the API key in the login Keychain under **Jot release
credentials**, and the key and issuer IDs in `notarization-metadata.txt` beside
the export.

```sh
R=ejohane/moss
P12="$HOME/Library/Application Support/Jot Release Setup/Jot-Developer-ID.p12"

base64 -i "$P12" | gh secret set LATTICE_MACOS_CODESIGN_CERTIFICATE_BASE64 -R "$R"
gh secret set LATTICE_MACOS_CODESIGN_CERTIFICATE_PASSWORD -R "$R"   # paste the .p12 password
gh secret set LATTICE_CODESIGN_IDENTITY -R "$R" --body 'Developer ID Application: Erik Johansson (TRA7965NM5)'
gh secret set LATTICE_NOTARY_KEY_ID -R "$R"                         # paste the key ID
gh secret set LATTICE_NOTARY_ISSUER_ID -R "$R"                      # paste the issuer ID
gh secret set LATTICE_NOTARY_PRIVATE_KEY -R "$R" < AuthKey_XXXXXXXXXX.p8  # or paste the .p8 contents
```

Running `gh secret set NAME -R ejohane/moss` without `--body` or a redirect
prompts for the value, which keeps it out of shell history.

## 3. Moss's Sparkle update key

Moss has its own Ed25519 update key, separate from Jot's. It was generated with
Sparkle's `generate_keys --account moss`; the private key lives only in the login
Keychain, and `Config/sparkle-public-key.txt` holds the public half. Export the
private key to a temporary file, store it as a secret, and delete the file:

```sh
swift package resolve
key_file="$(mktemp)"
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account moss -x "$key_file"
gh secret set MOSS_SPARKLE_PRIVATE_KEY -R ejohane/moss < "$key_file"
rm -P "$key_file"
```

Confirm the Keychain key matches the committed public key:

```sh
diff <(.build/artifacts/sparkle/Sparkle/bin/generate_keys --account moss -p) Config/sparkle-public-key.txt && echo match
```

Never commit the private key and never replace it once a release is out:
installed copies only accept updates signed by the key whose public half they
shipped with. To move to another Mac, export it with `-x` as above and import it
there with `generate_keys --account moss -f <file>`, then delete the file.

## 4. Check the secrets

```sh
gh secret list -R ejohane/moss
```

Expected names: `LATTICE_MACOS_CODESIGN_CERTIFICATE_BASE64`,
`LATTICE_MACOS_CODESIGN_CERTIFICATE_PASSWORD`, `LATTICE_CODESIGN_IDENTITY`,
`LATTICE_NOTARY_KEY_ID`, `LATTICE_NOTARY_ISSUER_ID`, `LATTICE_NOTARY_PRIVATE_KEY`,
`MOSS_SPARKLE_PRIVATE_KEY`.

## 5. Release and verify

Push to `main` (or run the workflow by hand with
`gh workflow run release.yml -R ejohane/moss`), then watch it:

```sh
gh run watch -R ejohane/moss
gh release view -R ejohane/moss          # Moss.zip, Moss.zip.sha256, appcast.xml
```

Before relying on updates, verify once on a real Mac:

1. Install with the one-line installer from the README and open Moss.
2. Confirm **About Moss** shows `0.1.<run number>`.
3. Push another commit, wait for the next release, then choose
   **Moss → Check for Updates…**. Sparkle should offer the new version, install
   it, and relaunch with your notes folder and open note intact.
4. `~/.local/bin/moss --version` (if linked) still runs after the update.

## Local checks

```sh
python3 script/test_release.py          # signing, tamper rejection, workflow and plist checks
./script/package_app.sh                 # ad-hoc dist/Moss.app, updates disabled
MOSS_UNIVERSAL=1 ./script/package_app.sh
MOSS_CODESIGN_IDENTITY="Developer ID Application: Erik Johansson (TRA7965NM5)" \
  MOSS_BUILD=1 MOSS_VERSION=0.1.1 ./script/package_app.sh   # Developer ID, not notarized
```

A Developer ID build that is not notarized is expected to fail
`spctl --assess` with "Unnotarized Developer ID"; notarization happens only in
the release workflow.
