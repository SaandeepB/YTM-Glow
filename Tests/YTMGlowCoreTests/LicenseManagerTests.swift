import Foundation
import Testing
@testable import YTMGlowCore

/// Stands in for Dodo's license endpoints.
private final class FakeStore: @unchecked Sendable {
    var replies: [String: (Int, String)] = [:]
    var offline = false
    private(set) var calls: [String] = []
    private(set) var hosts: Set<String> = []

    func handle(_ request: URLRequest) throws -> (Data, Int) {
        let action = request.url!.lastPathComponent
        calls.append(action)
        hosts.insert(request.url!.host!)
        if offline { throw URLError(.notConnectedToInternet) }
        let (status, body) = replies[action] ?? (500, "")
        return (Data(body.utf8), status)
    }
}

@Suite @MainActor struct LicenseManagerTests {
    private let store = FakeStore()
    private let defaults = UserDefaults(suiteName: "license-tests-\(UUID().uuidString)")!
    private let config = LicenseConfig(productID: "pdt_ours", checkoutURL: URL(string: "https://example.com")!, testMode: false, price: "₹799")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func manager(after seconds: TimeInterval = 0) -> LicenseManager {
        let store = store, date = start.addingTimeInterval(seconds)
        return LicenseManager(config: config, defaults: defaults, now: { date }, transport: { try store.handle($0) })
    }

    private func subscribe(product: String = "pdt_ours") {
        store.replies["activate"] = (201, #"{"id":"lki_1","business_id":"b","product":{"product_id":"\#(product)","name":"x"}}"#)
        store.replies["deactivate"] = (200, "")
    }

    @Test func buildsWithoutAStoreAreUnlocked() {
        #expect(LicenseConfig(info: [:]) == nil)
        #expect(LicenseConfig(info: ["YTMGlowProductID": "p", "YTMGlowCheckoutURL": "http://insecure.example"]) == nil)
        #expect(LicenseManager(config: nil, defaults: defaults).isEntitled)
    }

    @Test func activationUnlocksAndPersists() async {
        subscribe()
        let license = manager()
        #expect(!license.isEntitled)
        await license.activate("  key-1 \n")
        #expect(license.isEntitled)
        #expect(store.hosts == ["live.dodopayments.com"])
        #expect(manager(after: 60).isEntitled, "still unlocked after a relaunch")
    }

    @Test func rejectsOtherSellersKeysAndBadKeys() async {
        subscribe(product: "pdt_someone_else")
        let license = manager()
        await license.activate("key-1")
        #expect(!license.isEntitled)
        #expect(store.calls == ["activate", "deactivate"])
        for status in [403, 404, 422, 500] {
            store.replies["activate"] = (status, "{}")
            await license.activate("key-1")
            #expect(!license.isEntitled && license.message != nil)
        }
    }

    @Test func lapsedSubscriptionLocksAndPaidOneUnlocksAgain() async {
        subscribe()
        await manager().activate("key-1")
        let nextDay = manager(after: 25 * 3600)
        store.replies["validate"] = (200, #"{"valid":false}"#)
        await nextDay.refresh()
        #expect(!nextDay.isEntitled)
        #expect(nextDay.hasKey)
        #expect(!manager(after: 26 * 3600).isEntitled)
        store.replies["validate"] = (200, #"{"valid":true}"#)
        await nextDay.refresh()
        #expect(nextDay.isEntitled)
    }

    @Test func worksOfflineForAWeekOnly() async {
        subscribe()
        await manager().activate("key-1")
        store.offline = true
        let sixDays = manager(after: 6 * 86400)
        await sixDays.refresh()
        #expect(sixDays.isEntitled)
        let eightDays = manager(after: 8 * 86400)
        await eightDays.refresh()
        #expect(!eightDays.isEntitled)
        #expect(eightDays.message != nil)
    }

    @Test func checksAtMostDailyAndDeactivates() async {
        subscribe()
        let license = manager()
        await license.activate("key-1")
        await license.refresh()
        #expect(store.calls == ["activate"])
        store.offline = true
        await license.deactivate()
        #expect(license.isEntitled, "keeps the activation if it couldn't be freed")
        store.offline = false
        await license.deactivate()
        #expect(!license.isEntitled && !license.hasKey)
    }
}
