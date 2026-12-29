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
local yaml = require("config.yaml")

local resolver = {}

local function loadDepsFile(depPath)
	local content, err = fs.readFile(depPath)
	if not content then
		return nil, "failed to read dependencies file " .. depPath .. ": " .. tostring(err)
	end
	local ok, parsed = pcall(yaml.parse, content)
	if not ok then
		return nil, "failed to parse " .. depPath .. ": " .. tostring(parsed)
	end
	if parsed == nil then
		return {}
	end
	return parsed
end

-- Discover packages in a repository checkout. Packages are keyed by
-- "category/name", the identifier used in dependencies.yml files.
local function discoverPackages(repoDir)
	local packages = {}
	local categories = fs.listDir(repoDir)
	for _, category in ipairs(categories) do
		local catPath = fs.join(repoDir, category)
		if fs.isDir(catPath) then
			local entries = fs.listDir(catPath)
			for _, name in ipairs(entries) do
				local pkgPath = fs.join(catPath, name)
				if fs.isDir(pkgPath) then
					local depFile = fs.join(pkgPath, "dependencies.yml")
					local configFile = fs.join(pkgPath, "pkg_config.yml")
					if fs.isFile(depFile) or fs.isFile(configFile) then
						local id = category .. "/" .. name
						packages[id] = {
							id = id,
							category = category,
							name = name,
							path = pkgPath,
							depFile = fs.isFile(depFile) and depFile or nil,
							configFile = fs.isFile(configFile) and configFile or nil,
						}
					end
				end
			end
		end
	end
	return packages
end

-- Load the repository package set and every dependencies.yml file.
-- Returns (deps, packages) keyed by "category/name".
function resolver.load(repoDir)
	local packages = discoverPackages(repoDir)
	local deps = {}
	for id, pkgInfo in pairs(packages) do
		local depsTable = { all = {} }
		if pkgInfo.depFile then
			local data, loadErr = loadDepsFile(pkgInfo.depFile)
			if not data then
				error("failed to load dependencies for " .. id .. ": " .. tostring(loadErr), 0)
			end
			if type(data) ~= "table" then
				error("invalid dependencies file for " .. id .. ": " .. pkgInfo.depFile, 0)
			end
			for _, key in ipairs({ "build_dependencies", "runtime_dependencies" }) do
				local list = data[key]
				if list ~= nil then
					if type(list) ~= "table" then
						error(pkgInfo.depFile .. ": " .. key .. " must be a sequence", 0)
					end
					for _, dep in ipairs(list) do
						if type(dep) == "string" then
							depsTable.all[dep] = true
						end
					end
				end
			end
		end
		deps[id] = depsTable
	end
	return deps, packages
end

local function sortedKeys(map)
	local keys = {}
	for key in pairs(map) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	return keys
end

local function resolveVisit(deps, packages, id, state, order)
	if state[id] == "done" then
		return
	end
	if state[id] == "visiting" then
		error("circular dependency detected: " .. id, 0)
	end
	state[id] = "visiting"
	local entry = deps[id]
	if entry then
		local names = {}
		for dep in pairs(entry.all) do
			-- Dependencies outside this repository (base system packages)
			-- cannot be built here and are skipped.
			if packages[dep] then
				names[#names + 1] = dep
			end
		end
		table.sort(names)
		for _, dep in ipairs(names) do
			resolveVisit(deps, packages, dep, state, order)
		end
	end
	state[id] = "done"
	order[#order + 1] = id
end

-- Resolve the build order for one package. Returns a list of
-- "category/name" identifiers with dependencies before the package itself.
function resolver.resolve(deps, packages, packageId)
	if not packages[packageId] then
		error("unknown package: " .. tostring(packageId), 0)
	end
	local state = {}
	local order = {}
	resolveVisit(deps, packages, packageId, state, order)
	return order
end

-- Resolve the build order for every package in the repository.
function resolver.resolveAll(deps, packages)
	local state = {}
	local order = {}
	for _, id in ipairs(sortedKeys(packages)) do
		resolveVisit(deps, packages, id, state, order)
	end
	return order
end

return resolver
