-- Copyright (C) 2026 Xyragen
-- Proprietary Software
-- All Rights Reserved.
--
-- Use of this software is permitted only as authorized
-- under an applicable license agreement.
--
-- Unauthorized copying, modification, or redistribution
-- of the source code is prohibited.

local fs = require("util.fs")
local shell = require("util.shell")
local apply = require("apply.apply")

local build = {}

local function runCommands(label, commands, buildRoot, env)
    for i = 1, #commands do
        local command = commands[i]
        io.stderr:write(string.format("[packagepatch] %s %d: %s\n", label, i, command))
        local code = shell.exec({ "/bin/sh", "-c", command }, {
            cwd = buildRoot,
            env = env,
        })
        if code ~= 0 then
            error({
                message = string.format("%s %d failed with exit code %d: %s", label, i, code, command),
                exitCode = code,
            }, 0)
        end
    end
end

function build.run(opts)
    opts = opts or {}
    local result = apply.prepare(opts)
    local workspace = result.workspace
    local explicitWorkdir = opts.workdir ~= nil

    local ok, err = xpcall(function()
        local config = result.config
        local workdirRel = config.build.workdir or "."
        local buildRoot, resolveErr = fs.resolveWithin(workspace, workdirRel, {
            mustExist = true,
            allowCurrent = true,
            allowRoot = true,
        })
        if not buildRoot then
            error("build.workdir: " .. tostring(resolveErr), 0)
        end
        if not fs.isDir(buildRoot) then
            error("build.workdir is not a directory: " .. workdirRel, 0)
        end
        runCommands("step", config.build.steps or {}, buildRoot, config.build.env or {})
        runCommands("install step", config.build.install_steps or {}, buildRoot, config.build.env or {})
    end, function(caught)
        return caught
    end)

    if not ok then
        if not opts.keep then
            pcall(apply.cleanup, workspace)
        else
            local suffix = " (workspace kept at " .. workspace .. ")"
            if type(err) == "table" then
                err.message = tostring(err.message or err) .. suffix
            elseif type(err) == "string" then
                err = err .. suffix
            end
        end
        error(err, 0)
    end

    if not opts.keep and not explicitWorkdir then
        apply.cleanup(workspace)
    end
    return result
end

return build
