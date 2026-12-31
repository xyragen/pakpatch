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

local archive = {}

function archive.fetch(workdir, url, expectedSha)
    local tempDir = fs.tempDir("packagepatch-archive")
    local downloadPath = fs.join(tempDir, "archive")
    local ok, result = xpcall(function()
        local lower = url:lower()
        local captureOk, output
        if lower:match("^https?://") or lower:match("^file://") then
            captureOk, output = shell.capture({
                "curl", "--fail", "--silent", "--show-error",
                "--location", "--retry", "3", "--retry-delay", "2",
                "--output", downloadPath, url,
            })
        else
            captureOk, output = shell.capture({ "cp", "--", url, downloadPath })
        end
        if not captureOk then
            error("failed to download upstream archive " .. url .. ": "
                .. shell.trim(output), 0)
        end
        if expectedSha then
            local actual, verifyErr = sha256.verifyFile(downloadPath, expectedSha)
            if not actual then
                error("upstream archive checksum mismatch for " .. url .. ": "
                    .. tostring(verifyErr), 0)
            end
        end
        captureOk, output = shell.capture({
            "tar", "--no-same-owner", "--strip-components=1",
            "-xf", downloadPath, "-C", workdir,
        })
        if not captureOk then
            error("failed to extract upstream archive " .. url .. ": "
                .. shell.trim(output), 0)
        end
        if fs.isEmptyDir(workdir) then
            error("upstream archive is empty or has no top-level directory: " .. url, 0)
        end
        return true
    end, function(err)
        return err
    end)
    pcall(fs.removeTree, tempDir)
    if not ok then
        error(result, 0)
    end
end

return archive
