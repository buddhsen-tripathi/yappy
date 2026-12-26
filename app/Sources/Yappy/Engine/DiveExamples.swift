/// Requests worked through from start to finish, which Gemma reads before its first real one. They show how an answer is
/// written and, above all, when something is finished. The screens are made up.
enum DiveExamples {
    struct Example: Sendable { let screen: String, said: String, done: [String], goal: String, seen: String, action: String, earlier: String?, changed: String? }

    static let turns: [Gemma.Message] = all.flatMap { example -> [Gemma.Message] in
        let parts = [example.screen, example.earlier.map { "Earlier, and finished:\n" + $0 }, "They said: \"\(example.said)\"",
                     example.done.isEmpty ? nil : DiveMind.done(example.done, changed: example.changed)]
        return [.init(role: .user, text: parts.compactMap { $0 }.joined(separator: "\n\n")),
                .init(role: .model, text: "Goal: \(example.goal)\nScreen: \(example.seen)\nAction: \(example.action)")]
    }

    static let all: [Example] = [
        // Two things in one request.
        example(reminders(), "put bread on here and tick off the milk", "bread added, and milk ticked", "Neither yet. A new one is made with New Reminder.", "click \"New Reminder\""),
        example(reminders(new: true), "put bread on here and tick off the milk", done: ["click \"New Reminder\""], "bread added, and milk ticked", "The new line, Title, is empty.", "type \"Bread\" into \"Title\" then return", changed: "there is now \"New\", \"Title\""),
        example(reminders(third: "Bread"), "put bread on here and tick off the milk", done: ["click \"New Reminder\"", "type \"Bread\" into \"Title\" then return"],
                "bread added, and milk ticked", "Bread is there. Milk is still off.", "click \"Milk\"", changed: "there is now \"Bread\", \"New\", \"Title\" went away"),
        example(reminders(milk: "on", third: "Bread"), "put bread on here and tick off the milk",
                done: ["click \"New Reminder\"", "type \"Bread\" into \"Title\" then return", "click \"Milk\""], "bread added, and milk ticked", "Bread is there and Milk is on.", "done", changed: "\"Milk\" is on, not off"),
        // Filling fields leaves the form open for review.
        example(form, "draft an event called Picnic at Riverside", "An event draft with name and venue", "The form has two fields.", #"type "Picnic" into "Name""#),
        example(form, "draft an event called Picnic at Riverside", done: [#"type "Picnic" into "Name""#],
                "An event draft with name and venue", "Name is filled. Venue remains.", #"type "Riverside" into "Venue""#),
        example(form, "draft an event called Picnic at Riverside", done: [#"type "Picnic" into "Name""#, #"type "Riverside" into "Venue""#],
                "An event draft with name and venue", "Both fields are filled. Leave the draft open.", "done"),
        // A whole sum at once.
        example(till("0"), "what do three coffees at four fifty come to", "3 times 4.50 worked out", "A keypad, showing 0.", "type \"3*4.50=\""),
        example(till("13.5"), "what do three coffees at four fifty come to", done: ["type \"3*4.50=\""], "3 times 4.50 worked out", "It says 13.5.", "done", changed: "it says \"13.5\""),
        // An app that isn't the one in front.
        example(till("0"), "can you get podcasts up", "the Podcasts app open", "Till is in front. Podcasts is another app.", "open \"Podcasts\""),
        example(podcasts, "can you get podcasts up", done: ["open \"Podcasts\""], "the Podcasts app open", "Podcasts is in front.", "done", changed: "Podcasts is in front"),
        // What the page has a search for, and going on from there.
        example(wikipedia, "look up otters and open the bit about their diet", "the part about diet in the article on otters", "The page has its own search, Search Wikipedia.", "type \"otters\" into \"Search Wikipedia\" then return"),
        example(otter, "look up otters and open the bit about their diet", done: ["type \"otters\" into \"Search Wikipedia\" then return"],
                "the part about diet in the article on otters", "The article on otters. Its part about diet is Diet.", "click \"Diet\"", changed: "the window is \"Otter\", there is now \"Description\", \"Life cycle\", \"Diet\", \"Today's article\", \"In the news\" went away"),
        example(otter.replacing("Window: Otter", with: "Window: Diet, Otter"), "look up otters and open the bit about their diet",
                done: ["type \"otters\" into \"Search Wikipedia\" then return", "click \"Diet\""], "the part about diet in the article on otters", "The part about diet is open.", "done", changed: "the window is \"Diet, Otter\""),
        example(wikipedia, "pull up the bbc for me", "the BBC's website open", "Another site. The BBC is at bbc.com.", "website \"bbc.com\""),
        // A setting that is somewhere else, and that must be switched only once.
        example(zoom("General", "Start at login", "on"), "stop it from pinging me", "no sound for new chats", "General settings. Sounds would be under Alerts.", "click \"Alerts\""),
        example(zoom("Alerts", "Ping for new chats", "on"), "stop it from pinging me", done: ["click \"Alerts\""], "no sound for new chats", "The ping is on.", "click \"Ping for new chats\"", changed: "the window is \"Alerts\", \"Alerts\" is selected, there is now \"Ping for new chats\", \"Start at login\" went away"),
        example(zoom("Alerts", "Ping for new chats", "off"), "stop it from pinging me", done: ["click \"Alerts\"", "click \"Ping for new chats\""], "no sound for new chats", "The ping is off.", "done", changed: "\"Ping for new chats\" is off, not on"),
        // To the right person.
        example(messages("Mom"), "let Leo know I'm outside", "\"I'm outside\" sent to Leo", "The chat with Mom. Leo Park is another one.", "click \"Leo Park\""),
        example(messages("Leo Park"), "let Leo know I'm outside", done: ["click \"Leo Park\""], "\"I'm outside\" sent to Leo", "The chat with Leo. Writing goes into Text to Leo Park.", "type \"I'm outside\" into \"Text to Leo Park\" then return", changed: "the window is \"Leo Park\", \"Leo Park\" is selected, there is now \"Text to Leo Park\", \"Text to Mom\" went away"),
        example(messages("Leo Park"), "let Leo know I'm outside", done: ["click \"Leo Park\"", "type \"I'm outside\" into \"Text to Leo Park\" then return"],
                "\"I'm outside\" sent to Leo", "The chat with Leo, and it was sent.", "done"),
        // The window and the Mac itself.
        example(photos(here: 1, on: 2), "get this over to where I am", "the Photos window on the display they look at", "Photos is on display 2. They look at display 1.", "window to display 1"),
        example(photos(here: 1, on: 1), "get this over to where I am", done: ["window to display 1"], "the Photos window on the display they look at", "Photos is on display 1.", "done"),
        example(photos(here: 1, on: 1), "the fourth picture, second row", "the fourth picture in the second row open", "The pictures are in the middle. Row 2 is Garden, Bridge, Snow, Boat.", "click \"Boat\""),
        example(photos(here: 1, on: 1), "the screen is blinding me", "a darker display", "Pictures. The display isn't something in this window.", "mac \"display dimmer\""),
        example(photos(here: 1, on: 1), "the screen is blinding me", done: ["mac \"display dimmer\""], "a darker display", "It was dimmed. That doesn't show here.", "done"),
        example(podcasts, "and once more", "skip forward again", "It has Skip Forward.", "click \"Skip Forward\"", earlier: "\"jump ahead a bit\" in Podcasts: click \"Skip Forward\""),
        example(photos(here: 1, on: 1), "wake me up in half an hour", "a timer of 30 minutes", "Pictures. A timer isn't something in this window.", "timer 30"),
        example(podcasts, "put it at seventy percent", "the sound at 70 percent", "Podcasts. The Mac's own sound isn't in this window.", "volume 70"),
        example(photos(here: 1, on: 1), "what's the weather like in Oslo", "the weather in Oslo", "Pictures. Nothing here knows it.", "search web \"weather in Oslo\""),
        example(photos(here: 1, on: 1), "where do I share these", "to be shown where Share is", "Share is at the top.", "show \"Share\""),
        example(podcasts, "go to messages and let Leo know I'm outside", "\"I'm outside\" sent to Leo, in Messages", "Podcasts is in front.", "open \"Messages\""),
        // Not a request, half of one, and one that can't be met.
        example(podcasts, "yeah she said she would bring the cake", "none, they are talking to someone", "Podcasts. Nothing to do with it.", "nothing"),
        example(photos(here: 1, on: 1), "could you please open the", "not said yet", "Pictures. Which one is missing.", "wait"),
        example(till("0"), "order me a taxi", "a taxi ordered", "A till. Nothing here orders one.", "cannot"),
    ]

    private static func example(_ screen: String, _ said: String, done: [String] = [], _ goal: String, _ seen: String, _ action: String, earlier: String? = nil, changed: String? = nil) -> Example {
        Example(screen: screen, said: said, done: done, goal: goal, seen: seen, action: action, earlier: earlier, changed: changed)
    }

    // MARK: The screens

    private static let form = """
        App in front: Events
        Window: New Event
        Window: text field "Name" | text field "Venue" | button "Publish"
        """

    private static func reminders(milk: String = "off", third: String? = nil, new: Bool = false) -> String {
        """
        App in front: Reminders
        Window: Groceries
        Window, top:
         text field "Search" | button "New Reminder"
        Window, left side:
         row 1: list item "Groceries" (selected)
         row 2: list item "Work"
        Window, right side:
         row 1: checkbox "Eggs" (off)
         row 2: checkbox "Milk" (\(milk))
        """ + (third.map { "\n row 3: checkbox \"\($0)\" (off)" } ?? "") + (new ? "\n row 3: checkbox \"New\" (off) | text field \"Title\"" : "")
    }

    private static func till(_ shown: String) -> String {
        """
        App in front: Till
        Window: Sale
        Window:
         row 1: button "7" | button "8" | button "9" | button "Divide"
         row 2: button "4" | button "5" | button "6" | button "Times"
         row 3: button "1" | button "2" | button "3" | button "Minus"
         row 4: button "0" | button "Point" | button "Equals" | button "Plus"
        It says: "\(shown)"
        """
    }

    private static let podcasts = """
        App in front: Podcasts
        Window: Library
        Window, top:
         button "Skip Back" | button "Play" | button "Skip Forward" | text field "Search"
        Window, left side:
         row 1: list item "Daily News" (selected)
         row 2: list item "Science Hour"
        """

    private static let wikipedia = """
        App in front: Firefox
        Window: Wikipedia
        Browser:
         button "Back" | text field "Address" | button "New Tab"
        Page, top:
         link "Main page" | text field "Search Wikipedia"
        Page, middle:
         row 1: link "Today's article"
         row 2: link "In the news"
        """

    private static let otter = """
        App in front: Firefox
        Window: Otter
        Browser:
         button "Back" | text field "Address" | button "New Tab"
        Page, top:
         link "Main page" | text field "Search Wikipedia"
        Page, left side:
         row 1: link "Description"
         row 2: link "Life cycle"
         row 3: link "Diet"
        """

    private static func zoom(_ page: String, _ setting: String, _ state: String) -> String {
        """
        App in front: Zoom
        Window: \(page)
        Window, left side:
         row 1: list item "General"\(page == "General" ? " (selected)" : "")
         row 2: list item "Alerts"\(page == "Alerts" ? " (selected)" : "")
        Window, right side:
         switch "\(setting)" (\(state))
        """
    }

    private static func messages(_ chat: String) -> String {
        """
        App in front: Messages
        Window: \(chat)
        Window, left side:
         row 1: text field "Search"
         row 2: list item "Mom"\(chat == "Mom" ? " (selected)" : "")
         row 3: list item "Leo Park"\(chat == "Leo Park" ? " (selected)" : "")
        Window, bottom right:
         text field "Text to \(chat)"
        """
    }

    private static func photos(here: Int, on display: Int) -> String {
        func shown(_ n: Int) -> String { "Display \(n)\(n == here ? " (they are looking at this one)" : ""): \(n == display ? "Photos" : "Podcasts")" }
        return """
        \(shown(1))
        \(shown(2))

        App in front: Photos
        Window: Library
        Window, top:
         button "Share"
        Window, middle:
         row 1: button "Beach" | button "Dog" | button "Cake" | button "Train"
         row 2: button "Garden" | button "Bridge" | button "Snow" | button "Boat"
        """
    }
}
