import Foundation

/// The optional sudoers rule behind the lid-closed switch (`WakeLock`): with it, the two
/// `pmset -a disablesleep` commands run through `sudo -n` without asking for a password, where
/// otherwise every change asks for one. Adding and removing the rule is itself an administrator
/// action, done once from Keep Awake's Settings. Everything here is text or argument lists, so the
/// tests pin exactly what would run as root and what the administrator prompt says.
///
/// Only the root steps go through a shell (AppleScript's `do shell script … with administrator
/// privileges`, /bin/sh). The unprivileged ones (`sudo -n`, `sudo -n -l`, `pmset -g`) run as argument
/// lists with absolute paths, never through the user's login shell, whose syntax and startup files
/// (fish's config.fish, a PATH without /usr/bin) are not Tinker's to depend on.
public enum LidSleepSudoers {
    /// Where the rule goes. macOS's /etc/sudoers includes every file in /private/etc/sudoers.d.
    public static let path = "/private/etc/sudoers.d/tinker-pmset"

    /// One of the only two commands the rule allows, spelled exactly as `WakeLock` runs it (sudo
    /// matches the arguments too, so no other pmset change is allowed).
    public static func command(disableSleep: Bool) -> String {
        commandArguments(disableSleep: disableSleep).joined(separator: " ")
    }

    /// `command(disableSleep:)` as an argument list, the program first.
    public static func commandArguments(disableSleep: Bool) -> [String] {
        ["/usr/bin/pmset", "-a", "disablesleep", disableSleep ? "1" : "0"]
    }

    /// The arguments for `/usr/bin/sudo` that run the command only if the rule allows it without a
    /// password: `-n` never prompts, it fails at once instead.
    public static func silentArguments(disableSleep: Bool) -> [String] {
        ["-n"] + commandArguments(disableSleep: disableSleep)
    }

    /// The arguments for `/usr/bin/sudo` that ask, without prompting, whether the command may run
    /// without a password (exit status 0 if so). It finds a rule however it was added.
    public static func checkArguments(disableSleep: Bool) -> [String] {
        ["-n", "-l"] + commandArguments(disableSleep: disableSleep)
    }

    /// The rule for `user`, or nil for a name that isn't a plain lowercase short name: anything
    /// else could need sudoers escaping, and an all-capitals name would read as an alias.
    public static func rule(forUser user: String) -> String? {
        guard isPlainUserName(user) else { return nil }
        return "\(user) ALL = (root) NOPASSWD: \(command(disableSleep: false)), \(command(disableSleep: true))"
    }

    /// Shell (for /bin/sh, run as root) that adds the rule. It is written to a fresh private temp
    /// file and checked with `visudo` before it is moved into place, so a rule sudo can't parse
    /// never reaches sudoers.d: one broken file there stops sudo working at all.
    public static func installScript(forUser user: String) -> String? {
        guard let rule = rule(forUser: user) else { return nil }
        return [
            "umask 077",
            "t=$(/usr/bin/mktemp /private/tmp/tinker-pmset.XXXXXX) || exit 1",
            "trap '/bin/rm -f \"$t\"' EXIT",
            "/usr/bin/printf '%s\\n' '\(rule)' > \"$t\" || exit 1",
            "/usr/sbin/visudo -cqf \"$t\" || exit 1",
            "/usr/sbin/chown root:wheel \"$t\" || exit 1",
            "/bin/chmod 0440 \"$t\" || exit 1",
            "/bin/mkdir -p /private/etc/sudoers.d || exit 1",
            "/bin/mv -f \"$t\" \(path)",
        ].joined(separator: "; ")
    }

    /// Shell (run as root) that removes the rule again.
    public static let removeScript = "/bin/rm -f \(path)"

    /// What the administrator prompt says for each root action. The dialog itself is macOS's and
    /// names osascript as the asker, so this line is the only place that says it is Tinker and
    /// what it will do, the sudoers change above all.
    public static func prompt(disableSleep: Bool) -> String {
        disableSleep
            ? "Tinker wants to keep this Mac awake with its lid closed (pmset disablesleep 1)."
            : "Tinker wants to let this Mac sleep with its lid closed again (pmset disablesleep 0)."
    }
    public static let installPrompt = "Tinker wants to add a sudoers rule (\(path)) so your account "
        + "can switch lid-closed sleep (pmset disablesleep) without a password."
    public static let removePrompt = "Tinker wants to remove its sudoers rule (\(path)), so switching "
        + "lid-closed sleep asks for a password again."

    /// AppleScript that runs `script` as root behind the system's administrator prompt, which shows
    /// `prompt`.
    public static func privileged(_ script: String, prompt: String) -> String {
        "do shell script \(appleScriptString(script)) with prompt \(appleScriptString(prompt)) "
            + "with administrator privileges"
    }

    /// `text` as an AppleScript string literal.
    public static func appleScriptString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Lowercase letters, digits, "_", "." and "-", starting with a letter or "_": what macOS
    /// makes of an account's short name.
    static func isPlainUserName(_ user: String) -> Bool {
        guard let first = user.unicodeScalars.first, user.unicodeScalars.count <= 64,
              first == "_" || ("a"..."z").contains(first) else { return false }
        return user.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || "_.-".unicodeScalars.contains($0) }
    }
}
