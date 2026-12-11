import Foundation

/// Transkribiert eine fertige Audiodatei eines Kanals. Neue Anbieter hier anhaengen.
protocol Transcriber {
    func transkribiere(_ datei: URL, sprache: String, sprecher: String) async throws -> [Segment]
    func transkribiereKanaele(_ kanaele: [(URL, String)], sprache: String) async throws -> [Segment]
}

extension Transcriber {
    func transkribiereKanaele(_ kanaele: [(URL, String)], sprache: String) async throws -> [Segment] {
        var alle: [Segment] = []
        for (datei, sprecher) in kanaele {
            alle += try await transkribiere(datei, sprache: sprache, sprecher: sprecher)
        }
        return alle
    }
}

enum TranskriptFehler: Error, LocalizedError {
    case text(String)
    var errorDescription: String? { if case .text(let t) = self { return t } else { return nil } }
}

struct AppleSpeechDateiTranscriber: Transcriber {
    func transkribiere(_ datei: URL, sprache: String, sprecher: String) async throws -> [Segment] {
        try await AppleSpeech.datei(datei, sprache: sprache, sprecher: sprecher)
    }
}

/// OpenAI /v1/audio/transcriptions. Grenze der API: 25 MB je Datei.
/// Groessere Dateien werden automatisch ueber AudioTeiler an Sprechpausen geteilt und Zeitstempel wieder zusammengesetzt.
struct OpenAITranscriber: Transcriber {
    /// Konservative Grenze unterhalb von OpenAIs 25-MB-Limit.
    static let maxDateiBytes = 22 * 1024 * 1024

    func transkribiere(_ datei: URL, sprache: String, sprecher: String) async throws -> [Segment] {
        guard let key = Schluesselbund.lesen("openai"), !key.isEmpty else {
            throw TranskriptFehler.text("OpenAI-Schluessel fehlt")
        }
        let teile = try AudioTeiler.teilenFallsNoetig(datei, maxBytes: Self.maxDateiBytes)
        defer { AudioTeiler.aufraeumen(teile) }

        var gesamt: [Segment] = []
        for teil in teile {
            let segs = try await transkribiereTeil(teil, sprache: sprache, sprecher: sprecher, key: key)
            gesamt.append(contentsOf: segs)
        }
        return gesamt.sorted { $0.start < $1.start }
    }

    private func transkribiereTeil(_ teil: AudioTeil, sprache: String, sprecher: String, key: String) async throws -> [Segment] {
        let modell = Einstellungen.shared.openaiTranskriptModell.trimmingCharacters(in: .whitespacesAndNewlines)
        let zielModell = modell.isEmpty ? "gpt-transcribe" : modell
        // Erst verbose_json versuchen (liefert Segment-Zeitstempel); falls das Modell nur json unterstuetzt, automatisch umschalten.
        do {
            return try await anfrageSenden(teil: teil, modell: zielModell, sprache: sprache, sprecher: sprecher,
                                           key: key, format: "verbose_json")
        } catch let TranskriptFehler.text(meldung) where meldung.contains("response_format")
            || meldung.contains("verbose_json") || meldung.contains("timestamp_granularities") {
            return try await anfrageSenden(teil: teil, modell: zielModell, sprache: sprache, sprecher: sprecher,
                                           key: key, format: "json")
        }
    }

    private func anfrageSenden(teil: AudioTeil, modell: String, sprache: String, sprecher: String,
                               key: String, format: String) async throws -> [Segment] {
        let grenze = "transkripter-\(UUID().uuidString)"
        var body = Data()
        func feld(_ name: String, _ wert: String) {
            body.append("--\(grenze)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(wert)\r\n".data(using: .utf8)!)
        }
        feld("model", modell)
        feld("language", String(sprache.prefix(2)))
        feld("response_format", format)
        if format == "verbose_json" {
            feld("timestamp_granularities[]", "segment")
        }
        let begriffe = Einstellungen.shared.begriffsliste.trimmingCharacters(in: .whitespacesAndNewlines)
        if !begriffe.isEmpty {
            feld("prompt", String(begriffe.prefix(500)))
        }
        body.append("--\(grenze)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".data(using: .utf8)!)
        body.append(try Data(contentsOf: teil.url))
        body.append("\r\n--\(grenze)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(grenze)", forHTTPHeaderField: "Content-Type")
        let (data, antwort) = try await URLSession.shared.upload(for: req, from: body)
        guard (antwort as? HTTPURLResponse)?.statusCode == 200 else {
            throw TranskriptFehler.text("OpenAI: " + (String(data: data, encoding: .utf8) ?? "unbekannter Fehler"))
        }
        struct Antwort: Decodable {
            struct S: Decodable { let start: Double; let end: Double; let text: String }
            let text: String
            let segments: [S]?
        }
        let a = try JSONDecoder().decode(Antwort.self, from: data)
        if let s = a.segments, !s.isEmpty {
            return s.compactMap { seg in
                let t = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return nil }
                return Segment(sprecher: sprecher, start: seg.start + teil.startSekunden,
                               ende: seg.end + teil.startSekunden, text: t)
            }
        }
        let sauber = a.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sauber.isEmpty else { return [] }
        return [Segment(sprecher: sprecher, start: teil.startSekunden,
                        ende: teil.startSekunden + teil.dauerSekunden, text: sauber)]
    }
}

