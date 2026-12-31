import SwiftUI
import AppKit

@MainActor
final class ControlCenterModel: ObservableObject {
    @Published var hostFootprint: UInt64 = 0
    private var timer: Timer?
    private weak var manager: ModuleManager?

    func attach(_ manager: ModuleManager) {
        self.manager = manager
        refresh()
        startPolling()
    }

    func refresh() {
        manager?.refreshStats()
        hostFootprint = SystemMetrics.hostFootprintBytes()
    }

    func startPolling() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
}

struct ControlCenterView: View {
    @ObservedObject var manager: ModuleManager
    @ObservedObject var model: ControlCenterModel
    @State private var launchAtLogin: Bool = (UserDefaults.standard.object(forKey: "launchAtLogin") as? Bool) ?? true
    @State private var showDetails = false

    private var standaloneModules: [Module] {
        manager.modules.filter { !$0.isBuiltIn }
    }

    private var builtInModules: [Module] {
        manager.modules.filter { $0.isBuiltIn }
    }

    private let gridColumns = [
        GridItem(.flexible(minimum: 300), spacing: 10, alignment: .top),
        GridItem(.flexible(minimum: 300), spacing: 10, alignment: .top)
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !standaloneModules.isEmpty {
                        sectionHeader(
                            title: "独立应用",
                            badge: nil,
                            subtitle: "按需启动 · 关闭后整组进程退出、内存归零"
                        )
                        LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 10) {
                            ForEach(standaloneModules) { module in
                                ModuleCard(module: module, manager: manager)
                            }
                        }
                    }

                    if !builtInModules.isEmpty {
                        sectionHeader(
                            title: "内嵌功能",
                            badge: "不额外占用内存",
                            subtitle: "随宿主运行，不启动独立进程；关闭即注销监听、热键并释放资源"
                        )
                        BuiltInGroupCard(modules: builtInModules, manager: manager)
                    }

                    if showDetails {
                        Text("架构说明：宿主 OmniHub.app 包含控制中心与三个原生内嵌功能（终端热键、鼠标反滚、胶囊隐藏）；Atoll / AltSwitch / Ocomenu / MuKong 存放在 ~/Library/Application Support/OmniHub/Modules/，由 LaunchServices 按需启动，保留各自签名与隐私权限。关闭模块时按模块包路径结束其全部进程（含 Electron Helper、媒体适配器等辅助进程），内嵌功能则注销热键 / 移除事件监听 / 恢复 Live Activity 并停止定时器，CPU 与内存占用归零。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .transition(.opacity)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(width: 860, height: 740)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            model.attach(manager)
            launchAtLogin = (UserDefaults.standard.object(forKey: "launchAtLogin") as? Bool) ?? true
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("OmniHub")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("全能工具中枢")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                }
                Text("用哪个开哪个；关掉开关就结束对应进程，CPU 与内存占用归零。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 8) {
                    StatPill(title: "运行中", value: "\(manager.runningCount) / \(manager.modules.count)", tint: .green)
                    StatPill(title: "模块内存", value: SystemMetrics.formatBytes(manager.totalModuleBytes), tint: .blue)
                }
                HStack(spacing: 8) {
                    StatPill(title: "宿主内存", value: SystemMetrics.formatBytes(model.hostFootprint), tint: .purple)
                    StatPill(title: "合计", value: SystemMetrics.formatBytes(manager.totalModuleBytes + model.hostFootprint), tint: .orange)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private func sectionHeader(title: String, badge: String?, subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
            if let badge {
                Text(badge)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.teal.opacity(0.11)))
            }
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $launchAtLogin) {
                Text("开机自启动")
                    .font(.system(size: 12))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .onChange(of: launchAtLogin) { _, newValue in
                UserDefaults.standard.set(newValue, forKey: "launchAtLogin")
                _ = LoginItem.setEnabled(newValue)
            }

            Button("全部关闭") { manager.stopAll() }
                .disabled(manager.runningCount == 0 && manager.modules.allSatisfy { !$0.enabled })
            Button("全部开启") { manager.startAll() }
            Button(showDetails ? "收起说明" : "架构说明") {
                withAnimation(.easeInOut(duration: 0.18)) { showDetails.toggle() }
            }
            .buttonStyle(.link)

            Spacer()

            Text("模块位于 ~/Library/Application Support/OmniHub/Modules")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            Text("v1.1.0")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

private struct StatPill: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(minWidth: 84, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.09))
        )
    }
}

