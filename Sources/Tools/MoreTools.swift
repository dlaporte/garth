import Foundation
import UIKit
#if HOMEHEALTH
import HomeKit
import HealthKit
#endif
import AlarmKit
import MessageUI
import MediaPlayer
import SwiftUI

@MainActor
func topViewController() -> UIViewController? {
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
          var top = scene.keyWindow?.rootViewController else { return nil }
    while let p = top.presentedViewController { top = p }
    return top
}

// MARK: - earlier conversations

@MainActor
enum ChatSearch {
    /// `excluding` is the chat asking, which would otherwise match its own question.
    static func search(_ query: String, app: AppModel, excluding: UUID? = nil) -> ToolResult {
        let words = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 1 }
        guard !words.isEmpty else { return ToolResult.error("give some words to search for.") }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        var hits: [(score: Int, date: Date, line: String)] = []
        for meta in app.chats where meta.id != excluding {
            guard let conv = app.store.loadConversation(meta.id) else { continue }
            for m in conv.messages where m.role == .user || m.role == .assistant {
                let low = m.content.lowercased()
                let score = words.filter { low.contains($0) }.count
                guard score > 0, score * 2 >= words.count else { continue }
                // a snippet around the first matching word
                let first = words.compactMap { low.range(of: $0)?.lowerBound }.min() ?? low.startIndex
                let off = low.distance(from: low.startIndex, to: first)
                let text = m.content.replacingOccurrences(of: "\n", with: " ")
                let start = text.index(text.startIndex, offsetBy: max(0, min(text.count, off) - 80))
                let snippet = String(text[start...].prefix(260))
                hits.append((score, meta.updated, "[\(f.string(from: meta.updated))] \"\(meta.title)\" — \(m.role == .user ? "user" : "you"): \(snippet)"))
            }
        }
        guard !hits.isEmpty else { return ToolResult(text: "No earlier conversation mentions that.") }
        let top = hits.sorted { ($0.score, $0.date) > ($1.score, $1.date) }.prefix(6)
        return ToolResult(text: top.map(\.line).joined(separator: "\n"))
    }
}

// MARK: - HomeKit
// Home and Health are built only with the HOMEHEALTH flag (see project.yml): they need capabilities in the signing profile.

#if HOMEHEALTH

