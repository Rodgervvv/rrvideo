import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum CompatibilityPolicy {
    static let forceLegacyUI = ProcessInfo.processInfo.arguments.contains("-forceLegacyUI")
}

enum CompatClipboardTextResolver {
    static func resolve(urlString: String?, plainText: String?) -> String? {
        let raw = urlString ?? plainText ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct CompatNavigationStack<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            NavigationStack {
                content()
            }
        } else {
            NavigationView {
                content()
            }
            .navigationViewStyle(.stack)
        }
    }
}

struct CompatRouteStack<Root: View>: View {
    @Binding var path: [Route]
    private let root: () -> Root

    init(path: Binding<[Route]>, @ViewBuilder root: @escaping () -> Root) {
        _path = path
        self.root = root
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            NavigationStack(path: $path) {
                root()
                    .navigationDestination(for: Route.self) { route in
                        RouteDestination(route: route)
                    }
            }
        } else {
            NavigationView {
                root()
                    .background(
                        NavigationLink(
                            isActive: Binding(
                                get: { !path.isEmpty },
                                set: { active in
                                    if !active {
                                        path.removeAll()
                                    }
                                }
                            ),
                            destination: {
                                LegacyRouteNode(path: $path, index: 0)
                            },
                            label: { EmptyView() }
                        )
                        .frame(width: 0, height: 0)
                        .hidden()
                        .accessibilityHidden(true)
                    )
            }
            .navigationViewStyle(.stack)
        }
    }
}

private struct LegacyRouteNode: View {
    @Binding var path: [Route]
    let index: Int

    @ViewBuilder
    var body: some View {
        if index < path.count {
            RouteDestination(route: path[index])
                .background(
                    NavigationLink(
                        isActive: Binding(
                            get: { index + 1 < path.count },
                            set: { active in
                                guard !active, index + 1 < path.count else { return }
                                path.removeSubrange((index + 1)..<path.count)
                            }
                        ),
                        destination: {
                            LegacyRouteNode(path: $path, index: index + 1)
                        },
                        label: { EmptyView() }
                    )
                    .frame(width: 0, height: 0)
                    .hidden()
                    .accessibilityHidden(true)
                )
        } else {
            EmptyView()
        }
    }
}

private struct CompatOnChangeModifier<Value: Equatable>: ViewModifier {
    let value: Value
    let action: (Value) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *), !CompatibilityPolicy.forceLegacyUI {
            content.onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            content.onChange(of: value, perform: action)
        }
    }
}

extension View {
    func onChangeCompat<Value: Equatable>(
        of value: Value,
        perform action: @escaping (Value) -> Void
    ) -> some View {
        modifier(CompatOnChangeModifier(value: value, action: action))
    }

