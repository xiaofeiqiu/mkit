# Compatibility

Mkit 当前目标 Godot 版本是 **Godot 4.7.dev5**（`godot --version` 输出 `4.7.dev5.official.a8643700c`）。本仓库的 `project.godot` feature tag 和入门文档以这个版本为准；使用方项目以自己锁定 mkit 时记录的引擎版本（例如 Petbound 的 `mkit.lock`）为准。

CI 使用 `chickensoft-games/setup-godot` 安装 4.7.0-dev5，实际运行已确认输出 `4.7.dev5.official.a8643700c`。CI 校验精确版本并执行 `make check` 与 Whispering Forest 示例回归。

---

## 版本承诺

| 项目 | 当前值 | 说明 |
|------|--------|------|
| Godot | `4.7.dev5`（`4.7.dev5.official.a8643700c`） | 开发与 CI 测试的目标版本 |
| Addon | `0.1.0` | `addons/mkit/plugin.cfg` 中的插件版本 |
| Save schema | `2` | `SaveService.CURRENT_SCHEMA_VERSION` |

`0.x` 阶段仍允许删改未稳定 API，但需要在仓库根目录的 `CHANGELOG.md` 记录 public 行为变化。公共 addon API、存档结构、文档示例和 CI 目标版本应在同一次变更中保持一致。

---

## 按行独立掉落

[LootService.roll_independent](cookbook/08_loot_and_rewards.md#按行独立判定与复验) 是 0.x 的增量接口。复验要求引擎、抽样规则及有序表版本一致。原有加权抽取、奖励选项和死亡掉落事件无需迁移。SaveService schema 2 和战斗检查点 v1 均不变。

## 成员到指定点的查询

[CombatWorld 的点距离和线段遮挡查询](architecture.md#成员到指定点的查询) 是 0.x 的增量接口。现有选敌、移动接触与投射物判定保持不变。存档与战斗检查点均无需迁移。

## 区间属性批次预览

[CombatContext.project_stats_in_ranges](cookbook/03_health_and_stats.md#预览区间属性批次) 是 0.x 的增量接口。现有写入与验证方法的输入、返回字段和事件保持不变。存档与战斗检查点均无需迁移。

## 战斗检查点 v1

[单世界战斗恢复](architecture.md#战斗检查点与静默恢复) 是 0.x 的增量接口。检查点值版本独立于 SaveService envelope，schema 仍为 2。只支持相同引擎、数值精度和兼容的业务规则。观察用的 Actor、World 或 Flight 快照缺少续行依据，不能迁移为检查点。普通建域、发射及安装其他首延迟仍可用，只有符合 v1 相位与静止条件的世界可导出。

## 升级规则

- Godot 版本升级（dev 快照之间、patch 或 minor）都应先跑 `make check`。
- Godot 版本变化需要同步更新 `project.godot`、`.github/workflows/ci.yml`、`docs/getting_started.md`、`docs/readme.md`、`addons/mkit/README.md` 和 `addons/mkit/plugin.cfg`。
- 若存档 schema 升级，必须补 `_migrate_save_envelope()` 迁移测试，并在 `SaveService` 源码 `##` doc comment 中记录 envelope 变化，再运行 `make docs-api` 更新生成 reference。
