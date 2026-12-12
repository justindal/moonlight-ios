import SwiftUI

/// How the network to a PC behaved over a short test.
struct ConnectionMeasurement {
    /// Median round trip of a small request to the PC
    var latencyMs: Double
    /// Average change in round trip between one request and the next
    var jitterMs: Double
    /// Requests that got no answer
    var lossPercent: Double
    /// Download speed from the PC, nil when the PC has no speed test
    var throughputMbps: Double?

    /// The bitrate to stream at for this profile's resolution, frame rate and codec.
    /// With a measured speed it leaves about 30% for error correction, audio and Wi-Fi dips.
    /// Without one it starts from the usual bitrate and backs off when the link is unsteady.
    func recommendedBitrate(width: Int, height: Int, fps: Int, codec: CodecPreference) -> Int32 {
        let steps = Bitrate.steps(for: codec)
        let usual = Double(Bitrate.recommended(width: width, height: height, fps: fps, codec: codec))
        let target: Double
        if let throughputMbps {
            // Above twice the usual bitrate, the picture barely improves and decoding costs more
            target = min(throughputMbps * 1000 * 0.7, usual * 2)
        } else if lossPercent > 0 || jitterMs > 15 {
            target = usual * 0.5
        } else if jitterMs > 5 {
            target = usual * 0.75
        } else {
            target = usual
        }
        return steps.last { Double($0) <= target } ?? steps[0]
    }
}

enum ConnectionTest {
    private static let latencySamples = 20

    /// Times small requests to the PC, then downloads a test file where the PC offers one
    /// (Vibeshine). Takes about 5 to 15 seconds. Nil when the PC can't be reached.
    static func run(host: TemporaryHost, discovery: DiscoveryManager) async -> ConnectionMeasurement? {
        await Task.detached { () -> ConnectionMeasurement? in
            let http = HttpManager(host: host)!
            discovery.pauseDiscovery(for: host)
            defer { discovery.resumeDiscovery(for: host) }

            let serverInfo = ServerInfoResponse()
            http.executeRequestSynchronously(HttpRequest(for: serverInfo, with: http.newServerInfoRequest(false),
                                                         fallbackError: 401, fallbackRequest: http.newHttpServerInfoRequest()))
            guard serverInfo.isStatusOk() else { return nil }
            var probeBytes = 0
            serverInfo.getIntTag("PyroWaveBandwidthProbeBytes", value: &probeBytes)

            var roundTrips: [Double] = []
            for _ in 0..<latencySamples {
                let response = HttpResponse()
                let start = ContinuousClock.now
                http.executeRequestSynchronously(HttpRequest(for: response, with: http.newHttpServerInfoRequest(true)))
                if response.statusCode == 200 {
                    roundTrips.append(milliseconds(ContinuousClock.now - start))
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard !roundTrips.isEmpty else { return nil }

            // The first request also opens the connection, so the median is the fairer figure
            let sorted = roundTrips.sorted()
            let jitter = zip(roundTrips, roundTrips.dropFirst()).map { abs($1 - $0) }
            var measurement = ConnectionMeasurement(
                latencyMs: sorted[sorted.count / 2],
                jitterMs: jitter.isEmpty ? 0 : jitter.reduce(0, +) / Double(jitter.count),
                lossPercent: Double(latencySamples - roundTrips.count) / Double(latencySamples) * 100)

            // Paired HTTPS only. Two tries, since the first can be slowed by Wi-Fi power saving.
            if probeBytes > 0, host.pairState == .paired {
                var best: Double?
                for _ in 0..<2 {
                    if let mbps = await download(http: http, bytes: probeBytes) {
                        best = max(best ?? 0, mbps)
                    }
                }
                measurement.throughputMbps = best
            }
            return measurement
        }.value
    }

    private static func download(http: HttpManager, bytes: Int) async -> Double? {
        guard let base = http.newHttpsRequest("/pyrowave-bandwidth-probe", method: "GET", body: nil),
              let request = (base as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return nil }
        request.timeoutInterval = 20
        let start = ContinuousClock.now
        let received = await withCheckedContinuation { continuation in
            http.send(request as URLRequest) { status, data in
                continuation.resume(returning: status == 200 ? data?.count ?? 0 : 0)
            }
        }
        let seconds = milliseconds(ContinuousClock.now - start) / 1000
        guard received == bytes, seconds > 0 else { return nil }
        return Double(bytes) * 8 / seconds / 1_000_000
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}

/// Measures the connection to a PC and offers the bitrate it suits.
struct ConnectionTestView: View {
    let hostID: String

    @Environment(HostStore.self) private var hosts
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var measurement: ConnectionMeasurement?
    @State private var failed = false
    @State private var applied: String?

    var body: some View {
        NavigationStack {
            Form {
                if let measurement {
                    results(measurement)
                } else if failed {
                    ContentUnavailableView("Couldn't Reach the PC", systemImage: "wifi.exclamationmark",
                                           description: Text("Make sure it's on and on the same network, then try again."))
                } else {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Testing the connection. This takes about 10 seconds.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Connection Test")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await run() }
    }

    private func run() async {
        measurement = nil
        failed = false
        applied = nil
        if let result = await hosts.measureConnection(hostID) {
            measurement = result
        } else {
            failed = true
        }
    }

    @ViewBuilder
    private func results(_ measurement: ConnectionMeasurement) -> some View {
        let profile = settings.host(withUUID: hostID).flatMap { settings.effectiveProfile(for: $0) }
        let codec = CodecPreference(rawValue: profile?.preferredCodec ?? 0) ?? .automatic
        let recommended = measurement.recommendedBitrate(width: Int(profile?.width ?? 1920), height: Int(profile?.height ?? 1080),
                                                         fps: Int(profile?.framerate ?? 60), codec: codec)

        Section {
            LabeledContent("Latency", value: "\(measurement.latencyMs.formatted(.number.precision(.fractionLength(0)))) ms")
            LabeledContent("Jitter", value: "\(measurement.jitterMs.formatted(.number.precision(.fractionLength(1)))) ms")
            LabeledContent("Lost Requests", value: "\(measurement.lossPercent.formatted(.number.precision(.fractionLength(0))))%")
            if let throughput = measurement.throughputMbps {
                LabeledContent("Speed", value: "\(throughput.formatted(.number.precision(.fractionLength(0)))) Mbps")
            }
        } footer: {
            if measurement.throughputMbps == nil {
                Text("This PC can't measure speed, so the bitrate is estimated from how steady the connection is. Vibeshine PCs can measure it.")
            }
        }

        Section {
            LabeledContent("Recommended", value: "\(Bitrate.formatted(recommended)) Mbps")
            if let profile {
                LabeledContent("\(profile.name ?? "") Now", value: "\(Bitrate.formatted(profile.bitrate)) Mbps")
                if recommended != profile.bitrate {
                    Button("Use \(Bitrate.formatted(recommended)) Mbps") {
                        applied = settings.setBitrate(Int(recommended), hostID: hostID,
                                                      hostName: hosts.host(hostID)?.name ?? "")
                    }
                    .disabled(applied != nil)
                }
            }
            Button("Test Again") {
                Task { await run() }
            }
        } footer: {
            if let applied {
                Text("Saved to \(applied). Change it any time in Settings.")
            } else if let profile, recommended != profile.bitrate {
                Text(settings.host(withUUID: hostID)?.streamProfile == nil
                     ? "This PC gets its own profile with this bitrate, so other PCs keep theirs."
                     : "Saved to \(profile.name ?? ""), which this PC uses.")
            }
        }
    }
}
