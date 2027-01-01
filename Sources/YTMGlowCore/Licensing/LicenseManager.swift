import Foundation

/// Where to buy and which product unlocks Pro. Comes from the app's
/// Info.plist, written by `scripts/release.sh`; builds without it are unlocked.
public struct LicenseConfig: Equatable, Sendable {
    public var productID: String
    public var checkoutURL: URL
    public var apiBase: URL
    public var price: String

    public init(productID: String, checkoutURL: URL, testMode: Bool, price: String) {
        self.productID = productID
        self.checkoutURL = checkoutURL
        apiBase = URL(string: testMode ? "https://test.dodopayments.com" : "https://live.dodopayments.com")!
        self.price = price
    }

    public init?(info: [String: Any]) {
        guard let product = info["YTMGlowProductID"] as? String, !product.isEmpty,
              let link = info["YTMGlowCheckoutURL"] as? String, let url = URL(string: link), url.scheme == "https" else { return nil }
        self.init(productID: product, checkoutURL: url, testMode: info["YTMGlowTestMode"] as? Bool ?? false,
                  price: info["YTMGlowPrice"] as? String ?? "")
    }
}

/// Unlocks Pro with a Dodo Payments license key. Dodo disables the key when
/// the subscription ends or a payment fails, and enables it again once it's paid.
///
/// Uses Dodo's public license endpoints, so the app carries no secret.
@MainActor
public final class LicenseManager: ObservableObject {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    /// Re-check this often, and keep working this long without reaching Dodo.
    public static let checkInterval: TimeInterval = 24 * 3600
    public static let offlineGrace: TimeInterval = 7 * 24 * 3600

    struct Record: Codable, Equatable {
        var key: String
        var instance: String
        /// Last time Dodo said the key is valid; nil once it says it isn't.
        var validatedAt: Date?
    }

    public let config: LicenseConfig?
    @Published public private(set) var isEntitled: Bool
    @Published public private(set) var isBusy = false
    @Published public private(set) var message: String?
    @Published private(set) var record: Record?
    public var hasKey: Bool { record != nil }

    private let defaults: UserDefaults
    private let transport: Transport
    private let now: () -> Date
    private static let storageKey = "license"

    public init(config: LicenseConfig?, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
                transport: @escaping Transport = LicenseManager.urlSession) {
        self.config = config
        self.defaults = defaults
        self.now = now
        self.transport = transport
        let record = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
        self.record = record
        isEntitled = config == nil || Self.isCurrent(record, at: now())
    }

    public func activate(_ input: String) async {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let config, !isBusy, !key.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        guard let (data, status) = try? await post("activate", ["license_key": key, "name": "Mac"]) else {
            message = "Couldn't reach the license server. Check your connection."
            return
        }
        switch status {
        case 200, 201:
            guard let activation = try? JSONDecoder().decode(Activation.self, from: data) else {
                message = "Unexpected reply from the license server."
                return
            }
            // The endpoint accepts keys from every Dodo seller, so check it's ours.
            guard activation.product.product_id == config.productID else {
                _ = try? await post("deactivate", ["license_key": key, "license_key_instance_id": activation.id])
                message = "That key is for a different product."
                return
            }
            save(Record(key: key, instance: activation.id, validatedAt: now()))
        case 403: message = "That license key isn't active."
        case 404: message = "That license key wasn't found."
        case 422: message = "This key is already used on its maximum number of Macs."
        default: message = "The license server had a problem (\(status)). Try again."
        }
    }

    /// Call regularly; asks Dodo at most once per `checkInterval` while active.
    public func refresh(force: Bool = false) async {
        guard config != nil, let current = record, !isBusy else { return }
        if !force, let last = current.validatedAt, abs(now().timeIntervalSince(last)) < Self.checkInterval { return }
        isBusy = true
        defer { isBusy = false }
        let reply = try? await post("validate", ["license_key": current.key, "license_key_instance_id": current.instance])
        if let (data, status) = reply, status == 200, let validation = try? JSONDecoder().decode(Validation.self, from: data) {
            var updated = current
            updated.validatedAt = validation.valid ? now() : nil
            message = validation.valid ? nil : "Your Pro license isn't active."
            save(updated)
        } else {
            save(current) // offline: entitled until the grace period runs out
            if !isEntitled { message = "Couldn't confirm your Pro license. Connect to the internet and check again." }
        }
    }

    /// Frees this Mac's activation so the key can be used elsewhere.
    public func deactivate() async {
        guard let current = record, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let reply = try? await post("deactivate", ["license_key": current.key, "license_key_instance_id": current.instance])
        // 403/404: Dodo no longer knows this activation, so there's nothing left to free.
        guard let status = reply?.1, [200, 403, 404].contains(status) else {
            message = "Couldn't reach the license server. Try again."
            return
        }
        message = nil
        save(nil)
    }

    // MARK: - Private

    private struct Activation: Decodable {
        struct Product: Decodable { var product_id: String }
        var id: String
        var product: Product
    }

    private struct Validation: Decodable { var valid: Bool }

    private static func isCurrent(_ record: Record?, at date: Date) -> Bool {
        guard let last = record?.validatedAt else { return false }
        return abs(date.timeIntervalSince(last)) < offlineGrace
    }

    private func save(_ new: Record?) {
        if record != new {
            record = new
            defaults.set(new.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.storageKey)
        }
        let entitled = config == nil || Self.isCurrent(new, at: now())
        if entitled != isEntitled { isEntitled = entitled }
    }

    private func post(_ action: String, _ body: [String: String]) async throws -> (Data, Int) {
        guard let config else { throw URLError(.badURL) }
        var request = URLRequest(url: config.apiBase.appendingPathComponent("licenses/\(action)"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await transport(request)
    }

    public nonisolated static let urlSession: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
