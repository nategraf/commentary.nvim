# 📝 commentary.nvim

[![Neovim](https://img.shields.io/badge/Neovim-0.10+-green.svg?style=flat-square&logo=neovim)](https://neovim.io)
[![MIT License](https://img.shields.io/badge/License-MIT-yellow.svg?style=flat-square)](https://opensource.org/licenses/MIT)
[![GitHub release](https://img.shields.io/github/v/release/nategraf/commentary.nvim?style=flat-square)](https://github.com/nategraf/commentary.nvim/releases)

Dead simple code reviews in Neovim designed for AI pair programming.

Add comments to any line or code block, export as structured Markdown, and paste to Claude, ChatGPT, or any AI assistant. They'll understand exactly what needs fixing.

commentary.nvim is a fork of [code-review.nvim](https://github.com/choplin/code-review.nvim).

## 📸 Screenshots

<table>
  <tr>
    <td width="50%">
      <img src="assets/screenshot/1_add_comment.png" alt="Add Comment" />
      <p align="center"><b>1. Add comments with Markdown</b></p>
    </td>
    <td width="50%">
      <img src="assets/screenshot/2_preview.png" alt="Preview" />
      <p align="center"><b>2. Preview all comments</b></p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="assets/screenshot/3_copy_to_clipboard.png" alt="Copy to Clipboard" />
      <p align="center"><b>3. Copy all comments with one command</b></p>
    </td>
    <td width="50%">
      <img src="assets/screenshot/4_ai_understands_all.png" alt="AI Understands" />
      <p align="center"><b>4. Just paste - AI understands everything</b></p>
    </td>
  </tr>
</table>

## ✨ Features

- 🎯 **Instant feedback** - Comment on any line or code block with `<leader>rc`
- 📝 **Rich formatting** - Write proper reviews with Markdown support
- 🤖 **AI-ready export** - Share reviews with Claude, ChatGPT in one copy
- 👁️ **Smart navigation** - Jump between comments, view at cursor
- ✏️ **Live preview** - See and edit all your comments in one place
- 🔍 **Find comments** - List all with `<leader>rl` using Telescope, fzf, or quickfix
- 💬 **Thread discussions** - Keep replies grouped with their comments
- 🐙 **Pull requests** - Read review comments from GitHub beside the code with `<leader>rg`, and send your own as a review

## 📦 Installation

### Using [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  'nategraf/commentary.nvim',
  config = function()
    require('commentary').setup()
  end,
}
```

### Using [packer.nvim](https://github.com/wbthomason/packer.nvim)

```lua
use {
  'nategraf/commentary.nvim',
  config = function()
    require('commentary').setup()
  end,
}
```

## 🚀 Quick Start

1. **Add a comment**: `<leader>rc` on any line or visual selection

   - Write your feedback in Markdown
   - Press `<C-CR>` to submit

2. **Preview all comments**: `<leader>rp` to see your complete review

3. **Copy to clipboard**: `<leader>ry` to copy everything

4. **Paste to AI**: Just paste in Claude, ChatGPT, or any AI assistant

That's it! Your AI will understand all your feedback perfectly.

In Neovim, `:help commentary.nvim` has the keys, commands and options.

## 🛠️ Configuration

`:help commentary-options` explains each option.

<details>
<summary>Click to see default configuration</summary>

```lua
require('commentary').setup({
  ui = {
    input_window = {
      width = 80,
      height = 1,
      max_height = 20,
      border = "rounded",
      title = " Add Comment (C-CR to submit) ",
      title_pos = "center",
    },
    preview = {
      split = "vertical",
      vertical_width = 100,
      horizontal_height = 20,
      float = {
        width = 0.85,
        height = 0.8,
        border = "rounded",
        title = " Review Preview ",
        title_pos = "center",
      },
    },
    signs = {
      enabled = true,
      text = "┃",
      texthl = "CommentarySign",
      linehl = "",
      numhl = "",
    },
    virtual_text = {
      enabled = true,
      prefix = " 󰆉 ",
      hl = "CommentaryVirtualText",
    },
    margin = {
      enabled = false,
      width = 34,
      max_width = 60,
      text_width = 100,
      max_lines = 4,
      min_text_width = 80,
      narrow = "eol",
    },
  },
  output = {
    date_format = "%Y-%m-%d %H:%M:%S",
    save_dir = nil,
    format = "detailed",
  },
  comment = {
    anchor = { context_lines = 3 },
    storage = {
      backend = "memory",
      file = { dir = ".commentary" },
    },
    auto_copy_on_add = false,
  },
  forge = {
    refresh_seconds = 300,
  },
  notifications = {
    enabled = true,
    max_preview_length = 80,
  },
  integrations = {
    thread_sort = "activity",
    delete_threads_key = "<C-g>",
    stage_key = "<C-a>",
    submit_key = "<C-y>",
    finish_key = "<C-e>",
  },
  keymaps = {
    add_comment = "<leader>rc",
    add_file_comment = "<leader>rf",
    show_comment = "<leader>rs",
    show_comment_left = "<leader>rwh",
    show_comment_below = "<leader>rwj",
    show_comment_above = "<leader>rwk",
    show_comment_right = "<leader>rwl",
    reply_comment = "<leader>rr",
    edit_comment = "<leader>re",
    stage_comment = "<leader>ra",
    submit_comment = "<leader>ru",
    finish_review = "<leader>rv",
    delete_comment = "<leader>rd",
    previous_comment = "[r",
    next_comment = "]r",
    list_comments = "<leader>rl",
    new_topic = "<leader>rt",
    overview = "<leader>ro",
    fetch = "<leader>rg",
    preview = "<leader>rp",
    copy = "<leader>ry",
    save = "<leader>rw",
    clear = "<leader>rx",
  },
})
```

</details>

## 🔧 Advanced Configuration

<details>
<summary>Custom Keymaps and Autocmds</summary>

### Manual Keymap Setup

If you prefer to set up keymaps manually instead of using the `keymaps` config:

```lua
require('commentary').setup({
  keymaps = false,  -- Disable automatic keymaps
})

-- Set up your own keymaps
local cr = require('commentary')
vim.keymap.set({'n', 'v'}, '<leader>rc', cr.add_comment, { desc = "Add review comment" })
vim.keymap.set('n', '<leader>rf', cr.add_file_comment, { desc = "Add review comment on the file" })
vim.keymap.set('n', '<leader>rp', cr.preview, { desc = "Preview review" })
vim.keymap.set('n', '<leader>rw', cr.save, { desc = "Save review to file" })
vim.keymap.set('n', '<leader>ry', cr.copy, { desc = "Copy review to clipboard" })
vim.keymap.set('n', '<leader>rs', cr.show_comment_at_cursor, { desc = "Show comment at cursor" })
vim.keymap.set('n', '<leader>re', cr.edit_comment_at_cursor, { desc = "Edit comment at cursor" })
vim.keymap.set('n', '<leader>rx', cr.clear, { desc = "Clear all comments" })
```

### Buffer-Specific Keymaps

`<leader>rwh`, `<leader>rwj`, `<leader>rwk`, and `<leader>rwl` show the thread
at the cursor in a left, below, above, or right split. `<leader>rs` still opens
a float. Multiple threads use the same chooser in either layout. These mappings
share a prefix with `<leader>rw` (save review), so the shorter mapping waits for
`timeoutlen`; all mappings can be customized or disabled in `keymaps`.

You can set up keymaps for specific commentary buffers using autocmds:

```lua
-- Comment input buffer keymaps
vim.api.nvim_create_autocmd('User', {
  pattern = 'CommentaryInputEnter',
  callback = function(ev)
    local buf = ev.data.buf
    local cr = require('commentary')
    local funcs = cr.get_input_buffer_functions(buf)

    -- Submit with C-CR in both insert and normal mode
    vim.keymap.set({'i', 'n'}, '<C-CR>', funcs.submit, { buffer = buf })
    -- Close with q in normal mode (prompts for unsaved changes)
    vim.keymap.set('n', 'q', funcs.cancel, { buffer = buf })
  end
})

-- Preview buffer keymaps
vim.api.nvim_create_autocmd('User', {
  pattern = 'CommentaryPreviewEnter',
  callback = function(ev)
    local buf = ev.data.buf
    -- Custom keymaps for preview buffer
    vim.keymap.set('n', '<leader>q', '<cmd>close<CR>', { buffer = buf })
    vim.keymap.set('n', '<C-s>', function()
      vim.cmd('write')  -- Save edits
      require('commentary').save()  -- Save to file
    end, { buffer = buf })
  end
})

-- Comment view buffer keymaps
vim.api.nvim_create_autocmd('User', {
  pattern = 'CommentaryCommentsEnter',
  callback = function(ev)
    local buf = ev.data.buf
    vim.keymap.set('n', '<leader>q', '<cmd>close<CR>', { buffer = buf })
    vim.keymap.set('n', 'q', '<cmd>close<CR>', { buffer = buf })
  end
})
```

Comment input buffers also support normal write commands: `:w` saves without
closing and `:wq` saves and closes. Closing a modified input asks whether to
save, discard, or cancel; blank new inputs and unchanged edits close without a
prompt. Plain `q` closes input and comment-view windows; it does not silently
save edits. Escape is not mapped to close: it retains native mode and motion
cancellation behavior. In input and comment-view buffers, `gf` and `<C-w>f` open the file
under the cursor in a split; closing that split returns focus to the Commentary
window.

### Available User Events

- `CommentaryInputEnter` - Fired when comment input window opens
  - `ev.data.buf` - Buffer number
  - `ev.data.win` - Window number
- `CommentaryPreviewEnter` - Fired when preview window opens
  - `ev.data.buf` - Buffer number
- `CommentaryCommentsEnter` - Fired when comment list window opens
  - `ev.data.buf` - Buffer number
- `CommentaryCommentsChanged` - Fired whenever comments change
  - `ev.data.source` - Change origin (`editor`, `storage`, or a caller-supplied source such as `github`)
  - `ev.data.added` - Newly loaded comments
  - `ev.data.removed` - Comments no longer present in storage
  - `ev.data.updated` - Entries containing the comment state before and after an edit

### Helper Functions

```lua
-- Check if a buffer is a commentary buffer
local function is_commentary_buffer(bufnr)
  bufnr = bufnr or 0
  local name = vim.api.nvim_buf_get_name(bufnr)
  return name:match("^commentary://") ~= nil
end
```

</details>

## 📝 All Features

### Available Commands

| Command                      | Default Keymap | Description                                                 |
| ---------------------------- | -------------- | ----------------------------------------------------------- |
| `:CommentaryComment [lines]` | `<leader>rc`   | Add comment at cursor/selection with optional context lines |
| `:CommentaryFileComment`     | `<leader>rf`   | Add a comment on the current file as a whole                |
| `:CommentaryShowComment`     | `<leader>rs`   | Show comments at cursor position                            |
| `:CommentaryList [sort]`     | `<leader>rl`   | List threads by `activity` or `file`                         |
| `:CommentaryTopic`           | `<leader>rt`   | Start a topic: a thread that is not about a file            |
| `:CommentaryOverview`        | `<leader>ro`   | Show the topics, and what waits for you                     |
| `:CommentaryFetch [pull]`    | `<leader>rg`   | Fetch the review comments of a pull request                 |
| `:CommentaryStage`           | `<leader>ra`   | Stage the comment at the cursor for a review, or unstage it |
| `:CommentarySubmit`          | `<leader>ru`   | Send the comment at the cursor to the pull request alone    |
| `:CommentaryFinish`          | `<leader>rv`   | Send the staged comments as a review                        |
| `:[range]CommentaryReattach[!]` | —           | Reattach a thread here; `!` searches across the repository   |
| `:CommentaryRecover`        | —             | Search recent Git history for exact source snapshots        |
| `:CommentaryPreview`         | `<leader>rp`   | Open preview window with editable content                   |
| `:CommentarySave [path]`     | `<leader>rw`   | Save review to file                                         |
| `:CommentaryCopy`            | `<leader>ry`   | Copy review to clipboard                                    |
| `:CommentaryClear`           | `<leader>rx`   | Clear all review comments of the current repository         |
| `:CommentaryDeleteComment`   | `<leader>rd`   | Delete comment at cursor position                           |
| `:CommentaryEditComment`     | `<leader>re`   | Edit comment at cursor position                             |
| `:CommentaryReply`           | `<leader>rr`   | Reply to the comment at the cursor                          |
| `:CommentaryPreviousComment` | `[r`            | Jump to the previous attached comment in the current buffer |
| `:CommentaryNextComment`     | `]r`            | Jump to the next attached comment in the current buffer     |

### Visual Indicators

| Feature      | Default             | Description                  |
| ------------ | ------------------- | ---------------------------- |
| Sign column  | `┃`                 | Shows on all commented lines |
| Virtual text | `󰆉 Comment text...` | Shows first line of comment  |

### Lua API

| Function                                            | Description                             |
| --------------------------------------------------- | --------------------------------------- |
| `require('commentary').add_comment(lines)`         | Add comment with optional context lines |
| `require('commentary').add_file_comment()`         | Add a comment on the current file       |
| `require('commentary').show_comment_at_cursor()`   | Show comments at cursor                 |
| `require('commentary').list_comments()`            | List all comments                       |
| `require('commentary').preview()`                  | Open preview window                     |
| `require('commentary').save(path)`                 | Save to file                            |
| `require('commentary').copy()`                     | Copy to clipboard                       |
| `require('commentary').clear()`                    | Clear all comments                      |
| `require('commentary').delete_comment_at_cursor()` | Delete comment at cursor                |
| `require('commentary').edit_comment_at_cursor()`   | Edit comment at cursor                  |

### Comments on a Whole File

`<leader>rf` adds a comment about the file rather than a line of it. It gets
replies and appears in the pickers, the preview, and exports like any other, before
the comments on lines. In the file it is announced at the end of the first line
(or at the top of the margin), without a sign, and `[r` and `]r` pass over it.

To show, answer, edit, or delete it, use the usual keys on line 1. If that line
has comments of its own, you can choose between them. It follows the file when Git detects a rename;
`:CommentaryReattach` moves it to the current file.

### Visual Mode Selection

1. Enter visual mode: `v` or `V`
2. Select the code range
3. Press `<leader>rc` to add a comment to the selection

### Editing Reviews

Use `<leader>re` to edit a comment at the cursor. The existing text is loaded
into the comment input window. If a thread contains multiple comments, select
the root comment or reply to edit from the picker.

In the comment view opened by `<leader>rs`, `j` and `k` move by wrapped screen
lines. The configured edit, delete, and reply mappings act on the
specific thread comment under the cursor.

You can also edit the full review from the preview buffer:

The preview buffer is fully editable. You can:

- Modify comment text directly
- Delete entire comment sections
- Reorder comments
- Add a comment: `## path/to/file`, then `### Line 12` or `### File`, then the text
- Save with `:w` to update the review. Only what you edited is changed; if
  someone else changed the same comment meanwhile, theirs stays and you are told.
- Close with `<leader>q`

### Topics and the Overview

A topic is a thread that is not about a line or a file: a question to an agent, a
decision, a plan. `<leader>rt` starts one from anywhere; its first line is the title.

`<leader>ro` shows the Overview: where the pull request stands, the topics and the
latest threads on the code. Those that wait for you come first, marked `●`. `<CR>`
opens one. An open topic shows new comments as they come, so it can stay in a split
while an agent works. See `:help commentary-topics`.

### Thread Discussions

Comments automatically create discussion threads. You can:

- **Reply to comments**: Use `<leader>rr` to reply to existing comments
- **Create new threads**: Use `<leader>rc` to start a new thread on the same line
- **Delete a conversation tail**: Deleting a reply also deletes every later reply below it

### Comment List Picker

<img src="assets/screenshot/picker.png" alt="Comment List Picker" />

The `:CommentaryList` command (`<leader>rl`) automatically selects the best available picker:

By default, threads are ordered by their latest comment timestamp, with the
oldest at the top and the most recently active thread at the bottom and
initially selected. Set `integrations.thread_sort = 'file'` to group by file and
line instead. A custom comparator receives thread entries containing `id`,
`data`, and the computed `activity` timestamp; it should return `true` when its
first argument should appear above its second. Use `:CommentaryList file` for a
one-off file-and-line ordering without changing the configured default.

In Telescope, the preview is scrolled to the latest comment of the thread: all of
it, or its start if it is too long. `<C-u>` and `<C-d>` scroll it.

In Telescope or fzf-lua, press `<C-g>` to delete all marked threads, or the
current thread if none are marked. This removes each whole thread, including
all replies. The confirmation lists thread/comment counts and sample locations;
Cancel is the default. Configure `integrations.delete_threads_key` to change
the shortcut (for example, `<C-d>`).

`<C-a>` stages the marked threads or unstages them, `<C-y>` submits a comment
alone, and `<C-e>` finishes the review. See [Pull Requests](#pull-requests).

After confirmation, a message says how many threads and comments were deleted,
including any failures. Telescope stays open with the threads that remain, and
closes when there are none. fzf-lua closes.
Canceling keeps Telescope open with its selection intact; fzf-lua closes before
confirmation. Quickfix remains navigation-only.

1. **[Telescope](https://github.com/nvim-telescope/telescope.nvim)** (if installed)

   - Fuzzy search through comments
   - Live preview with syntax highlighting
   - Navigate with `j`/`k`, select with `<Enter>`

2. **[fzf-lua](https://github.com/ibhagwan/fzf-lua)** (if installed)

   - Fast fuzzy search
   - Full comment preview with Markdown highlighting
   - Navigate with `Ctrl-j`/`Ctrl-k`, select with `<Enter>`

3. **Quickfix** (fallback)
   - Native Vim list
   - `:cn`/`:cp` to navigate
   - `<Enter>` to jump to comment location

### Pull Requests

`:CommentaryFetch` (`<leader>rg`) shows the review comments of a pull request
together with your own. It finds the pull request of the checked out commit, also
from a fork; or name one, as in `:CommentaryFetch 123`. It needs
[`gh`](https://cli.github.com) with your login. Nothing is sent until you submit it.

- Threads follow their code like other comments. Outdated ones are shown where
  their code is now, if it is still there. Resolved threads, and comments on
  removed lines, are only in the list.
- Comments from GitHub cannot be changed here. Replies to them are stored with
  your own comments until you send them.
- The threads are cached in `.commentary/remote/`, a file for each pull request, and
  fetched again in the background when they are older than `forge.refresh_seconds`.
  Git ignores that folder, and it can always be deleted. Each worktree has its own.
- `:CommentaryOverview` (`<leader>ro`) shows where the pull request stands. Its
  description, general comments, and the verdicts and summaries of reviews are one
  topic. Long comments by bots in it are folded to one line, which `<Tab>` opens.
- Fetching and placing happens in a background process, so the editor never waits.

To send comments, stage them with `<leader>ra` and finish the review with
`<leader>rv`: comment, approve, request changes, or send them as drafts to finish on
the website. Only `<C-CR>` in the summary window submits it. `<leader>ru` submits one
comment alone. Local replies to a comment are
not sent with it. Once sent, a comment belongs to GitHub and cannot be changed here.
`:help commentary-submit` has the details.

A file in the cache has two lines of JSON: the pull request, and its threads.

### Side-by-side Review with diffview.nvim

<img src="assets/screenshot/diffview.png" alt="Code review with diffview.nvim" />

Perfect for PR reviews! Use commentary.nvim alongside [diffview.nvim](https://github.com/sindrets/diffview.nvim) to:

- Review diffs in split view
- Add comments while comparing changes
- See context from both old and new versions

## 📄 Output Format

Two output formats are available via `output.format` setting:

### Detailed Format (Default)

Full format with code context, timestamps, and headers:

````markdown
# Code Review

**Date**: 2024-01-30 14:30:00
**Total Comments**: 2

## src/main.lua

### Line 42

**Time**: 2024-01-30 14:30:00

```lua
42: local function process_data(input)
```

This function needs error handling for nil input.
````

### Minimal Format

Flat format optimized for AI assistants (reduces token usage):

```
src/main.lua:L42: This function needs error handling for nil input.
src/main.lua:L100-105: Consider using table.filter for better readability.
src/main.lua: This comment is about the whole file.
```

With visual selection, column information is included: `file.lua:L42:10-45:20: comment`

## 💾 Storage Backends

commentary.nvim supports two storage backends:

### Memory Storage (Default)

Comments are stored in memory during your Neovim session. This is the default behavior.

```lua
require('commentary').setup({
  comment = {
    storage = {
      backend = "memory",  -- Default
    },
  },
})
```

### File Storage

Comments are stored as individual files on disk, perfect for:

- Persistent reviews across sessions
- Real-time monitoring by external tools
- Integration with AI assistants

```lua
require('commentary').setup({
  comment = {
    storage = {
      backend = "file",
      file = {
        dir = ".commentary",    -- Default: project root/.commentary/
        -- dir = ".reviews",     -- Alternative: project root/.reviews/
        -- dir = "~/reviews",    -- Absolute path: ~/reviews/
      },
    },
  },
})
```

#### How File Storage Works

1. Each comment is saved as a separate file: `YYYY-MM-DD-HHMMSS-NNN.md`
2. Files are saved to:
   - Relative paths: Resolved from the root of the Git repository that the commented file is in
   - Absolute paths: Used as-is, for the comments of every project
   - Default: `{project_root}/.commentary/`
3. Comments persist across Neovim sessions
4. Replies are added to the file of their thread. Each carries an ID in a hidden
   line below its heading, `<!-- commentary: {"id":"3f9ac210"} -->`, so that it
   stays the same reply when others are added, moved, or deleted. Programs that
   write replies may leave it out: Commentary adds the ID when it next changes the
   thread. Files are never rewritten just to add IDs.
5. External tools can monitor the directory for new files

A comment on a whole file has `scope: file` in its frontmatter in place of
`line_start` and `line_end`. A file with neither is read that way too. A topic has
`scope: topic` and no `file`; its title is the first line of its first comment.

#### Changes by Other Programs

Any program may add, edit, or delete review files. Commentary watches them, and
does not undo such changes: it reads a thread again right before changing it, and
only replaces the file if it still has the contents that were read.

- If a comment changed while you were editing it, your version is not saved. The
  window stays open with your text and a message shows the other version. Save
  again to replace it with yours, or close the window to keep theirs.
- Deleting and clearing leave threads alone that got a reply you have not seen.

Between that last check and the replacement there is an instant in which a write
by another program could be lost. Programs that write often can rule that out by
holding a lock on the storage directory while they read and write a file, as
Neovim processes with Commentary do. It is [`flock(2)`](https://man7.org/linux/man-pages/man2/flock.2.html)
on the directory itself, so there is no lock file to clean up:

```sh
flock .commentary sed -i 's/teh/the/' .commentary/2026-01-30-143000-123.md
```

Write the new contents to a temporary file and rename it, so that nobody reads
half a file. Locks do not work on Windows and on some network file systems.

#### Several Repositories

With a relative `dir`, each repository keeps the comments on its own files, so a
file shows the same comments wherever Neovim was started. Commentary loads the
comments of the repositories of all open files, plus the one of the current
directory:

- `:CommentaryList` lists all of them. Paths outside the repository of the
  current directory show where the file is, such as `~/notes/todo.md`.
- `:CommentaryPreview`, `:CommentarySave`, `:CommentaryCopy`, and
  `:CommentaryClear` act on one repository: the one of the current file, or of
  the current directory when the current buffer is not a file.
- `:CommentaryReattach` on a file in another repository moves the thread to the
  storage of that repository.
- A file outside any repository uses the project of the current directory (its
  Git repository, or else the directory itself).

Comments that earlier versions stored in the repository Neovim was started in
stay there, and show while that repository is loaded. To move one, use
`:CommentaryReattach` on its file.

With memory storage or an absolute `dir`, one storage holds the comments of
every project, and all commands act on all of them.

### Comment Anchoring

New comments store a versioned anchor alongside the original file and line metadata. The anchor records the selected lines, nearby context, and Git provenance when available. This lets comments follow:

- Unsaved edits in a live buffer, using Neovim extmarks
- Lines inserted or removed above the comment
- Moved or modified code, using exact/context matching and Neovim's native diff
- Git-detected file renames and checkout changes

Automatic resolution leaves persisted locations unchanged. Review files created by older versions, without an `anchor` field, continue to use their stored context and location.

There are two attachment states: **attached** and **detached**. Detached threads
are labeled `[detached]` in the picker; their preview explains the reason
(ambiguous text, missing file, deleted range, or no reliable match). These are
diagnostics, not workflow states. Opening a detached thread shows its comments
without jumping to a stale source location. Editing, replying, and deletion
remain available, including `<C-g>` thread deletion in the picker.

To reattach a thread, move to the desired source line and run
`:CommentaryReattach`, then select the thread. A visual selection or Ex range
(e.g. `:10,15CommentaryReattach`) attaches to that range. This explicitly replaces
the thread's stored location and anchor, preserving its comments and replies.
Canceling the selection changes nothing. No additional default key is reserved.

To find a destination, run `:CommentaryReattach!` from a comment view (including
a reply) or the thread picker. It uses that thread directly; from a source
buffer it first asks which thread to locate. A Telescope picker searches across
the repository in a background process, including unsaved source buffers, and
previews candidates labeled by evidence: exact text, whitespace-normalized text,
or surrounding context. Enter explicitly attaches to the selected location;
Escape cancels without changing anything. No pending thread is remembered after
the picker closes. Changed source text or attachments invalidate the selection.

Search is bounded (8 seconds, 2,000 candidate files, 200 locations, and 2 MiB
source files, with a 16 MiB total buffer-snapshot budget); incomplete searches
are labeled. Ripgrep, when available,
prefilters files using anchor text; otherwise Git enumerates tracked and
nonignored untracked files. Symlinks and review storage are excluded. Suggestions
are not exhaustive, and no candidate is accepted automatically. If no suitable
location appears, select the intended range and use the command without `!`.
The suggestion picker requires Telescope; manual reattachment does not.

`:CommentaryRecover` searches up to 100 commits per affected path across local
Git refs for source blobs matching the anchor's full-buffer SHA-256 exactly.
This can recover provenance for comments made before the source was committed,
including subsequent Git-detected renames. It runs only on explicit request,
uses no network, and caches evidence for the session without rewriting review
files. Run it again in a new session if needed. It cannot recover a source
snapshot that was never saved anywhere, and deleted code remains detached.

Resolution is conservative: live extmarks and unchanged Git diff ranges can
disambiguate duplicate text, and unique surrounding context can recover a
rewritten selection. Missing provenance or genuinely removed code may still
require manual reattachment; approximate text similarity is not sufficient.

Storage refreshes and anchor resolution run in an isolated headless Neovim
worker with no user configuration or plugins. Requests coalesce; stale results
are discarded after edits, writes, or project changes. The editor uses its last
completed snapshot while refreshing. Opening the picker waits asynchronously
for fresh contents. Writes remain synchronous and durable. The worker
sends back only threads whose files changed, and gets the text of large buffers
only if there are comments on them. Git is asked only about files that are no
longer where they were commented on.

A debounced storage-directory watcher loads external changes without waiting
for an editor event. `CursorHold` remains a polling fallback if watching is
unavailable; when the watcher is active, idle events only update live markers.
Malformed anchors remain visible as detached rather than failing a batch.

The number of surrounding lines captured for new anchors is configurable:

```lua
require('commentary').setup({
  comment = {
    anchor = {
      context_lines = 3,
    },
  },
})
```

## 🔨 Development

### Setup

```bash
# Install formatter and linter
cargo install stylua
luarocks install luacheck

# Clone test dependencies
git clone --depth 1 https://github.com/echasnovski/mini.nvim deps/mini.nvim
```

### Commands

```bash
# Format code
make format

# Run linter
make lint

# Run both formatter and linter
make check

# Run tests
make test

# Run specific test
make test-formatter
```

### Testing

Tests are written using [mini.test](https://github.com/echasnovski/mini.nvim/blob/main/readmes/mini-test.md). Test files should be placed in the `tests/` directory with the naming pattern `test_*.lua`.

## 🤝 Contributing

Contributions are welcome! Please feel free to submit a Pull Request.

## 📜 License

MIT License - see LICENSE file for details
