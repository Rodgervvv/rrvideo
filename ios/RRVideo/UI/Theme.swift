import SwiftUI
import UIKit

extension ThemeMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

// MARK: - Design tokens// 颜色取自原工程 resources/base|dark/element/color.json，日夜双套，跟随 preferredColorScheme。

enum AppTheme {
    static func hex(_ value: UInt32, alpha: Double = 1) -> Color {
        Color(.sRGB,
              red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255,
              opacity: alpha)
    }

    static func adaptive(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(UIColor { trait in
            let isDark = trait.userInterfaceStyle == .dark
            let value = isDark ? dark : light
            return UIColor(red: CGFloat((value >> 16) & 0xFF) / 255,
                           green: CGFloat((value >> 8) & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255,
                           alpha: CGFloat(isDark ? darkAlpha : lightAlpha))
        })
    }

    // 背景 / 表面
    static let background = adaptive(light: 0xF6F6FA, dark: 0x000000)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x1A1A22)
    static let surfaceRaised = adaptive(light: 0xEDEDF4, dark: 0x24242E)

    // 文字
    static let text = adaptive(light: 0x1B1B22, dark: 0xEDEDF2)
    static let secondary = adaptive(light: 0x66666F, dark: 0x9A9AA5)
    static let tertiary = adaptive(light: 0xA0A0AA, dark: 0x63636E)

    // 品牌
    static let accent = hex(0xFF6A00)
    static var accentSoft: Color { accent.opacity(0.16) }
    static let gold = hex(0xFFB400)
    static let red = adaptive(light: 0xD93036, dark: 0xE5484D)
    static let yellow = adaptive(light: 0xB8860B, dark: 0xD9B44A)
    static let blue = adaptive(light: 0x2D6CDF, dark: 0x6E9BEA)
    static let green = adaptive(light: 0x1E8E3E, dark: 0x46A758)

    static let divider = adaptive(light: 0xE4E4EC, dark: 0x26262E)
    static let skeleton = adaptive(light: 0xE2E2EC, dark: 0x26262F)

    // 玻璃层（首页/详情悬浮按钮）
    static let glassBackground = adaptive(light: 0xFFFFFF, dark: 0x000000, lightAlpha: 0.62, darkAlpha: 0.26)
    static let glassThin = adaptive(light: 0xFFFFFF, dark: 0x000000, lightAlpha: 0.30, darkAlpha: 0.14)
    static let glassLine = adaptive(light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 0.55, darkAlpha: 0.12)
    static let glassText = adaptive(light: 0x1B1B22, dark: 0xFFFFFF)

    // 固定覆盖层
    static let overlayDark = Color.black.opacity(0.80)
    static let overlayScrim = Color.black.opacity(0.40)
    static let white = Color.white

    // 尺寸
    static let radius: CGFloat = 12
    static let radiusSmall: CGFloat = 8
    static let radiusPanel: CGFloat = 16
    static let radiusBadge: CGFloat = 4
    static let pad: CGFloat = 16
    static let posterRadius: CGFloat = 10
    static let horizontalPadding: CGFloat = 16

    // 字号阶梯
    static let fsBadge: CGFloat = 10
    static let fsCaption: CGFloat = 11
    static let fsLabel: CGFloat = 12
    static let fsBody: CGFloat = 13.5
    static let fsSubtitle: CGFloat = 15
    static let fsTitle: CGFloat = 17
    static let fsHeadline: CGFloat = 22
    static let fsHero: CGFloat = 30

    // 动效
    static let durFeedback: Double = 0.10
    static let durSwitch: Double = 0.20
    static let durEnter: Double = 0.32
    static let easeEnter = Animation.easeOut(duration: durEnter)
    static let easeSwitch = Animation.easeInOut(duration: durSwitch)
}

// MARK: - 按压反馈

struct PressScaleButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: AppTheme.durFeedback), value: configuration.isPressed)
    }
}

extension View {
    func pressable(_ scale: CGFloat = 0.94) -> some View {
        buttonStyle(PressScaleButtonStyle(scale: scale))
    }
}

// MARK: - 玻璃圆钮

struct GlassCircleButton<Label: View>: View {
    var size: CGFloat = 38
    var action: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay(Circle().fill(AppTheme.glassThin))
                )
                .overlay(Circle().strokeBorder(AppTheme.glassLine, lineWidth: 0.5))
                .foregroundStyle(AppTheme.glassText)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.88))
    }
}

// MARK: - Chip

struct ChipView: View {
    var title: String
    var isSelected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: AppTheme.fsSubtitle, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white : AppTheme.secondary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(isSelected ? AppTheme.accent : AppTheme.surfaceRaised)
                )
                .overlay(
                    Capsule().strokeBorder(isSelected ? Color.clear : AppTheme.divider, lineWidth: 0.5)
                )
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.92))
    }
}

