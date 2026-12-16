# 按行独立判定的无身份掉落

**候选技术设计 · Petbound WS1-M10-S01 上游依赖 · G-01、G-14 的掉落切片 · Review + Verification · Manual Acceptance Required: No**

## 1. 目标与依据

一次调用判定一张有序表，允许同时命中多行、同种内容重复出现、整表落空和显式空表。每行给定固定数量。调用者要能从命中位置找回原行，分别决定交付方式，稍后用相同表和随机流起点复验。生成期间唯一允许的外部变化是指定命名流的前移。

- 需求来自 Petbound `07d18b7f5869b9767a35a40cacbd1c25f10ce307` 的 [Rewards §1][rewards] 与 [REWARD-01a、01d][ac]。按 [M00-S04 G-01、G-14][gaps] 和 [M00-S05 M10 行][dependencies]，通用生成归上游。[M10-S03][milestone] 消费生成结果，S05 联验重放。下游候选设计不定义 MKit 接口。
- MKit 基线 `f96dcdf58edee3e3b2f4a1681f8f05d2b6350950`。上述项目[锁定][lock] `22427259639252179a8cffb70cbfa1fa6a48e56d`。对照项目副本、锁定提交和上游基线，`modules/loot` 树（`7ba3993`）、`kernel/services/random_streams.gd`（`86f0715`）、`kernel/save` 树（`a9a2caa`）及 `modules/inventory/item_instance.gd`（`e422e08`）一致。
- `LootService.roll_table` 查找应用内容，缺表与合法空都能返回空结果。`roll` 每轮在条件过滤后按浮点权重至多选一行，可多次选中同一行。省略流时会取应用或全局随机，显式给流仍会调 `ItemInstance.create`，消耗应用 `IdService` 或取系统 tick。事后替换 ID 无法撤回副作用。注入分配器仍需提前分配身份，按行拆成多个旧表也无法提供精确概率、整表拒绝和无身份结果。
- 复用 `modules/loot` 的 `LootService`，新增一个静态方法。无需启动服务、构造资源或新增模块。保留旧权重抽选、`DeathLootService` 的应用事件桥接及 [奖励选项](../cookbook/08_loot_and_rewards.md) 的既有语义。这些路径仍不适用于本调用方。通用机制不依赖下游项目。

## 2. 同步公开契约

```gdscript
static func roll_independent(rows: Variant, random: RandomStreams, stream_id: Variant) -> Dictionary
```

三参必传。调用者在同步调用期间独占容器与表，禁止并发修改或篡改内部字段。按下列顺序检查，首个失败立即返回。所有拒绝均发生在第一次取随机字之前，含首行有效但末行非法的情形。

1. **流。** `random` 为 null、已关闭，`stream_id` 非 String 或为空串，或 `random.stream(stream_id)` 不存在，均报 `missing_stream`。只允许原版 `RandomStreams` 和未附脚本的原生 `RandomNumberGenerator`。在非空容器上先经静态类型的原生 `get_script()` 核对精确脚本，再查关闭状态、名称、借用及所借 RNG 的脚本。派生容器（含应用 `RandomService`）或带脚本的 RNG 报 `unsupported_stream`，不调用其覆写。沿用容器的非空名称原值查找。即使表空或全为必给也检查流。禁止调用 `create_stream`、取默认流、重置种子或回退到其他随机源。
2. **表。** `rows` 必须是 Array，允许空，其他值含 null 报 `invalid_table`。下标从 0 起。逐行检查，每行须为 Dictionary，恰有三个 String 键 `content_id`、`quantity`、`chance`，顺序不限。形状不符报 `invalid_row`。检查实际键类型，不能凭 StringName 与 String 可互查而接受别名。
3. **行值。** 按下表顺序检查完一行再检查下一行。按 Variant 实际类型检查，不强转、不填默认值，不运行条件或调用方代码。

| 字段 | 合法值 | 拒绝原因 |
| --- | --- | --- |
| `content_id` | String，`strip_edges()` 后非空。保留原文，允许多行相同 | `invalid_content_id` |
| `quantity` | int，闭区间 1 到 `SaveData.MAX_SAFE_INT`（9007199254740991），不接受 bool 或整值 float | `invalid_quantity` |
| `chance` | 精确 String `"always"` 表示必给，或恰含两个 int 的 Array `[a,b]`，要求 `0 < a < b ≤ 4294967296` 且互质。先核范围再用整数取余求最大公因数 | `invalid_chance` |

