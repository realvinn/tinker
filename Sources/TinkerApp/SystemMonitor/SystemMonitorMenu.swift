import AppKit
import TinkerCore

/// System Monitor's rows in the Tinker menu (System section), and the menu behind the optional
/// menu-bar readout. One row per reading ("CPU — 23%") that opens a submenu with its breakdown;
/// the CPU one also lists the top apps.
///
/// Live while open, free while closed: the menu subscribes to the hub at 1 s when it opens
/// (`begin()`, from `ToyMenuProviding.menuWillOpen` or the status item's own delegate) and cancels
/// when it closes (`end()`), so the sampler runs only while this menu is on screen. The 1 s is for
/// CPU, memory, network and battery; the sampler reads the two slow readings, temperature and disk,
/// about every 5 s whatever is asked (`SystemReading.minimumReadInterval`) and repeats their last
/// value in between. Rows are fresh
/// `NSMenuItem`s each time the menu is built, as `ToyMenuProviding` asks, and a snapshot only
/// changes their titles in place: a submenu being hovered keeps its highlight.
///
/// The top apps are measured once when the CPU submenu opens (`TopAppsCollector`), never on a timer.
/// This object is owned by the toy and keeps the hub weakly: after the toy is switched off a menu
/// that is still on screen simply stops updating.
@MainActor
final class SystemMonitorMenu: NSObject, NSMenuDelegate {
    private weak var hub: SystemMonitorHub?
    private var subscription: CancelHandle?
    private var rows: [SystemReading: ReadingRow] = [:]
    /// Readings that came back empty on this Mac (no battery, no sensors): their rows hide, and
    /// stay hidden in the menus built afterwards. Only the readings that need one sample can tell
    /// "absent" from "not yet": CPU and network are nil until their second sample.
    private var unavailable: Set<SystemReading> = []
    /// Keeps each top-apps controller alive: a menu's delegate is weak.
    private var topApps: [TopAppsSection] = []
    /// For the menu behind the menu-bar readout: "Settings…".
    var openSettings: (() -> Void)?

    init(hub: SystemMonitorHub) { self.hub = hub }

    // MARK: Rows

    /// Six fresh rows, in `SystemReading` order, titled with placeholders until the first snapshot
    /// (a few milliseconds after `begin()`).
    func makeRows() -> [NSMenuItem] {
        rows = [:]
        topApps = []
        return SystemReading.allCases.map { reading in
            let row = ReadingRow(reading)
            row.item.isHidden = unavailable.contains(reading)
            if reading == .cpu { topApps.append(TopAppsSection(submenu: row.submenu)) }
            rows[reading] = row
            return row.item
        }
    }

    // MARK: Live updates

    /// The menu is opening: sample at 1 s until `end()`.
    func begin() {
        guard subscription == nil, let hub else { return }
        subscription = hub.subscribe(Set(SystemReading.allCases), interval: 1) { [weak self] snapshot in
            self?.apply(snapshot)
        }
    }

    /// The menu closed.
    func end() {
        subscription?.cancel()
        subscription = nil
        topApps.forEach { $0.cancel() }
    }

    private func apply(_ snapshot: SystemSnapshot) {
        for (reading, row) in rows {
            if !reading.needsTwoSamples {
                if snapshot.has(reading) { unavailable.remove(reading) } else { unavailable.insert(reading) }
                row.item.isHidden = unavailable.contains(reading)
            }
            row.apply(snapshot)
        }
    }

    // MARK: The menu-bar readout's menu

    /// An empty menu that fills itself as it opens, with the same rows and a way into Settings.
    func makeStatusItemMenu() -> NSMenu {
        let menu = NSMenu(title: "System Monitor")
        menu.autoenablesItems = false
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        makeRows().forEach(menu.addItem)
        if let openSettings {
            menu.addItem(.separator())
            let settings = MenuAction.item(title: "Settings…", handler: openSettings)
            menu.addItem(settings)
        }
    }

