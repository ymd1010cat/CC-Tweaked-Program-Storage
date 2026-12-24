# CC-Tweaked-Program-Storage

此仓库储存适用于 CC:Tweaked 环境的 Lua 程序。**一个项目一个目录**，仓库根目录只放
仓库自身的东西（本文件、`LICENSE`），程序本体不直接放在根目录。

## 项目

| 目录 | 说明 |
|---|---|
| [`pyromputer-os/`](pyromputer-os/) | 面向 CC:Tweaked 的小型类 UNIX shell：命令与管道、可移动介质上的包管理、网络文件传输、中文字形分片，以及可选的类 GNOME 桌面（`gnome` 包）。该目录自带 `README.md` 与 `ROADMAP.md` / `ROADMAP.zh.md`。 |
| [`pyroet-os/`](pyroet-os/) | Pyroet OS：掌机类 Android 风格 OS（由 `pyromputer-os/` **硬分支**做小型化改写，不合并、不回灌），目标是整机装进 Pocket Computer 屏幕 26x20 与机身配额；单一 `/system` 系统树 + `update.journal.<seq>` 文件集增量更新（清单聚合哈希校验、差异备份、按内容哈希的幂等回滚），另含 EDL 式救援工具 `recovery/`（`flash.lua` / `bootstrap.lua` 从软盘或 rednet 重刷 `/system`）。设计口径见目录内 `DECISIONS.md` 与 `P6-design.md`。 |
| [`sentinel/`](sentinel/) | Sentinel 安全终端系统（原 HighSafe，协议 `secure_auth_v4`）：独立认证服务器 + 审计服务器 + 终端。终端不存密码、只存终端密钥（PSK），登录走挑战—应答，登录与操作事件签名后发往审计服务器落盘（分段 + 哈希链 + 归档换盘）。部署与配置见目录内 `README.md`。 |
| [`cardkey/`](cardkey/) | 卡密验证机：由 Sentinel 改造，登录改为输入卡密。卡密服务器统一校验，并**由服务器经独立驱动器网络写盘**（服务器 `/payload/` → 玩家软盘），终端不参与写盘。卡密由秘密 pepper 经 SHA-256 派生（不用 `math.random` 直接抽取），库内只存指纹；**写盘成功才扣次数**，盘满/无盘/取消均不扣。部署与配置见目录内 `README.md`。 |
| [`rpv1/`](rpv1/) | RPV1（Rednet Protocol Version 1）：跑在 CC:Tweaked 上的用户态 IPv4 网络栈库——MAC/IPv4/ARP/ICMP/UDP、路由与转发、分片重装、连接层拥塞控制，rednet 只作 WAN。含发布包（`dist/`：单文件 / 目录 / 安装器三种形态）与 CraftOS-PC 回归套件（`poc/`）。该目录自带 `README.md` 与设计文档；真机测试用的 Minecraft 服务器运行时（`server.jar`、`libraries`、`world`）不入库，用 `poc/mc/` 下的脚本重建。 |
| [`pylib/`](pylib/) | 手写的 CC:Tweaked Python 子集解释器：`pkg/pylib/pythonlib.lua`（解释器本体）、`pkg/pyrepl.lua`（REPL 前端）、解释器 import 的 15 个 `.py` 模块，以及包管理器清单 `pkg/manifest`、还原说明 `MANIFEST.md` 与 `SHA256SUMS` 校验和。`pkg/legacy-py.lua` 是被取代的早期解释器，仅留档。 |
| [`powergrid/`](powergrid/) | Power Grid Controller v2.1：CC:Tweaked 电站切换终端（主电网 / 备用电池 / 外部电网 / 关闭），状态存于 `PowerGrid.ini`，经**背面红石模拟输出**驱动供电；含 Windows 10 风格蓝屏模块、日志库与打印机分页打印日志功能。终端程序的原始部署文件归档，说明见目录内 `README.md`。 |
| [`dcnet/`](dcnet/) | dcnet：CC:Tweaked 分布式计算网络——用有线局域网把多台电脑连成“主控 + 节点”集群，主控负责拆任务、派任务、收结果与超时重派，支持两级 reduce、云端卸载、文件通道和 HMAC 签名；显示器放在另一台电脑上时可用 `screen.lua` 当网络屏幕。纯 Lua、无第三方依赖，含 CraftOS-PC 真机回归套件与可部署的 Python 参考服务端；部署只需 `dist/master.lua` 与 `dist/worker.lua`（网络屏幕再加 `dist/screen.lua`）。 |
| [`80486-simulator/`](80486-simulator/) | 跑在 CC:Tweaked 上的 80486 模拟器，目标是启动 **MS-DOS 2.0**，后续扩展到 MS-DOS 6：`cpu.lua` 是逐字节取指解码的 16 位实模式解释器（未实现的指令、没有处理器的 I/O 端口、找不到处理器的中断向量、除零都直接报错，不伪造结果）；`memory.lua` 提供稀疏分页的 16 MiB 内存（4 KiB 一页、按需分配，整机起步很小）；`bios.lua` 实现 INT 10h 文本显示与 INT 13h 只读磁盘服务；`runner.lua` 经 INT 19h 从分片 DOS 镜像的第 0 扇区取引导、校验 `0xAA55` 后跳到 `0000:7C00`，按固定指令片执行并把 `0xB8000` 文本平面同步回 CraftOS 终端。含 Lua 单元/集成测试与镜像切片工具 `tools/slice_image.py`。 |

