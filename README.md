# packagepatch

`packagepatch` is a deterministic package overlay, patch generator, and source
build tool written in Lua. It compares a maintainer source tree with a pinned
upstream Git commit, exports binary safe patches and a locked `pkg_config.yml`,
and later recreates the patched source tree at the exact upstream commit before
running configured build and install steps.

The implementation is self contained. It does not use a YAML library or a
third party Lua package.

## Requirements

- Lua 5.4 or LuaJIT.
- Git.
- `curl` for HTTP or HTTPS archive upstreams.
- A Unix like environment with `/bin/sh` and GNU compatible `tar`, `find`,
  `realpath`, `mktemp`, `sha256sum`, `mkdir`, and `rm`.

System and global Git configuration are disabled for packagepatch's own Git
commands, and locale/timezone settings are fixed, so output does not depend on
the caller's Git configuration or locale.

## Quick start

A maintainer clones the upstream repository, edits the source tree, and writes
`pkg_config.yml` at the source root:

```yaml
name: demo
version: 1.0.0
release: "1"
description: demo package
upstream:
  url: https://example.com/demo.git
  type: git
  tag: v1.0.0
  commit: 0123456789abcdef0123456789abcdef01234567
  submodules: false
overlay:
  target_version: 1.0.0
  target_commit: 0123456789abcdef0123456789abcdef01234567
  patches: []
  strip_paths: []
build:
  env:
    CFLAGS: -O2
  workdir: .
  steps:
    - ./configure
    - make
  install_steps:
    - make install
```

Generate the locked manifest and patch:

```sh
bin/packagepatch generate --root . --out ../package --update-config
```

The output directory receives `pkg_config.yml` and, when changes exist,
`0001-<name>.patch`. The source `pkg_config.yml` is also updated when
`--update-config` is given.

Later, from the package directory containing `pkg_config.yml` and its patch
files:

```sh
packagepatch apply --workdir build-tree
packagepatch build --workdir build-tree
```

`apply` prepares and verifies the source tree without building it. `build`
performs the same preparation and then runs the configured steps and install
steps.

## CLI

```text
packagepatch generate [options]
packagepatch export [options]
packagepatch verify [options]
packagepatch apply [options]
packagepatch build [options]
packagepatch --help
packagepatch --version
```

`export` is an alias for `generate`.

### generate / export

| Option | Default | Meaning |
| --- | --- | --- |
| `--root <dir>`, `-C <dir>` | current directory | Source tree root. Must be an existing directory other than the filesystem root. |
| `--config <path>`, `-c <path>` | `<root>/pkg_config.yml` | Configuration file to read. Relative paths resolve from the current directory. |
| `--out <dir>`, `-o <dir>` | required | Output directory for `pkg_config.yml` and the generated patch. |
| `--update-config` | off | Atomically rewrite the source configuration file with the normalized locked configuration. |
| `--help`, `-h` | | Print usage. |

Path values cannot contain `..` segments. `--out` cannot be the filesystem
root, the source root itself, or a path inside a `.git` directory. It is
created if missing, and must be a directory if it already exists.

`generate` writes normalized canonical YAML and one patch file per package:
`0001-<name>.patch`. If there are no changes, no patch is written and any stale
patch with that same name in `--out` is removed.

### verify

| Option | Default | Meaning |
| --- | --- | --- |
| `--config <path>`, `-c <path>` | `./pkg_config.yml` | Locked configuration file. |
| `--help`, `-h` | | Print usage. |

`verify` loads the locked configuration and checks every patch path and SHA256
digest. It performs no network access and creates no workspace. On success it
prints the verified configuration path and patch count.

### apply

| Option | Default | Meaning |
| --- | --- | --- |
| `--config <path>`, `-c <path>` | `./pkg_config.yml` | Locked configuration file. |
| `--workdir <dir>`, `-w <dir>` | new temporary directory | Destination working tree. If it exists, it must be an empty directory. |
| `--help`, `-h` | | Print usage. |

Patch files are resolved relative to the directory containing the
configuration file. Their paths and SHA256 digests are verified before the
upstream repository is fetched. Any failure removes the workspace and exits
with status 1. On success the prepared working tree is kept and its path is
printed as `workspace: <path>`. A temporary workspace created by `apply` is
also kept, because the caller needs the source tree.

### build

