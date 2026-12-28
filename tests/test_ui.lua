local ui = require("commentary.ui")

require("commentary.config").setup({})

local original_confirm_unsaved_close = ui._confirm_unsaved_close

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      ui._confirm_unsaved_close = original_confirm_unsaved_close
    end,
  },
})

local function buffer_mapping(bufnr, lhs)
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    if mapping.lhs == lhs then
      return mapping
    end
  end
end

local function buffer_mapping_by_description(bufnr, description)
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    if mapping.desc == description then
      return mapping
    end
  end
end

local function comment(id, text, timestamp, parent_id)
  return {
    id = id,
    thread_id = "thread-1",
    parent_id = parent_id,
    file = "example.lua",
    line_start = 1,
    line_end = 1,
    comment = text,
    author = "Reviewer",
    timestamp = timestamp,
  }
end

T["Escape retains native behavior in comment inputs and views"] = function()
  local opens = {
    function() ui.get_input({ initial_text = "Draft" }) end,
    function() ui.show_comment_input(function() end, nil, nil, "Saved comment") end,
    function() ui.show_comment_list({ comment("escape-test", "Read-only comment", 1) }) end,
  }
  for _, open in ipairs(opens) do
    open()
    vim.cmd("stopinsert")
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_get_current_buf()
    MiniTest.expect.equality(buffer_mapping(buf, "<Esc>"), nil)
    for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(buf, "i")) do
      MiniTest.expect.equality(mapping.lhs == "<Esc>", false)
    end
    -- Simulate an extra Escape after leaving insert mode, and cancellation
    -- of a pending operator. Neither should dismiss the window.
    local keys = vim.api.nvim_replace_termcodes("<Esc>y<Esc>", true, false, true)
    vim.api.nvim_feedkeys(keys, "xt", false)
    MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), true)
    local close = buffer_mapping(buf, "q")
    MiniTest.expect.equality(close ~= nil, true)
    if close.callback then close.callback() else vim.cmd("normal q") end
    MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
  end
end

T["comment views open in directional splits without replacing the source"] = function()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(win).relative == "" then vim.api.nvim_set_current_win(win); break end
  end
  local source_win = vim.api.nvim_get_current_win()
  local source_buf = vim.api.nvim_get_current_buf()
  for _, direction in ipairs({ "left", "below", "above", "right" }) do
    ui.show_comment_list({ comment("split-test", "Split comment", 1) }, { split = direction, win = source_win })
    local win = vim.api.nvim_get_current_win()
    MiniTest.expect.equality(vim.api.nvim_win_get_config(win).relative, "")
    MiniTest.expect.equality(vim.api.nvim_win_get_buf(source_win), source_buf)
    local source_pos, comment_pos = vim.api.nvim_win_get_position(source_win), vim.api.nvim_win_get_position(win)
    local axis = (direction == "left" or direction == "right") and 2 or 1
    local before = direction == "left" or direction == "above"
    MiniTest.expect.equality(comment_pos[axis] < source_pos[axis], before)
    vim.cmd("normal q")
    MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
    MiniTest.expect.equality(vim.api.nvim_get_current_win(), source_win)
  end
end

T["comment views navigate by wrapped screen lines"] = function()
  ui.show_comment_list({
    {
      id = "comment-1",
      file = "example.lua",
      line_start = 1,
      line_end = 1,
      comment = "A comment long enough to wrap in a narrow view",
      author = "Reviewer",
      timestamp = 1,
    },
  })

  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  local down = buffer_mapping(buf, "j")
  local up = buffer_mapping(buf, "k")

  MiniTest.expect.equality(vim.wo[win].wrap, true)
  MiniTest.expect.equality(down.rhs, "gj")
  MiniTest.expect.equality(up.rhs, "gk")

  vim.api.nvim_win_close(win, true)
end

T["comment views preserve consecutive blank lines"] = function()
  ui.show_comment_list({
    {
      id = "comment-1",
      file = "example.lua",
      line_start = 1,
      line_end = 1,
      comment = "First paragraph\n\n\nSecond paragraph",
      author = "Reviewer",
      timestamp = 1,
    },
  })

  local win = vim.api.nvim_get_current_win()
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local first = vim.fn.index(lines, "First paragraph") + 1
  MiniTest.expect.equality(vim.list_slice(lines, first, first + 3), {
    "First paragraph",
    "",
    "",
    "Second paragraph",
  })

  vim.api.nvim_win_close(win, true)
