/// Requests worked through from start to finish, which Gemma reads before its first real one. They show how an answer is
/// written and, above all, when something is finished. The screens are made up.
enum DiveExamples {
    struct Example: Sendable { let screen: String, said: String, done: [String], goal: String, seen: String, action: String, earlier: String? }

    static let turns: [Gemma.Message] = all.flatMap { example -> [Gemma.Message] in
        let parts = [example.screen, example.earlier.map { "Earlier, and finished:\n" + $0 }, "They said: \"\(example.said)\"",
                     example.done.isEmpty ? nil : DiveMind.done(example.done)]
        return [.init(role: .user, text: parts.compactMap { $0 }.joined(separator: "\n\n")),
                .init(role: .model, text: "Goal: \(example.goal)\nScreen: \(example.seen)\nAction: \(example.action)")]
    }

    static let all: [Example] = [
        // Two things in one request.
        example(reminders(), "put bread on here and tick off the milk", "bread added, and milk ticked", "Neither yet. A new one is made with 2.", "click 2"),
        example(reminders(new: true), "put bread on here and tick off the milk", done: ["click \"New Reminder\""], "bread added, and milk ticked", "The new line is empty: 8.", "type \"Bread\" into 8 then return"),
        example(reminders(third: "Bread"), "put bread on here and tick off the milk", done: ["click \"New Reminder\"", "type \"Bread\" into \"Title\" then return"],
                "bread added, and milk ticked", "Bread is there. Milk, 6, is still off.", "click 6"),
        example(reminders(milk: "on", third: "Bread"), "put bread on here and tick off the milk",
                done: ["click \"New Reminder\"", "type \"Bread\" into \"Title\" then return", "click \"Milk\""], "bread added, and milk ticked", "Bread is there and Milk is on.", "done"),
        // A whole sum at once.
        example(till("0"), "what do three coffees at four fifty come to", "3 times 4.50 worked out", "A keypad, showing 0.", "type \"3*4.50=\""),
        example(till("13.5"), "what do three coffees at four fifty come to", done: ["type \"3*4.50=\""], "3 times 4.50 worked out", "It says 13.5.", "done"),
        // An app that isn't the one in front.
        example(till("0"), "can you get podcasts up", "the Podcasts app open", "Till is in front. Podcasts is another app.", "open \"Podcasts\""),
        example(podcasts, "can you get podcasts up", done: ["open \"Podcasts\""], "the Podcasts app open", "Podcasts is in front.", "done"),
        // What the page has a search for, and going on from there.
        example(wikipedia, "look up otters and open the bit about their diet", "the part about diet in the article on otters", "The page has its own search, 5.", "type \"otters\" into 5 then return"),
        example(otter, "look up otters and open the bit about their diet", done: ["type \"otters\" into \"Search Wikipedia\" then return"],
                "the part about diet in the article on otters", "The article on otters. Its part about diet is 8.", "click 8"),
        example(otter.replacing("Window: Otter", with: "Window: Diet, Otter"), "look up otters and open the bit about their diet",
                done: ["type \"otters\" into \"Search Wikipedia\" then return", "click \"Diet\""], "the part about diet in the article on otters", "The part about diet is open.", "done"),
        example(wikipedia, "pull up the bbc for me", "the BBC's website open", "Another site. The BBC is at bbc.com.", "website \"bbc.com\""),
        // A setting that is somewhere else, and that must be switched only once.
        example(zoom("General", "Start at login", "on"), "stop it from pinging me", "no sound for new chats", "General settings. Sounds would be under Alerts, 2.", "click 2"),
        example(zoom("Alerts", "Ping for new chats", "on"), "stop it from pinging me", done: ["click \"Alerts\""], "no sound for new chats", "The ping, 3, is on.", "click 3"),
        example(zoom("Alerts", "Ping for new chats", "off"), "stop it from pinging me", done: ["click \"Alerts\"", "click \"Ping for new chats\""], "no sound for new chats", "The ping is off.", "done"),
        // To the right person.
        example(messages("Mom"), "let Leo know I'm outside", "\"I'm outside\" sent to Leo", "The chat with Mom. Leo is 3.", "click 3"),
        example(messages("Leo Park"), "let Leo know I'm outside", done: ["click \"Leo Park\""], "\"I'm outside\" sent to Leo", "The chat with Leo. Writing goes into 4.", "type \"I'm outside\" into 4 then return"),
        example(messages("Leo Park"), "let Leo know I'm outside", done: ["click \"Leo Park\"", "type \"I'm outside\" into \"Text to Leo Park\" then return"],
                "\"I'm outside\" sent to Leo", "The chat with Leo, and it was sent.", "done"),
        // The window and the Mac itself.
        example(photos(here: 1, on: 2), "get this over to where I am", "the Photos window on the display they look at", "Photos is on display 2. They look at display 1.", "window to display 1"),
        example(photos(here: 1, on: 1), "get this over to where I am", done: ["window to display 1"], "the Photos window on the display they look at", "Photos is on display 1.", "done"),
        example(photos(here: 1, on: 1), "the fourth picture, second row", "the fourth picture in the second row open", "The pictures are in the middle. Row 2 is 6, 7, 8, 9.", "click 9"),
        example(photos(here: 1, on: 1), "the screen is blinding me", "a darker display", "Pictures. The display isn't something in this window.", "mac \"display dimmer\""),
        example(photos(here: 1, on: 1), "the screen is blinding me", done: ["mac \"display dimmer\""], "a darker display", "It was dimmed. That doesn't show here.", "done"),
        example(podcasts, "and once more", "skip forward again", "Skip Forward is 3.", "click 3", earlier: "\"jump ahead a bit\" in Podcasts: click \"Skip Forward\""),
        example(photos(here: 1, on: 1), "wake me up in half an hour", "a timer of 30 minutes", "Pictures. A timer isn't something in this window.", "timer 30"),
        example(podcasts, "put it at seventy percent", "the sound at 70 percent", "Podcasts. The Mac's own sound isn't in this window.", "volume 70"),
        example(photos(here: 1, on: 1), "what's the weather like in Oslo", "the weather in Oslo", "Pictures. Nothing here knows it.", "search web \"weather in Oslo\""),
        example(photos(here: 1, on: 1), "where do I share these", "to be shown where Share is", "Share is 1.", "show 1"),
        example(podcasts, "go to messages and let Leo know I'm outside", "\"I'm outside\" sent to Leo, in Messages", "Podcasts is in front.", "open \"Messages\""),
        // Not a request, half of one, and one that can't be met.
        example(podcasts, "yeah she said she would bring the cake", "none, they are talking to someone", "Podcasts. Nothing to do with it.", "nothing"),
        example(photos(here: 1, on: 1), "could you please open the", "not said yet", "Pictures. Which one is missing.", "wait"),
        example(till("0"), "order me a taxi", "a taxi ordered", "A till. Nothing here orders one.", "cannot"),    ]

