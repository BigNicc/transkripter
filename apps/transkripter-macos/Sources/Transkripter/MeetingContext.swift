import EventKit
import Foundation

/// Ordnet ein laufendes Meeting ein: Kalendertermin und E-Mail-Hinweise lesen,
/// dann per KI Art, Firma, Dossier, Teilnehmer und Thema bestimmen.
enum MeetingContext {
    static let store = EKEventStore()

    struct Termin {
        var titel: String
        var teilnehmer: [String]
        var notiz: String
        var ort: String
    }

    private static let fuellWoerter: Set<String> = [
        "interview", "with", "mit", "und", "and", "the", "der", "die", "das", "fuer", "für",
        "einladung", "termin", "nicolas", "weiner", "gespräch", "gespraech", "call", "video",
        "meeting", "stelle", "bei", "zum", "zur", "zoom", "teams", "google", "meet", "online",
        "erstgespraech", "erstgespräch", "zweitgespraech", "zweitgespräch", "kennenlernen", "sync",
    ]

    /// Fragt Kalender-Zugriff mit Zeitlimit ab, damit ein offener Systemdialog die Einordnung nie dauerhaft blockiert.
    private static func kalenderZugriffPruefen(zeitlimit: Double) async -> (erlaubt: Bool, hinweis: String?) {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .fullAccess:
            return (true, nil)
        case .denied, .restricted, .writeOnly:
            return (false, "Kalender-Freigabe fehlt (Status \(status.rawValue))")
        case .notDetermined:
            return await withCheckedContinuation { weiter in
                let schloss = NSLock()
                var erledigt = false
                func abschliessen(_ ergebnis: (Bool, String?)) {
                    schloss.lock()
                    guard !erledigt else { schloss.unlock(); return }
                    erledigt = true
                    schloss.unlock()
                    weiter.resume(returning: ergebnis)
                }
                Task.detached {
                    do {
                        let ok = try await store.requestFullAccessToEvents()
                        abschliessen((ok, ok ? nil : "Kalender-Freigabe abgelehnt"))
                    } catch {
                        abschliessen((false, "Kalender-Freigabe Fehler: \(error.localizedDescription)"))
                    }
                }
                Task.detached {
                    try? await Task.sleep(for: .seconds(zeitlimit))
                    abschliessen((false, "Kalender-Dialog nach \(Int(zeitlimit)) s nicht bestaetigt, fahre ohne Kalender fort"))
                }
            }
        @unknown default:
            return (false, "Unbekannter Kalender-Status \(status.rawValue)")
        }
    }

    /// Termin, der jetzt laeuft oder in den naechsten 10 Minuten beginnt.
    static func aktuellerTermin(zeitlimit: Double = 5, protokollieren: ((String) -> Void)? = nil) async -> Termin? {
        let zugriff = await kalenderZugriffPruefen(zeitlimit: zeitlimit)
        if let hinweis = zugriff.hinweis { protokollieren?(hinweis) }
        guard zugriff.erlaubt else { return nil }
        let jetzt = Date()
        let praedikat = store.predicateForEvents(
            withStart: jetzt.addingTimeInterval(-4 * 3600), end: jetzt.addingTimeInterval(600), calendars: nil)
        let treffer = store.events(matching: praedikat)
            .filter { !$0.isAllDay && $0.endDate > jetzt.addingTimeInterval(-300) }
            .min { abs($0.startDate.timeIntervalSince(jetzt)) < abs($1.startDate.timeIntervalSince(jetzt)) }
        guard let e = treffer else { return nil }
        return Termin(
            titel: e.title ?? "",
            teilnehmer: (e.attendees ?? []).compactMap { a in
                if let name = a.name, !name.isEmpty { return name }
                let u = a.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
                return u.isEmpty ? nil : u
            },
            notiz: e.notes ?? "",
            ort: [e.location, e.url?.absoluteString].compactMap { $0 }.joined(separator: " ")
        )
    }

    /// Dossiers im Vault, deren Statuszeile ein aktives Gespraech, einen Termin oder ein Interview nennt.
    /// Schliesst Absagen, verworfene, uebersprungene und pausierte (Hold) Stellen konsequent aus.
    static func dossiers() -> [String] {
        let ordner = Einstellungen.shared.vaultPfad + "/01_Bewerbungen"
        let alle = (try? FileManager.default.contentsOfDirectory(atPath: ordner)) ?? []
        return alle.filter { name in
            guard name.contains(" - "), !name.hasPrefix("."),
                  let text = try? String(contentsOfFile: "\(ordner)/\(name)/Stellenanzeige.md", encoding: .utf8),
                  let zeile = text.split(separator: "\n").first(where: { $0.contains("**Status**") })
            else { return false }
            let status = zeile.lowercased()
            let ausschluss = [
                "absage", "verworfen", "zurueckgezogen", "zurückgezogen",
                "auf hold", "uebersprungen", "übersprungen", "nicht abgeschickt",
            ]
            if ausschluss.contains(where: { status.contains($0) }) { return false }
            // Nur Stellen, deren Statuszeile nach "**Status**:" ein Gespraech, Termin oder Interview nennt.
            let kern = status.components(separatedBy: "**status**:").last ?? status
            if kern.trimmingCharacters(in: .whitespaces).hasPrefix("beworben") {
                return kern.contains("im gespraech") || kern.contains("im gespräch")
                    || kern.contains("interview") || kern.contains("termin ")
            }
            return ["gespraech", "gespräch", "termin", "interview"].contains { kern.contains($0) }
        }.sorted()
    }

    /// Status der Gmail-Anbindung fuer Diagnose (nutzt nur lesend dieselbe OAuth-Ablage wie gmail_api.py).
    static func gmailStatus() -> String {
        let basis = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/jobtopf-gmail")
        let token = basis.appendingPathComponent("token.json")
        let client = basis.appendingPathComponent("client_secret.json")
        if FileManager.default.fileExists(atPath: token.path) {
            return "Token vorhanden (~/.config/jobtopf-gmail/token.json)"
        }
        if FileManager.default.fileExists(atPath: client.path) {
            return "client_secret.json vorhanden, noch nicht angemeldet (python3 05_Werkzeuge/Skripte/gmail_api.py auth)"
        }
        return "nicht eingerichtet (optional: ~/.config/jobtopf-gmail/ per gmail_api.py auth)"
    }

    /// Holt passende E-Mails zum Termin (Absender, Betreff, Datum, Auszug) rein lesend ueber die Gmail-API
    /// (OAuth-Konfiguration von 05_Werkzeuge/Skripte/gmail_api.py) mit Nur-Lese-Rueckfall auf Vault-Gmail-Abgleiche.
    static func emailHinweise(zu termin: Termin?, protokollieren: ((String) -> Void)? = nil) async -> String {
        let suchbegriffe = suchbegriffeAus(termin: termin)

        if let live = await gmailAPILesen(suchbegriffe: suchbegriffe, protokollieren: protokollieren), !live.isEmpty {
            return live
        }
        if let abgleich = vaultGmailAbgleichLesen(suchbegriffe: suchbegriffe), !abgleich.isEmpty {
            return abgleich
        }
        return ""
    }

    /// Extrahiert aussagekraeftige Suchwoerter (Firma, Namen, Domains) aus einem Kalendertermin.
    static func suchbegriffeAus(termin: Termin?) -> [String] {
        guard let termin else { return [] }
        var rohTexte = [termin.titel] + termin.teilnehmer
        if !termin.ort.isEmpty { rohTexte.append(termin.ort) }
        var ergebnis: [String] = []
        var gesehen = Set<String>()

        for eintrag in rohTexte {
            // E-Mail-Domains (ohne gaengige Freemailer) als starkes Firmen-Signal mitnehmen
            if eintrag.contains("@"), let domain = eintrag.split(separator: "@").last {
                let d = String(domain).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ">.,; "))
                let freemailer = Set(["gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "icloud.com", "gmx.de", "web.de", "yahoo.com"])
                if !freemailer.contains(d), d.contains("."), gesehen.insert(d).inserted {
                    ergebnis.append(d)
                }
            }
            let teile = eintrag.components(separatedBy: CharacterSet.alphanumerics.inverted)
            for wort in teile {
                let w = wort.trimmingCharacters(in: .whitespacesAndNewlines)
                let klein = w.lowercased()
                guard w.count >= 3, !fuellWoerter.contains(klein),
                      !klein.hasPrefix("http"), !klein.hasPrefix("www"),
                      klein != "com", klein != "org", klein != "net", klein != "https" else { continue }
                if gesehen.insert(klein).inserted {
                    ergebnis.append(w)
                }
            }
        }
        return Array(ergebnis.prefix(6))
    }

    /// Rein lesender Zugriff auf die Gmail-API mit dem Token aus ~/.config/jobtopf-gmail/ (Scope gmail.readonly).
    private static func gmailAPILesen(suchbegriffe: [String], protokollieren: ((String) -> Void)?) async -> String? {
        let basis = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/jobtopf-gmail")
        let tokenURL = basis.appendingPathComponent("token.json")
        guard let tokenDaten = try? Data(contentsOf: tokenURL),
              let tokenObj = try? JSONSerialization.jsonObject(with: tokenDaten) as? [String: Any] else {
            return nil
        }

        guard let accessToken = await gmailAccessToken(tokenObj: tokenObj, clientURL: basis.appendingPathComponent("client_secret.json"),
                                                       protokollieren: protokollieren) else {
            return nil
        }

        let query: String
        if !suchbegriffe.isEmpty {
            let teile = suchbegriffe.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " OR ")
            query = "newer_than:30d (\(teile))"
        } else {
            query = "newer_than:7d (einladung OR interview OR kennenlernen OR termin OR zoom OR teams OR \"google meet\" OR calendly)"
        }

        var comps = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "maxResults", value: "5"),
        ]
        guard let listURL = comps.url else { return nil }

        var req = URLRequest(url: listURL)
        req.timeoutInterval = 6
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        guard let (daten, antwort) = try? await URLSession.shared.data(for: req),
              (antwort as? HTTPURLResponse)?.statusCode == 200 else {
            protokollieren?("Gmail-Abfrage fehlgeschlagen (Token ggf. abgelaufen)")
            return nil
        }
        struct ListeAntwort: Decodable {
            struct M: Decodable { let id: String }
            let messages: [M]?
        }
        guard let liste = try? JSONDecoder().decode(ListeAntwort.self, from: daten),
              let eintraege = liste.messages, !eintraege.isEmpty else { return nil }

        var zeilen: [String] = []
        for item in eintraege.prefix(5) {
            var mComps = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(item.id)")!
            mComps.queryItems = [
                URLQueryItem(name: "format", value: "metadata"),
                URLQueryItem(name: "metadataHeaders", value: "From"),
                URLQueryItem(name: "metadataHeaders", value: "To"),
                URLQueryItem(name: "metadataHeaders", value: "Subject"),
                URLQueryItem(name: "metadataHeaders", value: "Date"),
            ]
            guard let mURL = mComps.url else { continue }
            var mReq = URLRequest(url: mURL)
            mReq.timeoutInterval = 5
            mReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            guard let (mDaten, mAntw) = try? await URLSession.shared.data(for: mReq),
                  (mAntw as? HTTPURLResponse)?.statusCode == 200 else { continue }

            struct MsgAntwort: Decodable {
                struct Payload: Decodable {
                    struct Header: Decodable { let name: String; let value: String }
                    let headers: [Header]?
                }
                let snippet: String?
                let payload: Payload?
            }
            guard let msg = try? JSONDecoder().decode(MsgAntwort.self, from: mDaten) else { continue }
            let headers = Dictionary(uniqueKeysWithValues: (msg.payload?.headers ?? []).map { ($0.name.lowercased(), $0.value) })
            let von = headers["from"] ?? ""
            let betreff = headers["subject"] ?? ""
            let datum = headers["date"] ?? ""
            let auszug = String((msg.snippet ?? "").prefix(220))
            zeilen.append("- \(datum) | Von: \(von) | Betreff: \(betreff) | Auszug: \(auszug)")
        }
        return String(zeilen.joined(separator: "\n").prefix(1600))
    }

    /// Verwendet gueltiges Token oder holt per refresh_token ein kurzlebiges Access-Token im Speicher (schreibt nichts auf Platte).
    private static func gmailAccessToken(tokenObj: [String: Any], clientURL: URL,
                                         protokollieren: ((String) -> Void)?) async -> String? {
        let jetzt = Date().timeIntervalSince1970
        if let tok = tokenObj["access_token"] as? String, !tok.isEmpty,
           let expires = tokenObj["expires_at"] as? Double, jetzt < expires {
            return tok
        }
        guard let refresh = tokenObj["refresh_token"] as? String, !refresh.isEmpty,
              let cDaten = try? Data(contentsOf: clientURL),
              let cRoot = try? JSONSerialization.jsonObject(with: cDaten) as? [String: Any] else {
            protokollieren?("Gmail-Token abgelaufen (neu anmelden mit: python3 05_Werkzeuge/Skripte/gmail_api.py auth)")
            return nil
        }
        let client = (cRoot["installed"] as? [String: Any]) ?? (cRoot["web"] as? [String: Any]) ?? cRoot
        guard let clientID = client["client_id"] as? String else { return nil }
        let clientSecret = (client["client_secret"] as? String) ?? ""

        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 6
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "refresh_token", value: refresh),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
        ]
        req.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        guard let (daten, antwort) = try? await URLSession.shared.data(for: req),
              (antwort as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: daten) as? [String: Any],
              let neu = obj["access_token"] as? String, !neu.isEmpty else {
            protokollieren?("Gmail-Token-Erneuerung fehlgeschlagen (ggf. gmail_api.py auth ausfuehren)")
            return nil
        }
        return neu
    }

    /// Nur-Lese-Rueckfall: sucht in vorhandenen *-gmail.md / *-gmail.json Abgleichen im Vault nach passenden Hinweisen.
    private static func vaultGmailAbgleichLesen(suchbegriffe: [String]) -> String? {
        guard !suchbegriffe.isEmpty else { return nil }
        let ordner = URL(fileURLWithPath: Einstellungen.shared.vaultPfad)
            .appendingPathComponent("05_Werkzeuge/Daten/abgleiche", isDirectory: true)
        guard let dateien = try? FileManager.default.contentsOfDirectory(at: ordner, includingPropertiesForKeys: nil) else {
            return nil
        }
        let gmailDateien = dateien
            .filter { $0.lastPathComponent.contains("gmail") && ($0.pathExtension == "md" || $0.pathExtension == "json") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        let kleinBegriffe = suchbegriffe.map { $0.lowercased() }
        var treffer: [String] = []
        for datei in gmailDateien.prefix(5) {
            guard let inhalt = try? String(contentsOf: datei, encoding: .utf8) else { continue }
            for zeile in inhalt.split(separator: "\n") {
                let s = String(zeile).trimmingCharacters(in: .whitespaces)
                let low = s.lowercased()
                if kleinBegriffe.contains(where: { low.contains($0) }) {
                    treffer.append(s)
                    if treffer.count >= 6 { break }
                }
            }
            if treffer.count >= 6 { break }
        }
        return treffer.isEmpty ? nil : String(treffer.joined(separator: "\n").prefix(1200))
    }

    /// Fuellt Titel, Art, Firma, Dossier, Teilnehmer und Thema in der Sitzung.
    static func einordnen(_ sitzung: Sitzung, terminUeberschreiben: Termin? = nil, hinweisText: String = "") async {
        let termin: Termin?
        if let vorgegeben = terminUeberschreiben {
            termin = vorgegeben
        } else {
            termin = await aktuellerTermin(zeitlimit: 5) { hinweis in
                Pipeline.protokoll(sitzung, "Einordnung: \(hinweis)")
            }
        }
        if let termin {
            sitzung.metaAktualisieren { m in
                m.kalenderTitel = termin.titel
                m.kalenderNotiz = String(termin.notiz.prefix(2000))
                m.teilnehmer = termin.teilnehmer
                if !termin.titel.isEmpty { m.titel = termin.titel }
            }
        }
        guard Einstellungen.shared.kiAnbieter != .aus else {
            sitzung.metaSpeichern()
            return
        }
        let mails = await emailHinweise(zu: termin) { hinweis in
            Pipeline.protokoll(sitzung, "Einordnung Mail: \(hinweis)")
        }
        let aktiveDossiers = dossiers()
        let appName = sitzung.metaSnapshot().app
        var prompt = """
        Ordne dieses Meeting ein. Antworte ausschliesslich mit einem JSON-Objekt mit den Feldern \
        titel, art (genau eines von: bewerbung, kunde, intern, sonstig), firma, dossier, teilnehmer (Liste von Strings), thema (ein Satz). \
        dossier ist genau ein unveraenderter Eintrag aus der Dossier-Liste oder leer (""). \
        Wichtig: Bei Unsicherheit oder wenn kein Dossier eindeutig zur Firma/Rolle passt, lasse dossier unbedingt leer ("").

        Meeting-App: \(appName)
        Kalendertitel: \(termin?.titel ?? "kein Termin gefunden")
        Kalender-Teilnehmer: \(termin?.teilnehmer.joined(separator: ", ") ?? "")
        Kalendernotiz: \(String((termin?.notiz ?? "").prefix(1500)))
        Ort oder Link: \(termin?.ort ?? "")
        E-Mail-Hinweise: \(mails.isEmpty ? "keine" : mails)

        Dossier-Liste (laufende Bewerbungen mit Gespraech/Termin/Interview):
        \(aktiveDossiers.joined(separator: "\n"))
        """
        if !hinweisText.isEmpty {
            prompt += "\n\nAuszug aus dem Gespraech:\n\(String(hinweisText.prefix(1200)))"
        }
        struct Ergebnis: Decodable {
            var titel: String?; var art: String?; var firma: String?
            var dossier: String?; var teilnehmer: [String]?; var thema: String?
        }
        do {
            let antwort = try await KI.frage(prompt, json: true)
            guard let data = KI.jsonAusschnitt(antwort) else {
                Pipeline.protokoll(sitzung, "Einordnung: Kein JSON in KI-Antwort: \(String(antwort.prefix(300)))")
                return
            }
            let e = try JSONDecoder().decode(Ergebnis.self, from: data)
            let erlaubteArten = Set(["bewerbung", "kunde", "intern", "sonstig"])
            let rohArt = (e.art ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let art = erlaubteArten.contains(rohArt) ? rohArt : "sonstig"
            let rohDossier = (e.dossier ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let gueltigesDossier = aktiveDossiers.contains(rohDossier) ? rohDossier : ""
            sitzung.metaAktualisieren { m in
                if let t = e.titel?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { m.titel = t }
                m.art = art
                m.firma = (e.firma ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                m.dossier = gueltigesDossier
                if let t = e.teilnehmer, !t.isEmpty { m.teilnehmer = t }
                m.thema = (e.thema ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } catch {
            Pipeline.protokoll(sitzung, "Einordnung fehlgeschlagen: \(error.localizedDescription)")
        }
    }
}
