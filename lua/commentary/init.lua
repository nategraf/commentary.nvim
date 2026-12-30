local M = {}

local config = require("commentary.config")
local state = require("commentary.state")
local comment = require("commentary.comment")
local ui = require("commentary.ui")
local formatter = require("commentary.formatter")
local utils = require("commentary.utils")
local workspace = require("commentary.workspace")
local edits = require("commentary.storage.edits")

--- Setup function to initialize the plugin
---@param opts table? User configuration
function M.setup(opts)
  config.setup(opts or {})
  state.init(true)
  require("commentary.notification").setup()
  require("commentary.margin").setup()

  -- Create commands
  vim.api.nvim_create_user_command("CommentaryClear", function()
    M.clear()
  end, { desc = "Clear all review comments" })

  vim.api.nvim_create_user_command("CommentaryComment", function(args)
    local context_lines = tonumber(args.args)
    M.add_comment(context_lines)
  end, {
    desc = "Add a comment at current location",
    nargs = "?",
  })

  vim.api.nvim_create_user_command("CommentaryFileComment", function()
    M.add_file_comment()
  end, { desc = "Add a comment on the current file as a whole" })

  vim.api.nvim_create_user_command("CommentaryPreview", function()
    M.preview()
  end, { desc = "Preview the code review" })

  vim.api.nvim_create_user_command("CommentarySave", function(args)
    M.save(args.args ~= "" and args.args or nil)
  end, {
    desc = "Save review to file",
    nargs = "?",
    complete = "file",
  })

  vim.api.nvim_create_user_command("CommentaryCopy", function()
    M.copy()
  end, { desc = "Copy review to clipboard" })

  vim.api.nvim_create_user_command("CommentaryShowComment", function()
    M.show_comment_at_cursor()
  end, { desc = "Show comment at cursor position" })

  vim.api.nvim_create_user_command("CommentaryList", function(args)
    M.list_comments(args.args ~= "" and args.args or nil)
  end, {
    desc = "List all comments",
    nargs = "?",
    complete = function()
      return { "activity", "file", "staged" }
    end,
  })

  vim.api.nvim_create_user_command("CommentaryOverview", function()
    M.overview()
  end, { desc = "Show the topics of the project, and what waits for you" })

  vim.api.nvim_create_user_command("CommentaryTopic", function()
    M.new_topic()
  end, { desc = "Start a topic: a thread about the work as a whole" })

  vim.api.nvim_create_user_command("CommentaryFetch", function(args)
    M.fetch(args.args ~= "" and args.args or nil)
  end, { desc = "Fetch the review comments of a pull request", nargs = "?" })

  vim.api.nvim_create_user_command("CommentaryStage", function()
    M.stage_comment_at_cursor()
  end, { desc = "Mark the comment at the cursor for the next review, or unmark it" })

  vim.api.nvim_create_user_command("CommentarySubmit", function()
    M.submit_comment_at_cursor()
  end, { desc = "Send the comment at the cursor to the pull request" })

  vim.api.nvim_create_user_command("CommentaryFinish", function()
    M.finish_review()
  end, { desc = "Send the staged comments as a review of the pull request" })

  vim.api.nvim_create_user_command("CommentaryReattach", function(args)
    M.reattach_thread(args.line1, args.line2, args.bang)
  end, { range = true, bang = true, desc = "Attach a thread here; ! searches for locations across the repository" })

  vim.api.nvim_create_user_command("CommentaryRecover", function()
    state.request_sync(function()
      vim.notify("Commentary history recovery complete; inspect detached threads in :CommentaryList")
    end, { recover = true })
  end, { desc = "Recover missing anchor provenance from exact source hashes in recent Git history" })

  vim.api.nvim_create_user_command("CommentaryDeleteComment", function()
    M.delete_comment_at_cursor()
  end, { desc = "Delete comment at cursor position" })

  vim.api.nvim_create_user_command("CommentaryEditComment", function()
    M.edit_comment_at_cursor()
  end, { desc = "Edit comment at cursor position" })

  vim.api.nvim_create_user_command("CommentaryReply", function()
    M.reply_to_comment_at_cursor()
  end, { desc = "Reply to comment at cursor position" })

  vim.api.nvim_create_user_command("CommentaryPreviousComment", function()
    M.previous_comment()
  end, { desc = "Jump to the previous review comment" })

  vim.api.nvim_create_user_command("CommentaryNextComment", function()
    M.next_comment()
  end, { desc = "Jump to the next review comment" })

  -- Setup keymaps if enabled
  local keymaps = config.get("keymaps")
  if keymaps then
    for action, mapping in pairs(keymaps) do
      if mapping then
        local key, mode
        -- Support both old format (string) and new format (table)
        if type(mapping) == "string" then
          key = mapping
          mode = action == "add_comment" and { "n", "v" } or "n"
        elseif type(mapping) == "table" and mapping.key then
          key = mapping.key
          mode = mapping.mode or (action == "add_comment" and { "n", "v" } or "n")
        end

        if key then
          local desc = {
            clear = "Clear review comments",
            add_comment = "Add review comment",
            add_file_comment = "Add review comment on the file",
            preview = "Preview review",
            save = "Save review to file",
            copy = "Copy review to clipboard",
            show_comment = "Show comment at cursor",
            show_comment_left = "Show comment in left split",
            show_comment_below = "Show comment in split below",
            show_comment_above = "Show comment in split above",
            show_comment_right = "Show comment in right split",
            list_comments = "List all comments",
            overview = "Show the topics, and what waits for you",
            new_topic = "Start a topic",
            fetch = "Fetch the comments of the pull request",
            stage_comment = "Stage or unstage the comment at the cursor",
            submit_comment = "Send the comment at the cursor",
            finish_review = "Finish the review",
            delete_comment = "Delete comment at cursor",
            edit_comment = "Edit comment at cursor",
            reply_comment = "Reply to comment at cursor",
            previous_comment = "Previous review comment",
            next_comment = "Next review comment",
          }

          local func = {
            clear = M.clear,
            add_comment = function()
              M.add_comment(vim.v.count > 0 and vim.v.count or nil)
            end,
            add_file_comment = M.add_file_comment,
            preview = M.preview,
            save = M.save,
            copy = M.copy,
            show_comment = M.show_comment_at_cursor,
            show_comment_left = function() M.show_comment_at_cursor("left") end,
            show_comment_below = function() M.show_comment_at_cursor("below") end,
            show_comment_above = function() M.show_comment_at_cursor("above") end,
            show_comment_right = function() M.show_comment_at_cursor("right") end,
            list_comments = M.list_comments,
            overview = M.overview,
            new_topic = M.new_topic,
            fetch = function() M.fetch() end,
            stage_comment = M.stage_comment_at_cursor,
            submit_comment = M.submit_comment_at_cursor,
            finish_review = M.finish_review,
            delete_comment = M.delete_comment_at_cursor,
            edit_comment = M.edit_comment_at_cursor,
            reply_comment = M.reply_to_comment_at_cursor,
            previous_comment = M.previous_comment,
            next_comment = M.next_comment,
          }

          if func[action] then
            vim.keymap.set(mode, key, func[action], { desc = desc[action] })
          end
        end
      end
    end
  end

  -- Setup autocmd to sync state and update UI (only for file backend)
  if config.get("comment.storage.backend") == "file" then
    vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "CursorHold" }, {
      group = vim.api.nvim_create_augroup("CommentarySync", { clear = true }),
      callback = function(args)
        if args.event == "CursorHold" and require("commentary.watch").active() then
          state.refresh_ui()
        elseif vim.bo[args.buf].buftype == "" then
          state.request_sync()
        end
      end,
      desc = "Sync code review state and update UI",
    })
  end

  local anchor = require("commentary.anchor")
  local anchor_group = vim.api.nvim_create_augroup("CommentaryAnchors", { clear = true })
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufFilePost", "FileChangedShellPost" }, {
    group = anchor_group,
    callback = function(args)
      anchor.detach_buffer(args.buf)
      anchor.invalidate_cache()
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(args.buf) then
          state.request_sync()
        end
      end)
    end,
    desc = "Re-resolve code review anchors after external file changes",
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = anchor_group,
    callback = function() require("commentary.forge").finish_sending() end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = anchor_group,
    callback = function(args)
      anchor.detach_buffer(args.buf)
    end,
    desc = "Release code review anchors for deleted buffers",
  })
  vim.api.nvim_create_autocmd("DirChanged", {
    group = anchor_group,
    callback = function()
      state.init(true)
      state.request_sync()
    end,
    desc = "Load the code review comments of the new project",
  })
  state.request_sync()
