# 战斗检查点与静默恢复

**独立技术设计候选** · Petbound WS1-M09-S02 的上游依赖，覆盖 S06 所需的 G-11 战斗域恢复，服务 M09-AC05、06。本文和[索引](README.md)是本次交付。尚未实现，现有 API 仍以源码 `##` 为准。设计与下列实施验收均为 Review + Verification，`Manual Acceptance Required: No`。

## 1. 调用方与范围

MKit `22427259639252179a8cffb70cbfa1fa6a48e56d`，Godot `4.7.dev5.official.a8643700c`。Petbound `8d8104154773b07ef484c3c33ebfad36fb891953` 的 [lock](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/8d8104154773b07ef484c3c33ebfad36fb891953/petbound/mkit.lock) 指向该提交，两仓 addon 树均为 `ea3c65d11ddf636291300157798d9684d3563eac`。

- [M09-S01 §6](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/8d8104154773b07ef484c3c33ebfad36fb891953/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M09_S01_Technical_Design.md)、[M09 计划](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/8d8104154773b07ef484c3c33ebfad36fb891953/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M09_Dungeon_Objectives_And_Blessings.md) 要求保存后从原逻辑时刻 T 续行。使用时刻、局部 ID、命名随机流均一致的新 Simulation，后续输入须产生与连续运行一致的事实及先后顺序。
- [M02-S01 §5](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/8d8104154773b07ef484c3c33ebfad36fb891953/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M02_S01_Technical_Design.md)、[M03-S01](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/8d8104154773b07ef484c3c33ebfad36fb891953/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M03_S01_Technical_Design.md) 与 [PetboundCombatRun](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/8d8104154773b07ef484c3c33ebfad36fb891953/petbound/game/gameplay/combat/petbound_combat_run.gd) 确定接缝。游戏层拥有局与遭遇身份、世界代次、运动锁存、施放与激活关联、跨攻击和发射的共用序位、状态台账、暂停、日志、持久事务及驱动。上层还须验证冻结定义、策略版本、跨域引用与计数，保证没有未交接的结果或可重试的命中。
- 沿用[架构](../architecture.md)的 Game → combat → Kernel。v1 仅处理一个 Simulation 中唯一战斗域、一个现存 Context、一个现存 World 和单一周期调度。覆盖过去已退休的对象留下的计数，不恢复旧对象。无多世界调度、任意任务/回调保存、历史回放、运行中回滚、档案选取、玩法配置推导、空间查询或属性预览。独立的 `StatusLedger.snapshot/restore` 仍由调用方组合。

### 现有能力与选择

