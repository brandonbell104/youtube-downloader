import Foundation

/// A named group of downloads, so a library of hundreds stays navigable.
///
/// Membership is held here as a list of item ids rather than as a field on
/// each item, because one video can belong to several collections and because
/// the order within a collection is the user's, not the library's.
///
/// Deliberately not called `Collection`: that name is Swift's own protocol,
/// and shadowing it makes every generic signature in the file ambiguous.
struct LibraryCollection: Codable, Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// Item ids, in the order the user put them.
    var itemIDs: [UUID] = []
    var createdAt: Date = Date()
    /// SF Symbol shown beside the name.
    var symbol: String = "folder"

    var count: Int { itemIDs.count }

    func contains(_ itemID: UUID) -> Bool { itemIDs.contains(itemID) }
}
