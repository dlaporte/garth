import Foundation
import EventKit
import Contacts
import Photos
import CoreLocation
import UIKit
import ImagePlayground

struct ToolResult {
    var text: String
    var attachments: [Attachment] = []   // images the model should look at
    var imageIDs: [UUID] = []            // images to show the user
    var failed = false

    /// A result that tells the model the call did not work, and is shown to the user as such.
    static func error(_ message: String) -> ToolResult { ToolResult(text: "Error: " + message, failed: true) }
}

@MainActor
enum ToolRegistry {
    /// Home and Health need capabilities in the signing profile; without them the tools are not offered at all.
    #if HOMEHEALTH
    static let homeAndHealthAvailable = true
    #else
    static let homeAndHealthAvailable = false
    #endif

    static func specs(_ t: ToolToggles) -> [ToolSpec] {
        var t = t
        if !homeAndHealthAvailable { t.home = false; t.health = false }
        return ToolCatalog.specs(t)
    }

    static func label(_ name: String) -> String {
        switch name {
        case "calendar_events": return "Checking calendar…"
        case "create_event": return "Adding event…"
        case "list_reminders": return "Reading reminders…"
        case "create_reminder": return "Creating reminder…"
        case "search_contacts": return "Searching contacts…"
        case "find_photos", "recent_photos": return "Looking at photos…"
        case "calculate": return "Calculating…"
        case "convert_units": return "Converting…"
        case "date_math": return "Working out dates…"
        case "search_chats": return "Searching past chats…"
        case "home_devices": return "Checking your home…"
        case "home_control": return "Controlling your home…"
        case "health_data": return "Reading Health data…"
        case "set_alarm": return "Setting alarm…"
        case "run_shortcut": return "Running shortcut…"
        case "draft_message": return "Opening draft…"
        case "play_music": return "Starting music…"
        case "device_status": return "Checking this iPhone…"
        case "read_clipboard": return "Reading clipboard…"
        case "current_location": return "Finding location…"
        case "generate_image": return "Generating image…"
        case "remember": return "Saving to memory…"
        case "web_search": return "Searching the web…"
        case "read_webpage": return "Reading page…"
        case "weather": return "Checking weather…"
        default: return "Using \(name)…"
        }
    }

    static func symbol(_ name: String) -> String {
        switch name {
        case "calendar_events", "create_event": return "calendar"
        case "list_reminders", "create_reminder": return "checklist"
        case "search_contacts": return "person.crop.circle"
        case "find_photos", "recent_photos": return "photo.on.rectangle"
        case "calculate", "convert_units": return "function"
        case "date_math": return "calendar.badge.clock"
        case "search_chats": return "text.magnifyingglass"
        case "home_devices", "home_control": return "house.fill"
        case "health_data": return "heart.fill"
        case "set_alarm": return "alarm.fill"
        case "run_shortcut": return "square.2.layers.3d"
        case "draft_message": return "square.and.pencil"
        case "play_music": return "music.note"
        case "device_status": return "iphone"
        case "read_clipboard": return "doc.on.clipboard"
        case "current_location": return "location.fill"
        case "generate_image": return "paintbrush.pointed.fill"
        case "remember": return "brain"
        case "web_search": return "magnifyingglass"
        case "read_webpage": return "safari"
        case "weather": return "cloud.sun.fill"
        default: return "wrench.and.screwdriver"
        }
    }

