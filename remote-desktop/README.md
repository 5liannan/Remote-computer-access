# 子项目一：远程桌面访问

一套开箱即用的 Windows 远程桌面（RDP）配置方案，覆盖两种最常见的连接场景：

| 场景 | 适用条件 | 方案 | 典型延迟 |
| --- | --- | --- | --- |
| **同网段直连** | 两台机器在同一局域网（同一路由器 / WiFi / 热点） | 直连局域网 IP | 1–10 ms |
| **异网段跨连** | 两台机器在不同网络（不同网段 / 异地） | 通过 Tailscale 组网 | 取决于公网质量 |

> **核心结论写在前面**：RDP 的延迟由网络 RTT 决定。参数只能优化画质与带宽占用，**压不下物理往返延迟**。先排查网络，再调参数。

## 运行环境

| 角色 | 要求 |
| --- | --- |
| 被控端（主机） | Windows 10 / 11 **专业版、企业版、教育版**；开启远程桌面 |
| 客户端 | 任意 Windows（含家庭版），用系统自带"远程桌面连接" |
| 装不了？ | Windows **家庭版没有 RDP 服务端**，无论怎么改注册表都不会监听 3389。替代方案：升级到专业版、用[子项目二](../remote-file/README.md)做文件级访问，或换用第三方远控工具 |

## 快速开始

### 第 0 步：把被控端准备好

在被控端（要连的那台）以管理员身份运行：

```powershell
.\scripts\Enable-RdpHost.ps1 -KeepAwake
```

它一次做完五件事：开启远程桌面、`TermService` 设为自动、防火墙放行 3389（所有网络配置文件）、网络类别改为"专用"、关掉睡眠与网卡省电。

**为什么需要脚本**：系统设置界面里的那个开关只改了 `fDenyTSConnections`。防火墙规则默认只在"专用/域"网络生效，网络是"公用"时 3389 依然被挡；而中文版 Windows 上 `netsh ... group="remote desktop"` 会静默失败。这些坑脚本都绕开了。

想先看它要改什么，加 `-WhatIf`：

```powershell
.\scripts\Enable-RdpHost.ps1 -KeepAwake -WhatIf
```

撤销全部改动：`.\scripts\Disable-RdpHost.ps1`

### 第 1 步：拿到被控端的地址

在被控端执行 `ipconfig`，看当前活动网卡的 IPv4：

- 同一局域网 → 用局域网 IP
- 用 Windows 移动热点 → 用**被控端**在 `192.168.137.x` 下的地址，不是热点主机自己 Wi-Fi 的地址
- 走 Tailscale → 用 `100.x.x.x` 或 MagicDNS 名称

**别只看前三段就断定同网段**：`192.168.137.0/24` 是所有 Windows 热点的默认段，别人的热点也是这个段。判断方法见 [docs/hotspot-and-multimon.md](docs/hotspot-and-multimon.md)。

### 第 2 步：生成 `.rdp`

```powershell
# 同网段（局域网，满画质）
.\scripts\New-RdpProfile.ps1 -Name "OfficePC" -Address "192.168.1.50" -Mode Lan

# 异网段（Tailscale，省带宽）
.\scripts\New-RdpProfile.ps1 -Name "HomePC" -Address "100.64.0.1" -Mode Tailscale

# 指定分辨率与色深
.\scripts\New-RdpProfile.ps1 -Name "Lab" -Address "10.0.0.8" -Mode Lan -Width 1920 -Height 1080 -Bpp 32

# 使用本地多个显示器
.\scripts\New-RdpProfile.ps1 -Name "DualScreen" -Address "192.168.1.50" -Mode Lan -UseMultimon
```

也可以直接复制 `rdp/same-subnet-lan.rdp.example`，改 `full address` 那一行。

### 第 3 步：连接

双击生成的 `.rdp`，输入被控端的账户密码。

在客户端保存密码，免得每次输：

```cmd
cmdkey /generic:TERMSRV/192.168.1.50 /user:Administrator /pass:你的密码
```

## 连不上怎么办

先跑一条命令定位，别改参数：

```powershell
.\scripts\Test-RdpReachability.ps1 -Target 192.168.137.237
```

它按连接的先后顺序逐层探测（地址解析 → 是否同段 → ICMP → 邻居表 → TCP 端口），最后给出四选一的结论：

