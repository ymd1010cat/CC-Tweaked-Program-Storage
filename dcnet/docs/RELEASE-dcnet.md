## dcnet

面向 CC:Tweaked 的分布式计算网络：一台主控把作业拆成任务，节点拉取并计算，主控汇总、
缓存、超时重派；纯 Lua，无第三方依赖。支持两级 reduce、云端卸载、文件通道、HMAC 签名，
并可作为 Pyromputer OS 的包在 multishell 里运行（dcnet 一个 tab、psh 一个 tab）。

本 tag 指向 `main` 的 `{{COMMIT}}`，资产由 `python tools/release_dcnet.py` 生成。

## 这一版的重点

- **版本 1.3.2**：新增 `shutdown` 命令一键关闭全部工作节点（`os.shutdown`，`halt` 仍只退出）；
  屏幕关闭/踢屏持久化（`mon off`、`mon net off`、`mon net kick` 重启后仍生效，
  `mon net unblock` 解除）；界面英文化 + `lang en|zh` 切换（中文复用 Pyromputer OS 的 CJK
  位图渲染）；网络屏幕。协议版本仍为 1，只加了新消息类型，旧节点/旧主控可以继续
  混跑（未知类型按协议约定忽略）。
- **界面英文（默认）/中文**：游戏内控制台、日志与内置作业输出默认英文（ASCII），
  原版 CC 字体不再乱码；主控上 `lang zh` 可切回中文，控制台复用 Pyromputer OS 的 CJK
  位图渲染模块（需要 Pyromputer OS 字体盘 + 自建的 `psh-cjk-font` 资源包；缺字体介质时
  文字保持英文）。`lang en` 切回英文；monitor 面板固定英文。
- **独立运行**：包内 `dccomp/master.lua` + `dccomp/worker.lua`（或统一构建区的 `dist/build/dcnet/dist/master.lua`、`worker.lua`）两个文件即可组网，保持原来的
  rednet 有线网络用法；节点源码随任务下发，无需预装作业。
- **Pyromputer OS 包**：由 `pyromputer-os/tools/pkgs/dcnet/` 的骨架生成到 `dist/build/dcnet/psh-pkg/`，提供 `dcnet` 命令（master / worker / screen /
  status / cmd / log / jobs / net / config），配置在 `/etc/dcnet.conf`；支持 rednet 或
  Pyromputer OS 的 RPV1 传输。
- **multishell 启动**：`boot=master|worker` 时，Advanced Computer 用 multishell
  开两个 tab：tab 1 dcnet 角色，tab 2 psh；dcnet 先加载。`forward=1` 让 psh 只做命令
  通道（命令行写入 `<root>/ctl`，由常驻主控执行，`dcnet log` 查看）。
- **计算端精简镜像**：worker 镜像只含 `startup.lua` + dcnet worker 所需模块，循环运行
  `dcnet worker --headless`；没有 psh、firstboot、BIOS、man、中文字体数据和交互界面，
  约 125 KB。
- **网络屏幕**：把显示器贴在另一台电脑上也能当主控大屏——那台电脑运行
  `screen.lua`（或 Pyromputer OS 下的 `dcnet screen`）即可：屏幕自动广播登记，主控按屏幕
  尺寸推送面板帧，`mon net` 查看/开关。有线网络上暴露成外设的远端显示器
  （`monitor_0`）也可以直接用 `mon` 挂载。
- **可访问 CraftOS**：完整 psh 中的 `craftos` 命令在 multishell 里打开一个 ROM
  CraftOS shell 标签，不丢掉 psh 和机器规则。

## 资产（一个项目一个包）

只发布一个 `dcnet-v1.3.2.zip`。包内不是源码树，而是按生产环境的部署结构放的文件夹：

