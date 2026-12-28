import Foundation

/// A food on the shopping list that isn't ticked yet.
struct ListItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let productID: UUID?
    let name: String
    let quantity: Double?
    let unit: PantryUnit?
}

/// A food to put on the list. Without a quantity it means "some".
struct NeededFood: Equatable, Sendable {
    let name: String
    var productID: UUID?
    var quantity: Double?
    var unit: PantryUnit?
}

/// What adding did to one row of the list, to take back.
struct ListAddition: Equatable, Sendable {
    let id: ListItem.ID
    /// False when the food was there already and only its amount went up.
    let isNew: Bool
    let previousQuantity: Double?
}
