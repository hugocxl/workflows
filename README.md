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

## Apple release secrets

`scripts/sync-apple-secrets.sh` keeps the Developer ID certificate and App Store Connect API key
in the login keychain and pushes them to the GitHub Actions secrets of every macOS app repository.
Run it without arguments for usage.