end

--- The absolute path of the file in a buffer.
local function buffer_file(bufnr)
  return require("commentary.anchor").absolute_file(utils.normalize_path(vim.api.nvim_buf_get_name(bufnr)))
end

--- The project that commands on a whole review act on: the one of the current
--- file, or of the current directory outside a file.
local function current_project()
  return workspace.root_for_buffer(vim.api.nvim_get_current_buf())
end

local function attached_comment_lines()
  local bufnr = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(bufnr) == "" then
    return {}
  end

  local file = buffer_file(bufnr)
  local anchor = require("commentary.anchor")
  local seen = {}
  local lines = {}
  for _, review_comment in ipairs(state.get_comments()) do
    if anchor.is_attached(review_comment)
      and not review_comment.settled
      and review_comment.line_start
      and anchor.absolute_file(review_comment.file, review_comment.root) == file then
      local line = review_comment.line_start
      if not seen[line] then
        seen[line] = true
        table.insert(lines, line)
      end
    end
  end
  table.sort(lines)
  return lines
end

--- The comments on the line at the cursor. Those on the file as a whole are on
--- line 1, where they are announced.
local function comments_at_cursor()
  local file = buffer_file(vim.api.nvim_get_current_buf())
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local comments = state.get_comments_at_location(file, row, utils.last_line_at(0, row))
  return row == 1 and vim.list_extend(state.get_file_comments(file), comments) or comments