分数是抽样输入。同一概率用不同分母可能改变同一原始字的命中结果乃至耗字数，因此只接受最简分数。行序只取决于表中 Array 下标。键集合检查和字段检查均只读，允许只读容器。调用结束不留引用。

- 成功仅返回 `{"status":"OK","drops":[...]}`。每个命中项为仅含 `index`（int 原行下标）、`content_id` 和 `quantity`（原值）的新 Dictionary，按下标递增，不合并、不补位。不含实例、运行或持久身份、资源句柄及随机流。显式空表和全部未命中都成功，`drops` 为空，二者的随机消耗见下节。
- 失败仅返回 `{"status":"REJECTED","reason":"..."}`，原因用上述 String，无部分结果。所有返回键和状态均为 String。每次新建可写结果及各层容器，互不共享，也不引用输入容器。

## 3. 判定、所有权与复验

全表通过后，按原顺序再遍历一次。必给行直接输出，耗零个随机字。每个分数行取一张独立的整数票，命中与否均继续处理下一行。数量固定，不另抽数。

1. 用 64 位 int 计算 `M = 4294967296`，`limit = M - (M % b)`。
2. 从所借流调用 `randi()` 取原始字 x，范围为 0 至 M−1。只要 `x ≥ limit` 就舍弃并从同一流重取。舍弃的字也推进流，不另计一行判定，无跨行缓存、重抽上限或替代分布。
3. 首个接受字的票号为 `x % b`，严格小于 a 才输出该行。接受域含整数个完整的 b 元组，每种余数出现相同次数。分母为 M 时所有字都接受，包括 M−1。避免浮点、闭区间 `randi_range` 和对全域直接取模引入的端点或偏差。

