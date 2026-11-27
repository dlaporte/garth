import Foundation

// Titles from the small titling model:  ./Harness/titletest <titler.gguf>
@main struct TitleTest {
    static func main() throws {
        let t = TitleEngine()
        let t0 = Date()
        try t.load(path: CommandLine.arguments[1])
        print(String(format: "loaded in %.2fs", Date().timeIntervalSince(t0)))
        let chats = [
            ("What is a good way to keep basil alive indoors through the winter?", "Basil is a warm-season herb, so winter care is mostly about mimicking its tropical growing conditions. Give it maximum light: place it in your sunniest window."),
            ("How do I sharpen a kitchen knife with a whetstone?", "Here's a simple, reliable way to sharpen a kitchen knife on a whetstone: wet the stone, set the angle to about 15-20 degrees, and draw the blade across."),
            ("hi", "Hello! How can I help you today?"),
            ("write a python function that reverses a linked list", "```python\ndef reverse(head):\n    prev = None\n    while head:\n        head.next, prev, head = prev, head, head.next\n    return prev\n```"),
            ("my daughter is 7 and scared of the dark, any ideas?", "That's very common at her age. A few things that help: a dim night light, a consistent bedtime routine, and letting her talk about what scares her."),
            ("¿Cuál es la capital de Australia?", "La capital de Australia es Canberra, no Sídney como mucha gente cree."),
            ("compare the roman and han empires in a few paragraphs", "Both empires dominated their regions at roughly the same time. Rome was built around the Mediterranean and citizenship; the Han around a centralized bureaucracy and Confucian ideals."),
            ("whats 15% tip on 84.50", "A 15% tip on $84.50 is $12.68, for a total of $97.18."),
            ("Hi", "Hi! How can I help you today?"),
            ("what's the weather", "**New York — Friday, Nov 27, 2026**\n\n- **Now:** 12°C (54°F), overcast with light drizzle, wind 22.5 km/h\n- **Today's range:** 4–14°C (39–57°F)\n- **Precipitation chance:** up to 50%"),
            ("do you know where I am?", "Yes — you're in **Portland, OR** (45.52°N, 122.68°W).\n\nSo the weather I gave you earlier was for New York, not your actual location."),
        ]
        for (q, a) in chats {
            let s = Date()
            let title = try t.title(question: q, reply: a)
            print(String(format: "%.2fs  %@", Date().timeIntervalSince(s), title ?? "(none: \(t.lastRaw))"))
        }
    }
}
