# Earnings Clock

[English](#english) · [简体中文](#简体中文)

## English

Earnings Clock is a small Windows desktop widget for hourly workers. Keep it on screen while you work to see your estimated gross earnings for today and your current two-week pay period.

### Get started

1. Download and extract this repository. Keep both launcher files together.
2. Double-click **Open Earnings Clock.cmd**. It opens **EarningsClock.ps1** with Windows PowerShell and WPF.
3. Click the pencil beside a setting, then click **Save**. Set your hourly rate and today's clock-in time (such as **8:50 AM**). Use **Hours already worked** to enter your total hours from earlier days in this pay period, such as **58:48** for 58 hours and 48 minutes.
4. Click **Float** for a small, borderless, always-on-top widget. Drag the **Earnings** title to move it. Click **Expand** to get back to the controls.
5. At the end of work, expand the widget and click **Stop today**. For a break, use the same button, then click **Resume** when you get back. The clock excludes paused time. If you stopped by accident, click **Undo stop** to count that time. On your next workday, enter your new clock-in time and click **Save**. At midnight, today's clock-in and manually entered hours reset. Enter your earlier pay-period hours again each workday. Your rate carries over.

The default two-week schedule starts on November 8, 2026. To change it, click the pencil beside **Pay period** and enter the first day of any pay period in your schedule as **YYYY-MM-DD**.

The clock estimates gross pay from one clock-in per calendar day. It doesn't account for overtime, taxes, deductions, or overnight shifts. Closing the widget keeps today's clock-in active. The pay-period estimate adds today's gross to your manually entered hours at your current rate. Settings and shift history are stored locally in '%LOCALAPPDATA%\EarningsClock\settings.xml'.

## 简体中文

Earnings Clock 是一个适合按小时计薪的 Windows 桌面小工具。工作时可以把它放在桌面上，随时查看今天和当前双周工资周期的预估税前收入。

### 使用方法

1. 下载并解压本项目，把脚本和启动文件放在同一个文件夹里。
2. 双击 **Open Earnings Clock.cmd**。它会通过 Windows PowerShell 和 WPF 运行 **EarningsClock.ps1**。
3. 点击设置旁的铅笔图标，修改后点 **Save** 保存。设置时薪和今天的上班时间（例如 **8:50 AM**）。在 **Hours already worked** 中填写本工资周期内尚未计入工具的工时，例如 **58:48** 表示 58 小时 48 分钟。
4. 点 **Float** 切换到小巧的无边框置顶模式。拖动 **Earnings** 标题可以移动小工具，点 **Expand** 可返回设置。
5. 下班后展开小工具，点 **Stop today** 停止计时。休息时也可以点同一个按钮，回来后点 **Resume** 继续。暂停期间不计入工时。如果误点了停止，点 **Undo stop** 撤销并补计这段时间。下一个工作日，输入新的上班时间并点 **Save**。时薪会保留，每个新的 14 天周期会单独累计。

默认双周工资周期从 2026 年 11 月 8 日开始。需要更改时，点 **Pay period** 旁的铅笔图标，按 **YYYY-MM-DD** 格式输入你的任一工资周期的第一天。

工具按每天一次上班打卡估算税前收入，未计入加班、税费和扣款，也不支持跨夜班次。关闭窗口后，当天的班次仍会计时。如果忘记停止计时，过了午夜后，该班次暂不计入工资周期总额。点击 **Add missing stop time** 补填实际下班时间后，该班次就会计入总额。设置和班次记录保存在本机的 '%LOCALAPPDATA%\EarningsClock\settings.xml'。