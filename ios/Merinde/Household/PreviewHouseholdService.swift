#if DEBUG
import Foundation
import SwiftUI

/// A made-up household for SwiftUI previews and sample mode (`SampleMode`). Debug builds only.
actor PreviewHouseholdService: HouseholdService {
    static let me = PreviewAuthService.user.id

    private var household: HouseholdInfo?
    private var invite: InviteInfo?

    init(hasHousehold: Bool = true) {
        household = hasHousehold ? Self.sample : nil
    }

    static let sample = HouseholdInfo(
        id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
        name: "Popescu",
        members: [
            HouseholdMember(userID: me, displayName: "Ana", role: .owner),
            HouseholdMember(userID: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!, displayName: "Ioana", role: .member,
                needs: MemberNeeds(diets: ["vegetarian"])),
            HouseholdMember(userID: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!, displayName: "Mihai", role: .member,
                needs: MemberNeeds(diets: ["no pork"], allergies: ["nuts"]), portion: 1.5),
        ],
        currentUserID: me, mealTimes: [.dinner: TimeOfDay(minutes: 19 * 60)])

    func current() async throws -> HouseholdInfo? {
        if UserDefaults.standard.bool(forKey: "sampleOffline") { throw URLError(.notConnectedToInternet) }
        return household
    }

    func create(name: String) async throws {
        household = HouseholdInfo(
            id: UUID(), name: name,
            members: [HouseholdMember(userID: Self.me, displayName: nil, role: .owner)],
            currentUserID: Self.me)
    }

    func join(code: InviteCode) async throws { household = Self.sample }

    func setDisplayName(_ name: String) async throws {
        guard let old = household else { return }
        household = HouseholdInfo(
            id: old.id, name: old.name,
            members: old.members.map {
                $0.userID == Self.me ? HouseholdMember(userID: Self.me, displayName: name, role: $0.role, needs: $0.needs, portion: $0.portion) : $0
            },
            currentUserID: Self.me, mealTimes: old.mealTimes)
    }

    func setMealTimes(_ times: [Meal: TimeOfDay?]) async throws {
        try await Task.sleep(for: .milliseconds(300))
        for (meal, time) in times { household?.mealTimes[meal] = time }
    }

    func setNeeds(_ needs: MemberNeeds) async throws {
        try await Task.sleep(for: .milliseconds(300))
        // To see the failure: add "fail" under Other.
        if needs.allergies.contains("fail") { throw APIError.later(nil) }
        household = household?.with(myNeeds: needs)
    }

    func setPortion(_ portion: Double?, of member: UUID) async throws {
        try await Task.sleep(for: .milliseconds(300))
        guard household?.memberIDs.contains(member) == true else { throw APIError.refused(.gone) }
        household = household?.with(portion: portion, of: member)
    }

    func newInvite() async throws -> InviteInfo {
        let made = InviteInfo(code: InviteCode("K7M2QX9P")!, expiresAt: Date().addingTimeInterval(48 * 3600), uses: 0, maxUses: 5)
        invite = made
        return made
    }

    func activeInvite() async throws -> InviteInfo? { invite }
}

/// Everything the app's views expect in the environment, on made-up data.
struct PreviewEnvironment: ViewModifier {
    @State private var auth = AuthModel(service: PreviewAuthService())
    @State private var household: HouseholdModel
    @State private var calories: CalorieGoalModel
    @State private var recipes: RecipesModel
    @State private var plan: PlanModel
    @State private var pantry = PantryModel(service: PreviewPantryService())
    @State private var list = ShoppingListModel(service: PreviewShoppingListService())
    @State private var receipts = ReceiptsModel(service: PreviewReceiptService())
    @State private var prices = PricesModel(service: PreviewPriceService())
    @State private var reminders = RemindersModel(scheduler: SystemNotifications())
    @State private var kitchen = CookingModel(store: PhoneStore(name: "Preview"))
    @State private var photos: PhotosModel
    @State private var connectivity = Connectivity(fixed: true)
    @State private var toasts = ToastCenter()

    init() {
        let samples = PreviewRecipeService()
        _recipes = State(initialValue: RecipesModel(service: samples))
        _photos = State(initialValue: PhotosModel(service: PreviewPhotoService(recipes: samples), store: PhoneStore(name: "PreviewPhotos")))
        let home = PreviewHouseholdService(), goal = PreviewCalorieGoalService()
        _household = State(initialValue: HouseholdModel(service: home))
        _calories = State(initialValue: CalorieGoalModel(service: goal))
        _plan = State(initialValue: PlanModel(service: PreviewPlanService(recipes: samples, household: home, goal: goal)))
    }

    func body(content: Content) -> some View {
        content
            .environment(auth)
            .environment(household)
            .environment(calories)
            .environment(recipes)
            .environment(pantry)
            .environment(plan)
            .environment(list)
            .environment(receipts)
            .environment(prices)
            .environment(reminders)
            .environment(kitchen)
            .environment(photos)
            .environment(connectivity)
            .environment(toasts)
            .task { await auth.listen() }
            .task { await household.load() }
    }
}

extension View {
    func previewEnvironment() -> some View { modifier(PreviewEnvironment()) }
}
#endif
