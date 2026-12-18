# 独立气闸（Standalone Airlock，无需 Sentinel）

用于没有部署 Sentinel 认证服务器 / 审计服务器的区域。完全自包含，只运行在
ComputerCraft / CraftOS-PC 的有线 modem 网络上：

- **不需要** Sentinel 的任何文件、PSK、`terminal_keys.db`、`users.db`、`/auth/` 目录、认证服务器或审计服务器。
- **没有权限校验与分组**：没有角色、没有 `role_policy`、没有 `operator/admin` 门槛。
- **不写任何审计或操作日志**：不向 Sentinel 审计服务器发送事件，不在终端或控制器上生成本地日志文件。
- **每个气闸 3 台电脑**：内部终端同时充当控制器 + 内部 UI，两台外部终端是纯操作面板。
- **只有一个选项 `Cycle`，输出锁存**：打开哪一侧，该侧红石就一直保持输出（true/15），不会自动关门/超时；直到再按一次 `Cycle` 切换到另一侧。
- **双门互锁**：任何时刻两路红石不会同时为 true；切换时先关当前侧，等待 `equalize_ms`，再打开并锁存目标侧。
- **状态持久化**：锁存中的开门侧和切换中的目标侧写入内部终端本机 `/airlock_state.db`，重启后恢复并重新输出对应红石。
- **多个气闸可共用同一有线网络 / 同一频道**：每个控制器用唯一的 `airlock_id` 过滤请求。

## 方向规则（只有一个 `Cycle` 按钮）

| 终端 | 按 `Cycle` 时 |
|---|---|
| `OUTER_A`（外部 A，外门侧） | 目标固定为**外门**（`station_targets.OUTER_A = "outer"`）。若外门已锁存开着，保持外门（`holding`）；若内门开着，先关内门、等 `equalize_ms`、再打开并锁存外门（`switching`）；若两门都关，直接打开并锁存外门（`opened`）。永远不会把内门作为目标。 |
| `OUTER_B`（外部 B，另一侧内门侧） | 目标固定为**内门**（`station_targets.OUTER_B = "inner"`）。若内门已锁存开着，保持内门（`holding`）；若外门开着，先关外门、等 `equalize_ms`、再打开并锁存内门（`switching`）；若两门都关，直接打开并锁存内门（`opened`）。永远不会把外门作为目标。 |
| `INNER`（内部控制） | 目标为**当前锁存侧的相反侧**（`station_targets.INNER = "toggle"`）：外门开着 → 切到内门；内门开着 → 切到外门；两门都关且无历史 → 默认打开外门。切换流程同样是先关当前侧 → 等 `equalize_ms`（期间 `busy`，两路输出都是 0）→ 打开并锁存目标侧。 |

每台终端只能把循环打到自己那一侧：A 固定外门、B 固定内门；内部控制按当前锁存侧反向切换。物理位置不同可通过控制器的 `station_targets` 调整（`"outer"` / `"inner"` / `"toggle"`）。握手/回包里的 `station` 仍是站点名，不是方向。

- 输出是**锁存**的：`true`（红石 15）会无限期保持，没有 `outer_hold_ms` / `inner_hold_ms` 之类的自动关闭计时；只有一次新的 `Cycle` 切换才会改变。
- **按任意键循环**：主界面只有 `Cycle`，提示 `Press any key to cycle...`；按任意键（或粘贴）直接触发一次 `Cycle`，不需要输入 1/回车。
- **成功自动返回**：操作成功（`[OK]`）后只显示结果并在 2 秒后自动回到菜单，不需要按回车；被拒/出错（`[Denied]`/`[Error]`）仍停在结果页，按任意键继续，便于查看原因。
- 切换等待期间再次请求返回 `busy`；`equalize_ms` 默认 1500（毫秒）。
- 没有手动 `open_*`/`close_*`、`abort`、`status` 或旧的 `cycle_in`/`cycle_out` 动作；直接发送会返回 `station_not_allowed`。
- 没有双门同时解锁：切换时先把旧侧输出拉低，延迟结束后才拉高目标侧，任何时刻最多一路为 true。

## 与 Sentinel 版本的区别

| | Sentinel 版本（`sentinel/airlock/`） | 本独立版本（`airlock_standalone/`） |
|---|---|---|
| 认证/权限 | Sentinel 账号登录 + PSK 签名 + 角色/动作权限表 | 无登录、无角色、无权限校验；控制器只按 `terminal_id` 查站点 |
| 审计 | 终端经 Sentinel `/system/audit.lua` 发往审计服务器 | **无审计**：不发送审计事件，也不写本地日志 |
| 依赖 | Sentinel auth/audit 服务器、`terminal_keys.db`、`users.db`、`role_policy.lua` | 仅本目录文件 + CraftOS 自带的 `fs`/`os`/`peripheral`/`redstone`/`textutils` |
| 安全边界 | PSK 验签 + 账号角色 | **物理访问边界**：能接触终端或能在同一有线网络冒充 `terminal_id` 的电脑即可发令（见“安全说明”） |

