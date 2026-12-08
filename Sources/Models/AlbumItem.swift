import Foundation

enum AlbumCategory: String, Codable, Hashable {
    case smart
    case user

    var sectionTitle: String {
        switch self {
        case .smart:
            return "系统相簿"
        case .user:
            return "我的相簿"
        }
    }
}

struct AlbumItem: Identifiable, Hashable {
    let id: String
    let title: String
    let assetCount: Int
    let category: AlbumCategory
    let coverAssetId: String?
}
