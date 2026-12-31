-- Copyright (C) 2026 Xyragen
-- Proprietary Software
-- All Rights Reserved.
--
-- Use of this software is permitted only as authorized
-- under an applicable license agreement.
--
-- Unauthorized copying, modification, or redistribution
-- of the source code is prohibited.

local yaml = require("config.yaml")
local fs = require("util.fs")

local schema = {}

local TOP_KEYS = {
    name = true, version = true, release = true, description = true,
    upstream = true, overlay = true, build = true,
    url = true, type = true, tag = true, commit = true, submodules = true, sha256 = true,
    patches = true, strip_paths = true, target_version = true, target_commit = true,
    env = true, workdir = true, steps = true, commands = true,
    install_steps = true, install_commands = true,
}

local UPSTREAM_ALIASES = {
    url = true, type = true, tag = true, commit = true, submodules = true, sha256 = true,
}
local OVERLAY_ALIASES = { patches = true, strip_paths = true, target_version = true, target_commit = true }
local BUILD_ALIASES = { env = true, workdir = true, steps = true, commands = true, install_steps = true, install_commands = true }
local UPSTREAM_KEYS = {
    url = true, type = true, tag = true, commit = true, submodules = true, sha256 = true,
}
local OVERLAY_KEYS = { patches = true, strip_paths = true, target_version = true, target_commit = true }
local BUILD_KEYS = { env = true, workdir = true, steps = true, commands = true, install_steps = true, install_commands = true }
local PATCH_KEYS = { file = true, filename = true, sha256 = true }

local function isNull(value)
    return value == nil or value == yaml.null
end

local function present(value)
    return value ~= nil and value ~= yaml.null
end

local function fail(path, message)
    error(path .. ": " .. message, 0)
end

local function isSequenceValue(value)
    if type(value) ~= "table" or value == yaml.null then
        return false
    end
    local kind = yaml.collectionType(value)
    if kind then
        return kind == "sequence"
    end
    return yaml.isSequence(value) or next(value) == nil
end

local function isMappingValue(value)
    if type(value) ~= "table" or value == yaml.null then
        return false
    end
    local kind = yaml.collectionType(value)
    if kind then
        return kind == "mapping"
    end
    return not yaml.isSequence(value) or next(value) == nil
end

local function expectMapping(value, path)
    if not isMappingValue(value) then
        fail(path, "must be a mapping")
    end
    return value
end

local function expectSequence(value, path)
    if not isSequenceValue(value) then
        fail(path, "must be a sequence")
    end
    return value
end

local function expectString(value, path, opts)
    opts = opts or {}
    if type(value) ~= "string" then
        fail(path, "must be a string")
    end
    if opts.nonEmpty and value == "" then
        fail(path, "must not be empty")
    end
    if opts.noNul and value:find("\0", 1, true) then
        fail(path, "must not contain a NUL byte")
    end
    if opts.noWhitespace and value:find("%s") then
        fail(path, "must not contain whitespace")
    end
    return value
end

local function scalarToString(value)
    if type(value) == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            error("non-finite number is not allowed", 0)
        end
        return string.format("%.14g", value)
    end
    return tostring(value)
end

local function stringOrNumber(value, path, opts)
    opts = opts or {}
    local kind = type(value)
    if kind ~= "string" and kind ~= "number" then
        fail(path, "must be a string or number")
    end
    local text = scalarToString(value)
    if opts.nonEmpty and text == "" then
        fail(path, "must not be empty")
    end
    if opts.noWhitespace and text:find("%s") then
        fail(path, "must not contain whitespace")
    end
    if opts.noControl and text:find("%c") then
        fail(path, "must not contain control characters")
    end
    return text
end

