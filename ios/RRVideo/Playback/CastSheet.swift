import SwiftUI
import AVKit
#if canImport(UIKit)
import UIKit
#endif

/// 系统 AirPlay 路由按钮（AVRoutePickerView 的 SwiftUI 包装）。
///
/// 注意：AVRoutePickerView **没有**公开的「以代码弹出设备列表」的 API，
/// 只能由用户点它自己打开系统面板。所以投屏面板里保留这个真控件，
/// 而不是画一个假按钮。
#if os(iOS)
struct AirPlayButton: UIViewRepresentable {
    /// 无障碍标识：XCUITest 定位用。直接设在 AVRoutePickerView 上，
    /// SwiftUI 的 `.accessibilityIdentifier` 对 UIViewRepresentable 不一定落到 AX 树。
    var identifier: String = ""

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(AppTheme.accent)
        view.prioritizesVideoDevices = true
        if !identifier.isEmpty {
            view.accessibilityIdentifier = identifier
            view.accessibilityLabel = "投屏"
        }
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#else
/// macOS：AVRoutePickerView 是 NSView，没有 tintColor / activeTintColor /
/// prioritizesVideoDevices 这组 iOS 专属外观属性（已实测 SDK）。
/// 只设最小可用的外观：外观继承系统，设备列表由 AVRoutePickerView 自己管理。
struct AirPlayButton: NSViewRepresentable {
    var identifier: String = ""

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        if !identifier.isEmpty {
            view.setAccessibilityIdentifier(identifier)
            view.setAccessibilityLabel("投屏")
        }
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {}
}
#endif

/// 投屏菜单（2026-12-01 二改）：一个入口、两种模式（AirPlay / DLNA）。
///
/// ★呈现方式：**原生 popover**（锚定在投屏按钮上、`.presentationCompactAdaptation(.popover)`
///   强制 iPhone 上也用气泡而不是底部 sheet），只遮住按钮旁边一小块，不挡画面。
/// ★交互一律系统原生组件（List / Section / Label / Button / ProgressView），不自绘样式。
struct CastMenu: View {
    @EnvironmentObject private var host: PlaybackHost
    @Environment(\.dismiss) private var dismiss

    @State private var devices: [DLNADevice] = []
    @State private var scanning = false

    /// 气泡高度按内容估：两个分组头 + 每个设备一行，避免空一大截。
    /// 上限压到 360：播放器基本是横屏，iPhone 横屏可用高度只有 ~390pt，
    /// 再高气泡会被系统挤到别的位置、离按钮很远。
    private var estimatedHeight: CGFloat {
        var height: CGFloat = 190
        height += CGFloat(devices.count) * 44
        if scanning && devices.isEmpty { height += 44 }
        if devices.isEmpty && !scanning { height += 40 }
        if host.isDLNACasting { height += 56 }
        if host.engineKind != .av { height += 44 }
        return min(360, max(220, height))
    }

    var body: some View {
        List {
            Section {
                if host.engineKind == .av {
                    HStack(spacing: 8) {
                        Label("AirPlay", systemImage: "airplayvideo")
                        Spacer()
                        // 系统控件：点它才会弹出设备列表（无公开 API 可用代码弹出）。
                        AirPlayButton(identifier: "cast-airplay-route")
                            .frame(width: 44, height: 44)
                    }
                } else {
                    Label("VLC 内核不支持 AirPlay", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Button("用原生内核重试") {
                        host.retryWithNativeEngine()
                        dismiss()
                    }
                }
            } header: {
                Text("AirPlay")
            }

            Section {
                if scanning && devices.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在搜索电视…")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(devices) { device in
                    Button {
                        host.startDLNACast(device: device)
                        dismiss()
                    } label: {
                        Label(device.name, systemImage: "tv")
                    }
                }
                if !scanning && devices.isEmpty {
                    Text("未发现支持 DLNA 的电视")
                        .foregroundStyle(.secondary)
                }
                Button {
                    scan()
                } label: {
                    Label(scanning ? "搜索中…" : "重新搜索", systemImage: "arrow.clockwise")
                }
                .disabled(scanning)
            } header: {
                Text("DLNA（手机不参与播放）")
            }

            if host.isDLNACasting {
                Section {
                    Button("停止投屏（\(host.dlnaDeviceName)）", role: .destructive) {
                        host.stopDLNACast()
                        dismiss()
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .frame(width: 320, height: estimatedHeight)
        .task { scan() }
    }

    private func scan() {
        guard !scanning else { return }
        scanning = true
        DLNACaster.shared.discover { found in
            devices = found
            scanning = false
        }
    }
}
