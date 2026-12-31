// MouseScrollReverser.swift
//
// OmniFive 原生内嵌模块：触控板保持 macOS 自然滚动，外接鼠标滚轮改为 Windows 方向。
//
// 移植并精简自：
//   项目：pangzi499/minimal-scroll-reverser-cli
//   地址：https://github.com/pangzi499/minimal-scroll-reverser-cli
//   提交：127c5d78ea023df35525942b3f4ec8ffc02840b3
//   许可：Apache License 2.0（见 ThirdParty/MouseScrollReverse/LICENSE）
//   上游文件：mouse-scroll-cli.m（SHA-256 62070c1f…0838e292）
//
// 上游项目又派生自 Scroll Reverser：
//   Copyright 2011 Nicholas Moore
//   https://pilotmoon.com/scrollreverser/
//
// 本文件改动：
//   - 从命令行前台工具改为可由 OmniFive 开关的嵌入式控制器；
//   - 独立 CFRunLoop 线程承载事件 tap，关闭时停止线程并彻底释放；
//   - 缺少辅助功能权限时进入等待态并按低频率轮询，授权后自动启用；
//   - 手势事件不可用时退化为「非连续滚轮=鼠标、连续滚动=触控板」，避免误伤触控板；
//   - 提供纯逻辑自测入口，供 `OmniFive --selftest` 校验。

import AppKit
import ApplicationServices
import Foundation

final class MouseScrollReverseController {
    static let shared = MouseScrollReverseController()

    enum Source: Equatable {
        case mouse
        case trackpad
    }

    enum State: Equatable {
        case disabled
        case running
        case needsPermission
        case failed(String)
    }

    /// 与上游 `source_for_scroll_event` 相同的判定状态机，额外加入「尚未收到手势事件」保护。
    struct Classifier {
        private static let recentTouchNanos: UInt64 = 222_000_000
        private static let idleMouseNanos: UInt64 = 333_000_000

        private(set) var lastTouchNanos: UInt64 = 0
        private(set) var maxTouching: UInt = 0
        private(set) var lastSource: Source = .mouse
        private(set) var sawTouch = false

        mutating func reset() {
            lastTouchNanos = 0
            maxTouching = 0
            lastSource = .mouse
            sawTouch = false
        }

        mutating func recordGesture(touching: UInt, now: UInt64) {
            guard touching > 0 else { return }
            sawTouch = true
            if touching >= 2 {
                lastTouchNanos = now
                if touching > maxTouching {
                    maxTouching = touching
                }
            }
        }

        mutating func source(isContinuous: Bool, isMomentum: Bool, now: UInt64) -> Source {
            // 只有传统滚轮（离散事件）才判为鼠标。
            if !isContinuous {
                lastSource = .mouse
                maxTouching = 0
                return .mouse
            }
            // 惯性滚动只来自触控板/妙控鼠标，始终放行，避免误反转。
            if isMomentum {
                lastSource = .trackpad
                maxTouching = 0
                return .trackpad
            }

            let elapsed = now &- lastTouchNanos
            let touching = maxTouching
            maxTouching = 0

            if touching >= 2 && elapsed < Self.recentTouchNanos {
                lastSource = .trackpad
                return .trackpad
            }
            // 收到过真实触控手势后，才启用「平滑滚轮鼠标」启发式；
            // 手势 tap 不可用时（sawTouch == false）所有连续事件都按触控板放行。
            if sawTouch && elapsed > Self.idleMouseNanos {
                lastSource = .mouse
                return .mouse
            }
            if !sawTouch {
                lastSource = .trackpad
                return .trackpad
            }
            return lastSource
        }
    }

    private var state: State = .disabled
    var currentState: State { state }
    private(set) var isActive = false
    private(set) var hasGestureTap = false

    /// 状态变化回调（主线程调用）。
    var onStateChange: (() -> Void)?

    private var scrollTap: CFMachPort?
    private var gestureTap: CFMachPort?
    private var scrollSource: CFRunLoopSource?
    private var gestureSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var readySemaphore: DispatchSemaphore?
    private var exitSemaphore: DispatchSemaphore?

    private var permissionTimer: Timer?
    private var promptedThisRun = false
    private var classifier = Classifier()

    private init() {}

    // MARK: - 对外控制