## 部署文件映射

每个气闸只需要 **3 台电脑**：**内部终端同时充当控制器**（运行控制器服务 + 内部控制 UI），两台外部终端是纯操作面板。没有单独的控制器电脑。

### 内部终端（= 控制器 + 内部控制 UI，1 台）

这台电脑需要有有线 modem、屏幕，以及两侧红石输出（默认 `right` 接外门机构，`left` 接内门机构；输出 true=15 开门、false=0 关门）。开机同时运行控制器后台与 INNER 的 UI：外部请求经有线 modem 进入控制器，本机 UI 直接调用控制器，不走 modem 回环。

| 游戏内路径 | 仓库来源 | 说明 |
|---|---|---|
| `/startup.lua` | `airlock_standalone/internal/startup.lua` | 并行启动控制器与内部 UI（联合模式） |
| `/airlock_terminal.lua` | `airlock_standalone/internal/airlock_terminal.lua` | 内部终端的绑定（`station = "INNER"`，`terminal_id` 与配置一致） |
| `/airlock_config.lua` | `airlock_standalone/controller/config/airlock_config.lua` | **必须按现场修改**：airlock_id、频道、红石侧、终端映射、`equalize_ms`、`state_file` |
| `/system/airlock_state.lua` | `airlock_standalone/controller/system/airlock_state.lua` | 锁存双门互锁状态机 |
| `/system/airlock_controller.lua` | `airlock_standalone/controller/system/airlock_controller.lua` | 控制器服务、站点映射、红石输出、状态持久化、本机 `localRequest` 入口 |
| `/system/airlock_client.lua` | `airlock_standalone/terminal/system/airlock_client.lua` | 读取终端绑定配置（本机 UI 通过它读取 `/airlock_terminal.lua`） |
| `/system/airlock_ui.lua` | `airlock_standalone/terminal/system/airlock_ui.lua` | 气闸控制面板，开机直接显示单个 `Cycle` 选项 |

内部终端不生成任何审计或操作日志（`/airlock_state.db` 只是状态持久化文件）。**所有终端菜单都不保留退出选项**；唯一离开程序的方式是原生 `Ctrl+T`（terminate 事件），它会弹出二次确认，只有输入 `YES` 才会退出到 CraftOS shell（内部终端同时停止控制器），输入其他内容或再次按 `Ctrl+T` 取消并回到气闸菜单。重启电脑后恢复控制器与 UI。

### 外部终端（2 台）

外部终端只需有线 modem，不需要红石输出，也不需要控制器配置与状态机文件：

| 游戏内路径 | 仓库来源 |
|---|---|
| `/startup.lua` | `airlock_standalone/terminal/startup.lua` |
| `/airlock_terminal.lua` | 从 `airlock_standalone/terminal/airlock_terminal.lua` 复制并修改（外部 1 用 `OUTER_A`，外部 2 用 `OUTER_B`） |
| `/system/airlock_client.lua` | `airlock_standalone/terminal/system/airlock_client.lua` |
| `/system/airlock_ui.lua` | `airlock_standalone/terminal/system/airlock_ui.lua` |

三台电脑的 `/airlock_terminal.lua` 配置示例：

```lua
-- 内部终端（= 控制器，使用 internal/airlock_terminal.lua 模板）
return { airlock_id = "B1", terminal_id = "TERM-B1-INNER", station = "INNER", channel = 3 }

-- 外部终端 1
return { airlock_id = "B1", terminal_id = "TERM-B1-OUTER-A", station = "OUTER_A", channel = 3 }

-- 外部终端 2
return { airlock_id = "B1", terminal_id = "TERM-B1-OUTER-B", station = "OUTER_B", channel = 3 }
```

三台电脑的 `terminal_id` 必须分别对应内部控制器 `/airlock_config.lua` 的 `stations` 键；`airlock_id` 和 `channel` 三台必须与控制器一致。终端身份只用于路由到对应站点，没有密码或签名。

## 控制器配置说明

`airlock_standalone/controller/config/airlock_config.lua` 关键字段：

```lua
airlock_id = "B1",          -- 同一网络上每个气闸必须唯一；终端请求/回包按它隔离
channel = 3,                -- 可多个气闸共用 3（按 airlock_id 过滤），也可每个气闸用不同频道
outer_side = "right",       -- 外门红石侧
inner_side = "left",        -- 内门红石侧
equalize_ms = 1500,         -- 切换方向时，先关旧侧后到打开目标侧之间的延迟（毫秒）
nonce_window_ms = 15000,    -- 非重放窗口
state_file = "/airlock_state.db", -- 锁存状态持久化文件；删除它 = 清空锁存状态
stations = {
    ["TERM-B1-OUTER-A"] = "OUTER_A",
    ["TERM-B1-OUTER-B"] = "OUTER_B",
    ["TERM-B1-INNER"]   = "INNER",
},
station_targets = {
    OUTER_A = "outer",  -- A 在外部外门侧：只锁存外门
    OUTER_B = "inner",  -- B 在另一侧（内门侧）：只锁存内门
    INNER   = "toggle", -- 内部控制：切到当前锁存侧的相反侧
},
```

