# hugocxl/workflows

Shared GitHub Actions workflows, git hooks and release scripts for the hugocxl repositories.
Previously part of hugocxl/stack.

## Reusable workflows

Call them from a repository's own workflow:

```yaml
jobs:
  ci:
    uses: hugocxl/workflows/.github/workflows/reusable-ci.yml@main
    with:
      validate-command: scripts/validate.sh
```

| Workflow | What it does |
| --- | --- |
| `reusable-ci.yml` | Repository hygiene, commit-message lint, optional Xcode selection, then `validate-command`. |
| `reusable-release-macos.yml` | Versions the pushed commits, validates, signs, notarizes and publishes a macOS app release (stable or beta). |
| `reusable-release-tag.yml` | Tags new versions from `CHANGELOG.md` and publishes a GitHub release for the version each push ends on. |
| `reusable-pages.yml` | Builds a `website/` folder with npm and deploys it to GitHub Pages. |

The inputs of each workflow are listed at the top of its file.

**Every push to main is a release.** The commit-msg hook gives each commit a `CHANGELOG.md` version. When a push arrives without one (a commit made without the hook, on github.com or by a bot), both release workflows write the version from the pushed commit subjects, run the repository's `version-command` with `VERSION` set for files that repeat it, push that as a `[skip ci]` commit and release it. Commit messages outside the format only warn on main, so they never block a release.

## Templates

`templates/` holds the files app repositories copy: `githooks/` (`commit-msg` lints the message
and prepends the `CHANGELOG.md` entry, `post-commit` tags `vX.Y.Z`) and `scripts/`
(`changelog.sh`, `commit-lint.py`, `check-changelog.py`, `dev-signing.sh`, `tag-beta.sh`,
`worktree.sh`).

## Update feed of the paid Mac apps

A release that passes `update-feed-app: <appID>` to `reusable-release-macos.yml` (the hugocxl.com
app id: `filmatte`, `screencap`, `superroutine`, `macbox`) publishes one signed `update.json` for
its single `.dmg`, in the same format for every app. The download URL is
`https://api.hugocxl.com/v1/downloads/<appID>/<version>`, and the feed is signed with the app's
Ed25519 key in the `UPDATE_SIGNING_KEY` secret, which is then required. The feed replaces the
`update.json` listed in `artifact-paths` (or is added as `build/release/update.json`), and a
`SHA256SUMS` beside it that lists `update.json` is written again.

`scripts/update-feed.swift` is the generator: `write <appID> <version> <dmg> <output>`,
`verify <appID> <update.json> <public-key>` and `self-test`. A release that doesn't use the
reusable workflow runs it directly.

## Manual releases

`scripts/release-app.sh <repo> <App> <appID> <artifact patterns...>` does what
`reusable-release-macos.yml` does, on a Mac whose login keychain holds the signing identities. The
private app repos are released with it for now; see AGENTS.md.

## Apple release secrets

`scripts/sync-apple-secrets.sh` keeps the Developer ID certificate and App Store Connect API key
in the login keychain and pushes them to the GitHub Actions secrets of every macOS app repository,
with each app's update signing key. `create-update-key <repo>` creates that key and prints its
public half. Run it with `--help` for usage.

The paid apps depend on the private `hugocxl/subscriptionkit`. `create-deploy-key` adds a read-only
deploy key to it and keeps the private half in the keychain; `sync-deploy-key` (or a full sync)
pushes it as `SUBSCRIPTIONKIT_DEPLOY_KEY` to those apps. When a caller passes that secret,
`reusable-ci.yml` and `reusable-release-macos.yml` fetch the package over SSH with it: a job-only
ssh-agent, GitHub's pinned host key, a git `insteadOf` rewrite of its https URL, and Xcode set to
resolve packages with the system git.