    @ViewBuilder
    func compatToolbarTitleDisplayMode(_ mode: CompatToolbarTitleDisplayMode) -> some View {
        if #available(iOS 17.0, *), !CompatibilityPolicy.forceLegacyUI {
            switch mode {
            case .inline:
                toolbarTitleDisplayMode(.inline)
            case .inlineLarge:
                toolbarTitleDisplayMode(.inlineLarge)
            }
        } else {
            navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    func compatToolbarBackgroundHidden() -> some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            toolbarBackground(.hidden, for: .navigationBar)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatPresentationDetents(_ detents: Set<CompatPresentationDetent>) -> some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            presentationDetents(Set(detents.map { $0.systemDetent }))
        } else {
            self
        }
    }

    @ViewBuilder
    func compatPresentationDragIndicator(_ visible: Bool) -> some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            presentationDragIndicator(visible ? .visible : .hidden)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatPresentationBackground<Background: View>(
        @ViewBuilder background: () -> Background
    ) -> some View {
        if #available(iOS 16.4, *), !CompatibilityPolicy.forceLegacyUI {
            presentationBackground {
                background()
            }
        } else {
            self.background(background())
        }
    }

    @ViewBuilder
    func compatScrollBounceBehaviorBasedOnSize() -> some View {
        if #available(iOS 16.4, *), !CompatibilityPolicy.forceLegacyUI {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatScrollDisabled(_ disabled: Bool) -> some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            scrollDisabled(disabled)
        } else {
            allowsHitTesting(!disabled)
        }
    }

    @ViewBuilder
    func compatScrollClipDisabled() -> some View {
        if #available(iOS 17.0, *), !CompatibilityPolicy.forceLegacyUI {
            scrollClipDisabled()
        } else {
            self
        }
    }

    @ViewBuilder
    func compatDefaultScrollAnchorCenter() -> some View {
        if #available(iOS 17.0, *), !CompatibilityPolicy.forceLegacyUI {
            defaultScrollAnchor(.center)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatScrollContentBackgroundHidden() -> some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            scrollContentBackground(.hidden)
        } else {
            background(
                LegacyScrollConfigurationProbe(
                    dismissMode: nil,
                    clearBackground: true
                )
            )
        }
    }

    @ViewBuilder
    func compatScrollDismissesKeyboard(_ mode: CompatScrollDismissMode) -> some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            switch mode {
            case .immediately:
                scrollDismissesKeyboard(.immediately)
            case .interactively:
                scrollDismissesKeyboard(.interactively)
            }
        } else {
            background(
                LegacyScrollConfigurationProbe(
                    dismissMode: mode.systemMode,
                    clearBackground: false
                )
            )
        }
    }

    @ViewBuilder
    func compatMenuOrderFixed() -> some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            menuOrder(.fixed)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatPersistentSystemOverlays(_ visible: Bool) -> some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            persistentSystemOverlays(visible ? .visible : .hidden)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatPresentationPopoverAdaptation() -> some View {
        if #available(iOS 16.4, *), !CompatibilityPolicy.forceLegacyUI {
            presentationCompactAdaptation(.popover)
        } else {
            self
        }
    }
}

enum CompatToolbarTitleDisplayMode {
    case inline
    case inlineLarge
}

enum CompatPresentationDetent: Hashable {
    case medium
    case large

    @available(iOS 16.0, *)
    var systemDetent: PresentationDetent {
        switch self {
        case .medium: return .medium
        case .large: return .large
        }
    }
}

enum CompatScrollDismissMode {
    case immediately
    case interactively

    var systemMode: UIScrollView.KeyboardDismissMode {
        switch self {
        case .immediately: return .onDrag
        case .interactively: return .interactive
        }
    }
}

enum CompatPopoverPresentation {
    static var usesSheetFallback: Bool {
        if #available(iOS 16.4, *), !CompatibilityPolicy.forceLegacyUI {
            return false
        }
        return true
    }
}

private struct LegacyScrollConfigurationProbe: UIViewRepresentable {
    var dismissMode: UIScrollView.KeyboardDismissMode?
    var clearBackground: Bool

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.dismissMode = dismissMode
        view.clearBackground = clearBackground
        view.scheduleConfigure()
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.dismissMode = dismissMode
        uiView.clearBackground = clearBackground
        uiView.scheduleConfigure()
    }

    final class ProbeView: UIView {
        var dismissMode: UIScrollView.KeyboardDismissMode?
        var clearBackground = false
        private var configureScheduled = false

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            scheduleConfigure()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleConfigure()
        }

        func scheduleConfigure() {
            guard !configureScheduled else { return }
            configureScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.configureScheduled = false
                self.configureScrollView()
            }
        }

        private func configureScrollView() {
            guard let scrollView = nearestScrollView() else { return }
            if let dismissMode {
                scrollView.keyboardDismissMode = dismissMode
            }
            if clearBackground {
                scrollView.backgroundColor = .clear
                scrollView.isOpaque = false
                if let table = scrollView as? UITableView {
                    table.backgroundView = nil
                }
                if let collection = scrollView as? UICollectionView {
                    collection.backgroundView = nil
                }
            }
        }

        private func nearestScrollView() -> UIScrollView? {
            var current: UIView? = self
            while let node = current {
                if let scrollView = node as? UIScrollView {
                    return scrollView
                }
                if let found = Self.firstScrollView(in: node.subviews, excluding: self) {
                    return found
                }
                current = node.superview
            }
            return nil
        }

        private static func firstScrollView(in views: [UIView], excluding excluded: UIView) -> UIScrollView? {
            for view in views where view !== excluded {
                if let scrollView = view as? UIScrollView {
                    return scrollView
                }
                if let nested = firstScrollView(in: view.subviews, excluding: excluded) {
                    return nested
                }
            }
            return nil
        }
    }
}

