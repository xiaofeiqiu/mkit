# Recipe 02：玩家实体 + StateMachine + 输入命令  ·  难度 ★★☆  ·  预计 30 分钟

## 本篇结束后，你的项目新增了什么

玩家实体出现在场景中。按 WASD 发出 `move` 命令，玩家进入 Move 状态并移动；松开 WASD 发出 `stop_move` 命令，返回 Idle 状态。控制台打印状态切换日志。

## 前置

- 需完成：[Recipe 01](01_bootstrap.md)（Bootstrap 场景已跑通）
- 用到的概念：[concepts.md — 模型 1：标准管线](../concepts.md#模型-1标准管线时序图)

## 你负责 / mkit 负责

| 你写的 | mkit 处理的 |
|--------|------------|
| EntityRoot 场景树（默认布局） | `EntityContract` / `EntityRoot.get_component()` / `get_controller()` 语义入口 |
| `EntityIdentity` 设 `entity_id` | 自动生成唯一 ID（若留空）|
| 继承 `State`，实现 `handle_command` / `enter` / `exit` / `update` | 层级路由、LCA transition |
| 在 EntityRoot 的 `_configure_state_machine()` 注册状态并显式启动 | 完整装配后执行一次初始化 |
| 挂 `CommandReceiver`，按需设置 `receiver_id` | 接收命令并交给 `StateMachine`；按 id 路由时可自动注册到 `CommandService` |
| 发出 `GameCommand` → `CommandReceiver.receive_command` | 将命令交给同实体状态机入口 |

## 本篇路径

### Minimal path：只读取实体契约

1. 先按步骤 1 把玩家场景搭成固定结构：根节点 `PlayerEntity`，子节点包含 `EntityIdentity`、`CommandReceiver`、`Components`、`Controllers`、`Presentation`。
2. 在主场景里把玩家节点加入 `"player"` group，或把玩家拖到脚本导出的 `player_path`。
3. 新建一个临时检查脚本 `res://game/debug/player_contract_probe.gd`，挂到主场景：

```gdscript
extends Node

@export var player_path: NodePath

func _ready() -> void:
    var player := get_node(player_path)
    var identity := EntityContract.get_identity(player)
    var sm := EntityContract.get_state_machine(player)
    print("player id=", identity.entity_id if identity != null else "<missing>")
    print("state machine ok=", sm != null)
```

4. 运行后如果打印 `player id=player` 且 `state machine ok=true`，说明实体契约可读。
5. 这条路径只做读取和验证；不移动玩家、不创建 `GameCommand`、不进入 `CommandReceiver`。

### Standard path：本实体输入发给自己的 `CommandReceiver`

1. 按步骤 2 / 3 写好 `Idle` 和 `Move` state，并按步骤 1 在根脚本里注册状态、启动 `"Root/Idle"`。
2. 新建 `res://game/player/player_input.gd`，挂到 `PlayerEntity` 根节点，`_ready()` 里缓存自己的 receiver 和 identity：

```gdscript
extends Node

var _receiver: CommandReceiver
var _entity_id: String = "player"

func _ready() -> void:
    _receiver = EntityContract.get_command_receiver(self)
    var identity := EntityContract.get_identity(self)
    if identity != null:
        _entity_id = identity.entity_id
```

3. 在同一个脚本里读取 WASD，方向非零时发 `move`，方向归零时发 `stop_move`：

```gdscript
func _process(_delta: float) -> void:
    var direction := Input.get_vector("move_left", "move_right", "move_up", "move_down")
    if direction != Vector2.ZERO:
        _send_command(BuiltinCommands.MOVE, {"direction": direction.normalized()})
    else:
        _send_command(BuiltinCommands.STOP_MOVE)

func _send_command(command_type: String, payload: Dictionary = {}) -> void:
    if _receiver == null:
        return
    var command := GameCommand.create(command_type, _entity_id, _entity_id, payload)
    _receiver.receive_command(command)
```

4. 运行场景，按 WASD 应进入 `Move` state 并移动；松开后进入 `Idle` state。
5. 因为输入脚本已经挂在玩家身上，直接调自己的 `CommandReceiver`，不要经过 `CommandService`。

### Advanced path：只有目标 id 时才经过 `CommandService`

1. 先确认 `PlayerEntity/CommandReceiver.auto_register = true`，并且 `receiver_id` 是 `"player"` 或能从 `EntityIdentity.entity_id` 自动读到 `"player"`。
2. 剧情脚本、调试台或远程系统没有玩家节点，只知道目标 id 时，创建命令：

```gdscript
var command := GameCommand.create(
    BuiltinCommands.MOVE,
    "script",
    "player",
    {"direction": Vector2.RIGHT}
)
```

3. 调用命令服务路由：

```gdscript
var commands := Mkit.commands()
if commands != null:
    commands.dispatch(command)
```

4. 如果玩家开始向右移动，说明 `CommandService` 找到了注册的 `CommandReceiver`。
5. 如果脚本已经能拿到 `PlayerEntity` 节点，回到 Standard path 直接调用 receiver；`CommandService` 只解决“只知道 `target_id`”的问题。

## 步骤

### 步骤 1：构建玩家实体场景树

新建场景，根节点选 `EntityRoot`（或使用 CharacterBody2D 并附加 EntityRoot 脚本）。

**默认布局（模块通过 `EntityContract` 语义入口访问，布局仍应保持一致）：**

```
PlayerEntity  (EntityRoot / CharacterBody2D)
├── EntityIdentity        # export entity_id = "player"
├── CommandReceiver       # export receiver_id = "player", auto_register = true
├── Components/           # Node，暂时空着（Recipe 03 添加组件）
├── Controllers/          # Node，暂时空着
└── Presentation/         # Node，暂时空着（Recipe 13 添加动画）
```

给根节点附加以下脚本；不要创建状态机节点。状态脚本见步骤 2 / 3。

```gdscript
extends EntityRoot

func _requires_state_machine() -> bool:
    return true

func _configure_state_machine() -> bool:
    var sm := StateMachine.new(self)
    return (
        sm.add_state(State.new("Root", "Idle"))
        and sm.add_state(PlayerIdleState.new("Idle"), "Root")
        and sm.add_state(PlayerMoveState.new("Move"), "Root")
        and start_state_machine(sm, "Root/Idle")
    )
```

> receiver 在实体完整初始化并且状态机成功启动后才发布路由；无需机器的实体不必创建占位节点。

### 步骤 2：实现 Idle 状态

```gdscript
# res://game/player/states/player_idle_state.gd
class_name PlayerIdleState
extends State

func enter(_context: Dictionary = {}) -> void:
    if owner is CharacterBody2D:
        (owner as CharacterBody2D).velocity = Vector2.ZERO

func handle_command(command: GameCommand) -> bool:
    if command.command_type == BuiltinCommands.MOVE:
        return request_transition("Root/Move", {"direction": command.get_vector2("direction")})
    return false
```

### 步骤 3：实现 Move 状态

```gdscript
# res://game/player/states/player_move_state.gd
class_name PlayerMoveState
extends State

var _direction: Vector2 = Vector2.ZERO

func enter(context: Dictionary = {}) -> void:
    _direction = context.get("direction", Vector2.ZERO)

func update(_delta: float) -> void:
    var body := owner as CharacterBody2D
    if body == null:
        return
    body.velocity = _direction * 160.0
    body.move_and_slide()

func handle_command(command: GameCommand) -> bool:
    match command.command_type:
        BuiltinCommands.MOVE:
            _direction = command.get_vector2("direction")
            return true
        BuiltinCommands.STOP_MOVE:
            return request_transition("Root/Idle")
    return false
```

### 步骤 4：发出输入命令

在主场景或玩家 Controller 脚本中处理输入，发出 `GameCommand`：

```gdscript
# res://game/player/player_input_controller.gd
extends Node

var _receiver: CommandReceiver = null
var _was_moving: bool = false


func _ready() -> void:
    _receiver = EntityContract.get_command_receiver(self)


func _process(_delta: float) -> void:
    if _receiver == null:
        _receiver = EntityContract.get_command_receiver(self)
    if _receiver == null:
        return
    var dir := Vector2.ZERO
    if Input.is_key_pressed(KEY_A):
        dir.x -= 1.0
    if Input.is_key_pressed(KEY_D):
        dir.x += 1.0
    if Input.is_key_pressed(KEY_W):
        dir.y -= 1.0
    if Input.is_key_pressed(KEY_S):
        dir.y += 1.0
    if dir != Vector2.ZERO:
        var cmd := GameCommand.create(BuiltinCommands.MOVE, "player", "player", {"direction": dir})
        _receiver.receive_command(cmd)
        _was_moving = true
    elif _was_moving:
        var cmd := GameCommand.create(BuiltinCommands.STOP_MOVE, "player", "player")
        _receiver.receive_command(cmd)
        _was_moving = false
```

将 `PlayerInputController` 挂到主场景或玩家实体的子节点。

### 步骤 5：将玩家实体加入游戏场景

在游戏场景中实例化玩家实体，放置在可见位置，并保存场景（例如 `res://game/main.tscn`）。确认 Bootstrap 的 `modules` 包含 `scenes`，再将 `initial_scene_path` 设为该游戏场景的路径。运行 Bootstrap，看到 `[mkit] application ready: entered res://game/main.tscn` 后即可测试玩家。

## 运行验证

按 F5 运行，按 WASD：

- 玩家节点应移动（Move 状态的 `move_and_slide` 生效）
- 松开 WASD 后停止移动
- 通过 `EntityContract.get_state_machine(player).get_current_path()` 或 DebugOverlay 观察当前状态路径

在 `PlayerIdleState.enter` 或 `PlayerMoveState.enter` 添加 `print` 可确认状态切换：

```gdscript
func enter(context: Dictionary = {}) -> void:
    print("Enter Idle")
```

## 字段参考

### EntityIdentity

| 字段 | 类型/默认 | 含义 | 什么时候改 |
|------|----------|------|-----------|
| `entity_id` | String | 运行时实体 id；存档、命令路由、事件归因都用它定位实体。留空时自动生成唯一 id | 长期实体（玩家、Boss）填稳定值（见步骤 1）；一次性小怪可留空 |
| `definition_id` | String = "" | 绑定的 `EntityDefinition` id；由 `EntitySpawner` spawn 时自动写入（[Recipe 07](07_room.md)），任务"击杀某种敌人"按它匹配 | 手摆的实体想参与定义匹配时手填 |
| `display_name` | String = "" | UI 显示名，不参与路由 | 需要在 UI 上显示实体名时 |
| `faction` | String = "neutral" | 阵营标识；`HitboxComponent.target_factions` 过滤、AI 敌友判断都读它 | 玩家 `"player"`、敌人 `"enemy"`（[Recipe 04](04_attack_action.md)）|
| `tags` | Array[String] = [] | 标签集合，供条件筛选、事件追踪、UI 分组 | 自定义 Condition / 查询要按标签过滤时 |

### StateMachine / State

| API | 语义 |
|---|---|
| `StateMachine.new(owner)` | owner 为可选弱引用 |
| `add_state(state, parent_path)` | 父先于子注册，首次成功启动后冻结 |
| `start(path)` | 显式启动，须检查返回值和 `is_faulted()` |
| `State.new(id, initial_child_id)` | 局部 ID 与可选直接默认子状态 |
| `request_transition(path, ctx)` | hook 内入队；返回接受不代表最终转换成功 |

### CommandReceiver

| 字段 | 类型/默认 | 含义 | 什么时候改 |
|------|----------|------|-----------|
| `receiver_id` | String = "" | `CommandService.dispatch(target_id, ...)` 按它路由命令；留空时 `_ready` 自动取 `EntityIdentity.entity_id` | 跨实体按 id 发命令（AI 指挥单位、剧情控制 NPC）且想用别名时显式填 |
| `auto_register` | bool = true | runtime ready 时是否自动注册到 `CommandService`；关掉后该实体收不到按 id 路由的命令，只能直接调 `receive_command()` | 临时实体不想占用全局 id 注册表时关掉 |

## 常见错误

| 现象 | 原因 | 修复 |
|------|------|------|
| 命令发出但状态没切换 | `CommandReceiver` 缺失，或 `State.handle_command` 未处理该类型 | 确认实体有 `CommandReceiver`，并检查当前 State 的 `handle_command` |
| `CommandService.dispatch` 返回 `false`（仅按 id 路由时） | `target_id` 为空或 `CommandReceiver` 未注册到 `CommandService` | 检查 `receiver_id` / `auto_register`，且 Bootstrap 先于玩家场景运行 |
| 玩家不移动 | `CharacterBody2D` 未调 `move_and_slide()` | 在 `update()` 中调用 `body.move_and_slide()` |
| `StateMachine` 找不到初始状态 | 启动路径或默认子路径拼错 | 路径格式为 `"Root/Idle"`（与状态 `id` 一致，用 `/` 分隔）|
| `handle_command` 返回 true 但没跳转 | `request_transition` 的路径不存在 | 确认目标 State 已注册且 `id` 正确 |

## 延伸阅读

- [StateMachine ref](../generated/html/classes/StateMachine.html) — transition 路由、can_enter/can_exit、blackboard
- [State ref](../generated/html/classes/State.html) — 所有可 override 的方法
- [GameCommand ref](../generated/html/classes/GameCommand.html) — 创建命令、payload 读取
- [CommandService ref](../generated/html/classes/CommandService.html) — 按 id dispatch、注册/注销
- [pipeline.md — Command Dispatch](../pipeline.md#3-command-dispatch) — 命令分发完整时序图
- [pipeline.md — HFSM Transition](../pipeline.md#4-hfsm-transition) — 状态切换时序