end

T["comment input supports write and write-quit"] = function()
  local saved = {}
  ui.show_comment_input(function(text)
    table.insert(saved, text)
    return true
  end, nil, nil, "First draft")
  vim.cmd("stopinsert")

  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  MiniTest.expect.equality(vim.bo[buf].buftype, "acwrite")

  vim.cmd("write")
  MiniTest.expect.equality(saved, { "First draft" })
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), true)
  MiniTest.expect.equality(vim.bo[buf].modified, false)

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "Second draft" })
  vim.cmd("wq")
  MiniTest.expect.equality(saved, { "First draft", "Second draft" })
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
end

T["closing a blank new comment does not save or prompt"] = function()
  local callback_count = 0
  local prompt_count = 0
  ui._confirm_unsaved_close = function()
    prompt_count = prompt_count + 1
    return 3
  end
  ui.show_comment_input(function(text)
    callback_count = callback_count + 1
    MiniTest.expect.equality(text, nil)
    return false
  end)
  vim.cmd("stopinsert")

  local win = vim.api.nvim_get_current_win()
  vim.cmd("q")

  MiniTest.expect.equality(callback_count, 1)
  MiniTest.expect.equality(prompt_count, 0)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
end

T["closing an unchanged edit does not save or prompt"] = function()
  local callback_count = 0
  local prompt_count = 0
  ui._confirm_unsaved_close = function()
    prompt_count = prompt_count + 1
    return 3
  end
  ui.show_comment_input(function()
    callback_count = callback_count + 1
    return true
  end, nil, nil, "Existing comment")
  vim.cmd("stopinsert")

  local win = vim.api.nvim_get_current_win()
  vim.cmd("q")

  MiniTest.expect.equality(callback_count, 0)
  MiniTest.expect.equality(prompt_count, 0)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
end

T["closing a modified comment prompts to save"] = function()
  local saved
  local prompt_count = 0
  ui._confirm_unsaved_close = function()
    prompt_count = prompt_count + 1
    return 1
  end
  ui.show_comment_input(function(text)
    saved = text
    return true
  end, nil, nil, "Existing comment")
  vim.cmd("stopinsert")

  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Edited comment" })
  vim.cmd("q")

  MiniTest.expect.equality(saved, "Edited comment")
  MiniTest.expect.equality(prompt_count, 1)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
end

T["closing a modified comment can discard or cancel"] = function()
  local callback_count = 0
  ui._confirm_unsaved_close = function()
    return 2
  end
  ui.show_comment_input(function(text)
    callback_count = callback_count + 1
    MiniTest.expect.equality(text, nil)
    return false
  end, nil, nil, "Existing comment")
  vim.cmd("stopinsert")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Discarded edit" })
  vim.cmd("q")
  MiniTest.expect.equality(callback_count, 1)

  ui._confirm_unsaved_close = function()
    return 3
  end
  ui.show_comment_input(function()
    return true
  end, nil, nil, "Existing comment")
  vim.cmd("stopinsert")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Kept edit" })
  local closed = pcall(vim.cmd, "q")
  MiniTest.expect.equality(closed, false)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), true)
  ui._confirm_unsaved_close = function()
    return 2
  end
  vim.api.nvim_win_close(win, true)
end

T["q closes comment inputs using the normal close prompt"] = function()
  local cancelled = false
  ui._confirm_unsaved_close = function()
    return 2
  end
  ui.show_comment_input(function(text)
    MiniTest.expect.equality(text, nil)
    cancelled = true
    return false
  end, nil, nil, "Original")
  vim.cmd("stopinsert")

  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "Edited" })
  local close_mapping = buffer_mapping_by_description(buf, "Close review comment")
  MiniTest.expect.equality(close_mapping ~= nil, true)
  close_mapping.callback()

  MiniTest.expect.equality(cancelled, true)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
end

