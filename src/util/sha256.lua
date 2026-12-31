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

local sha256 = {}

local function parseDigest(output)
    local digest = output:match("^%s*\\?(%x+)")
    if not digest or #digest ~= 64 then
        return nil, "unexpected sha256sum output: " .. shell.trim(output)
    end
    return digest:lower()
end

function sha256.file(path)
    local ok, output = shell.capture({ "sha256sum", "--", path })
    if not ok then
        return nil, "sha256sum failed for " .. path .. ": " .. shell.trim(output)
    end
    return parseDigest(output)
end

function sha256.string(data)
    local temp = os.tmpname()
    local handle, err = io.open(temp, "wb")
    if not handle then
        return nil, err
    end
    handle:write(data)
    handle:close()
    local digest, digestErr = sha256.file(temp)
    os.remove(temp)
    return digest, digestErr
end

function sha256.verifyFile(path, expected)
    if type(expected) ~= "string" or not expected:match("^%x+$") or #expected ~= 64 then
        return nil, "invalid expected sha256 digest"
    end
    local actual, err = sha256.file(path)
    if not actual then
        return nil, err
    end
    if actual ~= expected:lower() then
        return nil, "sha256 mismatch: expected " .. expected:lower() .. ", got " .. actual
    end
    return actual
end

return sha256
