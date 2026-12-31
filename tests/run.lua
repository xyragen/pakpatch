-- Copyright (C) 2026 Xyragen
-- Proprietary Software
-- All Rights Reserved.
--
-- Use of this software is permitted only as authorized
-- under an applicable license agreement.
--
-- Unauthorized copying, modification, or redistribution
-- of the source code is prohibited.

local scriptPath = arg and arg[0] or "tests/run.lua"
local scriptDir = scriptPath:match("^(.*)/[^/]+$") or "."
local ROOT = scriptDir .. "/.."
package.path = ROOT .. "/src/?.lua;" .. ROOT .. "/src/?/init.lua;" .. package.path

local fs = require("util.fs")
local shell = require("util.shell")
local sha256 = require("util.sha256")
local yaml = require("config.yaml")
local schema = require("config.schema")

ROOT = assert(fs.realpath(ROOT))
local INTERPRETER = os.getenv("LUA") or (arg and arg[-1]) or "lua"
local CLI = fs.join(ROOT, "bin/packagepatch")

local GIT_ENV = {
    GIT_CONFIG_GLOBAL = "/dev/null",
    GIT_CONFIG_NOSYSTEM = "1",
    LC_ALL = "C",
    LANG = "C",
    TZ = "UTC",
}

local tests = {}
local tempRoots = {}

