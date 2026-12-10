# Kuberdev website

The one-page site at https://kuberdev.in. Plain HTML, CSS and JavaScript: no build step and no dependencies.

```
index.html      the page
css/site.css    styles, in the app's own colors (dark and light)
js/site.js      appearance switch, the working chain model, the dark/light slider, the icon picker
assets/         window screenshots, the ten icons, the favicon and the share picture
```

## Preview

Open `index.html` in a browser, or serve the folder:

```
python3 -m http.server 8080
```

## Publish

The site is on Netlify. Nothing is published by a push: to publish a change, link this folder to the Netlify site once (`netlify link`), then from this folder:

```
netlify deploy --prod
```

## Updating

- Pictures: `../scripts/screenshots/make.sh` retakes the app's screenshots against a made-up demo cluster. Copy the ones the page uses from `../resources/screenshots/raw/` into `assets/shots/`.
- For a new release, change the version, the download link, the size and the SHA-256 in `index.html`.
