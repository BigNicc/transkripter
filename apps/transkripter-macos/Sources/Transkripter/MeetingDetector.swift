import AppKit
import ApplicationServices
import CoreAudio
import CoreGraphics

/// Erkennt laufende Meetings daran, dass Zoom, Teams oder ein Browser mit Meeting-Tab das Mikrofon benutzt.
/// Vorlage: Anarlog crates/detect/src/list/macos.rs, zoom.rs und meeting_ax/.
struct MikroNutzer {
    let pid: pid_t
    let bundleID: String
}

struct ErkanntesMeeting: Equatable {
    let app: String           // z. B. "Zoom", "Teams", "Google Meet", "Teams im Browser", "Zoom im Browser"
    let bundleID: String
    let browserName: String?
    let meetingHost: String?
}

enum TabAbfrageErgebnis {
    case urls([String])
    case keineFreigabe
    case fehler(String)
}

enum CoreAudioAbfrage {
    static func wert<T>(_ objekt: AudioObjectID, _ selektor: AudioObjectPropertySelector, start: T) -> T? {
        var adr = AudioObjectPropertyAddress(
            mSelector: selektor, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var groesse = UInt32(MemoryLayout<T>.size)
        var w = start
        let status = withUnsafeMutablePointer(to: &w) { AudioObjectGetPropertyData(objekt, &adr, 0, nil, &groesse, $0) }
        return status == noErr ? w : nil
    }

    static func text(_ objekt: AudioObjectID, _ selektor: AudioObjectPropertySelector) -> String? {
        guard let roh: Unmanaged<CFString>? = wert(objekt, selektor, start: nil), let cf = roh else { return nil }
        return cf.takeRetainedValue() as String
    }

    static func prozessObjekte() -> [AudioObjectID] {
        var adr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var groesse: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &adr, 0, nil, &groesse) == noErr, groesse > 0 else { return [] }
        var liste = [AudioObjectID](repeating: 0, count: Int(groesse) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &adr, 0, nil, &groesse, &liste) == noErr else { return [] }
        return liste
    }

    /// Alle Prozesse, die gerade vom Mikrofon aufnehmen (ohne diese App).
    static func mikroNutzer() -> [MikroNutzer] {
        let ich = ProcessInfo.processInfo.processIdentifier
        var out: [MikroNutzer] = []
        for obj in prozessObjekte() {
            guard let laeuft: UInt32 = wert(obj, kAudioProcessPropertyIsRunningInput, start: 0), laeuft != 0,
                  let pid: pid_t = wert(obj, kAudioProcessPropertyPID, start: 0), pid != ich else { continue }
            let bundle = text(obj, kAudioProcessPropertyBundleID)
                ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            out.append(MikroNutzer(pid: pid, bundleID: bundle))
        }
        return out
    }
}

/// Prueft ueber macOS Accessibility (AX) und Fensterliste, ob ein Meeting-Fenster noch offen ist
/// (damit Stummschalten die Aufnahme nicht beendet). Orientiert an Anarlog zoom.rs und meeting_ax/.
enum MeetingFensterPruefung {
    static var bedienungshilfenErlaubt: Bool { AXIsProcessTrusted() }

