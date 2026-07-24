;;; media-collection.el --- Save media to a collection with yt-dlp -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Willey

;; Author: Samuel Willey <samuel@momosoftworks.com>
;; Maintainer: Samuel Willey <samuel@momosoftworks.com>
;; URL: https://github.com/chubbymomo/media-collection.el
;; Version: 0.1.0
;; Package-Requires: ((emacs "28.1"))
;; Keywords: multimedia, convenience
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Save media (Instagram, YouTube, anything yt-dlp understands) into a
;; local collection while browsing.
;;
;; Entry points:
;;   `media-collection-download-dwim' -- in an EXWM browser window, grabs
;;       the page URL itself (C-l to focus the URL bar, C-c to copy, ESC
;;       to drop focus) and queues the download; anywhere else, prompts
;;       with a URL found on the clipboard as default.
;;   `media-collection-download'      -- prompt/queue a specific URL.
;;   `media-collection-dired'         -- open the collection in dired.
;;
;; Playback is deliberately out of scope: point your usual opener (e.g.
;; openwith) at the collection.
;;
;; Downloads run asynchronously (several at once is fine); each logs to
;; its own buffer and reports in the echo area.  Files are organized per
;; site by yt-dlp's extractor key (Instagram/, Youtube/, ...).
;;
;; Login-gated sites (Instagram especially) need browser cookies:
;; `media-collection-cookie-spec' auto-finds the default LibreWolf or
;; Firefox profile and passes --cookies-from-browser.  Without one,
;; downloads are tried cookieless and a hint is shown on failure.
;;
;; This package only drives the yt-dlp executable
;; (`media-collection-program'); install yt-dlp separately.

;;; Code:

(require 'subr-x)
(require 'url-parse)


(defgroup media-collection nil
  "Save media to a collection with yt-dlp."
  :prefix "media-collection-"
  :group 'multimedia)

(defcustom media-collection-program "yt-dlp"
  "The yt-dlp executable."
  :type 'string)

(defcustom media-collection-directory "~/Videos/Collection"
  "Root of the media collection; yt-dlp adds one subdirectory per site."
  :type 'directory)

(defcustom media-collection-cookie-spec 'auto
  "Cookie source for yt-dlp.
`auto' finds the default LibreWolf/Firefox profile; nil disables
cookies; a string is passed to --cookies-from-browser verbatim (for
example \"firefox:/home/me/.librewolf/abc.default\")."
  :type '(choice (const :tag "Auto-detect LibreWolf/Firefox" auto)
                 (const :tag "No cookies" nil)
                 (string :tag "Explicit --cookies-from-browser value")))

