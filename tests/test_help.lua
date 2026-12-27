-- Keeps the help file in step with the plugin.
local T = MiniTest.new_set()

local path = "doc/commentary.nvim.txt"
local lines = vim.fn.readfile(path)
local text = table.concat(lines, "\n")

local tags = {}
for tag in text:gmatch("%*([^%s*|]+)%*") do
  tags[tag] = (tags[tag] or 0) + 1
end

local function defaults(source)
  local options
  local chunk = assert(loadstring(source))
  setfenv(chunk, { require = function() return { setup = function(value) options = value end } end })
  chunk()
  return options
end

--- The real defaults, written like in the documentation.
local function actual_defaults()
  local config = require("commentary.config")
  config.setup({})
  local options = vim.deepcopy(config.get_all())
  for action, mapping in pairs(options.keymaps) do
    options.keymaps[action] = mapping.key
  end
  options.comment.storage.memory = nil -- Has no settings.
  options.integrations.picker = nil -- Has no effect.
  return options
end

T["help tags are unique and links lead somewhere"] = function()
  for tag, count in pairs(tags) do
    MiniTest.expect.equality({ tag, count }, { tag, 1 })
  end
  for link in text:gmatch("|([^%s|]+)|") do
    local found = tags[link] or vim.tbl_contains(vim.fn.getcompletion(link, "help"), link)
    MiniTest.expect.equality({ link, found and true or false }, { link, true })
  end
end

T["help lines fit in 78 columns"] = function()
  for number, line in ipairs(lines) do
    MiniTest.expect.equality({ number, vim.fn.strdisplaywidth(line) <= 78 }, { number, true })
  end
end

T["all commands, functions and highlight groups have a tag"] = function()
  local commentary = require("commentary")
  commentary.setup({})
  for name in pairs(vim.api.nvim_get_commands({})) do
    if vim.startswith(name, "Commentary") then
      MiniTest.expect.equality({ name, tags[":" .. name] }, { name, 1 })
    end
  end
  -- These take a comment, so they are only of use inside the plugin.
  local internal = { reply_to_comment = true, edit_comment = true, delete_comment = true, reattach_thread = true }
  for name in pairs(commentary) do
    if not internal[name] then
      MiniTest.expect.equality({ name, tags["commentary." .. name .. "()"] }, { name, 1 })
    end
  end
  for _, group in ipairs(vim.fn.getcompletion("Commentary", "highlight")) do
    if not vim.startswith(group, "CommentaryMarginBelow") then
      MiniTest.expect.equality({ group, tags["hl-" .. group] }, { group, 1 })
    end
  end
end

T["the help and the README show the real defaults"] = function()
  local help = text:match('\n(    require%("commentary"%)%.setup%({\n      ui = .-\n    }%))\n')
  MiniTest.expect.equality(defaults(help), actual_defaults())
  local readme = table.concat(vim.fn.readfile("README.md"), "\n")
  local block = readme:match("```lua\n(require%('commentary'%)%.setup%({\n  ui = .-\n}%))\n")
  MiniTest.expect.equality(defaults(block), actual_defaults())
end

T["the quick reference has all default keys"] = function()
  for action, key in pairs(actual_defaults().keymaps) do
    local shown = text:find(key:gsub("<leader>", "<Leader>"), 1, true) ~= nil
    MiniTest.expect.equality({ action, shown }, { action, true })
  end
end

return T