| Option | Default | Meaning |
| --- | --- | --- |
| `--config <path>`, `-c <path>` | `./pkg_config.yml` | Locked configuration file. |
| `--workdir <dir>`, `-w <dir>` | new temporary directory | Destination working tree. If it exists, it must be an empty directory. |
| `--repo <dir>` | off | Package repository root. Dependencies declared in `dependencies.yml` files are built first, in dependency order. |
| `--keep` | off | Keep a temporary workspace after success and keep the workspace when a build or install step fails. |
| `--skip-install` | off | Run only `build.steps` and skip `build.install_steps`. |
| `--help`, `-h` | | Print usage. |

`build` first performs every check and step from `apply`, then changes into the
configured `build.workdir` and runs `build.steps` followed by
`build.install_steps`. With `--skip-install`, `build.install_steps` are not
run. Each command is logged to stderr and executed with `/bin/sh -c` using the
configured environment overrides on top of the caller's environment.

An explicit `--workdir` is retained after a successful build. A temporary
workspace is removed after a successful build unless `--keep` is given. If a
build or install step fails, the workspace is removed unless `--keep` is
given; with `--keep` the error message includes the retained workspace path.
Failures during configuration validation, patch verification, upstream
preparation, or patch application always remove the workspace before any build
step runs. A failed command stops execution immediately and its numeric exit
status becomes the process exit status.

### Exit codes

| Code | Meaning |
| --- | --- |
| `0` | Success. |
| `1` | Configuration, verification, Git, patch, or runtime failure. |
| `2` | Command line usage error. |
| `N` | A build or install command failed with exit status `N` (`1` through `255`). |

Errors are written to stderr as `packagepatch: error: ...`.

## `pkg_config.yml` schema

The canonical format uses three sections: `upstream`, `overlay`, and `build`.
Generated files are normalized and serialized with deterministic key ordering.
Top level flat aliases for the section keys are accepted on input, but a section
and its flat aliases cannot be mixed in one file. The canonical output always
uses the nested sections.

### Top level

| Key | Type | Required | Rules |
| --- | --- | --- | --- |
| `name` | string | yes | Matches `[A-Za-z0-9][A-Za-z0-9._+-]*`. |
| `version` | string or number | yes | Non empty, no whitespace or control characters. Numbers are formatted deterministically. |
| `release` | string or number | no | Default `"1"`. Same rules as `version`. |
| `description` | string | no | Default empty string. Must not contain NUL. |
| `upstream` | mapping | yes | Upstream source pinning. |
| `overlay` | mapping | no | Overlay metadata. Required fields in locked mode. |
| `build` | mapping | no | Build instructions. |

Because YAML scalars such as `1.0` are numbers, quote values like `"1.0"` when
trailing zeroes or exact textual spelling matter. Generated YAML quotes string
values that could otherwise be parsed as numbers.

### upstream

| Key | Type | Required | Rules |
| --- | --- | --- | --- |
| `url` | string | yes | Non empty Git URL or local path, or an HTTP, HTTPS, `file://`, or local path archive URL when `type` is `archive`. Cannot start with `-`, contain newlines/control characters, or use `ext::`/`::` transports. Relative local paths resolve from the directory containing the configuration file. |
| `type` | string | no | Default `git`. Supported values are `git` and `archive`. |
| `tag` | string or number | no | Valid Git tag name. Only for `type: git`. If present, it must exist and must resolve to the pinned commit. |
| `commit` | string | yes | Full 40 character hexadecimal commit hash. Normalized to lowercase. For archives this records the upstream commit that the archive was made from. |
| `submodules` | boolean | no | Default `false`. Only for `type: git`. When true, pinned submodules are initialized recursively for baseline generation and for apply/build. |
| `sha256` | string | for archive | Required 64 character SHA256 digest of the archive file when `type` is `archive`. Rejected for `type: git`. |

Flat aliases: `url`, `type`, `tag`, `commit`, `submodules`, `sha256`. An archive is downloaded and unpacked with its top-level directory removed, then checked and patched like a Git checkout; `generate` records the archive contents as the baseline commit for diffing.

### overlay

| Key | Type | Required | Rules |
| --- | --- | --- | --- |
| `target_version` | string or number | locked mode | Must equal `version`. Optional during `generate` and overwritten in generated output. |
| `target_commit` | string | locked mode | Must equal `upstream.commit`. Optional during `generate` and overwritten in generated output. |
| `patches` | sequence of mappings | no | Default empty. Each entry has `file` (or alias `filename`) and `sha256`. |
| `strip_paths` | sequence of strings | no | Default empty. Directories to remove from the prepared tree. |

Patch entries:

