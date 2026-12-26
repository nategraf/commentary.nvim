-- Private, read-only worker. Run with -u NONE --noplugin -n -i NONE -l.
local request = vim.json.decode(io.read("*a"))
vim.opt.rtp:append(request.runtime)
vim.fn.chdir(request.cwd)
require("commentary.config").setup(request.config)
local withheld = {}
for _, buffer in ipairs(request.buffers) do
  if not buffer.lines then
    withheld[buffer.name] = true
    goto continue
  end
  local bufnr = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(bufnr, buffer.name)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, buffer.lines)
  vim.bo[bufnr].endofline = buffer.endofline
  ::continue::
end
if request.operation == "candidates" then
  io.stdout:write(vim.json.encode(require("commentary.candidate-search").search(request.comment, request.cwd)))
  return
end
local anchor = require("commentary.anchor")
if request.renames then anchor.renames(request.renames) end
local results, missing = {}, {}
for _, workspace in ipairs(request.workspaces) do
  -- Do not initialize storage: initialization includes legacy migration writes.
  local store = not workspace.comments and require("commentary.storage.file").open(workspace.directory) or nil
  local comments = store and store.get_all() or workspace.comments
  local recovered, evidence = require("commentary.history").recover(
    comments, workspace.root, workspace.evidence, request.recover
  )
  local rooted = vim.tbl_map(function(comment)
    return vim.tbl_extend("force", comment, { root = workspace.root })
  end, recovered)
  local locations = {}
  for index, comment in ipairs(anchor.resolve_all(rooted)) do
    -- Buffer numbers of this process mean nothing to the editor.
    locations[index] = {
      file = comment.file,
      line_start = comment.line_start,
      line_end = comment.line_end,
      anchor_resolved = comment.anchor_resolved,
      anchor_status = comment.anchor_status,
      anchor_reason = comment.anchor_reason,
      anchor_error = comment.anchor_error,
    }
    local path = next(withheld) and anchor.absolute_file(comment.file, comment.root)
    if path and withheld[path] then
      withheld[path] = nil
      table.insert(missing, path)
    end
  end
  -- The editor has most threads already. Send only what is new to it, as decoding
  -- a long review would interrupt typing.
  local threads
  if store then
    threads = {}
    local versions = store.versions()
    for _, comment in ipairs(comments) do
      if not comment.parent_id then
        table.insert(threads, { id = comment.id, version = versions[comment.id] })
      end
      local thread = threads[#threads]
      if (workspace.versions or {})[thread.id] ~= thread.version then
        thread.comments = thread.comments or {}
        table.insert(thread.comments, comment)
      end
    end
  end
  -- Derived provenance is a session cache, not an edit to stored metadata.
  table.insert(results, { root = workspace.root, threads = threads, locations = locations, evidence = evidence })
end
io.stdout:write(vim.json.encode(#missing > 0 and { missing = missing }
  or { workspaces = results, renames = anchor.renames() }))
