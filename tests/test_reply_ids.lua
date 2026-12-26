local storage_module = require("commentary.storage.file")
local same = MiniTest.expect.equality
local dir, storage

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      dir = vim.fn.tempname()
      vim.fn.mkdir(dir, "p")
      storage = storage_module.open(dir)
      storage.reload()
    end,
    post_case = function() vim.fn.delete(dir, "rf") end,
  },
})

local function thread(lines)
  local all = { "---", "file: a.lua", "line_start: 1", "line_end: 1", "---", "", "## Comments", "" }
  vim.fn.writefile(vim.list_extend(all, lines), dir .. "/root.md")
  storage.reload()
end

local function ids()
  storage.reload()
  local result = {}
  for _, comment in ipairs(storage.get_all()) do result[comment.comment] = comment.id end
  return result
end

local legacy = {
  "### A - 2026-01-01 00:00:01", "", "root", "", "---", "",
  "### B - 2026-01-01 00:00:02", "", "one", "", "---", "",
  "### C - 2026-01-01 00:00:03", "", "two",
}

T["an ID survives edits, moves and deletions of others"] = function()
  local root = storage.add({ file = "a.lua", line_start = 1, line_end = 1, comment = "root" })
  local one = storage.add({ parent_id = root, comment = "one" })
  local two = storage.add({ parent_id = root, comment = "two" })
  same(one ~= two, true)
  same(ids(), { root = root, one = one, two = two })
  -- Someone removes the first reply by hand.
  local path = dir .. "/" .. root .. ".md"
  local content = table.concat(vim.fn.readfile(path), "\n")
  local parts = vim.split(content, "\n---\n\n### ", { plain = true })
  same(#parts, 3)
  vim.fn.writefile(vim.split(parts[1] .. "\n---\n\n### " .. parts[3], "\n"), path)
  same(ids(), { root = root, two = two })
  same(storage.update(two, { comment = "better" }), true)
  same(ids(), { root = root, better = two })
end

T["files from older versions keep their IDs, and are not rewritten to read them"] = function()
  thread(legacy)
  local before = vim.fn.readfile(dir .. "/root.md")
  same(ids(), { root = "root", one = "root_comment_1", two = "root_comment_2" })
  same(vim.fn.readfile(dir .. "/root.md"), before)
  local three = storage.add({ parent_id = "root", comment = "three" })
  same(ids(), { root = "root", one = "root_comment_1", two = "root_comment_2", three = three })
  -- The IDs are stored now, so they no longer depend on the position.
  local lines = vim.fn.readfile(dir .. "/root.md")
  local from, to
  for row, line in ipairs(lines) do
    if line:find("### B", 1, true) then from = row end
    if line:find("### C", 1, true) then to = row end
  end
  for _ = from, to - 1 do table.remove(lines, from) end
  vim.fn.writefile(lines, dir .. "/root.md")
  same(ids(), { root = "root", two = "root_comment_2", three = three })
end

T["replies without or with a repeated or broken ID are all found"] = function()
  thread({
    "### A - 2026-01-01 00:00:01", "", "root", "", "---", "",
    "### B - 2026-01-01 00:00:02", '<!-- commentary: {"id":"ab"} -->', "", "one", "", "---", "",
    "### B - 2026-01-01 00:00:02", '<!-- commentary: {"id":"ab"} -->', "", "copy", "", "---", "",
    "### B - 2026-01-01 00:00:03", '<!-- commentary: {"id":"../x"} -->', "", "bad", "", "---", "",
    "### B - 2026-01-01 00:00:04", '<!-- commentary: {"id": -->', "", "broken", "", "---", "",
    "### B - 2026-01-01 00:00:05", '<!-- commentary: {"id":"3"} -->', "", "three",
  })
  same(ids(), {
    root = "root",
    one = "root_comment_ab",
    copy = "root_comment_2",
    three = "root_comment_3",
    bad = "root_comment_3x",
    ['<!-- commentary: {"id": -->\n\nbroken'] = "root_comment_4",
  })
end

T["an ID in the text of an older version's file is found"] = function()
  thread({
    "### A - 2026-01-01 00:00:01", "", "root", "", "---", "",
    "### B - 2026-01-01 00:00:02", "", '<!-- commentary: {"id":"ab"} -->', "", "one",
  })
  same(ids(), { root = "root", one = "root_comment_ab" })
end

T["other metadata is kept, and a text that looks like it stays text"] = function()
  thread({
    "### A - 2026-01-01 00:00:01", '<!-- commentary: {"remote":{"id":5}} -->', "", "root", "", "---", "",
    "### B - 2026-01-01 00:00:02", '<!-- commentary: {"id":"ab","remote":{"id":6}} -->', "", "one",
  })
  local text = '<!-- commentary: {"id":"zz"} -->\nhello'
  local id = storage.add({ parent_id = "root", comment = text })
  same(ids(), { root = "root", one = "root_comment_ab", [text] = id })
  same(storage.get("root").metadata, { remote = { id = 5 } })
  same(storage.get("root_comment_ab").metadata, { id = "ab", remote = { id = 6 } })
end

T["a thread keeps the IDs of its replies when it moves"] = function()
  thread(legacy)
  local other = storage_module.open(dir .. "/other")
  same(other.adopt(storage.thread("root")), "root")
  same(vim.tbl_map(function(comment) return comment.id end, other.get_all()),
    { "root", "root_comment_1", "root_comment_2" })
  -- The name is taken now, so another thread gets a new one.
  local id = other.adopt(storage.thread("root"))
  same(other.get(id .. "_comment_2").comment, "two")
end

return T
