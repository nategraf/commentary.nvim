local M = {}

local utils = require("commentary.utils")

local config = require("commentary.config")

M._confirm_unsaved_close = function()
  return vim.fn.confirm("Save changes to this review comment?", "&Save\n&Discard\n&Cancel", 3)
end

local function enable_wrapped_navigation(buf)
  vim.keymap.set("n", "j", "gj", {
    buffer = buf,
    noremap = true,
    silent = true,
    desc = "Move down one visible line",
  })
  vim.keymap.set("n", "k", "gk", {
    buffer = buf,
    noremap = true,
    silent = true,
    desc = "Move up one visible line",
  })
end

--- Place a window beside a range of lines without covering it. Buffer line
--- numbers are not screen rows: lines wrap, carry virtual lines, or are hidden.
---@param win integer Source window
---@param first integer First line of the range, 1-based
---@param last integer Last line of the range, 1-based
---@param height integer Total height of the new window, including its border
---@return integer row Row relative to the source window, 0-based
local function row_beside(win, first, last, height)
  local info = vim.fn.getwininfo(win)[1]
  local win_top = info.winrow + info.winbar
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  last = math.min(last, count)

  local function screen_row(line)
    -- A hidden line has no row of its own; it belongs to the text above it.
    for candidate = line, math.max(info.topline, 1), -1 do
      local row = utils.is_line_hidden(win, candidate) and 0 or vim.fn.screenpos(win, candidate, 1).row
      if row > 0 then
        return row
      end
    end
  end

  -- Virtual lines below a line are reported with the next visible line.
  local function rows_through_end()
    local from = { start_row = last - 1, start_vcol = 0 }
    for line = last + 1, count do
      local range = vim.tbl_extend("force", from, { end_row = line - 1 })
      local whole = vim.api.nvim_win_text_height(win, range).all
      local before = vim.api.nvim_win_text_height(win, vim.tbl_extend("force", range, { end_vcol = 0 })).all
      if whole > before then
        return before
      end
    end
    return vim.api.nvim_win_text_height(win, from).all
  end

  local top = (screen_row(first) or win_top) - win_top
  local bottom = (screen_row(last) or win_top) - win_top + rows_through_end()
  if bottom + height <= info.height - info.winbar then
    return bottom
  elseif top >= height then
    return top - height
  end
  return math.max(0, info.height - info.winbar - height)
end

M._row_beside = row_beside

local function set_float_colors(win)
  vim.wo[win][0].winhighlight = "NormalFloat:CommentaryFloat,FloatBorder:CommentaryFloatBorder"
end

M._set_float_colors = set_float_colors

--- Leave the windows of this plugin, before a file is opened in the current one.
function M.leave_own_window()
  if not vim.wo.winfixbuf then
    return
  end
  if vim.api.nvim_buf_get_name(0):find("^commentary://comments/") then
    vim.api.nvim_win_close(0, true)
  end
  if vim.wo.winfixbuf then
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(win).relative == "" and not vim.wo[win].winfixbuf then
        vim.api.nvim_set_current_win(win)
        return
      end
    end
  end
end

--- The window that shows a buffer now. CTRL-W T and the like move it to a new one.
local function window_of(buf)
  if vim.api.nvim_get_current_buf() == buf then
    return vim.api.nvim_get_current_win()
  end
  return vim.fn.win_findbuf(buf)[1]
end

--- Close the window that shows a buffer, which may be the last one.
local function close_window(buf)
  local win = window_of(buf)
  if win and not pcall(vim.api.nvim_win_close, win, true) then
    vim.api.nvim_win_call(win, function() vim.cmd("enew") end)
  end
end

--- Keep a window of the plugin for its own text. A new window has the jumps of the
--- one it came from, so CTRL-O would show the code in it.
local function dedicate(win)
  vim.api.nvim_win_call(win, function() vim.cmd("clearjumps") end)
  vim.wo[win].winfixbuf = vim.api.nvim_win_get_config(win).relative ~= ""
end

local function border_rows(border)
  return (border == nil or border == "none" or border == "") and 0 or 2
end