@MainActor
final class HomeTools: NSObject, HMHomeManagerDelegate {
    static let shared = HomeTools()
    private var manager: HMHomeManager?
    private var loaded = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Creating the manager is what triggers the permission prompt, so it is made on first use.
    private func homes() async -> [HMHome]? {
        if manager == nil { let m = HMHomeManager(); m.delegate = self; manager = m }
        if !loaded {
            await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
                waiters.append(k)
                Task { try? await Task.sleep(nanoseconds: 10_000_000_000); self.release() }
            }
        }
        guard let m = manager, m.authorizationStatus.contains(.authorized) else { return nil }
        return m.homes
    }

    private func release() { loaded = true; let w = waiters; waiters = []; for k in w { k.resume() } }

    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) { Task { @MainActor in self.release() } }

    private func characteristic(_ acc: HMAccessory, _ type: String) -> HMCharacteristic? {
        for s in acc.services { if let c = s.characteristics.first(where: { $0.characteristicType == type }) { return c } }
        return nil
    }

    private func read(_ c: HMCharacteristic?) async -> Any? {
        guard let c, c.properties.contains(HMCharacteristicPropertyReadable) else { return nil }
        // a device that does not answer must not hold up the whole list
        await withTaskGroup(of: Void.self) { g in
            g.addTask { try? await c.readValue() }
            g.addTask { try? await Task.sleep(nanoseconds: 2_500_000_000) }
            await g.next(); g.cancelAll()
        }
        return c.value
    }

    private var usesFahrenheit: Bool { Locale.current.measurementSystem == .us }
    private func showTemp(_ celsius: Double) -> String {
        usesFahrenheit ? String(format: "%.0f°F", celsius * 9 / 5 + 32) : String(format: "%.1f°C", celsius)
    }

    func list() async -> ToolResult {
        guard let homes = await homes() else { return ToolResult.error("the user has not allowed Home access (Settings > Privacy > HomeKit).") }
        guard !homes.isEmpty else { return ToolResult(text: "No homes are set up in the Home app.") }
        var lines: [String] = []
        for home in homes {
            if homes.count > 1 { lines.append("Home: \(home.name)") }
            for acc in home.accessories.prefix(60) {
                var parts: [String] = []
                if !acc.isReachable { parts.append("not responding") }
                else {
                    if let on = await read(characteristic(acc, HMCharacteristicTypePowerState)) as? Bool { parts.append(on ? "on" : "off") }
                    if let b = await read(characteristic(acc, HMCharacteristicTypeBrightness)) as? Int { parts.append("brightness \(b)%") }
                    if let t = await read(characteristic(acc, HMCharacteristicTypeCurrentTemperature)) as? Double { parts.append("now \(showTemp(t))") }
                    if let t = await read(characteristic(acc, HMCharacteristicTypeTargetTemperature)) as? Double { parts.append("set to \(showTemp(t))") }
                    if let l = await read(characteristic(acc, HMCharacteristicTypeCurrentLockMechanismState)) as? Int { parts.append(l == 1 ? "locked" : "unlocked") }
                    if let o = await read(characteristic(acc, HMCharacteristicTypeContactState)) as? Int { parts.append(o == 0 ? "closed" : "open") }
                    if let m = await read(characteristic(acc, HMCharacteristicTypeMotionDetected)) as? Bool, m { parts.append("motion") }
                }
                lines.append("- \(acc.name) (\(acc.room?.name ?? "no room"))" + (parts.isEmpty ? "" : ": " + parts.joined(separator: ", ")))
            }
        }
        return ToolResult(text: lines.joined(separator: "\n"))
    }

    func control(device: String, action: String, value: String?) async -> ToolResult {
        guard let homes = await homes() else { return ToolResult.error("the user has not allowed Home access (Settings > Privacy > HomeKit).") }
        let want = device.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !want.isEmpty else { return ToolResult.error("say which device.") }
        let all = homes.flatMap(\.accessories)
        // an exact device name wins; otherwise anything whose name or room matches
        var targets = all.filter { $0.name.lowercased() == want }
        if targets.isEmpty { targets = all.filter { $0.name.lowercased().contains(want) || want.contains($0.name.lowercased()) } }
        if targets.isEmpty { targets = all.filter { ($0.room?.name.lowercased()).map { want.contains($0) || $0.contains(want) } ?? false } }
        guard !targets.isEmpty else { return ToolResult.error("no device or room matches \"\(device)\". Call home_devices to see the names.") }
        let act = action.lowercased()
        var done: [String] = [], failed: [String] = []
        for acc in targets.prefix(12) {
            do {
                switch act {
                case "on", "off":
                    guard let c = characteristic(acc, HMCharacteristicTypePowerState) else { continue }
                    try await c.writeValue(act == "on"); done.append(acc.name)
                case "brightness":
                    guard let c = characteristic(acc, HMCharacteristicTypeBrightness), let v = value.flatMap({ Int($0.filter(\.isNumber)) }) else { continue }
                    if let p = characteristic(acc, HMCharacteristicTypePowerState), v > 0 { try? await p.writeValue(true) }
                    try await c.writeValue(max(0, min(100, v))); done.append(acc.name)
                case "temperature":
                    guard let c = characteristic(acc, HMCharacteristicTypeTargetTemperature),
                          var v = value.flatMap({ Double($0.filter { $0.isNumber || $0 == "." }) }) else { continue }
                    if v > 45 { v = (v - 32) * 5 / 9 }          // given in Fahrenheit; HomeKit stores Celsius
                    try await c.writeValue(v); done.append(acc.name)
                default:
                    return ToolResult.error("action must be on, off, brightness or temperature.")
                }
            } catch { failed.append("\(acc.name) (\(error.localizedDescription))") }
        }
        if done.isEmpty && failed.isEmpty { return ToolResult.error("\"\(device)\" cannot do \"\(act)\".") }
        var out = done.isEmpty ? "" : "Done: \(done.joined(separator: ", "))" + (act == "on" || act == "off" ? " turned \(act)." : " set to \(value ?? "").")
        if !failed.isEmpty { out += (out.isEmpty ? "" : " ") + "Failed: \(failed.joined(separator: ", "))." }
        return ToolResult(text: out)
    }
}

