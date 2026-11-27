import Foundation

struct ToolToggles: Codable, Equatable {
    var calendar = true
    var reminders = true
    var contacts = true
    var photos = true
    var location = true
    var imageGeneration = true
    var memory = true
    var web = false
    var math = true
    var chatSearch = true
    var home = true
    var health = true
    var alarms = true
    var shortcuts = true
    var messages = true
    var music = true
    var device = true

    init() {}

    /// The short list offered to small models: calendar, reminders, location, maths and (if on) the web.
    var reduced: ToolToggles {
        var t = self
        t.contacts = false; t.photos = false; t.imageGeneration = false; t.memory = false; t.chatSearch = false
        t.home = false; t.health = false; t.alarms = false; t.shortcuts = false; t.messages = false; t.music = false; t.device = false
        return t
    }

    /// Missing keys keep their defaults, so settings saved by an older build still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get(_ k: CodingKeys, _ d: Bool) -> Bool { (try? c.decodeIfPresent(Bool.self, forKey: k)) ?? d }
        calendar = get(.calendar, true); reminders = get(.reminders, true); contacts = get(.contacts, true)
        photos = get(.photos, true); location = get(.location, true); imageGeneration = get(.imageGeneration, true)
        memory = get(.memory, true); web = get(.web, false); math = get(.math, true); chatSearch = get(.chatSearch, true)
        home = get(.home, true); health = get(.health, true); alarms = get(.alarms, true); shortcuts = get(.shortcuts, true)
        messages = get(.messages, true); music = get(.music, true); device = get(.device, true)
    }
}

