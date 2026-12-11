# Transkripter: Arbeitsanleitung fuer Gemini, Claude und andere Agenten

Transkripter ist Nicolas' schlanke macOS-Menueleisten-App auf Basis von Anarlog: Meetings in Zoom, Teams und Google Meet automatisch aufnehmen, live mitschreiben, transkribieren (Apple Speech, WhisperKit lokal, OpenAI, Gemini), zusammenfassen und Bewerbungsgespraeche ans Bewerbungs-Vault uebergeben.

## Wo was liegt (seit 2026-12-11)

- Repo: Fork von Anarlog, `~/Developer/transkripter`, Remote `origin` = github.com/BigNicc/transkripter, `upstream` = github.com/fastrepl/anarlog.
- Gearbeitet wird nur im Branch `transkripter` und nur in `apps/transkripter-macos/`. Dateien von Anarlog ausserhalb dieses Ordners nicht aendern, damit Upstream-Updates konfliktfrei hereinkommen. `enterprise/` nie verwenden (keine MIT-Lizenz).
- Anarlog-Vorlagen zum Uebertragen liegen jetzt direkt im selben Repo: Meeting-Erkennung `crates/detect/src/`, Systemton `crates/audio-actual/src/speaker/macos.rs`, Apple Speech `crates/transcribe-speechanalyzer/swift-lib/src/lib.swift`, Echounterdrueckung `crates/aec`. Erst dort nachsehen, dann nach Swift uebertragen statt neu zu erfinden.
- Stand und Messwerte: `docs/Stand.md` (nach jeder Aufgabe aktuell halten). Urspruenglicher Auftrag mit Aufgaben 1 bis 7: `docs/archiv/Gemini-Auftrag-2026-12-11.md` (erledigt, nur zur Information).
- Sitzungen der App: `~/Library/Application Support/Transkripter/Sitzungen/<Datum Uhrzeit App>/` (`meta.json`, `mikrofon.m4a`, `systemton.m4a`, `Transkript.md`, `segmente.json`, `Zusammenfassung.md`, `fehler.log`).

## Bauen und pruefen

- Kein Xcode, nur Command Line Tools (Swift 6.3, macOS 27, SDK 26.4). Swift Package mit WhisperKit.
- `Scripts/build.sh` baut nach `build/Transkripter.app`; `Scripts/build.sh --install` kopiert nach `~/Applications` und startet die App (nur auf Wunsch von Nicolas).
- Ohne Oberflaeche: `build/Transkripter.app/Contents/MacOS/Transkripter --diagnose`, `--transkribiere <Datei> de-DE` sowie die Testschalter aus `Diagnose.swift`.

## Regeln

1. Sprache Deutsch, keine Emojis.
2. Sitzungsordner und Aufnahmen nie loeschen, nichts versenden.
3. API-Schluessel nur im Schluesselbund (Dienst `de.miga.transkripter`), nie in Dateien, Commits oder Ausgaben.
4. macOS-Freigaben (Mikrofon, Systemaudio, Kalender, Automation, Bedienungshilfen) erteilt Nicolas selbst.
5. Ins Bewerbungs-Vault schreibt nur Claude (Skill `interview-notes`); die App uebergibt nur.
6. Commits nur im Branch `transkripter`, kleine Schritte, aussagekraeftige Nachrichten. Pushen nur auf Wunsch von Nicolas.
7. Upstream holen: `git fetch upstream && git merge upstream/main` im Branch `main`, dann `main` in `transkripter` mergen.

## Offen (siehe `docs/Stand.md`)

- Echte Meetings in Zoom, Teams und Google Meet pruefen.
- OpenAI- und Gemini-API live testen (Schluessel traegt Nicolas ein).
- Gmail-Hinweise live, sobald das Token eingerichtet ist.
- Lange Aufnahme ueber 30 Minuten und Vault-Uebergabe nach Anpassung des Skills `interview-notes` (Claude).
