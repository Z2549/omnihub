import AppKit
import Foundation

/// `OmniFive --selftest`：验证全部模块都能被宿主拉起，且关闭后模块包下所有进程彻底消失、内存归零。
@MainActor
enum SelfTest {
    nonisolated(unsafe) static var isRunning = false

    static func run() -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        print("=== OmniFive selftest ===")
        let suite = UserDefaults(suiteName: "com.zjy.omnifive.selftest") ?? .standard
        let manager = ModuleManager(defaults: suite, persistsState: false)
        print("host=\(format(SystemMetrics.hostFootprintBytes())) modules=\(manager.modules.count)")

        var failures: [String] = []

        let logic = MouseScrollReverseController.runLogicSelfTest()
        print("-- scroll logic selftest: \(logic.passed ? "OK" : "FAIL") · \(logic.detail)")
        if !logic.passed {
            failures.append("鼠标反滚逻辑自测失败：\(logic.detail)")
        }

        let liveLogic = LiveActivityHiderController.runLogicSelfTest()
        print("-- live activity logic selftest: \(liveLogic.passed ? "OK" : "FAIL") · \(liveLogic.detail)")
        if !liveLogic.passed {
            failures.append("胶囊隐藏逻辑自测失败：\(liveLogic.detail)")
        }

        for module in manager.modules where module.enabled {
            manager.setEnabled(false, for: module)
        }
        pump(1.0)

        for module in manager.modules {
            guard module.isAvailable else {
                failures.append("\(module.id) 模块未安装")
                continue
            }
            print("-- start \(module.id) [\(module.alias)]")
            let before = Date()
            manager.setEnabled(true, for: module)

            let startDeadline = Date().addingTimeInterval(15)
            while Date() < startDeadline && !module.state.isRunning {
                if case .failed = module.state { break }
                if case .needsPermission = module.state { break }
                pump(0.1)
            }
            // 给辅助进程（媒体适配器 / Electron Helper）留出启动时间
            pump(1.6)
            manager.refreshStats()

            if case .needsPermission = module.state {
                if module.id == "mousereverse", MouseScrollReverseController.shared.currentState == .needsPermission {
                    print("   OK waiting for Accessibility permission, event tap=off, extra process=0, extra memory=0, elapsed=\(String(format: "%.1fs", Date().timeIntervalSince(before)))")
                    continue
                }
                failures.append("\(module.id) 意外等待权限")
                print("   FAIL state=\(module.stateText)")
                continue
            }

            if case .needsFullDiskAccess = module.state {
                let controller = LiveActivityHiderController.shared
                if module.id == "liveactivity", controller.isWaitingForFullDiskAccess, !controller.isRunning {
                    print("   OK waiting for Full Disk Access permission, watchers=off, extra process=0, extra memory=0, elapsed=\(String(format: "%.1fs", Date().timeIntervalSince(before)))")
                    continue
                }
                failures.append("\(module.id) 意外等待完全磁盘访问权限")
                print("   FAIL state=\(module.stateText)")
                continue
            }

            if !module.state.isRunning {
                failures.append("\(module.id) 启动失败: \(module.stateText)")
                print("   FAIL state=\(module.stateText)")
                continue
            }

            let elapsed = String(format: "%.1fs", Date().timeIntervalSince(before))
            if module.isBuiltIn {
                switch module.id {
                case "termhotkey":
                    if !TerminalHotkeyController.shared.isEnabled {
                        failures.append("termhotkey 未成功注册热键")
                    }
                    print("   OK builtin hotkey registered, extra process=0, extra memory=0, elapsed=\(elapsed)")
                case "mousereverse":
                    let controller = MouseScrollReverseController.shared
                    if !controller.isActive {
                        failures.append("mousereverse 未创建事件监听")
                    }
                    print("   OK builtin scroll tap active (\(controller.diagnosticDescription)), extra process=0, extra memory=0, elapsed=\(elapsed)")
                case "liveactivity":
                    let controller = LiveActivityHiderController.shared
                    if !controller.isRunning {
                        failures.append("liveactivity 未进入运行态")
                    }
                    if controller.lastRemainingVisibleCount != 0 {
                        failures.append("liveactivity 仍有 \(controller.lastRemainingVisibleCount) 个客户端未隐藏")
                    }
                    print("   OK builtin live activity hider active (\(controller.diagnosticDescription)), extra process=0, extra memory=0, elapsed=\(elapsed)")
                default:
                    failures.append("未知内嵌模块 \(module.id)")
                }
            } else {
                let stats = module.bundleURL.map { ProcessLauncher.processStats(forBundleURL: $0) } ?? (0, 0)
                print("   OK pid=\(module.pid) members=\(stats.count) footprint=\(format(stats.bytes)) elapsed=\(elapsed)")
                if stats.count < 1 { failures.append("\(module.id) 进程数为 0") }
                if stats.bytes == 0 { failures.append("\(module.id) 内存读取为 0") }
            }
        }

