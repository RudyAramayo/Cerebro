import AppKit
import Foundation

// Compile with ROBInsta360CameraService.swift. The URL protocol intercepts every request.
// Analysis and preview demand are disabled, so the fixture never starts a decoder.
enum ROBCameraPower { static var isStandby = true }
enum GeminiRoboticsRuntimeSettings { static let insta360CalibrationProjectionIdentityDefaultsKey = "fixture-calibration" }
enum ROBVideoCameraDemandNotification { static let cameraIDKey = "camera", isActiveKey = "active" }
extension Notification.Name {
    static let robDetectorSettingsDidChange = Self("fixture-detectors")
    static let robMLXRuntimeDidChange = Self("fixture-models")
    static let robVideoCameraDemandDidChange = Self("fixture-demand")
}
final class ROBGeminiVideoSourceSettings {
    static let shared = ROBGeminiVideoSourceSettings()
    var insta360AppliedPreviewProjectionIdentity: String?
    func setInsta360AppliedPreviewProjectionIdentity(_ value: String?) { insta360AppliedPreviewProjectionIdentity = value }
    func invalidateInsta360OrientationCalibration() {}
}
enum ROBDetectorSource { case insta360 }
final class ROBDynamicDetectorRegistry {
    static let shared = ROBDynamicDetectorRegistry()
    func processingFramesPerSecond(for source: ROBDetectorSource) -> Double { 0 }
    func requiresFrames(for source: ROBDetectorSource) -> Bool { false }
    func invalidatePendingResults(for source: ROBDetectorSource) {}
    func offer(_ image: NSImage, source: ROBDetectorSource, capturedAt: Date) { fatalError("Unexpected pixels") }
}
final class ROBMLXRuntime { static let shared = ROBMLXRuntime(); let insta360DetectionEnabled = false }
final class ROBInsta360PerceptionService {
    static let shared = ROBInsta360PerceptionService()
    func offer(_ image: NSImage, capturedAt: Date) { fatalError("Unexpected image") }
}
final class ROBVideoServerRegistry {
    static let shared = ROBVideoServerRegistry()
    func offerInsta360JPEG(_ data: Data) { fatalError("Unexpected JPEG") }
}
final class ROBLocalObservationStore {
    static let shared = ROBLocalObservationStore()
    func offerPanorama(jpeg: Data, receivedAt: Date, sequence: UInt64, generation: UInt64) { fatalError("Unexpected frame") }
}

private final class CameraFixture: URLProtocol {
    static var operations: [String] = []
    static var acknowledgeStop = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var bytes = request.httpBody ?? Data()
        if bytes.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                bytes.append(buffer, count: count)
            }
        }
        let body = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        let operation = body?["name"] as? String ?? "heartbeat"
        DispatchQueue.main.async {
            Self.operations.append(operation)
            let success = operation != "camera._stopPreview" || Self.acknowledgeStop
            let value: [String: Any] = ["state": success ? "done" : "error", "results": ["Fingerprint": "fixture-lease"]]
            let response = HTTPURLResponse(url: self.request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: value))
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

@main enum Insta360StandbyTests {
    static func wait(until predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(4)
        while !predicate() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(predicate(), "Camera fixture timed out after \(CameraFixture.operations)")
    }
    static func main() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CameraFixture.self]
        let camera = ROBInsta360CameraService(session: URLSession(configuration: configuration))
        func apply(_ standby: Bool) -> Bool {
            ROBCameraPower.isStandby = standby
            var receipt: Bool?
            camera.setCameraStandby(standby) { receipt = $0 }
            wait { receipt != nil }
            return receipt!
        }
        camera.start()
        camera.recoverAfterWake()
        camera.restart()
        precondition(apply(true) && CameraFixture.operations.isEmpty)
        precondition(apply(false))
        wait { CameraFixture.operations.contains("camera._startPreview") }
        precondition(!apply(true), "An unacknowledged remote stop was reported as successful")
        precondition(!camera.statusSnapshot().decoderActive && !camera.statusSnapshot().desiredRunning)
        camera.recoverAfterWake()
        CameraFixture.acknowledgeStop = true
        precondition(apply(true), "Retry did not release the outstanding lease")
        precondition(CameraFixture.operations.filter { $0 == "camera._stopPreview" }.count == 2)
        precondition(CameraFixture.operations.filter { $0 == "camera._connect" }.count == 1)
        precondition(apply(true))
        precondition(CameraFixture.operations.filter { $0 == "camera._stopPreview" }.count == 2)
        print("Insta360 startup, wake, standby, failed remote receipt, retry and idle teardown passed using local protocol fixtures.")
    }
}