local function newTemp(name)
    local base = fs.tempDir("packagepatch-test")
    tempRoots[#tempRoots + 1] = base
    local path = fs.join(base, name)
    fs.mkdirp(path)
    return base, path
end

local function write(path, content)
    fs.mkdirp(fs.dirname(path))
    assert(fs.writeFile(path, content))
end

local function git(dir, args)
    local command = { "git" }
    if dir then
        command[#command + 1] = "-C"
        command[#command + 1] = dir
    end
    for _, item in ipairs(args) do
        command[#command + 1] = item
    end
    local ok, output, code = shell.capture(command, { env = GIT_ENV })
    if not ok then
        error("git failed (" .. tostring(code) .. "): " .. table.concat(args, " ") .. "\n" .. output, 0)
    end
    return output
end

local function initRepo(dir, files, opts)
    opts = opts or {}
    fs.mkdirp(dir)
    git(nil, { "init", "-q", "--template=", dir })
    for path, content in pairs(files or {}) do
        write(fs.join(dir, path), content)
    end
    for _, path in ipairs(opts.executables or {}) do
        local ok, output = shell.capture({ "chmod", "+x", fs.join(dir, path) })
        assert(ok, output)
    end
    for _, link in ipairs(opts.symlinks or {}) do
        fs.mkdirp(fs.dirname(fs.join(dir, link.path)))
        local ok, output = shell.capture({ "ln", "-s", link.target, fs.join(dir, link.path) })
        assert(ok, output)
    end
    git(dir, { "add", "-A" })
    if opts.commit ~= false then
        git(dir, {
            "-c", "user.name=Test", "-c", "user.email=test@example.com",
            "commit", "-q", "-m", opts.message or "initial",
        })
    end
    return shell.trim(git(dir, { "rev-parse", "HEAD" })):lower()
end

local function copyTree(src, dst)
    local ok, output = shell.capture({ "cp", "-a", src, dst })
    assert(ok, output)
end

local function runCli(args, opts)
    opts = opts or {}
    local command = { INTERPRETER, CLI }
    for _, item in ipairs(args) do
        command[#command + 1] = item
    end
    return shell.capture(command, { cwd = opts.cwd, env = opts.env })
end

local function assertTrue(value, message)
    if not value then
        error(message or "expected condition to be true", 0)
    end
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error((message or "values differ") .. "\nexpected: " .. tostring(expected)
            .. "\nactual: " .. tostring(actual), 0)
    end
end

local function assertContains(text, needle, message)
    if not tostring(text):find(needle, 1, true) then
        error((message or "text does not contain expected value") .. "\nneedle: " .. needle
            .. "\ntext:\n" .. tostring(text), 0)
    end
end

local function assertNotContains(text, needle, message)
    if tostring(text):find(needle, 1, true) then
        error((message or "text unexpectedly contains value") .. "\nneedle: " .. needle, 0)
    end
end

local function test(name, fn)
    tests[#tests + 1] = { name = name, fn = fn }
end

local function baseConfig(commit, extra)
    return table.concat({
        "name: demo",
        "version: 1.0.0",
        "release: 1",
        "description: demo package",
        "upstream:",
        "  url: " .. (extra.url or "/tmp/replace"),
        "  type: git",
        "  commit: " .. commit,
        "  submodules: false",
        extra.overlay or "",
        extra.build or "",
        "",
    }, "\n")
end

local function makeSimpleCase(caseName, opts)
    opts = opts or {}
    local base, caseDir = newTemp(caseName)
    local upstream = fs.join(caseDir, "upstream")
    local work = fs.join(caseDir, "work")
    local commit = initRepo(upstream, opts.files or { ["a.txt"] = "hello\n" })
    copyTree(upstream, work)
    return base, caseDir, upstream, work, commit
end

test("yaml parsing and emission", function()
    local text = table.concat({
        "# leading comment",
        "name: \"demo # not a comment\"",
        "single: 'it''s fine'",
        "numbers:",
        "  - 1",
        "  - 2",
        "  - true",
        "  - null",
        "  - 1.2.3",
        "items:",
        "  - one",
        "  - key: value",
        "    nested: [a, b, {x: 1}]",
        "sameIndent:",
        "- alpha",
        "- beta",
        "block: |-",
        "  line one",
        "  line two",
        "folded: >",
        "  hello",
        "  world",
        "flow: {a: 1, b: \"two\"}",
        "",
    }, "\n")
    local doc = yaml.parse(text)
    assertEqual(doc.name, "demo # not a comment")
    assertEqual(doc.single, "it's fine")
    assertEqual(doc.numbers[1], 1)
    assertEqual(doc.numbers[3], true)
    assertTrue(yaml.isNull(doc.numbers[4]), "null scalar should use null sentinel")
    assertEqual(doc.numbers[5], "1.2.3")
    assertEqual(doc.items[1], "one")
    assertEqual(doc.items[2].key, "value")
    assertEqual(doc.items[2].nested[3].x, 1)
    assertEqual(doc.sameIndent[2], "beta")
    assertEqual(doc.block, "line one\nline two")
    assertEqual(doc.folded, "hello world\n")
    assertEqual(doc.flow.a, 1)
    assertEqual(doc.flow.b, "two")

    local emitted = yaml.emit(doc)
    local round = yaml.parse(emitted)
    assertEqual(yaml.emit(round), emitted, "emit/parse should round trip")

    local blockHash = yaml.parse("a: |\n  # hash\n  x\n")
    assertEqual(blockHash.a, "# hash\nx\n")
    local exponentDoc = yaml.parse(yaml.emit({ s = "1.2e3" }))
    assertEqual(type(exponentDoc.s), "string")
    assertEqual(exponentDoc.s, "1.2e3")

    local ok = pcall(yaml.parse, "a: 1\na: 2\n")
    assertTrue(not ok, "duplicate keys should be rejected")
    ok = pcall(yaml.parse, "a: &anchor value\n")
    assertTrue(not ok, "anchors should be rejected")
    ok = pcall(yaml.parse, "a: [1, 2\n")
    assertTrue(not ok, "unterminated flow sequence should be rejected")
    ok = pcall(yaml.parse, "a: 1\n...\nb: 2\n")
    assertTrue(not ok, "content after document end should be rejected")
end)

test("schema validation and round trip", function()
    local commit = string.rep("a", 40)
    local raw = yaml.parse(table.concat({
        "name: demo",
        "version: 1.0.0",
        "release: 2",
        "description: demo",
        "url: /tmp/upstream",
        "type: git",
        "tag: v1.0.0",
        "commit: " .. commit,
        "submodules: true",
        "patches:",
        "  - filename: 0001-demo.patch",
        "    sha256: " .. string.rep("b", 64),
        "strip_paths: [old]",
        "target_version: 1.0.0",
        "target_commit: " .. commit,
        "env:",
        "  FLAG: yes",
        "workdir: .",
        "commands:",
        "  - make",
        "install_steps:",
        "  - make install",
        "",
    }, "\n"))
    local config = schema.normalize(raw, { mode = "locked" })
    assertEqual(config.upstream.tag, "v1.0.0")
    assertEqual(config.upstream.submodules, true)
    assertEqual(config.overlay.patches[1].file, "0001-demo.patch")
    assertEqual(config.build.steps[1], "make")
    assertEqual(config.build.env.FLAG, "yes")
    local dumped = schema.dump(config)
    local config2 = schema.normalize(yaml.parse(dumped), { mode = "locked" })
    assertEqual(schema.dump(config2), dumped)

    local function mustFail(text, pattern)
        local ok, err = pcall(function()
            schema.normalize(yaml.parse(text), { mode = "locked" })
        end)
        assertTrue(not ok, "config should fail validation")
        if pattern then
            assertContains(err, pattern)
        end
    end
    mustFail(baseConfig(commit, { url = "/tmp/u" }) .. "unknown_field: yes\n", "unknown key")
    mustFail(baseConfig(commit, {
        url = "/tmp/u",
        overlay = "overlay:\n  target_version: 2.0.0\n  target_commit: " .. commit .. "\n",
    }), "target_version")
    mustFail(baseConfig(commit, {
        url = "/tmp/u",
        overlay = "overlay:\n  target_version: 1.0.0\n  target_commit: " .. commit
            .. "\n  strip_paths: ['../escape']\n",
    }), "..")
    mustFail(baseConfig(commit, {
        url = "/tmp/u",
        overlay = "overlay:\n  target_version: 1.0.0\n  target_commit: " .. commit
            .. "\n  strip_paths: ['.git']\n",
    }), ".git")
    mustFail(baseConfig(commit, {
        url = "/tmp/u",
        overlay = "overlay:\n  target_version: 1.0.0\n  target_commit: " .. commit
            .. "\n  strip_paths: [sub/.git]\n",
    }), ".git")
    mustFail(baseConfig(commit, {
        url = "/tmp/u",
        overlay = "overlay:\n  target_version: 1.0.0\n  target_commit: " .. commit
            .. "\n  patches:\n    - file: ../escape.patch\n      sha256: "
            .. string.rep("c", 64) .. "\n",
    }), "..")
    mustFail(baseConfig(commit, {
        url = "/tmp/u",
        overlay = "overlay:\n  target_version: 1.0.0\n  target_commit: " .. commit .. "\n",
        build = "build:\n  env:\n    'BAD KEY': x\n",
    }), "environment variable")
end)

test("end to end generate apply build", function()
    local base, caseDir = newTemp("e2e")
    local upstream = fs.join(caseDir, "upstream")
    local work = fs.join(caseDir, "work")
    local commit = initRepo(upstream, {
        ["src/a.txt"] = "hello\n",
        ["keep.txt"] = "keep\n",
        ["single.txt"] = "bye\n",
        ["olddir/x.txt"] = "old\n",
        ["olddir/sub/y.txt"] = "old2\n",
        ["blob.bin"] = "bin\0data\n",
        [".gitignore"] = "ignored.tmp\n",
    }, { executables = { "src/a.txt" } })
    copyTree(upstream, work)
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, {
        url = upstream,
        overlay = "",
        build = table.concat({
            "build:",
            "  env:",
            "    DEMO_VAR: works",
            "  workdir: .",
            "  steps:",
            "    - test \"$DEMO_VAR\" = works",
            "    - test -f src/new.txt",
            "    - printf 'step1\\n' > build.log",
            "  install_steps:",
            "    - test \"$DEMO_VAR\" = works",
            "    - printf 'install1\\n' >> build.log",
        }, "\n"),
    }))

    write(fs.join(work, "src/a.txt"), "hello world\n")
    write(fs.join(work, "src/new.txt"), "new\n")
    write(fs.join(work, "blob.bin"), "\0changed\n")
    write(fs.join(work, "ignored.tmp"), "ignored but included\n")
    local ok, rmOut = shell.capture({ "rm", "-f", fs.join(work, "single.txt") })
    assert(ok, rmOut)
    ok, rmOut = shell.capture({ "rm", "-rf", fs.join(work, "olddir") })
    assert(ok, rmOut)
    ok, rmOut = shell.capture({ "chmod", "+x", fs.join(work, "keep.txt") })
    assert(ok, rmOut)

    local out = fs.join(caseDir, "out")
    local okGen, outGen, codeGen = runCli({
        "generate", "--root", work, "--out", out, "--update-config",
    })
    assertTrue(okGen, "generate failed: " .. outGen)
    assertEqual(codeGen, 0)

    local patchPath = fs.join(out, "0001-demo.patch")
    local patch = assert(fs.readFile(patchPath), "patch should exist")
    assertContains(patch, "GIT binary patch")
    assertContains(patch, "diff --git a/src/new.txt b/src/new.txt")
    assertContains(patch, "diff --git a/single.txt b/single.txt")
    assertContains(patch, "diff --git a/ignored.tmp b/ignored.tmp")
    assertContains(patch, "old mode 100644")
    assertContains(patch, "new mode 100755")
    assertNotContains(patch, "olddir/", "deleted directory should not bloat patch")

    local outConfigText = assert(fs.readFile(fs.join(out, "pkg_config.yml")))
    local outConfig = schema.normalize(yaml.parse(outConfigText), { mode = "locked" })
    assertEqual(outConfig.overlay.target_version, "1.0.0")
    assertEqual(outConfig.overlay.target_commit, commit)
    assertEqual(outConfig.overlay.patches[1].file, "0001-demo.patch")
    assertEqual(outConfig.overlay.strip_paths[1], "olddir")
    local digest = assert(sha256.file(patchPath))
    assertEqual(outConfig.overlay.patches[1].sha256, digest)
    assertEqual(assert(fs.readFile(fs.join(work, "pkg_config.yml"))), outConfigText)

    local out2 = fs.join(caseDir, "out2")
    local okGen2, outGen2 = runCli({ "generate", "--root", work, "--out", out2 })
    assertTrue(okGen2, "second generate failed: " .. outGen2)
    assertEqual(assert(fs.readFile(fs.join(out2, "0001-demo.patch"))), patch,
        "patch generation must be deterministic")
    assertEqual(assert(fs.readFile(fs.join(out2, "pkg_config.yml"))), outConfigText,
        "config generation must be deterministic")

    local applyDir = fs.join(caseDir, "applyout")
    local okApply, outApply = runCli({ "apply", "--config", fs.join(out, "pkg_config.yml"), "--workdir", applyDir })
    assertTrue(okApply, "apply failed: " .. outApply)
    assertContains(outApply, "workspace: " .. applyDir)
    assertTrue(not fs.exists(fs.join(applyDir, ".agent")), "isolated workspace must not inherit git templates")
    assertEqual(assert(fs.readFile(fs.join(applyDir, "src/a.txt"))), "hello world\n")
    assertEqual(assert(fs.readFile(fs.join(applyDir, "src/new.txt"))), "new\n")
    assertEqual(assert(fs.readFile(fs.join(applyDir, "blob.bin"))), "\0changed\n")
    assertEqual(assert(fs.readFile(fs.join(applyDir, "ignored.tmp"))), "ignored but included\n")
    assertTrue(not fs.exists(fs.join(applyDir, "single.txt")), "deleted file should be absent")
    assertTrue(not fs.exists(fs.join(applyDir, "olddir")), "strip_paths directory should be absent")
    assertTrue(shell.capture({ "test", "-x", fs.join(applyDir, "keep.txt") }), "mode change should apply")
    assertTrue(shell.capture({ "test", "-x", fs.join(applyDir, "src/a.txt") }), "existing mode should persist")

    local buildDir = fs.join(caseDir, "buildout")
    local okBuild, outBuild = runCli({
        "build", "--config", fs.join(out, "pkg_config.yml"), "--workdir", buildDir,
    })
    assertTrue(okBuild, "build failed: " .. outBuild)
    assertContains(outBuild, "step 1")
    assertContains(outBuild, "install step 2")
    assertEqual(assert(fs.readFile(fs.join(buildDir, "build.log"))), "step1\ninstall1\n")
    assertEqual(assert(fs.readFile(fs.join(buildDir, "src/new.txt"))), "new\n")
end)

test("no changes produces no patch", function()
    local base, caseDir = newTemp("nochange")
    local upstream = fs.join(caseDir, "upstream")
    local work = fs.join(caseDir, "work")
    local commit = initRepo(upstream, { ["a.txt"] = "hello\n" })
    copyTree(upstream, work)
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, { url = "../upstream" }))
    local out = fs.join(caseDir, "out")
    local ok, output, code = runCli({ "generate", "--root", work, "--out", out })
    assertTrue(ok, "generate failed: " .. output)
    assertEqual(code, 0)
    assertContains(output, "no changes")
    assertTrue(not fs.exists(fs.join(out, "0001-demo.patch")), "no patch file should be created")
    local config = schema.normalize(yaml.parse(assert(fs.readFile(fs.join(out, "pkg_config.yml")))), { mode = "locked" })
    assertEqual(#config.overlay.patches, 0)
    assertEqual(#config.overlay.strip_paths, 0)
    local applyDir = fs.join(caseDir, "applyout")
    local okApply, outApply = runCli({ "apply", "--config", fs.join(out, "pkg_config.yml"), "--workdir", applyDir })
    assertTrue(okApply, "apply failed: " .. outApply)
    assertEqual(assert(fs.readFile(fs.join(applyDir, "a.txt"))), "hello\n")
end)

test("custom config and output inside source tree", function()
    local base, caseDir = newTemp("customout")
    local upstream = fs.join(caseDir, "upstream")
    local work = fs.join(caseDir, "work")
    local commit = initRepo(upstream, { ["a.txt"] = "hello\n" })
    copyTree(upstream, work)
    local configPath = fs.join(work, "custom-config.yml")
    write(configPath, baseConfig(commit, { url = "../upstream" }))
    write(fs.join(work, "a.txt"), "changed\n")

    local out = fs.join(work, "generated-output")
    local ok, output = runCli({
        "export",
        "--root", ".",
        "--config", "custom-config.yml",
        "--out", "generated-output",
        "--update-config",
    }, { cwd = work })
    assertTrue(ok, "export with custom config failed: " .. output)
    local patchPath = fs.join(out, "0001-demo.patch")
    local patch = assert(fs.readFile(patchPath), "patch should exist inside source tree")
    assertContains(patch, "diff --git a/a.txt b/a.txt")
    assertNotContains(patch, "custom-config.yml")
    assertNotContains(patch, "generated-output")
    assertNotContains(patch, "pkg_config.yml")
    local updatedSource = assert(fs.readFile(configPath))
    assertContains(updatedSource, "target_commit: " .. commit)

    write(fs.join(work, "a.txt"), "hello\n")
    ok, output = runCli({
        "generate",
        "--root", ".",
        "--config", "custom-config.yml",
        "--out", "generated-output",
    }, { cwd = work })
    assertTrue(ok, "regenerate with no changes failed: " .. output)
    assertContains(output, "no changes")
    assertTrue(not fs.exists(patchPath), "stale patch should be removed when changes disappear")
    local config = schema.normalize(yaml.parse(assert(fs.readFile(fs.join(out, "pkg_config.yml")))),
        { mode = "locked" })
    assertEqual(#config.overlay.patches, 0)
end)

test("deleted directory only produces strip manifest", function()
    local base, caseDir = newTemp("onlystrip")
    local upstream = fs.join(caseDir, "upstream")
    local work = fs.join(caseDir, "work")
    local commit = initRepo(upstream, {
        ["keep.txt"] = "keep\n",
        ["drop/a.txt"] = "a\n",
        ["drop/sub/b.txt"] = "b\n",
    })
    copyTree(upstream, work)
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, { url = upstream }))
    local ok, output = shell.capture({ "rm", "-rf", fs.join(work, "drop") })
    assert(ok, output)
    local out = fs.join(caseDir, "out")
    ok, output = runCli({ "generate", "--root", work, "--out", out })
    assertTrue(ok, "generate failed: " .. output)
    assertTrue(not fs.exists(fs.join(out, "0001-demo.patch")), "only deletions should not create a patch")
    local config = schema.normalize(yaml.parse(assert(fs.readFile(fs.join(out, "pkg_config.yml")))), { mode = "locked" })
    assertEqual(#config.overlay.patches, 0)
    assertEqual(#config.overlay.strip_paths, 1)
    assertEqual(config.overlay.strip_paths[1], "drop")
    local applyDir = fs.join(caseDir, "applyout")
    local okApply, outApply = runCli({ "apply", "--config", fs.join(out, "pkg_config.yml"), "--workdir", applyDir })
    assertTrue(okApply, "apply failed: " .. outApply)
    assertTrue(not fs.exists(fs.join(applyDir, "drop")), "strip directory should be removed")
end)

test("version commit and tag parity checks", function()
    local base, caseDir = newTemp("parity")
    local upstream = fs.join(caseDir, "upstream")
    local work = fs.join(caseDir, "work")
    local commit = initRepo(upstream, { ["a.txt"] = "one\n" })
    git(upstream, { "-c", "user.email=t@e", "-c", "user.name=T", "tag", "-a", "v1.0.0", "-m", "release" })
    copyTree(upstream, work)
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, { url = upstream }))
    local out = fs.join(caseDir, "out")
    local ok, output = runCli({ "generate", "--root", work, "--out", out })
    assertTrue(ok, "generate failed: " .. output)

    local configPath = fs.join(out, "pkg_config.yml")
    local original = assert(fs.readFile(configPath))

    local replaced = original:gsub("target_version: 1%.0%.0", "target_version: 9.9.9")
    write(configPath, replaced)
    local okApply, outApply = runCli({ "apply", "--config", configPath, "--workdir", fs.join(caseDir, "a1") })
    assertTrue(not okApply, "version mismatch should fail")
    assertContains(outApply, "target_version")

    replaced = original:gsub("target_commit: " .. commit, "target_commit: " .. string.rep("f", 40))
    write(configPath, replaced)
    okApply, outApply = runCli({ "apply", "--config", configPath, "--workdir", fs.join(caseDir, "a2") })
    assertTrue(not okApply, "target commit mismatch should fail")
    assertContains(outApply, "target_commit")

    write(configPath, original)
    write(fs.join(upstream, "a.txt"), "two\n")
    git(upstream, { "add", "-A" })
    git(upstream, {
        "-c", "user.name=Test", "-c", "user.email=test@example.com",
        "commit", "-q", "-m", "second",
    })
    local commit2 = shell.trim(git(upstream, { "rev-parse", "HEAD" })):lower()
    local badTagConfig = baseConfig(commit2, {
        url = upstream,
        overlay = table.concat({
            "overlay:",
            "  target_version: 1.0.0",
            "  target_commit: " .. commit2,
            "  patches: []",
            "  strip_paths: []",
        }, "\n"),
    }):gsub("  type: git\n", "  type: git\n  tag: v1.0.0\n")
    local badTagPath = fs.join(caseDir, "badTag.yml")
    write(badTagPath, badTagConfig)
    okApply, outApply = runCli({ "apply", "--config", badTagPath, "--workdir", fs.join(caseDir, "a3") })
    assertTrue(not okApply, "tag pointing at a different commit should fail")
    assertContains(outApply, "resolves to commit")

    local goodTagConfig = baseConfig(commit, {
        url = upstream,
        overlay = table.concat({
            "overlay:",
            "  target_version: 1.0.0",
            "  target_commit: " .. commit,
            "  patches: []",
            "  strip_paths: []",
        }, "\n"),
    }):gsub("  type: git\n", "  type: git\n  tag: v1.0.0\n")
    local goodTagPath = fs.join(caseDir, "goodTag.yml")
    write(goodTagPath, goodTagConfig)
    okApply, outApply = runCli({ "apply", "--config", goodTagPath, "--workdir", fs.join(caseDir, "a4") })
    assertTrue(okApply, "matching annotated tag should succeed: " .. outApply)
    assertEqual(assert(fs.readFile(fs.join(caseDir, "a4", "a.txt"))), "one\n")
end)

test("tampered patch checksum is rejected", function()
    local base, caseDir, upstream, work, commit = makeSimpleCase("tamper")
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, { url = upstream }))
    write(fs.join(work, "a.txt"), "changed\n")
    local out = fs.join(caseDir, "out")
    local ok, output = runCli({ "generate", "--root", work, "--out", out })
    assertTrue(ok, "generate failed: " .. output)
    local patchPath = fs.join(out, "0001-demo.patch")
    write(patchPath, assert(fs.readFile(patchPath)) .. "\ntampered\n")
    local target = fs.join(caseDir, "applyout")
    local okApply, outApply = runCli({ "apply", "--config", fs.join(out, "pkg_config.yml"), "--workdir", target })
    assertTrue(not okApply, "tampered patch should fail")
    assertContains(outApply, "sha256 mismatch")
    assertTrue(not fs.exists(target), "workspace must not be left behind after rejection")
end)

test("failed patch application cleans workspace", function()
    local base, caseDir, upstream, work, commit = makeSimpleCase("patchfail")
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, { url = upstream }))
    write(fs.join(work, "a.txt"), "changed\n")
    local out = fs.join(caseDir, "out")
    local ok, output = runCli({ "generate", "--root", work, "--out", out })
    assertTrue(ok, "generate failed: " .. output)
    local patchPath = fs.join(out, "0001-demo.patch")
    local badPatch = assert(fs.readFile(patchPath)):gsub("%-hello\n", "-goodbye\n", 1)
    write(patchPath, badPatch)
    local newDigest = assert(sha256.file(patchPath))
    local configPath = fs.join(out, "pkg_config.yml")
    local configText = assert(fs.readFile(configPath))
    local config = schema.normalize(yaml.parse(configText), { mode = "locked" })
    local oldDigest = config.overlay.patches[1].sha256
    write(configPath, configText:gsub(oldDigest, newDigest))
    local target = fs.join(caseDir, "applyout")
    local okApply, outApply = runCli({ "apply", "--config", configPath, "--workdir", target })
    assertTrue(not okApply, "corrupt patch should fail; output=" .. outApply .. "\npatch=" .. badPatch)
    assertContains(outApply, "failed to apply patch")
    assertTrue(not fs.exists(target), "half-patched workspace must be removed")
