local M = {}

-- Default configuration
local defaults = {
  -- UI settings
  ui = {
    -- Floating window settings for comment input
    input_window = {
      width = 80,
      height = 1,
      max_height = 20, -- Maximum height when content requires scrolling
      border = "rounded",
      title = " Add Comment (C-CR to submit) ",
      title_pos = "center",
    },
    -- Preview window settings
    preview = {
      split = "vertical", -- 'vertical' or 'horizontal' or 'float'
      vertical_width = 100,
      horizontal_height = 20,
      float = {
        width = 0.85,
        height = 0.8,
        border = "rounded",
        title = " Review Preview ",
        title_pos = "center",
      },
    },
    -- Sign column indicators
    signs = {
      enabled = true,
      text = "┃",
      texthl = "CommentarySign",
      linehl = "",
      numhl = "",
    },
    -- Virtual text indicators
    virtual_text = {
      enabled = true,
      prefix = " 󰆉 ",
      hl = "CommentaryVirtualText",
    },
    -- Comments beside the text, level with the lines they are about
    margin = {
      enabled = false,
      -- Columns for the text of comments: at least `width`, and up to `max_width`
      -- where the window has room to spare
      width = 34,
      max_width = 60,
      -- Columns to leave for the text before the margin gets any wider
      text_width = 100,
      -- Lines to show of a thread (0 means all)
      max_lines = 4,
      -- The margin is only shown when it leaves at least this many columns
      min_text_width = 80,
      -- What to show when it does not fit: 'eol' (one shortened line),
      -- 'below' (whole threads under the text, which adds lines), or 'cursor'
      -- (a popup for the current line)
      narrow = "eol",
    },
  },
  -- Output settings
  output = {
    date_format = "%Y-%m-%d %H:%M:%S",
    -- Default save directory (nil means current directory)
    save_dir = nil,
    -- Output format: "detailed" (full markdown) or "minimal" (flat, for AI)
    format = "detailed",
  },
  -- Comment settings
  comment = {
    anchor = {
      -- Surrounding lines used to validate and recover persisted anchors.
      context_lines = 3,
    },
    -- Storage configuration
    storage = {
      -- Backend type: "memory" or "file"
      backend = "memory",
      -- Memory storage settings
      memory = {
        -- No settings for memory storage yet
      },
      -- File storage settings
      file = {
        -- Directory for file storage
        -- Relative paths: resolved from project root (git root or cwd)
        -- Absolute paths: used as-is
        dir = ".commentary",
      },
    },
    -- Automatically copy each new comment to clipboard when added
    auto_copy_on_add = false,
  },
  -- Comments of pull requests, fetched with :CommentaryFetch.
  forge = {
    -- Fetch those that are shown again after this time; false for never.
    refresh_seconds = 300,
  },
  -- Notifications emitted when synchronization loads external comments.
  notifications = {
    enabled = true,
    max_preview_length = 80,
  },
  -- Keymaps (set to false to disable all keymaps)
  keymaps = {
    -- Clear all comments
    clear = {
      mode = "n",
      key = "<leader>rx",
    },
    -- Add comment at cursor/selection
    add_comment = {
      mode = { "n", "v" },
      key = "<leader>rc",
    },
    -- Add a comment on the whole file
    add_file_comment = {
      mode = "n",
      key = "<leader>rf",
    },
    -- Preview review
    preview = {
      mode = "n",
      key = "<leader>rp",
    },
    -- Save review to file
    save = {
      mode = "n",
      key = "<leader>rw",
    },
    -- Copy review to clipboard
    copy = {
      mode = "n",
      key = "<leader>ry",
    },
    -- Show comment at cursor
    show_comment = {
      mode = "n",
      key = "<leader>rs",
    },
    show_comment_left = { mode = "n", key = "<leader>rwh" },
    show_comment_below = { mode = "n", key = "<leader>rwj" },
    show_comment_above = { mode = "n", key = "<leader>rwk" },
    show_comment_right = { mode = "n", key = "<leader>rwl" },
    -- List all comments
    list_comments = {
      mode = "n",
      key = "<leader>rl",
    },
    -- Start a topic: a thread about the work as a whole
    new_topic = {
      mode = "n",
      key = "<leader>rt",
    },
    -- Show the topics, and what waits for you
    overview = {
      mode = "n",
      key = "<leader>ro",
    },
    -- Fetch the review comments of the pull request
    fetch = {
      mode = "n",
      key = "<leader>rg",
    },
    -- Mark the comment at the cursor for the next review, or unmark it
    stage_comment = {
      mode = "n",
      key = "<leader>ra",
    },
    -- Send the comment at the cursor to the pull request at once
    submit_comment = {
      mode = "n",
      key = "<leader>ru",
    },
    -- Send the staged comments as a review
    finish_review = {
      mode = "n",
      key = "<leader>rv",
    },
    -- Delete comment at cursor
    delete_comment = {
      mode = "n",
      key = "<leader>rd",
    },
    -- Edit comment at cursor
    edit_comment = {
      mode = "n",
      key = "<leader>re",
    },
    -- Reply to comment at cursor
    reply_comment = {
      mode = "n",
      key = "<leader>rr",
    },
    -- Navigate attached comments in the current buffer
    previous_comment = {
      mode = "n",
      key = "[r",
    },
    next_comment = {
      mode = "n",
      key = "]r",
    },
  },
  -- Integration settings
  integrations = {
    -- Thread order from top to bottom: 'activity', 'file', or a comparator.
    thread_sort = "activity",
    delete_threads_key = "<C-g>",
    stage_key = "<C-a>",
    submit_key = "<C-y>",
    finish_key = "<C-e>",
  },
}

