# Kindle 墨水屏 Mac 监控仪表

Mac 状态实时显示在 Kindle Paperwhite 4 上：应用面板 + 睡眠屏保双呈现，
监控 → 解读 → 建议 → 推送四层闭环，全链路自愈。

面板标题：**运维值班台**（可显示局域网内 Windows 主机的指标，见「Windows 主机接入」）。

> **前提**：Kindle 已越狱并部署 WAF 应用框架（mesquite）+ USBNet watchdog。
> 采集/渲染/告警全自动，日常零维护。

## 快速开始

> **仓库位置**：`/Users/a1-6/AI Shared/repo/kindle-panel`
> （2026-11-22 从 `~/kindle-panel` 迁来。旧路径保留符号链接 → 新目录，
> 所以历史命令、launchd 配置、外部引用都还能用旧路径打开，不用改。）
> 目录名带空格，命令行里要加引号：`cd "/Users/a1-6/AI Shared/repo/kindle-panel"`

> **qstats 联动**：qstats 运行时每 5s 写 `/tmp/qstats-metrics.json`，
> `server.py` 优先读取这份快照（CPU/GPU/内存/磁盘/网速/传感器），
> 面板标题显示 `QSTATS`；qstats 未运行或数据超过 15s 时自动回退到本机
> psutil + SMC 采集。

> **内存口径**：本机模式（qstats 未运行）下 psutil 不提供 compressed，
> 且 `vm.used` 的分母口径与 qstats 不同。`server.py` 改用 `vm_stat` 按
> qstats 同口径推导四段（App / Wired / Comp / Free），保证两项加起来 = 总内存：
> ```
> free = free_pages + speculative + file_backed(cache)
> used = total - free
> app  = used - wired - compressed
> ```

```bash
# 1. 安装 LaunchAgent（符号链接到 ~/Library/LaunchAgents/）
for f in launchagents/com.kindle.*.plist; do
  ln -sf "$PWD/$f" ~/Library/LaunchAgents/
  launchctl bootstrap "gui/$(id -u)" "$f"
done

# 2. 体检（9 项端到端自检）
python3 check.py

# 3. 完成。面板地址 http://<Mac-IP>:18866/panel.html
#    24h 历史 http://<Mac-IP>:18866/history
```

配置：`city.txt` 天气城市 · `bark-url.txt` 手机推送 URL（可选）。

## 架构

```
采集（三个独立 launchd，文件传递，server 零写盘零外联）
  sensors.sh  每 30s   SMC/ioreg      → /tmp/kindle-sensors.json
  wx.sh       每 30min wttr.in        → /tmp/kindle-wx.json
  alert.sh    每 5min   psutil 采样    → history.json + macOS 通知告警
      ↓
渲染  server.py :18866（psutil + 上述 JSON 文件）
  /panel.html       应用面板（建议引擎 + 防抖）
  /screensaver.png  屏保仪表图 1072×1448（Pillow + STHeiti）
      ↓ 15s
传输  USB RNDIS（Mac 192.168.15.201 / Kindle 192.168.15.244，优先）
      或 Wi-Fi（Mac 192.168.1.136 / Kindle 192.168.1.169，无线）
      ↓
呈现  Kindle fetchloop.sh（常驻，8s；每约 2 分钟全屏清残影）
  ├ 拉面板 → /var/local/mesquite/com.kindle.macpanel/index.html
  ├ 拉屏保图 → md5 变化才 mntroot rw 写 /usr/share/blanket/screensaver/bg_ss00.png
  └ 失败 → OFFLINE 提示页（恢复自动回面板）
```

## LaunchAgent 清单（重启 Mac 全自启）

| Label | 周期 | 职责 |
|---|---|---|
| com.kindle.panel | KeepAlive | server.py 主服务 |
| com.kindle.sensors | 30s | CPU 温度/GPU/风扇 |
| com.kindle.wx | 30min | 天气（城市在 city.txt） |
| com.kindle.alert | 5min | 24h 历史落盘 + 阈值告警推送 |

## 告警呈现

