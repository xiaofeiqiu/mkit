# Compatibility

Mkit 当前目标 Godot 版本是 **Godot 4.7.dev5**（`godot --version` 输出 `4.7.dev5.official.a8643700c`）。本仓库的 `project.godot` feature tag 和入门文档以这个版本为准；使用方项目以自己锁定 mkit 时记录的引擎版本（例如 Petbound 的 `mkit.lock`）为准。

CI 使用 `chickensoft-games/setup-godot`，它只文档化了 stable、beta、rc 版本格式，能否安装 dev 快照**尚未验证**；CI 结果不能作为 4.7.dev5 已验证的证据，本地 `make check` 是唯一已验证的检查。

---

## 版本承诺

| 项目 | 当前值 | 说明 |
|------|--------|------|
| Godot | `4.7.dev5`（`4.7.dev5.official.a8643700c`） | 开发与本地测试的目标版本；CI 能否安装该版本未验证 |
| Addon | `0.1.0` | `addons/mkit/plugin.cfg` 中的插件版本 |
| Save schema | `2` | `SaveService.CURRENT_SCHEMA_VERSION` |

`0.x` 阶段仍允许删改未稳定 API，但需要在仓库根目录的 `CHANGELOG.md` 记录 public 行为变化。公共 addon API、存档结构、文档示例和 CI 目标版本应在同一次变更中保持一致。

---

## 升级规则

- Godot 版本升级（dev 快照之间、patch 或 minor）都应先跑 `make check`。
- Godot 版本变化需要同步更新 `project.godot`、`.github/workflows/ci.yml`、`docs/getting_started.md`、`docs/readme.md`、`addons/mkit/README.md` 和 `addons/mkit/plugin.cfg`。
- 若存档 schema 升级，必须补 `_migrate_save_envelope()` 迁移测试，并在 `SaveService` 源码 `##` doc comment 中记录 envelope 变化，再运行 `make docs-api` 更新生成 reference。
