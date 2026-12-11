# Auftrag fuer Gemini: App "Transkripter" fertig bauen

Start: Wechsle zuerst in den Code-Ordner `~/Developer/Transkripter`, lies dort alle Dateien unter `Sources/Transkripter`, fuehre `Scripts/build.sh` und `build/Transkripter.app/Contents/MacOS/Transkripter --diagnose` aus und beginne dann mit Aufgabe 2b. Arbeite die Aufgaben der Reihe nach ab und halte nach jeder Aufgabe `Stand.md` in diesem Ordner aktuell.

Du arbeitest an "Transkripter", einer schlanken macOS-Menueleisten-App von Nicolas. Sie ersetzt Anarlog fuer seine Zwecke: Meetings automatisch aufnehmen, live mitschreiben, transkribieren, zusammenfassen und Bewerbungsgespraeche ans Bewerbungs-Vault uebergeben. Das Grundgeruest steht und kompiliert. Deine Aufgabe ist, es Schritt fuer Schritt fertig zu bauen und jeden Schritt zu pruefen.

## Wo was liegt

- Code: `~/Developer/Transkripter` (dort arbeiten, nicht in iCloud; dieser Ordner hier enthaelt nur Auftrag und Stand).
- Bauen: `Scripts/build.sh`, bauen und installieren: `Scripts/build.sh --install`. Es gibt kein Xcode auf dem Mac, nur die Command Line Tools (Swift 6.3, macOS 27, SDK 26.4). Also Swift Package, kein Xcode-Projekt.
- Pruefen ohne Oberflaeche: `build/Transkripter.app/Contents/MacOS/Transkripter --diagnose` und `... --transkribiere <Datei> de-DE`.
- Vorlage zum Nachlesen: Anarlog-Quellcode unter `~/Developer/anarlog-recherche/anarlog` (MIT-Lizenz ausser `enterprise/`, diesen Ordner nicht verwenden). Wichtige Stellen:
  - Meeting-Erkennung: `crates/detect/src/` (`list/macos.rs`, `zoom.rs`, `meeting_ax/`, `mic/`)
  - Systemton-Aufnahme: `crates/audio-actual/src/speaker/macos.rs`
  - Apple Speech: `crates/transcribe-speechanalyzer/swift-lib/src/lib.swift`
  - Echounterdrueckung: `crates/aec`
- Sitzungen der App: `~/Library/Application Support/Transkripter/Sitzungen/<Datum Uhrzeit App>/` mit `meta.json`, `mikrofon.m4a`, `systemton.m4a`, `Transkript.md`, `segmente.json`, `Zusammenfassung.md`, `fehler.log`.

## Aufbau des Codes (Sources/Transkripter)

Basis ist Anarlog (MIT, Lizenztext in `Drittlizenzen/`). Anarlog ist in Rust geschrieben und laesst sich auf diesem Mac nicht bauen, deshalb sind die noetigen Teile nach Swift uebertragen: Meeting-Erkennung, Systemton-Tap und die Apple-Speech-Anbindung (dieser Teil ist auch bei Anarlog Swift). Wenn du etwas Neues brauchst, sieh zuerst im Anarlog-Code nach, wie es dort geloest ist, und uebertrage es, statt es neu zu erfinden.