    /// `chat` is the conversation the call came from.
    static func execute(_ call: ToolCall, app: AppModel, chat: UUID? = nil) async -> ToolResult {
        let a = call.arguments.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let t = app.settings.tools
        func off(_ what: String) -> ToolResult { ToolResult.error("\(what) access is turned off in Garth's settings.") }
        do {
            switch call.name {
            case "calendar_events": return t.calendar ? try await calendarEvents(start: a["start"], end: a["end"]) : off("calendar")
            case "create_event": return t.calendar ? try await createEvent(a) : off("calendar")
            case "list_reminders": return t.reminders ? try await listReminders() : off("reminders")
            case "create_reminder": return t.reminders ? try await createReminder(title: a["title"], due: a["due"]) : off("reminders")
            case "search_contacts": return t.contacts ? try await searchContacts(a["name"] ?? "") : off("contacts")
            case "find_photos", "recent_photos":
                return t.photos ? await findPhotos(count: Int(a["count"] ?? "1") ?? 1, from: a["from"], to: a["to"], favorites: a["favorites"]?.lowercased() == "true") : off("photo")
            case "calculate":
                guard t.math else { return off("calculator") }
                do { let e = a["expression"] ?? ""; return ToolResult(text: "\(e) = \(Calc.format(try Calc.evaluate(e)))") }
                catch { return ToolResult.error("could not evaluate that (\(error)). Use numbers, + - * / ^ ( ), and functions such as sqrt().") }
            case "convert_units":
                guard t.math else { return off("calculator") }
                do { return ToolResult(text: try Calc.convert(value: a["value"] ?? "", from: a["from"] ?? "", to: a["to"] ?? "")) } catch { return ToolResult.error("\(error).") }
            case "date_math":
                guard t.math else { return off("calculator") }
                do { return ToolResult(text: try Calc.dateMath(start: a["start"], end: a["end"], addDays: a["add_days"])) } catch { return ToolResult.error("\(error).") }
            case "search_chats": return t.chatSearch ? ChatSearch.search(a["query"] ?? "", app: app, excluding: chat) : off("chat search")
            #if HOMEHEALTH
            case "home_devices": return t.home ? await HomeTools.shared.list() : off("Home")
            case "home_control": return t.home ? await HomeTools.shared.control(device: a["device"] ?? "", action: a["action"] ?? "", value: a["value"]) : off("Home")
            case "health_data": return t.health ? await HealthTools.read(metric: a["metric"] ?? "", days: Int(a["days"] ?? "7") ?? 7) : off("Health")
            #endif
            case "set_alarm": return t.alarms ? await AlarmTools.set(time: a["time"], minutes: a["minutes"], label: a["label"]) : off("alarm")
            case "run_shortcut": return t.shortcuts ? await ShortcutTools.run(name: a["name"] ?? "", input: a["input"]) : off("Shortcuts")
            case "draft_message": return t.messages ? await ComposeTools.shared.draft(to: a["to"] ?? "", body: a["body"] ?? "", subject: a["subject"]) : off("message")
            case "play_music": return t.music ? await MusicTools.play(query: a["query"], action: a["action"]) : off("music")
            case "device_status": return t.device ? DeviceTools.status() : off("device")
            case "read_clipboard": return t.device ? DeviceTools.clipboard() : off("device")
            case "current_location": return t.location ? await LocationFetcher.shared.describe() : off("location")
            case "generate_image": return t.imageGeneration ? await generateImage(prompt: a["prompt"] ?? "", style: a["style"]) : off("image generation")
            case "remember":
                guard t.memory else { return off("memory") }
                guard let f = a["fact"], !f.isEmpty else { return ToolResult.error("nothing to remember.") }
                if !app.memories.contains(f) { app.memories.append(f) }
                return ToolResult(text: "Saved.")
            case "web_search": return t.web ? try await WebTools.search(a["query"] ?? "") : off("web")
            case "read_webpage": return t.web ? try await WebTools.read(a["url"] ?? "") : off("web")
            case "weather": return t.web ? try await WebTools.weather(a["place"] ?? "") : off("web")
            default: return ToolResult.error("unknown function \(call.name).")
            }
        } catch {
            return ToolResult.error("\(error.localizedDescription)")
        }
    }

    // MARK: dates

