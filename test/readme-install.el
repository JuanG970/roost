;;; readme-install.el --- The README's install steps, followed -*- lexical-binding: t; -*-

;; emacs -Q --batch -l test/readme-install.el
;;
;; Evaluates the README's own block in an Emacs 30 with an empty home and
;; MELPA, as it asks, then checks that Roost is there as it says.  It
;; installs packages: run it with a HOME of its own, as the workflow does
;; (.github/workflows/phone.yml), which also has Git take this checkout for
;; the address in the README.

(require 'package)
(require 'use-package)
(add-to-list 'package-archives '("melpa" . "https://melpa.org/packages/") t)
(package-initialize)
(setq debug-on-error t
      ;; Else a failure is only a warning.
      use-package-expand-minimally t)

(let ((readme (expand-file-name "../README.md" (file-name-directory load-file-name))) forms)
  (with-temp-buffer
    (insert-file-contents readme)
    (search-forward "```elisp\n")
    (let ((end (save-excursion (search-forward "\n```") (match-beginning 0))))
      (while (progn (forward-comment (point-max)) (< (point) end))
        (push (read (current-buffer)) forms))))
  (dolist (form (nreverse forms))
    (message "README: %S" (seq-take form 2))
    (eval form t)))

(dolist (check '((featurep 'roost) (featurep 'ghostel-tmux) roost-watch-mode roost-sidebar-mode
                 (eq (key-binding (kbd "C-c r")) 'roost-dispatch) (commandp 'roost-doctor)
                 ;; The helper and the phone's files came along.
                 (file-exists-p (expand-file-name "scripts/roost_remote.py" (file-name-directory (locate-library "roost"))))
                 (progn (require 'roost-phone) (commandp 'roost-phone))
                 (> (length (roost-phone--asset "/app.js")) 1000)))
  (unless (eval check t) (error "After the README's steps, not so: %S" check))
  (message "ok    %S" check))
(kill-emacs 0)

;;; readme-install.el ends here
