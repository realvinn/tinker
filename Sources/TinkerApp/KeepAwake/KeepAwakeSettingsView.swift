import AppKit
import Combine
import SwiftUI
import TinkerCore

/// Keep Awake's Settings sections: the running session (only while the toy is on), the options,
/// what the shortcut starts, and the lid-closed switch. That switch shows while the toy is on; while
/// it is off (the pane says an off toy runs nothing, and the switch acts at once, system-wide) it
/// shows only when lid-closed sleep is still off from before, offering just to allow it again:
/// `pmset disablesleep` outlives the toy and Tinker, and this page is the one place without a Touch
/// Bar to undo it. Sections only; the pane's header and its Shortcuts section show the rest.
///
/// While the toy is on, option changes go through the engine, which saves them and applies them to
/// the running session, and the view reads them back from it, so a change made in the menu shows
/// here too. While it is off they are only saved.
struct KeepAwakeSettingsView: View {
    let store: KeepAwakeSettingsStore
    /// Nil while the toy is off.
    let engine: KeepAwakeEngine?

    @StateBox private var settings: KeepAwakeSettings

    init(store: KeepAwakeSettingsStore, engine: KeepAwakeEngine?) {
        self.store = store
        self.engine = engine
        _settings = StateBox(initialValue: store.load())
    }

    var body: some View {
        if let engine {
            KeepAwakeNowSection(engine: engine, settings: settings)
        }

        Section {
            Picker("Keeps awake", selection: scope) {
                Text("The Mac").tag(KeepAwakeScope.system)
                Text("The Mac and its display").tag(KeepAwakeScope.display)
            }
            Toggle("Only on power adapter", isOn: onlyOnPower)
        } header: {
            Text("While keeping awake")
        } footer: {
            Text("This only holds off idle sleep — closing the lid, choosing Sleep, or a nearly empty "
                 + "battery still sleeps the Mac. With \"Only on power adapter\" on, a session on battery "
                 + "pauses until you plug in, though a timed one keeps counting down.")
        }

        Section {
            Picker("Shortcut starts", selection: $settings.shortcutChoice) {
                ForEach(KeepAwakeChoice.all, id: \.self) { choice in
                    Text(title(for: choice)).tag(choice)
                }
            }
            .onChange(of: settings.shortcutChoice) { save() }
            TextField("Custom duration (minutes)", value: $settings.customMinutes, format: .number)
                .multilineTextAlignment(.trailing)
                .onChange(of: settings.customMinutes) { save() }
            DatePicker("Until", selection: untilTime, displayedComponents: .hourAndMinute)
        } header: {
            Text("Durations")
        } footer: {
            Text("The Keep Awake menu offers all of these, and the shortcut starts whichever is picked "
                 + "here (or stops a session that's already running). A custom duration runs from "
                 + "1 minute to 24 hours.")
        }
        // While off, a section that always shows reads the lid-closed setting (one `pmset -g`), so
        // one left on from before, or turned on from Terminal since, shows below.
        .onAppear { if engine == nil { WakeLock.shared.refresh() } }

        if engine != nil {
            LidClosedSection(toyIsOn: true)
        } else if WakeLock.shared.isActive {
            LidClosedSection(toyIsOn: false)
        }
    }

    // MARK: Bindings

    /// Through the engine while the toy is on, so a running session follows at once.
    private var scope: Binding<KeepAwakeScope> {
        Binding(get: { engine?.policy.options.scope ?? settings.options.scope },
                set: { scope in
                    settings.options.scope = scope
                    if let engine { engine.setScope(scope) } else { save() }
                })
    }

    private var onlyOnPower: Binding<Bool> {
        Binding(get: { engine?.policy.options.onlyOnPower ?? settings.options.onlyOnPower },
                set: { on in
                    settings.options.onlyOnPower = on
                    if let engine { engine.setOnlyOnPower(on) } else { save() }
                })
    }

    /// The saved minute of the day as today's date at that time, for the picker.
    private var untilTime: Binding<Date> {
        Binding(get: {
                    let minute = settings.untilMinuteOfDay
                    return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
                },
                set: { date in
                    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                    settings.untilMinuteOfDay = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                    save()
                })
    }

    private func title(for choice: KeepAwakeChoice) -> String {
        let request = settings.request(for: choice)
        switch choice {
        case .custom:
            return "\(KeepAwakeText.title(request, now: Date(), calendar: .current, time: KeepAwakeClock.time)) (custom)"
        case .until:
            // The time, not "tomorrow": it depends on when the shortcut is pressed.
            return "Until the time below"
        case .indefinitely, .minutes:
            return KeepAwakeText.title(request, now: Date(), calendar: .current, time: KeepAwakeClock.time)
        }
    }

    /// Saves everything but the options the engine owns while it runs; `settings` is already
    /// clamped, and a clamp that changed the typed value shows here on the next render.
    private func save() {
        let edited = settings
        store.update { saved in
            if engine == nil { saved.options = edited.options }
            saved.shortcutChoice = edited.shortcutChoice
            saved.customMinutes = edited.customMinutes
            saved.untilMinuteOfDay = edited.untilMinuteOfDay
        }
    }
}

