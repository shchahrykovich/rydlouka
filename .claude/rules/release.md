---
paths:
  - "scripts/release.sh"
  - "scripts/sign.sh"
  - "scripts/release-space.sh"
  - "packaging/rydlouka.rb"
---

## Release (`scripts/release.sh`)

- **Releases are local; there is no `release.yml`.** Run `scripts/release.sh <version> --publish` on the
  maintainer's Mac, which holds a `Developer ID Application` certificate in the login keychain.
  Notary credentials come from the environment or the git-ignored `.env.notarize` (an App Store
  Connect API key or an Apple ID with an app-specific password), else the `rydlouka-notary` keychain profile.
  The script builds Release, signs/notarizes/staples the app and DMG, creates the tag and GitHub release on
  `shchahrykovich/rydlouka` (every `gh release` call passes `-R`, since the checkout also has the upstream remote),
  uploads the DMG, then pushes the Homebrew cask to `shchahrykovich/homebrew-apps` using the maintainer's `gh` auth.
  Versions are the fork's own, from 1.0.0, so tags never meet upstream's `v0.x` tags. The tap README lists each
  cask; add the `rydlouka` row by hand on the first publish. The DMG
  container must be codesigned before notarization or `spctl` rejects `hdiutil`'s unsigned image.
  Without `--publish`, the full build/sign/notarize/staple/`spctl` dry-run stops before upload.
- The `agterm-notary` login does not move to a new Mac with the certificate and the Sparkle key: `security` does not
  see it, and Keychain Access did not copy or show it.
  Create a new app-specific password at account.apple.com and store it there with
  `xcrun notarytool store-credentials agterm-notary --team-id H7K73622CK`.
- Each release also ships agterm-server: `release.sh` needs Docker running, runs `scripts/setup-zmx-linux.sh`, and
  packages `agterm-server-VERSION-linux-{aarch64,x86_64}.tar.gz` with `scripts/server-package.sh` before the Xcode
  build. Their sha256 lines go into the app as `Contents/Resources/agterm-server.sha256` before the re-seal (an
  ad-hoc re-seal on the unsigned path), and `--publish` uploads the DMG and both tarballs in one
  `gh release upload --clobber`. `agtermctl server install` trusts only that bundled file, so a tarball rebuilt after
  the app was sealed no longer installs.
  Build the two packages one after the other. Side by side they ran Docker's 8 GB VM out of memory: the compiler was
  killed with signal 9 and the daemon stopped answering.
- `release.sh` refuses to start with under 15 GB free (`AGTERM_RELEASE_FREE_GB` overrides), and after a publish deletes
  the build output, so the next build starts from zero. It keeps this version's packages, the previous version's and the
  Swift SDK download. A dry run or a failed release deletes nothing (`scripts/release-space.sh`).
- `release.sh` copies `packaging/rydlouka.rb` into the tap only when the tap has no cask, then rewrites
  just `version` and `sha256`. Any other cask edit is made by hand in `shchahrykovich/homebrew-apps` too, and the
  two files must stay identical apart from those two lines. `packaging/agterm.rb` is upstream's and unused here.
- Developer ID signing, `sign_app` in `scripts/sign.sh` (shared with `make deploy`), is inside-out: `agtermctl`, zmx,
  `agterm-session-host` and `agterm-automations` are signed first with no entitlements, then Sparkle's XPC services,
  `Autoupdate`, `Updater.app` and the framework, then every `Contents/Frameworks/*.dylib` (Swift back-deployment
  libraries Xcode embeds ad-hoc), then the app is sealed with its TCC entitlements from `agterm.entitlements`.
  `sign_app` rejects any helper carrying them and an app carrying a `com.apple.security.cs.` exception.
- Sparkle: `release.sh` builds with `AGTERM_UPDATE_FEED` set to the `releases/latest/download/appcast.xml` URL, the only
  build that gets an updater. After the DMG staple, `sign_update --account rydlouka` signs the DMG and the script writes
  `build/appcast.xml` with the version, `sparkle:minimumSystemVersion`, the CHANGELOG section as Markdown and the
  signed enclosure, uploaded in a second `gh release upload` once the DMG and tarballs are up. The EdDSA private key is in the login
  keychain under the `rydlouka` account and its public half is `SUPublicEDKey` in Info.plist; keep an exported
  backup (`generate_keys --account rydlouka -x FILE`); losing it leaves existing installs unable to verify
  any later update. `sign_update` may ask for keychain access on its first use.
- `packaging/rydlouka.rb` declares `auto_updates true`: Sparkle updates a brew copy in place, and `brew upgrade` acts
  only when the installed bundle's version is older than the tap's, then installs the same notarized DMG.
  When changing Sparkle or the cask, verify upgrade behavior with both installers.
- Before writing or committing a release section, put the exact `CHANGELOG.md` text in a temp file and
  pass it through the `draft-approval` skill's `draft-review.sh`; address annotations and get explicit
  chat approval. `release.sh:70-85` publishes that text as the GitHub release body.
- **Release only when CI's `Build app` job passed on the `master` tip or on an ancestor on `master`.** With an
  ancestor's run, the diff from that commit to the release tip must match no path in the Swift filter; a skipped job
  does not count on its own. Ordinary same-repo owner PRs skip `Build app`, so the master push run is the first run of
  its checks. On the owner's ordinary pushes it builds the app and its helpers unoptimized, so the run that counts is a
  full one or the version bump's below.
  `release.sh` rebuilds Release and checks the Developer ID signing, but only `Build app` runs the surface
  teardown test and the exact ad-hoc entitlement and plist parity checks. The pre-release push below runs it, since
  its plugin-manifest bump is in the Swift filter.
- **Commit and push the changelog and website version to `master` before `release.sh --publish`.**
  `gh release create` passes `--target master`, so it tags `origin/master`, not local `HEAD`.
  The script pushes only its cloned Homebrew tap; the maintainer must push the main repo.
- Manually set `site/index.html`'s `SoftwareApplication.softwareVersion` in that same pre-release push;
  `release.sh` does not edit it. Cloudflare Pages deploys `site/` on push, and the DMG links already use
  GitHub's latest release.
- Bump `version` in `.claude-plugin/marketplace.json` and both `plugins/agterm/{.claude,.codex}-plugin/plugin.json`
  in that same commit.
  Otherwise `release.sh` bumps them itself and exits before building, asking for a commit and a re-run.
