# PR Review for Emacs

Review a GitHub pull request from a local clone without checking it out. Compare a single commit, a range of commits, or the whole PR in a unified diff or side-by-side Ediff.

## Setup

Requires Emacs 29.1+, Git 2.30+, the GitHub CLI (`gh`), and the `diff` executable for Ediff. Run `gh auth login` first. Use a local clone with enough history to find the PR's merge base.

Install `pr-review.el` with `M-x package-install-file`, or add it to your init file:

```elisp
(add-to-list 'load-path "/path/to/emacs-git")
(require 'pr-review)
```

## Review a PR

From a buffer in the repository, run `M-x pr-review-list`. It starts with open PRs, including drafts, newest first. If you already know the PR number, run `M-x pr-review` to open it directly.

| Key | Action |
| --- | --- |
| `n` / `p` | Move to the next or previous PR |
| `RET` | Open the selected PR |
| `C-c n` / `C-c p` | Fetch the next or previous page of up to 100 PRs |
| `g` | Refresh the current page (`gr` in Evil) |
| `c` | Switch between Open and Closed (includes merged PRs) |
| `f` | Filter by author (display name or GitHub login) or title; enter blank text to clear |
| `s` | Toggle newest/oldest first by PR creation date |

The mode line shows the current page. Changing the sort order or switching between Open and Closed returns to page 1. The Author column shows the GitHub display name when available and the login otherwise. Filters match literal text, ignoring case, and apply only to the current page. You can keep paging even when the filter hides every row.

`gh` resolves the GitHub repository from the clone. Opening a PR fetches missing commit objects without checking out a branch or changing your working tree. It prefers a matching SSH fetch remote, so your existing SSH key can be used. Otherwise Git fetches over HTTPS with `gh` available as a credential helper for that command only. Listing PRs still requires GitHub API authentication, even when fetching over SSH.

The commit list and diff views show the PR's status: **Open**, **Closed**, or **Merged**. Open PRs also show **Approved** or **Changes requested** when any reviewer's latest approval or change request has that outcome; both labels can appear. Press `g` (`gr` in Evil) in the commit list or unified diff to refresh these indicators without changing the commits under review or discarding inline drafts. Reopen the PR to review newer commits.

In the commit list:

| Key | Action |
| --- | --- |
| `n` / `p` | Move to the next or previous commit |
| `RET` | Compare the selected commit against its first parent |
| `r` | Review the highlighted commit rows, or pick the first and last commits if nothing is selected |
| `g` | Refresh the PR status (also available in unified diff) |
| `a` | Compare the PR head against the merge base |
| `v` | Toggle the view for the next comparison |
| `S` | Submit a GitHub review |
| `C-c C-o` | Open the PR on GitHub (also available in the unified diff) |

To review a range without prompts, select commit rows and press `r`. In Evil, press `V`, extend the selection with `j` or `k`, then press `r`. A range compares the top commit's first parent to the bottom commit (both rows are included). The first commit must be an ancestor of the last; any changes merged between those snapshots are included.

- **Unified (default):** See all changed files in a single patch. Emacs shows the current file’s repository-relative path in the echo area as you move. Use `]c` / `[c` to jump to the next or previous block of added or removed lines, skipping folded sections. `M-n` / `M-p` still jump between hunk headers. Press `TAB` on a file or hunk header to fold or unfold it (`za` in Evil). `Shift-TAB` cycles between file headers only, all headers, and the full diff. Press `q` to return to the commit list.
- **Side by side:** Pick a changed file to see the before and after versions in Ediff. Use `n` / `p` in the Ediff control window to move between differences and `q` to return. Use unified view for binary files, submodules, renames, and permission-only changes.

In a unified diff, press `C-c C-j` (`M-x pr-review-visit-change`) to open the current file on GitHub. From a hunk in a single-commit or whole-PR diff, it also jumps to the line at point. From a multi-commit range, it opens the file in the full **Files changed** view if the file appears there. `C-c C-o` still opens the PR overview.

### Evil keys

When Evil is enabled, the PR list, commit list, and unified diff start in Normal state. Use `j` / `k` to move and `q` to go back. `RET` opens a PR or commit as usual. Use `gr` to refresh the PR list or the current PR status (`gg` still goes to the top), `r` / `a` / `v` for the commit-list actions above, and `]c` / `[c` for the next or previous visible change block. Side-by-side view keeps Ediff’s own bindings.

### Submit a review

**Inline comments:** From the commit list, press `a` in unified view to open the whole PR. Move to a diff line and press `C-c C-c` (`M-x pr-review-comment-at-point`). To attach one comment to several lines, select them first (for example, with Evil’s linewise Visual mode, `V`), then press `C-c C-c`. The selection must stay in one hunk. Select removed lines separately from added or unchanged context lines.

Repeat on as many lines, selections, or files as needed. To edit a draft, run the command again on the same line or range; clear the text to remove it. Drafts are kept in memory, not posted individually.

Press `S` (also in Evil) or run `M-x pr-review-submit` from the commit list or unified diff. Choose **Comment**, **Approve**, or **Request changes**, then confirm to send the review and all its inline drafts together. A review body is required for change requests and comments without inline drafts. Use `C-q C-j` to insert a newline in a body.

Reviews reference the PR head recorded when you opened it. Reopen the PR to review newer commits. Submission requires a `gh` account with permission to review the PR.

## Tests

```sh
emacs -Q --batch -L . -l test/pr-review-test.el -f ert-run-tests-batch-and-exit
```

Tests use local Git repositories and a stubbed `gh` response; no GitHub account or network access is needed.
