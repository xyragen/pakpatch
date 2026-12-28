-- Copyright (C) 2026 Xyragen
-- Proprietary Software
-- All Rights Reserved.
--
-- Use of this software is permitted only as authorized
-- under an applicable license agreement.
--
-- Unauthorized copying, modification, or redistribution
-- of the source code is prohibited.

local shell = {}

local function checkString(value, what)
    if type(value) ~= "string" then
        error((what or "shell argument") .. " must be a string", 2)
    end
    if value:find("\0", 1, true) then
        error((what or "shell argument") .. " contains a NUL byte", 2)
    end
    return value
end

function shell.quote(value)
    checkString(value)
    return "'" .. value:gsub("'", "'\\''") .. "'"
end

function shell.quoteArgs(args)
    local out = {}
    for i = 1, #args do
        out[#out + 1] = shell.quote(checkString(args[i], "shell argument"))
    end
    return table.concat(out, " ")
end

local function buildCommand(args, opts)
    opts = opts or {}
    local parts = {}
    if opts.cwd then
        parts[#parts + 1] = "cd " .. shell.quote(opts.cwd) .. " && "
    end
    if opts.env then
        local keys = {}
        for key in pairs(opts.env) do
            keys[#keys + 1] = key
        end
        table.sort(keys)
        parts[#parts + 1] = "env"
        for _, key in ipairs(keys) do
            if not tostring(key):match("^[A-Za-z_][A-Za-z0-9_]*$") then
                error("invalid environment variable name: " .. tostring(key), 2)
            end
            local value = opts.env[key]
            if value == nil then
                parts[#parts + 1] = " -u " .. shell.quote(key)
            else
                parts[#parts + 1] = " " .. shell.quote(key .. "=" .. tostring(value))
            end
        end
        parts[#parts + 1] = " "
    end
    parts[#parts + 1] = shell.quoteArgs(args)
    return table.concat(parts)
end

-- Runs a command with inherited stdio and returns its numeric exit code.
function shell.exec(args, opts)
    local command = buildCommand(args, opts)
    local result, reason, code = os.execute(command)
    if result == true then
        return 0
    end
    if type(result) == "number" then
        if result == 0 then
            return 0
        end
        if result >= 256 then
            return math.floor(result / 256)
        end
        return result
    end
    if reason == "exit" then
        return code or 1
    end
    if reason == "signal" then
        return 128 + (code or 0)
    end
    return 1
end

-- Runs a command and captures stdout and stderr separately.
-- Returns ok, stdout, stderr, exitCode.
function shell.captureSplit(args, opts)
    opts = opts or {}
    local command = buildCommand(args, opts)
    local stdoutPath = os.tmpname()
    local stderrPath = os.tmpname()
    local wrapper = "{ " .. command .. "; } > " .. shell.quote(stdoutPath)
        .. " 2> " .. shell.quote(stderrPath) .. "; printf '%d' \"$?\""
    local handle, err = io.popen(wrapper, "r")
    if not handle then
        os.remove(stdoutPath)
        os.remove(stderrPath)
        return false, "", err or "failed to start process", 1
    end
    local statusText = handle:read("*a") or ""
    handle:close()
    local code = tonumber(shell.trim(statusText))
    if not code then
        code = 1
    end
    local function readTemp(path)
        local file = io.open(path, "rb")
        if not file then
            return ""
        end
        local content = file:read("*a") or ""
        file:close()
        return content
    end
    local stdout = readTemp(stdoutPath)
    local stderr = readTemp(stderrPath)
    os.remove(stdoutPath)
    os.remove(stderrPath)
    return code == 0, stdout, stderr, code
end

-- Runs a command and captures stdout and stderr combined.
-- Returns ok, output, exitCode.
function shell.capture(args, opts)
    local ok, stdout, stderr, code = shell.captureSplit(args, opts)
    local combined = stdout
    if stderr ~= "" then
        if combined ~= "" and combined:sub(-1) ~= "\n" then
            combined = combined .. "\n"
        end
        combined = combined .. stderr
    end
    return ok, combined, code
end

function shell.trim(text)
    if type(text) ~= "string" then
        return ""
    end
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

function shell.exists(program)
    local ok = shell.capture({ "sh", "-c", 'command -v "$1" >/dev/null 2>&1', "sh", program })
    return ok
end

return shell
