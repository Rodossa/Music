import Foundation
import UIKit
import AVFoundation

final class LibraryStore: ObservableObject {
    static let allTracksCollection = "Все треки"
    static let defaultCollection = "Основная"
    private static let allowedExt: Set<String> = ["mp3", "m4a", "wav", "flac", "aac", "aiff"]
    private static let reservedFolders: Set<String> = ["Audio", "Covers", "Inbox"]

    @Published var tracks: [Track] = []
    @Published var collections: [String] = [LibraryStore.defaultCollection]
    @Published var selectedCollection: String = LibraryStore.allTracksCollection

    private let fm = FileManager.default
    private let imageCache = NSCache<NSString, UIImage>()

    private var documentsDir: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var audioDir: URL { documentsDir.appendingPathComponent("Audio", isDirectory: true) }
    private var coversDir: URL { documentsDir.appendingPathComponent("Covers", isDirectory: true) }
    private var libraryURL: URL { documentsDir.appendingPathComponent("library.json") }

    init() {
        imageCache.countLimit = 80
        createFoldersIfNeeded()
        load()
        syncRootDocumentsFolder()
    }

    var filteredTracks: [Track] {
        if selectedCollection == Self.allTracksCollection {
            return tracks
        }
        return tracks.filter { $0.collectionName == selectedCollection }
    }

    func audioURL(for track: Track) -> URL {
        audioDir.appendingPathComponent(track.audioFileName)
    }

    func coverImage(for track: Track) -> UIImage? {
        guard let fileName = track.coverFileName else { return nil }
        if let cached = imageCache.object(forKey: fileName as NSString) {
            return cached
        }
        let url = coversDir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else {
            return nil
        }
        imageCache.setObject(image, forKey: fileName as NSString)
        return image
    }

    func coverData(for track: Track) -> Data? {
        guard let fileName = track.coverFileName else { return nil }
        let url = coversDir.appendingPathComponent(fileName)
        return try? Data(contentsOf: url)
    }

