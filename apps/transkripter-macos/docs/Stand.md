# Stand Transkripter (2026-12-11, Version 0.2)

Eigene schlanke macOS-Menueleisten-App auf Basis von Anarlog (MIT). Code: Fork `~/Developer/transkripter` (github.com/BigNicc/transkripter), Ordner `apps/transkripter-macos`, Branch `transkripter`; installiert unter `~/Applications/Transkripter.app`. Arbeitsregeln: `../GEMINI.md`, urspruenglicher Auftrag: `archiv/Gemini-Auftrag-2026-12-11.md`.

## Laeuft nachweislich (auf diesem MacBook Air M5, 16 GB getestet)
- **Absturzsichere Aufnahme & Nachholen (Aufgabe 1 & 2)**: Mikrofon und Systemton in getrennten CAF-Dateien, Umwandlung nach m4a (mit automatischer Bitraten-Anpassung fuer 16 kHz und 48 kHz). Absturz-Wiederaufnahme (`--nachholen`) erfolgreich an abgebrochener CAF-Sitzung geprueft.
- **Einordnungs-Fehler behoben (Aufgabe 2b)**: `MeetingContext.einordnen` startet sofort parallel zur Aufnahme, blockiert nicht mehr an einem unbestaetigten Kalender-Dialog (5-s-Zeitlimit), protokolliert Fehler in `fehler.log` und wird beim Stopp vor `Pipeline.nachAufnahme` sauber abgewartet. `SystemtonRecorder` startet asynchron, damit eine offene Systemaudio-Freigabe weder Mikrofon noch Einordnung blockiert. Getestet mit 4-Sekunden-Probeaufnahme (`art: sonstig`, `ende` erhalten).
- **Meeting-Erkennung (Aufgabe 3)**: `--erkennung-test` 10/10 bestanden. Browser zaehlt nur noch bei bestaetigtem Meeting-Tab (`meet.google.com/<code...>`, `teams.microsoft.com`, `teams.live.com`, `app.zoom.us`); kein Fehlstart bei Diktat, Sprachnachricht oder fehlender Automation-Freigabe. AX-/Fenster-Pruefung fuer Zoom und Teams gegen Abbruch beim Stummschalten. Schwebende Mitteilung (`NSPanel`, ohne Fokusklau) mit Knopf "Nicht aufnehmen" und Unterdrueckung fuer dasselbe Meeting.
- **Lokale Modelle & API-Splitting (Aufgabe 4)**: `WhisperKit v1.1.1` (Core ML, Apple Neural Engine) als Swift-Paket integriert, Modelle liegen unter `~/Library/Application Support/Transkripter/Modelle/` und werden nach der Transkription sofort wieder entladen (`unloadModels()`). Einstellungen bieten kuratierte mehrsprachige Auswahl (DE+EN, kein Parakeet), eigenes Hugging-Face-Feld, Download mit Fortschrittsbalken und Entfernen. `AudioTeiler` teilt grosse Dateien an leisen Sprechpausen (`--teiler-test`: 10-Min-Datei in 5 Teile in 0,52 s, Zeitstempel exakt deckungsgleich). OpenAI (`gpt-transcribe`, 22-MB-Teilung, automatischer `verbose_json`/`json`-Rueckfall) und Gemini (`gemini-3.8-flash`, Inline <= 15 MB, Resumable Files API > 15 MB) umgesetzt.
- **Einordnung mit E-Mail-Hinweisen & Dossier-Filter (Aufgabe 5)**: `MeetingContext.emailHinweise` liest nur lesend ueber die Gmail-API (`~/.config/jobtopf-gmail/token.json`, kompatibel zu `05_Werkzeuge/Skripte/gmail_api.py`) mit Nur-Lese-Rueckfall auf Vault-Gmail-Abgleiche. Dossier-Liste filtert auf aktive Gespraeche/Termine/Interviews ohne Absagen/Verworfen/Hold (aktuell 14 von >400 Dossiers). `--einordnung-test` mit Claude Code bestanden: passender Termin (`govdigital eG - Manager KI-Plattform`) -> `art: bewerbung` + exaktes Dossier; unpassender Termin (Buchhaltung) -> `art: sonstig` + leeres Dossier.
- **Sitzungsfenster (Aufgabe 6)**: Eigenes Fenster "Sitzungen..." ueber die Menueleiste mit Suche, Liste (Titel, Datum, Art, Vault-Status), Ansicht fuer Zusammenfassung, Transkript und Details/Protokoll, manueller Bearbeitung von Titel/Art/Firma/Dossier, "Neu transkribieren" mit Anbieterwahl, "Zusammenfassen", "Ans Vault uebergeben" und "Im Finder".
- **Feinschliff (Aufgabe 7)**:
  - Pause und Fortsetzen in Menueleiste, Live-Fenster und per Tastenkuerzel (`--audio-test`: 1,2 s Aufnahme + 1,2 s Pause + 1,2 s Aufnahme = exakt 2,40 s Audiodauer).
  - Echounterdrueckung ohne Kopfhoerer zweistufig: Apple Voice Processing AEC in `AVAudioEngine` (mit minimalem Ducking, auf M5 bei 48 kHz aktiv getestet) plus `EchoFilter` fuer etwaiges Uebersprechen auf Segment-Ebene (`--echo-test` bestanden).
  - Start bei Anmeldung ueber `SMAppService.mainApp` in den Einstellungen.
  - App-Icon (`Support/AppIcon.icns`) erzeugt und ins App-Bundle eingebunden.
  - Globale Tastenkuerzel ueber Carbon `RegisterEventHotKey` (ohne Bedienungshilfen-Freigabe): `Ctrl+Opt+R` (Start/Stopp) und `Ctrl+Opt+P` (Pause/Fortsetzen).
  - Begriffsliste (Eigennamen/Fachbegriffe) in den Einstellungen, eingebunden in Zusammenfassungs- und Transkriptions-Prompts.

