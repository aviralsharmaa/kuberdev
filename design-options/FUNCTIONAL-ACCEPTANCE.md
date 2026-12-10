# Goldfish functional acceptance checklist

The selected visual direction is not complete unless these behaviors work. This checklist separates visual approval from functional verification.

## App shell

- Every sidebar item opens the correct page.
- The active item, page title, context, and loading state remain synchronized.
- Content fits at the 1080×700 minimum without horizontal clipping.
- Main content and terminal split resize without overlapping or hiding controls.
- Empty, loading, partial, success, and error states use stable layouts.

## Context and refresh

- Kubeconfig contexts load without blocking the UI.
- Selecting a context refreshes Kubernetes data and opens a new terminal tab for that context.
- `⌘R` refreshes Kubernetes; `⌘⇧R` refreshes AWS.
- Existing data remains visible during refresh.
- Finder-launched builds resolve `kubectl` and AWS CLI.

## Overview

- Metrics show ready/total values rather than decorative placeholders.
- CPU and memory charts show unavailable states when Metrics Server cannot answer.
- Alerts navigate to the affected Pod or Node.
- Degraded workloads and deployment surface use real inventory.

## Kubernetes

- All tabs render: Pods, Nodes, Namespaces, Network, ConfigMaps, Secrets, Events, Storage, Autoscaling, Workloads.
- Namespace and text filters update tables immediately.
- Row selection opens accurate details and the close action clears selection.
- Secret views request and display metadata only.
- Service port-forward commands include context, namespace, service, and port and copy correctly.
- Partial RBAC failures appear as specific issues without hiding permitted resources.

## Resource usage

- Pod and Node metrics display correct units and configured requests/limits.
- Thresholds are warning at 75% and critical at 90%.
- OOMKilled and repeated restart alerts appear and navigate correctly.
- HPA and VPA sections distinguish replica scaling from request recommendations.

## AWS

- Profiles and default regions resolve from the AWS CLI.
- Every tab has real data or a clear empty/permission state.
- Search filters the current resource type.
- Ingress-to-load-balancer matching ignores hostname case and trailing dots.
- Optional permission failures preserve partial inventory and show the failed operation.

## Terminal

- The terminal is a real PTY with interactive input and resize handling.
- Add, select, and close work for multiple tabs.
- Stop sends Ctrl-C; Clear sends Ctrl-L.
- The selected context is injected into the kubectl wrapper.
- Mutating and unknown kubectl verbs require confirmation.
- Protected `sudo` commands use the macOS administrator prompt.

## Topology

- Topology has a permanent navigation destination.
- The graph links AWS and Kubernetes resources only when inventory provides evidence.
- Every edge has a readable relationship label.
- Selection drives a persistent inspector and table fallback.
- Missing RBAC or IAM data appears as unresolved state rather than a fabricated edge.
- Service nodes expose exact port-forward commands.
- Fit, zoom, pan, reset, and keyboard navigation work.

## Multi-cluster

- Add Cluster imports one or more kubeconfig files through a native picker.
- Default and `$KUBECONFIG` sources can be scanned.
- Import preview shows contexts and duplicate-name conflicts before saving.
- Source files remain unchanged and credential values are never copied into Goldfish storage.
- Removing a source removes only Goldfish’s reference.
- Each cluster refreshes independently; one failure does not hide other clusters.
- Context-specific terminal tabs retain their original context.
- The last active cluster and per-cluster UI state persist.
- Multi-cluster topology compare mode keeps unreachable clusters visible and explicit.

## Packaging

- The bundle is `Goldfish.app` with identifier `com.aviral.goldfish`.
- The supplied Goldfish icon appears in Finder, Dock, About, and DMG.
- The packaged executable links AppKit and Metal and not SwiftUI, WebKit, or JavaScriptCore.
- The DMG contains Goldfish.app and an Applications shortcut.

## Release evidence

For the selected direction, capture:

1. Overview at 1360×860 and the 1080×700 minimum.
2. One populated and one empty Kubernetes tab.
3. One populated AWS tab and one permission error.
4. Open resource details and closed resource details.
5. Open, resized, multi-tab terminal.
6. Passing app, core, terminal, bundle, and DMG checks.