end)

test("path traversal and symlink strip protection", function()
    local base, caseDir, upstream, work, commit = makeSimpleCase("traversal")
    local nested = fs.join(caseDir, "nested")
    fs.mkdirp(nested)
    write(fs.join(nested, "pkg_config.yml"), baseConfig(commit, { url = upstream }))
    local ok, output = runCli({ "generate", "--root", nested, "--out", "../escape" })
    assertTrue(not ok, "generate --out with '..' should fail")
    assertContains(output, "--out must not contain '..'")
    ok, output = runCli({ "generate", "--root", nested, "--out", fs.join(caseDir, ".git", "out") })
    assertTrue(not ok, "generate --out inside .git should fail")
    assertContains(output, ".git")
    ok, output = runCli({ "apply", "--config", "../missing.yml" })
    assertTrue(not ok, "apply --config with '..' should fail")
    assertContains(output, "--config must not contain '..'")

    local outsideDir = fs.join(caseDir, "outside")
    local outsideFile = fs.join(outsideDir, "precious.txt")
    write(outsideFile, "do not delete\n")

    local linkUpstream = fs.join(caseDir, "link-upstream")
    local linkCommit = initRepo(linkUpstream, { ["keep.txt"] = "keep\n" })
    local okLink, linkOut = shell.capture({
        "ln", "-s", outsideDir, fs.join(linkUpstream, "linkdir"),
    })
    assert(okLink, linkOut)
    git(linkUpstream, { "add", "-A" })
    git(linkUpstream, {
        "-c", "user.name=Test", "-c", "user.email=test@example.com",
        "commit", "-q", "-m", "add symlink",
    })
    linkCommit = shell.trim(git(linkUpstream, { "rev-parse", "HEAD" })):lower()

    local linkConfig = baseConfig(linkCommit, {
        url = linkUpstream,
        overlay = table.concat({
            "overlay:",
            "  target_version: 1.0.0",
            "  target_commit: " .. linkCommit,
            "  patches: []",
            "  strip_paths: [linkdir]",
        }, "\n"),
    })
    local linkConfigPath = fs.join(caseDir, "link.yml")
    write(linkConfigPath, linkConfig)
    local target = fs.join(caseDir, "link-apply")
    local okApply, outApply = runCli({ "apply", "--config", linkConfigPath, "--workdir", target })
    assertTrue(not okApply, "strip_paths through escaping symlink should fail")
    assertContains(outApply, "escapes root")
    assertTrue(fs.exists(outsideFile), "outside file must remain intact")
    assertEqual(assert(fs.readFile(outsideFile)), "do not delete\n")

    local badStrip = fs.join(caseDir, "bad-strip.yml")
    write(badStrip, baseConfig(commit, {
        url = upstream,
        overlay = table.concat({
            "overlay:",
            "  target_version: 1.0.0",
            "  target_commit: " .. commit,
            "  patches: []",
            "  strip_paths: ['../outside']",
        }, "\n"),
    }))
    local okBad, outBad = runCli({ "apply", "--config", badStrip, "--workdir", fs.join(caseDir, "bad-apply") })
    assertTrue(not okBad, "strip_paths traversal should fail")
    assertContains(outBad, "..")
end)

