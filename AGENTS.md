# Working on hugocxl/workflows

Shared GitHub Actions workflows (`.github/workflows/reusable-*.yml`), git hook and script
templates (`templates/`), and `scripts/sync-apple-secrets.sh`. Other hugocxl repositories call
the workflows as `hugocxl/workflows/.github/workflows/reusable-<name>.yml@main`, so every push to
`main` changes their CI at once. The macOS release callers, which hold signing keys, pin a full
commit SHA instead; when a caller bumps its pin, read the commits in between. Previously part of hugocxl/stack.

## Rules

- Keep workflow inputs backward-compatible: add inputs with defaults, never rename or remove one
  that a caller may pass, and never change a default in a way that breaks existing callers.
- `scripts/commit-lint.py` and `templates/scripts/commit-lint.py` stay identical; CI checks it.
- `reusable-release-macos.yml` carries a copy of `scripts/update-feed.swift` (a called workflow
  can't read this repository's files). After editing the generator, run
  `scripts/embed-update-feed.py` and `swift scripts/update-feed.swift self-test`; CI checks the copy.
- The update feed format and its signed message are a contract with the apps' updater and the
  hugocxl.com Worker: never change them for an existing schema.
- npm trusted publishing only trusts the calling repository's top-level workflow file, so npm
  publishing stays in each package's own `release.yml`, not in a reusable workflow here.
- Before changing a workflow, search the callers (`gh search code "hugocxl/workflows/.github/workflows/"`)
  and check which inputs they pass.

## Defaults and inputs agents ask about

- The Mac jobs default to runner label `xcode-27` and `/Applications/Xcode_27.1.app`
  (`runs-on` and `xcode-path` inputs). If that Xcode isn't installed, the job keeps the runner's
  selected one and prints a notice.
- `update-feed-app: <appID>` on `reusable-release-macos.yml` (filmatte, screencap, superroutine,
  macbox) writes and signs the app's `update.json` with `UPDATE_SIGNING_KEY`, downloading from
  `https://api.hugocxl.com/v1/downloads/<appID>/<version>`. MacBox vendors a copy of
  `scripts/update-feed.swift` in its own `scripts/`; keep it identical below the header.

## Private SwiftPM dependency (subscriptionkit)

The paid apps depend on `https://github.com/hugocxl/subscriptionkit.git`, a private repository,
and a job's `GITHUB_TOKEN` can't read another private repository. So subscriptionkit has a
read-only deploy key, "app CI (read-only)". Its private half lives in the login keychain (service
`hugocxl-apple-release`, account `subscriptionkit-deploy-key`, base64 of the OpenSSH key);
`scripts/sync-apple-secrets.sh create-deploy-key` makes it and `sync-deploy-key` (or a full sync)
pushes it as the `SUBSCRIPTIONKIT_DEPLOY_KEY` secret to the repos in `DEPLOY_KEY_REPOS`.

When a caller passes that secret, `reusable-ci.yml` and `reusable-release-macos.yml`:

1. start a job-only ssh-agent with the key and trust GitHub's pinned ed25519 host key;
2. rewrite the https URL to SSH with a git `insteadOf` set through `GIT_CONFIG_*` env, so nothing
   is written to the runner's git config;
3. set `IDEPackageSupportUseBuiltinSCM = YES` so xcodebuild resolves packages with the system git
   (YES means system git; NO keeps Xcode's built-in client, which ignores the agent and the
   rewrite), and restore the previous value when the job ends.

A new app that links subscriptionkit goes in `DEPLOY_KEY_REPOS` and passes the secret from its
`ci.yml` (its `release.yml` inherits it).

## Releases today

For now the private app repos are released by hand from the Mac mini M2 Pro, not by these
workflows: GitHub Actions minutes are paid for private repositories, and Hugo has chosen not to
use Actions for them yet. The workflows here stay the target state; keep them working and
backward-compatible. The manual stand-in for `reusable-release-macos.yml` is
`scripts/release-app.sh <repo> <App> <appID> <artifact patterns...>`; on the Mac mini M2 Pro and the MacBook Air, `~/.release-app.sh` is a
link to it in `~/repos/workflows`, so pull that checkout before releasing. Run it on the mini in
a Tab session there, because over plain SSH its login keychain is locked. It fast-forwards
`~/repos/<repo>` to `origin/main`, which must already carry its `vX.Y.Z` tag, runs the app's
`scripts/release.sh`, then writes and signs the update feed with `scripts/update-feed.swift` and
publishes the GitHub release. When you change what the release workflow does, change this script
to match.

## Check before you commit

```sh
for f in scripts/*.sh templates/scripts/*.sh templates/githooks/* .githooks/*; do bash -n "$f"; done
python3 -m py_compile scripts/*.py templates/scripts/*.py
python3 scripts/embed-update-feed.py --check
swift scripts/update-feed.swift self-test   # on a Mac, when the generator changed
```

Enable the commit hook once per clone: `git config core.hooksPath .githooks`. Commit messages
are `<Added|Changed|Removed|Improved|Fixed>: <One user-facing sentence.>`.
