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
            s.append(ToolSpec(name: "recent_photos", description: "Look at the most recent photos in the user's photo library. The photos are shown to you.",
                              params: [ToolParam(name: "count", type: "integer", description: "How many, 1-3", required: false)]))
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