test("build workdir env install order and exit code", function()
    local base, caseDir = newTemp("build")
    local upstream = fs.join(caseDir, "upstream")
    local work = fs.join(caseDir, "work")
    local commit = initRepo(upstream, {
        ["sub/marker.txt"] = "x\n",
        ["a.txt"] = "hello\n",
    })
    copyTree(upstream, work)
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, {
        url = upstream,
        overlay = table.concat({
            "overlay:",
            "  target_version: 1.0.0",
            "  target_commit: " .. commit,
            "  patches: []",
            "  strip_paths: []",
        }, "\n"),
        build = table.concat({
            "build:",
            "  env:",
            "    BUILD_FLAG: enabled",
            "    BUILD_QUOTE: \"a b 'c'\"",
            "  workdir: sub",
            "  steps:",
            "    - test -f marker.txt",
            "    - test \"$BUILD_FLAG\" = enabled",
            "    - test \"$BUILD_QUOTE\" = \"a b 'c'\"",
            "    - printf 'one\\n' > step.txt",
            "  install_steps:",
            "    - printf 'two\\n' >> step.txt",
        }, "\n"),
    }))
    local configPath = fs.join(work, "pkg_config.yml")
    local target = fs.join(caseDir, "built")
    local ok, output = runCli({ "build", "--config", configPath, "--workdir", target })
    assertTrue(ok, "build failed: " .. output)
    assertEqual(assert(fs.readFile(fs.join(target, "sub/step.txt"))), "one\ntwo\n")

    local failTarget = fs.join(caseDir, "failed")
    local marker = fs.join(caseDir, "should-not-exist")
    write(configPath, baseConfig(commit, {
        url = upstream,
        overlay = table.concat({
            "overlay:",
            "  target_version: 1.0.0",
            "  target_commit: " .. commit,
            "  patches: []",
            "  strip_paths: []",
        }, "\n"),
        build = table.concat({
            "build:",
            "  steps:",
            "    - exit 7",
            "    - touch " .. marker,
        }, "\n"),
    }))
    local okFail, outFail, codeFail = runCli({ "build", "--config", configPath, "--workdir", failTarget })
    assertTrue(not okFail, "failing build should fail")
    assertEqual(codeFail, 7, "build step exit code should propagate")
    assertContains(outFail, "exit code 7")
    assertTrue(not fs.exists(failTarget), "failed build workspace should be cleaned")
    assertTrue(not fs.exists(marker), "later steps must not run after failure")

    write(configPath, baseConfig(commit, {
        url = upstream,
        overlay = table.concat({
            "overlay:",
            "  target_version: 1.0.0",
            "  target_commit: " .. commit,
            "  patches: []",
            "  strip_paths: []",
        }, "\n"),
        build = "build:\n  steps:\n    - exit 9\n",
    }))
    local keepTarget = fs.join(caseDir, "failed-kept")
    local okKeep, outKeep, codeKeep = runCli({
        "build", "--config", configPath, "--workdir", keepTarget, "--keep",
    })
    assertTrue(not okKeep, "failing kept build should fail")
    assertEqual(codeKeep, 9, "kept build step exit code should propagate")
    assertContains(outKeep, "workspace kept at " .. keepTarget)
    assertTrue(fs.isDir(keepTarget), "failed build workspace should be retained with --keep")
