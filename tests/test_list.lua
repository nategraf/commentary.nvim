local file_storage = require("commentary.storage.file")
local list = require("commentary.list")
local thread = require("commentary.thread")
local preview = require("commentary.list-preview")

require("commentary.config").setup({})

local T = MiniTest.new_set()

T["file-backed replies contribute to thread count and preview"] = function()
  local root = {
    id = "review-1",
    thread_id = "review-1_thread",
    file = "example.lua",
    line_start = 3,
    line_end = 3,
    comment = "Root comment",
    author = "Reviewer",
    timestamp = 1,
    context_lines = { "local value = 1" },
  }
  local replies = {
    vim.tbl_extend("force", vim.deepcopy(root), {
      id = "reply-1",
      parent_id = root.id,
      comment = "First reply",
      author = "Author",
      timestamp = 2,
    }),
    vim.tbl_extend("force", vim.deepcopy(root), {
      id = "reply-2",
      parent_id = root.id,
      comment = "Second reply",
      author = "Reviewer",
      timestamp = 3,
    }),
  }

  local markdown = file_storage.format_thread_as_markdown({ root, replies[1], replies[2] })
  local parsed = file_storage._parse_comment_from_file(markdown, "review-1.md")

  MiniTest.expect.equality(parsed[1].parent_id, nil)
  MiniTest.expect.equality(parsed[2].parent_id, root.id)
  MiniTest.expect.equality(parsed[3].parent_id, root.id)

  local threads = thread.build_thread_tree(parsed)
  local parsed_thread = threads[root.thread_id]
  MiniTest.expect.equality(#parsed_thread.replies, 2)

  local lines = preview.format_thread({
    id = root.thread_id,
    data = parsed_thread,
  })
  local content = table.concat(lines, "\n")
  -- Preview and the normal comment view must show the same concise content.
  require("commentary.ui").show_comment_list(parsed)
  MiniTest.expect.equality(lines, vim.api.nvim_buf_get_lines(0, 0, -1, false))
  vim.api.nvim_win_close(0, true)
  MiniTest.expect.equality(content:find("Thread Overview", 1, true), nil)
  MiniTest.expect.equality(content:find("**File**", 1, true), nil)
  MiniTest.expect.equality(content:find("local value = 1", 1, true), nil)
  MiniTest.expect.match(content, "Root comment")
  MiniTest.expect.match(content, "First reply")
  MiniTest.expect.match(content, "Second reply")
end

T["Telescope thread previews preserve consecutive blank lines"] = function()
  local root = {
    id = "review-blank-lines",
    thread_id = "review-blank-lines_thread",
    file = "example.lua",
    line_start = 3,
    line_end = 3,
    comment = "First paragraph\n\n\nSecond paragraph",
    author = "Reviewer",
    timestamp = 1,
  }

  local lines = preview.format_thread({
    id = root.thread_id,
    data = { root_comment = root, replies = {} },
  })
  local first = vim.fn.index(lines, "First paragraph") + 1
  MiniTest.expect.equality(vim.list_slice(lines, first, first + 3), {
    "First paragraph",
    "",
    "",
    "Second paragraph",
  })
end

T["Telescope renders thread rows as file, line, and text"] = function()
  local thread_info = {
    data = {
      root_comment = {
        file = "lua/commentary/list.lua",
        line_start = 12,
        line_end = 14,
        comment = "Keep the picker concise\nMore detail belongs in the preview.",
        anchor_status = "attached",
      },
      replies = { { comment = "Reply" } },
    },
  }

  MiniTest.expect.equality(
    list._format_telescope_thread_entry(thread_info),
    "lua/commentary/list.lua:12-14: [2] Keep the picker concise"
  )

  local display_items
  local make_display = list._make_telescope_thread_displayer({
    create = function(config)
      MiniTest.expect.equality(config.separator, "")
      MiniTest.expect.equality(#config.items, 4)
      return function(items)
        display_items = items
        return items[1][1] .. items[2][1] .. items[3][1] .. items[4][1]
      end
    end,
  })

  MiniTest.expect.equality(
    make_display({ value = thread_info }),
    "lua/commentary/list.lua:12-14: [2] Keep the picker concise"
  )
  MiniTest.expect.equality(display_items, {
    { "lua/commentary/list.lua:", "TelescopeResultsIdentifier" },
    { "12-14: ", "TelescopeResultsNumber" },
    { "[2] ", "CommentaryThreadCount" },
    { "Keep the picker concise", "TelescopeResultsComment" },
  })
end

T["Telescope omits the count for single-comment threads"] = function()
  local thread_info = {
    data = {
      root_comment = {
        file = "lua/commentary/list.lua",
        line_start = 12,
        line_end = 12,
        comment = "A single comment",
      },
      replies = {},
    },
  }

  MiniTest.expect.equality(
    list._format_telescope_thread_entry(thread_info),
    "lua/commentary/list.lua:12: A single comment"
  )
end

T["Telescope previews wrap long comment lines"] = function()
  local bufnr = vim.api.nvim_create_buf(false, true)
  local winid = vim.api.nvim_open_win(bufnr, false, {
    relative = "editor",
    row = 0,
    col = 0,
    width = 20,
    height = 5,
    style = "minimal",
  })

  vim.wo[winid].wrap = false
  vim.wo[winid].linebreak = false
  vim.wo[winid].breakindent = false
  preview._enable_wrapping({ state = { winid = winid } })

  MiniTest.expect.equality(vim.wo[winid].wrap, true)
  MiniTest.expect.equality(vim.wo[winid].linebreak, true)
  MiniTest.expect.equality(vim.wo[winid].breakindent, true)

  vim.api.nvim_win_close(winid, true)
  vim.api.nvim_buf_delete(bufnr, { force = true })
end

T["thread sort modes order entries from top to bottom"] = function()
  local function root(id, file, line, timestamp)
    return {
      id = id,
      thread_id = id .. "_thread",
      file = file,
      line_start = line,
      line_end = line,
      comment = id,
      author = "Reviewer",
      timestamp = timestamp,
    }
  end

  local old = root("old", "z.lua", 30, 10)
  local middle = root("middle", "m.lua", 20, 20)
  local recent = root("recent", "a.lua", 10, 5)
  local threads = {
    [old.thread_id] = { root_comment = old, replies = {} },
    [middle.thread_id] = { root_comment = middle, replies = {} },
    [recent.thread_id] = {
      root_comment = recent,
      replies = {
        vim.tbl_extend("force", vim.deepcopy(recent), {
          id = "recent-reply",
          parent_id = recent.id,
          timestamp = 30,
        }),
      },
    },
  }

  local activity = list._sort_thread_list(threads, "activity")
  MiniTest.expect.equality(vim.tbl_map(function(item)
    return item.id
  end, activity), { "old_thread", "middle_thread", "recent_thread" })
  MiniTest.expect.equality(vim.tbl_map(function(item)
    return item.activity
  end, activity), { 10, 20, 30 })

  local file = list._sort_thread_list(threads, "file")
  MiniTest.expect.equality(vim.tbl_map(function(item)
    return item.id
  end, file), { "recent_thread", "middle_thread", "old_thread" })

  local custom = list._sort_thread_list(threads, function(a, b)
    return a.id > b.id
  end)
  MiniTest.expect.equality(vim.tbl_map(function(item)
    return item.id
  end, custom), { "recent_thread", "old_thread", "middle_thread" })

  -- Telescope and fzf use bottom-up layouts, so their finder input reverses
  -- the visual top-to-bottom order and selects the newest thread first.
  local picker = list._reverse_copy(activity)
  MiniTest.expect.equality(vim.tbl_map(function(item)
    return item.id
  end, picker), { "recent_thread", "middle_thread", "old_thread" })
end

T["thread replies are chronological regardless of storage order"] = function()
  local root = {
    id = "root",
    thread_id = "root_thread",
    file = "example.lua",
    line_start = 1,
    line_end = 1,
    comment = "Root",
    timestamp = 1,
  }
  local latest = vim.tbl_extend("force", vim.deepcopy(root), {
    id = "latest",
    parent_id = root.id,
    timestamp = 3,
  })
  local earlier = vim.tbl_extend("force", vim.deepcopy(root), {
    id = "earlier",
    parent_id = root.id,
    timestamp = 2,
  })

  local built = thread.build_thread_tree({ root, latest, earlier })
  MiniTest.expect.equality(vim.tbl_map(function(item)
    return item.id
  end, built[root.thread_id].replies), { "earlier", "latest" })
end

T["opening a picker thread jumps to its code and shows the comment view"] = function()
  local path = vim.fn.tempname()
  vim.fn.writefile({ "first", "second", "third" }, path)
  local swapfile = vim.o.swapfile
  vim.o.swapfile = false
  local root = {
    id = "root",
    thread_id = "root_thread",
    file = path,
    line_start = 2,
    line_end = 2,
    comment = "Root",
    timestamp = 1,
    anchor_status = "attached",
  }
  local reply = vim.tbl_extend("force", vim.deepcopy(root), {
    id = "reply",
    parent_id = root.id,
    comment = "Reply",
    timestamp = 2,
  })

  local ui = require("commentary.ui")
  local original_show_comment_list = ui.show_comment_list
  local shown
  ui.show_comment_list = function(comments)
    shown = comments
  end

  local ok, opened = pcall(list._open_thread, {
    root_comment = root,
    replies = { reply },
  })
  ui.show_comment_list = original_show_comment_list

  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(opened, true)
  MiniTest.expect.equality(vim.api.nvim_buf_get_name(0), path)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 2)
  MiniTest.expect.equality(vim.tbl_map(function(comment)
    return comment.id
  end, shown), { "root", "reply" })

  vim.cmd("enew!")
  vim.o.swapfile = swapfile
  vim.fn.delete(path)
end

T["comment jump reports edit failures"] = function()
  local original_cmd = vim.cmd
  local original_notify = vim.notify
  local command_seen
  local notification

  vim.cmd = function(command)
    command_seen = command
    error("Vim(edit):E325: ATTENTION")
  end
  vim.notify = function(message, level)
    notification = { message = message, level = level }
  end

  local call_ok, jumped = pcall(list._jump_to_comment, {
    file = "file with spaces.lua",
    line_start = 10,
    line_end = 10,
    anchor_status = "attached",
  })

  vim.cmd = original_cmd
  vim.notify = original_notify

  MiniTest.expect.equality(call_ok, true)
  MiniTest.expect.equality(jumped, false)
  MiniTest.expect.equality(command_seen, "edit " .. vim.fn.fnameescape(require("commentary.anchor").absolute_file("file with spaces.lua")))
  MiniTest.expect.equality(notification.level, vim.log.levels.ERROR)
  MiniTest.expect.match(notification.message, "Failed to open review comment target file with spaces.lua")
  MiniTest.expect.match(notification.message, "E325: ATTENTION")
end

T["detached threads open without navigating to a stale source location"] = function()
  local ui = require("commentary.ui")
  local old_show, shown = ui.show_comment_list, nil
  local buf = vim.api.nvim_get_current_buf()
  ui.show_comment_list = function(comments) shown = comments end
  local root = { id = "gone", file = "missing.rs", line_start = 900, anchor_status = "detached" }
  local ok, result = pcall(list._open_thread, { root_comment = root, replies = {} })
  ui.show_comment_list = old_show
  MiniTest.expect.equality({ ok, result }, { true, true })
  MiniTest.expect.equality(shown, { root })
  MiniTest.expect.equality(vim.api.nvim_get_current_buf(), buf)
end

T["a thread preview shows the latest comment in full, or else its start"] = function()
  local old = package.loaded["telescope.previewers"]
  package.loaded["telescope.previewers"] = { new_buffer_previewer = function(opts) return opts end }
  local previewer = preview.telescope_thread_previewer()
  package.loaded["telescope.previewers"] = old
  local buf = vim.api.nvim_create_buf(false, true)
  local win = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 0, col = 0, width = 40, height = 12 })
  local function text(count) return table.concat(vim.fn["repeat"]({ "text" }, count), "\n") end
  local function visible()
    return vim.api.nvim_win_call(win, function() return { vim.fn.line("w0"), vim.fn.line("w$") } end)
  end
  local function shown(...)
    local comments = {}
    for index, body in ipairs({ ... }) do
      comments[index] = { id = "c" .. index, thread_id = "c1", author = "sam", timestamp = index, comment = body }
    end
    previewer.define_preview({ state = { bufnr = buf, winid = win } },
      { value = { id = "c1", data = { root_comment = table.remove(comments, 1), replies = comments } } })
    vim.wait(20, function() return false end)
    return visible()
  end
  -- A comment takes three lines more than its text, and three to separate it.
  MiniTest.expect.equality(shown(text(2)), { 1, 4 })
  MiniTest.expect.equality(shown(text(20)), { 1, 12 })
  MiniTest.expect.equality(shown(text(20), text(5)), { 21, 32 })
  MiniTest.expect.equality(shown(text(20), text(30)), { 26, 37 })
  -- This one wraps to two rows.
  MiniTest.expect.equality(shown(text(20), ("wide "):rep(10)), { 18, 28 })

  -- When md-mode.nvim draws, less may fit, but where the user scrolled to stays.
  local draw = function() vim.api.nvim_exec_autocmds("User", { pattern = "MdModeDraw", data = { buf = buf } }) end
  shown(text(20), text(5))
  vim.api.nvim_buf_set_extmark(buf, vim.api.nvim_create_namespace("test"), 29, 0, { virt_lines = { { { "x" } }, { { "y" } } } })
  draw()
  MiniTest.expect.equality(visible(), { 23, 32 })
  vim.api.nvim_win_call(win, function() vim.cmd("normal! gg") end)
  draw()
  MiniTest.expect.equality(visible(), { 1, 12 })
  vim.api.nvim_win_close(win, true)