// MARK: - Health

enum HealthTools {
    static let store = HKHealthStore()

    static func read(metric: String, days: Int) async -> ToolResult {
        guard HKHealthStore.isHealthDataAvailable() else { return ToolResult.error("Health data is not available on this device.") }
        let n = max(1, min(60, days))
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -(n - 1), to: cal.startOfDay(for: Date()))!
        let f = DateFormatter(); f.dateFormat = "EEE yyyy-MM-dd"
        let m = metric.lowercased().replacingOccurrences(of: " ", with: "_")
        do {
            switch m {
            case "steps", "distance", "energy", "heart_rate":
                let (id, unit, label, opts): (HKQuantityTypeIdentifier, HKUnit, String, HKStatisticsOptions) =
                    m == "steps" ? (.stepCount, .count(), "steps", .cumulativeSum)
                    : m == "distance" ? (.distanceWalkingRunning, Locale.current.measurementSystem == .us ? .mile() : .meterUnit(with: .kilo), Locale.current.measurementSystem == .us ? "miles" : "km", .cumulativeSum)
                    : m == "energy" ? (.activeEnergyBurned, .kilocalorie(), "active kcal", .cumulativeSum)
                    : (.restingHeartRate, HKUnit.count().unitDivided(by: .minute()), "bpm resting", .discreteAverage)
                let type = HKQuantityType(id)
                try await store.requestAuthorization(toShare: [], read: [type])
                let q = HKStatisticsCollectionQueryDescriptor(predicate: .quantitySample(type: type, predicate: HKQuery.predicateForSamples(withStart: start, end: nil)),
                                                              options: opts, anchorDate: start, intervalComponents: DateComponents(day: 1))
                let result = try await q.result(for: store)
                var lines: [String] = []
                result.enumerateStatistics(from: start, to: Date()) { s, _ in
                    let v = (opts == .cumulativeSum ? s.sumQuantity() : s.averageQuantity())?.doubleValue(for: unit)
                    lines.append("\(f.string(from: s.startDate)): " + (v.map { (m == "distance" ? String(format: "%.2f", $0) : String(format: "%.0f", $0)) + " \(label)" } ?? "no data"))
                }
                if lines.allSatisfy({ $0.hasSuffix("no data") }) { return ToolResult(text: "No \(label) data. The user may not have allowed access (Settings > Health > Data Access) or has none recorded.") }
                return ToolResult(text: lines.joined(separator: "\n"))
            case "sleep":
                let type = HKCategoryType(.sleepAnalysis)
                try await store.requestAuthorization(toShare: [], read: [type])
                let from = cal.date(byAdding: .hour, value: -12, to: start)!
                let q = HKSampleQueryDescriptor(predicates: [.categorySample(type: type, predicate: HKQuery.predicateForSamples(withStart: from, end: nil))],
                                                sortDescriptors: [SortDescriptor(\.startDate)])
                let samples = try await q.result(for: store)
                let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepCore.rawValue, HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                                        HKCategoryValueSleepAnalysis.asleepREM.rawValue, HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue]
                var perNight: [Date: TimeInterval] = [:]
                for s in samples where asleep.contains(s.value) {
                    // a night belongs to the day the user woke up
                    perNight[cal.startOfDay(for: s.endDate), default: 0] += s.endDate.timeIntervalSince(s.startDate)
                }
                guard !perNight.isEmpty else { return ToolResult(text: "No sleep data. The user may not have allowed access (Settings > Health > Data Access) or does not track sleep.") }
                return ToolResult(text: perNight.keys.sorted().map { d in
                    let t = perNight[d]!; return "Night ending \(f.string(from: d)): \(Int(t) / 3600) h \(Int(t) % 3600 / 60) min asleep"
                }.joined(separator: "\n"))
            case "workouts":
                let type = HKObjectType.workoutType()
                try await store.requestAuthorization(toShare: [], read: [type])
                let q = HKSampleQueryDescriptor(predicates: [.workout(HKQuery.predicateForSamples(withStart: start, end: nil))],
                                                sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)], limit: 30)
                let workouts = try await q.result(for: store)
                guard !workouts.isEmpty else { return ToolResult(text: "No workouts in the last \(n) days (or access has not been allowed).") }
                return ToolResult(text: workouts.map { w in
                    var s = "\(f.string(from: w.startDate)): \(name(w.workoutActivityType)), \(Int(w.duration / 60)) min"
                    if let e = w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie()) { s += String(format: ", %.0f kcal", e) }
                    if let d = w.totalDistance?.doubleValue(for: .meterUnit(with: .kilo)), d > 0 { s += String(format: ", %.2f km", d) }
                    return s
                }.joined(separator: "\n"))
            default:
                return ToolResult.error("metric must be steps, distance, energy, sleep, heart_rate or workouts.")
            }
        } catch {
            return ToolResult.error("could not read Health data (\(error.localizedDescription)).")
        }
    }

    static func name(_ t: HKWorkoutActivityType) -> String {
        switch t {
        case .running: return "Run"
        case .walking: return "Walk"
        case .cycling: return "Cycling"
        case .hiking: return "Hike"
        case .swimming: return "Swim"
        case .yoga: return "Yoga"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Strength training"
        case .highIntensityIntervalTraining: return "HIIT"
        case .elliptical: return "Elliptical"
        case .rowing: return "Rowing"
        case .stairClimbing: return "Stair climbing"
        case .pilates: return "Pilates"
        case .golf: return "Golf"
        case .tennis: return "Tennis"
        case .downhillSkiing: return "Skiing"
        case .snowboarding: return "Snowboarding"
        default: return "Workout"
        }
    }
}