    private static func axString(_ element: AXUIElement, _ attribut: String) -> String? {
        var roh: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribut as CFString, &roh) == .success,
              let s = roh as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func axElemente(_ element: AXUIElement, _ attribut: String) -> [AXUIElement] {
        var roh: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribut as CFString, &roh) == .success,
              let liste = roh as? [AXUIElement] else { return [] }
        return liste
    }

    private static func axLabels(_ element: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].compactMap {
            axString(element, $0)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    private static func laufendePIDs(bundlePrefix: String) -> [pid_t] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let id = app.bundleIdentifier, id.hasPrefix(bundlePrefix) else { return nil }
            return app.processIdentifier
        }
    }

    /// Durchsucht begrenzt AX-Knoten einer App nach passenden Rollen/Texten.
    private static func sucheAX(in wurzel: AXUIElement, maxTiefe: Int = 7, maxKnoten: Int = 500,
                                treffer: (AXUIElement, String, [String]) -> Bool) -> Bool {
        var besucht = 0
        var stapel: [(AXUIElement, Int)] = [(wurzel, 0)]
        while let (element, tiefe) = stapel.popLast() {
            if tiefe > maxTiefe || besucht >= maxKnoten { continue }
            besucht += 1
            let rolle = axString(element, kAXRoleAttribute) ?? ""
            let labels = axLabels(element)
            if treffer(element, rolle, labels) { return true }
            if tiefe < maxTiefe {
                for kind in axElemente(element, kAXChildrenAttribute).reversed() {
                    stapel.append((kind, tiefe + 1))
                }
            }
        }
        return false
    }

    /// Zoom: prueft Menueleiste "Meeting" (wie Anarlog zoom.rs), Meeting-Fenstertitel und Call-Knoepfe.
    static func zoomMeetingAktiv() -> Bool {
        let pids = laufendePIDs(bundlePrefix: "us.zoom.xos")
        guard !pids.isEmpty else { return false }

        if bedienungshilfenErlaubt {
            for pid in pids {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.5)

                // 1. Zoom-Menue "Meeting" enthaelt "Mute Audio" / "Unmute Audio" (nur im laufenden Meeting)
                for kind in axElemente(app, kAXChildrenAttribute)
                where axString(kind, kAXRoleAttribute) == kAXMenuBarRole {
                    for eintrag in axElemente(kind, kAXChildrenAttribute) {
                        let titel = (axString(eintrag, kAXTitleAttribute) ?? "").lowercased()
                        guard titel == "meeting" || titel == "besprechung" else { continue }
                        for untermenue in axElemente(eintrag, kAXChildrenAttribute) {
                            for punkt in axElemente(untermenue, kAXChildrenAttribute) {
                                let t = (axString(punkt, kAXTitleAttribute) ?? "").lowercased()
                                if t.contains("mute audio") || t.contains("unmute audio")
                                    || t.contains("stummschalten") || t.contains("stummschaltung")
                                    || t.contains("leave meeting") || t.contains("end meeting") {
                                    return true
                                }
                            }
                        }
                    }
                }

                // 2. AXWindow mit Titel "Zoom Meeting" oder aktive Call-Steuerung
                for fenster in axElemente(app, kAXWindowsAttribute) {
                    let titel = (axString(fenster, kAXTitleAttribute) ?? "").lowercased()
                    if titel.contains("zoom meeting") || titel.contains("zoom-meeting") || titel == "meeting" {
                        return true
                    }
                    let callKnopf = sucheAX(in: fenster, maxTiefe: 6, maxKnoten: 350) { _, rolle, labels in
                        guard rolle == kAXButtonRole || rolle == kAXMenuItemRole else { return false }
                        return labels.contains { l in
                            l == "leave" || l == "leave meeting" || l == "end meeting"
                                || l == "verlassen" || l == "meeting verlassen" || l == "meeting beenden"
                                || l.contains("mute my audio") || l.contains("unmute my audio")
                        }
                    }
                    if callKnopf { return true }
                }
            }
            return false
        }

        // Rueckfall ohne Bedienungshilfen: CGWindowList prueft Zoom-Meeting-Fenster
        return cgFensterHinweis(pids: pids, titelMuster: ["zoom meeting", "zoom-meeting"], mehrAlsEinHauptfenster: true)
    }

    /// Microsoft Teams: prueft aktive Call-Knoepfe (wie Anarlog teams_has_active_call_evidence) oder Call-Fenster.
    static func teamsMeetingAktiv() -> Bool {
        let pids = laufendePIDs(bundlePrefix: "com.microsoft.teams")
        guard !pids.isEmpty else { return false }

        if bedienungshilfenErlaubt {
            for pid in pids {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.5)
                for fenster in axElemente(app, kAXWindowsAttribute) {
                    var hatVerlassen = false
                    var hatSteuerung = false
                    _ = sucheAX(in: fenster, maxTiefe: 8, maxKnoten: 600) { _, rolle, labels in
                        if rolle == kAXButtonRole || rolle == kAXMenuItemRole {
                            if labels.contains(where: { l in
                                l == "hang up" || l == "leave" || l == "auflegen" || l == "verlassen"
                                    || l.hasPrefix("leave ") || l.hasPrefix("verlassen")
                            }) {
                                hatVerlassen = true
                            }
                        }
                        if labels.contains(where: { l in
                            l.contains("meeting controls") || l.contains("calling controls")
                                || l.contains("meeting chat") || l.contains("mute microphone")
                                || l.contains("unmute microphone") || l.contains("stummschalt")
                                || l.contains("besprechungssteuerelemente")
                        }) {
                            hatSteuerung = true
                        }
                        return hatVerlassen && hatSteuerung
                    }
                    if hatVerlassen && hatSteuerung { return true }
                }
            }
            return false
        }

        return cgFensterHinweis(pids: pids, titelMuster: ["meeting", "besprechung", "anruf", "call"], mehrAlsEinHauptfenster: true)
    }

    /// Prueft bei Browser-Meetings ueber AX (falls erlaubt), ob ein aktiver Call-Knopf im Browser sichtbar ist.
    static func browserCallAktiv(bundleID: String) -> Bool? {
        guard bedienungshilfenErlaubt else { return nil }
        let pids = laufendePIDs(bundlePrefix: bundleID)
        guard !pids.isEmpty else { return false }
        for pid in pids {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            for fenster in axElemente(app, kAXWindowsAttribute) {
                let gefunden = sucheAX(in: fenster, maxTiefe: 10, maxKnoten: 700) { _, rolle, labels in
                    guard rolle == kAXButtonRole || rolle == kAXMenuItemRole else { return false }
                    return labels.contains { l in
                        l == "leave call" || l == "anruf verlassen" || l == "hang up" || l == "auflegen"
                            || l == "leave meeting" || l == "meeting verlassen"
                            || l == "turn on microphone" || l == "turn off microphone"
                            || l == "mikrofon aktivieren" || l == "mikrofon deaktivieren"
                    }
                }
                if gefunden { return true }
            }
        }
        return false
    }

    private static func cgFensterHinweis(pids: [pid_t], titelMuster: [String], mehrAlsEinHauptfenster: Bool) -> Bool {
        guard let liste = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let pidSet = Set(pids)
        var normaleFenster = 0
        for eintrag in liste {
            guard let ownerPID = eintrag[kCGWindowOwnerPID as String] as? pid_t, pidSet.contains(ownerPID),
                  let layer = eintrag[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if let name = (eintrag[kCGWindowName as String] as? String)?.lowercased(),
               titelMuster.contains(where: { name.contains($0) }) {
                return true
            }
            if let bounds = eintrag[kCGWindowBounds as String] as? [String: Any],
               let w = bounds["Width"] as? Double, let h = bounds["Height"] as? Double,
               w >= 260, h >= 180 {
                normaleFenster += 1
            }
        }
        return mehrAlsEinHauptfenster && normaleFenster >= 2
    }
}

