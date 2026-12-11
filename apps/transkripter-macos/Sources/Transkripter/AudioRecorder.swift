import AVFoundation
import CoreAudio

enum AufnahmeFehler: Error, LocalizedError {
    case coreAudio(String, OSStatus)
    case format(String)
    var errorDescription: String? {
        switch self {
        case .coreAudio(let was, let status): return "\(was) fehlgeschlagen (Core Audio \(status))"
        case .format(let was): return was
        }
    }
}

/// CAF mit 16-Bit-PCM schreiben. Bleibt auch lesbar, wenn die App mitten in der Aufnahme abstuerzt.
private func rohDatei(_ url: URL, format: AVAudioFormat) throws -> AVAudioFile {
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: format.sampleRate,
        AVNumberOfChannelsKey: Int(format.channelCount),
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
    ]
    return try AVAudioFile(forWriting: url, settings: settings, commonFormat: format.commonFormat,
                           interleaved: format.isInterleaved)
}

/// Nimmt das Mikrofon auf (Kanal "Ich"), optional mit Apple Voice Processing zur Echounterdrueckung ohne Kopfhoerer.
final class MikroRecorder {
    private var engine = AVAudioEngine()
    private var datei: AVAudioFile?
    private let schloss = NSLock()
    private var _pausiert = false
    private(set) var format: AVAudioFormat?
    private(set) var voiceProcessingAktiv = false
    /// Wird fuer jeden Puffer aufgerufen (fuer den Live-Text). Laeuft auf dem Audio-Thread.
    var beiPuffer: ((AVAudioPCMBuffer) -> Void)?

    var pausiert: Bool {
        get { schloss.lock(); defer { schloss.unlock() }; return _pausiert }
        set { schloss.lock(); _pausiert = newValue; schloss.unlock() }
    }

    func starten(ziel: URL, echoUnterdrueckung: Bool = true) throws {
        engine = AVAudioEngine()
        voiceProcessingAktiv = false
        let eingang = engine.inputNode
        if echoUnterdrueckung {
            do {
                try eingang.setVoiceProcessingEnabled(true)
                // Minimales Ducking, damit Stimmen anderer Teilnehmer in Zoom/Teams nicht leiser geregelt werden.
                eingang.voiceProcessingOtherAudioDuckingConfiguration = .init(
                    enableAdvancedDucking: false,
                    duckingLevel: .min
                )
                voiceProcessingAktiv = true
            } catch {
                voiceProcessingAktiv = false
            }
        }
        let f = eingang.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0 else { throw AufnahmeFehler.format("Kein Mikrofon gefunden") }
        format = f
        datei = try rohDatei(ziel, format: f)
        pausiert = false
        eingang.installTap(onBus: 0, bufferSize: 4096, format: f) { [weak self] puffer, _ in
            guard let self, !self.pausiert else { return }
            try? self.datei?.write(from: puffer)
            self.beiPuffer?(puffer)
        }
        engine.prepare()
        try engine.start()
    }

    func stoppen() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        datei = nil
        pausiert = false
    }
}

/// Nimmt den gesamten Systemton auf (Kanal "Gegenueber") ueber einen Core-Audio-Tap.
/// Gleicher Weg wie Anarlog (crates/audio-actual/src/speaker/macos.rs): globaler Mono-Tap
/// in einem privaten Sammelgeraet. Braucht die Freigabe "Systemaudio aufnehmen".
final class SystemtonRecorder {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var geraetID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var datei: AVAudioFile?
    private let queue = DispatchQueue(label: "de.miga.transkripter.systemton")
    private let startQueue = DispatchQueue(label: "de.miga.transkripter.systemton.start")
    private let schloss = NSLock()
    private var abgebrochen = false
    private var laeuftGeraet = false
    private var _pausiert = false
    private(set) var format: AVAudioFormat?
    var beiPuffer: ((AVAudioPCMBuffer) -> Void)?

    var pausiert: Bool {
        get { schloss.lock(); defer { schloss.unlock() }; return _pausiert }
        set { schloss.lock(); _pausiert = newValue; schloss.unlock() }
    }