    @discardableResult
    func importAudioFiles(urls: [URL], collectionOverride: String? = nil) -> [Track] {
        let rawTarget = collectionOverride ?? selectedCollection
        let targetCollection = resolveCollection(rawTarget)

        var imported: [Track] = []
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            if let track = ingestFile(from: url, collection: targetCollection, moveOriginal: false) {
                imported.append(track)
            }
        }
        if !imported.isEmpty {
            tracks.append(contentsOf: imported)
            save()
        }
        return imported
    }

    @discardableResult
    func importIncomingURL(_ url: URL) -> Track? {
        let ext = url.pathExtension.lowercased()
        guard Self.allowedExt.contains(ext) else { return nil }

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let targetCollection = resolveCollection(selectedCollection)
        let moveIfInbox = url.path.contains("/Documents/Inbox/")
        guard let track = ingestFile(
            from: url,
            collection: targetCollection,
            moveOriginal: moveIfInbox
        ) else {
            return nil
        }

        tracks.append(track)
        save()
        return track
    }

    @discardableResult
    func importUploadedTempFile(
        tempURL: URL,
        originalFileName: String,
        collectionName: String?
    ) -> Track? {
        let ext = URL(fileURLWithPath: originalFileName).pathExtension.lowercased()
        guard Self.allowedExt.contains(ext) else {
            try? fm.removeItem(at: tempURL)
            return nil
        }

        let targetCollection = resolveCollection(collectionName ?? selectedCollection)
        let displayFallback = URL(fileURLWithPath: originalFileName).deletingPathExtension().lastPathComponent
        let track = ingestFile(
            from: tempURL,
            collection: targetCollection,
            moveOriginal: true,
            forcedExtension: ext,
            forcedFallbackTitle: displayFallback
        )
        if let created = track {
            tracks.append(created)
            save()
        } else {
            try? fm.removeItem(at: tempURL)
        }
        return track
    }

    /// Подхватывает аудиофайлы из корня папки music и из подпапок (имя подпапки = название коллекции)
    @discardableResult
    func syncRootDocumentsFolder() -> Int {
        guard let items = try? fm.contentsOfDirectory(
            at: documentsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var addedCount = 0

        for url in items {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            let isDir = values?.isDirectory ?? false

            if isDir {
                let folderName = url.lastPathComponent
                if Self.reservedFolders.contains(folderName) {
                    continue
                }
                let collectionName = resolveCollection(folderName)
                guard let subItems = try? fm.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for fileURL in subItems {
                    let ext = fileURL.pathExtension.lowercased()
                    if Self.allowedExt.contains(ext) {
                        if let track = ingestFile(from: fileURL, collection: collectionName, moveOriginal: true) {
                            tracks.append(track)
                            addedCount += 1
                        }
                    }
                }
            } else {
                let ext = url.pathExtension.lowercased()
                if Self.allowedExt.contains(ext) {
                    if let track = ingestFile(from: url, collection: Self.defaultCollection, moveOriginal: true) {
                        tracks.append(track)
                        addedCount += 1
                    }
                }
            }
        }

        if addedCount > 0 { save() }
        return addedCount
    }

    func updateTrack(
        _ track: Track,
        newTitle: String,
        newCollection: String,
        newCover: UIImage?,
        removeCover: Bool
    ) {
        guard let idx = tracks.firstIndex(where: { $0.id == track.id }) else { return }

        let cleanedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedTitle.isEmpty {
            tracks[idx].title = cleanedTitle
        }

        let cleanedCollection = newCollection.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedCollection.isEmpty && cleanedCollection != Self.allTracksCollection {
            if !collections.contains(cleanedCollection) {
                collections.append(cleanedCollection)
            }
            tracks[idx].collectionName = cleanedCollection
        }

        if removeCover {
            if let oldName = tracks[idx].coverFileName {
                try? fm.removeItem(at: coversDir.appendingPathComponent(oldName))
                imageCache.removeObject(forKey: oldName as NSString)
            }
            tracks[idx].coverFileName = nil
        } else if let newCover = newCover {
            saveCoverImage(newCover, atTrackIndex: idx)
        }

        save()
    }

    @discardableResult
    func updateTrackCover(id: UUID, imageData: Data) -> Track? {
        guard let image = UIImage(data: imageData),
              let idx = tracks.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        saveCoverImage(image, atTrackIndex: idx)
        save()
        return tracks[idx]
    }

    @discardableResult
    func renameTrack(id: UUID, newTitle: String, newCollection: String? = nil) -> Track? {
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return nil }
        let cleanedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedTitle.isEmpty {
            tracks[idx].title = cleanedTitle
        }
        if let col = newCollection {
            tracks[idx].collectionName = resolveCollection(col)
        }
        save()
        return tracks[idx]
    }

    func deleteTrack(_ track: Track) {
        tracks.removeAll { $0.id == track.id }
        try? fm.removeItem(at: audioURL(for: track))
        if let coverName = track.coverFileName {
            try? fm.removeItem(at: coversDir.appendingPathComponent(coverName))
            imageCache.removeObject(forKey: coverName as NSString)
        }
        save()
    }

    func deleteTrack(id: UUID) {
        guard let track = tracks.first(where: { $0.id == id }) else { return }
        deleteTrack(track)
    }

    func addCollection(_ rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name != Self.allTracksCollection,
              !collections.contains(name) else { return }
        collections.append(name)
        save()
    }

    func deleteCollection(_ name: String) {
        guard name != Self.defaultCollection else { return }
        collections.removeAll { $0 == name }
        for i in tracks.indices where tracks[i].collectionName == name {
            tracks[i].collectionName = Self.defaultCollection
        }
        if selectedCollection == name {
            selectedCollection = Self.allTracksCollection
        }
        save()
    }

    // MARK: - Private

    private func resolveCollection(_ rawName: String) -> String {
        let cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == Self.allTracksCollection {
            return collections.first ?? Self.defaultCollection
        }
        if !collections.contains(cleaned) {
            collections.append(cleaned)
        }
        return cleaned
    }

    private func saveCoverImage(_ image: UIImage, atTrackIndex idx: Int) {
        if let oldName = tracks[idx].coverFileName {
            try? fm.removeItem(at: coversDir.appendingPathComponent(oldName))
            imageCache.removeObject(forKey: oldName as NSString)
        }
        let square = squareCoverImage(image, size: 600)
        let fileName = "\(tracks[idx].id.uuidString)_\(Int(Date().timeIntervalSince1970)).jpg"
        let dest = coversDir.appendingPathComponent(fileName)
        if let data = square.jpegData(compressionQuality: 0.85) {
            try? data.write(to: dest)
            imageCache.setObject(square, forKey: fileName as NSString)
            tracks[idx].coverFileName = fileName
        }
    }

    private func ingestFile(
        from sourceURL: URL,
        collection: String,
        moveOriginal: Bool,
        forcedExtension: String? = nil,
        forcedFallbackTitle: String? = nil
    ) -> Track? {
        let id = UUID()
        let extCandidate = (forcedExtension ?? sourceURL.pathExtension).lowercased()
        let ext = extCandidate.isEmpty ? "mp3" : extCandidate
        let audioFileName = "\(id.uuidString).\(ext)"
        let destURL = audioDir.appendingPathComponent(audioFileName)

        do {
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            if moveOriginal {
                try fm.moveItem(at: sourceURL, to: destURL)
            } else {
                try fm.copyItem(at: sourceURL, to: destURL)
            }
        } catch {
            return nil
        }

        let fallbackTitle = (forcedFallbackTitle?.isEmpty == false)
            ? forcedFallbackTitle!
            : sourceURL.deletingPathExtension().lastPathComponent
        let (embeddedTitle, embeddedCover) = extractMetadata(from: destURL)
        var coverFileName: String? = nil

        if let cover = embeddedCover {
            let square = squareCoverImage(cover, size: 600)
            let name = "\(id.uuidString).jpg"
            if let data = square.jpegData(compressionQuality: 0.85) {
                try? data.write(to: coversDir.appendingPathComponent(name))
                imageCache.setObject(square, forKey: name as NSString)
                coverFileName = name
            }
        }

        return Track(
            id: id,
            title: embeddedTitle ?? fallbackTitle,
            audioFileName: audioFileName,
            coverFileName: coverFileName,
            collectionName: collection,
            dateAdded: Date()
        )
    }

    private func extractMetadata(from url: URL) -> (String?, UIImage?) {
        let asset = AVURLAsset(url: url)
        var title: String?
        var cover: UIImage?

        for item in asset.commonMetadata {
            if item.commonKey == .commonKeyTitle, let value = item.stringValue, !value.isEmpty {
                title = value
            }
            if item.commonKey == .commonKeyArtwork, let data = item.dataValue, let img = UIImage(data: data) {
                cover = img
            }
        }
        return (title, cover)
    }

    private func squareCoverImage(_ image: UIImage, size: CGFloat) -> UIImage {
        let minSide = min(image.size.width, image.size.height)
        guard minSide > 0 else { return image }
        let originX = (image.size.width - minSide) / 2
        let originY = (image.size.height - minSide) / 2
        let scale = size / minSide
        let drawRect = CGRect(
            x: -originX * scale,
            y: -originY * scale,
            width: image.size.width * scale,
            height: image.size.height * scale
        )
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { _ in
            image.draw(in: drawRect)
        }
    }

    private func createFoldersIfNeeded() {
        try? fm.createDirectory(at: audioDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: coversDir, withIntermediateDirectories: true)
    }

    private func load() {
        guard let data = try? Data(contentsOf: libraryURL),
              let decoded = try? JSONDecoder().decode(LibraryData.self, from: data) else {
            return
        }
        self.tracks = decoded.tracks
        self.collections = decoded.collections.isEmpty ? [Self.defaultCollection] : decoded.collections
    }

    private func save() {
        let payload = LibraryData(collections: collections, tracks: tracks)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: libraryURL, options: .atomic)
        }
    }
}