    static func parseDate(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    static func show(_ d: Date, allDay: Bool = false) -> String {
        let f = DateFormatter(); f.dateFormat = allDay ? "EEE yyyy-MM-dd" : "EEE yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    // MARK: calendar & reminders

    static let events = EKEventStore()

    static func calendarEvents(start: String?, end: String?) async throws -> ToolResult {
        guard try await events.requestFullAccessToEvents() else { return ToolResult.error("the user has not allowed calendar access (Settings > Privacy > Calendars).") }
        let cal = Calendar.current
        let nextDay = { (d: Date) in cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: d)) ?? d.addingTimeInterval(86400) }
        let s = parseDate(start) ?? cal.startOfDay(for: Date())
        var e = nextDay(s)                                               // no end: just that day
        if let end, let given = parseDate(end) { e = end.count <= 10 ? nextDay(given) : given }   // a date-only end includes that day
        if e <= s { e = nextDay(s) }
        let found = events.events(matching: events.predicateForEvents(withStart: s, end: e, calendars: nil)).prefix(40)
        if found.isEmpty { return ToolResult(text: "No events between \(show(s)) and \(show(e)).") }
        let lines = found.map { ev in
            "- \(show(ev.startDate, allDay: ev.isAllDay))\(ev.isAllDay ? " (all day)" : " to " + show(ev.endDate)): \(ev.title ?? "Untitled")"
                + (ev.location.map { $0.isEmpty ? "" : " @ \($0)" } ?? "") + " [\(ev.calendar.title)]"
        }
        return ToolResult(text: lines.joined(separator: "\n"))
    }

    static func createEvent(_ a: [String: String]) async throws -> ToolResult {
        guard let title = a["title"], !title.isEmpty, let start = parseDate(a["start"]) else { return ToolResult.error("title and a valid start (YYYY-MM-DDTHH:MM) are required.") }
        guard try await events.requestFullAccessToEvents() else { return ToolResult.error("the user has not allowed calendar access.") }
        guard let cal = events.defaultCalendarForNewEvents else { return ToolResult.error("no default calendar.") }
        let ev = EKEvent(eventStore: events)
        ev.title = title; ev.startDate = start
        if let end = a["end"], !end.isEmpty, parseDate(end) == nil { return ToolResult.error("the end is not a valid date (YYYY-MM-DDTHH:MM).") }
        ev.endDate = parseDate(a["end"]).flatMap { $0 > start ? $0 : nil } ?? start.addingTimeInterval(3600)
        ev.isAllDay = (a["start"]?.count ?? 0) <= 10
        ev.location = a["location"]; ev.notes = a["notes"]; ev.calendar = cal
        try events.save(ev, span: .thisEvent)
        return ToolResult(text: "Created \"\(title)\" on \(show(ev.startDate, allDay: ev.isAllDay)) in calendar \(cal.title).")
    }

