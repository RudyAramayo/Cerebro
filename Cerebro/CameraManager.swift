//
//  CameraManager.swift
//  Cerebro
//
//  DepthAI is intentionally hosted out of process.  This file consumes the
//  helper's versioned RGB + aligned-depth stream and retains AVFoundation as
//  an RGB-only fallback for ordinary webcams. Luxonis UVC fallback is opt-in.
//

import AVFoundation
import Accelerate
import Cocoa
import CryptoKit
import Darwin
import Network

enum CameraError: LocalizedError {
    case cannotDetectCameraDevice
    case cannotAddInput
    case cannotAddOutput
    case videoSessionNil

    var errorDescription: String? {
        switch self {
        case .cannotDetectCameraDevice: return "Cannot detect an accessible camera device."
        case .cannotAddInput: return "Cannot add the selected camera input."
        case .cannotAddOutput: return "Cannot add the camera video output."
        case .videoSessionNil: return "The camera video session is unavailable."
        }
    }
}

enum CameraSource: String {
    case depthAIService
    case avFoundationRGB
}

enum CameraSourceState: String {
    case stopped
    case connecting
    case streamingRGB
    case streamingRGBD
    case reconnecting
    case unavailable
}

/// A depth image aligned pixel-for-pixel to the RGB image in the same frame set.
/// Values are little-endian UInt16 millimeters; zero means that depth is invalid.
struct CameraDepthFrame {
    let width: Int
    let height: Int
    let millimetersLittleEndian: Data

    func distanceMillimeters(x: Int, y: Int) -> UInt16? {
        guard width > 0, height > 0, x >= 0, x < width, y >= 0, y < height else { return nil }
        let (rowOffset, rowOverflow) = y.multipliedReportingOverflow(by: width)
        let (pixelOffset, pixelOverflow) = rowOffset.addingReportingOverflow(x)
        let (offset, byteOverflow) = pixelOffset.multipliedReportingOverflow(
            by: MemoryLayout<UInt16>.size
        )
        guard !rowOverflow, !pixelOverflow, !byteOverflow,
              millimetersLittleEndian.count >= MemoryLayout<UInt16>.size,
              offset <= millimetersLittleEndian.count - MemoryLayout<UInt16>.size else {
            return nil
        }
        let value: UInt16 = millimetersLittleEndian.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        return value == 0 ? nil : value
    }
}

/// Pinhole calibration for the RGB image to which depth is aligned.
/// Sensor-native inertial observations, not a commissioned world orientation.
struct CameraInertialObservation: Codable, Sendable {
    let sensor: String
    let gravityMps2: [Double]
    let accelerationMps2: [Double]
    let gyroRadS: [Double]
    let sampleCount: Int
    let windowMilliseconds: Double
    let latestTimestampNs: UInt64
    let referenceTimestampNs: UInt64
    let ageMilliseconds: Double
    let gravityStdMps2: [Double]
    let imuToRGBRotation: [Double]
    let stationary: Bool
    let gravitySource: String
    let axes: String

    enum CodingKeys: String, CodingKey {
        case sensor, stationary, axes
        case gravityMps2 = "gravity_mps2", accelerationMps2 = "acceleration_mps2"
        case gyroRadS = "gyro_rad_s", sampleCount = "sample_count"
        case windowMilliseconds = "window_milliseconds", latestTimestampNs = "latest_timestamp_ns"
        case referenceTimestampNs = "reference_timestamp_ns", ageMilliseconds = "age_milliseconds"
        case gravityStdMps2 = "gravity_std_mps2", imuToRGBRotation = "imu_to_rgb_rotation"
        case gravitySource = "gravity_source"
    }

    var isValid: Bool {
        let vectors = [gravityMps2, accelerationMps2, gyroRadS, gravityStdMps2]
        guard !sensor.isEmpty, vectors.allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isFinite) }),
              (1...1000).contains(sampleCount), windowMilliseconds.isFinite,
              (0...1000).contains(windowMilliseconds), latestTimestampNs > 0,
              referenceTimestampNs >= latestTimestampNs, ageMilliseconds.isFinite,
              (0...250).contains(ageMilliseconds), gravityStdMps2.allSatisfy({ $0 >= 0 }),
              imuToRGBRotation.count == 9, imuToRGBRotation.allSatisfy(\.isFinite),
              gravitySource == "stationary_accelerometer_mean", axes == "sensor_native" else { return false }
        for i in 0..<3 { for j in 0..<3 {
            let dot = (0..<3).reduce(0.0) { $0+imuToRGBRotation[i*3+$1]*imuToRGBRotation[j*3+$1] }
            guard abs(dot-(i == j ? 1 : 0)) < 0.001 else { return false }
        } }
        let r = imuToRGBRotation
        let determinant = r[0]*(r[4]*r[8]-r[5]*r[7])-r[1]*(r[3]*r[8]-r[5]*r[6])+r[2]*(r[3]*r[7]-r[4]*r[6])
        return abs(determinant-1) < 0.001
    }
}

/// Actual SDK transformation observations. Equal dimensions alone do not
/// establish that a depth sample and an RGB pixel share a projection ray.
struct CameraDepthRGBGeometryCorrespondence: Codable, Sendable {
    let status: String
    let dimensionsMatch: Bool
    let intrinsicsMatch: Bool?
    let maximumIntrinsicDifferencePixels: Double?
    let sdkAlignedToRGB: Bool?
    let sdkEqualTransformationToRGB: Bool?
    let depthTransformationValid: Bool?
    let rgbTransformationValid: Bool?
    let detail: String?
}

/// Identifies the actual nonpersistent camera calibration and stereo policy.
/// This is provenance only; it does not verify metric accuracy or arm registration.
struct CameraRuntimeCalibration: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let actualDeviceMXID: String
    let cameraRole: String
    let sdkVersion: String
    let factoryEEPROMSHA256: String
    let effectiveRuntimeCalibrationSHA256: String
    let stereoPolicySHA256: String
    let candidateSHA256: String?
    let profileSHA256: String?

    var identity: String {
        let text = ["runtime-camera-calibration-v1", actualDeviceMXID, cameraRole, sdkVersion,
            factoryEEPROMSHA256, effectiveRuntimeCalibrationSHA256, stereoPolicySHA256,
            candidateSHA256 ?? "-", profileSHA256 ?? "-"].joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, actualDeviceMXID, cameraRole, sdkVersion, factoryEEPROMSHA256
        case effectiveRuntimeCalibrationSHA256, stereoPolicySHA256, candidateSHA256, profileSHA256
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        actualDeviceMXID = try c.decode(String.self, forKey: .actualDeviceMXID)
        cameraRole = try c.decode(String.self, forKey: .cameraRole)
        sdkVersion = try c.decode(String.self, forKey: .sdkVersion)
        factoryEEPROMSHA256 = try c.decode(String.self, forKey: .factoryEEPROMSHA256)
        effectiveRuntimeCalibrationSHA256 = try c.decode(String.self, forKey: .effectiveRuntimeCalibrationSHA256)
        stereoPolicySHA256 = try c.decode(String.self, forKey: .stereoPolicySHA256)
        guard c.contains(.candidateSHA256), c.contains(.profileSHA256) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Runtime calibration nullable fields must be present."))
        }
        candidateSHA256 = try c.decodeIfPresent(String.self, forKey: .candidateSHA256)
        profileSHA256 = try c.decodeIfPresent(String.self, forKey: .profileSHA256)
        func identifier(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [43,45,46,95].contains($0)
            }
        }
        func hash(_ value: String) -> Bool {
            value.utf8.count == 64 && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }
        }
        guard schemaVersion == 1, identifier(actualDeviceMXID), identifier(sdkVersion),
              ["face", "belly"].contains(cameraRole), hash(factoryEEPROMSHA256),
              hash(effectiveRuntimeCalibrationSHA256), hash(stereoPolicySHA256),
              (candidateSHA256 == nil) == (profileSHA256 == nil),
              candidateSHA256.map(hash) ?? true, profileSHA256.map(hash) ?? true else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid runtime camera calibration provenance."))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(actualDeviceMXID, forKey: .actualDeviceMXID)
        try c.encode(cameraRole, forKey: .cameraRole)
        try c.encode(sdkVersion, forKey: .sdkVersion)
        try c.encode(factoryEEPROMSHA256, forKey: .factoryEEPROMSHA256)
        try c.encode(effectiveRuntimeCalibrationSHA256, forKey: .effectiveRuntimeCalibrationSHA256)
        try c.encode(stereoPolicySHA256, forKey: .stereoPolicySHA256)
        try c.encode(candidateSHA256, forKey: .candidateSHA256)
        try c.encode(profileSHA256, forKey: .profileSHA256)
    }
}

/// The first enrollment preserves startup; every later change, including
/// legacy nil -> explicit calibration -> nil, starts a new capture stream.
struct CameraRuntimeCalibrationStreamIdentity {
    private var enrolled = false
    private var identity: String?
    mutating func observe(_ value: String?) -> Bool {
        let changed = enrolled && identity != value
        enrolled = true; identity = value
        return changed
    }
}

struct CameraIntrinsics: Sendable {
    let fx: Double
    let fy: Double
    let cx: Double
    let cy: Double
    var calibrationSource: String? = nil
    var calibratedLensPosition: Int? = nil
    var frameLensPosition: Int? = nil
    var sourceSize: [Int]? = nil
    var sourceIntrinsics: [Double]? = nil
    var imageTransform: [Double]? = nil
    var depthAlignmentMethod: String? = nil
    var inertial: CameraInertialObservation? = nil
    var cameraServiceSourceSHA256: String? = nil
    var runtimeCalibration: CameraRuntimeCalibration? = nil
    var rgbOutputUndistorted: Bool? = nil
    var depthIntrinsics: [Double]? = nil
    var depthIntrinsicsSource: String? = nil
    var depthSourceSize: [Int]? = nil
    var depthSourceIntrinsics: [Double]? = nil
    var depthImageTransform: [Double]? = nil
    var depthRGBGeometryCorrespondence: CameraDepthRGBGeometryCorrespondence? = nil
    var rgbTransformationSize: [Int]? = nil
    var depthTransformationSize: [Int]? = nil
    var rgbSourceDistortionCoefficients: [Double]? = nil
    var depthSourceDistortionCoefficients: [Double]? = nil
    var rgbSourceDistortionModel: String? = nil
    var depthSourceDistortionModel: String? = nil
    var stereoMode: String? = nil
    var stereoModeSource: String? = nil
    var stereoExtendedDisparity: Bool? = nil
    var stereoSubpixel: Bool? = nil
    /// Observed on this RGB frame; absent values are never camera defaults.
    var frameExposureMicroseconds: Double? = nil
    var frameISO: Int? = nil
    var frameColorTemperatureKelvin: Int? = nil
    var frameObservationErrors: [String]? = nil

    func isValid(forWidth width: Int, height: Int) -> Bool {
        fx.isFinite && fy.isFinite && cx.isFinite && cy.isFinite
            && fx > 0 && fy > 0 && cx >= 0 && cy >= 0
            && cx < Double(width) && cy < Double(height)
    }
}

/// Optional SDK source-coordinate evidence, retained without calibration authority.
struct CameraStereoSourceExtrinsics: Codable, Sendable {
    let source: String
    let toCameraSocket: String?
    let sourceLengthUnit: String?
    let lengthUnit: String
    let useSpecTranslation: Bool
    let matrix: [Double]?
    let evidenceErrors: [String]
}