--- Let files that a comment names open in another window than the comment's.
function M.setup_file_navigation(buf)
  local function open_file_in_split()
    local comment_win = vim.api.nvim_get_current_win()
    local opened, err = pcall(vim.cmd, "wincmd f")
    if not opened then
      vim.notify(tostring(err), vim.log.levels.ERROR)
      return
    end

    local file_win = vim.api.nvim_get_current_win()
    if file_win == comment_win then
      return
    end

    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(file_win),
      once = true,
      callback = function()
        vim.schedule(function()
          if vim.api.nvim_win_is_valid(comment_win) then
            vim.api.nvim_set_current_win(comment_win)
          end
        end)
      end,
    })
  end

  for _, lhs in ipairs({ "gf", "<C-w>f" }) do
    vim.keymap.set("n", lhs, open_file_in_split, {
      buffer = buf,
      desc = "Open file under cursor in a split",
    })
  end
end

--- The key of an action, if it has one.
---@param action string
---@return string?
function M.configured_key(action)
  local keymaps = config.get("keymaps")
  if not keymaps then
    return nil
  end

  local mapping = keymaps[action]
  if type(mapping) == "string" then
    return mapping
  end
  if type(mapping) == "table" then
    return mapping.key
  end
end

---@param buf integer
---@param comment_by_line table<integer, table>
---@param redraw fun()? Shows the comments again after staging. Without it, the window closes for that too.
---@param stay boolean? Keep the window open for every action
function M.setup_comment_actions(buf, comment_by_line, redraw, stay)
  -- Not every line has a comment, and a list with gaps cannot be a Vim variable.
  local by_line = vim.empty_dict()
  for line, comment in pairs(comment_by_line) do
    by_line[tostring(line)] = { id = comment.id, root = comment.root }
  end
  vim.b[buf].commentary_comments = by_line
  local actions = {
    delete_comment = {
      method = "delete_comment",
      desc = "Delete displayed review comment",
    },
    edit_comment = {
      method = "edit_comment",
      desc = "Edit displayed review comment",
    },
    reply_comment = {
      method = "reply_to_comment",
      desc = "Reply to displayed review comment",
    },
    stage_comment = {
      method = "stage_comment",
      desc = "Stage or unstage displayed review comment",
    },
    submit_comment = {
      method = "submit_comment",
      desc = "Send displayed review comment",
    },
  }

  for action, action_config in pairs(actions) do
    local key = M.configured_key(action)
    if key then
      local method = action_config.method
      vim.keymap.set("n", key, function()
        local row = vim.api.nvim_win_get_cursor(0)[1]
        local comment = comment_by_line[row]
        if not comment then
          vim.notify("No review comment under cursor", vim.log.levels.WARN)
          return
        end

        if action == "stage_comment" and redraw then
          require("commentary").stage_comment(comment)
          redraw()
          return
        end
        if not stay then close_window(buf) end
        require("commentary")[method](comment)
      end, {
        buffer = buf,
        noremap = true,
        silent = true,
        desc = action_config.desc,
      })
    end
  end
end

function M.comment_under_cursor()
  local comments = vim.b.commentary_comments
  local comment = comments and comments[tostring(vim.api.nvim_win_get_cursor(0)[1])]
  return comment and require("commentary.state").get_comment(comment.id, comment.root) or nil
end

