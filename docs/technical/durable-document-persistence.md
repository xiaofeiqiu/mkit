# Durable Document Persistence — 技术设计候选

- 来源：Petbound WS1-M04-S02，消费要求见 [S01 §2.2](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ff88f243aa25c13e22862f98815e43cfc10f7e8d/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M04_S01_Technical_Design.md#22-mkit-上游一耐久文档存储的消费要求s02)；[Story 与 AC](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/master/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M04_Profile_Inventory_Transactions.md#ws1-m04-s02--mkit-durable-document-persistence--lock-sync)。
- MKit 基线：`80772330f862ce8039ce446200b682496c93d0f9`（亦为 Petbound 当前 lock），Godot `4.7.dev5.official.a8643700c`。
- 状态：候选，独立 Design Review 与正式批准/合入前不作为生产实现依据。普通技术设计，Manual Acceptance Required: No；不豁免公共契约的批准门禁。
- 范围：仅 MKit 通用 JSON 文档持久化；不包含 Petbound 档案 schema、修订号、幂等台账、恢复采纳策略、启动非正常关闭标记、S03 严格余额或下游界面。

## 1. 证据、缺口与方案

在锁定基线，[SaveService](https://github.com/xiaofeiqiu/mkit/blob/80772330f862ce8039ce446200b682496c93d0f9/addons/mkit/kernel/save/save_service.gd) 的 `save_game` 同时负责收集场景树/作用域数据、构造 envelope、写临时文件、回读校验、备份轮转、改名替换与信号发布；`_rotate_backups` 已保护损坏或缺失主档时的备份；`_read_candidate` 解析 JSON、迁移旧 envelope 并对场景做 preflight。`load_game` 自动选首个可用副本，持有阻断状态。写盘失败返回布尔值，无法表达替换报错但已生效；场景树之外的调用方不能提交暂存文档或只读枚举副本。[SaveData](https://github.com/xiaofeiqiu/mkit/blob/80772330f862ce8039ce446200b682496c93d0f9/addons/mkit/kernel/save/save_data.gd) 已提供 JSON 安全整数范围与严格数值读取。现有 [SaveService unit tests](https://github.com/xiaofeiqiu/mkit/blob/80772330f862ce8039ce446200b682496c93d0f9/test/unit/kernel/test_save_service.gd) 覆盖 roundtrip、重复 id、无效 payload、schema v1 迁移、临时路径替换等；[bootstrap tests](https://github.com/xiaofeiqiu/mkit/blob/80772330f862ce8039ce446200b682496c93d0f9/test/unit/kernel/test_game_bootstrap.gd) 使用两份备份配置。以上是静态取证，并非本次运行测试结果。

选项：

| 方案 | 评价 |
| --- | --- |
| 扩展场景树 SaveService 或先修改活对象再调用 save_game | 仍耦合 Node、发布、恢复策略与暂存提交，不能作为独立无场景树文档存储。 |
| 独立新 writer，但保留旧 SaveService writer | 两套文件协议会产生语义偏差，特别是故障、备份和替换。拒绝。 |
| 提取单一文档存储机制；SaveService 作为 envelope/场景适配器 | 复用原路径命名、顺序和轮转原则；两类调用方共享物理读写协议。推荐。 |

## 2. 归属、生命周期与调用约束

新增 Kernel/save 下 `DurableDocumentStore`（`RefCounted`）。不依赖 Node、ServiceRegistry、modules、时间或随机服务，不发业务事件，不持有游戏对象，不采纳副本、不修改游戏状态；只拥有构造参数和当前调用的临时值。保存时调用方提供完整待写文档与校验回调，恢复时调用方独立选择并采纳。SaveService 仍负责场景收集、envelope 迁移、preflight、restore、阻断状态及现有信号。

- 构造接收显式 `path: String`、`backup_count: int`（0–2，与现有 SaveService 一致）。路径必须非空，指向已有父目录内调用方独占的普通文件位置，支持 user://、res:// 可写位置及绝对路径；不创建父目录，不支持别名/符号链接或任意外部文件修改。主档与其后缀槽位归同一调用方；调用方保证路径之间无重叠。旧 SaveService 的 backup_count 继续 clamp 到 0–2。
- 同步、单写者；调用方须串行化对同一主档路径的所有读写（包括不同实例、线程、进程），不承诺多写者互斥。校验回调必须同步、确定、无 I/O、无副作用，不得重入同一存储；同一实例的重入调用应明确拒绝，不能打断外层写入。不同独占路径互不影响。
- 写入输入与输出均为隔离的值文档；回调接收深拷贝，不能改变待写值或实际返回的候选。调用结束不保留文档引用。空字典是合法形状，是否符合应用 schema 由校验器决定。

## 3. 公开契约（候选）

拟议签名：

- `DurableDocumentStore.new(path: String, backup_count: int = 0)`
- `write_document(document: Dictionary, validate: Callable, backup_policy: BackupPolicy = BackupPolicy.ROTATE) -> WriteResult`
- `read_candidates(validate: Callable) -> ReadResult`

结果使用类型化只读语义的值记录（可用嵌套 RefCounted 结果类与枚举，或独立同域类；不得用本地化文字作为机器判定）。不暴露可变内部引用。validate 接收解析后的 Dictionary，返回 String，空字符串为通过；非空为拒绝原因。无效 Callable 或返回非 String 是明确的校验契约错误，而不是通过。数据是有限、无循环的 JSON 对象（Dictionary/Array，字符串键，null/bool/string/有限数值）；StringName 可无损归一为字符串，归一后键冲突拒绝；不接受对象、任意 Variant 自动转字符串、NaN/Infinity 或不可精确往返的整型（绝对值超过 SaveData.MAX_SAFE_INT；64 位标识用十进制字符串）；浮点用完整精度 JSON 写出。校验面对 JSON 解码数值，整数规则可直接用 SaveData.read_int；不依赖 GDScript int/float 的存储类型。写入前先验证树的类型、循环与数值域、序列化并解码规范文档；若不能无损表示则拒绝，不能先写入有损结果再以解析成功证明合法。

### 3.0 备份保留策略（BackupPolicy）

`BackupPolicy` 是本次写入的显式二值枚举，只有 `ROTATE` 和 `PRESERVE`；未知枚举值在任何磁盘改动前以 NOT_COMMITTED / INVALID_ARGUMENT / PREPARE 拒绝。不是存储实例的可变状态，不跨调用继承，不改变构造时的 backup_count 或 read_candidates 可见槽位。

- **ROTATE（默认）**：正常提交沿用原有备份轮转规则。调用方仅在已确定当前主档为正常写入所依据的权威状态、且允许轮转时使用；存储层不根据文档内容、时间戳或修订号作此判断。
- **PRESERVE**：恢复提交使用的通用保留模式。无论主档是否合法，完全跳过备份轮转及备份临时文件的写入、替换、删除和清理；本次调用在成功、未提交、不确定或进程终止时均不得改动任何现存备份槽及其临时文件，也不创建缺失备份。仍执行同一主档写入协议与三态收敛；只有主档及其本次临时文件可被该调用修改。保留模式不会自动采纳或恢复任何文档。
- **Petbound 消费约束（S05）**：依据 [S01 §6.2–6.3](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/master/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M04_S01_Technical_Design.md#63-确认恢复)，owner 在 blocked_recovery 中重新读取并校验选定候选，构造完整恢复文档，所有 confirm_recovery（包括选中合法主档）必须显式调用 PRESERVE。候选读取、确认及写入间由同一 owner 串行化。仅 COMMITTED 后才按下游契约采纳；NOT_COMMITTED / UNCERTAIN 继续阻断并按下游契约重新核实，不用 ROTATE 重试恢复，也不降低 backup_count 隐藏候选。常规提交仍用 ROTATE。任何保留备份与新主档的权威关系、修订号及后续启动判定均由 Petbound 依据正式规则负责。

选择每次写入的枚举而非临时创建 backup_count=0 的 writer：读取诊断、备份配置和写入保护是不同职责，显式策略保留同一份配置和所有候选可见性，避免误用默认轮转或在失败后遗漏备份。两种策略共享同一个主档写入实现，仅在轮转步骤分支；不引入第二套 writer，也不让 Kernel 识别游戏修订号。

### 3.1 WriteResult

| 字段 | 意义 |
| --- | --- |
| status | NOT_COMMITTED / COMMITTED / UNCERTAIN |
| code | 稳定错误/诊断码（OK、INVALID_ARGUMENT、REENTRANT、INVALID_DOCUMENT、ENCODE_FAILED、TEMP_OPEN_FAILED、TEMP_WRITE_FAILED、TEMP_FLUSH_FAILED、TEMP_READ_FAILED、TEMP_PARSE_FAILED、TEMP_MISMATCH、VALIDATOR_CONTRACT_ERROR、VALIDATION_FAILED、BACKUP_COPY_FAILED、BACKUP_REPLACE_FAILED、PRIMARY_REPLACE_FAILED、REPLACE_UNCERTAIN、REPLACE_CONFIRMED 等） |
| step | NONE / PREPARE / TEMP_OPEN / TEMP_WRITE / TEMP_FLUSH_CLOSE / TEMP_READ / TEMP_VALIDATE / BACKUP_COPY / BACKUP_REPLACE / PRIMARY_REPLACE / RECONCILE |
| diagnostics | 包含实际槽位、引擎 Error（如有）、清理失败及 validator 细节的独立值列表；不替代 status/code |

正常成功为 COMMITTED/OK/NONE；替换报错但已确认目标值为 COMMITTED/REPLACE_CONFIRMED/RECONCILE（原引擎错误留诊断）。未提交与不确定必须有非 OK 的 code。提交后不得因为清理、观察者或诊断改变为失败。Godot close() 无返回错误码：必须在 flush 后、close 前检查可观察错误；不声称能检测引擎不暴露的关闭错误。

### 3.2 ReadResult

顶层有调用状态（OK / INVALID_ARGUMENT / REENTRANT 等）及诊断；正常调用按固定顺序返回 primary（slot 0）、backup_1 … backup_n，包括不存在及非法槽，而非只返回成功项。每槽提供 slot/path、presence（PRESENT / MISSING / UNKNOWN）、valid（bool）、document（合法时为独立解析值，否则 null）、code（OK / MISSING / PRESENCE_UNKNOWN / READ_FAILED / INVALID_JSON / VALIDATION_FAILED / VALIDATOR_CONTRACT_ERROR）、diagnostic。UNKNOWN 明确表示无法证明存在或缺失，不等价于 MISSING，不能用于新档判定。空文档与失败区分。另列 primary.tmp 和各启用 backup 临时文件的存在性、诊断；它们不是候选，不进行采纳、不轮转、不删除、不修复。路径探测使用直接读取和必要的父目录探测，不能把权限或 I/O 错误当作文件不存在。候选读取不发信号，不建立档案，不更改任何文件字节或阻断状态。

## 4. 单一文件协议

槽位名：primary = path；backup_i = path + ".bak%d"；每个槽位的临时文件 = 对应路径 + ".tmp"。所有临时文件在目标同一目录。只写临时文件，永远不先删除有效目标以便改名；ROTATE 保留旧 SaveService 备份顺序和非法主档保护，PRESERVE 执行 §3.0 的完整备份保留契约。

1. 检查配置、backup_policy、回调及值域，生成完整序列化文本和对应规范解码值。输入失败不得触磁盘。
2. 写主档临时文件；检查 open、store、flush 错误，关闭，触发 K1。重新读取完整文本、解析对象、比较预期规范值并调用校验器；任何差异（即使另一份合法文档）都拒绝，触发 K2 仅在全部通过后。
3. 记录写入前主档观测：存在且可读时保存其原始字节；确证不存在则记录 MISSING；其余为 UNKNOWN。原始字节用于失败收敛，不能只保存校验/迁移后的值。按本次 backup_policy 执行唯一分支：
   - PRESERVE：不执行任何备份变更，包括备份临时文件的创建、覆写或清理；不以主档合法性决定是否保留。无需为轮转判断主档合法性；原始字节观测仍不可省略。
   - ROTATE：判断主档合法性；若主档非法、缺失或无法判定合法，保持全部备份槽不变。若合法，按 n→1 逆序轮转，每一步从上一槽位读取并校验完整内容；源缺失/非法则保留目标（不可把非法源覆盖合法备份；无法确定读取状态时保守失败并留诊断）。复制到目标临时文件后确认完整、内容与源字节一致，再触发 K3 并原子改名到备份目标。中途失败时先前已完成的轮转可保留，但任何正式备份只能保持原文件或变为完整的旧文件；主档字节不变。
   - 两种模式均在此步骤完成后触发 K4（包括 PRESERVE、0 份备份或无需实际轮转）；后续主档替换与三态结果逻辑完全共享。
4. 对主档临时文件执行同目录原子替换（现有 DirAccess.rename_absolute，不用 remove+rename 或直接覆盖写）；返回 OK 即到达线性化点，触发 K5，返回 COMMITTED。不得在成功改名之后再用后续 I/O 失败推翻提交。
5. 若主档替换报告错误，立即重新观察主档并按以下优先顺序判定（只读，不自动重试替换或回滚备份）：

| 替换报错后的观测 | status |
| --- | --- |
| 可读、合法，JSON 规范值等于本次预期文档 | COMMITTED（即使旧文档与新文档本来相等；K5 在确认后触发） |
| 与写入前主档原始字节完全相同，或前后均确证 MISSING | NOT_COMMITTED |
| 无法读取/探测、旧值未知且无法确认新值、或其余任何内容 | UNCERTAIN |

比较新值不依赖空白、字典插入顺序或 JSON 数字存储类型；对解析后的 JSON 树使用保留类型的结构等价（对象键/成员无序、数组有序、布尔不等于数字、字符串不等于数字，数值精确比较），可使用稳定排序且完整精度的规范序列化实现。回读必须用原始值比较，不能用可能迁移后的 envelope 判定两个不同文档相等。旧值以原始字节相等证明未改变（包括非法 JSON）。替换之前失败为 NOT_COMMITTED；已旋转备份不是主档提交。清理仅针对本次使用的临时文件，尽力删除；PRESERVE 的清理范围只有主档临时文件，不得碰触任何备份临时文件。删除失败追加诊断，不升级/降级结果。UNCERTAIN 不主动采纳任何副本，由 owner 处理；残留 temp 只作诊断。禁止重复发起写入以把 UNCERTAIN 隐藏成成功。

该协议保证的是独占路径下的进程终止一致性目标，依赖目标文件系统同目录 rename 的替换原子性及 FileAccess.flush；不保证 OS 崩溃、断电或文件系统故障的 fsync 持久性。必须以实际目标平台测试验证，不以接口名推导已验证保证。下游 V07 在 macOS/Windows 的实测及产品恢复策略仍属 S06/S05。

## 5. 故障与终止点（测试契约）

实现同一内部文件操作端口，真实实现映射到 FileAccess/DirAccess 的 probe、read、open/store/flush/close、copy、rename、remove。单次调用不使用全局开关。测试用子类/fixture 注入该端口与内部步骤观察者；正常构造没有注入参数，不暴露公开测试设置，不允许正式游戏代码覆盖或触达内部钩子。Petbound 测试（非 game/ 生产代码）可通过专用测试子类覆写明确的测试接缝；不得复制 writer，不通过 SaveService 反射改全局状态。实现时在源码记录测试钩子签名和禁止生产使用的约束；所有物理操作走同一真实或测试端口。

| 终止点 | 触发位置 | ROTATE，份数 1，初始 primary=N、backup=N−1，拟写 N+1 |
| --- | --- | --- |
| K1 | 主临时文件写入、flush、close 之后，回读之前 | primary=N，backup=N−1 |
| K2 | 主临时回读、内容比较及校验通过后，轮转之前 | primary=N，backup=N−1 |
| K3 | 某备份临时文件复制且完整核对后、替换对应备份之前（附 slot） | primary=N，backup=N−1 |
| K4 | 所有轮转结束、主档替换之前 | primary=N，backup=N |
| K5 | 主档替换已确认成功、返回调用方之前 | primary=N+1，backup=N |

K1、K2、K4、K5 每次到达各一次；K3 对每个实际复制的备份各一次（PRESERVE 或 0 份时无、ROTATE 且 2 份均合法时 slot 2→1）。正常一份备份 ROTATE 成功路径严格 K1→K2→K3→K4→K5。PRESERVE 成功路径严格 K1→K2→K4→K5：例如初始主档 10、备份 11，拟写恢复文档 12，K1/K2/K4 的主档仍为 10，K5 为 12；所有已到达终止点的备份及其临时文件原始字节均不变。测试可在回调中硬终止测试子进程；观察者返回值不改变业务状态，不提供取消或 rollback。故障端口可模拟单步失败、部分写入后失败、rename 报错但实际替换、rename 后不可读、探测不确定与清理失败；不得把测试端口的异常行为写进真实 I/O 逻辑。测试使用隔离临时目录，不触及真实用户档案。

## 6. SaveService 集成与兼容性

保留现有 class、方法、信号、导出属性、路径命名、envelope schema 2 和 v1 迁移。SaveService.save_game 仍在原位置检查阻断与实体 restore、收集根/实体/scope 并构造 envelope；随后使用默认 ROTATE 调用共享文档 writer，不再包含 FileAccess/DirAccess 写入及备份逻辑。旧 SaveService 不引入新的游戏恢复策略或确认接口；其自动采纳行为与非法主档备份保护仍按原约定，显式恢复保留模式由采用新文档 API 的 owner 使用。遗留序列化适配必须保留当前 JSON 表达和已支持的 payload（包括当前旧 codec 的 Godot 类型归一）；可在 SaveService 适配边界把原 JSON 序列化结果解码为规范值，再交给公共 writer；不得另起文件写入路径。若实际消费方存在不可无损转换的值，先调查并单独评审兼容性，不默默丢弃或制造第二套 writer。公开新文档 API 不继承遗留的隐式转换。

SaveService 验证适配器在独立副本上执行现有 envelope 迁移及 preflight；通用候选 document 保持原始解码值，旧 load_game 只对选中的合法候选执行原迁移并 restore（roots 先于 entities），不能让迁移污染通用的相等判定。保持候选尝试顺序、load_errors/last_load_status 语义、has_save_files 对主档/启用备份的查询，以及 restore 失败时停止尝试的现有约定；文档层不管理 _blocked_paths。旧 save_game 仅 COMMITTED 返回 true 并发 save_completed；NOT_COMMITTED 或 UNCERTAIN 返回 false 并发一次 save_failed。UNCERTAIN 的旧适配器必须阻断后续写入直至原 load_game 成功恢复；新文档调用方直接获得三态，自己控制收敛。确认替换成功后即使系统报告错误，旧信号也应只发布成功一次；这是明确的行为修正，记入 CHANGELOG，不改变 envelope schema。

## 7. 验收标准与独立预期

使用 GUT 隔离入口，新增 kernel 文档存储测试；对真实文件进行字节快照，除模拟不能直接制造的 I/O 返回外用真实文件操作；对每项记录测试名、候选 SHA、Godot 版本、输入、预期、实际结果。每个测试独立创建路径并清理，失败不依赖顺序。

| ID | 输入 / 操作 | 必须观察到的结果 |
| --- | --- | --- |
| DD-01 | 无场景树/服务，初始无文件；写 {"revision":1,"count":9007199254740991,"enabled":true,"items":[null,"a"]}；读候选；更改返回字典后重读 | COMMITTED；槽 0 合法，备份缺失；文档结构与输入等价；返回值互不别名；无服务/业务事件。 |
| DD-02 | 主档 N=3，备份 2、1；写 4；重复 0/1/2 份备份 | 主档 4；1 份时 backup_1=3；2 份时 backup_1=3、backup_2=2；0 份不新建备份；临时文件不被列为候选。 |
| DD-03 | 初始 3/2/1；分别让临时打开、部分 store、flush、回读、解析、合法但不同的回读值、validator 拒绝、备份 slot 2/1 copy 或 rename 失败 | 每个替换前失败均 NOT_COMMITTED、主档原始字节不变、稳定 code/step 与失败吻合；备份仍各为完整原内容或已完成轮转的完整旧值；清理失败只加诊断。每项独立复位初始状态。 |
| DD-04 | 拟写 4；替换报错后分别留下原主档 3、实际写入 4、读不到或留下第三份合法 9、留下损坏内容 | 分别 NOT_COMMITTED、COMMITTED、UNCERTAIN、UNCERTAIN；前后确证不存在的首次写入失败为 NOT_COMMITTED；旧损坏原始字节未变为 NOT_COMMITTED；新旧相同且确认等于新值为 COMMITTED；错误状态不能被清理覆盖。 |
| DD-05 | ROTATE 下主档损坏或缺失，备份 2/1 合法；显式写入 5；另测合法主档但上一备份非法 | 写入成功时主档 5、损坏/缺失主档场景的两份备份原始字节不变；合法主档场景非法备份不覆盖更旧合法备份。 |
| DD-06 | 主档 malformed JSON、备份 1 合法、备份 2 缺失、两个残留 temp；另注入不可探测/不可读 | 固定顺序及完整槽位；合法值、错误码与 presence 正确；UNKNOWN 不是 MISSING；两类 temp 只诊断；读取前后所有文件字节不变，无采纳或阻断变化。 |
| DD-07 | 含 NaN/Inf、超安全整数、循环容器、对象、非字符串键或键冲突、非法 callback、回调改变入参、回调重入 | 不合法输入在写盘前拒绝；回调修改不污染输入/候选/比较；重入拒绝、外层仍按真实结果结束；数值与 bool/string 不混淆；相同文档不同空白/键序等价。 |
| DD-08 | 真实一份备份成功路径、两份、零份；分别在各点记录实际文件快照 | K1–K5 顺序和次数如 §5；每个快照满足独立预期；K3 在两份时按 slot 2→1；无观察者与有只读观察者的结果和正式文件一致。下游真实进程终止试验仍属 S06。 |
| DD-09 | 原 SaveService GUT/Bootstrap、场景实体与 scope roundtrip、schema v1 迁移、损坏主档回退、两次替换及信号；适配器三态结果映射 | 原 schema 与迁移不回归，恢复顺序与旧路径兼容；COMMITTED 只发一次完成；UNCERTAIN 阻断后续保存、直至成功恢复。 |
| DD-10 | 真实本地文件替换，在目标平台跑隔离文件协议测试及现有 demo | 无直接覆盖写/先删主档；证明实际替换行为；仅报告实际运行的平台与引擎。 |
| DD-11 | 显式恢复保护：初始合法 primary=10、backup_1=11；PRESERVE 写入合法恢复值 12。独立复位后分别注入正常替换成功、替换报错但新值生效、替换前失败、替换报错且旧主档不变、替换报错且主档不可读或为第三值；另在 K4 硬终止隔离测试子进程并重新读取。对 2 份备份重复（backup_2=9，备份临时文件预置不同字节），另测缺失备份、0 份、非法主档及未知 backup_policy。 | 成功及报错但已生效均 COMMITTED 且主档=12；替换前失败或旧值不变均 NOT_COMMITTED 且主档原始字节不变；不可读/第三值为 UNCERTAIN，不自动采纳或重试；K4 终止后主档=10，备份 11 仍合法可读。所有分支中备份及备份临时文件原始字节和存在性不变（缺失不创建）；无 K3，成功时 K1→K2→K4→K5；以原配置重新 read_candidates 仍列出全部启用槽位。不允许在成功后补轮转。未知策略在写盘前拒绝。再用同一实例做一次正常 ROTATE，验证策略不泄漏、仍按 DD-02 轮转。K4 子进程用例与真实组合的 S06/V07 互不替代。 |

DD-01–DD-08、DD-11 覆盖 S01 §2.2 与 M04-AC04/05 的上游机制；DD-09–10 是共享 writer 回归及可行性验证。不以文档表格代替实现测试。MKit 实现须运行 `make docs-api GODOT=<locked>`（公开 API 源注释与生成文档）、`make check GODOT=<locked>`，CI 另执行 `make forest-test GODOT=<locked>`。本设计 PR 仅 Markdown，按 docs-only CI 和独立设计评审验证；未执行 Godot，不报告上述测试 PASS。关键平台原子替换/进程终止能力须在真实实现阶段验证，证据不足不作保证。

## 8. 交付顺序

1. 独立上游设计 PR（本文件与索引），独立 Design Review 及适用批准后合入 main。
2. 独立 MKit 实现 PR：共享存储、SaveService 适配、测试、Architecture/CHANGELOG/API 注释与生成 reference；按已批准契约验证、独立 Code Review、正式合入。已全部实现的临时技术设计按目录生命周期归档到 Git 历史，不维护两份 API 权威。
3. Petbound 单独同步已交付的精确 MKit SHA 与 lock（通过其既有 mkit_copy 工具），执行 `make check`、副本一致性和独立评审。S03 可独立并行，两个 lock 同步必须串行，以最新已交付上游提交为基线，不覆盖另一任务的已验收能力。
4. S05 消费正式 writer 与候选列表，S06 验证真实组合的 V07，不把 S02 上游机制验收或设计 PR 当作 M04 端到端验收。

待确认：本设计公共 API 命名、JSON 值域、显式备份保留策略、旧适配器 UNCERTAIN 阻断语义及隔离测试接缝需独立审查并获适用批准；Godot 运行与真实平台耐久证据留实施阶段。未作产品决策，不阻塞于 D-M04-01/02。
