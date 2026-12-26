import Foundation

/// What the item sheet's editable fields hold (the name, the note, the container picked for Move).
///
/// They are filled from the offline copy as soon as the sheet opens. The sheet then asks the server for the item; when
/// the answer comes, a field takes the new value only if the person hasn't changed it in the meantime, so neither a
/// slow network (the fields stayed blank until the answer) nor a fresh answer (it wiped what was being typed) gets in
/// the way.
public struct ShopItemFields: Equatable, Sendable {
    public var title: String
    public var note: String
    public var containerId: Int?

    public init(title: String = "", note: String = "", containerId: Int? = nil) {
        self.title = title
        self.note = note
        self.containerId = containerId
    }

    public init(_ item: ShopItem) {
        self.init(title: item.title, note: item.note ?? "", containerId: item.containerId)
    }

    /// The fields after the item changed from `old` to `new`: an untouched field follows the item, an edited one stays.
    public func refilled(from old: ShopItem?, to new: ShopItem) -> ShopItemFields {
        let before = old.map(ShopItemFields.init) ?? ShopItemFields()
        let after = ShopItemFields(new)
        return ShopItemFields(title: title == before.title ? after.title : title,
                              note: note == before.note ? after.note : note,
                              containerId: containerId == before.containerId ? after.containerId : containerId)
    }
}
