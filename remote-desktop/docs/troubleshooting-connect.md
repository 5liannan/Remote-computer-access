# 连不上：分层排查

`latency-diagnosis.md` 处理的是"**连上了但卡**"。这一篇处理"**根本连不上**"——报错对话框弹出来，或者转圈到超时。两者根因完全不同，别混着查。

## 第 0 步：一条命令先定位

在**客户端**（你面前这台）执行：

```powershell
.\scripts\Test-RdpReachability.ps1 -Target 192.168.137.237
```

它会按连接的先后顺序逐层探测，最后给一个结论：`RdpServiceReachable` / `HostAlivePortClosed` / `HostNotResponding` / `UnreachableRouted`。四个结论对应四条完全不同的修复路径，见下表。

不确定目标机是不是换 IP 了，加 `-Scan` 扫整个 /24：

```powershell
.\scripts\Test-RdpReachability.ps1 -Target 192.168.137.1 -Scan
```

## 一条连接要穿过六层

任何一层断了，Windows 弹出的都是同一句话（"未启用远程访问 / 远程计算机已关闭 / 网络不可用"），所以**看报错文案猜原因没有意义**，必须逐层测。

| 层 | 检查什么 | 判定命令 | 断了的表现 |
| --- | --- | --- | --- |
| 0 | 目标机是否开机、是否睡眠 | 看机器本体 / `powercfg /a` | 全层都不通 |
| 1 | 两台机是否在同一二层 | 目标机 `ping <客户端热点网关>` | `-Scan` 扫不到它 |
| 2 | 地址是否还是那个 | 目标机 `ipconfig` | 扫描到别的 IP |
| 3 | L2 通路（ARP） | `Get-NetNeighbor -IPAddress <ip>` | `Incomplete` |
| 4 | L3 通路（ICMP） | `ping <ip>` | 全超时 |
| 5 | RDP 服务端口 | `Test-NetConnection <ip> -Port 3389` | `TcpTestSucceeded: False` |
| 6 | 凭据与策略 | 见 [rdp-credentials.md](rdp-credentials.md) | 端口通，但登录被拒 |

## 五个高频误判

### 1. `ping` 不通 ≠ 远程桌面没开

Windows 防火墙**默认丢弃**入站 ICMP。一台健康、3389 正常监听的机器，`ping` 照样全是"请求超时"。所以 `ping` 失败只能说明"没拿到 ICMP 回应"，不能推出任何关于 RDP 的结论，必须再做第 5 层。

反过来，`ping` 通了但 3389 不通，才是有信息量的信号——主机活着，是服务或防火墙的问题，去目标机跑 [Enable-RdpHost.ps1](../scripts/Enable-RdpHost.ps1)。

### 2. 邻居表里的 `Permanent` 不代表在线

Windows 移动热点（ICS）会往邻居表里写 `Permanent` 类型的条目。这类条目**不会因为主机离线而被清除**，主机在线时也不会刷新。看到 `Permanent` 就认为"它在网上"是错的；同理，也别以为是有人手工加了静态 ARP 而去删它。

真正可靠的证据只有两个：ICMP 有回应，或 TCP 端口能握手。

### 3. "IPv4 前三段一致"不等于同网段

`192.168.137.0/24` 是 Windows 移动热点/ICS 的**默认**网段。两台电脑各自开热点时，双方的客户端都是 `192.168.137.x`，前三段完全一致，却分别接在两个物理上无关的网络里，永远连不上。

正确的判据是：**目标机 `ping 192.168.137.1` 能不能通到"你这台"**。详见 [hotspot-and-multimon.md](hotspot-and-multimon.md)。

### 4. 主机名能解析 ≠ 主机在线

ICS 内置 DNS 会把客户端注册成 `<计算机名>.mshome.net`，租约在主机离线后还会保留一段时间。所以 `Resolve-DnsName` 成功、`nslookup` 有结果，都不能证明目标机此刻在线。

主机名照样是推荐的填法（避开 DHCP 换 IP），只是别拿"能解析"当存活证据。

### 5. 忘记做对照实验

怀疑是网络问题还是配置问题时，找一台**确定能连**的机器做基线，5 秒就能切开：

```powershell
Test-NetConnection 192.168.137.116 -Port 3389   # 已知可用的那台
Test-NetConnection 192.168.137.237 -Port 3389   # 出问题的那台
```

- 两台都不通 → 问题在客户端或链路；
- 一好一坏 → 问题在被控端，不用再查客户端。

## 手动分步命令（不想用脚本时）

```powershell
# 1. 目标机当前地址
ipconfig

# 2. 是否同一二层（在目标机上执行，回的是客户端热点地址才算）
ping 192.168.137.1

# 3. L2 通路
Get-NetNeighbor -IPAddress 192.168.137.237 | Select-Object IPAddress,LinkLayerAddress,State

# 4. L3 通路
ping -n 4 192.168.137.237

# 5. RDP 端口
Test-NetConnection 192.168.137.237 -Port 3389 | Select-Object TcpTestSucceeded,PingSucceeded

# 6. 目标机上：端口是否在监听
netstat -ano | findstr ":3389"
```

## 连上了但进不去

端口通了、凭据框也出来了，但登录失败或卡住——这是第 6 层的问题，不属于网络：

- 空密码账户直接被拒；
- 账户不在 Administrators / Remote Desktop Users 组；
- NLA 协商失败（老客户端 + 强制 NLA）；
- 账户被锁定、密码过期；
- 域环境下时间偏差超过 5 分钟导致 Kerberos 失败。

全部见 [rdp-credentials.md](rdp-credentials.md)。

## 真实案例：配置全对，就是连不上

2026-12-01，一台 `192.168.137.237` 的机器报"未启用远程访问 / 远程计算机已关闭"。

排查结果：

| 检查 | 结果 |
| --- | --- |
| `ping` | 0/4，全超时 |
| `Test-NetConnection -Port 3389` | `False` |
| 全段扫描 | 只有另一台 `192.168.137.116` 开 3389 |
| 被控端 3389 监听 | `TCP 0.0.0.0:3389 LISTENING` ✓ |
| 被控端防火墙 | 规则 Enabled / Any ✓ |
| 被控端账户 | 密码已设、账户已启用 ✓ |

**配置全部正常**，是机器进了睡眠。时间线：14:11 有登录记录，14:19 与 14:29 两次探测全超时，14:45 唤醒后立刻恢复，`ping` 1 ms、3389 握手成功。

这类故障的特征是：**昨天能用，今天早上能用，放一会儿就不能用了，碰一下机器又好了**。判断依据和预防措施见 [keep-host-reachable.md](keep-host-reachable.md)。

## 登录记录去哪看

被控端事件查看器：

```powershell
# RDP 登录成功 / 失败
Get-WinEvent -LogName 'Microsoft-Windows-TerminalServices-LocalSessionManager/Operational' -MaxEvents 30

# 系统侧：42 睡眠、107 唤醒、1092/12 关机重启
Get-WinEvent -LogName System -MaxEvents 200 |
    Where-Object { $_.Id -in 42, 107, 12, 13, 109, 6008 } |
    Select-Object TimeCreated, Id, ProviderName -First 20
```

`net user Administrator` 里的"上次登录"时间也能反推：若最后登录时间早于你开始连不上的时间，机器多半在那之后睡了。
