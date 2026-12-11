import AVFoundation
import Foundation

/// Ein Stueck Transkript eines Sprechers.
struct Segment: Codable {
    var sprecher: String   // "Ich" (Mikrofon) oder "Gegenueber" (Systemton)
    var start: Double      // Sekunden ab Aufnahmebeginn
    var ende: Double
    var text: String
}

/// Was die App ueber das Meeting weiss. Liegt als meta.json im Sitzungsordner.
struct SitzungsMeta: Codable {
    var id: String
    var start: Date
    var ende: Date?
    var app: String                    // Zoom, Teams, Browser, Manuell
    var sprache: String
    var titel: String = "Meeting"
    var art: String = "unbekannt"      // bewerbung, kunde, intern, sonstig, unbekannt
    var firma: String = ""
    var dossier: String = ""           // Ordnername unter 01_Bewerbungen, wenn Bewerbungsgespraech
    var teilnehmer: [String] = []
    var thema: String = ""
    var kalenderTitel: String = ""
    var kalenderNotiz: String = ""
    var vaultStatus: String = "offen"  // offen, uebergeben, nicht noetig
}

/// Ein Sitzungsordner auf der Platte.
final class Sitzung {
    var meta: SitzungsMeta
    let ordner: URL
    var segmente: [Segment] = []
    private let schloss = NSLock()

    var mikroDatei: URL { ordner.appendingPathComponent("mikrofon.m4a") }
    var systemDatei: URL { ordner.appendingPathComponent("systemton.m4a") }
    /// Rohdateien waehrend der Aufnahme (CAF bleibt auch nach einem Absturz lesbar).
    var mikroRoh: URL { ordner.appendingPathComponent("mikrofon.caf") }
    var systemRoh: URL { ordner.appendingPathComponent("systemton.caf") }
    var transkriptDatei: URL { ordner.appendingPathComponent("Transkript.md") }
    var zusammenfassungDatei: URL { ordner.appendingPathComponent("Zusammenfassung.md") }

    init(app: String, sprache: String) throws {
        let jetzt = Date()
        let (id, zielOrdner) = Self.freierOrdner(datum: jetzt, app: app)
        ordner = zielOrdner
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        meta = SitzungsMeta(id: id, start: jetzt, app: app, sprache: sprache)
        metaSpeichern()
    }

    /// Erzeugt einen eindeutigen Ordnernamen, ohne bestehende Sitzungen zu ueberschreiben.
    private static func freierOrdner(datum: Date, app: String) -> (String, URL) {
        let fm = FileManager.default
        let fMin = DateFormatter()
        fMin.dateFormat = "yyyy-MM-dd HH-mm"
        let bereinigt = app.replacingOccurrences(of: "/", with: "-")
        let basisID = fMin.string(from: datum) + " " + bereinigt
        let basisURL = Einstellungen.sitzungsOrdner.appendingPathComponent(basisID, isDirectory: true)
        if !fm.fileExists(atPath: basisURL.path) { return (basisID, basisURL) }

        let fSek = DateFormatter()
        fSek.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let sekID = fSek.string(from: datum) + " " + bereinigt
        let sekURL = Einstellungen.sitzungsOrdner.appendingPathComponent(sekID, isDirectory: true)
        if !fm.fileExists(atPath: sekURL.path) { return (sekID, sekURL) }

        var nr = 2
        while true {
            let id = "\(sekID) (\(nr))"
            let url = Einstellungen.sitzungsOrdner.appendingPathComponent(id, isDirectory: true)
            if !fm.fileExists(atPath: url.path) { return (id, url) }
            nr += 1
        }
    }

