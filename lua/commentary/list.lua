local M = {}

local anchor = require("commentary.anchor")
local config = require("commentary.config")
local state = require("commentary.state")
local utils = require("commentary.utils")
local preview = require("commentary.list-preview")

--- The path of the commented file. A topic has none.
local function absolute_file(comment)
  if utils.is_topic(comment) then return nil end
  return anchor.absolute_file(comment.file, comment.root)
end

--- Shared by picker adapters; confirmation defaults to keeping the threads.
---@param selected table[] Items of the list
---@return table[] gone Those of the items whose threads do not exist any more
local function delete_threads(selected)
  local all = #selected
  selected = vim.tbl_filter(function(item) return not item.data.root_comment.source end, selected)
  if #selected < all then
    vim.notify("Threads of a pull request cannot be deleted here", vim.log.levels.WARN)
  end
  local targets, items, seen, summaries, count = {}, {}, {}, {}, 0
  for _, item in ipairs(selected) do
    if not seen[item.id] then
      seen[item.id] = true
      local root = item.data.root_comment
      table.insert(targets, { id = root.thread_id or item.id, root = root.root,
        seen = vim.list_extend({ root }, item.data.replies or {}) })
      items[targets[#targets]] = item
      count = count + 1 + #(item.data.replies or {})
      if #summaries < 5 then
        local text = (root.comment:match("^[^\n]*") or ""):sub(1, 80)
        table.insert(summaries, utils.location(root) .. ": " .. text)
      end
    end
  end
  if #targets == 0 then
    return {}
  end
  if #targets > #summaries then
    table.insert(summaries, string.format("... and %d more threads", #targets - #summaries))
  end
  local prompt = string.format("Delete %d thread(s), containing %d comment(s)?\n%s",
    #targets, count, table.concat(summaries, "\n"))
  if vim.fn.confirm(prompt, "&Delete\n&Cancel", 2) ~= 1 then
    return {}
  end
  local result = state.delete_threads(targets)
  local message = string.format("Deleted %d thread(s), %d comment(s)", result.threads, result.comments)
  if #result.failures > 0 then
    message = message .. "\n" .. table.concat(result.failures, "\n")
  end
  vim.notify(message, #result.failures > 0 and vim.log.levels.ERROR or vim.log.levels.INFO)
  return vim.tbl_map(function(target) return items[target] end, result.gone)
end

--- The marked threads in the Telescope list, or else the selected one.
local function telescope_selection(prompt_bufnr)
  local action_state = require("telescope.actions.state")
  local entries = action_state.get_current_picker(prompt_bufnr):get_multi_selection()
  if #entries == 0 then
    entries = { action_state.get_selected_entry() }
  end
  return vim.tbl_map(function(entry) return entry.value end, entries)
end

--- Delete threads in the Telescope list, which stays open while it has others.
local function delete_telescope_threads(prompt_bufnr)
  local gone = delete_threads(telescope_selection(prompt_bufnr))
  if #gone == 0 then return end
  local picker = require("telescope.actions.state").get_current_picker(prompt_bufnr)
  if #picker.finder.results <= #gone then
    require("telescope.actions").close(prompt_bufnr)
    return
  end
  picker:delete_selection(function(entry) return vim.list_contains(gone, entry.value) end)
end

--- The comment that the keys for sending are about, if that is clear: the first one
--- of a local thread, or the only local answer in a thread of the pull request.
local function sendable_comment(thread_data)
  local root = thread_data.root_comment
  if not root.source then
    return root
  end
  local own = vim.tbl_filter(function(reply) return not reply.source end, thread_data.replies or {})
  if #own == 1 then
    return own[1]
  end
  vim.notify(#own == 0 and "This thread has no comment of yours to send"
    or "Several comments in this thread can be sent; open it and choose one", vim.log.levels.WARN)
end

--- Stage threads, or unstage them if all are staged already.
---@return table[] changed Those of the items that changed
local function stage_threads(selected)
  local entries = {}
  for _, item in ipairs(selected) do
    local comment = sendable_comment(item.data)
    if comment then table.insert(entries, { item = item, comment = comment }) end
  end
  local unstaged = vim.tbl_filter(function(entry) return not utils.is_staged(entry.comment) end, entries)
  local changed = {}
  for _, entry in ipairs(#unstaged > 0 and unstaged or entries) do
    if require("commentary").stage_comment(entry.comment) then
      -- The list has copies of the comments.
      entry.comment.metadata = vim.tbl_extend("force", entry.comment.metadata or {}, { staged = #unstaged > 0 })
      table.insert(changed, entry.item)
    end
  end
  return changed
end

local function thread_activity(thread_data)
  local activity = thread_data.root_comment.timestamp or 0
  for _, reply in ipairs(thread_data.replies or {}) do
    activity = math.max(activity, reply.timestamp or 0)
  end
  return activity
end

local function compare_thread_location(a, b)
  local a_root = a.data.root_comment
  local b_root = b.data.root_comment
  local a_file, b_file = utils.display_file(a_root), utils.display_file(b_root)
  if a_file ~= b_file then
    return a_file < b_file
  end
  if (a_root.line_start or 0) ~= (b_root.line_start or 0) then
    return (a_root.line_start or 0) < (b_root.line_start or 0)
  end
  return tostring(a.id) < tostring(b.id)
end

--- Convert a thread map into its configured top-to-bottom display order.
---@param threads table<string, table>
---@param sort_mode? "activity"|"file"|fun(a: table, b: table): boolean
---@return table[] thread_list
local function sort_thread_list(threads, sort_mode)
  local thread_list = {}
  for thread_id, thread_data in pairs(threads) do
    table.insert(thread_list, {
      id = thread_id,
      data = thread_data,
      activity = thread_activity(thread_data),
    })
  end

  sort_mode = sort_mode or config.get("integrations.thread_sort") or "activity"
  local comparator
  if sort_mode == "activity" then
    comparator = function(a, b)
      if a.activity ~= b.activity then
        return a.activity < b.activity
      end
      return compare_thread_location(a, b)
    end
  elseif sort_mode == "file" then
    comparator = compare_thread_location
  elseif type(sort_mode) == "function" then
    comparator = sort_mode
  else
    error("integrations.thread_sort must be 'activity', 'file', or a comparator function")
  end

  table.sort(thread_list, comparator)
  return thread_list
end

local function prepare_threads(sort_mode)
  local comments = state.get_comments()
  if #comments == 0 then
    vim.notify("No threads to display", vim.log.levels.INFO)
    return nil
  end
  local threads = sort_thread_list(require("commentary.thread").build_thread_tree(comments),
    sort_mode ~= "staged" and sort_mode or nil)
  if sort_mode == "staged" then
    threads = vim.tbl_filter(function(thread)
      return utils.is_staged(thread.data.root_comment) or vim.iter(thread.data.replies or {}):any(utils.is_staged)
    end, threads)
    if #threads == 0 then
      vim.notify("No comments are staged", vim.log.levels.INFO)
      return nil
    end
  end
  return threads
end

local function reverse_copy(items)
  local reversed = {}
  for index = #items, 1, -1 do
    table.insert(reversed, items[index])
  end
  return reversed
end

--- Where a thread comes from if not from here, and what is special about it.
local function anchor_label(comment)
  local labels = {}
  if comment.source then table.insert(labels, comment.source) end
  if utils.is_staged(comment) then table.insert(labels, "staged") end
  if comment.pending then table.insert(labels, "pending") end
  local status = not utils.is_topic(comment) and comment.anchor_status
  if comment.settled then
    -- The rest does not matter any more, and leaves less room for the text.
    table.insert(labels, "resolved")
  elseif comment.old_side then
    table.insert(labels, "old side")
  elseif status and status ~= "attached" then
    table.insert(labels, status)
  elseif comment.outdated then
    table.insert(labels, "outdated")
  end
  return #labels > 0 and "[" .. table.concat(labels, ", ") .. "] " or ""
end

--- The labels of a thread, also for a staged answer in it.
local function thread_label(thread_data)
  local answer = vim.iter(thread_data.replies or {}):any(utils.is_staged)
  return (answer and "[staged answer] " or "") .. anchor_label(thread_data.root_comment)
end

local function thread_count_label(thread_data)
  local count = #(thread_data.replies or {}) + 1
  return count > 1 and string.format("[%d] ", count) or ""
end

--- One line about a thread: how it starts, or for a topic, what was said last.
local function thread_text(thread_data)
  local root, replies = thread_data.root_comment, thread_data.replies or {}
  if not utils.is_topic(root) then
    return root.comment:match("^[^\n]*") or root.comment
  end
  local last = replies[#replies] or root
  -- The first line of a topic is its title, which is there already.
  local text = last == root and not root.source and select(2, utils.topic_title(root.comment)) or last.comment
  return (last.author or vim.fn.expand("$USER")) .. ": " .. utils.gist(text)
end

local function telescope_thread_entry_parts(thread_info)
  local root = thread_info.data.root_comment
  local filename = vim.fn.fnamemodify(utils.display_file(root), ":~:.")
  local line = utils.line_label(root)
  return filename, line, thread_count_label(thread_info.data),
    thread_label(thread_info.data) .. thread_text(thread_info.data)
end

local function format_telescope_thread_entry(thread_info)
  local filename, line, count, text = telescope_thread_entry_parts(thread_info)
  if not utils.has_lines(thread_info.data.root_comment) then
    return string.format("%s: %s%s", filename, count, text)
  end
  return string.format("%s:%s: %s%s", filename, line, count, text)
end

local function make_telescope_thread_displayer(entry_display)
  local displayer = entry_display.create({
    separator = "",
    items = {
      {},
      {},
      {},
      { remaining = true },
    },
  })

  return function(entry)
    local filename, line, count, text = telescope_thread_entry_parts(entry.value)
    return displayer({
      { filename .. ":", "TelescopeResultsIdentifier" },
      { utils.has_lines(entry.value.data.root_comment) and line .. ": " or " ", "TelescopeResultsNumber" },
      { count, "CommentaryThreadCount" },
      { text, "TelescopeResultsComment" },
    })
  end
end

--- Stage threads in the Telescope list, which stays open.
local function stage_telescope_threads(prompt_bufnr)
  local picker = require("telescope.actions.state").get_current_picker(prompt_bufnr)
  local changed = stage_threads(telescope_selection(prompt_bufnr))
  if #changed == 0 then return end
  local row = picker:get_selection_row()
  for index = 1, picker.manager:num_results() do
    local entry = picker.manager:get_entry(index)
    if entry and vim.list_contains(changed, entry.value) then
      entry.ordinal = format_telescope_thread_entry(entry.value)
      picker:entry_adder(index, entry, nil, false)
    end
  end
  picker:set_selection(row)
end

local function jump_to_comment(comment)
  if utils.is_topic(comment) then
    require("commentary.topic").open(comment.root, comment.thread_id, { comment = comment.id })
    return true
  end
  if not anchor.is_attached(comment) then
    vim.notify(
      string.format("Comment anchor is %s; reattachment is required", comment.anchor_status or "unresolved"),
      vim.log.levels.WARN
    )
    return false
  end

  require("commentary.ui").leave_own_window()
  local opened, err = pcall(function()
    vim.cmd("edit " .. vim.fn.fnameescape(absolute_file(comment)))
  end)
  if not opened then
    vim.notify(
      string.format("Failed to open review comment target %s:\n%s", utils.display_file(comment), err),
      vim.log.levels.ERROR
    )
    return false
  end

  if not utils.is_file_comment(comment) then
    local line = math.max(1, math.min(comment.line_start, vim.api.nvim_buf_line_count(0)))
    vim.api.nvim_win_set_cursor(0, { line, 0 })
  end
  return true
end

local function open_thread(thread_data)
  local root = thread_data.root_comment
  if utils.is_topic(root) then
    require("commentary.topic").open(root.root, root.thread_id)
    return true
  end
  -- A missing location must not make the review itself inaccessible. Only
  -- attached threads navigate; detached threads open over the current buffer.
  if anchor.is_attached(thread_data.root_comment) and not jump_to_comment(thread_data.root_comment) then
    return false
  end

  local comments = { thread_data.root_comment }
  vim.list_extend(comments, thread_data.replies or {})
  require("commentary.ui").show_comment_list(comments)
  return true
end

--- Convert comment to quickfix item
---@param comment table
---@return table
local function comment_to_qf_item(comment)
  -- Get first line of comment for preview
  local text = comment.comment:match("^[^\n]*") or comment.comment
  if #text > 80 then
    text = text:sub(1, 77) .. "..."
  end

  local attached = anchor.is_attached(comment)
  return {
    filename = attached and absolute_file(comment) or "",
    lnum = attached and (comment.line_start or 1) or 0,
    col = attached and 1 or 0,
    valid = attached and 1 or 0,
    text = anchor_label(comment) .. text,
    -- Store full comment in user data
    user_data = comment,
  }
end

--- List all comments using quickfix
function M.list_with_quickfix()
  local comments = state.get_comments()

  if #comments == 0 then
    vim.notify("No comments to display", vim.log.levels.INFO)
    return
  end

  -- Build thread tree
  local thread = require("commentary.thread")
  local threads = thread.build_thread_tree(comments)

  local sorted_threads = sort_thread_list(threads)

  -- Convert to quickfix items with thread grouping
  local qf_items = {}
  for _, thread_info in ipairs(sorted_threads) do
    local thread_data = thread_info.data
    -- Add root comment with thread indicator
    local root_item = comment_to_qf_item(thread_data.root_comment)
    root_item.text = "THREAD: " .. root_item.text
    table.insert(qf_items, root_item)

    -- Add replies in linear order
    if thread_data.replies then
      for _, reply in ipairs(thread_data.replies) do
        local reply_item = comment_to_qf_item(reply)
        reply_item.text = "  └─ " .. reply_item.text
        table.insert(qf_items, reply_item)
      end
    end
  end

  -- Set quickfix list
  vim.fn.setqflist({}, "r", {
    title = "Code Review Comments",
    items = qf_items,
    idx = #qf_items,
  })

  -- Open quickfix window
  vim.cmd("copen")
end

--- List all comments using Telescope
function M.list_with_telescope()
  local ok = pcall(require, "telescope")
  if not ok then
    return false
  end

  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local entry_display = require("telescope.pickers.entry_display")

  local comments = state.get_comments()

  if #comments == 0 then
    vim.notify("No comments to display", vim.log.levels.INFO)
    return true
  end

  -- Sort by file and line
  table.sort(comments, function(a, b)
    local a_file, b_file = utils.display_file(a), utils.display_file(b)
    if a_file ~= b_file then
      return a_file < b_file
    end
    return (a.line_start or 0) < (b.line_start or 0)
  end)

  -- Create displayer
  local displayer = entry_display.create({
    separator = " │ ",
    items = {
      { width = 30 }, -- file
      { width = 6 }, -- line
      { remaining = true }, -- comment
    },
  })

  local function make_display(entry)
    local comment = entry.value
    local filename = utils.display_file(comment)
    local line_info = utils.line_label(comment)
    local text = anchor_label(comment) .. (comment.comment:match("^[^\n]*") or comment.comment)

    return displayer({
      { filename, "TelescopeResultsIdentifier" },
      { line_info, "TelescopeResultsNumber" },
      { text, "TelescopeResultsComment" },
    })
  end

  pickers
    .new({}, {
      prompt_title = "Code Review Comments",
      finder = finders.new_table({
        results = comments,
        entry_maker = function(comment)
          return {
            value = comment,
            display = make_display,
            ordinal = utils.location(comment) .. " " .. comment.comment,
            filename = absolute_file(comment),
            lnum = comment.line_start,
            col = 1,
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      previewer = preview.telescope_comment_previewer(),
      layout_strategy = "horizontal",
      layout_config = {
        preview_width = 0.5,
      },
      attach_mappings = function(prompt_bufnr, map)
        actions.select_default:replace(function()
          actions.close(prompt_bufnr)
          local selection = action_state.get_selected_entry()
          if selection then
            jump_to_comment(selection.value)
          end
        end)
        return true
      end,
    })
    :find()

  return true
end

--- List all comments using fzf-lua
function M.list_with_fzf_lua()
  local ok, fzf = pcall(require, "fzf-lua")
  if not ok then
    return false
  end

  local comments = state.get_comments()

  if #comments == 0 then
    vim.notify("No comments to display", vim.log.levels.INFO)
    return true
  end

  -- Sort by file and line
  table.sort(comments, function(a, b)
    local a_file, b_file = utils.display_file(a), utils.display_file(b)
    if a_file ~= b_file then
      return a_file < b_file
    end
    return (a.line_start or 0) < (b.line_start or 0)
  end)

  -- Clean up any previous temp buffers
  if M._temp_buffers then
    for _, bufnr in ipairs(M._temp_buffers) do
      if vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_delete(bufnr, { force = true })
      end
    end
  end

  -- Create preview buffers for all comments
  local formatter = require("commentary.formatter")
  local preview_buffers, entries = {}, {}
  M._temp_buffers = {}

  for i, comment in ipairs(comments) do
    -- Create a scratch buffer
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_option(bufnr, "buftype", "nofile")
    vim.api.nvim_buf_set_option(bufnr, "bufhidden", "hide")
    vim.api.nvim_buf_set_option(bufnr, "swapfile", false)
    vim.api.nvim_buf_set_option(bufnr, "filetype", "markdown")

    -- Set content
    local lines = formatter.format_single(comment)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)

    preview_buffers[i] = bufnr
    table.insert(M._temp_buffers, bufnr)
  end

  -- Create custom previewer using builtin.buffer_or_file as base
  local builtin = require("fzf-lua.previewer.builtin")
  local CommentPreviewer = builtin.buffer_or_file:extend()

  function CommentPreviewer:new(o, opts, fzf_win)
    CommentPreviewer.super.new(self, o, opts, fzf_win)
    self.title = "Comment Details"
    self.syntax = true
    self.syntax_limit_l = 0
    self.comments_data = comments -- Store comments for title update
    return self
  end

  function CommentPreviewer:populate_preview_buf(entry_str)
    if not self.win or not self.win:validate_preview() then
      return
    end

    local matched_buffer = nil
    for i, c in ipairs(comments) do
      if entries[i] == entry_str then
        -- Store current comment info for title
        self.current_comment = c
        self.current_index = i
        matched_buffer = preview_buffers[i]
        break
      end
    end

    if not matched_buffer then
      return
    end

    -- Get content from the prepared buffer
    local lines = vim.api.nvim_buf_get_lines(matched_buffer, 0, -1, false)

    -- Get or create temp buffer for preview
    local tmpbuf = self:get_tmp_buffer()

    -- Set the content
    vim.api.nvim_buf_set_lines(tmpbuf, 0, -1, false, lines)

    -- Set filetype for syntax highlighting
    vim.api.nvim_buf_set_option(tmpbuf, "filetype", "markdown")

    -- Set preview buffer
    self:set_preview_buf(tmpbuf)

    -- Update title and other post processing
    self:preview_buf_post({ path = "comment.md", line = 1, col = 1 })
  end

  function CommentPreviewer:parse_entry(entry_str)
    -- We handle everything in populate_preview_buf, so just return a dummy entry
    return { path = "dummy", line = 1, col = 1 }
  end

  function CommentPreviewer:update_title(entry)
    -- Override the title update to show comment info instead of temp file name
    if self.current_comment then
      local title = utils.location(self.current_comment)
      -- Don't apply title_fnamemodify - we want full path
      self.win:update_preview_title(" " .. title .. " ")
    else
      -- Fallback to parent implementation
      CommentPreviewer.super.update_title(self, entry)
    end
  end

  -- Create entries for display (use full path like yank function)
  local comments_by_entry = {}
  for _, comment_data in ipairs(comments) do
    local text = comment_data.comment:match("^[^\n]*") or comment_data.comment

    -- Use full path:line: format for display (same as yank)
    local entry = string.format("%s: %s%s", utils.location(comment_data), anchor_label(comment_data), text)
    table.insert(entries, entry)
    comments_by_entry[entry] = comment_data
  end

  -- Setup cleanup function
  local function cleanup_temp_buffers()
    if M._temp_buffers then
      for _, bufnr in ipairs(M._temp_buffers) do
        if vim.api.nvim_buf_is_valid(bufnr) then
          vim.api.nvim_buf_delete(bufnr, { force = true })
        end
      end
      M._temp_buffers = nil
    end
  end

  fzf.fzf_exec(entries, {
    prompt = "Code Review Comments> ",
    previewer = {
      _ctor = function()
        return CommentPreviewer
      end,
    },
    preview_window = "right:50%:wrap",
    -- Called when fzf window is closed (including ESC)
    fn_post = function()
      vim.defer_fn(cleanup_temp_buffers, 100)
    end,
    actions = {
      ["default"] = function(selected)
        if not selected or #selected == 0 then
          return
        end

        local comment = comments_by_entry[selected[1]]
        if comment then
          jump_to_comment(comment)
        end
      end,
    },
  })

  return true
end

--- List all comments using available picker
function M.list_comments()
  -- Try Telescope first
  if M.list_with_telescope() then
    return
  end

  -- Try fzf-lua
  if M.list_with_fzf_lua() then
    return
  end

  -- Fallback to quickfix
  M.list_with_quickfix()
end

--- List all threads using quickfix
---@param sort_mode? "activity"|"file"|"staged"|fun(a: table, b: table): boolean
function M.list_threads_with_quickfix(sort_mode)
  local thread_list = prepare_threads(sort_mode)
  if not thread_list then return end

  -- Convert threads to quickfix items
  local qf_items = {}
  for _, thread_info in ipairs(thread_list) do
    local thread_data = thread_info.data
    local root_comment = thread_data.root_comment

    -- Create preview text with thread info
    local text = string.format(
      "%s%s%s",
      thread_count_label(thread_data),
      anchor_label(root_comment),
      thread_text(thread_data)
    )

    if #text > 80 then
      text = text:sub(1, 77) .. "..."
    end

    local attached = anchor.is_attached(root_comment)
    table.insert(qf_items, {
      filename = attached and absolute_file(root_comment) or "",
      lnum = attached and (root_comment.line_start or 1) or 0,
      col = attached and 1 or 0,
      valid = attached and 1 or 0,
      text = text,
      user_data = root_comment,
    })
  end

  -- Set quickfix list
  vim.fn.setqflist({}, "r", {
    title = "Code Review Threads",
    items = qf_items,
    idx = #qf_items,
  })

  -- Open quickfix window
  vim.cmd("copen")
end

--- List all threads using fzf-lua
---@param sort_mode? "activity"|"file"|"staged"|fun(a: table, b: table): boolean
function M.list_threads_with_fzf_lua(sort_mode)
  local ok, fzf = pcall(require, "fzf-lua")
  if not ok then
    return false
  end

  local thread_list = prepare_threads(sort_mode)
  if not thread_list then return true end
  -- fzf's default layout puts the first result at the bottom beside the
  -- prompt. Reverse the top-to-bottom order so the newest thread starts there.
  local picker_threads = reverse_copy(thread_list)

  -- Create entries
  local entries = {}
  for _, thread_info in ipairs(picker_threads) do
    local root_comment = thread_info.data.root_comment

    local preview_text = thread_text(thread_info.data)
    if #preview_text > 50 then
      preview_text = preview_text:sub(1, 47) .. "..."
    end

    local entry = string.format(
      "%s: %s%s%s",
      utils.location(root_comment),
      thread_count_label(thread_info.data),
      thread_label(thread_info.data),
      preview_text
    )

    table.insert(entries, {
      display = entry,
      thread_id = thread_info.id,
      root_comment = root_comment,
      thread_data = thread_info.data,
    })
  end

  -- Create preview buffers for all threads
  local preview_buffers = {}
  local temp_buffers = {}

  for _, thread_info in ipairs(picker_threads) do
    -- Create a scratch buffer
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_option(bufnr, "buftype", "nofile")
    vim.api.nvim_buf_set_option(bufnr, "bufhidden", "hide")
    vim.api.nvim_buf_set_option(bufnr, "swapfile", false)
    vim.api.nvim_buf_set_option(bufnr, "filetype", "markdown")

    local lines = preview.format_thread(thread_info)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    preview_buffers[thread_info.id] = bufnr
    table.insert(temp_buffers, bufnr)
  end

  -- Create custom previewer
  local builtin = require("fzf-lua.previewer.builtin")
  local ThreadPreviewer = builtin.buffer_or_file:extend()

  function ThreadPreviewer:new(o, opts, fzf_win)
    ThreadPreviewer.super.new(self, o, opts, fzf_win)
    self.title = "Thread Details"
    self.syntax = true
    self.syntax_limit_l = 0
    -- Store references to data needed in populate_preview_buf
    self.entries = entries
    self.preview_buffers = preview_buffers
    return self
  end

  function ThreadPreviewer:populate_preview_buf(entry_str)
    if not self.win or not self.win:validate_preview() then
      return
    end

    -- Find matching entry by display string
    local matched_buffer = nil
    local matched_thread = nil
    for index, entry in ipairs(self.entries) do
      if tostring(index) .. "\t" .. entry.display == entry_str then
        matched_buffer = self.preview_buffers[entry.thread_id]
        matched_thread = entry
        break
      end
    end

    if not matched_buffer then
      return
    end

    -- Get content from the prepared buffer
    local lines = vim.api.nvim_buf_get_lines(matched_buffer, 0, -1, false)

    -- Get or create temp buffer for preview
    local tmpbuf = self:get_tmp_buffer()

    -- Set the content
    vim.api.nvim_buf_set_lines(tmpbuf, 0, -1, false, lines)

    -- Set filetype for syntax highlighting
    vim.api.nvim_buf_set_option(tmpbuf, "filetype", "markdown")

    -- Set preview buffer
    self:set_preview_buf(tmpbuf)

    -- Store current thread info for title update
    self.current_thread = matched_thread

    -- Update title and other post processing
    self:preview_buf_post({ path = "thread.md", line = 1, col = 1 })
  end

  function ThreadPreviewer:parse_entry(entry_str)
    -- We handle everything in populate_preview_buf
    return { path = "dummy", line = 1, col = 1 }
  end

  function ThreadPreviewer:update_title(entry)
    -- Override the title update to show thread info instead of temp file name
    if self.current_thread then
      local root = self.current_thread.root_comment
      local title = utils.location(root)
      -- Don't apply title_fnamemodify - we want full path
      self.win:update_preview_title(" " .. title .. " ")
    else
      -- Fallback to parent implementation
      ThreadPreviewer.super.update_title(self, entry)
    end
  end

  -- Setup cleanup function
  local function cleanup_temp_buffers()
    for _, bufnr in ipairs(temp_buffers) do
      if vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_delete(bufnr, { force = true })
      end
    end
  end

  -- Create display strings
  local display_strings = {}
  local entries_by_display = {}
  for index, entry in ipairs(entries) do
    -- Hidden numeric identity keeps duplicate file/text rows distinguishable.
    local display = tostring(index) .. "\t" .. entry.display
    table.insert(display_strings, display)
    entries_by_display[display] = entry
  end

  local function fzf_key(option)
    return (config.get("integrations." .. option):lower():gsub("<c%-([^>]+)>", "ctrl-%1"))
  end
  local function items_of(selected)
    local items = {}
    for _, display in ipairs(selected or {}) do
      local entry = entries_by_display[display]
      if entry then
        table.insert(items, { id = entry.thread_id, data = entry.thread_data })
      end
    end
    return items
  end

  fzf.fzf_exec(display_strings, {
    prompt = "Code Review Threads> ",
    fzf_opts = {
      ["--layout"] = "default",
      ["--multi"] = true,
      ["--delimiter"] = "\t",
      ["--with-nth"] = "2..",
    },
    previewer = {
      _ctor = function()
        return ThreadPreviewer
      end,
    },
    preview_window = "right:50%:wrap",
    fn_post = function()
      vim.defer_fn(cleanup_temp_buffers, 100)
    end,
    actions = {
      [fzf_key("stage_key")] = function(selected)
        stage_threads(items_of(selected))
      end,
      [fzf_key("submit_key")] = function(selected)
        local item = items_of(selected)[1]
        local comment = item and sendable_comment(item.data)
        if comment then require("commentary").submit_comment(comment) end
      end,
      [fzf_key("finish_key")] = function(selected)
        local item = items_of(selected)[1]
        require("commentary.forge").finish(item and item.data.root_comment.root or state.project_root())
      end,
      -- The last one wins if keys are the same. Deletion had its key first.
      [fzf_key("delete_threads_key")] = function(selected)
        delete_threads(items_of(selected))
      end,
      ["default"] = function(selected)
        if not selected or #selected == 0 then
          return
        end

        -- Find matching entry
        local entry = entries_by_display[selected[1]]
        if entry then
          open_thread(entry.thread_data)
        end
      end,
    },
  })

  return true
end

--- List all threads using telescope
---@param sort_mode? "activity"|"file"|"staged"|fun(a: table, b: table): boolean
function M.list_threads_with_telescope(sort_mode)
  local ok = pcall(require, "telescope")
  if not ok then
    return false
  end

  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local entry_display = require("telescope.pickers.entry_display")

  local thread_list = prepare_threads(sort_mode)
  if not thread_list then return true end
  -- Telescope's descending layout renders the first finder result at the
  -- bottom. Reverse the desired visual order so recent activity is selected.
  local picker_threads = reverse_copy(thread_list)

  local make_display = make_telescope_thread_displayer(entry_display)
  vim.api.nvim_set_hl(0, "CommentaryThreadCount", {
    default = true,
    link = "TelescopeResultsSpecialComment",
  })

  pickers
    .new({}, {
      prompt_title = "Code Review Threads",
      finder = finders.new_table({
        results = picker_threads,
        entry_maker = function(thread_info)
          local root_comment = thread_info.data.root_comment
          local ordinal = format_telescope_thread_entry(thread_info)
          return {
            value = thread_info,
            display = make_display,
            ordinal = ordinal,
            filename = absolute_file(root_comment),
            lnum = root_comment.line_start,
            col = 1,
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      sorting_strategy = "descending",
      default_selection_index = 1,
      previewer = preview.telescope_thread_previewer(),
      layout_strategy = "horizontal",
      layout_config = {
        preview_width = 0.5,
      },
      attach_mappings = function(prompt_bufnr, map)
        for _, mode in ipairs({ "i", "n" }) do
          map(mode, config.get("integrations.stage_key"), function()
            stage_telescope_threads(prompt_bufnr)
          end)
          map(mode, config.get("integrations.submit_key"), function()
            local entry = action_state.get_selected_entry()
            local comment = entry and sendable_comment(entry.value.data)
            if comment then
              actions.close(prompt_bufnr)
              require("commentary").submit_comment(comment)
            end
          end)
          map(mode, config.get("integrations.finish_key"), function()
            local entry = action_state.get_selected_entry()
            actions.close(prompt_bufnr)
            require("commentary.forge").finish(entry and entry.value.data.root_comment.root or state.project_root())
          end)
          -- The last one wins if keys are the same. Deletion had its key first.
          map(mode, config.get("integrations.delete_threads_key"), function()
            delete_telescope_threads(prompt_bufnr)
          end)
        end
        actions.select_default:replace(function()
          local selection = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if selection then
            open_thread(selection.value.data)
          end
        end)
        return true
      end,
    })
    :find()

  return true
end

--- List all threads
---@param sort_mode? "activity"|"file"|"staged"|fun(a: table, b: table): boolean
function M.list_threads(sort_mode)
  -- Opening the picker is an explicit request for the current review state.
  -- In particular, re-read existing thread files because changing their
  -- contents does not update the storage directory's mtime.
  state.request_sync(function()
    if not M.list_threads_with_telescope(sort_mode) and not M.list_threads_with_fzf_lua(sort_mode) then
      M.list_threads_with_quickfix(sort_mode)
    end
  end)
end

M.open_thread = open_thread
M.label = anchor_label

M._comment_to_qf_item = comment_to_qf_item
M._jump_to_comment = jump_to_comment
M._open_thread = open_thread
M._format_telescope_thread_entry = format_telescope_thread_entry
M._make_telescope_thread_displayer = make_telescope_thread_displayer
M._sort_thread_list = sort_thread_list
M._reverse_copy = reverse_copy
M._delete_threads = delete_threads
M._stage_threads = stage_threads
M._delete_telescope_threads = delete_telescope_threads

return M
