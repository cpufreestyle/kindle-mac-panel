# HANDOFF v8 (2026-11-29 22:4x) — 采集脚本自更新（默认关）+ 安装链路完整性校验

## 一句话结论

**「运维值班台」全线在跑：NUC9 持续上报（15800+ 条）、Kindle 跑 v13 并拉到新面板、Mac 侧全部就绪。
本轮给采集脚本加了自更新机制（-AutoUpdate，默认关闭）并修复了 NUC9 专用安装器的参数拆分 bug —— 从此以后修复采集脚本不再需要人工到 NUC9 上操作，但【这一次】仍需人工重装（旧脚本没有自更新能力，永远不会自己拉新版）。**

---

## 0. 交接速查

| | |
|---|---|
| 仓库 | `/Users/a1-6/AI Shared/repo/kindle-panel`（**目录名带空格，命令行要加引号**） |
| 旧路径 | `~/kindle-panel` → 符号链接指到新目录，老命令继续能用 |
| GitHub 仓库 | https://github.com/cpufreestyle/kindle-mac-panel （**PUBLIC**，匿名网页访问 `200`） |
| Git 克隆地址 | `https://github.com/cpufreestyle/kindle-mac-panel.git`（当前唯一配置的 `origin`） |
| 面板 | http://<Mac 当前 IP>:18866/panel.html（en0 由 DHCP 分配，**先用 `ipconfig getifaddr en0` 查当前地址**；本轮实测为 `192.168.1.104`） |
| 24h 历史 | http://<Mac 当前 IP>:18866/history |
| 推送日志 | `/tmp/kindle-win.log` |
| Windows 脚本 | http://<Mac 当前 IP>:18866/win/win-metrics.ps1 （白名单两个文件；**每次请求现读磁盘，改完立即生效，无需重启服务**） |
| 自启服务 | `com.kindle.panel`（KeepAlive）+ `sensors` / `wx` / `alert` / `daily` / `gitpush` |
| 主分支 | `main`，最后提交见 `git log --oneline -1` |

> **Kindle 设备状态（2026-11-29 21:38）**：USB 可达（`192.168.15.244`），fetchloop **v13**
> 已部署生效（PID 20386，SHA-256 校验通过后才覆盖，旧 v12 备份在设备
> `/mnt/us/usbnet/fetchloop.sh.bak`）。cron 保活行匹配 `usbnet/fetchloop`，与
> 「今日」应用的 `fetchloop-today.sh`（另一个进程，别动）互不干扰。
> ⚠️ 查 fetchloop 用 `/mnt/us/usbnet/fetchloop.sh` —— 记忆里出现的
> `/var/local/mesquite/com.kindle.macpanel/fetchloop.sh` **不存在**，别被带偏。


> **工作区状态**：8 个文件已改未提交（`HANDOFF.md` `README.md` `docs/WINDOWS-INTEGRATION.md`
> `fetchloop-v10.sh` `install-win-metrics.ps1` `nuc9-install-win-metrics.ps1` `server.py` `win-metrics.ps1`）。
> 远端 HEAD 仍是 `4977961`，本地与远端已同步无分叉。

> 当前仓库只配置 GitHub `origin`，没有配置 Gitee remote；不要把未核实的 Gitee 地址写进部署命令。
> 2026-11-22 已用 `gh repo edit ... --visibility public` 将 GitHub 仓库设为公开；匿名网页访问返回 `200`，匿名 `git ls-remote` 可读取 `main`。

---

## 1. 本次改动

### 1.1 目录迁移（2026-11-22）

| | |
|---|---|
| 新位置 | `/Users/a1-6/AI Shared/repo/kindle-panel` |
| 旧位置 | `/Users/a1-6/kindle-panel` → **符号链接指向新目录** |
| 为什么留符号链接 | launchd 的 9 个 plist、`gitpush.sh`、外部脚本引用都写死了旧路径；符号链接让它们全部继续有效，迁移零风险、可秒级回滚 |
| 注意 | 目录名带空格，命令行里必须加引号 |

**代码里的绝对路径已清零**（`grep -rn "/Users/a1-6/kindle-panel"` 无结果）：

- `server.py`：`HIST_FILE` 改成 `os.path.join(BASE, "hists.json")`（BASE 已经是 `dirname(abspath(__file__))`）
- `gitpush.sh`：`cd "$(dirname "$0")"`
- `push-watchdog.py`：`os.path.join(dirname(abspath(__file__)), 'watchdog-v33.sh')`
- `mk-laytest.py`：`sys.path.insert(0, dirname(abspath(__file__)))`
- 11 个 plist（仓库模板 5 个 + 已安装 6 个）全部改成新路径

