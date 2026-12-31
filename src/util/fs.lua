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

local fs = {}

local PROTECTED_REMOVAL_PATHS = {
    ["/"] = true,
    ["/tmp"] = true,
    ["/var/tmp"] = true,
    ["/dev/shm"] = true,
    ["/home"] = true,
    ["/root"] = true,
    ["/usr"] = true,
    ["/var"] = true,
    ["/etc"] = true,
    ["/boot"] = true,
    ["/dev"] = true,
    ["/proc"] = true,
    ["/sys"] = true,
    ["/run"] = true,
    ["/opt"] = true,
}

local function checkPath(path, what)
    if type(path) ~= "string" or path == "" then
        error((what or "path") .. " must be a non-empty string", 2)
    end
    if path:find("\0", 1, true) then
        error((what or "path") .. " contains a NUL byte", 2)
    end
    return path
end

local function stripTrailingNewlines(text)
    return (text:gsub("[\r\n]+$", ""))
end

function fs.basename(path)
    checkPath(path)
    local result = path:match("([^/]+)/*$")
    return result or path
end

function fs.dirname(path)
    checkPath(path)
    local dir = path:match("^(.*)/[^/]*$")
    if not dir then
        return "."
    end
    if dir == "" then
        return "/"
    end
    return dir
end

function fs.join(...)
    local args = { ... }
    local result = ""
    for i = 1, #args do
        local part = args[i]
        if part ~= "" then
            if result == "" then
                result = part
            elseif result:sub(-1) == "/" then
                result = result .. part
            else
                result = result .. "/" .. part
            end
        end
    end
    return result
end

function fs.isAbsolute(path)
    return type(path) == "string" and path:sub(1, 1) == "/"
end