    static func listReminders() async throws -> ToolResult {
        guard try await events.requestFullAccessToReminders() else { return ToolResult.error("the user has not allowed reminders access.") }
        let pred = events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let items: [String] = await withCheckedContinuation { k in
            events.fetchReminders(matching: pred) { rs in
                k.resume(returning: (rs ?? []).prefix(40).map { r in
                    let due = r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }.map { " (due \(show($0)))" } ?? ""
                    return "- \(r.title ?? "Untitled")\(due) [\(r.calendar.title)]"
                })
            }
        }
        return ToolResult(text: items.isEmpty ? "No open reminders." : items.joined(separator: "\n"))
    }

    static func createReminder(title: String?, due: String?) async throws -> ToolResult {
        guard let title, !title.isEmpty else { return ToolResult.error("title is required.") }
        guard try await events.requestFullAccessToReminders() else { return ToolResult.error("the user has not allowed reminders access.") }
        guard let cal = events.defaultCalendarForNewReminders() else { return ToolResult.error("no default reminders list.") }
        let r = EKReminder(eventStore: events)
        r.title = title; r.calendar = cal
        var when = ""
        if let due, !due.isEmpty {
            // saying "set for 9am" about a reminder that has no date would be worse than not creating it
            guard let d = parseDate(due) else { return ToolResult.error("the due date is not valid. Use YYYY-MM-DD or YYYY-MM-DDTHH:MM.") }
            let dayOnly = due.count <= 10                              // a day with no time: due that day, no midnight alert
            r.dueDateComponents = Calendar.current.dateComponents(dayOnly ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute], from: d)
            if !dayOnly { r.addAlarm(EKAlarm(absoluteDate: d)) }
            when = " due \(show(d, allDay: dayOnly))"
        }
        try events.save(r, commit: true)
        return ToolResult(text: "Created reminder \"\(title)\"\(when).")
    }

    // MARK: contacts

    static func searchContacts(_ name: String) async throws -> ToolResult {
        guard !name.isEmpty else { return ToolResult.error("name is required.") }
        let store = CNContactStore()
        guard try await store.requestAccess(for: .contacts) else { return ToolResult.error("the user has not allowed contacts access.") }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey,
                    CNContactEmailAddressesKey, CNContactBirthdayKey, CNContactPostalAddressesKey] as [CNKeyDescriptor]
        let found = try await Task.detached { try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys) }.value
        if found.isEmpty { return ToolResult(text: "No contacts match \"\(name)\".") }
        let lines = found.prefix(8).map { c -> String in
            var parts = ["\(c.givenName) \(c.familyName)".trimmingCharacters(in: .whitespaces)]
            if !c.organizationName.isEmpty { parts.append(c.organizationName) }
            parts += c.phoneNumbers.prefix(3).map { "phone \($0.value.stringValue)" }
            parts += c.emailAddresses.prefix(3).map { "email \($0.value as String)" }
            if let a = c.postalAddresses.first?.value { parts.append("address \(a.street), \(a.city) \(a.state)") }
            if let b = c.birthday, let m = b.month, let d = b.day { parts.append("birthday \(m)/\(d)") }
            return "- " + parts.joined(separator: "; ")
        }
        return ToolResult(text: lines.joined(separator: "\n"))
    }

    // MARK: photos

    static func findPhotos(count: Int, from: String?, to: String?, favorites: Bool) async -> ToolResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { return ToolResult.error("the user has not allowed photo library access.") }
        guard EngineService.shared.visionAvailable else { return ToolResult.error("the vision file is not installed, so photos cannot be viewed.") }
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = min(3, max(1, count))
        var preds: [NSPredicate] = []
        if let d = Calc.day(from) { preds.append(NSPredicate(format: "creationDate >= %@", d as NSDate)) }
        if let d = Calc.day(to), let end = Calendar.current.date(byAdding: .day, value: 1, to: d) { preds.append(NSPredicate(format: "creationDate < %@", end as NSDate)) }
        if favorites { preds.append(NSPredicate(format: "favorite == YES")) }
        if !preds.isEmpty { opts.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: preds) }
        let assets = PHAsset.fetchAssets(with: .image, options: opts)
        var atts: [Attachment] = []
        var lines: [String] = []
        for i in 0..<assets.count {
            let asset = assets.object(at: i)
            guard let img = await loadImage(asset), let data = ImagePrep.jpeg(img) else { continue }
            let att = Attachment(kind: .image, name: "Photo \(i + 1)")
            ChatStore.shared.saveImage(data, id: att.id)
            atts.append(att)
            lines.append("Photo \(i + 1): taken \(asset.creationDate.map { show($0) } ?? "unknown date")"
                         + (asset.location.map { String(format: " at %.3f, %.3f", $0.coordinate.latitude, $0.coordinate.longitude) } ?? ""))
        }
        if atts.isEmpty { return ToolResult(text: preds.isEmpty ? "No photos found." : "No photos match those dates" + (favorites ? " among the favorites." : ".")) }
        return ToolResult(text: "\n" + lines.joined(separator: "\n"), attachments: atts, imageIDs: atts.map(\.id))
    }

    static func loadImage(_ asset: PHAsset) async -> UIImage? {
        await withCheckedContinuation { k in
            let o = PHImageRequestOptions()
            o.deliveryMode = .highQualityFormat; o.isNetworkAccessAllowed = true; o.resizeMode = .exact; o.isSynchronous = false
            var resumed = false
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1024, height: 1024), contentMode: .aspectFit, options: o) { img, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !resumed && !degraded { resumed = true; k.resume(returning: img) }
            }
        }
    }

    // MARK: image generation (Apple Image Playground, on device)

    static func generateImage(prompt: String, style: String?) async -> ToolResult {
        guard !prompt.isEmpty else { return ToolResult.error("prompt is required.") }
        guard #available(iOS 18.4, *) else { return ToolResult.error("image generation needs iOS 18.4 or later.") }
        do {
            let creator = try await ImageCreator()
            let wanted: ImagePlaygroundStyle = style == "sketch" ? .sketch : (style == "animation" ? .animation : .illustration)
            let styles = creator.availableStyles
            engineLog("image: creator ok, styles \(styles.map { String(describing: $0) })")
            guard let use = styles.contains(wanted) ? wanted : styles.first else { return ToolResult.error("no image styles are available on this device.") }
            for try await image in creator.images(for: [.text(prompt)], style: use, limit: 1) {
                guard let data = UIImage(cgImage: image.cgImage).jpegData(compressionQuality: 0.9) else { continue }
                let id = UUID()
                ChatStore.shared.saveImage(data, id: id)
                return ToolResult(text: "The image was generated and is now shown to the user.", imageIDs: [id])
            }
            return ToolResult.error("no image was produced.")
        } catch let e as ImageCreator.Error {
            engineLog("image: ImageCreator.Error \(String(reflecting: e)) | sheet available: \(ImagePlaygroundViewController.isAvailable)")
            switch e {
            // `where` binds to one pattern only, so it is written on both
            case .notSupported where ImagePlaygroundViewController.isAvailable, .unavailable where ImagePlaygroundViewController.isAvailable:
                // Some devices only offer image creation through Apple's own sheet, where the user picks the result.
                return await ImageSheet.shared.create(prompt: prompt)
            case .notSupported: return ToolResult.error("image generation is unavailable. It needs Apple Intelligence turned on in Settings. Offer to draw a simple SVG instead.")
            case .unavailable: return ToolResult.error("image generation is not ready (its models may still be downloading). Offer to draw a simple SVG instead.")
            case .creationCancelled: return ToolResult.error("image generation was cancelled.")
            case .backgroundCreationForbidden: return ToolResult.error("the app must be on screen to generate images.")
            default: return ToolResult.error("image generation failed (\(e.localizedDescription)). The description may not be allowed; try rephrasing.")
            }
        } catch {
            engineLog("image: other error \(String(reflecting: error))")
            return ToolResult.error("image generation failed (\(error.localizedDescription)).")
        }
    }
}

