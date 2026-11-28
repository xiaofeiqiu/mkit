# Changelog

All notable public behaviour changes of mkit are recorded here (see
[docs/compatibility.md](docs/compatibility.md)). mkit is `0.x`: breaking changes are
allowed but must be listed.

## Unreleased

### Changed

- Target engine documented as Godot `4.7.dev5` (`4.7.dev5.official.a8643700c`) instead of
  4.6.3 stable. Consumers follow the engine version recorded with their mkit lock. CI's
  ability to install this dev snapshot is unverified.
- `make docs-xml` (and therefore `make docs-check`) now refreshes the import cache first,
  so `make check` no longer fails on a stale cache.

### Added

- Test sandbox: automated test targets (`ut-*`, `int`, `demo-test`, `forest-test`) run
  Godot through `tools/godot_sandbox.sh`, which points the user directory at a throwaway
  directory. GUT refuses to run unless user:// resolves inside that sandbox (pre-run
  guard in `res://.gutconfig.json`); non-GUT runs enter through
  `res://test/support/sandbox_entry.tscn`, which performs the same check before the game
  starts. `make ut` also proves that the guard refuses outside a sandbox. Verified on
  macOS only; Linux and Windows are unverified.
