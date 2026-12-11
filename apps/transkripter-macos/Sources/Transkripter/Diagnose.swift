import AVFoundation
import EventKit
import Foundation
import Speech

/// Pruefbefehle ohne Oberflaeche:
///   Transkripter --diagnose                       Umgebung pruefen
///   Transkripter --transkribiere <Datei> [de-DE]  Datei mit Apple Speech transkribieren
enum Diagnose {
    static func laufen(_ args: [String]) async -> Int32 {
        if args.first == "--transkribiere", args.count >= 2 {
            do {
                let segmente = try await AppleSpeech.datei(
                    URL(fileURLWithPath: args[1]), sprache: args.count > 2 ? args[2] : "de-DE", sprecher: "Datei")
                for s in segmente { print(String(format: "[%05.1f] %@", s.start, s.text)) }
                return 0
            } catch { print("Fehler: \(error.localizedDescription)"); return 1 }
        }
        // Ganzen Ablauf mit vorhandenen Dateien pruefen: --testlauf <mikrofon> <systemton> [live]
        if args.first == "--testlauf", args.count >= 3 {
            do {
                let s = try Sitzung(app: "Test", sprache: args.contains("en") ? "en-US" : "de-DE")
                try FileManager.default.copyItem(at: URL(fileURLWithPath: args[1]), to: s.mikroDatei)
                try FileManager.default.copyItem(at: URL(fileURLWithPath: args[2]), to: s.systemDatei)
                if args.contains("live") {
                    for (datei, sprecher) in [(s.mikroDatei, "Ich"), (s.systemDatei, "Gegenueber")] {
                        let file = try AVAudioFile(forReading: datei)
                        let live = AppleSpeechLive(sprecher: sprecher)
                        live.beiFertig = { seg in
                            s.segmentAnhaengen(seg)
                            print(String(format: "LIVE [%05.1f] %@: %@", seg.start, seg.sprecher, seg.text))
                        }
                        live.beiFehler = { print("LIVE-FEHLER \(sprecher): \($0)") }
                        try await live.starten(sprache: s.meta.sprache, quellFormat: file.processingFormat)
                        while file.framePosition < file.length,
                              let puffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) {
                            try file.read(into: puffer)
                            live.anhaengen(puffer)
                        }
                        await live.beenden()
                    }
                }
                await MeetingContext.einordnen(s)
                await Pipeline.nachAufnahme(s) { print("Status: \($0)") }
                print("Sitzung: \(s.ordner.path)")
                return 0
            } catch { print("Fehler: \(error.localizedDescription)"); return 1 }
        }
        // Prueft Einordnung (Aufgabe 5) mit passendem Bewerbungstermin und unpassendem Termin, ohne echte Sitzungen anzulegen.
        if args.first == "--einordnung-test" {
            let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("transkripter-einordnung-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tempRoot) }
            try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

            func tempSitzung(_ name: String, app: String) -> Sitzung? {
                let o = tempRoot.appendingPathComponent(name, isDirectory: true)
                try? FileManager.default.createDirectory(at: o, withIntermediateDirectories: true)
                let m = SitzungsMeta(id: name, start: Date(), app: app, sprache: "de-DE")
                let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
                if let d = try? enc.encode(m) { try? d.write(to: o.appendingPathComponent("meta.json")) }
                return Sitzung(ordner: o)
            }

            var fehler = 0
            if let s1 = tempSitzung("test-passend", app: "Teams") {
                let termin = MeetingContext.Termin(
                    titel: "Zweitgespraech Manager KI-Plattform - govdigital eG",
                    teilnehmer: ["Max Muster", "Philipp Beispiel"],
                    notiz: "Zweitgespraech fuer die Stelle Manager KI-Plattform bei govdigital eG ueber Microsoft Teams.",
                    ort: "https://teams.microsoft.com/l/meetup-join/123"
                )
                await MeetingContext.einordnen(s1, terminUeberschreiben: termin)
                let m = s1.metaSnapshot()
                let ok = m.art == "bewerbung" && m.dossier == "govdigital eG - Manager KI-Plattform"
                print("[\(ok ? "OK" : "FEHLER")] Passender Termin -> art=\(m.art), firma=\(m.firma), dossier=\(m.dossier)")
                if !ok { fehler += 1 }
            }
            if let s2 = tempSitzung("test-unpassend", app: "Zoom") {
                let termin = MeetingContext.Termin(
                    titel: "Quartalsbesprechung Buchhaltung & Steuerberater",
                    teilnehmer: ["Thomas Mueller"],
                    notiz: "Belege Q4 und Umsatzsteuervoranmeldung besprechen.",
                    ort: "Zoom"
                )
                await MeetingContext.einordnen(s2, terminUeberschreiben: termin)
                let m = s2.metaSnapshot()
                let ok = m.art != "bewerbung" && m.dossier.isEmpty
                print("[\(ok ? "OK" : "FEHLER")] Unpassender Termin -> art=\(m.art), firma=\(m.firma), dossier='\(m.dossier)'")
                if !ok { fehler += 1 }
            }
            print("Suchbegriffe-Test:", MeetingContext.suchbegriffeAus(termin: MeetingContext.Termin(
                titel: "Interview mit Steffen Ulshoefer (prelytics)", teilnehmer: ["steffen@prelytics.de"], notiz: "", ort: ""
            )))
            print("Ergebnis Einordnung: \(fehler == 0 ? "alle Tests bestanden" : "\(fehler) Fehler")")
            return fehler == 0 ? 0 : 1
        }
        // Prueft Mikrofon + Apple Voice Processing AEC + Pause/Fortsetzen an einer temporaeren Datei.
        if args.first == "--audio-test" {
            let tempCAF = FileManager.default.temporaryDirectory.appendingPathComponent("transkripter-audiotest-\(UUID().uuidString).caf")
            defer { try? FileManager.default.removeItem(at: tempCAF) }
            do {
                let rec = MikroRecorder()
                try rec.starten(ziel: tempCAF, echoUnterdrueckung: true)
                let vpAktiv = rec.voiceProcessingAktiv
                let rate = rec.format?.sampleRate ?? 0
                try await Task.sleep(for: .milliseconds(1200))
                rec.pausiert = true
                try await Task.sleep(for: .milliseconds(1200))
                rec.pausiert = false
                try await Task.sleep(for: .milliseconds(1200))
                rec.stoppen()
                let f = try AVAudioFile(forReading: tempCAF)
                let dauer = Double(f.length) / f.processingFormat.sampleRate
                let pauseOK = dauer >= 1.5 && dauer <= 3.1
                print(String(format: "Voice Processing (AEC): %@ | SampleRate: %.0f Hz | Aufnahmedauer: %.2f s (erwartet ~2.4 s wegen 1.2 s Pause) -> %@",
                             vpAktiv ? "aktiv" : "Rueckfall", rate, dauer, pauseOK ? "OK" : "FEHLER"))
                return pauseOK ? 0 : 1
            } catch {
                print("Fehler Audio-Test: \(error.localizedDescription)")
                return 1
            }
        }
        // Prueft EchoFilter (Aufgabe 7) fuer Lautsprecher-Uebersprechen ohne Kopfhoerer.
        if args.first == "--echo-test" {
            let eingabe = [
                Segment(sprecher: "Gegenueber", start: 10.0, ende: 14.0, text: "Vielen Dank fuer Ihre Zeit, wir sprechen heute ueber die KI Plattform."),
                Segment(sprecher: "Ich", start: 10.4, ende: 14.2, text: "Vielen Dank fuer Ihre Zeit wir sprechen heute ueber die KI Plattform"),
                Segment(sprecher: "Ich", start: 15.0, ende: 16.0, text: "Ja"),
                Segment(sprecher: "Ich", start: 18.0, ende: 22.0, text: "Ich habe fuenf Jahre beim DLR in der Forschungsfoerderung gearbeitet."),
            ]
            let gefiltert = EchoFilter.bereinigeDoppelte(eingabe)
            let ok = gefiltert.count == 3
                && !gefiltert.contains(where: { $0.sprecher == "Ich" && $0.start == 10.4 })
                && gefiltert.contains(where: { $0.sprecher == "Ich" && $0.text == "Ja" })
                && gefiltert.contains(where: { $0.sprecher == "Ich" && $0.text.contains("DLR") })
            print("[\(ok ? "OK" : "FEHLER")] EchoFilter: \(eingabe.count) -> \(gefiltert.count) Segmente")
            return ok ? 0 : 1
        }
        // Prueft AudioTeiler (Aufteilung an Sprechpausen + Zeitstempel-Versatz) an einer echten Datei.
        if args.first == "--teiler-test", args.count >= 2 {
            let url = URL(fileURLWithPath: args[1])
            let maxBytes = args.count > 2 ? (Int(args[2]) ?? 1_500_000) : 1_500_000
            do {
                let startZeit = Date()
                let teile = try AudioTeiler.teilenFallsNoetig(url, maxBytes: maxBytes)
                defer { AudioTeiler.aufraeumen(teile) }
                let dauer = Date().timeIntervalSince(startZeit)
                print(String(format: "AudioTeiler: %d Teile in %.2f s (Grenze %d Bytes)", teile.count, dauer, maxBytes))
                var vorherEnde = 0.0
                for (i, teil) in teile.enumerated() {
                    let g = (try? FileManager.default.attributesOfItem(atPath: teil.url.path)[.size] as? Int) ?? 0
                    let f = try AVAudioFile(forReading: teil.url)
                    let realDauer = Double(f.length) / f.processingFormat.sampleRate
                    let luecke = abs(teil.startSekunden - vorherEnde)
                    print(String(format: "  Teil %d: start=%.1fs dauer=%.1fs (real=%.1fs) groesse=%d Bytes (<=Limit: %@)",
                                 i + 1, teil.startSekunden, teil.dauerSekunden, realDauer, g, g <= maxBytes ? "ja" : "nein"))
                    if luecke > 0.25 {
                        print("  FEHLER: Zeitluecke \(luecke)s vor Teil \(i + 1)")
                        return 1
                    }
                    vorherEnde = teil.startSekunden + teil.dauerSekunden
                }
                // Zeitstempel-Zusammensetzen mit Apple Speech auf den ersten 2 Teilen gegenpruefen
                if args.contains("transkribiere"), teile.count >= 2 {
                    let s0 = try await AppleSpeech.datei(teile[0].url, sprache: "de-DE", sprecher: "Ich")
                    let s1 = try await AppleSpeech.datei(teile[1].url, sprache: "de-DE", sprecher: "Ich")
                        .map { Segment(sprecher: $0.sprecher, start: $0.start + teile[1].startSekunden,
                                       ende: $0.ende + teile[1].startSekunden, text: $0.text) }
                    print("  Stichprobe Teil 1 letztes Segment: [\(String(format: "%.1f", s0.last?.start ?? 0))s] \(s0.last?.text.prefix(60) ?? "")")
                    print("  Stichprobe Teil 2 erstes Segment:  [\(String(format: "%.1f", s1.first?.start ?? 0))s] \(s1.first?.text.prefix(60) ?? "")")
                }
                return 0
            } catch {
                print("Fehler AudioTeiler: \(error.localizedDescription)")
                return 1
            }
        }
        // Benchmark fuer lokales WhisperKit-Modell: --benchmark-lokal <datei> <modell> [de-DE]
        if args.first == "--benchmark-lokal", args.count >= 3 {
            let datei = URL(fileURLWithPath: args[1])
            let modell = args[2]
            let sprache = args.count > 3 ? args[3] : "de-DE"
            do {
                let t0 = Date()
                let t = LokalerTranscriber(modellKennung: modell)
                let segs = try await t.transkribiere(datei, sprache: sprache, sprecher: "Benchmark")
                let dauer = Date().timeIntervalSince(t0)
                print(String(format: "Modell: %@ | Dauer: %.2f s | Segmente: %d", modell, dauer, segs.count))
                for s in segs.prefix(12) {
                    print(String(format: "[%05.1f-%05.1f] %@", s.start, s.ende, s.text))
                }
                return 0
            } catch {
                print("Fehler Benchmark \(modell): \(error.localizedDescription)")
                return 1
            }
        }
        // Prueft Meeting-Erkennungsregeln (URLs, Fehlstart-Schutz, Browser-Abfrage).
        if args.first == "--erkennung-test" {
            var fehler = 0
            func pruefe(_ name: String, _ bedingung: Bool) {
                print("[\(bedingung ? "OK" : "FEHLER")] \(name)")
                if !bedingung { fehler += 1 }
            }
            let chromeNutzer = [MikroNutzer(pid: 999, bundleID: "com.google.Chrome")]
            let zoomNutzer = [MikroNutzer(pid: 998, bundleID: "us.zoom.xos")]
            let teamsNutzer = [MikroNutzer(pid: 997, bundleID: "com.microsoft.teams2")]
            let diktatNutzer = [MikroNutzer(pid: 996, bundleID: "com.apple.TextEdit")]

            // Positive Faelle
            pruefe("Zoom nativ erkannt", MeetingDetector.aktuellesMeeting(nutzer: zoomNutzer)?.app == "Zoom")
            pruefe("Teams nativ erkannt", MeetingDetector.aktuellesMeeting(nutzer: teamsNutzer)?.app == "Teams")
            pruefe("Google Meet Tab erkannt", MeetingDetector.aktuellesMeeting(nutzer: chromeNutzer) { _ in
                .urls(["https://docs.google.com/document/d/1", "https://meet.google.com/abc-defg-hij"])
            }?.app == "Google Meet")
            pruefe("Teams im Browser erkannt", MeetingDetector.aktuellesMeeting(nutzer: chromeNutzer) { _ in
                .urls(["https://teams.microsoft.com/v2/"])
            }?.app == "Teams im Browser")
            pruefe("Teams Live im Browser erkannt", MeetingDetector.aktuellesMeeting(nutzer: chromeNutzer) { _ in
                .urls(["https://teams.live.com/meet/123456"])
            }?.app == "Teams im Browser")
            pruefe("Zoom im Browser erkannt", MeetingDetector.aktuellesMeeting(nutzer: chromeNutzer) { _ in
                .urls(["https://app.zoom.us/wc/12345/join"])
            }?.app == "Zoom im Browser")

            // Fehlstart-Schutz (Diktat / Sprachnachricht / Startseite / fehlende Freigabe)
            pruefe("Kein Fehlstart bei Diktat in anderer App", MeetingDetector.aktuellesMeeting(nutzer: diktatNutzer) == nil)
            pruefe("Kein Fehlstart bei WhatsApp/ChatGPT im Browser", MeetingDetector.aktuellesMeeting(nutzer: chromeNutzer) { _ in
                .urls(["https://web.whatsapp.com/", "https://chatgpt.com/"])
            } == nil)
            pruefe("Kein Fehlstart auf meet.google.com Startseite", MeetingDetector.aktuellesMeeting(nutzer: chromeNutzer) { _ in
                .urls(["https://meet.google.com/", "https://meet.google.com/landing"])
            } == nil)
            pruefe("Kein Fehlstart ohne Automation-Freigabe", MeetingDetector.aktuellesMeeting(nutzer: chromeNutzer) { _ in
                .keineFreigabe
            } == nil)

            print("Ergebnis: \(fehler == 0 ? "alle Tests bestanden" : "\(fehler) Fehler")")
            return fehler == 0 ? 0 : 1
        }
        // Offene Sitzungen nach Absturz nachholen (zum Pruefen von Aufgabe 2).
        if args.first == "--nachholen" {
            await Aufnahme.shared.offeneSitzungenNachholenAsync()
            print("Nachholen abgeschlossen.")
            return 0
        }
        // Echte Aufnahme fuer N Sekunden (ueber "open -a Transkripter --args --probeaufnahme 20" starten).
        if args.first == "--probeaufnahme" {
            let sekunden = args.count > 1 ? Double(args[1]) ?? 20 : 20
            await MainActor.run { Aufnahme.shared.starten(app: "Probe") }
            try? await Task.sleep(for: .seconds(sekunden))
            await MainActor.run { Aufnahme.shared.stoppen() }
            for _ in 0..<600 {
                try? await Task.sleep(for: .seconds(1))
                if await MainActor.run(body: { Aufnahme.shared.status.hasPrefix("Bereit") || Aufnahme.shared.status.hasPrefix("Fehler") }) { break }
            }
            return 0
        }
        print("Mikrofon in Benutzung durch:")
        let nutzer = CoreAudioAbfrage.mikroNutzer()
        if nutzer.isEmpty { print("  niemand") }
        for n in nutzer { print("  pid \(n.pid)  \(n.bundleID)") }
        print("Erkannte Meeting-App: \(MeetingDetector.aktuelleMeetingApp() ?? "keine")")
        print("Bedienungshilfen (AX fuer Zoom/Teams-Fenster): \(MeetingFensterPruefung.bedienungshilfenErlaubt ? "erlaubt" : "fehlt (Rueckfall auf Fensterliste)")")
        print("Zoom-Meeting-Fenster aktiv: \(MeetingFensterPruefung.zoomMeetingAktiv())")
        print("Teams-Meeting-Fenster aktiv: \(MeetingFensterPruefung.teamsMeetingAktiv())")
        print("Apple Speech verfuegbar: \(SpeechTranscriber.isAvailable)")
        let installiert = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }.sorted()
        print("Apple Speech installierte Sprachen: \(installiert.joined(separator: ", "))")
        print("Kalender-Freigabe: \(EKEventStore.authorizationStatus(for: .event).rawValue) (0 = noch nicht gefragt, 2 = abgelehnt, 3 = voll)")
        print("Gmail-Anbindung: \(MeetingContext.gmailStatus())")
        print("Autostart (SMAppService): \(Autostart.statusText)")
        let e = Einstellungen.shared
        print("Claude Code: \(FileManager.default.isExecutableFile(atPath: e.claudePfad) ? "gefunden" : "FEHLT") \(e.claudePfad)")
        print("Vault: \(FileManager.default.fileExists(atPath: e.vaultPfad) ? "gefunden" : "FEHLT")")
        print("Dossiers im Vault: \(MeetingContext.dossiers().count)")
        print("Sitzungsordner: \(Einstellungen.sitzungsOrdner.path)")
        print("Modellordner: \(Einstellungen.modellOrdner.path)")
        let installierteModelle = LokalesModellInfo.auswahl.filter { ModellVerwalter.lokalerOrdner(fuer: $0.id) != nil }.map(\.id)
        print("Installierte lokale Modelle: \(installierteModelle.isEmpty ? "keine" : installierteModelle.joined(separator: ", "))")
        return 0
    }
}
