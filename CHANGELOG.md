# Changelog

All notable public behaviour changes of mkit are recorded here (see
[docs/compatibility.md](docs/compatibility.md)). mkit is `0.x`: breaking changes are
allowed but must be listed.

## Unreleased

- WS1-M10-S01 adds static `LootService.roll_independent` for ordered fixed-quantity drops. It validates the entire table before drawing from an explicit named stream. Each row is guaranteed or uses its own exact rational chance. Hits carry the source index and no instance ID. Existing weighted rolls, reward options, death events and save formats are unchanged.

- WS1-M09-S04/S05 adds two independent reads on `CombatWorld`. `query_point_range` tests a point against a closed radius from the last committed member center. `query_segment_blocked` tests whether the segment enters a static rectangle's interior. Both reject invalid inputs or stale membership with `{}`.

- WS1-M09-S05 adds `CombatContext.project_stats_in_ranges`. It checks the same batch as `validate_stats_in_ranges` and, on admission, returns independent before and after actor readings plus `max_lower_clamped` for this evaluation. Existing validation results, commands, events and checkpoint formats are unchanged.

- WS1-M09-S02 adds `CombatRuntime.export_checkpoint`, `validate_checkpoint` and `restore_checkpoint` for one idle combat world. v1 preserves ordered registrations, stat sources, HP, activations, ID and stream witnesses, sequence watermarks and in-flight paths. Restoration claims a fresh Simulation without replay. Install the original tick phase to enable writes. The SaveService schema and ordinary world setup are unchanged.

- WS1-M09-S01/S03 adds `RealtimeDriver.bind_owner` and `advance_frame` for synchronous owner-submitted frames. The limit applies after speed scaling. Each receipt reports status, budget, actual logical advance and fractional carry after callbacks return. Existing `bind` remains automatic and uncapped. `EventService.is_publishing()` exposes the same synchronous dispatch state used by Registry shutdown protection.

- WS1-M03-S05 adds `CombatContext.validate_stats` and `validate_stats_in_ranges` to check a batch in the current write window. They return `REJECTED`, `NO_CHANGE` or `ADMISSIBLE` without changing state or reserving IDs. Both queries require original stat scripts, including stored ones. Existing writes retain their behavior.

- WS1-M02-S11 adds an optional `zero_delta_direction` (Vector2i) to each `CombatWorld.commit_motion` row. A sign on an exactly zero component preserves contact with a face when quantization removes motion into it. It adds no distance. Existing three-key rows and receipts are unchanged. Older versions reject the fourth key.

- WS1-M03-S05 adds `CombatContext.apply_stats_in_ranges`. A batch can require a single final effective stat to fall in the union of caller-supplied closed float intervals. An out-of-range value rejects the entire write, including on otherwise unchanged batches. Use original `StatDefinition` and `StatModifier` scripts for this command. Existing `apply_stats` calls remain unconditional.

- WS1-M03-S05 (breaking) makes `StatBlock` reject an entire batch with `multiply_underflow` if two nonzero operands round to zero while accumulating or applying `PERCENT_MULTIPLY` factors. This includes source removal and restoration of older saves that reconstruct such a batch. Audit affected content and saves before upgrading, check rejection results and use an explicit zero factor when zero is intended and allowed. Existing records are neither rewritten nor skipped. The save schema and API signatures are unchanged.

- WS1-M04-S02 adds `DurableDocumentStore` for scene-independent JSON persistence. It returns an explicit commit decision, reads all configured candidates without adopting them, and supports per-write backup preservation for recovery. `SaveService` now shares this file protocol while retaining schema 2, v1 migration and scene restore order. A reported rename error followed by a confirmed new value now emits only `save_completed` and returns true. An uncertain replacement emits `save_failed` and prevents further saves on that path until a successful load. Invalid JSON such as duplicate object keys or trailing commas is rejected.
  Scene saves preserve signed 64-bit JSON integer tokens, including run seeds and wallet balances. The independent document API still limits integers to `SaveData.MAX_SAFE_INT` in magnitude.

- WS1-M04-S03 adds `CountedBalances` for caller-owned resources without slots. `apply_deltas` commits an ordered batch only if every intermediate count stays within zero and `SaveData.MAX_SAFE_INT`. Loading validates the whole dictionary before replacing balances. Progression's `Wallet` is unchanged.