| 结论 | 含义 | 去哪儿 |
| --- | --- | --- |
| `RdpServiceReachable` | 网络通、端口通，问题在凭据或策略 | [rdp-credentials.md](docs/rdp-credentials.md) |
| `HostAlivePortClosed` | 主机活着，但 3389 没开或被挡 | 被控端跑 `Enable-RdpHost.ps1` |
| `HostNotResponding` | 同段内完全无响应 | 主机睡了 / 掉线 → [keep-host-reachable.md](docs/keep-host-reachable.md) |
| `UnreachableRouted` | 跨网段不可达 | Tailscale 是否在线 → [latency-diagnosis.md](docs/latency-diagnosis.md) |

不确定地址有没有变，加 `-Scan` 扫整个 /24。

完整的分层排查方法、五个高频误判、以及一个"配置全对却连不上"的真实案例：[docs/troubleshooting-connect.md](docs/troubleshooting-connect.md)

## 热点直连与双屏显示

用 Windows 移动热点给被控端联网时，热点会创建 `192.168.137.0/24` 网段。`.rdp` 里的 `full address` 填**被控端**拿到的 `192.168.137.x`。

双屏扩展：

```text
screen mode id:i:2
use multimon:i:1
```

只用其中两个屏幕时再加 `selectedmonitors:s:0,1`（ID 用 `mstsc /l` 查）。

细节、陷阱与主机名写法见 [docs/hotspot-and-multimon.md](docs/hotspot-and-multimon.md)。

## 参数说明

完整说明见 [docs/rdp-parameters.md](docs/rdp-parameters.md)。

**最容易踩的坑**：`connection type:i:1` 并不代表“自动”，而是 **Modem（56 kbps）**。误设会把会话限速到 56k，画面慢到像卡死。

**第二个坑**：`administrative session:i:1` 连接的是控制台会话，会把正在用那台机器的人挤到锁屏。日常远程办公填 `0`。

## 延迟排查

连接卡顿先别急着改参数。按 [docs/latency-diagnosis.md](docs/latency-diagnosis.md) 的顺序排查网络，可以快速区分：

- 是**链路本身慢**（RTT 高、丢包、走中转）—— 调参数无效；
- 还是**配置错了**（档位、色深、分辨率）—— 调参数立刻见效。

## 文档索引

| 文档 | 解决什么问题 |
| --- | --- |
| [troubleshooting-connect.md](docs/troubleshooting-connect.md) | 根本连不上：分层排查、报错对照、真实案例 |
| [keep-host-reachable.md](docs/keep-host-reachable.md) | 闲置后掉线：睡眠、合盖、网卡省电 |
| [rdp-credentials.md](docs/rdp-credentials.md) | 端口通了但登不进去：账户、密码、NLA、会话限制 |
| [rdp-parameters.md](docs/rdp-parameters.md) | `.rdp` 每个参数的含义与取值 |
| [latency-diagnosis.md](docs/latency-diagnosis.md) | 连上了但卡顿：RTT、丢包、Tailscale 中转 |
| [rdp-hardening.md](docs/rdp-hardening.md) | 长期在线机器的安全加固清单 |
| [hotspot-and-multimon.md](docs/hotspot-and-multimon.md) | 移动热点下的地址判定、双屏扩展 |

## 目录结构

```text
remote-desktop/
├── README.md
├── rdp/
│   ├── same-subnet-lan.rdp.example
│   └── cross-subnet-tailscale.rdp.example
├── scripts/
│   ├── New-RdpProfile.ps1        # 生成 .rdp（客户端）
│   ├── Enable-RdpHost.ps1        # 被控端一键准备
│   ├── Disable-RdpHost.ps1       # 撤销上面的改动
│   └── Test-RdpReachability.ps1  # 连不上时分层次诊断
└── docs/
    ├── troubleshooting-connect.md
    ├── keep-host-reachable.md
    ├── rdp-credentials.md
    ├── rdp-parameters.md
    ├── latency-diagnosis.md
    ├── rdp-hardening.md
    └── hotspot-and-multimon.md
```

## 安全提示

- 不要把 RDP 的 3389 端口直接暴露到公网；跨网段优先用 Tailscale 这类加密组网。
- `rdp` 模板默认不保存密码（`prompt for credentials:i:1`），密码交给 Windows 凭据管理器，别写进 `.rdp` 文件。
- 空密码账户**一定**无法 RDP 登录，报错不会告诉你原因。
- 长期在线的机器建议按 [docs/rdp-hardening.md](docs/rdp-hardening.md) 过一遍：限制来源网段、账户锁定策略、开启登录审计。

## License

MIT
