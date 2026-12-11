import Foundation
import WhisperKit

/// Beschreibt ein verfuegbares lokales Transkriptionsmodell von Hugging Face (Core ML / WhisperKit).
struct LokalesModellInfo: Identifiable, Hashable {
    let id: String          // Variantenname oder "repo:variante"
    let titel: String
    let groesseHinweis: String
    let beschreibung: String

    /// Kuratierte Auswahl fuer Deutsch und Englisch (unter 4 GB RAM auf MacBook Air M5 16 GB).
    /// Parakeet ist bewusst nicht enthalten.
    static let auswahl: [LokalesModellInfo] = [
        LokalesModellInfo(
            id: "openai_whisper-large-v3_turbo_954MB",
            titel: "Whisper Large v3 (954 MB, 32-Layer, gewaehlter Standard)",
            groesseHinweis: "~954 MB",
            beschreibung: "32-Layer-Decoder, hohe Genauigkeit (~143 s je 10 Min., ~325 MB RAM)."
        ),
        LokalesModellInfo(
            id: "openai_whisper-large-v3-v20240930_turbo",
            titel: "Whisper Large v3 Turbo (1,6 GB, FP16 unquantisiert)",
            groesseHinweis: "~1,6 GB",
            beschreibung: "Echtes 4-Layer Large-v3-Turbo in voller FP16-Genauigkeit fuer die Neural Engine."
        ),
        LokalesModellInfo(
            id: "openai_whisper-large-v3-v20240930_turbo_632MB",
            titel: "Whisper Large v3 Turbo (632 MB, sehr schnell)",
            groesseHinweis: "~632 MB",
            beschreibung: "Echtes 4-Layer Large-v3-Turbo komprimiert (~38,5 s je 10 Min., ~278 MB RAM)."
        ),
        LokalesModellInfo(
            id: "openai_whisper-large-v3-v20240930_626MB",
            titel: "Whisper Large v3 (626 MB)",
            groesseHinweis: "~626 MB",
            beschreibung: "Komprimierter 32-Layer-Large-v3-Decoder."
        ),
        LokalesModellInfo(
            id: "openai_whisper-small_216MB",
            titel: "Whisper Small (216 MB, sparsam)",
            groesseHinweis: "~216 MB",
            beschreibung: "Sehr klein, aber langsamer (~44 s) und ungenauer auf Deutsch als Large v3 Turbo."
        ),
        LokalesModellInfo(
            id: "openai_whisper-medium",
            titel: "Whisper Medium (~1,5 GB)",
            groesseHinweis: "~1,5 GB",
            beschreibung: "Gute Mehrsprachigkeit, aber groesser und langsamer als Large v3 Turbo."
        ),
    ]

    static let standardID = "openai_whisper-large-v3_turbo_954MB"
}

/// Zerlegt eine Modelleingabe in Hugging-Face-Repository und Variante.
/// Unterstuetzt "variante" (Standard-Repo argmaxinc/whisperkit-coreml) und "repo/name:variante".
func modellKennungZerlegen(_ eingabe: String) -> (repo: String, variante: String) {
    let bereinigt = eingabe.trimmingCharacters(in: .whitespacesAndNewlines)
    let wert = bereinigt.isEmpty ? LokalesModellInfo.standardID : bereinigt
    if let doppelpunkt = wert.firstIndex(of: ":") {
        let repo = String(wert[..<doppelpunkt]).trimmingCharacters(in: .whitespaces)
        let variante = String(wert[wert.index(after: doppelpunkt)...]).trimmingCharacters(in: .whitespaces)
        if !repo.isEmpty, !variante.isEmpty {
            return (repo, variante)
        }
    }
    return ("argmaxinc/whisperkit-coreml", wert)
}

/// Verwaltet Download, Fortschritt und Ablage lokaler Modelle unter ~/Library/Application Support/Transkripter/Modelle/.
@MainActor
final class ModellVerwalter: ObservableObject {
    static let shared = ModellVerwalter()

    @Published var ladeModellID: String?
    @Published var fortschritt: Double = 0
    @Published var statusText: String = ""
    @Published var fehlerText: String?
    @Published private(set) var aktualisierung = UUID()

    private init() {}

    /// Sucht den bereits heruntergeladenen Modellordner unter Einstellungen.modellOrdner.
    nonisolated static func lokalerOrdner(fuer kennung: String) -> URL? {
        let (repo, variante) = modellKennungZerlegen(kennung)
        let basis = Einstellungen.modellOrdner
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(repo, isDirectory: true)
            .appendingPathComponent(variante, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: basis.appendingPathComponent("AudioEncoder.mlmodelc").path) {
            return basis
        }
        // Fallback nur fuer Kurzname ohne "openai_whisper-"-Praefix (exakter Vergleich, kein Substring-Match).
        if !variante.hasPrefix("openai_whisper-") {
            let mitPraefix = Einstellungen.modellOrdner
                .appendingPathComponent("models", isDirectory: true)
                .appendingPathComponent(repo, isDirectory: true)
                .appendingPathComponent("openai_whisper-\(variante)", isDirectory: true)
            if fm.fileExists(atPath: mitPraefix.appendingPathComponent("AudioEncoder.mlmodelc").path) {
                return mitPraefix
            }
        }
        return nil
    }

    func istInstalliert(_ kennung: String) -> Bool {
        Self.lokalerOrdner(fuer: kennung) != nil
    }

    func ordnerGroesseText(_ kennung: String) -> String? {
        guard let ordner = Self.lokalerOrdner(fuer: kennung) else { return nil }
        let bytes = Self.verzeichnisGroesse(ordner)
        guard bytes > 0 else { return nil }
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        return String(format: "%.0f MB", mb)
    }

