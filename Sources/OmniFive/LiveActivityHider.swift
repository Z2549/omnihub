// LiveActivityHider.swift
//
// OmniFive 原生内嵌模块：自动隐藏 macOS 27.3+「系统与 App 保护覆盖」的
// 蓝色胶囊 Live Activity 指示器（仅隐藏提示，不改变任何 App 的实际权限）。
//
// 移植自开源项目 CleanOverride 的 Stage 1（Auto-Hide Watchers）：
//   项目：getguruhat/CleanOverride
//   地址：https://github.com/getguruhat/CleanOverride
//   提交：452772b663a7034c252109b876d757ae23f835e0（v0.2.0）
//   许可：MIT License（Copyright (c) 2026 GuruHat contributors）
//   许可证全文：ThirdParty/CleanOverride/LICENSE
//
// 上游实现：src/main.mm（Objective-C++）。本文件只移植「自动隐藏蓝色胶囊
// Live Activity」相关逻辑，不包含菜单栏备用图标隐藏、时钟点击穿透与
// 「正在播放」代理。
//
// 本文件改动：
//   - 从 CleanOverride 后台守护进程改为可由 OmniFive 独立开关的内嵌控制器；
//   - 关闭时取消通知、定时器、观察者与挂起任务，恢复受管 Live Activity 可见状态，
//     并卸载私有库句柄，不保留线程或常驻资源；
//   - 提供纯逻辑解析自测，供 `OmniFive --selftest` 校验。

import AppKit
import Foundation
import Darwin

// libnotify 的 Darwin 通知接口未在 Swift 的 Darwin 模块中导出，直接按 C ABI 声明。
@_silgen_name("notify_register_dispatch")
private func omni_notify_register_dispatch(
    _ name: UnsafePointer<CChar>,
    _ outToken: UnsafeMutablePointer<Int32>,
    _ queue: DispatchQueue,
    _ handler: @escaping @convention(block) (Int32) -> Void
) -> UInt32

@_silgen_name("notify_cancel")
@discardableResult
private func omni_notify_cancel(_ token: Int32) -> UInt32

final class LiveActivityHiderController {
    static let shared = LiveActivityHiderController()

    enum State: Equatable {
        case disabled
        case running
        case needsFullDiskAccess
        case failed(String)
    }

    private typealias GetHiddenFn = @convention(c) (CFString) -> Bool
    private typealias SetHiddenFn = @convention(c) (CFString, Bool) -> Bool

    private static let universalAccessDomain = "com.apple.universalaccess" as CFString
    private static let displayInUseStateKey = "DisplayInUseState" as CFString
    private static let hiddenClientsKey = "APIUsageLiveActivityHiddenClients" as CFString
    private static let accessibilityLibraryPath = "/usr/lib/libAccessibility.dylib"
    private static let getHiddenSymbol = "_AXAPIUsageLiveActivityHiddenForClient"
    private static let setHiddenSymbol = "_AXAPIUsageSetLiveActivityHiddenForClient"

    private(set) var state: State = .disabled
    private(set) var isRunning = false
    private(set) var isWaitingForFullDiskAccess = false
    private var enabledRequested = false

    /// 状态变化回调（主线程调用）。等待完全磁盘访问权限时授权后自动启用并通知宿主。
    var onStateChange: (() -> Void)?

    /// 最近一次扫描识别到的客户端数量（含宿主自身）。
    private(set) var lastDetectedCount = 0
    /// 最近一次扫描新隐藏的客户端数量。
    private(set) var lastHiddenNewCount = 0
    /// 最近一次关闭时恢复为可见的客户端数量。
    private(set) var lastRestoredCount = 0
    /// 最近一次扫描后仍可见的受管客户端数量（正常应为 0）。
    private(set) var lastRemainingVisibleCount = 0
    /// 最近一次关闭恢复后仍隐藏的受管客户端数量（正常应为 0）。
    private(set) var lastRemainingHiddenCount = 0
    private(set) var lastSweepReason = ""

    private var apiHandle: UnsafeMutableRawPointer?
    private var getHidden: GetHiddenFn?
    private var setHidden: SetHiddenFn?

    private var liveSweepTimer: DispatchSourceTimer?
    private var permissionTimer: Timer?
    private var eventTapNotifyToken: Int32 = 0
    private var workspaceObservers: [NSObjectProtocol] = []
    private var pendingSweepItems: [UUID: DispatchWorkItem] = [:]

    private init() {}

    // MARK: - 对外控制

    @discardableResult
    func enable() -> State {
        enabledRequested = true
        stopPermissionTimer()

        if isRunning { return .running }

        // 写入 com.apple.universalaccess 受系统策略保护，宿主需要完全磁盘访问权限，
        // 否则 cfprefsd 会拒绝写入（私有接口在本进程内看似成功，跨进程并不持久）。
        guard Self.hasFullDiskAccess() else {
            isWaitingForFullDiskAccess = true
            state = .needsFullDiskAccess
            startPermissionTimer()
            return state
        }

        isWaitingForFullDiskAccess = false
        startHiding()
        return state
    }

