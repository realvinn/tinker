import Dispatch
import Foundation
import os
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "bluetooth-sleep")

/// The Bluetooth controller's power switch, through IOBluetooth's preference functions
/// (`IOBluetoothPreferenceGetControllerPowerState` / `…SetControllerPowerState`, the pair behind the
/// Bluetooth menu's "Turn Bluetooth Off" and tools like blueutil). They are private: the SDK has
/// them in `IOBluetooth.tbd` and no header, so the signatures below are from their callers
/// (`int get(void)`, `void set(int)`) and are resolved with `dlsym`. If the framework or either
/// symbol is ever missing, `isAvailable` is false and the toy simply cannot act: it never stops
/// Tinker launching.
///
/// Every call runs on one serial queue, off the main thread (the preference functions talk to
/// the Bluetooth daemon), so reads and sets happen in the order they were asked. Replies come back on
/// the main thread.
///
/// The one line that changes anything is `setPower`. It is the only caller of the setter, and
/// nothing outside the toy and its fake-tested policy ever reaches it.
final class IOBluetoothPower: BluetoothPowerControlling {
    static let shared = IOBluetoothPower()

    private typealias GetFunction = @convention(c) () -> Int32
    private typealias SetFunction = @convention(c) (Int32) -> Void

    private let queue = DispatchQueue(label: "dev.tinker.bluetooth-sleep.power", qos: .userInitiated)
    private let readFunction: GetFunction?
    private let writeFunction: SetFunction?

    private init() {
        let path = "/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth"
        let handle = dlopen(path, RTLD_LAZY)
        func symbol(_ name: String) -> UnsafeMutableRawPointer? { handle.flatMap { dlsym($0, name) } }
        readFunction = symbol("IOBluetoothPreferenceGetControllerPowerState").map { unsafeBitCast($0, to: GetFunction.self) }
        writeFunction = symbol("IOBluetoothPreferenceSetControllerPowerState").map { unsafeBitCast($0, to: SetFunction.self) }
        if readFunction == nil || writeFunction == nil {
            log.error("IOBluetooth's power functions are missing; Bluetooth Sleep cannot act")
        }
    }

    /// Both functions were found.
    var isAvailable: Bool { readFunction != nil && writeFunction != nil }

    func readPower(_ completion: @escaping (BluetoothPowerState) -> Void) {
        guard let read = readFunction else { DispatchQueue.main.async { completion(.unavailable) }; return }
        queue.async {
            let state: BluetoothPowerState
            switch read() {
            case 1: state = .on
            case 0: state = .off
            default: state = .unavailable
            }
            DispatchQueue.main.async { completion(state) }
        }
    }

    func setPower(on: Bool) {
        guard let write = writeFunction else { return }
        queue.async { write(on ? 1 : 0) }
    }

    /// Returns once the switch has been asked for: the one call that blocks the caller, used when
    /// the process may be about to exit.
    func setPowerAndWait(on: Bool) {
        guard let write = writeFunction else { return }
        queue.sync { write(on ? 1 : 0) }
    }
}