[CombatRuntime](https://github.com/xiaofeiqiu/mkit/blob/22427259639252179a8cffb70cbfa1fa6a48e56d/addons/mkit/modules/combat/simulation/combat_runtime.gd) 的 `attach` 只能认领一次，`create_actor` 消耗新号，`read_actor` 缺少属性来源、生命周期和上限策略。[CombatWorld](https://github.com/xiaofeiqiu/mkit/blob/22427259639252179a8cffb70cbfa1fa6a48e56d/addons/mkit/modules/combat/simulation/combat_world.gd) 的 `snapshot` 缺原登记时间和水位，`Flight.read` 也缺原始方向、射程、阵营和累计运动时间。用出生、发射或重新写属性补齐会改变身份、首接触、生命或发布记录，见 §6 的实测。重演全局则需永久保存所有输入、抑制历史外部效果，工作量随已过时长增长。

选择在 **CombatRuntime 一次导出、一次构建新域**。各记录由所属类型编码和校验，继续复用 StatBlock、ActorLife、CombatWorld 的唯一算法。独立校验、导入和导出共用同一组值约束。无 Kernel 反向依赖、通用对象序列化器或逐字段写入接口。

## 2. 公开契约与静止边界

以下均为 CombatRuntime 的候选同步方法，返回新 Dictionary。调用方串行独占相关对象，保持参数稳定。签名中的对象和 Callable 是当前进程的入参，只有 `data` 可持久化。

| 方法 | 成功结果 |
| --- | --- |
| `export_checkpoint(world: CombatWorld, activations: Dictionary)` | `{ok:true, data}`。对确切世界一次取值，不暂停或修改原局。 |
| `static validate_checkpoint(data: Variant)` | `{ok:true}`。档案校验可在没有 Simulation、策略、任务或任何业务句柄时完成 §3–4 的纯值检查。无授权效力，不缓存候选。 |
| `static restore_checkpoint(sim: Simulation, parent: TaskScope, policy: Callable, types: PackedStringArray, admits_input: Callable, data: Variant)` | `{ok:true, runtime, context, world, actors, members, flights, activations}`。前三项对象为新域、唯一上下文与世界。后四项是独立字典，Actor 和 Member 分别按原 actor_id，Flight 按原 int 序号，激活凭据按原 String 键。无 tick、订阅或待交回执。 |

失败只返回 `{ok:false, reason:String}`。按下列先后顺序取首个适用类别，细项不形成额外错误码。

1. 导出先查 `inactive`（域、上下文、流、作用域或世界失效、对象不属于本域），再查 `busy`（推进含完成交接、发布、写入、dispatch、drain 或仍有未清的段内工作），再查 `unsupported`（不符合下述单世界模型、调度、策略或脚本条件），然后 `outstanding_hit`、`invalid_activations`，最后做共同值校验。
2. 校验与导入先查顶层为字典且有 int 版本，错型或缺键为 `invalid_value`，非 1 为 `unsupported_version`。其余形状、编码、字段、引用、派生关系或数值错误均为 `invalid_value`。导出生成的值也须通过同样检查。
3. 导入随后检查 `invalid_owner`（目标容器、父 scope、空闲状态或队列不合法），`invalid_callbacks`（策略、类型列表或输入门不匹配），`state_mismatch`（T、seed、计数、命名流不符），`scope_failed`（候选子树装配失败），最后 `domain_unavailable`（无法取得唯一认领）。失败不泄露半个域。

**导出条件**

- 原域健康、未关闭且无故障，唯一 Context 的原借用流仍是注册表中同一对象。上下文、世界、成员仍在本时钟的对应活子树内。输入世界必须与 Context 当前 Record 的确切句柄一致。空成员表允许。可以暂停。策略与已配置的输入门都仍有效，StatDefinition 与 StatModifier 只支持原版脚本，先按 `StatBlock._has_only_builtin_stat_scripts` 的方式检查，禁止调用派生实现。
- 已结束一次完整操作，`clock.is_advancing()`、`events.is_publishing()`、Runtime 写锁及世界分派、排空标志均为假。段事件、延后失效队列空，接触游标已释放。上一步留下的已提交标志、扫描索引和计算缓存无续行意义。只剩该世界的一个有效周期任务，`tick.is_pending()`、dispatch 有效且零参数，根 `pending_count() == 1`，`next_due_ms()` 符合 §3。无同刻尾项。调用方保证所有格点均按原契约执行，未来没有依赖旧时钟任务号、同刻预算前缀或插入顺序的行为。
- Runtime 的 `_issued` 必须为空，含未提交、失败可重试和可返回 DUPLICATE 的 Hit 都不能跨界。已交接的命中由持有人依原协议释放或随激活结束失效。导出绝不擅自结束激活、释放命中或丢弃重试资格。
- 传 `{稳定非空白 String: 原激活 token}`，与该 Context 的活激活集合逐对象双射，空集传空表。拒绝漏项、重复使用同一 token、外域或已撤销凭据。激活在 MKit 没有来源 Actor 或 Flight 字段。上层负责一个激活被哪些对象共用、死亡后待清扫等语义，不能按对象数量复制激活。

## 3. v1 值格式与不变量

只接受无环 Dictionary（键必须为 String）、Array、String、bool、规定的 int 和 null。各层字段恰为下列集合，不接受别名、额外键、默认补缺、隐式数值转换、StringName、对象或任意嵌套负载。按固定结构检查后再构建内部对象，拒绝时也不调用输入提供的脚本。字典比较忽略键序，数组次序有意义。所有容器与调用方双向隔离，重复引用按独立值处理。

- 版本、枚举、ID 计数为安全整数 int。磁盘 JSON 解码器在外层先用 `SaveData.read_int` 精确还原这些整数。毫秒、种子、流位置、优先级和世界序号用 `SaveData.read_decimal` 认可的规范有符号 int64 十进制串。时间与序号非负，时间相加先查上溢。
- F 为有限 IEEE 754 binary64 的 16 位小写十六进制串，V 为两个有限 binary32 分量的 8 位串组成的数组 `[x,y]`，Rect2 用 `[position:V,size:V]`。均从最高有效字节起写，逐位保留负零和次正规数，拒绝非规范编码或原精度回写不一致。定义中特有的缺省与无界用下述 null 表达。字符串原样匹配，要求非空白处按 `strip_edges()` 判空，不修剪存值。

| 层 | 字段和校验 |
| --- | --- |
| 根 | `version=1, time_ms, seed, ids, streams, stream_id, damage_types, guarded, activation_keys, actors, world`。T 为 time_ms。seed 取 Simulation 的 random.seed_value。 |
| Simulation 见证值 | `ids` 为 IdSequence.to_save_data 的全表，非空白前缀映射到 0…SaveData.MAX_SAFE_INT。`streams` 为 RandomStreams.to_save_data 的全表，每个非空流名对应且仅对应 `{seed,state}`。沿用两容器合法域并严格检查类型。`stream_id` 是 Context 的确切非空流名且必须在表内。只支持显式命名流，默认生成器的位置不在契约内。保留未使用过的已登记流、过往 actor/hit/operation/event 等全部原计数和缺省前缀的缺席。 |
| 域与 Context | `damage_types` 是 attach 的非空、逐项非空白且无重复的 String 数组，保持原顺序。`guarded` 为是否设置 admits_input 的 bool。`activation_keys` 为按 Godot String 升序且无重复的非空白键数组。 |
| actors 行 | `actor_id, lifetime, bound, stats, modifiers, max_id, max_policy, hp`。actor_id 为规范 `actor_N`，N 从 1 到 ids.actor，行按 N 严格升序。缺 actor 前缀只允许空表。lifetime 仅为 `"runtime"` 或 `"context"`，bound 为是否绑定此 Context 的 bool。包含死者和未绑定者。已退休 Actor 不出行，允许缺号和高水位大于现存最大号。 |
| world | `opened_ms, period_ms, next_due_ms, bounds, obstacles, attack_sequence, flight_sequence, members, flights`。布局按原顺序保留 bounds 和 `{id,rect}` 障碍行，复用 `_valid_layout` 的有效矩形、非空唯一 ID 和精确包含检查。两种成功水位从 0 起独立保存，包含攻击落空、已结束和取消的飞行，允许跳号与 int64 最大值，不从存活行推回。 |

### 属性与生命

每个 Actor 一份有序 `stats` 数组，按 StatBlock 原声明顺序，行字段如下。

- `stat_id, required, default_value, min_value, max_value, min_inclusive, max_inclusive, min_policy, max_policy, base, effective`。声明使用 StatDefinition 同名字段和类型，required 和两个 inclusive 字段为 bool，策略为合法枚举。default_value、min_value、max_value 为 F 或 null，null 分别仅表达未给默认值、无下界、无上界。base、effective 为 F，含已填入可选默认值的实际基础值。只保存计算所需的声明，显示标签、Resource 路径和脚本不参与。禁止重复 stat_id 或非法域。
- `modifiers` 取完整 `modifiers_snapshot()` 次序，按 (stat_id, priority, source_id, modifier_id) 严格升序。字段为 `source_id, stat_id, modifier_id, operation, priority, value, remaining_duration, restored_by_owner, tags`。value 与 remaining_duration 为 F，restored_by_owner 为 bool，tags 为保持原序且允许重复的 String 数组。无论标记为何，都要保留实际已提交来源。按 (source_id, stat_id, modifier_id) 验证唯一，不能因优先级不同放宽。
- 在隔离对象上以完整定义和 base 一次 `StatBlock.configure`，按来源分组一次向**未绑定生命**的 block 提交所有修饰，沿用 `apply_batch` 的合法性、排序、乘法下溢与截断。空来源不做修改。核对每个 effective 的位模式。唯一的重建歧义是无修饰的负零基础值，初始化可能保留 −0，曾求值后可变成 +0。仅此时允许配置结果或同一 `_evaluate` 在空来源上的结果，保留匹配的实际位模式。禁止任意覆盖计算值。
- `max_id` 指向已声明的有效正上限，max_policy 为 ActorLife.MaxPolicy 枚举，hp 是 0 到该上限内的实际 F。最后一次 `ActorLife.configure(block, max_id, hp, max_policy, true)`，死亡仅由 HP 为零决定。无初始满血、恢复治疗或上限变动重放。此后所有读取、来源撤销与上限变化继续走原对象关系。

### 时间、成员和登记历史

v1 的原世界在 W = opened_ms 打开并同时安装首延迟等于周期 P 的 tick。首次到期 W+P，后续每 P 毫秒一次。保存时 W ≤ T，P > 0，`L = T − ((T − W) % P)`，`N = next_due_ms = L + P`。要求 N 和 N+P 均可表示以满足 `install_tick`，实际下一到期与之吻合。W 是初始化或原世界打开时刻，L 是最近已完成格点（初始为 W）。新增只读内部记录保留 W 和原装配是否满足该条件，在恢复后仍沿用原 W。其他首次延迟的普通世界继续可用，超出 v1 保存范围。

`members` 按当前有效登记的插入顺序，行 `{actor_id, registered_ms, spawn, position, facing, faction, half_extents, hurt_radius}`。一个已绑定 Actor 最多一行，已死且尚未移除者仍要保留，`eligible` 仍为假。登记时刻在 [W,T] 内且不递减，faction 非空白。几何向量均为 V，hurt_radius 为正 F。为保留出生校验依据，Entry 增记本次登记的原中心 spawn。

1. 原 spawn 按 `register` 的 `_fits_layout` 校验，阻挡盒和受击圆均可表示且完整入界，盒子不穿障碍。半尺寸每轴为正。若尚无可参与的运动提交（L=W 或登记晚于 L），当前位置必须逐位等于 spawn。
2. position 按 `_prepare_motion` 的提交后条件校验，两形仍可表示，**只有阻挡盒**须在界内且不穿障碍。可贴面，圆可越界。facing 要求有限且 `is_normalized()`，直接取原位模式，禁止重新归一。恢复不调用 `register`。从原 actor_id 数字后缀恢复 ordinal，重建双向索引和新的世界代标识。保留原 registered_ms，下一段仍按 `registered_ms <= L` 筛选目标，不能用 T 覆盖。

## 4. 在途飞行

`flights` 只存仍在 World 活表的 Flight，序号严格递增。已结束者只有水位和上层已交接记录，不导入终态句柄。每行恰含以下字段。

| 字段 | 约束 |
| --- | --- |
| `sequence, source_id, at_ms` | 1 ≤ sequence ≤ flight_sequence。来源必须是当前表中已绑定且存活的确切成员。registered_ms ≤ 发射时刻 A ≤ T。行按发射时间不递减。 |
| `origin, raw_direction, speed, travel_range, lifetime_ms, factions` | 原点和原输入方向为 V。speed、travel_range 为正 F，寿命为正毫秒。按原发射几何校验原点在闭地图内、不在障碍内部，允许触面。factions 为 String 升序、去重、逐项非空白的允许阵营，可为空。 |
| `elapsed_ms, last_step_ms, position, remaining_range, remaining_lifetime_ms` | 累计完整运动毫秒、最后处理毫秒、已提交 V、余程 F、已提交时剩余寿命。作为一致性校验，不能据此截短原轨迹、重置射程或延长寿命。 |

**速度**　在新发射成功时由 InFlight 另存 raw_direction。抽取 `launch` 的无副作用计算，共用原始非零方向按最大分量缩放、binary64 求长、各分量先除长度后乘速度的顺序。拒绝非法或两分量同为零的速度。由此重建同一显示方向和实际 `vx,vy`。不从已取整的 `Flight.read().direction` 再归一，也不拿该 Vector2 乘速度。复用 `projectile_number.gd` 由实际分量重建精确速度平方、射程及加速计算所需值，证书可按原算法重建或回退精确路径。

**相位**　只校验已完成的段。对于活行要求下列等式成立。

- 截止 D = A + lifetime_ms，须可表示且 D > L。最后处理时刻 S = max(A,L)，remaining_lifetime_ms = D − S。**允许 D ≤ T**，此时到期尚未在段末消费。不得导入时结束，也不得把 D 改成 T 加剩余寿命。
- 累计运动 E = `((L − A) / P) * P`（A ≤ L 时做非负整数除法，否则为 0）。发射在段中时，直到下一个格点才开始完整运动。E 为 0 时仍为原点、完整射程，即使起点触面也不提前判定。
- E > 0 时，用 `projectile_segment.gd` 为核验构造自原点起、累计初值 0、长度 E 的一段，直接检查固体和射程。若闭段内按现有 `solids` 或 `cutoff` 已产生终点则拒绝，包含端点相等。先查精确条件再投影。按原精确路径核对 `position = origin + (vx,vy) × E / 1000` 及 `remaining_range = travel_range − √(speed²_per_ms × E²)` 的最终舍入位。正的实际余程有可能舍入成零，不能据显示读数判过期。无逐毫秒或逐历史格点回放。
- 不从当前目标位置倒推过去的接触，也不要求当前读数能证明完整历史。没有历史轨迹时不能由框架识别所有内部自洽的篡改。外层核实原局、版本、内容、成员与激活的所属关系以及所有历史水位和台账。下段从 E、原始路径和截止继续，以新 Member 关联原登记，重新计算同一全局接触排序并按原协议逐项排空。禁止保留上一段轨迹、游标或已消费事件。

## 5. 装配、所有权与失败

1. 调用方创建相同种子、同任务预算的新 Simulation。独占、未发布、无驱动、无订阅和完成回调，无既有任务或暂停。先验证并加载已采纳的完整局部 ID 和命名流，空队列一次推进到 T，建立新的业务父 scope。上述准备和后续恢复暂停、预算与观察均由调用方负责。不得在原局或在线的共享 Simulation 上试装，不反序列化默认 RNG，也不通过回拨 ID 补偿初始化。
2. 导入独立重验数据。检查原版 Simulation、TaskScope、容器健康、时钟不在推进栈内且无暂停、总线不在发布中、根队列为空、`clock.owns_active_scope(parent)`。检查新策略有效且恰收两个参数，types 匹配原序列，原输入门存在时必须提供有效单参数谓词，否则传空 Callable。检查 T、默认种子、两份 `to_save_data()` 全表逐值相同，借用已存在的指定命名流。不能自行建流、补前缀、抽样或修改计数。调用方检查新业务父 scope 在重建树的位置、策略与谓词语义和外层身份。导入不运行任何用户回调。
3. 在私有候选上生成全新的 Actor、Context、World、Member、Flight 和激活 token。重建 `parent → context → world → 各 member` 子树、私有记录、弱回指与真实生命周期绑定。沿用原 ID 串和已验证值，不调用新建 Actor、命中、发布或发射命令。新域无 Hit、观察者、任务或本地总线历史重放。所有失败点安排在认领之前，失败时取消仅本次创建的子树并释放临时引用。最后复用 `sim.try_claim_runtime_domain(&"mkit.combat")` 作为唯一提交点，复用 attach 的初始化逻辑，成功后只返回已装妥的对象。不得先 attach 再尝试回滚不可逆的认领。
4. 新域在**等待 tick 安装**期间只允许读取与安全关闭、退休，以及在原 T 调用返回世界的 `install_tick(P, N−T, dispatch)`。Runtime 写门保持关闭，安装使用本世界专门的空闲检查，仍须满足现有时钟与回调校验、根队列为空、尚无暂停。错误周期、延迟或回调返回 false，未排程可纠正。成功后只增加一个 order −1 周期任务并解除写门，保持原 W，不能重复安装。上层在安装前完成对象映射，期间不推进、对外登记或执行玩法。安装后再重挂订阅、暂停和驱动，按原业务顺序接入。安装前若关闭世界或退休该 Context，候选作废，只允许继续清理和关闭 Runtime。
5. 任何导出、校验或导入拒绝均不消费 ID、随机、激活、认领或时间，不更改原句柄、生命、队列、父子关系、订阅、缓存或事件前缀。导入成功也不发事实、不消耗业务号、不推进时间、不装 tick。导入成功后若外层校验、调度或绑定失败，逆序关闭新 Runtime、释放业务作用域、dispose 候选 Simulation，重试另建新实例。不能释放认领复用同一实例。旧局由其原 owner 单独退休。
6. 所有新对象仍按确切实例鉴权。改写返回字典、输入或导出值不改变内部记录，旧句柄或同号的其他域不能提交。原本不具写权限的快照与 ID 仍无写权限。世界关闭、来源失效、解绑、退休、激活结束和父 scope 取消沿用[原有语义](../architecture.md)，同一逻辑 ID 在不同实例中没有共享生命周期。

## 6. 证据与可执行验收

### 基线可行性

对照[现有测试](https://github.com/xiaofeiqiu/mkit/blob/22427259639252179a8cffb70cbfa1fa6a48e56d/test/unit/modules/test_combat_runtime.gd)中的 `test_s06_late_registration`、`test_s06_wait_and_pause`、`test_s03_v4_boundary_uses_box_only`、`test_admit_01_identical_readings_keep_distinct_sources` 及 `test_s05_partial_publication_stops_batch`，分别核对登记资格、完整段、贴面、来源差异与交接前缀。这些断言没有覆盖导入。

在 §1 基线的独立 addon 副本上用仓库 `tools/godot_sandbox.sh` 及锁定引擎 headless 实测下列边界。探针只调用现有 API，未实现检查点。macOS 沙箱启动报系统 CA 读取诊断，探针全程本地，场景执行无脚本错误。下列实测仅证明依赖行为和反例。

- 用下述 C1 输入，t33 连续局 `last_step_ms=30`、x=3.75、余程 4.25、余寿 40，t40 命中。仅在 t33 移除并原位重新登记同一目标，原弹变为 t70 射程结束。两组在 t33 用空闲序号补发 t0 均得 `stale_time`。C2 在 t9 仍 active，C3 的贴边重登记返回 null。C3 的斜向弹以原方向和显示方向各发一次，t20 的 x 编码相差一个 binary32 间距。
- C4 对照中按完整来源构建独立 StatBlock、再绑定生命，读得 12/15，移除来源后为 10/10。另设基础 −0 的属性，初始有效值 −0，加 1 再撤销得到 +0，基础仍是 −0。C5 核对种子、命名流和空时钟后的下一抽。

### 实施验收矩阵

后续实现须在 `test/unit/modules` 接入真实 GUT 断言。默认使用一个新 Simulation、一个上下文和一个世界，W=0、P=10 ms，地图 [−16,32]²，无障碍，源在原点，阻挡半尺寸 (0.125,0.125)，受击半径 0.25，格点先提交运动（无移动则空批）再排空。每个合法例均取连续与恢复两组，原局暂停捕获，值经 JSON 往返并按 §3 还原整数后校验。恢复后按 §5 安装，立刻再导出应与原值精确一致。对齐暂停后分别整段、逐毫秒和不等段推进，对比每次返回、逐格快照、端点位模式、回执、事实顺序、ID 与随机，并独立断言各行预期。

| AC | 操作与独立预期 |
| --- | --- |
| C1 登记与首交 | 静止敌人 (4.5,0) 在 t0 登记。序号 7 从 t0 沿 +X，速度 125/s、射程 8、寿命 70 ms、允许敌方。t33 保存，恢复首次延迟 7，t40 的 [30,40] 段在 x=4.25、u=2/5 只出一次 target。另在 t33 保存前移除重登同一敌人，或 t33 才初次登记，均不得命中，t70 在 x=8、u=2/5 出 range。把 t33 的登记改到 t30 重做，仍应命中。 |
| C2 过期与临界 | C1 改为 t5 发射、寿命 3。在 t8、t9 分别保存，均保留原点、余寿 3、S=5，t10 的 u=4/5 出 lifetime。再测寿命 5，t10 的 u=1 结束，t10 格后保存已无该行。长寿命、空名单组 t10 仍在原点，t20 才到 x=1.25。另在 t0 沿地图上边界发射，t0 可保存，t10 出 boundary、u=0。 |
| C3 几何位模式 | 目标初始 x=4.5，朝向输入 (1,1)。t10 向右移动 31，x=31.875 贴界，受击圆越界。t10 与 t13 恢复均合法，两个朝向分量仍为 `3f3504f3`，二次归一将错误变为 `3f3504f4`。改 spawn 为贴边位置须拒绝。另在 t0 从原点以方向 (5,9)、速度 125、射程 8、寿命 70 发空名单弹，t13 保存。按原尺度 (5/9,1) 求单位向量后乘 125，取 20 ms 路程的 binary32 投影。t20 两轴应为 `3f9b67de`、`400bdd7b`，余程 5.5。误用显示方向重新发射会得到 x=`3f9b67df`。 |
| C4 属性、来源和生命周期 | 上限基础 10、当前 7、ADD_MAX_INCREASE，来源 gear 加 5，捕获 12/15，恢复后撤来源为 10/10。另测 KEEP_CURRENT 得 7/15→7/10，已死始终为 0。基础 10 与基础 5 乘来源 2 的有效值均为 10，恢复后移除该来源分别为 NO_CHANGE 和 5。复测上述 ±0、可选默认、开端点、空来源、同值不同优先级和标签。用 runtime 与 context 两种 lifetime 各放绑定和未绑定 Actor，保存前退休 actor_5，恢复后新建为 actor_6。退休 Context 后仅 runtime 生命仍可读且已解绑。 |
| C5 游标与激活 | Simulation seed 97、流 hits seed 139，按 C4 首例仅建 actor_1、变更上限一次。在 t33 保存前抽一次，得 2584091752，state 为 `-6735593892939457332`，actor、operation、event 均为 1。装配后仍同值，下一次 randi 为 3948291340，下一次有效治疗 1 产生 operation_2、event_2 和 event_3。另测原 hit_1 已结算并释放、激活仍在，恢复后以对应新激活签发 hit_2，固定伤害 10 对 10 HP 目标仅交付命中、伤害、死亡各一次，重复提交不增回执，结束激活后不可重试。保留已死登记与上层待清扫激活，确认不可用死者发新命中。 |
| C6 水位与关联 | 保存前判定 9 落空，发射 7 和 11 后取消 11。恢复只返回 7。再用 9 判定返回空字典、11 发射得 invalid_sequence，10 与 12 分别成功。移除发射者时其余活弹各一次 source_invalid，重登不继承。另测同轨两弹、同位敌人 actor_2 与 actor_10 逆序注册，按较小弹号先接触 2，立即致死后第二弹才选 10。复用[投射物向量](spatial-projectiles.md)的固体、目标、射程同刻平局及相差一个 ULP 的目标。 |
| C7 拒绝导出 | 分别在 policy、发布、tick 排空中、完成回调调用导出，均拒绝。另测额外上下文或任务、未装或失效 tick、错误首次相位、裸取消、流同名替换、故障、关闭、部分发布失败、派生属性脚本、激活漏项/重复/外域/已结束，以及实际仍持有的未交和可重复 Hit。逐项检查 §2 原因和 §5 不变性，释放 Hit 或修正映射后合法者可导出，故障者只按原协议清理。 |
| C8 值拒绝 | 对合法检查点逐项单独篡改。覆盖版本、额外/缺失键、错型、环、对象、非规范十进制或位串、非有限分量、错域、重复修饰、越限 HP、有效值不符、重复或越界身份、悬空绑定、重复激活键、漏 Context 流、非法次序、越界盒和穿障碍、非法朝向、未来登记和死源活弹。另测 A 早于源登记、D ≤ L、截止或 N+P 溢出、错 E/S/余程、已触固体或射程、重复或超水位弹号。校验与实际导入同因拒绝。 |
| C9 隔离与原子性 | 在独立目标上分别用错误 T、异属父 scope、缺流、错种子/流位置、漏历史前缀、非法策略/输入门、已有任务和已被认领的域试装。核对原域和候选前后父子树、队列、ID、流、观察者计数、缓存与全部回调计数。原本未认领者纠正后同实例可成功，已有认领仍可照常使用原域。成功时零排程，错误首次延迟拒绝，正确安装一次后仅一项。改写输入、结果表，提交旧 Actor、Member、Flight、Hit、token 逐一无效。关闭一侧不污染同号另一侧，父域退休、重复关闭后无订阅、任务或对象残留。 |

## 7. 交付与兼容

设计验收由独立 Reviewer 对照上述基线、反例与 C1–C9 逐项核对可实施性、调用关系、数值和拒绝边界，检查索引、链接和变更范围。文档导航须同步 `docs/index.html`，因此按现行 CI 执行完整检查。依[工作流](README.md)及上游 AGENTS 的适用交付规则，设计通过独立评审并获准进入正式基线后才可另行实施。新增内部记录、值校验、装配及所有往返向量尚待实现验证。

实施按[兼容性](../compatibility.md)作 0.x 增量扩展，保留普通 attach、世界创建、判定、发射、安装与关闭语义。v1 不迁移旧观察快照，不修改 SaveService envelope，不承诺跨引擎或不同数值配置等价。同步源码 `##`、Architecture、CHANGELOG、用例与 `make docs-api`，按工作流归档设计。锁定引擎经隔离入口执行 `make ut-modules`、`make check` 和 `make forest-test`，保存 C1–C9 对照、拒绝前后值与回归结果。上游实现须独立评审、交付并核实远端检查。随后下游同步精确提交与 lock，实际验证档案、激活关系、任务相位、重启事实和跨实例隔离。设计通过不能代替任一实施或集成结果。
