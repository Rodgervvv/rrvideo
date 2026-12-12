import Foundation

/// 想看清单：**目录条目**（不一定可播）的本地收藏，与「收藏」分开。
///
/// 为什么单独一份：现有 `SavedMovie` 存的是带 `siteKey/vodId` 的可播 `Movie`，
/// 目录条目没有播放源；混在一起会让详情页/续播/换源出现「空源记录」。
struct WatchlistItem: Codable, Identifiable, Hashable, Sendable {
    var work: CatalogWork
    var savedAt: Date

    var id: String { work.id }
}

/// 收藏片单书签（v1 只做书签，不做自定义片单）。
struct PlaylistBookmark: Codable, Identifiable, Hashable, Sendable {
    var playlist: CatalogPlaylist
    var savedAt: Date

    var id: String { playlist.id }
}
