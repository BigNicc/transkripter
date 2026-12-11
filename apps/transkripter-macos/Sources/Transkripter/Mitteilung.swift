import AppKit
import SwiftUI

/// Schwebende Mitteilung oben rechts beim automatischen Aufnahmestart mit Knopf "Nicht aufnehmen".
/// Nutzt ein nicht-aktivierendes NSPanel (wie Anarlog notification-macos), braucht keine Mitteilungs-Freigabe
/// und nimmt Zoom/Teams/Browser nicht den Fokus weg.
final class StartMitteilung {
    static let shared = StartMitteilung()
    private var panel: NSPanel?
    private var schliessTimer: Timer?

    func zeigen(app: String, sprache: String, beiAblehnen: @escaping () -> Void) {
        DispatchQueue.main.async {
            self.schliessen()

            let inhalt = MitteilungAnsicht(
                app: app,
                sprache: sprache == "de-DE" ? "Deutsch" : "Englisch",
                beiAblehnen: { [weak self] in
                    self?.schliessen()
                    beiAblehnen()
                },
                beiSchliessen: { [weak self] in
                    self?.schliessen()
                }
            )
            let host = NSHostingController(rootView: inhalt)
            host.view.frame = NSRect(x: 0, y: 0, width: 350, height: 96)

            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 350, height: 96),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.contentViewController = host

            if let bildschirm = NSScreen.main ?? NSScreen.screens.first {
                let sichtbar = bildschirm.visibleFrame
                let x = sichtbar.maxX - 350 - 16
                let y = sichtbar.maxY - 96 - 16
                p.setFrameOrigin(NSPoint(x: x, y: y))
            }

            p.orderFrontRegardless()
            self.panel = p

            self.schliessTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
                self?.schliessen()
            }
        }
    }

    func schliessen() {
        DispatchQueue.main.async {
            self.schliessTimer?.invalidate()
            self.schliessTimer = nil
            self.panel?.orderOut(nil)
            self.panel = nil
        }
    }
}

private struct MitteilungAnsicht: View {
    let app: String
    let sprache: String
    let beiAblehnen: () -> Void
    let beiSchliessen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text("Aufnahme gestartet")
                    .font(.headline)
                Text("\(app) (\(sprache))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Nicht aufnehmen") {
                beiAblehnen()
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)
            Button(action: beiSchliessen) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Mitteilung schliessen")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 350, height: 96)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }
}
