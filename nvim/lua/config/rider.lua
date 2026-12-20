-- :Rider / <leader>or — open JetBrains Rider on the solution of the current project
-- (searching upward from the current buffer), on the current file and line when there is one.
local M = {}

M.launcher = "/Applications/Rider.app/Contents/MacOS/rider"

local function start_dir()
  local name = vim.api.nvim_buf_get_name(0)
  if vim.bo.buftype == "" and name ~= "" and vim.uv.fs_stat(name) then
    return vim.fs.dirname(name), name
  end
  return vim.uv.cwd(), nil
end

-- every .sln in the nearest folder (going up from `start`) that holds at least one
function M.find_solutions(start)
  local first = vim.fs.find(function(name)
    return name:match("%.sln$")
  end, { path = start, upward = true, type = "file", limit = 1 })[1]
  if not first then
    return {}
  end

  local dir = vim.fs.dirname(first)
  local slns = {}
  for name, kind in vim.fs.dir(dir) do
    if name:match("%.sln$") and kind ~= "directory" then
      table.insert(slns, vim.fs.joinpath(dir, name))
    end
  end
  table.sort(slns)
  return slns
end

local function launch(sln, file, line, col)
  local cmd
  if vim.uv.fs_stat(M.launcher) then
    cmd = { M.launcher, sln }
    if file then
      vim.list_extend(cmd, { "--line", tostring(line), "--column", tostring(col), file })
    end
  else
    cmd = { "open", "-a", "Rider", sln }
  end

  local ok, err = pcall(vim.system, cmd, { detach = true, text = true }, function(res)
    if res.code ~= 0 then
      vim.schedule(function()
        vim.notify(("Rider exited with %d: %s"):format(res.code, vim.trim(res.stderr or "")), vim.log.levels.ERROR)
      end)
    end
  end)
  if not ok then
    vim.notify("Could not start Rider: " .. tostring(err), vim.log.levels.ERROR)
    return
  end
  vim.notify("Rider: " .. vim.fn.fnamemodify(sln, ":~:."), vim.log.levels.INFO)
end

function M.open()
  local dir, file = start_dir()
  local line, col
  if file then
    local pos = vim.api.nvim_win_get_cursor(0)
    line, col = pos[1], pos[2] -- Rider's --column is 0-based
  end

  local slns = M.find_solutions(dir)
  if #slns == 0 then
    vim.notify("No .sln found above " .. vim.fn.fnamemodify(dir, ":~"), vim.log.levels.WARN)
    return
  end
  if #slns == 1 then
    return launch(slns[1], file, line, col)
  end

  vim.ui.select(slns, {
    prompt = "Open in Rider",
    format_item = function(path)
      return vim.fs.basename(path)
    end,
  }, function(choice)
    if choice then
      launch(choice, file, line, col)
    end
  end)
end

function M.setup()
  vim.api.nvim_create_user_command("Rider", M.open, { desc = "Open the project's .sln in Rider" })
  vim.keymap.set("n", "<leader>or", M.open, { desc = "Open in Rider" })
end

return M
