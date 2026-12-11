import AppKit
import AVFoundation

/// Latest-only references to the running streams. No window, detector, camera
/// reconfiguration, disk capture or extra JPEG encoder runs on frame arrival.
final class ROBLocalObservationStore {
    static let shared = ROBLocalObservationStore()
    private let lock = NSLock()
    private let encoder = DispatchQueue(label: "rob.local-control.frame-encoding", qos: .userInitiated)
    private let depthEncoder = DispatchQueue(label: "rob.local-control.depth-copy", qos: .userInitiated)
    private let context = CIContext()
    private var frames: [String: CameraFrameSet] = [:]
    private var generation: UInt64 = 0
    private var panorama: (jpeg: Data, received: Double, sequence: UInt64, generation: UInt64)?
    private var received: [String: UInt64] = [:]
    private var started: [String: Double] = [:]
    private var arrivals: [String: [Double]] = [:]

    // One caller owns front acquisition at a time. Arrival callbacks are installed under
    // the store lock and consumed once on the next front sample, never on belly
    // or panorama frames. Request ownership and camera demand live on main.
    private var nextFrontArrival: (() -> Void)?
    private var frontCaptureID: UUID?
    private var frontCaptureDeadline: DispatchWorkItem?
    private var frontCaptureNeedsStream = false
    var frontCaptureDemandChanged: ((Bool) -> Void)?

    private enum CaptureIssue: String, LocalizedError {
        case standby = "Cameras are in standby. Say “Rob, cameras on” and try again."
        case ended = "Camera access ended during this observation."
        case timeout = "The front-camera snapshot did not finish in time. Try again."
        case noFrame = "No live front-camera frame arrived. Check the front camera’s power and connection, then try again."
        case untimed = "The camera did not supply a valid capture time. Check the front camera source and try again."
        case noPixels = "The camera frame contained no RGB pixels. Check the camera source and try again."
        case stale = "Camera frame is stale; timestamps are never refreshed."
        case busy = "Snapshot encoder busy; no camera frame queued."
        case inUse = "Another request is capturing a front-camera frame. Try again when it finishes."
        case expired = "Frame expired during encoding; request a fresh frame."
        var errorDescription: String? { rawValue }
    }

    func discardFrames() {
        lock.lock(); defer { lock.unlock() }
        generation &+= 1
        frames.removeAll()
        panorama = nil
        arrivals.removeAll()
        let wake = nextFrontArrival
        nextFrontArrival = nil
        wake?()
    }
    private var encodeBusy = false
    private var depthBusy = false