- WS1-M03-S02 adds `StatusLedger`, a Node-free status ledger for simulation time. Callers pass integer logical milliseconds to `apply` and pop periodic ticks and expirations one at a time with `next_due`, ordered by due time, ticks before expirations, then instance ordinal. Instances merge by target, status and source under REFRESH, ADD_STACK, REPLACE or INDEPENDENT stacking. Invalid calls are rejected without changing state, and validated `snapshot` / `restore` round-trips the whole ledger. The ledger executes no effects; scene status effects are unchanged. Non-breaking.

- WS1-M02-S06 adds world-owned point projectiles. Use `launch`, `next_projectile_contact` and `cancel` for release, ordered continuous contact and termination. Launches open at the start of the first scheduled segment or at tick installation, whichever is later. Damage settlement remains explicit.

- WS1-M02-S05 adds `CombatWorld.judge_attack`. Each successful world-local sequence returns ordered value facts for exact circle or oriented rectangle coverage at the current committed positions. Callers settle damage explicitly.

- WS1-M02-S04 adds `CombatWorld.query_nearest`, `query_circle` and `query_direction`. These read committed geometry and current living membership within the exact source's world. They filter by caller-supplied faction names, include exact circle and cone boundaries, and order IDs by center distance and numeric allocation order.

- WS1-M02-S03 adds `CombatWorld.commit_motion(rows)`. Once per world tick, the owner can atomically move and turn living members. Blocking boxes stop at the first static contact. Ordered receipts include the exact reduced fraction of the requested segment traversed.

- WS1-M02-S02 adds optional spatial worlds via `CombatContext.open_world`. During a scheduled encounter input, an optional owner predicate bound at world creation admits member writes for the exact active world. Each world validates static obstacles and member geometry, exposes independent snapshots and checks living membership against the current M01 binding. Unbinding or retiring an actor revokes its membership. Closing a world releases its periodic task and subscriptions while preserving encounter bindings and HP.

- WS1-M01-S06 / MK-D06 §7.1 adds `CombatRuntime.is_context_live(context)` so simulation owners can identify invalid contexts at a safe handoff, including contexts with no actors. The query is read-only and can also run while paused or during publication and clock advance.

- WS1-M01-S06 / MK-D06 adds synchronous `CombatRuntime.retire_scope_contexts(parent)` and context-owned EventBus subscriptions via `CombatContext.subscribe`. Retiring a context cancels its tasks, removes its subscriptions and releases its actor bindings even while paused. The simulation owner then cancels its own parent scope. `SimulationClock.owns_active_scope(scope, within)` can now verify live subtree membership.

- WS1-M01-S05 / MK-D05 adds the Simulation-local CombatRuntime, scoped actor and activation handles, one-shot damage settlement, and direct ordered value receipts. CombatContext.heal distinguishes requested and actual healing. EventBus.emit_event_with_receipt returns accepted metadata even when a listener closes the bus.

### Breaking

- WS1-M01-S04 / MK-D04: `ActorLife` binds explicit current HP and maximum-change policy to one `StatBlock` attribute. Attribute batches commit maximum and HP together. Damage and healing report the representable HP difference. Dead actors reject ordinary hits and heals. Scene health uses KEEP_CURRENT, emits change notifications only for actual changes, and exposes death as a derived reading. Scene damage results retain the policy's final_amount and add actual_amount for presentation. HealEffect returns the actual healed amount.

