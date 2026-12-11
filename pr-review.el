;;; pr-review.el --- Inspect GitHub pull requests -*- lexical-binding: t; -*-

;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: vc, tools

;;; Commentary:

;; Run M-x pr-review-list from a GitHub clone, or M-x pr-review if you
;; know the PR number.  Review one commit, a range, or the whole PR in
;; Diff mode or in side-by-side Ediff.

;;; Code:

(require 'browse-url)
(require 'cl-lib)
(require 'diff-mode)
(require 'ediff)
(require 'json)
(require 'outline)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)
(require 'text-property-search)
(require 'url-parse)

(defvar-local pr-review--url nil)
(defvar-local pr-review--base nil)
(defvar-local pr-review--head nil)
(defvar-local pr-review--status nil)
(defvar-local pr-review--drafts nil) ; A cell shared by the PR's commit list and diffs.
(defvar-local pr-review--whole-diff nil)
(defvar-local pr-review--diff-commit nil)
(defvar-local pr-review--side-by-side nil)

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

(defvar-local pr-review--list-repo nil)
(defvar-local pr-review--list-cursors '(nil)) ; Current page first; nil starts page one.
(defvar-local pr-review--list-next-cursor nil)

(defun pr-review--list-repository ()
  (let* ((override (getenv "GH_REPO"))
         (repo (json-parse-string
                (apply #'pr-review--run "gh" "repo" "view" "--json" "url,nameWithOwner"
                       (when (and override (not (string-empty-p override)))
                         (list "--" override)))
                :object-type 'alist))
         (host (url-host (url-generic-parse-url (alist-get 'url repo)))))
    (cons host (split-string (alist-get 'nameWithOwner repo) "/"))))

(cl-defun pr-review--list-refresh (&optional (state pr-review--list-state)
                                            (oldest pr-review--list-oldest-first)
                                            (cursors pr-review--list-cursors))
  "Fetch the PR page at the first of CURSORS in STATE and OLDEST sort order."
  (pcase-let* ((`(,host ,owner ,repo) (or pr-review--list-repo (pr-review--list-repository)))
               (query (format "query($owner: String!, $repo: String!, $cursor: String) {
  repository(owner: $owner, name: $repo) {
    pullRequests(first: 100, after: $cursor, states: %s, orderBy: {field: CREATED_AT, direction: %s}) {
      nodes { number title state isDraft author { login ... on User { name } } }
      pageInfo { hasNextPage endCursor }
    }
  }
}" (if (equal state "open") "[OPEN]" "[CLOSED, MERGED]") (if oldest "ASC" "DESC")))
               (response (json-parse-string
                          (apply #'pr-review--run "gh" "api" "graphql" "--hostname" host
                                 "-f" (concat "query=" query)
                                 "-f" (concat "owner=" owner) "-f" (concat "repo=" repo)
                                 (when (car cursors) (list "-f" (concat "cursor=" (car cursors)))))
                          :object-type 'alist :array-type 'list :null-object nil))
               (repository (alist-get 'repository (alist-get 'data response)))
               (page (alist-get 'pullRequests repository))
               (info (alist-get 'pageInfo page)))
    (unless info (user-error "GitHub did not return a pull request page"))
    (setq pr-review--list-prs (alist-get 'nodes page)
          pr-review--list-state state
          pr-review--list-oldest-first oldest
          pr-review--list-repo (list host owner repo)
          pr-review--list-cursors cursors
          pr-review--list-next-cursor (when (eq t (alist-get 'hasNextPage info))
                                       (alist-get 'endCursor info)))))

(defun pr-review--list-entries ()
  (pcase-let* ((`(,field . ,text) pr-review--list-filter)
               (pattern (and text (regexp-quote text)))
               (case-fold-search t)
               (prs (seq-filter
                     (lambda (pr)
                       (let ((author (alist-get 'author pr)))
                         (pcase field
                           ('author (or (string-match-p pattern (pr-review--author-name author))
                                        (string-match-p pattern (or (alist-get 'login author) ""))))
                           ('title (string-match-p pattern (alist-get 'title pr)))
                           (_ t))))
                     pr-review--list-prs)))
    (setq mode-line-process
          (list (format " [%s, page %d, %s first%s]"
                        (capitalize pr-review--list-state)
                        (length pr-review--list-cursors)
                        (if pr-review--list-oldest-first "oldest" "newest")
                        (if field (format ", %s: %s" field (string-replace "%" "%%" text)) ""))))
    (unless prs
      (message "No %s pull requests%s" pr-review--list-state
               (if field " matching the filter on this page" "")))
    (mapcar (lambda (pr)
              (let ((number (alist-get 'number pr)))
                (list number (vector (format "#%d" number)
                                     (cond ((equal (alist-get 'state pr) "MERGED") "Merged")
                                           ((equal pr-review--list-state "closed") "Closed")
                                           ((eq t (alist-get 'isDraft pr)) "Draft")
                                           (t "Open"))
                                     (pr-review--author-name (alist-get 'author pr))
                                     (replace-regexp-in-string "[[:cntrl:]]+" " "
                                                               (alist-get 'title pr))))))
            prs)))

(defvar-keymap pr-review-list-mode-map
  :parent tabulated-list-mode-map
  "n" #'next-line
  "p" #'previous-line
  "RET" #'pr-review-list-open
  "g" #'pr-review-refresh
  "C-c n" #'pr-review-list-next-page
  "C-c p" #'pr-review-list-previous-page
  "c" #'pr-review-list-toggle-state
  "f" #'pr-review-list-filter
  "s" #'pr-review-list-toggle-sort)

(define-derived-mode pr-review-list-mode tabulated-list-mode "PR List"
  "Browse open and closed GitHub pull requests for the current clone."
  (setq tabulated-list-format [("PR" 8 nil) ("Status" 8 nil) ("Author" 24 nil) ("Title" 0 nil)]
        tabulated-list-entries #'pr-review--list-entries)
  (add-hook 'tabulated-list-revert-hook #'pr-review--list-refresh nil t)
  (tabulated-list-init-header))

(defun pr-review-list-next-page ()
  "Fetch the next page of up to 100 PRs."
  (interactive nil pr-review-list-mode)
  (unless pr-review--list-next-cursor (user-error "No next PR page"))
  (pr-review--list-refresh pr-review--list-state pr-review--list-oldest-first
                           (cons pr-review--list-next-cursor pr-review--list-cursors))
  (tabulated-list-print))

(defun pr-review-list-previous-page ()
  "Fetch the previous page of PRs."
  (interactive nil pr-review-list-mode)
  (unless (cdr pr-review--list-cursors) (user-error "Already on the first PR page"))
  (pr-review--list-refresh pr-review--list-state pr-review--list-oldest-first
                           (cdr pr-review--list-cursors))
  (tabulated-list-print))

(defun pr-review-list-toggle-state ()
  "Switch between open and closed PRs, including merged PRs in Closed."
  (interactive nil pr-review-list-mode)
  (pr-review--list-refresh (if (equal pr-review--list-state "open") "closed" "open")
                           pr-review--list-oldest-first '(nil))
  (tabulated-list-print))

(defun pr-review-list-filter (field text)
  "Filter by FIELD (author or title) containing TEXT, or clear with blank TEXT."
  (interactive
   (let ((field (completing-read "Filter by: " '("author" "title") nil t nil nil "title")))
     (list (intern field) (read-string (format "Filter %s (blank clears): " field)))))
  (setq pr-review--list-filter (unless (string-blank-p text) (cons field text)))
  (tabulated-list-print t))

(defun pr-review-list-toggle-sort ()
  "Switch between newest and oldest PRs first by creation date."
  (interactive nil pr-review-list-mode)
  (pr-review--list-refresh pr-review--list-state (not pr-review--list-oldest-first) '(nil))
  (tabulated-list-print))

;;;###autoload
(defun pr-review-list ()
  "Browse GitHub PRs for the current clone, starting with open PRs."
  (interactive)
  (let* ((root (pr-review--root))
         (buffer (get-buffer-create (format "*PR List: %s*" (abbreviate-file-name root)))))
    (with-current-buffer buffer
      (setq default-directory root)
      (unless (derived-mode-p 'pr-review-list-mode)
        (pr-review-list-mode))
      (tabulated-list-revert))
    (pop-to-buffer buffer)))

(defun pr-review-list-open ()
  "Open the PR on the current row."
  (interactive nil pr-review-list-mode)
  (pr-review (or (tabulated-list-get-id) (user-error "No pull request on this row"))))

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

(defun pr-review--fetch (url number branch base head)
  "Fetch missing BASE and HEAD commits without moving local refs."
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
        (apply #'pr-review--git
               (append helper (list "fetch" "--no-tags" "--no-write-fetch-head"
                                    "--refmap=" "--" target) refs)))
      (when (or (pr-review--missing-p base) (pr-review--missing-p head))
        (user-error "PR revisions unavailable; try reopening the PR")))))

(defun pr-review--commits (base head)
  "Return tabulated rows for commits reachable from HEAD but not BASE."
  (mapcar (lambda (line)
            (let* ((sep (string-search "\0" line))
                   (oid (substring line 0 sep)))
              (list oid (vector (substring oid 0 12) (substring line (1+ sep))))))
          (split-string (pr-review--git "log" "--no-notes" "--no-show-signature"
                                        "--topo-order" "--reverse" "--format=%H%x00%s"
                                        (concat base ".." head) "--") "\n" t)))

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
  (setq tabulated-list-format [("Commit" 12 nil) ("Subject" 0 nil)])
  (tabulated-list-init-header))

(defun pr-review--metadata (url)
  (pcase-let ((`(,host ,repo ,number) (pr-review--url-parts url)))
    ;; Older versions of `gh pr view --json' do not expose the base SHA.
    (json-parse-string
     (pr-review--run "gh" "api" (format "repos/%s/pulls/%s" repo number) "--hostname" host)
     :object-type 'alist)))

(defun pr-review--review-labels (url)
  (pcase-let* ((`(,host ,path ,number) (pr-review--url-parts url))
               (`(,owner ,repo) (split-string path "/"))
               (states (split-string
                        (pr-review--run
                         "gh" "api" "graphql" "--hostname" host "--paginate"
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
                         "--jq" ".data.repository.pullRequest.latestOpinionatedReviews.nodes[].state"))))
    (delq nil (list (when (member "APPROVED" states) "Approved")
                    (when (member "CHANGES_REQUESTED" states) "Changes requested")))))

(defun pr-review--status-label (pr url)
  (cond ((eq t (alist-get 'merged pr)) "Merged")
        ((equal (alist-get 'state pr) "closed") "Closed")
        ((equal (alist-get 'state pr) "open")
         (let ((labels (condition-case nil
                           (pr-review--review-labels url)
                         (user-error '("Reviews unavailable")))))
           (string-join (cons "Open" labels) " · ")))
        (t "Unknown")))

(defun pr-review-refresh ()
  "Refetch the current list page or update the current PR's status.
In a PR review, keep the commit snapshots and inline drafts intact."
  (interactive nil pr-review-list-mode pr-review-mode pr-review-diff-mode)
  (if (derived-mode-p 'pr-review-list-mode)
      (tabulated-list-revert)
    (unless (and (derived-mode-p 'pr-review-mode 'pr-review-diff-mode) pr-review--url)
      (user-error "Open a pull request or PR list first"))
    (let* ((url pr-review--url)
           (status (pr-review--status-label (pr-review--metadata url) url)))
      (dolist (buffer (buffer-list))
        (with-current-buffer buffer
          (when (and (equal pr-review--url url)
                     (derived-mode-p 'pr-review-mode 'pr-review-diff-mode))
            (setq pr-review--status status)
            (if (derived-mode-p 'pr-review-diff-mode)
                (setq header-line-format (pr-review--status-header))
              (setq mode-name (format "PR Review [%s]" status)))
            (force-mode-line-update))))
      (message "PR status: %s" status))))

;;;###autoload
(defun pr-review (number)
  "Open GitHub PR NUMBER for review in the current clone."
  (interactive (list (read-number "Pull request number: ")))
  (unless (and (integerp number) (> number 0))
    (user-error "Enter a positive PR number"))
  (let* ((root (pr-review--root))
         (default-directory root)
         (view (json-parse-string
                (pr-review--run "gh" "pr" "view" (number-to-string number) "--json" "url")
                :object-type 'alist))
         (url (alist-get 'url view))
         (pr (pr-review--metadata url))
         (base-ref (alist-get 'base pr))
         (base (alist-get 'sha base-ref))
         (head (alist-get 'sha (alist-get 'head pr))))
    (dolist (oid (list base head))
      (unless (and (stringp oid) (string-match-p "\\`[0-9a-f]\\{40\\}\\'" oid))
        (user-error "GitHub did not return both commit IDs for PR #%d" number)))
    (pr-review--fetch url number (alist-get 'ref base-ref) base head)
    (let ((merge-base (string-trim (pr-review--git "merge-base" base head)))
          (commits (pr-review--commits base head))
          (status (pr-review--status-label pr url))
          (buffer (get-buffer-create (format "*PR Review: %s*" url))))
      (with-current-buffer buffer
        (let ((side-by-side pr-review--side-by-side)
              (drafts pr-review--drafts))
          (unless (and (equal pr-review--head head) (equal pr-review--base merge-base))
            (when (car drafts)
              (unless (yes-or-no-p "PR diff changed. Discard its inline drafts? ")
                (user-error "Kept the previous PR view and its drafts"))
              (setcar drafts nil))
            (setq drafts nil))
          (pr-review-mode)
          (setq default-directory root
                pr-review--url url
                pr-review--base merge-base
                pr-review--head head
                pr-review--status status
                mode-name (format "PR Review [%s]" status)
                pr-review--drafts (or drafts (list nil))
                pr-review--side-by-side side-by-side
                tabulated-list-entries commits
                mode-line-process (list (format " #%d: %s" number (alist-get 'title pr))))
          (tabulated-list-print t)))
      (pop-to-buffer buffer))))

(defun pr-review-visit ()
  "Open the current GitHub pull request in a browser."
  (interactive nil pr-review-mode pr-review-diff-mode)
  (unless pr-review--url (user-error "Open a pull request first"))
  (pr-review--url-parts pr-review--url)
  (browse-url pr-review--url))

(defun pr-review-visit-change ()
  "Open the diff file at point on GitHub, jumping to its line when possible."
  (interactive nil pr-review-diff-mode)
  (unless pr-review--url (user-error "Open a pull request diff first"))
  (pr-review--url-parts pr-review--url)
  (let* ((path (or (pr-review--diff-path-at-point)
                   (user-error "Move to a file in the PR diff")))
         (anchor (when (or pr-review--whole-diff pr-review--diff-commit)
                   (pr-review--line-anchor)))
         (page (if pr-review--diff-commit
                   (concat "/commits/" pr-review--diff-commit)
                 "/files")))
    ;; shortcut: ranges link to the file in the full PR, not to a range-specific line.
    (browse-url (concat pr-review--url page "#diff-"
                        (secure-hash 'sha256 (encode-coding-string path 'utf-8-unix))
                        (when anchor
                          (format "%s%d" (if (equal (nth 1 anchor) "LEFT") "L" "R")
                                  (nth 2 anchor)))))))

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
        (when drafts (setcar pr-review--drafts nil))
        (message "Review submitted to %s" pr-review--url)))))

(defun pr-review-toggle-view ()
  "Toggle between unified Diff mode and side-by-side Ediff for this PR."
  (interactive nil pr-review-mode)
  (setq pr-review--side-by-side (not pr-review--side-by-side))
  (message "PR review view: %s" (if pr-review--side-by-side "side-by-side" "unified")))

(defun pr-review-commit ()
  "Review the commit on the current row against its first parent."
  (interactive nil pr-review-mode)
  (let ((oid (or (tabulated-list-get-id) (user-error "No commit on this row"))))
    (pr-review--compare (concat oid "^1") oid)))

(defun pr-review-range ()
  "Review an inclusive range of commits.
Use the first and last rows in the active region, or prompt for both commits."
  (interactive nil pr-review-mode)
  (unless tabulated-list-entries (user-error "No commits to select"))
  (let ((selected (and (use-region-p) (< (region-beginning) (region-end))))
        first last)
    (if selected
        (setq first (tabulated-list-get-id (region-beginning))
              last (tabulated-list-get-id (1- (region-end))))
      (let ((choices (mapcar (lambda (row)
                               (let ((columns (cadr row)))
                                 (cons (concat (aref columns 0) " " (aref columns 1)) (car row))))
                             tabulated-list-entries)))
        (setq first (cdr (assoc (completing-read "First commit (inclusive): " choices nil t) choices))
              last (cdr (assoc (completing-read "Last commit (inclusive): " choices nil t) choices)))))
    (unless (and first last) (user-error "Select both commits"))
    (unless (eq 0 (process-file "git" nil nil nil "merge-base" "--is-ancestor" first last))
      (user-error "The first commit must be an ancestor of the last"))
    (when selected (deactivate-mark))
    (pr-review--compare (concat first "^1") last)))

(defun pr-review-all ()
  "Review the whole PR from the merge base to the PR head."
  (interactive nil pr-review-mode)
  (pr-review--compare pr-review--base pr-review--head t))

(defun pr-review--diff-path-at-point ()
  (let ((path (get-text-property (point) 'pr-review-path)))
    (if (and path (string-prefix-p "\"" path)) (read path) path)))

(defun pr-review--line-anchor ()
  "Return (PATH SIDE LINE) for the diff line at point, or nil."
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
                (left (eq kind ?-)))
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
      (message "%d inline drafts; S to submit" (length (car pr-review--drafts))))))

(defun pr-review-toggle-fold ()
  "Fold or unfold the current hunk or file section."
  (interactive nil pr-review-diff-mode)
  (outline-back-to-heading)
  (if (outline-invisible-p (line-end-position))
      (outline-show-subtree)
    (outline-hide-subtree)))

(defun pr-review--mark-change-starts ()
  "Mark the first line of each contiguous change in a unified patch."
  (save-excursion
    (goto-char (point-min))
    (with-silent-modifications
      (while (re-search-forward "^@@ " nil t)
        (forward-line 1)
        (let (in-change)
          (while (memq (char-after) '(?+ ?- ?\s ?\\))
            (pcase (char-after)
              (?\s (setq in-change nil))
              ((or ?+ ?-)
               (unless in-change
                 (put-text-property (point) (1+ (point)) 'pr-review-change t)
                 (setq in-change t))))
            (forward-line 1)))))))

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
  (interactive nil pr-review-diff-mode)
  (pr-review--move-change nil))

(defun pr-review-previous-change ()
  "Move to the previous visible block of added or removed lines."
  (interactive nil pr-review-diff-mode)
  (pr-review--move-change t))

(defvar-keymap pr-review-diff-mode-map
  :parent diff-mode-map
  "g" #'pr-review-refresh
  "TAB" #'pr-review-toggle-fold
  "<tab>" #'pr-review-toggle-fold
  "<backtab>" #'outline-cycle-buffer
  "] c" #'pr-review-next-change
  "[ c" #'pr-review-previous-change
  "q" #'quit-window
  "C-c C-c" #'pr-review-comment-at-point
  "C-c C-j" #'pr-review-visit-change
  "C-c C-o" #'pr-review-visit
  "S" #'pr-review-submit
  "<remap> <diff-apply-hunk>" #'undefined)

(defvar-local pr-review--diff-last-point nil)

(defun pr-review--annotate-diff-paths ()
  "Mark each Git patch section with its repository-relative path."
  (save-excursion
    (goto-char (point-max))
    (let ((end (point))
          (case-fold-search nil))
      (with-silent-modifications
        (while (re-search-backward "^diff --git " nil t)
          (let ((start (point))
                ;; Match both paths together: Git leaves spaces unquoted.
                (path (if (looking-at "diff --git \\(\"?\\)a/\\(.+\\) \\1b/\\2$")
                          (concat (match-string-no-properties 1)
                                  (match-string-no-properties 2))
                        (save-excursion
                          (when (re-search-forward "^\\(?:rename\\|copy\\) to \\(.+\\)$" end t)
                            (match-string-no-properties 1))))))
            (when path
              (put-text-property start end 'pr-review-path path))
            (setq end start)))))))

(defun pr-review--echo-diff-path ()
  "Show the path at point in the echo area after moving."
  (unless (equal (point) pr-review--diff-last-point)
    (setq pr-review--diff-last-point (point))
    (when-let* ((path (get-text-property (min (point) (max (point-min) (1- (point-max))))
                                         'pr-review-path)))
      (let ((message-log-max nil))
        (message "%s" path)))))

(define-derived-mode pr-review-diff-mode diff-mode "PR Diff"
  "Read a unified PR diff without applying hunks."
  (setq buffer-read-only t)
  (outline-minor-mode 1)
  (pr-review--annotate-diff-paths)
  (pr-review--mark-change-starts)
  (add-hook 'post-command-hook #'pr-review--echo-diff-path nil t))

(defun pr-review--status-header ()
  (when pr-review--status (format " PR status: %s" pr-review--status)))

(defun pr-review--compare (old new &optional whole-pr)
  (if pr-review--side-by-side
      (pr-review--ediff old new)
    (let ((patch (pr-review--git "-c" "core.quotePath=false"
                                 "diff" "--patch" "--no-color" "--no-ext-diff"
                                 "--no-textconv" "--find-renames" "--submodule=short"
                                 "--src-prefix=a/" "--dst-prefix=b/" old new "--"))
          (root default-directory)
          (url pr-review--url)
          (head pr-review--head)
          (header (pr-review--status-header))
          (drafts pr-review--drafts))
      (if (string-empty-p patch)
          (message "No changes between these revisions")
        (let ((buffer (get-buffer-create (concat (buffer-name) " diff"))))
          (with-current-buffer buffer
            (let ((inhibit-read-only t))
              (erase-buffer)
              (insert patch)
              (setq default-directory root)
              (pr-review-diff-mode)
              (setq header-line-format header
                    pr-review--url url
                    pr-review--head head
                    pr-review--drafts drafts
                    pr-review--whole-diff whole-pr
                    pr-review--diff-commit (when (and (not whole-pr) (equal old (concat new "^1")))
                                             new))
              (goto-char (point-min))))
          (pop-to-buffer buffer))))))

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

(defun pr-review--snapshot (revision file absent)
  (if absent
      ""
    (let ((contents (pr-review--git "cat-file" "blob" (concat revision ":" file))))
      (when (string-search "\0" contents)
        (user-error "Use unified view for binary files"))
      contents)))

(defun pr-review--ediff (old new)
  (let ((files (pr-review--files old new)))
    (unless files (user-error "No changed files between these revisions"))
    (let* ((file (completing-read "Compare file: " files nil t))
           (status (cdr (assoc file files))))
      (unless status (user-error "Select a changed file"))
      (let* ((before (pr-review--snapshot old file (equal status "A")))
             (after (pr-review--snapshot new file (equal status "D")))
             (a (generate-new-buffer (format "*PR before: %s*" file)))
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
          (unless started (funcall cleanup)))))))

(declare-function evil-set-initial-state "evil-core" (mode state))
(declare-function evil-define-key* "evil-core" (state keymap key def &rest bindings))

(with-eval-after-load 'evil
  (dolist (mode '(pr-review-list-mode pr-review-mode pr-review-diff-mode))
    (evil-set-initial-state mode 'normal))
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
  (evil-define-key* '(normal motion) pr-review-diff-mode-map
    "gr" #'pr-review-refresh
    "]c" #'pr-review-next-change
    "[c" #'pr-review-previous-change
    "za" #'pr-review-toggle-fold
    "S" #'pr-review-submit
    "q" #'quit-window))

(provide 'pr-review)
;;; pr-review.el ends here