// MARK: - 片源胶囊

/// 参考图里那颗「EmbyMirages」：一枚浅色胶囊、一个状态点、一句源名，没有箭头也没有图标堆。
/// 点击仍然打开原生的片源列表（`SourcePickerSheet`）。
struct SourcePill: View {
    var site: Site?
    var action: () -> Void

    private var title: String {
        let name = site?.displayName ?? "选择片源"
        return name.count > 10 ? String(name.prefix(10)) + "…" : name
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(site == nil ? AppTheme.tertiary : AppTheme.green)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(AppTheme.glassText)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            // 按内容自适应宽度，不再被外层撑满 —— 名字多长胶囊就多长。
            .fixedSize(horizontal: true, vertical: false)
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().fill(AppTheme.glassThin))
            .overlay(Capsule().strokeBorder(AppTheme.glassLine, lineWidth: 0.5))
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.94))
    }
}

// MARK: - 海报
// `PosterImage` 已拆到 `UI/PosterImage.swift`（加载/重试/备用源/低清上报都在那边）。

// MARK: - 海报卡

struct PosterCard: View {
    var movie: Movie
    var showSource: Bool = false
    var sourceName: String? = nil
    var width: CGFloat = 110
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                PosterImage(urlString: movie.pic)
                    .frame(width: width, height: width * 1.42)
                    .overlay(alignment: .topTrailing) {
                        if !movie.remarks.isEmpty {
                            Text(movie.remarks)
                                .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.black.opacity(0.55)))
                                .padding(5)
                        }
                    }
                Text(movie.name)
                    .font(.system(size: AppTheme.fsBody, weight: .medium))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                if showSource, let sourceName {
                    Text(sourceName)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                } else if !movie.metaLine.isEmpty {
                    Text(movie.metaLine)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.96))
        .accessibilityIdentifier("poster-\(movie.id)")
    }
}

// MARK: - 系列卡（多季合并后的一张卡）

/// 对应鸿蒙 `components/SeriesCard.ets`。
///
/// 与 `PosterCard` 的差别：
///   · 数据源是 `SeriesGroup`（跨源 + 跨季合并结果），不是单个 `Movie`；
///   · 左上「共N季」（多季时）、右上「N个源」（多源时）；
///   · 副标题**不用豆瓣分**：iOS 的评分是异步链路，聚合发生时还拿不到，
///     硬塞空分会让这一行时有时无。统一用代表条的 `metaLine`，高度稳定。
struct SeriesCard: View {
    var group: SeriesGroup
    var width: CGFloat = 110
    /// 同一系列在其它源的海报（某个图床不可达时换另一张，避免整卡空白）
    var altPics: [String] = []
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                PosterImage(urlString: group.pic, alts: altPics)
                    .frame(width: width, height: width * 1.42)
                    .overlay(alignment: .topLeading) {
                        if group.seasonCount > 1 {
                            Text("共\(group.seasonCount)季")
                                .font(.system(size: AppTheme.fsBadge, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(AppTheme.blue.opacity(0.86)))
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if group.sourceCount > 1 {
                            Text("\(group.sourceCount)个源")
                                .font(.system(size: AppTheme.fsBadge, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(AppTheme.accent.opacity(0.86)))
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !group.remarks.isEmpty {
                            Text(group.remarks)
                                .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.black.opacity(0.55)))
                                .padding(5)
                        }
                    }
                Text(group.name)
                    .font(.system(size: AppTheme.fsBody, weight: .medium))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                Text(group.pick.metaLine.isEmpty ? (group.seasonCount > 1 ? "共 \(group.seasonCount) 季" : " ")
                     : group.pick.metaLine)
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.96))
        .accessibilityIdentifier("series-\(group.key)")
        // 读屏：片名 + 季数 + 源数（与鸿蒙版一致的朗读书奏）
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var text = group.name
        if group.seasonCount > 1 { text += "，共\(group.seasonCount)季" }
        if group.sourceCount > 1 { text += "，\(group.sourceCount)个源" }
        return text
    }
}

// MARK: - 空/错态

