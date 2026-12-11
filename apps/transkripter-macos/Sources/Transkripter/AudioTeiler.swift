import AVFoundation
import Foundation

/// Ein Abschnitt einer aufgeteilten Audiodatei mit Start-Zeitversatz in Sekunden.
struct AudioTeil {
    let url: URL
    let startSekunden: Double
    let dauerSekunden: Double
    let temporaereDatei: Bool
}

/// Teilt grosse Audiodateien (z. B. ueber 25 MB bei OpenAI) an leisen Sprechpausen in m4a-Teile,
/// damit API-Limits eingehalten und Zeitstempel sauber zusammengesetzt werden koennen.
enum AudioTeiler {
    /// Teilt `datei` nur dann auf, wenn die Dateigroesse `maxBytes` ueberschreitet.
    /// Rueckgabe enthaelt ggf. temporaere Dateien; Aufrufer ruft danach `aufraeumen(_:)` auf.
    static func teilenFallsNoetig(_ datei: URL, maxBytes: Int) throws -> [AudioTeil] {
        let groesse = ((try? FileManager.default.attributesOfItem(atPath: datei.path)[.size] as? Int) ?? 0)
        let audio = try AVAudioFile(forReading: datei)
        let sampleRate = audio.processingFormat.sampleRate
        let gesamtDauer = sampleRate > 0 ? Double(audio.length) / sampleRate : 0

        guard groesse > maxBytes, gesamtDauer > 5 else {
            return [AudioTeil(url: datei, startSekunden: 0, dauerSekunden: gesamtDauer, temporaereDatei: false)]
        }

        // Ziel-Teildauer konservativ (82 % der Maximalgroesse), damit AAC-Teile sicher unter maxBytes bleiben.
        let teileAnzahl = max(2, Int(ceil(Double(groesse) / (Double(maxBytes) * 0.82))))
        let zielDauer = gesamtDauer / Double(teileAnzahl)

        // Energieprofil in 100-ms-Fenstern bestimmen, um leise Sprechpausen fuer Schnitte zu finden.
        let fensterSek = 0.1
        let rmsFenster = try energieProfil(datei: datei, fensterSekunden: fensterSek)
        let schnittPunkte = findeSchnittPunkte(
            rmsFenster: rmsFenster,
            fensterSekunden: fensterSek,
            gesamtDauer: gesamtDauer,
            zielDauer: zielDauer
        )

        let tempOrdner = FileManager.default.temporaryDirectory
            .appendingPathComponent("transkripter-teile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempOrdner, withIntermediateDirectories: true)

        var teile: [AudioTeil] = []
        let grenzen = [0.0] + schnittPunkte + [gesamtDauer]
        for i in 0..<(grenzen.count - 1) {
            let start = grenzen[i]
            let ende = grenzen[i + 1]
            guard ende - start > 0.2 else { continue }
            let ziel = tempOrdner.appendingPathComponent(String(format: "teil_%03d.m4a", i))
            try ausschnittExportieren(quelle: datei, startSek: start, endeSek: ende, zielM4A: ziel)
            teile.append(AudioTeil(url: ziel, startSekunden: start, dauerSekunden: ende - start, temporaereDatei: true))
        }
        return teile
    }

    static func aufraeumen(_ teile: [AudioTeil]) {
        let ordner = Set(teile.filter(\.temporaereDatei).map { $0.url.deletingLastPathComponent() })
        for o in ordner {
            try? FileManager.default.removeItem(at: o)
        }
    }

    /// Berechnet RMS-Lautstaerke je Fenster ohne die ganze Datei in den RAM zu laden.
    static func energieProfil(datei: URL, fensterSekunden: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: datei)
        let format = file.processingFormat
        let framesProFenster = max(1, AVAudioFrameCount(format.sampleRate * fensterSekunden))
        guard let puffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: framesProFenster) else { return [] }
        var werte: [Float] = []
        werte.reserveCapacity(Int(file.length / AVAudioFramePosition(framesProFenster)) + 1)

