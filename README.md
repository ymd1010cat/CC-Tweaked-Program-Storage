# CC-Tweaked-Program-Storage

此仓库储存适用于 CC:Tweaked 环境的 Lua 程序。**一个项目一个目录**，仓库根目录只放
仓库自身的东西（本文件、`LICENSE`），程序本体不直接放在根目录。

## 项目

| 目录 | 说明 |
|---|---|
| [`pyromputer-os/`](pyromputer-os/) | 面向 CC:Tweaked 的小型类 UNIX shell：命令与管道、可移动介质上的包管理、网络文件传输、中文字形分片，以及可选的类 GNOME 桌面（`gnome` 包）。该目录自带 `README.md` 与 `ROADMAP.md` / `ROADMAP.zh.md`。 |
| [`pyroet-os/`](pyroet-os/) | Pyroet OS：掌机类 Android 风格 OS（由 `pyromputer-os/` **硬分支**做小型化改写，不合并、不回灌），目标是整机装进 Pocket Computer 屏幕 26x20 与机身配额；单一 `/system` 系统树 + `update.journal.<seq>` 文件集增量更新（清单聚合哈希校验、差异备份、按内容哈希的幂等回滚），另含 EDL 式救援工具 `recovery/`（`flash.lua` / `bootstrap.lua` 从软盘或 rednet 重刷 `/system`），以及从 GitHub 拉取整机运行时的在线安装脚本 `tools/github_install.lua`（CraftOS `wget run`，写入生产根目录布局后重启）。设计口径见目录内 `DECISIONS.md` 与 `P6-design.md`。 |
| [`sentinel/`](sentinel/) | Sentinel 安全终端系统（原 HighSafe，协议 `secure_auth_v4`）：独立认证服务器 + 审计服务器 + 终端。终端不存密码、只存终端密钥（PSK），登录走挑战—应答，登录与操作事件签名后发往审计服务器落盘（分段 + 哈希链 + 归档换盘）。部署与配置见目录内 `README.md`。 |
| [`cardkey/`](cardkey/) | 卡密验证机：由 Sentinel 改造，登录改为输入卡密。卡密服务器统一校验，并**由服务器经独立驱动器网络写盘**（服务器 `/payload/` → 玩家软盘），终端不参与写盘。卡密由秘密 pepper 经 SHA-256 派生（不用 `math.random` 直接抽取），库内只存指纹；**写盘成功才扣次数**，盘满/无盘/取消均不扣。部署与配置见目录内 `README.md`。 |
| [`rpv1/`](rpv1/) | RPV1（Rednet Protocol Version 1）：跑在 CC:Tweaked 上的用户态 IPv4 网络栈库——MAC/IPv4/ARP/ICMP/UDP、路由与转发、分片重装、连接层拥塞控制，rednet 只作 WAN。含发布包（`dist/`：单文件 / 目录 / 安装器三种形态）与 CraftOS-PC 回归套件（`poc/`）。该目录自带 `README.md` 与设计文档；真机测试用的 Minecraft 服务器运行时（`server.jar`、`libraries`、`world`）不入库，用 `poc/mc/` 下的脚本重建。 |
| [`pylib/`](pylib/) | 手写的 CC:Tweaked Python 子集解释器：`pkg/pylib/pythonlib.lua`（解释器本体）、`pkg/pyrepl.lua`（REPL 前端）、解释器 import 的 15 个 `.py` 模块，以及包管理器清单 `pkg/manifest`、还原说明 `MANIFEST.md` 与 `SHA256SUMS` 校验和。`pkg/legacy-py.lua` 是被取代的早期解释器，仅留档。 |
| [`powergrid/`](powergrid/) | Power Grid Controller v2.1：CC:Tweaked 电站切换终端（主电网 / 备用电池 / 外部电网 / 关闭），状态存于 `PowerGrid.ini`，经**背面红石模拟输出**驱动供电；含 Windows 10 风格蓝屏模块、日志库与打印机分页打印日志功能。终端程序的原始部署文件归档，说明见目录内 `README.md`。 |
| [`dcnet/`](dcnet/) | dcnet：CC:Tweaked 分布式计算网络——用有线局域网把多台电脑连成“主控 + 节点”集群，主控负责拆任务、派任务、收结果与超时重派，支持两级 reduce、云端卸载、文件通道和 HMAC 签名；显示器放在另一台电脑上时可用 `screen.lua` 当网络屏幕。纯 Lua、无第三方依赖，含 CraftOS-PC 真机回归套件与可部署的 Python 参考服务端；部署只需统一构建区的 `dist/build/dcnet/dist/master.lua` 与 `worker.lua`（网络屏幕再加 `screen.lua`），或直接用发布包里的 `dccomp/`。 |
| [`80486-simulator/`](80486-simulator/) | 跑在 CC:Tweaked 上的 80486 模拟器，目标是启动 **MS-DOS 2.0**，后续扩展到 MS-DOS 6：`cpu.lua` 是逐字节取指解码的 16 位实模式解释器（未实现的指令、没有处理器的 I/O 端口、找不到处理器的中断向量、除零都直接报错，不伪造结果）；`memory.lua` 提供稀疏分页的 16 MiB 内存（4 KiB 一页、按需分配，整机起步很小）；`bios.lua` 实现 INT 10h 文本显示与 INT 13h 只读磁盘服务；`runner.lua` 经 INT 19h 从分片 DOS 镜像的第 0 扇区取引导、校验 `0xAA55` 后跳到 `0000:7C00`，按固定指令片执行并把 `0xB8000` 文本平面同步回 CraftOS 终端。含 Lua 单元/集成测试与镜像切片工具 `tools/slice_image.py`。 |