local function checkAllowedKeys(map, allowed, path)
    local keys = {}
    for key in pairs(map) do
        if type(key) ~= "string" then
            fail(path, "keys must be strings")
        end
        keys[#keys + 1] = key
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        if not allowed[key] then
            fail(path .. "." .. key, "unknown key")
        end
    end
end

local function validateUrl(url, path)
    expectString(url, path, { nonEmpty = true, noNul = true })
    if url:find("[\r\n]") then
        fail(path, "must not contain newlines")
    end
    if url:sub(1, 1) == "-" then
        fail(path, "must not start with '-'")
    end
    if url:lower():match("^ext::") or url:find("::", 1, true) then
        fail(path, "unsupported git transport")
    end
    if url:find("%c") then
        fail(path, "must not contain control characters")
    end
end

local function validateTag(tag, path)
    if type(tag) == "number" then
        tag = tostring(tag)
    end
    expectString(tag, path, { nonEmpty = true, noNul = true })
    if tag:sub(1, 1) == "-" or tag == "@" then
        fail(path, "invalid git tag name")
    end
    if tag:find("[%s~%^%:%?%*%[\\]") or tag:find("[\r\n%c]") then
        fail(path, "invalid git tag name")
    end
    if tag:find("..", 1, true) or tag:find("//", 1, true) or tag:find("@{", 1, true) then
        fail(path, "invalid git tag name")
    end
    if tag:sub(1, 1) == "/" or tag:sub(1, 1) == "." then
        fail(path, "invalid git tag name")
    end
    if tag:sub(-1) == "/" or tag:sub(-1) == "." then
        fail(path, "invalid git tag name")
    end
    for _, part in ipairs(fs.segments(tag)) do
        if part:sub(1, 1) == "." or part:match("%.lock$") then
            fail(path, "invalid git tag name")
        end
    end
    return tag
end

local function validateCommit(commit, path)
    expectString(commit, path, { nonEmpty = true })
    if not commit:match("^%x+$") or #commit ~= 40 then
        fail(path, "must be a full 40 character hexadecimal commit hash")
    end
    return commit:lower()
end

local function validateDigest(digest, path)
    expectString(digest, path, { nonEmpty = true })
    if not digest:match("^%x+$") or #digest ~= 64 then
        fail(path, "must be a 64 character hexadecimal sha256 digest")
    end
    return digest:lower()
end

local function validateRelativePath(value, path, opts)
    opts = opts or {}
    expectString(value, path, { nonEmpty = true })
    local safe, err = fs.safeRelative(value, { allowCurrent = opts.allowCurrent })
    if not safe then
        fail(path, err)
    end
    if opts.rejectGit then
        for _, part in ipairs(fs.segments(safe)) do
            if part == ".git" then
                fail(path, "must not point into .git")
            end
        end
    end
    return safe
end

local function validateCommandList(value, path)
    expectSequence(value, path)
    local result = yaml.sequence({})
    for i = 1, #value do
        local command = value[i]
        if type(command) ~= "string" then
            fail(path .. "[" .. (i - 1) .. "]", "command must be a string")
        end
        if command == "" then
            fail(path .. "[" .. (i - 1) .. "]", "command must not be empty")
        end
        if command:find("\0", 1, true) then
            fail(path .. "[" .. (i - 1) .. "]", "command must not contain a NUL byte")
        end
        result[#result + 1] = command
    end
    return result
end

local function extractSection(raw, sectionName, aliases, allowedKeys)
    local section = raw[sectionName]
    local aliasKeys = {}
    for key in pairs(aliases) do
        if raw[key] ~= nil then
            aliasKeys[#aliasKeys + 1] = key
        end
    end
    table.sort(aliasKeys)
    if section ~= nil and #aliasKeys > 0 then
        fail(sectionName, "cannot be combined with top-level alias keys: " .. table.concat(aliasKeys, ", "))
    end
    if section ~= nil then
        if isNull(section) then
            return {}, false
        end
        expectMapping(section, sectionName)
        checkAllowedKeys(section, allowedKeys, sectionName)
        return section, false
    end
    local source = {}
    for _, key in ipairs(aliasKeys) do
        source[key] = raw[key]
    end
    if #aliasKeys > 0 then
        checkAllowedKeys(source, allowedKeys, sectionName)
    end
    return source, #aliasKeys > 0
end

local function normalizePatch(patch, index)
    local path = "overlay.patches[" .. (index - 1) .. "]"
    expectMapping(patch, path)
    checkAllowedKeys(patch, PATCH_KEYS, path)
    if present(patch.file) and present(patch.filename) then
        fail(path, "specify either file or filename, not both")
    end
    local fileValue = present(patch.file) and patch.file or patch.filename
    if not present(fileValue) then
        fail(path .. ".file", "is required")
    end
    local file = validateRelativePath(fileValue, path .. ".file", { rejectGit = true })
    if not file:match("%.patch$") then
        fail(path .. ".file", "must end with .patch")
    end
    if not present(patch.sha256) then
        fail(path .. ".sha256", "is required")
    end
    local digest = validateDigest(patch.sha256, path .. ".sha256")
    return yaml.mapping({ file = file, sha256 = digest })
end

local function normalizeUpstream(raw)
    expectMapping(raw, "upstream")
    checkAllowedKeys(raw, UPSTREAM_KEYS, "upstream")
    if not present(raw.url) then
        fail("upstream.url", "is required")
    end
    validateUrl(raw.url, "upstream.url")
    local url = raw.url

    local kind = "git"
    if present(raw.type) then
        kind = expectString(raw.type, "upstream.type", { nonEmpty = true })
        if kind ~= "git" and kind ~= "archive" then
            fail("upstream.type", "only 'git' and 'archive' are supported")
        end
    end

    local digest = nil
    if present(raw.sha256) then
        digest = validateDigest(raw.sha256, "upstream.sha256")
    end

    if kind == "archive" then
        if not digest then
            fail("upstream.sha256", "is required when upstream.type is archive")
        end
        if url:match("^[%a][%w+.-]*://") then
            local scheme = url:match("^(%a[%w+.-]*)://"):lower()
            if scheme ~= "http" and scheme ~= "https" and scheme ~= "file" then
                fail("upstream.url", "unsupported archive URL scheme: " .. scheme)
            end
        end
    elseif digest then
        fail("upstream.sha256", "is only supported when upstream.type is archive")
    end

    local tag = nil
    if present(raw.tag) then
        if kind == "archive" then
            fail("upstream.tag", "is not supported when upstream.type is archive")
        end
        tag = validateTag(raw.tag, "upstream.tag")
    end

    if not present(raw.commit) then
        fail("upstream.commit", "is required")
    end
    local commit = validateCommit(raw.commit, "upstream.commit")

    local submodules = false
    if present(raw.submodules) then
        if type(raw.submodules) ~= "boolean" then
            fail("upstream.submodules", "must be a boolean")
        end
        if kind == "archive" and raw.submodules then
            fail("upstream.submodules", "is not supported when upstream.type is archive")
        end
        submodules = raw.submodules
    end

    return yaml.mapping({
        url = url,
        type = kind,
        tag = tag,
        commit = commit,
        submodules = submodules,
        sha256 = digest,
    })
end

local function normalizeOverlay(raw, mode, version, commit)
    expectMapping(raw, "overlay")
    checkAllowedKeys(raw, OVERLAY_KEYS, "overlay")

    local targetVersion = nil
    if present(raw.target_version) then
        targetVersion = stringOrNumber(raw.target_version, "overlay.target_version", {
            nonEmpty = true, noWhitespace = true, noControl = true,
        })
    elseif mode == "locked" then
        fail("overlay.target_version", "is required")
    end

    local targetCommit = nil
    if present(raw.target_commit) then
        targetCommit = validateCommit(raw.target_commit, "overlay.target_commit")
    elseif mode == "locked" then
        fail("overlay.target_commit", "is required")
    end

    if mode == "locked" then
        if targetVersion ~= version then
            fail("overlay.target_version", "does not match package version: got "
                .. targetVersion .. ", expected " .. version)
        end
        if targetCommit ~= commit then
            fail("overlay.target_commit", "does not match upstream commit: got "
                .. targetCommit .. ", expected " .. commit)
        end
    end

    local patches = yaml.sequence({})
    local seenPatches = {}
    if present(raw.patches) then
        expectSequence(raw.patches, "overlay.patches")
        for i = 1, #raw.patches do
            local patch = normalizePatch(raw.patches[i], i)
            if seenPatches[patch.file] then
                fail("overlay.patches", "duplicate patch file: " .. patch.file)
            end
            seenPatches[patch.file] = true
            patches[#patches + 1] = patch
        end
    end

    local stripPaths = yaml.sequence({})
    local seenStrip = {}
    if present(raw.strip_paths) then
        expectSequence(raw.strip_paths, "overlay.strip_paths")
        for i = 1, #raw.strip_paths do
            local strip = validateRelativePath(raw.strip_paths[i], "overlay.strip_paths[" .. (i - 1) .. "]", {
                rejectGit = true,
            })
            if seenStrip[strip] then
                fail("overlay.strip_paths", "duplicate strip path: " .. strip)
            end
            seenStrip[strip] = true
            stripPaths[#stripPaths + 1] = strip
        end
    end

    local overlay = yaml.mapping({
        patches = patches,
        strip_paths = stripPaths,
    })
    if targetVersion then
        overlay.target_version = targetVersion
    end
    if targetCommit then
        overlay.target_commit = targetCommit
    end
    return overlay
end

local function normalizeEnv(raw)
    expectMapping(raw, "build.env")
    local env = yaml.mapping({})
    local keys = {}
    for key in pairs(raw) do
        keys[#keys + 1] = key
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, key in ipairs(keys) do
        if type(key) ~= "string" or not key:match("^[A-Za-z_][A-Za-z0-9_]*$") then
            fail("build.env", "invalid environment variable name: " .. tostring(key))
        end
        local value = raw[key]
        if not present(value) then
            fail("build.env." .. key, "must be a string, number, or boolean")
        end
        local kind = type(value)
        if kind ~= "string" and kind ~= "number" and kind ~= "boolean" then
            fail("build.env." .. key, "must be a string, number, or boolean")
        end
        local text = scalarToString(value)
        if text:find("\0", 1, true) or text:find("[\r\n]") then
            fail("build.env." .. key, "must not contain NUL or newline characters")
        end
        env[key] = text
    end
    return env
end

local function normalizeBuild(raw)
    expectMapping(raw, "build")
    checkAllowedKeys(raw, BUILD_KEYS, "build")

    if present(raw.steps) and present(raw.commands) then
        fail("build", "specify either steps or commands, not both")
    end
    if present(raw.install_steps) and present(raw.install_commands) then
        fail("build", "specify either install_steps or install_commands, not both")
    end

    local env = yaml.mapping({})
    if present(raw.env) then
        env = normalizeEnv(raw.env)
    end

    local workdir = "."
    if present(raw.workdir) then
        workdir = validateRelativePath(raw.workdir, "build.workdir", {
            allowCurrent = true,
            rejectGit = true,
        })
    end

    local steps = yaml.sequence({})
    local rawSteps = present(raw.steps) and raw.steps or raw.commands
    if present(rawSteps) then
        steps = validateCommandList(rawSteps, "build.steps")
    end

    local installSteps = yaml.sequence({})
    local rawInstall = present(raw.install_steps) and raw.install_steps or raw.install_commands
    if present(rawInstall) then
        installSteps = validateCommandList(rawInstall, "build.install_steps")
    end

    return yaml.mapping({
        env = env,
        workdir = workdir,
        steps = steps,
        install_steps = installSteps,
    })
end

function schema.normalize(raw, opts)
    opts = opts or {}
    local mode = opts.mode or "generate"
    if mode ~= "generate" and mode ~= "locked" then
        error("invalid validation mode: " .. tostring(mode), 2)
    end
    if type(raw) ~= "table" or yaml.isSequence(raw) or yaml.isNull(raw) then
        fail("pkg_config", "root must be a mapping")
    end
    if next(raw) == nil then
        fail("pkg_config", "configuration is empty")
    end
    checkAllowedKeys(raw, TOP_KEYS, "pkg_config")

    if not present(raw.name) then
        fail("name", "is required")
    end
    expectString(raw.name, "name", { nonEmpty = true, noNul = true })
    if not raw.name:match("^[A-Za-z0-9][A-Za-z0-9._+-]*$") then
        fail("name", "must contain only letters, digits, '.', '_', '+', or '-' and start alphanumeric")
    end

    if not present(raw.version) then
        fail("version", "is required")
    end
    local version = stringOrNumber(raw.version, "version", {
        nonEmpty = true, noWhitespace = true, noControl = true,
    })

    local release = "1"
    if present(raw.release) then
        release = stringOrNumber(raw.release, "release", {
            nonEmpty = true, noWhitespace = true, noControl = true,
        })
    end

    local description = ""
    if present(raw.description) then
        description = expectString(raw.description, "description", { noNul = true })
    end

    if raw.upstream == nil and not (raw.url ~= nil or raw.type ~= nil or raw.tag ~= nil
        or raw.commit ~= nil or raw.submodules ~= nil) then
        fail("upstream", "is required")
    end
    local rawUpstream = extractSection(raw, "upstream", UPSTREAM_ALIASES, UPSTREAM_KEYS)
    local upstream = normalizeUpstream(rawUpstream)

    local rawOverlay = extractSection(raw, "overlay", OVERLAY_ALIASES, OVERLAY_KEYS)
    local overlay = normalizeOverlay(rawOverlay, mode, version, upstream.commit)

    local rawBuild = extractSection(raw, "build", BUILD_ALIASES, BUILD_KEYS)
    local build = normalizeBuild(rawBuild)

    return yaml.mapping({
        name = raw.name,
        version = version,
        release = release,
        description = description,
        upstream = upstream,
        overlay = overlay,
        build = build,
    })
end

function schema.loadFile(path, opts)
    local content, readErr = fs.readFile(path)
    if not content then
        error("failed to read config " .. path .. ": " .. tostring(readErr), 0)
    end
    local ok, parsed = pcall(yaml.parse, content)
    if not ok then
        error(path .. ": " .. tostring(parsed), 0)
    end
    local okNorm, config = pcall(schema.normalize, parsed, opts)
    if not okNorm then
        error(path .. ": " .. tostring(config), 0)
    end
    return config
end

function schema.toYaml(config)
    local upstream = yaml.mapping({
        url = config.upstream.url,
        type = config.upstream.type,
        commit = config.upstream.commit,
        submodules = config.upstream.submodules,
    })
    if config.upstream.tag then
        upstream.tag = config.upstream.tag
    end
    if config.upstream.sha256 then
        upstream.sha256 = config.upstream.sha256
    end

    local overlay = yaml.mapping({})
    if config.overlay.target_version then
        overlay.target_version = config.overlay.target_version
    end
    if config.overlay.target_commit then
        overlay.target_commit = config.overlay.target_commit
    end
    local patches = yaml.sequence({})
    for _, patch in ipairs(config.overlay.patches or {}) do
        patches[#patches + 1] = yaml.mapping({ file = patch.file, sha256 = patch.sha256 })
    end
    overlay.patches = patches
    local stripPaths = yaml.sequence({})
    for _, strip in ipairs(config.overlay.strip_paths or {}) do
        stripPaths[#stripPaths + 1] = strip
    end
    overlay.strip_paths = stripPaths

    local env = yaml.mapping({})
    for key, value in pairs(config.build.env or {}) do
        env[key] = value
    end

    local steps = yaml.sequence({})
    for _, step in ipairs(config.build.steps or {}) do
        steps[#steps + 1] = step
    end
    local installSteps = yaml.sequence({})
    for _, step in ipairs(config.build.install_steps or {}) do
        installSteps[#installSteps + 1] = step
    end

    local build = yaml.mapping({
        env = env,
        workdir = config.build.workdir or ".",
        steps = steps,
        install_steps = installSteps,
    })

    return yaml.mapping({
        name = config.name,
        version = config.version,
        release = config.release or "1",
        description = config.description or "",
        upstream = upstream,
        overlay = overlay,
        build = build,
    })
end

function schema.dump(config)
    return yaml.emit(schema.toYaml(config))
end

return schema
