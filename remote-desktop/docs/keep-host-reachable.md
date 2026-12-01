# 让被控端保持在线

远程桌面最常见的"故障"其实不是故障：**机器睡了**。表现和"RDP 没开"一模一样——连不上、ping 不通、端口无响应——但只要有人碰一下键盘，立刻恢复。

这篇文章讲清楚症状特征、五类根因，以及怎么一次性关掉它们。

## 症状特征

命中以下任意两条，基本可以确定是电源/网卡问题，而不是 RDP 配置问题：

- 刚开机时能连，放一段时间就连不上；
- 每天早上第一次连不上，去按一下电源键就好了；
- 有人的时候能连，没人（下班、午休）的时候连不上；
- 笔记本**合上盖子**后必然连不上；
- `ping` 全超时，但机器屏幕一亮就立刻恢复；
- 事件日志里有睡眠（`Kernel-Power` 42）记录。

对照 [troubleshooting-connect.md](troubleshooting-connect.md)：如果被控端 `netstat` 显示 3389 在监听、防火墙规则是 Enabled、账户密码也设了，那 99% 就是这篇的问题。

## 五类根因

| 根因 | 现场 | 关掉它的开关 |
| --- | --- | --- |
| 系统睡眠 / 休眠 | 闲置 15–30 分钟后掉线 | `powercfg /change standby-timeout-ac 0` |
| 合盖动作 | 笔记本合盖即断网 | 电源按钮和盖子 → 合盖时"不采取任何操作" |
| 无线网卡省电 | 掉线但系统醒着，事件日志无睡眠记录 | `powercfg` 无线适配器设置 = 最高性能；设备管理器取消"允许计算机关闭此设备" |
| 快速启动 / 休眠文件 | 关机再开看似重启，实际是恢复休眠镜像，网络栈状态异常 | `powercfg /h off` |
| Wi-Fi 漫游 / 信号弱 | 时通时断，RTT 抖动大 | 换 5 GHz、拉近距离、改有线 |

## 一次性关掉：脚本

在**被控端**以管理员身份执行：

```powershell
.\scripts\Enable-RdpHost.ps1 -KeepAwake
```

`-KeepAwake` 会做这些事：

1. 交流电下永不休眠、永不待机（`standby-timeout-ac 0`、`hibernate-timeout-ac 0`）
2. 合盖不采取任何操作
3. 无线适配器电源模式设为最高性能
4. 关闭无线网卡的"允许计算机关闭此设备以节约电源"（`PnPCapabilities = 24`）

显示器可以照常休眠（`monitor-timeout-ac 30`），**显示器休眠不影响网络**，只影响你 RDP 进去看到的第一帧。

## 手工命令

```powershell
# 交流电下永不休眠 / 待机
powercfg /change standby-timeout-ac 0
powercfg /change hibernate-timeout-ac 0

# 合盖不动作（AC）
powercfg /setacvalueindex SCHEME_CURRENT 4f971e89-eebd-4455-a8de-9e59040e7347 `
    5ca83367-6e45-459f-a27b-476b1d01c936 0

# 无线适配器：最高性能（AC）
powercfg /setacvalueindex SCHEME_CURRENT 19cbb8fa-5279-450e-9fac-8a3d5fedd0c1 `
    12bbebe6-58d6-4636-95bb-3217ef867c1a 0

powercfg /setactive SCHEME_CURRENT
```

用电池时是否也这么做，看场景：实验室固定工位可以连电池策略一起改（把 `setacvalueindex` 换成 `setdcvalueindex`）；笔记本随身携带就别改电池策略，插电时才保持在线即可。

## 验证有没有真的睡过

```powershell
# 这台机器支持哪些睡眠状态
powercfg /a

# 上次是什么把机器唤醒的
powercfg /lastwake

# 最近一次睡眠/唤醒记录
Get-WinEvent -LogName System -MaxEvents 300 |
    Where-Object { $_.Id -in 42, 107 } |
    Select-Object TimeCreated, Id, Message -First 10
```

`powercfg /sleepstudy` 会生成一份 HTML 报告（需要管理员），里面能直接看到睡眠时段——排查"到底几点睡的"最有效。

`powercfg /a` 如果显示"待机(S0 低电量空闲)"，说明这台机器支持现代待机，即便屏幕黑着也可能已经断网，这类机型尤其需要关掉网卡省电。

## 台式机 / 服务器

- BIOS 里关掉 ErP / EuP（这类省电项会切断网卡供电）；
- 优先有线：千兆网线比热点稳一个数量级，也不受漫游影响；
- 如果必须无人值守长期在线，考虑用 Tailscale + 路由器端口转发做兜底入口，别只依赖同网段。

## 唤醒后地址会不会变

会。DHCP 租约到期或重新连接后，热点/路由器可能给一个新地址。两个办法：

1. `.rdp` 里填主机名 `<计算机名>.mshome.net`（ICS 热点场景），地址变了也能连；
2. 用 Tailscale 的 `100.x.x.x`，地址永久不变。

两种写法都要注意："名字能解析"不等于"机器在线"，旧租约会在主机离线后继续存在一段时间。详见 [hotspot-and-multimon.md](hotspot-and-multimon.md)。