end

T["Telescope previews are Markdown that md-mode.nvim recognizes"] = function()
  local old = package.loaded["telescope.previewers"]
  package.loaded["telescope.previewers"] = { new_buffer_previewer = function(opts) return opts end }
  local previewers = { preview.telescope_comment_previewer(), preview.telescope_thread_previewer() }
  package.loaded["telescope.previewers"] = old
  local comment = { id = "a", thread_id = "a", author = "sam", timestamp = 1, comment = "see [docs](x)" }
  for index, value in ipairs({ comment, { id = "a", data = { root_comment = comment, replies = {} } } }) do
    local buf = vim.api.nvim_create_buf(false, true)
    -- A preview is filled again when its entry is selected again.
    for _ = 1, 2 do
      previewers[index].define_preview({ state = { bufnr = buf } }, { value = value })
    end
    MiniTest.expect.equality(vim.api.nvim_buf_get_name(buf), "commentary://picker/" .. buf)
    MiniTest.expect.equality(vim.bo[buf].filetype, "markdown")
    MiniTest.expect.equality(vim.bo[buf].modifiable, false)
    MiniTest.expect.equality(vim.api.nvim_buf_get_lines(buf, 2, 3, false), { "see [docs](x)" })
    vim.api.nvim_buf_delete(buf, { force = true })
  end
end

return T
