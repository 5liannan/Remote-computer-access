# 凭据与账户

端口通了、连接也建立起来了，但登录被拒或卡在凭据框——这一层不在网络上，在网络层之上。Windows 的报错很含糊（"登录没有成功"、"凭据不匹配"），所以先把要求逐条对一遍。

## 前提条件清单

被控端必须同时满足下面四条，缺一条就登录失败：

| 条件 | 检查命令 | 不满足时的表现 |
| --- | --- | --- |
| 账户**有密码** | `net user <用户名>` 看"上次设置密码" | 登录直接被拒 |
| 账户**已启用** | `Get-LocalUser <用户名>` 看 `Enabled` | "账户已被禁用" |
| 账户在 **Administrators** 或 **Remote Desktop Users** 组 | `Get-LocalGroupMember -Group "Remote Desktop Users"` | "没有远程登录权限" |
| 远程桌面**已开启** | [troubleshooting-connect.md](troubleshooting-connect.md) 第 5 层 | 端口不通，不是凭据问题 |

一条命令看全：

```powershell
Get-LocalUser | Where-Object Enabled |
    Select-Object Name, PasswordLastSet, PasswordExpires, LastLogon
Get-LocalGroupMember -Group 'Remote Desktop Users' | Select-Object Name, ObjectClass
```

## 空密码一定被拒

这是新手最容易卡住的一条。Windows 本地安全策略里有一项：

> 账户: 限制使用空密码的本地账户只允许进行控制台登录

默认启用，意味着**没设密码的账户永远不能通过 RDP 登录**，而且报错不会告诉你"因为没密码"，只会说登录失败。

`Get-LocalUser` 里 `PasswordRequired = False` 的账户就是这种。先设密码：

```cmd
net user Administrator *
```

## NLA 与 `UserAuthentication`

`.rdp` 和注册表里的 `UserAuthentication` 控制**网络级别身份验证（NLA）**：

| 值 | 含义 |
| --- | --- |
| `1` | 要求 NLA（默认，客户端必须先完成凭据验证才建立会话，更安全） |
| `0` | 不要求 NLA（老客户端、老系统兼容，安全性下降） |

对应注册表：`HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp\UserAuthentication`

正常情况下**不要动它**。只有一种情况需要放宽：客户端是 Windows 7 / 精简版系统 / 某些第三方 RDP 客户端，协商 NLA 失败并报"凭据不匹配"。此时在被控端执行：

```powershell
.\scripts\Enable-RdpHost.ps1 -DisableNla
```

放宽之后，任何能连上 3389 的人都能把密码试探过程搬到协议层，所以只在受信任的网络里用。

## 在客户端保存密码

`.rdp` 文件里**不写密码**（`prompt for credentials:i:1`），密码交给 Windows 凭据管理器。命令行方式：

```cmd
:: 保存
cmdkey /generic:TERMSRV/192.168.137.237 /user:Administrator /pass:你的密码

:: 查看
cmdkey /list

:: 删除
cmdkey /delete:TERMSRV/192.168.137.237
```

注意 `TERMSRV/` 前缀必须带，冒号后面跟的地址必须和 `.rdp` 里 `full address` 完全一致（用 IP 就填 IP，用主机名就填主机名，两者不能混用）。

不推荐把密码写进 `.rdp`：文件以明文存放，随手发给别人就等于把机器交出去了。真要"点开就进"，用 `cmdkey` 存在本机凭据管理器里。

## 常见报错对照

| 报错原文 | 实际原因 | 处理 |
| --- | --- | --- |
| 你的凭据不工作 / 登录没有成功 | 密码错、账户名错、账户被锁 | 核对 `net user` 输出，注意本机账户要写成 `机器名\用户名` 或 `.\用户名` |
| 出现身份验证错误，要求的函数不受支持 | CredSSP 加密 Oracle 修正不兼容（老客户端） | 服务端放宽 `Encryption Oracle Remediation`，或升级客户端 |
| 由于安全设置错误，客户端无法连接 | NLA 协商失败 | 服务端 `-DisableNla`，或客户端启用 NLA |
| 账户已被锁定 | 连续输错触发锁定策略 | 等锁定时间结束，或在服务端 `net user <用户名> /active:yes` 解锁 |
| 登录失败：用户账户限制 | 空密码 / 密码过期 / 登录时段限制 | 设密码、`net user <用户名> /logonpasswordchg:yes` |
| 无法连接，因为已达到该计算机的最大连接数 | 客户端版 Windows 只允许一个会话 | 见下节 |

## 一个会话的限制

Windows 客户端版（Pro/Enterprise）**只允许一个交互式会话**：

- 你 RDP 进去，本地那个人会被踢到锁屏；
- 反过来，本地有人登录，你的 RDP 会被断开；
- 这是许可限制，不是配置问题，**改注册表解决不了**。

`.rdp` 里的 `administrative session:i:1` 等价于 `mstsc /admin`，连接的是**控制台会话**，会直接接管本地正在用的那个桌面，对方屏幕立刻锁掉。日常办公填 `0`：

```text
administrative session:i:0
```

想多人同时登录要装 RDPWrap 之类的补丁，它靠替换系统 DLL 绕过并发限制：会被杀毒软件报毒、每次系统更新后可能失效、也不符合许可条款。本项目的立场是**不推荐**，需要多人同时用时考虑虚拟机或 Windows Server。

查看当前会话：

```cmd
query user
qwinsta
```

断开而不是注销，能让程序继续在后台跑（`tscon` 可以把会话转回控制台）；注销会结束所有进程。
