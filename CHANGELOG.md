# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- `:CommentaryFetch` or `<leader>rg` shows the review comments of a pull request on GitHub with the others. They follow their code, and are fetched again in the background. They can be answered locally.
- Topics: threads that are not about a file, such as a question to an agent or a plan. `:CommentaryTopic` or `<leader>rt` starts one, and its first line is the title. They open on a page that follows the conversation.
- `:CommentaryOverview` or `<leader>ro` shows where the pull request stands, the topics, and the latest threads on the code, with those that wait for you first. The description, general comments and review summaries of a pull request are one topic, in which long comments by bots are folded. Answers to it stay local.
- Comments can be sent to the pull request: `:CommentaryStage` (`<leader>ra`) marks them for a review, `:CommentaryFinish` (`<leader>rv`) submits it or leaves it as drafts, and `:CommentarySubmit` (`<leader>ru`) sends one alone. The list has `<C-a>`, `<C-e>` and `<C-y>` for this.
- Comments are only sent when the newest commit of the pull request is checked out, or below local commits.
- Staging a comment warns if it could not be sent, for example because it is too far from a change.
- `:CommentaryList staged` lists only threads with staged comments.
- Commenting on an older version of a file, such as the left side of a Fugitive diff, is refused with a message.
- Where you choose one of several threads, the author, the number of replies and what is staged are shown.
- Comments on a file as a whole, with `:CommentaryFileComment` or `<leader>rf`. They have threads like others, follow the file through renames, and are reached with the usual keys from line 1.
- Replies have IDs that are stored with them, so a reply stays the same one when others are added, moved, or deleted in the file. Older review files get IDs when their thread is next changed. Older versions of the plugin show the hidden line with the ID as part of the text, and keep it.
- `:help commentary.nvim`: a help file, with tags for every command, option, function and event.
- `ui.margin.max_lines` limits how many lines of a thread the margin shows, 4 by default.
- `ui.margin.max_width`: where the text has more than `ui.margin.text_width` (100) columns, the margin takes half of the others, up to 60 columns of text.
- `ui.margin` shows whole threads beside the text, level with the lines they are about. In narrow windows they shrink to one line at the end of the text; `narrow` can instead put them below the text or in a popup for the current line.

- The comment input follows the height of its text when md-mode.nvim renders it.
- Telescope previews of comments and threads are rendered by md-mode.nvim.

### Performance
- Large repositories: Git is only asked about files that are no longer where they were, for several commits at once, and once per commit. In llvm-project, refreshing comments made at 25 different commits takes 0.2 instead of 2.8 seconds.
- Large files: comments are looked up in an index of the lines. 100 comments in a file of 62,000 lines take 0.4 instead of 10 seconds.
- Large reviews: only review files that changed are loaded again, and a reply or edit no longer reads all of them.
- Large unsaved buffers are only sent to the background worker if there are comments on them.

### Fixed
- Replying, editing and deleting work in a thread window that was moved with `CTRL-W T`, and so do saving and closing in an input window.
- `CTRL-O` in a floating window of Commentary no longer shows the code there. The window has no older jumps, and other files do not open in it.
- The margin is made of notes that cannot get the focus, not of a window. `CTRL-W w` passes over it, code keeps its width, and nothing moves when the cursor reaches a comment.
- Comments keep `---` lines, `###` headings, and blank lines, and commented code can contain code fences. Unknown fields in the frontmatter of a review file are kept.
- Saving a preview in the `minimal` format no longer deletes all comments; it cannot be edited.
- Times in review files are written in one format whatever `output.date_format` is, so that they can be read again.
- Comments on files in another Git repository than the one Neovim was started in, such as `~/notes` from `~`, keep their sign and can be opened.
- Comments added within the same millisecond, by a script or by two Neovim processes, no longer overwrite each other.
- Comments on lines hidden by another plugin, such as the source of a drawn diagram, can be reached, opened, and edited from the visible line; commenting there covers the whole hidden block.
- A relative storage directory resolves from the project root even when it already exists, so candidate searches skip review files.
- Comment input and comment views open beside the commented text instead of over it when lines wrap, carry virtual lines, or are concealed.
- Comment views no longer open above the cursor just because the line number exceeds the window height.

### Removed
- `integrations.picker`, which had no effect. The list uses Telescope, or else fzf-lua, or else the quickfix list.

