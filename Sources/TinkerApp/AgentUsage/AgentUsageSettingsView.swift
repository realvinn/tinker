import SwiftUI
import TinkerCore

/// Agent Usage's Settings sections: the numbers (while the toy is on), which agents are read, what
/// is read and from where, and how the estimate is made. It asks the toy for a refresh when it
/// appears (and once a minute while visible) and has a Refresh button; with the toy off there is
/// no instance, so no numbers and no refresh, only the choice of agents.
///
/// The closures stand in for the toy: a page must not keep a switched-off toy alive.
struct AgentUsageSettingsView: View {
    let model: AgentUsageModel
    let onChange: (AgentUsageSettings) -> Void
    let onRefresh: (() -> Void)?
    let onAppear: (() -> Void)?
    let onDisappear: (() -> Void)?
    @StateBox private var settings: AgentUsageSettings

    init(model: AgentUsageModel, onChange: @escaping (AgentUsageSettings) -> Void, onRefresh: (() -> Void)?,
         onAppear: (() -> Void)?, onDisappear: (() -> Void)?) {
        self.model = model
        self.onChange = onChange
        self.onRefresh = onRefresh
        self.onAppear = onAppear
        self.onDisappear = onDisappear
        _settings = StateBox(initialValue: model.settings)
    }

    var body: some View {
        if let onRefresh {
            Section {
                HStack {
                    Button("Refresh Now", action: onRefresh)
                        .disabled(model.isRefreshing)
                    if model.isRefreshing {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                    if let report = model.report {
                        Text("Updated \(AgentUsageClock.time(report.generatedAt))")
                            .foregroundStyle(.secondary)
                    }
                }
                // On the first row, which is always on screen: a form's lower rows are made lazily.
                // The window's own word, not onAppear/onDisappear: closing Settings (or covering
                // it) fires neither, and the once-a-minute refresh would carry on behind it.
                .background(WindowVisibilityReader { visible in
                    if visible { onAppear?() } else { onDisappear?() }
                })
            } footer: {
                if let stats = model.stats {
                    Text(Self.scanLine(stats))
                } else {
                    Text("The first reading goes through about a week of logs; after that only what was added.")
                }
            }
            usageSections
        }

        Section {
            ForEach(AgentKind.allCases, id: \.self) { agent in
                Toggle(agent.toolName, isOn: Binding(
                    get: { settings.isShown(agent) },
                    set: { settings.set(agent, shown: $0); onChange(settings) }))
            }
        } header: {
            Text("Agents shown")
        } footer: {
            Text("An agent switched off here is not read at all.")
        }

        Section {
            Text("Claude Code's session transcripts in ~/.claude/projects, and Codex's session logs in ~/.codex/sessions (the plain ones: Codex compresses older sessions, and those are not read). Only the token counts, model names and times are taken from them. Nothing in them is shown, copied or kept, and nothing leaves this Mac: it makes no network requests and reads no accounts or credentials.")
                .foregroundStyle(.secondary)
            Text("Plan limits are only partly available. Codex records how much of its 5-hour and weekly limits are used and when they reset, and those are shown. Claude's plan limits come from your account, not from the logs, so they are not shown; reading them would need signing in, which this doesn't do.")
                .foregroundStyle(.secondary)
        } header: {
            Text("What it reads")
        }

        Section {
            Text("\"Tokens\" counts what was newly sent, written to a cache or generated. Cache reads, the same context read again on each turn, are listed apart, since counting them makes a long session look far bigger than the work it did.")
                .foregroundStyle(.secondary)
            Text("The 5-hour window is worked out from when you were active: it starts with the first request after the last window ended, rounded down to the hour, and lasts five hours. The logs don't record where Claude's real window starts, so it can be off by up to an hour. Where Codex logs its own reset time, that is used instead.")
                .foregroundStyle(.secondary)
            Text("The dollar figure is an estimate: the tokens priced at published API rates for the models Tinker has a price for, as if bought through the API. It is a measure of how much work was done, not a bill, and it ignores batch, fast-mode and long-prompt pricing. A model without a price is counted in tokens only (a \"+\" after the estimate says some were left out). Codex's models have no built-in prices, so Codex shows tokens only.")
                .foregroundStyle(.secondary)
        } header: {
            Text("How it counts")
        }
    }

    // MARK: Numbers

    @ViewBuilder private var usageSections: some View {
        if let report = model.report {
            let shown = report.agents.filter { settings.isShown($0.agent) }
            if shown.allSatisfy({ !$0.hasData }) {
                Section {
                    Text(shown.isEmpty ? "No agents are switched on below." : "No Claude Code or Codex usage found in the last seven days.")
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Usage")
                }
            }
            ForEach(shown.filter(\.hasData), id: \.agent) { agent in
                agentSection(agent)
            }
        } else {
            Section {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading logs…").foregroundStyle(.secondary)
                }
            } header: {
                Text("Usage")
            }
        }
    }

    @ViewBuilder private func agentSection(_ report: AgentReport) -> some View {
        Section {
            LabeledContent("Today", value: AgentUsageText.periodLine(report.today))
            if let window = report.window, let span = report.windowSpan {
                LabeledContent("5-hour window") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(AgentUsageText.periodLine(window))
                        Text(span.source == .reported
                             ? "Resets \(AgentUsageClock.time(span.end))"
                             : "Ends about \(AgentUsageClock.time(span.end))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                LabeledContent("5-hour window", value: "None open")
            }
            LabeledContent("Last 7 days", value: AgentUsageText.periodLine(report.week))
            ForEach(report.limits, id: \.window.windowMinutes) { limit in
                LabeledContent("\(limit.window.lengthLabel.prefix(1).uppercased() + limit.window.lengthLabel.dropFirst()) limit") {
                    VStack(alignment: .trailing, spacing: 4) {
                        if limit.isReset {
                            Text("Reset at \(AgentUsageClock.time(limit.window.resetsAt))")
                        } else {
                            Text("\(AgentUsageText.percent(limit.percent)) used · resets \(AgentUsageClock.time(limit.window.resetsAt))")
                            ProgressView(value: limit.percent, total: 100)
                                .frame(width: 140)
                                .accessibilityLabel("\(AgentUsageText.limitName(limit.window)) used")
                                .accessibilityValue(AgentUsageText.percent(limit.percent))
                        }
                    }
                }
            }
            if !report.models.isEmpty {
                DisclosureGroup("By model, last 7 days") {
                    ForEach(report.models, id: \.model) { entry in
                        LabeledContent(entry.model) {
                            Text(AgentUsageText.periodLine(entry.week) + (entry.week.cost == nil ? " · not priced" : ""))
                        }
                    }
                }
            }
        } header: {
            Text(report.agent.toolName)
        } footer: {
            if report.agent == .claude {
                Text("Cache reads: \(AgentUsageText.tokens(report.week.usage.cacheRead)) in the last 7 days, not counted above.")
            }
        }
    }

    private static func scanLine(_ stats: AgentScanStats) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(stats.bytesRead), countStyle: .file)
        let seconds = String(format: "%.1f", stats.seconds)
        return "Last refresh read \(size) from \(stats.filesRead) of \(stats.filesSeen) log files in \(seconds) s\(stats.rebuilt ? " (a log changed under it, so everything was read again)" : "")."
    }
}
