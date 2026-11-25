import SwiftUI
import Combine

struct ToastItem: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var icon: String?
}

struct AlertAction: Identifiable {
    let id = UUID()
    var title: String
    var destructive: Bool = false
    var action: () -> Void
}

struct AlertItem: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var actions: [AlertAction]
}

struct PromptItem: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var placeholder: String
    var initial: String
    var secure: Bool
    var confirmTitle: String
    var onSubmit: (String) -> Void
}

@MainActor
final class DialogCenter: ObservableObject {
    @Published var toast: ToastItem?
    @Published var alert: AlertItem?
    @Published var prompt: PromptItem?

    private var toastTask: Task<Void, Never>?

    func showToast(_ text: String, icon: String? = nil) {
        toastTask?.cancel()
        let item = ToastItem(text: text, icon: icon)
        withAnimation(.easeOut(duration: 0.18)) { toast = item }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self?.toast?.id == item.id else { return }
                withAnimation(.easeIn(duration: 0.18)) { self?.toast = nil }
            }
        }
    }

    func showAlert(title: String, message: String,
                   confirmTitle: String = "知道了", destructive: Bool = false,
                   cancelTitle: String? = nil,
                   onConfirm: (() -> Void)? = nil) {
        var actions: [AlertAction] = []
        if let cancelTitle {
            actions.append(AlertAction(title: cancelTitle, action: {}))
        }
        actions.append(AlertAction(title: confirmTitle, destructive: destructive, action: onConfirm ?? {}))
        withAnimation(.easeOut(duration: 0.18)) {
            alert = AlertItem(title: title, message: message, actions: actions)
        }
    }

    func confirm(title: String, message: String, destructive: Bool = true,
                 confirmTitle: String = "确定", cancelTitle: String = "取消",
                 onConfirm: @escaping () -> Void) {
        withAnimation(.easeOut(duration: 0.18)) {
            alert = AlertItem(title: title, message: message, actions: [
                AlertAction(title: cancelTitle, action: {}),
                AlertAction(title: confirmTitle, destructive: destructive, action: onConfirm)
            ])
        }
    }

    func showPrompt(title: String, message: String = "", placeholder: String = "",
                    initial: String = "", secure: Bool = false, confirmTitle: String = "确定",
                    onSubmit: @escaping (String) -> Void) {
        withAnimation(.easeOut(duration: 0.18)) {
            prompt = PromptItem(title: title, message: message, placeholder: placeholder,
                                initial: initial, secure: secure, confirmTitle: confirmTitle,
                                onSubmit: onSubmit)
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        withAnimation(.easeIn(duration: 0.15)) { toast = nil }
    }
}

// MARK: - 弹层容器

struct DialogOverlay: View {
    @EnvironmentObject private var dialogs: DialogCenter

    var body: some View {
        ZStack {
            if let alert = dialogs.alert {
                Color.black.opacity(0.42).ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture { dismissAlert() }
                AlertCard(item: alert) { dismissAlert() }
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
            if let prompt = dialogs.prompt {
                Color.black.opacity(0.42).ignoresSafeArea()
                    .transition(.opacity)
                PromptCard(item: prompt) { dismissPrompt() }
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
            if let toast = dialogs.toast {
                VStack {
                    Spacer()
                    ToastView(text: toast.text, icon: toast.icon)
                        .padding(.bottom, 110)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: dialogs.alert?.id)
        .animation(.easeOut(duration: 0.2), value: dialogs.prompt?.id)
        .animation(.easeOut(duration: 0.2), value: dialogs.toast?.id)
    }

    private func dismissAlert() {
        withAnimation(.easeIn(duration: 0.15)) { dialogs.alert = nil }
    }

    private func dismissPrompt() {
        withAnimation(.easeIn(duration: 0.15)) { dialogs.prompt = nil }
    }
}

private struct AlertCard: View {
    var item: AlertItem
    var dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text(item.title)
                    .font(.system(size: AppTheme.fsTitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                if !item.message.isEmpty {
                    Text(item.message)
                        .font(.system(size: AppTheme.fsBody))
                        .foregroundStyle(AppTheme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 22)
            .padding(.bottom, 20)

            Divider().overlay(AppTheme.divider)

            HStack(spacing: 0) {
                ForEach(item.actions) { action in
                    Button {
                        dismiss()
                        action.action()
                    } label: {
                        Text(action.title)
                            .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                            .foregroundStyle(action.destructive ? AppTheme.red : AppTheme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if action.id != item.actions.last?.id {
                        Divider().frame(height: 44).overlay(AppTheme.divider)
                    }
                }
            }
        }
        .frame(width: 290)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AppTheme.surface))
        .shadow(color: .black.opacity(0.28), radius: 30, y: 12)
    }
}

private struct PromptCard: View {
    var item: PromptItem
    var dismiss: () -> Void
    @State private var text: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.system(size: AppTheme.fsTitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                if !item.message.isEmpty {
                    Text(item.message)
                        .font(.system(size: AppTheme.fsBody))
                        .foregroundStyle(AppTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Group {
                if item.secure {
                    SecureField(item.placeholder, text: $text)
                } else {
                    TextField(item.placeholder, text: $text)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.system(size: AppTheme.fsSubtitle))
            .foregroundStyle(AppTheme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.surfaceRaised))

            HStack(spacing: 10) {
                Button("取消") { dismiss() }
                    .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                    .foregroundStyle(AppTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 9).fill(AppTheme.surfaceRaised))
                    .pressable(0.97)
                Button(item.confirmTitle) {
                    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    dismiss()
                    item.onSubmit(value)
                }
                .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 9).fill(AppTheme.accent))
                .pressable(0.97)
            }
        }
        .padding(20)
        .frame(width: 320)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AppTheme.surface))
        .shadow(color: .black.opacity(0.28), radius: 30, y: 12)
        .onAppear { text = item.initial }
    }
}
