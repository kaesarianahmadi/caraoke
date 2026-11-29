import Foundation
import StoreKit
#if canImport(RevenueCat)
import RevenueCat
#endif

/// Purchase Manager supporting RevenueCat + StoreKit 2:
/// - Connects to RevenueCat backend if configured (or API key set in Secrets)
/// - Native StoreKit 2 transactions as source of truth
/// - Provides entitlement state, product loading, dynamic savings, and trial copy
@MainActor
final class PurchaseManager: ObservableObject {

    @Published private(set) var products: [Product] = []
    @Published private(set) var isLoadingProducts = true
    @Published private(set) var isEntitled = false
    @Published private(set) var loadFailed = false
    @Published private(set) var purchaseInFlight = false
    @Published private(set) var purchaseMessage: String?

    var planOffers: [PlanOffer] { PaywallContent.plans }

    private var updatesTask: Task<Void, Never>?

    init() {
        #if canImport(RevenueCat)
        if let key = SecretsLoader.revenueCatAPIKey {
            #if DEBUG
            Purchases.configure(withAPIKey: key)
            #else
            if !key.hasPrefix("test_") {
                Purchases.configure(withAPIKey: key)
            }
            #endif
        }
        #endif

        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result {
                    await transaction.finish()
                }
                await self?.refreshEntitlement()
            }
        }
        Task {
            await refreshEntitlement()
            await loadProducts()
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    func loadProducts() async {
        isLoadingProducts = true
        loadFailed = false
        defer { isLoadingProducts = false }
        do {
            products = try await Product.products(for: CaraokeProducts.all.sorted())
            loadFailed = products.isEmpty
        } catch {
            loadFailed = true
        }
    }

    @discardableResult
    func purchase(_ product: Product) async -> Bool {
        guard !purchaseInFlight else { return false }
        purchaseInFlight = true
        purchaseMessage = nil
        defer { purchaseInFlight = false }

        #if canImport(RevenueCat)
        if Purchases.isConfigured {
            do {
                guard let rcProduct = try await Purchases.shared.products([product.id]).first else {
                    purchaseMessage = "This product is unavailable. Please try again later."
                    return false
                }
                let result = try await Purchases.shared.purchase(product: rcProduct)
                if result.userCancelled { return false }
                if result.customerInfo.entitlements[CaraokeProducts.entitlementID]?.isActive == true {
                    isEntitled = true
                    return true
                }
                purchaseMessage = "Purchase not confirmed. If approval is pending, access will update after approval."
            } catch {
                let nsError = error as NSError
                if nsError.domain == RevenueCat.ErrorCode.errorDomain {
                    if nsError.code == RevenueCat.ErrorCode.purchaseCancelledError.rawValue { return false }
                    if nsError.code == RevenueCat.ErrorCode.paymentPendingError.rawValue {
                        purchaseMessage = "Purchase pending approval. Access will update after approval."
                        return false
                    }
                }
                purchaseMessage = "Purchase failed: \(error.localizedDescription)"
            }
            return false
        }
        #endif

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    await transaction.finish()
                    await refreshEntitlement()
                    return true
                case .unverified:
                    purchaseMessage = "Purchase could not be verified. Please contact Apple Support."
                    return false
                }
            case .userCancelled:
                return false
            case .pending:
                purchaseMessage = "Purchase pending approval. Access will update after approval."
                return false
            @unknown default:
                purchaseMessage = "Purchase could not be completed. Please try again."
                return false
            }
        } catch {
            purchaseMessage = "Purchase failed: \(error.localizedDescription)"
            return false
        }
    }

    func restore() async {
        guard !purchaseInFlight else { return }
        purchaseInFlight = true
        purchaseMessage = nil
        defer { purchaseInFlight = false }
        do {
            #if canImport(RevenueCat)
            if Purchases.isConfigured {
                _ = try await Purchases.shared.restorePurchases()
            }
            #endif
            try await AppStore.sync()
            await refreshEntitlement()
            purchaseMessage = isEntitled ? "Purchases restored." : "No purchases found to restore."
        } catch {
            purchaseMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    func refreshEntitlement() async {
        #if canImport(RevenueCat)
        if Purchases.isConfigured, let info = try? await Purchases.shared.customerInfo() {
            if info.entitlements[CaraokeProducts.entitlementID]?.isActive == true {
                isEntitled = true
                return
            }
        }
        #endif

        var owned = Set<String>()
        for await entitlement in Transaction.currentEntitlements {
            if case .verified(let transaction) = entitlement,
               CaraokeProducts.all.contains(transaction.productID) {
                owned.insert(transaction.productID)
            }
        }
        isEntitled = CaraokeProducts.isEntitled(productIDs: owned)
    }

    func product(for productID: String) -> Product? {
        products.first(where: { $0.id == productID })
    }

    func priceText(for offer: PlanOffer) -> String {
        if let product = product(for: offer.productID) {
            return product.displayPrice
        }
        return isLoadingProducts ? "—" : "Unavailable"
    }

    /// Dynamically computes annual discount vs 12× monthly storefront price (e.g. 58%).
    var yearlySavingsPercent: Int? {
        guard let monthly = product(for: CaraokeProducts.monthly),
              let yearly = product(for: CaraokeProducts.yearly) else {
            return nil
        }
        let annualized = NSDecimalNumber(decimal: monthly.price * 12).doubleValue
        let annual = NSDecimalNumber(decimal: yearly.price).doubleValue
        guard annualized > 0, annual < annualized else { return nil }
        return Int(round(((annualized - annual) / annualized) * 100))
    }

    func hasFreeTrial(for productID: String) -> Bool {
        product(for: productID)?.subscription?.introductoryOffer?.paymentMode == .freeTrial
    }

    func freeTrialLabel(for productID: String) -> String? {
        guard let intro = product(for: productID)?.subscription?.introductoryOffer,
              intro.paymentMode == .freeTrial else {
            return nil
        }
        let count = intro.period.value * intro.periodCount
        let singularUnit: String
        switch intro.period.unit {
        case .day: singularUnit = "Day"
        case .week: singularUnit = "Week"
        case .month: singularUnit = "Month"
        case .year: singularUnit = "Year"
        @unknown default: singularUnit = "Period"
        }
        return "\(count)-\(singularUnit) Free Trial"
    }

    func introOfferDescription(for productID: String) -> String? {
        guard let product = product(for: productID),
              let intro = product.subscription?.introductoryOffer else {
            return nil
        }
        let count = intro.period.value * intro.periodCount
        let singularUnit: String
        let pluralUnit: String
        switch intro.period.unit {
        case .day: singularUnit = "day"; pluralUnit = count == 1 ? "day" : "days"
        case .week: singularUnit = "week"; pluralUnit = count == 1 ? "week" : "weeks"
        case .month: singularUnit = "month"; pluralUnit = count == 1 ? "month" : "months"
        case .year: singularUnit = "year"; pluralUnit = count == 1 ? "year" : "years"
        @unknown default: singularUnit = "period"; pluralUnit = "periods"
        }
        if intro.paymentMode == .freeTrial {
            return "\(count)-\(singularUnit) free trial"
        }
        return "\(intro.displayPrice) for \(count) \(pluralUnit)"
    }
}
