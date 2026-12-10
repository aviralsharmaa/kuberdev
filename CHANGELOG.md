# Changelog

All notable changes to Kuberdev are listed here, newest first. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the versions follow
[Semantic Versioning](https://semver.org/).

The app shows a release's lines in its update notice, so each one is a short sentence about what
changed for the person using it. Changes that are merged but not yet released wait in
[changes/](changes/README.md).

## [0.10.0] - 2026-12-11

### Added

- Kuberdev checks for a new version when it starts and shows what changed in it.
- Install and restart downloads the new version, replaces the app and starts it again.
- A download that fails its checksum or signature check is not installed, and the app says why.
- Settings shows the installed version, a button to check now and a switch for the automatic check.
- A copy that cannot replace itself opens the release page instead.

## [0.9.1] - 2026-12-11

### Fixed

- The app opens on macOS 13 and newer. 0.9.0 only opened on macOS 26.5.2 or newer.

## [0.9.0] - 2026-12-11

### Added

- The topology chain opens one hop at a time instead of drawing the whole cluster.
- Light appearance, switched in Settings.
- Ten app icons to choose from in Settings.
- A session log for every launch in ~/Library/Logs/Kuberdev.

### Changed

- The app is now called Kuberdev. It was Goldfish, and Goldfish's saved settings are not carried over.

### Fixed

- Long names no longer run out of cards, tables and the top bar.
- A crash in the topology view.

[0.10.0]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.10.0
[0.9.1]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.9.1
[0.9.0]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.9.0
