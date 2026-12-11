import Carbon
import Foundation
import ServiceManagement

/// Globale Tastenkuerzel ueber Carbon RegisterEventHotKey (braucht keine Bedienungshilfen-Freigabe).
///   Control + Option + R  -> Aufnahme starten / beenden
///   Control + Option + P  -> Aufnahme pausieren / fortsetzen
final class Tastenkuerzel {
    static let shared = Tastenkuerzel()

    var beiStartStopp: (() -> Void)?
    var beiPauseFortsetzen: (() -> Void)?

    private var handlerRef: EventHandlerRef?
    private var hotKeyStartStopp: EventHotKeyRef?
    private var hotKeyPause: EventHotKeyRef?
    private let signatur: OSType = 0x54524B52 // "TRKR"

    private init() {}

    func aktualisieren(aktiv: Bool) {
        abmelden()
        guard aktiv else { return }
        anmelden()
    }

    private func anmelden() {
        var eventTyp = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }
                let instanz = Unmanaged<Tastenkuerzel>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    if hotKeyID.id == 1 {
                        instanz.beiStartStopp?()
                    } else if hotKeyID.id == 2 {
                        instanz.beiPauseFortsetzen?()
                    }
                }
                return noErr
            },
            1,
            &eventTyp,
            selfPtr,
            &handlerRef
        )
        guard status == noErr else { return }

        let modifier = UInt32(controlKey | optionKey)
        let id1 = EventHotKeyID(signature: signatur, id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_R), modifier, id1, GetApplicationEventTarget(), 0, &hotKeyStartStopp)

        let id2 = EventHotKeyID(signature: signatur, id: 2)
        RegisterEventHotKey(UInt32(kVK_ANSI_P), modifier, id2, GetApplicationEventTarget(), 0, &hotKeyPause)
    }

    func abmelden() {
        if let h = hotKeyStartStopp { UnregisterEventHotKey(h); hotKeyStartStopp = nil }
        if let h = hotKeyPause { UnregisterEventHotKey(h); hotKeyPause = nil }
        if let r = handlerRef { RemoveEventHandler(r); handlerRef = nil }
    }
}

/// Start bei Anmeldung ueber macOS SMAppService.mainApp.
enum Autostart {
    static var aktiv: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var statusText: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "Aktiv"
        case .requiresApproval: return "Bestaetigung in Systemeinstellungen > Anmeldeobjekte noetig"
        case .notRegistered, .notFound: return "Aus"
        @unknown default: return "Unbekannt"
        }
    }

    static func setzen(_ ein: Bool) throws {
        if ein {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