## Messwerte lokale Modelle (10 Min. deutsches Interview, MacBook Air M5, 16 GB)

Testdatei: `2026-12-11 17-05 Test/mikrofon.m4a` (600,0 s, Deutsch). Alle Werte gemessen mit `/usr/bin/time -l`:

| Anbieter / Modell | Laufzeit (10 Min. Audio) | Max-RSS | Peak-Footprint | Speicher auf Platte | Bewertung |
| --- | --- | --- | --- | --- | --- |
| Apple Speech (`SpeechAnalyzer`) | 5,2 s | 23 MB | 8 MB | Systemmodell | Extrem schnell (ideal fuer Live-Text), aber haeufigere Hoerfehler bei Fachbegriffen |
| **WhisperKit `large-v3_turbo_954MB`** (Standard) | **143,1 s** (Erstlauf inkl. Download/CoreML: 289 s) | **325 MB** | **283 MB** | 1,0 GB | **Aktueller Standard** (32-Layer-Decoder aus aelterem Export, sehr sparsam im RAM, aber langsamer als das echte 4-Layer-Turbo) |
| **WhisperKit `large-v3-v20240930_turbo_632MB`** | **38,5 s** (Erstlauf inkl. Download/CoreML: 216 s) | **278 MB** | **180 MB** | 624 MB | **Schnellste starke Option**: echtes 4-Layer Large-v3-Turbo (3,7x schneller als 954 MB), < 7 % des 4-GB-RAM-Limits |
| WhisperKit `large-v3-v20240930_turbo` (FP16) | nicht vermessen | — | — | ~1,6 GB | Echtes 4-Layer Large-v3-Turbo unquantisiert (in den Einstellungen ladbar) |
| WhisperKit `small (216 MB)` | 44,1 s (Erstlauf: 86,5 s) | 166 MB | 196 MB | 211 MB | Langsamer als 4-Layer-Turbo (12-Layer-Decoder) und spuerbar mehr Wortfehler auf Deutsch |

Begruendung der Wahl: **WhisperKit (`argmaxinc/whisperkit-coreml`, Standard `openai_whisper-large-v3-v20240930_turbo_632MB`)** laeuft als natives Swift-Paket ueber Core ML direkt auf der Apple Neural Engine, benoetigt keine externen Binaries, bleibt mit ~278 MB Max-RSS weit unter dem 3-4-GB-Limit, wird nach jeder Sitzung sofort entladen und transkribiert 10 Minuten Audio in unter 40 Sekunden in deutlich besserer deutscher Qualitaet als `small` oder Apple Speech.

## Gebaut, aber noch von Nicolas im Alltag zu pruefen
- Echte Probe-Meetings in Zoom, Teams und Google Meet (inkl. Stummschalten, Automation-Freigabe fuer Browser-Tabs und Bedienungshilfen-Freigabe fuer AX-Fensterpruefung).
- Live-Aufrufe gegen OpenAI API und Gemini API (im Schluesselbund sind derzeit keine API-Schluessel hinterlegt).
- Live-Abruf von Gmail-Hinweisen (sobald `~/.config/jobtopf-gmail/token.json` per `gmail_api.py auth` eingerichtet ist).
- Eine lange Aufnahme ueber 30 Minuten sowie die finale Vault-Uebergabe an Claude nach Anpassung des Skills `interview-notes` (macht Claude).

## Format-Aenderungen (Hinweis fuer Claude / Skill `interview-notes`)
- Das Schema von `meta.json` ist unveraendert geblieben.
- Neu moeglicher Wert fuer `meta.art`: `"abgebrochen"` (wenn Nicolas bei der automatischen Start-Mitteilung auf "Nicht aufnehmen" klickt; `vaultStatus` steht dann auf `"nicht noetig"`).
- Ordnernamen erhalten bei Kollision innerhalb derselben Minute Sekunden (`yyyy-MM-dd HH-mm-ss App`), damit bestehende Sitzungen nie ueberschrieben werden.
