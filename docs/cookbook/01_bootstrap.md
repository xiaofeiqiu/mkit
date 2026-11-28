# Recipe 01：游戏启动，services 在线  ·  难度 ★☆☆  ·  预计 15 分钟

## 本篇结束后，你的项目新增了什么

运行场景后，控制台打印 `[mkit] GameBootstrap modules: …` 与 `[mkit] GameBootstrap services: …`，无报错。游戏框架已启动，组合内的服务就绪。

## 前置

- 需完成：[getting_started.md](../getting_started.md)（Godot 4.x，`addons/mkit/` 已启用，`ServiceRegistry` 已加 autoload）
- 用到的概念：[concepts.md — 模型 3：内容注册与查询](../concepts.md#模型-3内容注册与查询contentservice--resourcedatabase)

## 你负责 / mkit 负责

| 你写的 | mkit 处理的 |
|--------|------------|
| 新建 Bootstrap 场景，挂 `GameBootstrap` 节点（或它的小子类） | 解析 `modules`、补齐依赖、按拓扑顺序创建并初始化服务 |
| 设 `modules`（要用的模块 id） | 组合中的服务交给 `ServiceRegistry` 拥有；失败时撤销本次启动 |
| 设 `resource_databases` 数组 | 加载并校验所有 ContentDefinition |
| 设 `initial_scene_path` | 启动成功后请求进入游戏场景，确认进入后打印 application ready |
| （可选）覆写 `_register_modules()` 登记 `MkitModules` 或自己的模块 | 其余启动步骤 |

## 本篇路径

### Minimal path：只启动服务和内容

1. 先在文件系统里创建 `res://data/main_database.tres`，类型选 `ResourceDatabase`，`database_id` 填 `"main"`。
2. 新建 `res://game/bootstrap.tscn`，根节点用 `Node`，脚本选择 `GameBootstrap`；`modules` 先留空（只组合 core）。如果本项目马上要用 combat / quest / shop 等模块，按步骤 2 方式 B 写一个登记 `MkitModules` 的小子类，并在 `modules` 中列出它们。
3. 在 Inspector 里把 `resource_databases` 增加一项，拖入 `res://data/main_database.tres`；`initial_scene_path` 暂时留空。
4. 给 bootstrap 根节点临时加验证脚本，运行后打印注册服务：

```gdscript
func _ready() -> void:
    super._ready()
    print(ServiceRegistry.get_owned_service_ids())
```

5. 运行 `res://game/bootstrap.tscn`，看到 `events`、`content`、`random`、`ids`、`save`、`time`、`wall_clock`、`actions` 出现在输出里，就说明本篇完成。

本篇还没有实体输入、AI、`CommandReceiver`、`CommandService` 或 `GameAction`；这些从 Recipe 02 开始进入。

## 步骤

### 步骤 1：创建 ResourceDatabase

1. 在编辑器的文件系统面板，右键 → New Resource → 选 `ResourceDatabase`
2. 保存为 `res://data/main_database.tres`
3. 在 Inspector 中：
   - `database_id` = `"main"`
   - `resources` 暂时留空（后续 Recipe 会添加内容）

`ResourceDatabase` 有两种放内容的方式，可以混用：

| 字段 | 用法 | 什么时候用 |
|------|------|-----------|
| `database_id` | 数据库自身的稳定 id，只用于区分来源和排查重复配置 | 每个数据库都填一个短 id，如 `"main"`、`"dlc_1"` |
| `resources` | 直接拖入 `.tres` Resource；编辑器会保存硬引用 | 入门、少量内容、希望在 Inspector 里直接看见资源时用 |
| `resource_paths` | 填 `res://.../*.tres` 路径字符串，启动时由 `ResourceDatabase.get_all_resources(errors)` 延迟加载 | 内容很多、想用文本 diff 管理路径、或不想逐个拖资源时用 |

两者最终都会交给 `ContentService` 注册。`resource_paths` 中每项必须是可成功加载的资源路径（不支持通配符）。加载失败或空路径不会注册，但会作为包含数据库来源、索引和路径的错误进入 `ContentService.validate_all()`；null 数据库同样是错误。建议启用 `fail_on_content_errors`，此时启动在 CONTENT 失败、回滚服务且不读档或进入场景；关闭该选项仍会报告错误，保留有效资源和 `content_errors`。

### 步骤 2：创建 Bootstrap 场景

1. 新建场景 → 根节点选 `Node`（或继承 `GameBootstrap`）
2. 在根节点上附加脚本（或直接选 `GameBootstrap` 作为脚本类型）

**方式 A：直接挂 GameBootstrap（推荐入门）**

在场景根节点选 Script → 选 `GameBootstrap`（内置类）即可，无需写代码。

然后在 Inspector 配置：
- `resource_databases` → 添加 `res://data/main_database.tres`
- `initial_scene_path` → 留空（此阶段只验证启动）
- `modules` → kernel 模块（effects、commands、scenes、pool、audio）可以直接列出；modules 层的模块需要方式 B

**方式 B：继承 GameBootstrap（内置 gameplay 模块或自定义服务）**

```gdscript
# res://game/bootstrap/my_bootstrap.gd
extends GameBootstrap

func _register_modules(catalog: ModuleCatalog) -> void:
    MkitModules.register(catalog)                       # combat、quest、shop……
    catalog.add(MkitModule.define("my_game", ["combat"], {"my_svc": MyCustomService}))
```

然后在 Inspector 中设 `modules = ["my_game", "quest"]`，依赖（combat、effects…）自动补齐。

### 步骤 3：添加启动验证代码

在场景根节点（或继承类）添加以下验证，确认服务就绪：

```gdscript
# res://game/bootstrap/my_bootstrap.gd
extends GameBootstrap

func _ready() -> void:
    super._ready()     # 触发 boot()
    _verify_services()


func _verify_services() -> void:
    var ids := ServiceRegistry.get_owned_service_ids()
    print("=== mkit services online ===")
    for id in ids:
        print("  [OK] %s" % id)
    print("============================")

    # 如果需要在首屏显示服务列表：
    if ServiceRegistry.get_port(ContentService.SERVICE_ID) == null:
        push_error("ContentService missing — check GameBootstrap setup")
```

### 步骤 4：将 Bootstrap 场景设为主场景

编辑器 → Project Settings → Application → Run → Main Scene → 选 Bootstrap 场景。

## 运行验证

按 F5 运行。控制台应输出：

```
[mkit] GameBootstrap modules: core
[mkit] GameBootstrap services: events, content, random, ids, save, time, wall_clock, actions
=== mkit services online ===
  [OK] events
  [OK] content
  [OK] random
  [OK] ids
  [OK] save
  [OK] time
  [OK] wall_clock
  [OK] actions
============================
```

无 `push_error` 或 `push_warning` 输出即为成功。列在 `modules` 中的模块（及其依赖）的服务会按初始化顺序追加在后面；启动失败时控制台打印 `[mkit] GameBootstrap failed at <步骤>: <原因>`。

## 常见错误

| 现象 | 原因 | 修复 |
|------|------|------|
| `ServiceRegistry autoload is missing` | 未将 `ServiceRegistry` 加为 autoload | Project Settings → AutoLoad → 添加 `addons/mkit/kernel/services/service_registry.gd`，命名为 `ServiceRegistry` |
| `Content validation failed` / `failed at CONTENT` | 数据库路径加载、注册或内容校验失败 | 按诊断修复缺失/损坏路径、空或重复 ID、无效引用；严格模式下不会启动 |
| `initial_scene_path ... points to the scene that already contains this GameBootstrap` | Bootstrap 场景的 `initial_scene_path` 指向了自身 | 将 `initial_scene_path` 改为另一个场景，或留空 |
| `ServiceRegistry.get_port(ContentService.SERVICE_ID)` 返回 null | 在 `_ready` 中过早访问服务（Bootstrap 还未执行）| 确保 Bootstrap 场景是第一个运行的场景 |

## 延伸阅读

- [ServiceRegistry ref](../generated/html/classes/ServiceRegistry.html) — 注册、获取、检查服务的完整 API
- [GameBootstrap ref](../generated/html/classes/GameBootstrap.html) — 启动时序的所有 override 点
- [ResourceDatabase ref](../generated/html/classes/ResourceDatabase.html) — 内容数据库结构
- [pipeline.md — Runtime Bootstrap](../pipeline.md#1-runtime-bootstrap) — 启动时序完整流程图
