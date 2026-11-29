import SwiftUI
import StoreKit

/// Caraoke Plus paywall: unified Stage Amber brand identity over cinema dark,
/// 3-column horizontal plan grid (accessible ViewThatFits fallback), dynamic
/// storefront savings %, animated trial-clarity strip, and price shimmer.
struct PaywallView: View {
    @ObservedObject var purchases: PurchaseManager
    let onDismiss: () -> Void

    @State private var selectedProductID: String = CaraokeProducts.yearly
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Display Monthly | Yearly (center hero) | Lifetime cleanly left-to-right.
    private var orderedOffers: [PlanOffer] {
        let order = [CaraokeProducts.monthly, CaraokeProducts.yearly, CaraokeProducts.lifetime]
        return order.compactMap { id in
            purchases.planOffers.first(where: { $0.productID == id })
        }
    }

    var body: some View {
        ZStack {
            // Cinema dark canvas with subtle radial Stage Amber warmth at top
            Color(hex: 0x09090B).ignoresSafeArea()
            RadialGradient(
                colors: [Color(hex: 0xFF9845).opacity(0.22), Color.clear],
                center: UnitPoint(x: 0.5, y: 0.06),
                startRadius: 10,
                endRadius: 340
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button {
                        Haptics.soft()
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white.opacity(0.75))
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.white.opacity(0.10)))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TactileButtonStyle(pressedScale: 0.9, haptic: false))
                    .accessibilityLabel("Close paywall")
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 22) {
                        // Hero Crown & Copy
                        VStack(spacing: 10) {
                            ZStack {
                                Circle()
                                    .fill(AppTheme.stageAmberGradient)
                                    .frame(width: 58, height: 58)
                                Image(systemName: "crown.fill")
                                    .font(.system(size: 26, weight: .bold))
                                    .foregroundColor(.black)
                            }
                            .shadow(color: AppTheme.darkAccent.opacity(0.38), radius: 18, y: 6)

                            Text("Caraoke Plus")
                                .font(.system(size: 28, weight: .bold))
                                .tracking(-0.4)
                                .foregroundColor(.white)

                            Text("Real-time synced lyrics across CarPlay, Lock Screen, Dynamic Island, and Home Screen.")
                                .font(.subheadline)
                                .foregroundColor(.white.opacity(0.66))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 20)
                        }

                        // Concise 4-point benefits
                        VStack(alignment: .leading, spacing: 10) {
                            featureRow(icon: "car.fill", title: "CarPlay Dashboard synced lyrics")
                            featureRow(icon: "lock.fill", title: "Lock Screen & Dynamic Island Live Activity")
                            featureRow(icon: "square.grid.2x2.fill", title: "Vinyl & cover-adaptive Home Screen widgets")
                            featureRow(icon: "timer", title: "Bluetooth timing offset & bilingual subtitles")
                        }
                        .padding(16)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
                        .padding(.horizontal, 20)

                        if purchases.isEntitled {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundColor(AppTheme.ok)
                                Text("Caraoke Plus is active on this account.")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.white)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.ok.opacity(0.14)))
                            .padding(.horizontal, 20)
                        }

                        // 3-Column Horizontal Plan Grid (falls back cleanly for large Dynamic Type)
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .bottom, spacing: 10) {
                                ForEach(orderedOffers, id: \.productID) { offer in
                                    compactPlanCard(offer: offer, isSelected: selectedProductID == offer.productID)
                                }
                            }

                            VStack(spacing: 10) {
                                ForEach(orderedOffers, id: \.productID) { offer in
                                    compactPlanCard(offer: offer, isSelected: selectedProductID == offer.productID)
                                }
                            }
                        }
                        .padding(.horizontal, 20)

                        // Animated Trial & Billing Clarity Strip (60fps.design 004)
                        trialClarityStrip
                            .padding(.horizontal, 20)

                        if purchases.loadFailed {
                            VStack(spacing: 8) {
                                Text("Could not reach the App Store. Check your connection.")
                                    .font(.caption)
                                    .foregroundColor(AppTheme.warn)
                                Button("Retry") {
                                    Task { await purchases.loadProducts() }
                                }
                                .font(.caption.weight(.bold))
                                .foregroundColor(AppTheme.darkAccent)
                            }
                        }

                        if let message = purchases.purchaseMessage {
                            Text(message)
                                .font(.subheadline)
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 20)
                        }

                        // Primary CTA
                        Button {
                            handlePurchase()
                        } label: {
                            HStack {
                                if purchases.purchaseInFlight {
                                    ProgressView().tint(.black)
                                } else {
                                    Text(ctaButtonText)
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundColor(.black)
                                        .contentTransition(reduceMotion ? ContentTransition.identity : ContentTransition.opacity)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 54)
                            .background(AppTheme.stageAmberGradient)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: AppTheme.darkAccent.opacity(0.32), radius: 12, y: 4)
                        }
                        .buttonStyle(TactileButtonStyle(pressedScale: 0.97))
                        .disabled(purchases.purchaseInFlight || purchases.product(for: selectedProductID) == nil)
                        .opacity(purchases.product(for: selectedProductID) == nil ? 0.55 : 1)
                        .padding(.horizontal, 20)

                        Text("Subscriptions renew automatically unless canceled in iOS Settings at least 24 hours before renewal.")
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 18) { legalActions }
                            VStack(spacing: 10) { legalActions }
                        }
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.68))
                        .padding(.bottom, 24)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            Analytics.signal("paywall_viewed")
            if purchases.products.isEmpty {
                Task { await purchases.loadProducts() }
            }
        }
    }

    // MARK: - Trial Clarity Strip

    private var trialClarityStrip: some View {
        let copy = clarityCopy(for: selectedProductID)
        return HStack(spacing: 10) {
            Image(systemName: copy.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(AppTheme.darkAccent)
            Text(copy.text)
                .font(.caption.weight(.medium))
                .foregroundColor(.white.opacity(0.84))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AppTheme.darkAccent.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(AppTheme.darkAccent.opacity(0.24), lineWidth: 0.75)
        )
        .id(selectedProductID)
        .transition(.blurCrossfade(reduceMotion: reduceMotion))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: selectedProductID)
    }

    private func clarityCopy(for productID: String) -> (icon: String, text: String) {
        let price = purchases.product(for: productID)?.displayPrice
        if productID == CaraokeProducts.lifetime {
            return ("infinity", "Pay once\(price.map { " (\($0))" } ?? "") · Unlock every Caraoke Plus feature forever.")
        }
        if let intro = purchases.introOfferDescription(for: productID) {
            let period = productID == CaraokeProducts.yearly ? "year" : "month"
            let thenText = price.map { " then \($0)/\(period)" } ?? ""
            return ("calendar.badge.clock", "Today: \(intro)\(thenText). Cancel anytime in Settings.")
        }
        if productID == CaraokeProducts.yearly {
            return ("sparkles", "Best value\(price.map { " at \($0)/year" } ?? ""). Cancel anytime in Settings.")
        }
        return ("arrow.triangle.2.circlepath", "Flexible monthly billing\(price.map { " at \($0)/month" } ?? ""). Cancel anytime.")
    }

    // MARK: - Plan Cards

    private func compactPlanCard(offer: PlanOffer, isSelected: Bool) -> some View {
        let badge = planBadge(for: offer.productID)
        return Button {
            guard selectedProductID != offer.productID else { return }
            Haptics.selection()
            if reduceMotion {
                selectedProductID = offer.productID
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    selectedProductID = offer.productID
                }
            }
        } label: {
            VStack(spacing: 8) {
                if let badge {
                    Text(badge.text)
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundColor(badge.accent ? .black : .white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(badge.accent ? AppTheme.darkAccent : Color.white.opacity(0.16)))
                } else {
                    Color.clear.frame(height: 18)
                }

                Text(offer.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(isSelected ? 1.0 : 0.78))

                if purchases.isLoadingProducts && purchases.product(for: offer.productID) == nil {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 58, height: 22)
                } else {
                    Text(purchases.priceText(for: offer))
                        .font(.system(size: 18, weight: .bold).monospacedDigit())
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Text(shortCadence(for: offer.productID))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.58))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isSelected ? Color(hex: 0x1D1916) : Color(hex: 0x131316))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(isSelected ? AppTheme.darkAccent : Color.white.opacity(0.10), lineWidth: isSelected ? 1.75 : 0.75)
            )
            .scaleEffect(isSelected && !reduceMotion ? 1.02 : 1.0)
        }
        .buttonStyle(TactileButtonStyle(pressedScale: 0.96, haptic: false))
        .disabled(purchases.purchaseInFlight)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func planBadge(for productID: String) -> (text: String, accent: Bool)? {
        if productID == CaraokeProducts.yearly {
            let pct = purchases.yearlySavingsPercent ?? 58
            return ("SAVE \(pct)%", true)
        }
        if productID == CaraokeProducts.lifetime {
            return ("ONE-TIME", false)
        }
        return nil
    }

    private func shortCadence(for productID: String) -> String {
        if productID == CaraokeProducts.lifetime { return "Forever" }
        if productID == CaraokeProducts.yearly { return "per year" }
        return "per month"
    }

    // MARK: - Actions & Helpers

    @ViewBuilder
    private var legalActions: some View {
        Button("Restore Purchases") {
            Task { await purchases.restore() }
        }
        .disabled(purchases.purchaseInFlight)
        Link("Terms of Use", destination: URL(string: "https://caraokeapp.com/terms")!)
        Link("Privacy Policy", destination: URL(string: "https://caraokeapp.com/privacy")!)
    }

    private var ctaButtonText: String {
        if let trial = purchases.freeTrialLabel(for: selectedProductID) {
            return "Start \(trial)"
        }
        if selectedProductID == CaraokeProducts.monthly {
            return "Subscribe Monthly"
        } else if selectedProductID == CaraokeProducts.lifetime {
            return "Get Lifetime Access"
        } else {
            return "Subscribe Yearly"
        }
    }

    private func handlePurchase() {
        guard let product = purchases.product(for: selectedProductID) else { return }
        Task {
            let success = await purchases.purchase(product)
            if success {
                Haptics.success()
                Analytics.signal("purchase_completed", parameters: ["product": selectedProductID])
                onDismiss()
            }
        }
    }

    private func featureRow(icon: String, title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(AppTheme.darkAccent)
                .frame(width: 22)
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(0.9))
            Spacer()
        }
    }
}