struct CompatPasteButton: View {
    var payloadAction: ([NSItemProvider]) -> Void
    var fallbackAction: () -> Void

    @ViewBuilder
    var body: some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            PasteButton(
                supportedContentTypes: [.url, .plainText],
                payloadAction: payloadAction
            )
        } else {
            Button(action: fallbackAction) {
                Label("粘贴并连接", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

struct CompatMultilineTextField: View {
    let placeholder: String
    @Binding var text: String

    @ViewBuilder
    var body: some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(2...4)
        } else {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(AppTheme.tertiary)
                        .padding(.top, 6)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                LegacyTextView(text: $text)
            }
            .frame(minHeight: 72, maxHeight: 92)
        }
    }
}

private struct LegacyTextView: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.isOpaque = false
        view.textColor = UIColor(AppTheme.text)
        view.font = UIFont.monospacedSystemFont(ofSize: AppTheme.fsBody, weight: .regular)
        view.textContainerInset = UIEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
        view.keyboardType = .asciiCapable
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.text = text
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        private var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
        }
    }
}

private struct CompatContainerWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct CompatChipFlow: View {
    struct Item {
        var title: String
        var isSelected: Bool
        var action: () -> Void
    }

    var spacing: CGFloat = 8
    var items: [Item]

    @ViewBuilder
    var body: some View {
        if #available(iOS 16.0, *), !CompatibilityPolicy.forceLegacyUI {
            FlowLayout(spacing: spacing) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    ChipView(title: item.title,
                             isSelected: item.isSelected,
                             action: item.action)
                }
            }
        } else {
            LegacyChipFlow(items: items, spacing: spacing)
        }
    }
}

private struct LegacyChipFlow: View {
    var items: [CompatChipFlow.Item]
    var spacing: CGFloat
    @State private var containerWidth: CGFloat = 320

    var body: some View {
        let layout = makeLayout(width: max(1, containerWidth))
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    ChipView(title: item.title,
                             isSelected: item.isSelected,
                             action: item.action)
                        .fixedSize()
                        .offset(x: layout.frames[index].minX,
                                y: layout.frames[index].minY)
                }
            }
            .frame(width: geometry.size.width,
                   height: geometry.size.height,
                   alignment: .topLeading)
        }
        .frame(height: layout.height)
        .background(
            GeometryReader { geometry in
                Color.clear.preference(
                    key: CompatContainerWidthKey.self,
                    value: geometry.size.width
                )
            }
        )
        .onPreferenceChange(CompatContainerWidthKey.self) { width in
            let normalized = max(1, width)
            if abs(normalized - containerWidth) > 0.5 {
                containerWidth = normalized
            }
        }
    }

    private func makeLayout(width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for item in items {
            let size = chipSize(for: item)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (frames, items.isEmpty ? 0 : y + rowHeight)
    }

    private func chipSize(for item: CompatChipFlow.Item) -> CGSize {
        let weight: UIFont.Weight = item.isSelected ? .semibold : .regular
        let font = UIFont.systemFont(ofSize: AppTheme.fsSubtitle, weight: weight)
        let measured = (item.title as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: ceil(measured) + 29,
                      height: ceil(font.lineHeight) + 15)
    }
}