## 约定

- 新增项目：在仓库根目录建一个与项目同名的目录，把项目文件整体放进去。
- 只提交**程序本体**（源码、脚本、文档、构建产物、测试与证据）；第三方运行时与存档
  （例如 Minecraft 服务器 jar / libraries / world）不入库。
- 每个项目的构建、测试与验收命令都**从它自己的目录里运行**（本项目内的相对路径都是
  相对项目根目录的）。

## 发布构建

每个项目一条命令即可重建它的发布产物（产物都带仓库的 `LICENSE`）：

| 项目 | 命令 | 产物 |
|---|---|---|
| sentinel / cardkey / pylib | `python tools/build_release.py --project sentinel` | `dist/release/sentinel-v2.0.0.zip` 等（cardkey 不含 `tests/`） |
| pyroet-os | `python tools/build_release.py --project pyroet-os --out dist/release` | `dist/release/pyroet-os-v1.0.0.zip`（不含 `tests/`、`tools/`；含 `recovery/`、`DECISIONS.md`、`P6-design.md`、`install.set`） |
| rpv1 | `pwsh -NoProfile -File rpv1/poc/build-dist.ps1` | `rpv1/dist/`（含 `LICENSE`、单文件 MITNC-1.0 头部、`rpv-1.0.0.zip`） |
| pyromputer-os | `python pyromputer-os/tools/release.py --out dist/release` | 两个安装半、字体介质、`gnome` 包、`pkgserver`、`INSTALL.txt`、`SHA256SUMS.txt` |
| dcnet | `python pyromputer-os/tools/release_dcnet.py` | `pyromputer-os/dist/release-dcnet/`（项目包、psh 包、worker 包、安装说明、`SHA256SUMS.txt`、`RELEASE.md`） |
| pyromputer-os（无 craftos） | `python pyromputer-os/tools/release_no_craftos.py` | `pyromputer-os/dist/release-no-craftos/`（两个半、安装说明、`SHA256SUMS.txt`、`RELEASE.md`） |

CI 在 [`.github/workflows/release-builds.yml`](.github/workflows/release-builds.yml)：

- **分支推送**：构建全部项目（只做 CI 校验，不发布）。
- **新建 tag**（`sentinel` / `cardkey` / `pylib` / `pyroet-os` / `rpv1` / `pyromputer-os` / `dcnet` / `pyromputer-os-no-craftos`）：构建该项目并**刷新对应 release 的资产**（带 `RELEASE.md` 的项目会同时用模板刷新 release 正文）。
- **手动 `workflow_dispatch`**：在 Actions 页面选择项目构建（不发布）。

注意：GitHub 不会为「把已有 tag 强推到另一个提交」启动工作流，所以给已有 tag 重新发布时，用 `workflow_dispatch`，或先删掉再重建 tag。构建是确定性的（zip 使用固定时间戳），同一提交重复构建得到相同字节。

## 许可证

本仓库以 **MITNC-1.0**（MIT + NO CLAUDE License，源代码可用）发布，详见 [`LICENSE`](LICENSE)。
第三方组件仍适用其各自的许可证。
