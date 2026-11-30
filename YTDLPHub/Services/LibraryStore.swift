import Foundation

/// The list of finished downloads, persisted as JSON next to the files.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var items: [LibraryItem] = []
    @Published private(set) var collections: [LibraryCollection] = []

    private let fileURL: URL
    private let collectionsURL: URL

    init(fileURL: URL = Paths.libraryFile, collectionsURL: URL = Paths.collectionsFile) {
        self.fileURL = fileURL
        self.collectionsURL = collectionsURL
        load()
        loadCollections()
    }

    var totalSize: Int64 {
        items.compactMap { $0.fileSize }.reduce(0, +)
    }

    func add(_ item: LibraryItem) {
        items.insert(item, at: 0)
        save()
    }

    func item(with id: UUID) -> LibraryItem? {
        items.first { $0.id == id }
    }

    func delete(_ item: LibraryItem) {
        try? FileManager.default.removeItem(at: item.fileURL)
        if let subtitles = item.subtitleURL {
            try? FileManager.default.removeItem(at: subtitles)
        }
        items.removeAll { $0.id == item.id }
        forget(item.id)
        save()
    }

    func delete(atOffsets offsets: IndexSet) {
        var removed: [UUID] = []
        for index in offsets {
            guard items.indices.contains(index) else { continue }
            try? FileManager.default.removeItem(at: items[index].fileURL)
            if let subtitles = items[index].subtitleURL {
                try? FileManager.default.removeItem(at: subtitles)
            }
            removed.append(items[index].id)
        }
        items.remove(atOffsets: offsets)
        for id in removed { forget(id) }
        save()
    }

    /// Records where playback stopped, so the next play picks it up.
    ///
    /// Called often while a video plays, so it only writes when the position
    /// has actually moved -- otherwise every tick rewrites the whole library
    /// file.
    func updatePlaybackPosition(_ seconds: Double, for itemID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        let previous = items[index].resumePosition ?? -1
        guard abs(previous - seconds) >= 1 else { return }
        items[index].resumePosition = seconds
        items[index].lastPlayedAt = Date()
        save()
    }

    /// Forgets the resume point, for a video watched to the end or one the
    /// user wants to start again.
    func clearPlaybackPosition(for itemID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        guard items[index].resumePosition != nil else { return }
        items[index].resumePosition = nil
        save()
    }

    func attachSubtitles(path: String, language: String?, to itemID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].subtitlePath = path
        items[index].subtitleLanguage = language
        save()
    }

    func rename(_ item: LibraryItem, to newTitle: String) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].title = newTitle
        save()
    }

    /// Drops entries whose file has gone missing — the user can delete files
    /// from the Files app behind our back.
    func prune() {
        let survivors = items.filter { $0.exists }
        guard survivors.count != items.count else { return }
        let lost = Set(items.map(\.id)).subtracting(survivors.map(\.id))
        items = survivors
        for id in lost { forget(id) }
        save()
    }

    // MARK: - Collections

    func items(in collection: LibraryCollection) -> [LibraryItem] {
        // Driven by the collection's order, not the library's, and silently
        // skipping ids whose item has since been deleted.
        collection.itemIDs.compactMap { id in items.first { $0.id == id } }
    }

    func collections(containing itemID: UUID) -> [LibraryCollection] {
        collections.filter { $0.contains(itemID) }
    }

    @discardableResult
    func createCollection(named name: String, symbol: String = "folder") -> LibraryCollection {
        let collection = LibraryCollection(name: name, symbol: symbol)
        collections.append(collection)
        saveCollections()
        return collection
    }

    func renameCollection(_ collection: LibraryCollection, to newName: String) {
        guard let index = collections.firstIndex(where: { $0.id == collection.id }) else { return }
        collections[index].name = newName
        saveCollections()
    }

    func deleteCollection(_ collection: LibraryCollection) {
        // Removes the grouping only. The downloads themselves are untouched,
        // which is what "delete a folder" should mean here.
        collections.removeAll { $0.id == collection.id }
        saveCollections()
    }

    func add(_ itemID: UUID, to collection: LibraryCollection) {
        guard let index = collections.firstIndex(where: { $0.id == collection.id }) else { return }
        guard !collections[index].itemIDs.contains(itemID) else { return }
        collections[index].itemIDs.append(itemID)
        saveCollections()
    }

    func remove(_ itemID: UUID, from collection: LibraryCollection) {
        guard let index = collections.firstIndex(where: { $0.id == collection.id }) else { return }
        collections[index].itemIDs.removeAll { $0 == itemID }
        saveCollections()
    }

    func moveItems(in collection: LibraryCollection, fromOffsets source: IndexSet, toOffset destination: Int) {
        guard let index = collections.firstIndex(where: { $0.id == collection.id }) else { return }
        collections[index].itemIDs.move(fromOffsets: source, toOffset: destination)
        saveCollections()
    }

    /// Drops a deleted item from every collection that held it.
    private func forget(_ itemID: UUID) {
        var changed = false
        for index in collections.indices where collections[index].itemIDs.contains(itemID) {
            collections[index].itemIDs.removeAll { $0 == itemID }
            changed = true
        }
        if changed { saveCollections() }
    }

    private func loadCollections() {
        guard let data = try? Data(contentsOf: collectionsURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        collections = (try? decoder.decode([LibraryCollection].self, from: data)) ?? []
    }

    private func saveCollections() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(collections) else { return }
        try? data.write(to: collectionsURL, options: .atomic)
    }

    // MARK: - Persistence

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        items = (try? decoder.decode([LibraryItem].self, from: data)) ?? []
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
