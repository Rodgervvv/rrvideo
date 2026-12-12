import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// 端侧翻译宿主：`.translationTask` 必须由 UI 视图创建会话，Core 层不能在后台自建。
///
/// 行为：
///   - 只翻「没有中文」的标题（简介在详情/半屏页才翻，见 `ResolveSheet`）。
///   - 先读缓存；缓存缺失的批次交给系统翻译，结果写回 `TranslationService` 缓存与模型。
///   - 语言包未下载时不阻塞页面：`prepareTranslation` 失败就放弃这一批，界面保留原文 + 「译」。
///
/// ★部署目标是 iOS 17，`TranslationSession` 是 iOS 18+：
///   整个实现必须包在 `@available` 里，iOS 17 上退化为空实现（原文 + 「译」标记）。
struct CatalogTranslationHost: ViewModifier {
    @ObservedObject var model: PosterWallModel

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content.modifier(AvailableTranslationHost(model: model))
        } else {
            content
        }
        #else
        if #available(macOS 15.0, *) {
            content.modifier(AvailableTranslationHost(model: model))
        } else {
            content
        }
        #endif
    }
}

#if canImport(Translation)
@available(iOS 18.0, macOS 15.0, *)
private struct AvailableTranslationHost: ViewModifier {
    @ObservedObject var model: PosterWallModel
    @State private var configuration: TranslationSession.Configuration?
    @State private var pendingTexts: [String] = []

    func body(content: Content) -> some View {
        content
            .task {
                guard let first = await TranslationService.shared.nextBatchForHost(model) else { return }
                pendingTexts = first
                configuration = makeConfiguration()
            }
            .translationTask(configuration) { session in
                await translate(session)
                configuration = nil
                if let next = await TranslationService.shared.nextBatchForHost(model) {
                    pendingTexts = next
                    configuration = makeConfiguration()
                }
            }
    }

    private func makeConfiguration() -> TranslationSession.Configuration {
        TranslationSession.Configuration(source: nil, target: Locale.Language(identifier: "zh-Hans"))
    }

    private func translate(_ session: TranslationSession) async {
        do {
            try await session.prepareTranslation()
        } catch {
            return
        }
        var batch: [String: String] = [:]
        for text in pendingTexts {
            guard !TextCJK.contains(text) else { continue }
            if let cached = await TranslationService.shared.cached(text, kind: "title") {
                batch[text] = cached
                continue
            }
            if let response = try? await session.translate(text) {
                let translated = response.targetText
                if !translated.isEmpty, translated != text {
                    batch[text] = translated
                    await TranslationService.shared.store(text, translation: translated, kind: "title")
                }
            }
        }
        if !batch.isEmpty {
            await MainActor.run { model.applyTranslations(batch) }
        }
    }
}
#endif

extension TranslationService {
    /// 宿主取下一批：先标记排队，交回待翻文本（每批 ≤12）。
    func nextBatchForHost(_ model: PosterWallModel) async -> [String]? {
        let candidates = await model.nextTranslationBatch()
        guard !candidates.isEmpty else { return nil }
        await model.markQueued(candidates)
        return candidates
    }
}
