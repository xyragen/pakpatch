# Architecture and module APIs

`bin/packagepatch` is the executable entry point. It locates the repository
root, prepends `src` to `package.path`, requires `cli.main`, and exits with the
numeric status returned by `cli.main(arg)`. The environment variable
`PACKAGEPATCH_ROOT` can override repository discovery.

Modules are organized by responsibility:

- `src/cli/main.lua`: argument parsing, command dispatch, output, exit codes.
- `src/config/yaml.lua`: YAML parser, tagged Lua value helpers, YAML emitter.
- `src/config/schema.lua`: configuration normalization, validation, locking,
  and deterministic serialization.
- `src/git/repo.lua`: Git process wrapper and repository operations.
- `src/diff/generate.lua`: baseline preparation, working tree scanning, diff
  export, strip path detection, and output writing.
- `src/apply/apply.lua`: offline config and patch verification, workspace
  management, fetching, strip removal, and ordered patch application.
- `src/apply/build.lua`: command execution, logging, failure propagation,
  workspace retention policy, building repository dependencies first, and
  optional install-step skipping.
- `src/deps/resolver.lua`: repository package discovery, `dependencies.yml`
  loading, and deterministic dependency-first build order with cycle detection.
- `src/util/shell.lua`: shell argument quoting and process execution helpers.
- `src/util/fs.lua`: path validation, canonicalization, file operations, and
  safe recursive removal.
- `src/util/sha256.lua`: SHA256 hashing through `sha256sum`.

Errors are raised with Lua `error`. Only CLI usage errors use a table carrying
`exitCode = 2`; build step failures use a table carrying the command exit code.
All other command failures propagate as strings and become exit status 1 in
the CLI entry point.

## `cli.main`

### `cli.main(argv)`

Accepts the standard Lua `arg` table style array where index 1 is the command.
Parses command-specific options, calls the matching module, prints normal
output, catches errors, and returns a numeric exit status. It does not call
`os.exit` itself, which keeps it usable from tests or other Lua callers.

Options are long options plus the short aliases listed in the README. An
unknown command or option, missing option value, empty option value, or
positional argument raises a usage error with exit code 2. `--help` and
`--version` return 0.

## `config.yaml`

Tables representing YAML sequences and mappings carry a private metatable so
empty collections retain their type. Plain Lua arrays and maps are accepted by
type inspection helpers as well.

### `yaml.parse(text)`

Parses one YAML document from a string. Returns the root value, with sequences
and mappings tagged via `yaml.sequence`/`yaml.mapping`, null represented by
`yaml.null`, and scalar types coerced for booleans, nulls, and numbers.
Accepts CRLF and a UTF-8 BOM. Raises a string error including a line number on
malformed input, duplicate mapping keys, unsupported YAML features, or trailing
content.

### `yaml.emit(value)`

Serializes a scalar, sequence, or mapping to normalized YAML ending with a
newline. Mapping keys are sorted lexicographically. Strings that could be
misread as numbers, booleans, nulls, or YAML syntax are double quoted with
escapes. Raises an error for unsupported value types or non finite numbers.

### Helpers

- `yaml.sequence(table)` returns the table tagged as a sequence.
- `yaml.mapping(table)` returns the table tagged as a mapping.
- `yaml.isSequence(value)` and `yaml.isMapping(value)` report collection type.
- `yaml.collectionType(value)` returns `sequence` or `mapping` for tagged
  collections and `nil` for untagged values.
- `yaml.isNull(value)` tests the null sentinel `yaml.null`.

## `config.schema`

### `schema.normalize(raw, opts)`

Normalizes a parsed YAML value into canonical nested configuration tables. The
returned root, sections, patches, and sequences are YAML tagged. `opts.mode` is
`generate` or `locked` and defaults to `generate`.