**迁移后已验证**：
- 进程实际跑 `/Users/a1-6/AI Shared/repo/kindle-panel/server.py`（`ps` 确认）
- `hists.json` 写到新目录，且与符号链接路径是同一文件（`os.path.samefile`）
- 6 个 LaunchAgent 全部 `bootout` + `bootstrap` 重载成功
- `/win/` 下载路由、`panel.html` 的 curl-UA 分流都正常

### 1.2 面板改名「运维值班台」

- `server.py` 的 `<title>`、面板显示标题（`panel_title`）、24h 历史页标题+页头
- 标题固定为「运维值班台」；qstats 联动状态只体现在数据源标记 `Q`，不再替换主标题

### 1.3 comp 显示 0 的 bug 修复（本轮最实的技术债）

**现象**：RAM 卡上 `Comp` 恒为 0，`Free` 由 total 反推导致四项加起来 ≠ 总内存。

**根因**：`server.py` 里 `mem_app, mem_wired, mem_comp = vm.used, 0.0, 0.0` —— wired/comp 只在读到
qstats 快照时才被赋值；而本机模式（qstats 未运行）下 psutil 在 macOS 上**不提供 compressed**，
且 `vm.used = active + wired`（不含 compressed），与 qstats 的口径不同。

**修法**：本机模式改用 `vm_stat` 按 qstats 同口径推导：

```
free = free_pages + speculative + file_backed(cache)
used = total - free
app  = used - wired - compressed
```

新增 `mem.freeGB` 字段，面板 Free 直接取该值不再反推。口径用 `top -l 1 | grep PhysMem`
校验过（wired/compressor 与 top 一致）。

### 1.4 Windows 主机接入（WIN 卡）

**架构**：NUC9（`192.168.1.68`，Windows 10/11，SMB banner 自报 "NUC9"）上的
`win-metrics.ps1` 每 5s 把 JSON POST 到 Mac 的 `POST /api/push/win`；
Mac 端缓存快照 + 30s TTL 判离线 + 渲染 WIN 卡。

**为什么是「Windows 主动推」而不是「Mac 去拉」**：NUC9 的 SSH(22) 要密码、SMB(445) 要认证、
WinRM(5985) 没开，Mac 侧三种都拉不动；反向推送只需 NUC9 能出站访问 Mac 的 18866
（已实测可达，Mac 防火墙关闭、18866 绑 0.0.0.0）。

**Kindle / 浏览器必须分流**（最隐蔽的坑）：Kindle 上的 index.html 是 fetchloop 用 **curl** 抓的
（User-Agent=curl/…），浏览器是浏览器 UA，服务端据此分流：

| | WIN 卡 | 滚动 |
|---|---|---|
| **Kindle**（curl） | 两行纯文字（无曲线图） | 固定一屏，不滚动 |
| **浏览器** | 文字 + CPU/内存曲线 + 网速曲线 | 页面可滚动 |

墨水屏只有 1072×1448 且 `overflow:hidden` 不滚动，完整 WIN 卡（351px）会把底部建议行裁掉，
所以 Kindle 版只给文字（净高 1279px，留 169px 余量）。

**连带修正**：原先 `html,body{height:100%}` 会让 body 变成滚动容器、html 高度锁死，
fullPage 截图和 `window.scrollTo` 全失效 → 改成 `min-height:100%` 让文档自然增长，
Kindle 版再显式锁回 `html.k{height:100%;overflow:hidden}`。
分流用的 class 必须加在 **`<html>`** 上（加在 body 上与 `html.k` 选择器对不上，不生效）。

---

## 2. 现在能做什么

### Mac 侧（全部就绪，已验证）

- 面板 http://<Mac 当前 IP>:18866/panel.html —— 浏览器版带 WIN 卡曲线
- 24h 历史 http://<Mac 当前 IP>:18866/history
- Kindle 自动拉取（fetchloop 15s 一轮），Kindle 版是文字版 WIN 卡
- 推送日志 `/tmp/kindle-win.log`（每条记来源 IP、host、各值；被拒记原因）
- Windows 脚本下载 `http://<Mac-IP>:18866/win/win-metrics.ps1`（白名单两个文件）

### NUC9 侧（**已验证在线**，常驻运行）

在 NUC9 的**管理员** PowerShell：

```powershell
iwr http://<Mac 当前 IP>:18866/win/install-win-metrics.ps1 -OutFile C:\iwm.ps1; powershell -ExecutionPolicy Bypass -File C:\iwm.ps1
```

> `<Mac 当前 IP>` 用 `ipconfig getifaddr en0` 查（Mac 的 en0 是 DHCP，地址会漂）。
> 安装器和采集脚本自身带 mDNS + 缓存 + 扫网兜底，装好后换 IP 不用再手改。

> 仓库已公开，可直接 `git clone`；但仍推荐走 Mac 提供文件下载（NUC9 → Mac:18866 本来就通，
> 采集也要用这个通道，能确保拿到 Mac 当前提供的安装器版本）。