/// Presents Apple's Image Playground sheet with the prompt filled in and waits for the user to choose an image.
@available(iOS 18.4, *)
@MainActor
final class ImageSheet: NSObject, ImagePlaygroundViewController.Delegate {
    static let shared = ImageSheet()
    private var waiting: CheckedContinuation<ToolResult, Never>?
    private var presenting = false

    func create(prompt: String) async -> ToolResult {
        guard !presenting, let top = topViewController() else { return ToolResult.error("the app must be on screen to create images.") }
        presenting = true; defer { presenting = false }
        let vc = ImagePlaygroundViewController()
        vc.concepts = [.text(prompt)]
        vc.delegate = self
        vc.isModalInPresentation = true      // only its own buttons close it, so the reply always gets an answer
        // The image creator needs several GB; it crashes the app if the model is still in memory.
        await EngineService.shared.suspend()
        let result = await withCheckedContinuation { (k: CheckedContinuation<ToolResult, Never>) in
            waiting = k
            top.present(vc, animated: true)
        }
        EngineService.shared.resume()
        return result
    }

    private func finish(_ vc: UIViewController, _ result: ToolResult) {
        let k = waiting; waiting = nil
        vc.dismiss(animated: true) { k?.resume(returning: result) }
    }

    func imagePlaygroundViewController(_ vc: ImagePlaygroundViewController, didCreateImageAt url: URL) {
        guard let img = UIImage(contentsOfFile: url.path), let data = img.jpegData(compressionQuality: 0.9) else {
            return finish(vc, ToolResult.error("the created image could not be read."))
        }
        let id = UUID()
        ChatStore.shared.saveImage(data, id: id)
        finish(vc, ToolResult(text: "The image was created and is now shown to the user.", imageIDs: [id]))
    }

