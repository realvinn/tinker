import AppKit
import TinkerCore
import TouchBarCore

/// One coding agent's glance from Agent Usage: its name over short text ("1.2M today"), or, for an
/// agent whose logs record a limit, the share used ("62%") with a thin level bar along the bottom.
/// `agent` is "claude", "codex" or "auto" (the one closest to a limit).
///
/// Agent Usage reads its logs only while something looks, so this subscribes (`subscribe`) only
/// while the widget runs with the toy on, and lets go of the subscription (`AgentUsageSubscription`)
/// on suspend, tear-down and when the toy is switched off. It keeps the subscription and the last
/// glances (plain values), never the toy.
final class AgentUsageItem: ToyWidgetItem {
    private let agent: String
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private var subscription: AgentUsageSubscription?
    private var glances: [AgentUsageText.Glance] = []

    private static let barInset: CGFloat = 10
    private static let barHeight: CGFloat = 2

    init(identifier: NSTouchBarItem.Identifier, agent: String) {
        self.agent = AgentUsageFace.normalized(agent)
        super.init(identifier: identifier, toyID: AgentUsageToy.descriptor.id,
                   toyName: AgentUsageToy.descriptor.metadata.name)

        titleLabel.font = .systemFont(ofSize: 8, weight: .medium)
        titleLabel.textColor = NSColor(white: 1, alpha: 0.55)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let stack = NSStackView(views: [titleLabel, valueLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        for label in [titleLabel, valueLabel] {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
        }
        passiveView.addSubview(stack)
        let width = CGFloat(AgentUsageFace.width)
        NSLayoutConstraint.activate([
            passiveView.widthAnchor.constraint(equalToConstant: width),
            stack.centerXAnchor.constraint(equalTo: passiveView.centerXAnchor),
            // A touch above the middle: the bar takes the bottom two points.
            stack.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor, constant: -1),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: passiveView.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: passiveView.trailingAnchor, constant: -4),
        ])

        trackLayer.backgroundColor = NSColor(white: 1, alpha: 0.25).cgColor
        fillLayer.backgroundColor = NSColor.white.cgColor
        for layer in [trackLayer, fillLayer] {
            layer.cornerRadius = Self.barHeight / 2
            passiveView.layer?.addSublayer(layer)
        }
        trackLayer.frame = CGRect(x: Self.barInset, y: 1, width: width - 2 * Self.barInset, height: Self.barHeight)
        draw(AgentUsageFace.face(nil))
        setFaceAlpha(1)
        start()
    }

    // MARK: Subscription

    override func bind() {
        guard let toy = liveToy(AgentUsageToy.self) else { return }
        subscription = toy.subscribe { [weak self] glances in
            self?.glances = glances
            self?.refresh()
        }
        glances = toy.glances   // what is known already, until the first refresh lands
    }

    override func unbind() {
        subscription?.cancel()
        subscription = nil
        glances = []
    }

    // MARK: Look

    override func refresh() {
        let inputs = toyIsOn ? glances.map {
            AgentUsageFace.Input(agent: $0.agent.rawValue, name: $0.name, short: $0.short, level: $0.level)
        } : []
        draw(AgentUsageFace.face(AgentUsageFace.pick(inputs, choice: agent)))
        setFaceAlpha(1)
    }

    private func draw(_ face: AgentUsageFace.Face) {
        titleLabel.stringValue = face.title
        valueLabel.stringValue = face.value
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.isHidden = face.level == nil
        fillLayer.isHidden = face.level == nil
        let barWidth = CGFloat(AgentUsageFace.width) - 2 * Self.barInset
        fillLayer.frame = CGRect(x: Self.barInset, y: 1, width: barWidth * CGFloat(face.level ?? 0),
                                 height: Self.barHeight)
        CATransaction.commit()
    }
}
