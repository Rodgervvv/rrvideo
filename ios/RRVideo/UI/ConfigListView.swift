import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ConfigListView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var router: AppRouter

    @State private var showTVBox = false
    @State private var showCMS = false
    @State private var showEmby = false
    /// 长按「编辑配置」的目标（nil = 不展示）。
    @State private var editingConfig: ConfigEntry?
    @State private var showScanner = false
    /// 扫码得到的候选地址：送进 TVBox 表单预填，仍由用户确认后才导入
    @State private var scannedURL = ""

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    if store.configs.isEmpty {
                        introCard
                    } else {
                        configSection
                    }
                    addSection
                    healthSection
                    explainSection
                }
                .padding(.vertical, 16)
                .padding(.bottom, 30)
            }
        }
        .navigationTitle("我的片源")
        .navigationBarTitleDisplayMode(.inline)
        .compatToolbarBackgroundHidden()
        .immersiveScrollEdge()
        .onChangeCompat(of: store.settings) { _ in store.saveSettings() }
        .sheet(isPresented: $showTVBox) { TVBoxConfigSheet(initialURL: scannedURL) }
        .sheet(isPresented: $showCMS) { CMSConfigSheet() }
        .sheet(isPresented: $showEmby) { EmbyConfigSheet() }
        .sheet(item: $editingConfig) { config in
            EditConfigSheet(config: config)
        }
        .fullScreenCover(isPresented: $showScanner) {
            QRScannerScreen { code in
                let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
                scannedURL = trimmed
                // 扫码结果分两路：能当地址用的直接进 TVBox 表单；
                // 是纯文本（比如一段 Base64 配置）则提示用户改用粘贴。
                if trimmed.lowercased().hasPrefix("http") {
                    showTVBox = true
                } else if let url = Self.urlInside(text: trimmed) {
                    scannedURL = url
                    showTVBox = true
                } else {
                    dialogs.showAlert(title: "无法识别为地址",
                                      message: "二维码内容是：\n\(String(trimmed.prefix(200)))")
                }
            }
        }
    }

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                Text("还没有片源")
                    .font(.system(size: AppTheme.fsTitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
            }
            Text("添加 TVBox 订阅、CMS 接口或 Emby 服务器后即可浏览与播放。配置只保存在本机。")
                .font(.system(size: AppTheme.fsBody))
                .foregroundStyle(AppTheme.secondary)
                .lineSpacing(3)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppTheme.radius, style: .continuous).fill(AppTheme.surface))
        .padding(.horizontal, 16)
    }

    private var configSection: some View {
        SettingsGroup(title: "已添加（\(store.configs.count)）",
                      footer: "点按可切换当前配置；长按可编辑、查看片源列表或删除。") {
            ForEach(Array(store.configs.enumerated()), id: \.element.id) { index, config in
                configRow(config)
                if index < store.configs.count - 1 { RowDivider() }
            }
        }
    }

    private func configRow(_ config: ConfigEntry) -> some View {
        let active = config.id == store.activeConfigID
        return HStack(spacing: 8) {
            // 点主体 = 切换到这个配置；长按 = 编辑配置 / 查看片源列表 / 删除。
            // ★不给右侧箭头（2026-11-29 用户定稿）：它和长按里的「查看片源列表」重复，
            //   行尾只保留「当前配置」的对勾，其余操作统一进长按菜单。
            Button {
                store.selectConfig(config)
                dialogs.showToast("已切换到 \(config.name)", icon: "checkmark.circle")
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon(for: config))
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(active ? AppTheme.accent : AppTheme.secondary)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(active ? AppTheme.accentSoft : AppTheme.surfaceRaised))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(config.name)
                            .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                            .foregroundStyle(AppTheme.text)
                            .lineLimit(1)
                        Text(subtitle(for: config))
                            .font(.system(size: AppTheme.fsCaption))
                            .foregroundStyle(AppTheme.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if active {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(AppTheme.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contextMenu {
            Button {
                editingConfig = config
            } label: {
                Label("编辑配置", systemImage: "pencil")
            }
            Button {
                router.push(.sources(config.id))
            } label: {
                Label("查看片源列表", systemImage: "list.bullet")
            }
            Button(role: .destructive) {
                dialogs.confirm(title: "删除配置",
                                message: "将删除「\(config.name)」及其 \(config.sites.count) 个片源，收藏与历史不受影响。",
                                confirmTitle: "删除") {
                    store.removeConfig(config)
                }
            } label: {
                Label("删除配置", systemImage: "trash")
            }
        }
    }

    private func icon(for config: ConfigEntry) -> String {
        if config.sites.contains(where: { $0.isEmby }) { return "server.rack" }
        if config.sites.count > 1 { return "square.stack.3d.up" }
        return "antenna.radiowaves.left.and.right"
    }

    /// 二维码里有时是「地址 + 一段说明」或带前缀的文本，尽量把其中的 http 地址捞出来。
    static func urlInside(text: String) -> String? {
        guard let range = text.range(of: "https?://[^\\s\"'<>]+", options: .regularExpression) else {
            return nil
        }
        let candidate = String(text[range])
        return candidate.isEmpty ? nil : candidate
    }

    private func subtitle(for config: ConfigEntry) -> String {
        let playable = config.playableSites.count
        let emby = config.sites.contains(where: { $0.isEmby })
        if emby { return "Emby · \(playable) 个媒体库" }
        let host = config.sourceURL.lowercased().hasPrefix("builtin://") ? "" : hostOf(config.sourceURL)
        return "\(playable) 个可播放源" + (host.isEmpty ? "" : " · \(host)")
    }

    private func hostOf(_ url: String) -> String {
        URL(string: url)?.host ?? url
    }

    private var addSection: some View {
        SettingsGroup(title: "添加片源") {
            SettingRow(icon: "link", title: "TVBox 订阅", subtitle: "粘贴配置地址，自动解析多仓") {
                showTVBox = true
            }
            RowDivider()
            SettingRow(icon: "curlybraces", title: "CMS 接口", subtitle: "JSON / XML 单接口") {
                showCMS = true
            }
            RowDivider()
            SettingRow(icon: "server.rack", title: "Emby 服务器", subtitle: "账号登录，直连播放") {
                showEmby = true
            }
            RowDivider()
            SettingRow(icon: "qrcode.viewfinder", title: "扫码添加", subtitle: "相机扫描或从相册识别二维码") {
                showScanner = true
            }
        }
    }

    /// 源体检开关（2026-11-29 从「设置 → 源与体检」迁入：与片源导入/维护同场景）。
    private var healthSection: some View {
        SettingsGroup(title: "源体检",
                      footer: "仅 Wi-Fi 测速已同时作用于手动测速与片源列表；回前台复检与播放失败自动换源目前为预留开关。") {
            SettingRow(icon: "bolt.horizontal", title: "导入时测速",
                       subtitle: "抽样播放测吞吐，按实测速度排序后再选默认源",
                       accessory: .toggle($store.settings.sourceProbeOnImport))
            RowDivider()
            SettingRow(icon: "arrow.clockwise.heart", title: "回前台复检",
                       subtitle: "冷启动或回到前台时复检陈旧的源",
                       accessory: .toggle($store.settings.sourceProbeOnForeground))
            RowDivider()
            SettingRow(icon: "wifi", title: "仅 Wi-Fi 下测速",
                       subtitle: "蜂窝网络只做轻量延迟探测，不下载分片",
                       accessory: .toggle($store.settings.probeOnWiFiOnly))
            RowDivider()
            SettingRow(icon: "arrow.triangle.branch", title: "播放失败自动换源",
                       subtitle: "失败时自动切到其它健康源，最多试 3 个",
                       accessory: .toggle($store.settings.autoSourceFallback))
        }
    }

    private var explainSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("说明")
                .font(.system(size: AppTheme.fsCaption, weight: .medium))
                .foregroundStyle(AppTheme.tertiary)
            Text("• 配置解析支持明文、Base64 与 AES 加密的 TVBox 格式。\n• type3 JS 源与 CMS 源均可直接使用；依赖 Java 的 XBPQ 源会标记为不支持。\n• 服务端地址、账号与令牌仅写入本机 Keychain。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
                .lineSpacing(3)
        }
        .padding(.horizontal, 28)
    }
}

struct QuickAddSourceSheet: View {
    private enum Alternative: String, Identifiable {
        case cms, emby

        var id: Self { self }
    }

    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss
    @FocusState private var addressFocused: Bool
    @State private var address = ""
    @State private var errorText: String?
    @State private var submission: Task<Void, Never>?
    @State private var pasteRequest: UUID?
    @State private var showScanner = false
    @State private var alternative: Alternative?
    @State private var alternativeConnected = false
    @State private var showBackupPicker = false
    @State private var backup: Data?

    private var isConnecting: Bool { submission != nil || pasteRequest != nil }
    private var hasAddress: Bool { !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("配置链接")
                        .font(.subheadline.weight(.medium))
                    Text("粘贴后会直接连接；也可以手动输入链接。")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.secondary)
                    ZStack(alignment: .leading) {
                        if address.isEmpty {
                            Text("https://")
                                .foregroundStyle(AppTheme.tertiary)
                                .font(.system(size: AppTheme.fsSubtitle))
                        }
                        TextField("", text: Binding(
                            get: { address },
                            set: { value in
                                address = value
                                errorText = nil
                            }
                        ))
                    }
                    .focused($addressFocused)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.URL)
                    .submitLabel(.go)
                    .onSubmit { connect(address) }
                    .accessibilityLabel("配置链接")
                    .accessibilityIdentifier("onboarding-address")
                    .padding(.horizontal, 12)
                    .frame(minHeight: 46)
                    .background(AppTheme.surfaceRaised, in: .rect(cornerRadius: AppTheme.radiusControl))
                    .disabled(isConnecting)

                    if let errorText {
                        FormErrorBanner(text: errorText)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("onboarding-error")
                    }

                    connectionButton
                    alternativeActions
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .compatScrollDismissesKeyboard(.interactively)
            .navigationTitle("添加片源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark") {
                        cancelConnection()
                        dismiss()
                    }
                    .labelStyle(.iconOnly)
                }
            }
        }
        .compatPresentationDetents([.medium, .large])
        .compatPresentationDragIndicator(true)
        .onDisappear(perform: cancelConnection)
        .fullScreenCover(isPresented: $showScanner) {
            QRScannerScreen { code in
                if let link = ConfigListView.urlInside(text: code) {
                    address = link
                    errorText = nil
                } else {
                    errorText = "没有识别到配置链接，可以粘贴或手动输入。"
                }
            }
        }
        .sheet(item: $alternative, onDismiss: {
            if alternativeConnected { dismiss() }
        }) { method in
            switch method {
            case .cms: CMSConfigSheet(onAdded: { alternativeConnected = true })
            case .emby: EmbyConfigSheet(onAdded: { alternativeConnected = true })
            }
        }
        .fileImporter(isPresented: $showBackupPicker, allowedContentTypes: [.json], onCompletion: readBackup)
        .alert("恢复备份", isPresented: Binding(get: { backup != nil }, set: { if !$0 { backup = nil } })) {
            Button("恢复", role: .destructive) { restoreBackup() }
            Button("取消", role: .cancel) { backup = nil }
        } message: {
            Text("备份会替换本机的片源、收藏、历史与设置。")
        }
    }

    @ViewBuilder
    private var connectionButton: some View {
        if isConnecting {
            HStack(spacing: 8) {
                ProgressView().tint(.black)
                Text("正在连接…")
            }
            .modifier(QuickConnectionButtonChrome())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding-connecting")
        } else if hasAddress {
            Button {
                connect(address)
            } label: {
                Text(errorText == nil ? "连接片源" : "重试连接")
                    .modifier(QuickConnectionButtonChrome())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("onboarding-connect")
        } else {
            CompatPasteButton(payloadAction: loadPaste,
                              fallbackAction: pasteFromPasteboard)
                .labelStyle(QuickPasteLabelStyle())
                .buttonBorderShape(.roundedRectangle(radius: AppTheme.radiusControl))
                .tint(AppTheme.accent)
                .controlSize(.large)
                .frame(maxWidth: .infinity, minHeight: 48)
                .accessibilityLabel("粘贴并连接")
                .accessibilityIdentifier("onboarding-paste-connect")
        }
    }

    private var alternativeActions: some View {
        HStack(spacing: 24) {
            Button("扫码", systemImage: "qrcode.viewfinder") { showScanner = true }
            Menu("其他方式") {
                Button("Emby 服务器", systemImage: "server.rack") { alternative = .emby }
                Button("CMS 接口", systemImage: "curlybraces") { alternative = .cms }
                Button("恢复备份", systemImage: "arrow.down.doc") { showBackupPicker = true }
            }
        }
        .font(.subheadline.weight(.medium))
        .tint(AppTheme.accent)
        .frame(maxWidth: .infinity, minHeight: 44)
        .disabled(isConnecting)
    }

    private func loadPaste(_ providers: [NSItemProvider]) {
        guard !isConnecting, let provider = providers.first else { return }
        let request = UUID()
        pasteRequest = request
        addressFocused = false
        let receive: (String?) -> Void = { value in
            Task { @MainActor in
                guard pasteRequest == request else { return }
                pasteRequest = nil
                let delivered = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let pasted = delivered.isEmpty
                    ? UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string ?? ""
                    : delivered
                guard !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    errorText = "剪贴板里没有配置链接。"
                    return
                }
                connect(ConfigListView.urlInside(text: pasted) ?? pasted)
            }
        }
        if provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { link, _ in receive(link?.absoluteString) }
        } else {
            _ = provider.loadObject(ofClass: String.self) { text, _ in receive(text) }
        }
    }

    private func pasteFromPasteboard() {
        guard !isConnecting else { return }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-pasteURL"),
           arguments.indices.contains(index + 1) {
            connect(arguments[index + 1])
            return
        }
        #endif
        guard let text = CompatClipboardTextResolver.resolve(
            urlString: UIPasteboard.general.url?.absoluteString,
            plainText: UIPasteboard.general.string
        ) else {
            errorText = "剪贴板里没有配置链接。"
            return
        }
        connect(ConfigListView.urlInside(text: text) ?? text)
    }

    private func connect(_ input: String) {
        guard !isConnecting else { return }
        let link = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return }
        address = link
        addressFocused = false
        errorText = nil
        submission = Task {
            defer { submission = nil }
            do {
                try await store.connectTVBox(urlString: link)
                guard !Task.isCancelled else { return }
                let unchecked = store.lastConnectionSummary?.uncheckedSites ?? 0
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if unchecked > 0 {
                        dialogs.showToast("片源已添加，其余 \(unchecked) 个可在片源管理中检查",
                                          icon: "checkmark.circle.fill", level: .success)
                    } else {
                        dialogs.showToast("片源已添加", icon: "checkmark.circle.fill", level: .success)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                errorText = connectionMessage(error)
            }
        }
    }

    private func cancelConnection() {
        pasteRequest = nil
        submission?.cancel()
    }

    private func connectionMessage(_ error: Error) -> String {
        guard let issue = error as? RRVideoError else { return "无法保存片源，请重试。" }
        switch issue {
        case .invalidURL: return "链接格式有误，请重新检查。"
        case .transport(let code, _) where code == NSURLErrorTimedOut: return "连接超时，可以重试或修改链接。"
        case .transport: return "连接失败，请检查网络后重试。"
        case .http(let code, _): return "配置暂时无法访问（HTTP \(code)），请重试。"
        case .parse, .emptyResponse: return "未能识别配置，请检查链接。"
        default: return issue.localizedDescription
        }
    }

    private func readBackup(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            backup = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .userCancelled {
        } catch {
            errorText = "无法读取备份，请重新选择。"
        }
    }

    private func restoreBackup() {
        guard let backup else { return }
        self.backup = nil
        do {
            try store.importBackup(backup)
            dismiss()
        } catch {
            errorText = "无法恢复备份，请选择有效的 RR影视备份文件。"
        }
    }
}

