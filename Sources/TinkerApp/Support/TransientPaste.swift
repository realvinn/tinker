import AppKit
import TinkerCore
import TouchBarCore

/// Pasting text Tinker made into the app in front, through the clipboard, without leaving a trace
/// there: Quick Actions' Paste as Plain Text and Dictation's "Paste instead of type" both snapshot
/// the pasteboard, put their text on it, press ⌘V, and put the original contents back.
///
/// The text is on the pasteboard for half a second, so it is marked the way nspasteboard.org asks
/// (`org.nspasteboard.TransientType`): a clipboard manager that follows the convention leaves it
/// out of its history. Tinker's own Clipboard History is one (`ClipboardCapture.plan` skips the
/// type), and is also told directly, through the two notifications below, because the restore
/// that follows carries no mark: it is the user's own earlier copy, written back exactly as it
/// was, and to a history that only watches the change count it would look like a new copy, made
/// in whichever app is in front now (an app on the ignore list could get round the list that way).
///
/// The caller has already made sure of Accessibility: without it the ⌘V goes nowhere.
@MainActor
enum TransientPaste {
    /// Posted just before Tinker writes the pasteboard for a paste: a history looks at the
    /// pasteboard one last time, so a copy made a moment ago is not lost under Tinker's write.
    static let willWrite = Notification.Name("dev.tinker.pasteboard.willWriteTransient")
    /// Posted after each write Tinker makes for a paste, the temporary text and the restore:
    /// neither is a copy the user made.
    static let didWrite = Notification.Name("dev.tinker.pasteboard.didWriteTransient")

    /// Long enough for the frontmost app's own ⌘V handling to read the text, short enough nobody
    /// notices the clipboard's original contents were briefly replaced.
    private static let restoreDelay: TimeInterval = 0.5
    /// The V key, for the synthetic ⌘V.
    private static let vKeyCode: UInt16 = 9

    /// Pastes `text` into the frontmost app and puts the pasteboard back half a second later,
    /// unless something else wrote to it meanwhile (caught by `NSPasteboard.changeCount`): then
    /// that newer copy stays.
    static func paste(_ text: String) {
        let pasteboard = NSPasteboard.general
        NotificationCenter.default.post(name: willWrite, object: nil)
        let originalItems = (pasteboard.pasteboardItems ?? []).map(Snapshot.init)

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType(ClipboardPrivacy.transientType))
        pasteboard.writeObjects([item])
        let changeCountAfterWrite = pasteboard.changeCount
        NotificationCenter.default.post(name: didWrite, object: nil)

        postCommandV()

        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
            guard pasteboard.changeCount == changeCountAfterWrite else { return }
            pasteboard.clearContents()
            pasteboard.writeObjects(originalItems.map { $0.makeItem() })
            NotificationCenter.default.post(name: didWrite, object: nil)
        }
    }

    /// ⌘V to whatever app is in front, for a caller that has already put what to paste on the
    /// pasteboard to stay (Clipboard History's picker). Needs Accessibility; without it nothing
    /// happens.
    static func postCommandV() {
        KeyPress.postKeyCode(vKeyCode, modifiers: [.command])
    }

    /// One pasteboard item's types and raw data, so it can be written back exactly as it was,
    /// a password manager's "concealed" mark included.
    private struct Snapshot {
        let typedData: [(NSPasteboard.PasteboardType, Data)]

        init(_ item: NSPasteboardItem) {
            typedData = item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }

        func makeItem() -> NSPasteboardItem {
            let item = NSPasteboardItem()
            for (type, data) in typedData { item.setData(data, forType: type) }
            return item
        }
    }
}
