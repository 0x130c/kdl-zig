# Repository workflow

This repository uses Jujutsu (`jj`) for version control. The `.git` directory
is only the colocated Git backend.

- Use `jj status`, `jj diff`, and `jj log` to inspect changes and history.
- Use `jj describe` to set the current change description.
- Use `jj new` when a new working-copy change is needed.
- Do not run mutating Git commands such as `git add`, `git commit`, `git reset`,
  or `git checkout`.

# Verification

Run `zig fmt` on edited Zig files and `zig build test` before completing code
changes. If the default Zig global cache is not writable, set
`ZIG_GLOBAL_CACHE_DIR` to a writable directory under `/tmp`.