#endif

// MARK: - alarms and timers

@available(iOS 26.0, *)
struct GarthAlarm: AlarmMetadata {}

enum AlarmTools {
    static func set(time: String?, minutes: String?, label: String?) async -> ToolResult {
        guard #available(iOS 26.1, *) else { return ToolResult.error("alarms need iOS 26.1 or later.") }
        let date: Date
        if let m = minutes.flatMap({ Double($0.filter { $0.isNumber || $0 == "." }) }), m > 0 { date = Date().addingTimeInterval(m * 60) }
        else if let d = await ToolRegistry.parseDate(time) { date = d }
        else { return ToolResult.error("give either time (YYYY-MM-DDTHH:MM) or minutes.") }
        guard date > Date() else { return ToolResult.error("that time has already passed.") }
        do {
            guard try await AlarmManager.shared.requestAuthorization() == .authorized else {
                return ToolResult.error("the user has not allowed Garth to set alarms (Settings > Apps > Garth).")
            }
            let title = (label?.isEmpty == false ? label! : (minutes != nil ? "Timer" : "Alarm"))
            let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title))
            let attrs = AlarmAttributes<GarthAlarm>(presentation: AlarmPresentation(alert: alert), tintColor: Theme.accent)
            _ = try await AlarmManager.shared.schedule(id: UUID(), configuration: .alarm(schedule: .fixed(date), attributes: attrs))
            let f = DateFormatter(); f.dateFormat = "EEE yyyy-MM-dd HH:mm"
            return ToolResult(text: "\"\(title)\" will ring at \(f.string(from: date)).")
        } catch {
            return ToolResult.error("could not set the alarm (\(error.localizedDescription)).")
        }
    }
}