| Key | Type | Required | Rules |
| --- | --- | --- | --- |
| `file` | string | yes | Relative POSIX path ending in `.patch`. Must not contain `..`, empty segments, backslashes, NUL, or a `.git` component. Alias `filename` is accepted, but `file` and `filename` cannot both be present. Duplicate patch files are rejected. |
| `sha256` | string | yes | 64 character hexadecimal SHA256 digest. Normalized to lowercase. |

At apply time, each patch path is resolved inside the configuration directory.
It must exist, be a regular file, remain inside that directory after symlink
resolution, and match its configured SHA256 digest.

Each `strip_paths` entry must be a relative POSIX path without `..`, empty
segments, backslashes, NUL, or any `.git` component. It must resolve inside
the prepared workspace and must exist in the pinned upstream checkout after
submodules are initialized. Symlink escapes are rejected.

Flat aliases: `patches`, `strip_paths`, `target_version`, `target_commit`.

### build

| Key | Type | Required | Rules |
| --- | --- | --- | --- |
| `env` | mapping | no | Default empty. Keys must match `[A-Za-z_][A-Za-z0-9_]*`. Values may be strings, numbers, or booleans, are converted to strings, and cannot contain NUL or newline characters. |
| `workdir` | string | no | Default `.`. Relative path resolved inside the prepared workspace without `..` or `.git` components. The directory must exist before commands run. |
| `steps` | sequence of strings | no | Default empty. Commands run in order before install steps. Alias `commands`; cannot combine both. |
| `install_steps` | sequence of strings | no | Default empty. Commands run in order after build steps. Alias `install_commands`; cannot combine both. |

Commands must be non empty strings without NUL bytes. They are shell commands
interpreted by `/bin/sh -c`, so shell syntax is intentional there.

Flat aliases: `env`, `workdir`, `steps`, `commands`, `install_steps`,
`install_commands`.

### YAML subset

The built in YAML parser and emitter support block mappings and sequences, flow
sequences and mappings, comments, single and double quoted scalars, literal
(`|`) and folded (`>`) block scalars with chomping indicators, and plain
scalars with booleans, nulls, integers, and decimal/exponent numbers. It
rejects anchors, aliases, tags, duplicate keys, multiple documents, trailing
content after a document, tabs used for indentation, and unterminated quotes or
flow collections. Multiline quoted scalars, multiline flow collections, and
non ASCII `\u` escapes are not supported. Non ASCII UTF-8 bytes can be used
directly in quoted or plain scalars. String values that resemble YAML numbers
or reserved scalars are quoted by the emitter to preserve their type.

## Diff generation mechanics

`generate` performs these steps:

1. Resolve and validate the source root, configuration path, and output
   directory. Load the configuration in generate mode.
2. Resolve the upstream URL, fetch the pinned commit into a temporary Git
   repository, and verify the detached checkout matches the commit. Fetching
   tries shallow fetches first and falls back to a full fetch and tags when
   needed. If a tag is configured, it must resolve to the same commit.
3. When `upstream.submodules` is true, initialize baseline submodules and
   collect their paths recursively. Source submodules must be initialized; a
   missing or empty source submodule is an error rather than a silent ignore.
   When the flag is false, submodule content present in the source tree is an
   error.
4. Clear the baseline working tree while preserving Git metadata and
   submodule `.git` links. Archive the maintainer tree with `tar`, excluding
   every `.git` entry, the configuration file when it is inside the root, and
   the output directory when it is inside the root, then extract it over the
   baseline.
5. For the main repository and each collected submodule, stage every file with
   `git add -A -f -- .` so untracked and ignored source files are included.
   Compare the staged tree with the pinned baseline.
6. Detect directories whose baseline files were all removed. Such topmost
   deleted directories are removed from the staged index and recorded in
   `overlay.strip_paths` instead of generating file deletion hunks for every
   file under them. Partially retained directories keep normal file deletions.
7. Export a deterministic diff using fixed Git options: cached binary diff,
   full object indexes, no rename detection, no external diff or textconv, no
   color, Myers algorithm, fixed `a/` and `b/` prefixes, and disabled automatic
   CRLF conversion. Submodule content diffs are prefixed with the submodule
   path and concatenated after the main diff in sorted submodule path order.
8. If the combined patch is empty, write no patch and remove any stale
   `0001-<name>.patch` in the output directory. Otherwise atomically write the
   patch and compute its SHA256 digest.
9. Set `overlay.target_version` to `version`, `overlay.target_commit` to
   `upstream.commit`, `overlay.patches` to the generated patch and digest, and
   `overlay.strip_paths` to the detected deleted directories. Atomically write
   the normalized configuration to `--out/pkg_config.yml`, and to the source
   configuration when `--update-config` is set.

