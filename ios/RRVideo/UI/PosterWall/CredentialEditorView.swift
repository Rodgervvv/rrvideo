import SwiftUI

/// 外部凭据录入页（TMDB / Trakt 共用）。
///
/// 流程固定为「输入 → 验证 → 才能保存」：
///   · 点「验证」打最便宜的公开端点；
///   · 200 → 通过，保存按钮可用；
///   · 401/403 → 明确无效，保存按钮保持禁用；
///   · 超时 / DNS → 标为「无法连接」，**允许保存**（凭据本身无法判定对错，
///     国内网络下 TMDB 经常整体不可达；不给保存会让用户无从下手）。
///
/// 已有凭据时打开页面会自动验证一次，状态直接显示。
struct CredentialEditorView: View {
    enum Service: String, CaseIterable, Identifiable {
        case tmdb, trakt
        var id: String { rawValue }
        var title: String { self == .tmdb ? "TMDB 凭据" : "Trakt Client ID" }
        var footnote: String {
            switch self {
            case .tmdb:
                return "TMDB 只需要填一个：v3 API Key 或 v4 读访问令牌（自动识别）。\n凭据只保存在本机 Keychain，不写入备份。"
            case .trakt:
                return "Trakt 公开接口只需要 Client ID（不需要 OAuth）。\n在 trakt.tv 的 API 应用页注册应用后，于「Client ID」一栏复制。"
            }
        }
        var placeholder: String {
            self == .tmdb ? "粘贴 API Key 或读访问令牌" : "粘贴 Client ID"
        }
    }

    var service: Service
    /// 当前已保存的值（为空表示未配置）。
    var currentValue: String
    /// 回调：保存（空串表示清除）。
    var onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var text: String
    @State private var check: CredentialCheck?
    @State private var isChecking = false
    /// 这次校验是否针对「当前输入框内容」；输入一改就重置，防止拿旧结果保存新值。
    @State private var checkedText: String?

    init(service: Service, currentValue: String, onSave: @escaping (String) -> Void) {
        self.service = service
        self.currentValue = currentValue
        self.onSave = onSave
        _text = State(initialValue: currentValue)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isDirty: Bool { trimmed != currentValue }
    private var canSave: Bool {
        if trimmed.isEmpty { return true }           // 清除始终允许
        guard !isChecking, checkedText == trimmed, let check else { return false }
        return check.isAccepted || !isReachable(check)
    }
    private func isReachable(_ check: CredentialCheck) -> Bool {
        if case .unreachable = check { return false }
        return true
    }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(service.footnote)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.secondary)
                        .lineSpacing(3)

                    VStack(alignment: .leading, spacing: 8) {
                        CompatMultilineTextField(placeholder: service.placeholder,
                                                 text: $text)
                            .font(.system(size: AppTheme.fsBody, design: .monospaced))
                            .foregroundStyle(AppTheme.text)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                                    .fill(AppTheme.surface)
                            )
                            // 输入一改就作废上一次校验结果，避免「验的是旧值、存的是新值」。
                            .onChangeCompat(of: text) { _ in
                                check = nil
                                checkedText = nil
                            }

                        HStack(spacing: 8) {
                            Button {
                                Task { await verify() }
                            } label: {
                                HStack(spacing: 6) {
                                    if isChecking {
                                        ProgressView().controlSize(.mini).tint(AppTheme.accent)
                                    }
                                    Text(isChecking ? "验证中…" : "验证")
                                        .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                                }
                                .foregroundStyle(AppTheme.accent)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(AppTheme.accentSoft))
                            }
                            .buttonStyle(PressScaleButtonStyle(scale: 0.94))
                            .disabled(isChecking || trimmed.isEmpty)
                            .opacity(trimmed.isEmpty ? 0.5 : 1)

                            if let check {
                                statusView(check)
                            }
                            Spacer(minLength: 0)
                        }
                    }

                    if !currentValue.isEmpty {
                        Text("当前已保存的凭据…\(String(currentValue.suffix(6)))")
                            .font(.system(size: AppTheme.fsBadge))
                            .foregroundStyle(AppTheme.tertiary)
                    }
                }
                .padding(20)
            }
        }
        .navigationTitle(service.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("保存") {
                    onSave(trimmed)
                    dismiss()
                }
                .disabled(!isDirty || !canSave)
            }
            ToolbarItem(placement: .topBarLeading) {
                if !currentValue.isEmpty {
                    Button("清除", role: .destructive) {
                        onSave("")
                        dismiss()
                    }
                    .foregroundStyle(AppTheme.red)
                }
            }
        }
        .task {
            // 已有凭据：打开即验证一次，状态直接可见。
            if !currentValue.isEmpty { await verify() }
        }
    }

    @ViewBuilder
    private func statusView(_ check: CredentialCheck) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon(for: check))
                .font(.system(size: 12, weight: .semibold))
            Text(check.message)
                .font(.system(size: AppTheme.fsCaption))
                .lineLimit(2)
        }
        .foregroundStyle(tint(for: check))
    }

    private func icon(for check: CredentialCheck) -> String {
        switch check {
        case .valid: return "checkmark.circle.fill"
        case .invalid: return "xmark.circle.fill"
        case .unreachable: return "wifi.exclamationmark"
        }
    }

    private func tint(for check: CredentialCheck) -> Color {
        switch check {
        case .valid: return AppTheme.green
        case .invalid: return AppTheme.red
        case .unreachable: return AppTheme.yellow
        }
    }

    private func verify() async {
        guard !trimmed.isEmpty else { return }
        isChecking = true
        let value = trimmed
        let result: CredentialCheck
        switch service {
        case .tmdb:
            result = await CredentialValidator.tmdb(
                TMDBProvider.Credential(value: value, kind: TMDBProvider.Credentials.kind(of: value)))
        case .trakt:
            result = await CredentialValidator.trakt(clientID: value)
        }
        isChecking = false
        // 只接受与当前输入一致的校验结果。
        guard value == trimmed else { return }
        check = result
        checkedText = value
    }
}