struct ErrorStateView: View {
    var title: String
    var message: String
    var retryTitle: String = "重试"
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(AppTheme.tertiary)
            Text(title)
                .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                .foregroundStyle(AppTheme.text)
            Text(message)
                .font(.system(size: AppTheme.fsLabel))
                .foregroundStyle(AppTheme.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(.horizontal, 24)
            if let retry {
                Button(retryTitle, action: retry)
                    .font(.system(size: AppTheme.fsBody, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(AppTheme.accentSoft))
                    .pressable(0.92)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

struct EmptyStateView: View {
    var icon: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(AppTheme.tertiary)
            Text(title)
                .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                .foregroundStyle(AppTheme.text)
            Text(message)
                .font(.system(size: AppTheme.fsLabel))
                .foregroundStyle(AppTheme.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }
}

struct SectionTitle: View {
    var title: String
    var subtitle: String? = nil
    var trailing: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: AppTheme.fsTitle, weight: .bold))
                    .foregroundStyle(AppTheme.text)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                }
            }
            Spacer()
            if let trailing, let action {
                Button(action: action) {
                    HStack(spacing: 2) {
                        Text(trailing)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: AppTheme.fsLabel))
                    .foregroundStyle(AppTheme.tertiary)
                }
                .pressable(0.94)
            }
        }
    }
}

// MARK: - 骨架

struct SkeletonPoster: View {
    var width: CGFloat = 110
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            RoundedRectangle(cornerRadius: AppTheme.posterRadius, style: .continuous)
                .fill(AppTheme.skeleton)
                .frame(width: width, height: width * 1.42)
            RoundedRectangle(cornerRadius: 3).fill(AppTheme.skeleton)
                .frame(width: width * 0.8, height: 11)
            RoundedRectangle(cornerRadius: 3).fill(AppTheme.skeleton)
                .frame(width: width * 0.5, height: 9)
        }
        .opacity(pulse ? 0.55 : 1)
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
        .onAppear { pulse = true }
    }
}

// MARK: - 评分徽标

struct RatingBadge: View {
    var label: String
    var value: String
    var tint: Color = AppTheme.gold

    var body: some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: AppTheme.fsBadge, weight: .medium))
                .foregroundStyle(AppTheme.tertiary)
            Text(value)
                .font(.system(size: AppTheme.fsLabel, weight: .bold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.12)))
    }
}

/// 多平台评分小药丸：图标 + 分数。
/// 豆瓣仍用文字版 `RatingBadge`（辨识度高），IMDb / 烂番茄用图标，一行放得下四个渠道。
struct RatingChip: View {
    var symbol: String
    var value: String
    var tint: Color
    var name: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: AppTheme.fsLabel, weight: .bold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(tint.opacity(0.12)))
        .accessibilityLabel("\(name) \(value)")
    }
}

// MARK: - 设置行（四种形态：跳转 / 开关 / 值 / 危险动作）
struct SettingRow: View {
    enum Accessory {
        case chevron
        case toggle(Binding<Bool>)
        case value(String)
        /// 行尾自定义控件（目前用于「默认倍速」的菜单选择器）。
        /// 用 AnyView 而不是再加一个泛型参数：SettingRow 有几十处调用，泛型会污染所有调用点。
        case custom(AnyView)
        case none
    }

    var icon: String? = nil
    var title: String
    var subtitle: String? = nil
    var tint: Color = AppTheme.text
    var accessory: Accessory = .chevron
    var action: (() -> Void)? = nil

    var body: some View {
        Group {
            if action != nil, case .toggle = accessory {
                content
            } else if let action {
                Button(action: action) { content }.buttonStyle(.plain)
            } else {
                content
            }
        }
    }

    private var content: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(tint == AppTheme.text ? AppTheme.secondary : tint)
                    .frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: AppTheme.fsSubtitle))
                    .foregroundStyle(tint)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            switch accessory {
            case .chevron:
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.tertiary)
            case .toggle(let binding):
                Toggle("", isOn: binding)
                    .labelsHidden()
                    .tint(AppTheme.accent)
            case .value(let value):
                Text(value)
                    .font(.system(size: AppTheme.fsBody))
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(1)
            case .custom(let view):
                view
            case .none:
                EmptyView()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

// MARK: - 分组卡片

struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.system(size: AppTheme.fsCaption, weight: .medium))
                    .foregroundStyle(AppTheme.tertiary)
                    .padding(.leading, 28)
            }
            VStack(spacing: 0) {
                content
            }
            .background(RoundedRectangle(cornerRadius: AppTheme.radius, style: .continuous).fill(AppTheme.surface))
            if let footer {
                Text(footer)
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .padding(.horizontal, 12)
            }
        }
        .padding(.horizontal, 16)
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(AppTheme.divider)
            .frame(height: 0.5)
            .padding(.leading, 50)
    }
}

// MARK: - Toast

struct ToastView: View {
    var text: String
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
            }
            Text(text)
                .font(.system(size: AppTheme.fsBody, weight: .medium))
                .lineLimit(3)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
        .padding(.horizontal, 32)
    }
}

// MARK: - 通用页面背景

struct ScreenBackground: View {
    var body: some View {
        AppTheme.background.ignoresSafeArea()
    }
}
