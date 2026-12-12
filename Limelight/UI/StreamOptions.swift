import AVFoundation
import UIKit
import VideoToolbox

/// What this device can decode and display, used to limit the stream options on offer.
struct DeviceCapabilities {
    let supportsHEVC: Bool
    let supportsAV1: Bool
    let supportsPyroWave: Bool
    let supportsHDR: Bool
    let maximumFramesPerSecond: Int
    /// The display's native size in pixels, landscape.
    let displaySize: (width: Int, height: Int)

    @MainActor static var current: DeviceCapabilities {
        let hevc = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let screen = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first
        let native = screen?.nativeBounds.size ?? CGSize(width: 1920, height: 1080)
        return DeviceCapabilities(
            supportsHEVC: hevc,
            supportsAV1: VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1),
            supportsPyroWave: PyroWaveDecoder.isSupported(),
            supportsHDR: hevc && AVPlayer.eligibleForHDRPlayback,
            maximumFramesPerSecond: screen?.maximumFramesPerSecond ?? 60,
            displaySize: (Int(max(native.width, native.height)), Int(min(native.width, native.height)))
        )
    }

    var maximumResolutionDimension: Int { supportsHEVC ? 8192 : 4096 }
}

enum ResolutionPreset: Hashable, CaseIterable {
    case p720, p1080, p1440, p2160, matchDisplay, custom

    var title: String {
        switch self {
        case .p720: "720p"
        case .p1080: "1080p"
        case .p1440: "1440p"
        case .p2160: "4K"
        case .matchDisplay: String(localized: "Match Display")
        case .custom: String(localized: "Custom")
        }
    }

    func size(on device: DeviceCapabilities) -> (width: Int, height: Int)? {
        switch self {
        case .p720: (1280, 720)
        case .p1080: (1920, 1080)
        case .p1440: (2560, 1440)
        case .p2160: (3840, 2160)
        case .matchDisplay: device.displaySize
        case .custom: nil
        }
    }

    static func matching(width: Int, height: Int, on device: DeviceCapabilities) -> ResolutionPreset {
        allCases.first { preset in
            guard let size = preset.size(on: device) else { return false }
            return size.width == width && size.height == height
        } ?? .custom
    }

    static func shortTitle(width: Int, height: Int, on device: DeviceCapabilities) -> String {
        let preset = matching(width: width, height: height, on: device)
        return preset == .custom ? "\(width)×\(height)" : preset.title
    }
}

/// Matches the CODEC_PREF values in TemporarySettings.h.
enum CodecPreference: Int32, CaseIterable, Identifiable {
    case automatic = 0, h264 = 1, hevc = 2, av1 = 3, pyroWave = 4

    var id: Int32 { rawValue }

    var title: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .av1: "AV1"
        case .pyroWave: "PyroWave"
        }
    }

    func isSupported(on device: DeviceCapabilities) -> Bool {
        switch self {
        case .automatic, .h264: true
        case .hevc: device.supportsHEVC
        case .av1: device.supportsAV1
        case .pyroWave: device.supportsPyroWave
        }
    }
}

enum AudioChannels: Int32, CaseIterable, Identifiable {
    case stereo = 2, surround51 = 6, surround71 = 8

    var id: Int32 { rawValue }

    var title: String {
        switch self {
        case .stereo: String(localized: "Stereo")
        case .surround51: String(localized: "5.1 Surround")
        case .surround71: String(localized: "7.1 Surround")
        }
    }
}

/// Matches OnScreenControlsLevel in OnScreenControls.h.
enum OnScreenControlsMode: Int, CaseIterable, Identifiable {
    case off = 0, automatic = 1, simple = 2, full = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .automatic: String(localized: "Automatic")
        case .simple: String(localized: "Simple")
        case .full: String(localized: "Full")
        }
    }
}