- 通知走独立 app `/Applications/Mac告警.app`（自定义仪表图标）——
  alert.sh 写 /tmp/kindle-alert-msg 后 `open -g` 唤起它发通知
- 图标源码 make-icon.py（Pillow 画），构建脚本 build-alert-app.sh
- 磁盘紧急自愈：余量 <5G 自动清自有日志并弹"磁盘紧急"通知

## 设备侧守护

- `* * * * * /mnt/us/usbnet/watchdog.sh` — v3.1：USBNet 自愈 + core dump 防再生
- cron `pgrep fetchloop || nohup …` — 拉活面板循环
- 心跳：fetchloop 每次拉取即心跳，超 5 分钟 Mac 弹"Kindle 失联"
- 屏保仪表：fetchloop v5 双拉取（面板+屏保图），md5 变化才写 rootfs；
  24h 折线数据来自 alert.sh 落盘的 history.json

## 无线联机（2026-11-15 实测）

- Kindle 已在 Wi-Fi `506 2.4` 上，地址 `192.168.1.169`；Mac en0 当前
  `192.168.1.136`。设备侧已实测可 `curl http://192.168.1.136:18866/panel.html`。
- `fetchloop.sh` v13：USB 在线时优先 USB；发现顺序为
  **USB 固定 IP → 缓存 → mDNS 主机名 → 常见候选 → 同网段扫网**，
  取第一个能返回 `/lan.txt` 的主机，把 Mac 当前 LAN IP 写回
  `/mnt/us/usbnet/mac-ip.txt`；拔掉 USB 后自动改用 Wi-Fi。
- v12 修的坑：v11 只探测写死的 `192.168.15.201`。Mac 的 en0 由 DHCP 分配，
  换网/续租后地址会变（实测 `192.168.1.224` → `192.168.1.112`），此时 v11
  的探针全部落空，面板停更（设备 fetchlog 刷 `all-ip-fail`）。
  多网段候选 + 缓存回写后，换网仍能自愈。
- 实测这台 Kindle 的 busybox 解析不了 `.local`（`dvpack.local` / `dvpack` 均失败），
  所以 v13 把扫本机所在 /24 作为最后兜底（32 路并发、每 3 轮才扫一次）：
  Mac 漂到任意 DHCP 地址都能重新命中，实测 `.104` 约 4 秒。
  仍然建议在路由器给 Mac 做 DHCP 静态租约，省掉扫网这一步。
- Wi-Fi 下耗电和延迟都高于 USB；长期常显仍建议插 USB。

## 面板显示（2026-11-16）

- CPU/GPU 合并曲线；RAM = **构成条**（App 黑 / Wired 深灰 / Compressed 浅灰 /
  Free 白）+ **Compressed / Swap 折线**合图 + 压力数字。总占用率长期平直，
  所以折线只画真正会变化的压缩内存和 Swap。
- 独立 **TEMP** 卡：CPU / NAND / 电池三线温度图（0–120°C 同量纲），
  下方保留风扇、功耗和 Kindle 状态。
- 所有多线图图例统一为「色块 + 线样 + 名称」：CPU 黑 / GPU 灰，
  Comp 黑 / Swap 灰，磁盘读黑 / 写灰，网络下行黑 / 上行灰，
  温度 CPU 黑 / NAND 深灰 / 电池浅灰；内存构成条为
  App 黑 / Wired 深灰 / Comp 浅灰 / Free 白（黑框）。
- DISK 上下两张独立曲线：读 / 写；NET 上下两张独立曲线：下行 / 上行，
  与 Stats 弹窗的读数方式一致。
- 字号整体放大；CPU 卡直接显示 Mac CPU 温度，STATUS 保留 Kindle 电池/温度/
  风扇/功耗等信息。

## Windows 主机接入（WIN 卡）

局域网内的 Windows 机器（当前：**NUC9 = 192.168.1.68**，Windows 10/11，
Jellyfin + dvpack 宿主）通过 `win-metrics.ps1` 每 5s 把 JSON 推到 Mac 的
`POST /api/push/win`，Mac 端缓存快照并渲染 **WIN 卡**（CPU/内存/磁盘 +
CPU/内存曲线 + 网速上下行曲线），与本机指标同屏。

