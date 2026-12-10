import Foundation
import SwiftUI
import AlarmKit
import ActivityKit
import AppIntents

// Wecker nach Stundenplan: echte iPhone-Wecker über AlarmKit (klingeln auch ohne PC und wenn die App zu ist),
// mit eigenem Ton, der leise anfängt und lauter wird. Dazu das WiZ-Aufstehlicht 10 Minuten vorher (per Kurzbefehl).

struct HubAlarmData: AlarmMetadata {}

@MainActor
final class Alarms: ObservableObject {
    static let shared = Alarms()
    /// eigene Wecktöne (mit Endung angeben – sonst spielt iOS den Standardton)
    static let soundLead = "hub-wake.caf"        // startet 3 Min vor der Weckzeit fast unhörbar, zur Weckzeit laut
    static let soundShort = "hub-wake-kurz.caf"  // 45 s von leise auf laut
    static let leadSeconds: Double = 180
    /// Zur 2. Stunde: mit dem Bus früher los (07:00) als mit Fahrrad/Roller (07:25)
    static var busToSecond: Bool { UserDefaults.standard.bool(forKey: "secondBus") }
    static var secondTime: String { busToSecond ? "07:00" : "07:25" }
    @Published var bus: Bool = UserDefaults.standard.bool(forKey: "secondBus") {
        didSet {
            UserDefaults.standard.set(bus, forKey: "secondBus")
            recompute()
            Task { await reschedule() }
        }
    }
    /// mögliche Weckzeiten (Hub-Regeln) – für die Zeiten der Licht-Automationen
    static var ruleTimes: [String] { ["06:25", secondTime, "08:30"] }

