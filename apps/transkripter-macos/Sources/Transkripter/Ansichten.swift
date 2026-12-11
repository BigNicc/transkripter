import AppKit
import SwiftUI

struct LiveAnsicht: View {
    @ObservedObject var aufnahme = Aufnahme.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle()
                    .fill(aufnahme.laeuft ? (aufnahme.pausiert ? Color.orange : Color.red) : Color.secondary.opacity(0.4))
                    .frame(width: 9, height: 9)
                Text(aufnahme.status).font(.headline)
                Spacer()
                if aufnahme.laeuft {
                    Button(aufnahme.pausiert ? "Fortsetzen" : "Pause") {
                        aufnahme.pauseUmschalten()
                    }
                    .controlSize(.small)
                    Button("Beenden") {
                        aufnahme.stoppen()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                } else {
                    Button("Aufnahme starten") {
                        aufnahme.starten(app: "Manuell")
                    }
                    .controlSize(.small)
                }
            }
            Divider()
            ScrollViewReader { leser in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if aufnahme.zeilen.isEmpty && aufnahme.vorlaeufigIch.isEmpty && aufnahme.vorlaeufigGegenueber.isEmpty {
                            Text("Noch kein Live-Text.")
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                        }
                        ForEach(Array(aufnahme.zeilen.enumerated()), id: \.offset) { _, zeile in
                            Text(zeile).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !aufnahme.vorlaeufigGegenueber.isEmpty {
                            Text("Gegenueber: " + aufnahme.vorlaeufigGegenueber).foregroundStyle(.secondary)
                        }
                        if !aufnahme.vorlaeufigIch.isEmpty {
                            Text("Ich: " + aufnahme.vorlaeufigIch).foregroundStyle(.secondary)
                        }
                        Color.clear.frame(height: 1).id("ende")
                    }
                }
                .onChange(of: aufnahme.zeilen.count) { leser.scrollTo("ende") }
            }
        }
        .padding()
        .frame(minWidth: 460, minHeight: 340)
    }
}

struct EinstellungenAnsicht: View {
    @ObservedObject var e = Einstellungen.shared
    @ObservedObject var modelle = ModellVerwalter.shared
    @State private var openaiKey = Schluesselbund.lesen("openai") ?? ""
    @State private var geminiKey = Schluesselbund.lesen("gemini") ?? ""
    @State private var schluesselHinweis = ""
    @State private var autostart = Autostart.aktiv
    @State private var autostartHinweis = Autostart.statusText