// MARK: - Shortcuts

@MainActor
enum ShortcutTools {
    static func run(name: String, input: String?) async -> ToolResult {
        guard !name.isEmpty else { return ToolResult.error("give the shortcut's name.") }
        var c = URLComponents(string: "shortcuts://run-shortcut")!
        c.queryItems = [URLQueryItem(name: "name", value: name)]
        if let input, !input.isEmpty { c.queryItems! += [URLQueryItem(name: "input", value: "text"), URLQueryItem(name: "text", value: input)] }
        guard let url = c.url, await UIApplication.shared.open(url) else { return ToolResult.error("the Shortcuts app could not be opened.") }
        return ToolResult(text: "Asked Shortcuts to run \"\(name)\". It runs in the Shortcuts app, and its result is not visible to you; if no shortcut has exactly that name, Shortcuts shows an error to the user.")
    }
}

// MARK: - message and email drafts

@MainActor
final class ComposeTools: NSObject, MFMessageComposeViewControllerDelegate, MFMailComposeViewControllerDelegate {
    static let shared = ComposeTools()
    private var waiting: CheckedContinuation<ToolResult, Never>?

    func draft(to: String, body: String, subject: String?) async -> ToolResult {
        let to = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !to.isEmpty, !body.isEmpty else { return ToolResult.error("both to and body are required.") }
        guard waiting == nil, let top = topViewController() else { return ToolResult.error("the app must be on screen to open a draft.") }
        let vc: UIViewController
        if to.contains("@") {
            guard MFMailComposeViewController.canSendMail() else {
                // no Mail account set up in Apple Mail: hand the draft to the default mail app instead
                var c = URLComponents(); c.scheme = "mailto"; c.path = to
                c.queryItems = [URLQueryItem(name: "subject", value: subject ?? ""), URLQueryItem(name: "body", value: body)]
                if let url = c.url, await UIApplication.shared.open(url) { return ToolResult(text: "Opened an email draft to \(to) in the mail app. The user still has to send it.") }
                return ToolResult.error("no mail app is set up on this iPhone.")
            }
            let m = MFMailComposeViewController()
            m.mailComposeDelegate = self; m.setToRecipients([to]); m.setSubject(subject ?? ""); m.setMessageBody(body, isHTML: false)
            vc = m
        } else {
            guard MFMessageComposeViewController.canSendText() else { return ToolResult.error("this device cannot send text messages.") }
            let m = MFMessageComposeViewController()
            m.messageComposeDelegate = self; m.recipients = [to]; m.body = body
            vc = m
        }
        return await withCheckedContinuation { k in waiting = k; top.present(vc, animated: true) }
    }

    private func finish(_ vc: UIViewController, _ text: String) {
        let k = waiting; waiting = nil
        vc.dismiss(animated: true) { k?.resume(returning: ToolResult(text: text)) }
    }

    nonisolated func messageComposeViewController(_ c: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
        let sent = result == .sent, failed = result == .failed
        Task { @MainActor in self.finish(c, sent ? "The user sent the message." : failed ? "Error: the message failed to send." : "The user closed the draft without sending.") }
    }

    nonisolated func mailComposeController(_ c: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
        let sent = result == .sent, saved = result == .saved, failed = result == .failed
        Task { @MainActor in self.finish(c, sent ? "The user sent the email." : saved ? "The user saved the email as a draft." : failed ? "Error: the email failed to send." : "The user closed the draft without sending.") }
    }
}

// MARK: - music

@MainActor
enum MusicTools {
    /// Garth's own voice and microphone would stop or duck the music, so both go quiet for this turn.
    static func quietForMusic() {
        Speaker.shared.muted = true
        Speaker.shared.stop()
        Dictation.shared.releaseForMedia()
    }

