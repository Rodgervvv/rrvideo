import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Design tokens
// 颜色取自原工程 resources/dark/element/color.json。
// ★**统一夜间模式**（2026-11-26 用户定稿）：不再保留日间色板，也没有「跟随系统」。
//   色值直接写死夜间值，App 级 `.preferredColorScheme(.dark)` + Info.plist
//   `UIUserInterfaceStyle = Dark` 双保险（后者管系统 sheet / 键盘 / 分享面板）。
//
// ★macOS 移植（2026-12-13 用户反馈「纯黑太不协调」）：
//   iOS 沿用自带深色值；macOS 改用**苹果官方深色界面灰阶**
//   （取值自 `NSColor.windowBackgroundColor` / `underPageBackgroundColor` 等，
//   在 darkAqua 下实测：#1E1E1E / #282828 / 白 12% 分隔线），
//   不再用纯黑 —— 桌面端窗口贴着系统灰底才协调。

/// iOS 深色模式系统色的等价常量（注释里是对应的 UIKit 名字）。
enum SystemColor {
    #if os(macOS)
    /// macOS `windowBackgroundColor`（darkAqua 实测 #1E1E1E）—— 窗口 / 内容区底色
    static let groupedBackground = Color(red: 30/255, green: 30/255, blue: 30/255)
    /// 卡片比窗口亮一档：`underPageBackgroundColor` 系（#282828）
    static let groupedCard = Color(red: 40/255, green: 40/255, blue: 40/255)
    /// 控件 / 胶囊底，再亮一档（#3A3A3C，对应 iOS tertiarySystemGroupedBackground 亮度）
    static let raised = Color(red: 58/255, green: 58/255, blue: 60/255)
    /// `separatorColor` 在 darkAqua 是白色 12%
    static let separator = Color.white.opacity(0.12)
    /// `tertiaryLabelColor` 填充（白 10%）
    static let tertiaryFill = Color.white.opacity(0.10)
    #else
    /// systemGroupedBackground（深色 = 纯黑）
    static let groupedBackground = Color(red: 0, green: 0, blue: 0)
    /// secondarySystemGroupedBackground（深色 = #1C1C1E）
    static let groupedCard = Color(red: 28/255, green: 28/255, blue: 30/255)
    /// tertiarySystemGroupedBackground（深色 = #2C2C2E）
    static let raised = Color(red: 44/255, green: 44/255, blue: 46/255)
    /// separator（深色 = #38383A）
    static let separator = Color(red: 56/255, green: 56/255, blue: 58/255)
    /// tertiarySystemFill（深色 = rgba(118,118,128,0.24)）
    static let tertiaryFill = Color(red: 118/255, green: 118/255, blue: 128/255).opacity(0.24)
    #endif
}

enum AppTheme {
    static func hex(_ value: UInt32, alpha: Double = 1) -> Color {
        Color(.sRGB,
              red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255,
              opacity: alpha)
    }

    // 背景 / 表面
    // iOS 原生分组底色（UIKit 系统色，App 强制 dark 自动取深色值）：
    //   groupedBackground = tableView 背景（纯黑），groupedCard = cell 卡片（深灰）
    //   raised = 控件/胶囊底，比卡片亮一档（tertiarySystemGroupedBackground）
    // macOS：同名常量直接取深色值，见上方 `SystemColor`。
    static let background = SystemColor.groupedBackground
    static let surface = SystemColor.groupedCard
    static let surfaceGrouped = surface
    static let surfaceRaised = SystemColor.raised
    static let groupedBackground = background
    static let groupedCard = surface
    /// 深色模式下系统 fill 与 grouped 底色极接近，控件底统一用 grouped 阶梯，
    /// 避免「卡片的 groupedCard / 控件的 systemFill」亮度几乎无差却分了两套。
    static let controlBackground = surfaceRaised
    static let raisedBackground = surfaceRaised

    // 文字
    #if os(macOS)
    // 苹果官方深色：label #FFFFFF 85% / secondaryLabel 55% / tertiaryLabel 25%
    static let text = Color.white.opacity(0.85)
    static let secondary = Color.white.opacity(0.55)
    static let tertiary = Color.white.opacity(0.25)
    #else
    static let text = hex(0xEDEDF2)
    static let secondary = hex(0x9A9AA5)
    static let tertiary = hex(0x63636E)
    #endif

