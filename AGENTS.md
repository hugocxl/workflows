# Working on hugocxl/workflows

Shared GitHub Actions workflows (`.github/workflows/reusable-*.yml`), git hook and script
templates (`templates/`), and `scripts/sync-apple-secrets.sh`. Other hugocxl repositories call
the workflows as `hugocxl/workflows/.github/workflows/reusable-<name>.yml@main`, so every push to
`main` changes their CI at once. Previously part of hugocxl/stack.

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

## Check before you commit

```sh
for f in scripts/*.sh templates/scripts/*.sh templates/githooks/* .githooks/*; do bash -n "$f"; done
python3 -m py_compile scripts/*.py templates/scripts/*.py
python3 scripts/embed-update-feed.py --check
swift scripts/update-feed.swift self-test   # on a Mac, when the generator changed
```

Enable the commit hook once per clone: `git config core.hooksPath .githooks`. Commit messages
are `<Added|Changed|Removed|Improved|Fixed>: <One user-facing sentence.>`.
