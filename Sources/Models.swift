import Foundation

struct Track: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var audioFileName: String
    var coverFileName: String?
    var collectionName: String
    var dateAdded: Date
}

struct LibraryData: Codable {
    var collections: [String]
    var tracks: [Track]
}
