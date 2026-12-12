# Build and development

[Back to the quick guide](../README.md) · [简体中文](development.zh-CN.md)

Run commands from the repository root unless a step says otherwise. These instructions are for building and contributing; downloaded apps do not need development tools.

## Requirements

- macOS 26 or later and Swift 6 tooling / Xcode command-line tools.
- Network access for the pinned Swift Package Manager dependencies.
- A stable code-signing certificate for a usable app bundle. The build script reads `SIGNING_IDENTITY`, then `.signing-identity.local`; it never falls back to ad-hoc signing.
- Node.js for web unit tests and Python 3 for localization checks and browser fixtures.
- The full Swift suite has been tested with Swift 6.2.1 and the macOS 26.1 SDK. TouchLab checks for the macOS 27 touch scrolling properties at runtime.

## Build and run

```sh
swift package resolve
./scripts/build-app.sh release Vela
open dist/Vela.app
```

The package includes Vela Connect at:

```text
Vela.app/Contents/Applications/VelaConnect.app
```

Open it from **Settings → Remote → Open Vela Connect…**. Packaging signs and verifies both apps and their WebRTC frameworks. It does not notarize or automatically install the build into `/Applications`.

To create a disk image from the signed bundle:

```sh
./scripts/create-dmg.sh dist/Vela.app dist/Vela.dmg
```

Open the DMG and drag Vela to Applications. The disk image preserves the app's existing signature.

## Automated releases

The [pull request workflow](../.github/workflows/validate.yml) runs Swift, Node.js web client, Python, and self-hosted signaling tests and builds the website with read-only repository permissions. The signaling deployment step runs locally in dry-run mode.

The release workflow passes `VELA_RELEASE_TAG` to packaging. Its numeric version must match `VELA_VERSION`. Before signing, both apps receive `VelaReleaseTag` and `VelaReleaseChannel` while their short versions remain numeric. To check the metadata locally, run the offline bundle check with a sample prerelease tag.

```sh
VELA_VERSION=1.2.3 VELA_BUILD_NUMBER=456 VELA_RELEASE_TAG=v1.2.3-rc.1 ./scripts/build-app.sh release Vela --offline-check
```

The [release workflow](../.github/workflows/release.yml) runs only when a `v*` version tag is pushed. Updates to `main` do not start builds or generate artifacts. You can also run it manually from Actions using an existing version tag; select `publish` to publish that tag's Release.

```sh
git tag v1.2.3
git push origin v1.2.3
```

The workflow validates the version, runs Swift/Python/Node tests, builds both apps on the official [Xcode 27 arm64 image](https://github.blog/changelog/2026-10-15-xcode-27-runner-image-generally-available/), and uploads DMG and ZIP downloads with SHA-256 checksums to Actions and GitHub Releases. Tagged versions update both apps' bundle versions; prerelease tags such as `v1.2.3-beta.1` create prereleases. It requires no personal GitHub token and does not create or move version tags or overwrite existing releases.

Without signing secrets it produces an explicitly named `unsigned` testing bundle. To sign with a fixed certificate, configure all three repository Actions secrets in **Settings → Secrets and variables → Actions**:

| Secret | Value |
| --- | --- |
| `MACOS_CERTIFICATE_P12_BASE64` | Base64-encoded P12 containing the signing certificate and private key |
| `MACOS_CERTIFICATE_PASSWORD` | P12 export password |
| `MACOS_SIGNING_IDENTITY` | Certificate SHA-1 or signing identity name |

The certificate is imported into a temporary keychain and deleted after packaging. Partial signing configuration or signing failure stops the build; it never falls back to ad-hoc signing. Keep the same certificate to preserve permissions across updates. CI builds currently target Apple Silicon only and are not notarized. No local certificate or private key is uploaded automatically.

For compilation or unsigned bundle structure checks:

```sh
swift build -c debug
./scripts/build-app.sh release Vela --offline-check
```

Local builds without release overrides use the same version and build number for both apps, currently `1.0.0 (2)`. The unsigned check output is `.build/offline-bundle/Vela.app`. Set `VELA_OUTPUT_DIR` to place signed builds in a different directory.

## Website development

The product site is a static Rspack + xsolid SPA in `website/` and uses Node.js 24.

```sh
cd website
npm ci
npm run dev
```

The preview runs at `http://127.0.0.1:4173`. Run `npm test` to check release selection and `npm run build` to write `website/dist/`. The [Pages workflow](../.github/workflows/pages.yml) deploys website changes from `main`. The download buttons select the highest numeric stable version with an eligible uploaded, signed Apple silicon DMG in the release results. The site's bundled version stays available if the query fails or only returns older candidates.

## Development and checks

```sh
swift test
node --test Tests/WebClient/*.test.cjs
python3 scripts/check-localization.py
python3 scripts/check-companion.py
python3 -m unittest discover -s Tests/Release -p 'test_*.py'
python3 -m unittest discover -s Tests/TouchLab -p 'test_*.py'
.build/debug/VelaConnect --viewport-test
.build/debug/Vela --check-settings-controls
.build/debug/Vela --watch-policy-test
.build/debug/Vela --self-test
```

Use a separate visible desktop session for `--self-test`. The native self-test briefly creates real power assertions and test windows, then releases them. It uses isolated preferences and remote settings. Live Metal rendering checks require a visible desktop; obscured checks are reported as inconclusive.

For browser integration checks without changing the real desktop:

```sh
python3 Tests/WebClient/mock-server.py --port 8769
```

Open `http://127.0.0.1:8769` in a fresh browser context. Load `/language-tests.js`, `/session-tests.js`, or `/touch-tests.js` and call `runLocalizationChecks()`, `runPrivateSessionChecks()`, or `runTouchChecks()` respectively. Run the localization checks first in a fresh page. These fixtures replace WebRTC and API calls; they do not control your Mac.

In a separate fresh context, run localization checks first, then load `/reconnect-tests.js` and call `await runReconnectChecks()`. The reconnect fixture ends the mock session.

See [AGENTS.md](../AGENTS.md) for architecture, localization conventions, and agent workflows, and [TESTING.txt](../TESTING.txt) for additional test boundaries.

## Compatibility and current limits

- Vela retains the existing `app.aiomni.awakepet` and `app.aiomni.awakepet.remoteviewer` bundle identifiers to preserve signing identity and system permissions. Keep the same signing certificate; a changed installation path can still require macOS approval.
- Existing `~/Library/Application Support/AwakePet/RemoteControl` data is reused in place, including its certificate and runtime lock. New installs use `~/Library/Application Support/Vela/RemoteControl`. The rename does not reset passwords or generate new certificates by itself.
- No audio, file transfer, clipboard synchronization, or pre-login access is implemented. Remote control does not itself keep a closed lid awake.
- The existing companion shapes, expressions, and animation sequences are preserved. Run `python3 scripts/check-companion.py` to check asset integrity. Asset provenance and upstream usage restrictions are documented in [ThirdPartyNotices.txt](../Resources/ThirdPartyNotices.txt), which is bundled with the app; these assets are not relicensed by Vela.
- Older files under `Design/` record historical development and acceptance results. They can contain the previous product name and superseded behavior.
