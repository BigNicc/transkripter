import Foundation
import Security

/// Alle Einstellungen der App. Werte liegen in UserDefaults, API-Schluessel im Schluesselbund.
enum LiveAnbieter: String, CaseIterable, Identifiable {
    case aus, appleSpeech
    var id: String { rawValue }
    var titel: String { self == .aus ? "Kein Live-Text" : "Apple Speech (lokal, live)" }
}

enum TranskriptAnbieter: String, CaseIterable, Identifiable {
    case liveUebernehmen, appleSpeechDatei, openai, gemini, whisperLokal
    var id: String { rawValue }
    var titel: String {
        switch self {
        case .liveUebernehmen: return "Live-Text uebernehmen"
        case .appleSpeechDatei: return "Apple Speech aus Datei (lokal)"
        case .openai: return "OpenAI API"
        case .gemini: return "Gemini API"
        case .whisperLokal: return "Lokales Modell (Hugging Face / WhisperKit)"
        }
    }
}

enum KIAnbieter: String, CaseIterable, Identifiable {
    case claudeCLI, gemini, openai, aus
    var id: String { rawValue }
    var titel: String {
        switch self {
        case .claudeCLI: return "Claude (Claude Code auf diesem Mac)"
        case .gemini: return "Gemini API"
        case .openai: return "OpenAI API"
        case .aus: return "Keine KI"
        }
    }
}

final class Einstellungen: ObservableObject {
    static let shared = Einstellungen()
    private let d = UserDefaults.standard

