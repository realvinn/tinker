import AppKit
import ApplicationServices
import AVFoundation
import CoreServices
import ScreenCaptureKit
import Synchronization
import TinkerCore

/// Checks and requests the TCC permissions a toy needs.
///
/// `.audioCapture` must never gate turning Per-App Audio on. Its prompt only comes from the
/// toy's first tap start, and once it is refused there is nothing to request: the mixer's notice
/// row is where a denial is explained and fixed, so the toy has to be running to show it.
protocol PermissionGate: AnyObject {
    func isGranted(_ p: Permission) -> Bool
    /// Ensures all permissions are granted; triggers the native prompts for any
    /// missing ones and returns `false` if anything is still missing.
    func ensure(_ permissions: [Permission]) -> Bool
}

final class PermissionsManager: PermissionGate {
    func isGranted(_ p: Permission) -> Bool {
        switch p {
        case .accessibility: return AXIsProcessTrusted()
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        // Only a known refusal counts as missing: the one way to be asked is to start a tap, so a
        // permission nobody has answered yet must not stop the toy that would ask. From memory,
        // with no tccd round trip, so it is fine on main (see `audioCaptureAccess()`).
        case .audioCapture: return Self.audioCaptureAccess() != .denied
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    func request(_ p: Permission) {
        switch p {
        case .accessibility:
            // Pops the system dialog with a button that deep-links to
            // Settings ▸ Privacy & Security ▸ Accessibility.
            _ = AXIsProcessTrustedWithOptions(
                ["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording:
            CGRequestScreenCaptureAccess()
        case .audioCapture:
            // macOS prompts on the first tap start (AudioDeviceStart); there is no call to make, and
            // after a refusal only System Settings can change it (`openSettings(for:)`).
            break
        case .microphone:
            // Asks once (a no-op after an answer); Dictation awaits the answer itself through
            // `requestMicrophone()` so it can carry on the moment it is granted.
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }
    }

    func ensure(_ permissions: [Permission]) -> Bool {
        var allGranted = true
        for p in permissions where !isGranted(p) {
            allGranted = false
            request(p)
        }
        return allGranted
    }
}

// MARK: - System Audio Recording

extension PermissionsManager {
    /// Granted, denied, or not known yet, as of the last `lookUpAudioCaptureState()` and the
    /// latest tap start. Read from memory, so it is cheap and safe on any thread, main included.
    /// Before the first lookup it knows only what tap starts said (usually `.unknown`). See
    /// `AudioCaptureState` for how the two sources combine.
    static func audioCaptureAccess() -> AudioCaptureAccess { captureState.withLock { $0.access } }

    /// Asks TCC afresh, remembers its answer for `audioCaptureAccess()`, and returns it with the
    /// latest tap-start failure the engine reported. The TCC lookup is a synchronous round trip
    /// to tccd, about 4 ms (measured on 27.0): call this off the main thread, on demand (launch,
    /// mixer open, a changed tap result), never on a timer.
    static func lookUpAudioCaptureState() -> AudioCaptureState {
        assert(!Thread.isMainThread, "a synchronous tccd round trip; look up off the main thread")
        let preflight = TCCPreflight.audioCapture()
        return captureState.withLock { state in
            state.preflight = preflight
            return state
        }
    }

    /// Called with every tap start the engine attempts, from any thread. A failure is kept until a
    /// start succeeds. Returns whether the kept failure changed, i.e. whether a notice built from
    /// `lookUpAudioCaptureState()` might read differently now.
    @discardableResult
    static func recordAudioTapStart(_ report: TapStartReport) -> Bool {
        captureState.withLock { state in
            let before = state.lastFailure
            state.record(report)
            return state.lastFailure != before
        }
    }

    /// The Privacy & Security pane for a permission. Anchors are the ones System Settings'
    /// SecurityPrivacyExtension declares (checked on macOS 27.0).
    static func settingsURL(for p: Permission) -> URL? {
        let anchor: String
        switch p {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .audioCapture: anchor = "Privacy_AudioCapture"
        case .microphone: anchor = "Privacy_Microphone"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }

    static func openSettings(for p: Permission) {
        if let url = settingsURL(for: p) { NSWorkspace.shared.open(url) }
    }
}

// MARK: - Paste from Other Apps

extension PermissionsManager {
    /// Privacy & Security ▸ Paste from Other Apps, where macOS lists the apps that have asked to
    /// read what was copied elsewhere (the anchor SecurityPrivacyExtension declares, checked on 27.2).
    static let pasteboardSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")

    static func openPasteboardSettings() {
        if let url = pasteboardSettingsURL { NSWorkspace.shared.open(url) }
    }
}

// MARK: - Bluetooth

extension PermissionsManager {
    static let bluetoothSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")

    static func openBluetoothSettings() {
        if let url = bluetoothSettingsURL { NSWorkspace.shared.open(url) }
    }
}

// MARK: - Microphone

extension PermissionsManager {
    /// macOS's answer for the microphone, without asking. Restricted (a managed Mac) reads as not
    /// allowed: there is nothing to ask for.
    static func microphoneAccess() -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .allowed
        case .notDetermined: return .notAsked
        case .denied, .restricted: return .notAllowed
        @unknown default: return .notAllowed
        }
    }

    /// Asks for the microphone if nobody has been asked yet and returns whether it is allowed. The
    /// system dialog is the only prompt; after a refusal this returns false at once.
    static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted: return false
        @unknown default: return false
        }
    }
}

// MARK: - Automation (Apple Events)

extension PermissionsManager {
    /// Whether Tinker may send Apple Events to the app with `bundleID`, asked without prompting
    /// (the prompt only ever comes from a real event, on first use). TCC can only answer for a
    /// running app: otherwise this is `.notRunning`. A synchronous round trip, 25–60 ms per
    /// running app (measured on 27.0): call it off the main thread, on demand.
    static func lookUpAutomation(bundleID: String) -> AutomationStatus {
        assert(!Thread.isMainThread, "a synchronous tccd round trip; look up off the main thread")
        var target = AEAddressDesc()
        let status: OSStatus = bundleID.withCString { id in
            let created = AECreateDesc(DescType(typeApplicationBundleID), id, strlen(id), &target)
            guard created == noErr else { return OSStatus(created) }
            defer { AEDisposeDesc(&target) }
            return AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard),
                                                         AEEventID(typeWildCard), false)
        }
        return AutomationStatus(determineResult: status)
    }

    /// Privacy & Security ▸ Automation, where each app Tinker controls has its own switch.
    static let automationSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")

    static func openAutomationSettings() {
        if let url = automationSettingsURL { NSWorkspace.shared.open(url) }
    }
}

/// What is known about capture access: tap-start outcomes, written by the engine on whatever
/// thread starts taps, and the last TCC answer, written by `lookUpAudioCaptureState()`. Read by
/// the mixer and by `isGranted`.
private let captureState = Mutex(AudioCaptureState())

/// TCC's own answer for System Audio Recording. There is no public preflight for this service
/// (unlike `CGPreflightScreenCaptureAccess`), so this asks the private TCC framework, as AudioCap
/// does. It is looked up by name at run time: if a later macOS drops it, the answer is simply
/// nil and tap-start failures stand in for it.
private enum TCCPreflight {
    /// The C function returns a 32-bit enum, so the Swift side must read 32 bits: the arm64 ABI
    /// leaves the upper half of x0 unspecified for such a return (27.0's build happens to
    /// zero-extend it, via `ldr w19` … `mov x0, x19`, which nothing promises).
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32

    private static let preflight: Preflight? = {
        guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
              let symbol = dlsym(tcc, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(symbol, to: Preflight.self)
    }()

    static func audioCapture() -> AudioCaptureAccess? {
        preflight.map { AudioCaptureState.access(preflightCode: Int($0("kTCCServiceAudioCapture" as CFString, nil))) }
    }
}