T["comment input and view file navigation return focus to the float"] = function()
  local path = vim.fn.tempname()
  vim.fn.writefile({ "target" }, path)
  local swapfile = vim.o.swapfile
  vim.o.swapfile = false

  local function check_navigation(open_comment_window)
    open_comment_window()
    vim.cmd("stopinsert")

    local comment_win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_get_current_buf()
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local path_line = vim.fn.index(lines, path) + 1
    vim.api.nvim_win_set_cursor(comment_win, { path_line, 0 })

    for _, lhs in ipairs({ "gf", "<C-W>f" }) do
      local mapping = buffer_mapping(buf, lhs)
      MiniTest.expect.equality(mapping ~= nil, true)
      mapping.callback()

      local file_win = vim.api.nvim_get_current_win()
      MiniTest.expect.equality(file_win ~= comment_win, true)
      MiniTest.expect.equality(vim.api.nvim_buf_get_name(0), path)
      vim.api.nvim_win_close(file_win, true)
      vim.wait(100, function()
        return vim.api.nvim_get_current_win() == comment_win
      end)
      MiniTest.expect.equality(vim.api.nvim_get_current_win(), comment_win)
    end

    vim.api.nvim_win_close(comment_win, true)
  end

  check_navigation(function()
    ui.show_comment_input(function()
      return true
    end, nil, nil, path)
  end)
  check_navigation(function()
    ui.show_comment_list({ comment("comment-path", path, 1) })
  end)

  vim.o.swapfile = swapfile
  vim.fn.delete(path)
end

T["comment view actions target the threaded comment under the cursor"] = function()
  local review = require("commentary")
  local root = comment("root", "Root comment", 1)
  local reply = comment("reply", "Reply comment", 2, root.id)
  local actions = {
    {
      method = "delete_comment",
      desc = "Delete displayed review comment",
    },
    {
      method = "edit_comment",
      desc = "Edit displayed review comment",
    },
    {
      method = "reply_to_comment",
      desc = "Reply to displayed review comment",
    },
  }

  for _, action in ipairs(actions) do
    local original = review[action.method]
    local selected
    review[action.method] = function(selected_comment)
      selected = selected_comment
    end

    ui.show_comment_list({ root, reply })
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_get_current_buf()
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local reply_line
    for index, line in ipairs(lines) do
      if line == reply.comment then
        reply_line = index
        break
      end
    end
    vim.api.nvim_win_set_cursor(win, { reply_line, 0 })

    local mapping = buffer_mapping_by_description(buf, action.desc)
    local invoked, err = pcall(mapping.callback)
    review[action.method] = original

    MiniTest.expect.equality(invoked, true)
    MiniTest.expect.equality(err, nil)
    MiniTest.expect.equality(selected.id, reply.id)
    MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
  end
end

-- Screen rows occupied by a floating window, border included.
local function float_rows(win)
  local top = vim.api.nvim_win_get_position(win)[1] + 1
  return top, top + vim.api.nvim_win_get_height(win) + 1
end