安装器会：检查 PS7 → 从 Mac 下载采集脚本 → 注册开机自启计划任务（SYSTEM 账号，
`ExecutionTimeLimit=0`，常驻脚本默认的运行时长限制会把它掐掉）→ 启动 → 自动自检并打印结果。

装完 Mac 面板出现 `WIN · NUC9 · 在线`。<br>**当前状态**：`win-metrics.ps1` 已在 NUC9 常驻后台运行（后台 pwsh，每 5s 推送），Mac 面板及 Kindle 均显示 `WIN · 泗塘NUC9 · 在线`（CPU/内存/磁盘实时刷新）。

---

## 3. 工具箱（本次新增/修复）

| 脚本 | 作用 |
|---|---|
| `snap.py` | 抓 Kindle 屏幕存 PNG。**帧缓冲是 1088×6144 / 8bpp 灰度**（4 页滚动缓冲），不是 32bpp —— 按 32bpp 解会满屏横向乱码。`--relaunch` / `--settle` |
| `usb-connect.sh` | Kindle USB 接驳：等新网卡 → 配 `192.168.15.201` → 等 telnet:23 通。**这个静态 IP 从来没有脚本配过**，以前每次插线都得手动 ifconfig |
| `win-metrics.ps1` | Windows 侧采集器（PS7）。Mac 地址自动发现（Mac 的 en0 IP 会在 `192.168.1.x`/`192.168.15.x` 间切换，写死会失联）；`-Check` 诊断模式 |
| `install-win-metrics.ps1` | Windows 侧一键安装器 |
| `test-install-sim.ps1` | **在 Mac 上演练 Windows 安装流程**（桩掉 ScheduledTasks 的 7 个 cmdlet + 绕过平台检查 + 14 项断言）。Windows 侧代码改完没法真机验证，这是唯一回归手段 —— 它抓到过 3 个真 bug |
| `docs/WINDOWS-INTEGRATION.md` | Windows 接入完整手册（部署/排障/采集项） |
 | `nuc9-install-win-metrics.ps1` | NUC9 一键安装脚本（从 Mac 下载 `install-win-metrics.ps1` 并运行，等价于 `iwr http://<Mac-IP>:18866/win/install-win-metrics.ps1 -OutFile C:\iwm.ps1; powershell -ExecutionPolicy Bypass -File C:\iwm.ps1`） |

### 3.1 演练脚本抓到的 3 个真 bug

Windows 侧的代码在 Mac 上看不出问题（语法合法、逻辑看着对），只有把流程**真跑一遍**才暴露：