Normalization fills defaults, lowercases commit hashes and SHA256 digests,
converts scalar numbers for version/release/environment values, accepts top
level flat aliases when the corresponding section is absent, canonicalizes
patch `filename` to `file`, commands aliases to steps, and validates every path
and field, including Git tag names. It rejects empty collections with the wrong
YAML type, such as a mapping where a sequence is required. In locked mode it
requires `overlay.target_version` and `overlay.target_commit` and checks
equality with `version` and `upstream.commit`. Validation failures raise string
errors prefixed with the invalid field path.

### `schema.loadFile(path, opts)`

Reads a file, parses YAML, and normalizes it with `schema.normalize`. Raises a
string error including the file path on read, YAML, or schema failure.

### `schema.toYaml(config)`

Builds the canonical YAML tagged mapping from a normalized configuration. It
is primarily used by `schema.dump`.

### `schema.dump(config)`

Returns deterministic canonical YAML text for a normalized configuration,
including build defaults, empty sequences/maps, and sorted keys through the
emitter.

## `git.repo`

All Git commands run with a fixed environment (`LC_ALL=C`, `LANG=C`, `TZ=UTC`,
`GIT_TERMINAL_PROMPT=0`, `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`,
and an explicit `GIT_ALLOW_PROTOCOL` allow list). Arguments are shell quoted by
`util.shell`.

### `git.run(workdir, args, opts)`

Runs `git` optionally with `-C workdir`, additional `-c` values from
`opts.configs`, and `args`. Returns `ok, combinedOutput, exitCode`.

### `git.must(workdir, args, opts, action)`

Runs a Git command and returns its output on success. On failure raises
`<action> failed: <detail>`.

### `git.resolveUrl(url, baseDir)`

Returns absolute URLs, local absolute paths, and SCP style `user@host:path`
URLs unchanged. Resolves other paths relative to `baseDir` with `realpath` and
raises an error if the local path cannot be resolved.

### `git.fetchUpstream(workdir, url, commit, tag)`

Initializes a repository without templates, adds `origin`, attempts shallow
fetches for the optional tag and pinned commit, and falls back to a full fetch
and tags if the commit is still missing. Checks out the exact commit detached
with force, verifies `HEAD` equals `commit`, and when `tag` is supplied verifies
the tag exists and resolves to that commit. Returns the checked out commit hash.
Raises string errors for Git, fetch, commit mismatch, missing tag, or tag
mismatch failures.

### `git.isLocalUrl(url)`

Returns true when a resolved URL is an absolute filesystem path or uses the
`file://` scheme.

### `git.updateSubmodules(workdir, opts)`

Runs recursive submodule initialization and update with an empty template
directory. Local file protocol is enabled only when `opts.allowFileProtocol` is
true, which callers set only for local upstream URLs; remote upstreams keep
Git's default submodule transport restrictions. Raises on failure.

### `git.lsTreeFiles(workdir, commit)`

Returns the sorted-by-Git traversal list of tracked file paths at `commit`,
using NUL separation so arbitrary filenames remain intact.

### `git.lsIndexFiles(workdir)`

Returns the indexed file paths as a NUL separated list.

### `git.stageAll(workdir)`

Stages the entire working tree with `git add -A -f -- .` under deterministic
line ending and file mode settings. Forced addition includes ignored and
untracked files.

### `git.resetIndexPaths(workdir, paths)`

Resets the listed paths in the index to `HEAD` using literal pathspecs. Used to
exclude completely deleted directories from the generated patch.

### `git.diffCached(workdir, prefix)`

Exports the staged diff with binary data, full index hashes, no renames, no
external diff or textconv, no color, Myers algorithm, fixed prefixes, and
optional path prefix for submodule content. Returns the diff text or raises.

### `git.lsTreeSubmodules(workdir)`

Parses `git ls-tree -r -z HEAD` and returns sorted mode `160000` gitlink paths.

### `git.collectSubmodules(workdir)`

Recursively walks initialized submodule worktrees and returns sorted full
relative submodule paths from the main repository root.

### `git.applyPatch(workdir, patchPath)`