/// These matrices describe SOURCE coordinates, not a verified rectified-ray
/// triangulation. Preserve the SDK convention for independent offline review.
struct CameraStereoPairExtrinsics: Codable, Sendable {
    let source: String
    let from: String
    let to: String
    let translationUnit: String
    let useSpecTranslation: Bool
    let matrix: [Double]?
    let evidenceErrors: [String]
}

struct CameraStereoGeometry: Codable, Sendable {
    let source: String
    let sequence: UInt64?
    let timestampNanoseconds: UInt64?
    let timestampDeviceNanoseconds: UInt64?
    let width: Int
    let height: Int
    let intrinsics: [Double]?
    let sourceSize: [Int]?
    let sourceIntrinsics: [Double]?
    let imageTransform: [Double]?
    let transformationSize: [Int]?
    let transformationValid: Bool?
    let sourceDistortionCoefficients: [Double]?
    let sourceDistortionModel: String?
    let extrinsicsToCommon: CameraStereoSourceExtrinsics?
    let evidenceErrors: [String]
}

/// Rectified grayscale views from the OAK stereo pair. These remain useful
/// when tuning IR illumination, validating calibration, and debugging depth.
struct CameraStereoFrame: Sendable {
    let width: Int
    let height: Int
    let pixels: Data
    var geometry: CameraStereoGeometry? = nil
}

/// The common frame contract used by RGB-only and RGB-D camera providers.
struct CameraFrameSet {
    let source: CameraSource
    let sequence: UInt64
    let timestampNanoseconds: UInt64
    let rgbSampleBuffer: CMSampleBuffer
    let alignedDepth: CameraDepthFrame?
    var intrinsics: CameraIntrinsics? = nil
    var rectifiedLeft: CameraStereoFrame? = nil
    var rectifiedRight: CameraStereoFrame? = nil
    var stereoSourceExtrinsics: CameraStereoPairExtrinsics? = nil
    var sidewalkCenterDeviation: Double? = nil
    var sidewalkConfidence: Double? = nil
    var chessPieces: [ROBChessPieceDetection]? = nil
    var capturedAtMilliseconds: Double? = nil
    /// Changes on a real CameraManager/source run, not perception activation.
    var captureStreamID: String? = nil
}

protocol CameraManagerDelegate: AnyObject {
    func cameraManager(_ manager: CameraManagerProtocol, didOutput frameSet: CameraFrameSet)
    func cameraManager(
        _ manager: CameraManagerProtocol,
        didChange state: CameraSourceState,
        detail: String?
    )
}

extension CameraManagerDelegate {
    func cameraManager(
        _ manager: CameraManagerProtocol,
        didChange state: CameraSourceState,
        detail: String?
    ) {
        // State reporting is optional for existing consumers.
    }
}

protocol CameraManagerProtocol: AnyObject {
    var delegate: CameraManagerDelegate? { get set }
    /// A cheap, nonblocking tap that runs before perception's latest-frame
    /// gate. Consumers must retain anything they use asynchronously.
    var videoSampleHandler: ((CMSampleBuffer) -> Void)? { get set }
    /// Full RGB-D tap for explicit recording. It is invoked before the
    /// perception gate so expensive Vision work cannot reduce footage rate.
    var recordingFrameHandler: ((CameraFrameSet) -> Void)? { get set }

    func startSession() throws
    func stopSession() throws
    func setPreviewVisible(_ visible: Bool)
    /// Temporarily changes the hardware capture size for explicit footage
    /// recording. Nil restores the autonomy/default capture configuration.
    func setCaptureResolutionOverride(_ resolution: String?)
    func setArmTaskCaptureConfiguration(resolution:String?,stereoMode:String?)
    func setCalibrationCaptureOverride(token: UUID, resolution: String, stereoMode: String)
    func clearCalibrationCaptureOverride(token: UUID)
    /// Cameras eligible for the RGB-only AVFoundation fallback. DepthAI
    /// devices stay on their dedicated RGB-D path unless legacy UVC mode is
    /// explicitly enabled.
    func availableAVFoundationCameras() -> [CameraDeviceOption]
    var selectedAVFoundationCameraID: String? { get }
    func selectAVFoundationCamera(uniqueID: String?)
}

enum CameraRole: String {
    case face
    case belly

    var avFoundationCameraDefaultsKey: String {
        switch self {
        case .face: return "ROBAVFoundationCameraUniqueIDFace"
        case .belly: return "ROBAVFoundationCameraUniqueIDBelly"
        }
    }
}

struct CameraDeviceOption: Equatable, Sendable {
    let uniqueID: String
    let localizedName: String
}

final class CameraManager: NSObject, CameraManagerProtocol {
    // Managers and their view-owner demand callbacks are registered on the main thread.
    static let instances = NSHashTable<CameraManager>.weakObjects()
    var reconcileAfterPowerChange: (() -> Void)?
    private static let depthCameraSocketDefaultsKey = "ROBDepthCameraSocketPath"
    private static let depthCameraReadyNotification = Notification.Name("ROBDepthCameraServiceReady")
    private static let legacyLuxonisUVCDefaultsKey = "ROBAllowLuxonisUVCFallback"

    private let containerView: NSView
    private let role: CameraRole
    private let sessionQueue: DispatchQueue
    private let captureQueue: DispatchQueue
    private let deliveryQueue: DispatchQueue
    private let deliveryLock = NSLock()
    private let previewLock = NSLock()

    private var videoSession: AVCaptureSession?
    /// The layer stays alive across source changes. Assigning its `session`
    /// creates or removes an AVCaptureConnection, so that property is mutated
    /// only on sessionQueue with the rest of the capture graph.
    private let previewLayer: AVCaptureVideoPreviewLayer
    private var depthPreviewLayer: AVSampleBufferDisplayLayer?
    private var deviceDiscoverySession: AVCaptureDevice.DiscoverySession
    private var notificationTokens: [NSObjectProtocol] = []
    private var depthClient: DepthCameraServiceClient?
    private var wantsRunning = false
    private var activeSource: CameraSource?
    private var deliveryInFlight = false
    private var previewDeliveryInFlight = false
    /// Main-thread-only guard for AVSampleBufferVideoRenderer recovery. A
    /// renderer can require a flush after display/GPU resources are reclaimed
    /// while capture and Vision continue to receive frames.
    private var depthPreviewRecoveryInFlight = false
    private var depthPreviewRecoveryGeneration: UInt64 = 0
    private var depthPreviewAwaitingFrameAfterRecovery = false
    private var depthPreviewLastEnqueueTime: CFTimeInterval = 0
    private static let depthPreviewStallTimeout: CFTimeInterval = 1
    private var previewVisible = false
    private var previewVisibilityGeneration: UInt64 = 0
    private var lifecycleGeneration: UInt64 = 0
    private let markerlessStreamID = UUID()
    private var acceptedDeliveryGeneration: UInt64 = 0
    private var runtimeCalibrationStreamIdentity = CameraRuntimeCalibrationStreamIdentity()
    private var fallbackSequence: UInt64 = 0
    private var cameraAuthorizationRequestInFlight = false
    private var expectedDepthRunGeneration: UInt64?
    private var videoDataOutput: AVCaptureVideoDataOutput?
    private var acceptedFallbackOutputID: ObjectIdentifier?
    private var acceptedFallbackOutputGeneration: UInt64?
    private var captureResolutionOverride: String?
    private var calibrationCaptureOverride: (token: UUID, resolution: String, stereoMode: String)?
    private var armTaskStereoModeOverride: String?
    private var appliedCaptureResolutionOverride: String?
    private var appliedStereoModeOverride: String?
    private let depthIngressLock = NSLock()
    private var pendingDepthFrame: (CameraFrameSet, UInt64, UInt64)?
    private var depthIngressScheduled = false
    private var lastDepthTimingLog = 0.0

    weak var delegate: CameraManagerDelegate?
    var videoSampleHandler: ((CMSampleBuffer) -> Void)?
    var recordingFrameHandler: ((CameraFrameSet) -> Void)?

    init(containerView: NSView, role: CameraRole) {
        let previewLayer: AVCaptureVideoPreviewLayer = {
            dispatchPrecondition(condition: .onQueue(.main))
            return AVCaptureVideoPreviewLayer()
        }()
        self.containerView = containerView
        self.role = role
        let queueSuffix = role.rawValue
        self.sessionQueue = DispatchQueue(label: "com.orbitusrobotics.Cerebro.camera.session.\(queueSuffix)")
        self.captureQueue = DispatchQueue(label: "com.orbitusrobotics.Cerebro.camera.capture.\(queueSuffix)")
        self.deliveryQueue = DispatchQueue(label: "com.orbitusrobotics.Cerebro.camera.delivery.\(queueSuffix)")
        self.previewLayer = previewLayer
        self.deviceDiscoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
            mediaType: .video,
            position: .unspecified
        )
        super.init()
        Self.instances.add(self)