        while file.framePosition < file.length {
            let verbleibend = AVAudioFrameCount(min(AVAudioFramePosition(framesProFenster), file.length - file.framePosition))
            try file.read(into: puffer, frameCount: verbleibend)
            guard puffer.frameLength > 0, let kanaele = puffer.floatChannelData else { break }
            let anzahl = Int(puffer.frameLength)
            let ptr = kanaele[0]
            var quadratSumme: Float = 0
            for i in 0..<anzahl {
                let v = ptr[i]
                quadratSumme += v * v
            }
            werte.append(sqrt(quadratSumme / Float(anzahl)))
        }
        return werte
    }

    /// Sucht in einem Suchbereich vor jedem Zielzeitpunkt die leiseste zusammenhaengende Pause (300 ms).
    static func findeSchnittPunkte(rmsFenster: [Float], fensterSekunden: Double,
                                   gesamtDauer: Double, zielDauer: Double) -> [Double] {
        guard !rmsFenster.isEmpty, zielDauer > 1 else { return [] }
        var schnitte: [Double] = []
        var aktuell = 0.0
        while aktuell + zielDauer < gesamtDauer - 2.0 {
            let ziel = aktuell + zielDauer
            let suchBreite = min(30.0, zielDauer * 0.25)
            let vonIdx = max(Int((aktuell + 1.0) / fensterSekunden), Int((ziel - suchBreite) / fensterSekunden))
            let bisIdx = min(rmsFenster.count - 2, Int(ziel / fensterSekunden))
            var besterIdx = max(vonIdx, min(bisIdx, rmsFenster.count - 1))
            if vonIdx < bisIdx {
                var besteEnergie = Float.greatestFiniteMagnitude
                for idx in vonIdx...bisIdx {
                    // Mittel ueber 3 Fenster (300 ms), damit echte Sprechpausen statt einzelner Null-Durchgaenge gewaehlt werden.
                    let a = max(0, idx - 1)
                    let b = min(rmsFenster.count - 1, idx + 1)
                    var summe: Float = 0
                    for j in a...b { summe += rmsFenster[j] }
                    let mittel = summe / Float(b - a + 1)
                    if mittel < besteEnergie {
                        besteEnergie = mittel
                        besterIdx = idx
                    }
                }
            }
            let punkt = Double(besterIdx) * fensterSekunden
            guard punkt > aktuell + 1.0 else { break }
            schnitte.append(punkt)
            aktuell = punkt
        }
        return schnitte
    }

    /// Schneidet [startSek, endeSek] aus einer Audiodatei und wandelt das Teilstueck in AAC/m4a um.
    private static func ausschnittExportieren(quelle: URL, startSek: Double, endeSek: Double, zielM4A: URL) throws {
        let eingang = try AVAudioFile(forReading: quelle)
        let format = eingang.processingFormat
        let startFrame = AVAudioFramePosition(max(0, startSek * format.sampleRate))
        let endeFrame = min(eingang.length, AVAudioFramePosition(endeSek * format.sampleRate))
        guard endeFrame > startFrame else { throw TranskriptFehler.text("Leerer Audio-Ausschnitt") }

        let tempCAF = zielM4A.deletingPathExtension().appendingPathExtension("caf")
        defer { try? FileManager.default.removeItem(at: tempCAF) }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            let ausgang = try AVAudioFile(forWriting: tempCAF, settings: settings,
                                          commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            eingang.framePosition = startFrame
            let blockGroesse: AVAudioFrameCount = 32768
            guard let puffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockGroesse) else {
                throw TranskriptFehler.text("Audiopuffer konnte nicht angelegt werden")
            }
            var verbleibend = endeFrame - startFrame
            while verbleibend > 0 {
                let lesen = AVAudioFrameCount(min(AVAudioFramePosition(blockGroesse), verbleibend))
                try eingang.read(into: puffer, frameCount: lesen)
                if puffer.frameLength == 0 { break }
                try ausgang.write(from: puffer)
                verbleibend -= AVAudioFramePosition(puffer.frameLength)
            }
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        let bitrate = format.sampleRate <= 24000 ? "32000" : "64000"
        p.arguments = ["-f", "m4af", "-d", "aac", "-b", bitrate, tempCAF.path, zielM4A.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let p2 = Process()
            p2.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
            p2.arguments = ["-f", "m4af", "-d", "aac", tempCAF.path, zielM4A.path]
            p2.standardOutput = FileHandle.nullDevice
            p2.standardError = FileHandle.nullDevice
            try p2.run()
            p2.waitUntilExit()
            guard p2.terminationStatus == 0 else {
                throw TranskriptFehler.text("Audio-Ausschnitt konnte nicht nach m4a umgewandelt werden")
            }
        }
    }
}