Runs `git apply --whitespace=nowarn --binary -- <patch>` and returns
`ok, combinedOutput, exitCode`.

## `diff.generate`

### `generate.run(opts)`

Accepts `root`, `config`, `out`, and optional `updateConfig`. All paths are
resolved and validated. Loads the configuration in generate mode, fetches the
pinned upstream baseline, handles submodules, overlays the source tree, stages
and diffs main and submodule repositories, detects deleted directories, writes
the patch and normalized configuration, and optionally updates the source
configuration.

Returns a table with:

- `patchGenerated` (boolean)
- `patchFile` (string or nil)
- `patchCount` (1 or 0)
- `stripPaths` (array of relative paths)
- `outputDir` (canonical output directory)
- `configFile` (`<outputDir>/pkg_config.yml`)
- `updatedConfig` (path or nil)

Temporary baseline and overlay directories are removed on both success and
failure. Errors propagate as strings.

## `apply.apply`

### `apply.verify(opts)`

Accepts optional `config`. Loads the locked configuration, verifies every patch
path and SHA256 digest, and performs no network access or workspace creation.
Returns a table with `configPath`, `packageDir`, `config`, and `patches`.
Raises on any configuration, path, or digest failure.

### `apply.prepare(opts)`

Accepts `config` and optional `workdir`. Validates the locked configuration,
verifies all patch paths and SHA256 digests before creating a workspace,
prepares the workspace, fetches and checks parity of upstream, initializes
submodules when configured, removes strip paths, and applies patches sorted by
filename. On failure removes the workspace and raises an error. On success
returns:

- `workspace` (canonical prepared tree path)
- `config` (normalized locked configuration)
- `packageDir` (directory containing the configuration)
- `configPath` (canonical configuration path)
- `patches` (sorted verified patch metadata entries)

### `apply.run(opts)`

Calls `apply.prepare(opts)` and returns the same result. It is the command used
by the CLI `apply` command.

### `apply.cleanup(workspace)`

Removes a workspace created or designated for packagepatch using the safe
removal helper. Raises on removal failure.

## `apply.build`

### `build.run(opts)`

Accepts `config`, optional `workdir`, optional `repoDir`, optional `keep`,
and optional `skipInstall`. Calls `apply.prepare`, resolves and validates
`build.workdir`, optionally builds repository dependencies, runs build steps
then install steps through `/bin/sh -c` with configured environment overrides,
and applies workspace retention rules. When `skipInstall` is true, install
steps are not run. Returns the preparation result table. Command statuses are
reported as an error table whose `exitCode` field is the command exit status.
With `keep`, retained workspace paths are appended to build-step failure
messages. Preparation and patch application failures are cleaned by
`apply.prepare` regardless of `keep`.

When `repoDir` is set, `build.run` loads the repository with
`deps.resolver.load`, finds the package identifier matching the configuration,
and calls `deps.resolver.resolve`. Each dependency in the returned order is
built in its own workspace before the main package. Dependencies outside the
repository, such as base system packages, are skipped.

## `deps.resolver`

### `resolver.load(repoDir)`

Scans `category/name/` directories and loads each `dependencies.yml`. Returns
`deps, packages` keyed by `category/name`. Each dependency entry merges
`build_dependencies` and `runtime_dependencies` into the `all` set.

### `resolver.resolve(deps, packages, packageId)`

Returns dependency identifiers in deterministic dependency-first order,
including `packageId` itself. Raises on unknown packages and circular
dependencies. Dependencies not present in `packages` are ignored.

### `resolver.resolveAll(deps, packages)`

Returns the dependency-first order for every package in the repository.

## `util.shell`

### `shell.quote(value)`

Returns a POSIX single quoted shell representation of a string. Raises on
non strings or embedded NUL bytes.

### `shell.quoteArgs(args)`

Returns a space separated string of individually quoted arguments.

### `shell.exec(args, opts)`