end

local function jump_comment(direction)
  local lines = attached_comment_lines()
  if #lines == 0 then
    vim.notify("No attached review comments in this buffer", vim.log.levels.INFO)
    return false
  end

  -- The cursor cannot rest on a hidden line; go to the visible one above it.
  local seen, visible = {}, {}
  for _, line in ipairs(lines) do
    line = utils.visible_line(0, line)
    if not seen[line] then
      seen[line] = true
      table.insert(visible, line)
    end
  end
  lines = visible

  local row = vim.api.nvim_win_get_cursor(0)[1]
  local index = nil
  if direction > 0 then
    for candidate, line in ipairs(lines) do
      if line > row then
        index = candidate
        break
      end
    end
    index = index or 1
  else
    for candidate = #lines, 1, -1 do
      if lines[candidate] < row then
        index = candidate
        break
      end
    end
    index = index or #lines
  end

  local count = vim.v.count1
  index = ((index - 1 + direction * (count - 1)) % #lines) + 1
  vim.api.nvim_win_set_cursor(0, { lines[index], 0 })
  vim.cmd("normal! zv")
  return true
end

--- Jump to the previous attached review comment in the current buffer.
function M.previous_comment()
  return jump_comment(-1)
end

--- Jump to the next attached review comment in the current buffer.
function M.next_comment()
  return jump_comment(1)
end

--- Clear the comments of the current project
function M.clear()
  local root = current_project()
  local comments = state.get_local_comments(root)
  local comment_count = #comments
  if comment_count == 0 then
    vim.notify("No comments to clear", vim.log.levels.INFO)
    return
  end

  vim.ui.select({ "No", "Yes" }, {
    prompt = string.format(
      "Delete all %d review comment%s%s?",
      comment_count,
      comment_count == 1 and "" or "s",
      workspace.shared() and "" or " in " .. vim.fn.fnamemodify(root, ":~")
    ),
  }, function(choice)
    if choice == "Yes" then
      state.clear(root, comments)
    end
  end)
end

--- Add a comment at the current location
---@param context_lines number? Number of lines before/after to include
function M.add_comment(context_lines)
  if vim.b.commentary_page then return M.new_topic() end
  comment.add(context_lines)
end

--- Add a comment on the current file as a whole
function M.add_file_comment()
  comment.add_to_file()
end

--- Show preview of the review of the current project
function M.preview()
  local root = current_project()
  local comments = state.get_local_comments(root)
  if #comments == 0 then
    vim.notify("No comments to preview", vim.log.levels.WARN)
    return
  end

  local content, headers = formatter.format(comments)
  ui.show_preview(content, "markdown", root, headers)
end

--- Save the review of the current project to a file
---@param path string? File path to save to
function M.save(path)
  local comments = state.get_local_comments(current_project())
  if #comments == 0 then
    vim.notify("No comments to save", vim.log.levels.WARN)
    return
  end

  local review_utils = require("commentary.utils")

  -- Generate default path if not provided
  if not path then
    local save_dir = config.get("output.save_dir") or vim.fn.getcwd()
    local filename = review_utils.generate_filename("markdown")
    local default_path = vim.fn.fnamemodify(save_dir .. "/" .. filename, ":p")

    -- Use vim.ui.input to get the save path
    vim.ui.input({
      prompt = "Save to: ",
      default = default_path,
      completion = "file",
    }, function(input)
      if input and input ~= "" then
        local content = formatter.format(comments)
        formatter.save_to_file(content, input)
      end
    end)
  else
    -- If path is provided, save directly
    local content = formatter.format(comments)
    formatter.save_to_file(content, path)
  end
end

--- Copy the review of the current project to the clipboard
function M.copy()
  local comments = state.get_local_comments(current_project())
  if #comments == 0 then
    vim.notify("No comments to copy", vim.log.levels.WARN)
    return
  end

  local content = formatter.format(comments)
  vim.fn.setreg("+", content)
  vim.notify("Code reviews copied to clipboard")
end

--- Show comment at cursor position
---@param split? "left"|"below"|"above"|"right"
function M.show_comment_at_cursor(split)
  local thread_key = require("commentary.thread").key
  local source_win = vim.api.nvim_get_current_win()
  local function show(comments)
    if not vim.api.nvim_win_is_valid(source_win) then return end
    ui.show_comment_list(comments, split and { split = split, win = source_win } or nil)
  end
  local line_comments = comments_at_cursor()

  if #line_comments == 0 then
    return
  end

  -- Group comments by thread
  local threads = {}
  for _, line_comment in ipairs(line_comments) do
    if line_comment.thread_id then
      local key = thread_key(line_comment)
      threads[key] = threads[key] or {}
      table.insert(threads[key], line_comment)
    end
  end

  local thread_count = vim.tbl_count(threads)

  if thread_count == 0 then
    -- No threads, show all comments
    show(line_comments)
  elseif thread_count == 1 then
    -- Single thread, show all its comments
    local _, thread = next(threads)
    show(state.get_thread_comments(thread[1].thread_id, thread[1].root))
  else
    -- Multiple threads, let user choose
    local thread_list = {}
    for key, thread in pairs(threads) do
      local thread_comments = state.get_thread_comments(thread[1].thread_id, thread[1].root)
      table.insert(thread_list, { id = key, display = utils.thread_label(thread_comments), comments = thread_comments })
    end

    -- The oldest first, in an order that stays the same
    table.sort(thread_list, function(a, b)
      local first, second = a.comments[1].timestamp or 0, b.comments[1].timestamp or 0
      return first < second or (first == second and a.id < b.id)
    end)

    -- Show selection UI
    vim.ui.select(thread_list, {
      prompt = "Select thread to view:",
      format_item = function(item)
        return item.display
      end,
    }, function(choice)
      if choice then
        show(choice.comments)
      end
    end)
  end
end

--- List all comments
---@param sort_mode? "activity"|"file"|fun(a: table, b: table): boolean
function M.list_comments(sort_mode)
  require("commentary.list").list_threads(sort_mode)
end

--- Start a topic: a thread about the work as a whole
function M.new_topic()
  local on_overview = vim.b.commentary_page == "overview" and vim.api.nvim_get_current_buf()
  comment.add_topic(current_project(), on_overview and function(id)
    require("commentary.overview").go_to(on_overview, id)
  end)
end

--- Show the page about the work as a whole: its topics, and what waits for the user
function M.overview()
  require("commentary.overview").open(current_project())
end

--- Fetch the review comments of a pull request, to show them with the others
---@param pull? integer|string Its number or address; defaults to the one of the checked out commit
function M.fetch(pull)
  local number = pull and require("commentary.forge").parse_number(tostring(pull))
  if pull and not number then
    vim.notify("Not the number or address of a pull request: " .. pull, vim.log.levels.ERROR)
    return
  end
  require("commentary.forge").fetch(current_project(), number)
end

--- Select a thread to attach to the current source line or Ex range.
function M.reattach_thread(first, last, suggest)
  if suggest then return require("commentary.reattach").start() end
  local bufnr = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" or vim.bo[bufnr].buftype ~= "" then
    vim.notify("Reattach from a source buffer, not a comment or picker buffer", vim.log.levels.WARN)
    return
  end
  first = first or vim.api.nvim_win_get_cursor(0)[1]
  last = last or first
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local root = workspace.root_for(name)
  local context = {
    bufnr = bufnr, file = utils.normalize_path(name, root), root = root,
    line_start = first, line_end = last,
    lines = vim.list_slice(lines, first, last),
    before_lines = vim.list_slice(lines, math.max(1, first - 3), first - 1),
    after_lines = vim.list_slice(lines, last + 1, math.min(#lines, last + 3)),
  }
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local cwd = vim.fn.getcwd()
  local function source_unchanged()
    return vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_get_changedtick(bufnr) == tick
      and vim.api.nvim_buf_get_name(bufnr) == name and vim.fn.getcwd() == cwd
  end
  local threads = require("commentary.thread").build_thread_tree(vim.tbl_filter(function(item)
    return not utils.is_topic(item)
  end, state.get_local_comments()))
  local choices = require("commentary.list")._sort_thread_list(threads, "file")
  vim.ui.select(choices, {
    prompt = "Attach thread to " .. utils.location(context),
    format_item = require("commentary.list")._format_telescope_thread_entry,
  }, function(choice)
    if not choice then return end
    if not source_unchanged() then
      vim.notify("Source or project changed while selecting; run CommentaryReattach again", vim.log.levels.WARN)
      return
    end
    local function attach(range)
      if not range then return end
      if not source_unchanged() then
        vim.notify("Source or project changed; run CommentaryReattach again", vim.log.levels.WARN)
        return
      end
      context.line_start, context.line_end = range.line_start, range.line_end
      context.lines = vim.list_slice(lines, range.line_start, range.line_end)
      context.before_lines = vim.list_slice(lines, math.max(1, range.line_start - 3), range.line_start - 1)
      context.after_lines = vim.list_slice(lines, range.line_end + 1, math.min(#lines, range.line_end + 3))
      if state.reattach_thread(choice.data.id, context, nil, choice.data.root_comment.root) then
        vim.notify("Review thread reattached")
      else
        vim.notify("Could not reattach thread; it may have been removed", vim.log.levels.ERROR)
      end
    end
    attach(context)
  end)
end

--- Reply to a specific comment's thread
---@param comment_data table Comment to reply to
function M.reply_to_comment(comment_data)
  local reply_id
  ui.show_comment_input(function(reply_text)
    if reply_text and reply_text ~= "" then
      if reply_id then
        local ok, reason = state.update_comment(reply_id, { comment = reply_text }, comment_data.root)
        return ok, "The reply was not saved: " .. edits.explain(reason)
      end
      local id, reason = state.add_reply(comment_data.id, reply_text, comment_data.root)
      if not id then
        return false, "The reply was not added to the thread: " .. edits.explain(reason) .. ". Your text is still here."
      end
      reply_id = id
      vim.notify("Reply added", vim.log.levels.INFO)
      return true
    end
    return false
  end, {
    file = comment_data.file,
    line_start = comment_data.line_start,
    line_end = comment_data.line_end,
    lines = comment_data.context_lines or {},
  }, " Reply to Comment (C-CR to submit) ")
end

--- Reply to comment at cursor position
function M.reply_to_comment_at_cursor()
  local line_comments = comments_at_cursor()

  if #line_comments == 0 then
    vim.notify("No comment at cursor position", vim.log.levels.WARN)
    return
  end

  -- Group comments by thread
  local threads = {}
  for _, c in ipairs(line_comments) do
    local thread_id = require("commentary.thread").key(c)
    if not threads[thread_id] then
      threads[thread_id] = {
        id = thread_id,
        root_comment = nil,
        comments = {},
      }
    end
    table.insert(threads[thread_id].comments, c)
    -- Track root comment
    if not c.parent_id then
      threads[thread_id].root_comment = c
    end
  end

  -- Select thread if multiple threads exist
  local thread_count = vim.tbl_count(threads)

  if thread_count == 1 then
    -- Single thread case
    local selected_thread = threads[next(threads)]
    local comment_to_reply = selected_thread.root_comment or selected_thread.comments[1]

    M.reply_to_comment(comment_to_reply)
  else
    -- Create thread selection items
    local thread_items = {}
    for _, thread in pairs(threads) do
      local item = {
        display = string.format("%d. %s", #thread_items + 1, utils.thread_label(thread.comments)),
        thread = thread,
      }
      table.insert(thread_items, item)
    end

    -- Show thread selection
    vim.ui.select(thread_items, {
      prompt = "Select thread to reply to:",
      format_item = function(item)
        return item.display
      end,
    }, function(choice)
      if not choice then
        return
      end

      local selected_thread = choice.thread

      -- Continue with reply process inside callback
      local comment_to_reply = selected_thread.root_comment or selected_thread.comments[1]

      M.reply_to_comment(comment_to_reply)
    end)
  end
end

local function comment_picker_label(item)
  local first_line = item.comment:match("^[^\n]*") or item.comment
  if #first_line > 50 then
    first_line = first_line:sub(1, 47) .. "..."
  end
  local place = utils.is_topic(item) and "Topic" or utils.is_file_comment(item) and "File" or string.format("Line %d-%d", item.line_start, item.line_end)
  return string.format("%s [%s]: %s", place, item.author and utils.author_label(item) or "unknown", first_line)
end

local function select_comment(comments, prompt, callback)
  vim.ui.select(comments, {
    prompt = prompt,
    format_item = comment_picker_label,
  }, callback)
end

local function show_comment_editor(comment_data)
  -- The comment as the user knows it. After a conflict that is the other version.
  local seen = vim.deepcopy(comment_data)
  ui.show_comment_input(function(updated_text)
    if updated_text == nil then
      return false
    end
    if vim.trim(updated_text) == "" then
      vim.notify("Comment cannot be empty; use delete to remove it", vim.log.levels.WARN)
      return false
    end
    if updated_text == seen.comment then
      return true
    end

    local ok, reason, current = state.update_comment(seen.id, { comment = updated_text }, comment_data.root, seen)
    if ok then
      vim.notify("Comment updated")
      seen.comment, comment_data.comment = updated_text, updated_text
      return true
    elseif current then
      seen = vim.tbl_extend("force", current, { root = comment_data.root })
      return false, "This comment changed while you edited it. It is now:\n\n" .. current.comment
        .. "\n\nYour text is still here. Save again to replace the comment with it."
    end
    return false, "The comment was not saved: " .. edits.explain(reason) .. ". Your text is still here."
  end, {
    file = comment_data.file,
    line_start = comment_data.line_start,
    line_end = comment_data.line_end,
    lines = comment_data.context_lines or {},
  }, " Edit Comment (C-CR to submit) ", comment_data.comment)
end

--- Tell that a comment cannot be changed here, if so.
local function is_remote(comment_data)
  if comment_data.source then
    vim.notify("This comment is on " .. comment_data.source .. " and cannot be changed here", vim.log.levels.WARN)
    return true
  end
  return false
end

--- The comments at the cursor that can be changed.
local function own_comments_at_cursor()
  local comments = comments_at_cursor()
  local own = vim.tbl_filter(function(item) return not item.source end, comments)
  return #own > 0 and own or comments
end

--- Edit a specific comment
---@param comment_data table Comment to edit
function M.edit_comment(comment_data)
  if is_remote(comment_data) then return end
  show_comment_editor(comment_data)
end

--- Edit comment at cursor position
function M.edit_comment_at_cursor()
  local line_comments = own_comments_at_cursor()

  if #line_comments == 0 then
    vim.notify("No comment at cursor position", vim.log.levels.WARN)
    return
  end

  if #line_comments > 1 then
    select_comment(line_comments, "Select comment to edit:", function(choice)
      if choice then
        M.edit_comment(choice)
      end
    end)
  else
    M.edit_comment(line_comments[1])
  end
end

--- Mark a comment for the next review, or take the mark away
---@param comment_data table
---@return boolean changed
function M.stage_comment(comment_data)
  local problem = require("commentary.forge").unsendable(comment_data)
  if problem then
    vim.notify(problem, vim.log.levels.WARN)
    return false
  end
  local staged = not utils.is_staged(comment_data)
  local forge = require("commentary.forge")
  local ok, reason = state.set_staged(comment_data, staged and forge.review_of(comment_data.root))
  if ok then
    vim.notify(string.format("%s; %d in the review", staged and "Staged" or "Unstaged",
      #forge.staged(comment_data.root)))
    if staged then forge.foresee(comment_data) end
  else
    vim.notify("The comment was not changed: " .. edits.explain(reason), vim.log.levels.ERROR)
  end
  return ok
end

--- Send a comment to the pull request, after confirmation
---@param comment_data table
function M.submit_comment(comment_data)
  require("commentary.forge").submit(comment_data)
end

--- Do something with one of the comments at the cursor that can be sent.
local function with_sendable_comment(prompt, action)
  local comments = comments_at_cursor()
  if #comments == 0 then
    vim.notify("No comment at cursor position", vim.log.levels.WARN)
    return
  end
  local sendable = vim.tbl_filter(function(item)
    return not require("commentary.forge").unsendable(item)
  end, comments)
  if #sendable > 1 then
    select_comment(sendable, prompt, function(choice)
      if choice then action(choice) end
    end)
  else
    -- If there is none, the action tells why.
    action(sendable[1] or comments[1])
  end
end

--- Mark the comment at the cursor for the next review, or take the mark away
function M.stage_comment_at_cursor()
  with_sendable_comment("Select comment to stage or unstage:", M.stage_comment)
end

--- Send the comment at the cursor to the pull request, after confirmation
function M.submit_comment_at_cursor()
  with_sendable_comment("Select comment to send:", M.submit_comment)
end

--- Send the staged comments of the current project as a review
function M.finish_review()
  require("commentary.forge").finish(current_project())
end

---@param comment_data table
---@param seen table[] The comment and its later replies
local function delete_comment(comment_data, seen)
  local ok, reason = state.delete_comment(comment_data.id, comment_data.root, seen)
  if ok then
    vim.notify("Comment deleted")
  else
    vim.notify("The comment was not deleted: " .. edits.explain(reason), vim.log.levels.ERROR)
  end
end

--- Delete a specific comment after confirmation
---@param comment_data table Comment to delete
function M.delete_comment(comment_data)
  if is_remote(comment_data) then return end
  local first_line = comment_data.comment:match("^[^\n]*") or comment_data.comment
  if #first_line > 50 then
    first_line = first_line:sub(1, 47) .. "..."
  end

  -- Comments from a forge can be in the same thread. They stay.
  local removed = vim.tbl_filter(function(item) return not item.source end,
    require("commentary.thread").get_comment_and_followups(comment_data, state.get_comments()))
  local followup_count = math.max(0, #removed - 1)
  local suffix = ""
  if followup_count > 0 then
    suffix = string.format(" and %d later %s", followup_count, followup_count == 1 and "reply" or "replies")
  end

  vim.ui.select({ "Yes", "No" }, {
    prompt = string.format("Delete comment%s: %s?", suffix, first_line),
  }, function(choice)
    if choice == "Yes" then
      delete_comment(comment_data, removed)
    end
  end)
end

--- Delete comment at cursor position
function M.delete_comment_at_cursor()
  local line_comments = own_comments_at_cursor()

  if #line_comments == 0 then
    vim.notify("No comment at cursor position", vim.log.levels.WARN)
    return
  end

  -- If multiple comments, let user choose
  if #line_comments > 1 then
    select_comment(line_comments, "Select comment to delete:", function(choice)
      if choice then
        M.delete_comment(choice)
      end
    end)
  else
    M.delete_comment(line_comments[1])
  end
end

--- Get input buffer functions for keymapping
---@param bufnr number Buffer number
---@return table Functions for the buffer
function M.get_input_buffer_functions(bufnr)
  -- We need to store the callback function somewhere accessible
  -- This will be set by the UI module
  return {
    submit = function()
      -- Trigger submit action for this buffer
      if vim.b[bufnr]._commentary_submit then
        vim.b[bufnr]._commentary_submit()
      end
    end,
    save = function()
      if vim.b[bufnr]._commentary_save then
        vim.b[bufnr]._commentary_save()
      end
    end,
    cancel = function()
      -- Trigger cancel action for this buffer
      if vim.b[bufnr]._commentary_cancel then
        vim.b[bufnr]._commentary_cancel()
      end
    end,
  }
end

return M
