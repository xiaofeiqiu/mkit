# WS1-M02-S02 空间世界与角色生命周期

**候选决定。** 在 CombatContext 的寿命内提供一个可选、无 Node 的有限二维世界。已绑定的真实 Actor 可以取得一次空间成员资格。遭遇结束时，资格随世界撤销；持久 Actor 的身份和 HP 可跨遭遇保留。这个区分使同一个玩家既能退出一张地图，又能带着原有生命进入下一张地图。

| 任务项 | 约定 |
| --- | --- |
| Task ID / Objective | WS1-M02-S02。为手动冒险与定点远征定义同一空间登记、观察与撤销契约。 |
| Scope / Dependencies | 上游设计与索引。硬依赖为 Petbound S01 §2–3 的组合与时间顺序、M01 已交付的真实 Actor、绑定读取、回执与退休。 |
| Complexity / Recommended Model / Recommended Reasoning Effort | High / Codex GPT-6.2 Astra / High |
| Technical Design Required / Design Requirement Rationale | Yes。新增公共能力涉及跨实例身份、原子登记和父作用域撤销，需要在生产实现前冻结契约。 |
| Manual Acceptance Required | No。下表的独立预期作为后续实现的验收依据。本轮独立设计评审核对接口能否满足这些预期。 |

## 基线与取舍

MKit 基线为 `895b46ad80ecb56ef91a795da92cad65c1c1c82b`。Petbound 的 `petbound/mkit.lock` 锁定同一 SHA 和 Godot 4.7.dev5.official.a8643700c。Petbound 正式基线为 `3a2ae7c351f6a490cec4cec291feb79a7960a9df`，包含 S01 候选 `31d9dd419ee340f89d12adfde75365e9204ad3ec`。下游依据为该提交下 `docs/v2/project-management/ws1-systems-engineering/` 的 `milestones/WS1_M02_Spatial_And_Actor_Runtime.md`（S02、AC01/02/05）、`technical/WS1_M02_S01_Technical_Design.md`（§2–3、§6 S02、§8）和 `milestones/WS1_M01_S07_Integration_Acceptance.md`。S02 启动授权记录为 Cezar 消息 `f2e5960d-f208-4f56-a1bb-90732717cfc9`。

