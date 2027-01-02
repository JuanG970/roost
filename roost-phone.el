;;; roost-phone.el --- Your agents, on your phone -*- lexical-binding: t; -*-

;; Copyright (C) 2027  JuanG970 and the Roost contributors

;; Assisted-by: Claude
;; Keywords: tools, processes
;; URL: https://github.com/JuanG970/roost
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; `M-x roost-phone' serves a few pages from this Emacs to your phone:
;; every agent and whose turn it is, what each one said, a box to answer
;; it in, a new task, and Catch me up, which reads out what happened
;; while you were away.  docs/phone.md says how to reach it.
;;
;; The server listens on this machine alone; something you trust, such
;; as `tailscale serve', takes it to your phone.  Each request needs the
;; token that pairing leaves on the phone.  As elsewhere in Roost, an
;; agent's permission prompt is answered only in the agent's own
;; interface: no page here answers one, merges or discards.
;;
;; `roost-phone-respond' is the whole app without the server, for a
;; server of your own: a request in, the parts of a page out.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'url-util)
(require 'roost)

(defgroup roost-phone nil
  "Roost's agents, on your phone."
  :group 'roost
  :prefix "roost-phone-")

(defcustom roost-phone-port 7337
  "The port on this machine that `roost-phone-mode' listens on."
  :type 'natnum)

(defcustom roost-phone-token-file (locate-user-emacs-file "roost-phone-token")
  "Where the token a paired phone holds is kept, readable by you alone.
Delete it, and turn `roost-phone-mode' off and on, to unpair every phone."
  :type 'file)

(defcustom roost-phone-address nil
  "Where your phone reaches `roost-phone-mode'.
Such as \"https://laptop.example.ts.net\".  It is used for the pairing link only.  Nil means this machine's own
address, for trying the pages in a browser here."
  :type '(choice (const :tag "This machine" nil) string))

(defcustom roost-phone-agents nil
  "The agents a new task can have, as (LABEL AGENT COMMAND...).
LABEL is what the page calls it, AGENT one Roost knows, such as
\"claude\", and COMMAND the program and arguments that start it, as in
`roost-agent-commands'.  The first is chosen to begin with.  It can
also be a function that gives such a list.  Nil means the agents of
`roost-agent-commands', `roost-default-agent' first."
  :type '(choice (const :tag "As in Emacs" nil)
                 (repeat (cons string (repeat string)))
                 function))

(defvar roost-phone-base ""
  "What each address on a page starts with, such as \"/roost\".")

(defvar roost-phone-links-function nil
  "Function giving a task's links, as a list of (LABEL . URL), or nil.
For a server of your own that knows where an agent's session opens on
the phone.  Only https addresses are used.")

(defvar roost-phone-refusal-function nil
  "Function that says why a new task can't start, or nil when it can.
Called with its project, a directory, and its agent, as an entry of
`roost-phone-agents'.  For what you know would stop the agent at a
question with nobody there to answer, such as a folder it does not
trust.")

(defconst roost-phone--prompt-limit 20000 "The most characters a prompt from the phone may have.")

;;;; HTML

(defun roost-phone--escape (string)
  "STRING as HTML text, or between double quotes in a tag."
  (replace-regexp-in-string
   "[&<>\"']"
   (lambda (char) (pcase char ("&" "&amp;") ("<" "&lt;") (">" "&gt;") ("\"" "&quot;") (_ "&#39;")))
   (roost--shown-text (substring-no-properties string)) t t))

(defun roost-phone--html (node)
  "NODE as HTML.
A string is text; (TAG ATTRIBUTES . CHILDREN) an element, ATTRIBUTES an
alist whose nil values are left out and whose t values stand alone; nil
is nothing, and any other list its elements, one after another."
  (pcase node
    ('nil "")
    ((pred stringp) (roost-phone--escape node))
    ((pred numberp) (number-to-string node))
    (`(,(and tag (pred symbolp) (pred identity)) ,attributes . ,children)
     (concat "<" (symbol-name tag)
             (mapconcat (pcase-lambda (`(,name . ,value))
                          (cond ((null value) "")
                                ((eq value t) (format " %s" name))
                                (t (format " %s=\"%s\"" name (roost-phone--escape (format "%s" value))))))
                        attributes "")
             ">"
             (unless (memq tag '(input meta link br hr))
               (concat (mapconcat #'roost-phone--html children "")
                       "</" (symbol-name tag) ">"))))
    (_ (mapconcat #'roost-phone--html node ""))))

(defconst roost-phone--inline
  (rx (or (seq "`" (group (+ (not (any "`\n")))) "`")
          (seq "**" (group (not (any "*\n ")) (*? nonl)) "**")
          (seq "[" (group (+ (not (any "]\n")))) "](" (group "http" (? "s") "://" (+ (not (any ") \t\n")))) ")")
          (group "http" (? "s") "://" (+ (not (any " \t\n<>\"`"))))))
  "What an agent's Markdown has inside a line: code, bold, a link, a URL.")

(defun roost-phone--link (label url)
  "LABEL, a link to URL, which opens outside the app."
  `(a ((href . ,url) (target . "_blank") (rel . "noopener noreferrer")) ,label))

(defun roost-phone--spans (line)
  "LINE, a line of Markdown, as nodes."
  (let ((start 0) nodes)
    (while (string-match roost-phone--inline line start)
      (let ((from (match-beginning 0)) (to (match-end 0))
            (code (match-string 1 line)) (bold (match-string 2 line))
            (label (match-string 3 line)) (target (match-string 4 line)) (url (match-string 5 line)))
        (push (substring line start from) nodes)
        (push (cond (code `(code nil ,code))
                    (bold `(b nil ,(roost--strip-markdown bold)))
                    (label (roost-phone--link (roost--strip-markdown label) target))
                    (t (setq url (roost--trim-url url "")
                             to (+ (match-beginning 5) (length url)))
                       (roost-phone--link url url)))
              nodes)
        (setq start to)))
    (push (substring line start) nodes)
    (nreverse nodes)))

(defun roost-phone--prose (text)
  "TEXT, an agent's Markdown, as nodes.
Fenced code and tables keep their lines; the rest is headings, lists and
paragraphs."
  (let ((lines (split-string (or text "") "\r?\n")) nodes paragraph items)
    (cl-labels ((end-paragraph ()
                  (when paragraph
                    (push `(p nil ,(roost-phone--spans (string-join (nreverse paragraph) " "))) nodes)
                    (setq paragraph nil)))
                (end-list ()
                  (when items
                    (push `(ul ((class . "points")) ,(nreverse items)) nodes)
                    (setq items nil)))
                (end-all () (end-paragraph) (end-list)))
      (while lines
        (let ((line (pop lines)))
          (cond
           ((string-match "\\`[ \t]*\\(```+\\|~~~+\\)" line)
            (let ((fence (match-string 1 line)) code)
              (end-all)
              (while (and lines (not (string-prefix-p fence (string-trim-left (car lines)))))
                (push (pop lines) code))
              (pop lines)
              (push `(pre nil ,(string-join (nreverse code) "\n")) nodes)))
           ((string-prefix-p "|" (string-trim-left line))
            (end-all)
            (let ((table (list line)))
              (while (and lines (string-prefix-p "|" (string-trim-left (car lines))))
                (push (pop lines) table))
              (push `(pre ((class . "table")) ,(string-join (nreverse table) "\n")) nodes)))
           ((string-match "\\`#\\{1,6\\}[ \t]+\\(.+?\\)[ \t#]*\\'" line)
            (let ((title (match-string 1 line)))
              (end-all)
              (push `(h3 nil ,(roost-phone--spans title)) nodes)))
           ((string-match "\\`[ \t]*\\(?:[-*+]\\|\\([0-9]+[.)]\\)\\)[ \t]+\\(.*\\)\\'" line)
            (let ((number (match-string 1 line)) (said (match-string 2 line)))
              (end-paragraph)
              (push `(li nil ,(and number (concat number " ")) ,(roost-phone--spans said)) items)))
           ((string-blank-p line) (end-paragraph))
           ((and items (not paragraph) (string-match-p "\\`[ \t]" line))
            ;; A list's item, gone on over a second line.
            (setcar items (append (car items) (list " " (roost-phone--spans (string-trim line))))))
           (t (end-list) (push (string-trim line) paragraph)))))
      (end-all))
    (nreverse nodes)))

;;;; Tasks

(defconst roost-phone--words
  '(("permission" "Asks you" yours) ("prompt" "Held at start-up" yours)
    ("ready" "Ready" yours) ("interrupted" "Interrupted" yours)
    ("error" "Turn failed" failed) ("failed" "Failed" failed) ("crashed" "Crashed" failed)
    ("exited" "Exited" failed) ("ci failed" "Checks failed" failed)
    ("comments" "New comments" yours) ("conflicts" "Conflicts" yours) ("to merge" "Ready to merge" yours)
    ("running" "Working" working) ("background" "Working" working) ("starting" "Starting" working)
    ("quiet" "Gone quiet" yours)
    ("merged" "Merged" done) ("idle" "Seen" done) ("stopped" "Stopped" done) ("offline" "Host offline" done))
  "What the pages call each status, and the colour it has.")