准入后不再有业务拒绝、回调或外部提交步骤，可直接消费指定流。总耗字数为分数行数加舍弃数。空表、全必给耗零，全部未命中仍消耗相应的字。无注册表查询、时钟读取、身份分配、事件发布、库存或存档写入。既不借用其他流也不保存本次借用。按[现有所有权](../architecture.md#独立随机流与-id-序列)，裸 RNG 在容器关闭后仍可能可用，因此每次通过显式容器和名称重新取得当前流。删除后无流即拒绝，同名重建后解析到新流。调用者负责选对所属实例和流代次，维护跨调用连续性。

生成只解释内容标识与数量。游戏在启用前核定来源、表是否必需或可空、行键及资格、资源目录、合计与业务限额。游戏决定何时调用、何时分配局部或持久身份、如何收集、提交、重试和恢复。位置只对同版同序原表有意义。重复调用会继续抽取，不能用于幂等提交。

需复验时，调用者保存表版本与顺序、所用算法及引擎版本、命中位置和流前后位置。在独立干净的 `RandomStreams` 上校验并恢复起点，重放同表，核对完整结果与末态，绝不推进活流。复用 `to_save_data()` 的命名流快照及 `validate_save_data()`、`from_save_data()`，seed 和 state 都是十进制字符串。持久数据读回须先经调用方校验并恢复行内 int 类型。仅在相同引擎和规则下承诺可复验，不增加持久字段，不变更 SaveService schema 2 或战斗检查点 v1。

## 4. 验收

全部 AC 为 Review + Verification，Manual Acceptance Required: No。

**LOOT-D01 · 本设计。** 在 §1 两个版本核对调用链、模块树和流保存行为。走查下表并独立复算端点、命中和消耗，确认所有拒绝都先于抽样，按原行可区分相同内容。核对设计及两处导航的链接、变更范围，保留确切基线、候选、检查结果及独立设计评审。现有 `test/unit/modules/test_loot_system.gd` 的 TC-LOOT-01、03、06、08、16–19 覆盖原权重、空结果、服务和事件。Kernel 的 `test_simulation_primitives.gd` 覆盖独立流和关闭后借用，`test_profile_primitives.gd` 覆盖 64 位快照续抽。它们不验证本候选入口。

**LOOT-01 至 07 · 后续实现。** 在 `test/unit/modules/` 下接入 GUT，用真实原版容器新建命名流。以下固定 seed 及原始字为独立计算的预期，须先用锁定引擎的独立对照流逐字核实，再用同起点的受测流调用公开方法。每例逐字段断言精确形状，核对只消耗指定字数后的 seed 和 state。除明确连续调用外，变体从给定 seed 重新开始。禁止用被测方法生成预期或为测试另加生产入口。

| AC | 设置、操作与观察 |
| --- | --- |
| LOOT-01 | 表一依次为 A×2 必给、B×1 概率 1/2、C×1 概率 1/4。表二为 B×3 必给、C×1 概率 1/2。连续执行。seed 1 的前三字为 1811587497、683407368、2033395789，票为 1、0、1。两表命中位置分别为 [0,2]、[0]。另以 seed 8 重跑，字为 1718564384、1483133713、2728771784，票为 0、1、0，位置分别为 [0,1]、[0,1]。每组先耗二字再耗一字。 |
| LOOT-02 | 分别传空表、两个完全相同的必给行，结果为空、两个分立项，均不移流。另以 seed 1 连判两行相同的 1/2，只有位置 1 命中。以 seed 0 对表一移除必给行后执行，前两字 881477183、1327520283，票 1、3，成功空且耗二字。以 seed 8 将去掉必给行后的两行概率改为 1/2 和 2/3，票 0、1，同时命中。 |
| LOOT-03 | seed −3957544121630610874 前两字为 4294967295、3545474621。单行 1/3 时首字恰等 limit 被舍弃，次字余 2 未命中。重置同起点改成 4294967295/4294967296，首字接受，恰等阈值未命中，只耗一字。换 seed 3641153981966120006，首字 4294967294，两个分数分别复跑，均只耗一字，前者不中、后者中。 |
| LOOT-04 | seed 2 的前四字为 3242323450、3018856683、3570245418、83181836。传 2147483648/2147483649，前三字连续舍弃，第四字命中。重置后改为 3242323449/3242323450，仅首字舍弃，第二字命中。另用 seed 5370688683869041894，首字 0，概率 1/4294967296 也命中。 |
| LOOT-05 | 分别以 null 容器、关闭、空名、StringName、缺流及删除后的名字配空表、必给、坏表，均先报 missing_stream。用已注册的 RandomService、派生容器、附脚本的 RNG 验 unsupported_stream，含伪装 get_script，覆写调用数为零。换回原版，新建同名流后按新 seed 重验。 |
| LOOT-06 | 有流时 null、字典作表报 invalid_table。有效概率行和必给行之后依次换入坏尾行，覆盖非字典、缺键、多键、StringName 键、空白或非 String 内容、数量 0、负、上限加一、bool、float，及概率空值、拼写错误、错类型或长度、零负、等于或大于一、2/4、分母 M+1。逐例核对 §2 首因和零消耗。以数量上限、只读嵌套容器、反序插入键作通过对照。 |
| LOOT-07 | LOOT-01 表一后保存并经 JSON 往返，在独立容器恢复后执行表二，结果和末态等于直跑。交错两套 Simulation，在有、无应用服务时重验成功和拒绝。核对输入、应用计数、两实例 ID、其他命名流与默认流、时钟及事件记录不变。篡改一份结果的数组与行，不影响原表、相邻行、另一次结果或复验。静态追踪调用链排除系统时间、全局随机及服务访问。 |

## 5. 交付顺序

按[上游流程](README.md)完成独立设计评审、适用批准和正式交付后，另行实现。生产改动限于 `LootService` 的静态入口和必要私有辅助逻辑。按 [0.x 兼容规则](../compatibility.md) 增量交付，旧调用方无需迁移。更新源码 `##`、架构说明、用例与 CHANGELOG，运行 `make docs-api`，完整归档时移除此设计及两处导航。用 Godot `4.7.dev5.official.a8643700c` 隔离运行 `make ut-modules`、`make check`、`make forest-test`，保留上述断言、旧路径回归、独立代码评审与 CI 结果。下游待正式实现通过检查后同步精确提交和 lock，另验业务准入、实际调用及恢复。设计交付不代表已有该 API。

[rewards]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/07d18b7f5869b9767a35a40cacbd1c25f10ce307/docs/v2/gdd/GDD_09_Rewards.md
[ac]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/07d18b7f5869b9767a35a40cacbd1c25f10ce307/docs/v2/requirements/Requirement_03_Rewards_Expedition.md
[gaps]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/07d18b7f5869b9767a35a40cacbd1c25f10ce307/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M00_S04_MKit_Capability_Alignment.md
[dependencies]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/07d18b7f5869b9767a35a40cacbd1c25f10ce307/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M00_S05_Milestone_Readiness_And_Decision_Gates.md
[milestone]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/07d18b7f5869b9767a35a40cacbd1c25f10ce307/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M10_Loot_Rewards_And_Settlement.md
[lock]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/07d18b7f5869b9767a35a40cacbd1c25f10ce307/petbound/mkit.lock
