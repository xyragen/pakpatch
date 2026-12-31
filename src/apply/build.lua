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
local resolver = require("deps.resolver")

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

-- Find the "category/name" identifier for a package by its config path or name.
local function findPackageId(packages, configPath, packageName)
	if configPath then
		local canonical = fs.realpath(configPath)
		for id, info in pairs(packages) do
			if info.configFile then
				local candidate = fs.realpath(info.configFile)
				if candidate and canonical and candidate == canonical then
					return id
				end
			end
		end
	end
	if packageName then
		for _, id in ipairs((function()
			local keys = {}
			for key in pairs(packages) do keys[#keys + 1] = key end
			table.sort(keys)
			return keys
		end)()) do
			if packages[id].name == packageName then
				return id
			end
		end
	end
	return nil
end

-- Build a single package from the prepared workspace.
-- opts.config: config path (passed through to apply.prepare)
-- opts.workdir: explicit workdir (passed through to apply.prepare)
-- opts.repoDir: package repository root; when set, build dependencies first
-- opts.keep: keep workspace on failure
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

		-- Build repository dependencies first, in dependency order.
		if opts.repoDir then
			local repoDir, repoErr = fs.realpath(opts.repoDir)
			if not repoDir or not fs.isDir(repoDir) then
				error("repoDir is not a directory: " .. tostring(repoErr or opts.repoDir), 0)
			end
			local deps, packages = resolver.load(repoDir)
			local packageId = findPackageId(packages, result.configPath, config.name)
			if packageId then
				io.stderr:write(string.format("[packagepatch] resolving dependencies for %s\n", packageId))
				local order = resolver.resolve(deps, packages, packageId)
				for _, depId in ipairs(order) do
					if depId ~= packageId then
						local depInfo = packages[depId]
						if depInfo.configFile then
							io.stderr:write(string.format("[packagepatch] building dependency: %s\n", depId))
							build.run({
								config = depInfo.configFile,
								keep = opts.keep,
							})
							io.stderr:write(string.format("[packagepatch] dependency built: %s\n", depId))
						else
							io.stderr:write(string.format("[packagepatch] warning: dependency %s has no pkg_config.yml, skipping\n", depId))
						end
					end
				end
			end
		end

		runCommands("step", config.build.steps or {}, buildRoot, config.build.env or {})
		if not opts.skipInstall then
			runCommands("install step", config.build.install_steps or {}, buildRoot, config.build.env or {})
		end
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
