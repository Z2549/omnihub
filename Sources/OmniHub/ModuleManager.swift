import Foundation
import AppKit
import Combine

@MainActor
final class ModuleManager: ObservableObject {
    static let moduleDirectoryName = "Modules"

    @Published private(set) var modules: [Module] = []

    private let defaults: UserDefaults
    private let persistsState: Bool
    private var cancellables = Set<AnyCancellable>()

    init(defaults: UserDefaults = .standard, modulesDirectory: URL? = nil, persistsState: Bool = true) {
        self.defaults = defaults
        self.persistsState = persistsState

        let directory = modulesDirectory ?? Self.defaultModulesDirectory()
        let entries: [ModuleSeed] = [
            ModuleSeed(
                id: "atoll",
                title: "灵动岛",
                alias: "Atoll",
                bundleName: "Atoll",
                summary: "刘海 / 灵动岛多媒体面板：音乐播放、歌词、电量、HUD 与实时活动。",
                detail: "基于 Atoll 3.1.0 简约音乐版（仅音乐播放时悬停展开、简体中文补全），Release 重编译。",
                symbolName: "capsule.fill",
                defaultEnabled: true
            ),
            ModuleSeed(
                id: "altswitch",
                title: "窗口切换",
                alias: "AltSwitch",
                bundleName: "AltSwitch",
                summary: "⌥Tab 窗口切换器与触控板手势：三指下滑最小化、上滑调度中心、左右跟手切窗。",
                detail: "常驻辅助功能与触控板监听，关闭后不再监听任何输入事件。",
                symbolName: "rectangle.on.rectangle",
                defaultEnabled: true
            ),
            ModuleSeed(
                id: "mousereverse",
                title: "鼠标反滚",
                alias: "Mouse Reverse",
                bundleName: nil,
                summary: "触控板保持 macOS 自然滚动；外接鼠标滚轮方向反转，与 Windows 滚轮逻辑一致。",
                detail: "开源精简实现改写（minimal-scroll-reverser-cli，Apache-2.0，基于 Scroll Reverser）。原生内嵌宿主；关闭后立即移除事件监听并停止线程，不保留定时器。首次启用需在系统设置授予辅助功能权限。",
                symbolName: "scroll",
                defaultEnabled: true
            ),
            ModuleSeed(
                id: "liveactivity",
                title: "胶囊隐藏",
                alias: "Live Pill",
                bundleName: nil,
                summary: "自动隐藏 macOS 27.3「系统与 App 保护覆盖」的蓝色胶囊 Live Activity 与残留菜单栏小图标。",
                detail: "移植自开源 CleanOverride（MIT）的自动隐藏逻辑：通过 libAccessibility 隐藏持有保护覆盖权限 App 的 Live Activity，并用 MenuBarClientCore 断言隐藏 AXVisualSupportAgent 残留的菜单栏备用图标。仅隐藏提示，不改变任何权限；关闭后释放断言、恢复显示并停止监听与定时器，不保留线程或常驻资源。需 macOS 27.3+ 与完全磁盘访问权限。",
                symbolName: "eye.slash.fill",
                defaultEnabled: true
            ),
            ModuleSeed(
                id: "ocomenu",
                title: "右键菜单",
                alias: "Ocomenu",
                bundleName: "Ocomenu",
                summary: "接管访达右键菜单：隐藏不常用项、自定义排序、运行脚本 / 打开方式 / 复制移动。",
                detail: "需要辅助功能权限；关闭后右键立即恢复 macOS 原生菜单。",
                symbolName: "contextualmenu.and.cursorarrow",
                defaultEnabled: true
            ),
            ModuleSeed(
                id: "mukong",
                title: "幕控",
                alias: "MuKong",
                bundleName: "MuKong",
                summary: "用安卓手机在局域网遥控电脑视频：快进快退、选集、音量、拖动进度条。",
                detail: "Electron 桌面被控端体积与内存都较大，默认关闭、按需启动；不用时保持零占用。",
                symbolName: "play.rectangle.on.rectangle",
                defaultEnabled: false
            ),
            ModuleSeed(
                id: "termhotkey",
                title: "终端热键",
                alias: "⌘⇧E",
                bundleName: nil,
                summary: "随时按下 ⌘⇧E 唤起系统「终端」。",
                detail: "已原生内嵌进宿主：关闭开关即注销全局热键，不再监听键盘、不保留任何定时器。",
                symbolName: "terminal.fill",
                defaultEnabled: true
            )
        ]

        self.modules = entries.map { seed in
            let key = Self.defaultsKey(for: seed.id)
            let enabled: Bool
            if persistsState, let stored = defaults.object(forKey: key) as? Bool {
                enabled = stored
            } else {
                enabled = seed.defaultEnabled
            }

            var bundleURL: URL?
            var executableURL: URL?
            if let bundleName = seed.bundleName {
                let candidate = directory.appendingPathComponent("\(bundleName).app", isDirectory: true)
                if let bundle = Bundle(url: candidate),
                   let executableName = bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String {
                    let executable = candidate.appendingPathComponent("Contents/MacOS/\(executableName)")
                    if FileManager.default.isExecutableFile(atPath: executable.path) {
                        bundleURL = candidate
                        executableURL = executable
                    }
                }
            }

            let isBuiltIn = seed.bundleName == nil
            let module = Module(
                id: seed.id,
                title: seed.title,
                alias: seed.alias,
                summary: seed.summary,
                detail: seed.detail,
                symbolName: seed.symbolName,
                bundleURL: bundleURL,
                executableURL: executableURL,
                isBuiltIn: isBuiltIn,
                enabled: enabled && (isBuiltIn || executableURL != nil)
            )
            if !isBuiltIn && executableURL == nil {
                module.state = .failed("未安装 \(seed.bundleName ?? "") 模块")
            }
            return module
        }

        for module in modules {
            module.objectWillChange
                .sink { [weak self] _ in
                    self?.objectWillChange.send()
                }
                .store(in: &cancellables)
        }
    }