/// Gemini: Audio inline (<= 15 MB) oder per Resumable Files API (> 15 MB), bei sehr langen Dateien zusaetzlich geteilt.
struct GeminiTranscriber: Transcriber {
    static let inlineGrenzeBytes = 15 * 1024 * 1024
    static let maxTeilBytes = 35 * 1024 * 1024

    func transkribiere(_ datei: URL, sprache: String, sprecher: String) async throws -> [Segment] {
        guard let key = Schluesselbund.lesen("gemini"), !key.isEmpty else {
            throw TranskriptFehler.text("Gemini-Schluessel fehlt")
        }
        let teile = try AudioTeiler.teilenFallsNoetig(datei, maxBytes: Self.maxTeilBytes)
        defer { AudioTeiler.aufraeumen(teile) }

        var gesamt: [Segment] = []
        for teil in teile {
            let segs = try await transkribiereTeil(teil, sprache: sprache, sprecher: sprecher, key: key)
            gesamt.append(contentsOf: segs)
        }
        return gesamt.sorted { $0.start < $1.start }
    }

    private func transkribiereTeil(_ teil: AudioTeil, sprache: String, sprecher: String, key: String) async throws -> [Segment] {
        let begriffe = Einstellungen.shared.begriffsliste.trimmingCharacters(in: .whitespacesAndNewlines)
        var auftrag = """
        Transkribiere diese Aufnahme woertlich in der Sprache \(sprache). Antworte ausschliesslich mit einem JSON-Array \
        von Objekten mit den Feldern start (Zahl in Sekunden), ende (Zahl in Sekunden) und text (String). \
        Wenn nichts gesprochen wird, antworte mit [].
        """
        if !begriffe.isEmpty {
            auftrag += "\nWichtige Eigennamen und Fachbegriffe: \(begriffe)"
        }

        let daten = try Data(contentsOf: teil.url)
        let audioTeil: [String: Any]
        var hochgeladeneDateiName: String?

        if daten.count <= Self.inlineGrenzeBytes {
            audioTeil = ["inline_data": ["mime_type": "audio/mp4", "data": daten.base64EncodedString()]]
        } else {
            let upload = try await GeminiAPI.dateiHochladen(daten: daten, mimeType: "audio/mp4", name: teil.url.lastPathComponent, key: key)
            hochgeladeneDateiName = upload.name
            audioTeil = ["file_data": ["mime_type": "audio/mp4", "file_uri": upload.uri]]
        }
        defer {
            if let name = hochgeladeneDateiName {
                Task { await GeminiAPI.dateiLoeschen(name: name, key: key) }
            }
        }

        let roh = try await GeminiAPI.anfrage(teile: [["text": auftrag], audioTeil], json: true)
        guard let jsonDaten = KI.jsonArrayAusschnitt(roh) else {
            throw TranskriptFehler.text("Gemini lieferte kein gueltiges Segment-JSON")
        }
        struct S: Decodable {
            let start: Double
            let ende: Double?
            let end: Double?
            let text: String
        }
        let liste = try JSONDecoder().decode([S].self, from: jsonDaten)
        return liste.compactMap { s in
            let t = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            let ende = s.ende ?? s.end ?? s.start
            return Segment(sprecher: sprecher, start: s.start + teil.startSekunden,
                           ende: ende + teil.startSekunden, text: t)
        }
    }
}

func transcriber(fuer anbieter: TranskriptAnbieter) -> Transcriber? {
    switch anbieter {
    case .liveUebernehmen: return nil
    case .appleSpeechDatei: return AppleSpeechDateiTranscriber()
    case .openai: return OpenAITranscriber()
    case .gemini: return GeminiTranscriber()
    case .whisperLokal: return LokalerTranscriber()
    }
}
