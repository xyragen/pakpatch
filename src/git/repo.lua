-- Copyright (C) 2026 Xyragen
-- Proprietary Software
-- All Rights Reserved.
--
-- Use of this software is permitted only as authorized
-- under an applicable license agreement.
--
-- Unauthorized copying, modification, or redistribution
-- of the source code is prohibited.

local shell = require("util.shell")
local fs = require("util.fs")

local git = {}

local BASE_ENV = {
    LC_ALL = "C",
    LANG = "C",
    TZ = "UTC",
    GIT_TERMINAL_PROMPT = "0",
    GIT_CONFIG_NOSYSTEM = "1",
    GIT_CONFIG_GLOBAL = "/dev/null",
    GIT_ALLOW_PROTOCOL = "https:http:git:ssh:file",
}

local DIFF_CONFIGS = {
    "core.autocrlf=false",
    "core.safecrlf=false",
    "core.fileMode=true",
    "diff.algorithm=myers",
    "diff.noprefix=false",
    "diff.mnemonicPrefix=false",
    "diff.renames=false",
}

local function buildEnv(extra)
    local env = {}
    for key, value in pairs(BASE_ENV) do
        env[key] = value
    end
    if extra then
        for key, value in pairs(extra) do
            env[key] = value
        end
    end
    return env
end

