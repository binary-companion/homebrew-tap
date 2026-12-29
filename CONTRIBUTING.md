# Contributing to the Binary Companion Homebrew tap

Thanks for helping maintain the Binary Companion Homebrew tap. Read
[`README.md`](README.md) and [`AGENTS.md`](AGENTS.md) first.

## Add or update a cask

1. Add or edit `Casks/<name>.rb` following the existing casks.
2. Keep the version and checksum aligned with the app's latest stable release.
3. If you add a new app, add a job to `.github/workflows/bump.yml` that calls
   `scripts/bump-cask.sh <name> <owner/repo>`.
4. Run the local checks before opening a pull request:

```sh
brew style --cask binary-companion/tap
brew audit --cask binary-companion/tap/<name>
```

## Pull requests

- Open pull requests against `main`; do not push directly to `main`.
- Keep each pull request focused, and explain the reason for the change.
- Run the tests under `scripts/tests/` when changing scripts.
- All required CI checks, including `brew style` and `brew audit`, must pass before merge.

Licensed under the MIT license. See [`LICENSE`](LICENSE).
