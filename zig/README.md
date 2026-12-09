# Cluster Zig rewrite

This directory is the full-Zig replacement for the SwiftUI Cluster app.

## Stack

- Zig 0.17.1
- myzig 0.1.28 pinned to commit `42908ee95fe8d17b62d9e39841d35716e5d3c2fb`
- Native AppKit window and Metal-rendered Zig UI
- No HTML, JavaScript, webview, Electron, React, Swift or SwiftUI in the Zig application
- `kubectl` and AWS CLI adapters for existing authentication and RBAC/IAM behavior

## Commands

```bash
cd zig
zig build
zig build test
zig build run
```

## Migration rule

The Swift implementation remains on `main` until the Zig branch passes feature-parity checks and produces a signed, verified DMG. At parity, the Zig application replaces the Swift source and becomes the repository root application.
