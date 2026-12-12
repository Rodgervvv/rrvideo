import Foundation

/// CJK 判断：中文（含扩展 A、兼容区与常用标点）。
///
/// 单独成文件：目录层（`CatalogMerger`、`CatalogService`、`CatalogIdentity`）与翻译层
/// 都用它，而翻译层在 iOS 18 上会 import Translation、iOS 17 上走空实现 ——
/// 把它留在 `TranslationService.swift` 里会让纯 Foundation 的离线探针编不过。
enum TextCJK {
    static func contains(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF,
                 0x3000...0x303F, 0xFF00...0xFFEF:
                return true
            default:
                return false
            }
        }
    }
}