    /// Vorhandenen Sitzungsordner laden (fuer Wiederaufnahme nach Absturz und Sitzungsfenster).
    init?(ordner: URL) {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: ordner.appendingPathComponent("meta.json")),
              let m = try? d.decode(SitzungsMeta.self, from: data) else { return nil }
        self.ordner = ordner
        meta = m
        if let s = try? Data(contentsOf: ordner.appendingPathComponent("segmente.json")),
           let liste = try? JSONDecoder().decode([Segment].self, from: s) { segmente = liste }
    }

    /// Wandelt die CAF-Rohdateien in m4a um. Die CAF-Datei wird erst entfernt, wenn die m4a-Datei lesbar ist.
    /// Leere 0-Frame-Rohdateien werden protokolliert und nicht als Absturz gewertet.
    func rohdateienUmwandeln() {
        for (roh, ziel) in [(mikroRoh, mikroDatei), (systemRoh, systemDatei)]
        where FileManager.default.fileExists(atPath: roh.path) {
            if let audio = try? AVAudioFile(forReading: roh), audio.length == 0 {
                Pipeline.protokoll(self, "Keine Audiodaten auf Kanal \(roh.lastPathComponent)")
                continue
            }
            let rate = (try? AVAudioFile(forReading: roh))?.processingFormat.sampleRate ?? 48000
            let bitrate = rate <= 24000 ? "32000" : "64000"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
            p.arguments = ["-f", "m4af", "-d", "aac", "-b", bitrate, roh.path, ziel.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                let p2 = Process()
                p2.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
                p2.arguments = ["-f", "m4af", "-d", "aac", roh.path, ziel.path]
                p2.standardOutput = FileHandle.nullDevice
                p2.standardError = FileHandle.nullDevice
                try? p2.run()
                p2.waitUntilExit()
            }
            let groesse = (try? FileManager.default.attributesOfItem(atPath: ziel.path)[.size] as? Int) ?? 0
            if groesse > 1000 {
                try? FileManager.default.removeItem(at: roh)
            } else {
                Pipeline.protokoll(self, "Umwandlung nach m4a fehlgeschlagen, CAF bleibt liegen: \(roh.lastPathComponent)")
            }
        }
    }

    /// Prueft, ob diese Sitzung nach einem Absturz noch nicht fertig verarbeitet wurde.
    var hatOffeneRohdaten: Bool {
        let fm = FileManager.default
        let m = metaSnapshot()
        if m.art == "abgebrochen" { return false }
        if m.ende != nil && fm.fileExists(atPath: transkriptDatei.path) {
            return false
        }
        return [mikroRoh, systemRoh].contains { url in
            guard fm.fileExists(atPath: url.path) else { return false }
            if let f = try? AVAudioFile(forReading: url) { return f.length > 0 }
            return ((try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) > 8192
        }
    }

    func segmentAnhaengen(_ s: Segment) {
        guard s.text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        schloss.lock(); segmente.append(s); schloss.unlock()
    }

    /// Aendert Metadaten unter Sperre und schreibt meta.json atomar, damit parallele Aufgaben sich nicht ueberschreiben.
    func metaAktualisieren(_ aenderung: (inout SitzungsMeta) -> Void) {
        schloss.lock()
        aenderung(&meta)
        let kopie = meta
        schloss.unlock()
        metaDatenSchreiben(kopie)
    }

    func metaSnapshot() -> SitzungsMeta {
        schloss.lock()
        let kopie = meta
        schloss.unlock()
        return kopie
    }

    func metaSpeichern() {
        metaDatenSchreiben(metaSnapshot())
    }

    private func metaDatenSchreiben(_ kopie: SitzungsMeta) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        if let data = try? e.encode(kopie) {
            try? data.write(to: ordner.appendingPathComponent("meta.json"), options: .atomic)
        }
    }

    /// Schreibt Transkript.md (nach Startzeit sortiert, optional echo-bereinigt) und segmente.json.
    func transkriptSpeichern() {
        schloss.lock()
        let roh = segmente.sorted { $0.start < $1.start }
        let kopie = meta
        schloss.unlock()
        let sortiert = EchoFilter.bereinigeDoppelte(roh)
        var md = "# \(kopie.titel)\n\n"
        md += "- Start: \(ISO8601DateFormatter().string(from: kopie.start))\n- App: \(kopie.app)\n- Sprache: \(kopie.sprache)\n"
        if !kopie.teilnehmer.isEmpty { md += "- Teilnehmer: \(kopie.teilnehmer.joined(separator: ", "))\n" }
        md += "\n"
        for s in sortiert {
            let m = Int(s.start) / 60, sek = Int(s.start) % 60
            md += String(format: "**[%02d:%02d] %@:** %@\n\n", m, sek, s.sprecher, s.text)
        }
        try? md.write(to: transkriptDatei, atomically: true, encoding: .utf8)
        if let data = try? JSONEncoder().encode(sortiert) {
            try? data.write(to: ordner.appendingPathComponent("segmente.json"), options: .atomic)
        }
    }

    var transkriptText: String { (try? String(contentsOf: transkriptDatei, encoding: .utf8)) ?? "" }

    /// Alle vorhandenen Sitzungen auf der Platte, neueste zuerst.
    static func alleSitzungen() -> [Sitzung] {
        let ordner = (try? FileManager.default.contentsOfDirectory(
            at: Einstellungen.sitzungsOrdner, includingPropertiesForKeys: nil)) ?? []
        return ordner.compactMap { Sitzung(ordner: $0) }.sorted { $0.meta.start > $1.meta.start }
    }
}
