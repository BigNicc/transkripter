import Foundation

/// Was nach dem Ende einer Aufnahme passiert: transkribieren, zusammenfassen, bei Bewerbungsgespraechen ans Vault uebergeben.
enum Pipeline {
    static func nachAufnahme(_ sitzung: Sitzung, erzwingeDatei: Bool = false, status: @escaping (String) -> Void) async {
        // 1. Transkript
        var anbieter = Einstellungen.shared.transkriptAnbieter
        // Ohne Live-Text (Live aus, Absturz, Fehler) lokal aus der Datei transkribieren.
        if anbieter == .liveUebernehmen, erzwingeDatei || sitzung.segmente.isEmpty { anbieter = .appleSpeechDatei }
        if let t = transcriber(fuer: anbieter) {
            status("Transkribiere")
            await neuTranskribieren(sitzung, mit: t)
        }
        sitzung.transkriptSpeichern()

        // 2. Zusammenfassung und Ueberarbeitung
        if Einstellungen.shared.kiAnbieter != .aus, !sitzung.segmente.isEmpty {
            status("Fasse zusammen")
            await zusammenfassen(sitzung)
        }

        // 3. Vault-Uebergabe (nur Bewerbungsgespraeche, macht immer Claude)
        if sitzung.metaSnapshot().art == "bewerbung" {
            if Einstellungen.shared.vaultUebergabeAutomatisch {
                status("Uebergebe ans Vault")
                await vaultUebergabe(sitzung)
            }
        } else {
            sitzung.metaAktualisieren { $0.vaultStatus = "nicht noetig" }
        }
        sitzung.metaSpeichern()
        status("Bereit")
    }

    /// Transkribiert die vorhandenen Audiodateien einer Sitzung mit dem gewaehlten Transcriber.
    static func neuTranskribieren(_ sitzung: Sitzung, mit t: Transcriber) async {
        let sprache = sitzung.metaSnapshot().sprache
        let kanaele = [(sitzung.mikroDatei, "Ich"), (sitzung.systemDatei, "Gegenueber")]
            .filter { FileManager.default.fileExists(atPath: $0.0.path) }
        guard !kanaele.isEmpty else { return }
        do {
            let neu = try await t.transkribiereKanaele(kanaele, sprache: sprache)
            if !neu.isEmpty { sitzung.segmente = neu }
        } catch {
            // Kanalweise versuchen, falls ein einzelner Kanal beschaedigt oder leer ist.
            var teilErgebnis: [Segment] = []
            for (datei, sprecher) in kanaele {
                do { teilErgebnis += try await t.transkribiere(datei, sprache: sprache, sprecher: sprecher) }
                catch { protokoll(sitzung, "Transkription \(sprecher): \(error.localizedDescription)") }
            }
            if !teilErgebnis.isEmpty { sitzung.segmente = teilErgebnis }
        }
        sitzung.transkriptSpeichern()
    }

    /// Erzeugt (oder aktualisiert) die KI-Zusammenfassung einer Sitzung.
    static func zusammenfassen(_ sitzung: Sitzung) async {
        let meta = sitzung.metaSnapshot()
        guard Einstellungen.shared.kiAnbieter != .aus, !sitzung.segmente.isEmpty else { return }
        let begriffe = Einstellungen.shared.begriffsliste.trimmingCharacters(in: .whitespacesAndNewlines)
        let begriffsAbschnitt = begriffe.isEmpty ? "" : "\nWichtige Eigennamen und Fachbegriffe (richtig schreiben): \(begriffe)\n"
        let prompt = """
        Du bekommst das Transkript eines Meetings. "Ich" ist Nicolas, "Gegenueber" sind die anderen. \
        Schreibe auf Deutsch in Markdown, ohne Emojis: \
        1. Kurzfazit (4 bis 6 Saetze), 2. Besprochene Themen, 3. Entscheidungen, \
        4. Aufgaben (wer, was, bis wann), 5. Offene Fragen, 6. Zusagen von Nicolas. \
        Nur was im Transkript steht. Offensichtliche Hoerfehler bei Namen still korrigieren.

        Titel: \(meta.titel)
        Teilnehmer: \(meta.teilnehmer.joined(separator: ", "))
        Thema: \(meta.thema)\(begriffsAbschnitt)

        \(sitzung.transkriptText)
        """
        do {
            let text = try await KI.frage(prompt)
            try text.write(to: sitzung.zusammenfassungDatei, atomically: true, encoding: .utf8)
        } catch { protokoll(sitzung, "Zusammenfassung: \(error.localizedDescription)") }
    }

    /// Startet Claude Code im Vault. Claude legt Transkript und Interview-Notizen im passenden Dossier ab.
    /// OFFEN (Claude): Skill interview-notes im Vault so erweitern, dass er Transkripter-Sitzungen statt Anarlog liest.
    static func vaultUebergabe(_ sitzung: Sitzung) async {
        let prompt = """
        Neue Aufnahme der App Transkripter liegt unter: \(sitzung.ordner.path)
        Dort: meta.json (Zuordnung), Transkript.md (fertig, nicht neu transkribieren), Zusammenfassung.md, mikrofon.m4a, systemton.m4a.
        Mach die Interview-Nachbereitung nach dem Skill interview-notes fuer das Dossier "\(sitzung.meta.dossier)". \
        Nichts senden, nichts loeschen. Wenn das Dossier nicht eindeutig ist, nur eine Notiz in 00_Inbox ablegen.
        """
        do {
            let antwort = try await ClaudeCLI.frage(
                prompt, ordner: Einstellungen.shared.vaultPfad, zusatz: ["--permission-mode", "acceptEdits"])
            try? antwort.write(to: sitzung.ordner.appendingPathComponent("Vault-Uebergabe.md"),
                               atomically: true, encoding: .utf8)
            sitzung.metaAktualisieren { $0.vaultStatus = "uebergeben" }
        } catch { protokoll(sitzung, "Vault-Uebergabe: \(error.localizedDescription)") }
    }

    static func protokoll(_ sitzung: Sitzung, _ zeile: String) {
        let datei = sitzung.ordner.appendingPathComponent("fehler.log")
        let alt = (try? String(contentsOf: datei, encoding: .utf8)) ?? ""
        try? (alt + ISO8601DateFormatter().string(from: Date()) + " " + zeile + "\n")
            .write(to: datei, atomically: true, encoding: .utf8)
    }
}