    static func play(query: String?, action: String?) async -> ToolResult {
        let status = await MPMediaLibrary.requestAuthorization()
        guard status == .authorized else { return ToolResult.error("the user has not allowed access to their music library.") }
        let player = MPMusicPlayerController.systemMusicPlayer
        if let a = action?.lowercased(), !a.isEmpty, (query ?? "").isEmpty {
            switch a {
            case "pause", "stop": player.pause(); return ToolResult(text: "Paused.")
            case "resume", "play": quietForMusic(); player.play(); return ToolResult(text: "Playing.")
            case "next", "skip": player.skipToNextItem(); return ToolResult(text: "Skipped to the next track.")
            case "previous", "back": player.skipToPreviousItem(); return ToolResult(text: "Went back a track.")
            default: return ToolResult.error("action must be pause, resume, next or previous.")
            }
        }
        guard let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else { return ToolResult.error("give a query or an action.") }
        func items(_ query: MPMediaQuery, _ property: String) -> [MPMediaItem] {
            query.addFilterPredicate(MPMediaPropertyPredicate(value: q, forProperty: property, comparisonType: .contains))
            return query.items ?? []
        }
        var found: [MPMediaItem] = [], what = ""
        if let pl = (MPMediaQuery.playlists().collections ?? []).first(where: { (($0 as? MPMediaPlaylist)?.name ?? "").localizedCaseInsensitiveContains(q) }) as? MPMediaPlaylist {
            found = pl.items; what = "playlist \"\(pl.name ?? q)\""
        }
        if found.isEmpty { found = items(.artists(), MPMediaItemPropertyArtist); what = "songs by \(found.first?.artist ?? q)" }
        if found.isEmpty { found = items(.albums(), MPMediaItemPropertyAlbumTitle); what = "the album \"\(found.first?.albumTitle ?? q)\"" }
        if found.isEmpty { found = items(.songs(), MPMediaItemPropertyTitle); what = "\"\(found.first?.title ?? q)\"" + (found.first?.artist.map { " by \($0)" } ?? "") }
        guard !found.isEmpty else { return ToolResult(text: "Nothing in the user's music library matches \"\(q)\". Only music added to their library can be played.") }
        quietForMusic()
        player.setQueue(with: MPMediaItemCollection(items: found))
        player.play()
        return ToolResult(text: "Playing \(what) (\(found.count) track\(found.count == 1 ? "" : "s")).")
    }
}

// MARK: - device

@MainActor
enum DeviceTools {
    static func status() -> ToolResult {
        let d = UIDevice.current
        d.isBatteryMonitoringEnabled = true
        var lines: [String] = []
        if d.batteryLevel >= 0 {
            let state = d.batteryState == .charging ? "charging" : d.batteryState == .full ? "full" : "on battery"
            lines.append("Battery: \(Int((d.batteryLevel * 100).rounded()))% (\(state))" + (ProcessInfo.processInfo.isLowPowerModeEnabled ? ", Low Power Mode on" : ""))
        }
        if let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
           let free = v.volumeAvailableCapacityForImportantUsage, let total = v.volumeTotalCapacity {
            lines.append(String(format: "Storage: %.1f GB free of %.0f GB", Double(free) / 1e9, Double(total) / 1e9))
        }
        lines.append("Device: \(d.name), \(d.systemName) \(d.systemVersion)")
        let thermal = ["normal", "warm", "hot", "very hot"][min(3, ProcessInfo.processInfo.thermalState.rawValue)]
        lines.append("Temperature state: \(thermal)")
        lines.append(String(format: "Memory: %.0f GB", Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824))
        return ToolResult(text: lines.joined(separator: "\n"))
    }

    static func clipboard() -> ToolResult {
        let pb = UIPasteboard.general
        if let s = pb.string, !s.isEmpty { return ToolResult(text: String(s.prefix(6000)) + (s.count > 6000 ? "\n[cut off: the copied text is longer]" : "")) }
        if pb.hasImages { return ToolResult(text: "The clipboard holds an image, not text. Ask the user to attach it instead.") }
        return ToolResult(text: "The clipboard has no text (or the user did not allow pasting).")
    }
}
