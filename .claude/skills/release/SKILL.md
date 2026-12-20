---
name: release
description: How OneStage releases work — `just release x.y.z`, the release notes, the GitHub release workflow, signing secrets and the Homebrew cask. Use when cutting a release or changing the release pipeline.
---

# Release
`just release x.y.z` runs the tests, then has headless `claude -p` write user-facing notes with the `app-store-changelog` skill (changes since the last tag, or the first commit) into `.github/release-notes/vx.y.z.md` and opens it in `$EDITOR` (empty → abort; an aborted run's file is reused), then commits it with the `Info.plist` bump, tags `vx.y.z` and pushes.
`.github/workflows/release.yml` (`xcode-27` runner with Xcode 27.3 selected: the code needs the 27.3 SDK; the runner's macOS is 27.0, so it only compiles the tests) checks tag = plist version, imports the "OneStage Development" p12 (secrets `SIGNING_P12`/`SIGNING_P12_PASSWORD`) and fails rather than ship an ad-hoc build, publishes `OneStage-x.y.z.zip` + `.dmg` (body: that notes file as "What's New" + `.github/release-notes.md`'s install section; no notes file → GitHub's generated commit list), then fills version/sha256 into `.github/cask.rb` and pushes it as `Casks/onestage.rb` to `perfect-things/homebrew-tap` (deploy key `TAP_DEPLOY_KEY`). Edit the cask in this repo, not in the tap. Its `url` must keep matching the zip's name.
Started by hand (Actions › Release › Run workflow) it is a trial run that publishes nothing.