    var body: some View {
        Form {
            Section("Aufnahme & System") {
                Toggle("Bei Zoom, Teams und Browser-Meetings automatisch starten", isOn: $e.autoStart)
                Picker("Sprache der Sitzung", selection: $e.sprache) {
                    Text("Deutsch").tag("de-DE")
                    Text("Englisch").tag("en-US")
                }
                Stepper("Ende nach \(Int(e.endeNachSekunden)) s ohne Signal", value: $e.endeNachSekunden, in: 20...600, step: 10)
                Toggle("Echounterdrueckung fuer Meetings ohne Kopfhoerer", isOn: $e.echoUnterdrueckung)
                Toggle("Globale Tastenkuerzel (Ctrl+Opt+R Start/Stopp, Ctrl+Opt+P Pause)", isOn: $e.tastenkuerzelAktiv)
                Toggle("Bei Anmeldung automatisch starten", isOn: $autostart)
                    .onChange(of: autostart) { _, neu in
                        do {
                            try Autostart.setzen(neu)
                            autostartHinweis = Autostart.statusText
                        } catch {
                            autostartHinweis = "Fehler: \(error.localizedDescription)"
                            autostart = Autostart.aktiv
                        }
                    }
                Text("Anmeldeobjekt: \(autostartHinweis)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Transkription") {
                Picker("Live-Text", selection: $e.liveAnbieter) {
                    ForEach(LiveAnbieter.allCases) { Text($0.titel).tag($0) }
                }
                Picker("Transkript nach dem Meeting", selection: $e.transkriptAnbieter) {
                    ForEach(TranskriptAnbieter.allCases) { Text($0.titel).tag($0) }
                }
                TextField("OpenAI-Transkriptmodell", text: $e.openaiTranskriptModell)
            }

            Section("Lokale Modelle (Hugging Face / WhisperKit)") {
                ForEach(LokalesModellInfo.auswahl) { info in
                    let ausgewaehlt = e.lokalesModell == info.id
                    let installiert = modelle.istInstalliert(info.id)
                    let laedtDieses = modelle.ladeModellID == info.id
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Button {
                                e.lokalesModell = info.id
                            } label: {
                                Image(systemName: ausgewaehlt ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(ausgewaehlt ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.titel).font(.body.weight(ausgewaehlt ? .semibold : .regular))
                                Text(info.beschreibung).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()

                            if laedtDieses {
                                ProgressView(value: modelle.fortschritt)
                                    .frame(width: 90)
                                Text("\(Int(modelle.fortschritt * 100)) %")
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 36, alignment: .trailing)
                            } else if installiert {
                                Text(modelle.ordnerGroesseText(info.id) ?? "Geladen")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                                Button("Entfernen") {
                                    modelle.modellEntfernen(info.id)
                                }
                                .controlSize(.small)
                            } else {
                                Button("Laden (\(info.groesseHinweis))") {
                                    e.lokalesModell = info.id
                                    Task { try? await modelle.herunterladen(info.id) }
                                }
                                .controlSize(.small)
                                .disabled(modelle.ladeModellID != nil)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack {
                    TextField("Eigenes Hugging-Face-Modell (Variante oder repo:variante)", text: $e.lokalesModell)
                    Button("Laden") {
                        Task { try? await modelle.herunterladen(e.lokalesModell) }
                    }
                    .controlSize(.small)
                    .disabled(modelle.ladeModellID != nil || e.lokalesModell.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Ordner") {
                        NSWorkspace.shared.open(Einstellungen.modellOrdner)
                    }
                    .controlSize(.small)
                }

                if !modelle.statusText.isEmpty {
                    Text(modelle.statusText)
                        .font(.caption)
                        .foregroundStyle(modelle.fehlerText == nil ? Color.secondary : Color.red)
                }
                if let fehler = modelle.fehlerText {
                    Text(fehler)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("KI fuer Einordnung und Zusammenfassung") {
                Picker("Anbieter", selection: $e.kiAnbieter) {
                    ForEach(KIAnbieter.allCases) { Text($0.titel).tag($0) }
                }
                TextField("Gemini-Modell", text: $e.geminiModell)
                TextField("OpenAI-Textmodell", text: $e.openaiTextModell)
                TextField("Claude-Modell", text: $e.claudeModell)
                TextField("Pfad zu Claude Code", text: $e.claudePfad)
                HStack {
                    SecureField("OpenAI-Schluessel", text: $openaiKey)
                        .onSubmit { schluesselSpeichern() }
                    Button("Speichern") { schluesselSpeichern() }
                        .controlSize(.small)
                }
                HStack {
                    SecureField("Gemini-Schluessel", text: $geminiKey)
                        .onSubmit { schluesselSpeichern() }
                    Button("Speichern") { schluesselSpeichern() }
                        .controlSize(.small)
                }
                if !schluesselHinweis.isEmpty {
                    Text(schluesselHinweis).font(.caption).foregroundStyle(.green)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Begriffsliste (Eigennamen, Firmen, Fachbegriffe)")
                        .font(.subheadline)
                    TextEditor(text: $e.begriffsliste)
                        .font(.body)
                        .frame(height: 68)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    Text("Fliesst in Zusammenfassung sowie OpenAI-/Gemini-Transkription ein.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Vault") {
                TextField("Pfad zum Bewerbungs-Vault", text: $e.vaultPfad)
                Toggle("Bewerbungsgespraeche automatisch von Claude ins Vault legen lassen", isOn: $e.vaultUebergabeAutomatisch)
            }

            Section("macOS-Freigaben") {
                HStack {
                    Text("Bedienungshilfen (Zoom/Teams-Fenster beim Stummschalten): \(MeetingFensterPruefung.bedienungshilfenErlaubt ? "Erlaubt" : "Fehlt")")
                        .font(.caption)
                    Spacer()
                    Button("Oeffnen") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    .controlSize(.small)
                }
                HStack {
                    Text("Automation (Browser-Tabs fuer Google Meet/Teams/Zoom)")
                        .font(.caption)
                    Spacer()
                    Button("Oeffnen") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    .controlSize(.small)
                }
                HStack {
                    Text("Kalender (Termin-Zuordnung) & Systemaudio")
                        .font(.caption)
                    Spacer()
                    Button("Kalender") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    .controlSize(.small)
                    Button("Systemaudio") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 640, height: 780)
        .onAppear {
            autostart = Autostart.aktiv
            autostartHinweis = Autostart.statusText
        }
    }

    private func schluesselSpeichern() {
        Schluesselbund.schreiben("openai", openaiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        Schluesselbund.schreiben("gemini", geminiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        schluesselHinweis = "Im macOS-Schluesselbund gespeichert."
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            schluesselHinweis = ""
        }
    }
}
