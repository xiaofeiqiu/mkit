# WS1-M02-S02 上游实现验证

批准基线为 `48ab7313c4521b18192b28850b1e048d18169fd8`。独立预期取自[技术设计的验收向量](spatial-world-actor-lifecycle.md#验收向量与证据)。`test/unit/modules/test_combat_runtime.gd` 使用真实 Simulation、CombatRuntime、ActorLife 和 EventBus，固定种子 12345、流种子 777。实现与测试在同一候选提交，可用 `git rev-parse HEAD` 标记复跑日志。

| 向量 | AC | 本地断言核对的结果 |
|---|---|---|
| V1 | 01 | 10、2、1 逆序登记后按 1、2、10 读取；贴边和贴障碍成功。修改输入和读出副本后，原障碍、位置、阵营和单位朝向均保留。 |
| V2 | 01、02 | 非法布局未占用槽位。伪造、跨 context、同名跨运行句柄及非法几何均拒绝；修正后首次成功。中心 (3.5, 3) 的阻挡盒半宽 0.5000000596046448 被拒，改为 0.5 后贴面成功。在 x=1 的障碍面和地图边界，半宽为 1 的阻挡盒在中心 x=0 时登记成功；右移 2⁻⁶⁰ 后拒绝，成员快照和待办数保持原值，左移同样距离后成功。布局校验也区分舍入后相等的地图和障碍右端。重复登记前后快照相等，原生命、事件序列和工作数保留。 |
| V3 | 02 | 10 HP 归零，回执依次为 hit_resolved、damage_applied、entity_died；首条事实的同步观察已读到 dead=true 和 eligible=false。活成员移除、直接解绑及单 Actor 退休均撤销旧资格。 |
| V4 | 05 | 暂停退休、裸取消后暂停交接、回调中取消后 advance 尾部退休三条路径均清空空间子树。短命 Actor 已释放，持久 Actor 保留原 ID 和 7 HP。被撤销分支的监听和周期计数均为零，同运行兄弟和独立运行各收到一次事件并执行一次周期。 |
| V5 | 05 | 暂停推进 20 ms 的提交数为零。恢复后单步 21 和分段 1、8、2、10 在有或无观察者时均得到 grid(10)、input(10)、grid(20)。发布中写入及重入推进被拒，精确 context 消费 activation 后，owner 在输入栈内可登记和移除本世界成员；兄弟世界、同步事件监听和窗口结束后的写入均被拒。 |
| V6 | 05 | 首次延迟 1 ms 加最大整数周期溢出时，安装被拒、队列为空，随即可安装 10 ms 周期。5 ms 关闭 W1 即验证原任务非 pending、子树为零且原包装回调已退订。W2 初始为空，保留原 Actor 的 10 HP；再次关闭 W1 后，入口仅有 (W2,10)、(W2,20)，监听 W1=0、W2=1，剩余一个 30 ms 到期任务。 |

在仓库根目录指定 Godot 可执行文件，确认版本为 `4.7.dev5.official.a8643700c` 后执行：

```sh
make check GODOT="$GODOT"
make forest-test GODOT="$GODOT"
GODOT_BIN="$GODOT" tools/godot_sandbox.sh --headless -s addons/gut/gut_cmdln.gd \
  -gtest=res://test/unit/modules/test_combat_runtime.gd -gunit_test_name=s02 -glog=2 -gexit
```

本地运行通过 267 项 Kernel、374 项 Modules、76 项 Integration 测试，demo auto-run 通过，森林示例输出 `WF_SMOKE_OK`。单独执行 S02 得到 7 个测试、386 项断言通过。API 参考随 `make docs-api` 生成，`make check` 核查其与源码一致。Petbound 的生成与移除事实、速度校验、游戏周期组合及锁定版本集成由下游交付验证。