    func menuWillOpen(_ menu: NSMenu) { begin() }
    func menuDidClose(_ menu: NSMenu) { end() }
}

// MARK: - One reading's row

/// A row and its submenu. The title is rewritten on every snapshot; the breakdown below it is
/// rewritten in place while its labels are unchanged, and rebuilt (rarely: a charger is plugged in)
/// when they change.
@MainActor
private final class ReadingRow {
    let reading: SystemReading
    let item: NSMenuItem
    let submenu: NSMenu
    private var labels: [String] = []
    private var detailItems: [NSMenuItem] = []

    init(_ reading: SystemReading) {
        self.reading = reading
        item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        submenu = NSMenu(title: reading.title)
        submenu.autoenablesItems = false
        item.submenu = submenu
        apply(SystemSnapshot())
    }

    func apply(_ snapshot: SystemSnapshot) {
        item.attributedTitle = ReadoutFont.menuText(SystemFormat.menuTitle(reading, snapshot))
        let lines = SystemFormat.details(reading, snapshot)
        if lines.map(\.label) == labels, !labels.isEmpty {
            for (row, line) in zip(detailItems, lines) { row.attributedTitle = ReadoutFont.menuText(line.title) }
            return
        }
        detailItems.forEach(submenu.removeItem)
        detailItems = []
        labels = lines.map(\.label)
        let shown = lines.isEmpty ? [DetailLine(reading.title, SystemFormat.placeholder)] : lines
        for (index, line) in shown.enumerated() {
            let row = NSMenuItem(title: line.title, action: nil, keyEquivalent: "")
            row.attributedTitle = ReadoutFont.menuText(line.title)
            row.isEnabled = !lines.isEmpty
            submenu.insertItem(row, at: index)
            detailItems.append(row)
        }
        if lines.isEmpty { labels = [] }
    }
}

// MARK: - Top apps

/// The CPU submenu's "Top Apps" block. It sits below the breakdown, is filled once each time the
/// submenu opens and is dropped when it closes: no timer, and an open submenu never has a stale list.
@MainActor
private final class TopAppsSection: NSObject, NSMenuDelegate {
    private weak var submenu: NSMenu?
    private var rows: [NSMenuItem] = []
    private var task: CancelHandle?

    init(submenu: NSMenu) {
        self.submenu = submenu
        super.init()
        submenu.delegate = self
        submenu.addItem(.separator())
        submenu.addItem(.sectionHeader(title: "Top Apps"))
        show(message: "Not measured yet")
    }

    func menuWillOpen(_ menu: NSMenu) {
        show(message: "Measuring…")
        task = TopAppsCollector.measure { [weak self] result in self?.show(result) }
    }

    func menuDidClose(_ menu: NSMenu) { cancel() }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func clear() {
        rows.forEach { submenu?.removeItem($0) }
        rows = []
    }

    private func show(message: String) {
        clear()
        let row = NSMenuItem(title: message, action: nil, keyEquivalent: "")
        row.isEnabled = false
        submenu?.addItem(row)
        rows = [row]
    }

    private func show(_ result: [TopAppsCollector.Row]) {
        guard !result.isEmpty else { return show(message: "Nothing busy") }
        clear()
        for entry in result {
            let title = "\(MenuPlan.truncated(entry.name, limit: 32)) — \(entry.percentText)"
            let row = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            row.attributedTitle = ReadoutFont.menuText(title)
            row.image = entry.icon
            submenu?.addItem(row)
            rows.append(row)
        }
    }
}

// MARK: - Fonts

enum ReadoutFont {
    /// The system font at the given size with tabular digits, so a number that changes every second
    /// does not make its row (or the menu bar item) shiver.
    static func monospacedDigits(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    /// A menu row's text: the menu font's size, tabular digits, and no colour of its own so the
    /// system still draws it right in the highlight.
    static func menuText(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: monospacedDigits(size: NSFont.menuFont(ofSize: 0).pointSize)])
    }
}
