# MacBook Boot Camp Windows NTP Time Fix

[简体中文](#中文说明) | [English](#english)

Windows 10/11 time-repair toolkit for Intel-based MacBooks running Boot Camp, especially after a depleted battery or prolonged power loss causes the RTC/Windows clock to reset.

**What it does:** Queries independent public NTP providers, requires agreement across at least two providers before making a *large* clock correction, starts/configures Windows Time (`W32Time`), checks synchronization, and optionally installs an automatic repair task at Windows startup.

**Important:** This is a community script, **not an Apple or Microsoft product**. It has **not been tested on the user's Boot Camp machine by the authoring environment**. Review the script before running it as Administrator or installing it as a SYSTEM startup task.

## 中文说明

### 快速开始

1. 点击本仓库 **Code → Download ZIP** 并解压；或者直接下载仓库内的 [`MacBook-Windows-NTP-Fix.zip`](./MacBook-Windows-NTP-Fix.zip)，再解压一次。
2. 让 MacBook 连接互联网。将 `Fix-MacBook-Windows-Time.ps1` 与对应的 `.cmd` 文件保持在同一目录。
3. 双击 **`Run-MacBook-Time-Fix.cmd`**，根据 UAC 提示授权管理员权限。
4. 查看输出与本地日志：`C:\ProgramData\MacBookTimeFix\MacBookTimeFix.log`。仅当同步和独立验证成功时才报告 `SUCCESS`。
5. 若需要开机自动修复，双击 **`Install-AutoStart.cmd`**；如需取消，运行 **`Remove-AutoStart.cmd`**。

### NTP 提供商

| 提供商 | 服务器 |
| --- | --- |
| Cloudflare | `time.cloudflare.com` |
| Google | `time.google.com` |
| 阿里云 | `ntp.aliyun.com`, `ntp1.aliyun.com` |
| 腾讯云 | `ntp.tencent.com`, `ntp1.tencent.com` |

脚本使用 UDP/123 查询时间。至少两个**不同提供商**的结果偏差在两秒以内，才允许脚本在系统时钟偏差达到 120 秒时执行 `Set-Date`。之后配置 `W32Time` 使用上述服务器，并尝试正常同步。

**安全注意：** 公开 NTP 服务通常不提供密码学认证，跨运营商交叉验证只能降低错误响应风险，不能保证抵御强主动攻击。若系统正在进行交易、签名、证书验证等时间敏感操作，突然校时可能产生影响。系统计划任务以 SYSTEM 权限运行，必须确保安装目录 `C:\ProgramData\MacBookTimeFix` 的脚本文件不能被非管理员用户修改。该工具不能修理老化电池、RTC 或主板故障。

**不适用：** 已加入企业域的 Windows、企业统一管理的时间服务，或要求高保证时间源的金融交易基础设施。脚本会拒绝修改已加入 AD 域机器上的时间策略。

## English

### Usage

1. Download the repository via **Code → Download ZIP**, or download the original packaged [`MacBook-Windows-NTP-Fix.zip`](./MacBook-Windows-NTP-Fix.zip) inside this repository.
2. Extract the archive, connect to the internet, and keep the `.ps1` and `.cmd` files together.
3. Double-click **`Run-MacBook-Time-Fix.cmd`** and approve the UAC prompt.
4. Check output and log file: `C:\ProgramData\MacBookTimeFix\MacBookTimeFix.log`.
5. To enable automatic repair at startup, run **`Install-AutoStart.cmd`**. To undo that scheduled task, run **`Remove-AutoStart.cmd`**.

### Scope and warnings

- Windows PowerShell 5.1, Windows 10/11, Intel MacBook using Boot Camp; personal non-domain-joined PCs only.
- Public NTP sources: Cloudflare, Google, Alibaba Cloud, Tencent Cloud (six hosts total).
- Checks agreement between at least two independent operators before direct clock adjustment; allows W32Time to handle smaller offsets.
- Does not disable service triggers, relax W32Time maximum phase corrections, or modify Mac firmware / RTC registry settings.
- Optional startup task runs with elevated SYSTEM privileges. Restrict write access to its installed script and directory.
- Unauthenticated NTP traffic can be spoofed or intercepted; operator consensus is **not** equivalent to cryptographic time authentication.
- Requires outbound UDP port 123. Some networks/firewalls block NTP.
- No guarantee it fixes a failing battery/RTC. It is not intended for production financial or enterprise timekeeping.

## Files

| File | Purpose |
| --- | --- |
| `Fix-MacBook-Windows-Time.ps1` | Main PowerShell repair and installer script |
| `Run-MacBook-Time-Fix.cmd` | Manual repair launcher |
| `Install-AutoStart.cmd` | Installs startup task (SYSTEM) |
| `Remove-AutoStart.cmd` | Removes startup task |
| `README-MacBook-Time.txt` | Original Chinese quick-start instructions |
| `MacBook-Windows-NTP-Fix.zip` | Original standalone downloadable toolkit |

## License

MIT — see [LICENSE](./LICENSE).