### Changed
- Changes to review files no longer undo each other. Each one is made to the thread as it is in the file at that moment, under a lock that other programs can take too. If the comment itself changed since you opened it, your edit is refused and your text stays in its window; saving again replaces the other version. Deleting and clearing spare replies and threads that you were not shown.
- Saving the preview changes only the comments that you edited there. It used to write all comments anew, without their threads, authors, times and anchors. Changing a line number in the preview no longer moves a comment; use `:CommentaryReattach`.
- With a relative storage directory, comments are stored in the Git repository of the commented file instead of the one Neovim was started in. The comments of all open files' repositories, and of the current directory's, are loaded together. Comments that are already stored stay where they are.
- Preview, save, copy, and clear act on the repository of the current file. `:CommentaryReattach` on a file in another repository moves the thread there.
- Comment windows with a border use the background of the text (`CommentaryFloat`, `CommentaryFloatBorder`) instead of `NormalFloat`.
- Comment input sizing uses rendered screen lines and reserves wrap-boundary cursor space, preventing text from disappearing while typing.
- Thread pickers share collection and sorting preparation across Telescope, fzf-lua, and quickfix.
- Root comments receive their thread identity in one storage write, without a delete/recreate cycle.
- Review-file writes publish by atomic replacement; failed writes leave the original intact.
- Open comment threads in directional splits with `<leader>rwh`, `rwj`, `rwk`, and `rwl`; `<leader>rs` remains floating.
- Escape no longer closes comment input or view windows; use `q` to close them.
- Exact historical source hashes can recover missing anchor provenance with `:CommentaryRecover`.
- `:CommentaryReattach!` infers the displayed thread and offers cancellable, cross-file candidate previews with stale-selection checks.
- External storage updates are watched; malformed anchors and failed refreshes retain accessible review data.
- Dirty-buffer provenance and diff projections across deletions are corrected; navigation respects repository roots.
- Anchor attachment now has two states, attached and detached, with separate diagnostic reasons.
- Storage refresh and anchor resolution run in a coalescing background worker.
- Detached threads remain readable and actionable; `:CommentaryReattach` explicitly relocates a thread.
- Live marks and Git provenance can disambiguate repeated text; surviving context can locate rewritten dirty selections.
- Fork renamed to commentary.nvim
- **BREAKING**: Lua modules moved from `code-review` to `commentary`
- **BREAKING**: Commands, events, highlights, and internal buffer names now use the `Commentary` namespace
- **BREAKING**: The default file storage directory changed from `.code-review` to `.commentary`

## [0.6.0] - 2025-12-12

### Added
- Output format selection with `output.format` option: `detailed` (default) or `minimal` for AI assistants

### Changed
- File storage directory is now created lazily (only when first comment is added)

## [0.5.0] - 2025-07-12

### Added
- Filename-based thread status management system (#14)
  - Comment files now use status prefixes: `action-required_*.md`, `waiting-review_*.md`, `resolved_*.md`
  - Status automatically updates when replying to threads
  - Status-specific colors and icons in UI
- Optional status management configuration (#16)
  - New `comment.status_management` configuration option (default: false)
  - Status management only works when both `storage.backend = "file"` and `status_management = true`
  - Warning messages when trying to resolve/reopen threads with status management disabled

## [0.4.0] - 2025-07-07

### Added
- File-based storage backend option for persistent comment storage
- Comprehensive test coverage using mini.test framework
- GitHub Actions CI job for running tests

### Fixed
- Formatter bug where comments were lost when parsing multiple files in markdown

### Removed
- **BREAKING CHANGE**: JSON output format support removed - all outputs are now in Markdown format only

## [0.3.0] - 2025-07-04

### Added
- Delete comment at cursor position with `<leader>rd` keymap and `:CommentaryDeleteComment` command
- Auto-copy formatted comment to clipboard when adding new comments with `comment.auto_copy_on_add` option
- Word wrap support for comment input popup

### Fixed
- Virtual text and signs properly cleared when deleting comments

## [0.2.0] - 2025-07-01

### Added
- Comment list functionality with `<leader>rl` keymap and `:CommentaryList` command
- Visual indicators (signs and virtual text) for commented lines

### Fixed
- Return to normal mode after submitting comment from insert mode

## [0.1.0] - 2025-06-30

Initial upstream release - A lightweight Neovim plugin for adding inline code review comments.