private struct QuickConnectionButtonChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.headline)
            .foregroundStyle(AppTheme.onAccent)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(AppTheme.accent, in: .rect(cornerRadius: AppTheme.radiusControl))
    }
}

private struct QuickPasteLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
            Text("粘贴并连接")
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 表单基座

private struct ConfigFormShell<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(spacing: 16) { content }
                    .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }.foregroundStyle(AppTheme.secondary)
                }
            }
        }
        .compatPresentationDetents([.large])
    }
}

private struct FormErrorBanner: View {
    var text: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.yellow)
            Text(text)
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.text.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
            .fill(AppTheme.yellow.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
            .strokeBorder(AppTheme.yellow.opacity(0.28), lineWidth: 0.5))
    }
}

private struct FormField: View {
    var label: String
    var placeholder: String
    @Binding var text: String
    var secure: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: AppTheme.fsCaption, weight: .medium))
                .foregroundStyle(AppTheme.tertiary)
            Group {
                if secure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .font(.system(size: AppTheme.fsBody))
            .foregroundStyle(AppTheme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous).fill(AppTheme.controlBackground))
            .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous).strokeBorder(AppTheme.divider, lineWidth: 0.5))
        }
    }
}

private struct SubmitButton: View {
    var title: String
    var loading: Bool
    var enabled: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if loading { ProgressView().tint(.white) }
                Text(loading ? "处理中…" : title)
                    .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous).fill(enabled ? AppTheme.accent : AppTheme.tertiary))
        }
        .disabled(!enabled || loading)
        .pressable(0.98)
    }
}

