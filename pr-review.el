;;; pr-review.el --- Inspect GitHub pull requests -*- lexical-binding: t; -*-

;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: vc, tools

;;; Commentary:

;; Run M-x pr-review-list from a GitHub clone, or M-x pr-review if you
;; know the PR number.  In a source file, run M-x pr-review-at-point
;; to look up the PR for the current line.  Review one commit, a range,
;; or the whole PR in Diff mode or in side-by-side Ediff.

;;; Code:

(require 'browse-url)
(require 'cl-lib)
(require 'diff-mode)
(require 'dired)
(require 'ediff)
(require 'face-remap)
(require 'hl-line)
(require 'json)
(require 'map)
(require 'outline)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)
(require 'text-property-search)
(require 'url-parse)
(require 'view)

(defgroup pr-review nil "Review GitHub pull requests." :group 'tools)

(defcustom pr-review-show-shortcuts nil
  "Show context-sensitive key hints at the start of the mode line."
  :type 'boolean :group 'pr-review)

(defcustom pr-review-show-line-numbers t
  "Show old and new source numbers in unified diffs at least 64 columns wide."
  :type 'boolean :group 'pr-review)

(defcustom pr-review-auto-collapse-reviewed nil
  "Collapse a file when marking it reviewed."
  :type 'boolean :group 'pr-review)

(defcustom pr-review-auto-refine 200000
  "Maximum patch size in characters for automatic word highlighting.
Use t for all patches or nil for manual refinement only.  Automatic
refinement also respects `diff-refine-threshold' for individual hunks.
Use `diff-refine-hunk' on demand regardless of these limits."
  :type '(choice (natnum :tag "Maximum patch characters")
                 (const :tag "All patches" t)
                 (const :tag "Manual only" nil))
  :group 'pr-review)

(defface pr-review-hunk '((t :inherit diff-hunk-header :extend t))
  "Hunk ranges and function context." :group 'pr-review)
(defface pr-review-active-hunk '((t :inherit (hl-line pr-review-hunk) :extend t :weight bold))
  "Current hunk." :group 'pr-review)
(defface pr-review-file-header '((t :inherit diff-file-header :extend t :weight bold))
  "File summary." :group 'pr-review)
(defface pr-review-active-file '((t :inherit (hl-line pr-review-file-header) :extend t :weight bold))
  "Current file summary." :group 'pr-review)
(defface pr-review-plus '((t :inherit diff-indicator-added :weight bold))
  "Added line gutter." :group 'pr-review)
(defface pr-review-minus '((t :inherit diff-indicator-removed :weight bold))
  "Removed line gutter." :group 'pr-review)
(defface pr-review-separator '((t :overline t))
  "File divider." :group 'pr-review)
(defface pr-review-reviewed '((t :inherit shadow :weight normal))
  "Reviewed filenames." :group 'pr-review)
(defface pr-review-gutter '((t :inherit line-number))
  "Source numbers." :group 'pr-review)
(defface pr-review-current-number '((t :inherit line-number-current-line :weight bold))
  "Current source numbers." :group 'pr-review)
(defface pr-review-eof '((t :inherit shadow :slant italic))
  "Missing newline notice." :group 'pr-review)
(defface pr-review-whitespace '((t :inherit trailing-whitespace :underline t))
  "Trailing whitespace on additions." :group 'pr-review)
(defface pr-review-addition '((t :inherit success))
  "Addition counts and added file badge." :group 'pr-review)
(defface pr-review-deletion '((t :inherit error))
  "Deletion counts and deleted file badge." :group 'pr-review)
(defface pr-review-modified '((t :inherit font-lock-constant-face))
  "Modified file badge." :group 'pr-review)
(defface pr-review-renamed '((t :inherit font-lock-keyword-face))
  "Renamed or copied file badge." :group 'pr-review)
(defface pr-review-progress '((t :inherit success))
  "Completed review progress." :group 'pr-review)
(defface pr-review-thread '((t :inherit font-lock-function-name-face :weight bold))
  "Published comment label." :group 'pr-review)
(defface pr-review-added '((t :extend t))
  "Background for added text." :group 'pr-review)
(defface pr-review-removed '((t :extend t))
  "Background for removed text." :group 'pr-review)
(defface pr-review-refined-added '((t))
  "Background for refined insertions." :group 'pr-review)
(defface pr-review-refined-removed '((t))
  "Background for refined deletions." :group 'pr-review)

(defface pr-review-header '((t :inherit bold))
  "Review context title." :group 'pr-review)
(defface pr-review-header-meta '((t :inherit font-lock-constant-face))
  "Review context details." :group 'pr-review)
(defface pr-review-number '((t :inherit link :underline nil))
  "Face for number text in reviews." :group 'pr-review)
(defface pr-review-commit '((t :inherit font-lock-constant-face))
  "Face for commit text in reviews." :group 'pr-review)
(defface pr-review-author '((t :inherit font-lock-variable-name-face))
  "Face for author text in reviews." :group 'pr-review)
(defface pr-review-date '((t :inherit shadow))
  "Face for date text in reviews." :group 'pr-review)
(defface pr-review-open '((t :inherit success))
  "Face for open text in reviews." :group 'pr-review)
(defface pr-review-draft '((t :inherit shadow :slant italic))
  "Face for draft text in reviews." :group 'pr-review)
(defface pr-review-merged '((t :inherit font-lock-keyword-face))
  "Face for merged text in reviews." :group 'pr-review)
(defface pr-review-closed '((t :inherit error))
  "Face for closed text in reviews." :group 'pr-review)
(defface pr-review-approved '((t :inherit success))
  "Face for approved text in reviews." :group 'pr-review)
(defface pr-review-changes '((t :inherit warning))
  "Face for changes text in reviews." :group 'pr-review)
(defface pr-review-loading '((t :inherit mode-line-emphasis))
  "Face for loading text in reviews." :group 'pr-review)
(defface pr-review-directory '((t :weight normal))
  "Directory portion of a path." :group 'pr-review)
(defface pr-review-draft-label '((t :inherit warning :weight bold))
  "Draft heading and count." :group 'pr-review)
(defface pr-review-draft-border '((t :inherit shadow))
  "Draft guide." :group 'pr-review)
(defface pr-review-key '((t :inherit help-key-binding))
  "Shortcut in review help." :group 'pr-review)
(defface pr-review-comment '((t :inherit highlight))
  "Face for comment text in reviews." :group 'pr-review)

(defface pr-review-current-row '((t :inherit hl-line :extend t))
  "Current list or diff row." :group 'pr-review)
(defface pr-review-marked '((t :inherit secondary-selection :extend t))
  "Marked commit row." :group 'pr-review)
(defface pr-review-mark-indicator '((t :inherit success :weight bold))
  "Commit mark." :group 'pr-review)
(defface pr-review-filter '((t :inherit mode-line-emphasis))
  "Active filter." :group 'pr-review)
(defface pr-review-hidden-marks '((t :inherit warning))
  "Filtered-out marks." :group 'pr-review)

(defun pr-review--symbol (symbol fallback)
  (if (and (char-displayable-p (aref symbol 0)) (= (string-width symbol) 1))
      symbol fallback))

(defun pr-review--date (timestamp)
  "Preserve the original date field and retain TIMESTAMP for relative display."
  (propertize (substring timestamp 0 10) 'pr-review-time timestamp))

(defun pr-review--status-text (status &optional icons)
  (mapconcat
   (lambda (label)
     (pcase-let ((`(,face ,symbol ,fallback)
                  (pcase label
                    ("Open" '(pr-review-open "●" "o"))
                    ("Draft" '(pr-review-draft "◌" "-"))
                    ("Merged" '(pr-review-merged "◆" "M"))
                    ("Closed" '(pr-review-closed "×" "x"))
                    ("Approved" '(pr-review-approved "✓" "+"))
                    ("Changes requested" '(pr-review-changes "!" "!"))
                    (_ '(default nil nil)))))
       (propertize (if (and icons symbol)
                       (concat (pr-review--symbol symbol fallback) " " label)
                     label)
                   'face face)))
   (split-string status " · ") " · "))

(defvar-local pr-review--url nil)
(defvar-local pr-review--base nil)
(defvar-local pr-review--head nil)
(defvar-local pr-review--status nil)
(defvar-local pr-review--review-process nil)
(defvar pr-review--reopen-cache (make-hash-table :test #'equal)
  "Loaded PR revisions and display metadata, keyed by (clone root . PR URL).")
(defvar pr-review--status-refreshes (make-hash-table :test #'equal))
(defvar-local pr-review--drafts nil) ; A cell shared by the PR's commit list and diffs.
(defvar-local pr-review--reviewed nil) ; Shared (file count . reviewed path table).
(defvar-local pr-review--marks nil) ; Full commit IDs in this list.
(defvar-local pr-review--selected-diff nil) ; Replay tree ID or `stacked'.
(defvar-local pr-review--whole-diff nil)
(defvar-local pr-review--diff-commit nil) ; Single PR commit or newest Dired history commit.
(defvar-local pr-review--diff-files nil)
(defvar-local pr-review--summaries nil)
(defvar-local pr-review--total-added 0)
(defvar-local pr-review--total-removed 0)
(defvar-local pr-review--overview nil)
(defvar-local pr-review--draft-cards nil)
(defvar-local pr-review--diff-range nil) ; (Base revision . Head commit); nil base for a root range.
(defvar-local pr-review--side-by-side nil)

(defconst pr-review--plain-text-modes
  '(pr-review-list-mode pr-review-mode pr-review-history-mode pr-review-branch-mode
    pr-review-diff-mode pr-review-history-diff-mode
    pr-review-changes-mode pr-review-local-diff-mode))
(defvar-local pr-review--plain-text-display nil)

(define-minor-mode pr-review-plain-text-mode
  "Toggle plain-text display in the current review buffer.
Keep the underlying review mode and its commands active."
  :lighter " Plain"
  (unless (apply #'derived-mode-p pr-review--plain-text-modes)
    (setq pr-review-plain-text-mode nil)
    (user-error "Open a PR list, commit list, or unified diff first"))
  (cond
   (pr-review-plain-text-mode
    (unless pr-review--plain-text-display
      (setq pr-review--plain-text-display
            (list truncate-lines word-wrap truncate-partial-width-windows font-lock-mode))
      (setq-local truncate-lines nil
                  word-wrap t
                  truncate-partial-width-windows nil)
      (when font-lock-mode (font-lock-mode -1))
      (when (derived-mode-p 'diff-mode)
        (remove-overlays nil nil 'diff-mode 'fine)
        (remove-overlays nil nil 'diff-mode 'syntax))))
   (pr-review--plain-text-display
    (pcase-let ((`(,truncate ,wrap ,partial ,highlight) pr-review--plain-text-display))
      (setq-local truncate-lines truncate
                  word-wrap wrap
                  truncate-partial-width-windows partial)
      (when highlight (font-lock-mode 1)))
    (setq pr-review--plain-text-display nil)))
  (when (derived-mode-p 'tabulated-list-mode)
    (pr-review--init-table-layout)
    (tabulated-list-print t))
  (when pr-review--summaries (pr-review--display-drafts)))

(defun pr-review--api-error-details (body)
  "Extract GitHub API validation details from the response BODY, if present."
  (ignore-errors
    (let* ((response (json-parse-string body :object-type 'alist))
           (errors (alist-get 'errors response)))
      (if (and (vectorp errors) (> (length errors) 0))
          (mapconcat (lambda (entry)
                       (cond ((stringp entry) entry)
                             ((and (consp entry) (alist-get 'message entry)))
                             (t (json-serialize entry))))
                     errors "; ")
        (alist-get 'message response)))))

(defun pr-review--run (program &rest args)
  "Run PROGRAM with ARGS in `default-directory' and return stdout."
  (unless (executable-find program)
    (user-error "Install %s and make it available on Emacs exec-path" program))
  (let ((stderr (make-temp-file "pr-review-stderr-")))
    (unwind-protect
        (with-temp-buffer
          (let ((status (apply #'process-file program nil (list t stderr) nil args)))
            (unless (eq status 0)
              (let ((diagnostic (with-temp-buffer
                                  (insert-file-contents stderr)
                                  (string-trim (buffer-string))))
                    (details (and (equal program "gh") (equal (car args) "api")
                                  (pr-review--api-error-details (buffer-string)))))
                (user-error "%s %s failed: %s%s" program (car args) diagnostic
                            (if (and (stringp details) (not (string-empty-p details))
                                     (not (string-search details diagnostic)))
                                (concat (unless (string-empty-p diagnostic) " — ") details)
                              ""))))
            (buffer-string)))
      (delete-file stderr))))

(defun pr-review--git (&rest args)
  (apply #'pr-review--run "git" args))

(defun pr-review--async-command (name command callback &optional as-buffer also-success)
  "Run COMMAND asynchronously and pass CALLBACK a result plist.
The plist has :success, :output and :diagnostic.  Return the process,
or nil when it cannot start.  CALLBACK runs immediately with :success
nil when the process cannot be started.  With AS-BUFFER, successful
:output is a buffer valid only during CALLBACK instead of a string.
ALSO-SUCCESS is an additional successful exit code besides zero."
  (let ((stdout (generate-new-buffer " *pr-review stdout*"))
        (stderr (generate-new-buffer " *pr-review stderr*"))
        failure
        process)
    (condition-case err
        (setq process
              (make-process
               :name name :command command
               :buffer stdout :stderr stderr :connection-type 'pipe :noquery t
               :sentinel
               (lambda (proc _event)
                 (let ((status (process-status proc)))
                   (when (memq status '(exit signal failed killed))
                     (unwind-protect
                         (when (memq status '(exit signal failed))
                           (let ((success (and (eq status 'exit)
                                               (or (zerop (process-exit-status proc))
                                                   (eq (process-exit-status proc) also-success)))))
                             (funcall callback
                                      (list :success success
                                            :output (if (and success as-buffer) stdout
                                                      (with-current-buffer stdout (buffer-string)))
                                            :diagnostic (with-current-buffer stderr
                                                          (string-trim (buffer-string)))))))
                       (kill-buffer stdout)
                       (kill-buffer stderr)))))))
      (error
       (setq failure (error-message-string err))))
    (if process
        (progn
          (when-let* ((stderr-process (get-buffer-process stderr)))
            (set-process-sentinel stderr-process #'ignore))
          process)
      (kill-buffer stdout)
      (kill-buffer stderr)
      (funcall callback (list :success nil :output "" :diagnostic failure))
      nil)))

(defun pr-review--async-output (result)
  (let ((body (plist-get result :output)))
    (unless (plist-get result :success)
      (let ((diagnostic (plist-get result :diagnostic)))
        (user-error "%s" (or (unless (string-empty-p (or diagnostic "")) diagnostic)
                             (pr-review--api-error-details body)
                             "request failed"))))
    body))

(defvar-local pr-review--job nil)

(defun pr-review--cancel-job ()
  (when-let* ((job pr-review--job))
    (setq pr-review--job nil)
    (pr-review--update-loading)
    ;; Let Git finish writing the index even if the list buffer is killed.
    (when (and (process-live-p job) (not (process-get job 'pr-review-index-write)))
      (delete-process job))))

(defun pr-review--background (label command callback &optional input as-buffer also-success)
  "Run COMMAND with LABEL, replacing this buffer's job, then call CALLBACK.
Send the accessible region on stdin for INPUT.  With AS-BUFFER, the
output buffer is only valid during CALLBACK.  Pass ALSO-SUCCESS to
`pr-review--async-command'."
  (when (and pr-review--job (process-get pr-review--job 'pr-review-index-write))
    (user-error "Wait for the index update to finish"))
  (pr-review--cancel-job)
  (let ((origin (current-buffer)) (root default-directory) process finished)
    (setq process
          (pr-review--async-command
           "pr-review" command
           (lambda (result)
             (setq finished t)
             (when (buffer-live-p origin)
               (with-current-buffer origin
                 (when (eq process pr-review--job)
                   (setq pr-review--job nil)
                   (pr-review--update-loading)
                   (let ((default-directory root))
                     (condition-case err
                         (funcall callback (pr-review--async-output result))
                       (quit (message "PR review cancelled"))
                       (error (message "PR review: %s" (error-message-string err)))))))))
           as-buffer also-success))
    (unless finished
      (process-put process 'pr-review-label label)
      (setq pr-review--job process)
      (pr-review--update-loading)
      (add-hook 'kill-buffer-hook #'pr-review--cancel-job nil t)
      (add-hook 'change-major-mode-hook #'pr-review--cancel-job nil t)
      (when input
        (set-process-coding-system process (car (process-coding-system process))
                                   buffer-file-coding-system)
        (process-send-region process (point-min) (point-max))
        (process-send-eof process)))))

(defun pr-review--root ()
  (when (file-remote-p default-directory)
    (user-error "Open the PR from a local clone"))
  (file-name-as-directory
   (string-trim-right (pr-review--git "rev-parse" "--show-toplevel") "\n")))

(defun pr-review--author-name (author)
  (let ((name (string-trim (or (alist-get 'name author) ""))))
    (if (string-empty-p name)
        (or (alist-get 'login author) "Unknown")
      (replace-regexp-in-string "[[:cntrl:]]+" " " name))))

(defvar-local pr-review--list-state "open")
(defvar-local pr-review--list-prs nil)
(defvar-local pr-review--list-filter nil)
(defvar-local pr-review--list-oldest-first nil)

(cl-defstruct (pr-review--list-open-request
               (:constructor pr-review--make-list-open-request))
  origin url number root process stage)

(defvar-local pr-review--list-open-request nil)

(defun pr-review--list-loading-label ()
  "Return the PR list loading indicator while an open request is pending."
  (when pr-review--list-open-request
    (format " [Loading PR #%d…]"
            (pr-review--list-open-request-number pr-review--list-open-request))))

(defvar-local pr-review--list-repo nil)
(defvar-local pr-review--list-cursors '(nil)) ; Current page first; nil starts page one.
(defvar-local pr-review--list-next-cursor nil)
(defvar-local pr-review--list-process nil)
(defvar-local pr-review--list-refreshing nil)
(defvar-local pr-review--list-failed nil)
(defvar-local pr-review--list-preview nil) ; Partial view, separate from committed paging state.

(defvar pr-review--list-cache nil
  "Recent repository resolutions and complete PR pages, newest first.")
(defvar-local pr-review--list-context nil)
(defvar-local pr-review--list-pending nil)

(defun pr-review--list-remember (key value)
  (setq pr-review--list-cache
        (cons (cons key value)
              (seq-take (assoc-delete-all key pr-review--list-cache) 31))))

(defun pr-review--list-print ()
  "Keep the selected PR and the first visible PR across table redraws."
  (let* ((window (get-buffer-window (current-buffer) t))
         (top (and window (tabulated-list-get-id (window-start window)))))
    (tabulated-list-print t)
    (when-let* ((id top)
                (pos (text-property-any (point-min) (point-max) 'tabulated-list-id id)))
      (set-window-start window pos t))))

(defun pr-review--list-display (prs state oldest cursors filter next)
  (setq pr-review--list-preview nil pr-review--list-failed nil
        pr-review--list-prs prs
        pr-review--list-filter filter
        pr-review--list-state state
        pr-review--list-oldest-first oldest
        pr-review--list-cursors cursors
        pr-review--list-next-cursor next)
  (pr-review--list-print))

(defun pr-review--list-repository-command ()
  (let ((override (getenv "GH_REPO")))
    (append '("gh" "repo" "view" "--json" "url,nameWithOwner")
            (when (and override (not (string-empty-p override)))
              (list "--" override)))))

(defun pr-review--parse-list-repository (body)
  (let* ((repo (json-parse-string body :object-type 'alist))
         (host (url-host (url-generic-parse-url (alist-get 'url repo)))))
    (cons host (split-string (alist-get 'nameWithOwner repo) "/"))))

(defun pr-review--list-repository (callback)
  (pr-review--background "Loading repository…" (pr-review--list-repository-command)
                         (lambda (body) (funcall callback (pr-review--parse-list-repository body)))))

(defun pr-review--feedback-timeline (count &optional before)
  (format "timelineItems(last: %d%s, itemTypes: [ISSUE_COMMENT, PULL_REQUEST_REVIEW]) {
    nodes {
      ... on Comment { viewerDidAuthor }
      ... on PullRequestReview { state body comments(first: 1) { totalCount } }
    }
    pageInfo { hasPreviousPage startCursor }
  }" count (if before (concat ", before: " (json-serialize before)) "")))

(defun pr-review--my-feedback-p (item)
  (and (eq t (alist-get 'viewerDidAuthor item))
       (let ((state (alist-get 'state item)))
         (or (null state) ; Conversation comment, not a review.
             (member state '("COMMENTED" "CHANGES_REQUESTED"))
             (and (not (equal state "PENDING"))
                  (or (not (string-blank-p (alist-get 'body item)))
                      (> (alist-get 'totalCount (alist-get 'comments item)) 0)))))))

(defvar-local pr-review--feedback-cache nil
  "Older feedback results keyed by (PR number . cursor), cleared on refresh.")

(defun pr-review--feedback-batch (host owner repo pending matches resume)
  "Resolve up to ten older timelines in one request, then call RESUME."
  (let* ((batch (seq-take pending 10))
         (fields (cl-loop for (number . cursor) in batch for i from 0
                          collect (format "p%d: pullRequest(number: %d) { %s }"
                                          i number (pr-review--feedback-timeline 100 cursor))))
         (query (format "query($owner: String!, $repo: String!) {
  repository(owner: $owner, name: $repo) { %s } }" (string-join fields "\n"))))
    (pr-review--list-request
     (list "api" "graphql" "--hostname" host "-f" (concat "query=" query)
           "-f" (concat "owner=" owner) "-f" (concat "repo=" repo))
     matches
     (lambda (body)
       (let ((data (map-nested-elt (json-parse-string body :object-type 'alist :array-type 'list)
                                   '(data repository))))
         (cl-loop for key in batch for i from 0
                  for timeline = (alist-get 'timelineItems (alist-get (intern (format "p%d" i)) data))
                  do (unless (consp timeline)
                       (user-error "Missing timeline for PR #%d" (car key)))
                  (puthash key (pr-review--feedback-result timeline) pr-review--feedback-cache))
         (funcall resume))))))

(defun pr-review--feedback-result (timeline)
  "Return t for feedback, nil for none, or a cursor for older items."
  (or (and (seq-some #'pr-review--my-feedback-p (alist-get 'nodes timeline)) t)
      (let ((info (alist-get 'pageInfo timeline)))
        (when (eq t (alist-get 'hasPreviousPage info))
          (alist-get 'startCursor info)))))

(defun pr-review--feedback-lookup (pr)
  "Return t, nil, or the first missing (PR number . cursor) for PR."
  (let ((number (alist-get 'number pr))
        (result (pr-review--feedback-result (alist-get 'timelineItems pr))) seen)
    (while (stringp result)
      (when (member result seen) (user-error "Repeated timeline cursor for PR #%d" number))
      (push result seen)
      (let ((key (cons number result)))
        (setq result (gethash key pr-review--feedback-cache key))))
    result))

(defun pr-review--list-cancel-request ()
  (setq pr-review--list-refreshing nil pr-review--list-pending nil)
  (when pr-review--list-process
    (let ((process pr-review--list-process))
      (setq pr-review--list-process nil)
      (delete-process process)
      (pr-review--update-loading))))

(defun pr-review--list-clear-preview ()
  (when pr-review--list-preview
    (setq pr-review--list-preview nil)
    (pr-review--list-print)))

(defun pr-review--list-request (args matches callback)
  "Run a GitHub batch request in the background and pass its stdout to CALLBACK."
  (let ((origin (current-buffer)) process finished)
    (setq process
          (pr-review--async-command
           "pr-review-list" (cons "gh" args)
           (lambda (result)
             (setq finished t)
             (when (buffer-live-p origin)
               (with-current-buffer origin
                 (when (eq pr-review--list-process process)
                   (setq pr-review--list-process nil)
                   (condition-case err
                       (funcall callback (pr-review--async-output result))
                     (error
                      (let ((operation (if pr-review--list-refreshing
                                           "PR list refresh" "PR filter")))
                        (setq pr-review--list-refreshing nil pr-review--list-pending nil
                              pr-review--list-preview nil pr-review--list-failed t)
                        (pr-review--list-print)
                        (message "%s failed: %s" operation (error-message-string err)))))
                   (pr-review--update-loading)))))))
    (unless finished
      (process-put process 'pr-review-matches matches)
      (setq pr-review--list-process process)
      (add-hook 'kill-buffer-hook #'pr-review--list-cancel-request nil t)
      (add-hook 'change-major-mode-hook #'pr-review--list-cancel-request nil t)
      (pr-review--update-loading))))

(cl-defun pr-review--list-refresh (&optional (state pr-review--list-state)
                                            (oldest pr-review--list-oldest-first)
                                            (cursors pr-review--list-cursors)
                                            (filter pr-review--list-filter) refreshing)
  "Fetch up to 100 matching PRs starting after the first of CURSORS."
  (when (and (eq (car filter) 'my-feedback) (not (equal state "open")))
    (setq filter nil))
  (let ((key (list pr-review--list-context state oldest cursors filter)))
    (unless (and (not refreshing) pr-review--list-process (equal key pr-review--list-pending))
      (pr-review--list-cancel-request)
      (pr-review--list-clear-preview)
      (setq pr-review--list-pending key)
      (if pr-review--list-repo
          (pr-review--list-fetch key refreshing)
        (setq pr-review--list-refreshing t)
        (pr-review--list-request
         (cdr (pr-review--list-repository-command)) 0
         (lambda (body)
           (setq pr-review--list-repo (pr-review--parse-list-repository body))
           (when pr-review--list-context
             (pr-review--list-remember pr-review--list-context pr-review--list-repo))
           (pr-review--list-fetch key refreshing))))
      (when (and pr-review--list-process (not pr-review--list-prs))
        (pr-review--list-print)))))

(cl-defun pr-review--list-fetch (key refreshing)
  (pcase-let* ((`(,context ,state ,oldest ,cursors ,filter) key)
               (page-key (cons pr-review--list-repo key))
               (cached (and context (not refreshing) (cdr (assoc page-key pr-review--list-cache))))
               (`(,host ,owner ,repo) pr-review--list-repo)
               (incremental (and context (not (or filter refreshing cached))))
               (batch (if incremental (min 50 (max 15 (window-body-height (get-buffer-window)))) 100))
               (`(,field . ,text) filter)
               (pattern (and text (regexp-quote text)))
               (search (memq field '(github-title login)))
               (cursor (car cursors))
               (count 0)
               (boundary nil)
               (prs nil))
    (when cached
      (pcase-let ((`(,timestamp ,rows ,next) cached))
        (unless (and (eq rows pr-review--list-prs) rows)
          (pr-review--list-display rows state oldest cursors filter next))
        (when (< (- (float-time) timestamp) 60)
          (setq pr-review--list-pending nil)
          (cl-return-from pr-review--list-fetch nil))))
    (when (or refreshing cached (not pr-review--feedback-cache))
      (setq pr-review--feedback-cache (make-hash-table :test #'equal)))
    (cl-labels
        ((query ()
           (if search
               "query($search: String!, $cursor: String) {
  search(type: ISSUE, query: $search, first: 100, after: $cursor) {
    edges { cursor node { ... on PullRequest {
      number title state isDraft createdAt author { login ... on User { name } }
    } } } pageInfo { hasNextPage endCursor }
  }
}"
             (format "query($owner: String!, $repo: String!, $cursor: String) {
  repository(owner: $owner, name: $repo) {
    pullRequests(first: %d, after: $cursor, states: %s, orderBy: {field: CREATED_AT, direction: %s}) {
      edges { cursor node { number title state isDraft createdAt author { login ... on User { name } } %s } }
      pageInfo { hasNextPage endCursor }
    }
  }
}" batch
                     (if (equal state "open") "[OPEN]" "[CLOSED, MERGED]") (if oldest "ASC" "DESC")
                     (if (eq field 'my-feedback) (pr-review--feedback-timeline 20) ""))))
         (args ()
           (append (list "api" "graphql" "--hostname" host "-f" (concat "query=" (query)))
                   (if search
                       (list "-f" (format "search=repo:%s/%s is:pr is:%s sort:created-%s %s"
                                          owner repo state (if oldest "asc" "desc")
                                          (if (eq field 'login) (concat "author:" text)
                                            (concat "in:title " (json-serialize text)))))
                     (list "-f" (concat "owner=" owner) "-f" (concat "repo=" repo)))
                   (when cursor (list "-f" (concat "cursor=" cursor)))))
         (record (edge)
           ;; Look ahead one match so Next never leads to an empty filtered page.
           (if (= count 100)
               (progn (setq cursor boundary) t)
             (push (alist-get 'node edge) prs)
             (when (= (cl-incf count) 100)
               (setq boundary (alist-get 'cursor edge)))
             nil))
         (consume (body done)
           (let* ((response (json-parse-string body :object-type 'alist :array-type 'list :null-object nil))
                  (page (map-nested-elt response (if search '(data search) '(data repository pullRequests))))
                  (info (alist-get 'pageInfo page))
                  (edges (alist-get 'edges page)))
             (unless info (user-error "GitHub did not return a pull request page"))
             (cl-labels
                 ((scan ()
                    (let ((case-fold-search t) pending matched)
                      (dolist (edge edges)
                        (let* ((pr (alist-get 'node edge))
                               (match
                                (pcase field
                                  ('author (let ((author (alist-get 'author pr)))
                                             (or (string-match-p pattern (pr-review--author-name author))
                                                 (string-match-p pattern (or (alist-get 'login author) "")))))
                                  ('title (string-match-p pattern (alist-get 'title pr)))
                                  ('my-feedback (pr-review--feedback-lookup pr))
                                  (_ t))))
                          (cond ((consp match) (push match pending))
                                (match (push edge matched)))))
                      ;; Commit in page order only after all older timelines resolve.
                      (if pending
                          (pr-review--feedback-batch host owner repo pending count #'scan)
                        (let ((limit (seq-some #'record (nreverse matched))))
                          (unless limit
                            (setq cursor (when (eq t (alist-get 'hasNextPage info))
                                           (alist-get 'endCursor info))))
                          (funcall done (or limit search (not cursor)
                                            (and (not filter) (not incremental)))))))))
               (scan))))
         (receive (body)
           (let ((previous-count count))
             (consume body
                      (lambda (done)
                        (if done
                            (progn
                              (setq pr-review--list-refreshing nil pr-review--list-pending nil
                                    prs (nreverse prs))
                              (when context
                                (pr-review--list-remember page-key (list (float-time) prs cursor)))
                              (pr-review--list-display prs state oldest cursors filter cursor))
                          (when incremental
                            (setq incremental nil batch (- 100 count)))
                          (when (and (not cached) (not refreshing) (> count previous-count))
                            (setq pr-review--list-preview (list (reverse prs) state oldest cursors filter))
                            (pr-review--list-print))
                          (pr-review--list-request (args) count #'receive)))))))
      (setq pr-review--list-refreshing (or refreshing (not filter) (and cached t)))
      (pr-review--list-request (args) count #'receive))))

(defun pr-review--list-refresh-label ()
  (cond ((and pr-review--list-preview (not (nth 4 pr-review--list-preview)))
         (format " [Loading… %d/100]" (length (car pr-review--list-preview))))
        (pr-review--list-refreshing " [Refreshing list…]")
        (pr-review--list-process
         (format " [Searching… %d matches]"
                 (process-get pr-review--list-process 'pr-review-matches)))))

(defvar-local pr-review--loading-header nil)
(defvar-local pr-review--saved-header nil)
(defvar-local pr-review--table-width nil)
(defvar-local pr-review--header-was-local nil)
(defvar-local pr-review--spinner nil)
(defvar-local pr-review--layout-size nil)

(defun pr-review--columns (&optional window face)
  "Return usable columns in WINDOW for FACE, respecting face remapping."
  (if (display-graphic-p (window-frame window))
      (window-max-chars-per-line window face)
    (window-body-width window)))

(defun pr-review--body-width ()
  "Fit shared buffer text and overlays to the narrowest visible window."
  (let ((windows (get-buffer-window-list (current-buffer) nil t)))
    (if windows (apply #'min (mapcar #'pr-review--columns windows))
      (pr-review--columns))))

(defun pr-review--reflow ()
  "Refit shared layout on zoom, reset, resize and split changes."
  (let* ((window (get-buffer-window (current-buffer) t))
         (size (list (pr-review--body-width) (window-font-width window)
                     (window-font-width window 'header-line))))
    (unless (equal size pr-review--layout-size)
      (setq pr-review--layout-size size)
      (if (derived-mode-p 'tabulated-list-mode)
          (pr-review--resize-table window t)
        (pr-review--display-drafts)
        (when pr-review--loading-header (pr-review--update-loading)))
      (force-mode-line-update))))

(defun pr-review--stop-spinner ()
  (when pr-review--spinner
    (cancel-timer pr-review--spinner)
    (setq pr-review--spinner nil)))

(defun pr-review--spin (buffer progress)
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (put-text-property 0 1 'display
                         (aref ["|" "/" "-" "\\"] (mod (floor (* 5 (float-time))) 4)) progress)
      (force-mode-line-update))))

(defun pr-review--update-loading ()
  "Show pending work without inserting text into the user's buffer."
  (pr-review--stop-spinner)
  ;; A redraw or another mode may have replaced the header in the meantime.
  (when (and pr-review--loading-header (eq header-line-format pr-review--loading-header))
    (if pr-review--header-was-local
        (setq header-line-format pr-review--saved-header)
      (kill-local-variable 'header-line-format)))
  (setq pr-review--loading-header nil pr-review--saved-header nil)
  (when-let* ((label (or (and pr-review--job (format " [%s]" (process-get pr-review--job 'pr-review-label)))
                         (pr-review--list-loading-label)
                         (and pr-review--list-process (or pr-review--list-prs pr-review--list-preview)
                              (pr-review--list-refresh-label))
                         (pr-review--status-refresh-label))))
    (let* ((table (derived-mode-p 'pr-review-list-mode 'pr-review-mode 'pr-review-history-mode))
           (width (if (and table (not (display-graphic-p)))
                      (or pr-review--table-width (window-body-width))
                    (pr-review--columns (get-buffer-window (current-buffer) t) 'header-line)))
           (compact (and (< width (+ 18 (string-width label)))
                         (or table (derived-mode-p 'diff-mode 'pr-review-changes-mode))))
           (progress (propertize (if compact " […]" label) 'face 'pr-review-loading 'help-echo label)))
      (unless noninteractive
        (setq pr-review--spinner (run-at-time 0.3 0.2 #'pr-review--spin (current-buffer) progress))
        (add-hook 'kill-buffer-hook #'pr-review--stop-spinner nil t)
        (add-hook 'change-major-mode-hook #'pr-review--stop-spinner nil t))
      (setq pr-review--header-was-local (local-variable-p 'header-line-format)
            pr-review--saved-header header-line-format
            pr-review--loading-header
            (if (and table (consp header-line-format) (stringp (nth 2 header-line-format)))
                (let ((room (max 0 (- width (string-width progress) 1))))
                  (list "" 'header-line-indent
                        (truncate-string-to-width (nth 2 header-line-format) room nil ?\s)
                        progress))
              (list "" progress header-line-format))))
    (setq-local header-line-format pr-review--loading-header))
  (force-mode-line-update))

(defvar-local pr-review--list-details nil)

(defun pr-review--list-entries ()
  (pcase-let ((`(,prs ,state ,oldest ,cursors (,field . ,text))
               (or pr-review--list-preview
                   (list pr-review--list-prs pr-review--list-state pr-review--list-oldest-first
                         pr-review--list-cursors pr-review--list-filter))))
    (let ((filter (cond ((eq field 'my-feedback) "feedback I left")
                        (field (format "%s: %s" field text)))))
      (setq mode-line-process '(:eval (unless (pr-review--context-tab-p) pr-review--list-details))
            pr-review--list-details
            (list ""
                  (when filter
                    (propertize (format " [%s]" (string-replace "%" "%%" filter))
                                'face 'pr-review-filter))
                  (format " %s · %d %s · P%d%s" (capitalize state) (length prs)
                          (if field (if (= (length prs) 1) "match" "matches")
                            (if (= (length prs) 1) "PR" "PRs")) (length cursors) (if oldest " · oldest first" ""))
                  (propertize (concat " · " (string-join (cdr pr-review--list-repo) "/")) 'face 'bold)))
      (if (not prs)
          (list (list nil
                      (vector
                       (cond (pr-review--list-process
                              (propertize (if pr-review--list-refreshing "Loading pull requests…"
                                            "Searching pull requests…") 'face 'pr-review-loading))
                             (pr-review--list-failed "Request failed.\n\n  g  Retry")
                             (filter (format "No matches for %s on this page.\n\n  f  Change filter    g  Refresh" filter))
                             (t (format "No %s pull requests.\n\n  c  Show %s    g  Refresh"
                                        state (if (equal state "open") "closed" "open")))))))
        (pr-review--fit-author-column
         (mapcar (lambda (pr)
                  (let ((number (alist-get 'number pr)))
                    (list number (vector (format "#%d" number)
                                         (cond ((equal (alist-get 'state pr) "MERGED") "Merged")
                                               ((equal state "closed") "Closed")
                                               ((eq t (alist-get 'isDraft pr)) "Draft")
                                               (t "Open"))
                                         (pr-review--author-name (alist-get 'author pr))
                                         (if-let* ((created (alist-get 'createdAt pr)))
                                             (pr-review--date created)
                                           "")
                                         (replace-regexp-in-string "[[:cntrl:]]+" " "
                                                                   (alist-get 'title pr))))))
                prs))))))

(defun pr-review--date-text (date)
  (let* ((stamp (and (> (length date) 0) (get-text-property 0 'pr-review-time date)))
         (age (and stamp (not pr-review-plain-text-mode)
                   (ignore-errors (float-time (time-since (date-to-time stamp)))))))
    (propertize (cond ((or (not age) (< age 0) (>= age (* 90 86400))) date)
                      ((< age 60) "now")
                      ((< age 3600) (format "%dm ago" (/ (floor age) 60)))
                      ((< age 86400) (format "%dh ago" (/ (floor age) 3600)))
                      (t (format "%dd ago" (/ (floor age) 86400))))
                'face 'pr-review-date 'help-echo (or stamp date))))

(defvar-local pr-review--table-pitch nil)

(defun pr-review--align-row (start)
  "Align graphical field boundaries to the same pixel stops as the header."
  (remove-list-of-text-properties start (point) '(display))
  (when pr-review--table-pitch
    (let ((column tabulated-list-padding) (limit (point)))
      (save-excursion
        (goto-char (+ start column))
        (dotimes (i (1- (length tabulated-list-format)))
          (let ((beg (point))
                (end (next-single-property-change (point) 'tabulated-list-column-name nil limit)))
            (cl-incf column (1+ (cadr (aref tabulated-list-format i))))
            (goto-char end)
            (skip-chars-backward " " beg)
            (put-text-property (point) end 'display `(space :align-to (,(* column pr-review--table-pitch))))
            (goto-char end)))))))

(defun pr-review--print-table-row (id columns)
  "Display fitted fields but preserve ID and original COLUMNS for commands."
  (let ((start (point)) (inhibit-read-only t))
    (if (not id)
        (progn
          (insert "  " (aref columns 0) "\n")
          (add-face-text-property start (save-excursion (goto-char start) (line-end-position))
                                  (if pr-review--list-failed 'error 'bold)))
      (let* ((pr (derived-mode-p 'pr-review-list-mode))
             (key (if pr (propertize (aref columns 0) 'face 'pr-review-number)
                    (propertize (truncate-string-to-width
                                 (if (stringp id) id (aref columns 0))
                                 (cadr (aref tabulated-list-format 0)))
                                'face 'pr-review-commit 'help-echo (format "%s" id))))
             (status (when pr (pr-review--status-text (aref columns 1) t)))
             (author (propertize (aref columns 2) 'face 'pr-review-author))
             (date (pr-review--date-text (aref columns (if pr 3 1))))
             (title (aref columns (if pr 4 3)))
             (fields (if pr (vector key status title author date)
                       (vector key title author date))))
        (if pr-review-plain-text-mode
            ;; Keep the table's column starts, but never clip a long field.
            (let ((width tabulated-list-padding))
              (insert (make-string width ?\s))
              (cl-loop for field across fields for i from 0
                       for column = (and (< i (length tabulated-list-format))
                                         (aref tabulated-list-format i))
                       do (unless (string-empty-p field)
                            (when (> i 0)
                              (insert (make-string (max 1 (- width (current-column))) ?\s)))
                            (insert field))
                       do (cl-incf width (1+ (or (cadr column) 0))))
              (insert "\n")
              (put-text-property start (point) 'wrap-prefix "     "))
          (tabulated-list-print-entry
           id (cl-map 'vector
                      (lambda (field column)
                        (if (or (eq field title) (eq field author))
                            ;; A fallback font can draw the ellipsis two cells wide.
                            (let ((width (cadr column)))
                              (when (and pr-review--table-pitch (> width 1) (> (string-width field) width))
                                (cl-decf width))
                              (propertize (truncate-string-to-width field width nil nil "…")
                                          'help-echo field))
                          field))
                      fields tabulated-list-format))
          (pr-review--align-row start))))
    (when (and pr-review--marks (gethash id pr-review--marks))
      (add-face-text-property start (point) 'pr-review-marked t)
      (put-text-property start (1+ start) 'display
                         (propertize (pr-review--symbol "✓" "*") 'face 'pr-review-mark-indicator)))
    (add-text-properties start (point) `(tabulated-list-id ,id tabulated-list-entry ,columns))))

(defun pr-review--table-header ()
  "Align labels to body columns even with an unscaled header face."
  (let* ((window (get-buffer-window (current-buffer) t))
         (body (window-font-width window))
         (header (window-font-width window 'header-line))
         (column 0))
    ;; Header text starts at the window edge, body text after the fringe.
    (setq pr-review--table-pitch (and (display-graphic-p (window-frame window)) body))
    (cl-labels ((padding (n)
                  (cl-incf column n)
                  (let ((spaces (make-string n ?\s)))
                    (when (and (> n 0) pr-review--table-pitch)
                      (put-text-property 0 n 'display `(space :align-to (,(* column body))) spaces))
                    spaces)))
      (concat (padding tabulated-list-padding)
              (mapconcat (pcase-lambda (`(,name ,width ,_))
                           (let* ((size (if (zerop width) (length name) width))
                                  ;; A slightly wider header font can borrow part of the gap.
                                  (available (/ (1- (* (1+ size) body)) header))
                                  (label (truncate-string-to-width name (min size available))))
                             (cl-incf column (length label))
                             (concat (propertize label 'face 'pr-review-header)
                                     (padding (- (1+ size) (length label))))))
                         tabulated-list-format "")))))

(defun pr-review--init-table-layout ()
  "Use text-sized padding in the table rows and header."
  (setq header-line-format
        (unless pr-review-plain-text-mode
          (list "" 'header-line-indent
                (pr-review--table-header))))
  (pr-review--update-loading))

(defun pr-review--resize-table (_window &optional force)
  "Refit rows and headers without losing a region or row.
FORCE also updates header spacing when only the font metrics changed."
  (let ((width (pr-review--body-width)))
    (when (or force (not (equal width pr-review--table-width)))
      (setq pr-review--table-width width)
      (unless (or (functionp tabulated-list-entries) (derived-mode-p 'pr-review-changes-mode))
        (pr-review--fit-author-column tabulated-list-entries))
      (when (or (derived-mode-p 'pr-review-changes-mode) (not tabulated-list-entries))
        (pr-review--init-table-layout))
      ;; Unlike a data refresh, a resize never changes logical row order.
      (cl-labels ((location (pos)
                    (save-excursion (goto-char pos) (cons (line-number-at-pos) (current-column))))
                  (restore (loc)
                    (save-excursion
                      (goto-char (point-min)) (forward-line (1- (car loc)))
                      (move-to-column (cdr loc)) (point))))
        (let ((cursor (location (point))) (anchor (and (mark t) (location (mark t))))
              (active mark-active)
              (views (mapcar (lambda (w) (list w (location (window-point w)) (location (window-start w))))
                             (get-buffer-window-list (current-buffer) nil t))))
          (let ((deactivate-mark nil)) (tabulated-list-print t))
          (when anchor (set-marker (mark-marker) (restore anchor)))
          (setq mark-active active)
          (pcase-dolist (`(,w ,pos ,top) views)
            (set-window-point w (restore pos))
            (set-window-start w (restore top) t))
          (goto-char (restore cursor)))))))

(defun pr-review--commit-width (rows)
  "Choose a unique hash prefix for the loaded ROWS."
  (let ((width 8) (seen (make-hash-table :test #'equal)))
    (while (seq-some (lambda (row)
                       (let ((id (car row)))
                         (when (and (stringp id) (> (length id) width))
                           (let* ((prefix (substring id 0 width)) (other (gethash prefix seen)))
                             (puthash prefix id seen)
                             (and other (not (equal other id)))))))
                     rows)
      (cl-incf width)
      (clrhash seen))
    width))

(defun pr-review--fit-author-column (rows)
  "Reserve room for the title first, then fit metadata for ROWS."
  (let* ((pr (derived-mode-p 'pr-review-list-mode))
         (keys (if pr [("PR" 7 nil) ("Status" 8 nil)]
                 (vector (list "Commit" (pr-review--commit-width rows) nil))))
         (room (- (or pr-review--table-width (pr-review--body-width))
                  (if pr 19 (+ 3 (cadr (aref keys 0)))) 1))
         (author 6))
    (dolist (row rows)
      (setq author (max author (string-width (aref (cadr row) 2)))))
    (setq author (min author 18 (max 6 (- room 36))))
    ;; Hold the title at 29 or 37 columns while reserving the next 7
    ;; for Author or 11 for the date.  Widening must never shrink a title.
    (let* ((show-author (>= room 36))
           (remaining (- room (if show-author (1+ author) 0)))
           (date (>= remaining 48))
           (title (max 1 (cond (date (- remaining 11))
                               (show-author (min remaining 37))
                               (t (min remaining 29))))))
      (setq tabulated-list-format
            (vconcat keys (vector (list (if pr "Title" "Subject") title nil))
                     (when show-author (vector (list "Author" author nil)))
                     (when date (vector (list (if pr "Created" "Date") 10 nil)))))))
  (pr-review--init-table-layout)
  rows)

(defun pr-review--setup-table ()
  (pr-review--setup-context)
  (setq tabulated-list-padding 2)
  (if (derived-mode-p 'pr-review-changes-mode)
      (pr-review--init-table-layout)
    (setq tabulated-list-printer #'pr-review--print-table-row)
    (pr-review--fit-author-column nil)))

(defun pr-review-show-row ()
  "Echo the complete entry at point, including hidden fields."
  (interactive)
  (let* ((id (or (tabulated-list-get-id) (user-error "No entry on this row")))
         (row (tabulated-list-get-entry))
         (pr (derived-mode-p 'pr-review-list-mode)))
    (message "%s" (if (consp id)
                      (mapconcat #'identity row "  ")
                    (let ((date (aref row (if pr 3 1))))
                      (string-join
                       (list (if pr (concat (aref row 0) " " (aref row 1)) id)
                             (aref row (if pr 4 3)) (aref row 2)
                             (or (and (> (length date) 0) (get-text-property 0 'pr-review-time date)) date))
                       "  "))))))

(defvar-keymap pr-review-list-mode-map
  :parent tabulated-list-mode-map
  "n" #'next-line
  "p" #'previous-line
  "RET" #'pr-review-list-open
  "C-c C-o" #'pr-review-visit
  "g" #'pr-review-refresh
  "C-c n" #'pr-review-list-next-page
  "C-c p" #'pr-review-list-previous-page
  "c" #'pr-review-list-toggle-state
  "f" #'pr-review-list-filter
  "s" #'pr-review-list-toggle-sort)

(define-derived-mode pr-review-list-mode tabulated-list-mode "PR List"
  "Browse open and closed GitHub pull requests for the current clone."
  (setq tabulated-list-entries #'pr-review--list-entries)
  (add-hook 'tabulated-list-revert-hook #'pr-review--list-refresh nil t)
  (pr-review--setup-table))

(defun pr-review-list-next-page ()
  "Fetch the next page of up to 100 PRs."
  (interactive nil pr-review-list-mode)
  (when pr-review--list-process (user-error "Wait for the PR list request before changing pages"))
  (unless pr-review--list-next-cursor (user-error "No next PR page"))
  (pr-review--list-refresh pr-review--list-state pr-review--list-oldest-first
                           (cons pr-review--list-next-cursor pr-review--list-cursors)))

(defun pr-review-list-previous-page ()
  "Fetch the previous page of PRs."
  (interactive nil pr-review-list-mode)
  (when pr-review--list-process (user-error "Wait for the PR list request before changing pages"))
  (unless (cdr pr-review--list-cursors) (user-error "Already on the first PR page"))
  (pr-review--list-refresh pr-review--list-state pr-review--list-oldest-first
                           (cdr pr-review--list-cursors)))

(defun pr-review-list-toggle-state ()
  "Switch between open and closed PRs, including merged PRs in Closed."
  (interactive nil pr-review-list-mode)
  (pr-review--list-refresh (if (equal pr-review--list-state "open") "closed" "open")
                           pr-review--list-oldest-first '(nil)))

(defun pr-review-list-filter (field &optional text)
  "Filter PRs by FIELD and TEXT.
Use author or title for substrings, login or github-title for GitHub
search, my-feedback for your comments and reviews, or clear to reset."
  (interactive
   (let ((field (intern (completing-read "Filter by: " '("author" "title" "github-title" "login" "my-feedback" "clear")
                                         nil t nil nil "title"))))
     (list field (when (memq field '(author title github-title login))
                   (read-string (format "Filter %s (blank clears): " field))))))
  (when (and (eq field 'login) text (not (string-blank-p text)) (string-match-p "[^[:alnum:]_-]" text))
    (user-error "Enter a GitHub login, not a search expression"))
  (let ((filter (cond ((eq field 'my-feedback) '(my-feedback))
                      ((and text (memq field '(author title github-title login)) (not (string-blank-p text)))
                       (cons field text)))))
    (pr-review--list-refresh (if (eq field 'my-feedback) "open" pr-review--list-state)
                             pr-review--list-oldest-first '(nil) filter)))

(defun pr-review-list-toggle-sort ()
  "Switch between newest and oldest PRs first by creation date."
  (interactive nil pr-review-list-mode)
  (pr-review--list-refresh pr-review--list-state (not pr-review--list-oldest-first) '(nil)))

;;;###autoload
(defun pr-review-list ()
  "Browse GitHub PRs for the current clone, starting with open PRs."
  (interactive)
  (let* ((root (pr-review--root))
         ;; Remote URLs may contain credentials.  Store only a fingerprint.
         (context (list root (getenv "GH_REPO") (getenv "GH_HOST")
                        (secure-hash 'sha256 (pr-review--git "remote" "-v"))))
         (buffer (get-buffer-create (format "*PR List: %s*" (abbreviate-file-name root)))))
    (pop-to-buffer buffer)
    (unless (and (derived-mode-p 'pr-review-list-mode) (equal context pr-review--list-context))
      (pr-review-list-mode)
      (setq-local default-directory root)
      (setq pr-review--list-context context
            pr-review--list-repo (cdr (assoc context pr-review--list-cache)))
      (let ((inhibit-read-only t)) (erase-buffer)))
    (unless pr-review--list-process
      (pr-review--list-refresh))))

(defun pr-review--list-row-url ()
  (pcase-let ((`(,host ,owner ,repo) pr-review--list-repo)
              (number (or (tabulated-list-get-id) (user-error "No pull request on this row"))))
    (format "https://%s/%s/%s/pull/%d" host owner repo number)))

(defun pr-review--review-buffer-name (url)
  (format "*PR Review: %s*" url))

(defun pr-review--cached-review (url)
  (let* ((root default-directory)
         (key (cons root url))
         (snapshot (gethash key pr-review--reopen-cache)))
    (when snapshot
      (pcase-let ((`(,base ,head ,number ,pr) snapshot))
        (let ((buffer (get-buffer (pr-review--review-buffer-name url))))
          (cond ((and buffer (with-current-buffer buffer
                               (and (derived-mode-p 'pr-review-mode)
                                    (equal root default-directory)
                                    (equal head pr-review--head))))
                 buffer)
                ((or (pr-review--missing-p base) (pr-review--missing-p head))
                 (remhash key pr-review--reopen-cache) nil)
                (t (pr-review--render url root pr base head number))))))))

(defun pr-review-list-open ()
  "Open the PR on the current row, reusing its cached revisions until refreshed."
  (interactive nil pr-review-list-mode)
  (let ((url (pr-review--list-row-url)))
    (unless (and pr-review--list-open-request
                 (equal url (pr-review--list-open-request-url pr-review--list-open-request)))
      (pr-review--list-cancel-open)
      (if-let* ((buffer (pr-review--cached-review url)))
          (pop-to-buffer buffer)
        (pr-review--list-open-async url)))))

(defun pr-review--missing-p (oid)
  (not (eq 0 (process-file "git" nil nil nil "cat-file" "-e"
                          (concat oid "^{commit}")))))

(defun pr-review--ssh-url (host path)
  "Return a configured SSH fetch URL for HOST and repository PATH, if any."
  ;; shortcut: match literal SSH hosts; aliases can use the HTTPS credential fallback.
  (let* ((remotes (pr-review--git "remote" "-v"))
         (case-fold-search t)
         (host (regexp-quote host)))
    (when (string-match (concat "^[[:graph:]]+[[:blank:]]+"
                                "\\(\\(?:git@" host ":\\|ssh://git@" host "/\\)"
                                (regexp-quote path) "\\(?:\\.git\\)?\\)"
                                "[[:blank:]]+(fetch)$")
                        remotes)
      (match-string 1 remotes))))

(defun pr-review--url-parts (url)
  "Return the GitHub host, repository path and PR number from URL."
  (unless (and (stringp url)
               (string-match
                "\\`https://\\([[:alnum:].-]+\\)/\\([[:alnum:]_.-]+/[[:alnum:]_.-]+\\)/pull/\\([0-9]+\\)\\'"
                url))
    (user-error "Unrecognized GitHub PR URL: %s" url))
  (list (match-string 1 url) (match-string 2 url) (match-string 3 url)))

(defun pr-review--fetch-command (url number branch base head)
  "Return a Git command fetching missing BASE and HEAD, or nil if both exist."
  (let ((refs (delq nil (list (when (pr-review--missing-p base)
                               (concat "refs/heads/" branch))
                             (when (pr-review--missing-p head)
                               (format "refs/pull/%d/head" number))))))
    (when refs
      (pcase-let* ((`(,host ,path ,_) (pr-review--url-parts url))
                   (ssh-url (pr-review--ssh-url host path))
                   (target (or ssh-url (format "https://%s/%s.git" host path)))
                   (helper (unless ssh-url
                             (list "-c" (format "credential.https://%s.helper=!%s auth git-credential"
                                                host (shell-quote-argument
                                                      (or (executable-find "gh") "gh")))))))
        ;; Use the URL rather than the remote name to avoid updating tracking refs.
        (append helper (list "fetch" "--no-tags" "--no-write-fetch-head"
                             "--refmap=" "--" target)
                refs)))))

(defconst pr-review--log-command
  '("git" "--literal-pathspecs" "log" "--no-notes" "--no-show-signature"
    "--no-color" "--format=%H%x00%aI%x00%an%x00%s"))

(defun pr-review--commit-rows (output)
  "Parse formatted Git log OUTPUT into tabulated commit rows."
  (mapcar (lambda (line)
            (pcase-let ((`(,oid ,date ,author ,subject) (split-string line "\0")))
              (list oid (vector (substring oid 0 12) (pr-review--date date) author subject))))
          (split-string output "\n" t)))

(defun pr-review--commits (base head)
  "Return tabulated rows for commits reachable from HEAD but not BASE."
  (pr-review--commit-rows
   (apply #'pr-review--run (append pr-review--log-command
                                 (list "--topo-order" "--reverse" (concat base ".." head) "--")))))

(defun pr-review--set-commit-columns (&optional rows)
  "Set up commit columns, fitting the Author column to ROWS."
  (pr-review--fit-author-column rows))

(defvar-keymap pr-review-mode-map
  :parent tabulated-list-mode-map
  "n" #'next-line
  "p" #'previous-line
  "RET" #'pr-review-commit
  "g" #'pr-review-refresh
  "r" #'pr-review-range
  "a" #'pr-review-all
  "v" #'pr-review-toggle-view
  "C-c C-o" #'pr-review-visit
  "S" #'pr-review-submit)

(define-derived-mode pr-review-mode tabulated-list-mode "PR Review"
  "Browse a GitHub PR's commits and compare revisions."
  (add-hook 'kill-buffer-hook #'pr-review--cancel-reviews nil t)
  (add-hook 'change-major-mode-hook #'pr-review--cancel-reviews nil t)
  (pr-review--setup-table))

(defun pr-review--metadata-command (url)
  "Return the GitHub CLI command that reads URL's PR payload."
  (pcase-let ((`(,host ,repo ,number) (pr-review--url-parts url)))
    (list "gh" "api" (format "repos/%s/pulls/%s" repo number) "--hostname" host)))

(defun pr-review--review-args (url)
  (pcase-let* ((`(,host ,path ,number) (pr-review--url-parts url))
              (`(,owner ,repo) (split-string path "/")))
    (list "api" "graphql" "--hostname" host "--paginate"
          "-f" "query=query($owner: String!, $repo: String!, $number: Int!, $endCursor: String) {
  repository(owner: $owner, name: $repo) {
    pullRequest(number: $number) {
      latestOpinionatedReviews(first: 100, after: $endCursor) {
        nodes { state }
        pageInfo { hasNextPage endCursor }
      }
    }
  }
}"
          "-f" (concat "owner=" owner) "-f" (concat "repo=" repo)
          "-F" (concat "number=" number)
          "--jq" ".data.repository.pullRequest.latestOpinionatedReviews.nodes[].state")))

(defun pr-review--open-status (output)
  (if (null output)
      "Open · Reviews unavailable"
    (let ((states (split-string output "[\r\n]+" t)))
      (string-join (delq nil (list "Open"
                                  (when (member "APPROVED" states) "Approved")
                                  (when (member "CHANGES_REQUESTED" states) "Changes requested")))
                   " · "))))

(defun pr-review--status-label (pr)
  (cond ((eq t (alist-get 'merged pr)) "Merged")
        ((equal (alist-get 'state pr) "closed") "Closed")
        ((equal (alist-get 'state pr) "open") "Open")
        (t "Unknown")))

(defun pr-review--set-status (url status)
  "Update loading feedback and, when non-nil, STATUS in all views of URL."
  (dolist (buffer (buffer-list))
    (when (buffer-live-p buffer) ; Cancelling a lookup can kill its output buffer.
      (with-current-buffer buffer
        (when (and (equal pr-review--url url)
                   (derived-mode-p 'pr-review-mode 'pr-review-diff-mode))
          (when status
            (pr-review--cancel-reviews)
            (setq pr-review--status status))
          (pr-review--update-loading))))))

(defun pr-review--cancel-reviews ()
  (when pr-review--review-process
    (let ((process pr-review--review-process))
      (setq pr-review--review-process nil)
      (delete-process process))))

(defun pr-review--load-reviews (url)
  "Load review labels for URL without delaying display of the commits."
  (let ((origin (current-buffer))
        (output (generate-new-buffer " *pr-review labels*")))
    (condition-case nil
        (setq pr-review--review-process
              (make-process
               :name "pr-review-labels" :command (cons "gh" (pr-review--review-args url))
               :buffer output :connection-type 'pipe :noquery t
               :sentinel
               (lambda (process _event)
                 (when (memq (process-status process) '(exit signal failed))
                   (unwind-protect
                       (when (buffer-live-p origin)
                         (with-current-buffer origin
                           (when (eq process pr-review--review-process)
                             (setq pr-review--review-process nil)
                             (unless (gethash url pr-review--status-refreshes)
                               (pr-review--set-status
                                url (pr-review--open-status
                                     (when (and (eq (process-status process) 'exit)
                                                (zerop (process-exit-status process)))
                                       (with-current-buffer output (buffer-string)))))))))
                     (kill-buffer output))))))
      (file-error
       (kill-buffer output)
       (pr-review--set-status url (pr-review--open-status nil))))
    (pr-review--update-loading)))

(defun pr-review--status-refresh-label ()
  (cond ((gethash pr-review--url pr-review--status-refreshes) " [Refreshing PR status…]")
        (pr-review--review-process " [Loading PR status…]")))

(defun pr-review--invalidate-reopens (&optional url root)
  (maphash (lambda (key _snapshot)
             (when (and (or (null url) (equal url (cdr key)))
                        (or (null root) (equal root (car key))))
               (remhash key pr-review--reopen-cache)))
           pr-review--reopen-cache))

(defun pr-review--refresh-status (url)
  (unless (gethash url pr-review--status-refreshes)
    (pr-review--invalidate-reopens url)
    (puthash url t pr-review--status-refreshes)
    (pr-review--set-status url nil)
    (cl-labels ((finish (&optional status)
                  (remhash url pr-review--status-refreshes)
                  (pr-review--set-status url status)))
      (pr-review--async-command
       "pr-review-refresh" (pr-review--metadata-command url)
       (lambda (result)
         (condition-case err
             (let* ((body (pr-review--async-output result))
                    (status (pr-review--status-label (json-parse-string body :object-type 'alist))))
               (if (equal status "Open")
                   (pr-review--async-command
                    "pr-review-refresh-labels" (cons "gh" (pr-review--review-args url))
                    (lambda (labels)
                      (finish (pr-review--open-status (and (plist-get labels :success)
                                                           (plist-get labels :output))))))
                 (finish status)))
           (error (finish)
                  (message "PR status refresh failed: %s" (error-message-string err)))))))))

(defun pr-review--refresh-list ()
  (pr-review--list-cancel-open)
  (pr-review--invalidate-reopens nil default-directory)
  (pr-review--list-refresh pr-review--list-state pr-review--list-oldest-first
                           pr-review--list-cursors pr-review--list-filter t))

(defun pr-review-refresh ()
  "Refresh the current list page or PR status in the background.
In a PR review, keep the commit snapshots and inline drafts intact."
  (interactive nil pr-review-list-mode pr-review-mode pr-review-diff-mode)
  (if (derived-mode-p 'pr-review-list-mode)
      (pr-review--refresh-list)
    (unless (and (derived-mode-p 'pr-review-mode 'pr-review-diff-mode) pr-review--url)
      (user-error "Open a pull request or PR list first"))
    (pr-review--refresh-status pr-review--url)))

;;;###autoload
(defun pr-review (number)
  "Open GitHub PR NUMBER for review in the current clone."
  (interactive (list (read-number "Pull request number: ")))
  (unless (and (integerp number) (> number 0))
    (user-error "Enter a positive PR number"))
  (let ((default-directory (pr-review--root)))
    (pr-review--list-cancel-open)
    (pr-review--background
     (format "Loading PR #%d…" number)
     (list "gh" "pr" "view" (number-to-string number) "--json" "url")
     (lambda (body)
       (pr-review--list-open-async (alist-get 'url (json-parse-string body :object-type 'alist)))))))

(defvar-local pr-review--blame-source nil
  "Snapshot (PATH . REVISION); empty revision means index contents.")

(defun pr-review--blame (line-only callback)
  "Blame the current file or snapshot, passing output to CALLBACK.
With LINE-ONLY, request porcelain output for the current line."
  (unless (or pr-review--blame-source buffer-file-name)
    (user-error "Visit a reviewed file or a local Git file first"))
  (let* ((default-directory (if pr-review--blame-source default-directory
                              (file-name-directory buffer-file-name)))
         (default-directory (pr-review--root))
         (path (or (car pr-review--blame-source) (file-relative-name buffer-file-name)))
         (revision (cdr pr-review--blame-source))
         (input (if revision (string-empty-p revision)
                  (or (buffer-modified-p) (not (verify-visited-file-modtime (current-buffer)))))))
    (when (and pr-review--blame-source (not revision))
      (user-error "No commit history for this snapshot"))
    (save-restriction
      (widen)
      (when (and line-only (= (line-beginning-position) (point-max)))
        (user-error "No file line at point"))
      (pr-review--list-cancel-open)
      (pr-review--background
       "Loading line history…"
       (append '("git" "blame")
               (when line-only (list "--porcelain" "-L" (format "%d,+1" (line-number-at-pos))))
               (cond (input '("--contents" "-")) (revision (list revision)))
               (list "--" path))
       callback input))))

(declare-function magit-blame-addition "magit-blame" (args))

;;;###autoload
(defun pr-review-blame ()
  "Show inline Magit blame when available, otherwise use Git output."
  (interactive)
  (let ((revision (cdr pr-review--blame-source)))
    ;; Magit blames disk for the index, which can differ from our snapshot.
    (if (and (if pr-review--blame-source (and revision (not (string-empty-p revision)))
               (and buffer-file-name (not (buffer-modified-p))
                    (verify-visited-file-modtime (current-buffer))))
             (require 'magit-blame nil t))
        (progn
          (when revision
            (setq-local magit-buffer-file-name (expand-file-name (concat "./" (car pr-review--blame-source)))
                        magit-buffer-revision revision))
          (call-interactively #'magit-blame-addition))
      (pr-review--plain-blame))))

(defun pr-review--plain-blame ()
  "Display Git blame output at the corresponding source line."
  (let ((line (line-number-at-pos nil t)) (name (buffer-name)))
    (pr-review--blame
     nil (lambda (output)
           (pop-to-buffer (get-buffer-create (format "*Blame: %s*" name)))
           (let ((inhibit-read-only t))
             (erase-buffer)
             (insert output))
           (special-mode)
           (setq truncate-lines t)
           (goto-char (point-min))
           (forward-line (1- line))))))

;;;###autoload
(defun pr-review-at-point ()
  "Open the GitHub PR associated with the commit that last changed this line.
Uncommitted lines have no PR.  Prompt if GitHub reports multiple PRs."
  (interactive)
  (pr-review--blame
   t
   (lambda (blame)
     (unless (string-match "\\`\\([[:xdigit:]]+\\) " blame)
       (user-error "Git did not identify a commit for this line"))
     (let ((commit (match-string 1 blame)))
       (when (string-match-p "\\`0+\\'" commit)
         (user-error "This line has uncommitted changes"))
       (pr-review--pr-for-commit commit #'pr-review--list-open-async)))))

(defun pr-review--pr-for-commit (commit callback)
  "Pass the PR URL for COMMIT to CALLBACK, prompting for multiple PRs."
  (pr-review--list-repository
   (pcase-lambda (`(,host ,owner ,repo))
     (pr-review--background
      "Loading pull requests…"
      (list "gh" "api" "--hostname" host "--paginate"
            (format "repos/%s/%s/commits/%s/pulls" owner repo commit) "--jq" ".[].html_url")
      (lambda (body)
        (let ((urls (delete-dups (split-string body))))
          (unless urls (user-error "GitHub found no PR for commit %s" commit))
          (funcall callback (if (cdr urls)
                                (completing-read "Pull request for this commit: " urls nil t)
                              (car urls)))))))))

(defvar-local pr-review--change-rows nil)
(defvar-local pr-review--change-filter 'all)

(defun pr-review--short-path (path width)
  "Fit PATH in WIDTH columns, retaining the nearest complete directories."
  (let* ((file (file-name-nondirectory path))
         (dir (or (file-name-directory path) ""))
         (prefix "")
         (ellipsis (pr-review--symbol "…" "~")))
    (while (and (not (string-empty-p dir))
                (> (string-width (concat dir file)) width))
      (setq prefix (concat ellipsis "/") dir (substring dir (1+ (string-search "/" dir)))))
    (when (> (string-width (concat prefix dir file)) width) (setq prefix ""))
    (propertize (concat (propertize (concat prefix dir) 'face 'pr-review-directory)
                        (propertize (truncate-string-to-width file (max 1 width) nil nil ellipsis)
                                    'face 'bold))
                'help-echo path)))

(defun pr-review--print-change (id columns)
  "Keep one logical line per ID; group titles are display-only."
  (let* ((start (point)) (state (car id)) (code (aref columns 1))
         (face (pcase code ("A" 'success) ("D" 'error) ("?" 'font-lock-constant-face)
                      ((or "M" "T") 'warning) (_ 'error))))
    (insert "  ")
    (when pr-review-plain-text-mode (insert (aref columns 0) "  "))
    (insert (propertize (format "%-5s" code) 'face face)
            (if pr-review-plain-text-mode (aref columns 2)
              (pr-review--short-path (aref columns 2) (- (or pr-review--table-width (pr-review--body-width)) 8)))
            "\n")
    (add-text-properties start (point) `(tabulated-list-id ,id tabulated-list-entry ,columns wrap-prefix "       "))
    (unless (or pr-review-plain-text-mode
                (and (> start (point-min)) (eq state (car (tabulated-list-get-id (1- start))))))
      (let ((heading (make-overlay start (1+ start)))
            (count (cl-count state tabulated-list-entries :key #'caar)))
        (overlay-put heading 'evaporate t)
        (overlay-put heading 'before-string
                     (propertize (format "  %s (%d)\n" (capitalize (symbol-name state)) count)
                                 'face 'pr-review-header))))))

(defvar-keymap pr-review-changes-mode-map
  :parent tabulated-list-mode-map
  "n" #'next-line
  "p" #'previous-line
  "RET" #'pr-review-open-change
  "a" #'pr-review-all-changes
  "s" #'pr-review-stage-file
  "u" #'pr-review-unstage-file
  "f" #'pr-review-changes-filter
  "g" #'pr-review-changes
  "q" #'quit-window)

(define-derived-mode pr-review-changes-mode tabulated-list-mode "Local Changes"
  "Browse staged, unstaged and untracked files."
  (setq tabulated-list-format [("Type" 4 nil) ("File" 0 nil)]
        tabulated-list-printer #'pr-review--print-change)
  (pr-review--setup-table))

(defun pr-review--change-rows (status)
  "Parse porcelain v1 STATUS with NUL delimiters and rename detection off."
  (let (rows)
    (dolist (entry (split-string status "\0" t))
      (let* ((path (substring entry 3))
             (name (if (string-match-p "[[:cntrl:]]" path)
                       (let ((print-escape-newlines t) (print-escape-control-characters t))
                         (prin1-to-string path))
                     path)))
        (cl-flet ((add (state code face)
                    (push (list (cons state path)
                                (vector (propertize (symbol-name state) 'face face) code name)) rows)))
          (cond
           ((string-prefix-p "??" entry) (add 'untracked "?" 'pr-review-draft))
           ((member (substring entry 0 2) '("DD" "AU" "UD" "UA" "DU" "AA" "UU"))
            (add 'unstaged (substring entry 0 2) 'pr-review-closed))
           (t
            (unless (= (aref entry 0) ?\s) (add 'staged (substring entry 0 1) 'pr-review-open))
            (unless (= (aref entry 1) ?\s) (add 'unstaged (substring entry 1 2) 'pr-review-changes)))))))
    (setq rows (nreverse rows))
    (cl-loop for state in '(staged unstaged untracked)
             append (seq-filter (lambda (row) (eq state (caar row))) rows))))

(defun pr-review--change-count ()
  (format " [%s: %d]" pr-review--change-filter (length tabulated-list-entries)))

(defun pr-review-changes-filter (state)
  "Show cached local changes matching STATE, or all."
  (interactive (list (intern (completing-read "Show: " '("all" "staged" "unstaged" "untracked") nil t))))
  (unless (derived-mode-p 'pr-review-changes-mode) (user-error "Open local changes first"))
  (setq pr-review--change-filter state
        tabulated-list-entries (if (eq state 'all) pr-review--change-rows
                                 (seq-filter (lambda (row) (eq state (caar row))) pr-review--change-rows))
        mode-line-process '(:eval (unless (pr-review--context-tab-p) (pr-review--change-count))))
  (tabulated-list-print t))

;;;###autoload
(defun pr-review-changes ()
  "List local changes, keeping index and working tree edits separate."
  (interactive)
  (let ((default-directory (pr-review--root)))
    (pr-review--refresh-changes (unless (derived-mode-p 'pr-review-changes-mode)
                                  (format "*Local Changes: %s*" default-directory)))))

(defun pr-review--refresh-changes (&optional name)
  "Refresh the current list in place, or open NAME after Git returns."
  (let ((root default-directory))
    (pr-review--background
     "Loading changes…"
     '("git" "--no-optional-locks" "status" "--porcelain=v1" "-z" "--no-renames" "-uall")
     (lambda (status)
       (when name
         (pop-to-buffer (get-buffer-create name))
         (unless (derived-mode-p 'pr-review-changes-mode) (pr-review-changes-mode)))
       (let ((id (tabulated-list-get-id)) (line (line-number-at-pos)))
         (setq default-directory root pr-review--change-rows (pr-review--change-rows status))
         (pr-review-changes-filter pr-review--change-filter)
         ;; A state transition changes the row ID.  Follow the file if visible.
         (when (and id (not (equal id (tabulated-list-get-id))))
           (goto-char (point-min))
           (forward-line (or (cl-position (cdr id) tabulated-list-entries :key #'cdar :test #'equal)
                             (max 0 (1- (min line (length tabulated-list-entries))))))))))))

(defun pr-review-stage-file ()
  "Stage unstaged and untracked files in the region or on the current row."
  (interactive nil pr-review-changes-mode)
  (pr-review--update-index t))

(defun pr-review-unstage-file ()
  "Unstage staged files in the region or on the current row, keeping edits."
  (interactive nil pr-review-changes-mode)
  (pr-review--update-index nil))

(defun pr-review--update-index (stage)
  "Stage eligible selected rows if STAGE is non-nil, otherwise unstage them."
  (unless (derived-mode-p 'pr-review-changes-mode) (user-error "Open local changes first"))
  (let* ((selected (use-region-p))
         (end (if selected (region-end) (line-end-position)))
         paths)
    (save-excursion
      (when selected (goto-char (region-beginning)))
      (beginning-of-line)
      (while (< (point) end)
        (pcase-let ((`(,state . ,path) (tabulated-list-get-id)))
          (when (if stage (memq state '(unstaged untracked)) (eq state 'staged))
            (when (and (file-directory-p path) (not (file-symlink-p path)))
              (user-error "Refusing to update a directory recursively: %s" path))
            (push path paths)))
        (forward-line 1)))
    (unless paths
      (user-error (if stage "Select an unstaged or untracked row" "Select a staged row to unstage")))
    (pr-review--background
     (if stage "Staging…" "Unstaging…")
     (append '("git" "--literal-pathspecs") (if stage '("add") '("reset" "-q"))
             (cons "--" (nreverse paths)))
     (lambda (_) (pr-review--refresh-changes)))
    (when selected (deactivate-mark))
    (when pr-review--job (process-put pr-review--job 'pr-review-index-write t))))

(defun pr-review-open-change ()
  "Show only the selected file's staged, unstaged or untracked patch."
  (interactive nil pr-review-changes-mode)
  (let ((id (or (tabulated-list-get-id) (user-error "No file on this row"))))
    (pr-review--local-patches (list id) (car id))))

(defun pr-review-all-changes ()
  "Review all files in the current local changes filter in one diff."
  (interactive nil pr-review-changes-mode)
  (unless (and (derived-mode-p 'pr-review-changes-mode) tabulated-list-entries)
    (user-error "No local changes listed"))
  (pr-review--local-patches (mapcar #'car tabulated-list-entries) pr-review--change-filter))

(defun pr-review--local-patches (ids filter)
  "Batch tracked paths in IDS by state and show one patch for FILTER."
  (let (batches)
    (dolist (state '(staged unstaged untracked))
      (let ((paths (mapcar #'cdr (seq-filter (lambda (id) (eq (car id) state)) ids))))
        ;; Bound command-line size.  Git's no-index form takes one path pair.
        (dolist (group (seq-partition paths (if (eq state 'untracked) 1 128)))
          (push (cons state
                      (pcase state
                        ('staged (append '("--cached" "--no-renames" "--") group))
                        ('unstaged (cons "--" group))
                        ('untracked (list "--no-index" "--" null-device
                                          (if (equal (car group) "-") "./-" (car group))))))
                batches))))
    (pr-review--show-patches
     "diff" (nreverse batches)
     (lambda ()
       (pr-review-local-diff-mode)
       (setq mode-line-process (format " [%s]" filter))
       ;; A partially staged file has two distinct jump targets.
       (when (eq filter 'all)
         (dolist (entry pr-review--diff-files)
           (let* ((pos (cdr entry))
                  (label (format "[%s] " (get-text-property pos 'pr-review-state))))
             (setcar entry (concat label (car entry))))))))))

(defvar-local pr-review--history-path nil)
(defvar-local pr-review--history-tip nil)
(defvar-local pr-review--branch nil)
(defvar-local pr-review--history-more nil) ; Offset of the next page.
(defvar-local pr-review--history-filter nil)
(defconst pr-review--history-page-size 200)

(defvar-keymap pr-review-history-mode-map
  :parent tabulated-list-mode-map
  "n" #'next-line
  "p" #'previous-line
  "C-c n" #'pr-review-history-next-page
  "RET" #'pr-review-history-commit
  "C-c C-o" #'pr-review-visit
  "q" #'quit-window)

(keymap-set pr-review-history-mode-map "r" #'pr-review-range)

(define-derived-mode pr-review-history-mode tabulated-list-mode "Git History"
  "Browse a local Git history snapshot."
  (pr-review--setup-table))

;;;###autoload
(defun pr-review-dired-history ()
  "List commits affecting the Dired entry at point, starting at HEAD.
A directory includes all paths beneath it.  Use the current path only,
without following it across renames.  Press RET to see a commit's patch."
  (interactive nil dired-mode)
  (unless (derived-mode-p 'dired-mode)
    (user-error "Run this command in Dired"))
  (let* ((file (dired-get-filename))
         (directory (and (not (file-symlink-p file)) (file-directory-p file)))
         (default-directory (if directory (file-name-as-directory file)
                              (file-name-directory file)))
         (root (pr-review--root))
         (path (file-relative-name
                (concat (file-truename default-directory)
                        (unless directory (file-name-nondirectory file)))
                root))
         (default-directory root)
         (tip (string-trim (pr-review--git "rev-parse" "--verify" "HEAD"))))
    (pr-review--history-page path tip 0 file)))

(defvar-keymap pr-review-branch-mode-map
  :parent pr-review-history-mode-map
  "g" #'pr-review-branch-commits
  "f" #'pr-review-branch-filter)

(define-derived-mode pr-review-branch-mode pr-review-history-mode "Branch History"
  "Browse the current branch's commits, newest first.")

;;;###autoload
(defun pr-review-branch-commits ()
  "List commits reachable from HEAD, preserving the current branch filter."
  (interactive)
  (let ((default-directory (pr-review--root)))
    (pr-review--history-page nil (string-trim (pr-review--git "rev-parse" "--verify" "HEAD"))
                             0 default-directory pr-review--history-filter
                             (string-trim (pr-review--git "rev-parse" "--abbrev-ref" "HEAD")))))

(defun pr-review-branch-filter (field &optional text)
  "Filter the current history snapshot by author or title substring."
  (interactive
   (let ((field (intern (completing-read "Filter by: " '("author" "title" "clear") nil t nil nil "title"))))
     (list field (unless (eq field 'clear) (read-string "Substring (blank clears): ")))))
  (unless (derived-mode-p 'pr-review-branch-mode) (user-error "Open branch history first"))
  (pr-review--history-page nil pr-review--history-tip 0 default-directory
                           (when (and text (not (string-blank-p text))) (cons field text))))

(defun pr-review-history-next-page ()
  "Append the next page of commits from the same history snapshot."
  (interactive nil pr-review-history-mode)
  (unless pr-review--history-more (user-error "No more history"))
  (pr-review--history-page pr-review--history-path pr-review--history-tip
                           pr-review--history-more nil pr-review--history-filter))

(defun pr-review--history-page (path tip offset &optional file filter branch)
  "Load PATH or branch history at TIP, opening FILE's table or appending at OFFSET."
  (let ((root default-directory) (limit pr-review--history-page-size))
    (pr-review--background
     (if file "Loading history…" "Loading more commits…")
     (append pr-review--log-command '("--topo-order")
             (when path '("--full-history" "--simplify-merges" "--no-follow"))
             (when filter
               (list "-i" "--fixed-strings"
                     (concat (if (eq (car filter) 'author) "--author=" "--grep=") (cdr filter))))
             (list (format "--max-count=%d" (1+ limit)) (format "--skip=%d" offset) tip "--")
             (when path (list path)))
     (lambda (body)
       (let* ((rows (pr-review--commit-rows body))
              (more (and (> (length rows) limit) (+ offset limit)))
              (page (seq-take rows limit)))
         ;; Git also searches message bodies and email addresses.
         (when filter
           (let ((case-fold-search t) (pattern (regexp-quote (cdr filter)))
                 (column (if (eq (car filter) 'author) 2 3)))
             (setq page (seq-filter (lambda (row) (string-match-p pattern (aref (cadr row) column))) page))))
         (if (and (null page) more)
             (pr-review--history-page path tip more file filter branch)
           (when file
             (when (and path (null page)) (user-error "No committed changes for %s" file))
             (pop-to-buffer (get-buffer-create
                             (format (if path "*Git History: %s*" "*Branch History: %s*") file)))
             (cond (path (pr-review-history-mode))
                   ((derived-mode-p 'pr-review-branch-mode) (setq tabulated-list-entries nil))
                   (t (pr-review-branch-mode)))
             (unless (equal tip pr-review--history-tip) (setq pr-review--marks nil))
             (when branch (setq pr-review--branch branch))
             (setq default-directory root pr-review--history-path path pr-review--history-tip tip
                   pr-review--history-filter filter))
           (pr-review--display-history-page page more file)))))))

(defun pr-review--display-history-page (page more initial)
  "Append PAGE, saving the next offset MORE.  Redraw on INITIAL load."
  (let ((old-format tabulated-list-format))
    (setq pr-review--history-more more
          mode-line-process '((:eval (pr-review--selection-count))
                              (:eval (pr-review--marked-count))
                              (:eval (unless (pr-review--context-tab-p)
                                       (concat " " (pr-review--history-title) (pr-review--history-filter-text))))
                              (pr-review--history-more " [C-c n: more]"))
          tabulated-list-entries (nconc tabulated-list-entries page))
    (pr-review--set-commit-columns tabulated-list-entries)
    (if (or initial (not (equal old-format tabulated-list-format)))
        (tabulated-list-print (not initial))
      (save-excursion
        (goto-char (point-max))
        (dolist (row page) (apply tabulated-list-printer row))))))

(defvar-keymap pr-review-history-diff-mode-map
  :parent diff-mode-map
  "C-c C-o" #'pr-review-visit)

(keymap-set pr-review-history-diff-mode-map "C-c C-j" #'pr-review-visit-change)

(defvar-keymap pr-review--history-view-mode-map
  :parent view-mode-map
  "?" #'pr-review-help
  "\\" #'pr-review-plain-text-mode)

(define-derived-mode pr-review-history-diff-mode diff-mode "Git History Diff"
  "Read the unified patch for local commit history."
  (pr-review--setup-diff)
  (push (cons 'view-mode pr-review--history-view-mode-map)
        minor-mode-overriding-map-alist)
  (view-mode 1))

(defun pr-review--history-patch (commit &optional first)
  "Show COMMIT or the inclusive range FIRST to COMMIT, respecting the history path."
  (let* ((parent (when first
                   (cadr (split-string (pr-review--git "rev-list" "--parents" "-n" "1" first)))))
         (args (if first
                   (list (or parent (string-trim (pr-review--git "hash-object" "-t" "tree" "--stdin")))
                         commit)
                 (list "-m" "--format=medium" "--no-notes" "--no-show-signature" commit))))
    (pr-review--show-patch
     (if first "diff" "show") (append args '("--") (when pr-review--history-path (list pr-review--history-path)))
     (lambda ()
       (pr-review-history-diff-mode)
       (setq pr-review--diff-commit commit
             pr-review--diff-range (when (and first (not (equal first commit)))
                                     (cons parent commit)))))))

(defun pr-review-history-commit ()
  "Show the selected commit's patch, limited to the path in Dired history."
  (interactive nil pr-review-history-mode)
  (let ((oid (or (tabulated-list-get-id) (user-error "No commit on this row"))))
    (pr-review--history-patch oid)))

(defun pr-review--pr-revisions (url pr)
  "Return (BASE HEAD BASE-REF NUMBER) from the GitHub payload PR at URL."
  (pcase-let* ((`(,_host ,_repo ,id) (pr-review--url-parts url))
               (number (string-to-number id))
               (base-ref (alist-get 'base pr))
               (base (alist-get 'sha base-ref))
               (head (alist-get 'sha (alist-get 'head pr))))
    (dolist (oid (list base head))
      (unless (and (stringp oid) (string-match-p "\\`[0-9a-f]\\{40\\}\\'" oid))
        (user-error "GitHub did not return both commit IDs for PR #%d" number)))
    (list base head (alist-get 'ref base-ref) number)))

(defvar-local pr-review--title nil)

(defun pr-review--draft-count (&optional count)
  (let ((n (or count (length (car pr-review--drafts)))))
    (if (zerop n) ""
      (propertize (format " · %d draft%s" n (if (= n 1) "" "s")) 'face 'warning))))

(defun pr-review--update-marks (ids mark)
  (unless pr-review--marks (setq pr-review--marks (make-hash-table :test #'equal)))
  (dolist (id ids)
    (if mark (puthash id t pr-review--marks) (remhash id pr-review--marks)))
  (tabulated-list-print t)
  (force-mode-line-update))

(defun pr-review-mark ()
  "Mark this commit and advance one row."
  (interactive nil pr-review-mode pr-review-history-mode)
  (pr-review--update-marks (list (or (tabulated-list-get-id) (user-error "No commit here"))) t)
  (forward-line 1))

(defun pr-review-unmark ()
  "Unmark this commit and advance one row."
  (interactive nil pr-review-mode pr-review-history-mode)
  (pr-review--update-marks (list (or (tabulated-list-get-id) (user-error "No commit here"))) nil)
  (forward-line 1))

(defun pr-review-mark-all ()
  "Mark all loaded, visible commits, retaining hidden marks."
  (interactive nil pr-review-mode pr-review-history-mode)
  (pr-review--update-marks (mapcar #'car tabulated-list-entries) t))

(defun pr-review-unmark-all ()
  "Clear all marks, including hidden ones."
  (interactive nil pr-review-mode pr-review-history-mode)
  (setq pr-review--marks nil)
  (tabulated-list-print t)
  (force-mode-line-update))

(defun pr-review--marked-count ()
  (when-let* ((marks pr-review--marks) (n (hash-table-count marks)) ((> n 0)))
    (let ((hidden (- n (cl-count-if (lambda (row) (gethash (car row) marks)) tabulated-list-entries))))
      (concat (format " %d marked" n)
              (when (> hidden 0)
                (propertize (format " (%d hidden)" hidden) 'face 'pr-review-hidden-marks))))))

(defun pr-review--selection-count ()
  "Show the number of selected commit rows, including partial endpoints."
  (when (use-region-p)
    (let ((n (count-lines (region-beginning) (region-end))))
      (propertize (format " %d commit%s selected" n (if (= n 1) "" "s"))
                  'face 'mode-line-emphasis))))

(defconst pr-review--context-tab '(:eval (pr-review--context-line)))

(defun pr-review--context-tab-p ()
  (and (not pr-review-plain-text-mode) (equal tab-line-format pr-review--context-tab)))

(defun pr-review--history-title ()
  (or pr-review--history-path pr-review--branch "HEAD"))

(defun pr-review--history-filter-text ()
  (when pr-review--history-filter
    (propertize (format " [%s: %s]" (car pr-review--history-filter) (cdr pr-review--history-filter))
                'face 'pr-review-filter)))

(defun pr-review--fit-status (width)
  "Fit complete status labels in WIDTH, prioritizing change requests."
  (let* ((labels (split-string (or pr-review--status "") " · " t))
         (critical (member "Changes requested" labels))
         (ordered (if (and critical (member "Approved" labels))
                      (append (remove "Approved" labels) '("Approved")) labels))
         result)
    (while (and ordered (not result))
      (let* ((text (string-join ordered " · "))
             (icons (pr-review--status-text text t)))
        (cond ((<= (string-width icons) width) (setq result icons))
              ((<= (string-width text) width) (setq result (pr-review--status-text text)))
              (t (setq ordered (if (and critical (= (length ordered) 2))
                                   '("Changes requested") (butlast ordered)))))))
    (or result "")))

(defun pr-review--progress (&optional width)
  "Return local progress for the PR and its whole diff."
  (when (and pr-review--reviewed (car pr-review--reviewed)
             (or pr-review--whole-diff (derived-mode-p 'pr-review-mode)))
    (let* ((done (hash-table-count (cdr pr-review--reviewed)))
           (total (car pr-review--reviewed))
           (percent (/ (* 100 done) (max 1 total)))
           (filled (min 8 (/ (* 8 done) (max 1 total))))
           (count (format "  Reviewed %d/%d" done total))
           (bar (concat (propertize (make-string filled (aref (pr-review--symbol "█" "#") 0)) 'face 'pr-review-progress)
                        (make-string (- 8 filled) (aref (pr-review--symbol "░" "-") 0))))
           (full (format "%s %s %d%%" count bar percent)))
      (let ((label (if (and width (> (string-width full) width)) count full)))
        (add-face-text-property 0 (length label) 'font-lock-constant-face t label)
        label))))

(defun pr-review--progress-format (&optional width)
  "Escape the percentage for tab, header and mode line display."
  (when-let* ((progress (pr-review--progress width)))
    (string-replace "%" "%%" progress)))

(defun pr-review--review-heading ()
  (unless pr-review--whole-diff (user-error "Open the whole PR in unified view with a"))
  (or (get-text-property (max (point-min) (min (point) (1- (point-max)))) 'pr-review-summary)
      (user-error "Move to a file in the patch")))

(defun pr-review-toggle-reviewed ()
  "Toggle local review progress for this file and optionally collapse it."
  (interactive nil pr-review-diff-mode)
  (let* ((heading (pr-review--review-heading)) (path (overlay-get heading 'path))
         (files (cdr pr-review--reviewed)))
    (if (gethash path files) (remhash path files) (puthash path t files))
    (if (and pr-review-auto-collapse-reviewed (gethash path files)
             (not (outline-invisible-p (overlay-end heading))))
        (progn (goto-char (overlay-start heading)) (pr-review-toggle-fold))
      (pr-review--refresh-heading heading (pr-review--body-width)))
    (force-mode-line-update t)
    (message "%s" (pr-review--progress))))

(defun pr-review--move-unreviewed (backward)
  (let* ((current (pr-review--review-heading))
         (order (if backward (reverse pr-review--summaries) pr-review--summaries))
         (target (seq-find (lambda (heading)
                             (and (<= (point-min) (overlay-start heading) (1- (point-max)))
                                  (not (gethash (overlay-get heading 'path) (cdr pr-review--reviewed)))))
                           (cdr (memq current order)))))
    (unless target (user-error "No %s unreviewed file" (if backward "previous" "next")))
    (goto-char (overlay-start target))))

(defun pr-review-next-unreviewed ()
  "Go to the next unreviewed file heading."
  (interactive nil pr-review-diff-mode)
  (pr-review--move-unreviewed nil))

(defun pr-review-previous-unreviewed ()
  "Go to the previous unreviewed file heading."
  (interactive nil pr-review-diff-mode)
  (pr-review--move-unreviewed t))

(defun pr-review--context-line ()
  "Fit the current review context above the table or patch."
  (unless pr-review-plain-text-mode
    (let ((room (max 1 (- (pr-review--columns nil 'tab-line) 2))) title detail)
      (cond
       ((derived-mode-p 'pr-review-list-mode)
        (setq title (concat "Pull Requests  " (string-join (cdr pr-review--list-repo) "/"))
              detail (concat (nth 2 pr-review--list-details) (nth 1 pr-review--list-details))))
       ((derived-mode-p 'pr-review-changes-mode)
        (setq title (concat "Changes  " (file-name-nondirectory (directory-file-name default-directory)))
              detail (pr-review--change-count)))
       ((derived-mode-p 'pr-review-local-diff-mode)
        (let ((n (length pr-review--summaries)))
          (setq title (concat "Local Changes · " (file-name-nondirectory (directory-file-name default-directory)))
                detail (format "  %d file%s" n (if (= n 1) "" "s")))))
       ((derived-mode-p 'pr-review-history-mode)
        (setq title (pr-review--history-title) detail (pr-review--history-filter-text)))
       (t
        (setq title (or pr-review--title "PR Review"))
        (let* ((number (car (split-string title " ")))
               (space (- room (string-width number) 2))
               (status (pr-review--fit-status (- space 9))))
          (when (string-empty-p status) (setq status (pr-review--fit-status space)))
          (setq detail (unless (string-empty-p status) (concat "  " status)))
          (when-let* ((progress (pr-review--progress-format (- space (string-width status))))
                      ((<= (+ (string-width progress) (string-width status)) space)))
            (setq detail (concat progress detail)))
          (when (and detail (= (string-width status) space)) (setq title number)))))
      (setq detail (copy-sequence (or detail "")))
      (unless (derived-mode-p 'pr-review-mode 'pr-review-diff-mode)
        (setq detail (truncate-string-to-width detail (max 0 (- room 5)) nil nil "…")))
      (setq title (truncate-string-to-width title (max 1 (- room (string-width detail))) nil nil "…"))
      (add-face-text-property 0 (length detail) 'pr-review-header-meta t detail)
      (concat " " (propertize (string-replace "%" "%%" title) 'face 'pr-review-header)
              (make-string (max 0 (- room (string-width title) (string-width detail))) ?\s)
              detail))))

(defun pr-review--hints ()
  (when (and pr-review-show-shortcuts (not pr-review-plain-text-mode))
    (let ((hints (pcase major-mode
                   ('pr-review-list-mode "RET Open   f Filter   c State")
                   ('pr-review-changes-mode "RET Diff   s Stage   u Unstage")
                   ('pr-review-mode "m Mark   r Review   a All   S Submit")
                   ('pr-review-branch-mode "m Mark   r Review   f Filter")
                   ('pr-review-history-mode "m Mark   r Review   C-c n More")
                   ('pr-review-diff-mode (if pr-review--whole-diff "C-c C-c Draft   S Submit" "TAB Fold   ]c Next"))
                   (_ "TAB Fold   ]c Next   C-c C-p File"))))
      (concat (when (> (pr-review--columns nil 'mode-line) 72) (concat " " hints "  ")) " ? Help  "))))

(defun pr-review--setup-context ()
  (setq-local hl-line-face 'pr-review-current-row)
  (hl-line-mode 1)
  (add-hook 'text-scale-mode-hook #'pr-review--reflow nil t)
  (add-hook 'window-configuration-change-hook #'pr-review--reflow nil t)
  ;; Leave existing tab bars and custom mode lines intact.
  (when (and (derived-mode-p 'tabulated-list-mode 'pr-review-diff-mode 'pr-review-local-diff-mode)
             (not tab-line-format))
    (setq-local tab-line-format pr-review--context-tab))
  (when mode-line-format
    (setq-local mode-line-format (list "" '(:eval (pr-review--hints)) mode-line-format))))

(defun pr-review--review-context ()
  "Show secondary feedback, restoring PR context when tabs are unavailable."
  (let* ((n (length tabulated-list-entries))
         (selected (pr-review--selection-count))
         (details (concat selected (pr-review--marked-count) (pr-review--draft-count)
                          (when pr-review--side-by-side " · Ediff")
                          (unless (pr-review--context-tab-p) (pr-review--progress-format))))
         (room (- (pr-review--columns nil 'mode-line) (string-width details) 20))
         (count (unless (or selected (< room 24))
                  (format " · %d commit%s" n (if (= n 1) "" "s")))))
    (concat (unless (pr-review--context-tab-p)
              (let* ((status (pr-review--fit-status (max 19 (- (pr-review--columns nil 'mode-line) 16))))
                     (title (truncate-string-to-width (or pr-review--title "")
                                                      (max 12 (- room (string-width status))) nil nil "…")))
                (concat " " (propertize (string-replace "%" "%%" title)
                                        'face 'pr-review-header 'help-echo pr-review--title)
                        "  " status)))
            details count)))

(defun pr-review--render (url root pr base head number)
  "Fill and return the review buffer for URL."
  (let ((default-directory root)
        (merge-base (string-trim (pr-review--git "merge-base" base head)))
        (commits (pr-review--commits base head))
        (status (pr-review--status-label pr))
        (buffer (get-buffer-create (pr-review--review-buffer-name url))))
    (with-current-buffer buffer
      (let ((side-by-side pr-review--side-by-side)
            (reviewed pr-review--reviewed)
            (drafts pr-review--drafts))
        (unless (and (equal pr-review--head head) (equal pr-review--base merge-base))
          (when (car drafts)
            (unless (yes-or-no-p "PR diff changed. Discard its inline drafts? ")
              (user-error "Kept the previous PR view and its drafts"))
            (pr-review--clear-drafts))
          (setq drafts nil reviewed nil))
        (pr-review-mode)
        (setq default-directory root
              pr-review--url url
              pr-review--base merge-base
              pr-review--head head
              pr-review--status status
              pr-review--drafts (or drafts (list nil))
              pr-review--reviewed (or reviewed (cons nil (make-hash-table :test #'equal)))
              pr-review--side-by-side side-by-side
              tabulated-list-entries commits
              pr-review--title (format "#%d %s" number (alist-get 'title pr))
              mode-line-process '(:eval (pr-review--review-context)))
        (pr-review--set-commit-columns commits)
        (tabulated-list-print t)
        (when (and (equal status "Open") (not (gethash url pr-review--status-refreshes)))
          (pr-review--load-reviews url))))
    (puthash (cons root url)
             (list base head number (seq-filter (lambda (field) (memq (car field) '(title state merged))) pr))
             pr-review--reopen-cache)
    buffer))

(defun pr-review--list-open-request-active-p (request)
  "Return non-nil while REQUEST is the list's current open request."
  (let ((origin (pr-review--list-open-request-origin request)))
    (and (buffer-live-p origin)
         (eq request (buffer-local-value 'pr-review--list-open-request origin)))))

(defun pr-review--list-cancel-open ()
  "Cancel a pending PR open request in the current list buffer."
  (let ((request pr-review--list-open-request))
    (when request
      (setq pr-review--list-open-request nil)
      (let ((process (pr-review--list-open-request-process request)))
        (when (process-live-p process)
          (delete-process process)))
      (pr-review--update-loading))))

(defun pr-review--list-open-fail (request diagnostic)
  "Stop waiting for REQUEST and report DIAGNOSTIC."
  (when (pr-review--list-open-request-active-p request)
    (with-current-buffer (pr-review--list-open-request-origin request)
      (setq pr-review--list-open-request nil)
      (pr-review--update-loading))
    (message "Could not open PR #%d: %s"
             (pr-review--list-open-request-number request)
             (if (string-empty-p (or diagnostic "")) "request failed" diagnostic))))

(defun pr-review--list-open-show (request url pr base head number)
  "Render REQUEST's PR and stop waiting for it."
  (when (pr-review--list-open-request-active-p request)
    (condition-case err
        (let ((buffer (pr-review--render
                       url (pr-review--list-open-request-root request)
                       pr base head number)))
          (when (pr-review--list-open-request-active-p request)
            (with-current-buffer (pr-review--list-open-request-origin request)
              (setq pr-review--list-open-request nil)
              (pr-review--update-loading))
            (pop-to-buffer buffer)))
      (quit (pr-review--list-open-fail request "cancelled"))
      (error (pr-review--list-open-fail request (error-message-string err))))))

(defun pr-review--list-open-run (request stage name command callback)
  "Run COMMAND asynchronously for REQUEST at STAGE, then call CALLBACK."
  (when (pr-review--list-open-request-active-p request)
    (setf (pr-review--list-open-request-stage request) stage)
    (let ((default-directory (pr-review--list-open-request-root request))
          (process
           (pr-review--async-command
            name command
            (lambda (result)
              (when (pr-review--list-open-request-active-p request)
                (setf (pr-review--list-open-request-process request) nil)
                (let ((default-directory (pr-review--list-open-request-root request)))
                  (condition-case err
                      (funcall callback result)
                    (error
                     (pr-review--list-open-fail request (error-message-string err))))))))))
      (when (and (pr-review--list-open-request-active-p request)
                 (eq (pr-review--list-open-request-stage request) stage))
        (setf (pr-review--list-open-request-process request) process)))))

(defun pr-review--list-open-fetch (request url number branch base head pr)
  "Fetch REQUEST's missing commits, then show its PR."
  (condition-case err
      (if-let* ((command (pr-review--fetch-command url number branch base head)))
          (pr-review--list-open-run
           request 'fetch "pr-review-fetch" (cons "git" command)
           (lambda (result)
             (if (not (plist-get result :success))
                 (let ((diagnostic (plist-get result :diagnostic)))
                   (pr-review--list-open-fail
                    request (if (string-empty-p (or diagnostic ""))
                                "Git fetch failed" diagnostic)))
               (if (or (pr-review--missing-p base) (pr-review--missing-p head))
                   (pr-review--list-open-fail
                    request "PR revisions unavailable; try reopening the PR")
                 (pr-review--list-open-show request url pr base head number)))))
        (pr-review--list-open-show request url pr base head number))
    (error (pr-review--list-open-fail request (error-message-string err)))))

(defun pr-review--list-open-metadata (request url)
  "Read fresh metadata for REQUEST, then fetch or show its PR."
  (condition-case err
      (pr-review--list-open-run
       request 'metadata "pr-review-metadata" (pr-review--metadata-command url)
       (lambda (result)
         (if (not (plist-get result :success))
             (let ((diagnostic (plist-get result :diagnostic)))
               (pr-review--list-open-fail
                request (if (string-empty-p (or diagnostic ""))
                            "GitHub metadata lookup failed" diagnostic)))
           (condition-case err
               (pcase-let* ((pr (json-parse-string (plist-get result :output)
                                                   :object-type 'alist))
                            (`(,base ,head ,branch ,number)
                             (pr-review--pr-revisions url pr)))
                 (pr-review--list-open-fetch request url number branch base head pr))
             (error (pr-review--list-open-fail request (error-message-string err)))))))
    (error (pr-review--list-open-fail request (error-message-string err)))))

(defun pr-review--list-open-async (url)
  "Open URL from the PR list with background metadata and fetch."
  (let ((request (pr-review--make-list-open-request
                  :origin (current-buffer)
                  :url url
                  :number (string-to-number (nth 2 (pr-review--url-parts url)))
                  :root default-directory
                  :stage 'metadata)))
    (pr-review--list-cancel-open)
    (setq pr-review--list-open-request request)
    (add-hook 'kill-buffer-hook #'pr-review--list-cancel-open nil t)
    (add-hook 'change-major-mode-hook #'pr-review--list-cancel-open nil t)
    (pr-review--update-loading)
    (condition-case err
        (pr-review--list-open-metadata request url)
      (error (pr-review--list-open-fail request (error-message-string err))))))

(defun pr-review-visit ()
  "Open the GitHub pull request overview in a browser.
In Dired history, look up the PR for the selected commit or the newest
commit in the displayed range."
  (interactive nil pr-review-list-mode pr-review-mode pr-review-diff-mode
               pr-review-history-mode pr-review-history-diff-mode)
  (cl-labels ((visit (url) (pr-review--url-parts url) (browse-url url)))
    (cond ((derived-mode-p 'pr-review-list-mode) (visit (pr-review--list-row-url)))
          ((derived-mode-p 'pr-review-history-mode 'pr-review-history-diff-mode)
           (pr-review--pr-for-commit
            (or (tabulated-list-get-id) pr-review--diff-commit (user-error "No commit to visit"))
            #'visit))
          ((derived-mode-p 'pr-review-mode 'pr-review-diff-mode)
           (visit (or pr-review--url (user-error "Open a pull request first"))))
          (t (user-error "Open a PR list, commit list, or unified diff first")))))

(defun pr-review--compare-url-path (range)
  (pcase-let ((`(,old . ,new) range))
    (unless old (user-error "GitHub cannot compare a range starting at the root commit"))
    ;; Two dots compare snapshots directly, as the local patch does.
    (format "/compare/%s..%s"
            (string-trim (pr-review--git "rev-parse" "--verify" (concat old "^{commit}"))) new)))

(defun pr-review-visit-change ()
  "Visit the working-tree source in Local Diff, or the GitHub diff otherwise.
Jump to the line when possible.  GitHub ranges open at the file header."
  (interactive nil pr-review-diff-mode pr-review-history-diff-mode pr-review-local-diff-mode)
  (let ((path (or (pr-review--diff-path-at-point)
                  (user-error "Move to a file in a unified review diff"))))
    (if (derived-mode-p 'pr-review-local-diff-mode)
        (pr-review--visit-local-change path)
      (pr-review--visit-github-change path))))

(defun pr-review--change-revision ()
  "Return the displayed revision, an empty string for index, or nil for disk."
  (cond
   ((derived-mode-p 'pr-review-local-diff-mode)
    (when (eq (get-text-property (point) 'pr-review-state) 'staged) ""))
   ((eq pr-review--selected-diff 'stacked)
    (save-excursion
      (save-restriction
        (widen)
        (unless (re-search-backward "^commit \\([[:xdigit:]]+\\)" nil t)
          (user-error "No commit for this patch"))
        (match-string-no-properties 1))))
   (t (or pr-review--selected-diff (cdr pr-review--diff-range)
          pr-review--diff-commit pr-review--head (user-error "No revision for this diff")))))

(defun pr-review-visit-file (&optional working-tree)
  "Visit the file at point as reviewed, or its WORKING-TREE version."
  (interactive "P" pr-review-diff-mode pr-review-history-diff-mode pr-review-local-diff-mode)
  (let ((path (or (pr-review--diff-path-at-point) (user-error "Move to a changed file"))))
    (pr-review--visit-local-change path (unless working-tree (pr-review--change-revision)))))

(defalias 'pr-review-visit-after-file #'pr-review-visit-file)

(defun pr-review-visit-before-file ()
  "Visit the read-only preimage of the current file at its old-side line."
  (interactive nil pr-review-diff-mode pr-review-history-diff-mode pr-review-local-diff-mode)
  (let* ((path (or (pr-review--diff-path-at-point) (user-error "Move to a changed file")))
         (state (get-text-property (point) 'pr-review-state))
         (heading (get-text-property (point) 'pr-review-summary))
         (from (overlay-get heading 'from))
         (blob (overlay-get heading 'before)))
    (when from (setq path (if (string-prefix-p "\"" from) (read from) from)))
    (when (or (eq state 'untracked) (and blob (string-match-p "\\`0+\\'" blob)))
      (user-error "No previous version of %s (new file)" path))
    ;; Pure renames and mode-only changes have no index line: content is identical.
    (pr-review--visit-local-change
     path (cond ((eq state 'unstaged) "") ((eq state 'staged) "HEAD")
                ((car pr-review--diff-range))
                ((eq pr-review--selected-diff 'stacked) (concat (pr-review--change-revision) "^1"))
                (pr-review--diff-commit (concat pr-review--diff-commit "^1"))
                (pr-review--base) (blob) (t (pr-review--change-revision)))
     t blob)))

(defun pr-review-visit-working-file ()
  "Visit the working-tree file at the current change."
  (interactive nil pr-review-diff-mode pr-review-history-diff-mode pr-review-local-diff-mode)
  (pr-review-visit-file t))

(defun pr-review--visit-local-change (path &optional revision before blob)
  "Visit PATH in REVISION or on disk.  BEFORE uses the old line and optional BLOB."
  (let ((file (expand-file-name (concat "./" path)))
        (line (save-excursion
                (beginning-of-line)
                (when (looking-at-p "@@ ") (forward-line 1))
                (nth 2 (pr-review--line-anchor (if before 'old t))))))
    (if revision
        (let* ((source (cons path (unless (or (equal revision blob)
                                               (stringp pr-review--selected-diff))
                                   revision)))
               (contents (pr-review--snapshot revision path nil blob))
               (label (if (string-empty-p revision) "index" (truncate-string-to-width revision 12)))
               (buffer (generate-new-buffer (format "*PR %s%s: %s*" (if before "before " "") label path))))
          (with-current-buffer buffer
            (insert contents)
            (let ((buffer-file-name file) (enable-local-variables nil))
              (condition-case err
                  (set-auto-mode)
                (error
                 (fundamental-mode)
                 (message "Opening %s as plain text: %s" path (error-message-string err)))))
            (goto-char (point-min))
            (set-buffer-modified-p nil)
            (setq pr-review--blame-source source)
            (use-local-map (copy-keymap (or (current-local-map) (make-sparse-keymap))))
            (local-set-key (kbd "C-c b") #'pr-review-blame)
            (local-set-key (kbd "q") #'quit-window)
            (when (fboundp 'evil-local-set-key)
              (evil-local-set-key 'normal "q" #'quit-window))
            (let ((view-read-only nil)) (read-only-mode 1)))
          (pop-to-buffer buffer))
      (unless (file-regular-p file)
        (user-error "No working-tree file to visit: %s" path))
      (find-file file))
    (when line
      (widen)
      (goto-char (point-min))
      (forward-line (max 0 (1- line))))))

(defun pr-review--visit-github-change (path)
  "Open PATH in the corresponding GitHub diff."
  (when pr-review--selected-diff (user-error "This selection has no GitHub comparison"))
  (let* ((history (derived-mode-p 'pr-review-history-diff-mode))
         (page (cond (pr-review--diff-range (pr-review--compare-url-path pr-review--diff-range))
                     (pr-review--diff-commit
                      (concat (if history "/commit/" "/commits/") pr-review--diff-commit))
                     (history (user-error "Open a commit diff from Dired history first"))
                     (t "/files")))
         (base (unless history
                 (pcase-let ((`(,host ,repo ,_) (pr-review--url-parts pr-review--url)))
                   (if pr-review--diff-range (format "https://%s/%s" host repo) pr-review--url))))
         (anchor (unless pr-review--diff-range (pr-review--line-anchor))))
    ;; A local Dired merge patch can include hunks against multiple parents.
    (when (and history anchor
               (cddr (split-string (pr-review--git "rev-list" "--parents" "-n" "1" pr-review--diff-commit))))
      (setq anchor nil))
    (let ((suffix (concat page "#diff-"
                          (secure-hash 'sha256 (encode-coding-string path 'utf-8-unix))
                          (when anchor
                            (format "%s%d" (if (equal (nth 1 anchor) "LEFT") "L" "R")
                                    (nth 2 anchor))))))
      (if history
          (pr-review--list-repository
           (lambda (repo) (browse-url (concat (apply #'format "https://%s/%s/%s" repo) suffix))))
        (browse-url (concat base suffix))))))

(defun pr-review--post-review (host repo number payload)
  (let ((file (make-temp-file "pr-review-body-"))
        (coding-system-for-write 'utf-8-unix))
    (unwind-protect
        (progn
          (write-region (json-serialize payload) nil file nil 'silent)
          (pr-review--run "gh" "api" (format "repos/%s/pulls/%s/reviews" repo number)
                          "--hostname" host "--method" "POST" "--input" file))
      (delete-file file))))

(defun pr-review-submit ()
  "Submit a GitHub review for the PR head recorded when this review opened."
  (interactive nil pr-review-mode pr-review-diff-mode)
  (unless (and pr-review--url pr-review--head)
    (user-error "Open a pull request before submitting a review"))
  (pcase-let* ((`(,host ,repo ,number) (pr-review--url-parts pr-review--url))
               (actions '(("Comment" . "COMMENT") ("Approve" . "APPROVE")
                          ("Request changes" . "REQUEST_CHANGES")))
               (action (completing-read "Submit review: " actions nil t))
               (event (cdr (assoc action actions)))
               (drafts (car pr-review--drafts))
               (optional (or (equal event "APPROVE") (and drafts (equal event "COMMENT")))))
    (unless event (user-error "Select a review action"))
    (let ((body (read-string (if optional "Review body (optional): " "Review body: ")))
          (payload `((event . ,event) (commit_id . ,pr-review--head))))
      (when (string-blank-p body)
        (unless optional (user-error "%s requires a review body" action))
        (setq body (when (equal event "COMMENT") "See inline comments.")))
      (when body (push (cons 'body body) payload))
      (when drafts
        (push (cons 'comments
                    (vconcat (mapcar (pcase-lambda (`((,path ,side ,line . ,range) . ,text))
                                       (append `((path . ,path) (side . ,side) (line . ,line) (body . ,text))
                                               (when range
                                                 `((start_line . ,(car range)) (start_side . ,side)))))
                                     (reverse drafts))))
              payload))
      (when (yes-or-no-p (format "%s %s (head %s; %d inline comments)? " action pr-review--url
                                 (substring pr-review--head 0 12) (length drafts)))
        (pr-review--post-review host repo number payload)
        (when drafts (pr-review--clear-drafts))
        (message "Review submitted to %s" pr-review--url)))))

(defun pr-review-toggle-view ()
  "Toggle between unified Diff mode and side-by-side Ediff for this PR."
  (interactive nil pr-review-mode)
  (setq pr-review--side-by-side (not pr-review--side-by-side))
  (force-mode-line-update)
  (message "PR review view: %s" (if pr-review--side-by-side "side-by-side" "unified")))

(defun pr-review-commit ()
  "Review the commit on the current row against its first parent."
  (interactive nil pr-review-mode)
  (let ((oid (or (tabulated-list-get-id) (user-error "No commit on this row"))))
    (pr-review--compare (concat oid "^1") oid)))

(defconst pr-review--replay-script
  "set -eu
dir=$(mktemp -d)
trap 'rm -rf -- \"$dir\"' EXIT
export GIT_INDEX_FILE=\"$dir/index\"
path=$1; shift
git read-tree \"$1\"
while [ $# -gt 0 ]; do
  git --literal-pathspecs diff --ignore-submodules=none --submodule=short --binary --no-renames --no-ext-diff --no-textconv --no-relative --src-prefix=a/ --dst-prefix=b/ \"$1\" \"$2\" -- ${path:+\"$path\"} >\"$dir/patch\"
  if [ -s \"$dir/patch\" ]; then
    git apply --cached --whitespace=nowarn \"$dir/patch\" || exit 0
  fi
  shift 2
done
git write-tree"
  "Apply parent/commit pairs to a private index.  Empty output means conflict.")

(defun pr-review--selected-patch (pairs tree)
  "Compare the first parent in PAIRS to TREE, or stack patches on conflict."
  (let* ((old (caar pairs)) (commits (mapcar #'cdr pairs))
         (history (derived-mode-p 'pr-review-history-mode))
         (source (current-buffer)) (stacked (string-empty-p tree)))
    (if (and pr-review--side-by-side (not stacked))
        (pr-review--ediff old tree)
      (pr-review--show-patch
       (if stacked "show" "diff")
       (append (if stacked
                   (append '("--no-walk=unsorted" "--format=medium" "--diff-merges=first-parent") commits)
                 (list old tree))
               '("--") (when pr-review--history-path (list pr-review--history-path)))
       (lambda ()
         (if history
             (progn (pr-review-history-diff-mode) (setq pr-review--diff-commit (car (last commits))))
           (pr-review-diff-mode)
           (dolist (var '(pr-review--title pr-review--status pr-review--url pr-review--head pr-review--drafts))
             (set var (buffer-local-value var source)))
           (pr-review--update-loading))
         (setq pr-review--selected-diff (if stacked 'stacked tree)
               mode-line-process (format " [%d commits: %s]" (length commits)
                                         (if stacked "separate patches" "combined")))
         (when stacked (message "Selected changes conflict; showing separate patches")))))))

(defun pr-review--review-commits (ids)
  "Review exactly IDS, in ancestry order regardless of marking order."
  (let ((history (derived-mode-p 'pr-review-history-mode)))
    (if (null (cdr ids))
        (if history (pr-review--history-patch (car ids))
          (pr-review--compare (concat (car ids) "^1") (car ids)))
      ;; Bound the topology walk at the common ancestor, including it if selected.
      (let ((base (string-trim (apply #'pr-review--git "merge-base" "--octopus" ids)))
            (wanted (make-hash-table :test #'equal)))
        (dolist (id ids) (puthash id t wanted))
        (pr-review--background
         "Ordering selected commits…"
         (append '("git" "rev-list" "--topo-order" "--parents") ids (list "--not" (concat base "^@")))
         (lambda (output)
           (let (pairs)
             (dolist (line (split-string output "\n" t))
               (pcase-let ((`(,id ,parent . ,_) (split-string line)))
                 (when (gethash id wanted)
                   (push (cons (or parent (string-trim (pr-review--git "hash-object" "-t" "tree" "--stdin"))) id)
                         pairs))))
             (unless (= (length pairs) (length ids)) (user-error "Missing selected commits"))
             (if (cl-loop for (a b) on pairs while b always (equal (cdr a) (car b)))
                 (let ((first (cdar pairs)) (last (cdr (car (last pairs)))))
                   (if history (pr-review--history-patch last first)
                     (pr-review--compare (caar pairs) last)))
               (pr-review--background
                "Combining selected commits…"
                (append (list "sh" "-c" pr-review--replay-script "pr-review" (or pr-review--history-path ""))
                        (cl-loop for (parent . id) in pairs append (list parent id)))
                (lambda (tree) (pr-review--selected-patch pairs (string-trim tree))))))))))))

(defun pr-review-range ()
  "Review the region, marked commits, or a prompted inclusive range.
Filtered regions include only visible rows.  Marks include hidden commits."
  (interactive nil pr-review-mode pr-review-history-mode)
  (cond
   ((and (use-region-p) (< (region-beginning) (region-end)) pr-review--history-filter)
    (let ((end (region-end)) ids)
      (save-excursion
        (goto-char (region-beginning))
        (while (< (point) end)
          (push (or (tabulated-list-get-id) (user-error "No commit here")) ids)
          (forward-line 1)))
      (deactivate-mark)
      (pr-review--review-commits ids)))
   ((and (not (use-region-p)) pr-review--marks (> (hash-table-count pr-review--marks) 0))
    (pr-review--review-commits (hash-table-keys pr-review--marks)))
   (t (pr-review--inclusive-range))))

(defun pr-review--inclusive-range ()
  (unless tabulated-list-entries (user-error "No commits to select"))
  (let ((selected (and (use-region-p) (< (region-beginning) (region-end))))
        (history (derived-mode-p 'pr-review-history-mode))
        first last)
    (if selected
        (progn
          (setq first (tabulated-list-get-id (region-beginning))
                last (tabulated-list-get-id (1- (region-end))))
          ;; Local history lists descendants before their ancestors.
          (when history (cl-rotatef first last)))
      (let ((choices (mapcar (lambda (row)
                               (cons (mapconcat #'identity (cadr row) " ") (car row)))
                             tabulated-list-entries)))
        (setq first (cdr (assoc (completing-read "First commit (inclusive): " choices nil t) choices))
              last (cdr (assoc (completing-read "Last commit (inclusive): " choices nil t) choices)))))
    (unless (and first last) (user-error "Select both commits"))
    (unless (eq 0 (process-file "git" nil nil nil "merge-base" "--is-ancestor" first last))
      (user-error "The first commit must be an ancestor of the last"))
    (when selected (deactivate-mark))
    (if history
        (pr-review--history-patch last first)
      (pr-review--compare (concat first "^1") last))))

(defun pr-review-all ()
  "Review the whole PR from the merge base to the PR head."
  (interactive nil pr-review-mode)
  (pr-review--compare pr-review--base pr-review--head t))

(defun pr-review--diff-path-at-point ()
  (let ((path (get-text-property (point) 'pr-review-path)))
    (if (and path (string-prefix-p "\"" path)) (read path) path)))

(defun pr-review-jump-to-file ()
  "Jump to the first changed line for a file in the current unified diff.
If the file has no changed lines, jump to its diff header instead."
  (interactive nil pr-review-diff-mode pr-review-history-diff-mode pr-review-local-diff-mode)
  (let ((files (if (buffer-narrowed-p)
                   (seq-filter (lambda (entry) (<= (point-min) (cdr entry) (1- (point-max))))
                               pr-review--diff-files)
                 pr-review--diff-files)))
    (unless files (user-error "No changed files in this diff"))
    (let ((counts (make-hash-table :test #'equal)) (seen (make-hash-table :test #'equal)))
      (dolist (entry files) (cl-incf (gethash (car entry) counts 0)))
      (setq files (mapcar (pcase-lambda (`(,path . ,pos))
                            (cons (if (= 1 (gethash path counts)) path
                                    (format "%s · %d" path (cl-incf (gethash path seen 0)))) pos))
                          files)))
    (let* ((completion-styles (append completion-styles '(substring)))
           (file (completing-read "Jump to changed file: " files nil t)))
      (when-let* ((target (cdr (assoc file files))))
        (goto-char target)
        (outline-show-subtree)
        (pr-review--refresh-summaries)
        (save-restriction
          (narrow-to-region target (next-single-property-change target 'pr-review-summary nil (point-max)))
          (when-let* ((change (text-property-search-forward 'pr-review-change t t)))
            (goto-char (prop-match-beginning change))))))))

(defun pr-review--line-anchor (&optional new-side)
  "Return (PATH SIDE LINE) for the diff line at point, or nil.
With NEW-SIDE t, map removals to the new file; with `old', map additions to the old file."
  (save-excursion
    (save-restriction
      (widen)
      (beginning-of-line)
      (let ((target (point))
            (path (pr-review--diff-path-at-point))
            (kind (char-after)))
        (when (and path (memq kind '(?+ ?- ?\s))
                   (re-search-backward "^\\(?:@@ \\|diff --git \\)" nil t)
                   (looking-at "@@ -\\([0-9]+\\)\\(?:,[0-9]+\\)? +[+]\\([0-9]+\\)"))
          (let ((old (string-to-number (match-string 1)))
                (new (string-to-number (match-string 2)))
                (left (or (eq new-side 'old) (and (not new-side) (eq kind ?-)))))
            (forward-line 1)
            (while (< (point) target)
              (pcase (char-after)
                (?\s (cl-incf old) (cl-incf new))
                (?- (cl-incf old))
                (?+ (cl-incf new)))
              (forward-line 1))
            (list path (if left "LEFT" "RIGHT") (if left old new))))))))

(defun pr-review--selection-anchor ()
  "Return the comment anchor for the active region in a single diff hunk."
  (let ((beg (region-beginning))
        (end (1- (region-end)))
        right left)
    (save-excursion
      (goto-char beg)
      (beginning-of-line)
      (while (<= (point) end)
        (pcase (char-after)
          ((or ?+ ?\s) (setq right t))
          (?- (setq left t))
          (_ (user-error "Select lines within one diff hunk")))
        (forward-line 1))
      (when (and left right)
        (user-error "Select removed lines separately from added or context lines"))
      (goto-char beg)
      (let ((start (pr-review--line-anchor)))
        (goto-char end)
        (let ((finish (pr-review--line-anchor)))
          (unless (and start finish)
            (user-error "Select lines within one diff hunk"))
          (if (equal start finish) finish (append finish (list (nth 2 start)))))))))

(defun pr-review--goto-draft (anchor)
  "Find the last line of ANCHOR in a regenerated whole-PR diff."
  (pcase-let ((`(,path ,side ,line . ,_) anchor))
    (when-let* ((start (cdr (assoc path pr-review--diff-files))))
      (goto-char start)
      (let ((limit (next-single-property-change start 'pr-review-path nil (point-max)))
            (left (equal side "LEFT")))
        (catch 'found
          (while (re-search-forward "^@@ -\\([0-9]+\\)\\(?:,[0-9]+\\)? [+]\\([0-9]+\\)" limit t)
            (let ((n (string-to-number (match-string (if left 1 2)))))
              (forward-line 1)
              (while (and (< (point) limit) (<= n line) (memq (char-after) '(?+ ?- ?\s ?\\)))
                (when (memq (char-after) (if left '(?- ?\s) '(?+ ?\s)))
                  (when (= n line) (throw 'found t))
                  (cl-incf n))
                (forward-line 1))))
          nil)))))

(defun pr-review--wrap-draft (body width)
  "Wrap BODY at WIDTH without filling or normalizing code and blank lines."
  (let ((tabs tab-width))
    (with-temp-buffer
      (setq tab-width tabs)
      (insert body)
      (untabify (point-min) (point-max))
      (goto-char (point-min))
      (while (not (eobp))
        (let ((start (point)))
          (move-to-column width)
          (when (and (> (current-column) width) (> (point) (1+ start))) (backward-char))
          (if (eolp) (forward-line 1)
            (let ((limit (point)))
              (if (re-search-backward "[^ ] +" start t)
                  (goto-char (match-end 0))
                (goto-char limit)))
            (insert "\n"))))
      (buffer-string))))

(defvar-local pr-review--threads nil)

(defun pr-review--thread-command ()
  "Return a read-only GitHub query for the whole PR."
  (pcase-let* ((`(,host ,path ,number) (pr-review--url-parts pr-review--url))
               (`(,owner ,repo) (split-string path "/")))
    (list "gh" "api" "graphql" "--hostname" host "--paginate"
          "-f" "query=query($owner:String!, $repo:String!, $number:Int!, $endCursor:String) {
 repository(owner:$owner, name:$repo) { pullRequest(number:$number) {
   headRefOid
   reviewThreads(first:100, after:$endCursor) {
     pageInfo { hasNextPage endCursor }
     nodes { path diffSide line isOutdated subjectType
       comments(first:100) { totalCount nodes { author { login } body } }
     }
   }
 } }
}"
          "-f" (concat "owner=" owner) "-f" (concat "repo=" repo) "-F" (concat "number=" number)
          "--jq" ".data.repository.pullRequest | @json")))

(defun pr-review--parse-threads (output)
  "Return inline thread anchors and replies from paginated gh OUTPUT."
  (let (threads)
    (dolist (page (split-string output "[\r\n]+" t))
      (let ((pr (json-parse-string page :object-type 'alist :array-type 'list :null-object nil :false-object nil)))
        (unless (equal pr-review--head (alist-get 'headRefOid pr))
          (user-error "PR head changed or unavailable; reopen the PR"))
        (dolist (thread (map-nested-elt pr '(reviewThreads nodes)))
          (let ((line (alist-get 'line thread)) (side (alist-get 'diffSide thread))
                (comments (map-nested-elt thread '(comments nodes))))
            (when (and comments (equal "LINE" (alist-get 'subjectType thread))
                       (not (alist-get 'isOutdated thread)) (integerp line) (member side '("LEFT" "RIGHT")))
              (push (cons (list (alist-get 'path thread) side line)
                          (concat (mapconcat (lambda (comment)
                                               (format "@%s: %s" (or (map-nested-elt comment '(author login)) "deleted")
                                                       (alist-get 'body comment))) comments "\n\n")
                                  (when (> (map-nested-elt thread '(comments totalCount)) (length comments))
                                    "\n… More replies on GitHub"))) threads))))))
    (nreverse threads)))

(defun pr-review-toggle-threads ()
  "Load or hide read-only GitHub review threads in this whole-PR diff."
  (interactive nil pr-review-diff-mode)
  (unless pr-review--whole-diff (user-error "Open the whole PR in unified view with a"))
  (cond
   (pr-review--threads
    (setq pr-review--threads nil)
    (pr-review--display-drafts)
    (message "GitHub threads hidden"))
   ((and pr-review--job (process-get pr-review--job 'pr-review-threads))
    (pr-review--cancel-job)
    (message "Thread loading cancelled"))
   (t
    (pr-review--background
     "Loading threads…" (pr-review--thread-command)
     (lambda (output)
       (setq pr-review--threads (pr-review--parse-threads output))
       (pr-review--display-drafts)
       (message "%d GitHub threads loaded" (length pr-review--threads))))
    (when pr-review--job (process-put pr-review--job 'pr-review-threads t)))))

(defun pr-review--draft-card (anchor body &optional published)
  (let* ((end (nth 2 anchor)) (start (nth 3 anchor))
         (label (if start (format "lines %d-%d" start end) (format "line %d" end)))
         (width (max 2 (- (pr-review--body-width) 6)))
         (guide (propertize (concat "\n  " (pr-review--symbol "│" "|") " ")
                            'face 'pr-review-draft-border)))
    (concat (propertize (concat "\n  " (pr-review--symbol "╭" "+") " ") 'face 'pr-review-draft-border)
            (propertize (truncate-string-to-width (concat (if published "GitHub · " "Draft · ") label) width nil nil "…")
                        'face (if published 'pr-review-thread 'pr-review-draft-label))
            guide guide
            (mapconcat (lambda (line) (propertize line 'face 'pr-review-comment))
                       (split-string (pr-review--wrap-draft body width) "\n" nil) guide)
            guide
            (propertize (concat "\n  " (pr-review--symbol "╰" "+") " ") 'face 'pr-review-draft-border)
            (unless published
              (truncate-string-to-width (concat (propertize "C-c C-c" 'face 'pr-review-key) " Edit") width)))))

(defun pr-review--add-card (anchor body &optional published)
  (let ((overlay (make-overlay (point) (line-end-position)))
        (face (if published 'pr-review-thread 'pr-review-draft-label)))
    (overlay-put overlay 'pr-review-draft t)
    (overlay-put overlay 'evaporate t)
    (push (cons overlay (pr-review--draft-card anchor body published)) pr-review--draft-cards)
    (unless (get-char-property (point) 'pr-review-marker)
      (let ((marker (make-overlay (point) (1+ (point)))))
        (overlay-put marker 'evaporate t)
        (overlay-put marker 'pr-review-draft t)
        (overlay-put marker 'pr-review-marker t)
        (overlay-put marker 'before-string
                     (if (display-graphic-p)
                         (propertize " " 'display `(left-fringe right-triangle ,face))
                       (propertize (pr-review--symbol "●" "*") 'face face)))
        (overlay-put overlay 'marker marker)))))

(defun pr-review--display-drafts ()
  "Annotate draft and thread endpoints without inserting text into the patch."
  (save-excursion
    (save-restriction
      (widen)
      (setq pr-review--draft-cards nil)
      (remove-overlays (point-min) (point-max) 'pr-review-draft t)
      (when pr-review--whole-diff
        (unless pr-review--reviewed (setq pr-review--reviewed (cons nil (make-hash-table :test #'equal))))
        (setcar pr-review--reviewed (length pr-review--summaries)))
      (when (and pr-review--whole-diff (not pr-review-plain-text-mode))
        (pcase-dolist (`(,anchor . ,body) pr-review--threads)
          (when (pr-review--goto-draft anchor) (pr-review--add-card anchor body t)))
        (pcase-dolist (`(,anchor . ,body) (car pr-review--drafts))
          (when (pr-review--goto-draft anchor)
            (pr-review--add-card anchor body)
            (when (nth 3 anchor)
              (let ((end (line-end-position)))
                (save-excursion
                  (when (pr-review--goto-draft (list (car anchor) (cadr anchor) (nth 3 anchor)))
                    (let ((range (make-overlay (point) end)))
                      (overlay-put range 'evaporate t)
                      (overlay-put range 'pr-review-draft t)
                      (overlay-put range 'face '(:underline t))))))))))))
  (pr-review--refresh-summaries)
  (force-mode-line-update t))

(defun pr-review--clear-drafts ()
  "Clear shared drafts and annotations from either review view."
  (let ((cell pr-review--drafts))
    (setcar cell nil)
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (when (and (eq cell pr-review--drafts) pr-review--whole-diff)
          (pr-review--display-drafts))))
    (force-mode-line-update t)))

(defun pr-review-comment-at-point ()
  "Add, edit, or remove an inline draft for the current line or selected lines."
  (interactive nil pr-review-diff-mode)
  (unless (and pr-review--whole-diff pr-review--drafts)
    (user-error "Open the whole PR in unified view with a before adding inline comments"))
  (let* ((anchor (if (and (use-region-p) (< (region-beginning) (region-end)))
                     (pr-review--selection-anchor)
                   (or (pr-review--line-anchor) (user-error "Move to a line inside a diff hunk"))))
         (drafts (car pr-review--drafts))
         (existing (assoc anchor drafts))
         (text (read-string (if existing "Inline comment (clear to remove): " "Inline comment: ")
                            (cdr existing))))
    (unless (and (not existing) (string-blank-p text))
      (setcar pr-review--drafts
              (cond ((string-blank-p text) (delq existing drafts))
                    (existing (setcdr existing text) drafts)
                    (t (cons (cons anchor text) drafts))))
      (setq deactivate-mark t)
      (pr-review--display-drafts)
      (message "%d inline drafts; S to submit" (length (car pr-review--drafts))))))

(defun pr-review-toggle-fold ()
  "Fold or unfold the current hunk or file section."
  (interactive nil pr-review-diff-mode pr-review-local-diff-mode pr-review-history-diff-mode)
  (outline-back-to-heading)
  (if (outline-invisible-p (line-end-position))
      (outline-show-subtree)
    (outline-hide-subtree))
  (pr-review--refresh-summaries (get-text-property (point) 'pr-review-summary)))

(defun pr-review-toggle-all-folds ()
  "Collapse all files, or expand everything if already collapsed."
  (interactive nil pr-review-diff-mode pr-review-local-diff-mode pr-review-history-diff-mode)
  (if (save-excursion
        (goto-char (point-min))
        (let ((case-fold-search nil) visible)
          (while (and (not visible) (re-search-forward "^diff --" nil t))
            (setq visible (not (outline-invisible-p (line-end-position)))))
          visible))
      (progn
        (outline-hide-sublevels 1)
        (when (invisible-p (point)) (outline-back-to-heading)))
    (outline-show-all))
  (pr-review--refresh-summaries))

(defun pr-review--cycle-folds ()
  (interactive)
  (outline-cycle-buffer)
  (pr-review--refresh-summaries))

(define-minor-mode pr-review-compact-mode
  "Hide source numbers and inter-file spacing in this unified diff."
  :lighter " Compact"
  (when pr-review--summaries (pr-review--refresh-summaries)))

(defvar-local pr-review--active-file nil)
(defvar-local pr-review--active-hunk nil)
(defvar-local pr-review--active-line nil)
(defvar-local pr-review--gutters-visible nil)

(defun pr-review--hunk-range (start count)
  "Show the inclusive range for COUNT lines beginning at START."
  (cond ((zerop count) (pr-review--symbol "∅" "-"))
        ((= count 1) (format "L%d" start))
        (t (format "L%d%s%d" start (pr-review--symbol "–" "-") (+ start count -1)))))

(defun pr-review--mark-change-starts ()
  "Index hunk headers, source positions and contiguous changes in one pass."
  (save-excursion
    (goto-char (point-min))
    (with-silent-modifications
      (while (re-search-forward
              "^@@ -\\([0-9]+\\)\\(?:,\\([0-9]+\\)\\)? [+]\\([0-9]+\\)\\(?:,\\([0-9]+\\)\\)? @@\\(.*\\)$" nil t)
        (let* ((start (line-beginning-position))
               (heading (get-text-property start 'pr-review-summary))
               (hunk (make-overlay start (point)))
               (old (string-to-number (match-string 1)))
               (new (string-to-number (match-string 3)))
               (context (match-string-no-properties 5))
               (old-count (string-to-number (or (match-string 2) "1")))
               (new-count (string-to-number (or (match-string 4) "1")))
               (last (max (+ old old-count) (+ new new-count)))
               (size (max 3 (length (number-to-string (1- last)))))
               (gutter-format (format "%%%ds %%%ds %%s " size size))
               (separator (pr-review--symbol "│" "|"))
               in-change)
          (overlay-put hunk 'evaporate t)
          (overlay-put hunk 'label
                       (format " %s %s %s%s" (pr-review--hunk-range old old-count)
                               (pr-review--symbol "→" "->") (pr-review--hunk-range new new-count) context))
          (when heading (overlay-put heading 'hunks (cons hunk (overlay-get heading 'hunks))))
          (forward-line 1)
          (while (memq (char-after) '(?+ ?- ?\s ?\\))
            (let ((kind (char-after)))
              (if (eq kind ?\\)
                  (let ((notice (make-overlay (point) (line-end-position))))
                    (overlay-put notice 'evaporate t)
                    (overlay-put hunk 'notices (cons notice (overlay-get hunk 'notices))))
                (put-text-property
                 (point) (1+ (point)) 'pr-review-gutter
                 (propertize (format gutter-format (if (= kind ?+) "" old)
                                     (if (= kind ?-) "" new) separator)
                             'face (pcase kind (?+ 'pr-review-plus) (?- 'pr-review-minus)
                                          (_ 'pr-review-gutter))))
                (unless (= kind ?+) (cl-incf old))
                (unless (= kind ?-) (cl-incf new))
                (if (= kind ?\s) (setq in-change nil)
                  (unless in-change
                    (put-text-property (point) (1+ (point)) 'pr-review-change t)
                    (setq in-change t)))))
            (forward-line 1))
          (put-text-property start (point) 'pr-review-hunk hunk))))))

(defun pr-review--show-gutters (width)
  "Only change line prefixes when crossing the readable WIDTH threshold."
  (let ((show (and pr-review-show-line-numbers (not pr-review-compact-mode)
                   (not pr-review-plain-text-mode) (>= width 64))))
    (unless (eq show pr-review--gutters-visible)
      (setq pr-review--gutters-visible show)
      (with-silent-modifications
        (save-excursion
          (goto-char (point-min))
          (let (match)
            (while (setq match (text-property-search-forward 'pr-review-gutter nil nil))
              (let* ((beg (prop-match-beginning match)) (end (prop-match-end match))
                     (prefix (prop-match-value match)) (sign (char-after beg)))
                (if (not show)
                    (remove-text-properties beg end '(line-prefix nil display nil))
                  (put-text-property beg end 'line-prefix prefix)
                  (put-text-property beg end 'display
                                     (propertize (format " %c " sign) 'face
                                                 (unless (= sign ?\s) (get-text-property 0 'face prefix)))))))))))))

(defun pr-review--row-face (row face)
  "Extend FACE across the newline without replacing it in ROW's display."
  (overlay-put row 'face face)
  (let ((end (overlay-end row)))
    (when (eq (char-after end) ?\n)
      (unless (overlay-get row 'newline)
        (let ((newline (make-overlay end (1+ end))))
          (overlay-put newline 'evaporate t)
          (overlay-put row 'newline newline)))
      (overlay-put (overlay-get row 'newline) 'face face))))

(defun pr-review--paint-hunk (hunk)
  (let ((face (unless pr-review-plain-text-mode
                (if (eq hunk pr-review--active-hunk) 'pr-review-active-hunk 'pr-review-hunk))))
    (pr-review--row-face hunk face)
    (overlay-put hunk 'display (when face (propertize (or (overlay-get hunk 'text) (overlay-get hunk 'label)) 'face face)))
    ;; Keep the real heading accessible to hunk motion and folding.
    (when-let* ((cover (overlay-get hunk 'cover)))
      (let* ((hidden (and face (/= (line-beginning-position) (overlay-start hunk))
                          (not (overlay-get hunk 'pr-review-hunk-indicator))))
             (heading (get-text-property (overlay-start hunk) 'pr-review-summary))
             (meta (overlay-get heading 'metadata)))
        (overlay-put cover 'display (when hidden ""))
        ;; Redisplay takes the prefix from the first (hidden) physical line.
        (overlay-put (or meta cover) 'line-prefix
                     (when hidden (get-char-property (overlay-end cover) 'line-prefix)))))))

(defun pr-review--highlight-hunk ()
  "Emphasize the current file, hunk and source numbers."
  (save-restriction
    ;; The previously highlighted heading can be outside a new narrowing.
    (widen)
    (let* ((start (line-beginning-position))
           (file (get-text-property start 'pr-review-summary))
           (current (get-text-property start 'pr-review-hunk))
           (previous pr-review--active-hunk)
           (old-line (and pr-review--active-line (overlay-start pr-review--active-line)))
           (prefix (get-text-property start 'line-prefix)))
      (unless (eq file pr-review--active-file)
        (let ((old pr-review--active-file) (width (pr-review--body-width)))
          (setq pr-review--active-file file)
          (dolist (heading (delq nil (list old file)))
            (pr-review--paint-file heading width))))
      (cond ((and prefix (eq start old-line)))
            ((and prefix current pr-review--gutters-visible)
             (unless pr-review--active-line
               (setq pr-review--active-line (make-overlay start (1+ start)))
               (overlay-put pr-review--active-line 'evaporate t))
             (move-overlay pr-review--active-line start (1+ start))
             (overlay-put pr-review--active-line 'line-prefix (propertize prefix 'face 'pr-review-current-number)))
            (old-line (delete-overlay pr-review--active-line)))
      (unless (eq current previous)
        (setq pr-review--active-hunk current)
        (when previous (pr-review--paint-hunk previous)))
      ;; A hidden new-file header only changes at the header or first line.
      (when current
        (let ((cover (overlay-get current 'cover)))
          (when (or (not (eq current previous))
                    (and cover (or (<= start (overlay-end cover))
                                   (eq old-line (overlay-end cover))
                                   (not (overlay-get cover 'display)))))
            (pr-review--paint-hunk current)))))))

(defun pr-review--move-change (backward)
  (let ((target (save-excursion
                  (beginning-of-line)
                  (let ((search (if backward #'text-property-search-backward
                                  #'text-property-search-forward))
                        match)
                    (while (and (setq match (funcall search 'pr-review-change t t t))
                                (invisible-p (prop-match-beginning match))))
                    (when match (prop-match-beginning match))))))
    (if target
        (goto-char target)
      (user-error "No %s visible change" (if backward "previous" "next")))))

(defun pr-review-next-change ()
  "Move to the next visible block of added or removed lines."
  (interactive nil pr-review-diff-mode pr-review-history-diff-mode pr-review-local-diff-mode)
  (pr-review--move-change nil))

(defun pr-review-previous-change ()
  "Move to the previous visible block of added or removed lines."
  (interactive nil pr-review-diff-mode pr-review-history-diff-mode pr-review-local-diff-mode)
  (pr-review--move-change t))

(defvar-keymap pr-review-diff-mode-map
  :parent diff-mode-map
  "g" #'pr-review-refresh
  "q" #'quit-window
  "C-c t" #'pr-review-toggle-threads
  "x" #'pr-review-toggle-reviewed
  "[ r" #'pr-review-previous-unreviewed
  "] r" #'pr-review-next-unreviewed
  "C-c C-c" #'pr-review-comment-at-point
  "C-c C-j" #'pr-review-visit-change
  "C-c C-o" #'pr-review-visit
  "S" #'pr-review-submit
  "<remap> <diff-apply-hunk>" #'undefined)

(defun pr-review--stats (added removed &optional plus minus)
  (string-join
   (delq nil (list (when (> added 0)
                     (propertize (string-pad (format "+%d" added) (or plus 0) nil t) 'face 'pr-review-addition))
                   (when (> removed 0)
                     (propertize (string-pad (format "-%d" removed) (or minus 0) nil t) 'face 'pr-review-deletion)))) " "))

(defun pr-review--file-summary (start end path)
  "Cache display metadata for START..END, keeping unknown lines visible."
  (let ((heading (make-overlay start (line-end-position))) (added 0) (removed 0)
        (type "M") old-mode new-mode from binary)
    (overlay-put heading 'evaporate t)
    (overlay-put heading 'path path)
    (overlay-put heading 'draft-path (pr-review--diff-path-at-point))
    (overlay-put heading 'help-echo path)
    (save-excursion
      (forward-line 1)
      (let ((beg (point)))
        (while (and (< (point) end)
                    (cond ((looking-at "index \\([[:xdigit:]]+\\)\\.\\.\\([[:xdigit:]]+\\)")
                           (overlay-put heading 'before (match-string-no-properties 1))
                           (overlay-put heading 'after (match-string-no-properties 2)))
                          ((looking-at "new file mode ") (setq type "A"))
                          ((looking-at "deleted file mode ") (setq type "D"))
                          ((looking-at "old mode \\([0-7]+\\)$") (setq old-mode (match-string-no-properties 1)))
                          ((looking-at "new mode \\([0-7]+\\)$") (setq new-mode (match-string-no-properties 1)))
                          ((looking-at "\\(rename\\|copy\\) from \\(.+\\)$")
                           (setq type (if (equal (match-string 1) "rename") "R" "C")
                                 from (match-string-no-properties 2)))
                          ((looking-at "Binary files .* differ$") (setq binary t))
                          ((looking-at "--- /dev/null$") (setq type "A"))
                          ((looking-at "[+][+][+] /dev/null$") (setq type "D"))
                          ((looking-at "\\(?:index \\|similarity index \\|rename to \\|copy to \\|--- \\|[+][+][+] \\)"))))
          (forward-line 1))
        (when (< beg (point))
          ;; Hide Git metadata from the heading newline through the
          ;; last metadata character, leaving one visible line for motion.
          (let ((meta (make-overlay (1- beg) (1- (point)))))
            (overlay-put meta 'evaporate t)
            (overlay-put heading 'metadata meta))))
      (when (re-search-forward "^@@ " end t)
        (while (re-search-forward "^[-+]" end t)
          (if (= (char-before) ?+) (cl-incf added) (cl-incf removed)))))
    (cl-incf pr-review--total-added added)
    (cl-incf pr-review--total-removed removed)
    (overlay-put heading 'type (if binary "B" type))
    (overlay-put heading 'from from)
    (overlay-put heading 'added added)
    (overlay-put heading 'removed removed)
    (overlay-put heading 'description
                 (cond (binary (pcase type ("A" "Binary (added)") ("D" "Binary (deleted)") (_ "Binary")))
                       ((and old-mode new-mode)
                        (format "%s %s %s" old-mode (pr-review--symbol "→" "->") new-mode))))
    (overlay-put heading 'stats (if (and (zerop (+ added removed)) (overlay-get heading 'description))
                                    (overlay-get heading 'description) (pr-review--stats added removed)))
    (put-text-property start end 'pr-review-summary heading)
    (push heading pr-review--summaries)))

(defun pr-review--summary-widths ()
  "Measure independent count columns across the displayed patch sections."
  (let ((added 0) (removed 0) (drafts 0))
    (dolist (heading pr-review--summaries)
      (let ((n (if pr-review--whole-diff
                   (cl-count (overlay-get heading 'draft-path) (car pr-review--drafts) :key #'caar :test #'equal)
                 0)))
        (overlay-put heading 'drafts n)
        (setq added (max added (overlay-get heading 'added))
              removed (max removed (overlay-get heading 'removed))
              drafts (max drafts n))))
    (list (length (format "+%d" added)) (length (format "-%d" removed))
          (if (zerop drafts) 0 (length (format "[%d]" drafts))))))

(defun pr-review--summary-counts (heading widths)
  (pcase-let ((`(,plus ,minus ,drafts) widths)
              (added (overlay-get heading 'added)) (removed (overlay-get heading 'removed))
              (description (overlay-get heading 'description)) (n (overlay-get heading 'drafts)))
    (concat (when description (concat "  " description))
            (when (> (+ added removed) 0) (concat " " (pr-review--stats added removed plus minus)))
            (when (> drafts 0)
              (propertize (string-pad (if (zerop n) "" (format "[%d]" n)) (+ 2 drafts) nil t)
                          'face 'pr-review-draft-label)))))

(defvar-local pr-review--count-widths nil)

(defun pr-review--rename-label (old arrow new)
  "Highlight changed path components between OLD and NEW."
  (let ((before (split-string old "/")) (after (split-string new "/"))
        prefix suffix)
    (while (and before after (equal (car before) (car after)))
      (push (pop before) prefix)
      (pop after))
    (setq before (nreverse before) after (nreverse after))
    (while (and before after (equal (car before) (car after)))
      (push (pop before) suffix)
      (pop after))
    (setq prefix (nreverse prefix))
    (cl-flet ((paint (parts face)
                (string-join
                 (append prefix (when parts
                                  (list (propertize (string-join (nreverse parts) "/") 'face face)))
                         suffix) "/")))
      (concat (paint before 'pr-review-deletion) arrow (paint after 'pr-review-addition)))))

(defun pr-review--summary-name (heading room)
  "Show the filename first and spend remaining ROOM on nearby parents."
  (let* ((path (overlay-get heading 'path)) (file (file-name-nondirectory path))
         (from (overlay-get heading 'from))
         (arrow (when from (concat " " (pr-review--symbol "→" "->") " ")))
         (rename (when from (concat from arrow path)))
         (old-file (when from (file-name-nondirectory from)))
         (short (when (and from (not (equal old-file file)))
                  (concat old-file arrow file)))
         (dir (file-name-directory path))
         (extra (- room (string-width file) 2)))
    (propertize
     (cond ((and rename (<= (string-width rename) room))
            (pr-review--rename-label from arrow path))
           ((and (equal old-file file) (>= (- extra (string-width arrow)) 2))
            ;; A move needs the directories, not two identical basenames.
            (let* ((budget (- extra (string-width arrow)))
                   (old (or (file-name-directory from) "./"))
                   (new (or dir "./"))
                   (left (min (string-width old) (max (/ budget 2) (- budget (string-width new))))))
              (concat file "  "
                      (pr-review--rename-label
                       (pr-review--short-path (directory-file-name old) left) arrow
                       (pr-review--short-path (directory-file-name new) (- budget left))))))
           ((and short (<= (string-width short) room))
            (let ((left (+ (string-width old-file) (/ (- room (string-width short)) 2))))
              (pr-review--rename-label (pr-review--short-path from left) arrow
                                       (pr-review--short-path path (- room left (string-width arrow))))))
           (t (concat (truncate-string-to-width file room nil nil "…")
                      (when (and dir (> extra 1))
                        (let ((parent (pr-review--short-path (directory-file-name dir) extra)))
                          (concat "  " (propertize parent 'face 'pr-review-directory)))))))
     'help-echo (or rename path))))

(defun pr-review--checked-p (heading)
  (and pr-review--whole-diff pr-review--reviewed
       (gethash (overlay-get heading 'path) (cdr pr-review--reviewed))))

(defun pr-review--checkbox (heading)
  (when pr-review--whole-diff
    (if (pr-review--checked-p heading) (propertize " [x]" 'face 'pr-review-progress) " [ ]")))

(defun pr-review--summary-text (heading width folded)
  (let* ((state (get-text-property (overlay-start heading) 'pr-review-state))
         (type (overlay-get heading 'type))
         (prefix (concat (if folded (pr-review--symbol "▶" ">") (pr-review--symbol "▼" "v")) " "
                         (when state (string-pad (format "[%s] " state) 12 nil t))
                         (propertize (format "[%s] " type) 'face
                                     (pcase type ("A" 'pr-review-addition) ("D" 'pr-review-deletion)
                                            ((or "R" "C") 'pr-review-renamed) (_ 'pr-review-modified)))))
         (suffix (concat (pr-review--summary-counts heading pr-review--count-widths)
                         (pr-review--checkbox heading)))
         (room (- width 2 (string-width prefix) (string-width suffix))))
    (when (< room 1)
      (setq prefix (concat (substring prefix 0 1) " ")
            suffix (concat " " (overlay-get heading 'stats))
            room (max 1 (- width 2 (string-width prefix) (string-width suffix)))))
    (let* ((name (pr-review--summary-name heading room))
           (text (concat prefix name (make-string (max 0 (- room (string-width name))) ?\s) suffix)))
      (when (pr-review--checked-p heading)
        (add-face-text-property (length prefix) (+ (length prefix) (length name)) 'pr-review-reviewed nil text))
      (add-face-text-property 0 (length text) (list (overlay-get heading 'face) 'pr-review-separator) t text)
      text)))

(defun pr-review--fit-summary (heading width folded)
  "Keep HEADING on one line even when styled glyphs exceed their column widths."
  (let ((text (pr-review--summary-text heading width folded)))
    (when (display-graphic-p)
      ;; Rebuild with less path space rather than clipping counts or checkboxes.
      (let* ((cell (max 1 (window-font-width)))
             (limit (* cell (max 1 (- width 2))))
             excess)
        (while (and (> width 4)
                    (> (setq excess (- (string-pixel-width text (current-buffer)) limit)) 0))
          (setq width (max 4 (- width (ceiling excess cell)))
                text (pr-review--summary-text heading width folded)))))
    text))

(defun pr-review--paint-file (heading width)
  (let ((face (if (eq heading pr-review--active-file) 'pr-review-active-file 'pr-review-file-header)))
    (pr-review--row-face heading (unless pr-review-plain-text-mode face))
    (overlay-put heading 'display
                 (unless pr-review-plain-text-mode
                   (pr-review--fit-summary heading width (outline-invisible-p (overlay-end heading)))))))

(defun pr-review--refresh-heading (heading width)
  (let ((folded (outline-invisible-p (overlay-end heading))))
    (when-let* ((meta (overlay-get heading 'metadata)))
      ;; Text properties let Outline overlays take precedence when folded.
      (with-silent-modifications
        (put-text-property (overlay-start meta) (overlay-end meta) 'invisible
                           (unless pr-review-plain-text-mode 'pr-review-metadata))))
    (pr-review--paint-file heading width)
    (when-let* ((next (overlay-get heading 'next)))
      (overlay-put next 'before-string (unless (or folded pr-review-plain-text-mode pr-review-compact-mode) "\n")))
    (cl-loop with hunks = (overlay-get heading 'hunks) with total = (length hunks)
             for hunk in hunks for i downfrom total do
      (let* ((hidden (and (not pr-review-plain-text-mode) (not folded)
                          (outline-invisible-p (overlay-end hunk))))
             (cue (concat (format "  %d/%d" i total) (when hidden (concat " " (pr-review--symbol "…" "..."))))))
        (when (and (= total 1) (equal (overlay-get heading 'type) "A") (not (overlay-get hunk 'cover)))
          (let ((cover (make-overlay (overlay-start hunk) (min (point-max) (1+ (overlay-end hunk))))))
            (overlay-put cover 'evaporate t)
            (overlay-put cover 'priority 10)
            (overlay-put hunk 'cover cover)))
        (dolist (notice (overlay-get hunk 'notices))
          (overlay-put notice 'display
                       (unless pr-review-plain-text-mode
                         (propertize (concat "  " (pr-review--symbol "↵" "\\") " No newline at EOF")
                                     'face 'pr-review-eof))))
        (overlay-put hunk 'pr-review-hunk-indicator hidden)
        (overlay-put hunk 'text (concat (truncate-string-to-width (overlay-get hunk 'label)
                                                                 (max 1 (- width 2 (string-width cue))) nil nil "…") cue))
        (pr-review--paint-hunk hunk)))))

(defun pr-review--refresh-summaries (&optional changed)
  "Update CHANGED file after folding, or rebuild the entire layout."
  (save-restriction
    (widen)
    (setq pr-review--overview
          (when (and pr-review--summaries (not pr-review-plain-text-mode)
                     (seq-every-p (lambda (o) (outline-invisible-p (overlay-end o))) pr-review--summaries))
            (let ((n (length pr-review--summaries)))
              (concat (format "%d file%s  " n (if (= n 1) "" "s"))
                      (pr-review--stats pr-review--total-added pr-review--total-removed)))))
    (let ((width (pr-review--body-width)))
      (unless changed
        (remove-from-invisibility-spec '(outline . t))
        (remove-from-invisibility-spec 'outline)
        (add-to-invisibility-spec (if pr-review-plain-text-mode '(outline . t) 'outline))
        (setq pr-review--count-widths (pr-review--summary-widths))
        (pr-review--show-gutters width))
      (pcase-dolist (`(,overlay . ,card) pr-review--draft-cards)
        (let ((start (overlay-start overlay)))
          (when (or (not changed) (eq changed (get-text-property start 'pr-review-summary)))
            (overlay-put overlay 'after-string (unless (invisible-p start) card))
            (when-let* ((marker (overlay-get overlay 'marker)) ((not (display-graphic-p))))
              ;; Spend the left padding on the terminal dot, preserving code alignment.
              (overlay-put marker 'display (when pr-review--gutters-visible
                                             (substring (get-text-property start 'display) 1)))))))
      (dolist (heading (if changed (list changed) pr-review--summaries))
        (pr-review--refresh-heading heading width)))
    (pr-review--highlight-hunk)))

(defun pr-review--annotate-diff-paths ()
  "Mark each Git patch section and index its header for file jumps."
  (setq pr-review--diff-files nil)
  (save-excursion
    (goto-char (point-max))
    (let ((end (point))
          (case-fold-search nil))
      (with-silent-modifications
        (while (re-search-backward "^\\(?:diff --git \\|commit [[:xdigit:]]\\)" nil t)
          (let ((start (point))
                (path (when (looking-at "diff --git ")
                        ;; Match both paths together: Git leaves spaces unquoted.
                        (if (looking-at "diff --git \\(\"?\\)a/\\(.+\\) \\1b/\\2$")
                            (concat (match-string-no-properties 1)
                                    (match-string-no-properties 2))
                          (save-excursion
                            (when (re-search-forward "^\\(?:rename\\|copy\\) to \\(.+\\)$" end t)
                              (match-string-no-properties 1)))))))
            (when path
              (put-text-property start end 'pr-review-path path)
              (pr-review--file-summary start end path)
              (push (cons (pr-review--diff-path-at-point) start) pr-review--diff-files))
            (setq end start)))))))

(defun pr-review--diff-context (&optional details)
  "Fit the file and staging label before optional DETAILS and directories."
  (let* ((pos (max (point-min) (min (point) (1- (point-max)))))
         (state (get-text-property pos 'pr-review-state))
         (relative (get-text-property pos 'pr-review-path))
         (tab (and details (pr-review--context-tab-p)))
         (path (if (and state relative (not tab))
                   (concat (file-name-nondirectory (directory-file-name default-directory)) "/" relative)
                 (or relative "")))
         (summary (and details (not pr-review-plain-text-mode) (get-text-property pos 'pr-review-summary)))
         (room (max 1 (- (pr-review--columns nil 'header-line) 2
                         (string-width (or (nth 1 pr-review--loading-header) "")))))
         (extra (- room (string-width (file-name-nondirectory path))))
         (n (and summary pr-review--whole-diff (overlay-get summary 'drafts)))
         (indent " ") prefix suffix)
    (cl-labels ((fit (text)
                  (when (and text (<= (string-width text) extra))
                    (cl-decf extra (string-width text)) text)))
      (when state
        (let ((label (format "[%s] " state)))
          (when (= (string-width label) (1+ extra))
            (setq indent "") (cl-incf room) (cl-incf extra))
          (setq prefix (fit label))))
      (when summary
        (setq suffix (if pr-review--overview (fit (concat " · " pr-review--overview))
                       (when-let* ((position (fit (concat " · " (overlay-get summary 'position)))))
                         (concat position (fit (concat "  " (overlay-get summary 'stats))))))))
      (setq suffix (concat suffix (when summary (fit (pr-review--checkbox summary)))
                           (unless (and summary pr-review--overview)
                                    (fit (pr-review--draft-count n)))))
      (unless (or tab state)
        (let ((status (if details (pr-review--fit-status (- extra 3))
                        (and pr-review--status (pr-review--status-text pr-review--status)))))
          (when (and status (not (string-empty-p status)))
            (setq prefix (fit (concat status " · ")))))
        (when (and details pr-review--title (> extra 9))
          (let ((title (truncate-string-to-width pr-review--title (min 32 (- extra 3)) nil nil "…")))
            (setq prefix (concat (fit (concat title " · ")) prefix))))
        (setq suffix (concat suffix (fit (pr-review--progress-format extra)))))
      (let* ((width (- room (string-width (or prefix "")) (string-width suffix)))
             (name (pr-review--short-path path width)))
        (when (and summary (<= (+ (string-width path) (* 2 (cl-count ?/ path))) width))
          (setq name (string-replace "/" (propertize " / " 'face 'pr-review-directory) name)))
        (concat indent (string-replace "%" "%%" (concat prefix name)) suffix)))))

(defvar-keymap pr-review-local-diff-mode-map
  :parent diff-mode-map
  "C-c C-j" #'pr-review-visit-change
  "q" #'quit-window
  "<remap> <diff-apply-hunk>" #'undefined)

(dolist (map (list pr-review-diff-mode-map pr-review-local-diff-mode-map
                   pr-review--history-view-mode-map pr-review-history-diff-mode-map))
  ;; Evil Collection can bind RET in a higher-priority diff minor mode.
  (keymap-set map "<remap> <diff-goto-source>" #'pr-review-visit-file)
  (keymap-set map "<return>" #'pr-review-visit-file)
  (keymap-set map "RET" #'pr-review-visit-file)
  (keymap-set map "C-<return>" #'pr-review-visit-before-file)
  (keymap-set map "S-<return>" #'pr-review-visit-working-file)
  (keymap-set map "TAB" #'pr-review-toggle-fold)
  (keymap-set map "<tab>" #'pr-review-toggle-fold)
  (keymap-set map "<backtab>" #'pr-review--cycle-folds)
  (keymap-set map "C-c TAB" #'pr-review-toggle-all-folds)
  (keymap-set map "C-c C-p" #'pr-review-jump-to-file)
  (keymap-set map "C-c C-b" #'diff-refine-hunk)
  (keymap-set map "C-c C-v" #'pr-review-ediff-file)
  (keymap-set map "C-c C-k" #'pr-review-compact-mode)
  (keymap-set map "] c" #'pr-review-next-change)
  (keymap-set map "[ c" #'pr-review-previous-change))

(define-derived-mode pr-review-local-diff-mode diff-mode "Local Diff"
  "Read a local change without applying hunks."
  (pr-review--setup-diff))

(define-derived-mode pr-review-diff-mode diff-mode "PR Diff"
  "Read a unified PR diff without applying hunks."
  (pr-review--setup-diff))

(defun pr-review--keep-diff-display ()
  ;; Diff mode otherwise strips our padded signs on every refontification.
  (setq-local font-lock-extra-managed-props (remq 'display font-lock-extra-managed-props)))

(defconst pr-review--binary-bytes "[\0\x3fff80-\x3fffff]"
  "NUL or an undecoded Emacs raw byte, not ordinary Unicode.")

(defun pr-review--summarize-binary-hunks ()
  "Keep Diff from running file modes on binary data Git emitted as text."
  ;; Do this before indexing headings: replacing hunks shifts file positions.
  (save-excursion
    (goto-char (point-min))
    (let ((inhibit-read-only t) (case-fold-search nil))
      (while (re-search-forward "^diff --git \\(.+\\)$" nil t)
        (let ((paths (match-string-no-properties 1))
              (end (save-excursion
                     (if (re-search-forward "^\\(?:diff --git \\|commit [[:xdigit:]]\\)" nil t)
                         (match-beginning 0) (point-max)))))
          (if (and (re-search-forward "^@@ " end t)
                   (or (string-match-p "\\.[pP][dD][fF]\\\"?\\'" paths)
                       (save-excursion
                         (re-search-forward (concat pr-review--binary-bytes "\\|^[-+ ]%PDF-[0-9]") end t))))
              (progn
                (delete-region (line-beginning-position) end)
                (insert-and-inherit "Binary files " paths " differ\n"))
            (goto-char end)))))))

(defun pr-review--setup-diff ()
  (pr-review--summarize-binary-hunks)
  ;; A large patch can have thousands of small hunks below Diff's own limit.
  (setq-local diff-font-lock-syntax 'hunk-only diff-font-lock-prettify nil
              diff-refine (when (or (eq pr-review-auto-refine t)
                                    (and pr-review-auto-refine
                                         (<= (buffer-size) pr-review-auto-refine)))
                            'font-lock))
  (add-hook 'font-lock-mode-hook #'pr-review--keep-diff-display 90 t)
  (font-lock-add-keywords nil '(("^\\+.*?\\([ \t]+\\)$" 1 'pr-review-whitespace prepend)) t)
  ;; Do not carry line prefixes or references to review overlays into a yank.
  (add-function :filter-return (local 'filter-buffer-substring-function) #'substring-no-properties)
  (dolist (pair '((diff-added pr-review-added) (diff-removed pr-review-removed)
                  (diff-refine-added pr-review-refined-added) (diff-refine-removed pr-review-refined-removed)))
    (face-remap-add-relative (car pair) (cadr pair)))
  (setq buffer-read-only t)
  (outline-minor-mode 1)
  (pr-review--setup-context)
  (add-to-invisibility-spec 'pr-review-metadata)
  (pr-review--annotate-diff-paths)
  (pr-review--mark-change-starts)
  (cl-loop with total = (length pr-review--summaries)
           for (heading next) on pr-review--summaries for i from 1
           do (overlay-put heading 'position (format "File %d/%d" i total))
           do (overlay-put heading 'next next))
  (add-hook 'post-command-hook #'pr-review--highlight-hunk nil t)
  (pr-review--refresh-summaries)
  (setq header-line-format '(:eval (pr-review--diff-context t))))

(defun pr-review--status-header ()
  (when pr-review--status (concat " PR status: " (pr-review--status-text pr-review--status))))

(defun pr-review--show-patch (operation args initialize)
  "Generate a Git patch in the background and INITIALIZE its display on success."
  (pr-review--show-patches operation (list (cons nil args)) initialize))

(defun pr-review--show-patches (operation batches initialize)
  "Run Git OPERATION for each (STATE . ARGS) in BATCHES, then INITIALIZE once."
  (let ((root default-directory) (name (concat (buffer-name) " diff"))
        (command (list "git" "-c" "core.quotePath=false" "--literal-pathspecs" operation
                       "--patch" "--no-color" "--no-ext-diff" "--no-textconv" "--no-relative"
                       "--src-prefix=a/" "--dst-prefix=b/"))
        parts)
    (cl-labels
        ((load-next ()
           (pcase-let ((`(,state . ,args) (pop batches)))
             (pr-review--background
              "Loading diff…" (append command args)
              (lambda (output)
                ;; Only the final process buffer is still live at display time.
                (unless (zerop (buffer-size output))
                  (push (cons state (if batches (with-current-buffer output (buffer-string)) output)) parts))
                (cond (batches (load-next))
                      (parts (display-parts))
                      (t (message "No changes between these revisions"))))
              nil t (when (eq state 'untracked) 1))))
         (display-parts ()
           (let ((buffer (get-buffer-create name)))
             (with-current-buffer buffer
               (let ((inhibit-read-only t) (buffer-undo-list t))
                 (erase-buffer)
                 (pcase-dolist (`(,state . ,part) (nreverse parts))
                   (let ((start (point)))
                     (if (bufferp part) (insert-buffer-substring part) (insert part))
                     (when state (put-text-property start (point) 'pr-review-state state)))))
               (setq default-directory root)
               (funcall initialize)
               (goto-char (point-min)))
             (pop-to-buffer buffer))))
      (load-next))))

(defun pr-review--compare (old new &optional whole-pr)
  (if pr-review--side-by-side
      (progn (pr-review--cancel-job) (pr-review--ediff old new))
    (let ((source (current-buffer)) (url pr-review--url)
          (head pr-review--head) (drafts pr-review--drafts)
          (reviewed (and whole-pr pr-review--reviewed)))
      (pr-review--show-patch
       "diff" (list "--find-renames" "--submodule=short" old new "--")
       (lambda ()
         (pr-review-diff-mode)
         (setq pr-review--title (buffer-local-value 'pr-review--title source)
               pr-review--status (buffer-local-value 'pr-review--status source)
               pr-review--url url pr-review--head head pr-review--drafts drafts
               pr-review--whole-diff whole-pr pr-review--reviewed reviewed
               pr-review--diff-commit (when (and (not whole-pr) (equal old (concat new "^1"))) new)
               pr-review--diff-range (unless (or whole-pr pr-review--diff-commit)
                                       (cons old new)))
         (pr-review--display-drafts)
         (pr-review--update-loading))))))

(defun pr-review--files (old new)
  "Return an alist of file paths and Git statuses between OLD and NEW."
  ;; shortcut: Ediff treats renames as delete/add; pair paths if rename review is needed.
  (let ((fields (split-string (pr-review--git "diff" "--name-status" "-z" "--no-renames"
                                              "--no-color" "--no-ext-diff"
                                              "--no-textconv" old new "--") "\0" t))
        files)
    (while fields
      (let ((status (pop fields)))
        (push (cons (pop fields) status) files)))
    (nreverse files)))

(defun pr-review--snapshot (revision file absent &optional blob)
  (if absent
      ""
    (let ((contents (pr-review--git "cat-file" "blob" (or blob (concat revision ":" file)))))
      (when (or (string-match-p pr-review--binary-bytes contents)
                (string-prefix-p "%PDF-" contents)
                (equal (downcase (or (file-name-extension file) "")) "pdf"))
        (user-error "Use unified view for binary files"))
      contents)))

(defun pr-review--ediff (old new)
  (let ((files (pr-review--files old new)))
    (unless files (user-error "No changed files between these revisions"))
    (let* ((file (completing-read "Compare file: " files nil t))
           (status (cdr (assoc file files))))
      (unless status (user-error "Select a changed file"))
      (pr-review--ediff-buffers file (pr-review--snapshot old file (equal status "A"))
                                (pr-review--snapshot new file (equal status "D"))))))

(defun pr-review-ediff-file ()
  "Compare the current unified patch's file side by side.  Quit Ediff to return."
  (interactive nil pr-review-diff-mode pr-review-history-diff-mode pr-review-local-diff-mode)
  (let* ((file (or (pr-review--diff-path-at-point) (user-error "Move to a changed file")))
         (heading (get-text-property (point) 'pr-review-summary))
         (before (overlay-get heading 'before)) (after (overlay-get heading 'after))
         (state (get-text-property (point) 'pr-review-state)))
    (unless (and before after (overlay-get heading 'hunks))
      (user-error "Ediff requires a text change"))
    ;; The patch identifies the parent even for merges and stacked commits.
    (pr-review--ediff-buffers
     file (pr-review--snapshot nil file (string-match-p "\\`0+\\'" before) before)
     (cond ((string-match-p "\\`0+\\'" after) "")
           ((memq state '(unstaged untracked))
            (let ((path (expand-file-name (concat "./" file))))
              (unless (and (file-in-directory-p path default-directory)
                           (file-regular-p path) (not (file-symlink-p path)))
                (user-error "No regular working-tree file for %s" file))
              (with-temp-buffer (insert-file-contents path) (buffer-string))))
           (t (pr-review--snapshot nil file nil after))))))

(defun pr-review--ediff-buffers (file before after)
  "Display BEFORE and AFTER read-only for FILE and restore windows on quit."
  ;; Working-tree contents can bypass `pr-review--snapshot'.
  (when (or (string-match-p pr-review--binary-bytes after) (string-prefix-p "%PDF-" after))
    (user-error "Use unified view for binary files"))
  (let* ((a (generate-new-buffer (format "*PR before: %s*" file)))
        (b (generate-new-buffer (format "*PR after: %s*" file)))
        (header (pr-review--status-header))
        (windows (current-window-configuration))
        (cleanup (lambda () (kill-buffer a) (kill-buffer b)
                   (set-window-configuration windows)))
        (ediff-split-window-function #'split-window-horizontally)
        (ediff-window-setup-function #'ediff-setup-windows-plain)
        started)
    (unwind-protect
        (progn
          (with-current-buffer a
            (insert before)
            (setq buffer-read-only t header-line-format header))
          (with-current-buffer b
            (insert after)
            (setq buffer-read-only t header-line-format header))
          (ediff-buffers a b
                         (list (lambda ()
                                 (add-hook 'ediff-after-quit-hook-internal cleanup nil t))))
          (setq started t))
      (unless started (funcall cleanup)))))

(defun pr-review-help ()
  "Show shortcuts for the current review view."
  (interactive)
  (unless (memq major-mode pr-review--plain-text-modes) (user-error "Open a review buffer first"))
  (let ((origin (current-buffer)))
    (with-help-window "*PR Review Help*"
      (with-current-buffer origin
        (cl-flet ((section (title)
                    (with-current-buffer standard-output
                      (insert (propertize (concat "\n" title "\n") 'face 'pr-review-header))))
                  (row (key action)
                    (with-current-buffer standard-output
                      (insert "  " (propertize key 'face 'pr-review-key)
                              (make-string (- 16 (length key)) ?\s) action "\n"))))
          (let ((title mode-name))
            (with-current-buffer standard-output
              (insert (propertize (concat title "\n") 'face 'pr-review-header))))
          (section "Navigation")
          (if (derived-mode-p 'tabulated-list-mode)
              (row "n / p" "Next/previous row (Evil: j / k)")
            (row "]c / [c" "Next/previous change")
            (row "M-n / M-p" "Next/previous hunk")
            (row "C-c C-p" "Jump to file")
            (when pr-review--whole-diff
              (row "x" "Toggle reviewed locally") (row "]r / [r" "Next/previous unreviewed file")))
          (when (derived-mode-p 'pr-review-list-mode) (row "C-c n / C-c p" "Next/previous page"))
          (when (derived-mode-p 'pr-review-history-mode) (row "C-c n" "Load more commits"))
          (unless (derived-mode-p 'pr-review-changes-mode 'pr-review-local-diff-mode)
            (row "C-c C-o" "Open PR on GitHub"))
          (row "q" "Return")
          (section "Review")
          (cond
           ((derived-mode-p 'pr-review-list-mode)
            (row "RET" "Open PR") (row "c" "Open/closed") (row "f" "Filter") (row "s" "Sort"))
           ((derived-mode-p 'pr-review-mode 'pr-review-history-mode)
            (row "RET" "Commit diff")
            (row "m / M" "Mark row / all visible") (row "u / U" "Unmark row / all")
            (row "r" "Review region, marks, or range")
            (when (derived-mode-p 'pr-review-mode)
              (row "a" "Whole PR") (row "v" "Toggle unified/Ediff"))
            (when (derived-mode-p 'pr-review-branch-mode) (row "f" "Filter by author or title")))
           ((derived-mode-p 'pr-review-changes-mode)
            (row "RET" "File diff") (row "a" "Diff all listed files")
            (row "s / u" "Stage/unstage files (row or selection)")
            (row "f" "All / staged / unstaged / untracked"))
           (t (row "RET" "Visit reviewed file")
              (row "C-RET" "Visit file before change")
              (row "S-RET" "Visit working-tree file")
              (row "C-c C-j" (if (derived-mode-p 'pr-review-local-diff-mode)
                                 "Visit working-tree file" "Open change on GitHub"))))
          (when (derived-mode-p 'pr-review-list-mode 'pr-review-mode 'pr-review-diff-mode
                                'pr-review-branch-mode 'pr-review-changes-mode)
            (row "g" "Refresh (Evil: gr)"))
          (when (derived-mode-p 'pr-review-mode 'pr-review-diff-mode)
            (section "Submission")
            (when (derived-mode-p 'pr-review-diff-mode) (row "C-c C-c" "Add/edit draft (whole PR)"))
            (row "S" "Submit review"))
          (when pr-review--whole-diff (row "C-c t" "Load/hide GitHub threads"))
          (section "Display")
          (if (derived-mode-p 'tabulated-list-mode)
              (row "C-c C-e" "Echo full row")
            (row "C-c C-b" "Refine current hunk")
            (row "C-c C-v" "Compare current file in Ediff")
            (row "C-c C-k" "Toggle compact diff")
            (row "TAB" "Fold/unfold section (Evil: za)")
            (row "C-c TAB" "Fold/unfold all (Evil: zA)")
            (row "Shift-TAB" "Cycle files, headers, full diff"))
          (row "\\" "Toggle plain text")
          (row "?" "Show this help"))))))

(declare-function evil-set-initial-state "evil-core" (mode state))
(declare-function evil-define-key* "evil-core" (state keymap key def &rest bindings))

(dolist (mode pr-review--plain-text-modes)
  (let ((map (symbol-value (intern (format "%s-map" mode)))))
    (keymap-set map "?" #'pr-review-help)
    (keymap-set map "\\" #'pr-review-plain-text-mode)))

(dolist (map (list pr-review-list-mode-map pr-review-mode-map pr-review-history-mode-map
                   pr-review-changes-mode-map))
  (keymap-set map "C-c C-e" #'pr-review-show-row))

(dolist (map (list pr-review-mode-map pr-review-history-mode-map))
  (keymap-set map "m" #'pr-review-mark)
  (keymap-set map "M" #'pr-review-mark-all)
  (keymap-set map "u" #'pr-review-unmark)
  (keymap-set map "U" #'pr-review-unmark-all))

(with-eval-after-load 'evil
  (dolist (map (list pr-review-list-mode-map pr-review-mode-map pr-review-history-mode-map
                     pr-review-branch-mode-map pr-review-changes-mode-map))
    (evil-define-key* '(normal motion) map (kbd "C-c C-e") #'pr-review-show-row))
  (dolist (map (list pr-review-mode-map pr-review-history-mode-map pr-review-branch-mode-map))
    (evil-define-key* '(normal motion) map
      "m" #'pr-review-mark "M" #'pr-review-mark-all
      "u" #'pr-review-unmark "U" #'pr-review-unmark-all))
  (dolist (mode pr-review--plain-text-modes)
    (evil-set-initial-state mode 'normal)
    (evil-define-key* '(normal motion) (symbol-value (intern (format "%s-map" mode)))
      "?" #'pr-review-help
      "\\" #'pr-review-plain-text-mode))
  (evil-define-key* '(normal motion) pr-review-list-mode-map
    (kbd "RET") #'pr-review-list-open
    (kbd "C-c n") #'pr-review-list-next-page
    (kbd "C-c p") #'pr-review-list-previous-page
    "c" #'pr-review-list-toggle-state
    "f" #'pr-review-list-filter
    "s" #'pr-review-list-toggle-sort
    "gr" #'pr-review-refresh
    "q" #'quit-window)
  (evil-define-key* '(normal motion) pr-review-mode-map
    (kbd "RET") #'pr-review-commit
    "gr" #'pr-review-refresh
    "r" #'pr-review-range
    "a" #'pr-review-all
    "v" #'pr-review-toggle-view
    "S" #'pr-review-submit
    "q" #'quit-window)
  (evil-define-key* 'visual pr-review-mode-map "r" #'pr-review-range)
  (dolist (map (list pr-review-history-mode-map pr-review-branch-mode-map))
    (evil-define-key* '(normal motion) map
      (kbd "C-c n") #'pr-review-history-next-page
      (kbd "RET") #'pr-review-history-commit
      "r" #'pr-review-range
      "q" #'quit-window)
    (evil-define-key* 'visual map "r" #'pr-review-range))
  (evil-define-key* '(normal motion) pr-review-branch-mode-map
    "f" #'pr-review-branch-filter
    "gr" #'pr-review-branch-commits)
  (evil-define-key* '(normal motion) pr-review-changes-mode-map
    (kbd "RET") #'pr-review-open-change
    "a" #'pr-review-all-changes
    "f" #'pr-review-changes-filter
    "gr" #'pr-review-changes
    "q" #'quit-window)
  (evil-define-key* '(normal motion visual) pr-review-changes-mode-map
    "s" #'pr-review-stage-file
    "u" #'pr-review-unstage-file)
  (evil-define-key* '(normal motion) pr-review-local-diff-mode-map
    "q" #'quit-window)
  (dolist (map (list pr-review-diff-mode-map pr-review-local-diff-mode-map pr-review-history-diff-mode-map))
    (evil-define-key* '(normal motion) map
      (kbd "<return>") #'pr-review-visit-file
      (kbd "RET") #'pr-review-visit-file
      (kbd "C-<return>") #'pr-review-visit-before-file
      (kbd "S-<return>") #'pr-review-visit-working-file
      "]c" #'pr-review-next-change
      "[c" #'pr-review-previous-change
      "za" #'pr-review-toggle-fold
      "zA" #'pr-review-toggle-all-folds))
  (evil-define-key* '(normal motion) pr-review-diff-mode-map
    "gr" #'pr-review-refresh
    "x" #'pr-review-toggle-reviewed
    "]r" #'pr-review-next-unreviewed
    "[r" #'pr-review-previous-unreviewed
    "S" #'pr-review-submit
    "q" #'quit-window))

(provide 'pr-review)
;;; pr-review.el ends here