--- Show generic input window
---@param opts table Options: title, on_submit, initial_text
function M.get_input(opts)
  opts = opts or {}
  local conf = config.get("ui.input_window")

  -- Create buffer
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_option(buf, "bufhidden", "wipe")
  vim.api.nvim_buf_set_option(buf, "filetype", "markdown")
  vim.api.nvim_buf_set_option(buf, "wrap", true)
  vim.api.nvim_buf_set_option(buf, "linebreak", true)
  vim.api.nvim_buf_set_option(buf, "breakindent", true)

  -- Set initial text if provided
  if opts.initial_text then
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(opts.initial_text, "\n"))
  end

  -- Calculate window size and position
  local width = conf.width
  local height = conf.height or 10

  -- Create window centered
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    style = "minimal",
    border = conf.border,
    title = opts.title or "Input",
    title_pos = "center",
  })

  -- Setup keymaps
  local function submit()
    -- Leave insert mode before closing
    if vim.fn.mode() == "i" then
      vim.cmd("stopinsert")
    end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local text = table.concat(lines, "\n")
    vim.api.nvim_win_close(win, true)
    if opts.on_submit then
      opts.on_submit(text)
    end
  end

  local function cancel()
    -- Leave insert mode before closing
    if vim.fn.mode() == "i" then
      vim.cmd("stopinsert")
    end
    vim.api.nvim_win_close(win, true)
    if opts.on_cancel then
      opts.on_cancel()
    end
  end

  -- Buffer-local keymaps
  vim.keymap.set("n", "<CR>", submit, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<C-CR>", submit, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<leader>q", cancel, { buffer = buf, nowait = true })
  vim.keymap.set("n", "q", cancel, { buffer = buf, nowait = true })
  vim.keymap.set("i", "<C-CR>", submit, { buffer = buf, nowait = true })
  vim.keymap.set("i", "<C-c>", cancel, { buffer = buf, nowait = true })

  -- Start in insert mode
  vim.cmd("startinsert")
end

--- Select from a list of comments
---@param comments table[] List of comments
---@param callback function(comment?) Called with selected comment or nil
function M.select_comment(comments, callback)
  if #comments == 0 then
    callback(nil)
    return
  end

  local items = {}
  for i, comment in ipairs(comments) do
    local preview = comment.comment:sub(1, 50)
    if #comment.comment > 50 then
      preview = preview .. "..."
    end
    table.insert(items, string.format("%d. %s", i, preview))
  end

  vim.ui.select(items, {
    prompt = "Select comment:",
  }, function(choice, idx)
    if choice and idx then
      callback(comments[idx])
    else
      callback(nil)
    end
  end)
end