    static func defaultModulesDirectory() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["OMNIHUB_MODULES_DIR"] ?? environment["OMNIFIVE_MODULES_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let supportRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        let applicationSupport = supportRoot.appendingPathComponent("OmniHub/Modules", isDirectory: true)
        if FileManager.default.fileExists(atPath: applicationSupport.path) {
            return applicationSupport
        }
        // 兼容从旧名 OmniFive 升级但尚未重新安装模块目录的用户。
        let legacyModules = supportRoot.appendingPathComponent("OmniFive/Modules", isDirectory: true)
        if FileManager.default.fileExists(atPath: legacyModules.path) {
            return legacyModules
        }
        // 兼容把模块直接嵌入 App 包内的开发布局
        if let resources = Bundle.main.resourceURL {
            let embedded = resources.appendingPathComponent(moduleDirectoryName, isDirectory: true)
            if FileManager.default.fileExists(atPath: embedded.path) {
                return embedded
            }
        }
        return applicationSupport
    }

    static func defaultsKey(for id: String) -> String {
        "module.\(id).enabled"
    }

    func module(withID id: String) -> Module? {
        modules.first { $0.id == id }
    }

    var runningCount: Int {
        modules.filter { $0.state.isRunning }.count
    }

    var enabledCount: Int {
        modules.filter { $0.enabled }.count
    }

    var totalModuleBytes: UInt64 {
        modules.reduce(UInt64(0)) { $0 + ($1.state.isRunning ? $1.memoryBytes : 0) }
    }

    func startEnabledModules() {
        for module in modules where module.enabled {
            start(module)
        }
    }

    func setEnabled(_ newValue: Bool, for module: Module) {
        if newValue {
            guard module.isAvailable else { return }
            module.enabled = true
            persist(module)
            start(module)
        } else {
            module.enabled = false
            persist(module)
            stop(module)
        }
    }

    func toggle(_ module: Module) {
        setEnabled(!module.enabled, for: module)
    }

