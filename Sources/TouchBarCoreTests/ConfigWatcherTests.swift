import Foundation
import TouchBarCore

/// Waits up to `timeout` seconds for `predicate` to become true, pumping the run loop.
private func waitUntil(_ timeout: TimeInterval, _ predicate: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    return predicate()
}

func runConfigWatcherTests() {
    suite("ConfigWatcher")

    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("mytouchbar-watch-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let file = dir.appendingPathComponent("items.json")
    try? Data("v1".utf8).write(to: file)

    let lock = NSLock()
    var changeCount = 0
    func currentCount() -> Int { lock.lock(); defer { lock.unlock() }; return changeCount }

    let watcher = ConfigWatcher(url: file) {
        lock.lock(); changeCount += 1; lock.unlock()
    }
    watcher.start()
    defer { watcher.stop() }

    // Give the source a moment to arm.
    _ = waitUntil(0.5) { false }

    // 1. In-place write fires onChange.
    let before = currentCount()
    if let handle = try? FileHandle(forWritingTo: file) {
        handle.write(Data("v2".utf8))
        try? handle.close()
    }
    expect(waitUntil(3.0) { currentCount() > before }, "in-place write fires onChange")

    // 2. Atomic save (write temp + rename over) still fires onChange.
    //    This is the case MTMR's watcher misses.
    let afterWrite = currentCount()
    let temp = dir.appendingPathComponent("items.json.tmp")
    try? Data("v3".utf8).write(to: temp)
    _ = try? FileManager.default.replaceItemAt(file, withItemAt: temp)
    expect(waitUntil(3.0) { currentCount() > afterWrite }, "atomic save (rename) fires onChange")

    // 3. After the atomic save, the watcher re-armed: a further write still fires.
    let afterRename = currentCount()
    _ = waitUntil(0.5) { false }   // let re-arm settle
    try? Data("v4".utf8).write(to: file)
    expect(waitUntil(3.0) { currentCount() > afterRename },
           "watcher re-arms after rename and still fires on later writes")

    // 4. Deleting the file fires, and the watcher falls back to watching the directory (no retry
    //    loop); recreating the file fires again and file watching resumes.
    let beforeDelete = currentCount()
    try? FileManager.default.removeItem(at: file)
    expect(waitUntil(3.0) { currentCount() > beforeDelete }, "deleting the file fires onChange")
    expect(waitUntil(2.0) { watcher.state == .watchingDirectory },
           "a missing file is waited for by watching its directory")
    let beforeRecreate = currentCount()
    try? Data("v5".utf8).write(to: file)
    expect(waitUntil(3.0) { currentCount() > beforeRecreate }, "recreating the file fires onChange")
    expect(waitUntil(2.0) { watcher.state == .watchingFile }, "and the file itself is watched again")
    let afterRecreate = currentCount()
    try? Data("v6".utf8).write(to: file)
    expect(waitUntil(3.0) { currentCount() > afterRecreate }, "writes after the recreate still fire")

    // 5. stop() halts delivery.
    watcher.stop()
    expect(watcher.state == .stopped, "stop() reports stopped")
    let afterStop = currentCount()
    try? Data("v7".utf8).write(to: file)
    _ = waitUntil(0.7) { false }
    expect(currentCount() == afterStop, "stop() halts onChange delivery")

    runConfigWatcherMissingPathTests()
}

/// A watcher started before its file (or even its directory) exists.
private func runConfigWatcherMissingPathTests() {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mytouchbar-watch-missing-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = root.appendingPathComponent("config")
    let file = dir.appendingPathComponent("items.json")

    let lock = NSLock()
    var changeCount = 0
    func currentCount() -> Int { lock.lock(); defer { lock.unlock() }; return changeCount }
    let watcher = ConfigWatcher(url: file) {
        lock.lock(); changeCount += 1; lock.unlock()
    }
    watcher.start()
    defer { watcher.stop() }

    // Neither the directory nor the file exists: back off, don't spin.
    expect(waitUntil(1.0) { watcher.state == .waitingForDirectory },
           "a missing directory is retried on a backoff")

    // The directory appears (picked up on the next retry), then the file inside it.
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    expect(waitUntil(3.0) { watcher.state == .watchingDirectory }, "the new directory is watched")
    expect(currentCount() == 0, "no change is reported before the file exists")
    try? Data("v1".utf8).write(to: file)
    expect(waitUntil(3.0) { currentCount() > 0 }, "the file appearing counts as a change")
    expect(waitUntil(2.0) { watcher.state == .watchingFile }, "then the file is watched")
}