- WS1-M01-S03 / MK-D03: `DamagePipeline.evaluate()` takes a value snapshot and an explicit named `RandomStreams` stream. The pipeline is constructed with the game's policy and admitted damage types. Success accepts the staged RNG cursor and returns a computed amount, critical flag and optional trace. Rejection leaves the cursor unchanged. The framework no longer supplies damage formulas, a global RNG fallback or mutable modifier callables. Village RPG and Whispering Forest explicitly bind their existing rules.
- Scene combat configures `CombatService` with its pipeline and stream. `DamageRequest` carries scene inputs only; the former per-request pipeline, stat blocks, raw RNG and built-in scaling/block fields are removed. `DamageResult` adds `success` and `reason`; the retired pipeline's missed, blocked and lifesteal fields are removed. The scene `damage_applied` payload adds `success` and `reason` and removes `blocked`. `HealthComponent` requires the original, unmodified result issued by CombatService for its target. Rejected calculations and result applications leave HP, statuses, events and the RNG cursor unchanged at their respective entry points. The scene adapter retains its on-hit status rolls on the configured named stream.
- Scene damage calculation rejects targets and attached target health components that are outside the tree or queued for deletion, including through an ancestor, before running the policy or drawing from the stream. Application checks the exact live `HealthComponent` used for the target's life snapshot, its entity and its scene owner.

- WS1-M01-S02 entity restore: attribute participants on one entity restore jointly through EntitySaveAgent; candidate validation uses the same StatBlock evaluator without writes, followed by one source/base commit and owner state publication before notifications. Equipment-owned sources, like status-owned sources, are not independently serialized by StatsComponent. Status records preserve the instance/source ID. Conflicting saved source identities and malformed grouped payloads reject instead of overwriting data; an exact legacy permanent-equipment mirror is accepted only when it matches the reconstructed source and is not restored independently; conflicting mirrors reject. Standalone component restore retains unrelated owner sources. EntitySaveAgent.apply_entity_save_record now returns an invocation-local String (empty on success, rejection reason otherwise); nested rejection does not overwrite the admitted result. SaveService consumes this result, rejects reentrant load admission without changing load status, and reports real failed restoration rather than load_completed (no global rollback or retry after a commit-time rejection). New entity records always include restore_groups (empty for ordinary-only entities), mapping grouped component keys to stable {group, role} identities. Missing, untagged or mismatched group participants reject before commit, including a same-group owner of the wrong role. Only records without restore_groups use installed groups' historical default key/role mapping; explicit ordinary keys in tagged records are not inferred from their names. Other unknown ordinary or unclassifiable legacy component keys retain the previous nonfatal warning. The interim group-name-only map from this unmerged PR is rejected rather than guessing its role; no released schema changes or migration framework. Normal equipment/status source changes share the restore commit path, publish only after owner and attribute state agree, and allow read-only validation/saving during normal committed attribute notifications. SaveService rejects writing an entity while its agent is still restoring participants; ordinary notification saves are not blocked. This is an entity-local change, not M03/M04.

- WS1-M01-S02 / MK-D02: `StatBlock.configure()` requires declared finite attributes; `query()` returns a status/value or rejection reason. Base changes and full source replacement/removal are validated atomically; eager cached values are independent copies and ordered by `(priority, source_id, modifier_id)`. Explicit `StatDefinition` endpoints and reject/clamp policies govern effective values; base/default values are never clamped. No implicit unknown-stat fallback or mutable backing dictionaries. `StatsComponent` delegates to this authority; `base_stats` is assembly-only, `stat_definitions` is the optional complete catalog (otherwise explicit scene base keys declare required unbounded stats). Use `set_base_batch`, `replace_source`, `remove_source` and `apply_batch`; old add/remove/dirty/tick and cross-source stacking APIs are removed. Scene consumers choose optional fallbacks, duration, and source identity explicitly. Equipment swaps/load and status apply/remove/load use complete validated source batches; successful status removal effects now follow source removal. `ApplyStatModifierEffect` requires a stable effect_id and uses `stack_each_application` to distinguish separate local sources from replacement of a fixed source. Existing repeated reward and single blessing content is migrated; saved modifier records no longer write stacking_rule, and duplicate legacy source keys are rejected rather than silently merged. The existing scene status controller treats rejected automatic expiry as pending source cleanup: it reports once, stops ticking and rejects reapplication until valid removal, then publishes the normal removal once. Status-owned sources are restored only by their controller even when expired. This preserves strict attribute validation without implementing the future Simulation status scheduler. Current damage, health and future status timing mechanics remain outside this slice.

