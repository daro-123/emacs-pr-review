# PR Review for Emacs

Review a GitHub pull request from a local clone without checking it out. Compare a single commit, a range, selected commits, or the whole PR in a unified diff or side-by-side Ediff.

## Setup

Requires Emacs 29.1+, Git 2.30+, the GitHub CLI (`gh`), and the `diff` executable for Ediff. Run `gh auth login` first. Use a local clone with enough history to find the PR's merge base.

Install `pr-review.el` with `M-x package-install-file`, or add it to your init file:

```elisp
(add-to-list 'load-path "/path/to/emacs-git")
(require 'pr-review)
```

An empty PR list shows **Loading pull requests…** or **Searching pull requests…**. When content is already visible, look in the buffer header for progress while opening a PR, finding a line’s history, loading commits or diffs, searching, or refreshing results. A spinner appears for longer requests. The indicator disappears when the request finishes, fails, or is cancelled.

## Display and shortcuts

Press `?` in a list or unified diff for an aligned guide to navigation, review, submission and display shortcuts for that view. This also works in Evil Normal state, where it replaces backward search in these buffers.

To show context-sensitive shortcuts at the start of the mode line, add this to your configuration:

```elisp
(setq pr-review-show-shortcuts t)
```

Tables, unified PR diffs and local diffs use the tab line for review context, leaving the header for column labels or the current file. Existing tab bars are left alone: context falls back to the mode line in lists and the file header in PR and local diffs. PR states use symbols and text, with ASCII fallbacks. Recent dates show elapsed time (for example, `2h ago`); hover for the timestamp or press `\` for the calendar date. Dates 90 days or older use `YYYY-MM-DD`.

Tables highlight the current row and put titles and commit subjects before authors and dates. As the window narrows, the date disappears first, then the author. Commit hashes start at eight characters and expand to distinguish the loaded commits. Hover over a shortened field, or press `C-c C-e` (`M-x pr-review-show-row`) in any list to echo the complete row, including hidden fields and the full timestamp when available. This also works in terminals and Evil. Press `\` to expand all rows. Wrapped list entries use a hanging indent. To customize colors, run `M-x customize-group RET pr-review RET`.

Window resizing and Emacs text scaling (`C-x C-+`, `C-x C--`, `C-x C-0`) refit tables, diff headings and draft cards. When two windows show the same buffer, the shared layout fits the narrower window. The tab and header lines use their own font sizes.

The PR list context highlights active filters and shows the state, result count, page (`P1`, `P2`, …), and repository. Only non-default sorting is labeled. The PR number and title appear alongside the status. **Changes requested** takes priority over **Approved** when space is tight. The commit mode line shows draft and mark counts, the number of selected commits, and **Ediff** when selected. In narrow windows, `[…]` indicates background work.

## Find the PR for a source line

In a file from a local Git clone, put the cursor on a line and run `M-x pr-review-at-point`. It runs Git blame and GitHub lookup in the background to find the commit that last changed the line, then opens its GitHub PR in Emacs. If GitHub reports several PRs, pick one from the prompt.

Uncommitted lines (including unsaved edits) have no PR. The command reports when GitHub has no PR association for the commit; it doesn’t search open PRs for proposed edits to the same line.

## Review the current branch

Run `M-x pr-review-branch-commits` in a local clone to list commits reachable from `HEAD`, newest first. This includes merged history, not just commits ahead of the upstream branch. No GitHub connection is needed.

- `RET` opens a commit’s unified diff across all files. `q` returns to the list.
- `r` reviews the selected rows. With a filter active, only the visible rows in the selection are included. For example, filter by author, then use `V`, `j`/`k`, and `r` in Evil to review just that author’s commits.
- `f` searches the full history by author name or title (case-insensitive substring). Choose **clear** to reset.
- `C-c n` loads older commits from the same snapshot, up to 200 at a time. `g` (`gr` in Evil) refreshes from `HEAD` and retains the filter.

## Review nonconsecutive commits

In a PR commit list, branch history, or Dired history, use these keys (also in Evil):

| Key | Action |
|---|---|
| `m` / `u` | Mark / unmark the current commit and advance one row |
| `M` | Mark all visible, loaded commits, keeping any hidden marks |
| `U` | Clear all marks, including hidden ones |
| `r` | Review the active selection first, otherwise all marks, otherwise prompt for an inclusive range |

Marked rows are highlighted and show `✓` (or `*`) in a dedicated column before the hash. They survive branch filter changes and loading more pages. The mode line counts marks and reports how many are hidden. For example, filter by title, press `M`, change the filter, mark more rows, then press `r`. Loading another page does not automatically mark it. Refreshing to a different branch tip clears marks.

Unfiltered selections and prompted ranges still compare endpoints, including intervening changes. For marks and filtered selections, consecutive commits use the normal range diff. Otherwise, `pr-review` replays each selected commit’s first-parent changes in ancestry order using a temporary Git index (`sh` and `mktemp` required). This leaves your branch, index, and working files untouched. Dired reviews stay limited to the original path. If a patch needs a skipped change and cannot apply, the review shows separate patches in one unified buffer instead. These combined and stacked views have no matching GitHub comparison for `C-c C-j`.

## Review local changes

Run `M-x pr-review-changes` to list staged, unstaged and untracked files on disk. Files are grouped by state with a count above each group. Headings are not selectable rows. A partially staged file has two rows. Long paths lose the outer directories first, keeping the filename and nearest parents visible. Press `C-c C-e` for the full path and state, or `\` for unshortened rows with individual state labels. The **Type** column uses color-coded Git status codes (`M` modified, `A` added, `D` deleted, `?` untracked). Renames appear as a deletion and an addition.

Press `f` to show **all**, **staged**, **unstaged** or **untracked** rows without rerunning Git. `g` (`gr` in Evil) refreshes the list. Press `a` (`M-x pr-review-all-changes`) to review **all listed files in one unified diff**. For example, choose `f` → **unstaged**, then `a` to see every unstaged edit together. In the **all** view, file headers and `C-c C-p` jump targets include the state, so you can distinguish the staged and unstaged patches for the same file. Use `]c` / `[c` to move between changes and `q` to return.

`RET` loads only that row’s patch: staged compares `HEAD` to the index, unstaged compares the index to the working tree, and untracked shows the file as new. `q` returns to the list.

Inside a local diff, press `Shift+RET` or `C-c C-j` (`pr-review-visit-change`) to open the working-tree file at the corresponding line. The header follows point and shows the state and path, for example `[unstaged] my-repo/src/main.el`. Removed lines jump to the deletion position. Staged patches use the index line number, so additional edits can shift the location. Deleted files are not recreated.

To update several files at once, select rows with an Emacs region (`C-SPC` and move) or Evil Visual Line (`V` then `j` / `k`). Press `s` to stage the selected unstaged and untracked rows, or `u` to unstage the selected staged rows. Other rows are skipped. Without a selection, both keys act on the current row.

`s` (`pr-review-stage-file`) stages whole files as saved on disk. With `u` (`pr-review-unstage-file`), newly added files become untracked again; previously committed files stay tracked. Neither command edits or deletes working-tree files. The list refreshes automatically and keeps your filter.

## Show commit changes from Dired

In Dired, put point on a file or directory and run `M-x pr-review-dired-history`. The commit list shows the hash, date, author, and subject for commits reachable from `HEAD` that affected that path. A directory includes all files beneath it. Press `RET` on a commit to see only its changes for the selected path, then `q` to go back to the list. Press `q` again to return to Dired. The history doesn’t follow renames or show uncommitted changes, and no GitHub connection is needed.

History loads in the background, 200 commits at a time. Press `C-c n` (`M-x pr-review-history-next-page`) to append older commits. Pages use the `HEAD` from when you opened history. Reopen history from Dired to see new commits.

To compare a range in Dired history, select rows and press `r` (`M-x pr-review-range`). In Evil, use `V` to select rows, then press `r`. Without a selection or marks, choose the older commit first and the newer commit second. Both endpoints are included, and the diff stays limited to the original file or directory. The older commit must be an ancestor of the newer one.

In the history list or its unified diff, `C-c C-o` uses `gh` to look up the PR for the selected commit, or the newest commit in a displayed range. If GitHub reports several PRs, choose one; if it reports none, no browser page opens.

In a Dired history diff, `C-c C-j` opens the file at point on GitHub, even if the commit has no associated PR. It opens the commit page for one commit or the comparison for a range. The commits must be available on GitHub. A multi-commit range starting at the root commit has no parent to compare against, so its diff is only available locally.

## Review a PR

From a buffer in the repository, run `M-x pr-review-list`. It starts with open PRs, including drafts, newest first. If you already know the PR number, run `M-x pr-review` to open it directly.

| Key | Action |
| --- | --- |
| `n` / `p` | Move to the next or previous PR |
| `RET` | Open the selected PR in Emacs |
| `C-c C-o` | Open the selected PR on GitHub |
| `C-c n` / `C-c p` | Fetch the next or previous page of up to 100 PRs |
| `g` | Refresh the current page (`gr` in Evil) |
| `c` | Switch between Open and Closed (includes merged PRs) |
| `f` | Filter by `author`, `title`, `login`, `github-title`, or `my-feedback`; select `clear` or enter blank text to clear |
| `s` | Toggle newest/oldest first by PR creation date |

On an uncached, unfiltered page, the list loads one window of PRs first (15–50 rows). You can open those rows while the rest of the 100-row page loads. If the first batch fills the page or exhausts the results, no second request is needed. Otherwise, the first rows appear sooner at the cost of one extra GitHub request. Reopening the list while it loads reuses that request.

Emacs keeps up to 32 recent repository lookups and complete pages in memory, even after you kill the list buffer. Pages less than 60 seconds old reopen without a GitHub request. Older pages stay visible during a background refresh and if it fails. Press `g` (`gr` in Evil) to refresh immediately, including after switching GitHub accounts. Changing the clone's remote URLs or `GH_REPO` selects a separate cache when you reopen the list.

The PR list context shows the current page. Changing or clearing a filter, changing the sort order, or switching between Open and Closed returns to page 1. The Author column shows the GitHub display name when available and the login otherwise. Author (name or login) and title filters match literal text, ignoring case. Filtered pages contain up to 100 matches: the package fetches more GitHub batches as needed. Filters with few matches can take longer because they scan more PRs.

For large repositories, use `login` (exact GitHub username) or `github-title` (GitHub phrase search). GitHub filters these before sending results, so Emacs requests only the selected page. GitHub search uses its own matching rules, can lag behind recent updates, and limits a query to the first 1,000 results. Use `author` or `title` for exhaustive substring matching.

List loading, paging, sorting, filtering, and opening a PR by number run GitHub commands in the background. Local filter matches appear batch by batch and can be opened immediately. The header shows **Searching…** and the number of matches so far. Change pages once the search finishes, or choose a new filter or `clear` to replace it. If the search fails, the last complete list is restored.

`my-feedback` shows open PRs where the signed-in `gh` account posted a conversation or review comment or requested changes, regardless of who opened the PR. An approval without a comment does not count. This looks at feedback history, not just the current review status. Selecting it from Closed switches to Open; switching to Closed clears it. Older feedback is checked in batches of up to ten PRs and cached until you refresh with `g`.

`gh` resolves the GitHub repository from the clone. `RET` uses the repository already shown in the PR list. After a PR opens successfully, Emacs remembers its revisions for that clone until you refresh or restart Emacs, even if you kill the review buffer. Reopening a live, cached review skips revision checks. If you killed its buffer, Emacs checks for local revisions before rebuilding it. Otherwise, `RET` checks for the latest revisions and fetches any missing objects in the background. The header shows **Loading PR #…** while it waits. Opening a PR fetches missing commit objects without checking out a branch or changing your working tree. It prefers a matching SSH fetch remote, so your existing SSH key can be used. Otherwise Git fetches over HTTPS with `gh` available as a credential helper for that command only. Listing PRs still requires GitHub API authentication, even when fetching over SSH.

The commit list and diff views show the PR's status: **Open**, **Closed**, or **Merged**. Open PRs also show **Approved** or **Changes requested** when any reviewer's latest approval or change request has that outcome; both labels can appear. These labels load in the background after the commit list opens. Press `g` (`gr` in Evil) to refresh in the background. In the PR list, it reloads the current page and shows **Refreshing list…**. In the commit list or unified diff, it shows **Refreshing PR status…** and updates the status in both views without changing the commits or inline drafts. Refreshing clears the relevant reopen cache; reopen the PR to review newer commits.

The **Created** column uses the PR creation time in UTC. The commit **Date** column uses the author date in its recorded time zone, alongside the Git **Author** name. Both columns show relative dates for recent entries and calendar dates in plain text.

In the commit list:

| Key | Action |
| --- | --- |
| `n` / `p` | Move to the next or previous commit |
| `RET` | Compare the selected commit against its first parent |
| `r` | Review highlighted rows, marked commits, or a prompted range |
| `g` | Refresh the PR status (also available in unified diff) |
| `a` | Compare the PR head against the merge base |
| `v` | Toggle the view for the next comparison |
| `S` | Submit a GitHub review |
| `C-c C-o` | Open the PR overview on GitHub |

To review a range without prompts, select commit rows and press `r`. In Evil, press `V`, extend the selection with `j` or `k`, then press `r`. A range compares the top commit's first parent to the bottom commit (both rows are included). The first commit must be an ancestor of the last; any changes merged between those snapshots are included.

- **Unified (default):** Git generates the patch in the background. Selecting another comparison from the same list cancels the previous one. The diff header prioritizes the filename over directories, review status, and draft counts. Use `]c` / `[c` to jump to the next or previous block of added or removed lines, skipping folded sections. `M-n` / `M-p` still jump between hunk headers. Press `TAB` on a file or hunk header to fold or unfold it (`za` in Evil). In any unified review diff, `C-c TAB` (`M-x pr-review-toggle-all-folds`, Evil `zA`) collapses all files, or expands everything if all files are collapsed. `Shift-TAB` cycles between file headers only, all headers, and the full diff. Press `q` to return to the commit list.
- **Side by side:** Pick a changed file to see the before and after versions in Ediff. Use `n` / `p` in the Ediff control window to move between differences and `q` to return. Use unified view for binary files, submodules, renames, and permission-only changes.

**Side-by-side from a unified diff:** Press `C-c C-v` (`M-x pr-review-ediff-file`) on a changed text file to compare it in Ediff. Press `q` in the Ediff control window to return to your place. This works in PR, history and local diffs. For unstaged and untracked files, Ediff reads the current copy on disk.

**File overview:** Press `C-c TAB` to collapse the diff into a list of files. The highlighted heading follows point. Headings put the bold filename before its muted parent directories, with nonzero addition and deletion counts on the right and draft counts in brackets when present. Hover for the full path. Git change types (`A` added, `M` modified, `D` deleted, `R` renamed, `C` copied, `B` binary) are separate from local staging labels. Rename headings show both paths when they fit; permission-only changes show the old and new modes. The header shows the current file position and its counts, or totals when all files are folded. Counts refer to displayed patch sections, so staged and unstaged changes to the same file count separately. `TAB` expands the file at point.

**Reading a hunk:** Blue headers show old and new source ranges, function context and the hunk number within the file. A new file’s only hunk header stays out of the way until you navigate to it or fold the hunk. The gutter shows both source line numbers on unchanged lines, only the old number on deletions and only the new number on additions. The current hunk header and source numbers are emphasized. The gutter hides below 64 columns; set `pr-review-show-line-numbers` to `nil` to disable it. Use `C-c C-k` (`M-x pr-review-compact-mode`) to hide the number gutter and gaps between files in this buffer. These annotations do not change the patch you copy.

Review buffers use subtle addition and removal backgrounds and Emacs’s hunk-only syntax highlighting, which can be incomplete without surrounding code or a suitable major mode. Trailing whitespace on added lines is highlighted; missing-newline notices are muted. For smoother scrolling, patches over 200,000 characters skip automatic word highlighting. Press `C-c C-b` (`diff-refine-hunk`) to highlight changed words in the current hunk at any size. Before opening a diff, set `pr-review-auto-refine` to a different character limit, `nil` for manual only, or `t` for all patches. Automatic highlighting still respects Emacs’s per-hunk `diff-refine-threshold`. Customize the `pr-review` face group (for example `pr-review-file-header`, `pr-review-active-file`, `pr-review-hunk`, `pr-review-active-hunk`, `pr-review-plus`, `pr-review-minus` and `pr-review-refined-added`) without affecting other Diff buffers.

**Review progress:** In a whole-PR unified diff (`a`), press `x` to mark or unmark a file as reviewed. `]r` and `[r` go to the next and previous unreviewed headings, including folded files. Reviewed filenames dim and the checkbox updates both in the heading and above the patch. The progress bar and percentage appear alongside the count when space permits. Set `pr-review-auto-collapse-reviewed` to `t` to fold files as you mark them. Scrolling, jumping and folding never change review progress. `File 201/203` shows your position; `Reviewed 0/203` counts only files marked with `x`. The PR commit list and its whole diff share the **Reviewed** count in memory for the same merge base and PR head. It resets when either revision changes and is not sent to GitHub. These shortcuts also work in Evil Normal state.

In a unified diff, press `C-c C-p` (`M-x pr-review-jump-to-file`) and type part of a filename or path. Repeated paths in stacked patches have numbered choices. Select a match to unfold that file’s patch and jump to its first added or removed line in the current diff, without opening the working-tree file. For a patch with no changed lines, such as a pure rename, the jump stops at the file’s diff header. This works in Emacs and Evil.

Press `C-c C-o` (`M-x pr-review-visit`) in a unified PR diff to open the PR overview on GitHub, whether you’re viewing one commit, a range, or the whole PR.

In any unified diff, `C-RET` (`M-x pr-review-visit-before-file`) opens the read-only file **before** the change at the old-side line. For ranges this is the starting snapshot, for staged changes it is HEAD, and for unstaged changes it is the index. Deleted files are available; new files have no previous version.

In a read-only before or after snapshot, press `C-c b` (`M-x pr-review-blame`) to open Git blame at the same line. With Magit installed, committed snapshots show inline `magit-blame-addition` annotations using your Magit settings. Press `q` to stop blaming. Without Magit, or for index snapshots and unsaved edits, blame opens in a separate buffer. `M-x pr-review-at-point` looks up the line’s PR using the same revision. `pr-review-visit-after-file` is an alias for `pr-review-visit-file` (`RET`). In a working file, use `M-x pr-review-blame` directly. Index snapshots use their contents against HEAD; newly added files without HEAD history and synthetic combined selections have no commit history to blame.

`RET` opens the reviewed file at the new-side line: the commit, range endpoint, PR head, combined replay tree, or individual commit in a stacked patch. These snapshots are read-only. Local staged patches use the index; unstaged and untracked patches open the working file. `Shift+RET` always opens the editable working-tree file (`C-u RET` if your terminal cannot distinguish Shift+Return). Later edits can shift the line number. Missing files are not recreated.

Press `C-c C-j` (`M-x pr-review-visit-change`) in a PR or history diff to open the file at point on GitHub. From a hunk in a single-commit or whole-PR diff it also targets the line at point, except in a Dired merge patch where the local changes can be shown against several parents. A multi-commit range opens at the file header in the exact comparison: the first selected commit’s parent through the last selected commit.

### Plain-text view

Press `\` (`M-x pr-review-plain-text-mode`) in the PR list, either commit list, or a unified diff to toggle plain text for that buffer. Lists keep the same colors, column order, and short hashes. Long subjects and names expand instead of being clipped, and hidden metadata appears at the end of the row. Diffs drop syntax coloring and show original Git file headers and metadata instead of compact summaries. Long lines wrap, and review commands such as `RET` and inline comments still work. Press `\` again to restore the normal view. This also works in Evil Normal state; Ediff keeps its own display.

### Evil keys

When Evil is enabled, the PR list, commit list, and unified diff start in Normal state. Use `j` / `k` to move and `q` to go back. `RET` opens a PR or commit as usual. Use `gr` to refresh the PR list or the current PR status (`gg` still goes to the top), `r` / `a` / `v` for the commit-list actions above, and `]c` / `[c` for the next or previous visible change block. Side-by-side view keeps Ediff’s own bindings.

### Submit a review

**Published threads:** In a whole-PR unified diff, press `C-c t` (`M-x pr-review-toggle-threads`) to fetch GitHub review threads in the background with `gh`. Press it again to cancel loading or hide the threads. Opening a diff does not fetch threads. Replies appear together below their line (first 100 comments per thread). Outdated, file-level and unmatched threads are skipped. Reopen the PR if its head changed. Published comments are separate from your drafts and never included in a submission.

**Inline comments:** From the commit list, press `a` in unified view to open the whole PR. Move to a diff line and press `C-c C-c` (`M-x pr-review-comment-at-point`). To attach one comment to several lines, select them first (for example, with Evil’s linewise Visual mode, `V`), then press `C-c C-c`. The selection must stay in one hunk. Select removed lines separately from added or unchanged context lines.

Repeat on as many lines, selections, or files as needed. To edit a draft, run the command again on the same line or range; clear the text to remove it. Drafts appear in cards below the last commented line with a line number or range and an edit hint. Wrapping preserves code indentation, repeated spaces and explicit line breaks, and splits long tokens without changing the saved comment. Multiline ranges are underlined. Folding the file or hunk hides the card without deleting it. Drafts and published threads have a fringe marker in graphical Emacs or a dot beside the line in a terminal. Plain-text mode hides these annotations without deleting them. Drafts are kept in memory, not posted individually.

Press `S` (also in Evil) or run `M-x pr-review-submit` from the commit list or unified diff. Choose **Comment**, **Approve**, or **Request changes**, then confirm to send the review and all its inline drafts together. A review body is required for change requests and comments without inline drafts. Use `C-q C-j` to insert a newline in a body.

Reviews reference the PR head recorded when you opened it. Reopen the PR to review newer commits. Submission requires a `gh` account with permission to review the PR.

## Tests

```sh
emacs -Q --batch -L . -l test/pr-review-test.el -f ert-run-tests-batch-and-exit
```

Tests use local Git repositories and a stubbed `gh` response; no GitHub account or network access is needed.