    func offer(_ frame: CameraFrameSet, role: CameraRole) {
        let key = role == .face ? "front" : "belly"
        lock.lock(); defer { lock.unlock() }
        guard !ROBCameraPower.isStandby else { return }
        frames[key] = frame; count(key)
        if role == .face, let wake = nextFrontArrival {
            nextFrontArrival = nil
            wake()
        }
    }
    func offerPanorama(jpeg: Data, receivedAt: Date, sequence: UInt64, generation: UInt64) {
        lock.lock(); defer { lock.unlock() }
        guard !ROBCameraPower.isStandby else { return }
        panorama = (jpeg, receivedAt.timeIntervalSince1970*1000, sequence, generation); count("panorama")
    }
    private func count(_ key: String) {
        received[key, default: 0] += 1
        let now=ProcessInfo.processInfo.systemUptime
        if started[key] == nil { started[key] = now }
        var recent=arrivals[key,default:[]];recent.append(now)
        arrivals[key]=Array(recent.suffix(150))
    }
    func statistics() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        var result: [String: Any] = [:]
        for key in ["front", "belly", "panorama"] {
            let captured = key == "panorama" ? panorama?.received : frames[key]?.capturedAtMilliseconds
            let elapsed = ProcessInfo.processInfo.systemUptime-(started[key] ?? ProcessInfo.processInfo.systemUptime)
            let recent=arrivals[key,default:[]].filter {ProcessInfo.processInfo.systemUptime-$0<=5}
            let span=(recent.last ?? 0)-(recent.first ?? 0)
            result[key] = ["frames_received": received[key] ?? 0,
                "mean_ingress_fps": elapsed > 0 ? Double(received[key] ?? 0)/elapsed : 0,
                "recent_ingress_fps": span>0 && ProcessInfo.processInfo.systemUptime-(recent.last ?? 0)<2 ? Double(recent.count-1)/span : 0,
                "age_ms": captured.map { Date().timeIntervalSince1970*1000-$0 } as Any? ?? NSNull(),
                "timestamp_kind": key == "panorama" ? "decoder_receipt_not_sensor_exposure" : "sensor_capture"]
        }
        return result
    }
    /// Take the latest verified still immediately if possible; otherwise keep
    /// only this consumer's front stream alive until a new sample or timeout.
    func captureFront(owner: UUID, maximumAge: Double, maximumVisualEdge: Int?,
                      wait: TimeInterval = 8,
                      completion: @escaping (Result<[String: Any], Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard frontCaptureID == nil else { completion(.failure(CaptureIssue.inUse)); return }
        frontCaptureID = owner
        lock.lock()
        let epoch = generation
        lock.unlock()
        let cutoff = DispatchTime.now() + wait
        var lastError: Error = CaptureIssue.timeout
        func finish(_ result: Result<[String: Any], Error>) {
            guard frontCaptureID == owner else { return }
            cancelFrontCapture(owner: owner)
            completion(result)
        }
        func stillAvailable() -> Bool {
            lock.lock(); defer { lock.unlock() }
            return generation == epoch && !ROBCameraPower.isStandby
        }
        func attempt() {
            guard frontCaptureID == owner else { return }
            guard stillAvailable() else {
                finish(.failure(ROBCameraPower.isStandby ? CaptureIssue.standby : .ended)); return
            }
            lock.lock()
            let before = received["front", default: 0]
            lock.unlock()
            snapshot(camera: "front", includeDepth: false, maximumAge: maximumAge, maximumVisualEdge: maximumVisualEdge) { result in
                DispatchQueue.main.async { [self] in
                    guard frontCaptureID == owner else { return }
                    guard stillAvailable() else {
                        finish(.failure(ROBCameraPower.isStandby ? CaptureIssue.standby : .ended)); return
                    }
                    guard DispatchTime.now() <= cutoff else { finish(.failure(lastError)); return }
                    switch result {
                    case .success(let frame):
                        if let stamp = frame["captured_at_ms"] as? Double,
                           (0...maximumAge).contains(Date().timeIntervalSince1970 * 1000 - stamp) {
                            finish(result); return
                        }
                        lastError = CaptureIssue.expired
                    case .failure(let error):
                        guard let issue = error as? CaptureIssue, issue != .ended, issue != .standby else {
                            finish(result); return
                        }
                        lastError = issue
                    }
                    if !frontCaptureNeedsStream {
                        frontCaptureNeedsStream = true
                        frontCaptureDemandChanged?(true)
                    }
                    lock.lock()
                    if received["front", default: 0] != before {
                        lock.unlock()
                        DispatchQueue.main.async { attempt() }
                    } else {
                        nextFrontArrival = { DispatchQueue.main.async { attempt() } }
                        lock.unlock()
                    }
                }
            }
        }
        let deadline = DispatchWorkItem {
            if stillAvailable() {
                finish(.failure(lastError))
            } else {
                finish(.failure(ROBCameraPower.isStandby ? CaptureIssue.standby : .ended))
            }
        }
        frontCaptureDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: cutoff, execute: deadline)
        attempt()
    }

    func cancelFrontCapture(owner: UUID) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard frontCaptureID == owner else { return }
        frontCaptureID = nil
        frontCaptureDeadline?.cancel()
        frontCaptureDeadline = nil
        lock.lock()
        nextFrontArrival = nil
        lock.unlock()
        if frontCaptureNeedsStream {
            frontCaptureNeedsStream = false
            frontCaptureDemandChanged?(false)
        }
    }

    func snapshot(camera: String, includeDepth: Bool, maximumAge: Double, includeRGB: Bool = true, maximumVisualEdge: Int? = nil,
                  completion: @escaping (Result<[String: Any], Error>) -> Void) {
        guard includeRGB || (includeDepth && camera != "panorama") else {
            completion(.failure(ROBLocalControlError("Depth-only snapshots require a depth camera"))); return
        }
        lock.lock()
        guard !ROBCameraPower.isStandby else {
            lock.unlock()
            completion(.failure(CaptureIssue.standby))
            return
        }
        guard !(includeRGB ? encodeBusy : depthBusy) else { lock.unlock(); completion(.failure(includeRGB ? CaptureIssue.busy as Error : ROBLocalControlError("Depth snapshot busy; no camera frame queued"))); return }
        let requestGeneration = generation
        let frame = frames[camera], pano = panorama
        if includeRGB { encodeBusy = true } else { depthBusy = true }; lock.unlock()
        (includeRGB ? encoder : depthEncoder).async {
            let start = ProcessInfo.processInfo.systemUptime
            func finish(_ result: Result<[String: Any], Error>) {
                self.lock.lock()
                let available = self.generation == requestGeneration && !ROBCameraPower.isStandby
                if includeRGB { self.encodeBusy = false } else { self.depthBusy = false }
                self.lock.unlock()
                completion(available ? result : .failure(CaptureIssue.ended))
            }
            do {
                var result: [String: Any]
                let timestamp: Double
                if camera == "panorama", let pano {
                    timestamp = pano.received
                    result = ["camera": camera, "sequence": pano.sequence, "stream_id": "insta360-\(pano.generation)",
                        "timestamp_kind": "decoder_receipt_not_sensor_exposure", "jpeg_base64": pano.jpeg.base64EncodedString(),
                        "depth_available": false, "robot_relative_yaw_calibrated": false]
                } else if ["front", "belly"].contains(camera), let frame {
                    guard let captured = frame.capturedAtMilliseconds, captured.isFinite else { throw CaptureIssue.untimed }
                    guard let pixels = CMSampleBufferGetImageBuffer(frame.rgbSampleBuffer) else { throw CaptureIssue.noPixels }
                    timestamp = captured
                    guard (0...maximumAge).contains(Date().timeIntervalSince1970*1000-captured) else { throw CaptureIssue.stale }
                    result = ["camera": camera, "source": frame.source.rawValue, "sequence": frame.sequence,
                        "stream_id": frame.captureStreamID as Any? ?? NSNull(), "timestamp_kind": "sensor_capture",
                        "width": CVPixelBufferGetWidth(pixels), "height": CVPixelBufferGetHeight(pixels),
                        "depth_available": frame.alignedDepth != nil, "coordinate_frame": "camera_optical",
                        "rgb_included": includeRGB, "robot_registration_verified": false]
                    if includeRGB {
                        let input = CIImage(cvPixelBuffer: pixels)
                        let side = max(input.extent.width, input.extent.height)
                        let scale = maximumVisualEdge.map { min(1, CGFloat($0) / side) } ?? 1
                        let preview = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                        guard let image = self.context.createCGImage(preview, from: preview.extent.integral),
                              let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
                            throw ROBLocalControlError("Unable to encode camera pixels")
                        }
                        result["jpeg_base64"] = jpeg.base64EncodedString()
                        result["jpeg_width"] = image.width
                        result["jpeg_height"] = image.height
                    } else if frame.alignedDepth == nil {
                        throw ROBLocalControlError("Aligned depth unavailable; no inferred depth supplied")
                    }
                    if let k = frame.intrinsics {
                        result["intrinsics"] = ["fx": k.fx, "fy": k.fy, "cx": k.cx, "cy": k.cy]
                        if let imu = k.inertial { result["imu"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(imu)) }
                    }
                    if includeDepth, let depth = frame.alignedDepth {
                        result["depth"] = ["width": depth.width, "height": depth.height,
                            "format": "uint16_little_endian_millimeters", "invalid_value": 0,
                            "base64": depth.millimetersLittleEndian.base64EncodedString()]
                    }
                } else if camera == "front" { throw CaptureIssue.noFrame }
                else { throw ROBLocalControlError("No frame for \(camera); request camera.demand and wait for a live sample") }
                let age = Date().timeIntervalSince1970*1000-timestamp
                guard (0...maximumAge).contains(age) else { throw CaptureIssue.expired }
                result["captured_at_ms"] = timestamp; result["age_ms"] = age
                result["encoding_ms"] = (ProcessInfo.processInfo.systemUptime-start)*1000
                result["motion_authority"] = false
                finish(.success(result))
            } catch { finish(.failure(error)) }
        }
    }
}