    @Published var autoStart: Bool { didSet { d.set(autoStart, forKey: "autoStart") } }
    /// Sekunden ohne Mikrofonnutzung der Meeting-App, bis die Aufnahme endet.
    @Published var endeNachSekunden: Double { didSet { d.set(endeNachSekunden, forKey: "endeNachSekunden") } }
    /// Sprache der Sitzung, z. B. de-DE oder en-US. Apple Speech kann nur eine Sprache je Sitzung.
    @Published var sprache: String { didSet { d.set(sprache, forKey: "sprache") } }
    @Published var liveAnbieter: LiveAnbieter { didSet { d.set(liveAnbieter.rawValue, forKey: "liveAnbieter") } }
    @Published var transkriptAnbieter: TranskriptAnbieter { didSet { d.set(transkriptAnbieter.rawValue, forKey: "transkriptAnbieter") } }
    @Published var kiAnbieter: KIAnbieter { didSet { d.set(kiAnbieter.rawValue, forKey: "kiAnbieter") } }
    @Published var openaiTranskriptModell: String { didSet { d.set(openaiTranskriptModell, forKey: "openaiTranskriptModell") } }
    @Published var openaiTextModell: String { didSet { d.set(openaiTextModell, forKey: "openaiTextModell") } }
    @Published var geminiModell: String { didSet { d.set(geminiModell, forKey: "geminiModell") } }
    /// Hugging-Face-Kennung des lokalen Modells (fuer den noch zu bauenden lokalen Anbieter).
    @Published var lokalesModell: String { didSet { d.set(lokalesModell, forKey: "lokalesModell") } }
    /// Modellkennung fuer Claude Code. Fest angeben, weil aeltere Claude-Code-Versionen sonst ein abgeschaltetes Modell anfragen.
    @Published var claudeModell: String { didSet { d.set(claudeModell, forKey: "claudeModell") } }
    @Published var claudePfad: String { didSet { d.set(claudePfad, forKey: "claudePfad") } }
    @Published var vaultPfad: String { didSet { d.set(vaultPfad, forKey: "vaultPfad") } }
    /// Wenn an: nach einem Bewerbungsgespraech startet die App Claude Code im Vault (schreibt dort Dateien).
    @Published var vaultUebergabeAutomatisch: Bool { didSet { d.set(vaultUebergabeAutomatisch, forKey: "vaultUebergabeAutomatisch") } }
    /// Eigennamen und Fachbegriffe (komma- oder zeilengetrennt), die in KI-Prompts einfliessen.
    @Published var begriffsliste: String { didSet { d.set(begriffsliste, forKey: "begriffsliste") } }
    /// Echounterdrueckung fuer Meetings ohne Kopfhoerer (Voice Processing + Echo-Filter).
    @Published var echoUnterdrueckung: Bool { didSet { d.set(echoUnterdrueckung, forKey: "echoUnterdrueckung") } }
    /// Globale Tastenkuerzel (Ctrl+Option+R fuer Start/Stopp, Ctrl+Option+P fuer Pause).
    @Published var tastenkuerzelAktiv: Bool { didSet { d.set(tastenkuerzelAktiv, forKey: "tastenkuerzelAktiv") } }

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        autoStart = d.object(forKey: "autoStart") as? Bool ?? true
        endeNachSekunden = d.object(forKey: "endeNachSekunden") as? Double ?? 90
        sprache = d.string(forKey: "sprache") ?? "de-DE"
        liveAnbieter = LiveAnbieter(rawValue: d.string(forKey: "liveAnbieter") ?? "") ?? .appleSpeech
        transkriptAnbieter = TranskriptAnbieter(rawValue: d.string(forKey: "transkriptAnbieter") ?? "") ?? .whisperLokal
        kiAnbieter = KIAnbieter(rawValue: d.string(forKey: "kiAnbieter") ?? "") ?? .claudeCLI
        // Aktuelle OpenAI-/Gemini-Modellnamen (Stand Dezember 2026, offizielle Dokumentation).
        openaiTranskriptModell = d.string(forKey: "openaiTranskriptModell") ?? "gpt-transcribe"
        let altOpenAIText = d.string(forKey: "openaiTextModell") ?? ""
        openaiTextModell = altOpenAIText.isEmpty ? "gpt-6.1-luna" : altOpenAIText
        let altGemini = d.string(forKey: "geminiModell") ?? ""
        geminiModell = altGemini.isEmpty ? "gemini-3.8-flash" : altGemini
        let altLokal = d.string(forKey: "lokalesModell") ?? ""
        lokalesModell = altLokal.isEmpty ? LokalesModellInfo.standardID : altLokal
        claudeModell = d.string(forKey: "claudeModell") ?? "claude-sonnet-5-5"
        claudePfad = d.string(forKey: "claudePfad") ?? "\(home)/.local/bin/claude"
        vaultPfad = d.string(forKey: "vaultPfad")
            ?? "\(home)/Library/Mobile Documents/com~apple~CloudDocs/MIGA/Github MIGA/Bewerbungen Codex 2026/Gemini CV/Bewerbungen 2026 Vault"
        vaultUebergabeAutomatisch = d.object(forKey: "vaultUebergabeAutomatisch") as? Bool ?? false
        begriffsliste = d.string(forKey: "begriffsliste") ?? "Nicolas Weiner, MIGA Consulting"
        echoUnterdrueckung = d.object(forKey: "echoUnterdrueckung") as? Bool ?? true
        tastenkuerzelAktiv = d.object(forKey: "tastenkuerzelAktiv") as? Bool ?? true
    }

    /// Ablage aller Sitzungen (Audio, Transkript, Zusammenfassung).
    static var sitzungsOrdner: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Transkripter/Sitzungen", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Ablage aller heruntergeladenen lokalen Modelle (Hugging Face / WhisperKit).
    static var modellOrdner: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Transkripter/Modelle", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

/// API-Schluessel im macOS-Schluesselbund. Namen: "openai", "gemini".
enum Schluesselbund {
    private static let dienst = "de.miga.transkripter"

    static func lesen(_ name: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: dienst,
            kSecAttrAccount as String: name, kSecReturnData as String: true,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func schreiben(_ name: String, _ wert: String) {
        let basis: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: dienst,
            kSecAttrAccount as String: name,
        ]
        SecItemDelete(basis as CFDictionary)
        guard !wert.isEmpty else { return }
        var neu = basis
        neu[kSecValueData as String] = Data(wert.utf8)
        SecItemAdd(neu as CFDictionary, nil)
    }
}