local function with_source(lines, setup, check)
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(win).relative == "" then vim.api.nvim_set_current_win(win); break end
  end
  local source_win = vim.api.nvim_get_current_win()
  local previous = vim.api.nvim_get_current_buf()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(source_win, buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.wo[source_win].wrap = true
  setup(buf, source_win)
  vim.cmd("redraw")
  local ok, err = pcall(check, source_win)
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(win).relative ~= "" then vim.api.nvim_win_close(win, true) end
  end
  vim.cmd("stopinsert")
  vim.api.nvim_win_set_buf(source_win, previous)
  vim.api.nvim_buf_delete(buf, { force = true })
  if not ok then error(err, 0) end
end

T["thread windows keep working in a tab page of their own"] = function()
  local review = require("commentary")
  local original, received = review.delete_comment, nil
  review.delete_comment = function(target) received = target.id end
  local tabs = #vim.api.nvim_list_tabpages()
  require("commentary.config").setup({})
  ui.show_comment_list({ comment("moved", "A comment", 1) })
  local buf = vim.api.nvim_get_current_buf()
  vim.cmd("wincmd T")
  MiniTest.expect.equality(#vim.api.nvim_list_tabpages(), tabs + 1)
  MiniTest.expect.equality(vim.api.nvim_get_current_buf(), buf)
  local map = vim.fn.maparg("<leader>rd", "n", false, true)
  map.callback()
  review.delete_comment = original
  MiniTest.expect.equality(received, "moved")
  MiniTest.expect.equality(#vim.api.nvim_list_tabpages(), tabs)
end

T["comment input can be submitted from a tab page of its own"] = function()
  local saved
  local tabs = #vim.api.nvim_list_tabpages()
  ui.show_comment_input(function(text) saved = text return true end, nil, nil, "Text")
  local buf = vim.api.nvim_get_current_buf()
  vim.cmd("wincmd T")
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "Changed" })
  require("commentary").get_input_buffer_functions(buf).submit()
  MiniTest.expect.equality(saved, "Changed")
  MiniTest.expect.equality(#vim.api.nvim_list_tabpages(), tabs)
end

T["CTRL-O stays in the thread"] = function()
  with_source({ "one", "two", "three" }, function() vim.cmd("normal! Ggg") end, function(source)
    ui.show_comment_list({ comment("jumps", "A comment", 1) })
    local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
    vim.cmd('exe "normal! 3\\<C-o>"')
    MiniTest.expect.equality(vim.api.nvim_win_get_buf(win), buf)
    MiniTest.expect.equality(pcall(vim.cmd, "enew"), false)
    -- The picker opens files in a window that is for files.
    ui.leave_own_window()
    MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
    MiniTest.expect.equality(vim.api.nvim_get_current_win(), source)
  end)
end

T["comment input opens below every screen row of a wrapped line"] = function()
  with_source({ string.rep("word ", 60), "next" }, function() vim.api.nvim_win_set_cursor(0, { 1, 0 }) end, function(source)
    local last = vim.fn.screenpos(source, 1, 299).row
    ui.show_comment_input(function() end, { line_start = 1, line_end = 1 })
    MiniTest.expect.equality((float_rows(vim.api.nvim_get_current_win())), last + 1)
  end)
end

T["comment input opens below virtual lines and concealed lines of the commented text"] = function()
  with_source({ "before", "block", "hidden", "after" }, function(buf, win)
    local ns = vim.api.nvim_create_namespace("commentary_test")
    vim.wo[win].conceallevel = 2
    vim.api.nvim_buf_set_extmark(buf, ns, 1, 0, { virt_lines = { { { "one" } }, { { "two" } }, { { "three" } } } })
    if vim.fn.has("nvim-0.11") == 1 then
      vim.api.nvim_buf_set_extmark(buf, ns, 2, 0, { conceal_lines = "" })
    end
    vim.api.nvim_win_set_cursor(win, { 2, 0 })
  end, function(source)
    local after = vim.fn.screenpos(source, 4, 1).row
    ui.show_comment_input(function() end, { line_start = 2, line_end = 2 })
    local top = float_rows(vim.api.nvim_get_current_win())
    MiniTest.expect.equality(top, vim.fn.has("nvim-0.11") == 1 and after or after - 1)
  end)
end

T["comment view opens below the cursor whenever the screen has room"] = function()
  local lines = {}
  for line = 1, 200 do lines[line] = "line " .. line end
  with_source(lines, function(_, win)
    vim.api.nvim_win_set_cursor(win, { 150, 0 })
    vim.cmd("normal! zt")
  end, function(source)
    local row = vim.fn.screenpos(source, 150, 1).row
    ui.show_comment_list({ comment("placement", "Short", 1) })
    MiniTest.expect.equality((float_rows(vim.api.nvim_get_current_win())), row + 1)
  end)
end

T["comment windows open above the text when there is no room below"] = function()
  local lines = {}
  for line = 1, 200 do lines[line] = "line " .. line end
  with_source(lines, function(_, win)
    vim.api.nvim_win_set_cursor(win, { 150, 0 })
    vim.cmd("normal! zb")
  end, function(source)
    local row = vim.fn.screenpos(source, 150, 1).row
    ui.show_comment_input(function() end, { line_start = 150, line_end = 150 })
    local _, bottom = float_rows(vim.api.nvim_get_current_win())
    MiniTest.expect.equality(bottom, row - 1)
  end)
end

return T
