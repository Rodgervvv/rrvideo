import SwiftUI
import Combine

// MARK: - 全局提示体系（2026-11-29 规范化）
//
// 全 App 只保留三种「向用户说话」的形式，样式统一：
//
// | 级别 | 形式 | 用在哪 |
// |---|---|---|
// | toast | `ToastView` 胶囊（页面底部居中 / 播放器顶部），2.2s 自动消失 | 瞬时、无需决策的反馈：已复制、已切换、已清空… |
// | 弹窗 | **系统 `.alert`**（本文件统一托管 `showAlert`/`confirm`/`showPrompt`） | 需要用户做决定：删除确认、导入确认、重命名输入… |
// | 通知/状态纽 | 页面内持久胶囊（`AdSkipTipPill`、投屏徽标等） | 持续状态：广告跳过中、正在投屏… |
//
// ★弹窗一律用系统 alert：横竖屏、深色模式、动态字体、VoiceOver、旋转转场全部由系统适配，
//   不再自绘 AlertCard（旧自绘卡片在旋转/横屏下需要手工处理，且和播放器里的系统弹窗两套样式）。
// ★播放器（fullScreenCover）与 sheet 会盖住本文件的 DialogOverlay，
//   所以播放器内的 toast 由 `PlayerScreen` 用**同一个 ToastView** 自行渲染（位置在顶部）。
// ★AlertItem 的动作最多 2 个（取消 + 确认）：系统 alert 的按钮由静态 builder 构造，
//   当前全仓用量（showAlert=1 个按钮 / confirm=2 个按钮）都满足。

struct ToastItem: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var icon: String?
    var level: ToastLevel = .info
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    static func == (lhs: ToastItem, rhs: ToastItem) -> Bool {
        lhs.id == rhs.id
    }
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

    func showToast(_ text: String, icon: String? = nil, level: ToastLevel = .info,
                   actionTitle: String? = nil, action: (() -> Void)? = nil) {
        toastTask?.cancel()
        let item = ToastItem(text: text, icon: icon, level: level,
                             actionTitle: actionTitle, action: action)
        withAnimation(.easeOut(duration: 0.18)) { toast = item }
        toastTask = Task { [weak self] in
            let delay: UInt64 = actionTitle == nil ? 2_200_000_000 : 4_500_000_000
            try? await Task.sleep(nanoseconds: delay)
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

/// 全局弹层：toast 胶囊 + 统一托管的**系统弹窗**（alert / 带输入框的 prompt）。
///
/// 两个 `.alert` 必须挂在**两个不同的视图节点**上（同一节点挂两个会互相顶掉）：
/// alert 挂 toast 层，prompt 挂一个透明的基础层。
struct DialogOverlay: View {
    @EnvironmentObject private var dialogs: DialogCenter
    /// prompt 输入内容（系统 alert 里的 TextField 需要外部状态承接）。
    @State private var promptText = ""

    var body: some View {
        ZStack {
            toastLayer
                .alert(dialogs.alert?.title ?? "",
                       isPresented: Binding(
                           get: { dialogs.alert != nil },
                           set: { if !$0 { dialogs.alert = nil } })
                ) {
                    alertButtons
                } message: {
                    Text(dialogs.alert?.message ?? "")
                }

            promptBase
        }
        .animation(.easeOut(duration: 0.2), value: dialogs.toast?.id)
        .onChangeCompat(of: dialogs.prompt?.id) { _ in
            promptText = dialogs.prompt?.initial ?? ""
        }
    }

    private var toastLayer: some View {
        ZStack {
            if let toast = dialogs.toast {
                VStack {
                    Spacer()
                    ToastView(text: toast.text,
                              icon: toast.icon,
                              level: toast.level,
                              actionTitle: toast.actionTitle,
                              action: toast.action.map { action in
                                  {
                                      dialogs.dismissToast()
                                      action()
                                  }
                              })
                        .padding(.bottom, 110)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .allowsHitTesting(toast.action != nil)
            }
        }
    }

    /// prompt 宿主：透明、不可交互，只作为第二个系统 alert 的挂载节点。
    private var promptBase: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .alert(dialogs.prompt?.title ?? "",
                   isPresented: Binding(
                       get: { dialogs.prompt != nil },
                       set: { if !$0 { dialogs.prompt = nil } })
            ) {
                TextField(dialogs.prompt?.placeholder ?? "", text: $promptText)
                Button("取消", role: .cancel) {}
                Button(dialogs.prompt?.confirmTitle ?? "确定") {
                    let item = dialogs.prompt
                    let value = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
                    dialogs.prompt = nil
                    item?.onSubmit(value)
                }
            } message: {
                Text(dialogs.prompt?.message ?? "")
            }
    }

    /// 系统 alert 的按钮：最多 2 个（取消 + 确认），1 个时按默认按钮。
    @ViewBuilder
    private var alertButtons: some View {
        if let actions = dialogs.alert?.actions {
            if actions.count >= 2 {
                Button(actions[0].title, role: .cancel) { actions[0].action() }
                Button(actions[1].title,
                       role: actions[1].destructive ? .destructive : nil) { actions[1].action() }
            } else if let only = actions.first {
                Button(only.title,
                       role: only.destructive ? .destructive : nil) { only.action() }
            }
        }
    }
}