enum Bitrate {
    /// Slider notches in kbps.
    static let steps: [Int32] = [
        500, 1000, 1500, 2000, 2500, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10000,
        12000, 15000, 18000, 20000, 30000, 40000, 50000, 60000, 70000, 80000, 100000,
        120000, 150000,
    ]

    /// The usual notches plus PyroWave's. PyroWave codes every frame on its own, so it needs far more.
    static let allSteps: [Int32] = steps + [200000, 250000, 300000, 400000, 500000, 600000, 800000, 1000000]

    static func steps(for codec: CodecPreference) -> [Int32] {
        codec == .pyroWave ? allSteps : steps
    }

    static func stepIndex(for kbps: Int32, in steps: [Int32] = steps) -> Int {
        steps.firstIndex { kbps <= $0 } ?? steps.count - 1
    }

    /// The default bitrate for a resolution, frame rate and codec. For the usual codecs it follows
    /// Moonlight Qt's streamingpreferences.cpp. For PyroWave it follows the codec author's guide:
    /// about 220 Mbps for 1080p60 and 290 Mbps above that, growing with the frame rate.
    static func recommended(width: Int, height: Int, fps: Int, codec: CodecPreference = .automatic) -> Int32 {
        if codec == .pyroWave {
            let base: Double = width * height <= 1920 * 1080 ? 220_000 : 290_000
            return Int32((base * Double(fps) / 60 / 10_000).rounded() * 10_000)
        }

        // Bitrate doesn't scale linearly beyond 60 FPS
        let frameRateFactor = (fps <= 60 ? Double(fps) : (Double(fps) / 60).squareRoot() * 60) / 30
        let table: [(pixels: Double, factor: Double)] = [
            (640 * 360, 1), (854 * 480, 2), (1280 * 720, 5),
            (1920 * 1080, 10), (2560 * 1440, 20), (3840 * 2160, 40),
        ]

        let pixels = Double(width * height)
        let resolutionFactor: Double
        if let upper = table.firstIndex(where: { pixels <= $0.pixels }) {
            if upper == 0 || pixels == table[upper].pixels {
                resolutionFactor = table[upper].factor
            } else {
                let lo = table[upper - 1], hi = table[upper]
                resolutionFactor = (pixels - lo.pixels) / (hi.pixels - lo.pixels) * (hi.factor - lo.factor) + lo.factor
            }
        } else {
            resolutionFactor = table[table.count - 1].factor
        }

        let kbps = (resolutionFactor * frameRateFactor).rounded() * 1000
        return Int32(min(kbps, 100_000))
    }

    static func formatted(_ kbps: Int32) -> String {
        (Double(kbps) / 1000).formatted(.number.precision(.fractionLength(0...1)))
    }
}

/// The current audio output, for saying what a profile's channel setting will sound like.
@Observable
final class AudioRoute {
    private(set) var outputName = ""
    private(set) var maxChannels = 2
    private(set) var isSpatial = false

    @ObservationIgnored private var observer: NSObjectProtocol?

    init() {
        try? AVAudioSession.sharedInstance().setSupportsMultichannelContent(true)
        update()
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.update()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func update() {
        let session = AVAudioSession.sharedInstance()
        outputName = session.currentRoute.outputs.first?.portName ?? ""
        maxChannels = session.maximumOutputNumberOfChannels
        isSpatial = SpatialAudioRenderer.isSpatialAudioActive()
    }

    /// What a profile set to `channels` will play on this output, or nil for stereo.
    func summary(for channels: AudioChannels) -> String? {
        guard channels != .stereo, !outputName.isEmpty else { return nil }
        if isSpatial {
            return String(localized: "Plays as Spatial Audio on \(outputName).")
        }
        if maxChannels >= Int(channels.rawValue) {
            return String(localized: "Plays in \(channels.title) on \(outputName).")
        }
        return String(localized: "\(outputName) plays stereo, so \(channels.title) is mixed down. Headphones with Spatial Audio, like AirPods Pro, play it as surround.")
    }
}
