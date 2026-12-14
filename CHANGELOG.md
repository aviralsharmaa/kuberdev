# Changelog

All notable changes to Kuberdev are listed here, newest first. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the versions follow
[Semantic Versioning](https://semver.org/).

The app shows a release's lines in its update notice, so each one is a short sentence about what
changed for the person using it. Changes that are merged but not yet released wait in
[changes/](changes/README.md).

## [0.13.2] - 2026-12-15

### Fixed

- An expired Teleport sign-in no longer opens browser tabs that fail; a Sign in to Teleport button signs in and reloads.

## [0.13.1] - 2026-12-11

### Fixed

- Long errors wrap inside their box, and a failed Teleport or AWS sign-in shows what tsh or aws said.
- Overview says when the cluster cannot be reached instead of calling it nominal; cluster cards keep long names inside.
- In a narrow window, table columns narrow together, so names stay readable and no column runs past the edge.

## [0.13.0] - 2026-12-11

### Added

- Select and copy text in any page with ⌘C, or use Copy on an object, an issue or a table row to paste it into a chat or a ticket.
- Slack plugin: send an issue to a channel, or post new failing issues as they appear.
- SigNoz plugin: open an object's logs and traces in SigNoz and count its error logs from the last 15 minutes.

### Changed

- Updates download in the background; a notification says when one is ready, and installing takes a few seconds.
- The terminal uses the app's colors in dark and light, and follows the appearance.
- Settings is a page with General, Clusters, Environment and Plugins tabs; Clusters and the setup guide moved there.
- The rail has an icon per section with a red dot where something fails, sections that fold, and Collapse and Settings at its foot.

### Fixed

- Long cluster names, server addresses and the menu's own rows no longer run past the edge of the cluster menu.

## [0.12.0] - 2026-12-11

### Added

- Filter the chain by namespace and by state (failing, degraded, healthy), with a search box to find any choice.

### Changed

- The chain gets more room: the stage counts moved behind a Stages button, and the issue paths list starts closed.

## [0.11.0] - 2026-12-11

### Added

- Runs on Intel Macs as well as Apple silicon, from one download.
- Each issue quotes Kubernetes or AWS: the reason, container, exit code and what it means, the message and recent warnings.
- Pending pods, workloads with nothing ready and NotReady nodes are reported as issues.
- Where the chain ends, the card says why; rows that are not on the chain say NOT LINKED and why.
- A setup guide on first launch checks for kubectl and a kubeconfig, then covers kubeconfig files, Teleport, and EKS, GKE or AKS.

### Fixed

- kubectl exec plugins such as aws, tsh and gke-gcloud-auth-plugin are found when Kuberdev is opened from Finder.
- Run buttons run their command in the terminal; before, they only printed it.

### Removed

- The old Add Cluster dialog is gone: + Add cluster now opens the setup guide.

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

[0.13.2]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.13.2
[0.13.1]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.13.1
[0.13.0]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.13.0
[0.12.0]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.12.0
[0.11.0]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.11.0
[0.10.0]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.10.0
[0.9.1]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.9.1
[0.9.0]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v0.9.0
