import SwiftUI

struct ConfigListView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var router: AppRouter

    @State private var showTVBox = false
    @State private var showCMS = false
    @State private var showEmby = false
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
                    explainSection
                }
                .padding(.vertical, 16)
                .padding(.bottom, 30)
            }
        }
        .navigationTitle("片源与配置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(AppTheme.background, for: .navigationBar)
        .sheet(isPresented: $showTVBox) { TVBoxConfigSheet(initialURL: scannedURL) }
        .sheet(isPresented: $showCMS) { CMSConfigSheet() }
        .sheet(isPresented: $showEmby) { EmbyConfigSheet() }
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
        // footer 明确告诉人「右侧箭头能进单个片源」——
        // 内置源要能改名/删除这件事，不给提示基本发现不了（用户 2026-11-26 提的正是这个）。
        SettingsGroup(title: "已添加（\(store.configs.count)）",
                      footer: "点右侧箭头查看该配置下的每个片源：可改名、改接口、关闭搜索、删除，内置源也一样。") {
            ForEach(Array(store.configs.enumerated()), id: \.element.id) { index, config in
                configRow(config)
                if index < store.configs.count - 1 { RowDivider() }
            }
        }
    }

    private func configRow(_ config: ConfigEntry) -> some View {
        let active = config.id == store.activeConfigID
        return HStack(spacing: 8) {
            // 点主体 = 切换到这个配置；点右侧箭头 = 进片源清单（改名/删源/恢复内置源）。
            // 两件事都要常用，所以拆成并排两个按钮，而不是让其中一个藏进长按菜单。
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

            Button {
                router.push(.sources(config.id))
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.tertiary)
                    .frame(width: 30, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看 \(config.name) 的片源列表")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contextMenu {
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

// MARK: - 表单基座

private struct ConfigFormShell<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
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
        .presentationDetents([.large])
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
            .background(RoundedRectangle(cornerRadius: 9).fill(AppTheme.surface))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(AppTheme.divider, lineWidth: 0.5))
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
            .background(RoundedRectangle(cornerRadius: 10).fill(enabled ? AppTheme.accent : AppTheme.tertiary))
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
    @State private var repos: [ConfigRepo] = []

    init(initialURL: String = "") {
        // 扫码进来的地址直接预填，省掉"扫完还要再粘一次"这一跳
        _url = State(initialValue: initialURL)
    }

    var body: some View {
        ConfigFormShell(title: "TVBox 订阅") {
            if repos.isEmpty {
                FormField(label: "配置地址", placeholder: "https://example.com/config.json", text: $url)
                FormField(label: "备注名称（可选）", placeholder: "例如：主力源", text: $name)
                SubmitButton(title: "导入配置", loading: loading,
                             enabled: !url.trimmingCharacters(in: .whitespaces).isEmpty) {
                    Task { await submit() }
                }
                Text("支持明文、Base64 编码与 AES 加密（key 在地址参数中）的 TVBox 配置；多仓入口会让你选择具体仓库。")
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
            } else {
                Text("该地址包含 \(repos.count) 个仓库，请选择要导入的一个：")
                    .font(.system(size: AppTheme.fsBody))
                    .foregroundStyle(AppTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 0) {
                    ForEach(Array(repos.enumerated()), id: \.element.id) { index, repo in
                        Button {
                            Task { await importRepo(repo) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(repo.name)
                                        .font(.system(size: AppTheme.fsBody, weight: .medium))
                                        .foregroundStyle(AppTheme.text)
                                    Text(repo.url)
                                        .font(.system(size: AppTheme.fsBadge))
                                        .foregroundStyle(AppTheme.tertiary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if loading {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(AppTheme.tertiary)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < repos.count - 1 { RowDivider() }
                    }
                }
                .background(RoundedRectangle(cornerRadius: AppTheme.radius).fill(AppTheme.surface))
                Button("重新输入地址") { repos = [] }
                    .font(.system(size: AppTheme.fsLabel))
                    .foregroundStyle(AppTheme.tertiary)
            }
        }
    }

    private func submit() async {
        loading = true
        defer { loading = false }
        do {
            let result = try await store.importTVBox(urlString: url, displayName: name)
            switch result {
            case .imported(let configName):
                dialogs.showToast("已导入 \(configName)", icon: "checkmark.circle")
                dismiss()
            case .repos(let list):
                repos = list
            }
        } catch {
            dialogs.showAlert(title: "导入失败", message: error.localizedDescription)
        }
    }

    private func importRepo(_ repo: ConfigRepo) async {
        loading = true
        defer { loading = false }
        do {
            let configName = try await store.importRepo(repo, displayName: name.isEmpty ? repo.name : name)
            dialogs.showToast("已导入 \(configName)", icon: "checkmark.circle")
            dismiss()
        } catch {
            dialogs.showAlert(title: "导入失败", message: error.localizedDescription)
        }
    }
}

private struct CMSConfigSheet: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var url = ""

    var body: some View {
        ConfigFormShell(title: "CMS 接口") {
            FormField(label: "接口地址", placeholder: "https://example.com/api.php/provide/vod", text: $url)
            FormField(label: "名称", placeholder: "例如：某某资源", text: $name)
            SubmitButton(title: "添加", loading: false,
                         enabled: !url.trimmingCharacters(in: .whitespaces).isEmpty) {
                do {
                    try store.addCMSSource(name: name, apiURL: url)
                    dialogs.showToast("片源已添加", icon: "checkmark.circle")
                    dismiss()
                } catch {
                    dialogs.showAlert(title: "添加失败", message: error.localizedDescription)
                }
            }
            Text("自动识别 JSON / XML 接口；若接口需要特殊请求头，可在添加后于配置中调整。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
        }
    }
}

// MARK: - Emby 表单

private struct EmbyConfigSheet: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var host = ""
    @State private var account = ""
    @State private var password = ""
    @State private var deviceID = ""
    @State private var loading = false

    var body: some View {
        ConfigFormShell(title: "Emby 服务器") {
            FormField(label: "服务器地址", placeholder: "https://emby.example.com:8920", text: $host)
            FormField(label: "用户名", placeholder: "账号", text: $account)
            FormField(label: "密码", placeholder: "密码", text: $password, secure: true)
            FormField(label: "设备 ID（可选）", placeholder: "留空自动生成并保持稳定", text: $deviceID)
            FormField(label: "备注名称（可选）", placeholder: "例如：家庭影院", text: $name)
            SubmitButton(title: "登录并添加", loading: loading,
                         enabled: !host.isEmpty && !account.isEmpty) {
                Task { await submit() }
            }
            Text("Emby 密码仅保存在本机 Keychain。播放使用服务器返回的 DirectStreamUrl，不做转码。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
        }
    }

    private func submit() async {
        loading = true
        defer { loading = false }
        do {
            try await store.addEmby(name: name, host: host, account: account,
                                    password: password, deviceIDOverride: deviceID)
            dialogs.showToast("Emby 已连接", icon: "checkmark.circle")
            dismiss()
        } catch {
            dialogs.showAlert(title: "连接失败", message: error.localizedDescription)
        }
    }
}
