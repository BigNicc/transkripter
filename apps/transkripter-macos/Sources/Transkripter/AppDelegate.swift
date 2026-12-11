import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let detector = MeetingDetector()
    private var fenster: [String: NSWindow] = [:]
    private var abos: Set<AnyCancellable> = []
    private var automatischGestartet = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        symbolAktualisieren()

        Aufnahme.shared.$laeuft.combineLatest(Aufnahme.shared.$pausiert)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.symbolAktualisieren() }
            .store(in: &abos)

        Tastenkuerzel.shared.beiStartStopp = { [weak self] in
            if Aufnahme.shared.laeuft {
                self?.stoppen()
            } else {
                self?.starten()
            }
        }
        Tastenkuerzel.shared.beiPauseFortsetzen = { [weak self] in
            self?.pauseUmschalten()
        }
        Tastenkuerzel.shared.aktualisieren(aktiv: Einstellungen.shared.tastenkuerzelAktiv)
        Einstellungen.shared.$tastenkuerzelAktiv
            .receive(on: RunLoop.main)
            .sink { Tastenkuerzel.shared.aktualisieren(aktiv: $0) }
            .store(in: &abos)

        detector.beiStart = { [weak self] meeting in
            guard Einstellungen.shared.autoStart, !Aufnahme.shared.laeuft else { return }
            self?.automatischGestartet = true
            Aufnahme.shared.starten(app: meeting.app)
            StartMitteilung.shared.zeigen(app: meeting.app, sprache: Einstellungen.shared.sprache) { [weak self] in
                self?.automatischGestartet = false
                self?.detector.aktuellesMeetingIgnorieren()
                Aufnahme.shared.abbrechen()
            }
        }
        detector.beiEnde = { [weak self] in
            guard self?.automatischGestartet == true, !Aufnahme.shared.pausiert else { return }
            self?.automatischGestartet = false
            StartMitteilung.shared.schliessen()
            Aufnahme.shared.stoppen()
        }
        detector.starten()
        Aufnahme.shared.offeneSitzungenNachholen()
    }

    private func symbolAktualisieren() {
        let symbol: String
        if !Aufnahme.shared.laeuft {
            symbol = "waveform"
        } else if Aufnahme.shared.pausiert {
            symbol = "pause.circle.fill"
        } else {
            symbol = "record.circle.fill"
        }
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Transkripter")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let a = Aufnahme.shared
        menu.addItem(withTitle: a.status, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let hinweisR = Einstellungen.shared.tastenkuerzelAktiv ? " (Ctrl+Opt+R)" : ""
        let hinweisP = Einstellungen.shared.tastenkuerzelAktiv ? " (Ctrl+Opt+P)" : ""
        if a.laeuft {
            menu.addItem(punkt((a.pausiert ? "Fortsetzen" : "Pause") + hinweisP, #selector(pauseUmschalten)))
            menu.addItem(punkt("Aufnahme beenden" + hinweisR, #selector(stoppen)))
        } else {
            menu.addItem(punkt("Aufnahme starten" + hinweisR, #selector(starten)))
        }
        menu.addItem(punkt("Live-Text zeigen", #selector(liveZeigen)))
        let sprache = Einstellungen.shared.sprache == "de-DE" ? "Deutsch" : "Englisch"
        menu.addItem(punkt("Sprache: \(sprache) (umschalten)", #selector(spracheUmschalten)))
        menu.addItem(.separator())
        menu.addItem(punkt("Sitzungen...", #selector(sitzungenZeigen)))
        menu.addItem(punkt("Sitzungen im Finder", #selector(ordnerOeffnen)))
        menu.addItem(punkt("Einstellungen...", #selector(einstellungenZeigen)))
        menu.addItem(.separator())
        menu.addItem(punkt("Beenden", #selector(beenden)))
    }

    private func punkt(_ titel: String, _ aktion: Selector) -> NSMenuItem {
        let p = NSMenuItem(title: titel, action: aktion, keyEquivalent: "")
        p.target = self
        return p
    }

    @objc private func starten() { automatischGestartet = false; Aufnahme.shared.starten(app: "Manuell") }
    @objc private func pauseUmschalten() { Aufnahme.shared.pauseUmschalten() }
    @objc private func stoppen() {
        automatischGestartet = false
        StartMitteilung.shared.schliessen()
        detector.aufnahmeWurdeManuellBeendet()
        Aufnahme.shared.stoppen()
    }
    @objc private func spracheUmschalten() {
        Einstellungen.shared.sprache = Einstellungen.shared.sprache == "de-DE" ? "en-US" : "de-DE"
    }
    @objc private func ordnerOeffnen() { NSWorkspace.shared.open(Einstellungen.sitzungsOrdner) }
    @objc private func liveZeigen() { zeige("Live-Text", NSHostingController(rootView: LiveAnsicht())) }
    @objc private func sitzungenZeigen() {
        zeige("Sitzungen", NSHostingController(rootView: SitzungenAnsicht()), groesse: NSSize(width: 920, height: 640))
    }
    @objc private func einstellungenZeigen() { zeige("Einstellungen", NSHostingController(rootView: EinstellungenAnsicht())) }
    @objc private func beenden() {
        Tastenkuerzel.shared.abmelden()
        if Aufnahme.shared.laeuft { Aufnahme.shared.stoppen() }
        // Kurz warten, damit die Audiodateien sauber geschlossen sind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
    }

    private func zeige(_ titel: String, _ inhalt: NSViewController, groesse: NSSize? = nil) {
        if fenster[titel] == nil {
            let w = NSWindow(contentViewController: inhalt)
            w.title = titel
            w.isReleasedWhenClosed = false
            if let groesse {
                w.setContentSize(groesse)
                w.center()
            }
            fenster[titel] = w
        }
        NSApp.activate(ignoringOtherApps: true)
        fenster[titel]?.makeKeyAndOrderFront(nil)
    }
}
