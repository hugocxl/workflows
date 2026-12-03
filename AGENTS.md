# Working on hugocxl/workflows

Shared GitHub Actions workflows (`.github/workflows/reusable-*.yml`), git hook and script
templates (`templates/`), and `scripts/sync-apple-secrets.sh`. Other hugocxl repositories call
the workflows as `hugocxl/workflows/.github/workflows/reusable-<name>.yml@main`, so every push to
`main` changes their CI at once. Previously part of hugocxl/stack.

## Rules

- Keep workflow inputs backward-compatible: add inputs with defaults, never rename or remove one
  that a caller may pass, and never change a default in a way that breaks existing callers.
- `scripts/commit-lint.py` and `templates/scripts/commit-lint.py` stay identical; CI checks it.
- npm trusted publishing only trusts the calling repository's top-level workflow file, so npm
  publishing stays in each package's own `release.yml`, not in a reusable workflow here.
- Before changing a workflow, search the callers (`gh search code "hugocxl/workflows/.github/workflows/"`)
  and check which inputs they pass.

## Check before you commit

```sh
for f in scripts/*.sh templates/scripts/*.sh templates/githooks/* .githooks/*; do bash -n "$f"; done
python3 -m py_compile scripts/commit-lint.py templates/scripts/*.py
```

Enable the commit hook once per clone: `git config core.hooksPath .githooks`. Commit messages
are `<Added|Changed|Removed|Improved|Fixed>: <One user-facing sentence.>`.