## 约定

- 新增项目：在仓库根目录建一个与项目同名的目录，把项目文件整体放进去。
- 只提交**程序本体**（源码、脚本、文档、构建产物、测试与证据）；第三方运行时与存档
  （例如 Minecraft 服务器 jar / libraries / world）不入库。
- 每个项目的构建、测试与验收命令都**从它自己的目录里运行**（本项目内的相对路径都是
  相对项目根目录的）。

## 发布构建

**构建规则：一个项目一个包。** 每次构建，每个项目只产出一个 zip。包内不再照搬仓库目录，
而是**按生产环境的部署结构放文件夹**：每个顶层文件夹对应一台机器、一块介质或一个待安装
包，文件夹里的相对路径就是这些文件在实机上的路径。部署时把目标文件夹的内容复制到对应
根目录即可。开发材料（`tests/`、`tools/`、`__pycache__` 等）不进包；产物都带仓库的
`LICENSE`。

**构建产物统一管理。** 唯一总入口是 `python tools/build_release.py`，全部产物只写仓库根的
`dist/`（整个目录被 gitignore，不入库）：

| 统一位置 | 内容 |
|---|---|
| `dist/release/` | 全部项目的最终发布包，**一个项目恰好一个 zip**（共 7 个） |
| `dist/SHA256SUMS.txt` | 统一校验索引：`dist/release/` 里每个 zip 的 SHA-256，`sha256sum -c` 可用 |
| `dist/build/<project>/` | 统一中间产物目录：`dist/build/rpv1/`（rpv1 部署树）、`dist/build/dcnet/dist/`（单文件程序）、`dist/build/dcnet/psh-pkg/`（psh 包）、`dist/build/dcnet/worker-image/`（节点镜像）；全部可重建、gitignored |
| `dist/deploy/<project>/` | **仅 `--no-package` 部署模式**：不打包，直接把生产部署树写到 `dist/deploy/<project>/`（例如 `dist/deploy/rpv1/core_switch/`）；不产生/不更新任何 zip，也不动 `dist/release/` 与 `dist/SHA256SUMS.txt` |

常用命令：

```bash
python tools/build_release.py                  # 全部 7 个项目 -> dist/release + dist/SHA256SUMS.txt
python tools/build_release.py --clean          # 先清掉受管目录 dist/release、dist/build、dist/deploy、索引，再全量构建
python tools/build_release.py --project dcnet --project rpv1   # 只构建指定项目（可重复）
python tools/build_release.py --no-package --project rpv1      # 不打包：只出 dist/deploy/rpv1/ 部署树
python tools/build_release.py --no-package --deploy-dir D:/deploy  # 部署树写到自定义目录（可不打 zip）
```

`--no-package`（别名 `--skip-package`）是部署模式：各项目的产物直接落成可复制的目录树
`dist/deploy/<project>/`，全程不写 zip、不更新 `dist/release/` 和校验索引；`--no-package --clean`
也只清 `dist/deploy/`，不会碰已有发布包。底层的 `pyromputer-os/tools/release.py --no-package`、
`release_dcnet.py --no-package`、`rpv1/poc/build-dist.ps1 -NoPackage` 同样支持，`--deploy-dir` /
`-StageDir` 可改部署树落点。

各项目自己的构建脚本（`pyromputer-os/tools/release.py`、`release_dcnet.py`、`rpv1/poc/build-dist.ps1`）
仍可单独运行，但它们也统一写入根 `dist/`：不再在 `rpv1/dist/`、`dcnet/dist/`、`pyromputer-os/dist/`
或 `pyromputer-os/tools/pkgs/dcnet/` 里保留生成文件。旧的项目内 `dist/` 构建产物已移出版本库
（`pyromputer-os/tools/pkgs/dcnet/` 只保留手写的 `manifest`、`README`、`bin/dcnet.lua`、
`etc/dcnet.conf.example` 骨架）。

每个项目经统一入口重建它的唯一发布包：