| 包内文件夹 | 是什么 | 放哪 |
|---|---|---|
| `dccomp/` | 独立运行的部署目录：`master.lua`、`worker.lua`、`screen.lua`、`bootstrap.lua`、`install.lua`（一键安装器）与 `jobs/`（内置作业源文件） | 把整个 `dccomp/` 文件夹放到电脑根，成为 `/dccomp/`；主控 `shell.run("/dccomp/master.lua")`、节点 `shell.run("/dccomp/worker.lua")`、网络屏幕 `shell.run("/dccomp/screen.lua")` |
| `psh-package/usr/pkgs/dcnet/` | Pyromputer OS 包：`manifest`、`bin/dcnet.lua`、`lib/dcnet/` 模块、`jobs/`、`share/worker.lua`、`etc/dcnet.conf.example`、`README` | 复制 `psh-package/usr/pkgs/dcnet` 到包存储器的 `usr/pkgs/dcnet/`（或在 `pkgserver` 仓库发布后 `pkg install dcnet`） |
| `compute-node/` | 计算端整机镜像的**根**：`startup.lua` + `usr/pkgs/dcnet/`（只含 worker 所需模块）+ `README`；无 psh/字体/UI | 把**内容**复制到计算节点电脑文件系统根，`startup.lua` 落在 `/`，开机直接跑 worker |
| `cloud-server/server.py` | 可选的 Python 3 参考云端服务端（宿主机侧，不进游戏电脑） | 在有 Python 3 的宿主机上运行 |
| `INSTALL.txt` | 包内部署说明（以上各形态、许可证） | 包根文档 |
| `README.md`、`LICENSE` | 项目文档与仓库 MITNC-1.1 许可证 | 包根文档 |

`psh-cjk-font.zip`（Minecraft **客户端**资源包，`pack_format` 15 = 1.20.1，只有 `lang zh`
需要）与游戏内字形盘不再挂在 dcnet 下：它们属于 Pyromputer OS，随 `pyromputer-os.zip`
发布——资源包在 `resourcepack/psh-cjk-font.zip`（放进 `<minecraft>/resourcepacks/` 并在
游戏内启用，**不要**解压进任何 CC 电脑），两张字形盘在 `fonts/part1/`、`fonts/part2/`。

## 安装

**A. 独立运行（不用 Pyromputer OS）**

把 `dccomp/` 文件夹放到主控电脑根（得到 `/dccomp/`），每个节点电脑同样放一份；两台/多台
电脑接同一段有线网络（有线调制解调器 + 网络线缆），分别运行 `/dccomp/master.lua`、
`/dccomp/worker.lua` 即可。节点不需要预装作业。想把显示器放在另一台电脑上，就在那台电脑
放 `dccomp/` 并运行 `/dccomp/screen.lua`（可选）。也可以直接把 `dccomp/install.lua` 复制
到任意一台电脑上运行：它把主控、节点、屏幕、拉取器与作业装到 `/dccomp/`，用法不变。

**B. Pyromputer OS 包（主控/带壳机器）**

把 `psh-package/usr/pkgs/dcnet/` 复制到 `<存储>/usr/pkgs/dcnet/`（或在包服务器仓库里
`pkg install dcnet`）。然后 `/etc/dcnet.conf`：

```ini
root=/var/lib/dcnet
boot=master
multishell=1
forward=1
#transport=rednet
#key=...
```

重启后：tab 1 = dcnet master，tab 2 = psh；psh 里输入的命令通过控制队列交给主控。

**C. 计算端镜像**

把 `compute-node/` 的**内容**复制到节点电脑文件系统根（`startup.lua` 落在 `/`，
`usr/pkgs/dcnet/` 落在 `/usr/pkgs/dcnet/`），开机直接运行 `dcnet worker --headless`。
它不会启动 psh，也没有中文字体/交互界面。

**D. 云端参考服务端（可选）**

`cloud-server/server.py` 在宿主机上用 `python3 cloud-server/server.py` 运行；主控侧在
云端卸载配置里填它的端点即可。它只依赖 Python 标准库。

## 许可

仓库代码与文档：MITNC-1.1（MIT + No Capture License，见包根 `LICENSE`）。dcnet 不包含第三方运行时代码；
CraftOS-PC 只用于测试，不随包分发。

## 校验

包只有一个资产 `dcnet-v1.3.2.zip`；下载后对它本身做 SHA-256 校验再解压，包内的
`INSTALL.txt` 列出了各文件夹的字节数。

## 重建

```bash
python tools/build_release.py --project dcnet
# -> dist/release/dcnet-v1.3.2.zip
```

统一入口会调用 `pyromputer-os/tools/release_dcnet.py`，先把 dcnet 的单文件程序、
Pyromputer OS 包与 worker 镜像重建到根目录 `dist/build/dcnet/`（gitignored），再按上面的
部署结构组装唯一 zip（确定性写入）。GitHub release 正文由 `--notes-out` 单独生成，不作为资产上传。