--- Show comment input window
---@param callback function(string?) Called with the comment text or nil if cancelled. Returns false and a
--- message if the text was not saved; the window then stays open.
---@param context table? Optional context with line_start and line_end
---@param title string? Optional window title (defaults to config)
---@param initial_text string? Optional text used to populate the input buffer
---@param submit (fun(text: string): boolean, string?)? What the submit key does, if that is more than saving.
--- Returns false and a message to keep the window open.
function M.show_comment_input(callback, context, title, initial_text, submit)
  local conf = config.get("ui.input_window")

  -- Create buffer
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_option(buf, "bufhidden", "wipe")
  vim.api.nvim_buf_set_option(buf, "buftype", "acwrite")
  vim.api.nvim_buf_set_option(buf, "filetype", "markdown")
  -- Enable word wrap
  vim.api.nvim_buf_set_option(buf, "wrap", true)
  vim.api.nvim_buf_set_option(buf, "linebreak", true)
  vim.api.nvim_buf_set_option(buf, "breakindent", true)
  -- Set unique buffer name for identification
  vim.api.nvim_buf_set_name(buf, string.format("commentary://input/%d", buf))

  if initial_text ~= nil then
    local initial_lines = vim.split(initial_text, "\n", { plain = true })
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, initial_lines)
  end
  vim.api.nvim_buf_set_option(buf, "modified", false)

  -- Variables to track window and dynamic height
  local win
  local current_height = conf.height

  -- Get cursor and window info
  local win_id = vim.api.nvim_get_current_win()
  local cursor = vim.api.nvim_win_get_cursor(win_id)

  -- On a page, lines of the commented file mean nothing.
  if vim.b.commentary_page then context = nil end

  -- Get selection range to position below it
  local mode = vim.fn.mode()
  local target_line = cursor[1]

  if context and context.line_end then
    -- Use context end line if provided
    target_line = context.line_end
  elseif mode:match("[vV]") then
    -- In visual mode, get the end of selection
    local _, _, end_line, _ = require("commentary.utils").get_visual_range()
    target_line = end_line
  end

  -- Calculate window size and position
  local width = conf.width
  local height = current_height

  local first_line = context and context.line_start or target_line
  local row = row_beside(win_id, first_line, target_line, height + border_rows(conf.border))

  -- Create window
  win = vim.api.nvim_open_win(buf, true, {
    relative = "win",
    row = row,
    col = vim.fn.wincol() - 1,
    width = width,
    height = height,
    style = "minimal",
    border = conf.border,
    title = title or conf.title,
    title_pos = conf.title_pos,
  })

  set_float_colors(win)
  -- Ensure wrap options are set for the window
  vim.api.nvim_win_set_option(win, "wrap", true)
  vim.api.nvim_win_set_option(win, "linebreak", true)

  if initial_text ~= nil then
    local line_count = vim.api.nvim_buf_line_count(buf)
    local last_line = vim.api.nvim_buf_get_lines(buf, line_count - 1, line_count, false)[1] or ""
    vim.api.nvim_win_set_cursor(win, { line_count, #last_line })
  end

  -- Setup keymaps
  local saved_text
  local initial_buffer_text = initial_text or ""
  local close_handled = false
  local cancel_notified = false

  local function get_text()
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    return table.concat(lines, "\n")
  end

  local function notify_cancelled()
    if not cancel_notified then
      cancel_notified = true
      callback(nil)
    end
  end

  local function save_text()
    local text = get_text()
    if text == saved_text then
      vim.api.nvim_buf_set_option(buf, "modified", false)
      return true
    end

    local ok, result, problem = pcall(callback, text)
    if not ok or result == false then
      local message = ok and (problem or "Failed to save review comment") or tostring(result)
      vim.notify(message, vim.log.levels.ERROR)
      return false
    end

    saved_text = text
    vim.api.nvim_buf_set_option(buf, "modified", false)
    return true
  end

  local function request_close()
    if close_handled then
      return true
    end

    local text = get_text()
    local baseline = saved_text == nil and initial_buffer_text or saved_text
    local changed = text ~= baseline
    local needs_prompt = changed and (saved_text ~= nil or initial_text ~= nil or vim.trim(text) ~= "")

    if needs_prompt then
      local choice = M._confirm_unsaved_close()
      if choice == 1 then
        if not save_text() then
          return false
        end
      elseif choice == 2 then
        notify_cancelled()
        vim.api.nvim_buf_set_option(buf, "modified", false)
      else
        return false
      end
    else
      if saved_text == nil and initial_text == nil then
        notify_cancelled()
      end
      vim.api.nvim_buf_set_option(buf, "modified", false)
    end

    close_handled = true
    return true
  end

  local function close_with_text()
    -- Leave insert mode before closing
    if vim.fn.mode() == "i" then
      vim.cmd("stopinsert")
    end
    if initial_text == nil and saved_text == nil and vim.trim(get_text()) == "" then
      notify_cancelled()
      vim.api.nvim_buf_set_option(buf, "modified", false)
      close_handled = true
      close_window(buf)
    elseif submit then
      local ok, problem = submit(get_text())
      if not ok then
        vim.notify(problem, vim.log.levels.ERROR)
        return
      end
      vim.api.nvim_buf_set_option(buf, "modified", false)
      close_handled = true
      close_window(buf)
    elseif save_text() then
      close_handled = true
      close_window(buf)
    end
  end

  local function close_cancelled()
    -- Leave insert mode before closing
    if vim.fn.mode() == "i" then
      vim.cmd("stopinsert")
    end
    if request_close() then
      close_window(buf)
    end
  end

  -- Normal mode mappings
  vim.api.nvim_buf_set_keymap(buf, "n", "<C-CR>", "", {
    noremap = true,
    callback = close_with_text,
  })

  vim.api.nvim_buf_set_keymap(buf, "n", "q", "", {
    noremap = true,
    callback = close_cancelled,
    desc = "Close review comment",
  })

  -- Insert mode mappings
  vim.api.nvim_buf_set_keymap(buf, "i", "<C-CR>", "", {
    noremap = true,
    callback = close_with_text,
  })

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      if not save_text() then
        error("Failed to save review comment")
      end
    end,
  })

  vim.api.nvim_create_autocmd("QuitPre", {
    buffer = buf,
    callback = function()
      if vim.api.nvim_buf_is_valid(buf) and not request_close() then
        error("Close cancelled")
      end
    end,
  })
  M.setup_file_navigation(buf)
  dedicate(win)

  -- Function to adjust window height based on content
  local function adjust_window_height()
    if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then
      return
    end

    -- Ask the renderer, which also accounts for word wrapping and indentation.
    local total_lines = vim.api.nvim_win_text_height(win, {}).all
    -- Text height excludes the insertion cursor beyond EOL. At a wrap
    -- boundary that cursor needs another row, or the text scrolls out of view.
    vim.api.nvim_win_call(win, function()
      local cursor_pos = vim.api.nvim_win_get_cursor(win)
      local line = vim.api.nvim_get_current_line()
      local text_width = vim.api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
      local column = vim.fn.virtcol(".")
      if vim.fn.mode():match("^[iR]") and cursor_pos[2] >= #line and column > 1
        and text_width > 0 and (column - 1) % text_width == 0 then
        total_lines = total_lines + 1
      end
    end)

    -- Calculate new height (minimum conf.height, maximum conf.max_height)
    local max_height = conf.max_height or 20
    local new_height = math.max(conf.height, math.min(total_lines, max_height))

    -- Update window height if changed
    if new_height ~= current_height then
      current_height = new_height
      vim.api.nvim_win_set_config(win, {
        height = new_height,
      })
      if total_lines <= new_height then
        -- Growing a scrolled window does not automatically restore its top.
        -- Reveal all text when it fits, without moving the editing cursor.
        vim.api.nvim_win_call(win, function() vim.fn.winrestview({ topline = 1, skipcol = 0 }) end)
      end
    end
  end

  -- Set up autocmd to adjust height on text change
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP", "CursorMovedI", "InsertEnter", "InsertLeave" }, {
    buffer = buf,
    callback = adjust_window_height,
  })
  -- md-mode.nvim renders the text after these events, and that changes its height.
  local drawn = vim.api.nvim_create_autocmd("User", {
    pattern = "MdModeDraw",
    callback = function(event)
      if event.data and event.data.buf == buf then
        adjust_window_height()
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function() pcall(vim.api.nvim_del_autocmd, drawn) end,
  })

  -- Also trigger on cursor movement in insert mode to catch new lines immediately
  vim.api.nvim_buf_set_keymap(buf, "i", "<CR>", "", {
    noremap = true,
    callback = function()
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "n", false)
      vim.schedule(adjust_window_height)
    end,
  })

  -- Initial adjustment
  adjust_window_height()

  -- Store callback functions for external access
  vim.b[buf]._commentary_submit = close_with_text
  vim.b[buf]._commentary_save = save_text
  vim.b[buf]._commentary_cancel = close_cancelled

  -- Trigger User event after everything is set up
  vim.api.nvim_exec_autocmds("User", {
    pattern = "CommentaryInputEnter",
    data = { buf = buf, win = win },
  })

  -- New comments are ready for immediate typing. Existing comments open in
  -- normal mode so navigation and editing behave like a regular buffer.
  if initial_text == nil then
    vim.cmd("startinsert")
  end
