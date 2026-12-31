-- Copyright (C) 2026 Xyragen
-- Proprietary Software
-- All Rights Reserved.
--
-- Use of this software is permitted only as authorized
-- under an applicable license agreement.
--
-- Unauthorized copying, modification, or redistribution
-- of the source code is prohibited.

local generate = require("diff.generate")
local apply = require("apply.apply")
local build = require("apply.build")

local cli = {}
local VERSION = "0.2.0"

local USAGE = [[
packagepatch

Usage:
  packagepatch generate [options]
  packagepatch verify [options]
  packagepatch apply [options]
  packagepatch build [options]
  packagepatch --help
  packagepatch --version

Commands:
  generate, export   Compare a working tree with a pinned upstream commit and
                     write patches plus an updated pkg_config.yml to --out.
  verify             Validate config and verify patch files and digests
                     without fetching upstream or creating a workspace.
  apply              Verify config, clone the pinned upstream commit, strip
                     paths, and apply all patches in a verified workspace.
  build              Do everything apply does, then run build and install steps.

Generate options:
  --root <dir>       Source tree root (default: current directory)
  --config <path>    Config file (default: <root>/pkg_config.yml)
  --out <dir>        Output directory for pkg_config.yml and patches (required)
  --update-config    Also rewrite the source config file
  -C, -c, -o         Short aliases for --root, --config, --out

Verify options:
  --config <path>    Config file (default: ./pkg_config.yml)
  -c                 Short alias for --config

Apply options:
  --config <path>    Config file (default: ./pkg_config.yml)
  --workdir <dir>    Empty destination directory for the prepared source tree
  -c, -w             Short aliases for --config, --workdir

Build options:
  --config <path>    Config file (default: ./pkg_config.yml)
  --workdir <dir>    Empty destination directory for the prepared source tree
  --repo <dir>       Package repository root; build dependencies first
  --keep             Keep a temporary workspace after success
  --skip-install     Do not run build.install_steps
  -c, -w             Short aliases for --config, --workdir

Exit codes:
  0    success
  1    configuration, verification, git, patch, or runtime failure
  2    command line usage error
  N    build step exit code when a build or install step fails
]]

local function usageError(message)
  error({ message = message, exitCode = 2 }, 0)
end

local function parseOptions(args, spec)
  local opts = {}
  local i = 1
  while i <= #args do
    local arg = args[i]
    if arg == "--" then
      i = i + 1
      while i <= #args do
        usageError("unexpected positional argument: " .. args[i])
      end
    elseif arg == "-h" or arg == "--help" then
      opts.help = true
    elseif arg:sub(1, 2) == "--" then
      local name, value = arg:match("^%-%-([^=]+)=(.*)$")
      if not name then
        name = arg:sub(3)
      end
      local kind = spec[name]
      if not kind then
        usageError("unknown option: --" .. name)
      end
      if kind == "flag" then
        if value ~= nil then
          usageError("option --" .. name .. " does not take a value")
        end
        opts[name] = true
      else
        if value == nil then
          i = i + 1
          if i > #args then
            usageError("missing value for option --" .. name)
          end
          value = args[i]
        end
        if value == "" then
          usageError("empty value for option --" .. name)
        end
        opts[name] = value
      end
    elseif arg:sub(1, 1) == "-" and #arg > 1 then
      local short = arg:sub(2)
      local mapped = spec["-" .. short]
      if not mapped then
        usageError("unknown option: " .. arg)
      end
      local name, kind = mapped[1], mapped[2]
      if kind == "flag" then
        opts[name] = true
      else
        i = i + 1
        if i > #args then
          usageError("missing value for option " .. arg)
        end
        if args[i] == "" then
          usageError("empty value for option " .. arg)
        end
        opts[name] = args[i]
      end
    else
      usageError("unexpected positional argument: " .. arg)
    end
    i = i + 1
  end
  return opts
end

local GENERATE_SPEC = {
  root = "value", config = "value", out = "value",
  ["update-config"] = "flag",
  ["-C"] = { "root", "value" },
  ["-c"] = { "config", "value" },
  ["-o"] = { "out", "value" },
}

