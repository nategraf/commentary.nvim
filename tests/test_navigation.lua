local config = require("commentary.config")
local memory = require("commentary.storage.memory")
local state = require("commentary.state")
local review = require("commentary")
local utils = require("commentary.utils")

local bufnr
local original_bufnr
local test_path

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      config.setup({ comment = { storage = { backend = "memory" } } })
      state._reset()
      memory._reset()
      state.init()

      original_bufnr = vim.api.nvim_get_current_buf()
      bufnr = vim.api.nvim_create_buf(false, true)
      test_path = vim.fn.tempname() .. ".lua"
      vim.api.nvim_buf_set_name(bufnr, test_path)
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
        "one",
        "two",
        "three",
        "four",
        "five",
        "six",
        "seven",
        "eight",
      })
      vim.api.nvim_set_current_buf(bufnr)
    end,
    post_case = function()
      require("commentary.anchor").clear()
      if vim.api.nvim_buf_is_valid(original_bufnr) then
        vim.api.nvim_set_current_buf(original_bufnr)
      end
      if vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_delete(bufnr, { force = true })
      end
      state._reset()
      memory._reset()
      config.setup({ comment = { storage = { backend = "memory" } } })
      state.init()
    end,
  },
})

local function add_comment(line)
  state.add_comment({
    file = utils.normalize_path(test_path),
    line_start = line,
    line_end = line,
    context_lines = { vim.api.nvim_buf_get_lines(bufnr, line - 1, line, false)[1] },
    comment = "Comment at line " .. line,
  })
end

T["next and previous comments navigate with wraparound"] = function()
  add_comment(3)
  add_comment(7)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  MiniTest.expect.equality(review.next_comment(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 3)
  MiniTest.expect.equality(review.next_comment(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 7)
  MiniTest.expect.equality(review.next_comment(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 3)

  MiniTest.expect.equality(review.previous_comment(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 7)
end

T["navigation defaults use the review bracket bindings"] = function()
  MiniTest.expect.equality(config.get("keymaps.previous_comment.key"), "[r")
  MiniTest.expect.equality(config.get("keymaps.next_comment.key"), "]r")
end

T["hidden lines belong to the visible line above them"] = function()
  if vim.fn.has("nvim-0.11") == 0 then
    MiniTest.skip("conceal_lines needs Neovim 0.11")
  end
  local win = vim.api.nvim_get_current_win()
  local previous = vim.wo[win].conceallevel
  vim.wo[win].conceallevel = 2
  local ns = vim.api.nvim_create_namespace("commentary_navigation_test")
  vim.api.nvim_buf_set_extmark(bufnr, ns, 3, 0, { end_row = 4, conceal_lines = "" })
  local file = utils.normalize_path(vim.api.nvim_buf_get_name(bufnr))
  state.add_comment({ file = file, line_start = 5, line_end = 5, comment = "hidden" })
  state.add_comment({ file = file, line_start = 7, line_end = 7, comment = "later" })

  vim.api.nvim_win_set_cursor(win, { 1, 0 })
  review.next_comment()
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(win)[1], 3)
  MiniTest.expect.equality(#state.get_comments_at_location(file, 3, utils.last_line_at(win, 3)), 1)
  review.next_comment()
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(win)[1], 7)

  vim.api.nvim_win_set_cursor(win, { 3, 0 })
  local context = utils.get_selection_context()
  MiniTest.expect.equality({ context.line_start, context.line_end }, { 3, 5 })
  vim.wo[win].conceallevel = previous
end

return T