| # | bug | 后果 |
|---|---|---|
| 1 | 安装器 `param` 里**没有 `-Port`**，但下载逻辑引用了 `$Port` | 未定义变量 → URL 变成 `http://192.168.1.112:/lan.txt` → 下载直接失败 → 退回 GitHub raw（当时仓库为 PRIVATE → 404）→ **那一行命令根本跑不通** |
| 2 | 采集脚本已下到 `C:\win-metrics.ps1` 时又 `Copy-Item` 到同一路径 | `Cannot overwrite the item ... with itself` —— 一行命令安装方式（安装器在 `C:\`、脚本也装 `C:\`）**必然触发** |
| 3 | 平台判断用 `$IsWindows` | 那是 **PS6+ 独有变量**，Windows PowerShell 5.1 上是 `$null` → 误判成「非 Windows」直接退出 |

> 第 3 个是顺带修的（NUC9 有 PS7，不修也不影响），但 `test-install-sim.ps1` 里记着，
> 免得以后有新脚本再踩。

**演练脚本自身也有坑**（写的时候踩的，记下来）：
- `$args` 是 PowerShell **保留自动变量**，不能拿来做参数数组 → 用哈希表 splatting
- 安装器的 `Say()` 用 `Write-Host`，不进管道 → 演练里要临时覆盖 `Write-Host` 捕获，
  且**覆盖期间只收集不打印**，跑完立刻 `Remove-Item Function:\Write-Host` 恢复
- 桩的 switch 参数（`-AtStartup` / `-Force` / `-AllowStartIfOnBatteries` 等）
  必须声明成 `[switch]`，否则报「Missing an argument」

跑一遍：

```bash
pwsh -NoProfile -File test-install-sim.ps1
```

（Mac 上自检那步会 exit 3 —— 无 Win32 CIM 采不到数据，属预期，不影响前面 14 项断言。）

---

## 4. 注意事项

- **Kindle 与 Mac 的 IP 都是会变的**（2026-11-28 已做成自动发现）：
  - Mac en0 由 DHCP 分配（实测从 `192.168.1.112` 漂到 `192.168.1.104`），USB RNDIS 侧固定 `192.168.15.201`
  - 发现顺序：USB 固定 IP → 缓存 → mDNS 主机名（`dvpack.local` / `macpanel.local`）
    → 常见候选 IP → **同网段 /24 扫网**（谁返回 `/lan.txt` 谁是 Mac）
  - Windows 采集脚本命中后回写 `%LOCALAPPDATA%\win-metrics\mac-ip.txt`，推送失败自动重新发现
  - Kindle fetchloop（v13）同样会扫本机所在 /24，命中后回写 `/mnt/us/usbnet/mac-ip.txt`
  - `/lan.txt` 已按请求方网段返回对应接口 IP：USB 来的给 usb0/同网段地址，Wi-Fi 来的给 en0
- **仓库已公开**：GitHub 网页/raw 可匿名访问；NUC9 也可直接 clone。
  但一键安装仍优先走 Mac 提供的 `/win/` 下载，保证和当前面板服务版本配套。
- **`_hsave` 加了锁**：采样线程和 HTTP 推送线程都会调，原先无锁时 `json.dump` 遍历 list 会撞上
  另一线程的 append，可能抛 `list changed size during iteration` 并写坏 hists.json。
  现在加锁 + 拷快照 + `tempfile` 原子替换（保持原文件权限）。
- **`_vmstat_mem()` 整体返回 None**：任一项解析不出来就整体放弃，避免半份数据导致四段不自洽。
- **Kindle 的 JS 执行随机失效**（见 `kindle-illusion-waf-app-recipe` 记忆），所以面板的文字刷新
  靠服务端渲染 + 8s 轮询 spark.json，不依赖复杂 JS。
- **e-ink 刷完要等 12–30s** 再截图，否则拍到刷新中途的残影。
- **新目录名带空格**：`cd "/Users/a1-6/AI Shared/repo/kindle-panel"` —— 引号不能省。

---

## 5. 下一步（按优先级）

1. **NUC9 已验证在线**：`win-metrics.ps1` 常驻后台运行（pwsh，每 5s 推送），Mac 面板和 Kindle 均显示 `WIN · 泗塘NUC9 · 在线`。如需重装，执行 `nuc9-install-win-metrics.ps1`（管理员 `pwsh`）或等价执行 `iwr http://<Mac-IP>:18866/win/install-win-metrics.ps1 -OutFile C:\iwm.ps1; powershell -ExecutionPolicy Bypass -File C:\iwm.ps1`。
2. 最新续接核验：面板 API 返回 `win.ok=true`、`host='泗塘NUC9'`、`age≈6s`；日志持续出现 `OK from=192.168.1.68`。
3. 想让 Mac 主动拉（不装 Windows 计划任务）的话，需要配一次免密 SSH
4. `alert.sh` 目前只盯 Mac 本机指标 —— Windows 侧离线要不要告警，等定

---

## 6. 2026-11-22 续接核验

- 早期核验：NUC9 可 ping、TCP/22 可达，但当时无 SSH 凭据；`/tmp/kindle-win.log` 曾没有 `.68` 记录，API 曾返回 `win.ok=false`。
- 最新核验：`GET http://127.0.0.1:18866/api/push/win` 返回 `win.ok=true`、`host='泗塘NUC9'`、`age≈6s`；日志持续出现 `OK from=192.168.1.68`。
- GitHub 仓库已公开；匿名网页访问返回 `200`，匿名 `git ls-remote` 可读取 `main`。

---

## 7. 回归验证清单（迁移+本轮改动后已全过）

| 项 | 结果 |
|---|---|
| 新目录存在 / 旧路径是符号链接且指向新目录 / git 完整 | ✅ |
| 进程实际跑新路径；`hists.json` 写在新目录且与符号链接同一文件 | ✅ |
| 6 个 LaunchAgent `bootout`+`bootstrap` 重载后注册且在跑 | ✅ |
| launchd 里 **8 个** kindle 任务（不是 9） | ✅ `com.kindle.gitpush` 是一次性任务，push 成功后自己 bootout + 删 plist，属设计行为 |
| mem 四段自洽（App+Wired+Comp+Free = total）、comp 非零 | ✅ |
| Kindle 版（curl UA）有 `class="k"`、无 WIN 曲线图 | ✅ |
| 浏览器版有 WIN 曲线图、标题「运维值班台」 | ✅ |
| `/win/` 白名单两个文件可下载、内容完整 | ✅ |
| `/win/` 白名单外（含 `..%2F`、`....//`、`%00`）全 404 | ✅ |
| `test-install-sim.ps1` 演练 14 项断言全过 | ✅ |
| Kindle 真机渲染（帧缓冲解码）标题/四段/底部建议行完整不裁切 | ✅ |

---

## 8. 2026-11-28 本轮改动

### 8.1 修掉拉取远端提交引入的两个回归

