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
| `reusable-release-tag.yml` | Tags new versions from `CHANGELOG.md` and publishes GitHub releases. |
| `reusable-pages.yml` | Builds a `website/` folder with npm and deploys it to GitHub Pages. |

The inputs of each workflow are listed at the top of its file.

## Templates

`templates/` holds the files app repositories copy: `githooks/` (`commit-msg` lints the message
and prepends the `CHANGELOG.md` entry, `post-commit` tags `vX.Y.Z`) and `scripts/`
(`changelog.sh`, `commit-lint.py`, `check-changelog.py`, `dev-signing.sh`, `tag-beta.sh`,
`worktree.sh`).

## Apple release secrets

`scripts/sync-apple-secrets.sh` keeps the Developer ID certificate and App Store Connect API key
in the login keychain and pushes them to the GitHub Actions secrets of every macOS app repository.
Run it without arguments for usage.
