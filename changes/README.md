# Unreleased changes

Every pull request that changes what people get in the app adds one small file here, named after
the change (`intel-macs.md`, `pod-exit-codes.md`). Each line is one change:

```
Added: Runs on Intel Macs as well as Apple silicon.
Fixed: The Run button in the inspector types the command into the terminal.
```

The kind is one of `Added`, `Changed`, `Fixed`, `Removed`, `Security`. Write the line for the person
using the app: what is new, what works differently, what was fixed. Plain words, one sentence, at
most 140 characters. Separate files mean pull requests never collide in `CHANGELOG.md`.

A release gathers them: `scripts/bump-version.py 0.11.0` moves every line into a new section of
`CHANGELOG.md`, deletes the files, and sets the version. Merging that pull request publishes the
release.