    func imagePlaygroundViewControllerDidCancel(_ vc: ImagePlaygroundViewController) {
        finish(vc, ToolResult(text: "The user closed the image creator without choosing an image. Do not retry unless asked."))
    }
}

enum ImagePrep {
    /// The same, straight from a photo's file data. The full-size picture is never decoded (a 48-megapixel photo would
    /// take about 200 MB that way): ImageIO reads it at the small size directly.
    static func jpeg(data: Data, maxSide: CGFloat = 896) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxSide, kCGImageSourceShouldCacheImmediately: true]
        guard let small = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return jpeg(UIImage(cgImage: small), maxSide: maxSide)
    }

    /// Downscales to keep image tokens (and reading time) reasonable.
    static func jpeg(_ image: UIImage, maxSide: CGFloat = 896) -> Data? {
        let s = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * s).rounded(), height: (image.size.height * s).rounded())
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let out = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return out.jpegData(compressionQuality: 0.85)
    }
}

@MainActor
final class LocationFetcher: NSObject, CLLocationManagerDelegate {
    static let shared = LocationFetcher()
    private let manager = CLLocationManager()
    private var waiting: [UUID: CheckedContinuation<CLLocation?, Never>] = [:]

    override init() { super.init(); manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyKilometer }

    func current() async -> CLLocation? {
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted { return nil }
        let id = UUID()
        return await withCheckedContinuation { k in
            waiting[id] = k
            if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() } else { manager.requestLocation() }
            expire(id)
        }
    }

    /// Gives up on one request after 12 seconds, but not while the permission question is still on screen.
    private func expire(_ id: UUID) {
        Task {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            if manager.authorizationStatus == .notDetermined, waiting[id] != nil { expire(id); return }
            waiting.removeValue(forKey: id)?.resume(returning: nil)
        }
    }

    private func finish(_ loc: CLLocation?) { let w = waiting; waiting = [:]; for k in w.values { k.resume(returning: loc) } }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Task { @MainActor in
            switch m.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways: if !self.waiting.isEmpty { m.requestLocation() }
            case .denied, .restricted: self.finish(nil)
            default: break
            }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) { Task { @MainActor in self.finish(l.last) } }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) { Task { @MainActor in self.finish(nil) } }

    func describe() async -> ToolResult {
        guard let loc = await current() else { return ToolResult.error("location is unavailable or the user has not allowed it.") }
        var s = String(format: "Coordinates %.4f, %.4f", loc.coordinate.latitude, loc.coordinate.longitude)
        if let p = try? await CLGeocoder().reverseGeocodeLocation(loc).first {
            s = [p.locality, p.administrativeArea, p.country].compactMap { $0 }.joined(separator: ", ") + ". " + s
        }
        return ToolResult(text: s)
    }
}