    @discardableResult
    func enable(prompt: Bool = true) -> State {
        if isActive, scrollTap != nil {
            return .running
        }
        stopPermissionTimer()

        guard AXIsProcessTrusted() else {
            setState(.needsPermission)
            if prompt && !promptedThisRun {
                promptedThisRun = true
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                let options = [key: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
            startPermissionTimer()
            return state
        }

        startTapIfNeeded()
        return state
    }

    func disable() {
        stopPermissionTimer()
        stopTapIfNeeded()
        classifier.reset()
        setState(.disabled)
    }

    /// 用户点击「去授权」时：弹出系统授权提示并打开辅助功能设置页。
    func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        if state == .needsPermission || state == .disabled {
            startPermissionTimer()
        }
    }

    var diagnosticDescription: String {
        "trust=\(AXIsProcessTrusted()) active=\(isActive) gesture=\(hasGestureTap)"
    }

    /// 关闭后不得遗留事件 tap、工作线程或权限轮询定时器。
    var isFullyStopped: Bool {
        state == .disabled
            && !isActive
            && scrollTap == nil
            && gestureTap == nil
            && tapThread == nil
            && permissionTimer == nil
            && tapRunLoop == nil
    }

    // MARK: - 权限轮询

    private func startPermissionTimer() {
        guard permissionTimer == nil else { return }
        // 等待授权期间以 0.8s 低频检查；授权成功或模块关闭后立即销毁。
        let timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard AXIsProcessTrusted() else { return }
            self.stopPermissionTimer()
            self.startTapIfNeeded()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    private func stopPermissionTimer() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    // MARK: - 事件 tap 生命周期

    private func startTapIfNeeded() {
        guard !isActive, tapThread == nil else { return }

        let ready = DispatchSemaphore(value: 0)
        readySemaphore = ready
        let thread = Thread { [weak self] in
            self?.runTapLoop()
        }
        thread.name = "OmniFive.MouseScrollReverse"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()
        _ = ready.wait(timeout: .now() + 1.0)
    }

    private func stopTapIfNeeded() {
        if let runLoop = tapRunLoop {
            CFRunLoopStop(runLoop)
            CFRunLoopWakeUp(runLoop)
            _ = exitSemaphore?.wait(timeout: .now() + 1.5)
        }
        // 极端情况下线程尚未进入 CFRunLoop（例如 tap 创建失败），短暂等待其收尾。
        if let exit = exitSemaphore, tapRunLoop == nil {
            _ = exit.wait(timeout: .now() + 0.2)
        }
        tapThread = nil
        exitSemaphore = nil
        readySemaphore = nil
        scrollTap = nil
        gestureTap = nil
        scrollSource = nil
        gestureSource = nil
        tapRunLoop = nil
        isActive = false
        hasGestureTap = false
    }

    private func runTapLoop() {
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        let scrollMask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
        guard let scrollTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: scrollMask,
            callback: Self.tapCallback,
            userInfo: selfPointer
        ) else {
            readySemaphore?.signal()
            DispatchQueue.main.async { [weak self] in
                self?.setState(.failed("无法创建滚动监听，请确认已授予辅助功能权限"))
            }
            return
        }

        // 触控手势事件（NSEventTypeGesture = 29）只读，用于识别触控板；不可用时自动降级。
        let gestureMask = CGEventMask(1) << 29
        let gestureTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: gestureMask,
            callback: Self.tapCallback,
            userInfo: selfPointer
        )

        guard let scrollSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, scrollTap, 0) else {
            CFMachPortInvalidate(scrollTap)
            if let gestureTap {
                CFMachPortInvalidate(gestureTap)
            }
            readySemaphore?.signal()
            DispatchQueue.main.async { [weak self] in
                self?.setState(.failed("无法创建事件源"))
            }
            return
        }

        let gestureSource = gestureTap.flatMap {
            CFMachPortCreateRunLoopSource(kCFAllocatorDefault, $0, 0)
        }

        self.scrollTap = scrollTap
        self.gestureTap = gestureTap
        self.scrollSource = scrollSource
        self.gestureSource = gestureSource
        classifier.reset()

        let runLoop = CFRunLoopGetCurrent()
        self.tapRunLoop = runLoop
        CFRunLoopAddSource(runLoop, scrollSource, .commonModes)
        CGEvent.tapEnable(tap: scrollTap, enable: true)

        let gestureReady = gestureTap != nil && gestureSource != nil
        if gestureReady, let gestureTap, let gestureSource {
            CFRunLoopAddSource(runLoop, gestureSource, .commonModes)
            CGEvent.tapEnable(tap: gestureTap, enable: true)
        }
        hasGestureTap = gestureReady
        isActive = true

        let exit = DispatchSemaphore(value: 0)
        exitSemaphore = exit
        setState(.running)
        readySemaphore?.signal()

        NSLog("OmniFive: 鼠标反滚事件监听已启动（gestureTap=\(gestureReady)）")
        CFRunLoopRun()
        NSLog("OmniFive: 鼠标反滚事件监听已停止")

