--- Given: mason's clangd is a .cmd shim that runs the real exe through cmd.exe.
--- When: the shim is resolved, and the LSP setup registers clangd.
--- Then: the shim's real exe is found, and clangd is configured to start that
--- exe directly. A cmd.exe left between the terminal and clangd leaves the
--- console input mode altered, so keys stop reaching nvim while the mouse
--- keeps working.
--- Run with: nvim --headless "+luafile <this file>"
vim.defer_fn(function()
  local results = {}
  local function check(ok, msg)
    table.insert(results, { ok = ok, msg = msg })
  end
  local utils = require("my.utils")

  -- Unit: a shim in the shape mason writes, with the exe it points to.
  local root = vim.fn.tempname()
  local bin = root .. "/bin"
  local exe_dir = root .. "/packages/clangd/clangd_1.0/bin"
  vim.fn.mkdir(bin, "p")
  vim.fn.mkdir(exe_dir, "p")
  vim.fn.writefile({ "" }, exe_dir .. "/clangd.exe")
  local shim = bin .. "/clangd.cmd"
  vim.fn.writefile({
    "@ECHO off",
    "SETLOCAL",
    "CALL :find_dp0",
    [[endLocal & goto #_undefined_# 2>NUL || title %COMSPEC% & "%dp0%\..\packages\clangd\clangd_1.0\bin\clangd.exe" %*]],
  }, shim)

  local target = utils.mason_shim_target(shim)
  check(type(target) == "string" and vim.uv.fs_stat(target) ~= nil,
    "shim target is an existing file: " .. tostring(target))
  check(type(target) == "string" and target:lower():match("clangd%.exe$") ~= nil,
    "shim target is the real exe")
  check(utils.mason_shim_target(bin .. "/absent.cmd") == nil, "missing shim gives nil")
  vim.fn.writefile({ "@ECHO off", "echo no exe here" }, bin .. "/plain.cmd")
  check(utils.mason_shim_target(bin .. "/plain.cmd") == nil, "shim without an exe gives nil")

  -- Integration: the registered clangd config bypasses the shim.
  local mason_shim = vim.fn.stdpath("data") .. "/mason/bin/clangd.cmd"
  if vim.uv.fs_stat(mason_shim) then
    local md = vim.fn.tempname() .. ".md"
    vim.fn.writefile({ "# probe" }, md)
    vim.cmd.edit(md)
    vim.wait(3000, function() return vim.g.__mason_lspconfig_setup_done == true end)
    local cmd = (vim.lsp.config.clangd or {}).cmd or {}
    check(type(cmd[1]) == "string" and cmd[1]:lower():match("clangd%.exe$") ~= nil,
      "clangd starts the exe, not the shim: " .. tostring(cmd[1]))
  else
    print("SKIP: mason clangd shim is not installed")
  end

  for _, r in ipairs(results) do
    print((r.ok and "OK: " or "FAIL: ") .. r.msg)
  end
  local failed = vim.iter(results):any(function(r) return not r.ok end)
  vim.cmd(failed and "cq!" or "qa!")
end, 1000)
