# Vendored myzig terminal plugin

This directory contains the native terminal plugin from myzig 0.1.28, commit
`42908ee95fe8d17b62d9e39841d35716e5d3c2fb`.

It provides a native PTY, myzig rendering, and Ghostty's terminal emulator
through the checksum-pinned `libghostty-vt` runtime described in
`src/myzig-plugin.json`. The source is vendored because the published myzig
package does not export `plugins/terminal`.

Upstream: <https://github.com/hunghg255/myzig/tree/42908ee95fe8d17b62d9e39841d35716e5d3c2fb/plugins/terminal>

License: MIT, see `LICENSE`.
