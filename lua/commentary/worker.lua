-- Private, read-only worker. Run with -u NONE --noplugin -n -i NONE -l.
local request = vim.json.decode(io.read("*a"))
vim.opt.rtp:append(request.runtime)
vim.fn.chdir(request.cwd)
require("commentary.config").setup(request.config)
for _, buffer in ipairs(request.buffers) do
  local bufnr = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(bufnr, buffer.name)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, buffer.lines)
  vim.bo[bufnr].endofline = buffer.endofline
end
if request.operation == "candidates" then
  io.stdout:write(vim.json.encode(require("commentary.candidate-search").search(request.comment, request.cwd)))
  return
end
local anchor = require("commentary.anchor")
local results = {}
for _, workspace in ipairs(request.workspaces) do
  -- Do not initialize storage: initialization includes legacy migration writes.
  local comments = workspace.comments or require("commentary.storage.file").open(workspace.directory).get_all()
  local recovered, evidence = require("commentary.history").recover(
    comments, workspace.root, workspace.evidence, request.recover
  )
  local rooted = vim.tbl_map(function(comment)
    return vim.tbl_extend("force", comment, { root = workspace.root })
  end, recovered)
  local resolved = anchor.resolve_all(rooted)
  for index, comment in ipairs(resolved) do
    comment.anchor_bufnr = nil
    -- Derived provenance is a session cache, not an edit to stored metadata.
    comment.anchor = comments[index].anchor
  end
  table.insert(results, { root = workspace.root, comments = comments, resolved = resolved, evidence = evidence })
end
io.stdout:write(vim.json.encode({ workspaces = results }))