| 问题 | 根因 | 修法 |
|---|---|---|
| WIN 卡与底部建议行整段消失 | `cc6682a` 的三目表达式缺外层括号，Python 解析成 `(A + DGX卡) if _sp_on else (WIN卡 + 建议行)` | 改成 `+ ((DGX卡) if _sp_on else '')` |
| 标题又变回 `QSTATS`、行高被还原 | 该提交基于旧代码树，把之前的修复覆盖了 | 重新固定 `panel_title = "运维值班台"`，恢复 `line-height:1` |

### 8.2 Mac IP 漂移自动发现（本轮主要工作）

Mac en0 是 DHCP，实测换到过 `192.168.1.104`（不在任何候选列表里）。原实现只有硬编码候选 + 缓存，
所以客户端一旦清缓存或重启就会失联。现在四层兜底：

| 层 | 机制 | 适用 |
|---|---|---|
| 0 | USB RNDIS 固定 `192.168.15.201` | Kindle 插线 |
| 1 | mDNS：`dvpack.local` / `macpanel.local` | Windows 10+、支持 mDNS 的客户端 |
| 2 | 缓存 + 常见候选 IP | 快速命中 |
| 3 | 同网段 /24 并发扫 `/lan.txt` | 任意 DHCP 漂移 |

配套改动：

- `server.py`：`mac_lan_ip(client_ip)` 按请求方网段返回对应接口 IP（USB 来给 usb0 侧，Wi-Fi 来给 en0），
  新增 `_lan_ips()` / `_same_subnet()`；`/lan.txt` 已传入 `client_address`。
- `win-metrics.ps1`：新增 `$MacHostnames`、`Get-LocalSubnetPrefixes`、`Find-MacBySweep`、`Save-MacIpCache`；
  主机名命中时改用 `/lan.txt` 返回的真实 IP 再推送，减少后续 DNS 依赖。
- `install-win-metrics.ps1`：候选加入 mDNS 主机名，并补同网段扫网兜底。
- `fetchloop-v10.sh`（v13）：探测顺序改为 USB 固定 IP → 缓存 → 主机名 → 候选 → 扫本机 /24，
  命中写回 `mac-ip.txt` 并记 `sweep-hit` 日志。

> 扫网只在其他手段全部失败时触发，正常情况仍是一次 `/lan.txt` 直连，不增加面板刷新耗时。

### 8.3 本轮验证

| 项 | 结果 |
|---|---|
| `python3 -m py_compile server.py` | ✅ |
| `sh -n fetchloop-v10.sh` | ✅ |
| 扫网兜底实测（本机 `/24`，目标 `.104`） | ✅ 约 4 秒命中，命中后回写 `mac-ip.txt` |
| 4 个 PowerShell 脚本 `Parser::ParseFile` | ✅ 全部 0 语法错误（顺带修了 nuc9 安装器里反引号导致字符串未闭合的旧 bug） |
| `test-install-sim.ps1` 安装演练 | ✅ 14 项断言全过（自检 exit 3 属预期） |
| `win-metrics.ps1 -Check` 自动发现 | ✅ 解析到 `http://192.168.1.104:18866`（未用任何硬编码候选） |
| `/lan.txt` 本机与 LAN 访问 | ✅ 均返回 `192.168.1.104` |
| 面板标题 | ✅ `运维值班台` |
| WIN 卡 + 建议行 | ✅ 同时存在 |
| NUC9 推送 | ✅ `OK from=192.168.1.68`，`age≈5s` |
| Kindle 真机 | ⏸ 设备不在线，fetchloop v13 尚未推送到设备 |

### 8.4 待办

1. Kindle 上线后把 `fetchloop-v10.sh` 推到 `/mnt/us/usbnet/fetchloop.sh` 并重启单实例。
2. NUC9 上的 `win-metrics.ps1` 仍是旧版；需要重新下载一次才会用上扫网兜底。
3. 更彻底的做法是在路由器给 Mac 的 en0 网卡（`ifconfig en0 | grep ether` 查 MAC）做 DHCP 静态绑定，
   从源头消除漂移；代码侧兜底仍然保留。

---

## 9. 2026-11-29 核验与交接状态

### 9.0 本轮（22:00 前后）查明并修复：NUC9 网速恒为 0.0

**现象**：15169 条推送里 down/up **非零 0 条**，且是 `0.0` 不是 `null`；CPU/内存/磁盘全正常。

**根因（两个叠加，均已锁定）**：
1. `Win32_PerfRawData_Tcpip_NetworkInterface.Name` 在部分机器上是**设备名**（如
   `Intel(R) Ethernet Connection (7) I219-V`），旧逻辑只拿它匹配**连接名**（`以太网`/`Ethernet`），
   全对不上 → `$cur` 为空哈希表。
