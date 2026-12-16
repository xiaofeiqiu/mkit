# 由托管方同步推进的有界实时帧

**候选技术设计 · WS1-M09-S01/S03 的上游依赖 G-07、G-15 · Manual Acceptance Required: No**

## 1. 需要保证的边界

应用级托管方需要在自己的同步调用中送入一帧，知道实际推进了多少、是否中断或溢出，并在所有相关忙栈退出后、放行下一条命令前取走本次结果。建议在 Kernel 的 RealtimeDriver 增加一种按绑定选择的有界输入方式，在 EventService 公开已有发布状态。保留唯一时钟、推进权和调度路径。

依据为 [Architecture](../architecture.md#模拟逻辑时间与驱动)、[Compatibility](../compatibility.md) 及当前源码契约。上游基线 `c57328d9341dc4f7b6b28e706fb5221ac92dfabe`。Petbound `ce5b8115883c7ada4078d34ef8fd409661f3c890` [锁定][lock] `a941151cdf1f49c2d3b9e257cc94c88ad127d736`。两树的 `addons/mkit/kernel/simulation`、`events` 子树分别同为 `d429aff0`、`e11685a6`。

| 基线证据 | 对方案的约束 |
| --- | --- |
| [RealtimeDriver][driver] 与 [驱动测试][driver-test] | 已有弱引用、独占、首帧对齐、暂停修订、倍速、余量和撤权。现有自动帧没有上限，目标溢出仅报错返回。私有处理函数不提供调用契约。零时差也可能已执行到期任务。 |
| [SimulationClock][clock] 的 `_advance`、`_finish_advance` 与驱动测试 `test_d5_realtime_safe_tail_sees_busy_and_fault_retires_owner_before_frame_returns` | 同步完成通知时 clock 和 driver 都忙。回调可按 D5 撤权、取消或销毁。返回后仍须处理旧帧写回。 |
| [EventBus][bus]、[EventService][service]、[Registry 集成测试][registry-test] | 同一发布深度已覆盖原生通知和订阅者，应用服务的关闭保护在使用它。调用方没有公开查询。 |
| Petbound [共同契约][time] TIME-01–06、COMMIT-03–05，[能力缺口][gaps]、[责任划分][gates]、[M09][host]、[M11-S01][expedition] AC02/03 | M09 统一负责实时托管，M10、M11 复用。上限作用于逻辑毫秒，超额丢弃。技术故障与普通停顿须可区分。 |

安排第二个 Node 在驱动之后处理不能保证相邻执行，例如优先级 0 与 2 之间可插入优先级 1 的命令。deferred 也不能防止插入。清忙后另发通知需增加连接、注销和通知中重入的生命周期。选择直接返回，代价是托管方须掌控送帧入口和外层串行化。禁止额外换算器、私调驱动、轮询时差猜测结果或在完成通知里提交。

## 2. 绑定与权限

以下是新增接口，均在主线程同步使用。参数域按声明类型进入方法后定义。

| 方法 | 约定 |
| --- | --- |
| `RealtimeDriver.bind_owner(value: Simulation, max_frame_ms: int) -> RefCounted` | 绑定活实例并固定该次上限 L，取值 1 到 9,007,199,254,740,991 毫秒，选连续精确表示的正安全整数以便在 binary64 和 int64 间换算。成功返回全新不透明凭据，失败报错并返回 null。 |
| `RealtimeDriver.advance_frame(binding: RefCounted, delta_seconds: float) -> Dictionary` | 仅本次绑定的凭据可提交一个非负有限秒数。返回独立值字典，字段见 §3。 |
| `EventService.is_publishing() -> bool` | 只读、无副作用。仅当服务仍持有总线且该总线 `is_publishing()` 为真时返回 true。 |

- 复用 `bind` 的时钟申请、弱引用与排他检查。非法 L、空或失效实例、驱动正在处理或已有活绑定、时钟关闭、推进中、已有推进者或绑定序号耗尽均原子拒绝。新入口另拒绝已有 sticky fault 或本地总线正在发布的实例。暂停允许绑定。失败不改变双方时钟、原绑定、对齐、余量、速度和可用序号。
- 绑定成功置余量 0，记当前暂停修订，首帧待对齐。复用 `speed`，初始 1，跨绑定保留。仅空闲时可用 `set_speed` 设置正有限倍率，保留既有余量。原 `bind` 始终建立无上限自动模式，不能通过新入口送帧。托管模式下引擎的 `_process` 直接跳过，连对齐也不做，无论节点处理开关或优先级如何。模式只随成功绑定建立，禁止就地切换。两种模式同样排除第二驱动及手动 `advance`、`run_until`。
- 凭据为无载荷对象，驱动保存本次对象并按对象身份核验，复用原时钟的私有绑定令牌校验推进权。凭据不持有驱动、时钟或实例，不发给观察者，不序列化。复制引用等于授予同一权限。丢弃凭据不会启用自动帧，受信方须显式解绑。旧凭据即使在同驱动同实例重绑后也无效。
- 托管方强持有实例，使驱动 Node 存活至同步返回。保留 `unbind()`、离树立即撤权且不销毁实例的约定。解绑清除凭据、上限、对齐与余量。实例销毁或弱引用失效时，`simulation` 为 null，旧权立即无效，残余本地状态在退出或下次绑定前清除。旧帧不得写入新绑定。受信撤权可在任务、事件或完成回调内发生，忙时仍禁止换绑和倍速修改。不得在活动栈中物理释放驱动或服务。
- `EventService` 的查询、关闭阻断与 shutdown 检查共用原总线同一事实。经服务发布时，从原生 `domain_event_emitted` 通知到精确、通配订阅者，包括内层返回后的外层回调，均为 true。最外层返回后及已 shutdown 但对象尚有效时为 false。保留快照顺序、去重、事件身份和注册表行为。直接从外部发射原生信号、延迟回调和其他总线不属于本次同步分派。

## 3. 一帧的输入和结果

回执只含 `status: String`、`budget_ms: int`、`advanced_ms: int`、`remainder_ms: float`。预算为求出的整毫秒数，未换算时为 0。实际量为这次时钟调用已经走过的毫秒数，未推进时为 0。余量为帧后保留的毫秒小数，失权后为 0。`busy` 和 `unauthorized` 只返回状态和三个零，不披露或改写外层数据。调用方修改回执不影响驱动或其他回执。

按表顺序取首个匹配项。前两项不接管外层忙标志。通过后 `is_processing_frame()` 覆盖全部帧处理、同步回调、检查与退出写回。保持旧实例、时钟和本地总线的局部引用，避免回调销毁后再从实例取空引用。

| 入口判断 | status | 行为 |
| --- | --- | --- |
| 驱动已在处理任一帧 | `busy` | 拒绝嵌套 |
| 不在托管绑定、凭据缺失或不匹配、绑定已失效 | `unauthorized` | 拒绝，其他绑定不受影响 |
| 目标时钟在推进或本地总线在发布 | `busy` | 拒绝，不能以此返回作为交接点 |
| 时钟已有 sticky fault | `faulted` | 清余量，保留故障 |
| delta 为负、NaN 或无穷 | `invalid_delta` | 保留原余量、修订和对齐状态 |
| 尚未对齐 | `aligned` | 标为已对齐，清余量，记当前修订，即使正暂停 |
| 暂停中 | `paused` | 清余量，记当前修订 |
| 当前修订与所记不同 | `mixed` | 清余量，记当前修订，覆盖帧间先暂停又解除 |
| 换算后整数目标越界 | `target_overflow` | 报告预算，保留原余量和时刻，无部分推进或回绕 |

以上各项均不发起时钟推进，不排空当前任务，不触发完成通知。`busy`、`unauthorized`、`invalid_delta`、`target_overflow` 同时报错。溢出本身不向时钟写入 sticky fault。下游可在同步返回后锁存技术故障并退休，不得按暂停或普通零推进处理。

### 有界换算

只给托管绑定加上限。两模式共享既有帧门禁、时钟调用与退出处理。自动模式保留原计算次序、浮点转换检查和大帧行为。托管模式按以下顺序计算，驱动持有帧预算与余量，逻辑时刻始终由时钟持有。

1. 令 d 为帧秒数，v 为当前倍速。本帧只接纳 `x = min(L, d × v × 1000)` 毫秒。避免先算出无穷。若 d > 1 且 v > float(L) / d，直接取 L。否则计算 s = d × v，若 s > float(L) 也直接取 L，余下才以 `minf(float(L), s × 1000.0)` 求 x。两个提前截断条件都保守地比较放大 1000 前的值。d ≤ 1 时首个乘积有限，d > 1 时未截断的乘积至多约 L。禁止把超大原始值直接转 int。
2. 拆出 `q = floor(x)`，用整数保存 q。仅把 `(x − q)` 和上一完整帧留下的余量 r 相加得 f，防止大整数吞掉小数。沿用靠近下一毫秒的容差 `1e-9` 毫秒。若 `f >= 1.0 − 1e-9`，预算为 q + 1，候选余量为 `max(0.0, f − 1.0)`。否则预算为 q，候选余量为 f。一次最多进一，余量始终小于进位阈值。x 达 L 时小数为零，预算恒为 L，旧余量原样保留。超限部分不进入余量或后续帧。
3. 用时钟已有整数检查确认 `budget_ms <= INT64_MAX − clock.now_ms`。不得先加再判，或缩到剩余可表示时间。通过后即使预算为零，也走一次同一授权 `_advance`，处理此刻到期任务并触发一次既有同步完成通知。

### 推进后裁决

取时钟已固定的实际推进量，等完成通知和 `is_advancing()` 全部退出。检查旧时钟的故障、原令牌与实例身份、暂停中断和最终修订。无论主状态如何，失权均清除旧绑定，仍持权则记录最终修订。以下依次判定，只有最后一项可保留候选余量。

1. `faulted` 表示旧时钟已锁存故障。即使完成回调已解绑并销毁实例也优先报告，诊断仍取旧时钟 `get_fault_diagnostic()`。
2. `revoked` 表示推进中或完成回调内失权，包括解绑、离树及销毁。
3. `interrupted` 表示时钟标记中断、实际量与预算不同、最终暂停或修订变化。即使恰好到达目标、在任务内暂停又恢复，或有效 pause 因修订耗尽未改变原因集，仍清余量并丢弃剩余预算。任务内暂停又恢复已被该帧观察，下一帧若无新变化可正常处理。
4. `complete` 表示完整消耗预算，提交候选余量。允许预算和实际量均为 0。

结论不覆盖所有业务故障或脚本异常。例如任务自身报告的失败、无效任务退休不等于时钟 sticky fault。保留原时钟诊断与处理规则。调用方同时检查业务状态和实际绑定，不能只看时差或状态之一。

## 4. 安全交接由谁完成

1. 托管方在最外层入口排除重入，核对本次绑定和关联的 driver、clock、实例 EventBus、应用 EventService、状态机及业务操作都空闲。先保留本次实例、旧 clock、事件总线与业务结果的所有者。引擎线程每个实际帧只提交一次。框架不读墙钟、帧号或 Registry，也不判断调用方是否重送同一段时间。串行提交两次代表两个输入，不能据此放大每帧预算。
2. 托管方在同一个处理函数中调用 `advance_frame`。任务及事件内可以形成业务结果。既有 `advance_completed` 仍只作 D5 退出处理，不能提交业务结果。同步分派层层返回，时钟退出，驱动写回或清理后清除 `is_processing_frame()`，再将回执返回外层。返回本身不触发额外回调。
3. 在下一条语句核对原对象的忙态和业务状态，包含已退休实例的原时钟与总线。只有本次外层操作完全退出，才在同一边界接手已成立的结果，按下游约定提交或明确阻断。中断、零预算执行、故障或失权同样要核对，不能因结果码提前丢弃。托管方的串行门禁持续覆盖交接，结束前拒绝新命令、保存、切换与释放。若发现仍有外层忙栈，不在该栈内提交，保留结果并阻断新操作，由真正外层在返回处接手。不得等下一次推进。
4. 框架只保证自己进入的同步栈退出。其他实例、应用服务和业务状态机的忙态由组合层检查。直接命令、暂停中操作及故障退休均由同一托管方收口。先保全结果再按已有生命周期关闭运行时、解绑和释放。帧回执不承载业务请求、持久化或重试，也不消耗 ID、随机流或发布事件。时钟调度的任务仍可执行自己的业务行为。

## 5. 验收向量与交付

所有 AC 使用 Review + Verification，Manual Acceptance Required: No。设计阶段逐项对照基线源码和测试，独立推演时刻、队列、忙态与结果，核对链接和导航。实现阶段使用真实驱动和时钟，在 `make ut-kernel` 覆盖 [驱动][driver-test]、[时钟][clock-test] 和 [应用事件][event-test]，在 `make int` 覆盖 Registry 与真实树帧。下表为实现必须验证的预期，不代表已经运行。不得从实际回执或被测时钟反算预期。

每组用新实例，默认初始时刻 0，已用一帧对齐，速度 1，上限 L=100 仅为测试参数。除标明秒外，输入序列为毫秒，送入接口前除以 1000.0。核对每步状态、整数预算、实际量、余量、独立时刻和调用顺序。整数和状态精确比较，余量绝对误差不超过 1e-9 毫秒，明确清零处要求等于 0。

| ID | 条件与输入 | 独立预期 |
| --- | --- | --- |
| OF-01 绑定 | 新绑定前分别给 L=0、−1、2^53、空或已销毁实例，再以合法参数绑定。重复绑定、另一驱动竞争、手动两入口、伪造或跨驱动凭据、解绑重绑后旧凭据分别尝试。 | 非法申请返回 null。竞争和手动请求拒绝，不动时刻、两端权限和对齐。错凭据均 `unauthorized`。新凭据不同。解绑后可手动推进，重新绑定首帧重新对齐。 |
| OF-02 互斥与回归 | 新托管绑定，在真实树帧自动处理前后各安排观察，先只运行自动回调，再由托管方送 25 / 16.5 / 16.5。另以原 `bind` 跑原无上限测试和 30/60/120 FPS ×1/2/4 测试。 | 自动回调不消耗托管对齐、时间或余量。送帧得 `aligned` 和两次 `complete`，实际 0 / 16 / 17。自动绑定拒绝托管输入，原累计结果 5001 ms 和各倍率一秒任务序列保持。 |
| OF-03 上限 | 10.75 / 250.75 / 0.25 / 0。改写第二次回执后再送第三次。另测 99.75 / 100 / 100.25 / 0.25。 | 均 `complete`，前组实际 10 / 100 / 1 / 0，余量 0.75 / 0.75 / 0 / 0，终点 111。后组实际 99 / 100 / 100 / 1，终点 300，无欠债。 |
| OF-04 数域与速率 | 先送 0.75，再设 0.25× 送 250、2× 送 75。另组固定 L=1，逐次送 (d 秒,v) 为 (1e308,1)、(1e308,1e308)、(0.5,1e308)。另在 L=2^53−1、余量 0.75 下送 1e308 秒。 | 第一组实际 0 / 63 / 100，余量 0.75 / 0.25 / 0.25。极值均 `complete`，每次恰好推进各自 L，最后一组仍保留 0.75。 |
| OF-05 暂停 | 10.75 / 加两个原因后 90 / 解一个后 20 / 解最后一个后 80 / 16.5 / 16.5。另测 10.75 后帧间暂停又解除再送 70 / 16.5 / 16.5。 | 实际 10 / 0 / 0 / 0 / 16 / 17，中间 `paused` 两次、`mixed` 一次。另组 10 / 0 / 16 / 17，70 为 `mixed`。被丢弃帧清余量，无到期回调或完成通知。 |
| OF-06 中断与零帧 | t=10 首任务暂停又恢复，次任务同刻。分别送 10.25 与 50.25，两组再送 0。另以测试注入暂停修订已达 int64 最大值，首任务只请求有效暂停，重跑两组。 | 两种预算均 `interrupted`，实际 10，余量 0，首任务后停止，包括修订耗尽且原因集为空时。第二帧 `complete` 且预算和实际均 0，次任务恰执行一次，每次推进各一次完成通知。 |
| OF-07 拒绝与溢出 | 对齐前送负值、NaN、正负无穷，余量 0.75 后重复。另以空时钟手动到 INT64_MAX−1 再绑定，对齐后送 0.75 / 2 / 0.25 / 1。第 2、4 次前各挂一个当前到期任务。 | 非法输入 `invalid_delta`，对齐和原余量不变。溢出组实际 0 / 0 / 1 / 0。第 2、4 次均 `target_overflow`，预算 2、1，余量 0.75、0，均无执行或完成通知。第 3 次执行首任务后到达最大值，末任务仍在。 |
| OF-08 撤权和重入 | 在 t=5 任务、本地事件或完成回调内再送帧、改速、尝试换绑。分别在任务与事件内解绑或离树，或在完成回调销毁实例。送 20.5，另挂 t=5 次任务。 | 再送 `busy`，无额外完成通知。改速与换绑失败。任务或事件内撤权止于 5，次任务未执行。仅在完成时销毁则已推进 20 且次任务已执行。均 `revoked`，余量 0，退出后可重新绑定，旧回执与凭据不影响新帧。 |
| OF-09 故障与交接 | 每毫秒最多一任务，t=5 第一任务发实例事件并记录一项结果，第二任务同刻。送 20.5，分别保留绑定、在完成回调解绑并销毁。再以无第二任务作为正常对照，外层在返回处同步读取结果。 | 事件中 driver、clock、本地总线均忙。完成回调内前两者仍忙、总线空闲。两故障组均 `faulted`、预算 20、实际 5、余量 0，旧时钟诊断 task_id=2。保留绑定再送仍 `faulted` 且无完成通知。正常对照保留绑定得 `complete`、实际 20、余量 0.5。各组在同一外层返回处三者均闲，结果只取一次，早于后续操作。 |
| OF-10 分派 | [嵌套发布与关闭测试][registry-test] 增加通配订阅和公开查询，外层原生通知、精确回调、内层分派、返回外层、通配回调分别取样。另从独立实例事件内尝试向该实例送帧。 | 应用查询依次全真，服务关闭与清空均原子拒绝，最外层返回后为假且可关闭。另一空闲服务始终为假。独立实例在自身发布中送帧得 `busy`，不动余量或对齐。 |
| OF-11 进位边界 | L=1，送 0.999999998 / 2 / 0.0000000015。另以相同上限先送 0.9999999995。 | 前组实际 0 / 1 / 1，第二步仍保持第一步余量，第三步余量归零。另组实际 1，余量 0。各次预算均不超过上限。 |

- **MKit 交付**　此候选只交设计与导航。独立评审通过、满足适用设计批准并进入正式基线后另开实现。保留 0.x 旧入口及测试，不改存档、插件或引擎版本。实现更新源码 `##`、Architecture、CHANGELOG 与示例，按[设计流程](README.md)归档。记录基线与候选 SHA、独立结论、Godot `4.7.dev5.official.a8643700c`、向量输入与实际轨迹、隔离测试和 `make docs-api`、`make check`、`make forest-test` 及适用 CI 结果。导航 `docs/index.html` 也有变化，不能按仅 Markdown 跳过完整 CI。
- **Petbound 集成**　上游设计获批合入后方可作为依赖设计依据。实际消费须等待实现正式交付、远端验证、精确同步和 lock 核验。M09-S03 负责阈值、正式速率、实际帧去重、平台休眠识别和暂停原因、G-08 跨场景托管、状态机及串行交接，另行处理 G-11 恢复。以测试接收方验证普通长帧和跨休眠帧、暂停直接命令、故障退休、保存与释放交错。M10 验真实持久提交与重试，M11 验有效时长和停止。MKit 不选择平台、场景或业务策略，这些联合验收不能由上述单元向量替代。

[lock]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ce5b8115883c7ada4078d34ef8fd409661f3c890/petbound/mkit.lock
[time]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ce5b8115883c7ada4078d34ef8fd409661f3c890/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M00_S03_Technical_Design.md
[gaps]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ce5b8115883c7ada4078d34ef8fd409661f3c890/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M00_S04_MKit_Capability_Alignment.md
[gates]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ce5b8115883c7ada4078d34ef8fd409661f3c890/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M00_S05_Milestone_Readiness_And_Decision_Gates.md
[host]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ce5b8115883c7ada4078d34ef8fd409661f3c890/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M09_Dungeon_Objectives_And_Blessings.md
[expedition]: https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ce5b8115883c7ada4078d34ef8fd409661f3c890/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M11_S01_Technical_Design.md
[driver]: https://github.com/xiaofeiqiu/mkit/blob/c57328d9341dc4f7b6b28e706fb5221ac92dfabe/addons/mkit/kernel/simulation/realtime_driver.gd
[driver-test]: https://github.com/xiaofeiqiu/mkit/blob/c57328d9341dc4f7b6b28e706fb5221ac92dfabe/test/unit/kernel/test_realtime_driver.gd
[clock]: https://github.com/xiaofeiqiu/mkit/blob/c57328d9341dc4f7b6b28e706fb5221ac92dfabe/addons/mkit/kernel/simulation/simulation_clock.gd
[clock-test]: https://github.com/xiaofeiqiu/mkit/blob/c57328d9341dc4f7b6b28e706fb5221ac92dfabe/test/unit/kernel/test_simulation_clock.gd
[bus]: https://github.com/xiaofeiqiu/mkit/blob/c57328d9341dc4f7b6b28e706fb5221ac92dfabe/addons/mkit/kernel/events/event_bus.gd
[service]: https://github.com/xiaofeiqiu/mkit/blob/c57328d9341dc4f7b6b28e706fb5221ac92dfabe/addons/mkit/kernel/events/event_service.gd
[registry-test]: https://github.com/xiaofeiqiu/mkit/blob/c57328d9341dc4f7b6b28e706fb5221ac92dfabe/test/integration/test_service_lifecycle_integration.gd
[event-test]: https://github.com/xiaofeiqiu/mkit/blob/c57328d9341dc4f7b6b28e706fb5221ac92dfabe/test/unit/kernel/test_event_service.gd
