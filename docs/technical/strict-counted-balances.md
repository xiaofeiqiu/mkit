# Strict Counted Balances — 技术设计（候选）

- 来源：Petbound WS1-M04-S03；[M04 Story 与 AC](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/044ce89f3e854174c66c6d8c2727c2ccb8f33886/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M04_Profile_Inventory_Transactions.md#ws1-m04-s03--mkit-strict-counted-balances--lock-sync)；[S01 §2.3、§2.5](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/044ce89f3e854174c66c6d8c2727c2ccb8f33886/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M04_S01_Technical_Design.md)。
- MKit 调查基线与 Petbound 锁定版本均为 `80772330f862ce8039ce446200b682496c93d0f9`；引擎 `4.7.dev5.official.a8643700c`。
- 状态：待独立 Design Review、批准和正式合入；不是已实现 API。本文仅交付设计，Manual Acceptance Required: No（纯框架客观验收，不取消公共契约批准及 Merge 门禁）。

## 1. 目标、范围与证据

为调用方拥有的计数资源提供一个不依赖场景树、服务、逻辑时间、随机数或全局状态的余额模型。余额始终位于 0 至 `SaveData.MAX_SAFE_INT`，同一批次的有序增减全部生效或全部不生效，任一中间结果不合法即拒绝。支持规范化、整体校验的存档值。调用方可以将此对象放入外部暂存事务，但该对象不拥有外部事务、存档文件、业务目录或资产身份。

当前证据（均以调查基线为准）：

- [Wallet](../../addons/mkit/modules/progression/wallet.gd) 暴露可写 `balances`，`set_balance` 夹取负数，`add` 先相加，`spend` 对非正数返回成功，`from_save_data` 无整体校验。它不具备新的严格不变量。
- [ProgressionState](../../addons/mkit/modules/progression/progression_state.gd) 持有 Wallet，[ProgressionService](../../addons/mkit/modules/progression/progression_service.gd) 及成长效果/商店经旧成长 API 工作；[test_progression_service.gd](../../test/unit/modules/test_progression_service.gd) 的 `test_tc_prog_22_wallet_clamps_spends_and_roundtrips_balances` 明确覆盖夹取与零消费行为。这不是可以无声改动的调用契约。
- [SaveData](../../addons/mkit/kernel/save/save_data.gd) 提供精确 JSON 整数上界和有界整数读取；[test_profile_primitives.gd](../../test/unit/kernel/test_profile_primitives.gd) 已覆盖可安全读取的整数及非法值。
- [InventoryModel](../../addons/mkit/modules/inventory/inventory_model.gd) 管理有容量、槽位和实例的物品，不等价于无槽位的计数资源。

不实现资源目录、币种规则、升级、持久 ID、存档 envelope、文件 I/O、信号、Profile 或 Petbound 事务。S02 的磁盘写入无依赖，不改变其设计。

## 2. 方案选择与职责

推荐新增 `CountedBalances`（`addons/mkit/modules/inventory/counted_balances.gd`），作为模块层独立 `RefCounted`。它向下复用 kernel 的 `SaveData`，不依赖 progression、其他模块服务或 Game Content。调用方持有一个独立实例；所有读写通过公开方法，内部字典不外泄。

| 方案 | 取舍 |
| --- | --- |
| 直接改 Wallet 为严格模型 | 需要同时改变旧公开写入口、成长服务的成功/失败与信号契约、零费用及读档行为。现有测试证明部分旧行为是刻意覆盖的；扩大了本 Story 的调用方和验收范围。 |
| 在 Wallet 增加 strict 模式 | 同一类型仍存在可绕过不变量的公开字典与旧入口；模式组合导致契约含混，或需要重做整个成长链。 |
| 新增 CountedBalances（推荐） | 独立且无旁路的严格模型；不增加旧接口包装或兼容层，不假定严格库存就是旧成长钱包。仅新增当前真实消费所需行为，旧 Wallet 的不变量不被冒称为严格。 |

不在游戏层重写通用增减或校验。Petbound V2 统一库存只使用此严格模型，不同时持有 Wallet 作为第二余额权威。现有 Wallet 继续服务原 ProgressionState，旧行为及测试保持；若未来要迁移该领域，应独立批准其服务、存档及事件行为变化并消除其旧余额实现，而非在本任务内引入通用模式或同步两个余额对象。

## 3. 值与公开接口

### 3.1 状态

- 新实例为空，私有余额字典只存 `String` 键和正的 GDScript `int`；最大值 `SaveData.MAX_SAFE_INT = 9007199254740991`，不存在键的余额为 0。
- 合法键为非空 `String`，不 trim、不转换、不归一化；大小写及空白按原值区分。资源 ID 的进一步合法性（如禁止纯空白）是下游目录责任。运行时 `StringName`、数值及其他非 String 键不被自动转换。
- 不暴露可写状态、setter、可变引用或服务登记。无显式 close、时钟或事件；单线程同步调用，不承诺跨线程共享。实例之间独立。

### 3.2 查询与有序批量

候选公开接口（真实类型检查发生在 Variant 边界，不依赖隐式数值转换）：

| API | 语义 |
| --- | --- |
| `get_balance(key: Variant) -> int` | 合法键返回当前余额；不存在或非法查询键返回 0，不创建条目。严格写入仍拒绝非法键。 |
| `apply_deltas(deltas: Variant) -> Dictionary` | 输入为 Array，每项为恰好两个元素的 Array：`[key, delta]`，delta 必须是实际 `TYPE_INT` 且非零。结果为新建的 `{"code": Code, "index": int}`，不引用内部状态。 |
| `to_save_data() -> Dictionary` | 返回独立副本，仅正余额；不要求 Dictionary 的迭代顺序，最终 JSON 排序由外层文档所有者完成。 |
| `static validate_save_data(data: Variant) -> Array[String]` | 空数组表示合法，否则返回非空诊断；不修改任何对象，不要求错误文本稳定。 |
| `from_save_data(data: Variant) -> bool` | 使用与校验入口相同的解析逻辑，整体合法后替换当前字典并返回 true；非法返回 false、旧状态完全不变。 |

`Code` 为类内稳定公开 enum（声明顺序即数值：0–6）：`OK`、`INVALID_BATCH`、`INVALID_ENTRY`、`INVALID_KEY`、`INVALID_DELTA`、`INSUFFICIENT_BALANCE`、`BALANCE_OVERFLOW`。成功或非 Array 输入的 index 为 -1；其他失败返回从 0 开始的首个错误条目下标。实现时 enum 顺序固定，不把异常或日志作为返回协议。

校验与应用顺序：

1. 非 Array 返回 INVALID_BATCH；空 Array 是合法无变更成功，index = -1。
2. 创建当前余额的独立暂存字典；从左到右检查每项形状（INVALID_ENTRY）、键（INVALID_KEY）、delta 类型与非零（INVALID_DELTA），再检查该键在暂存状态中的中间结果。
3. 用比较而非先加再检查：设 current 为当前合法整数、limit 为 MAX_SAFE_INT。若 delta < -current 则 INSUFFICIENT_BALANCE；若 delta > limit - current 则 BALANCE_OVERFLOW；否则才计算 current + delta。两个比较的右侧均在安全整数域内，绝不计算 -delta，因此即使 delta 为 INT64_MIN 或 INT64_MAX 也不会先发生有符号整数溢出。
4. 新余额为 0 则从暂存字典删除键，否则写入整数。重复键按原顺序计算，不提前合并、不排序或跳过中间负数/溢出。
5. 首个失败立即返回错误，完全丢弃暂存状态；全部成功才一次替换内部字典并返回 OK。输入数组、条目和先前导出值从不修改或保留引用。无事件、回调或部分结果。

空批次与空存档都合法；负增量是合法扣减操作，并非非法负余额。非整数运行时增量（含 1.0、true、数字字符串）、零增量、空键均拒绝。下游将正常的资源 grant/spend 转成有符号整数，并把失败 index 映射到自身操作；框架不决定 grant/spend 的产品语义。

### 3.3 存档边界

规范化存档为裸 Dictionary `{resource_key: positive_integer}`。不存在键等价于余额零；零值在存档中不合法，不静默删除。输入非 Dictionary、非 String/空键、非数值、非有限或非整数数值、负数、0、超上界均整体拒绝。复用 `SaveData.read_int(raw, 1, SaveData.MAX_SAFE_INT)`，接受 Godot JSON.parse_string 后精确可读的整数值（例如 3.0），统一转换为 GDScript int；这不是允许 3.0 作为运行时 delta。这里校验已解码 Variant，不承诺恢复 JSON parser 已丢失的词法信息（重复对象键、已经舍入的文本等）；原始文件解析/envelope 属于外层持久化契约。不能把 StringName 等键经强转后认作 String。

`validate_save_data` 和 `from_save_data` 共用一个私有的解析/规范化过程，不能出现一个能通过校验、另一个拒绝或部分采纳的分歧。成功加载替换整个状态而非合并；构造规范化独立字典后再替换，不与输入/输出共享引用。所有合法整数可在 SaveData 支持的 JSON 数值域内往返，输出本身含实际 int。

## 4. 验收（后续实现 PR）

使用 GUT，在 `test/unit/modules/test_counted_balances.gd` 中实现并纳入既有单元测试入口。下表使用独立字面期望而非用被测实现计算预期。每个拒绝用例另断言完整旧字典及全部受影响余额不变、输入不变；每次成功后核对完整导出字典及其中的 int 类型。L = 9007199254740991。

| ID / 对应下游 AC | 初始与输入 | 独立期望 |
| --- | --- | --- |
| CB-01 / AC01 | 新实例；查询缺失键；空批；apply [[a,5],[b,2],[a,-3]] | 初始 {}、查询 0；空批 OK/-1；最终 {a:2,b:2}，另一实例仍 {} |
| CB-02 / AC01、02 | {a:3}；[[a,2],[a,-5]]，再以原初始值执行 [[a,-5],[a,2]] | 前者 OK、{}、get(a)=0；后者 INSUFFICIENT_BALANCE/0，保持 {a:3} |
| CB-03 / AC02 | {a:7,b:1}；[[a,-3],[b,-2],[a,1]] | INSUFFICIENT_BALANCE/1，保持两键原值；再提交 [[a,-3],[b,2]] 成功为 {a:4,b:3} |
| CB-04 / AC02、05 | {a:L-1}；[[a,1]]；再 [[b,1],[a,1],[a,-1]] | 先成功 {a:L}；后 BALANCE_OVERFLOW/1，b 不存在，a 仍 L，后续抵消不能掩盖中间溢出 |
| CB-05 / AC02、05 | {a:L}；分别输入 [[a,INT64_MAX]]、[[a,INT64_MIN]]；再 [[a,-L]] | 分别 BALANCE_OVERFLOW/0、INSUFFICIENT_BALANCE/0，状态不变；精确扣到零后 {}；用实际 64 位极值，不能用 float 模拟 |
| CB-06 / AC02 | {a:2}；非 Array 的 null/Dictionary；批次第二项为 null、空数组、长度 1/3、字典；第二项键为 ""/1/StringName/null；第二项 delta 为 0/1.0/1.5/true/"1"/null | 非 Array INVALID_BATCH/-1；其余依次 INVALID_ENTRY、INVALID_KEY、INVALID_DELTA /1；第一项合法写入均回滚 |
| CB-07 / AC01、05 | {a:1}；[[A,1],[" a ",2],[" ",1]]；查询 a、A、" a "、" "、缺失 | 四键分别 1、1、2、1；不归一化键，缺失为 0 |
| CB-08 / AC05 | {old:7}；载入 {a:1,b:L}；JSON stringify/parse 后校验、载入另一实例；载入 {} | 合法校验为空，旧键消失，两个实例的导出均 {a:1,b:L}（实际 int）；空载入后 {} |
| CB-09 / AC05 | {old:7}；逐个测试 null、[]、含合法条目又含非法键（空 String、int、StringName、null）的字典；含合法条目又含非法值（0、-1、L+1、1.25、true、"1"、null、INF、NAN）的字典 | 校验返回非空，载入 false；整个旧字典仍 {old:7}。合法浮点整数 3.0 单独测试为 3，JSON 实际往返覆盖浮点解码 |
| CB-10 / AC01、02、05 | 导入 {a:3} 后修改原字典；修改导出字典；成功批次后修改原条目；在失败结果对象上写入字段 | 当前值只由正式 API 改变；其他实例、导出副本及后续失败结果不受外部修改污染 |
| CB-11 / 回归 | 既有 Wallet、ProgressionService、InventoryModel、SaveData 测试及示例 | 原测试断言与执行入口不削弱；全部适用检查通过 |

验收门禁：上游实现必须通过新增 GUT 用例、`make check GODOT=<Godot 4.7.dev5>` 及 CI 的 `make forest-test GODOT=godot`；公开接口带 `##` 注释，更新 CHANGELOG/Architecture 与适用使用文档，执行 `make docs-api`，按技术设计归档规则将本候选从活动索引移除并保留 Git 历史。测试、CI 与独立 Code Review 对应确切实现 SHA。本文是纯设计，未运行上述生产代码测试，不预填 PASS。

## 5. 交付与集成边界

1. 上游独立设计 PR：静态核对消费要求、实际调用方、算术安全及验收向量；独立 Design Review、公共契约批准及授权合入。
2. 独立实现 PR：仅实现获批 CountedBalances 及适用测试/文档；验证并独立评审后经授权合入 MKit main。
3. Petbound 使用正式上游提交执行 `python3 tools/mkit/mkit_copy.py sync <SHA>`，验证副本与 lock 精确一致、运行 `make check`。S02/S03 无实现依赖，但 lock 同步按上游合入顺序串行，不能把未合并的分支当作依赖，也不直接修改 vendored 文件。
4. 只有上述全部完成才记录 WS1-M04-S03 已交付；S04 才消费严格余额 API。M04-AC01/02/05 的完整游戏层联合验收仍归下游，不由本设计或上游单测代替。
