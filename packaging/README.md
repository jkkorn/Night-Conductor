# Packaging & distribution

Source builds remain free and MIT-licensed. Public notarized builds require
your own Apple Developer membership and **Developer ID Application** certificate.
An Apple Development certificate is for local development.

## One-time setup

1. Check membership at developer.apple.com/account.
2. In Xcode → Settings → Accounts → your account → Manage Certificates, create
   a **Developer ID Application** certificate.
3. Create an app-specific password in your Apple Account, then run
   `xcrun notarytool store-credentials night-conductor` in your terminal and
   follow its prompts. Credentials are stored in your Keychain and used to
   authenticate with Apple. Do not paste them into this repository or chat.

## Prepare and publish

From `NightConductor`, run `./release.sh`. It builds and notarizes the app,
verifies the final signature and stapled ticket, requires Gatekeeper acceptance,
and checks that the ZIP contains the same bundle. It then updates the local
cask's version and SHA256 from that exact archive. Any failed check stops it.

Nothing is published automatically. Review the generated artifact and cask diff,
run the GitHub release command printed by the script, and copy the reviewed cask
to `Casks/night-conductor.rb` in the Homebrew tap.

To check an existing artifact without changing anything:

```sh
python3 packaging/release_manifest.py verify \
  --app "NightConductor/dist/Night Conductor.app" \
  --archive "NightConductor/dist/Night-Conductor-X.Y.Z.zip" \
  --cask packaging/night-conductor.rb
```

Use `--update-cask` explicitly to prepare metadata for another verified archive.
Rebuilding can change the archive digest, so verify the exact ZIP being uploaded.

## If a release is rejected

The command that fails is the first thing to investigate. For an Apple
notarization rejection, inspect `xcrun notarytool log <submission-id>
--keychain-profile night-conductor`. Do not bypass signature checks or add
entitlements merely to silence an error.

CI exercises the verifier and release gates using synthetic bundles and mocked
Apple commands. It never signs, notarizes, publishes, or accesses credentials.