end

local ns_preview = vim.api.nvim_create_namespace("CommentaryPreview")
-- The comments that each part of a preview is from, by buffer and extmark.
local preview_sources = {} ---@type table<integer, table<integer, { comment: table, text: string? }>>

--- The comments in a preview, by the row of their header.
local function preview_sections(buf)
  local sections = {}
  for _, section in ipairs(require("commentary.formatter").parse(
    table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))) do
    sections[section.row] = section
    section.row = nil
  end
  return sections
end

local function remember_sources(buf, headers)
  local sources = {}
  local sections = preview_sections(buf)
  for _, header in ipairs(headers) do
    local id = vim.api.nvim_buf_set_extmark(buf, ns_preview, header.row, 0, {
      end_row = header.row + 1, invalidate = true, undo_restore = true, strict = false,
    })
    -- Changes are found by comparing the text with how it was read here.
    local section = sections[header.row]
    sources[id] = { comment = header.comment, text = section and section.comment }
  end
  preview_sources[buf] = sources
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf, once = true, callback = function() preview_sources[buf] = nil end,
  })
end

--- Show preview window
---@param content string The formatted content
---@param format string Deprecated, always uses markdown
---@param root string? Project that the content is from, and that saving it changes
---@param headers { row: integer, comment: table }[]? The rows where comments start
function M.show_preview(content, format, root, headers)
  local conf = config.get("ui.preview")
  local buf

  -- Create split
  if conf.split == "vertical" then
    -- Create new buffer for the split
    buf = vim.api.nvim_create_buf(false, true)
    vim.cmd(string.format("vsplit | vertical resize %d", conf.vertical_width))
    vim.api.nvim_win_set_buf(0, buf)
  elseif conf.split == "horizontal" then
    -- Create new buffer for the split
    buf = vim.api.nvim_create_buf(false, true)
    vim.cmd(string.format("split | resize %d", conf.horizontal_height))
    vim.api.nvim_win_set_buf(0, buf)
  else
    -- Float window
    buf = vim.api.nvim_create_buf(false, true)
    local float_conf = conf.float
    local width = math.floor(vim.o.columns * float_conf.width)
    local height = math.floor(vim.o.lines * float_conf.height)
    local row = math.floor((vim.o.lines - height) / 2)
    local col = math.floor((vim.o.columns - width) / 2)

    local win = vim.api.nvim_open_win(buf, true, {
      relative = "editor",
      row = row,
      col = col,
      width = width,
      height = height,
      style = "minimal",
      border = float_conf.border,
      title = float_conf.title,
      title_pos = float_conf.title_pos,
    })
    set_float_colors(win)
  end

  dedicate(vim.api.nvim_get_current_win())
  -- Set buffer content and options
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(content, "\n"))
  vim.api.nvim_buf_set_option(buf, "filetype", "markdown")
  vim.api.nvim_buf_set_option(buf, "buftype", "acwrite")
  vim.api.nvim_buf_set_option(buf, "bufhidden", "wipe")
  -- Set unique buffer name for identification
  vim.api.nvim_buf_set_name(buf, string.format("commentary://preview/%d", buf))
  -- Trigger User event
  vim.api.nvim_exec_autocmds("User", {
    pattern = "CommentaryPreviewEnter",
    data = { buf = buf },
  })
  vim.b[buf].commentary_root = root
  remember_sources(buf, headers or {})
  -- Mark as not modified after setting content
  vim.api.nvim_buf_set_option(buf, "modified", false)

  vim.api.nvim_buf_set_keymap(buf, "n", "<leader>q", "<cmd>close<CR>", {
    noremap = true,
    silent = true,
    desc = "Close preview",
  })

  -- Save handler
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      if M.handle_preview_save(buf) then
        vim.api.nvim_buf_set_option(buf, "modified", false)
      end
    end,
  })
