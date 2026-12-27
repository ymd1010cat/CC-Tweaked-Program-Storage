# Pyroet OS —— 掌机上的类 Android 系统（CC:Tweaked）

Pyroet OS 是 Minecraft CC:Tweaked **掌机（Pocket Computer，屏幕 26×20）**上的一个小型操作系统：
单棵 `/system` 系统树、capability 权限模型、统一的 `.app` 应用包、文件集网络 OTA，以及一套
EDL 式的恢复工具。发布版本 **1.0.0**，装机内容 **26 个文件 / 414,566 B**。

它是 `pyromputer-os/`（原 unixshell）的**重度裁剪硬分支**：不是"跟随上游的轻量分支"，而是
按掌机的现实约束重新分层、大量删改后的独立系统。两者**互不覆盖、互不合并、互不回灌**；
上游修复只能逐条手工 cherry-pick，并且要先判断"该修复在删减后的模块里是否还成立"。
原目录零改动（规矩同 `cardkey` → `itn-pass`）。设计口径见 [`DECISIONS.md`](DECISIONS.md)
与 [`P6-design.md`](P6-design.md)。

---

## 手持机没有侧面：`iface_side` 默认 `auto`，自动发现 modem（`NET_IFACE_AUTODETECT`）；显式侧面仅对方块电脑有意义。

## 本系统只面向手持电脑（无侧面、无软驱、单盘），不支持方块电脑

`iface_side` 配置项已废弃（出现时记 `NET_CONFIG_IGNORED key=iface_side`），modem 一律自动发现（`NET_IFACE_AUTODETECT`）；安装来源只有本机 `/pkgs`。

## launcher 不在自己的应用列表里（它是桌面本身）

安装后无需重启：`api.sys.launch` 对未知名字会自动 rescan 一次，`api.sys.rescan()` 也可显式触发；运行中的实例不受影响。

## 1. 定位与边界

### 1.1 它是什么

| 维度 | 取舍 |
| --- | --- |
| 形态 | 掌机单机系统，不假设有显示器、键盘、磁盘 |
| 屏幕 | 26×20 字符；所有系统界面必须完整可用，不允许横向滚动 |
| 安装 | 全部装在机身（CC 电脑存储配额 **1,000,000 B**），**没有 `/disk` 分层** |
| 更新 | 网络文件集 OTA（`PYROET-OTA/2`），无盘可插，OTA 是唯一正常升级入口 |
| 救援 | `recovery/` 三件套（拉取 / 推送两种模式），系统坏了仍能手工粘贴进去运行 |
| 语言 | 界面与日志**纯 ASCII 英文**；本文档等说明文字才是中文 |
| 应用 | 系统应用与用户应用**同一套 `.app` 格式**，没有"特权格式" |

### 1.2 它不是什么

- 不是与 Pyromputer OS 共享代码路径的分支：`rpv` 只取 9 个模块 + loader，`psh` 不复用，
  `lib/pkg`（介质包仓库）、`lib/bios`、CJK 字库三件套全部删除。
- 不是多用户 / 多进程系统：CC 只有一个 Lua VM，并发单位只有 `coroutine`，"沙盒"是 **API 收口**
  而不是内存隔离；app 死循环**无法抢占**，只能靠约定 + watchdog 记账，纯 CPU 死循环只能重启整机。
- 不是路由器 / NAT / DHCP 服务器：这些模块（`nat`/`wan`/`dhcp`/`wansec`/`fabric`/`topo`）全部裁掉，
  掌机只做**端点**。

### 1.3 三条写死的现实约束

1. **没有真进程**：app 崩溃用 `pcall` 边界隔离；无法"杀进程"，也没有抢占式调度。
2. **权限 = capabilities**：manifest 声明 → 首启/预授权决策 → 运行时逐次拦截；拒绝返回
   `nil, "capability denied: <cap>"`，不抛错。
3. **系统应用与用户应用同格式**：Launcher / Settings / Net 也是 `.app`，只是它们的 cap 由镜像内
   系统清单授予，且**只能用 OTA 换**（用户不能手装系统 app）。

---

## 2. 目录与部署布局

### 2.1 仓库树（`pyroet-os/`）

```
pyroet-os/
├─ startup.lua              ROM 唯一入口的 starter（1,070 B），只加载 /system/startup.lua
├─ system/                  镜像 payload（29 文件 / 681,455 B）
│  ├─ startup.lua           启动链：boot → kernel → apps → 权限 → 服务 → 首帧 → commit
│  ├─ boot.lua              bootloader：单树 + journal 决策表 + 按哈希回滚（45,623 B）
│  ├─ kernel/
│  │  ├─ init.lua           内核 / 服务管理器（注册、依赖拓扑、health 聚合）
│  │  ├─ apps.lua           app 运行时（`.app` 扫描、coroutine、cap、配额）
│  │  ├─ permissions.lua    capability 决策表（/etc/perms/<app>.cfg）
│  │  ├─ installer.lua      应用安装器（暂存/校验/替换/卸载保护）
│  │  └─ ota.lua            系统 OTA 客户端（PYROET-OTA/2）
│  ├─ rpv/                  rpv 子集 10 文件 = 9 模块 + loader.lua（131,590 B）
│  ├─ net/
│  │  ├─ hosts.lua          静态 hosts 解析（整文件原子生效）
│  │  ├─ dns.lua            DNS 查询器（UDP 53 / A 记录 / 1s x 2 重试 / 正向缓存）
│  │  ├─ rhtp.lua           RHTP/1.0 客户端（URL 解析 / 名字解析 / off+len 分块 / 206）
│  │  └─ service.lua        kernel 服务 `net`：rpv 节点 + 静态邻居/路由 + hosts + UDP probe + RHTP
│  └─ system/               系统应用（同一 `.app` 格式）
│     ├─ launcher.app/      桌面（扫 /apps 与 /system/system）
│     ├─ settings.app/      设置（严格只读）
│     ├─ installer.app/     安装器 UI（26x20：来源盘 + 两个已装根，装/卸/拒）
│     └─ net.app/           网络状态 / hosts 列表 / 单次 UDP probe
├─ recovery/                救援工具（**不进镜像、不进 install.set**）
│  ├─ proto.lua             文件集事务层：META / 校验 / 暂存 / 替换 / 逆序撤销 / journal
│  ├─ flash.lua             拉取模式：`--disk=/disk/firmware` 或 `--host=<id>`
│  └─ bootstrap.lua         推送模式：`PYROET-FLASH/2 PUSH ...`
├─ ota/                     发行端 OTA 服务（开发/发布工具，不跑在掌机上，不进镜像）
├─ tests/                   CraftOS-PC 离线套件（开发材料，不进发布包）
├─ tools/                   sizecheck.py / smoke.lua / smoke-run.ps1（开发材料）
├─ install.set              镜像清单（30 条，`sizecheck.py` 的唯一输入）
├─ DECISIONS.md             决策记录（架构与门禁的权威口径）
└─ P6-design.md             文件集更新模型的设计与崩溃窗口分析
```

### 2.2 运行时树（真机根目录）

```
/
├─ startup.lua              ROM 唯一自动执行的文件；不在 OTA 文件集内，任何更新都改不到它
├─ boot.ok                  全局提交凭据（PYROET-BOOT-OK-2 version=.. manifest_sha=.. ts=..）
├─ boot.tries               连续试启动计数（先落盘再进系统）
├─ update.journal.<seq>     更新意图日志（三态 + rolledback 墓碑，保留最新两代）
├─ update.backup/<relpath>  本次被替换文件的旧字节（回滚素材，与 /system 同构）
├─ update.stage/<relpath>.part  单文件暂存（校验通过后才 move 进 /system）
├─ kernel.log               内核/启动链日志（ASCII，一行一条，可 grep）
├─ system/                  唯一系统树
│  ├─ startup.lua           boot.lua / kernel/ / net/ / rpv/ / system/*.app
├─ apps/<name>.app/         用户应用（安装器只写这里）
├─ etc/
│  ├─ network.conf          网络服务配置（ip 必填）
│  ├─ hosts.conf            静态 hosts（`<hostname> <ipv4>`）
│  ├─ net.target            Net app 的 probe 目标（`<ipv4> <port>`，无键盘输入通道）
│  ├─ perms/<app>.cfg       capability 决策（`cap=granted|denied`）
│  ├─ install.set           可选：装机清单副本，Settings 用它显示条目数
│  └─ launcher.recent       可选：launcher 启动成功后追加的一行
└─ recovery/*.lua           救援工具（可选保留；砖机时是唯一入口）
```

### 2.3 仓库 → 运行时映射

