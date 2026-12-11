import AVFoundation
import Foundation

/// Steuert eine Aufnahme von Start bis Nachbearbeitung und haelt den Zustand fuer die Oberflaeche.
final class Aufnahme: ObservableObject {
    static let shared = Aufnahme()

    @Published var status = "Bereit"
    @Published var laeuft = false
    @Published var pausiert = false
    @Published var zeilen: [String] = []          // fertiger Live-Text
    @Published var vorlaeufigIch = ""
    @Published var vorlaeufigGegenueber = ""

    private var sitzung: Sitzung?
    private let mikro = MikroRecorder()
    private let system = SystemtonRecorder()
    private var liveIch: AppleSpeechLive?
    private var liveGegenueber: AppleSpeechLive?
    private var startTask: Task<Void, Never>?
    private var einordnungTask: Task<Void, Never>?
    private var stoppAngefordert = false
    private var letzteGegenueber: [Segment] = []
    private let echoSchloss = NSLock()

    private func haupt(_ block: @escaping () -> Void) { DispatchQueue.main.async(execute: block) }

    func starten(app: String) {
        guard !laeuft else { return }
        laeuft = true
        pausiert = false
        stoppAngefordert = false
        zeilen = []; vorlaeufigIch = ""; vorlaeufigGegenueber = ""
        echoSchloss.lock(); letzteGegenueber = []; echoSchloss.unlock()
        status = "Starte Aufnahme (\(app))"
        startTask = Task {
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    throw AufnahmeFehler.format("Mikrofon-Freigabe fehlt (Systemeinstellungen, Datenschutz)")
                }
                if self.stoppAngefordert { return }
                let s = try Sitzung(app: app, sprache: Einstellungen.shared.sprache)
                sitzung = s
                let echoAn = Einstellungen.shared.echoUnterdrueckung
                try mikro.starten(ziel: s.mikroRoh, echoUnterdrueckung: echoAn)
                if echoAn && !mikro.voiceProcessingAktiv {
                    Pipeline.protokoll(s, "Hinweis: Apple Voice Processing fuer dieses Mikrofon nicht verfuegbar, nutze Echo-Segmentfilter")
                }
                haupt { if self.laeuft { self.status = "Aufnahme laeuft (\(app))" } }

                // Einordnung sofort parallel starten, unabhaengig von Systemton-Tap und Live-Start.
                self.einordnungTask = Task { [weak self] in
                    await MeetingContext.einordnen(s)
                    let titel = s.metaSnapshot().titel
                    self?.haupt {
                        guard let self, self.laeuft else { return }
                        self.status = self.pausiert ? "Pausiert: \(titel)" : "Aufnahme laeuft: \(titel)"
                    }
                }

                // Systemton asynchron starten, damit eine offene macOS-Freigabe weder Mikrofon noch Einordnung blockiert.
                let liveAktiv = Einstellungen.shared.liveAnbieter == .appleSpeech
                system.startenAsynchron(ziel: s.systemRoh) { [weak self] ergebnis in
                    guard let self else { return }
                    switch ergebnis {
                    case .failure(let error):
                        Pipeline.protokoll(s, "Systemton: \(error.localizedDescription)")
                    case .success(let format):
                        guard liveAktiv, !self.stoppAngefordert else { return }
                        Task { [weak self] in
                            guard let self, !self.stoppAngefordert, self.sitzung === s else { return }
                            let geg = await self.liveStarten("Gegenueber", sitzung: s, format: format) { [weak self] p in
                                self?.system.beiPuffer = p
                            }
                            if self.stoppAngefordert {
                                self.system.beiPuffer = nil
                                await geg?.beenden()
                            } else {
                                self.liveGegenueber = geg
                            }
                        }
                    }
                }

                if liveAktiv, !self.stoppAngefordert {
                    let ich = await liveStarten("Ich", sitzung: s, format: mikro.format) { [weak self] p in
                        self?.mikro.beiPuffer = p
                    }
                    if self.stoppAngefordert {
                        self.mikro.beiPuffer = nil
                        await ich?.beenden()
                        return
                    }
                    liveIch = ich
                }
            } catch {
                mikro.stoppen(); system.stoppen()
                sitzung = nil
                haupt { self.laeuft = false; self.status = "Fehler: \(error.localizedDescription)" }
            }
        }
    }

    private func liveStarten(_ sprecher: String, sitzung s: Sitzung, format: AVAudioFormat?,
                             anschliessen: (@escaping (AVAudioPCMBuffer) -> Void) -> Void) async -> AppleSpeechLive? {
        guard let format else { return nil }
        let live = AppleSpeechLive(sprecher: sprecher)
        live.beiFertig = { [weak self] segment in
            guard let self else { return }
            if sprecher == "Gegenueber" {
                self.echoSchloss.lock()
                self.letzteGegenueber.append(segment)
                if self.letzteGegenueber.count > 25 { self.letzteGegenueber.removeFirst() }
                self.echoSchloss.unlock()
            } else if Einstellungen.shared.echoUnterdrueckung {
                self.echoSchloss.lock()
                let vergleich = self.letzteGegenueber
                self.echoSchloss.unlock()
                if EchoFilter.istEcho(ichSegment: segment, gegenueberSegmente: vergleich) {
                    self.haupt { self.vorlaeufigIch = "" }
                    return
                }
            }
            s.segmentAnhaengen(segment)
            self.haupt {
                self.zeilen.append("\(segment.sprecher): \(segment.text)")
                if sprecher == "Ich" { self.vorlaeufigIch = "" } else { self.vorlaeufigGegenueber = "" }
            }
        }
        live.beiVorlaeufig = { [weak self] text in
            self?.haupt { if sprecher == "Ich" { self?.vorlaeufigIch = text } else { self?.vorlaeufigGegenueber = text } }
        }
        live.beiFehler = { text in Pipeline.protokoll(s, "Live \(sprecher): \(text)") }
        do {
            try await live.starten(sprache: s.metaSnapshot().sprache, quellFormat: format)
            anschliessen { [weak live] puffer in live?.anhaengen(puffer) }
            return live
        } catch {
            Pipeline.protokoll(s, "Live \(sprecher): \(error.localizedDescription)")
            return nil
        }
    }

    /// Beim App-Start: Sitzungen, die durch Absturz oder Beenden offen blieben, fertig bearbeiten.
    func offeneSitzungenNachholen() {
        Task {
            await offeneSitzungenNachholenAsync()
        }
    }

    func offeneSitzungenNachholenAsync() async {
        let ordner = (try? FileManager.default.contentsOfDirectory(
            at: Einstellungen.sitzungsOrdner, includingPropertiesForKeys: nil)) ?? []
        for o in ordner {
            guard let s = Sitzung(ordner: o), s.hatOffeneRohdaten else { continue }
            s.metaAktualisieren { m in
                if m.ende == nil { m.ende = Date() }
            }
            s.rohdateienUmwandeln()
            if s.metaSnapshot().art == "unbekannt" {
                self.haupt { self.status = "Ordne offene Sitzung ein" }
                await MeetingContext.einordnen(s)
            }
            await Pipeline.nachAufnahme(s, erzwingeDatei: true) { text in self.haupt { self.status = text } }
        }
    }

    func pausieren() {
        guard laeuft, !pausiert else { return }
        pausiert = true
        mikro.pausiert = true
        system.pausiert = true
        let titel = sitzung?.metaSnapshot().titel ?? "Aufnahme"
        status = "Pausiert: \(titel)"
    }

    func fortsetzen() {
        guard laeuft, pausiert else { return }
        pausiert = false
        mikro.pausiert = false
        system.pausiert = false
        let titel = sitzung?.metaSnapshot().titel ?? "Aufnahme"
        status = "Aufnahme laeuft: \(titel)"
    }

    func pauseUmschalten() {
        if pausiert { fortsetzen() } else { pausieren() }
    }

    /// Bricht eine automatisch gestartete Aufnahme ab ("Nicht aufnehmen"), ohne Pipeline/Zusammenfassung auszufuehren.
    /// Bestehende Dateien/Ordner werden dabei nicht geloescht (Regel: nichts loeschen).
    func abbrechen() {
        guard laeuft else { return }
        laeuft = false
        pausiert = false
        stoppAngefordert = true
        status = "Aufnahme abgebrochen"
        let laufenderStart = startTask
        startTask = nil
        einordnungTask?.cancel()
        einordnungTask = nil
        Task {
            await laufenderStart?.value
            mikro.beiPuffer = nil; system.beiPuffer = nil
            mikro.stoppen(); system.stoppen()
            let ich = liveIch, gegenueber = liveGegenueber
            liveIch = nil; liveGegenueber = nil
            let s = sitzung
            sitzung = nil
            await ich?.beenden()
            await gegenueber?.beenden()
            if let s {
                s.metaAktualisieren { m in
                    m.ende = Date()
                    m.art = "abgebrochen"
                    m.titel = "Abgebrochen (\(m.app))"
                    m.vaultStatus = "nicht noetig"
                }
            }
            haupt { self.status = "Bereit" }
        }
    }

    func stoppen() {
        guard laeuft else { return }
        laeuft = false
        pausiert = false
        stoppAngefordert = true
        status = "Beende Aufnahme"
        let laufenderStart = startTask
        startTask = nil
        Task {
            // Falls Stopp sehr frueh kam, erst warten bis der Start sauber abgebrochen/beendet ist.
            await laufenderStart?.value
            mikro.beiPuffer = nil; system.beiPuffer = nil
            mikro.stoppen(); system.stoppen()
            guard let s = sitzung else {
                haupt { self.status = "Bereit" }
                return
            }
            s.metaAktualisieren { $0.ende = Date() }
            let ich = liveIch, gegenueber = liveGegenueber
            let einordnung = einordnungTask
            liveIch = nil; liveGegenueber = nil; sitzung = nil; einordnungTask = nil
            await ich?.beenden()
            await gegenueber?.beenden()
            s.rohdateienUmwandeln()
            if let einordnung {
                haupt { self.status = "Ordne Meeting ein" }
                await einordnung.value
            }
            await Pipeline.nachAufnahme(s) { text in self.haupt { self.status = text } }
        }
    }
}
