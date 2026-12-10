#!/usr/bin/env python3
"""Prepares a release: sets the version and gathers changes/*.md into CHANGELOG.md.

  scripts/bump-version.py 0.11.0 [--date 2026-12-20]
  scripts/bump-version.py --check      only check the files in changes/ (CI runs this)

- build.zig.zon gets the new version; everything else reads it from there.
- CHANGELOG.md gets a "## [0.11.0] - <date>" section with the lines from changes/*.md, grouped
  as Keep a Changelog groups them, and the version's link at the end.
- The change files are deleted, and website/index.html shows the new version and changelog.

Commit the result in a pull request. Merging it publishes the release (.github/workflows/release.yml).
"""
import datetime
import pathlib
import re
import subprocess
import sys

root = pathlib.Path(__file__).resolve().parent.parent
kinds = ["Added", "Changed", "Fixed", "Removed", "Security"]
max_notes, max_length = 8, 140


def fail(message):
    sys.exit(f"bump-version: {message}")


args = sys.argv[1:]
check_only = args == ["--check"]
date = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
if "--date" in args:
    i = args.index("--date")
    date = args[i + 1] if i + 1 < len(args) else fail("--date needs YYYY-MM-DD")
    del args[i : i + 2]
if not check_only and (len(args) != 1 or not re.fullmatch(r"\d+\.\d+\.\d+", args[0])):
    fail("usage: bump-version.py X.Y.Z [--date YYYY-MM-DD]")
if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
    fail(f"bad date {date}")
version = None if check_only else args[0]

zon_path = root / "build.zig.zon"
zon = zon_path.read_text()
current = re.search(r'^    \.version = "(\d+\.\d+\.\d+)",$', zon, re.M)
if not current:
    fail("no version in build.zig.zon")
as_tuple = lambda v: tuple(int(p) for p in v.split("."))
if version and as_tuple(version) <= as_tuple(current.group(1)):
    fail(f"{version} is not newer than {current.group(1)}")

fragments = sorted(p for p in (root / "changes").glob("*.md") if p.name != "README.md")
grouped = {k: [] for k in kinds}
for path in fragments:
    for n, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip():
            continue
        m = re.fullmatch(r"(\w+): (.+)", line.strip())
        if not m or m.group(1) not in kinds:
            fail(f"{path.name}:{n}: write 'Added: …', 'Changed: …', 'Fixed: …', 'Removed: …' or 'Security: …'")
        text = m.group(2).strip()
        if len(text) > max_length:
            fail(f"{path.name}:{n}: {len(text)} characters; the update notice shows at most {max_length}")
        grouped[m.group(1)].append(text)
count = sum(len(v) for v in grouped.values())
if check_only:
    if count > max_notes:
        print(f"Note: {count} unreleased lines; a release shows at most {max_notes}, so some will need merging.")
    print(f"changes/: {count} lines in {len(fragments)} files, all readable.")
    sys.exit(0)
if count == 0:
    fail("changes/ has no lines; a release needs at least one")
if count > max_notes:
    fail(f"{count} lines; the update notice shows at most {max_notes}. Merge some into one line.")

log_path = root / "CHANGELOG.md"
log = log_path.read_text()
if f"## [{version}]" in log:
    fail(f"CHANGELOG.md already has {version}")
section = f"## [{version}] - {date}\n"
for kind in kinds:
    if grouped[kind]:
        section += f"\n### {kind}\n\n" + "".join(f"- {t}\n" for t in grouped[kind])
first = log.index("\n## [")
log = log[: first + 1] + section + "\n" + log[first + 1 :]
first_link = re.search(r"^\[\d+\.\d+\.\d+\]: ", log, re.M)
link = f"[{version}]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v{version}\n"
log = log[: first_link.start()] + link + log[first_link.start() :] if first_link else log.rstrip("\n") + "\n\n" + link
log_path.write_text(log)

zon_path.write_text(zon[: current.start(1)] + version + zon[current.end(1) :])
for path in fragments:
    path.unlink()

min_macos = re.search(r'^MIN_MACOS="(.*)"$', (root / "scripts/build-app.sh").read_text(), re.M).group(1)
subprocess.run([sys.executable, str(root / "scripts/update-website.py"), version, min_macos], check=True)
print(f"{current.group(1)} → {version}: {count} changelog lines from {len(fragments)} files. Open a pull request with these changes.")