        if let gestureSource {
            CFRunLoopRemoveSource(runLoop, gestureSource, .commonModes)
        }
        if let gestureTap {
            CFMachPortInvalidate(gestureTap)
        }
        CFRunLoopRemoveSource(runLoop, scrollSource, .commonModes)
        CFMachPortInvalidate(scrollTap)

        // 线程内先清理，随后唤醒主线程等待者。
        self.gestureSource = nil
        self.gestureTap = nil
        self.scrollSource = nil
        self.scrollTap = nil
        self.tapRunLoop = nil
        self.hasGestureTap = false
        self.isActive = false
        exit.signal()
    }

    // MARK: - 事件回调

    private static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let controller = Unmanaged<MouseScrollReverseController>
            .fromOpaque(userInfo)
            .takeUnretainedValue()
        return controller.handle(type: type, event: event)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let scrollTap { CGEvent.tapEnable(tap: scrollTap, enable: true) }
            if let gestureTap { CGEvent.tapEnable(tap: gestureTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        if type.rawValue == 29 { // NSEventTypeGesture
            if let nsEvent = NSEvent(cgEvent: event) {
                let touching = UInt(nsEvent.touches(matching: .touching, in: nil).count)
                classifier.recordGesture(touching: touching, now: Self.monotonicNanos())
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .scrollWheel {
            handleScroll(event)
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleScroll(_ event: CGEvent) {
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let momentum = !(NSEvent(cgEvent: event)?.momentumPhase.isEmpty ?? true)
        let source = classifier.source(
            isContinuous: continuous,
            isMomentum: momentum,
            now: Self.monotonicNanos()
        )
        guard source == .mouse else { return }
        Self.reverseVerticalScroll(of: event)
    }

    /// 反转垂直滚动的三个字段（行增量、点增量、定点增量），与上游实现一致。
    static func reverseVerticalScroll(of event: CGEvent) {
        let delta = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let pointDelta = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let fixedDelta = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)

        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -delta)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -pointDelta)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixedDelta)
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private static func monotonicNanos() -> UInt64 {
        let raw = mach_absolute_time()
        return raw &* UInt64(timebase.numer) / UInt64(timebase.denom)
    }

    // MARK: - 状态

    private func setState(_ newState: State) {
        let changed = state != newState
        state = newState
        guard changed else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?()
        }
    }

    // MARK: - 自测

    /// 校验纯逻辑：离散鼠标滚轮反转、连续触控板滚动不变、惯性滚动不变、平滑鼠标启发式。
    static func runLogicSelfTest() -> (passed: Bool, detail: String) {
        var classifier = Classifier()
        let ms: UInt64 = 1_000_000

        // 1. 离散鼠标滚轮 → 鼠标
        let mouseSource = classifier.source(isContinuous: false, isMomentum: false, now: 10 * ms)
        guard mouseSource == .mouse else { return (false, "离散滚轮未判为鼠标") }

        // 2. 没有手势事件时，连续滚动一律按触控板放行
        var noGesture = Classifier()
        let fallback = noGesture.source(isContinuous: true, isMomentum: false, now: 10 * ms)
        guard fallback == .trackpad else { return (false, "无手势降级时连续滚动被误判为鼠标") }

        // 3. 触控板：最近 2 指触摸 → 触控板
        var trackpad = Classifier()
        trackpad.recordGesture(touching: 2, now: 100 * ms)
        let trackSource = trackpad.source(isContinuous: true, isMomentum: false, now: 150 * ms)
        guard trackSource == .trackpad else { return (false, "触控板滚动被误判为鼠标") }

        // 4. 触控板惯性阶段 → 始终放行
        let momentumSource = trackpad.source(isContinuous: true, isMomentum: true, now: 900 * ms)
        guard momentumSource == .trackpad else { return (false, "惯性滚动被误判为鼠标") }

        // 5. 触控板用过后，静置超过 333ms 的连续非惯性滚动 → 平滑滚轮鼠标
        let smoothMouse = trackpad.source(isContinuous: true, isMomentum: false, now: 900 * ms)
        guard smoothMouse == .mouse else { return (false, "平滑滚轮鼠标未被识别") }

        // 6. 字段反转：垂直三个增量取反，水平不变
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: 3,
            wheel2: 2,
            wheel3: 0
        ) else { return (false, "无法创建测试滚动事件") }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 3)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 30)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 3.5)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: 2)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 20)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 2.5)

        reverseVerticalScroll(of: event)
        guard event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3,
              event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -30,
              event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == -3.5,
              event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == 2,
              event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 20,
              event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2) == 2.5 else {
            return (false, "滚动字段反转结果不符合预期")
        }

        return (true, "离散鼠标反转、触控板放行、惯性放行、平滑鼠标识别均通过")
    }
}
