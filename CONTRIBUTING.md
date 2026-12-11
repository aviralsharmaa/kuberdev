# Contributing

Kuberdev changes through pull requests only; nobody pushes to `main`. The owner reviews and merges.

1. Branch from `main`.
2. Make the change. Kuberdev reads clusters and AWS accounts and never changes them; keep it so.
3. Add a file in `changes/` with one line per change people will notice
   (see [changes/README.md](changes/README.md)).
4. Run the tests: `zig build test`, `zig build test-core`, `zig build test-topology`, `zig build test-terminal`.
5. Open a pull request. CI builds the app, runs the tests, builds the DMG (you can download it from
   the run) and checks the changelog line.

## Releases

1. Open a pull request with the output of `scripts/bump-version.py X.Y.Z`: it sets the version and
   moves the lines in `changes/` into `CHANGELOG.md`.
2. When it is merged, `.github/workflows/release.yml` tests and builds the DMG, publishes the GitHub
   release with the DMG, its checksum and `update.txt`, and publishes the website.
3. Installed copies of Kuberdev 0.10 or newer find the release and offer the update.
