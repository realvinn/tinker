import Foundation
import TouchBarCore

func runTerminalThemesTests() {
    suite("TerminalThemes")

    let all = TerminalThemes.all
    expect(!all.isEmpty, "theme list is non-empty", "\(all.count)")

    func inRange(_ c: (r: Double, g: Double, b: Double)) -> Bool {
        [c.r, c.g, c.b].allSatisfy { $0 >= 0 && $0 <= 1 && $0.isFinite }
    }
    let allInRange = all.allSatisfy { inRange($0.background) && inRange($0.text) }
    expect(allInRange, "every theme's bg/text components are within 0...1")

    let allLegible = all.allSatisfy { contrastRatio($0.background, $0.text) >= 3.0 }
    let worst = all.min { contrastRatio($0.background, $0.text) < contrastRatio($1.background, $1.text) }
    expect(allLegible, "every theme has bg/text contrast >= 3:1",
           worst.map { "\($0.name)=\(String(format: "%.2f", contrastRatio($0.background, $0.text)))" } ?? "")

    let names = all.map(\.name)
    expect(Set(names).count == names.count, "theme names are unique")
}
