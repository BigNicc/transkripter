import AppKit
import SwiftUI

/// Fenster "Sitzungen": Liste aller aufgenommenen Sitzungen mit Ansicht von Transkript und Zusammenfassung,
/// manueller Aenderung von Art/Dossier, "Neu transkribieren" mit Anbieterwahl und "Ans Vault uebergeben".
struct SitzungenAnsicht: View {
    @State private var sitzungen: [Sitzung] = []
    @State private var ausgewaehlteID: String?
    @State private var suchtext = ""

    private var gefiltert: [Sitzung] {
        let q = suchtext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return sitzungen }
        return sitzungen.filter { s in
            let m = s.metaSnapshot()
            return m.titel.lowercased().contains(q)
                || m.firma.lowercased().contains(q)
                || m.art.lowercased().contains(q)
                || m.dossier.lowercased().contains(q)
                || m.app.lowercased().contains(q)
                || m.id.lowercased().contains(q)
        }
    }

    private var aktuelleSitzung: Sitzung? {
        sitzungen.first { $0.metaSnapshot().id == ausgewaehlteID }
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    TextField("Suchen...", text: $suchtext)
                        .textFieldStyle(.roundedBorder)
                    Button(action: neuLaden) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Sitzungen neu laden")
                }
                .padding(8)
                Divider()
                List(gefiltert, id: \.ordner.path, selection: $ausgewaehlteID) { s in
                    SitzungZeile(meta: s.metaSnapshot())
                        .tag(s.metaSnapshot().id)
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 360)
        } detail: {
            if let s = aktuelleSitzung {
                SitzungDetailAnsicht(sitzung: s, beiAenderung: neuLaden)
                    .id(s.ordner.path)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Sitzung auswaehlen")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("\(sitzungen.count) Sitzungen vorhanden")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 880, minHeight: 580)
        .onAppear { neuLaden() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            neuLaden()
        }
        .onReceive(Aufnahme.shared.$status) { status in
            if status == "Bereit" { neuLaden() }
        }
    }

    private func neuLaden() {
        let geladen = Sitzung.alleSitzungen()
        sitzungen = geladen
        if ausgewaehlteID == nil || !geladen.contains(where: { $0.metaSnapshot().id == ausgewaehlteID }) {
            ausgewaehlteID = geladen.first?.metaSnapshot().id
        }
    }
}

private struct SitzungZeile: View {
    let meta: SitzungsMeta

