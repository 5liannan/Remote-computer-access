# 安全加固

本项目的默认配置面向"两台自己的机器、可信网络"。一旦被控端是长期在线的办公机或实验室机器，下面这些值得逐条过一遍。

## 一句话威胁模型

RDP 暴露在可被扫描的位置时，主要风险不是"被破解密码"（那需要很强的算力），而是：

1. **弱口令 + 无锁定策略** → 被字典跑穿；
2. **老版本 RDP 漏洞**（如 BlueKeep）→ 根本不需要密码；
3. **凭据重放** → 密码泄露后从任何地方登录；
4. **会话被劫持** → 你在用的会话被人接管。

## 必做

| 项目 | 做法 |
| --- | --- |
| 不直接暴露 3389 到公网 | 用 Tailscale / WireGuard / VPN 组网，只暴露组网地址 |
| 强密码 | 本地账户也至少 12 位，别用机器名、生日、`123456` |
| 系统补丁 | Windows Update 开着，RDP 相关漏洞都在补丁里 |
| 账户锁定策略 | `secpol.msc` → 账户锁定策略：阈 5 次、锁定 15 分钟 |
| 只给必要的人权限 | 不要把所有账户都塞进 Remote Desktop Users |

## 建议

### 改端口

默认 3389 是全互联网扫描列表的第一名。改端口不能替代认证，但能把 99% 的无脑扫描挡掉。

被控端：

```powershell
.\scripts\Enable-RdpHost.ps1 -Port 13389
```

改完**必须重启**才生效。同时记得客户端 `.rdp` 里要写 `full address:s:192.168.137.237:13389`（地址后面跟冒号和端口）。

### 防火墙限定来源

比改端口有效得多：只允许特定来源地址连 3389。

```powershell
# 只允许 192.168.137.0/24 访问
Set-NetFirewallRule -DisplayName 'RDP-In-TCP-3389' `
    -RemoteAddress 192.168.137.0/24 -Profile Any
```

在 Tailscale 场景下，把来源限定成 `100.64.0.0/10` 即可，公网扫描完全够不着。

### Tailscale 侧的收口

```powershell
# 被控端：拒绝所有非 Tailscale 入站连接
tailscale up --shields-up
```

再配合 Tailscale 管理后台的 ACL，只允许你自己的设备访问这台机器的 3389。

### 审计登录

```powershell
# 登录成功 / 失败（安全日志，需要开启审核登录）
Get-WinEvent -LogName Security -MaxEvents 200 |
    Where-Object { $_.Id -in 4624, 4625 } |
    Select-Object TimeCreated, Id, Message

# RDP 会话事件（连接、断开、重连）
Get-WinEvent -LogName 'Microsoft-Windows-TerminalServices-LocalSessionManager/Operational' -MaxEvents 50 |
    Select-Object TimeCreated, Id, Message
```

事件 `4625` 短时间内大量出现，就是有人在跑字典。

### 关掉不需要的重定向

`.rdp` 里的 `redirectdrives` / `redirectclipboard` 会把客户端资源带进远程会话。跨信任边界连接（比如连别人的机器）时把它们关掉，避免本地文件被对方读取、剪贴板内容被同步。

## 别做

| 反模式 | 为什么 |
| --- | --- |
| 路由器把 3389 直接映射到公网 | 最快被爆破的配置，没有之一 |
| 长期用 `Administrator` 日常登录 | 攻击者只需要猜一个已知存在的账户名 |
| 用 `mstsc /restrictedAdmin` 连不受信任的机器 | 它不把凭据发给远端，但哈希可能被中间人抓走重放 |
| 装 RDPWrap 破解并发限制 | 替换系统 DLL、杀软报毒、更新即失效、违反许可 |
| 把密码写进 `.rdp` 再发给别人 | 明文，等于交出机器 |

## 检查清单

- [ ] 3389 没有直接映射到公网
- [ ] 所有可 RDP 的账户都有强密码
- [ ] 账户锁定策略已开启
- [ ] 防火墙规则限定了来源网段
- [ ] 系统补丁为最新
- [ ] 能说清楚"谁有权连这台机器"
- [ ] 知道去哪里看登录失败日志
