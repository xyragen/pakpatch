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
local yaml = require("config.yaml")
local git = require("git.repo")
local archive = require("upstream.archive")

local generate = {}

local function escapeTarPattern(path)
    local out = {}
    for i = 1, #path do
        local c = path:sub(i, i)
        if c == "\\" or c == "*" or c == "?" or c == "[" or c == "]" then
            out[#out + 1] = "\\"
        end
        out[#out + 1] = c
    end
    return table.concat(out)
end

local function buildTouchedSet(files)
    local touched = {}
    for _, path in ipairs(files) do
        local parts = fs.segments(path)
        local prefix = ""
        for i = 1, #parts do
            if i == 1 then
                prefix = parts[1]
            else
                prefix = prefix .. "/" .. parts[i]
            end
            touched[prefix] = true
        end
    end
    return touched
end

local function detectDeletedDirs(baseFiles, workFiles)
    local dirSet = {}
    for _, path in ipairs(baseFiles) do
        local parts = fs.segments(path)
        local prefix = ""
        for i = 1, #parts - 1 do
            if i == 1 then
                prefix = parts[1]
            else
                prefix = prefix .. "/" .. parts[i]
            end
            dirSet[prefix] = true
        end
    end
    local workTouched = buildTouchedSet(workFiles)
    local candidates = {}
    for dir in pairs(dirSet) do
        if not workTouched[dir] then
            candidates[#candidates + 1] = dir
        end
    end
    table.sort(candidates, function(a, b)
        local ad = #fs.segments(a)
        local bd = #fs.segments(b)
        if ad ~= bd then
            return ad < bd
        end
        return a < b
    end)
    local selected = {}
    for _, candidate in ipairs(candidates) do
        local covered = false
        for _, existing in ipairs(selected) do
            if candidate == existing or candidate:sub(1, #existing + 1) == existing .. "/" then
                covered = true
                break
            end
        end
        if not covered then
            selected[#selected + 1] = candidate
        end
    end
    table.sort(selected)
    return selected
end

local function clearEntryPreservingGit(path, root)
    local kind = fs.kind(path)
    if kind == "dir" then
        for _, entry in ipairs(fs.listDir(path)) do
            if entry ~= ".git" then
                clearEntryPreservingGit(fs.join(path, entry), root)
            end
        end
        if #fs.listDir(path) == 0 then
            fs.removeTree(path, { within = root })
        end
    elseif kind then
        fs.removeTree(path, { within = root })
    end
end

local function clearWorkingTreePreservingGit(workdir)
    for _, entry in ipairs(fs.listDir(workdir)) do
        if entry ~= ".git" then
            clearEntryPreservingGit(fs.join(workdir, entry), workdir)
        end
    end
end

local function hasWorktreeContent(dir)
    if not fs.isDir(dir) then
        return false
    end
    for _, entry in ipairs(fs.listDir(dir)) do
        if entry ~= ".git" then
            return true
        end
    end
    return false
end

local function relativeToRoot(root, path)
    local rel = path:sub(#root + 1)
    if rel:sub(1, 1) == "/" then
        rel = rel:sub(2)
    end
    return rel
end

local function extractWorkingTree(root, workdir, tarDir, excludes)
    local tarPath = fs.join(tarDir, "overlay.tar")
    local tarArgs = { "tar", "-C", root }
    local excludeSet = {}
    for _, rel in ipairs(excludes) do
        if not excludeSet[rel] then
            excludeSet[rel] = true
            tarArgs[#tarArgs + 1] = "--exclude=" .. escapeTarPattern("./" .. rel)
        end
    end
    tarArgs[#tarArgs + 1] = "--exclude=*/.git"
    tarArgs[#tarArgs + 1] = "-cf"
    tarArgs[#tarArgs + 1] = tarPath
    tarArgs[#tarArgs + 1] = "."
    local ok, output = shell.capture(tarArgs)
    if not ok then
        error("failed to archive working tree: " .. shell.trim(output), 0)
    end
    ok, output = shell.capture({ "tar", "-C", workdir, "-xf", tarPath })
    if not ok then
        error("failed to extract working tree: " .. shell.trim(output), 0)
    end
end

function generate.run(opts)
    opts = opts or {}
    local root, rootErr = fs.resolveCliPath(opts.root or ".", "--root", { rejectRoot = true })
    if not root then
        error(rootErr, 0)
    end
    if not fs.isDir(root) then
        error("source root is not a directory: " .. root, 0)
    end

    local configPath
    if opts.config then
        local configErr
        configPath, configErr = fs.resolveCliPath(opts.config, "--config")
        if not configPath then
            error(configErr, 0)
        end
    else
        configPath = fs.join(root, "pkg_config.yml")
    end
    if not fs.isFile(configPath) then
        error("configuration file not found: " .. configPath, 0)
    end
    local configReal = fs.realpath(configPath)
    if configReal then
        configPath = configReal
    end

    if not opts.out then
        error("--out <dir> is required", 0)
    end
    local out, outErr = fs.resolveCliPath(opts.out, "--out", { rejectRoot = true })
    if not out then
        error(outErr, 0)
    end
    if out == root then
        error("--out must not be the same directory as the source root", 0)
    end
    if out:find("/%.git/", 1) or out:match("/%.git$") then
        error("--out must not point inside a .git directory", 0)
    end
    if fs.exists(out) and not fs.isDir(out) then
        error("--out exists and is not a directory: " .. out, 0)
    end

    local config = schema.loadFile(configPath, { mode = "generate" })
    local packageDir = fs.dirname(configPath)
    local upstreamUrl = git.resolveUrl(config.upstream.url, packageDir)

    local workdir = fs.tempDir("packagepatch-baseline")
    local tarDir
    local okTar, tarErr = pcall(function()
        tarDir = fs.tempDir("packagepatch-overlay")
    end)
    if not okTar then
        pcall(fs.removeTree, workdir)
        error(tarErr, 0)
    end
    local ok, result = xpcall(function()
        if config.upstream.type == "archive" then
            archive.fetch(workdir, upstreamUrl, config.upstream.sha256)
            git.must(workdir, { "init", "-q", "--template=" }, {
                configs = { "init.defaultBranch=main" },
            }, "git init")
            git.stageAll(workdir)
            git.must(workdir, {
                "-c", "user.name=packagepatch",
                "-c", "user.email=packagepatch@localhost",
                "commit", "-q", "-m", "upstream archive baseline",
            }, nil, "git commit")
        else
            git.fetchUpstream(workdir, upstreamUrl, config.upstream.commit, config.upstream.tag)
        end
        local topSubmodules = git.lsTreeSubmodules(workdir)
        local submodules = {}
        if config.upstream.submodules then
            if #topSubmodules > 0 then
                git.updateSubmodules(workdir, { allowFileProtocol = git.isLocalUrl(upstreamUrl) })
                submodules = git.collectSubmodules(workdir)
            end
            for _, sub in ipairs(submodules) do
                local sourceSub = fs.join(root, sub)
                if not hasWorktreeContent(sourceSub) then
                    error("source submodule " .. sub
                        .. " is not initialized; run git submodule update --init --recursive", 0)
                end
            end
        else
            for _, sub in ipairs(topSubmodules) do
                local sourceSub = fs.join(root, sub)
                if hasWorktreeContent(sourceSub) then
                    error("source tree contains content under submodule " .. sub
                        .. " but upstream.submodules is false", 0)
                end
            end
        end

        clearWorkingTreePreservingGit(workdir)

        local excludes = {}
        if configPath ~= root and fs.isWithin(root, configPath) then
            excludes[#excludes + 1] = relativeToRoot(root, configPath)
        end
        if out ~= root and fs.isWithin(root, out) then
            excludes[#excludes + 1] = relativeToRoot(root, out)
        end
        extractWorkingTree(root, workdir, tarDir, excludes)

        local repos = { { path = workdir, prefix = "" } }
        for _, sub in ipairs(submodules) do
            repos[#repos + 1] = { path = fs.join(workdir, sub), prefix = sub }
        end
        local chunks = {}
        local allStripPaths = {}
        for _, repo in ipairs(repos) do
            git.stageAll(repo.path)
            local baseFiles = git.lsTreeFiles(repo.path, "HEAD")
            local workFiles = git.lsIndexFiles(repo.path)
            local repoStrip = detectDeletedDirs(baseFiles, workFiles)
            if #repoStrip > 0 then
                git.resetIndexPaths(repo.path, repoStrip)
            end
            for _, strip in ipairs(repoStrip) do
                allStripPaths[#allStripPaths + 1] = repo.prefix == "" and strip
                    or (repo.prefix .. "/" .. strip)
            end
            local diff = git.diffCached(repo.path, repo.prefix)
            if diff ~= "" then
                chunks[#chunks + 1] = diff
            end
        end
        table.sort(allStripPaths)
        local stripPaths = allStripPaths

        local patchContent = table.concat(chunks)
        local hasPatch = patchContent ~= ""
        local patches = yaml.sequence({})
        local patchName = "0001-" .. config.name .. ".patch"
        local patchPath = fs.join(out, patchName)

        fs.mkdirp(out)
        if hasPatch then
            local written, writeErr = fs.atomicWrite(patchPath, patchContent)
            if not written then
                error("failed to write patch " .. patchPath .. ": " .. tostring(writeErr), 0)
            end
            local digest, digestErr = sha256.file(patchPath)
            if not digest then
                error(digestErr, 0)
            end
            patches[1] = yaml.mapping({ file = patchName, sha256 = digest })
        else
            if fs.isFile(patchPath) then
                os.remove(patchPath)
            end
        end

        config.overlay.target_version = config.version
        config.overlay.target_commit = config.upstream.commit
        config.overlay.patches = patches
        config.overlay.strip_paths = yaml.sequence(stripPaths)

        local configText = schema.dump(config)
        local outConfig = fs.join(out, "pkg_config.yml")
        local written, writeErr = fs.atomicWrite(outConfig, configText)
        if not written then
            error("failed to write " .. outConfig .. ": " .. tostring(writeErr), 0)
        end
        if opts.updateConfig then
            written, writeErr = fs.atomicWrite(configPath, configText)
            if not written then
                error("failed to update " .. configPath .. ": " .. tostring(writeErr), 0)
            end
        end

        return {
            patchGenerated = hasPatch,
            patchFile = hasPatch and patchName or nil,
            patchCount = hasPatch and 1 or 0,
            stripPaths = stripPaths,
            outputDir = out,
            configFile = outConfig,
            updatedConfig = opts.updateConfig and configPath or nil,
        }
    end, function(err)
        return err
    end)

    pcall(fs.removeTree, tarDir)
    pcall(fs.removeTree, workdir)

    if not ok then
        error(result, 0)
    end
    return result
end

return generate
