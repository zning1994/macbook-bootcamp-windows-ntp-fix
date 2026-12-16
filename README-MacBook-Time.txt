MacBook Intel / Boot Camp Windows 校时恢复工具
版本：2026-12-16，支持 Windows PowerShell 5.1 / Windows 10、11

使用步骤
1. 解压 ZIP，将文件夹放在 Windows 桌面，保持 .ps1 与 .cmd 文件在同一目录。
2. 确保电脑已联网。双击 Run-MacBook-Time-Fix.cmd，按 UAC 提示允许管理员权限。
3. 弹出的 PowerShell 窗口会输出 NTP 查询、各服务器差异、RTC 时间修正和 W32Time 状态。
4. 显示 SUCCESS 表示已确认系统时间精度及 Windows NTP 同步。回车关闭窗口。

开机自动恢复（可选）
- 双击 Install-AutoStart.cmd，同意管理员权限。
- 脚本会复制到 C:\ProgramData\MacBookTimeFix\Fix-MacBook-Windows-Time.ps1，
  并创建名为 MacBookTimeFix-AtStartup 的 Windows 计划任务。
- 每次 Windows 启动时以 SYSTEM 权限执行，在网络尚未准备好时会尝试重试。
- 不需要保存 Windows 登录密码；无需每次点击 UAC。
- 如不想自动执行，双击 Remove-AutoStart.cmd，仅移除计划任务。
  已设置的 NTP 源和日志不会被删除。

NTP 服务器（均为公网地址）
- Cloudflare：time.cloudflare.com
- Google：time.google.com
- 阿里云：ntp.aliyun.com、ntp1.aliyun.com
- 腾讯云：ntp.tencent.com、ntp1.tencent.com

修复原则
- 通过 UDP/123 逐个请求以上服务器，校验 NTP 响应与 Originate 字段。
- 对不同运营商的响应进行交叉核对；至少两个运营商的时间相差不超过 2 秒，
  才允许脚本直接校正本机系统时间。
- 本机偏移达到 120 秒时先执行 Set-Date，再使用 w32tm 正常同步。
- 保留 W32Time 触发器和 Windows 默认最大校时范围，不永久放宽安全限制。
- 为 W32Time 配置全部六个 NTP 端点；失败时在状态和日志中体现。
- 不修改 macOS、不修改 RTC/Boot Camp 注册表、也不修复电池硬件。

故障诊断
日志位置：C:\ProgramData\MacBookTimeFix\MacBookTimeFix.log
确认计划任务：任务计划程序 (Task Scheduler) -> MacBookTimeFix-AtStartup
Windows 手动检查：
  Get-Service w32time
  w32tm /query /source
  w32tm /query /status
  w32tm /query /peers
若网络无法连接至少两个不同供应商的 NTP（UDP/123），脚本不会直接跳变系统时间。
建议换网络或使用手机热点后再运行。

说明
公开 NTP 基于未认证 UDP，无法提供密码学级别的可信授时。本工具适合个人电脑
因电池耗尽造成 RTC 时间大幅回退的恢复，不适合金融交易时钟或企业域控环境。
在正常处理系统时间敏感任务时不要突然校时。脚本无法替代更换失效电池或检修 RTC。
此版本未在用户的 Windows / Boot Camp 机器上直接执行，首次使用请核对执行日志。