| 锁定源码及验证依据 | 已有能力与缺口 |
| --- | --- |
| [CombatRuntime](https://github.com/xiaofeiqiu/mkit/blob/895b46ad80ecb56ef91a795da92cad65c1c1c82b/addons/mkit/modules/combat/simulation/combat_runtime.gd)、[CombatContext](https://github.com/xiaofeiqiu/mkit/blob/895b46ad80ecb56ef91a795da92cad65c1c1c82b/addons/mkit/modules/combat/simulation/combat_context.gd) | attach 独占 Simulation 的 combat 域；context 记录持有 child scope 和原始随机流。bind_actors 原子验证句柄批次。context.read_actor 核实绑定并返回独立值；runtime.read_actor 还可读取未绑定的持久 Actor。只有前者能证明本遭遇资格。两者均未记录位置。 |
| [生命周期测试](https://github.com/xiaofeiqiu/mkit/blob/895b46ad80ecb56ef91a795da92cad65c1c1c82b/test/unit/modules/test_combat_runtime.gd) | 现有 identity_across_contexts_and_simulations、scoped_rebinding_and_teardown、paused_retirement_releases_only_owned_work 和 raw_cancel_is_visible_at_first_advance_handoff 用例提供隔离与退休回归入口。新空间成员的清理仍需新增断言。 |
| [SimulationClock](https://github.com/xiaofeiqiu/mkit/blob/895b46ad80ecb56ef91a795da92cad65c1c1c82b/addons/mkit/kernel/simulation/simulation_clock.gd)、[TaskScope](https://github.com/xiaofeiqiu/mkit/blob/895b46ad80ecb56ef91a795da92cad65c1c1c82b/addons/mkit/kernel/simulation/task_scope.gd)、[架构](../architecture.md) | clock 已按到期毫秒、order、入队序分派，scope 管任务，事件由 Simulation 本地 EventBus 分派。裸 cancel 没有业务通知；订阅需要 owner 主动释放。 |
| Petbound 锁定源码 petbound/game/gameplay/combat/petbound_combat_run.gd | create_bound_actor 组合属性定义、创建并绑定 Actor；schedule_input 在 idle 登记，_dispatch_input 消费 activation 后临时授予指定遭遇写窗口；reconcile_combat 负责异常撤销交接。 |

在 modules/combat 的无节点模拟层组合几何值和已有 context，Kernel 依赖方向不变。以场景 HitboxComponent、SceneTree group 或渲染位置登记成员会引入另一时钟和身份源；以进程全局 Actor 字符串作键会把两个运行的 actor_1 混在一起。此次仅需按遭遇遍历局部成员。无需 ECS、全局服务、物理帧或第二份 ActorLife。

## 候选接口及值域

以下名称标识拟议公共操作，实际基线尚无这些入口。PetboundCombatRun 持有真实 Encounter → context/world 的私有表，并保存游戏实体 → (Actor, member) 绑定。MKit 在对应 context 记录内唯一持有世界登记；世界句柄与成员句柄均由该记录核验对象身份。创建入口由该记录取得 Simulation、时钟和 scope。对外句柄只弱引用 owner；持有过期句柄不能延长已关闭世界、监听者或 Actor 的寿命。

| 受信 owner 操作 | 输入与可观察结果 |
| --- | --- |
| CombatContext.open_world(bounds, obstacles) | 每个活动 context 同时至多一个世界。校验完整布局后创建 context scope 的私有 child，返回世界能力；失败返回 null。重复打开不替换活世界。 |
| world.install_tick(period_ms, first_delay_ms, dispatch) | 仅受信组合层可在 idle 为当前世界安装一个格点任务。周期为正整数毫秒，首次延迟为至下一格点的正整数毫秒，dispatch 为已绑定确切世界、无参数的有效 Callable。世界用本地 clock.every 将任务挂在自己的私有 child scope，以空间格点 order 排队；仅入队成功返回 true。重复安装、参数非法、时刻溢出或世界失效返回 false，原任务保持原状。 |
| world.register(actor, faction, position, facing, half_extents, hurt_radius) | 完成下述事务，成功返回新的不透明 member；校验失败返回 null。用已签发且当前绑定的 Actor 对象登记，一个 Actor 同时至多一条记录。 |
| world.eligible(member) | 重读相同 context.read_actor(actor)。同时满足世界活跃、member 精确匹配当前登记、绑定仍在、dead 为 false 才返回 true。其余返回 false。此谓词仅是战斗目标的必要资格；敌对、距离、方向等在后续查询组合。 |
| world.snapshot() | 活跃时返回布局和成员的独立值快照，空世界返回空成员数组；世界已撤销返回空字典。逐成员输出权威 actor_id、阵营、中心、朝向、形状、当次读取的 dead，按 M01 分配序号升序。在同一同步读取中取最近已提交几何及当前生命；无有效绑定的行不返回。 |
| world.remove(member) / world.close() | 精确当前成员移除返回 true；未知、异世界或已移除返回 false 且无新事实。close 在安全交接清场成功或已清场返回 true；忙时返回 false 由 owner 在安全边界重试。单世界 close 完成下述世界清理后才返回成功；原 context 可继续运行，并可打开新世界。旧世界和旧 member 永久失效。 |

布局 copy-in 为逻辑平面（+X 向右、+Y 向下）正宽高 Rect2 和零个或多个静态轴对齐 Rect2，每个障碍带唯一非空布局字符串 ID，矩形须完整位于边界内。所有坐标、尺寸、端点及派生几何运算均须有限且端点可表示为严格有序。数组、字典按值复制，只接受声明字段的值类型。登记使用 Vector2 中心、正的二维阻挡半尺寸、正的受击圆半径及有限非零朝向；朝向以归一化单位向量保存，长度或归一化结果溢出、下溢成零均拒绝。阵营为调用者提供的非空、非纯空白 String，逐值精确区分，不隐式映射玩家、敌友或阵营数目。

登记口的布局合法域使用阻挡盒与受击圆的完整外包范围校验地图包含（边界含等号）；阻挡盒内部与任一静态障碍内部相交则拒绝，恰好贴面可登记。受击圆用于命中几何，不参与静态阻挡。所有派生端点须保持形状非退化。此处规定静态配置准入；演员互挡、运动接触响应、正式形状和数值属于 S01 §8 待决产品项。S02 不按阵营或另一演员的位置推断产品碰撞。可移动者还由 Petbound 在登记事务中从 stats 读取适用的有效 move_speed，要求存在、有限且非负；定点策略可取零，不在 MKit 硬编码属性名。

稳定排序取 context.read_actor 返回的 canonical actor_id 中 actor_N 的原始正整数 N（锁定版通过 ids.next_id("actor") 分配）；严格解析完整十进制后缀，不接受调用方排序键，不用字典插入序。若 M01 改变 ID 表示，须在上游同步调整序号来源与回归。快照不返回 scope、世界、Actor、Callable、StatBlock 或可写内部容器。Petbound 观察端加 run_id、encounter_id、逻辑读取时刻和 last_step_ms（初值为遭遇打开毫秒，之后仅格点提交时更新）；相同文字 ID 只用于关联。渲染、日志消费者只拿复制值，不能由 ID 换取写能力。

## 登记、死亡与退休顺序

1. 组合层只在 owner 准入窗口操作。布局打开在 idle 完成；成员增删允许 idle 或确切遭遇的受信分派，发布、操作重入与普通 advance 回调均拒绝。先校验遭遇、布局和生成参数，再取得或创建真实 Actor。已绑定者必须通过本 context 读数；未绑定的持久 Actor 由 owner 显式 bind，另一遭遇仍在使用则拒绝。游戏配置与适用速度检查在发布前完成。
2. MKit 在同一同步写门内复查 runtime/context 活性、世界/成员 scope、绑定读数非空且活着、几何值与唯一性。准备私有成员记录和成员 child scope；所有可能失败的校验/资源获取完成后，一次装入表。事务期间禁止回调观察部分状态；成功后才由 owner 记录一次生成、交付独立值事实。生成与移除事实携操作种类、run_id、encounter_id、actor_id、逻辑毫秒和提交的几何值；移除使用撤销前的最后位置。先提交再发布，同步监听读到的是提交后的成员表。拒绝时取消候选 scope、删除临时引用，不发事实、不调度；组合层仅撤回本次新建的 M01 绑定、退休仅为此尝试新建的 Actor，原先已有的绑定与持久 Actor 的属性、HP 不动。已由 M01 消耗的 ID 不回收、不承诺连续。发布已接受后若基础设施故障，保留已接受日志前缀并进入故障退休，不能伪装为未提交再试。
3. 同一运行仅 M01 更新 HP 和 dead。致死提交后的首个同步观察已可读到 dead；每次获取候选、执行已排队操作及显式命中前重新核验资格。死亡位置可观察至移除，不自动发第二次死亡或伤害。显式移除先撤销 member，再取消该成员工作、释放关联引用及订阅，成功只记录一次移除。空间移除自身不销毁 Actor；组合层按需 unbind 或 retire_actor。M01 的 unbind、单独 retire_actor 及 context 退休都必须在原写门内使关联 member 作废并清资源，重新绑定同一 Actor 必须取得全新 member，旧命令不能复活。空间清理本身不递归调用 M01 解绑。
4. **单世界关闭。** 在安全边界将 W1 标记为关闭并封写，撤销其成员，取消 W1 的 scope（含每个成员的工作和 W1 格点任务），退订 W1 的监听，清除空间绑定及其回调引用，再释放 context 中属于 W1 的世界槽位。close 对已关闭句柄直接返回 true；即使同一 context 已打开 W2，也只按 W1 对象身份处理。业务 scope、CombatContext、短命及持久 Actor 的 M01 绑定与 HP 均保留。W2 初始成员表为空，可用原 Actor 重新登记并取得新 member。
5. **遭遇退休。** 在安全边界封住新写入，先交付最后一次 M01 回执（包括 ACCEPTED_FAILED 实际前缀），再撤销世界及全部成员、取消空间 scope、释放空间记录与监听，按既有 retire_context 或 retire_scope_contexts 退休相应 context/短命 Actor，最后取消业务 parent。运行整体关闭顺序为 Runtime.close → Simulation.dispose。暂停时 idle 即可完成。整树处理只覆盖实际后代。裸 cancel 后所有读写/回调立即检查 scope 和 is_context_live，拒绝失效对象；在 advance 尾部或下次 idle reconcile（包括暂停中显式调用）按对象身份释放残留表与订阅。整个 Simulation 或时钟 sticky fault 走现有故障关闭。任何路径重复清理均不产生事实或操作兄弟 scope。
6. 登记表无需监听死亡。现有 context.subscribe 是总线订阅，寿命止于 context；对单世界提前关闭的观察注册，由世界记录保存本地总线上可独立退订的注册、过滤确切世界与成员寿命，在 remove/close 时按归属释放。每条业务登记保存自己的包装 Callable，按原 event_type 与 Callable 配对 unsubscribe，相同监听者在兄弟遭遇的登记独立。退订发生于发布栈中时，撤销标志立即阻止尚未交付的回调，物理释放在安全交接完成。展示取消订阅仅停止观察。

## 同刻接入及交付顺序

MKit 世界不调用 advance、不设第二套周期、不消费随机流。Petbound 在遭遇打开时锁定格点原点，由受信 owner 调用 world.install_tick 安装周期任务。W2 重开沿用遭遇时间轴，首次延迟取距严格下一个格点的毫秒数。任务由签发它的世界负责撤销；安装失败时 owner 关闭候选世界，不发布就绪状态。每次分派前，owner 除核验 Encounter、context、scope 和运行阶段，还须确认回调捕获的世界对象与当前活动世界完全相同，只在本次调用栈开放该遭遇的写权限，退出即撤销。普通输入沿用 schedule_input 的 order=0；空间格点使用较小 order（候选 −1），同刻先完成格点、后执行普通输入。同一阶段使用记录的发生序；外部重放先推进含该时刻的工作，再提交外部命令。S01 的格点顺序为排除失效成员并提交几何、在途接触、到期判定与真实 M01 回执、重读生命并锁存下一段意图。S02 只提供成员与活性输入。发布中、故障后或其他遭遇的回调禁止借用写窗口，暂停不推进格点。结束业务时先停周期，重入或旧凭据均不能重启；不公开 _scheduled_encounter。锁定版 schedule_input 只许 idle 登记，正式周期分派及阶段排序须在下游实现并测试。

实施顺序为上游先落地布局值和 context 所有权，再实现登记/观察及 M01 解绑、退休钩子，最后接入隔离测试。上游正式交付并验证远程检查后，Petbound 才同步确切 MKit SHA，组合真实 Actor、地图、阵营、速度配置及 owner 定时分派。S03 依赖位置/有效速度，S04 的静态过滤只依赖成员与生命；完整移动、选敌、压力预算及跨驱动联合验收归后续 Story。S02 不决定正式敌对关系、平局策略、运动响应、地图尺寸和步长。重大模块边界、修改既有 M01 契约、尚未批准的公共接口先按正式规范单独取得相应批准；HLD 或产品修订交负责人。此候选及 S01 原型均不会解除生产实现门禁。

## 验收向量与证据

以下为固定测试输入与独立预期。MKit 用真实 Simulation、CombatRuntime、Context、ActorLife，固定同平台、种子和伤害策略。Petbound 再用真实 begin_run/create_encounter 和 owner 路径验接缝。每例保存输入、基线/候选 SHA、返回值、逐步快照、任务计数、观察日志及 M01 直接回执。

| ID / 覆盖 | 操作 | 独立预期 |
| --- | --- | --- |
| S02-V1 / M02-AC01 | 边界 [0,10]×[0,8]，障碍 [4,6]×[2,4]；半尺寸 (0.5,0.5)、半径 0.5。在 (0.5,1)、(3.5,3)、(8,6) 登记 A/B/C 三阵营，朝向 (2,0)。按逆序登记 actor_10、actor_2、actor_1。修改传入障碍和返回成员数组。 | 三者均成功，前两者分别贴边、贴障碍。再读仍是原布局、三个原坐标、朝向 (1,0)，行序 1、2、10；生成各一次，HP 无变化。 |
| S02-V2 / M02-AC01、02 | 分别输入 (0.25,1)、(3.75,3)、NaN、零朝向、非法形状、空阵营、重复 Actor、伪句柄、同一运行另一 context 的 Actor、另一同名运行的 actor_1；另以重复障碍 ID 打开世界。组合层另测缺少有效速度的新短命 Actor 及已有持久 Actor。 | 非法布局未创建世界；每次拒绝前后成员、工作数和事实序列相等；两个运行 HP 与既有绑定不变，新短命 Actor 无残留。改正位置后可首次成功，已登记者仍只有一条记录。 |
| S02-V3 / M02-AC02 | HP=10、防御 0 的 B 受到真实 M01 确定性 10 点伤害；同毫秒再查 B。另移除活 C 两次、解绑并重绑 C。 | M01 回执按 hit、damage、death，仅首次致死；B 快照 dead=true 且位置保留，eligible=false。C 第一次移除即消失，第二次无事实；HP 保留，旧 member 即使重绑仍拒绝，新登记才有资格。另在未显式 remove 时直接解绑再重绑，旧 member 同样失效。 |
| S02-V4 / M02-AC05 | 两个同名运行，主运行内另开兄弟遭遇；各自登记成员、挂一项待办与一个计数监听。分别在暂停 idle 退休遭遇、裸取消父 scope 后暂停 reconcile、回调中撤销后 advance 尾部清理，各重复关闭。之后发布同型事件并推进过原到期点。 | 被关分支不可读写；空间子树 pending=0，旧任务/监听计数增量 0，释放后以弱引用或总线实际注册数验证无持有。短命 Actor 读取为空，持久 Actor 保留原 ID/HP。两个兄弟各恰好执行自己的任务/监听，与单跑对照相等；重复关无新事实。 |
| S02-V5 / M02-AC05 接缝 | 在同毫秒放入格点和普通输入，输入读取最后提交时刻；在同步观察中尝试写及重入推进；另一次无观察者。暂停后恢复，以大步和不规则切分跨同一格点。 | 顺序均为格点先、输入后，输入只见提交值；拒绝重入，暂停区间无提交，两次运行离散日志及成员序相同。周期调度和真实游戏组合的证据由 Petbound 提供。 |
| S02-V6 / M02-AC05 单世界关闭 | 同一遭遇 t=0 打开 W1，登记一个 context-scoped Actor（HP=10），安装 10 ms 周期及同型事件监听。t=5 在 idle 连续两次关闭 W1，保留遭遇；打开 W2，先读空成员表，再以同一 Actor 登记、安装下一格点 t=10 的周期及监听。再次调用旧 W1.close()，发送一个匹配 W2 的测试事件，推进至 t=21。 | 首次关闭后即断言 W1 任务句柄非 pending、子树 pending=0、总线已移除 W1 的包装 Callable；context.read_actor 仍返回原 ID、HP=10、dead=false。重复关闭均成功，无新增事实；W2 拒绝旧 member，接受新 member。记录每次任务入口的世界对象和逻辑毫秒，精确等于 [(W2,10),(W2,20)]，监听次数 W1=0、W2=1。仅 W2 的下一次格点仍在队列，W1 自首次关闭返回后事实增量为零。 |

**V6 的时钟依据。** 在锁定引擎的隔离入口用真实 SimulationClock 建立遭遇 scope 及 W1 child，按 V6 的时刻调用 every、advance 和 child.cancel，再在相同遭遇创建 W2 child。推进至 21 ms 实测 W1 句柄已出队，W1 待办为 0，回调日志为 W2 的 [10, 20]，遭遇待办为 1，下次到期为 30 ms。此验证覆盖底层周期撤销；世界接口、Actor 绑定和退订仍须在实施时执行完整 V6。

**验证与兼容性。** 本提交更新设计、技术目录与站点导航。导航 HTML 触发完整 CI 路径，按锁定引擎执行仓库检查与森林示例回归。上表是后续实现的测试要求。既有调用方可继续只使用 M01；不升级引擎、插件版本或存档 schema。未来新增公共行为时按 [Compatibility](../compatibility.md) 更新 CHANGELOG、源码 `##` 与 `make docs-api`，在精确引擎执行 `make check GODOT=…` 和 `make forest-test GODOT=…` 并核验 CI。下游锁定同步后另验 owner 周期调度和真实遭遇清理。本候选交独立只读 Reviewer 按确切候选及基线评审，正式交付由 ForgeRelay 门禁处理。