end)

test("submodule checkout", function()
    local base, caseDir = newTemp("submodule")
    local sub = fs.join(caseDir, "sub")
    local main = fs.join(caseDir, "main")
    initRepo(sub, { ["s.txt"] = "subfile\n" })
    initRepo(main, { ["m.txt"] = "mainfile\n" })
    git(main, {
        "-c", "protocol.file.allow=always",
        "submodule", "add", sub, "deps/sub",
    })
    git(main, {
        "-c", "user.name=Test", "-c", "user.email=test@example.com",
        "commit", "-q", "-m", "add submodule",
    })
    local commit = shell.trim(git(main, { "rev-parse", "HEAD" })):lower()
    local pkg = fs.join(caseDir, "pkg")
    local config = baseConfig(commit, {
        url = main,
        overlay = table.concat({
            "overlay:",
            "  target_version: 1.0.0",
            "  target_commit: " .. commit,
            "  patches: []",
            "  strip_paths: []",
        }, "\n"),
        build = table.concat({
            "build:",
            "  steps:",
            "    - test -f deps/sub/s.txt",
        }, "\n"),
    }):gsub("  submodules: false", "  submodules: true")
    write(fs.join(pkg, "pkg_config.yml"), config)
    local built = fs.join(caseDir, "built")
    local ok, output = runCli({ "build", "--config", fs.join(pkg, "pkg_config.yml"), "--workdir", built })
    assertTrue(ok, "submodule build failed: " .. output)
    assertEqual(assert(fs.readFile(fs.join(built, "deps/sub/s.txt"))), "subfile\n")
end)