    func disable() {
        enabledRequested = false
        isWaitingForFullDiskAccess = false
        stopPermissionTimer()
        isRunning = false
        tearDownWatchers()

        if let getHidden, let setHidden {
            restoreAllVisible(getHidden: getHidden, setHidden: setHidden)
        } else {
            lastRestoredCount = 0
            lastRemainingHiddenCount = 0
        }

        if let handle = apiHandle {
            dlclose(handle)
        }
        apiHandle = nil
        getHidden = nil
        setHidden = nil
        state = .disabled
    }

    /// 用户点击「去授权…」：打开系统设置的完全磁盘访问权限页面，并开始低频检查授权状态。
    func requestPermission() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
        if enabledRequested {
            startPermissionTimer()
        }
    }

    /// 检查宿主是否拥有「完全磁盘访问权限」（kTCCServiceSystemPolicyAllFiles）。
    static func hasFullDiskAccess() -> Bool {
        let frameworkPath = "/System/Library/PrivateFrameworks/TCC.framework/TCC"
        if let handle = dlopen(frameworkPath, RTLD_LAZY) {
            defer { dlclose(handle) }
            if let symbol = dlsym(handle, "TCCAccessPreflight") {
                typealias PreflightFn = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Int
                let preflight = unsafeBitCast(symbol, to: PreflightFn.self)
                return preflight("kTCCServiceSystemPolicyAllFiles" as CFString, nil) == 0
            }
        }
        // 私有接口不可用时的备用检测：受完全磁盘访问保护的目录能否打开。
        for path in [NSHomeDirectory() + "/Library/Safari", NSHomeDirectory() + "/Library/Messages"] {
            if let directory = opendir(path) {
                closedir(directory)
                return true
            }
        }
        return false
    }

    private func startHiding() {
        isWaitingForFullDiskAccess = false
        guard enabledRequested, !isRunning else { return }

        guard let handle = dlopen(Self.accessibilityLibraryPath, RTLD_LAZY) else {
            state = .failed("无法加载 libAccessibility 动态库")
            onStateChange?()
            return
        }
        guard let getSymbol = dlsym(handle, Self.getHiddenSymbol),
              let setSymbol = dlsym(handle, Self.setHiddenSymbol) else {
            dlclose(handle)
            state = .failed("当前系统不支持 Live Activity 隐藏接口（需 macOS 27.3+）")
            onStateChange?()
            return
        }

        apiHandle = handle
        getHidden = unsafeBitCast(getSymbol, to: GetHiddenFn.self)
        setHidden = unsafeBitCast(setSymbol, to: SetHiddenFn.self)
        isRunning = true
        state = .running
        lastDetectedCount = 0
        lastHiddenNewCount = 0
        lastRestoredCount = 0
        lastRemainingVisibleCount = 0
        lastRemainingHiddenCount = 0
        lastSweepReason = ""

        installWatchers()
        sweep(reason: "startup")
        onStateChange?()
    }

    private func startPermissionTimer() {
        guard permissionTimer == nil else { return }
        let timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.enabledRequested, !self.isRunning else { return }
                if Self.hasFullDiskAccess() {
                    self.stopPermissionTimer()
                    self.startHiding()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    private func stopPermissionTimer() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    var diagnosticDescription: String {
        "fda=\(Self.hasFullDiskAccess()) api=\(apiHandle != nil) running=\(isRunning) timer=\(liveSweepTimer != nil) permTimer=\(permissionTimer != nil) notify=\(eventTapNotifyToken != 0) observers=\(workspaceObservers.count) pending=\(pendingSweepItems.count) detected=\(lastDetectedCount) hiddenNew=\(lastHiddenNewCount) remainingVisible=\(lastRemainingVisibleCount) restored=\(lastRestoredCount) remainingHidden=\(lastRemainingHiddenCount)"
    }

    /// 关闭后不得遗留私有库句柄、通知 token、定时器、权限轮询、通知中心观察者或挂起任务。
    var isFullyStopped: Bool {
        state == .disabled &&
        !isRunning &&
        !isWaitingForFullDiskAccess &&
        apiHandle == nil &&
        getHidden == nil &&
        setHidden == nil &&
        liveSweepTimer == nil &&
        permissionTimer == nil &&
        eventTapNotifyToken == 0 &&
        workspaceObservers.isEmpty &&
        pendingSweepItems.isEmpty
    }

    // MARK: - 监听与扫描

    private func installWatchers() {
        var token: Int32 = 0
        let status = omni_notify_register_dispatch(
            "com.apple.coregraphics.eventTapAdded",
            &token,
            DispatchQueue.main
        ) { [weak self] _ in
            self?.scheduleDebouncedSweep(reason: "eventTapAdded")
        }
        if status == 0 {
            eventTapNotifyToken = token
        }

        // 低频兜底轮询：覆盖不创建事件 tap、只通过 AX API 触发保护覆盖的 App。
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            self?.sweep(reason: "periodic")
        }
        timer.resume()
        liveSweepTimer = timer

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didWakeNotification] {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleDebouncedSweep(reason: "workspace")
            }
            workspaceObservers.append(observer)
        }
    }

    private func tearDownWatchers() {
        for item in pendingSweepItems.values {
            item.cancel()
        }
        pendingSweepItems.removeAll()

        liveSweepTimer?.cancel()
        liveSweepTimer = nil

        if eventTapNotifyToken != 0 {
            omni_notify_cancel(eventTapNotifyToken)
            eventTapNotifyToken = 0
        }

        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private func scheduleDebouncedSweep(reason: String) {
        guard isRunning else { return }
        for item in pendingSweepItems.values {
            item.cancel()
        }
        pendingSweepItems.removeAll()

        for delay in [0.5, 2.0] {
            let id = UUID()
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.isRunning else { return }
                self.sweep(reason: reason)
                self.pendingSweepItems.removeValue(forKey: id)
            }
            pendingSweepItems[id] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    /// 隐藏当前持有保护覆盖权限的客户端以及宿主自身的 Live Activity。
    func sweep(reason: String) {
        guard isRunning, let getHidden, let setHidden else { return }

        var ids = Self.readDetectedClientIDs()
        if let selfID = Bundle.main.bundleIdentifier, !selfID.isEmpty {
            ids.insert(selfID)
        }
        lastDetectedCount = ids.count
        lastSweepReason = reason

        var newCount = 0
        var remainingVisible = 0
        for id in ids.sorted() {
            let cfID = id as CFString
            if !getHidden(cfID) {
                if setHidden(cfID, true) {
                    newCount += 1
                } else {
                    remainingVisible += 1
                }
            }
        }
        lastHiddenNewCount = newCount
        lastRemainingVisibleCount = remainingVisible
    }

    /// 关闭模块时把所有受管客户端（含此前已隐藏的客户端与宿主自身）恢复为可见。
    private func restoreAllVisible(getHidden: GetHiddenFn, setHidden: SetHiddenFn) {
        var ids = Self.readDetectedClientIDs()
        if let selfID = Bundle.main.bundleIdentifier, !selfID.isEmpty {
            ids.insert(selfID)
        }

        var restored = 0
        var remainingHidden = 0
        for id in ids.sorted() {
            let cfID = id as CFString
            if getHidden(cfID) {
                if setHidden(cfID, false) {
                    restored += 1
                } else {
                    remainingHidden += 1
                }
            }
        }
        lastRestoredCount = restored
        lastRemainingHiddenCount = remainingHidden
    }

    // MARK: - 客户端识别

    static func normalizeIdentity(_ key: String) -> String {
        if key.hasPrefix("bundle:") {
            return String(key.dropFirst(7))
        }
        if key.hasPrefix("path:") {
            return String(key.dropFirst(5))
        }
        return key
    }

    static func parseDetectedClientIDs(stateData: Data?, hiddenClients: [String]) -> Set<String> {
        var ids = Set<String>()

        // 1. 解析 AXVisualSupportAgent 写入的 DisplayInUseState。
        if let stateData,
           let object = try? PropertyListSerialization.propertyList(from: stateData, options: [], format: nil),
           let plist = object as? [String: Any],
           let entries = plist["clients"] as? [[String: Any]] {
            for entry in entries {
                guard let client = entry["client"] as? [String: Any],
                      let identityKey = client["identityKey"] as? String else { continue }
                let normalized = normalizeIdentity(identityKey)
                if !normalized.isEmpty {
                    ids.insert(normalized)
                }
            }
        }

        // 2. 合并已经记录在 APIUsageLiveActivityHiddenClients 中的客户端。
        for raw in hiddenClients {
            let normalized = normalizeIdentity(raw)
            if !normalized.isEmpty {
                ids.insert(normalized)
            }
        }
        return ids
    }

    static func readDetectedClientIDs() -> Set<String> {
        _ = CFPreferencesAppSynchronize(universalAccessDomain)
        let stateValue = CFPreferencesCopyValue(
            displayInUseStateKey,
            universalAccessDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let hiddenValue = CFPreferencesCopyValue(
            hiddenClientsKey,
            universalAccessDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let stateData = stateValue as? Data
        let hiddenClients = (hiddenValue as? [String]) ?? []
        return parseDetectedClientIDs(stateData: stateData, hiddenClients: hiddenClients)
    }

    // MARK: - 自测

    static func runLogicSelfTest() -> (passed: Bool, detail: String) {
        let sample: [String: Any] = [
            "clients": [
                ["client": ["identityKey": "bundle:com.example.one", "displayName": "One"]],
                ["client": ["identityKey": "path:/Applications/Foo.app"]],
                ["client": ["displayName": "missing identity"]]
            ]
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: sample, format: .binary, options: 0) else {
            return (false, "无法生成测试 plist")
        }
        let parsed = parseDetectedClientIDs(
            stateData: data,
            hiddenClients: ["com.example.two", "bundle:com.example.one", ""]
        )
        let expected: Set<String> = ["com.example.one", "/Applications/Foo.app", "com.example.two"]
        if parsed == expected {
            return (true, "识别解析、前缀归一化与去重 OK（\(parsed.count) 个客户端）")
        }
        return (false, "解析结果异常: \(parsed.sorted())")
    }
}