| 项目 | 命令 | 单包产物与包内部署结构 |
|---|---|---|
| sentinel | `python tools/build_release.py --project sentinel` | `dist/release/sentinel-v2.0.0.zip`：`auth_server/`、`audit_server/`、`terminal/`、`airlock_controller/`，每个文件夹是一台机器的根文件系统布局（含共享的 `sha256.lua`、`auth/role_policy.lua` 等；终端 PSK 由认证服务器控制台写盘，不入包） |
| cardkey | `python tools/build_release.py --project cardkey` | `dist/release/cardkey-v2.0.0.zip`：`server/`、`terminal/`（各自的根文件系统布局；`/payload/` 与运行期数据库由现场准备/生成） |
| pylib | `python tools/build_release.py --project pylib` | `dist/release/pylib-v1.0.0.zip`：`usr/pkgs/python/`（psh 包存储路径，目录名取自 `manifest` 的 `name=python`） |
| pyroet-os | `python tools/build_release.py --project pyroet-os --out dist/release` | `dist/release/pyroet-os-v1.0.0.zip`：整包就是掌机根文件系统——`startup.lua`、`system/`、`recovery/`、`etc/install.set`、`pkgs/*.app`（示例应用）、`ota/`、`docs/`；解压到 `/` 即可 |
| rpv1 | `python tools/build_release.py --project rpv1`（内部调 `rpv1/poc/build-dist.ps1`） | `dist/release/rpv1-v1.0.0.zip`：zip 根即整机部署树——库 `rpv.lua` + `rpv/`、`startup.lua`（node2 引导）、`apps/*.lua`（维护列表 [`rpv1/maintained.txt`](rpv1/maintained.txt) 里的 20 个网络基础设施程序：核心/备机路由器、HA 控制、rhtp/http/ftp、监控/面板、路由运维等）、`core_switch/`（核心交换机 133 的生产根目录：`startup.lua`、`role.txt`、`rpv.lua`、`rpv/*.lua`、`apps/core_router.lua`，内容直接复制到电脑根）、`standalone/`（ender-bridge、wan-sniffer）、`security/`（WPA 原型）、`docs/`（HA/接入/RHTP 文档）、`compat/`、`examples/`、`rpv-bundle.lua`、`install.lua`、`MANIFEST.txt`、`MAINTAINED.txt`、`API.md`、`README.md`、`LICENSE`，没有外层包装目录 |
| pyromputer-os | `python tools/build_release.py --project pyromputer-os`（内部调 `pyromputer-os/tools/release.py`） | `dist/release/pyromputer-os.zip`：`computer/`（电脑本机盘根）、`system-modules/`（带 `.pkgsys` 的模块介质根）、`fonts/part1/` 与 `fonts/part2/`（两块字形介质根）、`gnome/`（桌面包 → `usr/pkgs/gnome`）、`pkgserver/`（包服务器根）、`resourcepack/psh-cjk-font.zip`（Minecraft 客户端资源包）、`no-craftos/computer/`（无 `craftos` 命令的变体本机盘，共用同一份 `system-modules/`）、`INSTALL.txt` |
| dcnet | `python tools/build_release.py --project dcnet`（内部调 `pyromputer-os/tools/release_dcnet.py`） | `dist/release/dcnet-v1.3.2.zip`：`dccomp/`（独立运行 → 电脑根下 `/dccomp/`，含 master/worker/screen/bootstrap/install 与 jobs）、`psh-package/usr/pkgs/dcnet/`（psh 包）、`compute-node/`（计算节点根镜像，含 `startup.lua`）、`cloud-server/server.py`（可选参考云服务端）、`INSTALL.txt` |

CI 在 [`.github/workflows/release-builds.yml`](.github/workflows/release-builds.yml)：

- **分支推送**：经统一入口构建全部项目（只做 CI 校验，不发布），产物是每个项目的那一个 zip。
- **新建 tag**（`sentinel` / `cardkey` / `pylib` / `pyroet-os` / `rpv1` / `pyromputer-os` / `dcnet`）：构建该项目并**刷新对应 release 的资产**；发布 job 会校验产物恰好一个 zip，上传它并删掉该 release 上旧的其它资产。dcnet 的 `RELEASE.md` 只作为 release 正文，不作为资产上传。
- **手动 `workflow_dispatch`**：在 Actions 页面选择项目构建（不发布）。

`pyromputer-os-no-craftos` 不再单独出包：无 `craftos` 变体作为 `pyromputer-os.zip` 内的 `no-craftos/computer/` 一起发布，构建时会校验它与正常 `computer/` 只差 `usr/cmd/craftos.lua` 一个文件，且两半的 `system-modules/` 一致。

注意：GitHub 不会为「把已有 tag 强推到另一个提交」启动工作流，所以给已有 tag 重新发布时，用 `workflow_dispatch`，或先删掉再重建 tag。构建是确定性的（`tools/release_pack.py` 与 rpv1 的打包都使用固定时间戳和固定权限，成员按路径排序），同一提交重复构建得到相同字节。CI 的 Linux job 经统一入口构建六个跨平台项目，Windows job 经同一入口构建 `rpv1`；两边的最终 zip 都落在 `dist/release/`。

## 许可证

本仓库以 **MITNC-1.1**（MIT + No Capture License，源代码可用）发布，详见 [`LICENSE`](LICENSE)。
第三方组件仍适用其各自的许可证。