(defun roost-phone--status (task)
  "TASK's status for the pages, a key of `roost-phone--words' or a new one."
  (roost--quieted task (if (equal (roost--display-status task) "offline") "offline"
                         (roost--attention-status task))))

(defun roost-phone--word (task)
  "TASK's status as a mark for a page."
  (pcase-let* ((status (roost-phone--status task))
               (`(,label ,colour) (or (cdr (assoc status roost-phone--words)) (list (capitalize status) 'done))))
    `(span ((class . ,(format "state %s" colour))) (i nil) ,label)))

(defun roost-phone--working-p (task)
  "Whether TASK's agent is at work, and so waits for nothing."
  (and (not (roost--waiting-p task))
       (member (roost-phone--status task) '("running" "background" "starting" "quiet"))))

(defun roost-phone--ago (timestamp)
  "How long ago TIMESTAMP was, in words, or nil."
  (when-let* ((seconds (roost--seconds-since timestamp)))
    (let ((say (lambda (n unit) (format "%d %s%s ago" n unit (if (= n 1) "" "s")))))
      (cond ((< seconds 60) "just now")
            ((< seconds 3600) (format "%d min ago" (/ seconds 60)))
            ((< seconds 86400) (format "%d h ago" (/ seconds 3600)))
            (t (funcall say (/ seconds 86400) "day"))))))

(defun roost-phone--place (task)
  "The project TASK is in, and its host when that is not this machine."
  (concat (roost--project-name task)
          (when-let* ((host (roost--field task 'host))) (concat " on " host))))

(defun roost-phone--groups ()
  "Roost's tasks as (WAITING WORKING REST), each in the order to read them.
What waits comes as `roost-next-waiting' takes it, most pressing first
and then longest waiting; what works, latest news first; and so the rest."
  (let ((tasks (roost-tasks))
        (at (lambda (task) (or (roost--field task 'updatedAt) ""))))
    (list (sort (seq-filter #'roost--waiting-p tasks)
                (lambda (a b)
                  (let ((x (roost--attention-rank a)) (y (roost--attention-rank b)))
                    (if (= x y) (string< (funcall at a) (funcall at b)) (< x y)))))
          (sort (seq-filter #'roost-phone--working-p tasks)
                (lambda (a b) (string> (funcall at a) (funcall at b))))
          (sort (seq-remove (lambda (task) (or (roost--waiting-p task) (roost-phone--working-p task))) tasks)
                (lambda (a b) (string> (funcall at a) (funcall at b)))))))

(defun roost-phone--find (params)
  "The task PARAMS name by id and host, or a `user-error'."
  (let ((id (cdr (assoc "id" params))) (host (cdr (assoc "host" params))))
    (or (gethash (list (and host (not (string-empty-p host)) host) id) roost--tasks)
        (user-error "Roost no longer has that task"))))

(defun roost-phone--uri (path &rest params)
  "PATH on these pages, with PARAMS, each (NAME . VALUE), nil values left out."
  (let ((query (mapconcat (pcase-lambda (`(,name . ,value))
                            (concat name "=" (url-hexify-string (format "%s" value))))
                          (seq-filter #'cdr params) "&")))
    (concat roost-phone-base path (unless (string-empty-p query) (concat "?" query)))))

(defun roost-phone--task-uri (task &rest params)
  "The address of TASK's page, with PARAMS."
  (apply #'roost-phone--uri "/task" (cons "id" (roost--field task 'id))
         (cons "host" (roost--field task 'host)) params))

(defun roost-phone--links (task)
  "The buttons that open TASK elsewhere on the phone."
  (delq nil
        (mapcar (pcase-lambda (`(,label . ,url))
                  (when (and (stringp url) (string-prefix-p "https://" url))
                    `(a ((class . "btn small") (href . ,url) (target . "_blank") (rel . "noopener noreferrer"))
                        ,label)))
                (when roost-phone-links-function (funcall roost-phone-links-function task)))))

(defun roost-phone--send-refusal (task)
  "Why nothing can be sent to TASK's agent now, or nil."
  (let ((status (roost-phone--status task)))
    (cond ((equal status "offline") "Its host can’t be reached.")
          ((equal status "permission") "It is asking you something: answer that in the agent’s own interface first.")
          ((member status '("prompt" "starting")) "It is still starting.")
          ((not (roost--agent-running-p task)) "Its agent isn’t running: resume it from Emacs."))))

;;;; Pages

(defun roost-phone--hidden (params)
  "PARAMS, each (NAME . VALUE), as hidden fields."
  (mapcar (pcase-lambda (`(,name . ,value))
            (when value `(input ((type . "hidden") (name . ,name) (value . ,value)))))
          params))

(defun roost-phone--nonce ()
  "An ID for one form, so that sending it twice does it once."
  (roost-phone--digest (random) (float-time) (emacs-pid)))

(defun roost-phone--digest (&rest parts)
  "An ID made from PARTS, the same for the same ones."
  (substring (secure-hash 'sha256 (encode-coding-string (format "%S" parts) 'utf-8)) 0 32))

(defun roost-phone--turn (task)
  "Which turn of TASK's agent you would answer now."
  (if (roost-phone--working-p task) "working" (roost--field task 'updatedAt)))

(defun roost-phone--card (task)
  "TASK as a card of the list: its state, its name and why it waits."
  (let ((why (if (roost--waiting-p task) (roost--waiting-reason task)
               (if (roost-phone--working-p task)
                   (when-let* ((prompt (or (roost--latest-prompt task) (roost--prompt-text task))))
                     (concat "You asked: " (roost--one-line prompt)))
                 (roost--last-message-summary task))))
        (offers (length (roost--offers task))))
    `(a ((class . "agent") (href . ,(roost-phone--task-uri task)))
        (span ((class . "head")) ,(roost-phone--word task)
              (span ((class . "meta")) ,(roost-phone--ago (roost--field task 'updatedAt))))
        (span ((class . "title")) ,(roost--field task 'name))
        ,(when why `(span ((class . "why")) ,(truncate-string-to-width why 220 nil nil "…")))
        (span ((class . "meta")) ,(roost-phone--place task)
              ,(when (> offers 0) (format " · offers %d more task%s" offers (if (= offers 1) "" "s")))))))

(defun roost-phone--section (title tasks &optional folded)
  "TASKS under TITLE; FOLDED behind a tap."
  (when tasks
    (let ((cards `(div ((class . "list")) ,(mapcar #'roost-phone--card tasks))))
      (if folded
          `(details ((class . "section") (data-key . ,title))
                    (summary nil (h2 nil ,title) (span ((class . "count")) ,(length tasks)))
                    ,cards)
        `(section nil (h2 nil ,title) ,cards)))))

(defun roost-phone--home ()
  "The first page: every agent, by whose turn it is."
  (pcase-let ((`(,waiting ,working ,rest) (roost-phone--groups)))
    (list :title "Agents" :tab "home" :poll (if working 6 20)
          :html (list
                 `(div ((class . "pair top-actions"))
                       (a ((class . "btn") (href . ,(roost-phone--uri "/catch-up"))) "Catch me up")
                       (a ((class . "btn primary") (href . ,(roost-phone--uri "/new"))) "New task"))
                 (roost-phone--section "Waiting for you" waiting)
                 (roost-phone--section "Working" working)
                 (unless (or waiting working)
                   `(p ((class . "empty")) ,(if rest "Nothing waits for you, and no agent is at work."
                                              "No tasks yet. Start one.")))
                 (roost-phone--section "Everything else" rest t)))))

(defun roost-phone--files (task)
  "The files TASK changes, in short."
  (let* ((files (append (roost--field task 'files) nil))
         (shown (seq-take files 30)))
    (when-let* ((summary (and (not (roost--conversation-p task)) (roost--changes task)))
                ((not (string-empty-p summary))))
      `(details ((class . "section") (data-key . "files"))
                (summary nil (h2 nil "Changes") (span ((class . "count")) ,summary))
                (ul ((class . "files"))
                    ,(mapcar (lambda (file)
                               (let ((added (alist-get 'added file)) (deleted (alist-get 'deleted file)))
                                 `(li nil (code nil ,(or (alist-get 'path file) ""))
                                      (span ((class . "num"))
                                            ,(when (and (numberp added) (> added 0)) `(ins nil "+" ,added)) " "
                                            ,(when (and (numberp deleted) (> deleted 0)) `(del nil "−" ,deleted))))))
                             shown))
                ,(when (> (length files) (length shown))
                   `(p ((class . "hint")) ,(format "And %d more." (- (length files) (length shown)))))
                (p ((class . "hint")) "Review and merge them from Emacs.")))))

(defun roost-phone--offers (task)
  "What TASK's agent offered, each with a way to start it."
  (when-let* ((offers (roost--offers task)))
    `(section nil (h2 nil "It offers")
              (div ((class . "list"))
                   ,(mapcar (lambda (offer)
                              `(a ((class . "agent")
                                   (href . ,(roost-phone--uri "/new" (cons "from" (roost--field task 'id))
                                                              (cons "host" (roost--field task 'host))
                                                              (cons "offer" (alist-get 'id offer)))))
                                  (span ((class . "title")) ,(alist-get 'title offer))
                                  (span ((class . "why")) ,(truncate-string-to-width
                                                            (roost--one-line (alist-get 'brief offer)) 220 nil nil "…"))))
                            offers)))))

(defun roost-phone--task-page (params)
  "One task, which PARAMS name: what it said, and a box to answer it in."
  (let* ((task (roost-phone--find params))
         (refusal (roost-phone--send-refusal task))
         (request (roost--permission-request task))
         (standing (roost--field task 'standing))
         (prompt (or (roost--latest-prompt task) (roost--prompt-text task)))
         (reply (roost--field task 'lastMessage))
         (links (roost-phone--links task)))
    (list :title (roost--field task 'name) :back (list (roost-phone--uri "/") "Agents")
          :poll (if (or (roost-phone--working-p task) (assoc "done" params)) 4 15)
          :html
          (list
           (pcase (cdr (assoc "done" params))
             ("sent" '(p ((class . "bar ok") (role . "status")) "Sent. What it does next shows here."))
             ("already" '(p ((class . "bar") (role . "status")) "That had gone already, so it was not sent twice."))
             ("seen" '(p ((class . "bar ok") (role . "status")) "Marked as seen."))
             ("started" '(p ((class . "bar ok") (role . "status")) "Started.")))
           `(p ((class . "head")) ,(roost-phone--word task)
               (span ((class . "meta")) ,(string-join
                                          (delq nil (list (roost-phone--place task)
                                                          (roost--agent-name (or (roost--field task 'agent) "claude"))
                                                          (roost-phone--ago (roost--field task 'updatedAt))))
                                          " · ")))
           (when request
             `(div ((class . "ask")) (p nil ,request)
                   (p ((class . "hint")) "Roost never answers an agent’s question for you. "
                      ,(if links "Open it to answer." "Answer it in its terminal, or in the Claude app."))))
           (when-let* (((not request)) (why (and (member (roost-phone--status task)
                                                         '("error" "failed" "crashed" "exited" "ci failed"
                                                           "comments" "conflicts" "to merge"))
                                                 (roost--waiting-reason task))))
             `(p ((class . "ask")) ,why))
           (when (or links (and (roost--waiting-p task) (not request)))
             `(div ((class . "row-actions")) ,links
                   ,(when (and (not request)
                               (member (roost-phone--status task)
                                       '("ready" "interrupted" "error" "failed" "crashed" "exited")))
                      `(form ((method . "post") (action . ,(roost-phone--uri "/seen")))
                             ,(roost-phone--hidden `(("id" . ,(roost--field task 'id))
                                                     ("host" . ,(roost--field task 'host))
                                                     ("at" . ,(roost--field task 'updatedAt))))
                             (button ((class . "btn small") (type . "submit") (data-busy . "Marking"))
                                     "Mark as seen")))))
           (when-let* ((lines (append (alist-get 'lines standing) nil)))
             `(section nil (h2 nil "Where it stands")
                       (dl ((class . "standing"))
                           ,(mapcar (lambda (line)
                                      (let ((line (append line nil)))
                                        `((dt nil ,(car line)) (dd nil ,(roost-phone--spans (or (cadr line) ""))))))
                                    lines))))
           (when (and (stringp reply) (not (string-blank-p reply)))
             `(section nil (h2 nil "It said") (div ((class . "prose")) ,(roost-phone--prose reply))
                       ;; The helper keeps the first 2,000 characters.
                       ,(when (and (> (length reply) 1900) (string-suffix-p "…" reply))
                          '(p ((class . "hint")) "The rest is in its terminal."))))
           (when prompt
             `(details ((class . "section") (data-key . "prompt"))
                       (summary nil (h2 nil "You asked"))
                       (p ((class . "text")) ,prompt)))
           (roost-phone--files task)
           (roost-phone--offers task)
           (if refusal
               (unless request `(p ((class . "hint refusal")) ,refusal))
             `(form ((class . "answer") (method . "post") (action . ,(roost-phone--uri "/send")))
                    ,(roost-phone--hidden `(("id" . ,(roost--field task 'id)) ("host" . ,(roost--field task 'host))
                                            ("once" . ,(roost-phone--nonce)) ("turn" . ,(roost-phone--turn task))))
                    (label ((class . "field")) (span nil "Answer it")
                           (textarea ((name . "text") (rows . "3") (required . t)
                                      (maxlength . ,roost-phone--prompt-limit)
                                      (placeholder . "What should it do next?")) ""))
                    (button ((class . "btn primary") (type . "submit") (data-busy . "Sending")) "Send")))))))

;;;; Catch me up

(defun roost-phone--say (text &optional limit)
  "TEXT, an agent's, as words to hear: no code or links, LIMIT characters at most.
It ends at a sentence where it can."
  (let* ((limit (or limit 420))
         (text (replace-regexp-in-string "^[ \t]*\\(```+\\|~~~+\\)[^\0]*?\\(?:^[ \t]*\\1.*$\\|\\'\\)" " " (or text "")))
         (text (replace-regexp-in-string "^[ \t]*|.*$" " " text))
         (text (replace-regexp-in-string "^[ \t]*#+[ \t]*\\(.*?\\)[ \t#]*$" "\\1." text))
         (text (replace-regexp-in-string "^[ \t]*\\(?:[-*+]\\|[0-9]+[.)]\\)[ \t]+\\(.*[[:alnum:])`*]\\)[ \t]*$" "\\1." text))
         (text (roost--strip-markdown text))
         (text (replace-regexp-in-string "https?://[^ \t\n)]+" "a link" text))
         (text (roost--one-line (replace-regexp-in-string "[ \t\n]+" " " (substring-no-properties text)))))
    (if (<= (length text) limit) text
      (let ((cut (substring text 0 limit)))
        (if (string-match "\\`\\(.*[.!?]\\) [^.!?]*\\'" cut)
            (match-string 1 cut)
          (concat (string-trim-right (replace-regexp-in-string "[^ ]*\\'" "" cut)) "…"))))))

(defun roost-phone--spoken-name (task)
  "TASK's name as it is said: words, not hyphens."
  (replace-regexp-in-string "[-_/]+" " " (or (roost--field task 'name) "A task")))

(defun roost-phone--heard (task)
  "What Catch me up says of TASK, which waits for you: (SHOWN . SPOKEN)."
  (let* ((name (roost-phone--spoken-name task))
         (project (roost--project-name task))
         (status (roost-phone--status task))
         (stands (append (alist-get 'lines (roost--field task 'standing)) nil))
         (said (pcase status
                 ("permission" (if-let* ((request (roost--permission-request task)))
                                   (concat (downcase (substring request 0 1)) (substring request 1) ".")
                                 "is asking you something."))
                 ("prompt" "is held at a start-up question.")
                 ((or "ready" "interrupted")
                  (concat (if (equal status "ready") "has finished its turn. " "was interrupted. ")
                          (if stands
                              (mapconcat (lambda (line)
                                           (let ((line (append line nil)))
                                             (format "%s: %s" (car line) (roost-phone--say (cadr line) 160))))
                                         stands " ")
                            (roost-phone--say (roost--field task 'lastMessage)))))
                 (_ (concat (downcase (or (cadr (assoc status roost-phone--words)) status)) ". "
                            (or (roost--waiting-reason task) ""))))))
    (cons said (string-trim (format "%s, in %s, %s" name project said)))))

(defun roost-phone--catch-up ()
  "What happened while you were away, to read or to hear."
  (pcase-let ((`(,waiting ,working ,_) (roost-phone--groups)))
    (let* ((count (lambda (n one many) (if (= n 1) (format one n) (format many n))))
           (intro (string-join
                   (list (if waiting (funcall count (length waiting) "%d agent waits for you." "%d agents wait for you.")
                           "Nothing waits for you.")
                         (if working (funcall count (length working) "%d is at work." "%d are at work.")
                           "None is at work."))
                   " "))
           (offers (apply #'+ (mapcar (lambda (task) (length (roost--offers task))) (roost-tasks))))
           (outro (string-join
                   (delq nil
                         (list (when working
                                 (concat "At work: " (mapconcat #'roost-phone--spoken-name (seq-take working 5) ", ")
                                         (when (> (length working) 5) (format " and %d more" (- (length working) 5)))
                                         "."))
                               (when (> offers 0)
                                 (funcall count offers "%d offered task waits for your yes."
                                          "%d offered tasks wait for your yes."))
                               "That’s everything."))
                   " ")))
      (list :title "Catch me up" :back (list (roost-phone--uri "/") "Agents")
            :html (list
                   '(button ((id . "listen") (class . "btn primary") (type . "button") (hidden . t)) "Listen")
                   `(ol ((id . "rundown"))
                        (li ((data-say . ,intro)) (p nil ,intro))
                        ,(mapcar (lambda (task)
                                   (pcase-let ((`(,shown . ,spoken) (roost-phone--heard task)))
                                     `(li ((data-say . ,spoken))
                                          ,(roost-phone--word task)
                                          (h3 nil (a ((href . ,(roost-phone--task-uri task))) ,(roost--field task 'name)))
                                          (p nil ,shown)
                                          (p ((class . "meta")) ,(roost-phone--place task)))))
                                 waiting)
                        (li ((data-say . ,outro)) (p nil ,outro)))
                   '(p ((class . "hint")) "The words are the agents’ own, shortened. Your phone reads them out in a voice of its own."))))))

;;;; A new task

(defun roost-phone--agents ()
  "The agents a new task can have, as (LABEL AGENT COMMAND...)."
  (let ((own (if (functionp roost-phone-agents) (funcall roost-phone-agents) roost-phone-agents)))
    (or own
        (let ((agents (mapcar #'car roost-agent-commands)))
          (mapcar (lambda (agent) (cons (roost--agent-name agent) (assoc agent roost-agent-commands)))
                  (seq-uniq (if (member roost-default-agent agents) (cons roost-default-agent agents) agents)))))))

(defun roost-phone--project-name (directory)
  "DIRECTORY, a project, as the pages name it.
One on another host keeps its full name: telling where its home is could
open a connection."
  (let ((directory (directory-file-name directory)))
    (if (file-remote-p directory) directory (abbreviate-file-name directory))))

(defun roost-phone--projects ()
  "The projects a new task can be in, the latest used first."
  (seq-uniq (mapcar #'roost-phone--project-name (roost--project-choices))))

(defun roost-phone--offered (params)
  "The offer PARAMS name, as (TASK . OFFER), or nil; an error when it has gone."
  (when-let* ((offer-id (cdr (assoc "offer" params))) ((not (string-empty-p offer-id))))
    (let* ((task (roost-phone--find (cons (cons "id" (cdr (assoc "from" params))) params)))
           (offer (seq-find (lambda (offer) (equal (alist-get 'id offer) offer-id)) (roost--offers task))))
      (unless offer (user-error "That offer no longer waits"))
      (cons task offer))))

(defun roost-phone--offered-project (offered)
  "The project OFFERED, a (TASK . OFFER), is for.
It is written as `roost-phone--projects' has it."
  (roost-phone--project-name (or (roost--offer-project (car offered) (cdr offered))
                                 (roost--project-directory (car offered)))))

(defun roost-phone--choices (legend name options)
  "LEGEND and one choice among OPTIONS, strings, sent as NAME.
The first is chosen to begin with."
  `(fieldset nil (legend nil ,legend)
             (div ((class . ,(format "seg by%d" (min 3 (length options)))))
                  ,(seq-map-indexed
                    (lambda (option n)
                      `(label nil (input ((type . "radio") (name . ,name) (value . ,option) (checked . ,(= n 0))))
                              (span nil ,option)))
                    options))))

(defun roost-phone--new-page (params)
  "The form for a new task; PARAMS may name an offer to start."
  (let* ((offered (roost-phone--offered params))
         (projects (roost-phone--projects))
         (project (when offered (roost-phone--offered-project offered)))
         (projects (if project (cons project (remove project projects)) projects))
         (agents (mapcar #'car (roost-phone--agents))))
    (list :title "New task"
          :back (if offered (list (roost-phone--task-uri (car offered)) (roost--field (car offered) 'name))
                  (list (roost-phone--uri "/") "Agents"))
          :html
          (if (null projects)
              '(p ((class . "empty")) "Roost knows no project yet: start a task in one from Emacs first.")
            `(form ((class . "settings") (method . "post") (action . ,(roost-phone--uri "/new")))
                   ,(roost-phone--hidden `(("once" . ,(roost-phone--nonce))
                                           ,@(when offered
                                               `(("from" . ,(roost--field (car offered) 'id))
                                                 ("host" . ,(roost--field (car offered) 'host))
                                                 ("offer" . ,(alist-get 'id (cdr offered)))))))
                   (label ((class . "field")) (span nil "What should it do?")
                          (textarea ((name . "prompt") (rows . ,(if offered 10 6)) (required . t)
                                     (maxlength . ,roost-phone--prompt-limit)
                                     (placeholder . "The first line names the task."))
                                    ,(if offered
                                         (concat "\n" (alist-get 'title (cdr offered)) "\n\n"
                                                 (alist-get 'brief (cdr offered)))
                                       "")))
                   (label ((class . "field")) (span nil "Project")
                          (select ((name . "project"))
                                  ,(mapcar (lambda (directory) `(option ((value . ,directory)) ,directory)) projects)))
                   ,(if (cdr agents) (roost-phone--choices "Agent" "agent" agents)
                      (roost-phone--hidden `(("agent" . ,(car agents)))))
                   (p ((class . "hint"))
                      "It gets a worktree and a branch of its own, with the permissions a task from Emacs has.")
                   (button ((class . "btn primary") (type . "submit") (data-busy . "Starting")) "Start task"))))))

;;;; Doing things

(defun roost-phone--param (params name pattern)
  "The value of NAME in PARAMS, or a `user-error'.
It must match PATTERN whole."
  (let ((value (or (cdr (assoc name params)) "")) (case-fold-search nil))
    (if (string-match-p (concat "\\`\\(?:" pattern "\\)\\'") value) value
      (user-error "The page sent no valid %s" name))))

(defun roost-phone--words-from (params name)
  "The text NAME of PARAMS, which you wrote, or a `user-error'."
  (let ((text (string-trim (replace-regexp-in-string "\r\n?" "\n" (or (cdr (assoc name params)) "")))))
    (cond ((string-empty-p text) (user-error "There is nothing to send"))
          ((> (length text) roost-phone--prompt-limit) (user-error "That is too long to send from here"))
          (t text))))

(defvar roost-phone--sent nil "The IDs of the latest answers that reached their agents.")
(defvar roost-phone--made nil "The latest tasks made, each (CREATE-ID ID . HOST).")

(define-error 'roost-phone-gone-on "It has gone on since you opened its page" 'user-error)

(defun roost-phone--send (params done failed)
  "Send the text of PARAMS to their task, then call DONE with a page, or FAILED."
  (let* ((task (roost-phone--find params))
         (text (roost-phone--words-from params "text"))
         (turn (cdr (assoc "turn" params)))
         ;; The words are part of it, so that edited ones are not taken for
         ;; those sent before.
         (once (roost-phone--digest (roost-phone--param params "once" "[0-9a-f]\\{32\\}") text))
         (show (lambda (what)
                 (funcall done "/task" (cons "id" (roost--field task 'id)) (cons "host" (roost--field task 'host))
                          (cons "done" what)))))
    (if (member once roost-phone--sent)
        (funcall show "already")
      (when-let* ((refusal (roost-phone--send-refusal task))) (user-error "%s" refusal))
      (unless (or (null turn) (string-empty-p turn) (equal turn (roost-phone--turn task)))
        (signal 'roost-phone-gone-on
                (when-let* ((said (roost--last-message-summary task))) (list (format "it says “%s”" said)))))
      (roost--send-text task text
                        (lambda (&rest _)
                          (push once roost-phone--sent)
                          (setq roost-phone--sent (seq-take roost-phone--sent 50))
                          (funcall show "sent"))
                        failed nil once))))

(defun roost-phone--seen (params done _failed)
  "Record that you have seen the task of PARAMS, then call DONE with a page.
Only as it was when the page was made: news since stays news."
  (let ((task (roost-phone--find params)))
    (unless (equal (cdr (assoc "at" params)) (roost--field task 'updatedAt))
      (user-error "It has done something since: look again"))
    (roost--mark-seen task)
    (roost--redraw)
    (funcall done "/")))

(defun roost-phone--create (params done failed)
  "Start the task PARAMS ask for, then call DONE with its page, or FAILED."
  (let* ((prompt (roost-phone--words-from params "prompt"))
         (once (roost-phone--digest (roost-phone--param params "once" "[0-9a-f]\\{32\\}") prompt
                                    (cdr (assoc "project" params)) (cdr (assoc "agent" params))))
         (made (cdr (assoc once roost-phone--made)))
         (show (lambda (id host)
                 (funcall done "/task" (cons "id" id) (cons "host" host) (cons "done" "started")))))
    (if made (funcall show (car made) (cdr made))
      (roost-phone--start params prompt once
                          (lambda (id host)
                            (push (cons once (cons id host)) roost-phone--made)
                            (setq roost-phone--made (seq-take roost-phone--made 50))
                            (funcall show id host))
                          failed))))

(defun roost-phone--start (params prompt once done failed)
  "Start the task PARAMS ask for with PROMPT, its host knowing it by ONCE.
Then call DONE with its ID and host, or FAILED."
  (let* ((offered (roost-phone--offered params))
         (project (cdr (assoc "project" params)))
         (choice (assoc (cdr (assoc "agent" params)) (roost-phone--agents)))
         (host nil))
    (unless (or (member project (roost-phone--projects))
                (and offered (equal project (roost-phone--offered-project offered))))
      (user-error "That is not a project Roost knows"))
    (unless choice (user-error "That is not an agent a task can have here"))
    (let* ((directory (file-name-as-directory (if (file-remote-p project) project (expand-file-name project))))
           (agent (cadr choice))
           (own (and offered (equal project (roost-phone--offered-project offered))
                     (not (roost--offer-project (car offered) (cdr offered)))))
           (into (and own (roost--integration-branch (car offered))))
           ;; From where the offering task's own work goes, as its draft has it.
           (base (and into (or (roost--field (car offered) 'integrationRef) (concat "refs/heads/" into))))
           (creating (when offered (list (roost--key (car offered)) (alist-get 'id (cdr offered)))))
           (finish (lambda (function value)
                     (roost--offer-created-done creating)
                     (funcall function value)))
           (roost-agent-commands (cons (cdr choice) roost-agent-commands)))
      (setq host (roost--directory-host directory))
      (when-let* ((why (and roost-phone-refusal-function (funcall roost-phone-refusal-function directory choice))))
        (user-error "%s" why))
      (when (and creating (member creating roost--offers-being-created))
        (user-error "A task is being made from that offer already"))
      (when creating (push creating roost--offers-being-created))
      (condition-case err
          (roost--create-task
           directory
           (let ((name (roost--name-from-prompt prompt))) (if (string-empty-p name) "from-phone" name))
           base prompt agent
           (lambda (task &rest _)
             (when creating (roost--refresh-host (roost--field (car offered) 'host) nil (list (cadr (car creating)))))
             (funcall finish (lambda (id) (funcall done id host)) (roost--field task 'id))
             ;; And do not open it: nobody is at this Emacs.
             t)
           (lambda (error) (funcall finish failed error))
           `((createId . ,once)
             ,@(when offered `((parent . ,(roost--field (car offered) 'id))
                               (offer . ,(alist-get 'id (cdr offered)))))))
        (error (roost--offer-created-done creating)
               (signal (car err) (cdr err)))))))

;;;; The app

(defun roost-phone--sorry (title text status)
  "A page that says TEXT under TITLE, with the HTTP STATUS."
  (list :status status :title title :back (list (roost-phone--uri "/") "Agents")
        :html `(p ((class . "lead")) ,text)))

(defun roost-phone--again (path params &optional read)
  "What you wrote in PARAMS for PATH, in a form that sends it again, or nil.
READ says that the page has what the agent said since, so that your
words may answer that."
  (when-let* ((name (cdr (assoc path '(("/send" . "text") ("/new" . "prompt")))))
              (text (cdr (assoc name params)))
              ((not (string-blank-p text))))
    `(form ((class . "answer") (method . "post") (action . ,(roost-phone--uri path)))
           ,(roost-phone--hidden
             (mapcar (lambda (name)
                       (cons name (if (and read (equal name "turn"))
                                      (ignore-errors (roost-phone--turn (roost-phone--find params)))
                                    (cdr (assoc name params)))))
                     '("id" "host" "once" "turn" "project" "agent" "from" "offer")))
           (label ((class . "field")) (span nil "What you wrote")
                  (textarea ((name . ,name) (rows . "6") (required . t)) "\n" ,text))
           (button ((class . "btn primary") (type . "submit") (data-busy . "Sending")) "Send it again"))))

(defun roost-phone--error-text (err)
  "What to say of the error ERR on a page."
  (if (eq (car err) 'inhibited-interaction)
      "Emacs would have to ask you something first. Do this once from Emacs."
    (let ((text (error-message-string err)))
      (if (string-match-p "[.!?…]\\'" text) text (concat text ".")))))

(defun roost-phone-respond (method path params respond)
  "Answer the request METHOD PATH with PARAMS, then call RESPOND with the answer.
METHOD is \"GET\" or \"POST\", PATH such as \"/task\" and without
`roost-phone-base', and PARAMS an alist of strings, from the query or
the form.  The answer is a plist: :location, where to go instead; or a
page, its :title, :back (an address and its label, for a page under
another), :poll (the seconds after which to ask for it again), :html
and, unless it is 200, :status.  Who may ask is for the caller to have
checked.  RESPOND may be called before this returns, or later, once a
task's host has answered."
  (let* ((base roost-phone-base) (links roost-phone-links-function)
         (sorry (lambda (title text &optional read)
                  (let ((page (roost-phone--sorry title text 200)))
                    (plist-put page :html (list (plist-get page :html)
                                                (when (equal method "POST") (roost-phone--again path params read)))))))
         (inhibit-interaction t)
         (answer (lambda (page)
                   (let ((roost-phone-base base) (roost-phone-links-function links))
                     (funcall respond
                              (if (plist-member page :html)
                                  (plist-put page :html (roost-phone--html (plist-get page :html)))
                                page)))))
         (act (lambda (function no)
                (let ((over nil))
                  (funcall function params
                           ;; These may come once what the caller bound is gone.
                           (lambda (&rest where)
                             (unless over
                               (setq over t)
                               (let ((roost-phone-base base))
                                 (funcall answer (list :location (apply #'roost-phone--uri where))))))
                           (lambda (error)
                             (unless over
                               (setq over t)
                               (let ((roost-phone-base base))
                                 (funcall answer (funcall sorry no (format "%s" error)))))))))))
    (condition-case err
        (pcase (list method path)
          ('("GET" "/")
           (unless roost-watch-mode (roost-refresh t))
           (funcall answer (roost-phone--home)))
          ('("GET" "/task") (funcall answer (roost-phone--task-page params)))
          ('("GET" "/catch-up") (funcall answer (roost-phone--catch-up)))
          ('("GET" "/new") (funcall answer (roost-phone--new-page params)))
          ('("POST" "/send") (funcall act #'roost-phone--send "Not sent"))
          ('("POST" "/seen") (funcall act #'roost-phone--seen "Not marked"))
          ('("POST" "/new") (funcall act #'roost-phone--create "Not started"))
          (_ (funcall answer (roost-phone--sorry "Not here" "There is no such page." 404))))
      (error (funcall answer (funcall sorry (pcase path
                                              ((guard (not (equal method "POST"))) "Can’t show that")
                                              ("/send" "Not sent") ("/new" "Not started") (_ "Not done"))
                                      (roost-phone--error-text err)
                                      (eq (car err) 'roost-phone-gone-on)))))))

;;;; The server

(defvar roost-phone--server nil "The listening process, or nil.")
(defvar roost-phone--token nil "The token of the running server.")
(defconst roost-phone--request-limit 262144 "The most bytes of one request.")
(defconst roost-phone--patience 50 "Seconds a page waits for a task's host.")

(defconst roost-phone--assets
  '(("/app.css" . "text/css; charset=utf-8") ("/app.js" . "text/javascript; charset=utf-8")
    ("/icon.svg" . "image/svg+xml") ("/icon.png" . "image/png") ("/app.webmanifest" . "application/manifest+json"))
  "The files of the app, which hold nothing of yours, and their types.")

(defun roost-phone--asset (path)
  "The bytes of the app's file at PATH."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally
     (expand-file-name (concat "phone" path) (file-name-directory (locate-library "roost-phone"))))
    (buffer-string)))

(defun roost-phone--read-token ()
  "The token phones are paired with, made the first time."
  (let ((file (expand-file-name roost-phone-token-file)))
    (unless (file-exists-p file)
      (let ((token (with-temp-buffer
                     (set-buffer-multibyte nil)
                     (insert-file-contents-literally "/dev/urandom" nil nil 32)
                     (secure-hash 'sha256 (current-buffer)))))
        (make-directory (file-name-directory file) t)
        (with-file-modes #o600
          (write-region token nil file nil 'silent))))
    (let ((token (with-temp-buffer (insert-file-contents file) (string-trim (buffer-string)))))
      (unless (string-match-p "\\`[0-9a-f]\\{64\\}\\'" token)
        (user-error "%s holds no token; delete it to have one made" (abbreviate-file-name file)))
      token)))

(defun roost-phone--same-p (given)
  "Whether GIVEN is the token.
How long it takes says nothing of where they differ."
  (and (stringp given) roost-phone--token
       (equal (secure-hash 'sha256 (concat roost-phone--token given))
              (secure-hash 'sha256 (concat roost-phone--token roost-phone--token)))))

(defun roost-phone--decode (string)
  "STRING of a query or a form, decoded."
  (decode-coding-string (url-unhex-string (string-replace "+" " " string) t) 'utf-8))

(defun roost-phone--params (string)
  "STRING, a query or a form, as an alist."
  (mapcar (lambda (pair)
            (let ((at (string-search "=" pair)))
              (cons (roost-phone--decode (substring pair 0 at))
                    (if at (roost-phone--decode (substring pair (1+ at))) ""))))
          (split-string (or string "") "&" t)))

(defun roost-phone--parse (input)
  "INPUT, the bytes so far, as a request, or nil while some is missing.
A request is a plist of :method, :path, :params and :headers, or
:bad with the status to refuse it with."
  (if-let* ((end (string-search "\r\n\r\n" input)))
      (let* ((lines (split-string (substring input 0 end) "\r\n"))
             (headers (delq nil (mapcar (lambda (line)
                                          (when (string-match "\\`\\([^: \t]+\\):[ \t]*\\(.*?\\)[ \t]*\\'" line)
                                            (cons (downcase (match-string 1 line)) (match-string 2 line))))
                                        (cdr lines))))
             (length-header (cdr (assoc "content-length" headers)))
             (size (if (and length-header (string-match-p "\\`[0-9]\\{1,9\\}\\'" length-header))
                       (string-to-number length-header)
                     0))
             (body (substring input (+ end 4))))
        (cond
         ((not (string-match "\\`\\(GET\\|POST\\) \\(/[^ ?#]*\\)\\(?:\\?\\([^ #]*\\)\\)? HTTP/1\\.[01]\\'" (car lines)))
          '(:bad 400))
         ((or (assoc "transfer-encoding" headers) (> (+ end size) roost-phone--request-limit)) '(:bad 413))
         ((< (length body) size) nil)
         (t (let ((method (match-string 1 (car lines))) (path (match-string 2 (car lines)))
                  (query (match-string 3 (car lines))))
              (list :method method :path path :headers headers
                    :params (roost-phone--params (if (equal method "POST") (substring body 0 size) query)))))))
    (when (> (length input) 16384) '(:bad 431))))

(defun roost-phone--reply (process status headers body)
  "Send PROCESS the answer STATUS with HEADERS and BODY, then close it."
  (when (process-live-p process)
    (let ((body (if (multibyte-string-p body) (encode-coding-string body 'utf-8) body)))
      (ignore-errors
        (process-send-string
         process
         (concat (format "HTTP/1.1 %d %s\r\n" status
                         (pcase status (200 "OK") (303 "See Other") (403 "Forbidden") (404 "Not Found") (_ "Refused")))
                 (mapconcat (pcase-lambda (`(,name . ,value)) (format "%s: %s\r\n" name value))
                            `(,@headers
                              ("Content-Length" . ,(length body)) ("Connection" . "close")
                              ("X-Content-Type-Options" . "nosniff") ("Referrer-Policy" . "same-origin"))
                            "")
                 "\r\n" body))
        (process-send-eof process)))
    (run-with-timer 5 nil (lambda () (when (process-live-p process) (delete-process process))))))

(defun roost-phone--shell (page)
  "PAGE, as `roost-phone-respond' gives it, as a whole document."
  (concat
   "<!doctype html><html lang=\"en\">"
   (roost-phone--html
    `(head nil (meta ((charset . "utf-8")))
           (meta ((name . "viewport") (content . "width=device-width, initial-scale=1, viewport-fit=cover")))
           (meta ((name . "color-scheme") (content . "dark light")))
           (meta ((name . "theme-color") (media . "(prefers-color-scheme: dark)") (content . "#14161a")))
           (meta ((name . "theme-color") (media . "(prefers-color-scheme: light)") (content . "#f4f3ef")))
           (meta ((name . "apple-mobile-web-app-capable") (content . "yes")))
           (title nil ,(plist-get page :title) " · Roost")
           (link ((rel . "stylesheet") (href . ,(roost-phone--uri "/app.css"))))
           (link ((rel . "icon") (href . ,(roost-phone--uri "/icon.svg"))))
           (link ((rel . "apple-touch-icon") (href . ,(roost-phone--uri "/icon.png"))))
           (link ((rel . "manifest") (href . ,(roost-phone--uri "/app.webmanifest"))))
           (script ((src . ,(roost-phone--uri "/app.js")) (defer . t)))))
   ;; The body holds the page, which is HTML already.
   "<body><header>"
   (roost-phone--html
    (list (when-let* ((back (plist-get page :back)))
            `(a ((class . "back") (href . ,(car back))) ,(cadr back)))
          `(h1 nil ,(plist-get page :title))))
   "</header><main" (if-let* ((poll (plist-get page :poll))) (format " data-poll=\"%d\"" poll) "") ">"
   (or (plist-get page :html) "")
   "</main></body></html>"))

(defun roost-phone--send-page (process page)
  "Send PROCESS the PAGE that `roost-phone-respond' gave."
  (if-let* ((location (plist-get page :location)))
      (roost-phone--reply process 303 `(("Location" . ,location) ("Cache-Control" . "no-store")) "")
    (roost-phone--reply
     process (or (plist-get page :status) 200)
     '(("Content-Type" . "text/html; charset=utf-8") ("Cache-Control" . "no-store") ("X-Frame-Options" . "DENY")
       ("Content-Security-Policy" . "default-src 'none'; style-src 'self'; script-src 'self'; connect-src 'self'; img-src 'self'; manifest-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"))
     (roost-phone--shell page))))

(defun roost-phone--cookie (headers)
  "The token the phone sent in HEADERS, or nil."
  (when-let* ((cookies (cdr (assoc "cookie" headers)))
              ((string-match "\\(?:\\`\\|;[ \t]*\\)roost=\\([^;]*\\)" cookies)))
    (match-string 1 cookies)))

(defun roost-phone--elsewhere-p (headers)
  "Whether HEADERS say that another site's page sent this request."
  (when-let* ((origin (cdr (assoc "origin" headers))))
    (not (and (string-match "\\`https?://\\(.+\\)\\'" origin)
              (equal (match-string 1 origin) (cdr (assoc "host" headers)))))))

(defun roost-phone--pair (process request)
  "Answer REQUEST, a pairing link opened or pasted, over PROCESS."
  (let ((given (or (cdr (assoc "t" (plist-get request :params))) ""))
        (host (or (cdr (assoc "host" (plist-get request :headers))) "")))
    ;; A whole link pasted holds the token too.
    (when (string-match "[?&]t=\\([0-9a-f]+\\)[ \t\r\n]*\\'" given) (setq given (match-string 1 given)))
    (if (not (roost-phone--same-p (string-trim given)))
        (roost-phone--send-page process (roost-phone--not-paired (not (string-blank-p given))))
      (roost-phone--reply
       process 303
       `(("Location" . ,(roost-phone--uri "/")) ("Cache-Control" . "no-store")
         ;; Lax, or a link tapped on a web page would open unpaired; no other
         ;; site can post with it, and Origin is checked as well.  In a browser
         ;; on this machine, where every port gets it, it ends with the browser.
         ("Set-Cookie" . ,(concat "roost=" roost-phone--token "; Path=/; HttpOnly; SameSite=Lax"
                                  (unless (string-match-p "\\`\\(?:127\\.0\\.0\\.1\\|localhost\\)\\(?::\\|\\'\\)" host)
                                    "; Max-Age=31536000; Secure"))))
       ""))))

(defun roost-phone--not-paired (&optional wrong)
  "The page for a phone that holds no token, or gave a WRONG one."
  (list :status 403 :title "Not paired"
        :html (roost-phone--html
               `((p ((class . "lead")) ,(if wrong "That is not the pairing link now in use. "
                                          "This phone is not paired with your computer yet. ")
                    (code nil "M-x roost-phone") " in Emacs shows the link to open here, or to paste below.")
                 (form ((class . "answer") (method . "post") (action . ,(roost-phone--uri "/pair")))
                       (label ((class . "field")) (span nil "Pairing link")
                              (textarea ((name . "t") (rows . "3") (required . t) (autocapitalize . "none")
                                         (autocomplete . "off") (spellcheck . "false"))))
                       (button ((class . "btn primary") (type . "submit") (data-busy . "Pairing")) "Pair this phone"))))))

(defun roost-phone--refuse (process status text)
  "Answer PROCESS that its request is refused with STATUS, as TEXT says."
  (roost-phone--send-page
   process (list :status status :title "Not done" :back (list (roost-phone--uri "/") "Agents")
                 :html (roost-phone--html `(p ((class . "lead")) ,text)))))

(defun roost-phone--handle (process request)
  "Answer REQUEST over PROCESS."
  (let ((path (plist-get request :path)) (headers (plist-get request :headers))
        (method (plist-get request :method)))
    (cond
     ((plist-get request :bad)
      (roost-phone--refuse process (plist-get request :bad)
                           (if (eq (plist-get request :bad) 413) "That is too long to send from here."
                             "The browser sent something Roost can’t read.")))
     ((and (equal method "GET") (assoc path roost-phone--assets))
      (roost-phone--reply process 200 `(("Content-Type" . ,(cdr (assoc path roost-phone--assets)))
                                        ("Cache-Control" . "no-cache"))
                          (roost-phone--asset path)))
     ((and (equal method "POST") (roost-phone--elsewhere-p headers))
      (roost-phone--refuse process 403 "That came from another site’s page, so nothing was done."))
     ((equal path "/pair") (roost-phone--pair process request))
     ((not (roost-phone--same-p (roost-phone--cookie headers)))
      (roost-phone--send-page process (roost-phone--not-paired)))
     (t
      (let* ((over nil)
             (timer (run-with-timer
                     roost-phone--patience nil
                     (lambda ()
                       (unless over
                         (setq over t)
                         (roost-phone--send-page
                          process
                          (list :title "No answer yet" :back (list (roost-phone--uri "/") "Agents")
                                :html (roost-phone--html
                                       (list '(p ((class . "lead")) "Nothing has come back yet: a host can be slow, and Emacs may be held at a question on your computer. What you asked for may still happen. Sending it again does it once.")
                                             (when (equal method "POST")
                                               (roost-phone--again path (plist-get request :params))))))))))))
        (roost-phone-respond method path (plist-get request :params)
                             (lambda (page)
                               (unless over
                                 (setq over t)
                                 (cancel-timer timer)
                                 (roost-phone--send-page process page)))))))))

(defun roost-phone--filter (process input)
  "Take INPUT from PROCESS, a phone's connection, and answer once it is whole."
  (unless (process-get process 'answered)
    (let* ((so-far (concat (process-get process 'input) input))
           (request (roost-phone--parse so-far)))
      (process-put process 'input so-far)
      (when request
        (process-put process 'answered t)
        (process-put process 'input nil)
        (condition-case err
            (roost-phone--handle process request)
          (error (roost-phone--reply process 500 nil "")
                 (message "Roost phone: %s" (error-message-string err))))))))

(defun roost-phone--connected (_server process _message)
  "Close PROCESS, a new connection, if it asks nothing for a while."
  (run-with-timer 20 nil (lambda ()
                           (when (and (process-live-p process) (not (process-get process 'answered)))
                             (delete-process process)))))

;;;###autoload
(define-minor-mode roost-phone-mode
  "Serve Roost's agents to your phone from this Emacs.
It listens on `roost-phone-port' of this machine alone, so nothing else
reaches it until you let it, as with `tailscale serve'.  `roost-phone'
turns it on and says how to pair a phone.  It keeps `roost-watch-mode'
on, which is what the pages know the agents from."
  :global t
  (when (process-live-p roost-phone--server)
    (delete-process roost-phone--server))
  (setq roost-phone--server nil roost-phone--token nil)
  (when roost-phone-mode
    (condition-case err
        (setq roost-phone--token (roost-phone--read-token)
              roost-phone--server
              (make-network-process :name "roost-phone" :server t :host "127.0.0.1" :service roost-phone-port
                                    :family 'ipv4 :coding 'binary :noquery t
                                    :filter #'roost-phone--filter :log #'roost-phone--connected))
      (error (setq roost-phone-mode nil)
             ;; In your init file, the rest of it goes on.
             (if after-init-time (signal (car err) (cdr err))
               (display-warning 'roost (format "Roost is not on your phone: %s" (error-message-string err))))))
    (unless roost-watch-mode (roost-watch-mode 1))))

(defun roost-phone--pairing-link ()
  "The link that pairs the phone that opens it."
  (format "%s/pair?t=%s"
          (string-remove-suffix "/" (or roost-phone-address (format "http://127.0.0.1:%d" roost-phone-port)))
          roost-phone--token))

;;;###autoload
(defun roost-phone ()
  "Serve your agents to your phone, and show how to pair it."
  (interactive)
  (unless (and roost-phone-mode (process-live-p roost-phone--server)) (roost-phone-mode 1))
  (with-help-window "*roost phone*"
    (princ (format "Your agents are at http://127.0.0.1:%d, on this machine only.\n\n" roost-phone-port))
    (unless roost-phone-address
      (princ (format "To reach them from your phone over Tailscale, once:\n\n  tailscale serve --bg --https=8445 %d\n\n" roost-phone-port))
      (princ "then set `roost-phone-address' to the https address it prints.\n\n"))
    (princ (format "Open this once on the phone to pair it, then add the page to its home screen:\n\n  %s\n\n"
                   (roost-phone--pairing-link)))
    (princ "Whoever has that link can start agents as you: send it to yourself only.\n")
    (princ (format "To unpair every phone, delete %s and turn `roost-phone-mode' off and on.\n"
                   (abbreviate-file-name roost-phone-token-file)))))

(provide 'roost-phone)
;;; roost-phone.el ends here