| Datei | Aufgabe | Stand 2026-12-11 |
| --- | --- | --- |
| `MeetingDetector.swift` | fragt alle 3 s ab, ob Zoom, Teams oder ein Browser mit Meeting-Tab das Mikrofon nutzt | Abfrage getestet; Start und Ende im echten Meeting und Tab-Abfrage ungetestet |
| `AudioRecorder.swift` | Mikrofon und Systemton in zwei CAF-Dateien, nach Stopp Umwandlung in m4a | echte Probeaufnahme gelaufen |
| `AppleSpeech.swift` | Apple Speech live je Kanal und aus Datei | beides getestet (Deutsch) |
| `Transcriber.swift` | Anbieter nach dem Meeting: Apple Speech, OpenAI, Gemini, lokal (leer) | Apple Speech getestet; OpenAI und Gemini ungetestet, lokal fehlt |
| `MeetingContext.swift` | Kalendertermin lesen, per KI Art, Firma, Dossier, Teilnehmer, Thema bestimmen | KI-Einordnung gelaufen, aber noch nie mit passendem Kalendertermin; E-Mail fehlt |
| `LLM.swift` | KI-Anbieter: Claude Code (`claude -p`), Gemini API, OpenAI API | Claude getestet, die anderen nicht |
| `Pipeline.swift` | nach der Aufnahme: Transkript, Zusammenfassung, Vault-Uebergabe an Claude | Transkript und Zusammenfassung getestet, Vault-Uebergabe nicht |
| `Aufnahme.swift` | steuert Start, Live-Text, Stopp, holt offene Sitzungen nach Absturz nach | Start und Stopp getestet, Nachholen nicht |
| `AppDelegate.swift`, `Ansichten.swift` | Menueleiste, Live-Fenster, Einstellungen | App startet stabil, Fenster nicht durchgeklickt |
| `Diagnose.swift` | `--diagnose`, `--transkribiere`, `--testlauf <mikro> <system> [live]`, `--probeaufnahme <s>` | getestet |

Hinweis: Das installierte Claude Code ist alt (2.0.29) und fragt ohne Angabe ein abgeschaltetes Modell an. Deshalb gibt die App das Modell fest mit (`Einstellungen.claudeModell`).

## Regeln

1. Sprache: Deutsch in Oberflaeche, Kommentaren und Antworten. Keine Emojis.
2. Schlank bleiben. Nicht nachbauen: Konten, Cloud-Sync, Abos, Telemetrie, Notiz-Editor, Vorlagen, Chat, Kalender schreiben, Mobil, Windows, Linux, Slack, CRM, Plugins, Updater. Wenn eine Funktion nicht in der Aufgabenliste steht, nicht bauen.
3. Speicher: Der Mac ist ein MacBook Air M5 mit 16 GB. Lokale Modelle duerfen hoechstens 3 bis 4 GB Arbeitsspeicher belegen. Kein Modell dauerhaft geladen halten, wenn keine Aufnahme laeuft.
4. Nichts loeschen: Aufnahmen und Sitzungsordner nie loeschen oder ueberschreiben. Anarlog und seine Daten nicht anfassen.
5. Vault: Im Bewerbungs-Vault schreibst du nichts. Das macht Claude ueber `Pipeline.vaultUebergabe`. Du darfst dort nur lesen.
6. Schluessel: API-Schluessel traegt Nicolas selbst in den Einstellungen ein. Nie in Dateien schreiben oder ausgeben.
7. Modellnamen fuer OpenAI und Gemini nicht raten, sondern in der aktuellen Dokumentation nachsehen.
8. Freigaben von macOS (Mikrofon, Systemaudio, Kalender, Automation) erteilt Nicolas. Sag ihm, wann welcher Dialog kommt.
9. Nach jedem Schritt: bauen, pruefen, kurz sagen, was getestet ist und was nicht. Nichts als fertig melden, was nicht gelaufen ist.

## Aufgaben in dieser Reihenfolge

### 1. Erledigt: erste echte Aufnahme
Probeaufnahme mit abgespieltem Interview-Ton lief durch (Systemton, Live-Text, Zusammenfassung). Noch pruefen: Mikrofonkanal mit gesprochener Sprache, Fenster "Live-Text" und "Einstellungen" durchklicken, eine Aufnahme ueber 30 Minuten.

### 2. Erledigt: absturzsicher aufnehmen
Aufnahme laeuft in CAF, Umwandlung nach Stopp, offene Sitzungen werden beim Start nachgeholt. Noch pruefen: App waehrend einer Aufnahme hart beenden (`pkill -9`) und neu starten.

### 2b. Offener Fehler: Einordnung blieb in der Probeaufnahme auf "unbekannt"
In der Probeaufnahme (25 s, ueber `open -n ~/Applications/Transkripter.app --args --probeaufnahme 25`) stand danach `art: unbekannt` in `meta.json`, obwohl die Zusammenfassung per Claude lief. Ursache ungeklaert. Verdacht: Der Kalender-Dialog blockiert `MeetingContext.einordnen`, oder die Aufnahme wurde beendet, bevor die Antwort da war, und `Pipeline.nachAufnahme` hat `meta.json` danach ueberschrieben. Finde die Ursache, behebe sie und stelle sicher, dass die Einordnung auch bei sehr kurzen Aufnahmen ankommt.