    private static func example(_ screen: String, _ said: String, done: [String] = [], _ goal: String, _ seen: String, _ action: String, earlier: String? = nil) -> Example {
        Example(screen: screen, said: said, done: done, goal: goal, seen: seen, action: action, earlier: earlier)
    }

    // MARK: The screens

    private static func reminders(milk: String = "off", third: String? = nil, new: Bool = false) -> String {
        """
        App in front: Reminders
        Window: Groceries
        Window, top:
         1 text field "Search" | 2 button "New Reminder"
        Window, left side:
         row 1: 3 list item "Groceries" (selected)
         row 2: 4 list item "Work"
        Window, right side:
         row 1: 5 checkbox "Eggs" (off)
         row 2: 6 checkbox "Milk" (\(milk))
        """ + (third.map { "\n row 3: 7 checkbox \"\($0)\" (off)" } ?? "") + (new ? "\n row 3: 7 checkbox \"New\" (off) | 8 text field \"Title\"" : "")
    }

    private static func till(_ shown: String) -> String {
        """
        App in front: Till
        Window: Sale
        Window:
         row 1: 1 button "7" | 2 button "8" | 3 button "9" | 4 button "Divide"
         row 2: 5 button "4" | 6 button "5" | 7 button "6" | 8 button "Times"
         row 3: 9 button "1" | 10 button "2" | 11 button "3" | 12 button "Minus"
         row 4: 13 button "0" | 14 button "Point" | 15 button "Equals" | 16 button "Plus"
        It says: "\(shown)"
        """
    }

    private static let podcasts = """
        App in front: Podcasts
        Window: Library
        Window, top:
         1 button "Skip Back" | 2 button "Play" | 3 button "Skip Forward" | 4 text field "Search"
        Window, left side:
         row 1: 5 list item "Daily News" (selected)
         row 2: 6 list item "Science Hour"
        """

    private static let wikipedia = """
        App in front: Firefox
        Window: Wikipedia
        Browser:
         1 button "Back" | 2 text field "Address" | 3 button "New Tab"
        Page, top:
         4 link "Main page" | 5 text field "Search Wikipedia"
        Page, middle:
         row 1: 6 link "Today's article"
         row 2: 7 link "In the news"
        """

    private static let otter = """
        App in front: Firefox
        Window: Otter
        Browser:
         1 button "Back" | 2 text field "Address" | 3 button "New Tab"
        Page, top:
         4 link "Main page" | 5 text field "Search Wikipedia"
        Page, left side:
         row 1: 6 link "Description"
         row 2: 7 link "Life cycle"
         row 3: 8 link "Diet"
        """

    private static func zoom(_ page: String, _ setting: String, _ state: String) -> String {
        """
        App in front: Zoom
        Window: \(page)
        Window, left side:
         row 1: 1 list item "General"\(page == "General" ? " (selected)" : "")
         row 2: 2 list item "Alerts"\(page == "Alerts" ? " (selected)" : "")
        Window, right side:
         3 switch "\(setting)" (\(state))
        """
    }

    private static func messages(_ chat: String) -> String {
        """
        App in front: Messages
        Window: \(chat)
        Window, left side:
         row 1: 1 text field "Search"
         row 2: 2 list item "Mom"\(chat == "Mom" ? " (selected)" : "")
         row 3: 3 list item "Leo Park"\(chat == "Leo Park" ? " (selected)" : "")
        Window, bottom right:
         4 text field "Text to \(chat)"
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
         1 button "Share"
        Window, middle:
         row 1: 2 button "Beach" | 3 button "Dog" | 4 button "Cake" | 5 button "Train"
         row 2: 6 button "Garden" | 7 button "Bridge" | 8 button "Snow" | 9 button "Boat"
        """
    }
}