/// The functions offered to the model. Kept terse: every word here is read at about 45 tokens per second.
enum ToolCatalog {
    static func specs(_ t: ToolToggles) -> [ToolSpec] {
        var s: [ToolSpec] = []
        if t.calendar {
            s.append(ToolSpec(name: "calendar_events", description: "List the user's calendar events in a date range.",
                              params: [ToolParam(name: "start", description: "Start, YYYY-MM-DD or YYYY-MM-DDTHH:MM"),
                                       ToolParam(name: "end", description: "End, same format")]))
            s.append(ToolSpec(name: "create_event", description: "Add an event to the user's calendar.",
                              params: [ToolParam(name: "title", description: "Event title"),
                                       ToolParam(name: "start", description: "Start, YYYY-MM-DDTHH:MM"),
                                       ToolParam(name: "end", description: "End, YYYY-MM-DDTHH:MM (default: one hour after start)", required: false),
                                       ToolParam(name: "location", description: "Where", required: false),
                                       ToolParam(name: "notes", description: "Notes", required: false)]))
        }
        if t.reminders {
            s.append(ToolSpec(name: "list_reminders", description: "List the user's open reminders.", params: []))
            s.append(ToolSpec(name: "create_reminder", description: "Create a reminder.",
                              params: [ToolParam(name: "title", description: "What to be reminded of"),
                                       ToolParam(name: "due", description: "When, YYYY-MM-DDTHH:MM", required: false)]))
        }
        if t.contacts {
            s.append(ToolSpec(name: "search_contacts", description: "Look up people in the user's contacts by name.",
                              params: [ToolParam(name: "name", description: "Full or partial name")]))
        }
        if t.photos {
            s.append(ToolSpec(name: "find_photos", description: "Look at photos from the user's library, newest first. The photos are shown to you.",
                              params: [ToolParam(name: "count", type: "integer", description: "How many, 1-3", required: false),
                                       ToolParam(name: "from", description: "Earliest date, YYYY-MM-DD", required: false),
                                       ToolParam(name: "to", description: "Latest date, YYYY-MM-DD", required: false),
                                       ToolParam(name: "favorites", type: "boolean", description: "true for favorites only", required: false)]))
        }
        if t.location {
            s.append(ToolSpec(name: "current_location", description: "Get the user's current city and coordinates.", params: []))
        }
        if t.imageGeneration {
            s.append(ToolSpec(name: "generate_image", description: "Create an image from a text description and show it to the user.",
                              params: [ToolParam(name: "prompt", description: "Detailed visual description"),
                                       ToolParam(name: "style", description: "animation, illustration or sketch", required: false)]))
        }
        if t.memory {
            s.append(ToolSpec(name: "remember", description: "Save a lasting fact or preference about the user for future chats. Use only when the user asks you to remember something.",
                              params: [ToolParam(name: "fact", description: "One short sentence")]))
        }
        if t.math {
            s.append(ToolSpec(name: "calculate", description: "Evaluate arithmetic exactly. Use for any calculation.",
                              params: [ToolParam(name: "expression", description: "e.g. (2340*0.18)+sqrt(2)")]))
            s.append(ToolSpec(name: "convert_units", description: "Convert a measurement between units.",
                              params: [ToolParam(name: "value", type: "number", description: "Number"), ToolParam(name: "from", description: "Unit, e.g. miles"),
                                       ToolParam(name: "to", description: "Unit, e.g. km")]))
            s.append(ToolSpec(name: "date_math", description: "Days between two dates, or the date some days after a start date.",
                              params: [ToolParam(name: "start", description: "YYYY-MM-DD (default today)", required: false),
                                       ToolParam(name: "end", description: "YYYY-MM-DD", required: false),
                                       ToolParam(name: "add_days", type: "integer", description: "Days to add (negative to subtract)", required: false)]))
        }
        if t.chatSearch {
            s.append(ToolSpec(name: "search_chats", description: "Search the user's earlier conversations with you.",
                              params: [ToolParam(name: "query", description: "Key words")]))
        }
        if t.home {
            s.append(ToolSpec(name: "home_devices", description: "List the user's smart home devices and their current state.", params: []))
            s.append(ToolSpec(name: "home_control", description: "Control a smart home device.",
                              params: [ToolParam(name: "device", description: "Device or room name"),
                                       ToolParam(name: "action", description: "on, off, brightness or temperature"),
                                       ToolParam(name: "value", description: "Brightness percent or target temperature", required: false)]))
        }
        if t.health {
            s.append(ToolSpec(name: "health_data", description: "Read the user's Health data, one line per day.",
                              params: [ToolParam(name: "metric", description: "steps, distance, energy, sleep, heart_rate or workouts"),
                                       ToolParam(name: "days", type: "integer", description: "How many days back (default 7)", required: false)]))
        }
        if t.alarms {
            s.append(ToolSpec(name: "set_alarm", description: "Set an alarm or timer that rings on the iPhone.",
                              params: [ToolParam(name: "time", description: "Alarm time, YYYY-MM-DDTHH:MM", required: false),
                                       ToolParam(name: "minutes", type: "integer", description: "Or: minutes from now, for a timer", required: false),
                                       ToolParam(name: "label", description: "Short label", required: false)]))
        }
        if t.shortcuts {
            s.append(ToolSpec(name: "run_shortcut", description: "Run one of the user's Shortcuts by its exact name.",
                              params: [ToolParam(name: "name", description: "Shortcut name"),
                                       ToolParam(name: "input", description: "Text to pass in", required: false)]))
        }
        if t.messages {
            s.append(ToolSpec(name: "draft_message", description: "Open a text message or email draft for the user to review and send. Look up the contact first if you only have a name.",
                              params: [ToolParam(name: "to", description: "Phone number or email address"),
                                       ToolParam(name: "body", description: "Message text"),
                                       ToolParam(name: "subject", description: "Email subject", required: false)]))
        }
        if t.music {
            s.append(ToolSpec(name: "play_music", description: "Play music from the user's library, or control playback.",
                              params: [ToolParam(name: "query", description: "Playlist, artist, album or song name", required: false),
                                       ToolParam(name: "action", description: "pause, resume, next or previous", required: false)]))
        }
        if t.device {
            s.append(ToolSpec(name: "device_status", description: "Battery, free storage and other facts about this iPhone.", params: []))
            s.append(ToolSpec(name: "read_clipboard", description: "Read the text the user last copied.", params: []))
        }
        if t.web {
            s.append(ToolSpec(name: "web_search", description: "Search the web. Returns titles, links and snippets.",
                              params: [ToolParam(name: "query", description: "Search terms")]))
            s.append(ToolSpec(name: "read_webpage", description: "Fetch a web page and return its text.",
                              params: [ToolParam(name: "url", description: "Full https URL")]))
            s.append(ToolSpec(name: "weather", description: "Current weather and 3-day forecast for a place.",
                              params: [ToolParam(name: "place", description: "City name")]))
        }
        return s
    }
}
