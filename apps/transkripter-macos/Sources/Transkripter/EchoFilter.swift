import Foundation

/// Filtert Lautsprecher-Echo, das ohne Kopfhoerer vom Systemton ins Mikrofon uebergesprochen hat.
/// Ergaenzt das Hardware-/OS-Voice-Processing von AVAudioEngine als zweite Schutzschicht auf Segment-Ebene.
enum EchoFilter {
    /// Entfernt "Ich"-Segmente, deren Woerter fast vollstaendig zeitnah (+/- 2,5 s) im "Gegenueber"-Kanal vorkommen.
    static func bereinigeDoppelte(_ segmente: [Segment]) -> [Segment] {
        guard Einstellungen.shared.echoUnterdrueckung else { return segmente }
        let gegenueber = segmente.filter { $0.sprecher == "Gegenueber" }
        guard !gegenueber.isEmpty else { return segmente }

        return segmente.filter { seg in
            guard seg.sprecher == "Ich" else { return true }
            return !istEcho(ichSegment: seg, gegenueberSegmente: gegenueber)
        }
    }

    /// Prueft ein einzelnes neues "Ich"-Segment gegen zeitnahe "Gegenueber"-Segmente (auch fuer Live-Text nutzbar).
    static func istEcho(ichSegment: Segment, gegenueberSegmente: [Segment]) -> Bool {
        let ichWoerter = woerter(ichSegment.text)
        guard !ichWoerter.isEmpty else { return false }

        // Sammle alle Woerter aus zeitlich ueberlappenden Gegenueber-Segmenten (+/- 2,5 s Fenster).
        var fremdWoerter = Set<String>()
        for g in gegenueberSegmente {
            let ueberlappt = g.ende >= ichSegment.start - 2.5 && g.start <= ichSegment.ende + 2.5
            guard ueberlappt else { continue }
            for w in woerter(g.text) { fremdWoerter.insert(w) }
        }
        guard !fremdWoerter.isEmpty else { return false }

        let treffer = ichWoerter.filter { fremdWoerter.contains($0) }.count
        let anteil = Double(treffer) / Double(ichWoerter.count)
        // Kurze Rueckmeldungen ("ja", "okay") nur entfernen, wenn exakter Gleichklang bei >= 3 Woertern
        // oder fast identischer Satz (ab 2 Woertern >= 80 %, ab 4 Woertern >= 65 %).
        if ichWoerter.count == 1 {
            return false
        }
        if ichWoerter.count <= 3 {
            return anteil >= 0.85
        }
        return anteil >= 0.65
    }

    private static func woerter(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }
}