    /// 3 Minuten sanfter Vorlauf (Studien: langsamer Anstieg → bessere Laune, nicht später wach)
    @Published var lead: Bool = UserDefaults.standard.object(forKey: "alarmLead") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(lead, forKey: "alarmLead")
            Task { await reschedule() }
        }
    }
    /// Wie viele Minuten vor dem Wecker das Aufstehlicht startet (Studien zur Morgendämmerung: meist 30 Min)
    @Published var lightLead: Int = UserDefaults.standard.object(forKey: "lightLead") as? Int ?? 30 {
        didSet { UserDefaults.standard.set(lightLead, forKey: "lightLead") }
    }

    /// Nach wie vielen Minuten (ab Weckzeit) das Aufstehlicht von selbst ausgeht
    @Published var lightOff: Int = UserDefaults.standard.object(forKey: "lightOff") as? Int ?? 10 {
        didSet { UserDefaults.standard.set(lightOff, forKey: "lightOff") }
    }
    /// gewählte WiZ-Lampen (IDs); leer = die im Hub als „meine“ markierten
    @Published var lightLamps: [String] = UserDefaults.standard.stringArray(forKey: "lightLamps") ?? [] {
        didSet { UserDefaults.standard.set(lightLamps, forKey: "lightLamps") }
    }
    @Published private(set) var lightTestResult: String?

    private func shifted(_ minutes: Int) -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return Alarms.ruleTimes.compactMap { f.date(from: $0).map { f.string(from: $0.addingTimeInterval(Double(minutes) * 60)) } }
    }
    /// Uhrzeiten für die Licht-Automationen: an (Weckzeit − Vorlauf) und aus (Weckzeit + Aus-nach)
    var lightAutomationTimes: [String] { shifted(-lightLead) }
    var lightOffTimes: [String] { shifted(lightOff) }

    /// alle WiZ-Lampen, die der Hub kennt (zuletzt vom PC geladen)
    var knownLamps: [HubData.Lamp] { HubStore.shared.data?.lamps ?? [] }
    var activeLamps: [HubData.Lamp] {
        let all = knownLamps
        return lightLamps.isEmpty ? all.filter { $0.mine == true } : all.filter { lightLamps.contains($0.id) }
    }
    func toggleLamp(_ l: HubData.Lamp) {
        var sel = lightLamps.isEmpty ? knownLamps.filter { $0.mine == true }.map(\.id) : lightLamps
        if let i = sel.firstIndex(of: l.id) { sel.remove(at: i) } else { sel.append(l.id) }
        lightLamps = sel.isEmpty ? ["-"] : sel   // „-“ = bewusst keine Lampe
    }

    /// Tage nach Stundenplan (roh, ohne deine eigenen Zeiten)
    private var raw: [WakeDay] = Store.load([WakeDay].self, "wake.json") ?? []
    /// Tage, wie sie geweckt werden (Stundenplan + deine eigenen Zeiten)
    @Published private(set) var days: [WakeDay] = []
    /// Eigene Weckzeit für einzelne Tage – wenn Untis es nicht weiß (erst zur 2., frei, …): Datum → "HH:mm" oder "aus"
    @Published private(set) var overrides: [String: String] = Store.load([String: String].self, "wakeOverrides.json") ?? [:]
    static let off = "aus"
    struct Preset: Hashable { let label: String; let time: String }
    static var presets: [Preset] { [Preset(label: "1. Stunde", time: "06:25"), Preset(label: "2. Stunde", time: secondTime), Preset(label: "ab 3. Stunde", time: "08:30")] }
    @Published var enabled: Bool = UserDefaults.standard.object(forKey: "alarmsOn") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "alarmsOn")
            Task { await reschedule() }
        }
    }
    /// sanft lauter werdender Hub-Ton oder normaler iPhone-Ton
    @Published var gentle: Bool = UserDefaults.standard.object(forKey: "alarmGentle") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(gentle, forKey: "alarmGentle")
            Task { await reschedule() }
        }
    }
    @Published private(set) var status = ""
    @Published private(set) var scheduled: [String: Date] = [:]   // Datum → Weckzeit
    @Published private(set) var source = ""

    // Aufstehlicht (WiZ)
    struct LightCheck: Codable { let at: Date; let on: Bool; let note: String }
    @Published private(set) var lastLight: LightCheck? = Store.load(LightCheck.self, "lightcheck.json")
    /// Test: Bis zu diesem Zeitpunkt sagt die Prüfung immer „Licht an“
    @Published private(set) var lightTestUntil: Date? = UserDefaults.standard.object(forKey: "lightTest") as? Date

    init() { recompute() }

    private static func isoToday() -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
    private static func period(of time: String) -> Int? { ["06:25": 1, "07:00": 2, "07:25": 2, "08:30": 3][time] }
    private static func weekday(_ iso: String) -> String? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: iso) else { return nil }
        return ["So", "Mo", "Di", "Mi", "Do", "Fr", "Sa"][Calendar.current.component(.weekday, from: d) - 1]
    }
    /// Stundenplan-Tag mit deiner eigenen Zeit (falls gesetzt)
    static func applying(_ v: String?, to d: WakeDay) -> WakeDay {
        guard let v else { return d }
        if v == off { return WakeDay(date: d.date, free: true, wake: nil, label: d.label, period: nil, subject: nil) }
        return WakeDay(date: d.date, free: false, wake: v, label: d.label, period: period(of: v), subject: nil)
    }

    /// Stundenplan + eigene Zeiten zusammenrechnen (alte eigene Zeiten fliegen raus)
    private func recompute() {
        let today = Self.isoToday()
        if overrides.keys.contains(where: { $0 < today }) {
            overrides = overrides.filter { $0.key >= today }
            Store.save(overrides, "wakeOverrides.json")
        }
        // 2. Stunde: Weckzeit je nach Bus/Fahrrad (egal ob der Plan von WebUntis oder vom PC kommt)
        let second = raw.map { d -> WakeDay in
            guard !d.free, d.period == 2 || d.wake == "07:25" || d.wake == "07:00" else { return d }
            return WakeDay(date: d.date, free: false, wake: Self.secondTime, label: d.label, period: 2, subject: d.subject)
        }
        var out = second.map { Self.applying(overrides[$0.date], to: $0) }
        // eigene Zeit an einem Tag, den der Stundenplan (noch) nicht kennt
        for (date, v) in overrides where v != Self.off && !raw.contains(where: { $0.date == date }) {
            out.append(WakeDay(date: date, free: false, wake: v, label: Self.weekday(date), period: Self.period(of: v), subject: nil))
        }
        days = out.sorted { $0.date < $1.date }
        WidgetData.writeWake(days)
    }

    /// Eigene Weckzeit setzen (nil = wieder nach Stundenplan) – stellt die Wecker sofort neu und sagt es dem PC
    func setOverride(_ date: String, _ value: String?) {
        if let value { overrides[date] = value } else { overrides.removeValue(forKey: date) }
        Store.save(overrides, "wakeOverrides.json")
        recompute()
        HubStore.shared.act(["type": "wake-override", "date": date, "value": value ?? ""])
        Task { await reschedule() }
    }

    private var storedIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: "alarmIDs") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "alarmIDs") }
    }

    /// Weckzeiten holen – zuerst direkt von WebUntis (ohne PC), sonst vom Hub – und Wecker neu stellen
    func refresh() async {
        if School.shared.connected {
            await School.shared.refresh()
            let d = School.shared.wakeDays()
            if !d.isEmpty { apply(d, from: "WebUntis direkt") }
        } else if let r = try? await API.get("/api/wake", timeout: 6, as: WakeResponse.self), let d = r.days, !d.isEmpty {
            apply(d, from: "Hub am PC")
        }
        await reschedule()
    }

    /// nur Vorführmodus
    func demo(_ d: [WakeDay]) { raw = d; recompute() }

    /// Nach Kurzbefehl / Hintergrund-Abruf: Tage aus dem eigenen Stundenplan übernehmen
    func refreshFromSchool() async {
        let d = School.shared.wakeDays()
        if !d.isEmpty { apply(d, from: "WebUntis direkt") }
        await reschedule()
    }

    private func apply(_ d: [WakeDay], from: String) {
        raw = d
        source = from
        Store.save(d, "wake.json")
        recompute()
    }

    /// nächster Wecker (Zeit + Tag)
    var next: (at: Date, day: WakeDay)? {
        days.compactMap { d in d.wakeDate.map { (at: $0, day: d) } }.filter { $0.at > Date() }.min { $0.at < $1.at }
    }

    private func config(_ when: Date, title: String, short: Bool = false) -> AlarmManager.AlarmConfiguration<HubAlarmData> {
        let stop = AlarmButton(text: "Aus", textColor: .white, systemImageName: "sun.max.fill")
        let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title), stopButton: stop)
        let attributes = AlarmAttributes<HubAlarmData>(presentation: AlarmPresentation(alert: alert), tintColor: Color.orange)
        let useLead = gentle && lead && !short
        let sound: AlertConfiguration.AlertSound = gentle ? .named(useLead ? Alarms.soundLead : Alarms.soundShort) : .default
        // mit Vorlauf klingelt es 3 Minuten früher ganz leise – zur eigentlichen Weckzeit ist der Ton laut
        let start = useLead ? when.addingTimeInterval(-Alarms.leadSeconds) : when
        return AlarmManager.AlarmConfiguration<HubAlarmData>(schedule: .fixed(start), attributes: attributes, sound: sound)
    }

    private func authorized() async -> Bool {
        let manager = AlarmManager.shared
        if manager.authorizationState == .notDetermined { _ = try? await manager.requestAuthorization() }
        if manager.authorizationState == .denied { status = "Wecker nicht erlaubt – Einstellungen → Hub → Wecker erlauben"; return false }
        return manager.authorizationState == .authorized
    }

    /// Probe-Wecker in einer Minute (mit dem gewählten Ton)
    func testAlarm() async {
        guard await authorized() else { return }
        do {
            let id = UUID(), at = Date().addingTimeInterval(60)
            _ = try await AlarmManager.shared.schedule(id: id, configuration: config(at, title: "Hub-Testwecker", short: true))
            var s = storedAlarms; s[id.uuidString] = "\(at.timeIntervalSince1970);test"; storedAlarms = s   // gerade fällig → wird beim Neustellen nicht gelöscht
            status = "Testwecker klingelt in einer Minute (kurze Fassung: 45 s von leise auf laut)"
        } catch {
            status = "Testwecker ging nicht: \(error.localizedDescription)"
        }
    }

    /// Weckzeit plausibel? (Schutz gegen kaputte Daten: nie mitten in der Nacht oder am Nachmittag klingeln)
    static func plausible(_ d: Date) -> Bool {
        let h = Calendar.current.component(.hour, from: d)
        return h >= 4 && h < 11
    }

    /// Wecker, die diese App bei iOS gestellt hat: ID → "Start (Unix-Sekunden);Ton". So bleibt beim Neustellen jeder
    /// unveränderte Wecker einfach stehen, statt gelöscht und neu angelegt zu werden.
    private var storedAlarms: [String: String] {
        get { (UserDefaults.standard.dictionary(forKey: "alarmStarts") as? [String: String]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "alarmStarts") }
    }
    /// Tage, deren Wecker iOS nach dem letzten Stellen wirklich in seiner Liste hat
    @Published private(set) var confirmed: Set<String> = []
    /// schon einmal bei iOS nachgefragt (vorher keine Warnung zeigen)
    @Published private(set) var checked = false
    private var running = false, again = false

    /// Weckt dieser Tag wirklich? (von iOS bestätigt)
    func isSet(_ date: String) -> Bool { confirmed.contains(date) }

    /// Wecker neu stellen. Nie zwei Läufe gleichzeitig (sonst doppelte oder verlorene Wecker): kommt ein Aufruf,
    /// während einer läuft, wird danach einfach noch einmal gerechnet.
    func reschedule() async {
        if running { again = true; return }
        running = true
        repeat { again = false; await rescheduleOnce() } while again
        running = false
    }

    // 10.12.: Ein eigener 08:00-Wecker hat nicht geklingelt. Ursache: Jedes Neustellen (App öffnen, Hintergrund-Abruf,
    // Aufstehlicht-Kurzbefehl – der für die 3. Stunde läuft bei 30 Min Vorlauf genau um 08:00) hat ALLE Wecker gelöscht
    // und nur die neu gestellt, die noch in der Zukunft liegen. Ein gerade fälliger oder klingelnder Wecker war damit weg.
    // Jetzt: Unveränderte Wecker bleiben stehen, ein klingelnder oder gerade fälliger Wecker wird nie angefasst.
    private func rescheduleOnce() async {
        let manager = AlarmManager.shared
        let now = Date()
        let soundKey = !gentle ? "standard" : lead ? "vorlauf" : "kurz"

        // 1. Welche Wecker sollen stehen?
        var want: [(date: String, when: Date, start: Date, title: String)] = []
        if enabled {
            for day in days {
                guard let when = day.wakeDate else { continue }
                let own = overrides[day.date] != nil
                guard own || Self.plausible(when) else { continue }          // deine eigene Zeit gilt immer, auch 11:30 oder 03:00
                guard !want.contains(where: { abs($0.when.timeIntervalSince(when)) < 60 }) else { continue }   // keine doppelten
                let start = when.addingTimeInterval(gentle && lead ? -Alarms.leadSeconds : 0)
                let title = own ? "Guten Morgen · deine Weckzeit"
                          : day.period.map { "Guten Morgen · \($0). Stunde\(day.subject.map { " \($0)" } ?? "")" } ?? "Guten Morgen"
                want.append((day.date, when, start, title))
            }
        }

        // 2. Vorhandene Wecker abgleichen: passende bleiben, klingelnde/gerade fällige bleiben, der Rest geht
        var known = storedAlarms
        var keep: [String: String] = [:]
        var idOf: [String: String] = [:]                                     // Tag → Wecker-ID
        var covered = Set<Int>()
        for a in (try? manager.alarms) ?? [] {
            let key = a.id.uuidString
            let parts = known[key]?.split(separator: ";").map(String.init) ?? []
            let start = parts.first.flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) }
            let sameSound = parts.count > 1 && parts[1] == soundKey
            if let start, sameSound, let i = want.indices.first(where: { !covered.contains($0) && abs(want[$0].start.timeIntervalSince(start)) < 30 }) {
                covered.insert(i); keep[key] = known[key]; idOf[want[i].date] = key
                continue
            }
            let due = start.map { $0 > now.addingTimeInterval(-15 * 60) && $0 < now.addingTimeInterval(2 * 60) } ?? false
            if a.state == .alerting || due { if let v = known[key] { keep[key] = v }; continue }   // klingelt gerade / ist gerade dran
            try? manager.cancel(id: a.id)
            known.removeValue(forKey: key)
        }
        storedIDs = []                                                       // altes Format (nur IDs) nicht mehr nötig

        // 3. Fehlende Wecker stellen
        scheduled = [:]
        for (i, w) in want.enumerated() where covered.contains(i) { scheduled[w.date] = w.when }
        if !enabled { storedAlarms = keep; verify(idOf); status = "Wecker aus"; return }
        if want.indices.contains(where: { !covered.contains($0) && want[$0].start > now }) {
            guard await authorized() else { storedAlarms = keep; verify(idOf); if status.isEmpty { status = "Wecker nicht erlaubt" }; return }
        }
        var failed = false
        for (i, w) in want.enumerated() where !covered.contains(i) && w.start > now {
            let id = UUID()
            do {
                _ = try await manager.schedule(id: id, configuration: config(w.when, title: w.title))
                keep[id.uuidString] = "\(w.start.timeIntervalSince1970);\(soundKey)"
                idOf[w.date] = id.uuidString
                scheduled[w.date] = w.when
            } catch {
                failed = true
                status = "Wecker konnte nicht gestellt werden: \(error.localizedDescription)"
            }
        }
        storedAlarms = keep
        verify(idOf)
        if failed { return }
        let missing = scheduled.keys.filter { !confirmed.contains($0) }.count
        if missing > 0 { status = "⚠︎ \(missing) Wecker fehlt bei iOS – Wecker-Seite nach unten ziehen" }
        else if !scheduled.isEmpty { status = "✓ \(scheduled.count) Wecker bei iOS hinterlegt" }
        else { status = "Keine Schultage mit Weckzeit gefunden" }
    }

    /// Fragt iOS, welche Wecker wirklich hinterlegt sind, und meldet das dem PC (dort sichtbar, falls mal etwas nicht klingelt)
    private func verify(_ idOf: [String: String]) {
        let ios = Set(((try? AlarmManager.shared.alarms) ?? []).map(\.id.uuidString))
        confirmed = Set(idOf.filter { ios.contains($0.value) }.map(\.key))
        checked = true
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        let list = scheduled.sorted { $0.value < $1.value }.map { "\(f.string(from: $0.value))\(confirmed.contains($0.key) ? "" : " (fehlt)")" }
        let sig = list.joined(separator: ",") + "|\(ios.count)"
        guard sig != UserDefaults.standard.string(forKey: "alarmReport") else { return }   // nur bei Änderungen
        UserDefaults.standard.set(sig, forKey: "alarmReport")
        HubStore.shared.act(["type": "alarm-status", "alarms": list, "ios": ios.count, "at": Date().timeIntervalSince1970])
    }

    // MARK: Aufstehlicht (WiZ, direkt vom iPhone)

    /// letzter Wecker, der schon geklingelt hat (für „Licht wieder aus“)
    private var lastRang: Date? {
        days.compactMap(\.wakeDate).filter { $0 <= Date() }.max()
    }

    /// Für die Automation: kurz vor dem Wecker → WiZ „Aufwachen“ an, ein paar Minuten nach dem Wecker → aus.
    /// Holt vorher den frischen Stundenplan (spontan ausgefallene 1. Stunde zählt also mit) und stellt die Wecker neu.
    func lightCheck() async -> String {
        if School.shared.connected {
            await School.shared.refresh()
            await refreshFromSchool()
        }
        let ips = activeLamps.map(\.ip)
        var on = false
        var note: String
        let stunde = Calendar.current.component(.hour, from: Date())
        if !(4..<12).contains(stunde) && !(lightTestUntil.map { $0 > Date() } ?? false) {
            note = "Außerhalb der Weckzeit (\(stunde) Uhr) – Licht bleibt, wie es ist"
        } else if ips.isEmpty {
            note = "Keine WiZ-Lampe gewählt (Hub → Wecker → Aufstehlicht)"
        } else if let t = lightTestUntil, t > Date() {
            let n = await WiZ.wake(ips); on = true
            note = "Test: Aufwachen an (\(n)/\(ips.count) Lampen)"
        } else if let n = next, enabled, abs(n.at.timeIntervalSinceNow / 60 - Double(lightLead)) <= 8 {
            let ok = await WiZ.wake(ips); on = true
            note = "Wecker \(n.at.formatted(date: .omitted, time: .shortened)) → Aufwachen an (\(ok)/\(ips.count) Lampen)"
        } else if let r = lastRang, abs(-r.timeIntervalSinceNow / 60 - Double(lightOff)) <= 8 {
            let ok = await WiZ.off(ips)
            note = "Wecker war \(r.formatted(date: .omitted, time: .shortened)) → Licht aus (\(ok)/\(ips.count) Lampen)"
        } else {
            note = next.map { "Wecker erst \($0.at.formatted(date: .omitted, time: .shortened)) – nichts zu tun" } ?? "Kein Wecker geplant – nichts zu tun"
        }
        let c = LightCheck(at: Date(), on: on, note: note)
        lastLight = c
        Store.save(c, "lightcheck.json")
        return note
    }

    /// Test direkt in der App (fragt beim ersten Mal nach „Lokales Netzwerk“)
    func testLight(_ wake: Bool) async {
        let ips = activeLamps.map(\.ip)
        guard !ips.isEmpty else { lightTestResult = "Keine Lampe gewählt"; return }
        var ok = 0
        if wake { ok = await WiZ.wake(ips) } else { ok = await WiZ.off(ips) }
        lightTestResult = ok == 0 ? "Keine Antwort – iPhone im selben WLAN? In der WiZ-App „Lokale Kommunikation“ an? Hub darf aufs lokale Netzwerk?"
                                  : "\(ok)/\(ips.count) Lampen: \(wake ? "Aufwachen an" : "aus")"
    }

    /// 10 Minuten lang schaltet die Automation sofort an (zum Testen mit der echten Automation)
    func startLightTest() {
        let until = Date().addingTimeInterval(600)
        lightTestUntil = until
        UserDefaults.standard.set(until, forKey: "lightTest")
    }
}

// MARK: - Kurzbefehl-Aktion für das WiZ-Aufstehlicht (direkt in der Automation auswählbar, kein eigener Kurzbefehl nötig)

struct WakeLightIntent: AppIntent {
    static var title: LocalizedStringResource = "Aufstehlicht"
    static var description = IntentDescription("Schaltet kurz vor deinem Hub-Wecker das WiZ-„Aufwachen“ ein und ein paar Minuten nach dem Wecker wieder aus. Holt dafür den aktuellen Stundenplan, auch ohne PC.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let note = await Alarms.shared.lightCheck()
        return .result(value: note)
    }
}