- Owner-approved D5: expose clock advancement, shared bus publication and driver processing guards, immutable sticky-fault diagnostics and one synchronous completion handoff at the end of every admitted outer clock operation. Use `connect_advance_completed(callback)` / `disconnect_advance_completed(callback)` only; the native signal is internal. Duplicate, invalid, busy or closed registration is rejected, and closing releases every connection immediately when idle or after the final active handoff. Preserve result and ownership through teardown; reject reentry and speed changes during driver processing. Retire invalid scheduled callbacks without consuming execution budgets; reject event listeners without one effective unbound event argument.

- Owner-approved D1: `SimulationClock.run_until()` provides bounded event-driven execution with eight distinct `StopReason` values. `INVALID_CALL` distinguishes invalid invocations and predicates from budget exhaustion; `DISPOSED` distinguishes irreversible disposal from pause. Only `CONDITION_MET` is successful condition completion.

- SimulationClock owns an integer-millisecond indexed task heap, nested cancellation scopes, and pause revisions. RealtimeDriver obtains one exclusive binding and translates accepted frame time to the same clock advance path; no frame-time debt or shared simulation service is introduced.

- Application EventService delegates to EventBus. Registration snapshots cover both precise and wildcard groups before notification; retired registrations cannot rejoin the active publication. Registry shutdown and clear refuse active synchronous event publication, including nesting. Shutdown permanently closes the adapter. Simulation events use local clock/IDs, finite acyclic value payloads and isolated observer snapshots; they do not publish on the application bus.

- `TimeService.get_unix_time()` is removed. Use core `WallClock` (`Mkit.wall_clock().now_unix()`) for real Unix seconds; test overrides accept a nonnegative integer, a valid zero-argument Callable, or null. A bad dynamic value returns -1 and reports an error, never silently falls back to system time. `DomainEvent.create_at()` and `GameCommand.create_at()` accept explicit metadata without reading ticks; application factories keep their existing behavior.

- `RandomService` and `IdService` reuse the instance-owned `RandomStreams` and `IdSequence` primitives. Core-owned containers close at application shutdown. Random seed and RNG properties are read-only; use `set_seed()` rather than assigning them. The application default RNG remains randomized; its seed getter reads the actual default generator seed. Closed containers reject draws, allocations and snapshot/restore operations. Borrowed RNG objects are not revoked; do not reuse them across owners or use system randomization inside simulations.

- The single pure-object `StateMachine` / `State` replaces the five legacy node-based state machine classes. Explicitly register and start, use String guards (empty allows), FIFO transitions, stable-path snapshot/restore, and weak ownership. Entity scenes no longer contain a StateMachine child: derived EntityRoot configures the machine during runtime finalization.
- Entity command admission now distinguishes rejection from valid unhandled commands; receiver registration occurs after complete initialization. Duplicate route registrations are rejected rather than overwritten.
- GameAction instances represent one accepted execution. ActionService validates the bound source and runner before a synchronous commit and rechecks source lifecycle before each update and completion. AbilityController requires its canonical entity source; rejected casts are not charged, accepted-then-cancelled casts do not replay/refund their committed payment.


- `ResourceDatabase.get_all_resources(errors: Array[String])` now requires a diagnostic
  array. Missing, empty or unloadable paths add a structured error rather than warning
  and silently disappearing. `ContentService.load_database()` preserves these errors in
  `validate_all()` (including null database entries). Strict `GameBootstrap` fails at
  CONTENT, rolls back services and never reads the profile or enters the initial scene;
  non-strict boot retains valid resources and exposes `content_errors`.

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
- Explicit module composition replaces `ModuleBootstrap` and `GameBootstrap._build_services()`
  (both removed). A game lists module ids in `GameBootstrap.modules`; `MkitModule` declares
  each module's `requires`, `optional` and service classes; `ModuleCatalog` completes
  dependencies and orders them (core first, then depth-first post-order). Kernel modules
  (core, effects, commands, scenes, pool, audio) register automatically; gameplay modules are
  registered with `MkitModules.register(catalog)` in the new virtual
  `GameBootstrap._register_modules(catalog)`. `ModuleCatalog.replace()` swaps an
  implementation before boot (same service ids, same or derived classes, requires kept).
  `IdService` (`ids`) is now part of core.
