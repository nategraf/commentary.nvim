local utils = require("commentary.utils")
local state = require("commentary.state")
local directory
local original_filename = utils.generate_auto_save_filename

local function use_backend(name)
  state._reset()
  require("commentary.storage.memory")._reset()
  require("commentary.config").setup({ comment = { storage = { backend = name, file = { dir = directory } } } })
  state.init()
end

local function add(text)
  return state.add_comment({ file = "example.lua", line_start = 1, line_end = 1, comment = text })
end

local T = MiniTest.new_set({ hooks = {
  pre_case = function() directory = vim.fn.tempname() end,
  post_case = function()
    utils.generate_auto_save_filename = original_filename
    state._reset()
    vim.fn.delete(directory, "rf")
  end,
} })

T["file comments created in the same millisecond are all kept"] = function()
  use_backend("file")
  utils.generate_auto_save_filename = function() return "2026-01-02-030405-678.md" end
  local ids = { add("one"), add("two"), add("three") }
  MiniTest.expect.equality(ids, {
    "2026-01-02-030405-678", "2026-01-02-030405-678-2", "2026-01-02-030405-678-3",
  })
  state.add_reply(ids[2], "reply")
  require("commentary.storage.file").reload()
  for index, text in ipairs({ "one", "two", "three" }) do
    MiniTest.expect.equality(state.get_comment(ids[index]).comment, text)
  end
  MiniTest.expect.equality(#state.get_thread_comments(ids[2] .. "_thread"), 2)
  MiniTest.expect.equality(#state.get_thread_comments(ids[1] .. "_thread"), 1)
end

T["a failed save leaves no file and no lost comment"] = function()
  use_backend("file")
  utils.generate_auto_save_filename = function() return "2026-01-02-030405-678.md" end
  local first = add("kept")
  local rename, notify = vim.uv.fs_rename, vim.notify
  vim.uv.fs_rename = function() return nil, "injected failure" end
  vim.notify = function() end
  local ok = pcall(add, "not saved")
  vim.uv.fs_rename, vim.notify = rename, notify
  MiniTest.expect.equality(ok, false)
  MiniTest.expect.equality(vim.fn.readdir(directory), { first .. ".md" })
  MiniTest.expect.equality(state.get_comment(first).comment, "kept")
end

for _, name in ipairs({ "file", "memory" }) do
  T[name .. " IDs stay unique when many comments are added at once"] = function()
    use_backend(name)
    local seen = {}
    for index = 1, 200 do
      local id = add("comment " .. index)
      MiniTest.expect.equality(seen[id], nil)
      seen[id] = true
    end
    MiniTest.expect.equality(#state.get_comments(), 200)
  end
end

return T