    private static let datumForm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy HH:mm"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(meta.titel)
                .font(.headline)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(Self.datumForm.string(from: meta.start))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                ArtPlakette(art: meta.art)
            }
            HStack(spacing: 6) {
                Text(meta.app)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if !meta.firma.isEmpty {
                    Text(meta.firma)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if meta.vaultStatus == "uebergeben" {
                    Text("Im Vault")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

private struct ArtPlakette: View {
    let art: String

    private var farbe: Color {
        switch art {
        case "bewerbung": return .blue
        case "kunde": return .purple
        case "intern": return .teal
        case "sonstig": return .gray
        case "abgebrochen": return .orange
        default: return .secondary
        }
    }

    private var text: String {
        switch art {
        case "bewerbung": return "Bewerbung"
        case "kunde": return "Kunde"
        case "intern": return "Intern"
        case "sonstig": return "Sonstig"
        case "abgebrochen": return "Abgebrochen"
        default: return "Unbekannt"
        }
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(farbe.opacity(0.16), in: Capsule())
            .foregroundStyle(farbe)
    }
}

private struct SitzungDetailAnsicht: View {
    let sitzung: Sitzung
    let beiAenderung: () -> Void

    enum Reiter: String, CaseIterable, Identifiable {
        case zusammenfassung = "Zusammenfassung"
        case transkript = "Transkript"
        case details = "Details & Protokoll"
        var id: String { rawValue }
    }

    @State private var reiter: Reiter = .zusammenfassung
    @State private var titel: String = ""
    @State private var art: String = "unbekannt"
    @State private var firma: String = ""
    @State private var dossier: String = ""
    @State private var vaultStatus: String = "offen"
    @State private var verfuegbareDossiers: [String] = []
    @State private var anbieterWahl: TranskriptAnbieter = .appleSpeechDatei
    @State private var aktionLaeuft = false
    @State private var aktionStatus = ""
    @State private var gespeichertHinweis = false
    @State private var transkriptInhalt = ""
    @State private var zusammenfassungInhalt = ""
    @State private var protokollInhalt = ""
    @State private var vaultBerichtInhalt = ""

    private let artOptionen = ["bewerbung", "kunde", "intern", "sonstig", "unbekannt"]
    private let transkriptAnbieterOptionen: [TranskriptAnbieter] = [
        .appleSpeechDatei, .whisperLokal, .openai, .gemini,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            kopfBereich
                .padding(14)
            Divider()
            aktionsLeiste
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $reiter) {
                    ForEach(Reiter.allCases) { r in
                        Text(r.rawValue).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                inhaltBereich
            }
            .padding(14)
        }
        .onAppear { datenLaden() }
    }

    private var kopfBereich: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TextField("Titel", text: $titel)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3.weight(.semibold))
                Button("Speichern") {
                    metadatenSpeichern()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                if gespeichertHinweis {
                    Text("Gespeichert")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 12) {
                Picker("Art", selection: $art) {
                    ForEach(artOptionen, id: \.self) { a in
                        Text(artLabel(a)).tag(a)
                    }
                }
                .frame(width: 180)

                TextField("Firma", text: $firma)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)

                Picker("Dossier", selection: $dossier) {
                    Text("(kein Dossier)").tag("")
                    ForEach(dossierOptionen, id: \.self) { d in
                        Text(d).tag(d)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var dossierOptionen: [String] {
        var liste = verfuegbareDossiers
        if !dossier.isEmpty, !liste.contains(dossier) {
            liste.insert(dossier, at: 0)
        }
        return liste
    }

    private var aktionsLeiste: some View {
        HStack(spacing: 10) {
            Picker("Anbieter", selection: $anbieterWahl) {
                ForEach(transkriptAnbieterOptionen) { a in
                    Text(a.titel).tag(a)
                }
            }
            .labelsHidden()
            .frame(width: 240)

            Button("Neu transkribieren") {
                neuTranskribierenStarten()
            }
            .disabled(aktionLaeuft)

            Button("Zusammenfassen") {
                zusammenfassenStarten()
            }
            .disabled(aktionLaeuft || Einstellungen.shared.kiAnbieter == .aus)

            Button("Ans Vault uebergeben") {
                vaultUebergabeStarten()
            }
            .disabled(aktionLaeuft)

            Spacer()

            if aktionLaeuft {
                ProgressView()
                    .controlSize(.small)
                Text(aktionStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if !aktionStatus.isEmpty {
                Text(aktionStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button("Im Finder") {
                NSWorkspace.shared.open(sitzung.ordner)
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private var inhaltBereich: some View {
        switch reiter {
        case .zusammenfassung:
            ScrollView {
                if zusammenfassungInhalt.isEmpty {
                    Text("Noch keine Zusammenfassung vorhanden.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                } else {
                    Text(zusammenfassungInhalt)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .font(.body)
                }
            }
        case .transkript:
            ScrollView {
                if transkriptInhalt.isEmpty {
                    Text("Noch kein Transkript vorhanden.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                } else {
                    Text(transkriptInhalt)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .font(.body)
                }
            }
        case .details:
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    let m = sitzung.metaSnapshot()
                    GroupBox("Metadaten") {
                        VStack(alignment: .leading, spacing: 4) {
                            detailZeile("Ordner", sitzung.ordner.lastPathComponent)
                            detailZeile("App", m.app)
                            detailZeile("Sprache", m.sprache)
                            detailZeile("Vault-Status", vaultStatus)
                            if !m.teilnehmer.isEmpty {
                                detailZeile("Teilnehmer", m.teilnehmer.joined(separator: ", "))
                            }
                            if !m.thema.isEmpty {
                                detailZeile("Thema", m.thema)
                            }
                            if !m.kalenderTitel.isEmpty {
                                detailZeile("Kalender", m.kalenderTitel)
                            }
                            detailZeile("Mikrofon-Audio", dateiInfo(sitzung.mikroDatei))
                            detailZeile("Systemton-Audio", dateiInfo(sitzung.systemDatei))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }

                    if !vaultBerichtInhalt.isEmpty {
                        GroupBox("Vault-Uebergabe") {
                            Text(vaultBerichtInhalt)
                                .textSelection(.enabled)
                                .font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(4)
                        }
                    }

                    if !protokollInhalt.isEmpty {
                        GroupBox("Fehler- und Hinweisprotokoll (fehler.log)") {
                            Text(protokollInhalt)
                                .textSelection(.enabled)
                                .font(.system(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(4)
                        }
                    }
                }
            }
        }
    }

    private func detailZeile(_ schluessel: String, _ wert: String) -> some View {
        HStack(alignment: .top) {
            Text(schluessel + ":")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 120, alignment: .leading)
            Text(wert)
                .font(.caption)
                .textSelection(.enabled)
        }
    }

    private func dateiInfo(_ url: URL) -> String {
        guard FileManager.default.fileExists(atPath: url.path),
              let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = attr[.size] as? Int64 else { return "nicht vorhanden" }
        let kb = Double(bytes) / 1024
        if kb >= 1024 { return String(format: "%.1f MB", kb / 1024) }
        return String(format: "%.0f KB", kb)
    }

    private func artLabel(_ a: String) -> String {
        switch a {
        case "bewerbung": return "Bewerbung"
        case "kunde": return "Kunde"
        case "intern": return "Intern"
        case "sonstig": return "Sonstig"
        default: return "Unbekannt"
        }
    }

    private func datenLaden() {
        let m = sitzung.metaSnapshot()
        titel = m.titel
        art = artOptionen.contains(m.art) ? m.art : "unbekannt"
        firma = m.firma
        dossier = m.dossier
        vaultStatus = m.vaultStatus
        verfuegbareDossiers = MeetingContext.dossiers()
        if Einstellungen.shared.transkriptAnbieter != .liveUebernehmen {
            anbieterWahl = Einstellungen.shared.transkriptAnbieter
        }
        dateienNeuLesen()
    }

    private func dateienNeuLesen() {
        transkriptInhalt = (try? String(contentsOf: sitzung.transkriptDatei, encoding: .utf8)) ?? ""
        zusammenfassungInhalt = (try? String(contentsOf: sitzung.zusammenfassungDatei, encoding: .utf8)) ?? ""
        protokollInhalt = (try? String(contentsOf: sitzung.ordner.appendingPathComponent("fehler.log"), encoding: .utf8)) ?? ""
        vaultBerichtInhalt = (try? String(contentsOf: sitzung.ordner.appendingPathComponent("Vault-Uebergabe.md"), encoding: .utf8)) ?? ""
        vaultStatus = sitzung.metaSnapshot().vaultStatus
    }

    private func metadatenSpeichern() {
        let sauberTitel = titel.trimmingCharacters(in: .whitespacesAndNewlines)
        let sauberFirma = firma.trimmingCharacters(in: .whitespacesAndNewlines)
        sitzung.metaAktualisieren { m in
            if !sauberTitel.isEmpty { m.titel = sauberTitel }
            m.art = art
            m.firma = sauberFirma
            m.dossier = dossier
        }
        gespeichertHinweis = true
        beiAenderung()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            gespeichertHinweis = false
        }
    }

    private func neuTranskribierenStarten() {
        guard let t = transcriber(fuer: anbieterWahl) else { return }
        metadatenSpeichern()
        aktionLaeuft = true
        aktionStatus = "Transkribiere (\(anbieterWahl.titel)) ..."
        Task {
            await Pipeline.neuTranskribieren(sitzung, mit: t)
            await MainActor.run {
                dateienNeuLesen()
                aktionLaeuft = false
                aktionStatus = "Transkript aktualisiert"
                reiter = .transkript
            }
        }
    }

    private func zusammenfassenStarten() {
        metadatenSpeichern()
        aktionLaeuft = true
        aktionStatus = "Erstelle Zusammenfassung ..."
        Task {
            await Pipeline.zusammenfassen(sitzung)
            await MainActor.run {
                dateienNeuLesen()
                aktionLaeuft = false
                aktionStatus = "Zusammenfassung aktualisiert"
                reiter = .zusammenfassung
            }
        }
    }

    private func vaultUebergabeStarten() {
        metadatenSpeichern()
        aktionLaeuft = true
        aktionStatus = "Uebergebe ans Vault (Claude) ..."
        Task {
            await Pipeline.vaultUebergabe(sitzung)
            await MainActor.run {
                dateienNeuLesen()
                aktionLaeuft = false
                aktionStatus = vaultStatus == "uebergeben" ? "Ans Vault uebergeben" : "Uebergabe fehlgeschlagen (siehe Protokoll)"
                beiAenderung()
            }
        }
    }
}