- `stations` 只是一张 `terminal_id -> station` 的路由表，**没有 role 字段、没有权限表**。
- `station_targets` 配置每个站点按 `Cycle` 时的目标侧：`"outer"` / `"inner"` 为固定侧，`"toggle"` 为当前锁存侧的相反侧。默认 A→外门、B→内门、INNER→toggle。
- 已移除 `outer_hold_ms` / `inner_hold_ms`：锁存模式不再自动关门，只有 `equalize_ms` 切换延迟。
- **多个气闸共网**：每个气闸各用 3 台电脑（1 台内部终端兼控制器 + 2 台外部终端）。例如第二个气闸在其内部终端的配置里写 `airlock_id = "B2"`、它自己的三个终端 ID/映射和红石侧；频道可继续用 3，也可改为 4。各内部终端的控制器只处理 `airlock_id` 与自身一致的请求。
- 旧配置里残留的 `require_role`、`permissions`、`role` 等字段会被忽略。

## 状态持久化（锁存）

- 每次 `Cycle` 改变状态或切换延迟结束时，控制器把状态写入 `state_file`（默认 `/airlock_state.db`，内部终端本机文件）：
  - 锁存开着哪一侧：`outerOpen` / `innerOpen` 一真一假，`phase = "outer_open"` 或 `"inner_open"`；
  - 切换等待中：两路输出都 false，`pending = { target = "outer"|"inner", untilAt = <epoch ms> }`，`phase = "switching_to_outer"|"switching_to_inner"`；
  - `last_target` 记录最后一次目标侧。
- 内部终端重启后 `boot()` 读取该文件并立即重新输出红石：
  - 重启前外门锁存开着 → 重启后外门仍锁存开着（`right` 持续 true），**不会因为时间过去而自动关闭**；
  - 重启前内门锁存开着 → 重启后内门仍锁存开着；
  - 重启前正在切换（两路都 0）→ 若 `untilAt` 还没到，就继续等剩余延迟后打开目标侧；如果延迟在关机期间已过，启动时直接打开并锁存目标侧。
- 文件损坏、缺失、旧版本定时循环/手动状态（`version != 3`）或出现双门同开冲突数据时 fail-closed：重置为两门关闭、空闲、无锁存。删除 `/airlock_state.db` 即手动清空锁存状态。
- 该文件只是状态持久化，不是审计或操作日志。

## 安全说明（重要）

本独立版本**没有任何认证、权限或审计**：

- 终端身份完全来自请求里的 `terminal_id` 字段，控制器按配置表查出其 `station`；知道 `airlock_id`、频道和已登记 `terminal_id` 的任意 CraftOS 电脑都能在同一有线网络上冒充该终端发送请求。外部站点被限制只能把目标设为外门，但网络上的伪造者仍可冒充内部站点或外部站点。
- 终端没有登录，开机直接进入 UI；物理能操作终端的人即可操作该站点。适合“其他区域”作为**受物理访问控制的本地设备**，不适合把有线网络暴露给不可信玩家电脑的场景。
- 若需要身份认证、权限分组、PSK 验签或集中审计，请使用 `sentinel/airlock/` 的 Sentinel 版本。

## 离线测试

```powershell
cd airlock_standalone
pwsh -File tests\run-tests.ps1
```

使用 headless CraftOS-PC 驱动真实的状态机、控制器、终端客户端/UI，覆盖：唯一 `Cycle` 动作（手动 open/close、abort、status、旧 cycle_in/cycle_out 均被拒）、锁存输出经长时间 tick 不自动关闭、**终端 A 目标固定外门并保持外门、终端 B 目标固定内门（外门开着时按 B 会切到内门，内门已开时按 B 保持内门）**、内部控制按当前锁存侧反向切换、切换期间先关旧侧且 `busy`/延迟生效、**按任意键直接触发 Cycle（不需要输入数字/回车），动作运行时错误不退出，被拒/出错后按任意键返回**、**操作成功显示结果后 2 秒自动返回（不等待回车）**、**菜单无退出选项；只有原生 terminate 事件触发二次确认，输入 YES 才退出、输入其他内容取消并返回菜单**、内部终端本机 UI 直连控制器、锁存状态与待切换状态重启恢复并重新输出红石、过期 pending 启动直接打开目标侧、旧版本/损坏/冲突状态文件 fail-closed、无本地日志、多气闸同频道隔离与跨 `airlock_id` 丢弃。当前结果：`OFFLINE_PASS 103 | OFFLINE_FAIL 0`。
