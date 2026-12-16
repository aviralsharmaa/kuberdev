#!/usr/bin/env python3
"""Brings website/index.html up to a release: the version, the download links, the oldest macOS,
the Updates section, which is rebuilt from CHANGELOG.md (the newest release as the app's notice
shows it, and the four before it), and, once the DMG is built, its size and checksum.

  update-website.py VERSION MIN_MACOS                 scripts/bump-version.py, in a release PR
  update-website.py VERSION MIN_MACOS SHA256 SIZE_MB  scripts/build-release.sh, with the built DMG

Without a checksum the page says it is published with the release; js/site.js fills in the
live values from GitHub either way.
"""
import html
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
if len(sys.argv) not in (3, 5):
    sys.exit(__doc__)
version, min_macos = sys.argv[1:3]
sha, size_mb = sys.argv[3:5] if len(sys.argv) == 5 else (None, None)
dmg = f"Kuberdev-{version}.dmg"

# CHANGELOG.md → [(version, date, [(group, [line, ...]), ...]), ...], newest first.
releases = []
for line in (root / "CHANGELOG.md").read_text().splitlines():
    head = re.match(r"## \[(\d+\.\d+\.\d+)\] - (\d{4}-\d{2}-\d{2})$", line)
    if head:
        releases.append((head.group(1), head.group(2), []))
    elif releases and line.startswith("### "):
        releases[-1][2].append((line[4:].strip(), []))
    elif releases and line.startswith("- ") and releases[-1][2]:
        releases[-1][2][-1][1].append(line[2:].strip())
if not releases or releases[0][0] != version:
    sys.exit(f"CHANGELOG.md does not start with {version}.")


def items(lines, indent):
    return "\n".join(f"{indent}<li>{html.escape(text)}</li>" for text in lines)


latest = releases[0]
notice = f"""    <div class="notice" role="img" aria-label="The update notice as the app shows it, for Kuberdev {latest[0]}">
      <p class="notice-head"><span>Update available</span><span>released {latest[1]}</span></p>
      <div class="notice-body">
        <p class="notice-title">Kuberdev {latest[0]}</p>
        <p class="label">What changed</p>
        <ul>
{items([text for _, lines in latest[2] for text in lines], "          ")}
        </ul>
      </div>
      <p class="notice-foot"><span>Kuberdev restarts when it is done.</span><b>Later</b><b class="go">Install and restart</b></p>
    </div>"""

log = []
for number, date, groups in releases[1:5]:
    log.append(f'      <article>\n        <h3>{number} <time datetime="{date}">{date}</time></h3>')
    for group, lines in groups:
        log.append(f'        <p class="label">{html.escape(group)}</p>\n        <ul>\n{items(lines, "          ")}\n        </ul>')
    log.append("      </article>")
block = (
    notice
    + '\n    <div class="log">\n      <p class="label">Earlier releases</p>\n'
    + "\n".join(log)
    + '\n      <a href="https://github.com/aviralsharmaa/kuberdev/blob/main/CHANGELOG.md">Every release</a>\n    </div>'
)

page = root / "website" / "index.html"
text = page.read_text()
swaps = [
    (r"<!-- changelog:start -->.*?<!-- changelog:end -->", lambda m: "<!-- changelog:start -->\n" + block + "\n    <!-- changelog:end -->", 1),
    (r"releases/download/v\d+\.\d+\.\d+/Kuberdev-[\d.]+(?:-arm64)?\.dmg", f"releases/download/v{version}/{dmg}", 2),
    (r'(<span data-live="dmg-name">)[^<]*(</span>)', rf"\g<1>{dmg}\g<2>", 1),
    (r'(data-live="version">Kuberdev )[^<]*(<)', rf"\g<1>{version}\g<2>", 2),
    (r'(<code class="wrap" data-live="sha256">)[^<]*(</code>)', rf"\g<1>{sha or 'published with the release'}\g<2>", 1),
    (r"<li>macOS [\d.]+ or newer</li>", f"<li>macOS {min_macos.removesuffix('.0')} or newer</li>", 1),
    (r"releases/download/v\d+\.\d+\.\d+/kuberdev_[\d.]+_(amd64|arm64)\.deb", rf"releases/download/v{version}/kuberdev_{version}_\g<1>.deb", 2),
    (r"\./kuberdev_[\d.]+_amd64\.deb", f"./kuberdev_{version}_amd64.deb", 2),
]
if size_mb:
    swaps += [
        (r'(<small data-live="size">)[^<]*(</small>)', rf"\g<1>{size_mb} MB\g<2>", 2),
        (r'(<p class="num" data-live="size-num">)[\d.]+(<small>MB</small>)', rf"\g<1>{size_mb}\g<2>", 1),
    ]
for pattern, new, want in swaps:
    text, count = re.subn(pattern, new, text, flags=re.S)
    if count != want:
        sys.exit(f"website/index.html: expected {want} of /{pattern}/, found {count}.")
page.write_text(text)
print(f"website/index.html is at {version}")