Runs a quoted command with inherited standard streams. `opts.cwd` changes
directory first and `opts.env` overlays environment variables in sorted key
order. Returns the numeric exit status, decoded for both Lua 5.4 and LuaJIT
`os.execute` conventions.

### `shell.captureSplit(args, opts)`

Runs a command with stdout and stderr redirected to separate temporary files.
Returns `ok, stdout, stderr, exitCode`. Used where stderr must not contaminate
binary or patch output.

### `shell.capture(args, opts)`

Calls `captureSplit` and returns `ok, combinedOutput, exitCode`. Stderr is
appended to stdout for human readable diagnostics.

### `shell.trim(text)`

Removes leading and trailing whitespace from a string, returning an empty
string for non strings.

### `shell.exists(program)`

Returns true when `program` is found on `PATH`.

## `util.fs`

All path functions reject empty strings and NUL bytes. Functions that accept a
relative configuration path go through `safeRelative` and `resolveWithin`,
which reject absolute paths, backslashes, empty segments, `..`, `.` segments
unless explicitly allowed, and symlink escapes.

### Path helpers

- `fs.basename(path)`, `fs.dirname(path)`, `fs.join(...)`, `fs.segments(path)`
- `fs.isAbsolute(path)`
- `fs.normalize(path)`: lexical slash, `.` and `..` normalization
- `fs.isWithin(root, path)`: prefix containment check on normalized paths
- `fs.realpath(path)`: `realpath -m` wrapper returning path or `nil, err`
- `fs.getCwd()`: canonical current directory through `pwd -P`

### Existence and directory helpers

- `fs.kind(path)`: returns `link`, `dir`, `file`, `other`, or `nil`
- `fs.exists(path)`, `fs.isDir(path)`, `fs.isFile(path)`
- `fs.mkdirp(path)`: creates directories, raising on failure
- `fs.listDir(path)`: sorted direct entries using NUL separated `find`
- `fs.isEmptyDir(path)`
- `fs.tempDir(prefix)`: creates a temporary directory under `TMPDIR` or `/tmp`
  using `mktemp -d` and returns its path

### File operations

- `fs.readFile(path)`: returns binary content or `nil, err`
- `fs.writeFile(path, content)`: writes binary content, returns true or
  `nil, err`
- `fs.atomicWrite(path, content)`: writes a sibling temporary file and renames
  it over the destination, returning true or `nil, err`
- `fs.splitNul(text)`: splits NUL terminated output into a list

### Validation and resolution

- `fs.safeRelative(rel, opts)`: validates a relative config path. Returns the
  path or `nil, err`. `opts.allowCurrent` permits exactly `"."`.
- `fs.resolveWithin(root, rel, opts)`: validates `rel`, resolves symlinks, and
  checks containment in `root`. Options are `mustExist` (default true),
  `allowCurrent`, and `allowRoot`. Returns `targetReal, rootReal` or `nil, err`.
- `fs.resolveCliPath(raw, label, opts)`: resolves a CLI path against the
  current directory while rejecting `..` segments, NUL, and newlines.
  `opts.rejectRoot` rejects `/`. Returns canonical path or `nil, err`.
- `fs.removeTree(path, opts)`: removes an absolute path after rejecting shallow
  and protected directories. `opts.within` verifies the parent resolves inside
  the containment root. Raises on validation or removal failure.

## `util.sha256`

- `sha256.file(path)`: returns lowercase SHA256 hex digest or `nil, err`.
- `sha256.string(data)`: hashes a string through a temporary file and removes
  the file.
- `sha256.verifyFile(path, expected)`: validates digest syntax, hashes the
  file, compares case insensitively, and returns the actual digest or
  `nil, err`.

## Tests and development commands

`tests/run.lua` contains the integration and unit suite. It creates real local
Git repositories and temporary directories under `TMPDIR` or `/tmp`, runs
packagepatch as a subprocess through the selected Lua interpreter, and removes
temporary roots at the end. `make test` runs it with Lua 5.4 and LuaJIT.
