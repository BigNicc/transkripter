import Foundation

enum KIFehler: Error, LocalizedError {
    case text(String)
    var errorDescription: String? { if case .text(let t) = self { return t } else { return nil } }
}

/// Text rein, Text raus. Der Anbieter kommt aus den Einstellungen.
enum KI {
    static func frage(_ prompt: String, json: Bool = false) async throws -> String {
        switch Einstellungen.shared.kiAnbieter {
        case .claudeCLI: return try await ClaudeCLI.frage(prompt)
        case .gemini: return try await GeminiAPI.anfrage(teile: [["text": prompt]], json: json)
        case .openai: return try await OpenAIAPI.frage(prompt, json: json)
        case .aus: throw KIFehler.text("Keine KI eingestellt")
        }
    }

    /// Schneidet das erste JSON-Objekt aus einer Antwort (Modelle schreiben gern Text drumherum).
    static func jsonAusschnitt(_ text: String) -> Data? {
        guard let a = text.firstIndex(of: "{"), let e = text.lastIndex(of: "}"), a < e else { return nil }
        return Data(text[a...e].utf8)
    }

    /// Schneidet das erste JSON-Array aus einer Antwort.
    static func jsonArrayAusschnitt(_ text: String) -> Data? {
        guard let a = text.firstIndex(of: "["), let e = text.lastIndex(of: "]"), a <= e else { return nil }
        return Data(text[a...e].utf8)
    }
}

