import OmiTheme
import SwiftUI

extension SettingsContentView {
  /// Retained ladder-v1 plans section. Its rollout stays retired/off; every plan string comes
  /// from the backend payload when exercised by tests.
  var storefrontPlanSection: some View {
    let subscription = userSubscription?.subscription
    let reloadKey = [
      subscription?.plan.rawValue ?? "", subscription?.currentPriceId ?? "",
      subscription?.cancelAtPeriodEnd == true ? "cancel" : "",
    ].joined(separator: "|")
    return VStack(spacing: OmiSpacing.lg) {
      StorefrontBudgetEntry(
        livePlanId: subscription?.plan.rawValue, busyPriceId: activeCheckoutPriceId, error: nil,
        reloadKey: reloadKey, onPurchase: startStorefrontCheckout, onManage: openCustomerPortal)
      settingsGroup(settingId: "planusage.purchase") {
        StorefrontPlansSection(
          source: "macos_settings_view", livePlanId: subscription?.plan.rawValue,
          busyPriceId: activeCheckoutPriceId, error: subscriptionError, reloadKey: reloadKey,
          onPurchase: startStorefrontCheckout, onManage: openCustomerPortal)
      }
    }
  }

  func storefrontFeatureEntry(_ trigger: PlanStorefront.Trigger) -> some View {
    StorefrontFeatureEntry(
      trigger: trigger, livePlanId: userSubscription?.subscription.plan.rawValue,
      onPurchase: startStorefrontCheckout, onManage: openCustomerPortal)
  }

  func startStorefrontCheckout(_ tier: PlanStorefront.Tier, _ price: PlanStorefront.Price) {
    guard let priceId = price.id else { return }
    selectedPlanIdForCheckout = tier.planId
    startCheckout(for: priceId, selection: (tier.planId, price.interval.rawValue))
  }
}
