# 移动热点与双屏远程桌面

两件事：

1. 用 Windows 移动热点做“同网段直连”时，地址该填什么、怎么判断到底通不通；
2. 远程桌面如何在本地双屏上扩展显示。

## 1. 移动热点下的同网段直连

### 地址怎么来的

Windows 移动热点（基于 ICS）通常创建一个独立的 `192.168.137.0/24` 网段：

- 热点主机上的虚拟网卡 = `192.168.137.1`
- 连上热点的设备由 ICS 的 DHCP 分配 `192.168.137.x`
- 客户端 `.rdp` 里的 `full address` 填**被控机的** `192.168.137.x`
- 不要填主机自己 Wi-Fi 的地址（如 `10.x.x.x`），那是另一个网络

### 陷阱：前三段一致 ≠ 同一个网络

`192.168.137.0/24` 是 Windows 热点/ICS 的**默认**网段。两台电脑各自开热点时，双方的客户端地址都在 `192.168.137.x`，`ipconfig` 前三段完全一致，**但它们在两个物理上不相干的网络里**，永远连不上。

所以“看前三段是否一致”只能当必要条件，不能当判据。

### 三个可靠判据

**判据一（最直接）**：在被控机上 ping 热点主机的网关地址。

```powershell
ping 192.168.137.1
```

回的必须是“你面前这台”热点主机。如果超时，说明它连的是别人的热点，或者根本没连上。

**判据二（主机侧看邻居）**：

```powershell
Get-NetNeighbor -IPAddress 192.168.137.237 | Select-Object IPAddress,LinkLayerAddress,State
```

`Incomplete` = 这个地址在本地链路上没有回应；有 MAC 且状态 `Reachable` = 真的在同一段。

注意：ICS 会插入 `Permanent` 类型的条目，这类条目不会因为主机离线而消失，**不能当成“在线”的证据**。

**判据三（看热点名字）**：两台机器的网络配置文件名字应该对得上。

```powershell
Get-NetConnectionProfile | Select-Object Name,InterfaceAlias,NetworkCategory
```

被控机上看到的 `Name` 应该就是热点主机广播的 SSID（例如 `DESKTOP-XXXX 2278` 这种自动生成的名称）。对不上就是连到了别的热点。

### 用主机名代替 IP

ICS 内置 DNS 会把客户端注册成 `<计算机名>.mshome.net`。热点重启、DHCP 换了地址，主机名照样能用：

```text
full address:s:DESKTOP-ABC123.mshome.net
```

验证解析：

```powershell
Resolve-DnsName DESKTOP-ABC123.mshome.net -Server 192.168.137.1
```

⚠️ 两个前提：

1. 这个 DNS 由热点主机提供，**只有连在该热点上的设备**才解析得到；
2. 租约在设备离线后还会保留一段时间，**能解析不代表在线** —— 判断存活仍然要靠 `ping` 或 TCP 端口探测。

### 地址变了怎么办

热点重启或租约到期后，被控机可能拿到新地址。别猜，扫一遍：

```powershell
.\scripts\Test-RdpReachability.ps1 -Target 192.168.137.1 -Scan
```

它会列出这个 /24 里所有开放 3389 的地址。扫到的地址和你 `.rdp` 里写的不一致，就是地址漂了。

### 热点 vs 网线

| 方式 | 典型延迟 | 稳定性 | 适用 |
| --- | --- | --- | --- |
| 网线直连（千兆） | < 1 ms | 很稳 | 固定工位，强烈推荐 |
| 同一 WiFi 路由器 | 1–10 ms | 稳 | 同一房间 |
| Windows 移动热点 | 1–10 ms（近距离）/ 100 ms+（信号弱） | 一般，会抖动 | 临时、没有路由器时 |

热点的问题不在带宽，在**抖动和掉线**：无线网卡睡眠、信号波动、DHCP 续租失败都会表现为“RDP 突然连不上”。长期使用请参考 [keep-host-reachable.md](keep-host-reachable.md)。

## 2. 双屏扩展显示

远程桌面支持把本地多个显示器作为独立屏幕使用。在 `.rdp` 中加入：

```text
screen mode id:i:2
use multimon:i:1
```

含义：

- `screen mode id:i:2`：全屏
- `use multimon:i:1`：启用多显示器

只想使用其中两个屏幕时，再加：

```text
selectedmonitors:s:0,1
```

`0,1` 是显示器 ID，用下面命令查看：

```powershell
mstsc /l
```

注意：

- `use multimon:i:1` 是推荐方式，远程系统会把每个本地显示器识别为独立屏幕；
- `span monitors:i:1` 会把多个屏幕合并成一个大屏，一般不推荐；
- 如果远程会话只显示在一个屏幕上，先检查 `.rdp` 里是否缺少 `use multimon:i:1`；
- 多显示器会明显增加每帧数据量，跨公网使用时先看 [latency-diagnosis.md](latency-diagnosis.md)。