/// Claude Code auf diesem Mac, ohne Oberflaeche ("claude -p"). Nutzt das vorhandene Abo, kein API-Schluessel.
enum ClaudeCLI {
    static func frage(_ prompt: String, ordner: String? = nil, zusatz: [String] = []) async throws -> String {
        let pfad = Einstellungen.shared.claudePfad
        guard FileManager.default.isExecutableFile(atPath: pfad) else {
            throw KIFehler.text("Claude Code nicht gefunden unter \(pfad)")
        }
        return try await withCheckedThrowingContinuation { weiter in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: pfad)
            p.arguments = ["-p", prompt, "--model", Einstellungen.shared.claudeModell] + zusatz
            // Eigene, saubere Umgebung: Variablen einer umgebenden Claude-Sitzung sollen nicht durchschlagen.
            p.environment = ProcessInfo.processInfo.environment.filter {
                !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC")
            }
            if let ordner { p.currentDirectoryURL = URL(fileURLWithPath: ordner) }
            let aus = Pipe(), fehler = Pipe()
            p.standardOutput = aus
            p.standardError = fehler
            p.standardInput = FileHandle.nullDevice
            DispatchQueue.global().async {
                do {
                    try p.run()
                    // stdout und stderr parallel lesen, damit volle Pipe-Puffer nie blockieren.
                    let gruppe = DispatchGroup()
                    var daten = Data()
                    var fehlerDaten = Data()
                    gruppe.enter()
                    DispatchQueue.global().async {
                        daten = aus.fileHandleForReading.readDataToEndOfFile()
                        gruppe.leave()
                    }
                    gruppe.enter()
                    DispatchQueue.global().async {
                        fehlerDaten = fehler.fileHandleForReading.readDataToEndOfFile()
                        gruppe.leave()
                    }
                    gruppe.wait()
                    p.waitUntilExit()
                    let text = String(data: daten, encoding: .utf8) ?? ""
                    let fehlerText = String(data: fehlerDaten, encoding: .utf8) ?? ""
                    if p.terminationStatus == 0, !text.hasPrefix("API Error") {
                        weiter.resume(returning: text)
                    } else {
                        weiter.resume(throwing: KIFehler.text(
                            "Claude Code (Exit \(p.terminationStatus)): \(text) \(fehlerText)".trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                } catch { weiter.resume(throwing: error) }
            }
        }
    }
}

enum GeminiAPI {
    static func anfrage(teile: [[String: Any]], json: Bool) async throws -> String {
        guard let key = Schluesselbund.lesen("gemini") else { throw KIFehler.text("Gemini-Schluessel fehlt") }
        let modell = Einstellungen.shared.geminiModell
        guard !modell.isEmpty else { throw KIFehler.text("Gemini-Modell in den Einstellungen eintragen") }
        var req = URLRequest(url: URL(
            string: "https://generativelanguage.googleapis.com/v1beta/models/\(modell):generateContent")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["contents": [["parts": teile]]]
        if json { body["generationConfig"] = ["responseMimeType": "application/json"] }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, antwort) = try await URLSession.shared.data(for: req)
        guard (antwort as? HTTPURLResponse)?.statusCode == 200 else {
            throw KIFehler.text("Gemini: " + (String(data: data, encoding: .utf8) ?? "unbekannter Fehler"))
        }
        struct A: Decodable {
            struct K: Decodable { struct C: Decodable { struct P: Decodable { let text: String? }; let parts: [P]? }; let content: C? }
            let candidates: [K]?
        }
        let a = try JSONDecoder().decode(A.self, from: data)
        return a.candidates?.first?.content?.parts?.compactMap(\.text).joined() ?? ""
    }

    /// Laedt groessere Audiodateien ueber die Gemini Resumable Files API hoch.
    static func dateiHochladen(daten: Data, mimeType: String, name: String, key: String) async throws -> (uri: String, name: String) {
        var startReq = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/upload/v1beta/files")!)
        startReq.httpMethod = "POST"
        startReq.timeoutInterval = 120
        startReq.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        startReq.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        startReq.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        startReq.setValue("\(daten.count)", forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        startReq.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        startReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        startReq.httpBody = try JSONSerialization.data(withJSONObject: ["file": ["display_name": name]])

        let (_, startAntwort) = try await URLSession.shared.data(for: startReq)
        guard let http = startAntwort as? HTTPURLResponse, http.statusCode == 200,
              let uploadURLStr = http.value(forHTTPHeaderField: "X-Goog-Upload-URL"),
              let uploadURL = URL(string: uploadURLStr) else {
            throw KIFehler.text("Gemini Files API: Upload-Sitzung konnte nicht gestartet werden")
        }

        var upReq = URLRequest(url: uploadURL)
        upReq.httpMethod = "POST"
        upReq.timeoutInterval = 600
        upReq.setValue("\(daten.count)", forHTTPHeaderField: "Content-Length")
        upReq.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        upReq.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        let (upDaten, upAntwort) = try await URLSession.shared.upload(for: upReq, from: daten)
        guard (upAntwort as? HTTPURLResponse)?.statusCode == 200 else {
            throw KIFehler.text("Gemini Files API Upload: " + (String(data: upDaten, encoding: .utf8) ?? "unbekannter Fehler"))
        }
        struct UploadAntwort: Decodable {
            struct F: Decodable { let uri: String; let name: String; let state: String? }
            let file: F
        }
        let res = try JSONDecoder().decode(UploadAntwort.self, from: upDaten)
        // Kurz warten, falls Gemini die hochgeladene Audiodatei noch verarbeitet (state == PROCESSING).
        if res.file.state == "PROCESSING", let statusURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/\(res.file.name)") {
            for _ in 0..<30 {
                try? await Task.sleep(for: .seconds(1))
                var sReq = URLRequest(url: statusURL)
                sReq.setValue(key, forHTTPHeaderField: "x-goog-api-key")
                if let (sDaten, _) = try? await URLSession.shared.data(for: sReq),
                   let sInfo = try? JSONDecoder().decode(UploadAntwort.F.self, from: sDaten),
                   sInfo.state == "ACTIVE" {
                    break
                }
            }
        }
        return (res.file.uri, res.file.name)
    }

    static func dateiLoeschen(name: String, key: String) async {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/\(name)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        _ = try? await URLSession.shared.data(for: req)
    }
}

enum OpenAIAPI {
    static func frage(_ prompt: String, json: Bool) async throws -> String {
        guard let key = Schluesselbund.lesen("openai") else { throw KIFehler.text("OpenAI-Schluessel fehlt") }
        let modell = Einstellungen.shared.openaiTextModell
        guard !modell.isEmpty else { throw KIFehler.text("OpenAI-Textmodell in den Einstellungen eintragen") }
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": modell, "messages": [["role": "user", "content": prompt]]]
        if json { body["response_format"] = ["type": "json_object"] }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, antwort) = try await URLSession.shared.data(for: req)
        guard (antwort as? HTTPURLResponse)?.statusCode == 200 else {
            throw KIFehler.text("OpenAI: " + (String(data: data, encoding: .utf8) ?? "unbekannter Fehler"))
        }
        struct A: Decodable { struct C: Decodable { struct M: Decodable { let content: String? }; let message: M }; let choices: [C] }
        return try JSONDecoder().decode(A.self, from: data).choices.first?.message.content ?? ""
    }
}