// MARK: - TVBox 表单

private struct TVBoxConfigSheet: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var url = ""
    @State private var loading = false
    @State private var errorText = ""

    init(initialURL: String = "") {
        // 扫码进来的地址直接预填，省掉"扫完还要再粘一次"这一跳
        _url = State(initialValue: initialURL)
    }

    var body: some View {
        ConfigFormShell(title: "TVBox 订阅") {
            FormField(label: "配置地址", placeholder: "https://example.com/config.json", text: $url)
            FormField(label: "备注名称（可选）", placeholder: "例如：主力源", text: $name)
            SubmitButton(title: "导入配置", loading: loading,
                         enabled: !url.trimmingCharacters(in: .whitespaces).isEmpty) {
                Task { await submit() }
            }
            if !errorText.isEmpty { FormErrorBanner(text: errorText) }
            Text("支持明文、Base64 编码与 AES 加密的 TVBox 配置；多仓入口会自动使用第一个可用仓库，之后可在片源列表里切换。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
        }
    }

    private func submit() async {
        loading = true
        defer { loading = false }
        do {
            let result = try await store.importTVBox(urlString: url, displayName: name)
            switch result {
            case .imported(let configName):
                // 先收起 sheet，再把 toast 提到根视图，否则提示会被 sheet 挡住。
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    dialogs.showToast("已导入 \(configName)", icon: "checkmark.circle")
                }
            case .multiRepo(let configName, let reports):
                // 多仓：收起表单后弹逐仓摘要（几仓可用、几仓协议不支持、几仓是网页）。
                dismiss()
                let name = configName
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    let okCount = reports.filter { $0.succeeded }.count
                    dialogs.showToast("已导入 \(name) · \(reports.count) 个仓库中 \(okCount) 个可用",
                                      icon: "checkmark.circle")
                }
            case .repos:
                break
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct CMSConfigSheet: View {
    var onAdded: (() -> Void)?
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var url = ""
    @State private var errorText = ""
    @State private var submission: Task<Void, Never>?

    var body: some View {
        ConfigFormShell(title: "CMS 接口") {
            FormField(label: "接口地址", placeholder: "https://example.com/api.php/provide/vod", text: $url)
            FormField(label: "名称", placeholder: "例如：某某资源", text: $name)
            SubmitButton(title: errorText.isEmpty || onAdded == nil ? "添加" : "重试连接", loading: submission != nil,
                         enabled: !url.trimmingCharacters(in: .whitespaces).isEmpty) {
                guard submission == nil else { return }
                submission = Task { await submit() }
            }
            if !errorText.isEmpty { FormErrorBanner(text: errorText) }
            Text("自动识别 JSON / XML 接口；若接口需要特殊请求头，可在添加后于配置中调整。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
        }
        .onDisappear { submission?.cancel() }
    }

    private func submit() async {
        defer { submission = nil }
        errorText = ""
        do {
            if let onAdded {
                try await store.connectCMS(urlString: url, name: name)
                guard !Task.isCancelled else { return }
                onAdded()
            } else {
                try store.addCMSSource(name: name, apiURL: url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    dialogs.showToast("片源已添加", icon: "checkmark.circle")
                }
            }
            dismiss()
        } catch {
            if !Task.isCancelled { errorText = error.localizedDescription }
        }
    }
}

// MARK: - 编辑配置（2026-12-01）

/// 「编辑配置」弹窗：按**添加方式**决定可改哪些项。
///   · TVBox 订阅：名称 + 订阅地址（改地址会按导入同一套解析链重建源表）
///   · CMS 接口：名称 + 接口地址
///   · Emby 服务器：名称 + 服务器 / 用户名 / 密码 / 设备 ID（保存时重新登录）
///   · 内置片源：只有名称（地址来自 App 包，不可改）
private struct EditConfigSheet: View {
    var config: ConfigEntry

    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var address: String
    @State private var account: String
    @State private var password = ""
    @State private var deviceID = ""
    @State private var loading = false
    @State private var errorText = ""

    init(config: ConfigEntry) {
        self.config = config
        _name = State(initialValue: config.name)
        // 多仓配置的真实订阅地址在 repoURL（sourceURL 可能是当前仓的最终地址）。
        _address = State(initialValue: config.repoURL ?? config.sourceURL)
        if let site = config.sites.first(where: { $0.isEmby }) ?? config.sites.first {
            _account = State(initialValue: site.account)
            _deviceID = State(initialValue: site.deviceId)
        } else {
            _account = State(initialValue: "")
        }
    }

    private var isBuiltin: Bool { store.isBuiltinConfig(config) }
    private var isEmby: Bool { config.kind == .emby }
    private var addressLabel: String {
        switch config.kind {
        case .tvbox: return "订阅地址"
        case .cms: return "接口地址"
        default: return "服务器地址"
        }
    }

    private var addressPlaceholder: String {
        switch config.kind {
        case .tvbox: return "https://example.com/config.json"
        case .cms: return "https://example.com/api.php/provide/vod"
        default: return "https://emby.example.com:8920"
        }
    }

    private var canSubmit: Bool {
        if loading { return false }
        if isBuiltin { return !name.trimmingCharacters(in: .whitespaces).isEmpty }
        if isEmby {
            return !address.trimmingCharacters(in: .whitespaces).isEmpty
                && !account.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return !address.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        ConfigFormShell(title: "编辑配置") {
            FormField(label: "名称", placeholder: "配置名称", text: $name)

            if !isBuiltin {
                FormField(label: addressLabel, placeholder: addressPlaceholder, text: $address)
            }

            if isEmby {
                FormField(label: "用户名", placeholder: "账号", text: $account)
                FormField(label: "密码", placeholder: "留空表示不修改", text: $password, secure: true)
                FormField(label: "设备 ID（可选）", placeholder: "留空沿用当前设备 ID", text: $deviceID)
            }

            SubmitButton(title: "保存", loading: loading, enabled: canSubmit) {
                Task { await submit() }
            }
            if !errorText.isEmpty { FormErrorBanner(text: errorText) }

            Text(footnote)
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
        }
    }

    private var footnote: String {
        if isBuiltin {
            return "内置片源的地址随 App 包提供，不可修改；改名不影响收藏与历史。"
        }
        switch config.kind {
        case .tvbox:
            return "修改订阅地址后会重新拉取配置并重建片源列表；同名片源保留原有收藏与历史。"
        case .cms:
            return "修改接口地址只影响后续请求；当前配置下的收藏与历史按片源保留。"
        case .emby:
            return "保存时会用新的服务器与账号重新登录；密码留空则沿用当前密码。密码仅保存在本机 Keychain。"
        }
    }

    private func submit() async {
        loading = true
        defer { loading = false }
        do {
            switch config.kind {
            case .tvbox:
                if isBuiltin {
                    store.renameConfig(config.id, to: name)
                } else {
                    let result = try await store.updateTVBoxConfig(id: config.id,
                                                                   name: name, urlString: address)
                    if case .multiRepo(_, let reports) = result {
                        let ok = reports.filter { $0.succeeded }.count
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            dialogs.showToast("已更新 · \(reports.count) 个仓库中 \(ok) 个可用",
                                              icon: "checkmark.circle")
                        }
                        return
                    }
                }
            case .cms:
                store.updateCMSConfig(id: config.id, name: name, apiURL: address)
            case .emby:
                try await store.updateEmbyConfig(id: config.id, name: name, host: address,
                                                 account: account, password: password,
                                                 deviceIDOverride: deviceID)
            }
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                dialogs.showToast("已保存", icon: "checkmark.circle")
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Emby 表单

private struct EmbyConfigSheet: View {
    var onAdded: (() -> Void)?
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var host = ""
    @State private var account = ""
    @State private var password = ""
    @State private var deviceID = ""
    @State private var submission: Task<Void, Never>?
    @State private var errorText = ""

    var body: some View {
        ConfigFormShell(title: "Emby 服务器") {
            FormField(label: "服务器地址", placeholder: "https://emby.example.com:8920", text: $host)
            FormField(label: "用户名", placeholder: "账号", text: $account)
            FormField(label: "密码", placeholder: "密码", text: $password, secure: true)
            if onAdded == nil {
                FormField(label: "设备 ID（可选）", placeholder: "留空自动生成并保持稳定", text: $deviceID)
                FormField(label: "备注名称（可选）", placeholder: "例如：家庭影院", text: $name)
            }
            SubmitButton(title: "登录并添加", loading: submission != nil,
                         enabled: !host.isEmpty && !account.isEmpty) {
                guard submission == nil else { return }
                submission = Task { await submit() }
            }
            if !errorText.isEmpty { FormErrorBanner(text: errorText) }
            Text("Emby 密码仅保存在本机 Keychain。播放使用服务器返回的 DirectStreamUrl，不做转码。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
        }
        .onDisappear { submission?.cancel() }
    }

    private func submit() async {
        defer { submission = nil }
        errorText = ""
        do {
            try await store.addEmby(name: name, host: host, account: account,
                                    password: password, deviceIDOverride: deviceID)
            guard !Task.isCancelled else { return }
            onAdded?()
            dismiss()
            if onAdded == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    dialogs.showToast("Emby 已连接", icon: "checkmark.circle")
                }
            }
        } catch {
            if !Task.isCancelled { errorText = error.localizedDescription }
        }
    }
}