        installDeviceObservers()
        installDepthCameraClient()
        configureAVFoundationFallback()
    }

    deinit {
        depthClient?.stop()
        notificationTokens.forEach(NotificationCenter.default.removeObserver)

        // Do not synchronously wait here: deinit can run on captureQueue while
        // sessionQueue is draining it. Capturing only AVFoundation resources
        // lets teardown remain serialized without retaining this manager.
        let session = videoSession
        let output = videoDataOutput
        let previewLayer = previewLayer
        let captureQueue = captureQueue
        sessionQueue.async {
            if session?.isRunning == true {
                session?.stopRunning()
            }
            output?.setSampleBufferDelegate(nil, queue: nil)
            captureQueue.sync {}
            previewLayer.session = nil
        }
    }

    func startSession() throws {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard !self.wantsRunning, !ROBCameraPower.isStandby else { return }
            self.wantsRunning = true
            self.advanceDeliveryGeneration()
            if self.videoSession == nil { self.configureAVFoundationFallbackOnSessionQueue() }
            if self.usesLegacyLuxonisUVCMode {
                self.expectedDepthRunGeneration = nil
                self.depthClient?.stop()
                self.report(.connecting, detail: "Starting explicit legacy RGB-only UVC mode.")
            } else {
                self.report(.connecting, detail: "Waiting for the DepthAI RGB-D service.")
                self.expectedDepthRunGeneration = self.depthClient?.start()
            }
            self.startFallbackIfAvailable()
            self.reportUnavailableIfNoUsableSource(
                detail: "No authorized camera source is currently available."
            )
        }
    }

    func stopSession() throws {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.wantsRunning else { return }
            self.wantsRunning = false
            self.expectedDepthRunGeneration = nil
            self.advanceDeliveryGeneration()
            self.depthClient?.stop()
            self.stopFallbackCaptureAndDrainCallbacks()
            self.activeSource = nil
            self.report(.stopped, detail: nil)
        }
    }

    func stopForStandby(completion: @escaping (Bool) -> Void) {
        sessionQueue.async {
            self.wantsRunning = false
            self.expectedDepthRunGeneration = nil
            self.advanceDeliveryGeneration()
            self.videoDataOutput?.setSampleBufferDelegate(nil, queue: nil)
            self.stopFallbackCaptureAndDrainCallbacks()
            let fallbackStopped = self.videoSession?.isRunning != true
            self.previewLayer.session = nil
            self.videoSession = nil
            self.videoDataOutput = nil
            self.activeSource = nil
            self.removePreviewLayers(previewGeneration: self.currentPreviewVisibility().generation, forStandby: true)
            self.report(.stopped, detail: "Camera standby")
            guard let client = self.depthClient else {
                DispatchQueue.main.async { completion(fallbackStopped) }
                return
            }
            client.stop { childStopped in
                DispatchQueue.main.async { completion(fallbackStopped && childStopped) }
            }
        }
    }

    /// Controls only the local diagnostic renderer. Capture and frame delivery
    /// remain owned by the independent perception, Gemini, and media demands.
    /// Removing the preview layer also removes its AVFoundation connection so
    /// a hidden window does not consume GPU/display work.
    func setPreviewVisible(_ visible: Bool) {
        previewLock.lock()
        guard previewVisible != visible else {
            previewLock.unlock()
            return
        }
        previewVisible = visible
        previewVisibilityGeneration &+= 1
        let previewGeneration = previewVisibilityGeneration
        previewLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self,
                  self.previewVisibilityIsCurrent(previewGeneration, visible: visible) else {
                return
            }
            if visible {
                let deliveryGeneration = self.currentDeliveryGeneration()
                if self.activeSource == .depthAIService {
                    self.installDepthPreviewLayer(generation: deliveryGeneration)
                } else if self.activeSource == .avFoundationRGB {
                    self.installAVFoundationPreviewLayer(generation: deliveryGeneration)
                }
            } else {
                self.previewLayer.session = nil
                self.removePreviewLayers(previewGeneration: previewGeneration)
            }
        }
    }

    func setCaptureResolutionOverride(_ resolution: String?) {
        let normalized = Self.normalizedResolution(resolution)
        sessionQueue.async { [weak self] in
            guard let self, self.captureResolutionOverride != normalized else { return }
            self.captureResolutionOverride = normalized
            self.applyCaptureConfiguration()
        }
    }

    func setCalibrationCaptureOverride(token: UUID, resolution: String, stereoMode: String) {
        guard role == .face, ["640x400", "640x480"].contains(resolution), ["standard", "near_field"].contains(stereoMode) else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.calibrationCaptureOverride = (token, resolution, stereoMode)
            self.applyCaptureConfiguration()
        }
    }

    func setArmTaskCaptureConfiguration(resolution:String?,stereoMode:String?) {
        guard role == .face,stereoMode == nil || ["standard","near_field"].contains(stereoMode!) else{return}
        let normalized=Self.normalizedResolution(resolution)
        sessionQueue.async { [weak self] in
            guard let self,self.armTaskStereoModeOverride != stereoMode || self.captureResolutionOverride != normalized else{return}
            // Apply size and mode together so a task requests one hardware
            // restart, not an intermediate standard/cropped camera source.
            self.armTaskStereoModeOverride=stereoMode
            self.captureResolutionOverride=normalized
            self.applyCaptureConfiguration()
        }
    }

    func clearCalibrationCaptureOverride(token: UUID) {
        sessionQueue.async { [weak self] in
            guard let self, self.calibrationCaptureOverride?.token == token else { return }
            self.calibrationCaptureOverride = nil
            self.applyCaptureConfiguration()
        }
    }

    private func applyCaptureConfiguration() {
        let resolution = calibrationCaptureOverride?.resolution ?? captureResolutionOverride
        let mode = calibrationCaptureOverride?.stereoMode ?? armTaskStereoModeOverride
        let defaultResolution = ROBMLXRuntime.shared.mainCameraResolution
        // Credit and recording demand can explicitly request the running default.
        // Keep the override for later launches without interrupting this stream.
        let restartDepth = (resolution ?? defaultResolution) != (appliedCaptureResolutionOverride ?? defaultResolution)
            || mode != appliedStereoModeOverride
        appliedCaptureResolutionOverride = resolution
        appliedStereoModeOverride = mode
        if restartDepth, wantsRunning, activeSource == .depthAIService {
            advanceDeliveryGeneration()
        }
        depthClient?.updateCaptureConfiguration(resolution: resolution, stereoMode: mode, restart: restartDepth)
        if let session = videoSession {
            session.beginConfiguration()
            let preset = Self.capturePreset(for: resolution)
            if session.canSetSessionPreset(preset) { session.sessionPreset = preset }
            session.commitConfiguration()
        }
    }

    func availableAVFoundationCameras() -> [CameraDeviceOption] {
        eligibleAVFoundationDevices
            .map { CameraDeviceOption(uniqueID: $0.uniqueID, localizedName: $0.localizedName) }
            .sorted {
                $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending
            }
    }

    var selectedAVFoundationCameraID: String? {
        let value = UserDefaults.standard.string(forKey: role.avFoundationCameraDefaultsKey)
        return value?.isEmpty == false ? value : nil
    }

    func selectAVFoundationCamera(uniqueID: String?) {
        let normalizedID = uniqueID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalizedID, !normalizedID.isEmpty {
            UserDefaults.standard.set(normalizedID, forKey: role.avFoundationCameraDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: role.avFoundationCameraDefaultsKey)
        }

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureAVFoundationFallbackOnSessionQueue()
            self.startFallbackIfAvailable(detail: "Using the selected AVFoundation RGB camera.")
        }
    }

    private func installDeviceObservers() {
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard notification.object is AVCaptureDevice else { return }
            self?.sessionQueue.async {
                self?.configureAVFoundationFallbackOnSessionQueue()
                self?.startFallbackIfAvailable()
            }
        })
        notificationTokens.append(center.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self, let device = notification.object as? AVCaptureDevice else { return }
            self.sessionQueue.async {
                guard self.videoSession?.inputs.compactMap({ ($0 as? AVCaptureDeviceInput)?.device.uniqueID })
                    .contains(device.uniqueID) == true else { return }
                self.videoSession?.stopRunning()
                self.previewLayer.session = nil
                self.videoSession = nil
                if self.activeSource == .avFoundationRGB {
                    self.activeSource = nil
                    self.advanceDeliveryGeneration()
                    self.report(.reconnecting, detail: "RGB fallback camera disconnected.")
                }
                self.configureAVFoundationFallbackOnSessionQueue()
                self.startFallbackIfAvailable()
            }
        })
        notificationTokens.append(center.addObserver(
            forName: Self.depthCameraReadyNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.sessionQueue.async {
                guard let self, !self.usesLegacyLuxonisUVCMode else { return }
                self.depthClient?.updateSocketPath(self.configuredDepthCameraSocketPath)
                guard self.wantsRunning else { return }
                self.expectedDepthRunGeneration = self.depthClient?.start()
                self.depthClient?.reconnectNow()
            }
        })
    }

    private var configuredDepthCameraSocketPath: String? {
        let defaultKey: String
        let fallbackFilename: String
        switch role {
        case .face:
            defaultKey = Self.depthCameraSocketDefaultsKey
            fallbackFilename = "depth-camera.sock"
        case .belly:
            defaultKey = "ROBDepthCameraSocketPathBelly"
            fallbackFilename = "depth-camera-belly.sock"
        }
        let path = UserDefaults.standard.string(forKey: defaultKey)
        // If not set, provide a default in Application Support to prevent failures
        if path?.isEmpty == false { return path }
        
        let fileManager = FileManager.default
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let serviceDir = appSupport.appendingPathComponent("Cerebro")
        try? fileManager.createDirectory(at: serviceDir, withIntermediateDirectories: true)
        
        let fallbackPath = serviceDir.appendingPathComponent(fallbackFilename).path
        UserDefaults.standard.set(fallbackPath, forKey: defaultKey)
        return fallbackPath
    }

    private var configuredCameraMxid: String? {
        let mxidKey: String
        switch role {
        case .face:
            mxidKey = "ROBFaceCameraMXID"
        case .belly:
            mxidKey = "ROBBellyCameraMXID"
        }
        let mxid = UserDefaults.standard.string(forKey: mxidKey)
        return mxid?.isEmpty == false ? mxid : nil
    }

    private var usesLegacyLuxonisUVCMode: Bool {
        UserDefaults.standard.bool(forKey: Self.legacyLuxonisUVCDefaultsKey)
    }

    private func installDepthCameraClient() {
        let shouldLaunchPython = true
        let client = DepthCameraServiceClient(
            socketPath: configuredDepthCameraSocketPath,
            mxid: configuredCameraMxid,
            shouldLaunchPython: shouldLaunchPython,
            role: role
        )
        client.onStateChange = { [weak self] state, detail, sourceGeneration in
            guard let self else { return }
            self.sessionQueue.async {
                guard self.expectedDepthRunGeneration == sourceGeneration else { return }
                if self.usesLegacyLuxonisUVCMode {
                    if self.activeSource == .depthAIService {
                        self.activeSource = nil
                        self.advanceDeliveryGeneration()
                    }
                    self.startFallbackIfAvailable(
                        detail: "Explicit legacy RGB-only UVC mode is active."
                    )
                    return
                }
                if state == .reconnecting || state == .unavailable {
                    if self.activeSource == .depthAIService {
                        self.activeSource = nil
                        self.advanceDeliveryGeneration()
                    }
                    self.startFallbackIfAvailable(detail: detail.map {
                        "RGB fallback active while DepthAI reconnects: \($0)"
                    })
                    if self.activeSource == .avFoundationRGB {
                        return
                    }
                } else if state == .connecting, self.activeSource == .avFoundationRGB {
                    self.report(.streamingRGB, detail: detail.map {
                        "RGB fallback active while DepthAI connects: \($0)"
                    })
                    return
                }
                self.report(state, detail: detail)
            }
        }
        client.onFrame = { [weak self] frameSet, sourceGeneration in
            self?.receivedDepthFrameSet(frameSet, sourceGeneration: sourceGeneration)
        }
        depthClient = client
    }

    private func receivedDepthFrameSet(
        _ frameSet: CameraFrameSet,
        sourceGeneration: UInt64
    ) {
        let ingressGeneration = currentDeliveryGeneration()
        depthIngressLock.lock()
        // Replace unprocessed input. Session setup/teardown must never leave
        // hundreds of old RGB-D frames queued ahead of live clearance checks.
        pendingDepthFrame = (frameSet, sourceGeneration, ingressGeneration)
        let schedule = !depthIngressScheduled
        depthIngressScheduled = true
        depthIngressLock.unlock()
        if schedule { sessionQueue.async { [weak self] in self?.deliverNewestDepthFrame() } }
    }

    private func deliverNewestDepthFrame() {
        depthIngressLock.lock()
        let pending = pendingDepthFrame
        pendingDepthFrame = nil
        depthIngressLock.unlock()
        defer {
            depthIngressLock.lock()
            let again = pendingDepthFrame != nil
            if !again { depthIngressScheduled = false }
            depthIngressLock.unlock()
            if again { sessionQueue.async { [weak self] in self?.deliverNewestDepthFrame() } }
        }
        guard let (frameSet, sourceGeneration, ingressGeneration) = pending,
              self.wantsRunning,
                  !self.usesLegacyLuxonisUVCMode,
              self.expectedDepthRunGeneration == sourceGeneration,
              self.deliveryGenerationIsCurrent(ingressGeneration) else { return }
        var deliveryGeneration = ingressGeneration
        if self.activeSource != .depthAIService {
            self.advanceDeliveryGeneration()
            deliveryGeneration = self.currentDeliveryGeneration()
            self.activeSource = .depthAIService
            self.stopFallbackCaptureAndDrainCallbacks()
            self.installDepthPreviewLayer(generation: deliveryGeneration)
            self.report(.streamingRGBD, detail: "Receiving synchronized RGB and aligned depth.")
        }
        let runtimeIdentity = frameSet.intrinsics?.runtimeCalibration?.identity
        if runtimeCalibrationStreamIdentity.observe(runtimeIdentity) {
            // Source K and worker bytes may be unchanged while stereo R/T or
            // policy changes. Reject already queued callbacks and projections.
            self.advanceDeliveryGeneration()
            _ = runtimeCalibrationStreamIdentity.observe(runtimeIdentity)
            deliveryGeneration = self.currentDeliveryGeneration()
            self.installDepthPreviewLayer(generation: deliveryGeneration)
        }
        if role == .face {
            ROBArmRoutineVision.shared.updateRuntimeCalibrationContext(runtimeIdentity)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastDepthTimingLog >= 5, let captured = frameSet.capturedAtMilliseconds {
            lastDepthTimingLog = now
            NSLog("Camera %@ capture-to-consumer age %.1f ms, RGB-D %dx%d", role.rawValue,
                  Date().timeIntervalSince1970 * 1000 - captured,
                  frameSet.alignedDepth?.width ?? 0, frameSet.alignedDepth?.height ?? 0)
        }
        self.enqueueLatestPreview(frameSet.rgbSampleBuffer, generation: deliveryGeneration)
        self.deliverLatest(frameSet, generation: deliveryGeneration)
    }

    private func enqueueLatestPreview(_ sampleBuffer: CMSampleBuffer, generation: UInt64) {
        previewLock.lock()
        guard previewVisible, !previewDeliveryInFlight else {
            previewLock.unlock()
            return
        }
        previewDeliveryInFlight = true
        let previewGeneration = previewVisibilityGeneration
        previewLock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer {
                self.previewLock.lock()
                self.previewDeliveryInFlight = false
                self.previewLock.unlock()
            }
            guard self.deliveryGenerationIsCurrent(generation),
                  self.previewVisibilityIsCurrent(previewGeneration, visible: true),
                  let renderer = self.depthPreviewLayer?.sampleBufferRenderer else {
                return
            }
            // A flush is asynchronous. Enqueuing into it can discard the new
            // frame or leave the display stalled again before it completes.
            guard !self.depthPreviewRecoveryInFlight else { return }
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                self.recoverDepthPreviewRenderer(
                    renderer,
                    previewGeneration: previewGeneration,
                    generation: generation
                )
            } else if renderer.isReadyForMoreMediaData {
                renderer.enqueue(sampleBuffer)
                self.depthPreviewLastEnqueueTime = CACurrentMediaTime()
                self.depthPreviewAwaitingFrameAfterRecovery = false
            } else if CACurrentMediaTime() - self.depthPreviewLastEnqueueTime
                        >= Self.depthPreviewStallTimeout {
                // A full display queue need not report .failed. Without a
                // deadline we drop every RGB frame forever while depth and
                // perception continue updating independently.
                self.recoverDepthPreviewRenderer(
                    renderer,
                    previewGeneration: previewGeneration,
                    generation: generation
                )
            }
        }
    }

    /// Capture is independent of the diagnostic display. If macOS invalidates
    /// the display renderer, reset it and let the next live frame repopulate the
    /// preview instead of leaving a permanent black image under active overlays.
    private func recoverDepthPreviewRenderer(
        _ renderer: AVSampleBufferVideoRenderer,
        previewGeneration: UInt64,
        generation: UInt64
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !depthPreviewRecoveryInFlight else { return }
        guard !depthPreviewAwaitingFrameAfterRecovery else {
            NSLog("Camera %@ preview made no progress after flushing; replacing renderer", role.rawValue)
            replaceDepthPreviewLayer()
            return
        }
        depthPreviewRecoveryInFlight = true
        depthPreviewRecoveryGeneration &+= 1
        let recoveryGeneration = depthPreviewRecoveryGeneration
        let detail = renderer.error?.localizedDescription
            ?? (renderer.requiresFlushToResumeDecoding
                ? "renderer requested a decoder reset"
                : "renderer stopped accepting live frames")
        NSLog("Camera %@ preview renderer stalled; flushing: %@", role.rawValue, detail)
        renderer.flush(removingDisplayedImage: true) { [weak self, weak renderer] in
            DispatchQueue.main.async {
                guard let self, let renderer else { return }
                guard self.deliveryGenerationIsCurrent(generation),
                      self.previewVisibilityIsCurrent(previewGeneration, visible: true),
                      self.depthPreviewLayer?.sampleBufferRenderer === renderer,
                      self.depthPreviewRecoveryGeneration == recoveryGeneration else {
                    return
                }
                self.depthPreviewRecoveryInFlight = false
                self.depthPreviewLastEnqueueTime = CACurrentMediaTime()
                self.depthPreviewAwaitingFrameAfterRecovery = true
                NSLog("Camera %@ preview renderer flushed; waiting for a live frame", self.role.rawValue)
            }
        }
        // A wedged renderer may never complete its flush. Replace only that
        // renderer; capture, depth processing, and other consumers stay live.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.depthPreviewStallTimeout) { [weak self, weak renderer] in
            guard let self, let renderer,
                  self.deliveryGenerationIsCurrent(generation),
                  self.previewVisibilityIsCurrent(previewGeneration, visible: true),
                  self.depthPreviewLayer?.sampleBufferRenderer === renderer,
                  self.depthPreviewRecoveryGeneration == recoveryGeneration,
                  self.depthPreviewRecoveryInFlight else { return }
            NSLog("Camera %@ preview flush timed out; replacing renderer", self.role.rawValue)
            self.replaceDepthPreviewLayer()
        }
    }

    private func deliverLatest(_ frameSet: CameraFrameSet, generation: UInt64) {
        guard !ROBCameraPower.isStandby else { return }
        deliveryLock.lock()
        guard generation == acceptedDeliveryGeneration else {
            deliveryLock.unlock()
            return
        }
        let shouldDeliverToPerception = !deliveryInFlight
        if shouldDeliverToPerception {
            deliveryInFlight = true
        }
        deliveryLock.unlock()

        var identified = frameSet
        identified.captureStreamID = "\(markerlessStreamID.uuidString)-\(generation)"
        let identifiedFrame = identified
        ROBLocalObservationStore.shared.offer(identifiedFrame, role: role)

        // Network video owns its own newest-frame gate and must not inherit the
        // latency of the synchronous Vision work performed by the UI delegate.
        videoSampleHandler?(frameSet.rgbSampleBuffer)
        recordingFrameHandler?(identifiedFrame)
        ROBMarkerlessVisionService.shared.offer(identifiedFrame, role: role, streamID: identifiedFrame.captureStreamID!)
        ROBTorsoControlCenter.shared.vision.offer(identifiedFrame, role: role, streamID: identifiedFrame.captureStreamID!)
        guard shouldDeliverToPerception else { return }

        deliveryQueue.async { [weak self] in
            guard let self else { return }
            self.deliveryLock.lock()
            let shouldDeliver = generation == self.acceptedDeliveryGeneration
            self.deliveryLock.unlock()
            if shouldDeliver {
                self.delegate?.cameraManager(self, didOutput: identifiedFrame)
            }
            self.deliveryLock.lock()
            self.deliveryInFlight = false
            self.deliveryLock.unlock()
        }
    }

    /// Invalidates already queued frames whenever capture stops or ownership
    /// moves between the RGB-only and RGB-D providers. Called on sessionQueue.
    private func advanceDeliveryGeneration() {
        lifecycleGeneration &+= 1
        runtimeCalibrationStreamIdentity = CameraRuntimeCalibrationStreamIdentity()
        deliveryLock.lock()
        acceptedDeliveryGeneration = lifecycleGeneration
        acceptedFallbackOutputID = nil
        acceptedFallbackOutputGeneration = nil
        deliveryLock.unlock()
    }

    private func currentDeliveryGeneration() -> UInt64 {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        return acceptedDeliveryGeneration
    }

    private func deliveryGenerationIsCurrent(_ generation: UInt64) -> Bool {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        return generation == acceptedDeliveryGeneration
    }

    private func previewVisibilityIsCurrent(
        _ generation: UInt64,
        visible: Bool
    ) -> Bool {
        previewLock.lock()
        defer { previewLock.unlock() }
        return previewVisibilityGeneration == generation && previewVisible == visible
    }

    private func currentPreviewVisibility() -> (visible: Bool, generation: UInt64) {
        previewLock.lock()
        defer { previewLock.unlock() }
        return (previewVisible, previewVisibilityGeneration)
    }

    private func configureAVFoundationFallback() {
        sessionQueue.async { [weak self] in
            self?.configureAVFoundationFallbackOnSessionQueue()
        }
    }

    private func configureAVFoundationFallbackOnSessionQueue() {
        guard !ROBCameraPower.isStandby else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard !cameraAuthorizationRequestInFlight else { return }
            cameraAuthorizationRequestInFlight = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                self?.sessionQueue.async {
                    guard let self else { return }
                    self.cameraAuthorizationRequestInFlight = false
                    self.configureAVFoundationFallbackOnSessionQueue()
                    self.startFallbackIfAvailable()
                    self.reportUnavailableIfNoUsableSource(
                        detail: "Camera access was not granted and no alternate source is available."
                    )
                }
            }
            return
        case .denied:
            removeAVFoundationFallback(detail: "Camera access is denied in System Settings.")
            return
        case .restricted:
            removeAVFoundationFallback(detail: "Camera access is restricted on this Mac.")
            return
        @unknown default:
            removeAVFoundationFallback(detail: "Camera authorization is unavailable.")
            return
        }

        let eligibleDevices = eligibleAVFoundationDevices
        let defaultDevice = AVCaptureDevice.default(for: .video)
        let preferredDevice: AVCaptureDevice?
        if let selectedID = selectedAVFoundationCameraID {
            preferredDevice = eligibleDevices.first { $0.uniqueID == selectedID }
            guard preferredDevice != nil else {
                removeAVFoundationFallback(
                    detail: "The selected AVFoundation camera is not currently connected."
                )
                return
            }
        } else {
            preferredDevice = eligibleDevices.first ?? defaultDevice.flatMap {
                isEligibleAVFoundationDevice($0) ? $0 : nil
            }
        }

        guard let cameraDevice = preferredDevice else {
            removeAVFoundationFallback(
                detail: "No eligible RGB fallback camera is currently available."
            )
            return
        }

        if let currentID = videoSession?.inputs.compactMap({ ($0 as? AVCaptureDeviceInput)?.device.uniqueID }).first,
           currentID == cameraDevice.uniqueID {
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: cameraDevice)
            let session = AVCaptureSession()
            session.beginConfiguration()
            let requestedPreset = Self.capturePreset(for: captureResolutionOverride)
            session.sessionPreset = session.canSetSessionPreset(requestedPreset) ? requestedPreset : .low
            guard session.canAddInput(input) else { throw CameraError.cannotAddInput }
            session.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            output.setSampleBufferDelegate(self, queue: captureQueue)
            guard session.canAddOutput(output) else { throw CameraError.cannotAddOutput }
            session.addOutput(output)
            session.commitConfiguration()

            videoSession?.stopRunning()
            previewLayer.session = nil
            if activeSource == .avFoundationRGB {
                activeSource = nil
                advanceDeliveryGeneration()
            }
            videoSession = session
            videoDataOutput = output
            // The local preview connection is installed only while the
            // diagnostics window is actually visible.
            if currentPreviewVisibility().visible {
                previewLayer.session = session
            }
        } catch {
            removeAVFoundationFallback(
                detail: "RGB fallback could not bind: \(error.localizedDescription)"
            )
        }
    }

    private var eligibleAVFoundationDevices: [AVCaptureDevice] {
        deviceDiscoverySession.devices.filter(isEligibleAVFoundationDevice)
    }

    private func isEligibleAVFoundationDevice(_ device: AVCaptureDevice) -> Bool {
        guard !usesLegacyLuxonisUVCMode else { return true }
        let identity = "\(device.localizedName) \(device.manufacturer) \(device.modelID)".lowercased()
        return !identity.contains("luxonis") && !identity.contains("oak")
    }

    private func removeAVFoundationFallback(detail: String) {
        videoSession?.stopRunning()
        previewLayer.session = nil
        videoSession = nil
        videoDataOutput = nil
        let wasActiveFallback = activeSource == .avFoundationRGB
        if wasActiveFallback {
            activeSource = nil
            advanceDeliveryGeneration()
        }
        guard wantsRunning else { return }
        if sourceMayStillArriveFromDepthAI {
            if wasActiveFallback {
                report(.reconnecting, detail: detail)
            }
        } else {
            report(.unavailable, detail: detail)
        }
    }

    private static func normalizedResolution(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              value.caseInsensitiveCompare("Source") != .orderedSame else { return nil }
        let parts = value.lowercased().split(separator: "x")
        guard parts.count == 2,
              let width = Int(parts[0]), let height = Int(parts[1]),
              (320 ... 4096).contains(width), (240 ... 2160).contains(height) else { return nil }
        return "\(width)x\(height)"
    }

    private static func capturePreset(for resolution: String?) -> AVCaptureSession.Preset {
        switch resolution {
        case "3840x2160": return .hd4K3840x2160
        case "1920x1080": return .hd1920x1080
        case "1280x720": return .hd1280x720
        default: return .low
        }
    }

    private var sourceMayStillArriveFromDepthAI: Bool {
        !usesLegacyLuxonisUVCMode && configuredDepthCameraSocketPath != nil
    }

    private func reportUnavailableIfNoUsableSource(detail: String) {
        guard wantsRunning,
              activeSource == nil,
              videoSession == nil,
              !cameraAuthorizationRequestInFlight,
              !sourceMayStillArriveFromDepthAI else { return }
        report(.unavailable, detail: detail)
    }

    private func startFallbackIfAvailable(detail: String? = nil) {
        guard !ROBCameraPower.isStandby, wantsRunning, activeSource != .depthAIService, let session = videoSession else { return }
        if activeSource != .avFoundationRGB {
            advanceDeliveryGeneration()
            installAVFoundationPreviewLayer(generation: currentDeliveryGeneration())
        }
        activeSource = .avFoundationRGB
        if let videoDataOutput {
            deliveryLock.lock()
            acceptedFallbackOutputID = ObjectIdentifier(videoDataOutput)
            acceptedFallbackOutputGeneration = acceptedDeliveryGeneration
            deliveryLock.unlock()
        }
        if !session.isRunning {
            session.startRunning()
        }
        report(.streamingRGB, detail: detail ?? "Using the AVFoundation RGB-only fallback.")
    }

    /// `stopRunning()` prevents new capture, while draining the serial delegate
    /// queue ensures callbacks already emitted by the old run cannot execute
    /// after a subsequent run has installed its generation token.
    private func stopFallbackCaptureAndDrainCallbacks() {
        videoSession?.stopRunning()
        captureQueue.sync {}
    }

    private func installAVFoundationPreviewLayer(generation: UInt64) {
        let preview = currentPreviewVisibility()
        guard preview.visible else {
            previewLayer.session = nil
            return
        }
        // Setting this property implicitly creates the preview connection. It
        // stays on the session queue with the rest of the capture graph.
        previewLayer.session = videoSession
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.deliveryGenerationIsCurrent(generation),
                  self.previewVisibilityIsCurrent(preview.generation, visible: true) else {
                return
            }
            self.depthPreviewLayer?.removeFromSuperlayer()
            self.depthPreviewLayer = nil
            self.depthPreviewRecoveryInFlight = false

            self.previewLayer.videoGravity = .resizeAspectFill
            self.installPreviewBackgroundLayer(self.previewLayer)
        }
    }

    private func installDepthPreviewLayer(generation: UInt64) {
        let preview = currentPreviewVisibility()
        guard preview.visible else { return }
        previewLayer.session = nil
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.deliveryGenerationIsCurrent(generation),
                  self.previewVisibilityIsCurrent(preview.generation, visible: true) else {
                return
            }
            self.previewLayer.removeFromSuperlayer()

            self.replaceDepthPreviewLayer()
        }
    }

    private func replaceDepthPreviewLayer() {
        dispatchPrecondition(condition: .onQueue(.main))
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspectFill
        depthPreviewLayer?.removeFromSuperlayer()
        depthPreviewLayer = layer
        depthPreviewRecoveryInFlight = false
        depthPreviewAwaitingFrameAfterRecovery = false
        depthPreviewLastEnqueueTime = CACurrentMediaTime()
        installPreviewBackgroundLayer(layer)
    }

    /// Keep AppKit's stable backing layer as the owner of overlay subviews.
    /// Replacing the view's root layer with a camera renderer can detach or
    /// invalidate the renderer when AppKit rebuilds the view hierarchy.
    private func installPreviewBackgroundLayer(_ layer: CALayer) {
        dispatchPrecondition(condition: .onQueue(.main))
        containerView.wantsLayer = true
        guard let rootLayer = containerView.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = rootLayer.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.removeFromSuperlayer()
        rootLayer.insertSublayer(layer, at: 0)
        CATransaction.commit()
    }

    private func removePreviewLayers(previewGeneration: UInt64, forStandby: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  forStandby ? ROBCameraPower.isStandby : self.previewVisibilityIsCurrent(previewGeneration, visible: false) else {
                return
            }
            self.previewLayer.removeFromSuperlayer()
            self.depthPreviewLayer?.sampleBufferRenderer.flush(
                removingDisplayedImage: true,
                completionHandler: nil
            )
            self.depthPreviewLayer?.removeFromSuperlayer()
            self.depthPreviewLayer = nil
            self.depthPreviewRecoveryInFlight = false
        }
    }

    private func report(_ state: CameraSourceState, detail: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.cameraManager(self, didChange: state, detail: detail)
        }
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        deliveryLock.lock()
        let ingressGeneration = acceptedFallbackOutputID == ObjectIdentifier(output)
            ? acceptedFallbackOutputGeneration
            : nil
        deliveryLock.unlock()
        guard let ingressGeneration else { return }
        sessionQueue.async { [weak self] in
            guard let self,
                  self.wantsRunning,
                  self.activeSource != .depthAIService,
                  self.deliveryGenerationIsCurrent(ingressGeneration) else { return }
            self.fallbackSequence &+= 1
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let timestampNanoseconds: UInt64
            if timestamp.isNumeric && timestamp.seconds >= 0 && timestamp.seconds < Double(UInt64.max) / 1_000_000_000 {
                timestampNanoseconds = UInt64(timestamp.seconds * 1_000_000_000)
            } else {
                timestampNanoseconds = DispatchTime.now().uptimeNanoseconds
            }
            self.deliverLatest(CameraFrameSet(
                source: .avFoundationRGB,
                sequence: self.fallbackSequence,
                timestampNanoseconds: timestampNanoseconds,
                rgbSampleBuffer: sampleBuffer,
                alignedDepth: nil,
                capturedAtMilliseconds: Self.captureMilliseconds(timestamp, clock: self.videoSession?.synchronizationClock)
            ), generation: ingressGeneration)
        }
    }

    /// AVFoundation timestamps belong to the capture session's synchronization
    /// clock. Convert the exposure to host time before mapping it to Unix time.
    /// An invalid timestamp never inherits a fresh receipt time.
    private static func captureMilliseconds(_ stamp: CMTime, clock: CMClock?) -> Double? {
        guard stamp.isNumeric, let clock else { return nil }
        let host = CMClockGetHostTimeClock()
        let exposure = CMSyncConvertTime(stamp, from: clock, to: host)
        let age = CMTimeSubtract(CMClockGetTime(host), exposure).seconds
        guard age.isFinite, age >= 0 else { return nil }
        return (Date().timeIntervalSince1970 - age) * 1000
    }
}

