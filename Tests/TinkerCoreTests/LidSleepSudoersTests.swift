import Foundation
import Testing
@testable import TinkerCore

@Test func lidSleepRuleAllowsExactlyTheTwoPmsetCommands() {
    #expect(LidSleepSudoers.rule(forUser: "alex")
            == "alex ALL = (root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1")
    #expect(LidSleepSudoers.command(disableSleep: true) == "/usr/bin/pmset -a disablesleep 1")
    #expect(LidSleepSudoers.command(disableSleep: false) == "/usr/bin/pmset -a disablesleep 0")
}

@Test func lidSleepRuleOnlyForPlainShortNames() {
    for good in ["alex", "_www", "j.doe", "a-b_c9"] {
        #expect(LidSleepSudoers.rule(forUser: good) != nil, "\(good)")
    }
    // Anything sudoers could read another way: capitals (an alias), spaces, quotes, separators,
    // escapes, a leading digit or dot, nothing at all, or something absurdly long.
    for bad in ["", "ALL", "Bob", "j doe", "o'neil", "a,b", "a:b", "a=b", "a\\b", "#501", "9lives",
                ".hidden", "a\nb", "é", String(repeating: "a", count: 65)] {
        #expect(LidSleepSudoers.rule(forUser: bad) == nil, "\(bad)")
        #expect(LidSleepSudoers.installScript(forUser: bad) == nil, "\(bad)")
    }
}

@Test func lidSleepInstallChecksTheRuleBeforeItReachesSudoers() throws {
    let script = try #require(LidSleepSudoers.installScript(forUser: "alex"))
    let steps = script.components(separatedBy: "; ")
    let write = try #require(steps.firstIndex { $0.hasPrefix("/usr/bin/printf") })
    let check = try #require(steps.firstIndex { $0.hasPrefix("/usr/sbin/visudo -cqf \"$t\"") })
    let move = try #require(steps.firstIndex { $0.hasPrefix("/bin/mv") })
    #expect(write < check && check < move)
    // Every step before the move stops the script if it fails.
    #expect(steps[..<move].dropFirst().allSatisfy { $0.hasSuffix("|| exit 1") || $0.hasPrefix("trap") })
    #expect(steps[move] == "/bin/mv -f \"$t\" /private/etc/sudoers.d/tinker-pmset")
    #expect(steps[write].contains("'\(LidSleepSudoers.rule(forUser: "alex")!)'"))
    #expect(steps.contains("/bin/chmod 0440 \"$t\" || exit 1"))
    #expect(steps.contains("/usr/sbin/chown root:wheel \"$t\" || exit 1"))
    #expect(steps.first == "umask 077")
    #expect(LidSleepSudoers.removeScript == "/bin/rm -f /private/etc/sudoers.d/tinker-pmset")
}

@Test func lidSleepSudoStepsNeverPromptAndMatchTheRule() {
    // The rule allows exactly `command(disableSleep:)`; sudo compares the arguments too.
    for off in [false, true] {
        #expect(LidSleepSudoers.commandArguments(disableSleep: off).joined(separator: " ")
                == LidSleepSudoers.command(disableSleep: off))
        #expect(LidSleepSudoers.silentArguments(disableSleep: off)
                == ["-n"] + LidSleepSudoers.commandArguments(disableSleep: off))
        #expect(LidSleepSudoers.checkArguments(disableSleep: off)
                == ["-n", "-l"] + LidSleepSudoers.commandArguments(disableSleep: off))
    }
    #expect(LidSleepSudoers.commandArguments(disableSleep: true) == ["/usr/bin/pmset", "-a", "disablesleep", "1"])
}

@Test func lidSleepPrivilegedScriptIsQuotedForAppleScript() {
    #expect(LidSleepSudoers.appleScriptString(#"a "b" \c"#) == #""a \"b\" \\c""#)
    #expect(LidSleepSudoers.privileged("/bin/rm -f x", prompt: #"Tinker wants "x""#)
            == #"do shell script "/bin/rm -f x" with prompt "Tinker wants \"x\"" with administrator privileges"#)
}

@Test func lidSleepPromptsSayItIsTinkerAndWhatChanges() {
    #expect(LidSleepSudoers.prompt(disableSleep: true).hasPrefix("Tinker wants to keep this Mac awake"))
    #expect(LidSleepSudoers.prompt(disableSleep: false).hasPrefix("Tinker wants to let this Mac sleep"))
    #expect(LidSleepSudoers.installPrompt.contains("sudoers rule (/private/etc/sudoers.d/tinker-pmset)"))
    #expect(LidSleepSudoers.removePrompt.contains("remove its sudoers rule"))
}