        for module in manager.modules {
            let bundlePath = module.bundleURL?.path ?? ""
            print("-- stop \(module.id)")
            manager.setEnabled(false, for: module)
            let deadline = Date().addingTimeInterval(8.0)
            while Date() < deadline && (module.state.isStopping || module.state.isRunning || module.state.isStarting) {
                pump(0.1)
            }
            // 等待宿主按包路径的延后兜底清理（+1.2s）完成
            pump(2.2)
            manager.refreshStats()

            if module.isBuiltIn {
                switch module.id {
                case "termhotkey":
                    if TerminalHotkeyController.shared.isEnabled {
                        failures.append("termhotkey 关闭后热键仍注册")
                    }
                    print("   OK hotkey unregistered state=\(module.stateText) memory=\(module.memoryText)")
                case "mousereverse":
                    let controller = MouseScrollReverseController.shared
                    if !controller.isFullyStopped {
                        failures.append("mousereverse 关闭后仍有事件监听/线程/定时器")
                    }
                    print("   OK scroll tap removed state=\(module.stateText) memory=\(module.memoryText) diag=\(controller.diagnosticDescription)")
                case "liveactivity":
                    let controller = LiveActivityHiderController.shared
                    if !controller.isFullyStopped {
                        failures.append("liveactivity 关闭后仍残留句柄/通知/定时器/观察者/任务")
                    }
                    if controller.lastRemainingHiddenCount != 0 {
                        failures.append("liveactivity 关闭后仍有 \(controller.lastRemainingHiddenCount) 个客户端被隐藏")
                    }
                    print("   OK live activity restored and watchers removed state=\(module.stateText) memory=\(module.memoryText) diag=\(controller.diagnosticDescription)")
                default:
                    failures.append("未知内嵌模块 \(module.id)")
                }
                continue
            }

            let bundleURL = module.bundleURL ?? URL(fileURLWithPath: bundlePath)
            let leftovers = ProcessLauncher.processes(forBundleURL: bundleURL)
            let statsAfter = ProcessLauncher.processStats(forBundleURL: bundleURL)
            print("   state=\(module.stateText) leftovers=\(leftovers.count) footprintAfter=\(format(statsAfter.bytes))")
            if !leftovers.isEmpty {
                failures.append("\(module.id) 关闭后仍有残留进程: \(leftovers)")
            }
            if statsAfter.bytes != 0 {
                failures.append("\(module.id) 关闭后仍有内存占用: \(format(statsAfter.bytes))")
            }
            if module.memoryBytes != 0 {
                failures.append("\(module.id) 关闭后模块内存未归零")
            }
        }

        manager.refreshStats()
        let host = SystemMetrics.hostFootprintBytes()
        print("-- idle: running=\(manager.runningCount) moduleBytes=\(manager.totalModuleBytes) host=\(format(host))")
        if manager.runningCount != 0 { failures.append("仍有 \(manager.runningCount) 个模块处于运行态") }
        if manager.totalModuleBytes != 0 { failures.append("模块内存合计不为 0") }

        if failures.isEmpty {
            print("SELFTEST PASSED")
            return 0
        } else {
            print("SELFTEST FAILED")
            for failure in failures { print("  - \(failure)") }
            return 1
        }
    }

    private static func format(_ bytes: UInt64) -> String {
        SystemMetrics.formatBytes(bytes)
    }

    private static func pump(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        }
    }
}