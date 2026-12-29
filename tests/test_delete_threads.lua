local state = require("commentary.state")
local memory = require("commentary.storage.memory")
local list = require("commentary.list")
local config = require("commentary.config")
local original_confirm, original_notify = vim.fn.confirm, vim.notify
local original_delete = memory.delete
local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    config.setup({ comment = { storage = { backend = "memory" } } })
    state._reset()
    memory._reset()
    state.init()
    vim.notify = function() end
  end,
  post_case = function()
    vim.fn.confirm, vim.notify = original_confirm, original_notify
    memory.delete = original_delete
  end,
} })

local function add_thread(text)
  local id = state.add_comment({ file = "example.lua", line_start = 1, line_end = 1, comment = text })
  local reply = state.add_reply(id, "Reply")
  local root = state.get_comment(id)
  return { id = root.thread_id, data = { root_comment = root, replies = { state.get_comment(reply) } } }
end

T["batch deduplicates and reports one event with every removed comment"] = function()
  local a, b, kept = add_thread("A"), add_thread("B"), add_thread("Kept")
  local events = {}
  local autocmd = vim.api.nvim_create_autocmd("User", {
    pattern = "CommentaryCommentsChanged", callback = function(args) table.insert(events, args.data) end,
  })
  local result = state.delete_threads({ a.id, b.id, a.id })
  vim.api.nvim_del_autocmd(autocmd)
  MiniTest.expect.equality({ result.threads, result.comments, #result.failures }, { 2, 4, 0 })
  MiniTest.expect.equality(#events, 1)
  MiniTest.expect.equality(#events[1].removed, 4)
  MiniTest.expect.equality(#state.get_comments(), 2)
  MiniTest.expect.equality(state.get_comment(kept.data.root_comment.id) ~= nil, true)
end

T["partial failure preserves failed threads and reports accurate counts"] = function()
  local a, b = add_thread("A"), add_thread("B")
  memory.delete = function(id)
    if id == b.data.root_comment.id then error("test failure") end
    return original_delete(id)
  end
  local result = state.delete_threads({ a.id, b.id, "missing" })
  MiniTest.expect.equality({ result.threads, result.comments, #result.failures }, { 1, 2, 2 })
  MiniTest.expect.equality(#state.get_comments(), 2)
end

T["confirmation cancels without closing or mutating"] = function()
  local a = add_thread("A")
  vim.fn.confirm = function(prompt, _, default)
    MiniTest.expect.match(prompt, "1 thread%(s%), containing 2 comment%(s%)")
    MiniTest.expect.equality(default, 2)
    return 2
  end
  MiniTest.expect.equality(list._delete_threads({ a, a }), {})
  MiniTest.expect.equality(#state.get_comments(), 2)
end

--- Delete in a stand-in for a Telescope picker with these threads, of which some are marked.
---@return table picker
local function delete_in_telescope(threads, marked)
  local function entries_of(items)
    return vim.tbl_map(function(item) return { value = item } end, items)
  end
  local picker = { finder = { results = entries_of(threads) }, closed = false, left = threads }
  function picker.get_multi_selection() return entries_of(marked) end
  function picker:delete_selection(callback)
    self.left = vim.tbl_filter(function(item)
      return not (vim.list_contains(marked, item) and callback({ value = item }))
    end, threads)
  end
  local names = { "telescope.actions", "telescope.actions.state" }
  local old = vim.tbl_map(function(name) return package.loaded[name] or false end, names)
  package.loaded[names[1]] = { close = function() picker.closed = true end }
  package.loaded[names[2]] = {
    get_current_picker = function() return picker end,
    get_selected_entry = function() return { value = threads[#threads] } end,
  }
  local ok, err = pcall(list._delete_telescope_threads, 1)
  for index, name in ipairs(names) do package.loaded[name] = old[index] or nil end
  assert(ok, err)
  return picker
end

T["Telescope deletes marked entries in preference to the cursor, and stays open"] = function()
  local a, b, kept = add_thread("A"), add_thread("B"), add_thread("Kept")
  vim.fn.confirm = function() return 1 end
  local picker = delete_in_telescope({ a, b, kept }, { a, b })
  MiniTest.expect.equality(picker.closed, false)
  MiniTest.expect.equality(picker.left, { kept })
  MiniTest.expect.equality(#state.get_comments(), 2)
end

T["Telescope keeps threads in the list that could not be deleted"] = function()
  local a, b = add_thread("A"), add_thread("B")
  memory.delete = function(id)
    if id == b.data.root_comment.id then error("test failure") end
    return original_delete(id)
  end
  vim.fn.confirm = function() return 1 end
  MiniTest.expect.equality(delete_in_telescope({ a, b }, { a, b }).left, { b })
end

T["Telescope closes when no thread is left"] = function()
  local a, b = add_thread("A"), add_thread("B")
  vim.fn.confirm = function() return 1 end
  MiniTest.expect.equality(delete_in_telescope({ a, b }, { a, b }).closed, true)
end

T["fzf adapter supports duplicate rows and a configurable deletion key"] = function()
  add_thread("Identical")
  add_thread("Identical")
  config.setup({ comment = { storage = { backend = "memory" } }, integrations = { delete_threads_key = "<C-e>" } })
  local old_fzf, old_builtin = package.loaded["fzf-lua"], package.loaded["fzf-lua.previewer.builtin"]
  local captured, rows
  package.loaded["fzf-lua"] = { fzf_exec = function(entries, opts) rows, captured = entries, opts end }
  package.loaded["fzf-lua.previewer.builtin"] = { buffer_or_file = { extend = function() return {} end } }
  local ok, err = pcall(list.list_threads_with_fzf_lua)
  package.loaded["fzf-lua"], package.loaded["fzf-lua.previewer.builtin"] = old_fzf, old_builtin
  assert(ok, err)
  MiniTest.expect.equality(captured.fzf_opts["--multi"], true)
  MiniTest.expect.equality(rows[1] ~= rows[2], true)
  vim.fn.confirm = function() return 1 end
  captured.actions["ctrl-e"]({ rows[1], rows[2] })
  captured.fn_post()
  vim.wait(150, function() return false end)
  MiniTest.expect.equality(#state.get_comments(), 0)
end

return T