    func start(_ module: Module) {
        guard module.enabled else { return }
        guard !module.state.isRunning, !module.state.isStarting, !module.state.isStopping else { return }
        module.stopEpoch += 1
        module.stopRequested = false
        module.lastMessage = nil

        if module.isBuiltIn {
            startBuiltIn(module)
            return
        }

        guard let bundleURL = module.bundleURL, module.executableURL != nil else {
            module.enabled = false
            persist(module)
            module.state = .failed("未安装该模块")
            return
        }

        // 若当前安装的模块已在运行（例如用户从访达手动打开过），直接接管该实例。
        if let existing = ProcessLauncher.runningInstance(at: bundleURL) {
            attach(module, pid: existing.processIdentifier)
            return
        }

        // 清掉同 Bundle ID 的其他副本（旧 /Applications、构建目录等），保证只运行受管的那一份。
        ProcessLauncher.terminateProcesses(forBundleURL: bundleURL, gracePeriod: 0.6)

        module.state = .starting
        ProcessLauncher.launchApplication(at: bundleURL) { [weak self, weak module] result in
            guard let self, let module else { return }
            guard module.enabled, !module.stopRequested else {
                let epoch = module.stopEpoch
                if let bundlePath = module.bundleURL?.path {
                    self.scheduleCleanup(module, bundlePath: bundlePath, delay: 0, epoch: epoch)
                }
                module.state = .stopped
                return
            }
            switch result {
            case .success(let pid):
                self.attach(module, pid: pid)
            case .failure(let error):
                module.enabled = false
                self.persist(module)
                module.state = .failed("启动失败：\(error.localizedDescription)")
            }
        }
    }

