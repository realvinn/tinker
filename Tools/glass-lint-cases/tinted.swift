// Self-test input for Tools/glass-lint.awk (run by `make lint`, never compiled). Every line the
// lint must flag ends with a `lint-expect` marker comment; every other line must pass.
// .glassEffect(.regular.tint(.accentColor)) in a line comment passes.
/* A block comment passes, /* nested */ .regular.tint(.red) still inside it,
   and so does its next line: .clear.tint(.blue) */
import AppKit
import SwiftUI

struct Cases: View {
    let label = "Tinker"
    let prose = "never .regular.tint(.red) in a string"
    let raw = #"a "quoted" .regular.tint(.red) in a raw string"#
    let notes = """
        .glassEffect(.regular.tint(.red)) in a multi-line string, with a " quote
        """

    var body: some View {
        VStack {
            Text("big").glassEffect(.regular.tint(.accentColor), in: .rect(cornerRadius: 20)) // lint-expect: flag
            Text("panel").glassEffect(.clear.interactive().tint(.blue)) // lint-expect: flag
            Button("Go") {}.buttonStyle(.glass(.regular.tint(.red))) // lint-expect: flag
            Text("\(label) (\(label.count))").glassEffect(.identity.tint(.pink)) // lint-expect: flag
            Text(notes).glassEffect(.regular
                .tint(.green)) // lint-expect: flag
            Text("untinted").glassEffect(.regular.tint(nil))
            Text("interactive").glassEffect(.regular.interactive())
            Button("Save") {}.buttonStyle(.glassProminent).tint(.red)
            Text("accent").foregroundStyle(.tint)
            Text("knob").glassEffect(.regular.tint(.accentColor), in: .circle) // glass-tint-ok: 22 pt knob
            // glass-tint-ok: the 18 pt record knob
            Text("record").glassEffect(.regular.tint(.red).interactive(), in: .circle)
            Text("weight").fontWeight(.regular)
                .tint(.red)
            Text("knob").glassEffect(.regular.tint(.red), in: .circle) // glass-tint-ok: 22 pt knob
            Text("panel").glassEffect(.regular.tint(.blue), in: .rect(cornerRadius: 24)) // lint-expect: flag
            Text("chain").glassEffect(.regular
                .interactive()
                // a comment inside the chain

                .tint(.red)) // lint-expect: flag
            // glass-tint-ok: 20 pt pin, marked above the line its glass starts on
            Text("pin").glassEffect(.clear
                .tint(.yellow), in: .circle)
            Text("dot").glassEffect(.regular // glass-tint-ok: 12 pt status dot
                .interactive()
                .tint(.green), in: .circle)
            Text("knob").glassEffect(.regular.tint(.red), in: .circle) // glass-tint-ok: 22 pt knob
                .glassEffect(.regular.tint(.blue)) // lint-expect: flag
            Text("reset").glassEffect(.regular
                .tint( nil ))
        }
    }
}

let stored = Glass.regular.tint(Color.orange.opacity(0.12)) // lint-expect: flag

@MainActor func configure(_ glass: NSGlassEffectView, button: NSButton) {
    glass.tintColor = .controlAccentColor // lint-expect: flag
    glass.tintColor = nil
    glass.tintColor = .systemRed // glass-tint-ok: 16 pt badge
    glass.tintColor = .systemBlue // lint-expect: flag
    button.contentTintColor = .systemRed
    if glass.tintColor == nil { print("tintColor = .red") }
}