| 仓库路径 | 目标路径 | 说明 |
| --- | --- | --- |
| `pyroet-os/startup.lua` | `/startup.lua` | ROM starter，随镜像发布但**不属于 OTA 文件集** |
| `pyroet-os/system/**` | `/system/**` | OTA 的 `relpath` 相对 `/system/` |
| `pyroet-os/recovery/**` | `/recovery/**` | 不进镜像，手工复制；砖机救援用 |
| `pyroet-os/install.set` | `/etc/install.set` | 可选；Settings 读它显示条目数 |
| `pyroet-os/DECISIONS.md`、`P6-design.md` | 任意（如 `/docs/`） | 现场无仓库时是唯一的口径来源 |

`/etc`、`/apps`、`/kernel.log`、`/boot.*`、`/update.*` 是**运行时状态**，不是 `install.set` 的条目；
`sizecheck.py` 只统计 `install.set` 列出的镜像文件。

---

## 3. 启动链

### 3.1 一次开机的顺序

```
/startup.lua（starter，1,070 B）
  └─ pcall(loadfile, "/system/startup.lua") 并调用它；失败就打印 ASCII 错误并退回 ROM shell
       ├─ 1. boot.begin()       读 /system、journal、/boot.ok；必要时先回滚，再决定 normal/trial/fatal
       ├─ 1b. 启动画面          logo + 版本 + 三步进度条（checking system / starting services / desktop，
                                每步 ~1.25 s，`SPLASH_BEGIN` / `SPLASH_DONE ms=`）；**fatal 计划不画**，
                                headless / `loop=false` / 离线套件跳过，收尾清屏把屏交给首帧
       ├─ 2. kernel.new()       构建服务管理器
       ├─ 3. apps.new()         扫描 /apps 与 /system/system/*.app
       ├─ 3c. permissions       在**任何 app 启动之前**挂上权限表（声明 ≠ 授权）
       ├─ 4/5. 注册并 start_all()  hello + net（仅 `/etc/network.conf` 存在时）→ 依赖拓扑启动，失败隔离；health=failed 才是硬失败
       ├─ 6. apps tick          给已启动 app 一次调度时间片
       ├─ 7. 首帧               "UI 已起来"（DECISIONS 2.7 的 ready 条件之一）
       ├─ 7b. 桌面              读权限表 → 启动 launcher（整段 pcall；缺失只记日志，回退 hello）
       ├─ 8. boot.commit()      写全局 /boot.ok，删 journal 与 /update.backup
       └─ 9. 常驻桌面对话循环    commit 后**不返回**：kernel/desktop.lua 持有一个阻塞
                                os.pullEvent，把事件规范化后投给前台应用（launcher）；
                                **Ctrl+T（ROM 的 `terminate`）在桌面打开电源菜单**（Update / Shutdown / Reboot / Cancel；Update 列出 `/pkgs/*.app` 的更新，没有时显示 `no updates` + 原因，
                                `up/down` 选、`enter` 执行、`Esc`/`q` 取消），不再直接退回 shell；
                                桌面上按 `q`/`Q`/Esc 只写一行 `Ctrl+T opens power menu`，
                                应用内按它们则退回 launcher（应用内 Ctrl+T 也是先退应用）
```

任何会让机器起不来的错误都走 `os.reboot()`（让 `/boot.tries` 记账生效），而**不** commit；
`fatal` 计划（`no_system` / `rollback_fail` / 写盘失败）**不** reboot——重启环修不了坏字节——
它打印三行可 grep 的 ASCII 报告后把控制台留给 ROM shell。

**`net` 是默认注册的第二个服务**（`/system/net/service.lua`），但它的前提是用户数据而不是镜像内容：
**仅当 `/etc/network.conf` 存在时注册**，不存在就记 `STARTUP_NET_SKIP reason=no_config` 直接跳过
（缺配置**不是**启动失败；新机本来就没有 `/etc`）。注册之后的一切问题——模块缺失
（`STARTUP_NET_SKIP reason=no_module`）、`spec()` 抛错或注册被拒（`STARTUP_NET_FAIL reason=spec|register`）、
服务启动失败（`KERNEL_SERVICE_FAIL name=net` + `STARTUP_NET_DEGRADED state=failed`）——都只让
`health=degraded` 并继续：掌机的桌面、应用与 OTA 都不依赖网络，**网络问题绝不回滚整机**。
配好并起网记 `STARTUP_NET_READY state=running`（`net` 服务自己还会记 `NET_READY` / `NET_DEGRADED`）。

### 3.2 bootloader 决策表（摘要）

输入只有四个事实：`/system` 在不在、最新可解析 journal 的状态、`/boot.ok` 是否存在且
`manifest_sha` 是否等于 journal、`/boot.tries` 是多少。

| 磁盘事实 | 决策 |
| --- | --- |
| 没有 `/system` | `fatal(no_system)`，不 reboot |
| 无 journal + 有 `boot.ok` | normal（稳态），tries 不动 |
| 无 journal + 无 `boot.ok` | trial：`tries+1` **先落盘**再启动 |
| journal `prepare` | 下载从未应用：清理后 normal/trial |
| journal `applying` | **先回滚**，再 normal/trial |
| journal `applied` + sha 相同 | 已提交：清理 journal/backup，normal |
| journal `applied` + sha 不同（≤2 次） | 未提交：trial |
| journal `applied` + `tries > 2` | 回滚；写 `rolledback` 墓碑 |
| journal `rolledback` | 清理，normal/trial |
| 回滚无法证明 | `fatal(rollback_fail)` + `FLASH_REQUIRED tool=recovery/flash.lua` |

回滚**按内容哈希推进**，绝不写进度标志：`sha256(/system/<rel>) == old_sha` 视为已回滚并跳过、
`sha256(update.backup/<rel>) == old_sha` 则挪回并回读校验、`old_sha == "-"` 表示本次新增故删除。
`MAX_TRIES = 2`：第 3 次失败（`tries > 2`）才回滚。旧布局（`/kernel`、`/rpv`、`/net`、`/system/*.app`）
由 `boot.migrate_layout()` 在决策表之前一次性重命名迁移，失败逆序撤回到 `fatal(layout_migrate_fail)`。

---

## 4. 权限模型

### 4.1 十个 capability（固定集合，无继承）

| cap | 授予的能力 |
| --- | --- |
| `fs.read` | 受控读文件 / 列目录 / `getFreeSpace` |
| `fs.write` | 受控写 / 追加 / 删除 / 建目录（按 app 计写入配额） |
| `net.rpv` | 通过 rpv 节点收发（net 服务 / probe） |
| `net.rednet` | 裸 rednet（OTA / 救援工具用，普通 app 一般不需要） |
| `redstone` | 红石读写 |
| `peripheral` | peripheral 访问 |
| `http` | CC 的 http API（掌机上通常不可用；项目自己的协议是 `net.rhtp`） |
| `input` | 键盘/事件：`api.input.pullEvent(...)` + `api.input.keys` |
| `terminal` | 屏幕：`api.terminal`（term 句柄本身；授予 = 宿主对象） |
| `net.rhtp` | RHTP/1.0 服务协议：`api.net.rhtp_get(url)` / `api.net.rhtp_fetch(url, opts)`（共用 net 服务的唯一 rpv 节点，见 §6.1） |

后两个 UI 能力**互不蕴含**：只要键盘不要屏幕、只要屏幕不要键盘都行；只声明一个时另一个仍是拒绝桩。
`net.rhtp` 追加在表尾（同 O3 的追加规矩），既有决策文件按前缀解析不受影响。
它们与其余八个走**完全同一套**机制（声明 → 首启决策 → 运行时拦截 → `nil, "capability denied: <cap>"`
+ `APP_CAP_DENIED`），没有另一条旁路。宿主由启动链注入：`input` = **输入队列**
（`host.push(event, ...)` 供派发器投递、`api.input.pullEvent(...)` 弹出一格，空队列返回 `nil`；
`api.input.keys` 是 ROM 的 keys 表，派发器用它把键码翻成键名），`terminal` = ROM 的 `term`
（`opts.input` / `opts.terminal` 可覆盖）。队列有上限（`INPUT_QUEUE_MAX = 32`，最旧事件先丢，
计入 `host.dropped`），阻塞的 `os.pullEvent` 只在 `host.pull` 上、由 `kernel/desktop.lua` 独占。
详见 DECISIONS §19 与 §20。

manifest 的 `capabilities` 只是**声明**：首启时 `PERMS_PROMPT app=.. caps=..` → 逐项决策 →
写 `/etc/perms/<app>.cfg`。文件存在且合法 = 那就是最终决策，不再询问；坏文件（无法解析、未知 cap、
非法值、空文件）→ `PERMS_BAD_FILE` + **全部拒绝**，且**不重写**（坏决策绝不静默变授权）；
manifest 已不再声明的陈旧行忽略并记 `PERMS_PRUNE`（陈旧 ≠ 损坏）。

**Android 式询问（DECISIONS §43）**：真机启动（控制台最终交给桌面）时，用户包声明一个还没有决策行的
capability **不会**被静默拒绝或放行——运行时把请求入队（`PERM_ASK`），launcher 弹模态对话框：

```
Permission request
<app> wants <capability>
[Allow]  [Deny]
```

`A` = Allow（写 `granted`）、`D` = Deny（写 `denied`），回答后立刻重试启动（Deny 时应用照常起来，
但该 cap 被拒，`capability denied: <cap>`）；除了 A/D 之外任何键都不关闭对话框（`q`/`enter` 也不行）。
镜像包（`/system/`）**预授权、永不弹窗**；已经写过 `granted`/`denied` 的行永不再问；headless / `loop=false`
/ 离线套件没有可问的人，仍按旧策略（镜像预授权、用户包拒绝）。日志 `PERM_ASK` / `PERM_ANSWER ... by=user`。

```
# PYROET-PERMS-1 app=net
net.rpv=granted
fs.read=granted
```

### 4.2 拒绝语义（不崩、可继续运行）

- 未声明 / 被拒绝：`nil, "capability denied: <cap>"` + `APP_CAP_DENIED app=.. cap=..`；app 照常启动、
  照常被调度、照常退出。
- 已授予但宿主没提供：`nil, "capability unavailable: <cap>"` + `APP_CAP_UNAVAILABLE`。
- 权限表自身抛错：`APP_PERMS_FAIL` + 全拒绝（fail closed），启动继续。
- 持久化失败只记 `PERMS_SAVE_FAIL`，不阻断启动。

`api.sys`（`status()` / `apps()` / `perms(app)` / `launch(name)` / `install(name)` /
`uninstall(name)` / `list()` / `ota_list()` / `ota_apply(name)` / `rescan()` /
`perms_answer(app, cap, verdict)` / `perms_set(app, cap, verdict)` / `perms_list()`）**不是 cap**，
而是宿主注入的只读内省面，且只交给 `/system/`
下的系统包；用户包拿到桩，`launch` 按**目录**而不是按 cap 授权。后六个由**运行时自己**实现
（只有它知道调用方 record 的 cap 集合）：`install`/`uninstall`/`perms_answer`/`perms_set` 需系统面，
`list`/`perms_list` 同；未授权仍是 `nil, "capability denied: <cap>"` + `APP_CAP_DENIED`；目标对象由启动链
构造并以 `apps.new({ installer = inst })` 注入，缺失时返回 `nil, "installer unavailable"`。详见 §5.5。

### 4.3 键盘与屏幕这两条边界

`input` / `terminal` 是**新增的 opt-in 能力**（DECISIONS §19）：包不声明就拿不到，且两者互不蕴含。
权限询问现在是**真交互**（DECISIONS §43）：真机启动时用户包上未决策的 cap 由 launcher 弹模态框问
（`A`/`D`），答案落盘后重试启动；镜像包预授权、headless 无询问，要重新询问某包就删掉它的决策文件
（`permissions.reset(app)`）。设置里也有 **Permissions** 页（应用 → 能力 → `enter` 在 granted/denied 间
切换，`q` 逐级返回）。launcher 现在**两条路都在**：常驻 entry 用
`api.input.pullEvent()` 拿事件（声明了 `input` + `terminal`），而纯函数 `M.handle_key(state, key)`
与 `opts.keys` 驱动的 `M.run` 仍是离线套件用的那条路；Net app 的 probe 目标仍从 `/etc/net.target` 读一行。

两条写死的边界：①cap 是 **API 收口**，不是沙盒——app 与内核同一个 Lua VM，绕过 `api` 直接摸
`term` / `os.pullEvent` 拦不住（与另外七个 cap 同一强度）；②但**整机现在有事件循环接管了**（D1）：
`kernel/desktop.lua` 是唯一持有阻塞 `os.pullEvent` 的地方，它把事件投进输入队列并给调度器**一步**，
app 的 `api.input.pullEvent` 是这个队列的**弹出一格**——没事件时返回 `nil`（app 必须 `yield`），
所以 app 永远不会把整机阻塞在别人的事件源里。队列有上限（`INPUT_QUEUE_MAX = 32`），不抽的 app
只丢掉最旧的事件，不会无限增长。

第三条边界（D1-fix 第三轮）：**桌面是一块屏幕、一套键盘**。从桌面启动一个声明了 `input` 的 app 就是交接（键盘 + 屏幕都归它）；启动其它 app（形象里 `settings` / `installer` / `net` 都不声明 `input`）时给它**屏幕租借**：`DESKTOP_LOAN app=.. reason=no_input caps=..`，立刻多跑一步把它自己的首帧画上去，期间**只调度它**（launcher 不跑，所以不会被覆盖）；租借结束时它被停车（`DESKTOP_PARK reason=loan_over`）、launcher 收到 `desk_focus` 立刻重画，提示行写`display only: <name>`。结束条件三选一：app 自己停（`reason=stopped`）、定时器（`DESKTOP_LOAN_TIMER seconds=15` → `reason=timeout`，硬兜底）、事件数兜底（`reason=events`）。不会再有“按了 Enter 什么都没有”：要么应用界面出来，要么屏幕上有一行可读状态，要么 `/kernel.log` 有原因（`APP_START_DENIED` / `DESKTOP_LOAN*`）。

compat：manifest **不写** `capabilities` = 声明空列表 = 全部拒绝，**没有隐式授权**；旧包在 `input` /
`terminal` 存在之前本来就拿不到这两样，现在只是这两个字段以**桩**的形式出现，包照常加载、启动、退出。
决策文件里**没有**的 cap = **未决定**（不是拒绝；拒绝一定写成 `denied`）：该包下一次启动时只对缺的 cap
重走一遍授权策略（镜像包 = 预授权 → 授予；用户包 = 默认策略仍拒绝），结果写回文件并记
`PERMS_STALE app=.. caps=..` + `PERMS_SAVED`，**迁移只发生一次**（D1-fix：镜像升级给系统包新增 cap 时
不会再被判成"永远拒绝"，真机事故见 DECISIONS §20.9）。manifest 没声明的 cap 即使文件里写了也记
`PERMS_PRUNE` 并拒绝——**manifest 是上限**。桌面进循环前还会再查一次**授予集**：拿不到 `input` /
`terminal` 时 `STARTUP_DESKTOP_SKIP reason=input_denied|terminal_denied` 并**不接管控制台**，
回 shell 让你 `permissions.reset(app)` 后重开，而不是顶着一个"吃掉所有按键"的死桌面。

---

## 5. 应用包格式 `.app`

### 5.1 目录结构

```
/apps/hello.app/
├─ manifest.lua        返回一个表（见下）
├─ main.lua            入口；chunk(manifest, api) 在独立 coroutine 里跑
├─ lifecycle.lua       可选：on_start / on_pause / on_resume / on_stop
└─ res/                可选：静态资源（只读）
```

系统应用在 `/system/system/<name>.app`，用户应用在 `/apps/<name>.app`，格式完全相同。
安装器只写 `/apps`；对 `/system/system/<name>.app` 的卸载一律拒绝（`INSTALL_REMOVE_DENIED ... reason=system`）。

### 5.2 manifest 字段

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `name` | 是 | 运行时索引键；建议等于目录名去掉 `.app`，同名只保留首个并进 problems |
| `version` | 否 | 字符串，默认 `0.0.0`，≤32 字节；只比较、不解析语义 |
| `entry` | 否 | 入口文件名，默认 `main.lua`；不得含路径分隔符 |
| `capabilities` | 否 | 只能是 §4.1 的 9 个 cap；未知 cap 直接拒绝加载 |
| `max_starts` | 否 | 正整数，启动次数配额（默认 8，超限 `quota exceeded: starts`） |
| `size` | 否 | 包内字节总和（**不含 `manifest.lua` 自己**：文件无法包含自己的最终长度）；安装器逐字节核对 |

> **`size` 是判据，不是说明**（`DECISIONS.md` §5.2 与 §16）：安装器在暂存副本上核对两处声明，
> 任何不符都拒绝安装且不落盘（`INSTALL_SIZE_BAD ...` + `INSTALL_FAIL ... err=size ...`）：
>
> 1. `SHA256SUMS` 的第三列——逐文件字节数，允许 `<64 hex>  <size>  <relpath>` 或
>    `<64 hex>  <relpath>  <size>` 两种列序（不写第三列就是老格式，仍然只比摘要）；
> 2. manifest 的 `size`——整包总量，统计暂存目录里除 `manifest.lua` 外的**全部**文件
>    （含 `SHA256SUMS` 自身）。
>
> 两处都**可以不写**：未声明就跳过该项校验、只验 SHA256，这样早于该字段的包照样能装
> （向后兼容是硬要求，不是宽松）。完整性从来不只靠 `size`：`SHA256SUMS` 逐文件摘要、
> 包内每个文件都必须列出，才是防篡改的那一层。

### 5.3 运行时行为

- 每个 app 一个 coroutine，`rt:tick()` 推进；`main.lua` 可以 `while true do api.yield() end`。
- 配额从"拒绝而不截断"：启动次数、`fs.write` 字节数超限都返回 `nil, "quota exceeded: ..."`。
- 生命周期钩子失败只记 `APP_HOOK_FAIL`，不中断状态迁移；`kill` 之后不会再被调度。
- 安装器（`kernel/installer.lua`）：暂存到 `/apps/.tmp-<name>/` → 校验（摘要 + 声明的 `size`）→ 替换；
  `fs.move` 被拒时降级为 copy + 逐文件校验 + 删临时目录；任何失败保留旧版本。

### 5.4 四个系统应用的 cap（写死）

| 包 | version | capabilities |
| --- | --- | --- |
| `launcher.app` | 0.2.0 | `fs.read`, `fs.write`（写只用于 `/etc/launcher.recent`，被拒就忽略）, `input`, `terminal`（D1：常驻桌面对话循环） |
| `settings.app` | 0.2.0 | `fs.read`（**严格只读**，没有写路径） |
| `installer.app` | 0.2.0 | `fs.read`, `fs.write`（读 `/pkgs` 与两个已装根；写只发生在安装事务里）, `input`, `terminal` |
| `appstore.app` | 0.1.0 | `net.rhtp`, `fs.read`, `fs.write`（写 `/pkgs`，有驱动器时可切到 `/disk/pkgs`，见 §5.7）, `input`, `terminal`, `net.rednet`（T20 接收模式） |
| `net.app` (可选示例，不在镜像) | 0.2.0 | `net.rpv`, `fs.read` |

`appstore.app` 的 cap 表是网络升级所需的三项（`net.rhtp` + `fs.read` + `fs.write`），所以
**`System update` 行**（列表最后一行；包多时需要滚到底）不需要别的授权：它自己只用
`api.net.rhtp_get(<base>/meta.txt)`（解析交给 `kernel/ota.lua`），真正的下载+刷写走内核桥
`api.sys.ota_apply("image", { base =, progress = })`——内核有能 `open`/`move` 的 fs 和 `boot.lua`，
应用只有受控的 `api.fs`。桥对这种调用额外要求 `net.rhtp`（`nil, "capability denied: net.rhtp"`），
没有客户端时回 `nil, "no rhtp"`（`APP_OTA_IMAGE ok=false reason=no_rhtp`），界面只显示一行
`update: no rhtp`，不崩、不改盘。

### 5.5 安装器 UI（`installer.app`）

图形入口，26x20，与桌面/设置共用同一套布局自检（`layout_selftest()`）。

```
installer 0.2.0
source internal 3 installed
> p box          0.2.0    <- p = /pkgs 里待装的包（Enter 安装/覆盖）
  p zeta         1.0.0
  i notes        0.3.0    <- i = 已装在 /apps（Enter 卸载）
  s launcher     0.2.0    <- s = 镜像自带的系统包（Enter 拒绝）
  ...
enter install              <- 或 enter remove / system app locked / 结果文案
p2 i1 s2 sel 1/5
```

- **按键是纯函数**（`M.handle_key(state, key, api, opts)`）：上/下（或左/右）移动、数字键跳转、
  回车/return 执行、`escape`/`q`/`c` 取消当前提示行；`M.run` 的键从 `opts.keys` 取
  （T14 起安装器声明了 `input`/`terminal`，键盘直接进它；离线测试仍可用 `opts.keys` 注入）。
- **来源**：`/pkgs/*.app`（本机磁盘上的待装包；手持机没有软驱，`/disk` 不再参与）、
  `/apps`（用户包）、`/system/system`（镜像包）。版本号：`/pkgs` 里的包从 `manifest.lua`
  **按文本匹配**读取（绝不执行来源里的代码），已装的包从 `api.sys.apps()` 取。
- **安装走宿主桥**，三种桥来源按顺序取第一个可用的：`opts.installer` → `api.sys.install` /
  `api.sys.uninstall` → `api.installer`。桥函数签名为平函数：
  `install(name) -> true, info | nil, err`、`uninstall(name) -> true | nil, err`、
  `list() -> entries`，即 `kernel/installer.lua` 的契约（对象绑定由宿主完成）。应用**从不**
  `dofile`/`loadfile` 内核模块；**桥对象完全缺失**时显示 `installer unavailable` 并继续运行，
  不报错、不崩；桥在但内核没装安装器时同一行文案由 `M.error_text` 的 `unavailable` 映射给出。
- **桥已接通（T4）**：`kernel/apps.lua` 的 `A.SYS_FUNCTIONS` 增加 `install`/`uninstall`/`list`，
  `startup.lua` 启动时构造 `/system/kernel/installer.lua` 实例（真实 fs、`/apps` 与
  `/system/system` 根）并以 `apps.new({ installer = inst })` 注入，构造失败只记
  `STARTUP_INSTALLER_UNAVAILABLE`、不阻塞启动。能力：`install`/`uninstall` 需 `fs.write`、
  `list` 需 `fs.read`（未授权 = `nil, "capability denied: <cap>"` + `APP_CAP_DENIED`）；参数只接受
  包名 `[%w_%-]+`、≤40 B（`..`、`/`、`\`、`.`、空串、非字符串 = `nil, "bad name"`）；`uninstall`
  拒绝 `/system/system` 下的包（`nil, "system app"` + `APP_SYS_PROTECT name=..`，桥一次都不调用）。
  日志每次调用恰好一行：`APP_INSTALL name=.. ok=..` / `APP_UNINSTALL name=.. ok=..` /
  `APP_LIST n=..`。
- **失败文案**（`M.error_text()` 是唯一映射点，返回值第二个是分类）：
  `hash check failed`（digest/sums/sha256/unlisted）、`size check failed`（size）、
  `cancelled` / `cancelled: no source`、`system app locked`、`not installed`、
  `capability denied: fs.write`、其他 `failed: <原串>`。
- **卸载保护**：`/system/system` 的包在应用层就拒绝（`system app locked`，桥一次都不调用），
  即使宿主返回 `system app` 也显示同一行；只有 `/apps/<name>.app` 能被卸载。
- **没有可装项**时给 ASCII 提示：`no apps to install`（`/pkgs` 读得到但没包）或
  `no source: checked /pkgs`（`/pkgs` 不存在）；`fs.read` 被拒时直接显示 `capability denied: fs.read`。
- **测试钩子**（真机永不设置）：`_G.PYROET_INSTALLER_TEST` 让入口返回模块本身，
  `_G.PYROET_APP_NOPAINT` 跳过绘制。

### 5.6 远程接收：另一台电脑跑 `pushpkg`（T20）

手持机不联网也能装包：另一台电脑（CraftOS / Pyromputer OS）从 RHTP 服务器拉包，再用 rednet 写进手持机的 `/pkgs`。

**手持机**：打开 `appstore`，按 `l` 进入接收模式，状态行显示
`listening ch=4101 id=<本机 id>`；`q` 停止。`/etc/appstore.recv`（可选）可以覆盖 `channel=` /
`protocol=`（非法值忽略）。manifest 已增加 `net.rednet`；未授权时按 `l` 只显示
`no rednet`，不崩。

**另一台电脑**（把 `pyroet-os/tools/pushpkg.lua` 拷到它的根目录；这个文件不在镜像里）：

```
pushpkg 7            # 把 index.txt 里的全部包推给 id=7 的手持机
pushpkg broadcast    # 广播给所有在收的手持机
pushpkg 7 hello      # 只推 hello
pushpkg --http 7     # 主机侧调试回退（见下）
```

`/etc/pushpkg.conf`（可选）：`server=<rhtp base>`、`http=1`、`protocol=`、`channel=`（仅日志）、`timeout=`。
**默认服务器**（配置文件缺失、或缺 `server=` 时）：`rhtp://store.pyrotechnic.org/`——手持机端
`appstore` 的 `/etc/appstore.servers` 也缺省到同一个地址，所以两边开箱即用；按 `a` 仍可临时改地址。

**传输取舍**：pushpkg 默认走 **RHTP**，但它跑在**另一台电脑**上，不能假设那台机器有本机的 net 服务。
它复用已安装的 OS 模块——`/system/rpv/loader.lua` + `/system/net/service.lua`（持有唯一 rpv 节点）+
`/system/net/rhtp.lua`——从 `/etc/network.conf` 启一个服务实例再取它的客户端；这样**只有一份 RHTP
实现**要维护，pushpkg 跑一遍等于把掌机同一套代码跑了一遍。宿主没有 rpv 栈时**不会静默降级**：
`PUSHPKG_FAIL err=no_rhtp reason=.. hint=--http`，要么装 OS 模块，要么显式 `--http`（或 `http=1`）
走 ROM 的 `http` 表——那条路只是**主机侧调试用**，不是给掌机用的协议。

**服务器目录**（和 `appstore` 一样是纯文本）：

```
index.txt         app <name> <version> <dir>      # 目录包：manifest.lua + main.lua + ...
                  lua <name> <version> <file.lua>  # 单文件包：推送前自动包装
<dir>/files.txt   包内文件的相对路径，一行一个
<dir>/<relpath>   文件正文
<dir>/SHA256.txt  可选，"<sha256> <relpath>"；推送前先校验
```

**协议 `PYROET-PKG/1`**：`{kind="begin", name=, version=, pkg="app"|"lua", files=n}` → 每个文件按
≤ 8 KiB 分块 `{kind="file", rel=, data=, chunk=, chunks=}` → `{kind="end", sha=}`（整包摘要，可选）；
每条消息等接收端 `{kind="ack", ok=bool, err=..}`，没收到 ack 重试 2 次，失败发
`{kind="abort"}`。接收端把文件写进 `/pkgs/<name>.app.part`、逐文件回读校验，全部成功才
改名成 `/pkgs/<name>.app` 并尝试 `api.sys.install(name)`；任何失败（坏 sha、坏路径、坏块序、
写回读失败、120 s 空闲超时）都删掉 `.part`，不会留下半个包。日志：手持机
`APPSTORE_RECV_ARM ...` / `APPSTORE_RECV name=.. files=.. bytes=.. ok=..`；推送端
`PUSHPKG_BEGIN/FILE/RETRY/END/FAIL`。

### 5.7 磁盘目标：手持机插进方块电脑的驱动器（T22）

`appstore` 启动时探测 `/disk`（`fs.exists` + `fs.isDir`，两个 API 缺失或抛错都算无盘）。有驱动器时状态行
可显示 `target self`（写本机 `/pkgs`）或 `target disk`（写 `/disk/pkgs`），按 `t` 切换；**disk 目标写完后
不调用 `api.sys.install`**（方块电脑装不到手持机上），状态行显示 `written to disk`，日志
`APPSTORE_WRITE ok=true target=disk name=.. files=.. bytes=..`；self 目标仍走原来的 install 路径。没有
`/disk` 时目标固定 `self`，按 `t` 只提示 `no disk drive`。用法：**手持机塞入驱动器 → 在方块电脑上跑
`appstore` → 按 `t` 选 disk → 下载写入 `/disk/pkgs`（＝手持机的盘）→ 取出后手持机用 installer 安装**。
接收模式（`l` / `pushpkg`）仍写 `/pkgs`，不参与目标切换。

---

## 6. 更新与恢复

### 6.1 文件集 OTA：`PYROET-OTA/2`（rednet 协议名 `pyroet-ota`，或 RHTP/1.0）

两条源、**同一条应用路径**：

- **RHTP/1.0（默认，2026-11-01 起的真实升级通道）**：`GET <base>/meta.txt` 返回**同一份描述**的纯文本
  （第一行 `PYROET-OTA/2 META version=<t> files=<n> manifest_sha=<64 hex>`，之后每行
  `<relpath> <size> <sha256>`），每个文件用**分块扩展** `GET <base>/<relpath> off=<n> len=<n>` 拉取。
  `base` 取值顺序：调用方显式 `base=` > `/etc/ota.servers` 第一条有效行 > 内置常量
  `O.DEFAULT_UPGRADE = "rhtp://pyroet.pyrotechnic.org/upgrade"`。没有配置文件不是错误——
  那正是新镜像第一次开机的状态。**没有 http 回退**：掌机上 ROM 的 http 表通常不存在，
  换协议本来就是为了不依赖它。
- **rednet**：只走**裸 rednet**（不依赖 rpv——网络栈本身可能就是坏的），另用 `/system/rpv/crypto.lua`
  的 SHA-256。一行一包：

| 方向 | 报文 |
| --- | --- |
| 请求 | `PYROET-OTA/2 GET meta` |
| 应答 | `PYROET-OTA/2 META version=<t> files=<n> manifest_sha=<64 hex>` |
| 请求 | `PYROET-OTA/2 GET <idx>`（0 起，取第 idx 条 FILE） |
| 应答 | `PYROET-OTA/2 FILE <relpath> <size> <sha256>` |
| 请求 | `PYROET-OTA/2 GET <idx> <offset>`（offset 为 `MAX_DATA` 整数倍） |
| 应答 | `PYROET-OTA/2 DATA <relpath> <offset> <hex>` |

`MAX_DATA = 8,192` B 载荷/包，`F_MAX = 65,536` B/文件，`MAX_FILES = 256`，丢包/坏块各算一次尝试
（1..3 次，`OTA_RETRY`），不做位图（重连从第 0 块重算并覆盖写）。RHTP 源把每个文件按客户端
`max_bytes`（默认 4096，`/etc/network.conf` 的 `rhtp_chunk=`）**一次 `fetch` 拉完**（内部逐块 `off/len`，
日志 `OTA_RHTP_CHUNK path=.. off=.. len=..`），**收到即校验**：字节数不等于声明 `size` 或正文哈希不等于
声明 `sha256` 的文件不会进 `/update.stage`（`OTA_NET_FAIL stage=<meta|file|size> url=.. err=..`，
客户端另记 `RHTP_GET / RHTP_TIMEOUT / RHTP_DNS_FAIL / RHTP_CHUNK`）；描述本身（`meta.txt`）由同一个
`O.parse_manifest` 解析，与 rednet 的 `META`/`FILE` 行共用解析器。

**RHTP 语义（`system/net/rhtp.lua`，DECISIONS.md §45）**：

```
请求  GET <path>                      或  GET <path> off=<n> len=<n>
应答  RHTP/1.0 <code> <reason>\r\n[<header>\r\n]\r\n<body>
```

- URL：`rhtp://<host>[:<port>]/<path>`，**默认端口 8080**；裸 `host[:port]/path` 按 `rhtp://` 读，
  任何其它显式 scheme 直接拒绝（`bad scheme`，不回落 http）。`?query` / `#fragment` 被剥掉（服务端
  也忽略），路径 ≤96 字节纯 ASCII、禁 `//`、禁 `.`/`..` 段、禁反斜杠——URL 路径从不映射到本地文件系统。
- **名字解析**（顺序）：点分十进制直接用；否则 `node:lookup(host)`（镜像没有 `services.lua`，恒 `nil`）；
  再查 `node.hosts`（`/etc/hosts.conf` 静态表）；最后是**真正的 DNS QUERY**（`system/net/dns.lua`）——
  UDP 53、A 记录（QTYPE=1/QCLASS=1）、id 递增、`RD=1`、超时 **1 s x 2 次**、正向结果按 `min(TTL, 60)`
  秒缓存（`dns=0` 关缓存），NXDOMAIN 与任何失败都不缓存；应答校验 id / `QR=1` / RCODE，支持 `0xC0xx`
  压缩指针（最大跳转 8 次，指针环算坏包）。解析器地址取 `/etc/network.conf` 的 `dns=<ipv4>`，缺省用
  `gateway`，两者都没有 → `nil, "dns: unknown host"`（不发包）。日志：`DNS_QUERY host=.. server=..`、
  `DNS_ANSWER host=.. ip=.. ttl=..`、`DNS_TIMEOUT`、`DNS_NXDOMAIN`、`DNS_BAD_PACKET`。RHTP 侧成功记
  `RHTP_RESOLVE host=.. ip=.. source=hosts|dns`，全失败记 `RHTP_DNS_FAIL host=.. err=..`。
- **宿主泵**：桌面循环每步（`kernel/desktop.lua` 的 `D:tick`）泵一次网络（`net` 服务的 `pump()`，
  单次预算 0.02 s，`opts.pump` / `opts.pump_budget` 可注入，`false` 关闭），所以 app 里发起的 RHTP 请求
  与 DNS 查询能真的收包；日志 `DESKTOP_PUMP ok=1 n=..`（只在首次成功时记一行）与
  `DESKTOP_PUMP_FAIL err=..`（只记一次，随后停用泵，桌面不受影响）。
- **分块**：`off=<n> len=<n>`，服务端回 `206 Partial Content` + **恰好该段** body；客户端把段严格
  拼起来（长度不符是失败，不是少收一点）。服务端忽略扩展回 `200` + 全量 body 时本次直接用它。
  `R:fetch(path, size)` 用 `max_bytes` 分块并回调 `progress(done, total)`。
- **失败**：非 2xx → `nil, "rhtp <code>"`；超时 `nil, "timeout"`（有 `node:pump` 时按截止时间泵，
  没有也不会空转）；坏状态行 `nil, "bad response"`；单包超过 `MAX_DATAGRAM`（60000）→ `nil, "too large"`。
- **传输鉴权（可选，`rhtp_secret=`）**：`/etc/network.conf` 配 `rhtp_secret=<64 hex>` 后，客户端给每个
  请求带 `Rhtp-Seal: 1` 头，服务端对响应体做 **PSK 密封**（ChaCha20 加密 + HMAC-SHA256 截断 16 字节的
  tag，tag 绑定"请求随机 nonce + 状态行 + 密文"，`system/net/rhtp_secure.lua`，两端共享同一 PSK）。
  客户端验 tag 失败 → `nil, "seal bad"`；**请求密封而服务端明文应答 → fail-closed `nil, "seal required"`**。
  每个请求随机生成 8 字节 nonce、每块（`off/len`）独立 nonce，无持久计数器。只有响应被密封（GET 请求
  无秘密），证书式的对端身份鉴别不属于本设计。**默认不配 = 明文（向后兼容旧服务器），是不安全默认**：
  完整性仍靠 SHA-256，但真实性未加密/未签名，能改写链路的人可以换一份自洽的新镜像。
  **两端必须用同一 PSK**：换 PSK 即换可信源；PGM 侧（部署的 rhtp_server）用同一个 64 hex 才能解密。

**顺序即安全保证**：

1. 取 `META` 与全部 `FILE` 行——此时**一个字节都还没下**。
2. 对清单算**聚合哈希**（`relpath` 升序拼 `<relpath>\0<size>\0<sha256 小写>\n`，整串一次 SHA-256）
   与 `META.manifest_sha` 比对；不符 → `OTA_REJECT stage=verify`，系统未动，可 `retry()`。
3. `BACKUP_CAP` 预检（只算"会被备份的已存在文件"的字节）；超限 → `OTA_REJECT stage=cap`，仍未动盘。
4. `journal(state=prepare)`：意图落盘，`old_sha` 由**本地现算**、不信服务器。
5. `journal(state=applying)`，逐文件：a/b 下 `.part` 并回读校验**字节数与** `new_sha` → c/d 旧文件 move 进
   `/update.backup/` 并回读校验 `old_sha`（备份不可信就立刻挪回并放弃整次更新）→ e/f `.part`
   move 进 `/system/`、**再量一次字节数**并回读校验 `new_sha` → g 删残片。
6. `journal(state=applied)`：**只有到这一步才允许重启**去试新版本；bootloader 接手（§3.2）。

**`size` 与摘要同等对待**（声明了就核对，没声明不会凭空拦人）：

- 下载时只按 `size` 请求 DATA，末块必须正好 `want` 字节（短包按坏块重试，不是"少收一点也算完"）。
- `.part` 写完先量字节再比摘要：`fs.getSize` ≠ 声明 `size` → `OTA_REJECT stage=verify reason=size
  file=<relpath> got=<实际> want=<声明>`，此时**磁盘一字节未动**，状态 `rejected`，可 `retry()`。
- move 进 `/system/` 之后**再量一次**（`OTA_FAIL stage=install err=size got=.. want=..` + 回滚）：
  防的是"写短了但摘要碰巧对上"和替换后被截断——摘要是内容证明，字节数是长度证明，两者都要。

失败语义：`prepare`/`applying` 阶段任何失败立即按 journal 逆序回滚（`OTA_FAIL stage=..` +
`OTA_ROLLED_BACK`）；回滚本身失败 → `OTA_ROLLBACK_FAIL` + `FLASH_REQUIRED`，只能走 `recovery/flash.lua`。
`rejected`（verify/cap）与 `rolled_back` 都可 `retry()`；`fatal` 不可重试。`status()` 报
`idle/fetching/verifying/ready/rejected/failed` + 字节进度 + 状态轨迹。

**路径白名单**（防穿越，硬规则）：`relpath` ≤96 字节纯 ASCII 可打印、不以 `/` 开头或结尾、
不含 `//`、任何一段都不是 `..`、每段只允许 `[%w_%-%.]` 且不以 `.` 开头、扩展名只允许
`.lua`/`.txt`/`.conf`/`.cfg`、不得出现保留名 `update.journal`/`update.backup`/`boot.ok`/`boot.tries`/`startup.lua`。

### 6.2 救援与刷写（EDL 类比）：`PYROET-FLASH/2`

`recovery/` 三件套**不进镜像、不进 `install.set`**（当前实测 22,876 + 5,642 + 5,108 = 33,626 B），
是系统坏掉时手工粘贴到机上的工具；只用 ROM 全局（`fs`/`term`/`os`/`rednet`）与 `crypto.lua` 的
SHA-256，不加载任何 rpv 模块。目标永远是 `<root>/system`——**没有槽、没有指针**，
`/system` 缺失正是它要处理的砖机状态。

- **拉取**：`recovery/flash.lua`。有驱动器时读 `/disk/firmware/meta.txt` + 按 relpath 摆好的文件；
  无驱动器时走 rednet `pyroet-flash`（`GET meta` / `GET <relpath> <idx>` → `META` / `DATA`）。
- **推送**：`recovery/bootstrap.lua`。`PUSH meta ...` 后跟 `PUSH DATA ...`，分片可乱序，
  坏块丢弃并计一次 miss 等发布端重发；不需要请求通道，所以小到能手抄。
- **事务**：`recovery/proto.lua` 统一做"描述 → 暂存并证伪 → 逐个替换（旧字节进 `/update.backup`，
  两处 move 都回读校验）→ 失败按内容哈希逆序撤销"。成功后写一份 `applied` journal，让 bootloader
  把刚刷进去的镜像当"未提交"试启动，三次起不来就从备份回滚。

```
FLASH_TARGET path=/system state=present|missing
FLASH_SOURCE kind=disk|rednet
FLASH_META version=.. files=.. manifest_sha=..
FLASH_OK files=.. written=.. skipped=.. bytes=.. version=.. manifest_sha=.. journal=..
FLASH_FAIL stage=<prepare|source|meta|stage|backup|apply> err=..
```

### 6.3 常用命令（在掌机 ROM shell 里）

```lua
-- 系统 OTA（发布端在 rednet id 12 上）
local ota = dofile("/system/kernel/ota.lua").new({ host = 12, log = print })
ota:update()
print(ota:status().state, ota:status().bytes)

-- 系统 OTA（RHTP 升级服务器；base 缺省取 /etc/ota.servers 首行或内置默认）
-- 客户端由 net 服务提供（它持有唯一的 rpv 节点）；shell 里手工起一个：
local rpv = dofile("/system/rpv/loader.lua")
local svc = dofile("/system/net/service.lua").new({ rpv = rpv, peripheral = peripheral })
svc:start()
local net_ota = dofile("/system/kernel/ota.lua").new({
    rhtp = { get = function(u, o) return svc:rhtp_get(u, o) end,
             fetch = function(u, s) return svc:rhtp_fetch(u, s) end },
    log = print,
    progress = function(rel, i, n) print("fetching " .. rel .. " (" .. i .. "/" .. n .. ")") end })
net_ota:update()

-- 桌面入口：appstore 列表最下面一行 System update（Enter 检查+下载+刷写，
-- 状态行 fetching <rel> (i/n) → 成功 `reboot to apply`）

-- 从驱动器刷写 /system
recovery/flash.lua --disk=/disk/firmware
-- 从 rednet 刷写 /system
recovery/flash.lua --host=12
-- 推送模式接收（发布端推，不请求）
recovery/bootstrap.lua

-- 安装/卸载/列出用户应用（来源：/pkgs、内存包表或 opts.dir）
local inst = dofile("/system/kernel/installer.lua").new({ log = print })
inst:install("hello"); inst:uninstall("hello"); inst:list()

-- 图形入口：launcher 的列表里选 installer.app（26x20；行前缀 p/i/s 分别表示
-- /pkgs 里的包、已装在 /apps、镜像自带）。它自己不实现安装，只通过宿主桥调用上面的
-- 安装器；桥的接法与降级见 §5.5。
```

注意：OTA 正常更新与救援刷写是**同一信任模型的两条链路**（SHA-256 + 帧定界，无握手、无加密），
区别只在入口：`ota.lua` 是镜像内的正常客户端（复用 `boot.lua` 的写入口与 `/update.stage` 单树流程），
`recovery/` 是系统坏掉时的手工入口。正常更新的下载侧现在有 RHTP/1.0（默认）与 rednet 两种，应用侧只有一条；
桌面上的入口是 `appstore` 的 **System update** 行，它自己不写盘，只把 `base` 与进度回调交给内核桥
`api.sys.ota_apply("image", { base =, progress = })`（只有内核拿得到能 `open`/`move` 的 fs 和 `boot.lua`）。
发布端（回答 `GET meta` / `GET <idx>` 的那一端）可以用 `ota/server.lua`：它只跑在带 modem 的普通
CraftOS 电脑上，不跑在掌机上，也不进镜像。
`recovery/` 失败**不破坏旧系统**：暂存期失败只花一次下载。

---

## 7. 容量口径与门禁

唯一口径是 `pyroet-os/install.set` + `pyroet-os/tools/sizecheck.py`：

| 口径 | 数值 | 语义 |
| --- | --- | --- |
| 硬门禁（upper） | **10,485,760 B**（10 MiB） | `> 10,485,760` = `SIZE_FAIL`，exit 1，发版阻断 |
| 目标线（stretch） | **7,340,032 B**（7 MiB） | `7,340,032 < total ≤ 10,485,760` = `SIZE_WARN`，**只 WARN、不判死** |
| 备份上限（BACKUP_CAP） | **200,000 B** | OTA 换文件期间保留的旧字节上限 |
| 更新窗口 | **10,685,760 B** | `total + BACKUP_CAP ≤ 10,685,760` = `WINDOW_OK`（= upper + cap，随 upper 推导） |
| 机身配额 | **1,000,000 B** | CC 电脑/软盘默认存储配额（含用户数据、日志、已装 app）——**没有随门禁变** |

> **2026-11-01 用户拍板放宽**：旧档位是 upper 629,145 B（3/5 MiB）、stretch 349,525 B（1/3 MiB）。
> 放宽的**只是构建门禁**（代码体量不再当作构建错误），**真实介质容量另算**：掌机仍是一台 CC 电脑，
> 盘配额 1,000,000 B，一个 10 MiB 的镜像装不进任何一台机器。能不能装看 `free`，不看 `SIZE_PASS`。

当前实测（2026-11-01，DNS 查询器 + 桌面网络泵之后）：

```
entries    : 31 (31 files, 0 dirs, 0 missing)
TOTAL      : 713,752 B   (system 30 文件 712,682 + 根 starter 1,070)
VERDICT    : SIZE_PASS   (total 713,752 <= stretch 7,340,032)
MARGIN     : 6,626,280 bytes under stretch; 9,772,008 bytes under upper
WINDOW_OK  : sum=913752 limit=10685760
```

- **`SIZE_WARN` 不是失败**：超目标线只报差额；硬门禁才是发版阻断线。当前体量在**新目标线以下**，
  所以判 `SIZE_PASS`。
- 更新窗口是**独立判定**（`SIZE_FAIL` 时也照常打印 `WINDOW` 行）：`713,752 + 200,000 = 913,752`，
  远在 10,685,760 之内；它与机身 1,000,000 B 配额不是一回事（后者是物理事实，工具不替你判断）。
- **发布包 ≠ 镜像**：发布 zip 是按掌机根文件系统布局的部署包（含 `recovery/`、`ota/`、`pkgs/` 示例与
  `docs/` 文档，不含 `tests/`、`tools/` 源码），`install.set` 统计的才是镜像；不要拿 zip 体积当门禁，
  也不要因为包里有 `recovery/` 就以为它在镜像里。

---

## 8. 已知限制（v1.0.0，明确不做超出上限的承诺）

| 限制 | 具体表现 / 影响 |
| --- | --- |
| **DNS 已实现（明文）** | `services.lua` 仍未 vendor，但 `node:lookup(name)` 返回 `nil` 时 `system/net/dns.lua` 会真的发 DNS QUERY（UDP 53 / A 记录 / 1 s x 2 / 正向缓存 ≤60 s），解析器地址取 `/etc/network.conf` 的 `dns=`（缺省 `gateway`）。**DNS 是明文 UDP**：可被伪造/篡改到与 RHTP 同一程度，没有 DNSSEC；日志 `DNS_QUERY` / `DNS_ANSWER` / `DNS_TIMEOUT` / `DNS_NXDOMAIN` / `DNS_BAD_PACKET`（DECISIONS.md §45.6） |
| **RHTP 默认明文，可开 `rhtp_secret=` 密封** | 不配 = 明文：完整性靠 SHA-256（OTA manifest_sha + 每文件 sha256、appstore 可选 SHA256.txt），真实性不签名/不加密。配 `rhtp_secret=<64hex>`（`/etc/network.conf`、两端同一 PSK）后，客户端请求带 `Rhtp-Seal: 1`，服务端对响应体做 ChaCha20+HMAC16 密封（`system/net/rhtp_secure.lua`，按请求 nonce，无持久计数器）；验签失败 `seal bad`、密封请求遇明文应答 fail-closed `seal required`。**仍无 TLS**：PSK 是共享对称秘密，做的是"同源保密+完整性"，不是证书式身份鉴别；换 PSK 即换可信源（DECISIONS.md §45.9） |
| **app 侧 RHTP 由桌面泵驱动** | `kernel/desktop.lua` 每个 tick 调一次 `net` 服务的 `pump()`，所以 app 里发起的 RHTP 请求（与 DNS 查询）能收包（`DESKTOP_PUMP`）。预算 0.02 s：`node:pump` 会阻塞并消费它自己 pull 到的非网络事件，所以预算刻意很小——长时间按住键期间的理论丢帧是这条接线的已知代价（DECISIONS.md §45.6） |
| **无 ICMP / 无 ping** | `icmp` 模块已裁；`probe()` 用 UDP 一发一收，所以"端口无响应 / 主机不在线 / 被丢弃"对外都只能表现为 timeout |
| **无 DHCP / NAT / 路由 / WAN ACL / 多跳** | `nat`/`wan`/`wansec`/`fabric`/`topo`/`qos`/`mcast`/`dv` 全部裁掉；掌机只做端点，不转发、不做网关 |
| **cap 只是 API 收口，不是沙盒** | app 与内核共享一个 Lua VM 与全局表；`fs`/`net`/`term`/`os.pullEvent` 的约束只对"经过 `api` 的调用"成立，绕过 `api` 直接摸全局拦不住（`input`/`terminal` 与另外七个 cap 同一强度） |
| **桌面只有 launcher 是交互的** | D1 之后整机有事件循环（`kernel/desktop.lua`），键盘归**前台应用**，而镜像里只有 launcher 声明了 `input`。从桌面启动一个**没有** `input` 的 app（settings / installer / net）会得到**屏幕租借**：它的首帧会出现在屏幕上（launcher 让位），但它拿不到键盘，所以租借由定时器（15 s）或它自己停下来结束，然后 launcher 重画并提示 `display only: <name>`。**要交互**，包必须自己声明 `input`（启动即**接管键盘**，停掉再把键盘交回 launcher） |
| **没有 `/etc/network.conf` 就没有网络** | `net` 服务由启动链默认注册（§3.1），但配置是用户数据：文件不存在就跳过（`STARTUP_NET_SKIP reason=no_config`），不猜默认地址、不写默认配置 |
| **settings 严格只读** | 只声明 `fs.read`，没有任何写路径；看得到配置，改不了配置 |
| **无中文** | CJK 字库与三件套全部删除（省 1,440,360 B）；界面与日志纯 ASCII，原版 CC 字体即可显示 |
| **无进程隔离 / 无法抢占** | app 共享一个 Lua VM；死循环只能重启整机；"杀进程"只是不再调度它的 coroutine |
| **单文件更新上限 65,536 B** | 任何单文件超过 `F_MAX` 就永远无法通过文件集更新（当前最大 `rpv/node.lua` 60,498 B） |

`size` 与 `net` 都不在这个表里了：`size` 现在**声明即校验**（三处，见 §5.2 与 §6.1），
`net` 现在**默认注册**（判据是 `/etc/network.conf` 存在，见 §3.1）。需要手工注入 spec 的场景仍然
存在——但那只是为了**替换**默认服务（例如注入带自定义 `rpv` 的实例），不是为了补上缺失的注册：

```lua
local specs = { dofile("/system/net/service.lua").spec({ log = print }) }
-- opts.services 里出现同名 "net" 时，默认 registration 会让位给注入的这一份
```

---

## 9. 测试与构建

### 9.1 离线测试（CraftOS-PC headless）

```powershell
pwsh -NoProfile -File pyroet-os/tests/run-tests.ps1
# 可选：-Keep 保留 staging，-TimeoutSec 180，-Exe <CraftOS-PC_console.exe>
```

脚本把镜像 stage 到 `pyroet-os/.tests/computer/20`（与真机同布局：`/system` + `/system/system/*.app`），
headless 启动、读取 `/offline-report.txt` 判分，**PASS 后自动删除 staging**（`-Keep` 保留）。

基线（2026-11-01，DNS 查询器 + 桌面网络泵之后）：**OFFLINE_PASS 6,151 / FAIL 0 / GROUPS 305**。
本轮新增/扩展的套件：`tests/t_dns.lua`（**4 组 / 108 断言**：名字编码与查询字节、应答解析（正常 A /
压缩指针 / NXDOMAIN / 错 id / 截断 / 指针环 / 空 ANSWER）、传输（`dns=` / `gateway` 缺省 / 无解析器 /
`dns=0` 关缓存 / 1s x 2 超时 / TTL 上限 60 / 缓存命中与过期 / 坏包重试 / `rpv.udp_send` 路径 / 无 socket）、
`t_desktop_loop.desktop_loop.pump`（每 tick 一次注入 pump、预算与注入、抛错只记一次并不中断、无 pump 时行为
不变、从 kernel `net` 服务发现 pump、`opts.pump=false`）与 `t_desktop_loop.desktop_loop.net`（真 app 运行时 +
真 RHTP 客户端 + 假 node：桌面泵下拿到 body；同一请求关掉泵就永远收不到），两组合计 **54 断言**；`t_net_service.net.config` / `net.rhtp` 补 `dns=` 的解析与接线（**15 断言**：缺省 nil、合法值/整数、`dns=0`、`bad dns` 拒绝、不进 `unknown`、客户端拿到 `dns_server`/`dns_gateway`/`dns_cache`）；`t_budget` 的
`install_entries` 30 → **31**、`install_set` 新增 `has_dns`。上一轮（RHTP 服务协议）的
`tests/t_rhtp.lua`（**8 组**：URL 解析与路径穿越拒绝、状态行解析、DNS 三种路径、
单包 200、206 分块拼接与 200 全量兜底、超时/无泵/坏行/非 2xx/发送失败、max_bytes 限额）、
`t_net_service.net.rhtp`（配置键、客户端接线、`no network` / `no rhtp module` 两种降级）、
`t_sys_ota.ota.image`（RHTP 升级：成功刷写、坏 manifest、坏 sha、错长度、404、坏行、无客户端、
`/etc/ota.servers` 覆盖、**文件只走 `fetch` 分块路径**，全部用假客户端 + 沙箱 `root`）、
`t_appstore.appstore.update`（更新行显示版本、Enter 调桥、进度行、`dns unknown host` / `timeout` /
`rhtp 404` / 无客户端四种失败行）、`t_pushpkg.pushpkg.transport`（默认 RHTP、`--http` 回退、
无 rpv 栈的 `no_rhtp` 与提示、`http=1`、server 行规范化）、`t_budget.budget.gate`（门禁数字 pin）。
M2 之后新增的是 PC 侧渲染测试：`tests/screen.lua`（屏幕缓冲 harness，替换 `_G.term`）与
`tests/t_bios_screen.lua`（首帧 / 试启动帧 / 无 `/system` 的 fatal 屏 / 根 starter 失败文案 / 10x4 小屏），
细节见 `DECISIONS.md` §18；O3 新增 `tests/t_caps.lua`（`input` / `terminal` 的拒绝、放行、unavailable、
旧包兼容与决策文件语义），细节见 §19。

另有 P1 的 rpv 子集冒烟测试（可选）：

```powershell
pwsh -File pyroet-os/tools/smoke-run.ps1      # SMOKE_PASS / SMOKE_FAIL / SMOKE_DONE
```

### 9.2 体积门禁

```powershell
python pyroet-os/tools/sizecheck.py
# 可选：--budget 629145 --stretch 349525 --backup-cap 200000 --list
```

### 9.3 发布包

```powershell
python tools/build_release.py --project pyroet-os --out dist/release
# -> dist/release/pyroet-os-v1.0.0.zip
```

按仓库的**一个项目一个包**规则只产出一个 zip；**整包就是掌机的生产根文件系统布局**，没有
`pyroet-os/` 外层目录，解压内容到电脑根即完成部署（成员路径与 §2.3 的运行时映射一致）：

| zip 内路径 | 实机路径 | 说明 |
|---|---|---|
| `startup.lua` | `/startup.lua` | ROM starter，不在 OTA 文件集内 |
| `system/**` | `/system/**` | 唯一系统树，`install.set` 统计的镜像 payload |
| `recovery/**` | `/recovery/**` | 砖机唯一救援通道 |
| `etc/install.set` | `/etc/install.set` | 可选；Settings 显示条目数 |
| `pkgs/<name>.app/**` | `/pkgs/<name>.app/**` | 可选示例应用（files/net/web，不占镜像配额） |
| `ota/**` | `/ota/**` | 可选；发行端 OTA 服务，不跑在掌机 |
| `docs/**` | `/docs/**` | README、INSTALL、DECISIONS、P6-design、EXAMPLES 说明 |
| `LICENSE` | `/LICENSE` | 仓库根 MITNC-1.1 许可证 |

- **排除** `tests/` 与 `tools/`（开发材料）与 `__pycache__`；其余部署相关文件全部在包内。
- 成员按路径排序、固定 1980-01-01 时间戳与 0644，同内容重复构建**字节相同**。
- 不要手算成员数，构建输出（`files=<n>` 与 zip 成员表）才是权威。
- CI 用同一条命令（`.github/workflows/release-builds.yml`，tag 名 `pyroet-os`）；现场没有 git 历史，
  所以两份设计文档随 `docs/` 发布。

### 9.4 在线安装（GitHub）

新掌机或需要整机重装的电脑，只要 CraftOS 的 HTTP API 可用，可以在 CraftOS shell 里直接拉取
生产布局的运行时文件（不需要先下载发布 zip）：

```bash
wget run https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyroet-os/tools/github_install.lua
```

脚本是 [`tools/github_install.lua`](tools/github_install.lua)，默认装到 `/`；可给目标目录，例如从救援电脑写到软盘：

```bash
wget run https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyroet-os/tools/github_install.lua /disk
```

- 安装内容就是生产根目录布局：`startup.lua`、`system/**`（31 个文件）、`recovery/**`（3 个）、
  `etc/install.set`、`pkgs/*.app/**`（files/net/web 三个示例，共 6 个文件），合计 42 个文件。
- 脚本先把 42 个文件全部下载进内存并逐个检查 HTTP 200；任何一个失败就报
  `PYROET_INSTALL_FAIL ... (nothing written)`，不写半截系统。
- 下载成功后先写依赖文件，最后才写 `/startup.lua`；全部成功打印 `PYROET_INSTALL_OK files=42 ...`，
  然后重启掌机进入 Pyroet OS。首次安装完用 `reboot`。
- 目标已有 `/system` 时默认拒绝（正常运行中的系统请走 OTA：桌面 `appstore` -> `System update`）；
  确认要覆盖重装加 `--force`：
  `wget run <脚本URL> / --force`。`/etc/network.conf` 属于用户配置，脚本不创建、不覆盖它；
  公网接入仍按上面的静态网络配置另行写入。
- 可选 `--repo=<raw基址>` 换镜像源。脚本只拉系统运行时，不装 `ota/server.lua`（发行端工具）与文档；
  也不依赖 rpv1 发布包，适用于全新 CraftOS 电脑的首次在线部署。

---

## 10. 版本与文档

| 组件 | 版本 / 字节 |
| --- | --- |
| 发布版本 | 1.0.0（`pyroet-os-v1.0.0.zip`） |
| `/startup.lua` starter | 1,070 B（`DECISIONS.md` §13.11 的 1,071 B 为旧读数） |
| 启动链 `/system/startup.lua` | `P.VERSION = 0.2.0`，40,435 B（D1：+8,896 B，输入队列宿主 + 第 9 步常驻循环；D1-fix：+786 B，进循环前的授予集检查；T4：+2,345 B；O3：+821 B） |
| bootloader | `M.VERSION = 2.0`，45,623 B |
| kernel / apps / permissions / desktop | 1.0 / 1.0 / 1.0 / 1.0（13,958 / 39,475 / 21,449 / 22,802 B；D1：apps +808 B 记录 body 返回值、新增 desktop.lua；D1-fix：permissions +2,628 B，陈旧决策文件按"未决定"迁移） |
| installer / ota | 1.0 / 2.0（17,295 / 31,877 B；N1：+3,854 / +3,566 B，size 校验） |
| rpv 子集 | 10 文件 / 131,590 B（9 模块 + loader） |
| 系统应用 | launcher 0.2.0（D1：+5,209 B；D1-fix 第二轮：+2,476 B，两种按键形态；第三轮：+403 B，desk_focus）/ settings 0.2.0（T14：20,548→31,350 B，可键盘编辑并落盘）/ installer 0.2.0（T14：33,774→38,907 B，交接即可操作）/ net 0.2.0（T14：15,493→20,319 B，刷新/滚动） |
| `installer.app`（T1/T4） | 0.1.0，34,853 B（main.lua 33,774 + manifest.lua 1,079） |
| OTA 服务端（`ota/server.lua`） | 1.0，27,927 B（不进镜像） |
| 镜像 | 29 条 / 543,481 B / `SIZE_WARN` / `WINDOW_OK sum=743481` |

设计口径以 [`DECISIONS.md`](DECISIONS.md)（架构、门禁、发布）与 [`P6-design.md`](P6-design.md)
（文件集更新、journal、崩溃窗口、bootloader 决策表）为准；本文是面向使用者的入口，
两者冲突时以 `DECISIONS.md` 为准。装机步骤见 [`INSTALL.txt`](INSTALL.txt)。

> 注：**Esc 本身就不会下发给计算机**（游戏内客户端拿 Esc 关掉终端窗口；CraftOS-PC 的 `keys` 表也没有 `escape`）（CraftOS-PC 的 `keys` 表没有 `escape`），所有“Esc”地方请改按 **`q`**，电源菜单用 **Ctrl+T**。
