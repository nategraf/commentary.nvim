-- Formatter tests

-- Setup and teardown
local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    -- Start every test with an empty memory store, so no review files are touched
    local state = require("commentary.state")
    state._reset()
    require("commentary.storage.memory")._reset()
    require("commentary").setup({
      comment = {
        storage = { backend = "memory" },
      },
    })
    state.init()
  end,
} })

-- Basic formatting tests
T["readable view groups threads and maps every line to its comment"] = function()
  local first = {
    id = "root", thread_id = "thread-a", timestamp = 10,
    author = "Alice", comment = "Root\n\n\nLast line\n",
  }
  local reply = {
    id = "reply", thread_id = "thread-a", timestamp = 20,
    author = "Bob", comment = "Reply",
  }
  local separate = {
    id = "separate", timestamp = 5, author = "Carol", comment = "Other thread",
  }
  -- Preserve first-seen thread order, but put each thread's replies in time order.
  local comments = { reply, separate, first }
  local lines, owners = require("commentary.formatter").format_view(comments)
  local date_format = require("commentary.config").get("output.date_format")
  MiniTest.expect.equality(lines, {
    "### Alice - " .. os.date(date_format, first.timestamp), "",
    "Root", "", "", "Last line", "",
    "", "---", "",
    "### Bob - " .. os.date(date_format, reply.timestamp), "", "Reply",
    "", "---", "",
    "### Carol - " .. os.date(date_format, separate.timestamp), "", "Other thread",
  })
  MiniTest.expect.equality(#owners, #lines)
  for index = 1, #lines do
    local expected = index <= 7 and first or (index <= 13 and reply or separate)
    -- Actions must receive the original object, including on separator/blank lines.
    MiniTest.expect.equality(rawequal(owners[index], expected), true)
  end
  MiniTest.expect.equality(comments, { reply, separate, first })
end

T["readable empty view has no lines or action targets"] = function()
  local lines, owners = require("commentary.formatter").format_view({})
  MiniTest.expect.equality(lines, {})
  MiniTest.expect.equality(owners, {})
end

T["format single comment"] = function()
  local formatter = require("commentary.formatter")
  local comments = {
    {
      id = "test-1",
      file = "src/main.lua",
      line_start = 10,
      line_end = 10,
      comment = "This needs refactoring",
      timestamp = 1234567890,
      lines = { "local function foo()" },
    },
  }

  local result = formatter.format(comments)

  -- Check header
  MiniTest.expect.match(result, "# Code Review")
  MiniTest.expect.match(result, "%*%*Date%*%*: ")
  MiniTest.expect.match(result, "%*%*Total Comments%*%*: 1")

  -- Check file section
  MiniTest.expect.match(result, "## src/main.lua")

  -- Check comment content
  MiniTest.expect.match(result, "### Line 10")
  MiniTest.expect.match(result, "This needs refactoring")
end

T["format empty list"] = function()
  local formatter = require("commentary.formatter")
  local result = formatter.format({})

  -- Should still have header
  MiniTest.expect.match(result, "# Code Review")
  MiniTest.expect.match(result, "%*%*Total Comments%*%*: 0")
end

T["parse markdown"] = function()
  local formatter = require("commentary.formatter")
  local content = [[# Code Review

**Date**: Sat Jan 1 12:00:00 2024
**Total Comments**: 1

## src/main.lua

### Line 10
**Time**: Sat Jan 1 12:00:00 2024

```lua
10: local function foo()
```

This needs refactoring]]

  local success, comments = pcall(formatter.parse, content)
  MiniTest.expect.equality(success, true)
  MiniTest.expect.equality(#comments, 1)

  local comment = comments[1]
  MiniTest.expect.equality(comment.file, "src/main.lua")
  MiniTest.expect.equality(comment.line_start, 10)
  MiniTest.expect.equality(comment.line_end, 10)
  MiniTest.expect.equality(comment.context_lines, { "local function foo()" })
  MiniTest.expect.equality(comment.comment, "This needs refactoring")
end

T["format minimal single line"] = function()
  local formatter = require("commentary.formatter")
  local config = require("commentary.config")

  -- Setup with minimal format
  config.setup({ output = { format = "minimal" } })

  local comments = {
    {
      id = "test-1",
      file = "src/main.lua",
      line_start = 42,
      line_end = 42,
      comment = "This needs error handling",
      timestamp = 1234567890,
    },
  }

  local result = formatter.format(comments)
  MiniTest.expect.equality(result, "src/main.lua:L42: This needs error handling")

  -- Reset to detailed format
  config.setup({ output = { format = "detailed" } })
end

T["format minimal multi-line range"] = function()
  local formatter = require("commentary.formatter")
  local config = require("commentary.config")

  -- Setup with minimal format
  config.setup({ output = { format = "minimal" } })

  local comments = {
    {
      id = "test-1",
      file = "src/main.lua",
      line_start = 100,
      line_end = 105,
      comment = "Consider using table.filter",
      timestamp = 1234567890,
    },
  }

  local result = formatter.format(comments)
  MiniTest.expect.equality(result, "src/main.lua:L100-105: Consider using table.filter")

  -- Reset to detailed format
  config.setup({ output = { format = "detailed" } })
end

T["format minimal joins multi-line comments"] = function()
  local formatter = require("commentary.formatter")
  local config = require("commentary.config")

  -- Setup with minimal format
  config.setup({ output = { format = "minimal" } })

  local comments = {
    {
      id = "test-1",
      file = "src/main.lua",
      line_start = 10,
      line_end = 10,
      comment = "First line\nSecond line",
      timestamp = 1234567890,
    },
  }

  local result = formatter.format(comments)
  MiniTest.expect.equality(result, "src/main.lua:L10: First line Second line")

  -- Reset to detailed format
  config.setup({ output = { format = "detailed" } })
end

T["save to file"] = function()
  local formatter = require("commentary.formatter")
  local test_dir = vim.fn.tempname()
  vim.fn.mkdir(test_dir, "p")

  local filepath = test_dir .. "/test-review.md"
  local content = "# Test Review\n\nThis is a test"

  -- Mock vim.notify to suppress output during test
  local original_notify = vim.notify
  vim.notify = function() end

  formatter.save_to_file(content, filepath)

  -- Restore original notify
  vim.notify = original_notify

  -- Check file exists
  MiniTest.expect.equality(vim.fn.filereadable(filepath), 1)

  -- Check content
  local lines = vim.fn.readfile(filepath)
  local saved_content = table.concat(lines, "\n")
  MiniTest.expect.equality(saved_content, content)

  -- Cleanup
  vim.fn.delete(test_dir, "rf")
end

return T