final class MeetingDetector {
    /// Bundle-Kennung (Anfang) -> Name. Bei Browsern steht der AppleScript-Name dabei, um die Tab-Adressen zu lesen.
    static let meetingApps: [(prefix: String, name: String, browser: String?)] = [
        ("us.zoom.xos", "Zoom", nil),
        ("com.microsoft.teams", "Teams", nil),
        ("com.google.Chrome", "Browser", "Google Chrome"),
        ("com.apple.WebKit", "Browser", "Safari"),
        ("com.apple.Safari", "Browser", "Safari"),
        ("company.thebrowser.Browser", "Browser", "Arc"),
        ("com.microsoft.edgemac", "Browser", "Microsoft Edge"),
        ("com.brave.Browser", "Browser", "Brave Browser"),
        ("org.mozilla.firefox", "Browser", nil),
    ]
    static let meetingSeiten: [(host: String, name: String)] = [
        ("meet.google.com", "Google Meet"),
        ("teams.microsoft.com", "Teams im Browser"),
        ("teams.live.com", "Teams im Browser"),
        ("app.zoom.us", "Zoom im Browser"),
    ]

    var beiStart: ((ErkanntesMeeting) -> Void)?
    var beiEnde: (() -> Void)?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "de.miga.transkripter.detector")
    private var aktivesMeeting: ErkanntesMeeting?
    private var ignoriertesMeeting: ErkanntesMeeting?
    private var ignoriertZuletztAktiv = Date.distantPast
    private var zuletztGesehen = Date.distantPast
    private var letzterTabCheckFehlteFreigabe = false

    /// Liest die URLs aller Tabs eines Browsers per AppleScript mit 2-Sekunden-Zeitlimit.
    static func tabAdressen(_ browser: String) -> TabAbfrageErgebnis {
        let skript = """
        if application "\(browser)" is not running then return ""
        set ergebnis to ""
        tell application "\(browser)"
            repeat with w in windows
                try
                    repeat with t in tabs of w
                        try
                            set u to URL of t
                            if u is not missing value then
                                set ergebnis to ergebnis & u & linefeed
                            end if
                        end try
                    end repeat
                end try
            end repeat
        end tell
        return ergebnis
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", skript]
        let aus = Pipe(), fehler = Pipe()
        p.standardOutput = aus
        p.standardError = fehler
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return .fehler("osascript konnte nicht gestartet werden") }

        let fertig = DispatchSemaphore(value: 0)
        var daten = Data()
        var fehlerDaten = Data()
        DispatchQueue.global().async {
            daten = aus.fileHandleForReading.readDataToEndOfFile()
            fehlerDaten = fehler.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            fertig.signal()
        }
        if fertig.wait(timeout: .now() + 2.0) == .timedOut {
            p.terminate()
            return .fehler("Zeitueberschreitung bei \(browser)")
        }
        if p.terminationStatus == 0 {
            let text = String(data: daten, encoding: .utf8) ?? ""
            let zeilen = text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return .urls(zeilen)
        }
        let err = String(data: fehlerDaten, encoding: .utf8) ?? ""
        if err.contains("-1743") || err.lowercased().contains("not authorized") {
            return .keineFreigabe
        }
        return .fehler(err.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Prueft, ob eine URL ein aktives Meeting auf einer der vier erlaubten Plattformen darstellt.
    static func meetingFuerURL(_ urlString: String) -> (host: String, name: String)? {
        guard let comps = URLComponents(string: urlString),
              let host = comps.host?.lowercased() else { return nil }
        for seite in meetingSeiten {
            guard host == seite.host || host.hasSuffix("." + seite.host) else { continue }
            if seite.host == "meet.google.com" {
                // Startseite / Landingpage von Google Meet nicht als laufendes Meeting werten.
                let pfad = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                if pfad.isEmpty || pfad == "landing" || pfad.hasPrefix("about") { continue }
            }
            return (seite.host, seite.name)
        }
        return nil
    }

    /// Sucht in einer URL-Liste nach dem ersten Meeting-Tab.
    static func meetingInURLs(_ urls: [String]) -> (host: String, name: String)? {
        for url in urls {
            if let treffer = meetingFuerURL(url) { return treffer }
        }
        return nil
    }

    /// Aktuell aktives Meeting ueber Mikrofonnutzung.
    /// Ein Browser zaehlt AUSSCHLIESSLICH dann als Meeting, wenn ein Meeting-Tab bestaetigt offen ist
    /// (verhindert Fehlstarts bei Diktat, Sprachnachrichten oder KI-Voice im Browser).
    static func aktuellesMeeting(nutzer: [MikroNutzer]? = nil,
                                 tabAbfrage: ((String) -> TabAbfrageErgebnis)? = nil) -> ErkanntesMeeting? {
        let aktiveNutzer = nutzer ?? CoreAudioAbfrage.mikroNutzer()
        let abfrage = tabAbfrage ?? tabAdressen
        for n in aktiveNutzer {
            guard let treffer = meetingApps.first(where: { n.bundleID.hasPrefix($0.prefix) }) else { continue }
            if treffer.name != "Browser" {
                return ErkanntesMeeting(app: treffer.name, bundleID: n.bundleID, browserName: nil, meetingHost: nil)
            }
            guard let browser = treffer.browser else { continue }
            if case .urls(let urls) = abfrage(browser), let seite = meetingInURLs(urls) {
                return ErkanntesMeeting(app: seite.name, bundleID: n.bundleID, browserName: browser, meetingHost: seite.host)
            }
        }
        return nil
    }

    /// Rueckwaertskompatible Kurzform fuer Diagnose.
    static func aktuelleMeetingApp() -> String? {
        aktuellesMeeting()?.app
    }

    /// Prueft, ob ein zuvor erkanntes Meeting noch laeuft, obwohl das Mikrofon stummgeschaltet ist.
    static func istMeetingNochAktiv(_ meeting: ErkanntesMeeting) -> Bool {
        if meeting.bundleID.hasPrefix("us.zoom.xos") {
            return MeetingFensterPruefung.zoomMeetingAktiv()
        }
        if meeting.bundleID.hasPrefix("com.microsoft.teams") {
            return MeetingFensterPruefung.teamsMeetingAktiv()
        }
        if let browser = meeting.browserName, let host = meeting.meetingHost {
            // Bei Browser-Meetings: erst pruefen, ob ein aktiver Call-Knopf ueber AX sichtbar ist.
            if let axAktiv = MeetingFensterPruefung.browserCallAktiv(bundleID: meeting.bundleID) {
                return axAktiv
            }
            // Ohne AX: solange der Meeting-Tab offen ist, nicht wegen kurzem Mute sofort abbrechen;
            // wenn der Tab geschlossen wurde, sofort als beendet melden.
            if case .urls(let urls) = tabAdressen(browser) {
                return urls.contains { meetingFuerURL($0)?.host == host }
            }
            return false
        }
        return false
    }

    /// Merkt sich das laufende Meeting als abgelehnt ("Nicht aufnehmen"), damit es nicht sofort wieder startet.
    func aktuellesMeetingIgnorieren() {
        queue.async {
            self.ignoriertesMeeting = self.aktivesMeeting
            self.ignoriertZuletztAktiv = Date()
            self.aktivesMeeting = nil
        }
    }

    /// Setzt den Zustand nach manuellem Stopp zurueck.
    func aufnahmeWurdeManuellBeendet() {
        queue.async {
            self.ignoriertesMeeting = self.aktivesMeeting
            self.ignoriertZuletztAktiv = Date()
            self.aktivesMeeting = nil
        }
    }

    func starten() {
        stoppen()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 3)
        t.setEventHandler { [weak self] in self?.pruefen() }
        t.resume()
        timer = t
    }

    func stoppen() { timer?.cancel(); timer = nil }

    private func pruefen() {
        let erkannt = Self.aktuellesMeeting()

        // Ignoriertes Meeting erst wieder freigeben, wenn es wirklich vorbei ist (15 s kein Signal mehr).
        if let ignoriert = ignoriertesMeeting {
            let nochDa = (erkannt?.app == ignoriert.app) || Self.istMeetingNochAktiv(ignoriert)
            if nochDa {
                ignoriertZuletztAktiv = Date()
                if erkannt?.app == ignoriert.app { return }
            } else if Date().timeIntervalSince(ignoriertZuletztAktiv) > 15 {
                ignoriertesMeeting = nil
            }
        }

        if let erkannt {
            zuletztGesehen = Date()
            if aktivesMeeting == nil {
                aktivesMeeting = erkannt
                DispatchQueue.main.async { self.beiStart?(erkannt) }
            }
            return
        }

        if let laufend = aktivesMeeting {
            // Stummschalten darf die Aufnahme nicht beenden: pruefen, ob das Meeting-Fenster noch offen ist.
            if Self.istMeetingNochAktiv(laufend) {
                zuletztGesehen = Date()
                return
            }
            if Date().timeIntervalSince(zuletztGesehen) >= Einstellungen.shared.endeNachSekunden {
                aktivesMeeting = nil
                DispatchQueue.main.async { self.beiEnde?() }
            }
        }
    }
}
