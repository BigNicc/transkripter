import AVFoundation
import Speech

enum SpeechFehler: Error, LocalizedError {
    case text(String)
    var errorDescription: String? { if case .text(let t) = self { return t } else { return nil } }
}

/// Apple Speech (SpeechAnalyzer, macOS 26+). Laeuft im Systemdienst, kaum Last, eine Sprache je Sitzung.
/// Vorlage: Anarlog crates/transcribe-speechanalyzer/swift-lib/src/lib.swift.
enum AppleSpeech {
    static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults],
                          attributeOptions: [.audioTimeRange])
    }

    /// Laedt das Sprachmodell von Apple nach, falls es fehlt.
    static func modellSicherstellen(_ t: SpeechTranscriber) async throws {
        if let anfrage = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
            try await anfrage.downloadAndInstall()
        }
        guard await AssetInventory.status(forModules: [t]) == .installed else {
            throw SpeechFehler.text("Apple-Speech-Sprachmodell ist nicht installiert")
        }
    }

    static func locale(_ kennung: String) async throws -> Locale {
        guard let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: kennung)) else {
            throw SpeechFehler.text("Apple Speech unterstuetzt \(kennung) nicht")
        }
        return l
    }

    /// Fertige Audiodatei transkribieren.
    static func datei(_ url: URL, sprache: String, sprecher: String) async throws -> [Segment] {
        let l = try await locale(sprache)
        let t = transcriber(l)
        try await modellSicherstellen(t)
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [t])
        let sammler = Task<[Segment], Error> {
            var out: [Segment] = []
            for try await r in t.results where r.isFinal {
                let text = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    out.append(Segment(sprecher: sprecher, start: r.range.start.seconds,
                                       ende: (r.range.start + r.range.duration).seconds, text: text))
                }
            }
            return out
        }
        _ = try await analyzer.analyzeSequence(from: file)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await sammler.value
    }
}

/// Eine Live-Sitzung fuer einen Kanal. Puffer rein, vorlaeufiger und fertiger Text raus.
final class AppleSpeechLive {
    private let sprecher: String
    private var analyzer: SpeechAnalyzer?
    private var eingabe: AsyncStream<AnalyzerInput>.Continuation?
    private var konverter: AVAudioConverter?
    private var zielFormat: AVAudioFormat?
    private var sammler: Task<Void, Never>?
    var beiVorlaeufig: ((String) -> Void)?
    var beiFertig: ((Segment) -> Void)?
    var beiFehler: ((String) -> Void)?

    init(sprecher: String) { self.sprecher = sprecher }

    func starten(sprache: String, quellFormat: AVAudioFormat) async throws {
        let l = try await AppleSpeech.locale(sprache)
        let t = AppleSpeech.transcriber(l)
        try await AppleSpeech.modellSicherstellen(t)
        guard let ziel = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else {
            throw SpeechFehler.text("Kein passendes Audioformat fuer Apple Speech")
        }
        zielFormat = ziel
        konverter = AVAudioConverter(from: quellFormat, to: ziel)
        let a = SpeechAnalyzer(modules: [t])
        let (strom, fortsetzung) = AsyncStream<AnalyzerInput>.makeStream()
        let name = sprecher
        sammler = Task.detached { [weak self] in
            do {
                for try await r in t.results {
                    let text = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if r.isFinal {
                        guard !text.isEmpty else { continue }
                        self?.beiFertig?(Segment(sprecher: name, start: r.range.start.seconds,
                                                 ende: (r.range.start + r.range.duration).seconds, text: text))
                    } else {
                        self?.beiVorlaeufig?(text)
                    }
                }
            } catch {
                self?.beiFehler?(error.localizedDescription)
            }
        }
        try await a.start(inputSequence: strom)
        analyzer = a
        eingabe = fortsetzung
    }

    /// Vom Audio-Thread aufrufen. Wandelt sofort um, weil der Puffer danach ungueltig sein kann.
    func anhaengen(_ puffer: AVAudioPCMBuffer) {
        guard let eingabe, let konverter, let zielFormat else { return }
        let kapazitaet = AVAudioFrameCount(
            Double(puffer.frameLength) * zielFormat.sampleRate / puffer.format.sampleRate) + 4096
        guard let aus = AVAudioPCMBuffer(pcmFormat: zielFormat, frameCapacity: kapazitaet) else { return }
        var verbraucht = false
        var fehler: NSError?
        let status = konverter.convert(to: aus, error: &fehler) { _, zustand in
            if verbraucht { zustand.pointee = .noDataNow; return nil }
            verbraucht = true
            zustand.pointee = .haveData
            return puffer
        }
        guard fehler == nil, status != .error, aus.frameLength > 0 else { return }
        eingabe.yield(AnalyzerInput(buffer: aus))
    }

    /// Beendet die Sitzung und wartet, bis der letzte Text da ist.
    func beenden() async {
        eingabe?.finish()
        eingabe = nil
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await sammler?.value
        analyzer = nil
    }
}
