;;; roost-phone-test.el --- Tests of Roost's pages for a phone -*- lexical-binding: t; -*-

;; emacs -Q --batch -L . -L test -l test/roost-phone-test.el -f roost-test-phone-run
;;
;; The pages and the server, with hosts stubbed; test/phone/phone.py tries
;; them with real Git, tmux and host helper.

(require 'ert)
(require 'roost-test)
(require 'roost-phone)

(defun roost-test-phone-run ()
  "Run the tests of this file alone, and exit."
  (ert-run-tests-batch-and-exit "\\`roost-phone-"))

(defun roost-test--phone (method path &optional params)
  "What the app answers METHOD PATH with PARAMS: the page, once it has come.
Roost is watching, or a page would have it ask this machine's helper."
  (let ((roost-watch-mode t) page)
    (roost-phone-respond method path params (lambda (answer) (setq page answer)))
    page))

(defun roost-test--phone-html (path &optional params)
  "The HTML of the page at PATH with PARAMS."
  (plist-get (roost-test--phone "GET" path params) :html))

(defun roost-test--phone-task (name status &rest fields)
  "Have Roost hold a live task NAME with STATUS and FIELDS."
  (roost--cache-task nil (append fields
                                 `((name . ,name) (live . t) (repo . "/home/user/code/ledger") (agent . "claude"))
                                 (roost-test--task (substring (secure-hash 'md5 name) 0 16) status))))

(defmacro roost-test--phone-isolated (&rest body)
  "Run BODY as `roost-test--isolated' does, with nothing sent or made before."
  `(let (roost-phone--sent roost-phone--made) (roost-test--isolated ,@body)))

(defconst roost-test--phone-nonce (make-string 32 ?a))

(defun roost-test--phone-id (task) (cons "id" (roost--field task 'id)))

;;;; What an agent wrote is text

(ert-deftest roost-phone-html-is-escaped ()
  (should (equal (roost-phone--html '(a ((href . "/x?a=1&b=\"2\"") (hidden . t) (title . nil)) "<b>" nil 3 (i nil "'")))
                 "<a href=\"/x?a=1&amp;b=&quot;2&quot;\" hidden>&lt;b&gt;3<i>&#39;</i></a>"))
  (should (equal (roost-phone--html '(input ((name . "x")))) "<input name=\"x\">"))
  ;; A byte that isn't text, which an agent's reply can quote.
  (should (equal (roost-phone--html (string ?a #x3FFFE9)) "a\\351")))

(ert-deftest roost-phone-an-agents-words-never-become-markup ()
  (roost-test--phone-isolated
   (let* ((evil "<script>alert(1)</script> [x](javascript:alert(1)) `<img src=x>`\n\n```\n</pre><script>\n```\n| <td> |")
          (task (roost-test--phone-task evil "ready" `(lastMessage . ,evil) `(lastPrompt . ,evil)
                                        `(standing . ((at . "2026-10-03T20:00:00+00:00")
                                                      (lines . ((,evil ,evil)))))
                                        `(offers . (((id . "1") (title . ,evil) (brief . ,evil)
                                                     (at . "2026-10-03T20:00:00+00:00")))))))
     (dolist (page (list (roost-test--phone-html "/") (roost-test--phone-html "/catch-up")
                         (roost-test--phone-html "/task" (list (roost-test--phone-id task)))))
       (should (string-search "&lt;script&gt;" page))
       (should-not (string-match-p "<script\\|<img\\|<td\\|href=\"javascript" page))))))

(ert-deftest roost-phone-prose-keeps-what-markdown-means ()
  (let ((html (roost-phone--html
               (roost-phone--prose "# Done\n\nI **fixed** the `parse` step,\nand more: https://example.com/a.\n\n- one\n- two\n  goes on\n1. first\n\n```sh\nmake  test\n# no heading\n```\nSee [the docs](https://example.com/x).\n\n| a | b |\n|---|---|"))))
    (should (string-search "<h3>Done</h3>" html))
    (should (string-search "<b>fixed</b> the <code>parse</code> step, and more: " html))
    (should (string-search "<li>one</li><li>two goes on</li><li>1. first</li>" html))
    (should (string-search "<pre>make  test\n# no heading</pre>" html))
    (should (string-search "<a href=\"https://example.com/x\" target=\"_blank\" rel=\"noopener noreferrer\">the docs</a>" html))
    (should (string-search "<pre class=\"table\">| a | b |\n|---|---|</pre>" html)))
  (should (equal (roost-phone--html (roost-phone--spans "See https://a.example/w_(x). Or (https://a.example/2)."))
                 (concat "See <a href=\"https://a.example/w_(x)\" target=\"_blank\" rel=\"noopener noreferrer\">https://a.example/w_(x)</a>. Or ("
                         "<a href=\"https://a.example/2\" target=\"_blank\" rel=\"noopener noreferrer\">https://a.example/2</a>).")))
  ;; A fence left open, as in a reply cut short, ends with the text.
  (should (equal (roost-phone--html (roost-phone--prose "```\na")) "<pre>a</pre>"))
  (should (equal (roost-phone--prose nil) nil)))

(ert-deftest roost-phone-what-is-said-aloud-is-words ()
  (should (equal (roost-phone--say "## Fixed it\n\n- Ran `make test`\n- See https://example.com/long/path\n\n```\ncode\n```\n| a | b |\nAll **good**.")
                 "Fixed it. Ran make test. See a link All good."))
  ;; Cut at a sentence, or else at a word.
  (should (equal (roost-phone--say "One is done. Two is not done yet." 20) "One is done."))
  (should (equal (roost-phone--say "abcdef ghijkl mnopqr" 16) "abcdef ghijkl…"))
  (should (equal (roost-phone--say nil) "")))

;;;; The pages

(ert-deftest roost-phone-home-says-whose-turn-it-is ()
  (roost-test--phone-isolated
   (roost-test--phone-task "add-tags" "running" '(lastPrompt . "Add tags"))
   (roost-test--phone-task "fix-parse" "ready" '(lastMessage . "# Done\n\nFixed the parser."))
   (roost-test--phone-task "run-it" "permission" '(request . "Asks to run make"))
   (let ((html (roost-test--phone-html "/")))
     ;; What can't go on without you comes first.
     (should (string-match-p (concat "Waiting for you.*Asks you.*run-it.*Asks to run make.*Ready.*fix-parse.*"
                                     "Fixed the parser.*Working.*add-tags.*You asked: Add tags")
                             html)))))

(ert-deftest roost-phone-home-without-tasks-says-so ()
  (roost-test--phone-isolated
   (should (string-search "No tasks yet" (roost-test--phone-html "/")))
   (should (string-search "Nothing waits for you." (roost-test--phone-html "/catch-up")))))

(ert-deftest roost-phone-a-task-that-has-gone-is-said-to-be ()
  (roost-test--phone-isolated
   (let ((page (roost-test--phone "GET" "/task" '(("id" . "nope")))))
     (should (equal (plist-get page :title) "Can’t show that"))
     (should (string-search "no longer has that task" (plist-get page :html))))
   (should (equal (plist-get (roost-test--phone "GET" "/nowhere") :status) 404))
   (should (equal (plist-get (roost-test--phone "POST" "/task") :status) 404))))

(ert-deftest roost-phone-links-start-with-the-base ()
  (roost-test--phone-isolated
   (let* ((task (roost-test--phone-task "fix-parse" "ready"))
          (roost-phone-base "/roost")
          (roost-phone-links-function
           (lambda (task) `(("Open in Claude" . ,(concat "https://claude.ai/code/" (roost--field task 'name)))
                            ("Bad" . "javascript:alert(1)"))))
          (html (roost-test--phone-html "/task" (list (roost-test--phone-id task)))))
     (should (string-search "href=\"https://claude.ai/code/fix-parse\"" html))
     (should-not (string-search "javascript" html))
     (should (string-search "action=\"/roost/send\"" html))
     (should (string-search "href=\"/roost/new\"" (roost-test--phone-html "/"))))))

(ert-deftest roost-phone-catch-up-tells-what-waits ()
  (roost-test--phone-isolated
   (roost-test--phone-task "fix-parse" "ready" '(lastMessage . "Fixed the parser. Tests pass."))
   (roost-test--phone-task "run-it" "permission" '(request . "Asks to run make"))
   (roost-test--phone-task "add-tags" "running")
   (let ((html (roost-test--phone-html "/catch-up")))
     (should (string-search "data-say=\"2 agents wait for you. 1 is at work.\"" html))
     (should (string-search "data-say=\"fix parse, in ledger, has finished its turn. Fixed the parser. Tests pass.\"" html))
     (should (string-search "data-say=\"run it, in ledger, asks to run make.\"" html))
     (should (string-search "At work: add tags." html)))))

;;;; Answering an agent

(ert-deftest roost-phone-an-answer-goes-once ()
  (roost-test--phone-isolated
   (let* ((task (roost-test--phone-task "fix-parse" "ready")) asked page
          (params `(,(roost-test--phone-id task) ("text" . "  Now the docs,\r\nplease ") ("once" . ,roost-test--phone-nonce))))
     (cl-letf (((symbol-function 'roost--act)
                (lambda (_task action parameters done _failed &rest _) (push (cons action parameters) asked) (funcall done nil))))
       (setq page (roost-test--phone "POST" "/send" params))
       (should (equal (alist-get 'text (cdar asked)) "Now the docs,\nplease"))
       (should (string-match-p "\\`[0-9a-f]\\{32\\}\\'" (alist-get 'sendId (cdar asked))))
       (should (string-search "done=sent" (plist-get page :location)))
       ;; Sent again, it goes no more, also once the agent has moved on; other
       ;; words from the same form do go.
       (should (string-search "done=already" (plist-get (roost-test--phone "POST" "/send" `(("turn" . "before") ,@params)) :location)))
       (should (= (length asked) 1))
       (roost-test--phone "POST" "/send" `(("text" . "No, the tests") ,@params))
       (should-not (equal (alist-get 'sendId (cdar asked)) (alist-get 'sendId (cdadr asked))))
       ;; Nothing to send, no ID of its own, or too much: nothing goes.
       (dolist (bad `((("text" . " ")) (("once" . "x")) (("text" . ,(make-string 20001 ?a)))))
         (should (equal (plist-get (roost-test--phone "POST" "/send" (append bad params)) :title) "Not sent")))
       (should (= (length asked) 2))))))

(ert-deftest roost-phone-what-you-wrote-is-kept-when-it-does-not-go ()
  (roost-test--phone-isolated
   (let* ((task (roost-test--phone-task "fix-parse" "ready" '(lastMessage . "Which parser?"))) asked
          (params `(,(roost-test--phone-id task) ("text" . "Yes, <both>") ("once" . ,roost-test--phone-nonce) ("turn" . "before"))))
     (cl-letf (((symbol-function 'roost--act)
                (lambda (_task _action parameters done _failed &rest _) (push parameters asked) (funcall done nil))))
       ;; The agent said something since: you see it, and send it again or not.
       (let* ((page (roost-test--phone "POST" "/send" params)) (html (plist-get page :html)))
         (should-not asked)
         (should (equal (plist-get page :title) "Not sent"))
         (should (string-search "it says “Which parser?”" html))
         (should (string-search "\nYes, &lt;both&gt;</textarea>" html))
         (should (string-search (format "name=\"turn\" value=\"%s\"" (roost--field task 'updatedAt)) html)))
       (roost-test--phone "POST" "/send" `(("turn" . ,(roost--field task 'updatedAt)) ,@params))
       (should (= (length asked) 1)))
     (setq params `(("text" . "Yes, <all>") ,@params))
     ;; Not sent for another reason, you have not read what it said since: the
     ;; form still answers the old turn.
     (cl-letf (((symbol-function 'roost-phone--send-refusal) (lambda (_) "Its host can’t be reached.")))
       (should (string-search "name=\"turn\" value=\"before\"" (plist-get (roost-test--phone "POST" "/send" params) :html))))
     ;; Written while it worked, for an agent that now waits.
     (should (string-search "gone on" (plist-get (roost-test--phone "POST" "/send" `(("turn" . "working") ,@params)) :html)))
     (let ((busy (roost-test--phone-task "add-tags" "running")) sent)
       (cl-letf (((symbol-function 'roost--act) (lambda (&rest _) (setq sent t))))
         (roost-test--phone "POST" "/send" `(,(roost-test--phone-id busy) ("turn" . "working") ("text" . "Tests too") ("once" . ,roost-test--phone-nonce)))
         (should sent)))
     (should (string-search "\nFix it</textarea>"
                            (plist-get (roost-test--phone "POST" "/new" '(("prompt" . "Fix it") ("project" . "/etc"))) :html))))))

(ert-deftest roost-phone-an-answer-that-comes-late-leads-into-your-app ()
  (roost-test--phone-isolated
   (let ((task (roost-test--phone-task "fix-parse" "ready")) late page)
     (cl-letf (((symbol-function 'roost--act) (lambda (_task _action _parameters done _failed &rest _) (setq late done))))
       (let ((roost-phone-base "/agents"))
         (roost-phone-respond "POST" "/send" `(,(roost-test--phone-id task) ("text" . "Later") ("once" . ,roost-test--phone-nonce))
                              (lambda (answer) (setq page answer)))))
     (funcall late nil)
     (should (string-prefix-p "/agents/task?id=" (plist-get page :location))))))

(ert-deftest roost-phone-never-answers-an-agents-prompt ()
  (roost-test--phone-isolated
   (cl-letf (((symbol-function 'roost--act) (lambda (&rest _) (ert-fail "Something was sent"))))
     (pcase-dolist (`(,status . ,says) '(("permission" . "asking you something") ("starting" . "still starting")
                                         ("stopped" . "running")))
       (let* ((task (roost-test--phone-task status status '(request . "Asks to run make")
                                            (cons 'live (not (equal status "stopped")))))
              (page (roost-test--phone-html "/task" (list (roost-test--phone-id task))))
              (answer (roost-test--phone "POST" "/send" `(,(roost-test--phone-id task) ("text" . "yes")
                                                          ("once" . ,roost-test--phone-nonce)))))
         (should-not (string-search "textarea" page))
         (should (string-search says (plist-get answer :html))))))))

(ert-deftest roost-phone-says-why-an-answer-did-not-go ()
  (roost-test--phone-isolated
   (let ((task (roost-test--phone-task "fix-parse" "ready")))
     (cl-letf (((symbol-function 'roost--act)
                (lambda (_task _action _parameters _done failed &rest _) (funcall failed "No route to <host>"))))
       (let ((page (roost-test--phone "POST" "/send" `(,(roost-test--phone-id task) ("text" . "Go")
                                                       ("once" . ,roost-test--phone-nonce)))))
         (should (equal (plist-get page :title) "Not sent"))
         (should (string-search "No route to &lt;host&gt;" (plist-get page :html))))))))

(ert-deftest roost-phone-a-question-of-emacs-is-an-error-not-a-wait ()
  (roost-test--phone-isolated
   (let ((task (roost-test--phone-task "fix-parse" "ready")))
     (cl-letf (((symbol-function 'roost--act) (lambda (&rest _) (read-from-minibuffer "Really? "))))
       (should (string-search "Do this once from Emacs"
                              (plist-get (roost-test--phone "POST" "/send" `(,(roost-test--phone-id task) ("text" . "Go")
                                                                             ("once" . ,roost-test--phone-nonce)))
                                         :html)))))))

(ert-deftest roost-phone-seen-is-what-the-page-showed ()
  (roost-test--phone-isolated
   (let ((task (roost-test--phone-task "fix-parse" "ready")))
     (cl-letf (((symbol-function 'roost--redraw) #'ignore))
       (should (roost--waiting-p task))
       ;; It said something since the page was made: that is still news.
       (should (string-search "look again" (plist-get (roost-test--phone "POST" "/seen" `(,(roost-test--phone-id task) ("at" . "before"))) :html)))
       (should (roost--waiting-p task))
       (should (plist-get (roost-test--phone "POST" "/seen" `(,(roost-test--phone-id task) ("at" . ,(roost--field task 'updatedAt)))) :location))
       (should-not (roost--waiting-p task))))))

;;;; A new task

(defmacro roost-test--phone-creating (made &rest body)
  "Run BODY in a project, each task asked for noted in MADE."
  (declare (indent 1))
  `(let* ((project (file-name-as-directory (make-temp-file "roost-project" t)))
          (shown (abbreviate-file-name (directory-file-name project)))
          ,made)
     (ignore shown)
     (unwind-protect
         (cl-letf (((symbol-function 'roost--project-choices) (lambda () (list project)))
                   ((symbol-function 'roost--create-task)
                    (lambda (directory name base prompt agent done _failed extra)
                      (push (list directory name base prompt agent (cdr (assoc agent roost-agent-commands)) extra) ,made)
                      (funcall done '((id . "new1")) nil))))
           ,@body)
       (delete-directory project t))))

(ert-deftest roost-phone-starts-a-task ()
  (roost-test--phone-isolated
   (roost-test--phone-creating made
     (let* ((roost-agent-commands '(("claude" "claude") ("pi" "pi")))
            (params `(("project" . ,shown) ("agent" . "Pi") ("prompt" . "Fix the parser\n\nIt drops tabs.")
                      ("once" . ,roost-test--phone-nonce)))
            (page (roost-test--phone "POST" "/new" params)))
       (should (equal (plist-get page :location) "/task?id=new1&done=started"))
       (should (equal (butlast (car made)) `(,project "fix-parser" nil "Fix the parser\n\nIt drops tabs." "pi" ("pi"))))
       (should (string-match-p "\\`[0-9a-f]\\{32\\}\\'" (alist-get 'createId (car (last (car made))))))
       ;; Only where Roost has projects, and with agents you set up.
       (dolist (bad '((("project" . "/etc")) (("agent" . "sh")) (("prompt" . "")) (("once" . "1"))))
         (should (equal (plist-get (roost-test--phone "POST" "/new" (append bad params)) :title) "Not started")))
       (should (= (length made) 1))))))

(ert-deftest roost-phone-starts-claude-as-you-set-it ()
  (roost-test--phone-isolated
   (roost-test--phone-creating made
     (let ((roost-phone-agents (lambda () '(("Claude, home" "claude" "env" "CLAUDE_CONFIG_DIR=/h" "claude")
                                            ("Claude, work" "claude" "claude")))))
       (should (string-search "value=\"Claude, home\" checked" (roost-test--phone-html "/new")))
       (roost-test--phone "POST" "/new" `(("project" . ,shown) ("agent" . "Claude, home") ("prompt" . "Fix the parser")
                                          ("once" . ,roost-test--phone-nonce)))
       (should (equal (nth 5 (car made)) '("env" "CLAUDE_CONFIG_DIR=/h" "claude")))
       ;; Not where you know it would only stop at a question.
       (let* ((roost-phone-refusal-function
               (lambda (directory choice) (format "%s is not trusted in %s" (car choice) (file-name-nondirectory (directory-file-name directory)))))
              (page (roost-test--phone "POST" "/new" `(("project" . ,shown) ("agent" . "Claude, work") ("prompt" . "Fix it")
                                                       ("once" . ,roost-test--phone-nonce)))))
         (should (string-search "Claude, work is not trusted in" (plist-get page :html)))
         (should (= (length made) 1)))))))

(ert-deftest roost-phone-starts-what-an-agent-offered ()
  (roost-test--phone-isolated
   (roost-test--phone-creating made
     (let* ((task (roost-test--phone-task "fix-parse" "ready" (cons 'repo (directory-file-name project))
                                          '(integrationBranch . "next")
                                          '(offers . (((id . "o1") (title . "Add a license") (brief . "GPL, at the top.")
                                                       (at . "2026-10-03T20:00:00+00:00"))))))
            (from `(("from" . ,(roost--field task 'id)) ("offer" . "o1")))
            (form (roost-test--phone-html "/new" from)))
       (should (string-search "\nAdd a license\n\nGPL, at the top.</textarea>" form))
       (roost-test--phone "POST" "/new" `(,@from ("project" . ,shown) ("agent" . "Claude") ("prompt" . "Add a license")
                                          ("once" . ,roost-test--phone-nonce)))
       (should (equal (nth 2 (car made)) "refs/heads/next"))
       (should (equal (cdr (nth 6 (car made))) `((parent . ,(roost--field task 'id)) (offer . "o1"))))
       (should-not roost--offers-being-created)
       ;; The same form again leads to the task it made, though the offer has gone.
       (setf (alist-get 'offers task) nil)
       (roost--cache-task nil task)
       (should (string-search "id=new1" (plist-get (roost-test--phone "POST" "/new" `(,@from ("project" . ,shown) ("agent" . "Claude") ("prompt" . "Add a license")
                                                                                      ("once" . ,roost-test--phone-nonce))) :location)))
       (should (= (length made) 1))
       ;; One that has gone starts nothing.
       (should (string-search "no longer waits"
                              (plist-get (roost-test--phone "POST" "/new" `(("from" . ,(roost--field task 'id)) ("offer" . "o2") ("prompt" . "x") ("once" . ,roost-test--phone-nonce))) :html)))))))

;;;; The server

(ert-deftest roost-phone-reads-a-request-in-pieces ()
  (let ((whole "POST /send?x=1 HTTP/1.1\r\nHost: a\r\nContent-Length: 23\r\n\r\ntext=a%C3%B1o+%26+b&id="))
    (dotimes (n (length whole)) (should-not (roost-phone--parse (substring whole 0 n))))
    (let ((request (roost-phone--parse whole)))
      (should (equal (plist-get request :path) "/send"))
      (should (equal (plist-get request :params) '(("text" . "año & b") ("id" . ""))))))
  (should (equal (plist-get (roost-phone--parse "GET /task?id=1&done= HTTP/1.1\r\n\r\n") :params) '(("id" . "1") ("done" . ""))))
  (dolist (bad '(("DELETE / HTTP/1.1\r\n\r\n" . 400) ("GET http://x/ HTTP/1.1\r\n\r\n" . 400)
                 ("POST / HTTP/1.1\r\nContent-Length: 999999\r\n\r\n" . 413)
                 ("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n" . 413)))
    (should (equal (plist-get (roost-phone--parse (car bad)) :bad) (cdr bad))))
  (should (equal (roost-phone--parse (make-string 20000 ?a)) '(:bad 431))))

(defun roost-test--phone-ask (port &rest lines)
  "What the server on PORT answers a request of LINES."
  (let* ((answer "") (over nil)
         (client (make-network-process :name "phone" :host "127.0.0.1" :service port :coding 'binary
                                       :filter (lambda (_ text) (setq answer (concat answer text)))
                                       :sentinel (lambda (&rest _) (setq over t)))))
    (process-send-string client (concat (string-join lines "\r\n") "\r\n\r\n"))
    (with-timeout (10 (ert-fail "No answer"))
      (while (not over) (accept-process-output nil 0.05)))
    (decode-coding-string answer 'utf-8-unix)))

(ert-deftest roost-phone-answers-only-a-paired-phone ()
  (roost-test--phone-isolated
   (let* ((scratch (make-temp-file "roost-phone" t))
          (roost-phone-token-file (expand-file-name "kept/token" scratch))
          (roost-phone-port t) (roost-phone-mode nil) (roost-phone--server nil) (roost-phone--token nil)
          (roost-watch-mode t)
          ;; This one listens, on purpose, and on this machine alone.
          (roost-test--connecting '(roost-phone-mode)))
     (roost-test--phone-task "fix-parse" "ready")
     (unwind-protect
         (progn
           (roost-phone-mode 1)
           (should (equal (format-network-address (process-contact roost-phone--server :local) t) "127.0.0.1"))
           (should (= (file-modes roost-phone-token-file) #o600))
           (let* ((port (process-contact roost-phone--server :service))
                  (token roost-phone--token)
                  (cookie (concat "Cookie: other=1; roost=" token))
                  (ask (lambda (&rest lines) (apply #'roost-test--phone-ask port lines))))
             (should (string-match-p "\\`[0-9a-f]\\{64\\}\\'" token))
             (let ((refused (funcall ask "GET / HTTP/1.1" "Host: x")))
               (should (string-match-p "\\`HTTP/1.1 403 " refused))
               (should-not (string-search "fix-parse" refused)))
             (should (string-match-p "\\`HTTP/1.1 403 " (funcall ask "GET / HTTP/1.1" "Cookie: roost=" "Host: x")))
             (should (string-match-p "\\`HTTP/1.1 403 " (funcall ask "GET /pair?t=00 HTTP/1.1" "Host: x")))
             ;; The link leaves the token on the phone, for https alone.
             (let ((paired (funcall ask (format "GET /pair?t=%s HTTP/1.1" token) "Host: laptop.example.ts.net")))
               (should (string-match-p "\\`HTTP/1.1 303 " paired))
               (should (string-search (concat "Set-Cookie: roost=" token "; Path=/; HttpOnly; SameSite=Lax; Max-Age=31536000; Secure\r\n") paired)))
             ;; Or pasted, as the app on a home screen may need: the link, or its token.
             (dolist (given (list token (format " https://x/pair?t=%s\n" token)))
               (let ((body (concat "t=" (url-hexify-string given))))
                 (should (string-search "SameSite=Lax\r\n"
                                        (funcall ask "POST /pair HTTP/1.1" "Host: 127.0.0.1:7337" (format "Content-Length: %d\r\n\r\n%s" (length body) body))))))
             (should (string-match-p "\\`HTTP/1.1 403 " (funcall ask "POST /pair HTTP/1.1" "Host: x" "Content-Length: 4\r\n\r\nt=00")))
             (let ((page (funcall ask "GET / HTTP/1.1" "Host: x" cookie)))
               (should (string-match-p "\\`HTTP/1.1 200 OK" page))
               (should (string-search "default-src 'none'" page))
               (should (string-search "fix-parse" page)))
             ;; The app's own files hold nothing of yours.
             (should (string-search "text/css" (funcall ask "GET /app.css HTTP/1.1" "Host: x")))
             (should (string-match-p "\\`HTTP/1.1 403 " (funcall ask "GET /../roost.el HTTP/1.1" "Host: x")))
             ;; A form on another site can't press a button here.
             (should (string-match-p "\\`HTTP/1.1 403 " (funcall ask "POST /new HTTP/1.1" "Host: x" cookie "Origin: https://evil.example" "Content-Length: 0")))
             ;; What a browser says of a page that hides where it is.
             (should (string-match-p "\\`HTTP/1.1 403 " (funcall ask "POST /new HTTP/1.1" "Host: x" cookie "Origin: null" "Content-Length: 0")))
             (should (string-search "Referrer-Policy: same-origin" (funcall ask "GET / HTTP/1.1" "Host: x" cookie)))
             (should (string-match-p "\\`HTTP/1.1 200 " (funcall ask "POST /new HTTP/1.1" "Host: x" cookie "Origin: https://x" "Content-Length: 0")))))
       (roost-phone-mode -1)
       (delete-directory scratch t))
     (should-not roost-phone--server))))

(provide 'roost-phone-test)
;;; roost-phone-test.el ends here
