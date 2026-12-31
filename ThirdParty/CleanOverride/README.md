# CleanOverride（胶囊隐藏模块来源）

- 上游项目：<https://github.com/getguruhat/CleanOverride>
- 版本：v0.2.0
- 对应提交：`452772b663a7034c252109b876d757ae23f835e0`
- 许可：MIT License，Copyright (c) 2026 GuruHat contributors，全文见同目录 `LICENSE`
- 上游源码副本：`upstream/main.mm`（SHA-256 `73b910d818a2d7a77b7ec0fbcb4dc62ff59901c87bbfae6e6f638b0479825c42`）

## OmniFive 使用了什么

OmniFive 的「胶囊隐藏」内嵌模块移植了 CleanOverride 中 **Stage 1：Auto-Hide Watchers**（自动隐藏 macOS 27.3+「系统与 App 保护覆盖」蓝色胶囊 Live Activity 指示器）与 **Stage 2：MenuBarClientCore Restriction**（隐藏隐藏 Live Activity 后残留的保护覆盖菜单栏备用小图标）的逻辑：

1. 用 `dlopen` 加载 `/usr/lib/libAccessibility.dylib`，调用私有接口
   `_AXAPIUsageLiveActivityHiddenForClient` 与 `_AXAPIUsageSetLiveActivityHiddenForClient`。
2. 从 `com.apple.universalaccess` 的 `DisplayInUseState`（AXVisualSupportAgent 写入的 plist）
   与 `APIUsageLiveActivityHiddenClients` 中识别持有保护覆盖权限的客户端。
3. 通过 Darwin 通知 `com.apple.coregraphics.eventTapAdded`、App 启动 / 退出 / 唤醒通知以及
   10 秒一次的低频轮询触发扫描，自动隐藏新出现的客户端 Live Activity，同时隐藏宿主自身。
4. 加载 `/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore`，
   用 `MBAssessmentModeConfiguration` 与 `MBAssessmentModeAssertion` 把所有运行中 App 放入
   允许列表，唯独排除 `com.apple.accessibility.AXVisualSupportAgent`，从而一并隐藏其菜单栏备用图标；
   App 启动 / 退出 / 唤醒时更新断言，关闭模块时 `invalidate` 断言恢复图标。

## 没有使用的部分

- 点击时钟仍打开通知中心的穿透逻辑。
- `--now-playing` 菜单栏播放图标代理。
- LaunchAgent 守护进程、CLI 命令与设置窗口。

## 改写说明

OmniFive 中的实现位于 `Sources/OmniFive/LiveActivityHider.swift`：

- 将 Objective-C++ 后台守护进程改写为 Swift 原生内嵌控制器，随 OmniFive 开关启停。
- 开启时扫描并隐藏受管 Live Activity，同时创建菜单栏断言隐藏残留小图标；关闭时释放断言、
  取消通知 token、定时器、通知中心观察者与挂起任务，把受管客户端恢复为可见，
  并 `dlclose` 私有库句柄，不保留线程或常驻资源。
- 增加纯逻辑解析自测和关闭态残留检查，接入 `OmniFive --selftest`。

许可兼容：MIT 与 OmniFive 整体的 GPL-3.0-or-later 兼容。