2. **空哈希表在 PowerShell 布尔上下文里是 `$true`**，`-not @{}` 得 `False` ——
   旧守卫 `if ($prevBytes -and $prevTime)` 拦不住空表，照样进差分 → 循环体不执行 →
   `$d=0, $u=0` → 算出 `0.0`。这正好解释「非 null 的 0.0」。

**修复（已在 `win-metrics.ps1`）**：
- 匹配：先按连接名，对不上**回退按设备名**（`Win32_NetworkAdapter.Name`）。
- 守卫：`Get-NicRate` 判 `$Cur.Count -eq 0`（空表必须产 `null`，不能产 0.0）。
- 采集与差分抽成 `Get-NicCounters` / `Get-NicRate`，主循环与 `-Check` 诊断模式**共用**，
  诊断报的就是主循环真实走的路径。
- `-Check` 新增网卡现场：物理网卡 / perf 实例 / 匹配结果 / 两秒差分实测速率，
  「为什么没匹配上」分三种病因打印（没有物理网卡 / perf 无实例 / 名字对不上）。
- 修复版已通过 `POST /win/win-metrics.ps1` 下发（现读磁盘），**NUC9 重装即得**：
  ```powershell
  iwr http://<Mac-IP>:18866/win/win-metrics.ps1 -OutFile C:\win-metrics.ps1
  ```
  （或整跑一遍 `install-win-metrics.ps1`；任务注册会原样更新。）

**回归锁定**：新增 `test-nic-rate.ps1`（26 项，含「事故回归」用例：
名字对不上 → 空表 → 必须 `null` 而非 0.0）；`test-install-sim.ps1` 加强为
**真用户路径**（安装器单独放空目录，必须从 Mac 下载，SHA-256 与仓库原件比对），
18 项断言。两者 Mac 上可跑：`~/.local/pwsh/pwsh -NoProfile -File <脚本>`。

### 9.0.1 fetchloop v13 已上机（2026-11-29 21:3x）

- 用加固后的 `push-watchdog.py` 推送（**备份现网 → 推 .new → 设备端 SHA-256
  比对 + 语法检查通过才覆盖**，任一失败保留 .new 现网不动）。
- 旧 v12 备份在设备 `/mnt/us/usbnet/fetchloop.sh.bak`（回滚：`cp` 回去 + 重启进程）。
- 已杀旧进程（PID 5110）并拉起 v13（新 PID 20386）；cron 保活行匹配
  `usbnet/fetchloop`，与「今日」应用的 fetchloop-today.sh 互不干扰。
- **验证**：21:38 设备拉到 4597 字节面板，`class="k"` + 「运维值班台」都在；
  fetchlog 不再新增 `all-ip-fail`。
- 设备上脚本路径是 `/mnt/us/usbnet/fetchloop.sh`（仓库源文件 `fetchloop-v10.sh`，
  文件名历史遗留，版本号在注释第二行）。

### 9.0.2 文档更正（v6 里与实测不符的表述）

| v6 的说法 | 实测 |
|---|---|
| 「GET /api/push/win 返回 Windows 主机状态」 | **GET 任何未知路径都返回整份面板数据**（兜底路由）；取 win 状态用 `GET /` 读 `d["win"]` |
| （旧会话曾称）「磁盘 92.3% 是采集异常」 | **不是异常**：15369 条无一次相邻样本跳变 >5pp，是 NUC9 真实用量 |
| 记忆/文档里 fetchloop 在 `/var/local/mesquite/com.kindle.macpanel/fetchloop.sh` | 设备上**不存在**；实际是 `/mnt/us/usbnet/fetchloop.sh` |
| 早期「下载分支验证过」 | 当时演练里采集脚本本来就在仓库里、安装器直接复制从不下载 —— **下载分支从未被测到**。本轮已把演练改成真用户路径并测到 |

### 9.1 线上实测（2026-11-29 21:4x，本轮复核）

| 项 | 结果 |
|---|---|
| 面板 | ✅ HTTP 200，标题「运维值班台」 |
| WIN 卡 | ✅ `WIN · 泗塘NUC9 · 在线`（网速 0.0 —— 旧采集脚本的已知 bug，修复待 NUC9 重装） |
| mem 四段 | ✅ App+Wired+Comp+Free = 24.0 / total 24.0（comp 修复持续有效） |
| `/lan.txt` | ✅ 返回 `192.168.1.104` |
| `/win/` 白名单 | ✅ 两文件可下、与磁盘逐字节一致；白名单外（含 `..%2F`、`%00`）404 |
| Kindle | ✅ USB 通；v13 生效，拉到新面板（见 9.0.1） |
| NUC9 推送 | ✅ `OK from=192.168.1.68` 每 5s 一条（15369 条） |

### 9.2 本机新增工具（省得以后再折腾安装）