- `GameBootstrap.boot()` returns `bool` and requires an empty `ServiceRegistry`. It creates every
  service before registering any, then initializes in order; any failure at initialization,
  content, profile or entry shuts down every composed service. `failed_step`, `boot_errors`,
  `composition`, `profile_load_attempted`, `save_backup_count` and `load_profile_on_boot` are
  new. A second `boot()` fails at PRECONDITION instead of being skipped.
- `_on_services_ready()` must return `Error`; anything else (including no return value) fails
  the boot. `QuestService`, `DeathLootService` and `WorldService` no longer initialize in
  `_ready()`; tests that construct them directly call the hooks explicitly.
- `ServiceRegistry` owns the composed services: `unregister_service()` (now returns `bool`) and
  `replace_service()` refuse owned ids. New `adopt_services()`, `get_owned_service_ids()`,
  `is_shutting_down()` and `shutdown_owned_services()`; `clear()` returns `bool` and shuts the
  owned services down first. Explicit shutdown queries `_services_shutdown_blocker()`, then
  calls `_on_services_stopping()` and `_on_services_shutdown()` in reverse initialization order
  before releasing; at application exit only `_on_services_shutdown()` runs and the engine frees
  the nodes. Ownership protection stays active during shutdown.
- `SceneService` refuses explicit shutdown while a native change it cannot cancel is in flight,
  and unloads the business scene it entered before services shut down.
- `Mkit` accessors report `Mkit.<name>(): module '<id>' is not composed` (push_error) instead of a
  missing-service warning; `Mkit.ui()` stays optional.
- `UIManager` and `DebugOverlay` register on `_enter_tree()` and unregister themselves on
  `_exit_tree()`.
- `GameAction` reports an error when it has effects to run but the `effects` module is not
  composed (it used to skip them silently). `SpawnSceneEffect` uses the pool only when the
  `pool` module is composed and otherwise instantiates directly. `DeathLootService` reads its
  required dependencies directly. `HitboxComponent`, `DealDamageEffect` and
  `LootService.apply_selected()` no longer construct a private CombatService/EffectService when
  their module's service is missing; the facade reports the missing module and the hit, effect or
  selection fails.

### Fixed

- An admitted pause request on an unpaused SimulationClock interrupts the current
  advance/run_until even when pause revision exhaustion rejects the persistent
  pause transition. The error and unchanged pause state/revision are preserved;
  no later task or unused logical budget is executed before the existing D5
  completion handoff. With an unmet condition, run_until reports PAUSED for the
  interruption. RealtimeDriver discards fractional remainder on interruption
  even at the exact integral frame target. Invalid pause requests remain rejected.

### Changed

- Target engine documented as Godot `4.7.dev5` (`4.7.dev5.official.a8643700c`) instead of
  4.6.3 stable. Consumers follow the engine version recorded with their mkit lock. CI's
  ability to install this dev snapshot is unverified.
- `make docs-xml` (and therefore `make docs-check`) now refreshes the import cache first,
  so `make check` no longer fails on a stale cache.

### Added

- `Mkit.ids()`.
- `make modules-check` (part of `make check`): `tools/check_module_requires.py` checks every
  service access in `addons/mkit` against the module requires/optional declarations.
- `make uid-check` (part of `make check`): `tools/check_script_uids.py` fails when a tracked
  script or shader has no tracked `.uid` file, or a tracked `.uid` has no source file.
  `.gdignore` directories are exempt from the missing-sidecar rule only. The same gate validates
  tracked addon GDScript UID values for format, signed 63-bit range and uniqueness using index bytes.
- `ServiceRegistry.is_registered_instance()`.
- `EventService.get_subscription_count()`; lifecycle hooks for `EventService`, `QuestService`,
  `DeathLootService`, `WorldService`, `ActionService` and `SceneService`.

- Test sandbox: automated test targets (`ut-*`, `int`, `demo-test`, `forest-test`) run
  Godot through `tools/godot_sandbox.sh`, which points the user directory at a throwaway
  directory. GUT refuses to run unless user:// resolves inside that sandbox (pre-run
  guard in `res://.gutconfig.json`); non-GUT runs enter through
  `res://test/support/sandbox_entry.tscn`, which performs the same check before the game
  starts. `make ut` also proves that the guard refuses outside a sandbox. Verified on
  macOS only; Linux and Windows are unverified.
