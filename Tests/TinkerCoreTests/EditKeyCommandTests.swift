import Testing
@testable import TinkerCore

// The editing keys a text field in a menu-less panel is given by hand (`EditKeyEquivalents`).

private func edit(_ characters: String?, _ modifiers: KeyCombo.Modifiers, unmodified: String? = nil) -> EditKeyCommand? {
    EditKeyCommand.command(characters: characters, unmodified: unmodified ?? characters, modifiers: modifiers)
}

@Test func commandLettersAreTheEditMenusKeys() {
    #expect(edit("z", [.command]) == .undo)
    #expect(edit("x", [.command]) == .cut)
    #expect(edit("c", [.command]) == .copy)
    #expect(edit("v", [.command]) == .paste)
    #expect(edit("a", [.command]) == .selectAll)
}

@Test func shiftCommandZIsRedoHoweverTheLetterIsReported() {
    #expect(edit("z", [.command, .shift]) == .redo)
    #expect(edit("Z", [.command, .shift]) == .redo)
    // ⇧⌘V is Paste and Match Style in other apps and ⇧⌘A, ⇧⌘C, ⇧⌘X are not editing keys: only Z
    // has a shifted meaning here.
    for letter in ["v", "a", "c", "x"] { #expect(edit(letter, [.command, .shift]) == nil, "\(letter)") }
}

@Test func otherModifiersBelongToSomebodyElse() {
    #expect(edit("v", []) == nil)                        // typing
    #expect(edit("v", [.shift]) == nil)
    #expect(edit("v", [.command, .option]) == nil)       // Finder's Move Item Here
    #expect(edit("v", [.command, .control]) == nil)      // Clipboard History's recommended key
    #expect(edit("c", [.control]) == nil)
    #expect(edit("z", [.command, .option, .shift]) == nil)
}

@Test func otherKeysAreNotEditingKeys() {
    #expect(edit("p", [.command]) == nil)                // the picker's Pin
    #expect(edit("1", [.command]) == nil)                // the picker's quick paste
    #expect(edit("\u{7F}", [.command]) == nil)           // ⌘⌫, the picker's Delete
    #expect(edit(nil, [.command]) == nil)
    #expect(edit("", [.command]) == nil)
    #expect(edit("cv", [.command]) == nil)               // not one key
}

@Test func theLayoutsCommandLetterWinsOverThePlainOne() {
    // "Dvorak – QWERTY ⌘": the key that types J reports C while ⌘ is down.
    #expect(edit("c", [.command], unmodified: "j") == .copy)
    // A layout that reports nothing usable with ⌘ falls back to the plain letter.
    #expect(edit(nil, [.command], unmodified: "v") == .paste)
    #expect(edit("\u{16}", [.command], unmodified: "v") == .paste)   // a control character, not a letter
    // Neither is an editing key.
    #expect(edit("с", [.command], unmodified: "с") == nil)           // Cyrillic es, not Latin c
}

@Test func everyEditingCommandHasAKey() {
    let reachable: Set<EditKeyCommand> = [
        edit("z", [.command]), edit("z", [.command, .shift]), edit("x", [.command]),
        edit("c", [.command]), edit("v", [.command]), edit("a", [.command]),
    ].reduce(into: []) { if let command = $1 { $0.insert(command) } }
    #expect(reachable == Set(EditKeyCommand.allCases))
}