便携版 **PowerShell 7.7.0** 已装在 `~/.local/pwsh/pwsh`（免 sudo 的 tar.gz 版）。
Homebrew 的 `powershell` / `powershell@preview` Cask 都不可用：
前者不存在，后者要交互式 sudo 密码，`~/.dotnet/dotnet tool install --global PowerShell`
也会因为 NuGet 包缺少 `DotnetToolSettings.xml` 而失败。

用它做语法校验（比目测靠谱）：

```bash
~/.local/pwsh/pwsh -NoProfile -Command '
foreach ($f in @("win-metrics.ps1","install-win-metrics.ps1","nuc9-install-win-metrics.ps1","test-install-sim.ps1")) {
  $t=$null; $e=$null
  [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $f),[ref]$t,[ref]$e) | Out-Null
  if ($e.Count -gt 0) { "FAIL $f"; $e | % { "  $($_.Message) @ $($_.Extent.StartLineNumber)" } } else { "OK $f" }
}'
```

安装演练回归 + 网卡逻辑回归（Mac 上没有 Windows 环境，这是仅有的端到端手段）：

```bash
~/.local/pwsh/pwsh -NoProfile -File test-install-sim.ps1   # 安装全流程 18 项（真用户路径：从 Mac 下载）
~/.local/pwsh/pwsh -NoProfile -File test-nic-rate.ps1      # 网卡采集/差分 26 项（含事故回归用例）
```

**改 Windows 侧脚本后这两个必须跑**——演练抓到过 3 个真 bug（缺 `-Port`、
Copy-Item 同文件、`$IsWindows` 在 5.1 上是 `$null`），网卡测试锁定过
「空表算出 0.0」的事故机制。

### 9.3 待办（按优先级）

1. ~~提交并推送改动~~ ✅
2. ~~Kindle 上线后推 fetchloop v13~~ ✅ 已上机生效（见 9.0.1）。
3. **NUC9 上最后一次人工重装采集脚本**（旧脚本没有自更新能力，这次必须人工；
   之后开了 `-AutoUpdate` 的版本会自己拉新版，不再需要人工）：

   ```powershell
   # 一行（推荐，NUC9 专用入口会自己找 Mac、校验内容再装）：
   iwr http://192.168.1.104:18866/win/nuc9-install-win-metrics.ps1 -OutFile C:\nuc9i.ps1; powershell -ExecutionPolicy Bypass -File C:\nuc9i.ps1

   # 或只更新采集脚本（保留现有计划任务，但任务参数里没有 -AutoUpdate，
   # 想要以后自动更新就用上面那个入口重装）：
   iwr http://192.168.1.104:18866/win/win-metrics.ps1 -OutFile C:\win-metrics.ps1
   Stop-ScheduledTask -TaskName win-metrics; Start-ScheduledTask -TaskName win-metrics
   ```

   验证：面板 WIN 卡网速非零。仍为零就跑
   `pwsh -NoProfile -File C:\win-metrics.ps1 -Check`，把「---- 网卡 ----」几行贴回 ——
   现场会指出是哪种病因（没有物理网卡 / perf 无实例 / 名字对不上）。
4. 路由器给 Mac en0 做 DHCP 静态绑定 —— 代码兜底保留，但这是治本。

### 9.3.1 自更新机制（本轮新增，默认关闭）

设计要点（每条对应一个真实风险）：

| 风险 | 对策 |
|---|---|
| 下发内容可能是半截/错误页/被改坏 | `Test-ScriptText`：非空、≥2000 字符、有 param+主循环、5 个关键函数齐全、解析器零语法错，全过才覆盖 |
| 覆盖正在运行的脚本撞文件锁/写半截 | 写同目录临时文件 → 旧版留 `.bak` → 同卷原子改名 |
| 5.1 用错代码页读 BOM 文件 | 写入强制 UTF-8 无 BOM |
| 「Mac 能让 Windows 执行任意脚本」的后门 | 默认关闭；要计划任务参数显式带 `-AutoUpdate` 才开 |
| 覆盖后当前进程仍跑旧代码 | 替换后 `exit 7`（计划任务 RestartOnFailure **只在任务失败时重启**，exit 0 不会被拉起 —— 官方文档原文核实过），1 分钟内由计划任务拉起新版 |
| RestartCount 耗尽 | schema 里 Count 是 unsignedByte（上限 255），设 255；自更新是低频事件，每次失败拉起后计数复位 |

安全链：`/lan.txt` 和 `/win/` 都无需认证，**同网段任何设备都能应答** ——
所以三处下载（候选地址/扫网/GitHub raw）全部改为「下载到临时文件 → 内容校验 →
通过才落位」，NUC9 专用入口对下载到的安装器本身也做同样校验。
这防的是「冒充 Mac 下发坏内容」，防不了「Mac 本身被攻破」—— 后者靠面板服务只监听
局域网 + `/win/` 白名单收敛。