    func stop(_ module: Module) {
        module.stopRequested = true
        module.enabled = false
        module.lastMessage = nil

        if module.isBuiltIn {
            stopBuiltIn(module)
            return
        }

        guard let bundlePath = module.bundleURL?.path, let bundleURL = module.bundleURL else {
            module.state = .stopped
            return
        }

        module.stopEpoch += 1
        let epoch = module.stopEpoch
        module.state = .stopping
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak module] in
            ProcessLauncher.terminateProcesses(forBundleURL: bundleURL, gracePeriod: 1.5)
            DispatchQueue.main.async {
                guard let self, let module else { return }
                if module.stopEpoch == epoch, module.state.isStopping {
                    module.exitSource?.cancel()
                    module.exitSource = nil
                    module.pid = 0
                    module.memoryBytes = 0
                    module.processCount = 0
                    module.state = .stopped
                    // 部分模块（如 Atoll）的辅助脚本会在退出阶段才被拉起，延后按包路径兜底清理。
                    // 清理任务带 epoch 校验：若用户随后重新开启模块，旧任务自动失效。
                    if let path = module.bundleURL?.path {
                        self.scheduleCleanup(module, bundlePath: path, delay: 1.2, epoch: epoch)
                    }
                    // 若关闭过程中用户又把开关拨回开启，则等清理结束后自动重新拉起。
                    if module.enabled {
                        self.start(module)
                    }
                }
                self.objectWillChange.send()
            }
        }
    }

    // MARK: - 原生内嵌模块

    private func startBuiltIn(_ module: Module) {
        switch module.id {
        case "termhotkey":
            if TerminalHotkeyController.shared.enable() {
                markBuiltInRunning(module)
            } else {
                module.enabled = false
                persist(module)
                module.state = .failed("快捷键注册失败（可能被其他应用占用）")
            }
        case "mousereverse":
            let controller = MouseScrollReverseController.shared
            controller.onStateChange = { [weak self] in
                self?.syncMouseReverseModule()
            }
            let promptKey = "didPromptMouseReverseAccessibility"
            let shouldPrompt = !defaults.bool(forKey: promptKey) && !SelfTest.isRunning
            if shouldPrompt {
                defaults.set(true, forKey: promptKey)
            }
            let state = controller.enable(prompt: shouldPrompt)
            applyMouseReverseState(state, to: module)
        case "liveactivity":
            let controller = LiveActivityHiderController.shared
            controller.onStateChange = { [weak self] in
                self?.syncLiveActivityModule()
            }
            let state = controller.enable()
            applyLiveActivityState(state, to: module)
        default:
            module.state = .failed("未知的内嵌模块")
        }
    }

    private func applyLiveActivityState(
        _ state: LiveActivityHiderController.State,
        to module: Module
    ) {
        switch state {
        case .running:
            markBuiltInRunning(module)
        case .needsFullDiskAccess:
            module.state = .needsFullDiskAccess
            module.pid = 0
            module.memoryBytes = 0
            module.processCount = 0
            module.lastMessage = "请到 系统设置 → 隐私与安全性 → 完全磁盘访问权限 勾选 OmniHub"
        case .failed(let reason):
            module.enabled = false
            persist(module)
            module.state = .failed(reason)
        case .disabled:
            module.state = .stopped
        }
    }

    private func syncLiveActivityModule() {
        guard let module = modules.first(where: { $0.id == "liveactivity" }), module.enabled else { return }
        applyLiveActivityState(LiveActivityHiderController.shared.state, to: module)
        objectWillChange.send()
    }

    private func stopBuiltIn(_ module: Module) {
        stopBuiltInTapOnly(module)
        module.state = .stopped
        switch module.id {
        case "termhotkey":
            module.lastMessage = "已注销全局热键"
        case "mousereverse":
            module.lastMessage = "已移除鼠标滚动监听"
        case "liveactivity":
            let controller = LiveActivityHiderController.shared
            if controller.lastRestoredCount > 0 {
                module.lastMessage = "已恢复 \(controller.lastRestoredCount) 个 Live Activity 显示并停止监听"
            } else {
                module.lastMessage = "已停止监听并释放资源"
            }
        default:
            break
        }
    }

    private func stopBuiltInTapOnly(_ module: Module) {
        switch module.id {
        case "termhotkey":
            TerminalHotkeyController.shared.disable()
        case "mousereverse":
            MouseScrollReverseController.shared.disable()
        case "liveactivity":
            LiveActivityHiderController.shared.onStateChange = nil
            LiveActivityHiderController.shared.disable()
        default:
            break
        }
    }

    private func markBuiltInRunning(_ module: Module) {
        module.state = .running
        module.pid = 0
        module.memoryBytes = 0
        module.processCount = 0
        module.lastMessage = nil
    }

    private func applyMouseReverseState(
        _ state: MouseScrollReverseController.State,
        to module: Module
    ) {
        switch state {
        case .running:
            markBuiltInRunning(module)
        case .needsPermission:
            module.state = .needsPermission
            module.pid = 0
            module.memoryBytes = 0
            module.processCount = 0
            module.lastMessage = "请到 系统设置 → 隐私与安全性 → 辅助功能 勾选 OmniHub"
        case .failed(let reason):
            module.state = .failed(reason)
        case .disabled:
            module.state = .stopped
        }
    }

    private func syncMouseReverseModule() {
        guard let module = modules.first(where: { $0.id == "mousereverse" }), module.enabled else { return }
        applyMouseReverseState(MouseScrollReverseController.shared.currentState, to: module)
        objectWillChange.send()
    }

    /// 控制中心「去授权…」按钮入口。
    func requestPermission(for module: Module) {
        guard module.enabled else { return }
        if module.id == "mousereverse" {
            MouseScrollReverseController.shared.requestPermission()
            syncMouseReverseModule()
        } else if module.id == "liveactivity" {
            LiveActivityHiderController.shared.requestPermission()
            syncLiveActivityModule()
        }
    }

    /// 延后按模块包路径清理残留进程；仅当模块仍处于关闭状态且 epoch 未变化时执行。
    private func scheduleCleanup(_ module: Module, bundlePath: String, delay: TimeInterval, epoch: Int) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self, weak module] in
            DispatchQueue.main.async {
                guard let self, let module else { return }
                guard module.stopEpoch == epoch, !module.enabled else { return }
                _ = self
                let bundleURL = URL(fileURLWithPath: bundlePath)
                DispatchQueue.global(qos: .utility).async {
                    ProcessLauncher.terminateProcesses(forBundleURL: bundleURL)
                }
            }
        }
    }

    func restart(_ module: Module) {
        guard module.enabled else {
            setEnabled(true, for: module)
            return
        }
        module.stopEpoch += 1
        module.stopRequested = true
        if module.isBuiltIn {
            stopBuiltInTapOnly(module)
        }
        module.exitSource?.cancel()
        module.exitSource = nil
        if let bundleURL = module.bundleURL {
            ProcessLauncher.terminateProcesses(forBundleURL: bundleURL, gracePeriod: 1.0)
        }
        module.pid = 0
        module.memoryBytes = 0
        module.processCount = 0
        module.state = .stopped
        module.stopRequested = false
        start(module)
    }

    /// 菜单栏 / 控制中心「全部关闭」：保留用户配置为关闭状态。
    func stopAll() {
        for module in modules where module.enabled || module.state.isRunning || module.state.isStarting || module.state.isStopping {
            setEnabled(false, for: module)
        }
    }

    /// 菜单栏 / 控制中心「全部开启」：启动所有可用模块。
    func startAll() {
        for module in modules where module.isAvailable {
            setEnabled(true, for: module)
        }
    }

    /// 退出宿主前清理全部子进程（不修改持久化的开关配置，下次启动按原配置恢复）。
    func terminateAllProcesses() {
        TerminalHotkeyController.shared.disable()
        MouseScrollReverseController.shared.onStateChange = nil
        MouseScrollReverseController.shared.disable()
        LiveActivityHiderController.shared.onStateChange = nil
        LiveActivityHiderController.shared.disable()
        var bundleURLs: [URL] = []
        for module in modules {
            module.stopEpoch += 1
            module.stopRequested = true
            module.exitSource?.cancel()
            module.exitSource = nil
            if let url = module.bundleURL {
                bundleURLs.append(url)
            }
        }
        for url in bundleURLs {
            ProcessLauncher.sendTerminate(forBundleURL: url)
        }
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            let anyAlive = bundleURLs.contains { !ProcessLauncher.processes(forBundleURL: $0).isEmpty }
            if !anyAlive { break }
            usleep(40_000)
        }
        for url in bundleURLs {
            for pid in ProcessLauncher.processes(forBundleURL: url) {
                kill(pid, SIGKILL)
            }
        }
        usleep(80_000)
        for url in bundleURLs {
            ProcessLauncher.terminateProcesses(forBundleURL: url, gracePeriod: 0.2)
        }
    }

    func refreshStats() {
        for module in modules where module.state.isRunning && !module.isBuiltIn {
            guard let bundleURL = module.bundleURL else { continue }
            // 只统计受管路径下的进程（含模块自己的辅助脚本），不要把构建目录等其他副本的内存加进来。
            let stats = ProcessLauncher.processStats(underBundlePath: bundleURL.path)
            module.memoryBytes = stats.bytes
            module.processCount = stats.count
            // 若同 Bundle ID 的其他副本在后台残留（例如自测产物或旧安装位置），清理掉，
            // 避免双实例同时截获事件，也避免活动监视器里出现额外的同名进程。
            let strays = ProcessLauncher.strayProcesses(forBundleURL: bundleURL)
            if !strays.isEmpty {
                for pid in strays { kill(pid, SIGTERM) }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) {
                    for pid in ProcessLauncher.strayProcesses(forBundleURL: bundleURL) {
                        kill(pid, SIGKILL)
                    }
                }
            }
        }
    }

    private func attach(_ module: Module, pid: pid_t) {
        module.exitSource?.cancel()
        module.exitSource = nil
        module.pid = pid
        module.state = .running
        if let bundleURL = module.bundleURL {
            let stats = ProcessLauncher.processStats(underBundlePath: bundleURL.path)
            module.memoryBytes = stats.bytes
            module.processCount = max(stats.count, 1)
        } else {
            module.memoryBytes = 0
            module.processCount = 1
        }

        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self, weak module] in
            guard let self, let module else { return }
            self.handleProcessExit(module, pid: pid)
        }
        module.exitSource = source
        source.resume()
    }

    private func handleProcessExit(_ module: Module, pid: pid_t) {
        guard module.pid == pid else { return }
        module.exitSource?.cancel()
        module.exitSource = nil
        module.pid = 0
        module.memoryBytes = 0
        module.processCount = 0

        if module.stopRequested || !module.enabled {
            module.state = .stopped
        } else {
            // 模块被自身菜单退出或异常崩溃：同步为关闭状态，避免开关与真实状态不一致。
            module.enabled = false
            persist(module)
            module.state = .stopped
            module.lastMessage = "模块进程已退出，已同步为关闭"
        }
        // 主进程退出后，清理可能残留的 Electron Helper / 脚本进程。
        if let bundlePath = module.bundleURL?.path {
            let epoch = module.stopEpoch
            DispatchQueue.main.async { [weak self] in
                self?.scheduleCleanup(module, bundlePath: bundlePath, delay: 0, epoch: epoch)
                self?.scheduleCleanup(module, bundlePath: bundlePath, delay: 1.2, epoch: epoch)
            }
        }
    }

    private func persist(_ module: Module) {
        guard persistsState else { return }
        defaults.set(module.enabled, forKey: Self.defaultsKey(for: module.id))
    }
}

private struct ModuleSeed {
    let id: String
    let title: String
    let alias: String
    let bundleName: String?
    let summary: String
    let detail: String
    let symbolName: String
    let defaultEnabled: Bool
}