    // 品牌
    static let accent = hex(0xFF6A00)
    static var accentSoft: Color { accent.opacity(0.16) }
    static let gold = hex(0xFFB400)
    static let red = hex(0xE5484D)
    static let yellow = hex(0xD9B44A)
    static let blue = hex(0x6E9BEA)
    static let green = hex(0x46A758)

    static let divider = SystemColor.separator.opacity(0.35)
    static let skeleton = SystemColor.tertiaryFill

    // 玻璃层（首页/详情悬浮按钮）
    static let glassBackground = hex(0x000000, alpha: 0.26)
    static let glassThin = hex(0x000000, alpha: 0.14)
    static let glassLine = hex(0xFFFFFF, alpha: 0.12)
    static let glassText = hex(0xFFFFFF)

    // 固定覆盖层
    static let overlayDark = Color.black.opacity(0.80)
    static let overlayScrim = Color.black.opacity(0.40)
    static let white = Color.white

    // 尺寸（iOS 分组列表圆角阶梯：卡片 12pt 连续圆角 / 控件 10pt / 小徽标 4pt / 胶囊保留 Capsule）
    static let radiusCard: CGFloat = 12
    static let radiusControl: CGFloat = 10
    static let radius: CGFloat = radiusCard          // 旧名兼容
    static let radiusSmall: CGFloat = radiusControl  // 旧名兼容
    static let radiusPanel: CGFloat = 14
    static let radiusBadge: CGFloat = 4
    static let pad: CGFloat = 16
    static let posterRadius: CGFloat = radiusCard
    static let horizontalPadding: CGFloat = 16

    // 分组列表行尺寸（贴近 iOS 系统设置：44pt 基准行高、左右 16pt 内边距、0.33pt 分隔线）
    static let settingsRowMinHeight: CGFloat = 44
    /// 保留上下 13pt 内边距：带 subtitle 的两行选项会自然增高；
    /// 只写 `frame(minHeight:)` 会把两行内容压扁成 44pt。
    static let settingsRowVerticalPadding: CGFloat = 13
    static let settingsRowLeading: CGFloat = 16
    static let settingsDividerLeading: CGFloat = 50
    static let settingsDividerHeight: CGFloat = 1.0 / screenScale

    /// 屏幕物理像素比：iOS 取 `UIScreen.main.scale`，macOS 取主屏 backingScaleFactor。
    static var screenScale: CGFloat {
        #if os(iOS)
        UIScreen.main.scale
        #else
        NSScreen.main?.backingScaleFactor ?? 2
        #endif
    }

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

/// 圆形交互按钮的玻璃底：iOS 26+ 用系统 Liquid Glass，低版本退回 ultraThinMaterial。
struct GlassCircleChrome: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay(Circle().fill(AppTheme.glassThin))
                )
                .overlay(Circle().strokeBorder(AppTheme.glassLine, lineWidth: 0.5))
        }
        #else
        content
            .background(
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().fill(AppTheme.glassThin))
            )
            .overlay(Circle().strokeBorder(AppTheme.glassLine, lineWidth: 0.5))
        #endif
    }
}

struct GlassCircleButton<Label: View>: View {
    var size: CGFloat = 44
    var action: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: size, height: size)
                .modifier(GlassCircleChrome())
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
                    Capsule().fill(isSelected ? AppTheme.accent : AppTheme.controlBackground)
                )
                .overlay(
                    Capsule().strokeBorder(isSelected ? Color.clear : AppTheme.divider, lineWidth: 0.5)
                )
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.92))
    }
}

// MARK: - 海报
// `PosterImage` 已拆到 `UI/PosterImage.swift`（加载/重试/备用源/低清上报都在那边）。

// MARK: - 海报卡

