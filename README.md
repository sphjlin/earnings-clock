# Earnings Clock

[English](#english) · [简体中文](#简体中文)

## English

A small Windows widget for today’s estimated gross earnings, hours left in your workweek, and estimated take-home pay accrued this pay period. **Nano** is the default on new installs. **Compact** stacks the same three metrics. Use **⋯** to switch layouts, toggle **Always on top**, or open **Edit hours**. Drag a blank area to move the widget.

### Get started

1. Open the distribution folder (`dist` in the source checkout). Keep its three files together and double-click **Open Earnings Clock.cmd** on Windows with Windows PowerShell 5.1. The launcher uses process-scoped `-ExecutionPolicy Bypass` and leaves system settings in place. Use an employer-approved launch method on a managed computer.
2. Open **⋯ → Edit hours** and enter today’s clock-in, such as **8:50 AM**. Enter unpaid break minutes if needed. Set your hourly rate and estimated deductions (**20%** by default) under **Advanced**.
3. Copy your workweek and pay-period totals from your timesheet **before adding today**. Enter them as hours and minutes, such as **23:30**. Each total replaces the earlier total for its date range through yesterday. Today’s time is counted separately.
4. An asterisk means earlier hours may need updating. Open **Edit hours** to see the recorded amount and enter the latest total. Leave a blank total blank to keep the saved amount. If you forget to end a shift, the estimate can grow until midnight. The unfinished time stays out of subsequent days’ totals until covered by a timesheet update.

The weekly bar fills at 40 hours by default. Crossing the goal shows emerald for about five seconds and can play one brief celebration per week. Additional hours appear immediately, with a champagne tint after the emerald hold. They are estimated at the regular rate. In both modes, **Pay period · Est. net** shows accrued estimated take-home pay for the current 14-day period. Change the weekly goal, start day, pay-period anchor, pinning, or confetti under **Settings → Advanced**. The default workweek starts Monday and the default pay-period anchor is November 8, 2026.

Earnings Clock applies a flat deduction percentage to estimate accrued take-home pay. Verify official hours and wages in your employer’s system. Cross-midnight work requires a timesheet update.

### Local data and verification

Settings and history stay in `%LOCALAPPDATA%\EarningsClock\settings.xml`. The first migration from the original format creates `settings.xml.legacy-v1.bak`. Close the widget before copying or restoring the XML. The redesign retains historical records and saved preferences. A saved Expanded mode opens as Compact.

In an approved Windows PowerShell 5.1 session, run `.\EarningsClock.ps1 -SmokeTest` from the distribution folder to check the WPF layout, editor, and metrics with in-memory data. The source checkout also includes `Test-EarningsClock.ps1` for calculation and storage checks.

## 简体中文

一款小巧的 Windows 桌面工具，显示今日预估税前收入、本周剩余工时，以及本工资周期已累计的预估到手收入。新安装默认使用 **Nano（极简）** 模式，**Compact（紧凑）** 模式将相同的三项指标纵向排列。通过 **⋯** 切换模式、设置 **Always on top（窗口置顶）** 或打开 **Edit hours（编辑工时）**。拖动空白区域可移动窗口。

### 开始使用

1. 打开发布文件夹（源码中的 `dist`），将其中三个文件放在一起，在安装了 Windows PowerShell 5.1 的 Windows 上双击 **Open Earnings Clock.cmd**。启动器使用仅对当前进程生效的 `-ExecutionPolicy Bypass` 参数，系统设置保持不变。在受管理的电脑上请使用雇主批准的启动方式。
2. 打开 **⋯ → Edit hours（编辑工时）**，填写今天的上班时间（如 **8:50 AM**）。如有需要，填写无薪休息分钟数。在 **Advanced（高级）** 中设置时薪和预估扣除比例（默认 **20%**）。
3. 从工时表抄录**不含今天**的本周和本工资周期工时，使用 **23:30** 这样的小时与分钟格式。新总工时会替换对应日期范围截至昨天的旧总工时。今日工时单独计入。
4. 看到星号时，较早的工时可能需要更新。打开 **Edit hours** 查看已记录的时长并输入最新总工时。空白字段保持为空即可保留已保存值。如果忘记结束工作，当天估算可能持续到午夜。未结束的时长不会计入之后的总量，直到用工时表更新累计工时。

周进度条默认在达到 40 小时时填满。首次达到或超过目标时，界面会保持翠绿色约五秒，每周可播放一次简短的庆祝动画。额外工时会立即显示，翠绿色保留结束后切换为香槟色，收入按普通时薪估算。两种模式下的 **Pay period · Est. net** 均显示当前 14 天工资周期已累计的预估到手收入。可在 **Settings → Advanced（设置 → 高级）** 调整周目标、工作周起始日、工资周期锚点、置顶和庆祝动画。默认工作周从周一开始，工资周期锚点为 2026 年 11 月 8 日。

工具用固定扣除比例估算累计到手收入。正式工时和工资请以雇主系统为准。跨午夜的工时需要根据工时表更新。

### 本地数据与验证

设置和历史记录保存在 `%LOCALAPPDATA%\EarningsClock\settings.xml`。首次从原始格式迁移时会生成 `settings.xml.legacy-v1.bak`。复制或恢复 XML 文件前请关闭工具。此次改版保留历史记录和已保存的偏好，原先保存的展开模式会以紧凑模式打开。

在获准使用的 Windows PowerShell 5.1 会话中，从发布文件夹运行 `.\EarningsClock.ps1 -SmokeTest`，可用内存中的测试数据检查 WPF 布局、编辑窗口和指标。源码还提供 `Test-EarningsClock.ps1`，用于检查计算与保存。