test("submodule content diff apply build", function()
    local base, caseDir = newTemp("submodulediff")
    local sub = fs.join(caseDir, "sub")
    local main = fs.join(caseDir, "main")
    local work = fs.join(caseDir, "work")
    initRepo(sub, {
        ["s.txt"] = "sub1\n",
        ["old.txt"] = "old\n",
        ["drop/a.txt"] = "a\n",
    })
    initRepo(main, { ["m.txt"] = "main\n" })
    git(main, {
        "-c", "protocol.file.allow=always",
        "submodule", "add", sub, "deps/sub",
    })
    git(main, {
        "-c", "user.name=Test", "-c", "user.email=test@example.com",
        "commit", "-q", "-m", "add submodule",
    })
    local commit = shell.trim(git(main, { "rev-parse", "HEAD" })):lower()
    copyTree(main, work)
    git(work, {
        "-c", "protocol.file.allow=always",
        "submodule", "update", "--init", "--recursive",
    })
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, {
        url = main,
        build = table.concat({
            "build:",
            "  steps:",
            "    - test \"$(cat deps/sub/s.txt)\" = sub2",
            "    - test -f deps/sub/new.txt",
            "    - test ! -e deps/sub/old.txt",
            "    - test ! -e deps/sub/drop",
            "    - printf 'built\\n' > build.log",
            "  install_steps:",
            "    - test -f build.log",
        }, "\n"),
    }):gsub("  submodules: false", "  submodules: true"))
    write(fs.join(work, "m.txt"), "main changed\n")
    write(fs.join(work, "deps/sub/s.txt"), "sub2\n")
    write(fs.join(work, "deps/sub/new.txt"), "new sub\n")
    local removed = { "rm", "-f", fs.join(work, "deps/sub/old.txt") }
    local ok, output = shell.capture(removed)
    assert(ok, output)
    ok, output = shell.capture({ "rm", "-rf", fs.join(work, "deps/sub/drop") })
    assert(ok, output)

    local out = fs.join(caseDir, "out")
    ok, output = runCli({ "generate", "--root", work, "--out", out, "--update-config" })
    assertTrue(ok, "submodule generate failed: " .. output)
    local patch = assert(fs.readFile(fs.join(out, "0001-demo.patch")),
        "submodule patch should exist")
    assertContains(patch, "diff --git a/m.txt b/m.txt")
    assertContains(patch, "diff --git a/deps/sub/s.txt b/deps/sub/s.txt")
    assertContains(patch, "diff --git a/deps/sub/new.txt b/deps/sub/new.txt")
    assertContains(patch, "diff --git a/deps/sub/old.txt b/deps/sub/old.txt")
    assertNotContains(patch, "deps/sub/drop")
    local config = schema.normalize(yaml.parse(assert(fs.readFile(fs.join(out, "pkg_config.yml")))),
        { mode = "locked" })
    assertEqual(config.overlay.strip_paths[1], "deps/sub/drop")

    local applyDir = fs.join(caseDir, "apply")
    ok, output = runCli({
        "apply", "--config", fs.join(out, "pkg_config.yml"), "--workdir", applyDir,
    })
    assertTrue(ok, "submodule apply failed: " .. output)
    assertEqual(assert(fs.readFile(fs.join(applyDir, "m.txt"))), "main changed\n")
    assertEqual(assert(fs.readFile(fs.join(applyDir, "deps/sub/s.txt"))), "sub2\n")
    assertEqual(assert(fs.readFile(fs.join(applyDir, "deps/sub/new.txt"))), "new sub\n")
    assertTrue(not fs.exists(fs.join(applyDir, "deps/sub/old.txt")))
    assertTrue(not fs.exists(fs.join(applyDir, "deps/sub/drop")))

    local buildDir = fs.join(caseDir, "built")
    ok, output = runCli({
        "build", "--config", fs.join(out, "pkg_config.yml"), "--workdir", buildDir,
    })
    assertTrue(ok, "submodule patch build failed: " .. output)
    assertEqual(assert(fs.readFile(fs.join(buildDir, "build.log"))), "built\n")
    assertEqual(assert(fs.readFile(fs.join(buildDir, "deps/sub/s.txt"))), "sub2\n")