local config = {}

--- Merge user config with defaults
---@param opts table User configuration
---@return table
local function merge_config(opts)
  return vim.tbl_deep_extend("force", defaults, opts)
end

--- Setup configuration
---@param opts table User configuration
function M.setup(opts)
  config = merge_config(opts)

  -- Validate output.format
  local valid_formats = { detailed = true, minimal = true }
  local format = config.output and config.output.format
  if format and not valid_formats[format] then
    error(string.format("Invalid output.format: '%s'. Must be 'detailed' or 'minimal'", format))
  end

  local thread_sort = config.integrations and config.integrations.thread_sort
  if type(thread_sort) ~= "function" and thread_sort ~= "activity" and thread_sort ~= "file" then
    error("integrations.thread_sort must be 'activity', 'file', or a comparator function")
  end

  local narrow = { below = true, eol = true, cursor = true }
  if not narrow[vim.tbl_get(config, "ui", "margin", "narrow")] then
    error("ui.margin.narrow must be 'below', 'eol', or 'cursor'")
  end

  -- Create highlight groups
  vim.api.nvim_set_hl(0, "CommentarySign", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "CommentaryVirtualText", { link = "Comment", default = true })
  -- Windows with a border have the background of the text.
  vim.api.nvim_set_hl(0, "CommentaryFloat", { link = "Normal", default = true })
  local border = vim.api.nvim_get_hl(0, { name = "FloatBorder", link = false })
  vim.api.nvim_set_hl(0, "CommentaryFloatBorder", { fg = border.fg, default = true })
  vim.api.nvim_set_hl(0, "CommentaryPageHeading", { link = "Title", default = true })
  vim.api.nvim_set_hl(0, "CommentaryPageDetail", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "CommentaryPageWaiting", { link = "WarningMsg", default = true })
  vim.api.nvim_set_hl(0, "CommentaryMargin", { link = "Normal", default = true })
  vim.api.nvim_set_hl(0, "CommentaryMarginMeta", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "CommentaryMarginBar", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "CommentaryMarginActive", { link = "WarningMsg", default = true })
end

--- Get configuration value
---@param path string Dot-separated path to config value
---@return any
function M.get(path)
  local value = config
  for key in path:gmatch("[^.]+") do
    if type(value) ~= "table" then
      return nil
    end
    value = value[key]
  end
  return value
end

--- Get entire configuration
---@return table
function M.get_all()
  return config
end

return M