/// The running session, and buttons to stop it or start one. A timed session's countdown redraws
/// once a minute, on the session's own minute boundaries (where the rounded-up minutes change),
/// and only while this page shows it. The apps to wait on are re-read when one launches or quits,
/// also only while the page shows them. (Settings builds the page only while its window is open:
/// `SettingsPresence`.)
private struct KeepAwakeNowSection: View {
    let engine: KeepAwakeEngine
    let settings: KeepAwakeSettings

    @StateBox private var apps: [KeepAwakeRunningApp] = []

    var body: some View {
        Section {
            if let session = engine.policy.session {
                if session.deadline != nil {
                    TimelineView(.periodic(from: session.started, by: 60)) { context in
                        status(session, now: context.date)
                    }
                } else {
                    status(session, now: Date())
                }
                Button("Stop Keeping Awake") { engine.stop(origin: .menu) }
            } else {
                LabeledContent("Now", value: "Sleeps as usual")
                // The Tinker menu's name for it, which the Durations footer refers to.
                Menu("Keep Awake") {
                    ForEach(KeepAwakeChoice.all.filter { $0 != .custom || !settings.customIsPreset }, id: \.self) { choice in
                        let request = settings.request(for: choice)
                        Button(KeepAwakeText.title(request, now: Date(), calendar: .current, time: KeepAwakeClock.time)) {
                            engine.start(request, origin: .menu)
                        }
                    }
                    Menu("While an App Is Running") {
                        ForEach(apps, id: \.app) { running in
                            Button {
                                engine.start(.whileRunning(running.app), origin: .menu)
                            } label: {
                                if let icon = running.icon {
                                    Label { Text(running.app.name) } icon: { Image(nsImage: icon) }
                                } else {
                                    Text(running.app.name)
                                }
                            }
                        }
                        if apps.isEmpty {
                            Text("No Apps Running")
                        }
                    }
                }
                .onAppear { apps = KeepAwakeRunningApp.current() }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
                    apps = KeepAwakeRunningApp.current()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
                    apps = KeepAwakeRunningApp.current()
                }
            }
        }
    }

    private func status(_ session: KeepAwakeSession, now: Date) -> some View {
        LabeledContent("Now") {
            Text(KeepAwakeText.status(session, state: engine.policy.state, now: now,
                                      calendar: .current, time: KeepAwakeClock.time))
        }
    }
}

/// Lid-closed sleep, which no assertion can stop: `WakeLock`'s system-wide `pmset disablesleep`
/// switch (also the Touch Bar's ☀︎ Awake button). The state, and whether changing it needs a
/// password, are read from the system each time the page appears, then followed through
/// `WakeLock` (`@Observable`), so a change from the Touch Bar shows here too. A change asks for an
/// administrator password unless the optional sudoers rule is in place, which the toggle here
/// adds or removes (asking once). With the toy off it only lets sleep back in (the pane shows it
/// then only while sleep is still off): an off toy starts nothing.
private struct LidClosedSection: View {
    let toyIsOn: Bool
    /// False until the first read comes back.
    @StateBox private var hasRead = false
    @StateBox private var isChanging = false

    var body: some View {
        let lock = WakeLock.shared
        // The "…" says a password prompt follows.
        let prompt = lock.isPasswordless == true ? "" : "…"
        Section {
            LabeledContent("With the lid closed") {
                HStack(spacing: 8) {
                    Text(stateText).foregroundStyle(.secondary)
                    Button((lock.isActive ? "Allow Sleep" : "Don't Sleep") + prompt) {
                        isChanging = true
                        lock.toggle { _ in isChanging = false }
                    }
                    .disabled(!hasRead || isChanging || (!toyIsOn && !lock.isActive))
                }
            }
            if toyIsOn, WakeLock.canAddPasswordlessRule {
                Toggle("Change without a password", isOn: Binding(
                    get: { lock.isPasswordless ?? false },
                    set: { passwordless in
                        isChanging = true
                        lock.setPasswordless(passwordless) { _ in isChanging = false }
                    }))
                    .disabled(lock.isPasswordless == nil || isChanging)
            }
        } header: {
            Text("Lid closed")
        } footer: {
            if toyIsOn {
                Text("This is separate from a session, and stays on — even after Tinker quits — until "
                     + "you turn it off here or with the Touch Bar's Awake button. Changing it normally "
                     + "asks for an administrator password each time; turn on \"Change without a "
                     + "password\" to ask just once instead.")
            } else {
                WarningLabel("Still on from before: the Mac stays awake with the lid closed, even with "
                             + "Keep Awake off and after Tinker quits, until you allow sleep again.")
            }
        }
        .onAppear {
            WakeLock.shared.refresh { _ in hasRead = true }
            WakeLock.shared.refreshPasswordless()
        }
    }

    private var stateText: String {
        guard hasRead else { return "Checking…" }
        if isChanging { return "Waiting…" }
        return WakeLock.shared.isActive ? "Stays awake" : "Sleeps"
    }
}
