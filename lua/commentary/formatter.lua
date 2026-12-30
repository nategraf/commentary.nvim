local M = {}

local config = require("commentary.config")
local utils = require("commentary.utils")

--- Readable comment bodies shared by floating views and picker previews.
--- Returns a line-to-comment map for actions against the displayed reply.
---@param comments table[]
---@return string[], table[]
function M.format_view(comments)
  local lines, owners, threads, order = {}, {}, {}, {}
  for _, comment in ipairs(comments) do
    local id = require("commentary.thread").key(comment)
    if not threads[id] then
      threads[id] = {}
      order[#order + 1] = id
    end
    table.insert(threads[id], comment)
  end
  local function append(text, comment)
    lines[#lines + 1] = text
    owners[#lines] = comment
  end
  for _, id in ipairs(order) do
    local entries = threads[id]
    table.sort(entries, function(a, b) return (a.timestamp or 0) < (b.timestamp or 0) end)
    for _, comment in ipairs(entries) do
      if #lines > 0 then
        append("", comment)
        append("---", comment)
        append("", comment)
      end
      append("### " .. require("commentary.utils").author_label(comment) .. " - "
        .. os.date(config.get("output.date_format"), comment.timestamp), comment)
      append("", comment)
      for _, line in ipairs(vim.split(comment.comment, "\n", { plain = true, trimempty = false })) do
        append(line, comment)
      end
    end
  end
  return lines, owners
end

--- Format comments to markdown
---@param comments table[]
---@return string
---@return { row: integer, comment: table }[] headers Where each comment starts, 0-based
local function format_markdown(comments)
  local lines, headers = {}, {}
  local date_format = config.get("output.date_format")

  -- Header
  table.insert(lines, "# Code Review")
  table.insert(lines, "")
  table.insert(lines, string.format("**Date**: %s", os.date(date_format)))
  table.insert(lines, string.format("**Total Comments**: %d", #comments))
  table.insert(lines, "")

  -- Group comments by file, or topic
  local by_file, is_topic = {}, {}
  for _, comment in ipairs(comments) do
    local topic = comment.scope == "topic"
    local name = topic and utils.display_file(comment) or comment.file
    by_file[name] = by_file[name] or {}
    is_topic[name] = topic
    table.insert(by_file[name], comment)
  end

  -- Sort files
  local files = vim.tbl_keys(by_file)
  table.sort(files, function(a, b)
    if is_topic[a] ~= is_topic[b] then return is_topic[a] end
    return a < b
  end)

  -- Format each file's comments
  for _, file in ipairs(files) do
    table.insert(lines, string.format("## %s", file))
    table.insert(lines, "")

    local file_comments = by_file[file]
    -- Comments on the file first, then by line number
    if not is_topic[file] then
      table.sort(file_comments, function(a, b)
        return (a.line_start or 0) < (b.line_start or 0)
      end)
    end

    for _, comment in ipairs(file_comments) do
      -- Location header
      table.insert(headers, { row = #lines, comment = comment })
      if comment.scope == "topic" then
        table.insert(lines, "### Topic")
      elseif comment.scope == "file" then
        table.insert(lines, "### File")
      elseif comment.line_start == comment.line_end then
        table.insert(lines, string.format("### Line %d", comment.line_start))
      else
        table.insert(lines, string.format("### Lines %d-%d", comment.line_start, comment.line_end))
      end

      -- Add timestamp
      table.insert(lines, string.format("**Time**: %s", os.date(date_format, comment.timestamp)))
      table.insert(lines, "")

      -- Context code if available
      if comment.context_lines and #comment.context_lines > 0 then
        table.insert(lines, "```")
        for i, line in ipairs(comment.context_lines) do
          local line_num = comment.line_start + i - 1
          table.insert(lines, string.format("%d: %s", line_num, line))
        end
        table.insert(lines, "```")
        table.insert(lines, "")
      end

      -- Comment text
      vim.list_extend(lines, vim.split(comment.comment, "\n", { plain = true }))
      table.insert(lines, "")
    end
  end

  return table.concat(lines, "\n"), headers
end

--- Format comments to minimal format (flat, for AI)
---@param comments table[]
---@return string
local function format_minimal(comments)
  local lines = {}
  for _, comment in ipairs(comments) do
    local location
    if comment.scope == "topic" then
      location = utils.display_file(comment)
    elseif comment.scope == "file" then
      location = comment.file
    elseif comment.line_start == comment.line_end then
      location = string.format("%s:L%d", comment.file, comment.line_start)
    else
      location = string.format("%s:L%d-%d", comment.file, comment.line_start, comment.line_end)
    end
    -- Join multi-line comments into single line
    local text = comment.comment:gsub("\n", " ")
    table.insert(lines, location .. ": " .. text)
  end
  return table.concat(lines, "\n")
end

--- Format comments based on configured format
---@param comments table[]
---@return string
---@return { row: integer, comment: table }[]? headers Rows where comments start, in the detailed format
function M.format(comments)
  local format_type = config.get("output.format") or "detailed"
  if format_type == "minimal" then
    return format_minimal(comments)
  else
    return format_markdown(comments)
  end
end

--- Format a single comment for preview display (always detailed)
--- This is used for Telescope, fzf-lua, and buffer previews
---@param comment table The comment object
---@param opts? { include_header?: boolean, use_ansi?: boolean }
---@return string[] Lines of formatted markdown
function M.format_single(comment, opts)
  opts = opts or {}
  local include_header = opts.include_header ~= false -- default true
  local use_ansi = opts.use_ansi or false

  local lines = {}

  -- ANSI color codes for fzf
  local colors = {
    header = use_ansi and "\x1b[1;34m" or "", -- Bold blue
    section = use_ansi and "\x1b[1;33m" or "", -- Bold yellow
    code = use_ansi and "\x1b[36m" or "", -- Cyan
    reset = use_ansi and "\x1b[0m" or "", -- Reset
  }

  if include_header then
    -- Header with file and line info
    table.insert(
      lines,
      string.format("%s## %s%s", colors.header, require("commentary.utils").location(comment), colors.reset)
    )
    table.insert(lines, "")
  end

  -- Code context if available
  if comment.context_lines and #comment.context_lines > 0 then
    table.insert(lines, colors.section .. "### Context" .. colors.reset)
    table.insert(lines, "")
    table.insert(lines, colors.code .. "```" .. vim.fn.fnamemodify(comment.file, ":e"))
    for _, line in ipairs(comment.context_lines) do
      table.insert(lines, line)
    end
    table.insert(lines, "```" .. colors.reset)
    table.insert(lines, "")
  end

  -- Comment content
  table.insert(lines, colors.section .. "### Comment" .. colors.reset)
  table.insert(lines, "")
  vim.list_extend(lines, vim.split(comment.comment, "\n", { plain = true, trimempty = false }))

  return lines
end

--- Parse formatted content back to comments
---@param content string
---@return table[] comments
function M.parse(content)
  return M.parse_markdown(content)
end

--- Parse markdown content
---@param content string
---@return table[] comments With the 0-based `row` of their header; their text can be empty
function M.parse_markdown(content)
  local comments = {}
  local file, current, text
  local in_context, seen_text = false, false

  local function finish()
    if current then
      current.comment = vim.trim(table.concat(text, "\n"))
      table.insert(comments, current)
      current = nil
    end
  end

  local in_code_block = false
  local lines = vim.split(content, "\n", { plain = true })
  for index, line in ipairs(lines) do
    local first, last = line:match("^###%s+Lines?%s+(%d+)%-?(%d*)%s*$")
    local scope = not in_code_block and line:match("^###%s+(%a+)%s*$")
    if scope == "File" or scope == "Topic" then
      finish()
      current = { row = index - 1, file = scope == "File" and file or "", scope = scope:lower(), context_lines = {} }
      text, seen_text = {}, false
    elseif not in_code_block and first then
      finish()
      current = {
        row = index - 1,
        file = file,
        line_start = tonumber(first),
        line_end = tonumber(last ~= "" and last or first),
        context_lines = {},
      }
      text, seen_text = {}, false
    elseif not in_code_block and line:match("^##%s+.+") then
      finish()
      file = line:match("^##%s+(.+)")
    elseif current and in_context then
      if line:match("^```%s*$") then
        in_context, in_code_block, seen_text = false, false, true
      else
        -- "123: code here"
        table.insert(current.context_lines, line:match("^%d+: ?(.*)$"))
      end
    elseif current then
      if line:match("^```") then
        -- A first fence with numbered lines is the commented code. Others belong to the text.
        in_code_block = not in_code_block
        in_context = in_code_block
          and not seen_text
          and current.line_start ~= nil
          and vim.startswith(lines[index + 1] or "", current.line_start .. ":")
      end
      if not in_context and not (not seen_text and line:match("^%*%*Time%*%*:")) then
        seen_text = seen_text or line:match("%S") ~= nil
        table.insert(text, line)
      end
    end
  end
  finish()
  return comments
end

--- Save formatted content to file
---@param content string
---@param path string?
function M.save_to_file(content, path)
  if not path then
    local save_dir = config.get("output.save_dir") or vim.fn.getcwd()
    local filename = utils.generate_filename("markdown")
    path = vim.fn.fnamemodify(save_dir .. "/" .. filename, ":p")
  else
    path = vim.fn.fnamemodify(path, ":p")
  end

  -- Ensure directory exists
  local dir = vim.fn.fnamemodify(path, ":h")
  vim.fn.mkdir(dir, "p")

  -- Write file
  local file = io.open(path, "w")
  if not file then
    error("Failed to open file: " .. path)
  end

  file:write(content)
  file:close()

  vim.notify("Reviews saved to: " .. path)
end

return M