回归：`test-selfupdate.ps1` 19 项（9 种坏内容全拒 + 落盘闸门全覆盖）；
`test-install-sim.ps1` 24 项（含 RestartCount/RestartInterval 存在性）。
全套 26+24+19=69 项，Mac 上 `~/.local/pwsh/pwsh -NoProfile -File <脚本>` 可跑。

### 9.3.2 NUC9 专用安装器的参数拆分 bug（本轮实测证实后修复）

原代码 `& pwsh @($arg -split ' ', 2)` 把 `"-NoProfile -ExecutionPolicy Bypass -File `"C:\iwm.ps1`""`
拆成 2 段。探针脚本实测：拆出 `<-ExecutionPolicy Bypass -File "C>` 和 `<\iwm.ps1">` ——
安装器根本起不来。已改为逐参数数组传递。同时补上：下载安装器后先校验再执行、
强制要求 pwsh。

### 9.4 USB 网络在新环境不可用 —— T8142 空 RNDIS 兼容问题（2026-12-01/07 排查）

**症状**：换了网络环境后（Mac IP 漂到 172.16.20.x），Kindle 插 USB：设备能枚举
（`RNDIS/Ethernet Gadget`、bDeviceClass=2、idVendor=1317），但 **Mac 侧 en10 永远
`media: autoselect (none)`、无 RUNNING**，ping/telnet/adb 全不通。

**排查全记录（关键证据链）**：
- USB 总线在枚举后 `IOUSBHostInterface` 计数 = 0 —— RNDIS 设备节点是**空壳**，
  没有任何 USB Interface 子节点，macOS 驱动无从绑定（ioreg 实测三次，含 eject 重枚举后）
- **Kindle 端完全正常**：U 盘模式下读 `/mnt/us/usbnet/usbnet.log`，payload-on v3
  今天 10:02 跑过且成功（usb0 出现、IP 配好、telnetd :23 监听、`USBNET-ON-DONE`）；
  watchdog.log 显示 cron/watchdog 活着且每次重建"成功"
- 越狱完好（U 盘里 alpine/kterm/koreader/kmc/mesquito 全在）、磁盘 24% 不满、
  ENABLED 标志在位
- 强制重启 Kindle、eject U 盘触发重枚举、拔插多次 —— 空壳依旧

**结论**：**这台 Mac 的 T8142 USB 控制器对 Kindle 老内核（4.1.15）RNDIS gadget
的兼容性缺陷**（interface 描述符解析失败），与 Kindle 端任何服务无关。
上周在另一个环境（另一个 USB 口）枚举成功过一次（en10 有 UP+RUNNING+100baseTX
的历史记录），说明与时序/端口有关，但当前环境无法复现成功。

**当前环境的替代通道**：
- **U 盘模式可用且很有价值**：能读写 `/mnt/us/usbnet/` 下全部脚本/标志/日志
  （本次靠它确认了 ENABLED 在位、越狱完好、设备端日志正常）
- NUC9 → Mac 的 WiFi 推送链路不受影响，面板 WIN 卡持续有数据

**待回老环境（家）恢复**：那里有验证过的 USB 口，插上跑 `usb-connect.sh` 即可。
长期选项：给 Mac 装 hoRNDIS 第三方 kext（要降 SIP，代价自酌）。

**usb-connect.sh 本次修的缺陷**：B2 启发式（选"无 IPv4 的接口"）在 en1-en6 这些
内置无 IP 口上会选错（实测选了 inactive 的 en1），改为逐个试配 + ping Kindle
验证、失败撤销。

---

## 10. 相关记忆

- [[kindle-panel-windows-integration]] —— 本次的架构与坑位（UA 分流、内存口径、反向推送的原因）
- [[kindle-illusion-waf-app-recipe]] —— 动态图表=PIL 多序列曲线 PNG + img 双缓冲；JS 执行不稳定
- [[kindle-pw4-usbnet-install-state]] —— 设备侧通道；U 盘模式死结（`diskutil eject` 后 ~75s 恢复）




### 9.4 三个演练脚本的可跑状态（2026-11-30 实跑）

| 脚本 | 前提 | 本机结果 |
|---|---|---|
| `test-selfupdate.ps1` | 无（纯逻辑） | **全部通过**：内容闸门 7 项 + 落盘闸门 7 项 |
| `test-nic-rate.ps1` | 无（纯逻辑） | **全部通过**：含 32 位计数器回绕、无基线、网卡名对不上（11-29 事故回归） |
| `test-install-sim.ps1` | 面板服务在跑 + 有 macOS 的 `id -u` | **SKIP（退出码 3）** |

第三条原来在 Windows 上会崩在 `id -u` 上，报错像脚本 bug。现在面板不可达时
先判别平台：不是 macOS 就打印「前提不成立：SKIP」并以 **3** 结束，与 1（断言
失败）区分开。macOS 上行为不变。