enum WebTools {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"]
        return URLSession(configuration: c)
    }()

    static func strip(_ html: String) -> String {
        var s = html
        for pat in ["<script[\\s\\S]*?</script>", "<style[\\s\\S]*?</style>", "<noscript[\\s\\S]*?</noscript>", "<!--[\\s\\S]*?-->", "<(nav|footer|header|svg)[\\s\\S]*?</\\1>"] {
            s = s.replacingOccurrences(of: pat, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<(br|/p|/div|/li|/h[1-6]|/tr)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        // in a fixed order with &amp; last, so "&amp;lt;" becomes "&lt;" and not "<"
        for (k, v) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&rsquo;", "'"), ("&mdash;", "-"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n\\s*\\n+", with: "\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func read(_ urlString: String) async throws -> ToolResult {
        guard let url = URL(string: urlString), let scheme = url.scheme, ["http", "https"].contains(scheme) else { return ToolResult.error("a full http(s) URL is required.") }
        // Read as a stream with a cap: a link to a large file must not be pulled into memory whole.
        let (bytes, response) = try await session.bytes(from: url)
        if let http = response as? HTTPURLResponse {
            guard (200..<300).contains(http.statusCode) else { return ToolResult.error("the site answered \(http.statusCode).") }
            let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? "text/html"
            guard ["text", "html", "json", "xml"].contains(where: type.contains) else { return ToolResult.error("that link is not a web page (\(type)).") }
        }
        var data = Data()
        for try await b in bytes { data.append(b); if data.count >= 1_500_000 { break } }
        let text = strip(String(decoding: data, as: UTF8.self))
        return ToolResult(text: text.isEmpty ? "The page had no readable text." : String(text.prefix(6000)))
    }

    static func search(_ query: String) async throws -> ToolResult {
        guard !query.isEmpty, var comps = URLComponents(string: "https://html.duckduckgo.com/html/") else { return ToolResult.error("query is required.") }
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        let (data, _) = try await session.data(from: comps.url!)
        let html = String(decoding: data, as: UTF8.self)
        let re = try NSRegularExpression(pattern: "class=\"result__a\"[^>]*href=\"([^\"]+)\"[^>]*>([\\s\\S]*?)</a>[\\s\\S]*?class=\"result__snippet\"[^>]*>([\\s\\S]*?)</a>")
        let ns = html as NSString
        var out: [String] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)).prefix(6) {
            var link = ns.substring(with: m.range(at: 1))
            if let c = URLComponents(string: link.hasPrefix("//") ? "https:" + link : link),
               let real = c.queryItems?.first(where: { $0.name == "uddg" })?.value { link = real }
            out.append("- \(strip(ns.substring(with: m.range(at: 2))))\n  \(link)\n  \(strip(ns.substring(with: m.range(at: 3))))")
        }
        return ToolResult(text: out.isEmpty ? "No results." : out.joined(separator: "\n"))
    }

    static func weather(_ place: String) async throws -> ToolResult {
        guard !place.isEmpty, var g = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search") else { return ToolResult.error("place is required.") }
        g.queryItems = [URLQueryItem(name: "name", value: place), URLQueryItem(name: "count", value: "1")]
        let (gd, _) = try await session.data(from: g.url!)
        guard let gj = try JSONSerialization.jsonObject(with: gd) as? [String: Any], let r = (gj["results"] as? [[String: Any]])?.first,
              let lat = r["latitude"] as? Double, let lon = r["longitude"] as? Double else { return ToolResult(text: "Could not find \"\(place)\".") }
        var f = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        f.queryItems = [URLQueryItem(name: "latitude", value: "\(lat)"), URLQueryItem(name: "longitude", value: "\(lon)"),
                        URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,precipitation,wind_speed_10m,weather_code"),
                        URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max,weather_code"),
                        URLQueryItem(name: "forecast_days", value: "3"), URLQueryItem(name: "timezone", value: "auto")]
        let (fd, _) = try await session.data(from: f.url!)
        guard let fj = try JSONSerialization.jsonObject(with: fd) as? [String: Any] else { return ToolResult(text: "Weather service returned nothing.") }
        let name = [r["name"] as? String, r["admin1"] as? String, r["country"] as? String].compactMap { $0 }.joined(separator: ", ")
        let slim: [String: Any] = ["place": name, "units": "Celsius, km/h, mm; weather_code is WMO", "current": fj["current"] ?? [:], "daily": fj["daily"] ?? [:]]
        let d = try JSONSerialization.data(withJSONObject: slim, options: [.sortedKeys])
        return ToolResult(text: String(decoding: d, as: UTF8.self))
    }
}