    /// Startet den Systemton-Tap asynchron auf eigenem Thread, weil AudioDeviceStart bei offener
    /// Systemaudio-Freigabe blockieren kann. Ruft `fertig` mit Format oder Fehler auf.
    func startenAsynchron(ziel: URL, fertig: @escaping (Result<AVAudioFormat, Error>) -> Void) {
        schloss.lock()
        abgebrochen = false
        schloss.unlock()
        startQueue.async { [weak self] in
            guard let self else { return }
            do {
                let f = try self.startenSynchron(ziel: ziel)
                self.schloss.lock()
                let warAbgebrochen = self.abgebrochen
                self.schloss.unlock()
                if warAbgebrochen {
                    self.stoppenIntern()
                    return
                }
                fertig(.success(f))
            } catch {
                fertig(.failure(error))
            }
        }
    }

    private func startenSynchron(ziel: URL) throws -> AVAudioFormat {
        let beschreibung = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        beschreibung.uuid = UUID()
        beschreibung.isPrivate = true
        beschreibung.muteBehavior = .unmuted
        var lokaleTapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(beschreibung, &lokaleTapID)
        guard status == noErr else { throw AufnahmeFehler.coreAudio("Systemton-Tap anlegen", status) }

        guard var asbd: AudioStreamBasicDescription = CoreAudioAbfrage.wert(
            lokaleTapID, kAudioTapPropertyFormat, start: AudioStreamBasicDescription()),
            let f = AVAudioFormat(streamDescription: &asbd)
        else {
            AudioHardwareDestroyProcessTap(lokaleTapID)
            throw AufnahmeFehler.format("Format des Systemtons nicht lesbar")
        }

        let sammel: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Transkripter Systemton",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: beschreibung.uuid.uuidString]],
        ]
        var lokaleGeraetID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(sammel as CFDictionary, &lokaleGeraetID)
        guard status == noErr else {
            AudioHardwareDestroyProcessTap(lokaleTapID)
            throw AufnahmeFehler.coreAudio("Sammelgeraet anlegen", status)
        }

        let lokaleDatei = try rohDatei(ziel, format: f)
        var lokaleProcID: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&lokaleProcID, lokaleGeraetID, queue) { [weak self] _, eingang, _, _, _ in
            guard let self, !self.pausiert,
                  let puffer = AVAudioPCMBuffer(pcmFormat: f, bufferListNoCopy: eingang, deallocator: nil),
                  puffer.frameLength > 0 else { return }
            try? self.datei?.write(from: puffer)
            self.beiPuffer?(puffer)
        }
        guard status == noErr else {
            AudioHardwareDestroyAggregateDevice(lokaleGeraetID)
            AudioHardwareDestroyProcessTap(lokaleTapID)
            throw AufnahmeFehler.coreAudio("Aufnahme-Callback anlegen", status)
        }

        schloss.lock()
        if abgebrochen {
            schloss.unlock()
            if let lokaleProcID { AudioDeviceDestroyIOProcID(lokaleGeraetID, lokaleProcID) }
            AudioHardwareDestroyAggregateDevice(lokaleGeraetID)
            AudioHardwareDestroyProcessTap(lokaleTapID)
            throw AufnahmeFehler.format("Systemton-Start abgebrochen")
        }
        tapID = lokaleTapID
        geraetID = lokaleGeraetID
        procID = lokaleProcID
        format = f
        queue.sync { self.datei = lokaleDatei }
        schloss.unlock()

        status = AudioDeviceStart(lokaleGeraetID, lokaleProcID)
        guard status == noErr else {
            stoppenIntern()
            throw AufnahmeFehler.coreAudio("Systemton starten", status)
        }
        schloss.lock()
        laeuftGeraet = true
        schloss.unlock()
        return f
    }

    func stoppen() {
        schloss.lock()
        abgebrochen = true
        let aktiv = laeuftGeraet
        schloss.unlock()
        // Datei sofort schliessen, auch falls AudioDeviceStart noch auf einen Systemdialog wartet.
        queue.sync { self.datei = nil }
        if aktiv {
            stoppenIntern()
        }
    }

    private func stoppenIntern() {
        schloss.lock()
        let g = geraetID
        let p = procID
        let t = tapID
        geraetID = AudioObjectID(kAudioObjectUnknown)
        procID = nil
        tapID = AudioObjectID(kAudioObjectUnknown)
        laeuftGeraet = false
        schloss.unlock()

        if g != kAudioObjectUnknown, let p { AudioDeviceStop(g, p) }
        queue.sync { self.datei = nil }
        if g != kAudioObjectUnknown {
            if let p { AudioDeviceDestroyIOProcID(g, p) }
            AudioHardwareDestroyAggregateDevice(g)
        }
        if t != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(t) }
    }
}
