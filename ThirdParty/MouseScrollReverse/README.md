# MouseScrollReverse（鼠标反滚）来源说明

OmniFive 宿主的「鼠标反滚」内嵌模块（`Sources/OmniFive/MouseScrollReverser.swift`）移植并精简自以下开源项目：

- 项目：**pangzi499/minimal-scroll-reverser-cli**
- 仓库：<https://github.com/pangzi499/minimal-scroll-reverser-cli>
- 提交：`127c5d78ea023df35525942b3f4ec8ffc02840b3`（2026-06-23）
- 上游文件：`mouse-scroll-cli.m`（原文保存在 `upstream/mouse-scroll-cli.m`，SHA-256 `62070c1fac61f3f97eb05f52ff294716f797d6122fbe4ed0379bc9490838e292`）
- 许可：Apache License 2.0，全文见同目录 `LICENSE`

上游项目派生自 **Scroll Reverser**：

- 项目：<https://github.com/pilotmoon/Scroll-Reverser> / <https://pilotmoon.com/scrollreverser/>
- Copyright 2011 Nicholas Moore
- 许可：Apache License 2.0

## OmniFive 中的改动

- 从独立命令行前台工具改写为宿主内的 `MouseScrollReverseController`，由控制中心卡片独立开关；
- 事件 tap 运行在专属 `CFRunLoop` 线程，关闭时停止 RunLoop、失效并释放 tap，不保留线程或定时器；
- 缺少辅助功能权限时进入等待状态并低频轮询，授权后自动启用，控制中心提供「去授权…」按钮；
- 手势事件监听不可用时，退化为「非连续滚轮 = 鼠标、连续滚动 = 触控板」，避免把触控板滚动误反转；
- 惯性滚动阶段始终放行；增加纯逻辑自测，由 `OmniFive --selftest` 调用。

## 许可兼容性

Apache-2.0 与 GPL-3.0 兼容，OmniFive 整体仍以 GPL-3.0-or-later 发布；本目录保留上游许可证与源码副本，宿主源文件头部保留版权与修改说明。
