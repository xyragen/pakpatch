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
local sha256 = require("util.sha256")
local schema = require("config.schema")
local git = require("git.repo")
local archive = require("upstream.archive")

local apply = {}

local function verifyPatches(packageDir, config)
    local patches = {}
    for _, entry in ipairs(config.overlay.patches) do
        local path, err = fs.resolveWithin(packageDir, entry.file, { mustExist = true })
        if not path then
            error("patch " .. entry.file .. ": " .. tostring(err), 0)
        end
        if not fs.isFile(path) then
            error("patch " .. entry.file .. " is not a regular file", 0)
        end
        local digest, digestErr = sha256.file(path)
        if not digest then
            error(digestErr, 0)
        end
        if digest ~= entry.sha256 then
            error("sha256 mismatch for patch " .. entry.file .. ": expected "
                .. entry.sha256 .. ", got " .. digest, 0)
        end
        patches[#patches + 1] = {
            file = entry.file,
            path = path,
            sha256 = digest,
        }
    end
    table.sort(patches, function(a, b)
        return a.file < b.file
    end)
    return patches
end

local function createWorkspace(opts)
    local workspace
    local parent
    if opts.workdir then
        local workdirErr
        workspace, workdirErr = fs.resolveCliPath(opts.workdir, "--workdir", { rejectRoot = true })
        if not workspace then
            error(workdirErr, 0)
        end
        if #fs.segments(workspace) < 2 then
            error("--workdir path is too shallow: " .. workspace, 0)
        end
        local kind = fs.kind(workspace)
        if kind then
            if kind ~= "dir" then
                error("--workdir exists and is not a directory: " .. workspace, 0)
            end
            if not fs.isEmptyDir(workspace) then
                error("--workdir must be empty: " .. workspace, 0)
            end
        else
            parent = fs.dirname(workspace)
            fs.mkdirp(parent)
            fs.mkdirp(workspace)
        end
    else
        workspace = fs.tempDir("packagepatch-build")
        parent = fs.dirname(workspace)
    end
    return workspace, parent
end

local function loadAndVerify(opts)
    opts = opts or {}
    local cwd = fs.getCwd()
    local configPath
    if opts.config then
        local configErr
        configPath, configErr = fs.resolveCliPath(opts.config, "--config")
        if not configPath then
            error(configErr, 0)
        end
    else
        configPath = fs.join(cwd, "pkg_config.yml")
    end
    if not fs.isFile(configPath) then
        error("configuration file not found: " .. configPath, 0)
    end
    local configReal = fs.realpath(configPath)
    if configReal then
        configPath = configReal
    end
    local packageDir = fs.dirname(configPath)
    local config = schema.loadFile(configPath, { mode = "locked" })
    local patches = verifyPatches(packageDir, config)
    return configPath, packageDir, config, patches
end

-- Validates the locked config and verifies patch paths and digests offline.
function apply.verify(opts)
    local configPath, packageDir, config, patches = loadAndVerify(opts)
    return {
        configPath = configPath,
        packageDir = packageDir,
        config = config,
        patches = patches,
    }
end

function apply.prepare(opts)
    opts = opts or {}
    local configPath, packageDir, config, patches = loadAndVerify(opts)
    local upstreamUrl = git.resolveUrl(config.upstream.url, packageDir)

    local workspace = createWorkspace(opts)
    local ok, result = xpcall(function()
        if config.upstream.type == "archive" then
            archive.fetch(workspace, upstreamUrl, config.upstream.sha256)
        else
            git.fetchUpstream(workspace, upstreamUrl, config.upstream.commit, config.upstream.tag)
            if config.upstream.submodules then
                git.updateSubmodules(workspace, { allowFileProtocol = git.isLocalUrl(upstreamUrl) })
            end
        end

        local stripTargets = {}
        for _, strip in ipairs(config.overlay.strip_paths) do
            local resolved, resolveErr = fs.resolveWithin(workspace, strip, { mustExist = true })
            if not resolved then
                error("strip_paths entry " .. strip .. " is invalid: " .. tostring(resolveErr), 0)
            end
            stripTargets[#stripTargets + 1] = {
                rel = strip,
                path = fs.join(workspace, strip),
            }
        end
        table.sort(stripTargets, function(a, b)
            local ad = #fs.segments(a.rel)
            local bd = #fs.segments(b.rel)
            if ad ~= bd then
                return ad < bd
            end
            return a.rel < b.rel
        end)
        for _, target in ipairs(stripTargets) do
            if fs.exists(target.path) then
                fs.removeTree(target.path, { within = workspace })
            end
        end

        for _, patch in ipairs(patches) do
            local applied, output = git.applyPatch(workspace, patch.path)
            if not applied then
                error("failed to apply patch " .. patch.file .. ": " .. shell.trim(output), 0)
            end
        end

        return {
            workspace = workspace,
            config = config,
            packageDir = packageDir,
            configPath = configPath,
            patches = patches,
        }
    end, function(err)
        return err
    end)

    if not ok then
        pcall(fs.removeTree, workspace)
        error(result, 0)
    end
    return result
end

function apply.cleanup(workspace)
    fs.removeTree(workspace)
end

function apply.run(opts)
    return apply.prepare(opts)
end

return apply