Patch bytes do not depend on file timestamps, source root path, temporary
workspace path, umask, locale, timezone, or caller Git configuration. Output
ordering is explicit and YAML keys are sorted. Submodule content changes are
captured as ordinary file paths under the submodule directory so `git apply`
can update the initialized submodule tree. With `upstream.submodules: true`,
every upstream submodule must be initialized in the source tree and a missing
or empty source submodule is an error. Removing an upstream submodule from the
source tree therefore requires re-pinning an upstream commit without that
submodule. With `upstream.submodules: false`, source content under an upstream
submodule path is rejected. Adding a new submodule definition or changing
`.gitmodules` URLs does not cause new submodule repositories to be cloned:
those edits are captured as ordinary file diffs and require maintainer
attention during application.

## Verification and patch application mechanics

`apply` performs strict checks in this order:

1. Load and validate the configuration in locked mode. `overlay.target_version`
   must equal `version`, `overlay.target_commit` must equal
   `upstream.commit`, and both are required. Every patch entry is validated.
2. Resolve each patch file relative to the configuration directory, reject any
   path escape or non regular file, and verify its SHA256 digest. This happens
   before any workspace is created or upstream data is fetched.
3. Create or validate the workspace. An existing destination must be an empty
   directory. Failures after workspace creation remove the workspace.
4. Fetch the pinned upstream commit using the same shallow-first strategy as
   generation, verify the checked out `HEAD` equals `upstream.commit`, and, if
   `tag` is configured, verify the tag exists and resolves to that commit.
   Mismatches, missing tags, commit drift, or fetch failures abort immediately.
5. Initialize submodules recursively when `upstream.submodules` is true.
6. Resolve every `strip_paths` entry inside the workspace, rejecting traversal
   and symlink escapes, and remove them in shallow-first order.
7. Sort verified patches by filename and apply each one with
   `git apply --whitespace=nowarn --binary -- <patch>`. Any conflict or invalid
   patch aborts and cleans the workspace.

There is no out of band version discovery from an upstream tag name: parity is
enforced against the exact `version`, `upstream.commit`, `target_version`,
`target_commit`, optional tag resolution, and patch digests recorded in the
configuration. The generated configuration records all of these fields.

## Build execution

After `apply` checks and patch application succeed, `build` resolves the
configured `build.workdir` inside the prepared workspace and verifies it is an
existing directory. Commands from `build.steps` run first in listed order, then
commands from `build.install_steps`. Each command receives the merged
environment and runs with the build workdir as its current directory. A
non-zero command status stops the build and is used as the process exit code.
The build workspace is an isolated checkout and working directory, but build
commands are not sandboxed and run with the invoking user's permissions.

With `--repo`, `build` reads every `category/name/dependencies.yml` in the
repository and resolves the transitive `build_dependencies` and
`runtime_dependencies` of the configured package. Dependencies are built in
dependency-first order, each in its own workspace, before the main package.
Dependencies that are not present in the repository (for example base system
packages supplied elsewhere) are skipped. A circular dependency stops the
build with an error.

## Security notes

- All CLI and configuration paths are canonicalized and validated. Absolute
  paths and `..` traversal segments are rejected where relative paths are
  required, and real paths are checked against workspace or package roots to
  block symlink escapes.
- External tool arguments are passed as shell quoted arguments. Filenames and
  environment variable values cannot inject shell syntax into Git, checksum,
  archiving, or removal commands. Build commands themselves are explicitly
  executed through `/bin/sh -c` because they are trusted build instructions.
- Git transport is restricted to the standard network and file protocols.
  Local submodule file transport is enabled only for local upstream URLs;
  remote upstreams keep Git's default submodule transport restrictions.
- Removal operations require absolute paths, reject protected system
  directories and shallow paths, and verify containment inside the designated
  workspace when called internally.
- Temporary baseline and output staging directories use `mktemp -d`.
- Patches must match their configured SHA256 digests before Git sees them.

## Testing

Run the test suite with:

```sh
make test
```

This runs `tests/run.lua` under both Lua 5.4 and LuaJIT. The suite creates real
local Git repositories and temporary workspaces and covers YAML parsing and
serialization, schema validation, text and binary patches, file and directory
deletion (`strip_paths`), executable mode changes, deterministic output,
custom configuration/output exclusion and stale patch cleanup, version,
commit, and tag parity failures, tampered patch digests, offline verification,
corrupt patch cleanup, path traversal and symlink escape rejection, build
environment, workdir, install ordering, install skipping and exit code
propagation, repository dependency order and cycle detection, submodule
checkout and submodule content patching, and end to end generate, apply, and
build flows.