local function buildGitArgs(workdir, args, opts)
    opts = opts or {}
    local command = { "git" }
    if workdir then
        command[#command + 1] = "-C"
        command[#command + 1] = workdir
    end
    if opts.configs then
        for _, config in ipairs(opts.configs) do
            command[#command + 1] = "-c"
            command[#command + 1] = config
        end
    end
    for _, arg in ipairs(args) do
        command[#command + 1] = arg
    end
    return command
end

function git.run(workdir, args, opts)
    opts = opts or {}
    return shell.capture(buildGitArgs(workdir, args, opts), { env = buildEnv(opts.env) })
end

local function runSplit(workdir, args, opts)
    opts = opts or {}
    return shell.captureSplit(buildGitArgs(workdir, args, opts), { env = buildEnv(opts.env) })
end

function git.must(workdir, args, opts, action)
    local ok, output, code = git.run(workdir, args, opts)
    if not ok then
        local detail = shell.trim(output)
        if detail == "" then
            detail = "git exited with status " .. tostring(code)
        end
        error((action or "git command") .. " failed: " .. detail, 0)
    end
    return output
end

function git.resolveUrl(url, baseDir)
    if url:match("^%a[%w+.-]*://") or url:sub(1, 1) == "/" then
        return url
    end
    if url:match("^[^/]+@[^/:]+:") then
        return url
    end
    local joined = fs.join(baseDir, url)
    local resolved, err = fs.realpath(joined)
    if not resolved then
        error("cannot resolve local upstream URL " .. url .. ": " .. tostring(err), 0)
    end
    return resolved
end

local function resolveTag(workdir, tag)
    local ok, output = git.run(workdir, { "rev-parse", "--verify", "refs/tags/" .. tag .. "^{commit}" })
    if not ok then
        return nil
    end
    return shell.trim(output):lower()
end

local function hasCommit(workdir, commit)
    return git.run(workdir, { "cat-file", "-e", commit .. "^{commit}" })
end

function git.fetchUpstream(workdir, url, commit, tag)
    git.must(nil, { "init", "-q", "--template=", workdir }, {
        configs = { "init.defaultBranch=main" },
    }, "git init")
    git.must(workdir, { "remote", "add", "origin", url }, nil, "git remote add origin")

    local shallowCommit = false
    if tag then
        git.run(workdir, { "fetch", "--depth", "1", "--no-tags", "origin", "refs/tags/" .. tag .. ":refs/tags/" .. tag })
    end
    local fetched = git.run(workdir, { "fetch", "--depth", "1", "--no-tags", "origin", commit })
    if fetched and hasCommit(workdir, commit) then
        shallowCommit = true
    end
    if tag and not resolveTag(workdir, tag) then
        shallowCommit = false
    end

    if not shallowCommit or not hasCommit(workdir, commit) then
        local fullOk, fullOut = git.run(workdir, { "fetch", "--tags", "--force", "origin" })
        if not hasCommit(workdir, commit) then
            local directOk, directOut = git.run(workdir, { "fetch", "origin", commit })
            if not hasCommit(workdir, commit) then
                local detail = shell.trim(directOut)
                if detail == "" then
                    detail = shell.trim(fullOut)
                end
                error("failed to fetch upstream commit " .. commit .. " from " .. url .. ": " .. detail, 0)
            end
        end
    end

    if tag and not resolveTag(workdir, tag) then
        git.run(workdir, { "fetch", "origin", "refs/tags/" .. tag .. ":refs/tags/" .. tag })
    end

    git.must(workdir, { "checkout", "-q", "--detach", "--force", commit }, nil,
        "git checkout " .. commit)

    local head = shell.trim(git.must(workdir, { "rev-parse", "HEAD" }, nil, "git rev-parse HEAD")):lower()
    if head ~= commit then
        error("upstream commit mismatch: expected " .. commit .. ", checked out " .. head, 0)
    end

    if tag then
        local tagCommit = resolveTag(workdir, tag)
        if not tagCommit then
            error("upstream tag '" .. tag .. "' does not exist", 0)
        end
        if tagCommit ~= commit then
            error("upstream tag '" .. tag .. "' resolves to commit " .. tagCommit
                .. ", but pkg_config.yml pins commit " .. commit, 0)
        end
    end

    return head
end

function git.isLocalUrl(url)
    return url:sub(1, 1) == "/" or url:lower():match("^file://") ~= nil
end

function git.updateSubmodules(workdir, opts)
    opts = opts or {}
    local configs = { "init.templateDir=" }
    if opts.allowFileProtocol then
        configs[#configs + 1] = "protocol.file.allow=always"
    end
    local ok, output = git.run(workdir, {
        "submodule", "update", "--init", "--recursive",
    }, {
        configs = configs,
    })
    if not ok then
        error("git submodule update failed: " .. shell.trim(output), 0)
    end
end

function git.lsTreeFiles(workdir, commit)
    local ok, stdout, stderr, code = runSplit(workdir, {
        "ls-tree", "-r", "-z", "--name-only", commit,
    })
    if not ok then
        local detail = shell.trim(stderr ~= "" and stderr or stdout)
        if detail == "" then
            detail = "git exited with status " .. tostring(code)
        end
        error("git ls-tree failed: " .. detail, 0)
    end
    return fs.splitNul(stdout)
end

function git.lsIndexFiles(workdir)
    local ok, stdout, stderr, code = runSplit(workdir, { "ls-files", "-z" })
    if not ok then
        local detail = shell.trim(stderr ~= "" and stderr or stdout)
        if detail == "" then
            detail = "git exited with status " .. tostring(code)
        end
        error("git ls-files failed: " .. detail, 0)
    end
    return fs.splitNul(stdout)
end

function git.stageAll(workdir)
    git.must(workdir, { "add", "-A", "-f", "--", "." }, {
        configs = { "core.autocrlf=false", "core.safecrlf=false", "core.fileMode=true" },
    }, "git add")
end

function git.resetIndexPaths(workdir, paths)
    if #paths == 0 then
        return
    end
    local args = { "reset", "-q", "HEAD", "--" }
    for _, path in ipairs(paths) do
        args[#args + 1] = ":(literal)" .. path
    end
    git.must(workdir, args, nil, "git reset")
end

function git.diffCached(workdir, prefix)
    local srcPrefix = "a/"
    local dstPrefix = "b/"
    if prefix and prefix ~= "" then
        srcPrefix = "a/" .. prefix .. "/"
        dstPrefix = "b/" .. prefix .. "/"
    end
    local ok, stdout, stderr, code = runSplit(workdir, {
        "diff", "--cached", "--binary", "--full-index", "--no-renames",
        "--no-ext-diff", "--no-textconv", "--no-color",
        "--diff-algorithm=myers",
        "--src-prefix=" .. srcPrefix, "--dst-prefix=" .. dstPrefix,
    }, { configs = DIFF_CONFIGS })
    if not ok then
        local detail = shell.trim(stderr ~= "" and stderr or stdout)
        if detail == "" then
            detail = "git exited with status " .. tostring(code)
        end
        error("git diff failed: " .. detail, 0)
    end
    return stdout
end

function git.lsTreeSubmodules(workdir)
    local ok, stdout, stderr, code = runSplit(workdir, {
        "ls-tree", "-r", "-z", "HEAD",
    })
    if not ok then
        local detail = shell.trim(stderr ~= "" and stderr or stdout)
        if detail == "" then
            detail = "git exited with status " .. tostring(code)
        end
        error("git ls-tree failed: " .. detail, 0)
    end
    local result = {}
    for _, entry in ipairs(fs.splitNul(stdout)) do
        local path = entry:match("^160000%s+commit%s+%x+\t(.*)$")
        if path then
            result[#result + 1] = path
        end
    end
    table.sort(result)
    return result
end

function git.collectSubmodules(workdir)
    local result = {}
    local seen = {}
    local function walk(repoDir, prefix)
        for _, rel in ipairs(git.lsTreeSubmodules(repoDir)) do
            local full = prefix == "" and rel or (prefix .. "/" .. rel)
            if not seen[full] then
                seen[full] = true
                result[#result + 1] = full
                walk(fs.join(repoDir, rel), full)
            end
        end
    end
    walk(workdir, "")
    table.sort(result)
    return result
end

function git.applyPatch(workdir, patchPath)
    return git.run(workdir, {
        "apply", "--whitespace=nowarn", "--binary", "--", patchPath,
    })
end

return git