private final class DepthCameraServiceClient {
    private static let protocolMagic = Data([0x43, 0x44, 0x50, 0x31]) // CDP1
    private static let protocolVersion = 2
    private static let maximumHeaderBytes = 64 * 1024
    private static let maximumPayloadBytes = 64 * 1024 * 1024

    private let queue = DispatchQueue(label: "com.orbitusrobotics.Cerebro.depth-camera-ipc")
    private let lifecycleLock = NSLock()
    private var socketPath: String?
    private var connection: NWConnection?
    private var receiveBuffer = Data()
    private struct PendingPacket {
        let header: DepthCameraPacketHeader
        let headerLength: Int
        let packetLength: Int
    }
    private var pendingPacket: PendingPacket?
    private var shouldRun = false
    private var reconnectAttempt = 0
    private var reconnectWorkItem: DispatchWorkItem?
    private var reportedStreaming = false
    private var requestedShouldRun = false
    private var requestedRunGeneration: UInt64 = 0
    private var activeRunGeneration: UInt64 = 0
    private static let pythonGracefulShutdownSeconds: TimeInterval = 1.0
    private static let pythonForcedShutdownSeconds: TimeInterval = 0.5
    private static let pythonRelaunchBaseDelaySeconds: TimeInterval = 0.5
    private static let pythonRelaunchMaximumDelaySeconds: TimeInterval = 8.0
    private static let pythonHealthyRunSeconds: TimeInterval = 10.0
    // Even USB2 streams at >= 2 fps. Time raw IPC frames, before UI and inference throttles.
    private static let frontFrameStallSeconds: TimeInterval = 12
    private var lastFrontFrameUptime: TimeInterval?
    private static let receiveBufferCompactionThresholdBytes = 64 * 1024 * 1024
    private var pythonProcess: Process?
    private var pythonRelaunchWorkItem: DispatchWorkItem?
    private var pythonRelaunchAttempt = 0
    private var pythonRelaunchGeneration: UInt64 = 0
    private var mxid: String?
    private let shouldLaunchPython: Bool
    private let role: CameraRole
    private var captureResolutionOverride: String?
    private var captureStereoModeOverride: String?