end

--- Handle saving preview buffer. Only what was edited is changed, so comments
--- that others changed or added since the preview opened are kept.
---@param bufnr number
---@return boolean saved
function M.handle_preview_save(bufnr)
  if config.get("output.format") == "minimal" then
    vim.notify("A preview in the minimal format cannot be edited", vim.log.levels.ERROR)
    return false
  end
  local success, sections = pcall(preview_sections, bufnr)
  if not success then
    vim.notify("Failed to parse preview content: " .. tostring(sections), vim.log.levels.ERROR)
    return false
  end

  local revisions, sources = {}, preview_sources[bufnr] or {}
  for id, source in pairs(sources) do
    local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns_preview, id, { details = true })
    local section = mark[1] and not mark[3].invalid and sections[mark[1]]
    if section then
      sections[mark[1]] = nil
    end
    if section and section.comment ~= source.text and section.comment ~= "" then
      table.insert(revisions, { id = id, seen = source.comment, text = section.comment })
    elseif not section or section.comment == "" and source.text ~= "" then
      table.insert(revisions, { id = id, seen = source.comment })
    end
  end
  -- A comment that was cut and pasted elsewhere is still the same one.
  for row, section in pairs(sections) do
    for index, revision in ipairs(revisions) do
      local source = sources[revision.id]
      if not revision.text and section.comment == source.text and section.line_start == source.comment.line_start then
        table.remove(revisions, index)
        sections[row] = nil
        break
      end
    end
  end
  local rows = vim.tbl_filter(function(row) return sections[row].comment ~= "" end, vim.tbl_keys(sections))
  table.sort(rows)
  local additions = vim.tbl_map(function(row) return sections[row] end, rows)
  if vim.iter(additions):any(function(section) return not section.file end) then
    vim.notify("A new comment in the preview needs a file above it: ## path/to/file", vim.log.levels.ERROR)
    return false
  end

  local failures = require("commentary.state").revise_comments(revisions, additions, vim.b[bufnr].commentary_root)
  local failed = {}
  for _, failure in ipairs(failures) do
    failed[failure.seen] = failure.reason
  end
  local messages = {}
  for _, revision in ipairs(revisions) do
    local reason = failed[revision.seen]
    if reason then
      table.insert(messages, string.format("%s: %s", utils.location(revision.seen),
        require("commentary.storage.edits").explain(reason)))
    elseif revision.text then
      sources[revision.id].text = revision.text
      revision.seen.comment = revision.text
    else
      sources[revision.id] = nil
    end
  end
  for _, row in ipairs(rows) do
    -- Saving again must not add it again.
    local id = vim.api.nvim_buf_set_extmark(bufnr, ns_preview, row, 0, {
      end_row = row + 1, invalidate = true, undo_restore = true, strict = false,
    })
    local added = vim.tbl_extend("force", sections[row], { root = vim.b[bufnr].commentary_root })
    sources[id] = { comment = added, text = sections[row].comment }
  end
  if #messages > 0 then
    table.sort(messages)
    vim.notify("Some comments were not changed. Open the preview again to see them as they are now.\n"
      .. table.concat(messages, "\n"), vim.log.levels.ERROR)
    return false
  end
  vim.notify("Reviews updated from preview")
  return true
