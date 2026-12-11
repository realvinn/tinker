import AppKit
import TinkerCore

/// Agent Usage's rows in the Tinker menu: one compact row per agent that has data, each opening a
/// submenu with the detail, or one greyed row saying why there is none
/// (`AgentUsageText.menuPlaceholder`). Never nothing: a toy that is on shows that it is, and the
/// in-place update below needs a row of its own in the menu to find its place by.
///
/// The menu is built on the main thread when it opens, and reading logs is not allowed there, so
/// the rows show the last finished result (or "Reading logs…" the very first time). The toy starts
/// a background refresh at the same moment; when it lands, `update(report:)` rewrites the rows
/// that are on screen in place, so the numbers you see are the new ones a moment later. A menu that
/// has already closed has dropped its items, so an update then has nothing to touch.
@MainActor
final class AgentUsageMenu {
    /// The rows of the menu that is, or was last, open.
    private var owned: [NSMenuItem] = []
    private var context: ToyMenuContext?
    private var refresh: (() -> Void)?
    private var shown = AgentUsageSettings()

    func reset() {
        owned = []
        context = nil
        refresh = nil
    }

    /// Fresh rows for a menu that is opening.
    func rows(report: AgentUsageReport?, shown: AgentUsageSettings, context: ToyMenuContext,
              refresh: @escaping () -> Void) -> [NSMenuItem] {
        self.context = context
        self.refresh = refresh
        self.shown = shown
        owned = makeRows(report: report)
        return owned
    }

    /// Replaces the rows in the open menu with ones built from the new result.
    func update(report: AgentUsageReport) {
        guard let first = owned.first, let menu = first.menu, context != nil else { return }
        let index = menu.index(of: first)
        guard index >= 0 else { return }
        let fresh = makeRows(report: report)
        for item in owned where item.menu === menu { menu.removeItem(item) }
        for (offset, item) in fresh.enumerated() { menu.insertItem(item, at: min(index + offset, menu.numberOfItems)) }
        owned = fresh
    }

    private func makeRows(report: AgentUsageReport?) -> [NSMenuItem] {
        guard let context else { return [] }
        if let placeholder = AgentUsageText.menuPlaceholder(report, settings: shown) {
            return [context.placeholder(placeholder)]
        }
        guard let report else { return [] }
        return report.agents
            .filter { shown.isShown($0.agent) }
            .compactMap { agentReport -> NSMenuItem? in
                guard let title = AgentUsageText.menuTitle(agentReport, time: AgentUsageClock.time) else { return nil }
                return context.submenu(title) { submenu in
                    fill(submenu, with: agentReport, generatedAt: report.generatedAt, context: context)
                }
            }
    }

    private func fill(_ menu: NSMenu, with report: AgentReport, generatedAt: Date, context: ToyMenuContext) {
        for row in AgentUsageText.details(report, now: generatedAt, time: AgentUsageClock.time) {
            switch row {
            case .info(let text): menu.addItem(context.placeholder(text))
            case .heading(let text): menu.addItem(NSMenuItem.sectionHeader(title: text))
            case .separator: menu.addItem(.separator())
            }
        }
        menu.addItem(.separator())
        let refresh = self.refresh
        menu.addItem(context.item("Refresh Now") { refresh?() })
        menu.addItem(context.placeholder("Updated \(AgentUsageClock.time(generatedAt)) · estimated from local logs"))
    }
}