struct PosterCard: View {
    var movie: Movie
    var width: CGFloat = 110
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                PosterImage(urlString: movie.pic, movie: movie)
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
                if !movie.metaLine.isEmpty {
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
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [movie.name]
        if !movie.remarks.isEmpty { parts.append(movie.remarks) }
        if !movie.metaLine.isEmpty { parts.append(movie.metaLine) }
        return parts.joined(separator: "，")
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
            RoundedRectangle(cornerRadius: AppTheme.radiusBadge, style: .continuous).fill(AppTheme.skeleton)
                .frame(width: width * 0.8, height: 11)
            RoundedRectangle(cornerRadius: AppTheme.radiusBadge, style: .continuous).fill(AppTheme.skeleton)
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

/// 评分渠道的**品牌标识**。用各家的可识别字标/图形，不再用 film / seal / chart 这类
/// 含义模糊的 SF Symbol —— 用户反馈「看不出是哪一家」。
enum RatingBrand {
    case imdb
    case rtCritics
    case rtAudience
    case trakt

    var tint: Color {
        switch self {
        case .imdb: return AppTheme.gold
        case .rtCritics: return AppTheme.red
        case .rtAudience: return AppTheme.accent
        case .trakt: return AppTheme.red
        }
    }

    var accessibilityName: String {
        switch self {
        case .imdb: return "IMDb"
        case .rtCritics: return "烂番茄影评人"
        case .rtAudience: return "烂番茄观众"
        case .trakt: return "Trakt"
        }
    }
}

/// 多平台评分小药丸：品牌字标 + 分数。
/// · IMDb：黄底黑字官方字标
/// · 烂番茄：🍅 / 🍿 区分影评人与观众
/// · Trakt：红底白字 wordmark
struct RatingChip: View {
    var brand: RatingBrand
    var value: String

    private var tint: Color { brand.tint }

    var body: some View {
        HStack(spacing: 3) {
            mark
            Text(value)
                .font(.system(size: AppTheme.fsLabel, weight: .bold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(tint.opacity(0.12)))
        .accessibilityLabel("\(brand.accessibilityName) \(value)")
    }

    @ViewBuilder
    private var mark: some View {
        switch brand {
        case .imdb:
            Text("IMDb")
                .font(.system(size: 8, weight: .black))
                .foregroundStyle(.black)
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusBadge, style: .continuous)
                    .fill(AppTheme.hex(0xF5C518)))
        case .rtCritics:
            Text("🍅").font(.system(size: 10))
        case .rtAudience:
            Text("🍿").font(.system(size: 10))
        case .trakt:
            Text("trakt")
                .font(.system(size: 8, weight: .black))
                .foregroundStyle(.white)
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusBadge, style: .continuous)
                    .fill(AppTheme.hex(0xED1C24)))
        }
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
        .padding(.horizontal, AppTheme.settingsRowLeading)
        .padding(.vertical, AppTheme.settingsRowVerticalPadding)
        .frame(minHeight: AppTheme.settingsRowMinHeight)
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
            .background(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous).fill(AppTheme.groupedCard))
            if let footer {
                Text(footer)
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .padding(.horizontal, AppTheme.settingsRowLeading)
            }
        }
        .padding(.horizontal, AppTheme.horizontalPadding)
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(AppTheme.divider)
            .frame(height: AppTheme.settingsDividerHeight)
            .padding(.leading, AppTheme.settingsDividerLeading)
    }
}

// MARK: - Toast

/// toast 分级（2026-11-29 全局提示规范化）：
///   - `.info`   普通提示（换线、已复制、已切换…）—— 无图标
///   - `.success` 成功反馈（已收藏、已保存…）—— 绿色对勾
///   - `.warning` 需要留意但**不需要决策**（播放已暂停、投屏已断开、画中画不可用…）—— 橙色感叹号
/// 需要用户做决定的（删除确认、播放失败重试等）**一律走系统 `.alert`**，不用 toast。
enum ToastLevel {
    case info
    case success
    case warning

    var defaultIcon: String? {
        switch self {
        case .info: return nil
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .info: return .white
        case .success: return Color(red: 0.36, green: 0.85, blue: 0.50)
        case .warning: return AppTheme.accent
        }
    }
}

/// 全局唯一 toast 组件。页面里由 `DialogOverlay`（居中偏下）展示；
/// 播放器里由 `PlayerScreen`（顶栏下方）展示 —— **同一组件，位置随场景**。
struct ToastView: View {
    var text: String
    var icon: String? = nil
    var level: ToastLevel = .info

    var body: some View {
        HStack(spacing: 8) {
            if let symbol = icon ?? level.defaultIcon {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(level.tint)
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