    var onFrame: ((CameraFrameSet, UInt64) -> Void)?
    var onStateChange: ((CameraSourceState, String?, UInt64) -> Void)?

    init(socketPath: String?, mxid: String? = nil, shouldLaunchPython: Bool = false, role: CameraRole = .face) {
        self.socketPath = socketPath
        self.mxid = mxid
        self.shouldLaunchPython = shouldLaunchPython
        self.role = role
    }

    func updateSocketPath(_ path: String?) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.socketPath != path {
                self.socketPath = path
                self.cancelConnection()
                if self.shouldLaunchPython {
                    self.stopPythonProcess()
                }
            }
        }
    }

    func updateCaptureConfiguration(resolution: String?, stereoMode: String?, restart: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.captureResolutionOverride = resolution
            self.captureStereoModeOverride = stereoMode
            guard restart, self.shouldLaunchPython, self.shouldRun else { return }
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.cancelConnection()
            self.pythonRelaunchAttempt = 0
            self.stopPythonProcess()
            self.launchPythonProcess()
            self.connectIfPossible()
        }
    }
    
    private func launchPythonProcess() {
        guard !ROBCameraPower.isStandby, let socketPath = socketPath, !socketPath.isEmpty else { return }
        guard stopPythonProcess() else {
            // Retain ownership and wait before trying again. Never launch a second owner.
            schedulePythonRelaunch()
            return
        }

        guard let scriptPath = Bundle.main.path(forResource: "Webcam_color", ofType: "py") else {
            print("Webcam_color.py missing")
            schedulePythonRelaunch()
            return
        }
        let parentPid = String(ProcessInfo.processInfo.processIdentifier)
        
        let resolution = captureResolutionOverride ?? ROBMLXRuntime.shared.mainCameraResolution
        let parts = resolution.components(separatedBy: "x")
        let width = parts.first ?? "1280"
        let height = parts.last ?? "720"
        
        var args = [scriptPath, "--socket", socketPath, "--parent-pid", parentPid, "--role", role.rawValue, "--width", width, "--height", height]
        if let stereoMode = captureStereoModeOverride { args.append(contentsOf: ["--stereo-mode", stereoMode]) }
        if let mxid = mxid, !mxid.isEmpty {
            args.append(contentsOf: ["--mxid", mxid])
        }
        if role == .face, let activeProject = ROBDatasetManager.shared.activeProject,
           let resources = Bundle.main.resourceURL {
            let stem = "yolov8_\(activeProject.lowercased())_6shave"
            let folders = [resources.appendingPathComponent("Models"),
                           resources.deletingLastPathComponent().appendingPathComponent("Models")]
            if folders.contains(where: {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent(stem + ".blob").path)
                    && FileManager.default.fileExists(atPath: $0.appendingPathComponent(stem + ".json").path)
            }) {
                args.append(contentsOf: ["--model-name", activeProject])
            }
        }
        
        do {
            let task = try ROBPythonRuntime.shared.newTask(withArguments: args)
            task.standardInput = Pipe() // Keeps standard input linked via an active pipe so child detects exit instantly
            task.terminationHandler = { [weak self] terminatedProcess in
                self?.queue.async { [weak self] in
                    self?.pythonProcessDidTerminate(terminatedProcess)
                }
            }
            try task.run()
            pythonProcess = task
            lastFrontFrameUptime = nil
            queue.asyncAfter(deadline: .now() + Self.pythonHealthyRunSeconds) { [weak self, weak task] in
                guard let self, let task,
                      self.pythonProcess === task,
                      task.isRunning else {
                    return
                }
                self.pythonRelaunchAttempt = 0
            }
        } catch {
            pythonProcess = nil
            print("Failed to launch DepthAI python script: \(error.localizedDescription)")
            schedulePythonRelaunch()
        }
    }

    @discardableResult private func stopPythonProcess() -> Bool {
        cancelPythonRelaunch()
        guard let process = pythonProcess else { return true }
        process.terminationHandler = nil

        if process.isRunning {
            process.terminate()
            waitForPythonProcessExit(
                process,
                timeout: Self.pythonGracefulShutdownSeconds
            )
        }
        if process.isRunning {
            let ownedPID = process.processIdentifier
            if ownedPID > 0 {
                _ = Darwin.kill(ownedPID, SIGKILL)
            }
            waitForPythonProcessExit(
                process,
                timeout: Self.pythonForcedShutdownSeconds
            )
        }
        guard !process.isRunning else { return false }
        pythonProcess = nil
        return true
    }

    private func waitForPythonProcessExit(_ process: Process, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    private func recordFrontHelperFrame() {
        guard role == .face, shouldLaunchPython, let process = pythonProcess else { return }
        let first = lastFrontFrameUptime == nil
        lastFrontFrameUptime = ProcessInfo.processInfo.systemUptime
        if first {
            checkFrontFrameStream(process, generation: activeRunGeneration)
        }
    }

    private func checkFrontFrameStream(_ process: Process, generation: UInt64) {
        guard pythonProcess === process, process.isRunning, shouldRun,
              activeRunGeneration == generation, !ROBCameraPower.isStandby,
              let last = lastFrontFrameUptime else { return }
        let remaining = last + Self.frontFrameStallSeconds - ProcessInfo.processInfo.systemUptime
        if remaining > 0 {
            queue.asyncAfter(deadline: .now() + remaining) { [weak self, weak process] in
                if let process { self?.checkFrontFrameStream(process, generation: generation) }
            }
            return
        }
        // A plugged-in OAK can wedge inside native pipeline shutdown with both the
        // child and socket still alive. Reap only this previously streaming worker.
        lastFrontFrameUptime = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        cancelConnection()
        onStateChange?(.reconnecting, "Front depth camera stopped sending frames. Restarting its helper.", generation)
        stopPythonProcess()
        schedulePythonRelaunch()
    }

    private func pythonProcessDidTerminate(_ process: Process) {
        guard pythonProcess === process else { return }
        pythonProcess = nil
        process.terminationHandler = nil
        guard shouldLaunchPython, shouldRun else { return }

        cancelConnection()
        onStateChange?(
            .reconnecting,
            "Depth camera helper exited with status \(process.terminationStatus).",
            activeRunGeneration
        )
        schedulePythonRelaunch()
    }

    private func cancelPythonRelaunch() {
        pythonRelaunchGeneration &+= 1
        pythonRelaunchWorkItem?.cancel()
        pythonRelaunchWorkItem = nil
    }

    private func schedulePythonRelaunch() {
        guard shouldLaunchPython, shouldRun, pythonRelaunchWorkItem == nil else { return }

        let exponent = min(pythonRelaunchAttempt, 4)
        let delay = min(
            Self.pythonRelaunchBaseDelaySeconds * pow(2.0, Double(exponent)),
            Self.pythonRelaunchMaximumDelaySeconds
        )
        pythonRelaunchAttempt = min(pythonRelaunchAttempt + 1, 4)
        pythonRelaunchGeneration &+= 1
        let generation = pythonRelaunchGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.pythonRelaunchGeneration == generation else { return }
            self.pythonRelaunchWorkItem = nil
            guard self.shouldLaunchPython, self.shouldRun else { return }
            self.launchPythonProcess()
            self.connectIfPossible()
        }
        pythonRelaunchWorkItem = workItem
        queue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    @discardableResult
    func start() -> UInt64 {
        lifecycleLock.lock()
        let shouldEnqueue = !requestedShouldRun
        if shouldEnqueue {
            requestedShouldRun = true
            requestedRunGeneration &+= 1
        }
        let generation = requestedRunGeneration
        lifecycleLock.unlock()
        if shouldEnqueue {
            queue.async { [weak self] in
                guard let self else { return }
                self.activeRunGeneration = generation
                self.shouldRun = true
                if self.shouldLaunchPython && (self.pythonProcess == nil || self.pythonProcess?.isRunning == false) {
                    self.pythonRelaunchAttempt = 0
                    self.launchPythonProcess()
                }
                self.connectIfPossible()
            }
        }
        return generation
    }

    func stop(completion: ((Bool) -> Void)? = nil) {
        lifecycleLock.lock()
        guard requestedShouldRun || completion != nil else {
            lifecycleLock.unlock()
            return
        }
        requestedShouldRun = false
        requestedRunGeneration &+= 1
        let generation = requestedRunGeneration
        lifecycleLock.unlock()
        queue.async {
            self.activeRunGeneration = generation
            self.shouldRun = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.cancelConnection()
            var childStopped = true
            if self.shouldLaunchPython {
                self.pythonRelaunchAttempt = 0
                childStopped = self.stopPythonProcess()
            }
            self.onStateChange?(.stopped, nil, generation)
            completion?(childStopped)
        }
    }

    func reconnectNow() {
        queue.async { [weak self] in
            guard let self, self.shouldRun else { return }
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.reconnectAttempt = 0
            self.cancelConnection()
            if self.shouldLaunchPython {
                self.pythonRelaunchAttempt = 0
                self.stopPythonProcess()
                self.launchPythonProcess()
            }
            self.connectIfPossible()
        }
    }

    private func connectIfPossible() {
        guard !ROBCameraPower.isStandby, shouldRun, connection == nil else { return }
        guard let socketPath, !socketPath.isEmpty else {
            scheduleReconnect(detail: "Depth camera service has not published its socket yet.")
            return
        }

        onStateChange?(.connecting, "Connecting to the DepthAI helper.", activeRunGeneration)
        let newConnection = NWConnection(to: .unix(path: socketPath), using: .tcp)
        connection = newConnection
        newConnection.stateUpdateHandler = { [weak self, weak newConnection] state in
            guard let self, let newConnection, self.connection === newConnection else { return }
            switch state {
            case .ready:
                self.reconnectAttempt = 0
                self.reportedStreaming = false
                self.resetPacketBuffer()
                self.receiveNext(on: newConnection)
            case .failed(let error):
                self.connection = nil
                self.resetPacketBuffer()
                newConnection.cancel()
                self.scheduleReconnect(detail: "Depth camera IPC failed: \(error.localizedDescription)")
            case .cancelled:
                if self.connection === newConnection {
                    self.connection = nil
                    self.resetPacketBuffer()
                }
            case .waiting(let error):
                self.connection = nil
                self.resetPacketBuffer()
                newConnection.cancel()
                self.scheduleReconnect(detail: "Depth camera IPC is waiting: \(error.localizedDescription)")
            default:
                break
            }
        }
        newConnection.start(queue: queue)
    }

    private func receiveNext(on activeConnection: NWConnection) {
        activeConnection.receive(minimumIncompleteLength: 1, maximumLength: 4 * 1024 * 1024) {
            [weak self, weak activeConnection] data, _, isComplete, error in
            guard let self, let activeConnection, self.connection === activeConnection else { return }

            if let data, !data.isEmpty {
                self.receiveBuffer.append(data)
                do {
                    try self.drainPackets()
                } catch {
                    self.onStateChange?(
                        .reconnecting,
                        "Rejected invalid DepthAI frame data: \(error.localizedDescription)",
                        self.activeRunGeneration
                    )
                    self.cancelConnection()
                    self.scheduleReconnect(detail: "The DepthAI helper sent an invalid frame.")
                    return
                }
            }

            if let error {
                self.cancelConnection()
                self.scheduleReconnect(detail: "Depth camera IPC read failed: \(error.localizedDescription)")
                return
            }
            if isComplete {
                self.cancelConnection()
                self.scheduleReconnect(detail: "Depth camera helper disconnected.")
                return
            }
            self.receiveNext(on: activeConnection)
        }
    }

    private func drainPackets() throws {
        do {
            try drainBufferedPackets()
        } catch {
            pendingPacket = nil
            throw error
        }
    }

    private func drainBufferedPackets() throws {
        while receiveBuffer.count >= 8 {
            let packet: PendingPacket
            if let pendingPacket {
                packet = pendingPacket
            } else {
                guard receiveBuffer.prefix(4) == Self.protocolMagic else {
                    throw DepthCameraIPCError.invalidMagic
                }
                let headerLength = try integer32BigEndian(in: receiveBuffer, offset: 4)
                guard headerLength > 0, headerLength <= Self.maximumHeaderBytes else {
                    throw DepthCameraIPCError.invalidLength
                }
                guard receiveBuffer.count >= 8 + headerLength else { return }

                let headerData = Data(receiveBuffer[8..<(8 + headerLength)])
                let header = try JSONDecoder().decode(DepthCameraPacketHeader.self, from: headerData)
                guard header.runtimeCalibration.map({ $0.cameraRole == role.rawValue }) ?? true else {
                    throw DepthCameraIPCError.invalidHeader
                }
                let expectedRGBLength = Self.expectedPayloadLength(
                    width: header.rgbWidth,
                    height: header.rgbHeight,
                    bytesPerPixel: 3
                )
                let expectedDepthLength = Self.expectedPayloadLength(
                    width: header.depthWidth,
                    height: header.depthHeight,
                    bytesPerPixel: 2
                )
                let expectedStereoLength = Self.expectedPayloadLength(
                    width: header.stereoWidth,
                    height: header.stereoHeight,
                    bytesPerPixel: 1
                )
                guard header.protocolVersion == Self.protocolVersion,
                      header.rgbFormat == "RGB888",
                      header.depthFormat == "DEPTH16LE",
                      header.depthUnit == "millimeter",
                      header.stereoFormat == "GRAY8",
                      header.rgbWidth == header.depthWidth,
                      header.rgbHeight == header.depthHeight,
                      let expectedRGBLength,
                      let expectedDepthLength,
                      let expectedStereoLength,
                      header.rgbLength == expectedRGBLength,
                      header.depthLength == expectedDepthLength,
                      header.rgbLength <= Self.maximumPayloadBytes,
                      header.leftLength == expectedStereoLength,
                      header.rightLength == expectedStereoLength,
                      header.rgbLength + header.depthLength + header.leftLength + header.rightLength <= Self.maximumPayloadBytes else {
                    throw DepthCameraIPCError.invalidHeader
                }

                let packetLength = 8 + headerLength + header.rgbLength + header.depthLength
                    + header.leftLength + header.rightLength
                // Decode and validate once while fragmented RGB/depth bytes arrive.
                // The buffer prefix stays unchanged until this whole packet is consumed.
                packet = PendingPacket(header: header, headerLength: headerLength, packetLength: packetLength)
                pendingPacket = packet
            }
            let header = packet.header
            let headerLength = packet.headerLength
            let packetLength = packet.packetLength
            guard receiveBuffer.count >= packetLength else { return }

            let rgbStart = 8 + headerLength
            let depthStart = rgbStart + header.rgbLength
            let leftStart = depthStart + header.depthLength
            let rightStart = leftStart + header.leftLength
            let rgbData = Data(receiveBuffer[rgbStart..<depthStart])
            let depthData = Data(receiveBuffer[depthStart..<leftStart])
            let leftData = Data(receiveBuffer[leftStart..<rightStart])
            let rightData = Data(receiveBuffer[rightStart..<packetLength])
            receiveBuffer.removeSubrange(0..<packetLength)
            pendingPacket = nil

            // Preserve normal streaming capacity. Compact only after an unusually
            // large packet leaves little live data relative to consumed storage.
            if packetLength >= Self.receiveBufferCompactionThresholdBytes,
               receiveBuffer.count <= packetLength / 2 {
                receiveBuffer = Data(receiveBuffer)
            }

            guard let sampleBuffer = autoreleasepool(invoking: {
                Self.makeRGBSampleBuffer(
                    rgbData: rgbData,
                    width: header.rgbWidth,
                    height: header.rgbHeight,
                    timestampNanoseconds: header.timestampNanoseconds
                )
            }) else {
                throw DepthCameraIPCError.cannotCreateSampleBuffer
            }

            if !reportedStreaming {
                reportedStreaming = true
                onStateChange?(.streamingRGBD, nil, activeRunGeneration)
            }
            recordFrontHelperFrame()

            let frameSet = CameraFrameSet(
                source: .depthAIService,
                sequence: header.sequence,
                timestampNanoseconds: header.timestampNanoseconds,
                rgbSampleBuffer: sampleBuffer,
                alignedDepth: CameraDepthFrame(
                    width: header.depthWidth,
                    height: header.depthHeight,
                    millimetersLittleEndian: depthData
                ),
                intrinsics: header.rgbIntrinsics.flatMap { values in
                    guard values.count == 9 else { return nil }
                    let result = CameraIntrinsics(
                        fx: values[0], fy: values[4], cx: values[2], cy: values[5],
                        calibrationSource: header.rgbIntrinsicsSource,
                        calibratedLensPosition: header.rgbCalibratedLensPosition,
                        frameLensPosition: header.rgbFrameLensPosition,
                        sourceSize: header.rgbSourceSize,
                        sourceIntrinsics: header.rgbSourceIntrinsics,
                        imageTransform: header.rgbImageTransform,
                        depthAlignmentMethod: header.depthAlignmentMethod,
                        inertial: header.imu.flatMap { $0.isValid ? $0 : nil },
                        cameraServiceSourceSHA256: header.runningServiceSourceSHA256,
                        runtimeCalibration: header.runtimeCalibration,
                        rgbOutputUndistorted: header.rgbOutputUndistorted,
                        depthIntrinsics: header.depthIntrinsics,
                        depthIntrinsicsSource: header.depthIntrinsicsSource,
                        depthSourceSize: header.depthSourceSize,
                        depthSourceIntrinsics: header.depthSourceIntrinsics,
                        depthImageTransform: header.depthImageTransform,
                        depthRGBGeometryCorrespondence: header.depthRGBGeometryCorrespondence,
                        rgbTransformationSize: header.rgbTransformationSize,
                        depthTransformationSize: header.depthTransformationSize,
                        rgbSourceDistortionCoefficients: header.rgbSourceDistortionCoefficients,
                        depthSourceDistortionCoefficients: header.depthSourceDistortionCoefficients,
                        rgbSourceDistortionModel: header.rgbSourceDistortionModel,
                        depthSourceDistortionModel: header.depthSourceDistortionModel,
                        stereoMode: header.stereoMode,
                        stereoModeSource: header.stereoModeSource,
                        stereoExtendedDisparity: header.stereoExtendedDisparity,
                        stereoSubpixel: header.stereoSubpixel,
                        frameExposureMicroseconds: header.rgbFrameExposureMicroseconds,
                        frameISO: header.rgbFrameISO,
                        frameColorTemperatureKelvin: header.rgbFrameColorTemperatureKelvin,
                        frameObservationErrors: header.rgbFrameObservationErrors
                    )
                    return result.isValid(forWidth: header.rgbWidth, height: header.rgbHeight)
                        ? result : nil
                },
                rectifiedLeft: CameraStereoFrame(width: header.stereoWidth, height: header.stereoHeight,
                    pixels: leftData, geometry: header.rectifiedLeftGeometry),
                rectifiedRight: CameraStereoFrame(width: header.stereoWidth, height: header.stereoHeight,
                    pixels: rightData, geometry: header.rectifiedRightGeometry),
                stereoSourceExtrinsics: header.rectifiedLeftSourceToRightSource,
                sidewalkCenterDeviation: header.sidewalkCenterDeviation,
                sidewalkConfidence: header.sidewalkConfidence,
                chessPieces: header.chessPieces,
                capturedAtMilliseconds: header.capturedAtMilliseconds
            )

            autoreleasepool {
                onFrame?(frameSet, activeRunGeneration)
            }
        }
    }

    private func integer32BigEndian(in data: Data, offset: Int) throws -> Int {
        guard data.count >= offset + 4 else { throw DepthCameraIPCError.invalidLength }
        return data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            return (Int(bytes[offset]) << 24)
                | (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8)
                | Int(bytes[offset + 3])
        }
    }

    private static func expectedPayloadLength(
        width: Int,
        height: Int,
        bytesPerPixel: Int
    ) -> Int? {
        // Bound both allocation size and the amount of per-pixel conversion
        // work before performing any arithmetic with untrusted IPC metadata.
        guard width > 0, width <= 8_192, height > 0, height <= 8_192 else { return nil }
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pixelOverflow else { return nil }
        let (length, lengthOverflow) = pixels.multipliedReportingOverflow(by: bytesPerPixel)
        guard !lengthOverflow, length <= maximumPayloadBytes else { return nil }
        return length
    }

    private static func makeRGBSampleBuffer(
        rgbData: Data,
        width: Int,
        height: Int,
        timestampNanoseconds: UInt64
    ) -> CMSampleBuffer? {
        var optionalPixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &optionalPixelBuffer
        ) == kCVReturnSuccess, let pixelBuffer = optionalPixelBuffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let destinationBase = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let destinationBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        let converted = rgbData.withUnsafeBytes { sourceRaw -> Bool in
            guard let sourceBase = sourceRaw.baseAddress else { return false }
            // The per-pixel Swift loop can exceed a camera frame interval in
            // Debug builds and back up the IPC reader before newest-frame
            // admission. Vectorize on CPU, preserving channel order, opaque
            // alpha and CVPixelBuffer row padding without competing for GPU.
            var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: sourceBase),
                height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 3)
            var destination = vImage_Buffer(data: destinationBase,
                height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: destinationBytesPerRow)
            return vImageConvert_RGB888toBGRA8888(&source, nil, 255, &destination, false,
                vImage_Flags(kvImageDoNotTile)) == kvImageNoError
        }
        guard converted else { return nil }

        var optionalFormatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &optionalFormatDescription
        ) == noErr, let formatDescription = optionalFormatDescription else {
            return nil
        }

        // AVSampleBufferDisplayLayer runs on the host clock. The OAK timestamp
        // belongs to the device clock and is retained in CameraFrameSet for
        // RGB/depth correlation, but using it as a presentation timestamp can
        // leave the display layer waiting forever after its first image.
        let hostPresentationTime = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: hostPresentationTime,
            decodeTimeStamp: .invalid
        )
        var optionalSampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &optionalSampleBuffer
        ) == noErr else {
            return nil
        }
        if let sampleBuffer = optionalSampleBuffer,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            // DisplayImmediately is a per-sample key. CMSetAttachment writes
            // buffer-level metadata, which the display renderer ignores.
            // Set this before the frame fans out to concurrent consumers.
            let sampleAttachments = unsafeBitCast(
                CFArrayGetValueAtIndex(attachments, 0),
                to: CFMutableDictionary.self
            )
            CFDictionarySetValue(
                sampleAttachments,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return optionalSampleBuffer
    }

    private func cancelConnection() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        reportedStreaming = false
        resetPacketBuffer()
    }

    private func resetPacketBuffer() {
        pendingPacket = nil
        receiveBuffer.removeAll(keepingCapacity: true)
    }

    private func scheduleReconnect(detail: String) {
        guard shouldRun else { return }
        onStateChange?(.reconnecting, detail, activeRunGeneration)
        reconnectWorkItem?.cancel()
        reconnectAttempt = min(reconnectAttempt + 1, 6)
        let delay = min(pow(2.0, Double(reconnectAttempt - 1)) * 0.5, 10.0)
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reconnectWorkItem = nil
            self.connectIfPossible()
        }
        reconnectWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