end)

test("submodule source guards", function()
    local base, caseDir = newTemp("submoduleguard")
    local sub = fs.join(caseDir, "sub")
    local main = fs.join(caseDir, "main")
    local work = fs.join(caseDir, "work")
    initRepo(sub, { ["s.txt"] = "sub\n" })
    initRepo(main, { ["m.txt"] = "main\n" })
    git(main, {
        "-c", "protocol.file.allow=always",
        "submodule", "add", sub, "deps/sub",
    })
    git(main, {
        "-c", "user.name=Test", "-c", "user.email=test@example.com",
        "commit", "-q", "-m", "add submodule",
    })
    local commit = shell.trim(git(main, { "rev-parse", "HEAD" })):lower()
    copyTree(main, work)
    local ok, output = shell.capture({ "rm", "-rf", fs.join(work, "deps/sub") })
    assert(ok, output)
    local configPath = fs.join(work, "pkg_config.yml")
    write(configPath, baseConfig(commit, { url = main }):gsub(
        "  submodules: false", "  submodules: true"))
    local out = fs.join(caseDir, "out")
    ok, output = runCli({ "generate", "--root", work, "--out", out })
    assertTrue(not ok, "uninitialized source submodule should fail")
    assertContains(output, "not initialized")

    write(fs.join(work, "deps/sub/.git"), "gitdir: nowhere\n")
    ok, output = runCli({ "generate", "--root", work, "--out", out })
    assertTrue(not ok, "submodule directory with only .git should fail")
    assertContains(output, "not initialized")

    write(fs.join(work, "deps/sub/s.txt"), "sub\n")
    write(configPath, baseConfig(commit, { url = main }))
    ok, output = runCli({ "generate", "--root", work, "--out", out })
    assertTrue(not ok, "submodule content with submodules false should fail")
    assertContains(output, "upstream.submodules is false")
end)