private struct ModuleCard: View {
    @ObservedObject var module: Module
    @ObservedObject var manager: ModuleManager

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            moduleIcon

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(module.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(module.alias)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    statusBadge
                }

                Text(module.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary.opacity(0.82))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Text(module.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(module.detail)

                HStack(spacing: 8) {
                    Label(module.memoryText, systemImage: "memorychip")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(module.state.isRunning ? Color.primary.opacity(0.85) : Color.secondary)
                        .lineLimit(1)
                    if let processText = module.processText {
                        Text(processText)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if (module.id == "mousereverse" && module.state == .needsPermission) ||
                        (module.id == "liveactivity" && module.state == .needsFullDiskAccess) {
                        Button("去授权…") {
                            manager.requestPermission(for: module)
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                    }
                    Button {
                        manager.restart(module)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.borderless)
                    .disabled(!module.enabled || !module.isAvailable)
                    .help("重启")
                    .accessibilityLabel("重启")

                    Toggle("", isOn: Binding(
                        get: { module.enabled },
                        set: { manager.setEnabled($0, for: module) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!module.isAvailable)
                }
                .padding(.top, 1)

                if let message = module.lastMessage, !module.state.isRunning {
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(message)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(
                    module.enabled ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                    lineWidth: 1
                )
        )
    }

    private var moduleIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.055))
            if let icon = module.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 38, height: 38)
            } else {
                Image(systemName: module.symbolName)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 46, height: 46)
    }

    private var statusBadge: some View {
        let (text, color): (String, Color) = {
            switch module.state {
            case .running: return ("运行中", .green)
            case .stopped: return (module.enabled ? "待启动" : "已关闭", .gray)
            case .starting: return ("启动中…", .orange)
            case .stopping: return ("正在关闭…", .orange)
            case .needsPermission: return ("需辅助功能授权", .orange)
            case .needsFullDiskAccess: return ("需完全磁盘访问权限", .orange)
            case .failed(let reason): return (reason, .red)
            }
        }()
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(color.opacity(0.12)))
    }
}

private struct BuiltInGroupCard: View {
    let modules: [Module]
    @ObservedObject var manager: ModuleManager

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(modules.enumerated()), id: \.element.id) { index, module in
                BuiltInRow(module: module, manager: manager)
                if index < modules.count - 1 {
                    Divider()
                        .padding(.leading, 46)
                        .padding(.trailing, 12)
                }
            }
        }
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct BuiltInRow: View {
    @ObservedObject var module: Module
    @ObservedObject var manager: ModuleManager

    private var isWaitingPermission: Bool {
        if case .needsPermission = module.state { return true }
        if case .needsFullDiskAccess = module.state { return true }
        return false
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            rowIcon

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(module.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Text(module.alias)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let message = module.lastMessage, !module.state.isRunning {
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(isWaitingPermission ? Color.orange : Color.secondary)
                        .lineLimit(1)
                        .help(message)
                } else {
                    Text(module.summary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(module.summary + "\n" + module.detail)
                }
            }

            Spacer(minLength: 8)

            if isWaitingPermission {
                Button("去授权…") {
                    manager.requestPermission(for: module)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            }

            statusBadge

            Button {
                manager.restart(module)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.borderless)
            .disabled(!module.enabled || !module.isAvailable)
            .help("重启")
            .accessibilityLabel("重启")

            Toggle("", isOn: Binding(
                get: { module.enabled },
                set: { manager.setEnabled($0, for: module) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!module.isAvailable)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rowIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.055))
            if let icon = module.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: module.symbolName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 30, height: 30)
    }

    private var statusBadge: some View {
        let (text, color): (String, Color) = {
            switch module.state {
            case .running: return ("运行中", .green)
            case .stopped: return (module.enabled ? "待启动" : "已关闭", .gray)
            case .starting: return ("启动中…", .orange)
            case .stopping: return ("正在关闭…", .orange)
            case .needsPermission: return ("需辅助功能授权", .orange)
            case .needsFullDiskAccess: return ("需完全磁盘访问权限", .orange)
            case .failed(let reason): return (reason, .red)
            }
        }()
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(color.opacity(0.12)))
    }
}