选「Windows 主动推」而不是「Mac 去拉」的原因：NUC9 的 SSH(22) 要密码、
SMB(445) 要认证、WinRM(5985) 没开，Mac 侧都拉不动；反向推送只需 NUC9 能
出站访问 Mac 的 18866（已实测可达）。

- 30s 收不到数据 → 面板显示「WIN · 离线」；从未收到过 → 面板不显示该卡。
- 采集脚本：`win-metrics.ps1`（PowerShell 7）；Mac IP 漂移时按
  **缓存 → mDNS（`dvpack.local` / `macpanel.local`）→ 常见候选 → 同网段扫网** 自动收敛
- 部署手册（拷脚本、装计划任务、防火墙、排障）：**`docs/WINDOWS-INTEGRATION.md`**

## 常用命令

```bash
python3 refresh-now.py          # Mac 端改布局后立即推屏（不等 15s）
bash alert.sh                   # 手动跑一次告警判定（弹通知）
python3 deploy-fetchloop-v2.py  # 重推设备端 fetchloop（幂等）
python3 deploy-ss.py            # 重推屏保链路（幂等，含原图备份）
python3 deploy-cleanup.py       # 清理探测 / --apply 执行
```

### Windows 主机排查

```bash
tail -f /tmp/kindle-win.log    # 推送日志：来源 IP、host、各值；被拒记原因
launchctl list | grep com.kindle.panel   # 面板服务是否在跑
curl -s http://127.0.0.1:18866/lan.txt    # 本机局域网 IP（Windows 侧自动发现用）
```

Windows 侧自检（一条命令定位问题）：`pwsh -NoProfile -File C:\win-metrics.ps1 -Check`

## 屏保恢复原厂

```bash
# 设备端（telnet 192.168.15.244）：
mntroot rw && cp /mnt/us/usbnet/ss00.orig.bak /usr/share/blanket/screensaver/bg_ss00.png && mntroot ro
```

## 遥测弹窗治理（⚠️ 2026-11-14 修正）

**⛔️ 禁止把 /etc/upstart/*.conf 改名 .disabled 来禁服务**——框架启动链依赖这些
job（`start on started demd` 等事件），改名后设备卡开机转圈，powerd/appmgrd 全
不启动，只能恢复文件+重启救回（2026-11-14 实测，重启 5 次才恢复）。
`disable-logcol.py` 已改成墓碑文件防止误运行。

弹窗的正确治理（均已落地）：
1. core_pattern 改为有效管道丢弃（watchdog v3.2）
2. 面板 HTML 不含 JS（时钟 JS 已回退）
3. float 布局稳定后 mesquite 不崩溃，无崩溃即无弹窗
4. 仅 `last_debug_info.conf.disabled` 保留禁用（实测不挡启动）

## 关键坑位（详见记忆 kindle-pw4-usbnet-install-state）

- **mesquite 只可靠支持 float 布局**：flex/`-webkit-box`/table 全部会塌缩或竖排
  （2026-11-14 设备实测五种布局对比），面板 CSS 全部用 float+overflow:hidden
- mesquite 布局绘制状态坏了（卡片塌缩但值位置正确）→ **重启设备即愈**，
  eips -c 清屏重绘无效
- USB 重枚举（重启/重插）后 Mac 侧 IP 由 RNDIS/Ethernet Gadget 服务自动恢复，
  接口名会变（en5→en10），排查先看 `arp -a`
- mesquite 对内联 onclick 不可靠 → 刷新靠 meta refresh 300 兜底 + 退出重进
- /etc 只读，改 crontab 必须 mntroot rw
- U 盘模式下设备访问不到 /mnt/us → watchdog 空转，必须 diskutil eject
- mesquite 崩溃吐 core → watchdog 每分钟自动清
- telnet pty 行长 ~200 字符 → 长命令 base64 分块推送
- fetchloop 拉取覆盖 app 目录 HTML，做设备端测试前先 `pkill -f fetchloop`