    nonisolated private static func verzeichnisGroesse(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let it = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var summe: Int64 = 0
        for case let datei as URL in it {
            if let g = try? datei.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                summe += Int64(g)
            }
        }
        return summe
    }

    /// Laedt ein Modell von Hugging Face nach ~/Library/Application Support/Transkripter/Modelle/ mit Fortschritt.
    func herunterladen(_ kennung: String) async throws -> URL {
        let (repo, variante) = modellKennungZerlegen(kennung)
        ladeModellID = kennung
        fortschritt = 0
        fehlerText = nil
        statusText = "Lade \(variante) ..."
        defer {
            ladeModellID = nil
            aktualisierung = UUID()
        }
        do {
            let ordner = try await WhisperKit.download(
                variant: variante,
                downloadBase: Einstellungen.modellOrdner,
                from: repo,
                progressCallback: { [weak self] progress in
                    let wert = progress.fractionCompleted
                    Task { @MainActor in
                        self?.fortschritt = wert
                        self?.statusText = String(format: "Lade %@ (%.0f %%)", variante, wert * 100)
                    }
                }
            )
            fortschritt = 1.0
            statusText = "Heruntergeladen: \(variante)"
            return ordner
        } catch {
            fehlerText = error.localizedDescription
            statusText = "Download fehlgeschlagen"
            throw error
        }
    }

    /// Entfernt nur ein heruntergeladenes Modell im Modell-Cache (nie Sitzungen).
    func modellEntfernen(_ kennung: String) {
        guard let ordner = Self.lokalerOrdner(fuer: kennung) else { return }
        // Sicherheitspruefung: nur innerhalb von Einstellungen.modellOrdner entfernen.
        guard ordner.path.hasPrefix(Einstellungen.modellOrdner.path) else { return }
        try? FileManager.default.removeItem(at: ordner)
        aktualisierung = UUID()
    }
}

/// Lokaler Transcriber auf Basis von WhisperKit (Core ML, Neural Engine).
/// Laedt das Modell erst bei Bedarf und gibt den Speicher direkt nach der Transkription wieder frei.
struct LokalerTranscriber: Transcriber {
    let modellKennung: String?

    init(modellKennung: String? = nil) {
        self.modellKennung = modellKennung
    }

    func transkribiere(_ datei: URL, sprache: String, sprecher: String) async throws -> [Segment] {
        try await transkribiereKanaele([(datei, sprecher)], sprache: sprache)
    }

    /// Transkribiert alle Kanaele einer Sitzung mit einmaligem Laden und sofortigem Entladen des Modells.
    func transkribiereKanaele(_ kanaele: [(URL, String)], sprache: String) async throws -> [Segment] {
        guard !kanaele.isEmpty else { return [] }
        let kennung = (modellKennung?.isEmpty == false ? modellKennung! : Einstellungen.shared.lokalesModell)
        let (repo, variante) = modellKennungZerlegen(kennung)

        let modellOrdner: URL
        if let vorhanden = ModellVerwalter.lokalerOrdner(fuer: kennung) {
            modellOrdner = vorhanden
        } else {
            modellOrdner = try await WhisperKit.download(
                variant: variante,
                downloadBase: Einstellungen.modellOrdner,
                from: repo
            )
        }

        let compute = ModelComputeOptions(
            audioEncoderCompute: .cpuAndNeuralEngine,
            textDecoderCompute: .cpuAndNeuralEngine
        )
        let config = WhisperKitConfig(
            model: variante,
            downloadBase: Einstellungen.modellOrdner,
            modelRepo: repo,
            modelFolder: modellOrdner.path,
            computeOptions: compute,
            verbose: false,
            logLevel: .error,
            prewarm: false,
            load: true,
            download: false
        )

        let kit = try await WhisperKit(config)
        let sprachCode = String(sprache.prefix(2)).lowercased()
        let optionen = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: sprachCode.isEmpty ? nil : sprachCode,
            temperature: 0.0,
            temperatureIncrementOnFallback: 0.2,
            temperatureFallbackCount: 3,
            usePrefillPrompt: true,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: false,
            compressionRatioThreshold: 2.4,
            logProbThreshold: -1.0,
            noSpeechThreshold: 0.6,
            concurrentWorkerCount: 2,
            chunkingStrategy: ChunkingStrategy.none
        )
        let eingabeOptionen = AudioInputOptions(audioLoadingMode: .incremental)

        do {
            var gesamt: [Segment] = []
            for (datei, sprecher) in kanaele {
                let ergebnisse = try await kit.transcribe(
                    audioPath: datei.path,
                    audioInputOptions: eingabeOptionen,
                    decodeOptions: optionen
                )
                for res in ergebnisse {
                    for seg in res.segments {
                        let bereinigt = Self.sonderTokensEntfernen(seg.text)
                        guard !bereinigt.isEmpty else { continue }
                        // Nur typische 30-Sekunden-Stille-Halluzinationen von Whisper ausfiltern, ohne echte Sprache zu verlieren.
                        let dauer = Double(seg.end - seg.start)
                        let wortAnzahl = bereinigt.split(whereSeparator: \.isWhitespace).count
                        if dauer >= 28.0 && wortAnzahl <= 3 {
                            continue
                        }
                        gesamt.append(Segment(
                            sprecher: sprecher,
                            start: Double(seg.start),
                            ende: Double(seg.end),
                            text: bereinigt
                        ))
                    }
                }
            }
            await kit.unloadModels()
            return gesamt.sorted { $0.start < $1.start }
        } catch {
            await kit.unloadModels()
            throw error
        }
    }

    private static func sonderTokensEntfernen(_ roh: String) -> String {
        let ohneTags = roh.replacingOccurrences(of: #"<\|[^|]+\|>"#, with: "", options: .regularExpression)
        return ohneTags.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