function fs.segments(path)
    local parts = {}
    for part in path:gmatch("[^/]+") do
        parts[#parts + 1] = part
    end
    return parts
end

-- Lexically collapses repeated slashes, '.' segments, and resolves '..'.
function fs.normalize(path)
    checkPath(path)
    local absolute = path:sub(1, 1) == "/"
    local parts = {}
    for part in path:gmatch("[^/]+") do
        if part == "." then
            -- skip
        elseif part == ".." then
            if #parts > 0 and parts[#parts] ~= ".." then
                table.remove(parts)
            elseif not absolute then
                parts[#parts + 1] = ".."
            end
        else
            parts[#parts + 1] = part
        end
    end
    local result = table.concat(parts, "/")
    if absolute then
        return "/" .. result
    end
    if result == "" then
        return "."
    end
    return result
end

function fs.realpath(path)
    checkPath(path)
    local ok, output = shell.capture({ "realpath", "-m", "--", path })
    if not ok then
        return nil, shell.trim(output)
    end
    local result = stripTrailingNewlines(output)
    if result == "" then
        return nil, "realpath returned an empty path"
    end
    return result
end

function fs.getCwd()
    local ok, output = shell.capture({ "pwd", "-P" })
    if not ok then
        error("failed to determine current directory: " .. shell.trim(output), 2)
    end
    return stripTrailingNewlines(output)
end

function fs.kind(path)
    checkPath(path)
    if shell.capture({ "test", "-L", path }) then
        return "link"
    end
    if shell.capture({ "test", "-d", path }) then
        return "dir"
    end
    if shell.capture({ "test", "-f", path }) then
        return "file"
    end
    if shell.capture({ "test", "-e", path }) then
        return "other"
    end
    return nil
end

function fs.exists(path)
    return fs.kind(path) ~= nil
end

function fs.isDir(path)
    return fs.kind(path) == "dir"
end

function fs.isFile(path)
    return fs.kind(path) == "file"
end

function fs.mkdirp(path)
    checkPath(path)
    local ok, output = shell.capture({ "mkdir", "-p", "--", path })
    if not ok then
        error("failed to create directory " .. path .. ": " .. shell.trim(output), 2)
    end
end

function fs.readFile(path)
    checkPath(path)
    local handle, err = io.open(path, "rb")
    if not handle then
        return nil, err
    end
    local content = handle:read("*a")
    handle:close()
    return content
end

function fs.writeFile(path, content)
    checkPath(path)
    if type(content) ~= "string" then
        error("file content must be a string", 2)
    end
    local handle, err = io.open(path, "wb")
    if not handle then
        return nil, err
    end
    local ok, writeErr = handle:write(content)
    if not ok then
        handle:close()
        return nil, writeErr
    end
    local closeOk, closeErr = handle:close()
    if not closeOk then
        return nil, closeErr
    end
    return true
end

function fs.atomicWrite(path, content)
    checkPath(path)
    local temp = path .. ".packagepatch.tmp"
    local ok, err = fs.writeFile(temp, content)
    if not ok then
        return nil, err
    end
    local renamed, renameErr = os.rename(temp, path)
    if not renamed then
        os.remove(temp)
        return nil, renameErr or "failed to rename temporary file"
    end
    return true
end

-- Parses NUL separated output from find.
function fs.splitNul(text)
    local items = {}
    local start = 1
    while true do
        local pos = text:find("\0", start, true)
        if not pos then
            if start <= #text then
                items[#items + 1] = text:sub(start)
            end
            break
        end
        if pos > start then
            items[#items + 1] = text:sub(start, pos - 1)
        end
        start = pos + 1
    end
    return items
end

function fs.listDir(path)
    checkPath(path)
    local ok, output, code = shell.capture({ "find", path, "-mindepth", "1", "-maxdepth", "1", "-print0" })
    if not ok then
        error("failed to list directory " .. path .. " (exit " .. tostring(code) .. "): " .. shell.trim(output), 2)
    end
    local entries = {}
    local prefix = path
    if prefix:sub(-1) ~= "/" then
        prefix = prefix .. "/"
    end
    for _, entry in ipairs(fs.splitNul(output)) do
        if entry:sub(1, #prefix) == prefix then
            entries[#entries + 1] = entry:sub(#prefix + 1)
        else
            entries[#entries + 1] = entry
        end
    end
    table.sort(entries)
    return entries
end

function fs.isEmptyDir(path)
    local kind = fs.kind(path)
    if kind ~= "dir" then
        return false
    end
    return #fs.listDir(path) == 0
end

function fs.tempDir(prefix)
    local template = "/tmp/packagepatch.XXXXXX"
    if prefix then
        template = "/tmp/" .. prefix:gsub("[^A-Za-z0-9._-]", "_") .. ".XXXXXX"
    end
    local tmpdir = os.getenv("TMPDIR")
    if tmpdir and tmpdir ~= "" then
        if tmpdir:sub(1, 1) ~= "/" then
            tmpdir = fs.join(fs.getCwd(), tmpdir)
        end
        template = tmpdir:gsub("/+$", "") .. "/" .. fs.basename(template)
    end
    local ok, output = shell.capture({ "mktemp", "-d", template })
    local created = shell.trim(output)
    if not ok or created == "" then
        error("failed to create temporary directory: " .. shell.trim(output), 2)
    end
    return created
end

function fs.isWithin(root, path)
    checkPath(root, "root path")
    checkPath(path, "target path")
    if path == root then
        return true
    end
    local prefix = root
    if prefix:sub(-1) ~= "/" then
        prefix = prefix .. "/"
    end
    return path:sub(1, #prefix) == prefix
end

-- Validates a relative path from config or manifests. Returns cleaned path or nil, error.
function fs.safeRelative(rel, opts)
    opts = opts or {}
    if type(rel) ~= "string" or rel == "" then
        return nil, "must be a non-empty string"
    end
    if rel:find("\0", 1, true) then
        return nil, "contains a NUL byte"
    end
    if rel:find("\\", 1, true) then
        return nil, "must use POSIX '/' separators"
    end
    if opts.allowCurrent and rel == "." then
        return "."
    end
    if rel:sub(1, 1) == "/" then
        return nil, "must be relative"
    end
    if rel:sub(-1) == "/" then
        return nil, "must not end with '/'"
    end
    if rel:find("//", 1, true) then
        return nil, "must not contain empty path segments"
    end
    for _, part in ipairs(fs.segments(rel)) do
        if part == ".." then
            return nil, "must not contain '..' path traversal segments"
        end
        if part == "." then
            return nil, "must not contain '.' segments"
        end
    end
    return rel
end

-- Resolves a relative path inside root and rejects symlink escapes.
-- opts.mustExist defaults to true; opts.allowRoot defaults to false.
function fs.resolveWithin(root, rel, opts)
    opts = opts or {}
    local safe, err = fs.safeRelative(rel, { allowCurrent = opts.allowCurrent })
    if not safe then
        return nil, err
    end
    local rootReal, rootErr = fs.realpath(root)
    if not rootReal then
        return nil, "cannot resolve root " .. root .. ": " .. tostring(rootErr)
    end
    local candidate = safe == "." and rootReal or fs.join(rootReal, safe)
    local mustExist = opts.mustExist
    if mustExist == nil then
        mustExist = true
    end
    if safe == "." then
        if not opts.allowRoot then
            return nil, "path must not point to the root directory itself"
        end
        if mustExist and not fs.isDir(rootReal) then
            return nil, "root is not a directory: " .. tostring(root)
        end
        return rootReal, rootReal
    end
    if mustExist then
        if not fs.exists(candidate) then
            return nil, "path does not exist: " .. rel
        end
        local targetReal, targetErr = fs.realpath(candidate)
        if not targetReal then
            return nil, "cannot resolve " .. candidate .. ": " .. tostring(targetErr)
        end
        if not fs.exists(targetReal) then
            return nil, "path does not exist: " .. rel
        end
        if not fs.isWithin(rootReal, targetReal) then
            return nil, "path escapes root directory: " .. rel
        end
        if not opts.allowRoot and targetReal == rootReal then
            return nil, "path must not point to the root directory itself"
        end
        return targetReal, rootReal
    end
    local parent = fs.dirname(candidate)
    local parentReal, parentErr = fs.realpath(parent)
    if not parentReal then
        return nil, "cannot resolve parent of " .. candidate .. ": " .. tostring(parentErr)
    end
    local normalized = fs.normalize(parentReal .. "/" .. (safe == "." and "" or fs.basename(safe)))
    if not fs.isWithin(rootReal, normalized) then
        return nil, "path escapes root directory: " .. rel
    end
    if not opts.allowRoot and normalized == rootReal then
        return nil, "path must not point to the root directory itself"
    end
    return normalized, rootReal
end

-- Resolves and validates a path supplied on the command line.
-- Rejects '..' segments and resolves relative paths against the current directory.
function fs.resolveCliPath(raw, label, opts)
    opts = opts or {}
    if type(raw) ~= "string" or raw == "" then
        return nil, (label or "path") .. " must be a non-empty path"
    end
    if raw:find("\0", 1, true) then
        return nil, (label or "path") .. " contains a NUL byte"
    end
    if raw:find("[\r\n]") then
        return nil, (label or "path") .. " contains a newline character"
    end
    for _, part in ipairs(fs.segments(raw)) do
        if part == ".." then
            return nil, (label or "path") .. " must not contain '..' path traversal segments"
        end
    end
    local candidate = raw
    if raw:sub(1, 1) ~= "/" then
        candidate = fs.join(fs.getCwd(), raw)
    end
    local normalized = fs.normalize(candidate)
    if opts.rejectRoot and normalized == "/" then
        return nil, (label or "path") .. " must not be the filesystem root"
    end
    local real, err = fs.realpath(normalized)
    if not real then
        return nil, "cannot resolve " .. (label or "path") .. ": " .. tostring(err)
    end
    if opts.rejectRoot and real == "/" then
        return nil, (label or "path") .. " must not be the filesystem root"
    end
    return real
end

-- Removes a path tree. Requires an absolute, non-root path and verifies containment
-- when opts.within is provided.
function fs.removeTree(path, opts)
    opts = opts or {}
    checkPath(path, "removal path")
    if path:sub(1, 1) ~= "/" then
        error("refusing to remove non-absolute path: " .. path, 2)
    end
    local normalized = fs.normalize(path)
    if PROTECTED_REMOVAL_PATHS[normalized] then
        error("refusing to remove protected path: " .. normalized, 2)
    end
    if #fs.segments(normalized) < 2 then
        error("refusing to remove shallow path: " .. normalized, 2)
    end
    if opts.within then
        local rootReal = fs.realpath(opts.within)
        if not rootReal then
            error("cannot verify removal root: " .. tostring(opts.within), 2)
        end
        local parentReal = fs.realpath(fs.dirname(normalized))
        if not parentReal then
            error("cannot verify removal parent for: " .. normalized, 2)
        end
        local safeTarget = fs.normalize(fs.join(parentReal, fs.basename(normalized)))
        if not fs.isWithin(rootReal, safeTarget) or safeTarget == rootReal then
            error("refusing to remove path outside " .. rootReal .. ": " .. normalized, 2)
        end
    end
    local ok, output = shell.capture({ "rm", "-rf", "--", normalized })
    if not ok then
        error("failed to remove " .. normalized .. ": " .. shell.trim(output), 2)
    end
end

return fs