test("build resolves repository dependency order", function()
    local base, caseDir = newTemp("deps")
    local upstream = fs.join(caseDir, "upstream")
    local commit = initRepo(upstream, { ["a.txt"] = "hello\n" })
    local repo = fs.join(caseDir, "repo")
    local logPath = fs.join(caseDir, "order.log")
    local overlay = table.concat({
        "overlay:",
        "  target_version: 1.0.0",
        "  target_commit: " .. commit,
        "  patches: []",
        "  strip_paths: []",
        "",
    }, "\n")
    local function writePackage(category, name, buildDeps, runtimeDeps, command)
        local dir = fs.join(repo, category, name)
        local text = baseConfig(commit, {
            url = upstream,
            overlay = overlay,
            build = "build:\n  steps:\n    - " .. command .. "\n",
        }):gsub("name: demo", "name: " .. name)
        write(fs.join(dir, "pkg_config.yml"), text)
        local depLines = { "build_dependencies:" }
        for _, dep in ipairs(buildDeps) do
            depLines[#depLines + 1] = "  - " .. dep
        end
        if #buildDeps == 0 then depLines[1] = "build_dependencies: []" end
        depLines[#depLines + 1] = "runtime_dependencies:"
        for _, dep in ipairs(runtimeDeps) do
            depLines[#depLines + 1] = "  - " .. dep
        end
        if #runtimeDeps == 0 then depLines[#depLines] = "runtime_dependencies: []" end
        write(fs.join(dir, "dependencies.yml"), table.concat(depLines, "\n") .. "\n")
    end
    writePackage("sys-apps", "base", {}, {}, "printf 'base\\n' >> " .. logPath)
    writePackage("sys-apps", "top", { "sys-apps/base", "sys-libs/external" },
        { "sys-apps/base" }, "printf 'top\\n' >> " .. logPath)

    local ok, output = runCli({
        "build", "--config", fs.join(repo, "sys-apps/top/pkg_config.yml"), "--repo", repo,
    })
    assertTrue(ok, "dependency build failed: " .. output)
    assertEqual(assert(fs.readFile(logPath)), "base\ntop\n", "dependencies must build first")
    assertContains(output, "building dependency: sys-apps/base")

    writePackage("sys-apps", "cycle-a", { "sys-apps/cycle-b" }, {},
        "printf 'a\\n' >> " .. logPath)
    writePackage("sys-apps", "cycle-b", { "sys-apps/cycle-a" }, {},
        "printf 'b\\n' >> " .. logPath)
    local okCycle, outCycle = runCli({
        "build", "--config", fs.join(repo, "sys-apps/cycle-a/pkg_config.yml"), "--repo", repo,
    })
    assertTrue(not okCycle, "circular dependency should fail")
    assertContains(outCycle, "circular dependency")
end)

test("cli usage exit codes", function()
    local ok, output, code = runCli({ "unknown-command" })
    assertTrue(not ok)
    assertEqual(code, 2)
    assertContains(output, "unknown command")
    ok, output, code = runCli({ "generate" })
    assertTrue(not ok)
    assertEqual(code, 2)
    assertContains(output, "--out")
    ok, output, code = runCli({ "--version" })
    assertTrue(ok)
    assertEqual(code, 0)
    assertContains(output, "packagepatch")
    ok, output, code = runCli({ "generate", "--nope" })
    assertTrue(not ok)
    assertEqual(code, 2)
    assertContains(output, "unknown option")
end)

test("yaml edge cases collection tags and path helpers", function()
    local plus = yaml.parse("a: |+\n  x\n\n")
    assertEqual(plus.a, "x\n\n")
    local folded = yaml.parse("a: >\n  hello\n  world\n")
    assertEqual(folded.a, "hello world\n")
    local flow = yaml.parse("a: {x:1, b:2}\n")
    assertEqual(flow.a.x, 1)
    assertEqual(flow.a.b, 2)
    local colonKey = yaml.parse("a: {b:c: 1}\n")
    assertEqual(colonKey.a["b:c"], 1)
    local nullValue = yaml.parse("a: {x:}\n")
    assertTrue(yaml.isNull(nullValue.a.x), "empty flow value should be null")
    local empty = yaml.parse("a: []\nb: {}\n")
    assertEqual(yaml.collectionType(empty.a), "sequence")
    assertEqual(yaml.collectionType(empty.b), "mapping")

    local apostropheKey = yaml.parse("it's: value\n")
    assertEqual(apostropheKey["it's"], "value")
    local apostropheComment = yaml.parse("description: it's fine # comment\n")
    assertEqual(apostropheComment.description, "it's fine")
    local apostropheRound = yaml.parse(yaml.emit({ ["it's"] = "x" }))
    assertEqual(apostropheRound["it's"], "x")
    local quotedHash = yaml.parse("a: [\"x # y\", 'z'] # tail\n")
    assertEqual(quotedHash.a[1], "x # y")
    assertEqual(quotedHash.a[2], "z")

    local commit = string.rep("a", 40)
    local function mustFail(text, pattern)
        local ok, err = pcall(function()
            schema.normalize(yaml.parse(text), { mode = "generate" })
        end)
        assertTrue(not ok, "config should fail validation")
        assertContains(tostring(err), pattern)
    end
    local base = "name: demo\nversion: 1.0.0\nupstream:\n  url: /tmp/u\n  commit: " .. commit .. "\n"
    mustFail(base .. "build:\n  steps: {}\n", "must be a sequence")
    mustFail(base .. "overlay: []\n", "must be a mapping")
    mustFail("name: demo\nversion: 1.0.0\nupstream:\n  url: /tmp/u\n  tag: /v1\n  commit: "
        .. commit .. "\n", "invalid git tag")
    mustFail("name: demo\nversion: 1.0.0\nupstream:\n  url: /tmp/u\n  tag: rel/.hidden\n  commit: "
        .. commit .. "\n", "invalid git tag")
    mustFail(base .. "overlay:\n  patches:\n    - file: .git/x.patch\n      sha256: "
        .. string.rep("b", 64) .. "\n", ".git")

    assertEqual(fs.dirname("foo"), ".")
    assertEqual(fs.dirname("/foo"), "/")
    assertEqual(fs.dirname("/a/b"), "/a")

    local _, danglingRoot = newTemp("danglinglink")
    local linkOk, linkOutput = shell.capture({ "ln", "-s", "missing", fs.join(danglingRoot, "link") })
    assertTrue(linkOk, linkOutput)
    local danglingPath, danglingErr = fs.resolveWithin(danglingRoot, "link", { mustExist = true })
    assertTrue(not danglingPath, "dangling symlink target must not resolve as existing")
    assertContains(tostring(danglingErr), "does not exist")

    local spaceDir = fs.join(danglingRoot, "trailing space ")
    fs.mkdirp(spaceDir)
    assertEqual(assert(fs.realpath(spaceDir)), spaceDir)
end)

test("verify command checks config and patch digests", function()
    local base, caseDir, upstream, work, commit = makeSimpleCase("verify")
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, { url = upstream }))
    write(fs.join(work, "a.txt"), "changed\n")
    local out = fs.join(caseDir, "out")
    local ok, output = runCli({ "generate", "--root", work, "--out", out })
    assertTrue(ok, "generate failed: " .. output)
    local configPath = fs.join(out, "pkg_config.yml")
    local okVerify, outVerify, codeVerify = runCli({ "verify" }, { cwd = out })
    assertTrue(okVerify, "verify failed: " .. outVerify)
    assertEqual(codeVerify, 0)
    assertContains(outVerify, "config verified: " .. configPath)
    assertContains(outVerify, "patches verified: 1")

    local patchPath = fs.join(out, "0001-demo.patch")
    local goodPatch = assert(fs.readFile(patchPath))
    write(patchPath, goodPatch .. "\ntampered\n")
    okVerify, outVerify = runCli({ "verify", "--config", configPath })
    assertTrue(not okVerify, "verify should reject tampered patch")
    assertContains(outVerify, "sha256 mismatch")
    write(patchPath, goodPatch)

    okVerify, outVerify, codeVerify = runCli({ "verify", "--nope" })
    assertTrue(not okVerify, "verify should reject unknown option")
    assertEqual(codeVerify, 2)
    assertContains(outVerify, "unknown option")
end)

test("build skip install flag", function()
    local base, caseDir, upstream, work, commit = makeSimpleCase("skipinstall")
    write(fs.join(work, "pkg_config.yml"), baseConfig(commit, {
        url = upstream,
        overlay = table.concat({
            "overlay:",
            "  target_version: 1.0.0",
            "  target_commit: " .. commit,
            "  patches: []",
            "  strip_paths: []",
        }, "\n"),
        build = table.concat({
            "build:",
            "  steps:",
            "    - printf 'build\\n' > build.log",
            "  install_steps:",
            "    - printf 'install\\n' > install.log",
        }, "\n"),
    }))
    local target = fs.join(caseDir, "built")
    local ok, output = runCli({
        "build", "--config", fs.join(work, "pkg_config.yml"),
        "--workdir", target, "--skip-install",
    })
    assertTrue(ok, "build --skip-install failed: " .. output)
    assertEqual(assert(fs.readFile(fs.join(target, "build.log"))), "build\n")
    assertTrue(not fs.exists(fs.join(target, "install.log")), "install steps must be skipped")
end)

local failures = 0
for _, entry in ipairs(tests) do
    io.write("test: " .. entry.name .. " ... ")
    io.flush()
    local ok, err = xpcall(entry.fn, function(caught)
        return caught
    end)
    if ok then
        io.write("ok\n")
    else
        failures = failures + 1
        io.write("FAIL\n")
        io.stderr:write(tostring(err) .. "\n")
    end
end

for _, path in ipairs(tempRoots) do
    pcall(fs.removeTree, path)
end

if failures > 0 then
    io.stderr:write(string.format("%d test(s) failed\n", failures))
    os.exit(1)
end
io.stdout:write(string.format("all %d tests passed\n", #tests))
os.exit(0)
