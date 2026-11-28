# Changelog

All notable public behaviour changes of mkit are recorded here (see
[docs/compatibility.md](docs/compatibility.md)). mkit is `0.x`: breaking changes are
allowed but must be listed.

## Unreleased

### Breaking

- `SceneService.change_scene(scene_path, boot_entry := false)` now uses Godot's native
  `SceneTree.change_scene_to_node()`: it validates, loads and instantiates synchronously,
  returns true when the request is accepted, and performs the native change at the next
  idle time. `scene_changed` is emitted only after the new scene has become
  `SceneTree.current_scene` (it used to be emitted in the same call); `current_scene_path`
  updates at that point. A second request while one is pending is rejected with
  `scene_change_failed(path, "transition_pending")`. An accepted request that does not
  enter reports `superseded` or `not_entered`. Subclasses overriding `change_scene()` must
  take the new `boot_entry` parameter.
- `SceneService.transition_locked` is removed; use `is_transition_pending()`.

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
