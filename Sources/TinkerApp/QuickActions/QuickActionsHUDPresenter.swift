import TinkerCore

/// Forwards a `QuickActionsText.HUD` (pure, tested) to the one shared `GlassHUD`.
@MainActor
enum QuickActionsHUDPresenter {
    static func show(_ hud: QuickActionsText.HUD) {
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
    }
}