end

--- Show comment list in floating window
---@param comments table[] List of comments to show
---@param opts? {split: "left"|"below"|"above"|"right", win: integer}
function M.show_comment_list(comments, opts)
  local lines, comment_by_line = require("commentary.formatter").format_view(comments)

  -- Calculate window size
  local width = 80
  local height = math.min(#lines + 2, 20)

  -- Create buffer
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_buf_set_option(buf, "modifiable", false)
  vim.api.nvim_buf_set_option(buf, "bufhidden", "wipe")
  vim.api.nvim_buf_set_option(buf, "filetype", "markdown")
  -- Set unique buffer name for identification
  vim.api.nvim_buf_set_name(buf, string.format("commentary://comments/%d", buf))
  -- Trigger User event
  vim.api.nvim_exec_autocmds("User", {
    pattern = "CommentaryCommentsEnter",
    data = { buf = buf },
  })

  local line = vim.api.nvim_win_get_cursor(0)[1]

  -- Create window
  local window_config = opts or {
    relative = "win",
    row = row_beside(vim.api.nvim_get_current_win(), line, line, height + 2),
    col = vim.fn.wincol() - 1,
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = " Review Comments ",
    title_pos = "center",
  }
  local win = vim.api.nvim_open_win(buf, true, window_config)

  set_float_colors(win)
  -- Enable word wrap in the floating window
  vim.api.nvim_win_set_option(win, "wrap", true)
  vim.api.nvim_win_set_option(win, "linebreak", true)
  enable_wrapped_navigation(buf)
  M.setup_comment_actions(buf, comment_by_line, function()
    for _, comment in ipairs(comments) do
      local current = require("commentary.state").get_comment(comment.id, comment.root)
      comment.metadata = current and current.metadata
    end
    -- This only changes the headings, so the lines stay where they are.
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, (require("commentary.formatter").format_view(comments)))
    vim.bo[buf].modifiable = false
  end)
  M.setup_file_navigation(buf)
  dedicate(win)

  -- Setup keymaps
  vim.api.nvim_buf_set_keymap(buf, "n", "<leader>q", "<cmd>close<CR>", {
    noremap = true,
    silent = true,
    desc = "Close comment window",
  })

  vim.api.nvim_buf_set_keymap(buf, "n", "q", "<cmd>close<CR>", {
    noremap = true,
    silent = true,
    desc = "Close comment window",
  })
end

M._enable_wrapped_navigation = enable_wrapped_navigation
M._setup_comment_actions = M.setup_comment_actions

return M