(defcustom media-collection-no-cookie-hosts
  '("youtube.com" "youtu.be" "youtube-nocookie.com")
  "Host suffixes that must NEVER receive browser cookies.
Cookies are required for login-gated sites (Instagram), but on YouTube a
logged-in account's cookies trip bot detection and force a degraded player
client that only serves thumbnails.  A URL whose host matches (as a suffix)
any entry here is downloaded without --cookies-from-browser, regardless of
`media-collection-cookie-spec'."
  :type '(repeat string))

(defcustom media-collection-extra-args
  '("--no-playlist" "--embed-metadata")
  "Extra arguments passed to every yt-dlp invocation."
  :type '(repeat string))

(defcustom media-collection-browser-classes '("librewolf" "firefox" "icecat")
  "EXWM window classes (lowercased) treated as browsers for URL grabbing."
  :type '(repeat string))

(defcustom media-collection-profile-directories
  '("~/.librewolf"
    "~/.config/librewolf/librewolf"     ;XDG-patched builds (e.g. Guix)
    "~/.mozilla/firefox"
    "~/.config/mozilla/firefox")
  "Directories searched (in order) for a browser profiles.ini."
  :type '(repeat directory))

(defcustom media-collection-output-template
  "%(extractor_key)s/%(title).100B [%(id)s].%(ext)s"
  "yt-dlp -o template, relative to `media-collection-directory'."
  :type 'string)

(defun media-collection--find-browser-profile ()
  "Return the default LibreWolf/Firefox profile directory, or nil."
  (catch 'found
    (dolist (base media-collection-profile-directories)
      (let* ((dir (expand-file-name base))
             (ini (expand-file-name "profiles.ini" dir)))
        (when (file-readable-p ini)
          (with-temp-buffer
            (insert-file-contents ini)
            ;; Prefer the [Install*] Default= entry; fall back to the
            ;; first Path= found.
            (let ((path (or (and (re-search-forward
                                  "^\\[Install[^]]*\\]" nil t)
                                 (re-search-forward "^Default=\\(.+\\)$" nil t)
                                 (match-string 1))
                            (progn (goto-char (point-min))
                                   (and (re-search-forward
                                         "^Path=\\(.+\\)$" nil t)
                                        (match-string 1))))))
              (when path
                (throw 'found (expand-file-name path dir))))))))
    nil))

(defun media-collection--host-no-cookies-p (url)
  "Non-nil if URL's host matches `media-collection-no-cookie-hosts'."
  (when-let* ((host (url-host (url-generic-parse-url url))))
    (seq-some (lambda (bad)
                (or (string= host bad)
                    (string-suffix-p (concat "." bad) host)))
              media-collection-no-cookie-hosts)))

(defun media-collection--cookie-args (url)
  "Compute --cookies-from-browser arguments for URL.
Honors `media-collection-cookie-spec', but returns nil for URLs whose host
matches `media-collection-no-cookie-hosts'."
  (unless (media-collection--host-no-cookies-p url)
    (pcase media-collection-cookie-spec
      ('nil nil)
      ((and (pred stringp) spec) (list "--cookies-from-browser" spec))
      ('auto (when-let ((profile (media-collection--find-browser-profile)))
               (list "--cookies-from-browser" (concat "firefox:" profile)))))))

(defun media-collection--url-at-clipboard ()
  "Return a URL from the clipboard/kill-ring, or nil."
  (let ((s (or (ignore-errors (gui-get-selection 'CLIPBOARD 'STRING))
               (ignore-errors (current-kill 0 t)))))
    (when (and s (string-match-p "\\`https?://" (string-trim s)))
      (string-trim s))))

;;;###autoload
(defun media-collection-download (url)
  "Download URL into the collection with yt-dlp, asynchronously.
Return the yt-dlp process."
  (interactive
   (list (read-string "Save media URL: "
                      (media-collection--url-at-clipboard))))
  (setq url (string-trim url))
  (unless (string-match-p "\\`https?://" url)
    (user-error "Not an http(s) URL: %s" url))
  (let* ((dir (expand-file-name media-collection-directory))
         (buf (generate-new-buffer
               (format " *yt-dlp %s*" (truncate-string-to-width url 60))))
         (cookie-args (media-collection--cookie-args url))
         (args `(,media-collection-program
                 "-o" ,(concat dir "/" media-collection-output-template)
                 ,@cookie-args
                 ,@media-collection-extra-args
                 "--" ,url)))
    (make-directory dir t)
    (message "Collecting %s ..." url)
    (make-process
     :name "yt-dlp" :buffer buf :command args :noquery t
     :sentinel
     (lambda (proc _event)
       (when (memq (process-status proc) '(exit signal))
         (if (eq 0 (process-exit-status proc))
             (progn (message "Saved to collection: %s" url)
                    (kill-buffer (process-buffer proc)))
           (message "yt-dlp FAILED (%d) for %s — see buffer %s%s"
                    (process-exit-status proc) url
                    (buffer-name (process-buffer proc))
                    (if cookie-args ""
                      " (no browser cookies used; log in and set \
`media-collection-cookie-spec' for gated sites)"))))))))

(defun media-collection--exwm-browser-p ()
  "Non-nil when the current buffer is an EXWM browser window."
  (and (derived-mode-p 'exwm-mode)
       (boundp 'exwm-class-name) exwm-class-name
       (member (downcase exwm-class-name)
               media-collection-browser-classes)))

;;;###autoload
(defun media-collection-download-dwim ()
  "Save the media being looked at.
In an EXWM browser window, grab the page URL from the browser itself;
otherwise prompt, defaulting to a URL on the clipboard."
  (interactive)
  (if (and (media-collection--exwm-browser-p)
           (fboundp 'exwm-input--fake-key))
      (progn
        ;; Focus the URL bar (selects the URL), copy it, drop focus back.
        (exwm-input--fake-key ?\C-l)
        (run-at-time 0.15 nil #'exwm-input--fake-key ?\C-c)
        (run-at-time 0.3 nil #'exwm-input--fake-key 'escape)
        (run-at-time 0.45 nil
                     (lambda ()
                       (let ((url (media-collection--url-at-clipboard)))
                         (if url (media-collection-download url)
                           (call-interactively
                            #'media-collection-download))))))
    (call-interactively #'media-collection-download)))

;;;###autoload
(defun media-collection-dired ()
  "Open the media collection in dired."
  (interactive)
  (dired (expand-file-name media-collection-directory)))

(provide 'media-collection)
;;; media-collection.el ends here