local APPLY_SPEC = {
  config = "value", workdir = "value",
  ["-c"] = { "config", "value" },
  ["-w"] = { "workdir", "value" },
}

local VERIFY_SPEC = {
  config = "value",
  ["-c"] = { "config", "value" },
}

local BUILD_SPEC = {
  config = "value", workdir = "value", repo = "value", keep = "flag",
  ["skip-install"] = "flag",
  ["-c"] = { "config", "value" },
  ["-w"] = { "workdir", "value" },
}

local function commandGenerate(args)
  local opts = parseOptions(args, GENERATE_SPEC)
  if opts.help then
    io.stdout:write(USAGE)
    return 0
  end
  if not opts.out then
    usageError("generate requires --out <dir>")
  end
  local result = generate.run({
    root = opts.root,
    config = opts.config,
    out = opts.out,
    updateConfig = opts["update-config"],
  })
  if result.patchGenerated then
    io.stdout:write(string.format("[packagepatch] patch: %s/%s\n", result.outputDir, result.patchFile))
  else
    io.stdout:write("[packagepatch] no changes; no patch generated\n")
  end
  if #result.stripPaths > 0 then
    io.stdout:write("[packagepatch] strip_paths: " .. table.concat(result.stripPaths, ", ") .. "\n")
  end
  io.stdout:write("[packagepatch] config: " .. result.configFile .. "\n")
  if result.updatedConfig then
    io.stdout:write("[packagepatch] updated: " .. result.updatedConfig .. "\n")
  end
  return 0
end

local function commandVerify(args)
  local opts = parseOptions(args, VERIFY_SPEC)
  if opts.help then
    io.stdout:write(USAGE)
    return 0
  end
  local result = apply.verify({ config = opts.config })
  io.stdout:write("[packagepatch] config verified: " .. result.configPath .. "\n")
  io.stdout:write(string.format("[packagepatch] patches verified: %d\n", #result.patches))
  return 0
end

local function commandApply(args)
  local opts = parseOptions(args, APPLY_SPEC)
  if opts.help then
    io.stdout:write(USAGE)
    return 0
  end
  local result = apply.run({ config = opts.config, workdir = opts.workdir })
  io.stdout:write("workspace: " .. result.workspace .. "\n")
  return 0
end

local function commandBuild(args)
  local opts = parseOptions(args, BUILD_SPEC)
  if opts.help then
    io.stdout:write(USAGE)
    return 0
  end
  local result = build.run({
    config = opts.config,
    workdir = opts.workdir,
    repoDir = opts.repo,
    keep = opts.keep,
    skipInstall = opts["skip-install"],
  })
  if opts.workdir or opts.keep then
    io.stdout:write("workspace: " .. result.workspace .. "\n")
  end
  return 0
end

local function dispatch(argv)
  local command = argv[1]
  if not command or command == "--help" or command == "-h" or command == "help" then
    io.stdout:write(USAGE)
    return 0
  end
  if command == "--version" or command == "-V" or command == "version" then
    io.stdout:write("packagepatch " .. VERSION .. "\n")
    return 0
  end
  local args = {}
  for i = 2, #argv do
    args[#args + 1] = argv[i]
  end
  if command == "generate" or command == "export" then
    return commandGenerate(args)
  elseif command == "verify" then
    return commandVerify(args)
  elseif command == "apply" then
    return commandApply(args)
  elseif command == "build" then
    return commandBuild(args)
  end
  usageError("unknown command: " .. command)
end

function cli.main(argv)
  local ok, result = xpcall(function()
    return dispatch(argv)
  end, function(caught)
    return caught
  end)
  if ok then
    return tonumber(result) or 0
  end
  if type(result) == "table" then
    local message = result.message or tostring(result)
    local code = tonumber(result.exitCode) or 1
    io.stderr:write("packagepatch: error: " .. message .. "\n")
    if code < 0 or code > 255 then
      return 1
    end
    return code
  end
  io.stderr:write("packagepatch: error: " .. tostring(result) .. "\n")
  return 1
end

return cli