private struct DepthCameraPacketHeader: Decodable {
    let protocolVersion: Int
    let sequence: UInt64
    let timestampNanoseconds: UInt64
    let capturedAtMilliseconds: Double?
    let rgbWidth: Int
    let rgbHeight: Int
    let rgbFormat: String
    let rgbLength: Int
    let depthWidth: Int
    let depthHeight: Int
    let depthFormat: String
    let depthUnit: String
    let depthLength: Int
    let stereoWidth: Int
    let stereoHeight: Int
    let stereoFormat: String
    let leftLength: Int
    let rightLength: Int
    let rgbIntrinsics: [Double]?
    let rgbIntrinsicsSource: String?
    let runningServiceSourceSHA256: String?
    let runtimeCalibration: CameraRuntimeCalibration?
    let runtimeCalibrationIdentity: String?
    let rgbOutputUndistorted: Bool?
    let rgbCalibratedLensPosition: Int?
    let rgbFrameLensPosition: Int?
    let rgbFrameExposureMicroseconds: Double?
    let rgbFrameISO: Int?
    let rgbFrameColorTemperatureKelvin: Int?
    let rgbFrameObservationErrors: [String]?
    let rectifiedLeftGeometry: CameraStereoGeometry?
    let rectifiedRightGeometry: CameraStereoGeometry?
    let rectifiedLeftSourceToRightSource: CameraStereoPairExtrinsics?
    let rgbSourceSize: [Int]?
    let rgbSourceIntrinsics: [Double]?
    let rgbImageTransform: [Double]?
    let depthAlignmentMethod: String?
    let depthIntrinsics: [Double]?
    let depthIntrinsicsSource: String?
    let depthSourceSize: [Int]?
    let depthSourceIntrinsics: [Double]?
    let depthImageTransform: [Double]?
    let depthRGBGeometryCorrespondence: CameraDepthRGBGeometryCorrespondence?
    let rgbTransformationSize: [Int]?
    let depthTransformationSize: [Int]?
    let rgbSourceDistortionCoefficients: [Double]?
    let depthSourceDistortionCoefficients: [Double]?
    let rgbSourceDistortionModel: String?
    let depthSourceDistortionModel: String?
    let stereoMode: String?
    let stereoModeSource: String?
    let stereoExtendedDisparity: Bool?
    let stereoSubpixel: Bool?
    let imu: CameraInertialObservation?
    let sidewalkCenterDeviation: Double?
    let sidewalkConfidence: Double?
    let chessPieces: [ROBChessPieceDetection]?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case sequence
        case timestampNanoseconds = "timestamp_ns"
        case capturedAtMilliseconds = "captured_at_milliseconds"
        case rgbWidth = "rgb_width"
        case rgbHeight = "rgb_height"
        case rgbFormat = "rgb_format"
        case rgbLength = "rgb_length"
        case depthWidth = "depth_width"
        case depthHeight = "depth_height"
        case depthFormat = "depth_format"
        case depthUnit = "depth_unit"
        case depthLength = "depth_length"
        case stereoWidth = "stereo_width"
        case stereoHeight = "stereo_height"
        case stereoFormat = "stereo_format"
        case leftLength = "left_length"
        case rightLength = "right_length"
        case rgbIntrinsics = "rgb_intrinsics"
        case rgbIntrinsicsSource = "rgb_intrinsics_source"
        case runningServiceSourceSHA256 = "running_service_source_sha256"
        case runtimeCalibration = "runtime_calibration"
        case runtimeCalibrationIdentity = "runtime_calibration_identity"
        case rgbOutputUndistorted = "rgb_output_undistorted"
        case rgbCalibratedLensPosition = "rgb_calibrated_lens_position"
        case rgbFrameLensPosition = "rgb_frame_lens_position"
        case rgbFrameExposureMicroseconds = "rgb_frame_exposure_microseconds"
        case rgbFrameISO = "rgb_frame_iso"
        case rgbFrameColorTemperatureKelvin = "rgb_frame_color_temperature_kelvin"
        case rgbFrameObservationErrors = "rgb_frame_observation_errors"
        case rectifiedLeftGeometry = "rectified_left_geometry"
        case rectifiedRightGeometry = "rectified_right_geometry"
        case rectifiedLeftSourceToRightSource = "rectified_left_source_to_right_source"
        case rgbSourceSize = "rgb_source_size"
        case rgbSourceIntrinsics = "rgb_source_intrinsics"
        case rgbImageTransform = "rgb_image_transform"
        case depthAlignmentMethod = "depth_alignment_method"
        case depthIntrinsics = "depth_intrinsics"
        case depthIntrinsicsSource = "depth_intrinsics_source"
        case depthSourceSize = "depth_source_size"
        case depthSourceIntrinsics = "depth_source_intrinsics"
        case depthImageTransform = "depth_image_transform"
        case depthRGBGeometryCorrespondence = "depth_rgb_geometry_correspondence"
        case rgbTransformationSize = "rgb_transformation_size"
        case depthTransformationSize = "depth_transformation_size"
        case rgbSourceDistortionCoefficients = "rgb_source_distortion_coefficients"
        case depthSourceDistortionCoefficients = "depth_source_distortion_coefficients"
        case rgbSourceDistortionModel = "rgb_source_distortion_model"
        case depthSourceDistortionModel = "depth_source_distortion_model"
        case stereoMode = "stereo_mode"
        case stereoModeSource = "stereo_mode_source"
        case stereoExtendedDisparity = "stereo_extended_disparity"
        case stereoSubpixel = "stereo_subpixel"
        case imu
        case sidewalkCenterDeviation = "sidewalk_center_deviation"
        case sidewalkConfidence = "sidewalk_confidence"
        case chessPieces = "chess_pieces"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decode(Int.self, forKey: .protocolVersion)
        sequence = try c.decode(UInt64.self, forKey: .sequence)
        timestampNanoseconds = try c.decode(UInt64.self, forKey: .timestampNanoseconds)
        capturedAtMilliseconds = try c.decodeIfPresent(Double.self, forKey: .capturedAtMilliseconds)
        rgbWidth = try c.decode(Int.self, forKey: .rgbWidth)
        rgbHeight = try c.decode(Int.self, forKey: .rgbHeight)
        rgbFormat = try c.decode(String.self, forKey: .rgbFormat)
        rgbLength = try c.decode(Int.self, forKey: .rgbLength)
        depthWidth = try c.decode(Int.self, forKey: .depthWidth)
        depthHeight = try c.decode(Int.self, forKey: .depthHeight)
        depthFormat = try c.decode(String.self, forKey: .depthFormat)
        depthUnit = try c.decode(String.self, forKey: .depthUnit)
        depthLength = try c.decode(Int.self, forKey: .depthLength)
        stereoWidth = try c.decode(Int.self, forKey: .stereoWidth)
        stereoHeight = try c.decode(Int.self, forKey: .stereoHeight)
        stereoFormat = try c.decode(String.self, forKey: .stereoFormat)
        leftLength = try c.decode(Int.self, forKey: .leftLength)
        rightLength = try c.decode(Int.self, forKey: .rightLength)
        rgbIntrinsics = try c.decodeIfPresent([Double].self, forKey: .rgbIntrinsics)
        rgbIntrinsicsSource = try c.decodeIfPresent(String.self, forKey: .rgbIntrinsicsSource)
        runningServiceSourceSHA256 = try c.decodeIfPresent(String.self, forKey: .runningServiceSourceSHA256)
        rgbOutputUndistorted = try c.decodeIfPresent(Bool.self, forKey: .rgbOutputUndistorted)
        rgbCalibratedLensPosition = try c.decodeIfPresent(Int.self, forKey: .rgbCalibratedLensPosition)
        rgbFrameLensPosition = try c.decodeIfPresent(Int.self, forKey: .rgbFrameLensPosition)
        rgbFrameExposureMicroseconds = try c.decodeIfPresent(Double.self, forKey: .rgbFrameExposureMicroseconds)
        rgbFrameISO = try c.decodeIfPresent(Int.self, forKey: .rgbFrameISO)
        rgbFrameColorTemperatureKelvin = try c.decodeIfPresent(Int.self, forKey: .rgbFrameColorTemperatureKelvin)
        rgbFrameObservationErrors = try c.decodeIfPresent([String].self, forKey: .rgbFrameObservationErrors)
        rectifiedLeftGeometry = try c.decodeIfPresent(CameraStereoGeometry.self, forKey: .rectifiedLeftGeometry)
        rectifiedRightGeometry = try c.decodeIfPresent(CameraStereoGeometry.self, forKey: .rectifiedRightGeometry)
        rectifiedLeftSourceToRightSource = try c.decodeIfPresent(CameraStereoPairExtrinsics.self, forKey: .rectifiedLeftSourceToRightSource)
        rgbSourceSize = try c.decodeIfPresent([Int].self, forKey: .rgbSourceSize)
        rgbSourceIntrinsics = try c.decodeIfPresent([Double].self, forKey: .rgbSourceIntrinsics)
        rgbImageTransform = try c.decodeIfPresent([Double].self, forKey: .rgbImageTransform)
        depthAlignmentMethod = try c.decodeIfPresent(String.self, forKey: .depthAlignmentMethod)
        depthIntrinsics = try c.decodeIfPresent([Double].self, forKey: .depthIntrinsics)
        depthIntrinsicsSource = try c.decodeIfPresent(String.self, forKey: .depthIntrinsicsSource)
        depthSourceSize = try c.decodeIfPresent([Int].self, forKey: .depthSourceSize)
        depthSourceIntrinsics = try c.decodeIfPresent([Double].self, forKey: .depthSourceIntrinsics)
        depthImageTransform = try c.decodeIfPresent([Double].self, forKey: .depthImageTransform)
        depthRGBGeometryCorrespondence = try c.decodeIfPresent(CameraDepthRGBGeometryCorrespondence.self, forKey: .depthRGBGeometryCorrespondence)
        rgbTransformationSize = try c.decodeIfPresent([Int].self, forKey: .rgbTransformationSize)
        depthTransformationSize = try c.decodeIfPresent([Int].self, forKey: .depthTransformationSize)
        rgbSourceDistortionCoefficients = try c.decodeIfPresent([Double].self, forKey: .rgbSourceDistortionCoefficients)
        depthSourceDistortionCoefficients = try c.decodeIfPresent([Double].self, forKey: .depthSourceDistortionCoefficients)
        rgbSourceDistortionModel = try c.decodeIfPresent(String.self, forKey: .rgbSourceDistortionModel)
        depthSourceDistortionModel = try c.decodeIfPresent(String.self, forKey: .depthSourceDistortionModel)
        stereoMode = try c.decodeIfPresent(String.self, forKey: .stereoMode)
        stereoModeSource = try c.decodeIfPresent(String.self, forKey: .stereoModeSource)
        stereoExtendedDisparity = try c.decodeIfPresent(Bool.self, forKey: .stereoExtendedDisparity)
        stereoSubpixel = try c.decodeIfPresent(Bool.self, forKey: .stereoSubpixel)
        imu = try c.decodeIfPresent(CameraInertialObservation.self, forKey: .imu)
        sidewalkCenterDeviation = try c.decodeIfPresent(Double.self, forKey: .sidewalkCenterDeviation)
        sidewalkConfidence = try c.decodeIfPresent(Double.self, forKey: .sidewalkConfidence)
        chessPieces = try c.decodeIfPresent([ROBChessPieceDetection].self, forKey: .chessPieces)
        if c.contains(.runtimeCalibration) || c.contains(.runtimeCalibrationIdentity) {
            guard c.contains(.runtimeCalibration), c.contains(.runtimeCalibrationIdentity),
                  try !c.decodeNil(forKey: .runtimeCalibration), try !c.decodeNil(forKey: .runtimeCalibrationIdentity) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Partial runtime camera calibration provenance."))
            }
            let value = try c.decode(CameraRuntimeCalibration.self, forKey: .runtimeCalibration)
            let claimed = try c.decode(String.self, forKey: .runtimeCalibrationIdentity)
            guard claimed == value.identity else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Runtime camera calibration identity mismatch."))
            }
            runtimeCalibration = value; runtimeCalibrationIdentity = claimed
        } else {
            runtimeCalibration = nil; runtimeCalibrationIdentity = nil
        }
    }
}

private enum DepthCameraIPCError: LocalizedError {
    case invalidMagic
    case invalidLength
    case invalidHeader
    case cannotCreateSampleBuffer

    var errorDescription: String? {
        switch self {
        case .invalidMagic: return "Invalid camera protocol magic."
        case .invalidLength: return "Invalid camera packet length."
        case .invalidHeader: return "Unsupported or inconsistent camera packet header."
        case .cannotCreateSampleBuffer: return "Could not create an RGB sample buffer."
        }
    }
}
