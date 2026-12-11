import TouchBarCore

func runButtonIntentTests() {
    suite("ButtonIntent")

    // Every intent offers a starting action, and round-trips back to itself from that action.
    for intent in ButtonIntent.all {
        let action = intent.defaultAction
        expect(ButtonIntent(action: action) == intent,
               "\(intent.title): defaultAction maps back to the same intent")
        expect(!intent.title.isEmpty, "\(intent.title): has a title")
        expect(!intent.explanation.isEmpty, "\(intent.title): has an explanation")
    }

    // Titles are auto-suggested from the action's own content, so the user rarely types one.
    expect(ButtonIntent.suggestedTitle(for: .openApp(.bundleId("com.tinyspeck.slack"))) == "Slack",
           "openApp title comes from the bundle id's last component, capitalised")
    expect(ButtonIntent.suggestedTitle(for: .openApp(.path("/Applications/Zed.app"))) == "Zed",
           "openApp title comes from the app file name")
    expect(ButtonIntent.suggestedTitle(for: .openUrl("https://github.com/foo")) == "github.com",
           "openUrl title is the host, without www")
    expect(ButtonIntent.suggestedTitle(for: .openUrl("https://www.bbc.co.uk/news")) == "bbc.co.uk",
           "openUrl title drops a www prefix")
    expect(ButtonIntent.suggestedTitle(for: .typeText(text: "hello world", pressEnter: false)) == "hello world",
           "typeText title is the text itself when short")
    expect(ButtonIntent.suggestedTitle(for: .typeText(text: String(repeating: "x", count: 40), pressEnter: false)).count <= 20,
           "a long typeText title is truncated")
    expect(ButtonIntent.suggestedTitle(for: .shellScript(.inline("git status"))) == "git status",
           "shell title is the first line of the command")
    expect(ButtonIntent.suggestedTitle(for: .shellScript(.inline("git status\ngit log"))) == "git status",
           "multi-line shell title uses only the first line")
    // A blank/unknowable action must still yield something usable, never an empty label.
    expect(!ButtonIntent.suggestedTitle(for: .openUrl("")).isEmpty,
           "an empty URL still yields a non-empty title")
}
