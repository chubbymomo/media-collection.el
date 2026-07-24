# media-collection.el

Save media (Instagram, YouTube, anything [yt-dlp](https://github.com/yt-dlp/yt-dlp)
understands) into a local collection while browsing.

- `media-collection-download-dwim` — in an EXWM browser window, grabs the page
  URL from the browser itself (focus URL bar → copy → unfocus) and queues the
  download; anywhere else, prompts with a clipboard URL as default.
- `media-collection-download` — queue a specific URL.
- `media-collection-dired` — open the collection.

Downloads run asynchronously and are organized per site by yt-dlp's extractor
key (`Instagram/`, `Youtube/`, ...) under `media-collection-directory`
(default `~/Videos/Collection`).

Login-gated sites (Instagram especially) need browser cookies:
`media-collection-cookie-spec` auto-detects the default LibreWolf/Firefox
profile and passes `--cookies-from-browser`.

Some sites are *worse* with cookies — a logged-in YouTube account's cookies
trip bot detection and force a thumbnails-only degraded client. Hosts listed
in `media-collection-no-cookie-hosts` (YouTube by default) are always fetched
without cookies.

## Setup

Requires the `yt-dlp` executable (`media-collection-program`).

```elisp
(use-package media-collection
  :bind (("C-c m d" . media-collection-download-dwim)
         ("C-c m D" . media-collection-dired)))
```

On Guix, `emacs-media-collection` from the
[momo channel](https://github.com/Momo-Softworks/Momo-Channel) carries the
yt-dlp dependency automatically.

## License

GPL-3.0-or-later.
