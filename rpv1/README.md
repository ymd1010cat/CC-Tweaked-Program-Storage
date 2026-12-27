# RPV1 — 类 IPv4 的网络库（CC:Tweaked）

**RPV1 = Rednet Protocol Version 1**。它是一个跑在 CC:Tweaked 电脑上的**用户态网络协议栈库**：
把一堆电脑/无线或有线 modem 变成一个可路由的网络（MAC/IPv4/ARP/ICMP/UDP/路由/分片重装/拥塞控制），
再用 **rednet 只当 WAN** 把多个网段连起来。

- **可以当库用**：外部程序 `require("rpv")` 即可，不依赖本项目的 bootstrap、不需要 role.txt
- **公开 API 稳定**：[poc/rpv/API.md](poc/rpv/API.md)（本文件末尾有速查）
- **实测环境**：Minecraft 1.21.1 + NeoForge/Fabric + CC:Tweaked 1.120.2，以及 CraftOS-PC 2.8.3
- **测试**：离线套件 **22 组 / 1218 断言 / lint 0**（2026-10-25 实测）；CraftOS-PC 场景与真机套件见[测试状态](#测试状态)（历史数字已标注，未在本轮重跑）
- **可打包部署**：三种安装方式（单文件 / 目录 / 安装器），构建产物统一在仓库根 `dist/`（最终包 `dist/release/rpv1-v1.0.0.zip`，暂存树 `dist/build/rpv1/`）；维护的网络基础设施程序按 [`maintained.txt`](maintained.txt) 随同一个 zip 发布
- **许可证**：随仓库根目录的 [`LICENSE`](../LICENSE)（**MITNC-1.1**），本目录不另附许可声明

## 安装（三种方式，选一个）

构建发布包：

```powershell
python tools/build_release.py --project rpv1   # 统一入口 -> 仓库根 dist\release\rpv1-v1.0.0.zip
# 等价：pwsh -File rpv1\poc\build-dist.ps1     # 暂存树在仓库根 dist\build\rpv1\，最终包同上
```

| 方式 | 做法 | 适合 |
| --- | --- | --- |
| **A. 单文件**（最省事） | 把 `dist/build/rpv1/rpv-bundle.lua`（或从最终 zip 解压）拷到电脑，程序里 `local rpv = dofile("rpv-bundle.lua")` | 只想丢一个文件 |
| **B. 目录**（推荐给项目） | 拷贝 `dist/build/rpv1/rpv.lua` + `dist/build/rpv1/rpv/*.lua`（可选 `compat/`、`examples/`），程序里 `local rpv = require("rpv")` | 想 `require` + 模块清晰 |
| **C. 安装器**（无人值守） | 把整个发布包（含 `install.lua` + `MANIFEST.txt`）放到目录或软盘，在电脑上执行<br>`install.lua /disk` 或 `install.lua https://host/base`，可加 `--target /lib --no-examples --log /install-log.txt` | 批量部署 / 校验完整性 |

安装器会逐个文件比对 `MANIFEST.txt` 里的 **CRC32 + 大小**（纯 Lua 计算），然后加载装好的库并建一个节点自检：

```
INSTALL_OK files=<n> verified=<n> skipped=0
INSTALL_VERIFY ok=true version=RPV1 modules=19 node_new=true
```

`MANIFEST.txt` 同时给出每个文件的 **SHA256**（要强校验就在电脑外用系统工具核对）。发布包结构：

```
rpv1-v1.0.0.zip            唯一发布包（一个项目一个包；以下文件直接在 zip 根，无外层目录）
  rpv.lua rpv/*.lua        目录形态的库（21 个 .lua，含 dad.lua；rpv-bundle.lua 也内嵌 dad）→ /rpv.lua、/rpv/
  rpv-bundle.lua           单文件库（约 234 KB，当前 251.6 KB）→ 任意位置，dofile 即用
  install.lua              电脑端安装器（目录/软盘/HTTP 三种来源）
  MANIFEST.txt             每个文件的 sha256 / crc32 / size（路径相对 zip 根）
  compat/rednet.lua        rednet 兼容 shim → /compat/rednet.lua（可选）
  examples/*.lua           外部程序示例 + 库自检 → /examples/*.lua（可选）
  startup.lua              完整节点引导（node2/startup.lua，读 role.txt）→ /startup.lua
  apps/*.lua               维护的网络基础设施程序（20 个，见 maintained.txt）→ /apps/*.lua
  standalone/*.lua         独立程序：ender-bridge.lua（安全末影网桥）、wan-sniffer.lua（WAN 诊断/重放）
  security/*.lua           链路安全原型模块：crypto.lua、wpa.lua、wpa-node.lua
  docs/*.md                运维与协议文档：HANDOFF-backup-router、ITN-STANDBY-NODE、RHTP-1.0
  MAINTAINED.txt           维护列表副本（源 → 包内路径）
  core_switch/             核心交换机（133）生产部署根目录：内容直接复制到电脑根
  API.md README.md LICENSE 文档与 MITNC-1.1 许可证
```

解压内容到电脑根就得到生产中使用的目录形态（`/rpv.lua` + `/rpv/*.lua`）；或用安装器
`install.lua /disk` 从解压后的目录/软盘逐个校验安装。所有构建产物统一放在仓库根的
`dist/`：暂存部署树在 `dist/build/rpv1/`，最终包在 `dist/release/rpv1-v1.0.0.zip`，
源目录 `rpv1/` 里不再写入 `dist/`。

### 核心交换机（133）部署目录

发布包内的 `core_switch/` 就是按生产环境部署格式放好的整机根目录，不是仓库树：

```text
core_switch/                 ← 把这个文件夹的内容复制到核心交换机电脑的文件系统根
├─ startup.lua               ← 完整节点引导（node2/startup.lua）
├─ role.txt                  ← 生产角色模板：app=core_router、LAN/PUBLIC 接口、DHCP 池
├─ rpv.lua
├─ rpv/*.lua                 ← 全部 RPV1 模块
└─ apps/core_router.lua      ← 核心交换机本体（NAT、静态 ARP、隔离、HA 应答器）
```

`role.txt` 的源模板是 [`deploy/core_switch/role.txt`](deploy/core_switch/role.txt)：`role=router`、
`app=core_router`、`iface=right|LAN|192.168.1.1/24|4100|256`、
`iface=left|PUBLIC|10.200.0.1/24|241|256`、`dhcp_pool=10.200.0.50-10.200.0.150`、`dhcp_gw/dhcp_dns=10.200.0.1`、
`dhcp_lease=600`、`dhcp_port=6700`、`redstone_side=bottom`。部署时把 `core_switch/` 的**内容**复制到目标电脑根目录
（CraftOS-PC 为对应 `computer/<id>/`），接好 `right` 有线 LAN 与 `left` 末影 Modem（频道 `241`），
给所配方向（默认底部）的红石锁通电后重启。看到 `CORE_ROUTER_READY ...` 即就绪；静态 ARP 表放 `/disk/static_ip.conf`（可选）。
现场网段/接口不同时只改目标机上的 `/role.txt`；`iface=` 改动要重启。

**启动红石锁可在 `role.txt` 改监听面或禁用，不用改代码**：`redstone_side=bottom|top|left|right|front|back`
选监听面（默认 `bottom`，大小写不敏感）；`redstone_side=none|off|disabled|false|0` 禁用启动锁，
日志记 `CORE_ROUTER_REDSTONE_SKIP side=none`；非法值会记 `CORE_ROUTER_REDSTONE_BAD_SIDE` 并回落到
安全的 `bottom`。代码调用可用 `core.setup_router(node, rpv, { redstone_side = "front" })` 或
`{ redstone_side = false }`（`opts.redstone_side` 优先于 `role.txt`）。备机 `backup_router.lua` 同步支持
同样的 `redstone_side` 规则（禁用日志为 `HA_REDSTONE_SKIP`）。锁仍然只在启动时检查一次，运行中关红石
不会停机；禁用只跳过启动检查，其余路由/隔离/HA/DHCP 逻辑不受影响。

不想先打 zip 时用部署模式（只生成生产部署树，不进行打包）：

```powershell
python tools/build_release.py --project rpv1 --no-package
# -> dist/deploy/rpv1/ ；核心交换机直接用 dist/deploy/rpv1/core_switch/
# 等价：pwsh -File rpv1\poc\build-dist.ps1 -NoPackage            # 默认写 dist/build/rpv1/
#       pwsh -File rpv1\poc\build-dist.ps1 -NoPackage -StageDir <目录>
```

`--no-package`（底层 `-NoPackage`）只做暂存树/License/README/MANIFEST，不创建也不更新
`dist/release/rpv1-v1.0.0.zip` 和统一校验索引；把 `dist/deploy/rpv1/core_switch/` 的**内容**
复制到核心交换机电脑根目录即可部署。`--deploy-dir` 可改 `dist/deploy` 的落点。

## 维护列表与发布包内容

**单一维护列表是 [`maintained.txt`](maintained.txt)**：每行 `<rpv1/ 下的源路径> <包内路径>`
（即 zip 根路径），`#` 注释与空行忽略。`poc/build-dist.ps1` 每次构建都逐行读取它：源文件缺失、
目标重复或路径越界立即构建失败；列出的文件复制进暂存树 `dist/build/rpv1/`，一并写入 `MANIFEST.txt` 和唯一发布包
`rpv1-v1.0.0.zip`，列表本身也作为 `MAINTAINED.txt` 随包。新增或移除维护程序只改这一张表
（以及本节说明）。

| 分类 | 包内程序 | 作用 |
| --- | --- | --- |
| 引导 | `startup.lua` | 整机入口，即 `poc/node2/startup.lua`；读 `role.txt` 的 `app=` 启动应用，提供路由热加载与启动看门狗 |
| 路由 / 高可用 / 运维 | `apps/core_router.lua`、`apps/backup_router.lua`、`apps/ha_ctl.lua`、`apps/router.lua`、`apps/routectl.lua`、`apps/hosts.lua`、`apps/wan_acl.lua`、`apps/rednet-dir.lua`、`apps/monitor-host.lua`、`apps/monitor-agent.lua`、`apps/panel.lua` | 主交换机核心路由与 HA 应答器、热备交换机、HA 控制 CLI、通用路由器、运维查看/主机名表/WAN 白名单、rednet 目录中继、遥测采集/代理与指标面板 |
| 应用层网络服务 | `apps/rhtp_server.lua`、`apps/rhtp_client.lua`、`apps/rhtp_secure.lua`、`apps/http_common.lua`、`apps/http_server.lua`、`apps/http_client.lua`、`apps/http_secure.lua`、`apps/ftp-server.lua`、`apps/ftp-client.lua` | RHTP/1.0 服务端/客户端/PSK 密封、HTTP/1.x 公共帧/服务端/客户端/PSK 加固、分块滑动窗口 FTP 服务端/客户端 |
| 独立网络程序 | `standalone/ender-bridge.lua`、`standalone/wan-sniffer.lua` | 安全末影 Modem 网桥（原 `poc/mc/ender-bridge.lua`，独立装成桥接电脑的 `startup.lua`）；WAN 窃听/重放诊断（原 `poc/wan-sniffer.lua`，一次性电脑用） |
| 链路安全原型 | `security/crypto.lua`、`security/wpa.lua`、`security/wpa-node.lua` | WPA2 风格链路安全层与演示节点，保留作演练/开发（原 `poc/security/`，不含 `test-crypto.lua`） |
| 运维与协议文档 | `docs/HANDOFF-backup-router.md`、`docs/ITN-STANDBY-NODE.md`、`docs/RHTP-1.0.md` | HA 主备交接/部署、备用节点接入规范、RHTP/1.0 协议 |

`poc/apps/` 里其余 selftest / peer / 负载 / 演示程序（如 `*-selftest.lua`、`legacy-chat.lua`、`mc-*.lua`）
与 `poc/tests`、`poc/out` 属于开发/验收材料，不在维护列表里，仍只留源码。完整节点的 `apps/*.lua`
由 `role.txt` 的 `app=<名字>` 装载；独立程序与原型模块不通过 `node2/startup.lua` 的 `app=` 装载。

## 快速开始（在 CC:Tweaked 电脑里）

把 `rpv.lua` 与 `rpv/` 放进电脑（`poc/rpv.lua` + `poc/rpv/*.lua`），然后：

```lua
local rpv = require("rpv")                 -- 库入口（自动找自己的目录）

local node = rpv.node_new({                -- 配置表，不需要任何配置文件
    role = "host",
    ifaces = { { side = "left", name = "LAN", cidr = "10.0.1.2/24",
                 channel = 4001, mtu = 256, linktype = "wireless" } },
    gw = "10.0.1.1",
})
node:setup()                               -- 打开 modem、装路由、启动 tick

node:bind(4100, function(data, src, sport) -- UDP 服务
    print(rpv.int2ip(src), data)
    rpv.udp_send(node, src, 4100, sport, "pong")
end)

rpv.icmp_echo(node, rpv.ip2int("10.0.1.1"), 1, "hello")   -- ping（回包走 node.on_echo_reply）
node:run()                                 -- 事件循环
```

两个完整的**外部程序**示例（装成 `startup.lua` 直接跑，不看项目内部）：

| 文件 | 内容 |
| --- | --- |
| [poc/examples/rpv-echo.lua](poc/examples/rpv-echo.lua) | 最小主机：UDP 回显 + ICMP 应答 |
| [poc/examples/rpv-libtest.lua](poc/examples/rpv-libtest.lua) | 库自检：ARP / ICMP(带 RTT) / UDP 往返 / 4 KiB 分片重装 / 统计 |

```powershell
pwsh -File poc\run-lib.ps1                                        # CraftOS-PC 上跑示例验收
pwsh -File poc\mc\run-mc.ps1 -Scenario lib -Target fabric         # 真机（Minecraft）上跑同一套示例
```

## 能做什么

| 层 | 内容 |
| --- | --- |
| L2 | `dstMAC(4)|srcMAC(4)|ethertype(2)|body`，无线/有线 modem 均可，单帧上限受 CC modem 限制（实测 131072 B） |
| L3 | IPv4（20 B 头）、校验和、TTL、路由表（最长前缀）、转发、**分片/重装**（有界）、**PMTU/DF**（RFC 1191 ICMP type 3 code 4） |
| L4 | UDP（伪头校验和 + 端口绑定回调）；**连接层** `conn`：三次握手、滑动窗口 `min(cwnd,rwnd)`、AIMD、SRTT/RTTVAR RTO、快速重传、FIN |
| 集群 | `fabric`：多机箱背板（announce / 远程路由 / 一跳转发 / 分片） |
| WAN | **rednet 只作 WAN**：advert 交换、老化/环路抑制、默认路由、旧 rednet 设备翻译；另有 `compat/rednet.lua` 让老程序继续用 `rednet.*` |
| 运维 | `routes.txt` 热加载、`CHANNEL_AUDIT` 通道冲突审计、崩溃看门狗、`dump_stats` 遥测 |

实测数字（真机，见 [poc/out/measurements-mc.md](poc/out/measurements-mc.md)）：
停等 RTT = 1 tick（50 ms）、10 跳链 RTT 仍是 **0 tick**、协议层单路由器 ≈550–650 pps（≈30 包/tick）、
服务器 tick 中位 0.5 ms、连接层 200 kB 零丢包 ≈133 kB/s。

## 应用层 HTTP（极简 GET）与安全边界

`poc/apps/http_common.lua`、`http_server.lua`、`http_client.lua`、`http_secure.lua` 是**独立应用层模块**：不被 `poc/rpv.lua` 加载，也不导出为 `rpv.*`；用 `dofile`/`loadfile` 直接加载，测试在 `poc/tests/t_http_*.lua`。

### 范围（以代码为准）

- **仅 GET**：`http_server.start(port, routes, opts)` 只服务 GET；对已匹配的路由，HEAD/POST/PUT 等返回 `405` 且 `Allow: GET`，不会执行处理器；未知路径仍返回 404。
- **`Connection: close`**：`http_common.build_response` 默认加 `Connection: close`；服务端不主动启用 keep-alive，每个响应默认关闭（handler 若显式给出 Connection 头则以其为准）。
- **一次 datagram 一请求**：`server:handle(raw, src)` 一次只解析一个请求；没有 TCP、keep-alive、流水线或并发连接。
- **ASCII**：模块源码与默认文本响应为 ASCII；请求头/请求目标按 ASCII 校验（body 不强制 ASCII）。
- **默认端口**：`8080`（`http_common.DEFAULT_PORT`）。
- **secure 上限**：`http_secure.MAX_PLAINTEXT_BYTES = 60000`，按单条 rpv UDP datagram 设计；IPv4/UDP 数据上限 `65507` B，余量留给 `H | epoch | counter | ct | tag`。这不是 TCP 流式上限。
- **解析限制**：`MAX_PATH=1024` -> 414、`MAX_REQUEST_LINE=2048` -> 414、`MAX_HEADER_BYTES=8192` -> 431、`MAX_BODY_BYTES=65536` -> 413；错误码为 400/403/404/405/413/414/431/500，HTTP 版本不支持时为 505，handler 可返回 201/204 等状态。

### 安全边界

| 能防 | 不能防 |
| --- | --- |
| 被动监听：secure 模式下 ChaCha20 加密 payload 与头部 | DoS 根治：令牌桶只能降低速率，不能消除资源耗尽 |
| payload/头部篡改：HMAC-SHA256 tag 覆盖 epoch、counter 与 ciphertext | 流量分析：包大小、时序、epoch/counter 仍可观察 |
| 重放：每方向 counter + 64 条滑动窗口，strict 模式要求单调递增 | PSK 泄露后的历史解密：静态 PSK 无前向保密 |
| 反射：c2s/s2c 使用不同方向密钥，信封不能反向通过认证 | 本地窃取：能读文件的人可直接拿到 PSK 或 seed |
| 明文回退：strict 服务端拒绝明文；封装失败也不回退明文 | 弱口令爆破：PBKDF2 4096 次只提高成本，口令模式生产禁用 |
| 错误 PSK：认证失败 fail closed，不返回明文 | 无证书身份：不提供证书或公网身份认证 |
|  | 应用层授权：不判断“这个客户端能访问哪个路由” |

本层不声称能防公网攻击；公网部署依赖 WAN 侧频道白名单（`poc/apps/wan_acl.lua`）、限流、服主日志追溯和运维。

### 四项加固配置

1. **PSK**：默认要求 **64 hex**（解码为 32 字节）；口令模式必须 `allow_passphrase=true` 且 `psk_iter >= 4096`（默认 4096），生产环境应禁用口令模式。
2. **rate_limit**（opt-in）：`opts.rate_limit = { rate=50, burst=100, idle_ttl=300, max_sources=1024 }`（rate 为令牌/秒，idle_ttl 为秒），也接受 `true` 或数字简写（数字同时作为 rate 与 burst）；`src_label` 是同级 `opts.src_label(src, base)` 函数，不是 `rate_limit` 表内字段。三条副作用必须考虑：
   - fail-closed 有可用性代价：缺 `src`、时钟异常、`src_label` 抛错/非字符串、桶满且无可回收桶时直接拒绝，不会回退放行。
   - `max_sources` 满时拒绝新源；`make_room()` 只回收空闲超过 `idle_ttl` 的桶，活跃桶不会被驱逐。
   - 畸形/非 ASCII `src` 会归一化成 `_` 或 `unknown`，多个坏源可能共享同一个桶而误伤；可用 `src_label` 明确分桶。
3. **session_epoch**：信封为 `"H" | epoch(u32BE) | counter(u32BE) | ct | tag`；双方必须配置相同的 `opts.session_epoch`（默认 0），不匹配 fail closed。epoch 只做会话隔离，不替代 re-key，也不提供身份认证；这是破坏性 wire format，双端必须同时升级。
4. **seed_file**：默认 `<role_file 所在目录>/seed.bin`，`role_file` 默认 `role.txt`（因此默认是 `seed.bin`）；文件缺失时 `seed_loaded=false` 且不阻塞构造，`seed_file=false` 可禁用。当前实现只把它交给 `crypto.load_seed_file` 增强 DRBG，不改变 HKDF 密钥，也不改变 counter 起点（counter 固定从 1 开始）。

### 运维清单

- PSK 使用 64 hex；不要写进明文日志、公共软盘或可公开读取的文件；定期轮换。
- 轮换 PSK/epoch 时双端同步升级；epoch 变更会重置会话语义。
- `max_sources` 按并发源估算，避免被大量源占满后误拒新客户端。
- 服主日志需包含末影 Modem 发送者、频道与时间，便于追溯；HTTP 层本身不替代这些网络侧记录。

### 测试

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File poc\run-offline.ps1
```

当前实测：**22 组 / 1218 断言 / OFFLINE_FAIL 0 / LINT_ERRORS 0**（LINT_WARNINGS 51 为既有 `rpv/*` 告警）。

## 应用层 hosts 与 WAN ACL

`poc/apps/hosts.lua`、`poc/apps/wan_acl.lua` 同样是**独立应用层模块**：不被 `poc/rpv.lua` 加载，也不导出为 `rpv.*`；用 `dofile`/`loadfile` 直接加载，测试在 `poc/tests/t_hosts.lua`、`poc/tests/t_wan_acl.lua`。网络侧只调用 node 的公开 socket API：`node:bind(port, cb)`、`sk:sendto(dst, dport, data)`、`sk:close()`。

### hosts（本地域名表）

- 表是 `hostname -> IPv4`；文件一行一条 `<hostname> <ip>`，`#` 注释，最多 1024 条 / 64 KiB。
- 接口：`hosts.load(path)`、`hosts.resolve(name)`、`hosts.set(name, ip)`、`hosts.save(path)`、`hosts.update(node, server_ip, opts)`；成功返回 `{ok=true, ...}`，失败返回 `nil, err`。
- 落盘：先写 `<path>.tmp`，再 rename 安装。CC 的 `fs.move` 拒绝覆盖已存在文件，所以旧文件先挪到 `<path>.bak`、最终安装失败时挪回；`path` 本身永不以写模式打开，不会留下半截文件。
- 更新：UDP 6702。请求 `HOSTS1 GET\n`，应答 `HOSTS1 <bytes>\n` + 文件正文；`opts.timeout`（单次，默认 2 s）、`opts.retries`（额外重试，默认 2）、`opts.wait` 可注入。只接受来自 `server_ip` 的应答；正文、主机名、IP 全部校验通过且落盘成功后才替换内存表，失败保持旧表。
- 安全：hostname 1..63 ASCII（字母/数字/`.`/`-`/`_`）；IPv4 严格点分十进制（无前导零）；路径含 `..` 或控制字节直接拒绝。
- 边界（与 rpv 内建名字服务 `services.lua` 的关系）：`apps/hosts` 是**应用层独立表**（`hosts.entries`，hostname -> 点分十进制），只由 `load/set/update` 写入、整表替换，模块自己不监听文件；它**不是** rpv 内建名字服务的补充或缓存。`services.lua` 维护另一张表 `node.hosts`（hostname -> 整数 IP）：`node:setup()` 时由 `services.hosts_load` 从 `hosts_file`（默认 `hosts.txt`）加载，`rpv/node.lua` 在 `hosts.txt` 的 mtime 变化时重载，`dns_register` 与查询命中会写入；`node:lookup()` 先查 `node.hosts`，未命中才向名字服务器发 QUERY。
- 同步：两套表**互不同步**。同名同格式、默认都叫 `hosts.txt`，但解析器、内存表和加载时机各自独立：`hosts.update()` 只改本模块表并重写文件，不碰 `node.hosts`；`dns_register`/`lookup` 只改 `node.hosts`，不碰本模块表。两者不同步时没有谁覆盖谁：应用层（HTTP 客户端/服务器、脚本）用 `hosts.resolve()`，需要 rpv services 视角（DHCP/DNS 服务器、动态注册）用 `node:lookup()`，以调用方选中的那张表为准。
- 空更新：`update()` **默认拒绝空正文**（防误清空），只有 `opts.allow_empty = true` 才接受并落盘空表；`load()` 没有这个守卫（空文件会清空表）。默认值不改。

### wan_acl（WAN 侧频道白名单）

- 默认策略 **Fail-Closed**：只允许 200..299 频段，其余一律拒绝；`wan_acl.new({ band=false })` 得到空白名单（全拒）。
- 接口：`wan_acl.new(opts)`、`acl:allow(ch)`、`acl:allow_range(lo, hi)`、`acl:deny(ch)`、`acl:check(ch)`、`acl:load(path)`、`acl:stats()`。
- 非法频道（nil、字符串、小数、NaN、越界 0..65535）一律拒绝；显式 `deny` 优先于 `allow`/band；空白名单拒绝一切。
- 日志只记计数：`check()` 只累加 `allowed`/`denied`，可选 `opts.log` 只收到 `"WAN_ACL_DENY"` 事件词，拿不到包内容。
- `acl:load(path)` 是**追加**语义：只把文件里的频道/频段并入当前策略，不撤销已有规则；重复 load 同一文件不改变 `check()` 结果，但会把频段重复追加进内部区间表（上限 `MAX_RANGES = 128`），所以启动时 load 一次即可。要整表刷新就重建实例（`wan_acl.new(...)`），要撤销某频道用 `acl:deny(ch)`（deny 优先于 allow/band）。

## 高可用主备交换机（HA）

`poc/apps/core_router.lua`（133 主交换机，内置 `RPV1-HA/1` 应答器，UDP 6710）与
`poc/apps/backup_router.lua`（灰羊总署备机，共享 VIP `10.200.0.1/24` 热备，5 s 同步 / 3 次未响应且
≥15 s 接管 / 主恢复即回切）组成一对主备交换机。两者都是**独立应用层模块**，不被 `rpv.lua` 加载，
用 `dofile`/`loadfile` 或 `role.txt` 的 `app=` 装载；定向测试在 `poc/tests/t_backup_router.lua`、
`poc/tests/t_core_router_ha.lua`（未并入 `run-offline.ps1`）。

**交接与部署文档**：[docs/HANDOFF-backup-router.md](docs/HANDOFF-backup-router.md)
（角色与地址规划、`RPV1-HA/1` 字段表、状态机与防脑裂、部署 SOP 与日志验收清单、故障演练脚本、
已知限制与回滚）。

一行入口：把 `poc/node2/startup.lua` 装成电脑的 `startup.lua`，`role.txt` 写
`app=core_router`（133）或 `app=backup_router`（备机）；发布包用 `pwsh -File poc\build-dist.ps1` 生成，
统一的 `dist/release/rpv1-v1.0.0.zip`（解压后与暂存树 `dist/build/rpv1/` 同构）已经包含 `startup.lua` 与维护列表里的 `apps/*.lua`，
把整棵部署树拷到电脑根即可；核心交换机直接部署包内按生产格式放好的 `core_switch/`（见上节）。
只用库时仍可只取 `rpv.lua` + `rpv/`（或 `rpv-bundle.lua`）。

## API 速查

```lua
-- 入口
rpv.version / rpv.RPV_VERSION / rpv.modules / rpv.new_node(cfg)
rpv.install_rednet_shim(node, { dir_ip=..., port=4100 })

-- 节点
rpv.node_new(cfg | "role.txt") -> node
node:setup() node:run() node:bind(port, cb) node:add_task(name, fn) node:after(sec, fn)
node:resolve(ip) node:pick_src(ip) node:load_routes(path) node:reload_routes(why)
node:dump_stats() node:log(fmt, ...) node:capture(n) node:send_ip(dst, proto, payload, ttl, src, df)
node.on_echo_reply(src, seq, rtt_us, bytes)   node.on_icmp_error(src, type, code, inner, qseq, mtu)
node.stats  node.ifaces  node.routes  node.arp  node.udp  node.cfg

-- 工具 / 各层（完整签名见 poc/rpv/API.md）
rpv.ip2int rpv.int2ip rpv.masked rpv.cksum rpv.u16 rpv.u32 rpv.r16 rpv.r32
rpv.ip_build rpv.ip_parse rpv.ip_max_payload rpv.reasm_new rpv.reasm_push rpv.reasm_expire
rpv.route_new rpv.route_add rpv.route_connected rpv.route_default rpv.route_lookup rpv.route_path rpv.route_list
rpv.arp_new rpv.arp_send rpv.arp_resolve rpv.link_open rpv.link_send rpv.link_parse
rpv.icmp_echo rpv.icmp_send rpv.udp_send rpv.udp_bind
rpv.conn_connect rpv.conn_listen  (conn:send/close/abort/on_open/on_data/on_close/log_stats)
rpv.fabric_new rpv.fabric_setup rpv.fabric_announce ...      -- 集群背板
rpv.wan_new rpv.wan_setup rpv.wan_send rpv.wan_advert ...    -- rednet WAN
```

## 目录

```
../dist/build/rpv1/      统一构建暂存树（build-dist.ps1 生成，gitignored）：库 + startup.lua + apps/ + standalone/ + security/ + docs/ + 单文件 + 安装器 + MANIFEST
../dist/release/rpv1-v1.0.0.zip  最终发布包（统一管理，gitignored）
poc/rpv.lua              库入口（外部程序只需要这个 + rpv/）
poc/rpv/*.lua            21 个 .lua：crypto util ip route arp dad link icmp udp conn fabric wan services dv nat mcast qos wansec compat topo node（node2 引导按同一张表加载）
poc/rpv/API.md           公开 API 参考（稳定面 vs 内部面）
poc/examples/            外部程序示例 + 库验收自检
poc/dist-src/install.lua 安装器源码（构建时拷进暂存树 dist/build/rpv1/）
poc/build-dist.ps1       构建发布包（含 bundle 生成、MANIFEST、zip）
maintained.txt           维护列表：源（相对 rpv1/）→ 包内路径；build-dist.ps1 据此打包基础设施程序
deploy/core_switch/role.txt  核心交换机生产角色模板；构建时复制为包内 core_switch/role.txt
poc/apps/                项目应用：维护列表中的基础设施程序（路由/HA/RHTP/HTTP/FTP/运维等）+ 开发用 selftest/peer/负载/演示程序
poc/mc/                  真机 harness（RCON 驱动 Minecraft 服务器）+ 独立网桥程序
poc/run-*.ps1, run-all.ps1   仿真与真机回归（run-all 场景数随 harness 变化，以脚本输出为准）
poc/out/                 实测记录与证据
rpv-roadmap.md           设计、里程碑、实测结论、下一步
rednet-ipv4-feasibility.md  可行性分析
rpv-security.md          WPA2 风格安全层原型
```

真机测试用的 Minecraft 服务器运行时（NeoForge 的 `neoforge-*.jar`、Fabric 的 `server.jar`、
`libraries/`、`mods/`、`world/`）**不入库**：它们是第三方下载物与世界存档，按
[poc/mc/run-mc.ps1](poc/mc/run-mc.ps1) / [poc/mc/server.ps1](poc/mc/server.ps1) 重新准备即可。

## 测试状态

| 套件 | 结果 |
| --- | --- |
| 离线单元 + lint (`powershell -NoProfile -ExecutionPolicy Bypass -File poc\run-offline.ps1`) | **22/22 组、1218 断言、OFFLINE_FAIL 0、LINT_ERRORS 0**（2026-10-25 实测） |
| CraftOS-PC 全量 (`pwsh -File poc\run-all.ps1`) | 历史记录 PASS（未在本轮重跑；原场景计数已不适用，数量随 harness 变化） |
| 库打包形态验收 | 目录 `require("rpv")` / 单文件 `rpv-bundle.lua` / 安装器（每文件 CRC32 校验 + 装载自检）**三种都 PASS**（历史记录，未在本轮重跑） |
| 真机 Minecraft（Fabric / NeoForge） | 历史记录 lan/pmtu/ftp/conn/cluster/wan/shim/multi/sites/range/bench/probe/load/loadrpv/longchain/endbridge/lib 全部 PASS（未在本轮重跑） |

## 设计约定

- **命名**：项目名/版本标签用 **RPV1**；代码、路径、配置键、rednet 协议串保留 `rpv` 前缀
- **网桥链路是认证的（安全边界）**：`bridge_psk`（缺失即 fail-closed）、HMAC 握手 + 每方向会话键、逐帧 tag、防重放窗口、ethertype/源 MAC 白名单、广播限速；真机被攻击者伪造/重放时合法流量不受影响
- **无限距离/跨维度 modem（Ender Modem）只作网桥**，且网桥是**独立程序**
  （[poc/mc/ender-bridge.lua](poc/mc/ender-bridge.lua)）：装成 `startup.lua`、自带配置、不 import `rpv/*`；
  `poc/rpv/*` 与 `poc/apps/*` 中不出现任何 ender modem 字样
- **rednet 只作 WAN**，不是数据面的默认路径