### 3. Meeting-Erkennung zuverlaessig machen
- Browser nur dann als Meeting werten, wenn ein Tab auf `meet.google.com`, `teams.microsoft.com`, `teams.live.com` oder `app.zoom.us` offen ist (AppleScript fuer Chrome, Safari, Arc, Edge; braucht Automation-Freigabe).
- Ende richtig erkennen: Stummschalten darf die Aufnahme nicht beenden. Bei Zoom und Teams zusaetzlich pruefen, ob das Meeting-Fenster noch da ist (siehe Anarlog `meeting_ax`).
- Beim automatischen Start eine Mitteilung zeigen mit Knopf "Nicht aufnehmen".
- Test: je ein Probe-Meeting in Zoom, Teams und Google Meet. Start innerhalb von 10 s, kein Fehlstart bei Diktat oder Sprachnachricht, Ende innerhalb der eingestellten Zeit.

### 4. Modelle selbst waehlen, auch lokale von Hugging Face
- `LokalerTranscriber` bauen. Vorschlag: WhisperKit als Swift-Paket (Core ML, Neural Engine). Pruefe Alternativen, die Deutsch und Englisch gut koennen und unter 4 GB bleiben, und begruende die Wahl mit Messwerten auf diesem Mac (Zeit fuer 10 Minuten Audio, Arbeitsspeicher).
- In den Einstellungen: Liste verfuegbarer Modelle, Herunterladen mit Fortschritt, Auswahl. Modelle unter `~/Library/Application Support/Transkripter/Modelle/`.
- Nicolas fand Parakeet schlecht. Nicht als Standard setzen.
- OpenAI- und Gemini-Transkription testen. Dateien ueber der API-Grenze (OpenAI 25 MB) vorher an Sprechpausen teilen und Zeitstempel wieder zusammensetzen.

### 5. Einordnung des Meetings verbessern
- `MeetingContext.emailHinweise` fuellen: passende Mails zum Termin (Einladung, Absender, Betreff, Teilnehmer). Im Vault gibt es `05_Werkzeuge/Skripte/gmail_api.py` (nur lesend), sieh dir an, wie es aufgerufen wird.
- Einordnung testen mit einem Termin, der zu einem Dossier passt, und einem, der zu keinem passt. Bei Unsicherheit `dossier` leer lassen.
- Die Dossier-Liste ist lang (ueber 400). Nur Dossiers mit Status Gespraech, Termin oder Interview mitgeben (Statuszeile in `Stellenanzeige.md`).

### 6. Sitzungsfenster
Ein Fenster "Sitzungen": Liste aller Sitzungen mit Titel, Datum, Art. Je Sitzung: Transkript und Zusammenfassung ansehen, Art und Dossier von Hand aendern, "Neu transkribieren" mit Anbieterwahl, "Ans Vault uebergeben" (ruft `Pipeline.vaultUebergabe`).

### 7. Feinschliff
- Pause und Fortsetzen.
- Ohne Kopfhoerer landet der Lautsprecherton auch im Mikrofon und erscheint doppelt. Loesung pruefen (Echounterdrueckung wie Anarlog `crates/aec` oder Voice Processing von AVAudioEngine).
- Start bei Anmeldung (SMAppService), App-Icon, Tastenkuerzel fuer Start und Stopp.
- Begriffsliste (Eigennamen), die in den KI-Prompt der Zusammenfassung einfliesst.

## Was Claude macht, nicht du
- Den Vault-Skill `interview-notes` so anpassen, dass er Transkripter-Sitzungen liest.
- Die Vault-Uebergabe testen und freischalten.
Wenn du dafuer etwas am Format von `meta.json` oder am Sitzungsordner aenderst, schreib es in `Stand.md` in diesem Ordner.
