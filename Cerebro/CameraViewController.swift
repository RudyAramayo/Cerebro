//
//  ViewController.swift
//  macOS Camera
//
//  Created by Mihail Șalari. on 4/24/17.
//  Copyright © 2017 Mihail Șalari. All rights reserved.
//

import Cocoa
import AVFoundation
import Vision
import CoreImage
import SceneKit
import CoreImage.CIFilterBuiltins

extension Notification.Name {
    static let ROBDepthCloudFrame = Notification.Name("ROBDepthCloudFrame")
    static let robMainCameraProcessingSettingsDidChange = Notification.Name(
        "ROBMainCameraProcessingSettingsDidChange"
    )
    static let robTrainingSwordDidUpdate = Notification.Name(
        "ROBTrainingSwordDidUpdate"
    )
}

enum ROBSwordTrackerColor: String, CaseIterable {
    case anyBright = "any"
    case blue
    case green
    case red
    case purple

    var title: String {
        switch self {
        case .anyBright: return "Any bright blade"
        case .blue: return "Blue"
        case .green: return "Green"
        case .red: return "Red"
        case .purple: return "Purple"
        }
    }
}

/// Typed ownership for preferences that used to live in the main-camera
/// diagnostics window. The headless capture service and Settings can now share
/// them without making the preview window part of the runtime lifecycle.
@objcMembers public final class ROBMainCameraProcessingSettings: NSObject {
    public static let shared = ROBMainCameraProcessingSettings()

    private static let pose3DEnabledKey = "ROBCameraPose3DEnabled"
    private static let pose3DFPSKey = "ROBCameraPose3DFPS"
    private static let swordTrackerEnabledKey = "ROBCameraSwordTrackerEnabled"
    private static let swordTrackerFPSKey = "ROBCameraSwordTrackerFPS"
    private static let swordTrackerColorKey = "ROBCameraSwordTrackerColor"
    private static let depthOverlayOpacityKey = "ROBCameraDepthOverlayOpacity"
    private static let bellyPose2DEnabledKey = "ROBCameraBellyPose2DEnabled"
    private static let bellyDepthOverlayOpacityKey = "ROBCameraBellyDepthOverlayOpacity"
    private static let bellyDepthOverlayEnabledKey = "ROBCameraBellyDepthOverlayEnabled"
    private static let bellySidewalkOverlayEnabledKey = "ROBCameraBellySidewalkOverlayEnabled"
    private static let bellySidewalkOverlayOpacityKey = "ROBCameraBellySidewalkOverlayOpacity"
    private let defaults = UserDefaults.standard

    public var pose3DEnabled: Bool {
        get { defaults.object(forKey: Self.pose3DEnabledKey) == nil || defaults.bool(forKey: Self.pose3DEnabledKey) }
        set { set(newValue, key: Self.pose3DEnabledKey) }
    }

    public var pose3DFramesPerSecond: Double {
        get {
            defaults.object(forKey: Self.pose3DFPSKey) == nil
                ? 0.5
                : max(0.1, min(2, defaults.double(forKey: Self.pose3DFPSKey)))
        }
        set { set(max(0.1, min(2, newValue)), key: Self.pose3DFPSKey) }
    }

    public var swordTrackerEnabled: Bool {
        get {
            defaults.object(forKey: Self.swordTrackerEnabledKey) == nil
                || defaults.bool(forKey: Self.swordTrackerEnabledKey)
        }
        set { set(newValue, key: Self.swordTrackerEnabledKey) }
    }

    public var swordTrackerFramesPerSecond: Double {
        get {
            defaults.object(forKey: Self.swordTrackerFPSKey) == nil
                ? 30
                : max(5, min(60, defaults.double(forKey: Self.swordTrackerFPSKey)))
        }
        set { set(max(5, min(60, newValue)), key: Self.swordTrackerFPSKey) }
    }

    public var swordTrackerColorIdentifier: String {
        get {
            let saved = defaults.string(forKey: Self.swordTrackerColorKey) ?? ""
            return ROBSwordTrackerColor(rawValue: saved)?.rawValue
                ?? ROBSwordTrackerColor.anyBright.rawValue
        }
        set {
            let value = ROBSwordTrackerColor(rawValue: newValue) ?? .anyBright
            set(value.rawValue, key: Self.swordTrackerColorKey)
        }
    }

    public var depthOverlayOpacity: Double {
        get {
            defaults.object(forKey: Self.depthOverlayOpacityKey) == nil
                ? 0.45
                : max(0, min(1, defaults.double(forKey: Self.depthOverlayOpacityKey)))
        }
        set { set(max(0, min(1, newValue)), key: Self.depthOverlayOpacityKey) }
    }

    public var bellyPose2DEnabled: Bool {
        get {
            defaults.object(forKey: Self.bellyPose2DEnabledKey) == nil
                || defaults.bool(forKey: Self.bellyPose2DEnabledKey)
        }
        set { set(newValue, key: Self.bellyPose2DEnabledKey) }
    }

    public var bellyDepthOverlayOpacity: Double {
        get {
            defaults.object(forKey: Self.bellyDepthOverlayOpacityKey) == nil
                ? 0.45
                : max(0, min(1, defaults.double(forKey: Self.bellyDepthOverlayOpacityKey)))
        }
        set { set(max(0, min(1, newValue)), key: Self.bellyDepthOverlayOpacityKey) }
    }

    public var bellyDepthOverlayEnabled: Bool {
        get {
            defaults.object(forKey: Self.bellyDepthOverlayEnabledKey) == nil
                || defaults.bool(forKey: Self.bellyDepthOverlayEnabledKey)
        }
        set { set(newValue, key: Self.bellyDepthOverlayEnabledKey) }
    }

    public var bellySidewalkOverlayEnabled: Bool {
        get {
            defaults.object(forKey: Self.bellySidewalkOverlayEnabledKey) == nil
                || defaults.bool(forKey: Self.bellySidewalkOverlayEnabledKey)
        }
        set { set(newValue, key: Self.bellySidewalkOverlayEnabledKey) }
    }

    public var bellySidewalkOverlayOpacity: Double {
        get {
            defaults.object(forKey: Self.bellySidewalkOverlayOpacityKey) == nil
                ? 0.45
                : max(0, min(1, defaults.double(forKey: Self.bellySidewalkOverlayOpacityKey)))
        }
        set { set(max(0, min(1, newValue)), key: Self.bellySidewalkOverlayOpacityKey) }
    }

    private func set(_ value: Bool, key: String) {
        guard defaults.object(forKey: key) == nil || defaults.bool(forKey: key) != value else { return }
        defaults.set(value, forKey: key)
        notifyChange()
    }

    private func set(_ value: Double, key: String) {
        guard defaults.object(forKey: key) == nil || defaults.double(forKey: key) != value else { return }
        defaults.set(value, forKey: key)
        notifyChange()
    }

    private func set(_ value: String, key: String) {
        guard defaults.string(forKey: key) != value else { return }
        defaults.set(value, forKey: key)
        notifyChange()
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: .robMainCameraProcessingSettingsDidChange, object: self)
    }
}

@objcMembers public final class ROBDepthCloudFrame: NSObject {
    public let millimetersLittleEndian: NSData
    public let width: Int
    public let height: Int
    public let rgbPixelBuffer: CVPixelBuffer?
    public let isBelly: Bool
    /// Objective-C display consumers share the exact source identity used by calibration.
    public var captureStreamID: String? { sourceCaptureStreamID }
    public var sequence: UInt64 { sourceSequence ?? 0 }
    @nonobjc let calibratedIntrinsics: CameraIntrinsics?
    /// Exact source metadata, when forwarded by the producer. Arrival time
    /// and capture ordinals must never stand in for these camera identities.
    @nonobjc let sourceSequence: UInt64?
    @nonobjc let sourceCapturedAtMilliseconds: Double?
    @nonobjc let sourceCaptureStreamID: String?
    @nonobjc let sourceTimestampNanoseconds: UInt64?
    @nonobjc let rectifiedLeft: CameraStereoFrame?
    @nonobjc let rectifiedRight: CameraStereoFrame?
    @nonobjc let stereoSourceExtrinsics: CameraStereoPairExtrinsics?
    let receivedUptime: TimeInterval
    let capturedUptime: TimeInterval
    public var hasCalibratedIntrinsics: Bool { calibratedIntrinsics?.isValid(forWidth: width, height: height) == true }
    public var cameraFX: Double { hasCalibratedIntrinsics ? calibratedIntrinsics!.fx : .nan }
    public var cameraFY: Double { hasCalibratedIntrinsics ? calibratedIntrinsics!.fy : .nan }
    public var cameraCX: Double { hasCalibratedIntrinsics ? calibratedIntrinsics!.cx : .nan }
    public var cameraCY: Double { hasCalibratedIntrinsics ? calibratedIntrinsics!.cy : .nan }

    init(depth: CameraDepthFrame, rgbSampleBuffer: CMSampleBuffer, isBelly: Bool = false,
         intrinsics: CameraIntrinsics? = nil, capturedAtMilliseconds: Double? = nil,
         sourceSequence: UInt64? = nil, sourceCapturedAtMilliseconds: Double? = nil,
         sourceCaptureStreamID: String? = nil, sourceTimestampNanoseconds: UInt64? = nil,
         rectifiedLeft: CameraStereoFrame? = nil, rectifiedRight: CameraStereoFrame? = nil,
         stereoSourceExtrinsics: CameraStereoPairExtrinsics? = nil) {
        millimetersLittleEndian = depth.millimetersLittleEndian as NSData
        width = depth.width
        height = depth.height
        rgbPixelBuffer = CMSampleBufferGetImageBuffer(rgbSampleBuffer)
        self.isBelly = isBelly
        calibratedIntrinsics = intrinsics
        self.sourceSequence = sourceSequence
        self.sourceCapturedAtMilliseconds = sourceCapturedAtMilliseconds
        self.sourceCaptureStreamID = sourceCaptureStreamID
        self.sourceTimestampNanoseconds = sourceTimestampNanoseconds
        self.rectifiedLeft = rectifiedLeft
        self.rectifiedRight = rectifiedRight
        self.stereoSourceExtrinsics = stereoSourceExtrinsics
        receivedUptime = ProcessInfo.processInfo.systemUptime
        let age = capturedAtMilliseconds.map { Date().timeIntervalSince1970 - $0 / 1000 }
        // A missing/unusable clock gets a conservative transport allowance;
        // it cannot make a frame qualify earlier during a neck transition.
        capturedUptime = receivedUptime - (age.flatMap { $0.isFinite && $0 >= -0.05 ? max(0, $0) : nil } ?? 0.4)
    }
}

final class ROBDepthOverlayRenderer {
    private let queue = DispatchQueue(label: "com.orbitusrobotics.Cerebro.depth-overlay", qos: .utility)
    private let lock = NSLock()
    private var busy = false
    private var lastRender: CFTimeInterval = 0

    func offer(depth: CameraDepthFrame, completion: @escaping (NSImage) -> Void) {
        let now = CACurrentMediaTime()
        lock.lock()
        guard !busy, now - lastRender >= 0.1 else { lock.unlock(); return }
        busy = true; lastRender = now; lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: depth.width, pixelsHigh: depth.height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: depth.width * 4, bitsPerPixel: 32
            )
            if let output = bitmap?.bitmapData {
                depth.millimetersLittleEndian.withUnsafeBytes { raw in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    for index in 0..<(depth.width * depth.height) {
                        let mm = Int(UInt16(bytes[index * 2]) | (UInt16(bytes[index * 2 + 1]) << 8))
                        let destination = output.advanced(by: index * 4)
                        guard mm >= 150, mm <= 10_000 else {
                            destination[0] = 0; destination[1] = 0; destination[2] = 0; destination[3] = 0
                            continue
                        }
                        let t = max(0, min(1, Float(mm - 300) / 5_700))
                        destination[0] = UInt8(255 * (1 - t))
                        destination[1] = UInt8(255 * (1 - abs(t * 2 - 1)))
                        destination[2] = UInt8(255 * t)
                        destination[3] = 255
                    }
                }
            }
            let image = NSImage(size: NSSize(width: depth.width, height: depth.height))
            if let bitmap { image.addRepresentation(bitmap) }
            DispatchQueue.main.async {
                completion(image)
                self.lock.lock(); self.busy = false; self.lock.unlock()
            }
        }
    }
}

/// Builds one GPU point primitive rather than thousands of SceneKit nodes.
/// Sampling every fourth pixel caps a 640x400 frame at 16,000 points, and the
/// five-Hz gate keeps diagnostics from competing with perception or control.
private final class ROBDepthPointCloudRenderer {
    private let queue = DispatchQueue(label: "com.orbitusrobotics.Cerebro.depth-point-cloud", qos: .utility)
    private let lock = NSLock()
    private var isBuilding = false
    private var lastBuildTime: CFTimeInterval = 0

    func offer(depth: CameraDepthFrame, rgbSampleBuffer: CMSampleBuffer, in view: SCNView) {
        let now = CACurrentMediaTime()
        lock.lock()
        guard !isBuilding, now - lastBuildTime >= 0.2 else { lock.unlock(); return }
        isBuilding = true
        lastBuildTime = now
        lock.unlock()

        let rgbBuffer = CMSampleBufferGetImageBuffer(rgbSampleBuffer)
        queue.async { [weak self, weak view] in
            guard let self else { return }
            let geometry = self.geometry(depth: depth, rgbBuffer: rgbBuffer)
            DispatchQueue.main.async {
                defer {
                    self.lock.lock(); self.isBuilding = false; self.lock.unlock()
                }
                guard let view, let geometry else { return }
                let scene = SCNScene()
                let cloud = SCNNode(geometry: geometry)
                scene.rootNode.addChildNode(cloud)

                let camera = SCNNode()
                camera.camera = SCNCamera()
                camera.camera?.zNear = 0.01
                camera.camera?.zFar = 12
                camera.position = SCNVector3(0, 0, 0)
                scene.rootNode.addChildNode(camera)
                view.scene = scene
                view.pointOfView = camera
            }
        }
    }

    private func geometry(depth: CameraDepthFrame, rgbBuffer: CVPixelBuffer?) -> SCNGeometry? {
        let stride = 4
        let width = depth.width
        let height = depth.height
        guard width > 0, height > 0 else { return nil }
        let fx = Float(width) / (2 * tan(69 * .pi / 360))
        let fy = fx
        let cx = Float(width - 1) / 2
        let cy = Float(height - 1) / 2
        var vertices: [SIMD3<Float>] = []
        // SceneKit's Metal point shader consumes the color semantic as float4.
        // Advertising uchar4 made SceneKit attempt an unsupported uchar4 ->
        // float4 conversion for every depth-cloud render on macOS 26.
        var colors: [SIMD4<Float>] = []
        vertices.reserveCapacity((width / stride) * (height / stride))
        colors.reserveCapacity(vertices.capacity)

        if let rgbBuffer { CVPixelBufferLockBaseAddress(rgbBuffer, .readOnly) }
        defer { if let rgbBuffer { CVPixelBufferUnlockBaseAddress(rgbBuffer, .readOnly) } }
        let rgbWidth = rgbBuffer.map(CVPixelBufferGetWidth) ?? 0
        let rgbHeight = rgbBuffer.map(CVPixelBufferGetHeight) ?? 0
        let rgbRowBytes = rgbBuffer.map(CVPixelBufferGetBytesPerRow) ?? 0
        let rgbBase = rgbBuffer.flatMap(CVPixelBufferGetBaseAddress)?.assumingMemoryBound(to: UInt8.self)

        depth.millimetersLittleEndian.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for y in Swift.stride(from: 0, to: height, by: stride) {
                for x in Swift.stride(from: 0, to: width, by: stride) {
                    let offset = (y * width + x) * 2
                    let millimeters = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
                    guard millimeters >= 150, millimeters <= 10_000 else { continue }
                    let z = Float(millimeters) / 1000
                    vertices.append(SIMD3((Float(x) - cx) * z / fx, -(Float(y) - cy) * z / fy, -z))
                    if let rgbBase, x < rgbWidth, y < rgbHeight {
                        let pixel = rgbBase.advanced(by: y * rgbRowBytes + x * 4)
                        colors.append(SIMD4(
                            Float(pixel[2]) / 255,
                            Float(pixel[1]) / 255,
                            Float(pixel[0]) / 255,
                            1
                        ))
                    } else {
                        colors.append(SIMD4(80 / 255, 210 / 255, 1, 1))
                    }
                }
            }
        }
        guard !vertices.isEmpty else { return nil }
        let vertexData = vertices.withUnsafeBytes { Data($0) }
        let colorData = colors.withUnsafeBytes { Data($0) }
        let vertexSource = SCNGeometrySource(
            data: vertexData, semantic: .vertex, vectorCount: vertices.count,
            usesFloatComponents: true, componentsPerVector: 3,
            bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride
        )
        let colorSource = SCNGeometrySource(
            data: colorData, semantic: .color, vectorCount: colors.count,
            usesFloatComponents: true, componentsPerVector: 4,
            bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
            dataStride: MemoryLayout<SIMD4<Float>>.stride
        )
        var indices = (0..<vertices.count).map(UInt32.init)
        let indexData = indices.withUnsafeMutableBytes { Data($0) }
        let element = SCNGeometryElement(
            data: indexData, primitiveType: .point,
            primitiveCount: vertices.count,
            bytesPerIndex: MemoryLayout<UInt32>.size
        )
        element.pointSize = 2
        element.minimumPointScreenSpaceRadius = 1
        element.maximumPointScreenSpaceRadius = 3
        return SCNGeometry(sources: [vertexSource, colorSource], elements: [element])
    }
}

private struct ROBSwordTrack {
    let grip: CGPoint
    let tip: CGPoint
    let confidence: Double
}

@objcMembers public final class ROBTrainingSwordObservation: NSObject {
    public let targetX: Double
    public let targetY: Double
    public let confidence: Double
    public let capturedAtUptime: TimeInterval

    public init(
        targetX: Double,
        targetY: Double,
        confidence: Double,
        capturedAtUptime: TimeInterval
    ) {
        self.targetX = targetX
        self.targetY = targetY
        self.confidence = confidence
        self.capturedAtUptime = capturedAtUptime
    }
}

private struct ROBProjectedPose3D {
    let points: [CGPoint]
    let lines: [(CGPoint, CGPoint)]
    let confidence: Double
}

/// A low-latency tracker for illuminated training implements. A Core Image
/// color cube isolates the clipped white core plus the selected colored halo,
/// then Vision contours and wrist/temporal anchors select the blade. Only one
/// request may be in flight.
private final class ROBSwordTracker {
    private let queue = DispatchQueue(label: "com.orbitusrobotics.cerebro.sword-tracker", qos: .userInteractive)
    private let lock = NSLock()
    private var inFlight = false
    private var lastAdmission: CFTimeInterval = 0
    private var previous: ROBSwordTrack?
    private var consecutiveMisses = 0
    private var maskCubeCache: [ROBSwordTrackerColor: Data] = [:]

    func offer(_ sampleBuffer: CMSampleBuffer, wrists: [CGPoint], maximumFPS: Double,
               color: ROBSwordTrackerColor,
               completion: @escaping (ROBSwordTrack?) -> Void) {
        let now = CACurrentMediaTime()
        lock.lock()
        guard !inFlight, maximumFPS > 0, now - lastAdmission >= 1 / maximumFPS else {
            lock.unlock(); return
        }
        inFlight = true; lastAdmission = now; lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.lock.lock(); self.inFlight = false; self.lock.unlock() }
            autoreleasepool {
                guard let mask = self.brightBladeMask(from: sampleBuffer, color: color) else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                let request = VNDetectContoursRequest()
                request.contrastAdjustment = 2.0
                request.detectsDarkOnLight = false
                request.maximumImageDimension = 640
                do {
                    try VNImageRequestHandler(ciImage: mask, options: [:]).perform([request])
                    let imageAspectRatio = mask.extent.width
                        / max(1, mask.extent.height)
                    let track = request.results?.first.flatMap {
                        self.bestTrack(
                            in: $0,
                            wrists: wrists,
                            imageAspectRatio: imageAspectRatio
                        )
                    }
                    if let track {
                        self.previous = track
                        self.consecutiveMisses = 0
                    } else {
                        self.consecutiveMisses += 1
                        if self.consecutiveMisses >= 4 { self.previous = nil }
                    }
                    let stableTrack = track ?? self.previous
                    DispatchQueue.main.async { completion(stableTrack) }
                } catch {
                    DispatchQueue.main.async { completion(nil) }
                }
            }
        }
    }

    func reset() {
        queue.async {
            self.previous = nil
            self.consecutiveMisses = 0
        }
    }

    private func brightBladeMask(
        from sampleBuffer: CMSampleBuffer,
        color: ROBSwordTrackerColor
    ) -> CIImage? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let source = CIImage(cvImageBuffer: pixelBuffer)
        let cubeData: Data
        if let cached = maskCubeCache[color] {
            cubeData = cached
        } else {
            cubeData = Self.makeMaskCube(for: color)
            maskCubeCache[color] = cubeData
        }
        let isolated = source.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": 32,
            "inputCubeData": cubeData,
        ])
        // Close small gaps between a clipped white core and its colored bloom,
        // then remove isolated hot pixels before asking Vision for contours.
        let connected = isolated.applyingFilter("CIMorphologyMaximum", parameters: [
            "inputRadius": 2.0,
        ])
        return connected.applyingFilter("CIMorphologyMinimum", parameters: [
            "inputRadius": 1.0,
        ]).cropped(to: source.extent)
    }

    private static func makeMaskCube(for color: ROBSwordTrackerColor) -> Data {
        let dimension = 32
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 4)
        for blueIndex in 0..<dimension {
            let blue = Float(blueIndex) / Float(dimension - 1)
            for greenIndex in 0..<dimension {
                let green = Float(greenIndex) / Float(dimension - 1)
                for redIndex in 0..<dimension {
                    let red = Float(redIndex) / Float(dimension - 1)
                    let brightest = max(red, max(green, blue))
                    let dimmest = min(red, min(green, blue))
                    let whiteCore = smoothStep(0.78, 0.96, dimmest)
                        * smoothStep(0.82, 0.98, brightest)
                    let colorDominance: Float
                    switch color {
                    case .anyBright:
                        colorDominance = smoothStep(0.68, 0.92, brightest)
                    case .blue:
                        colorDominance = smoothStep(0.04, 0.28, blue - max(red, green))
                    case .green:
                        colorDominance = smoothStep(0.04, 0.28, green - max(red, blue))
                    case .red:
                        colorDominance = smoothStep(0.04, 0.28, red - max(green, blue))
                    case .purple:
                        colorDominance = smoothStep(0.03, 0.24, min(red, blue) - green)
                    }
                    let coloredHalo = smoothStep(0.48, 0.86, brightest) * colorDominance
                    let mask: Float = max(whiteCore, coloredHalo) >= 0.18 ? 1 : 0
                    values.append(contentsOf: [mask, mask, mask, 1])
                }
            }
        }
        return values.withUnsafeBytes { Data($0) }
    }

    private static func smoothStep(_ low: Float, _ high: Float, _ value: Float) -> Float {
        let unit = max(0, min(1, (value - low) / (high - low)))
        return unit * unit * (3 - 2 * unit)
    }

    private func bestTrack(
        in observation: VNContoursObservation,
        wrists: [CGPoint],
        imageAspectRatio: CGFloat
    ) -> ROBSwordTrack? {
        let xScale = max(0.25, min(4, imageAspectRatio))
        var best: (track: ROBSwordTrack, score: CGFloat)?
        for contour in Self.flattenedContours(observation.topLevelContours) {
            let points = Self.points(in: contour.normalizedPath)
            guard points.count >= 4,
                  let geometry = Self.principalGeometry(
                    points,
                    normalizedXScale: xScale
                  ) else { continue }
            let axis = (geometry.start, geometry.end)
            let length = Self.distance(axis.0, axis.1, normalizedXScale: xScale)
            let thickness = max(0.002, geometry.thickness)
            let elongation = length / thickness
            guard length >= 0.10, length <= 1.80, elongation >= 4 else { continue }
            let d0 = wrists.map {
                Self.distance($0, axis.0, normalizedXScale: xScale)
            }.min() ?? 1
            let d1 = wrists.map {
                Self.distance($0, axis.1, normalizedXScale: xScale)
            }.min() ?? 1
            let grip = d0 <= d1 ? axis.0 : axis.1
            let tip = d0 <= d1 ? axis.1 : axis.0
            let wristDistance = min(d0, d1)
            // Wrist pose initializes/reacquires the track. Once locked, the
            // previous grip can carry fast motion between slower body-pose
            // updates without letting unrelated scene edges take over.
            let continuityDistance = previous.map {
                min(
                    Self.distance($0.grip, axis.0, normalizedXScale: xScale),
                    Self.distance($0.grip, axis.1, normalizedXScale: xScale)
                )
            } ?? 1
            let hasBodyAnchor = !wrists.isEmpty
            let canAcquireGeometrically = !hasBodyAnchor && previous == nil && length >= 0.16 && elongation >= 7
            guard wristDistance <= 0.22 || continuityDistance <= 0.14 || canAcquireGeometrically else { continue }
            var score = min(1, (elongation - 3) / 12) * 0.35 + min(1, length / 0.45) * 0.35
            score += max(0, 1 - wristDistance / 0.22) * 0.30
            if let previous {
                let direct = Self.distance(
                    previous.grip,
                    grip,
                    normalizedXScale: xScale
                ) + Self.distance(
                    previous.tip,
                    tip,
                    normalizedXScale: xScale
                )
                score += max(0, 1 - direct / 0.5) * 0.25
                score += max(0, 1 - continuityDistance / 0.14) * 0.20
            } else if !hasBodyAnchor {
                score = min(score, 0.48)
            }
            let candidate = ROBSwordTrack(grip: grip, tip: tip, confidence: Double(min(0.99, score)))
            if best == nil || score > best!.score { best = (candidate, score) }
        }
        guard var track = best?.track else { return nil }
        if let previous {
            let alpha: CGFloat = 0.62
            track = ROBSwordTrack(
                grip: CGPoint(x: previous.grip.x * (1 - alpha) + track.grip.x * alpha,
                              y: previous.grip.y * (1 - alpha) + track.grip.y * alpha),
                tip: CGPoint(x: previous.tip.x * (1 - alpha) + track.tip.x * alpha,
                             y: previous.tip.y * (1 - alpha) + track.tip.y * alpha),
                confidence: track.confidence)
        }
        return track
    }

    private static func flattenedContours(_ roots: [VNContour]) -> [VNContour] {
        var result: [VNContour] = []
        var pending = roots
        while let contour = pending.popLast() {
            result.append(contour)
            pending.append(contentsOf: contour.childContours)
        }
        return result
    }

    private static func points(in path: CGPath) -> [CGPoint] {
        var result: [CGPoint] = []
        path.applyWithBlock { element in
            let count: Int
            switch element.pointee.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            case .closeSubpath: count = 0
            @unknown default: count = 0
            }
            for index in 0..<count { result.append(element.pointee.points[index]) }
        }
        return result
    }

    private static func principalGeometry(
        _ points: [CGPoint],
        normalizedXScale: CGFloat
    ) -> (start: CGPoint, end: CGPoint, thickness: CGFloat)? {
        let metricPoints = points.map {
            CGPoint(x: $0.x * normalizedXScale, y: $0.y)
        }
        let count = CGFloat(metricPoints.count)
        let center = CGPoint(
            x: metricPoints.reduce(0) { $0 + $1.x } / count,
            y: metricPoints.reduce(0) { $0 + $1.y } / count
        )
        var xx: CGFloat = 0, xy: CGFloat = 0, yy: CGFloat = 0
        for point in metricPoints {
            let x = point.x - center.x, y = point.y - center.y
            xx += x * x; xy += x * y; yy += y * y
        }
        let angle = 0.5 * atan2(2 * xy, xx - yy)
        let direction = CGPoint(x: cos(angle), y: sin(angle))
        let perpendicular = CGPoint(x: -direction.y, y: direction.x)
        let projections = metricPoints.map {
            ($0.x - center.x) * direction.x + ($0.y - center.y) * direction.y
        }
        let perpendicularProjections = metricPoints.map {
            ($0.x - center.x) * perpendicular.x + ($0.y - center.y) * perpendicular.y
        }
        guard let low = projections.min(),
              let high = projections.max(),
              let perpendicularLow = perpendicularProjections.min(),
              let perpendicularHigh = perpendicularProjections.max(),
              high > low else { return nil }
        return (
            CGPoint(
                x: (center.x + low * direction.x) / normalizedXScale,
                y: center.y + low * direction.y
            ),
            CGPoint(
                x: (center.x + high * direction.x) / normalizedXScale,
                y: center.y + high * direction.y
            ),
            perpendicularHigh - perpendicularLow
        )
    }

    private static func distance(
        _ a: CGPoint,
        _ b: CGPoint,
        normalizedXScale: CGFloat = 1
    ) -> CGFloat {
        hypot((a.x - b.x) * normalizedXScale, a.y - b.y)
    }
}

struct ROBCameraServiceStatusSnapshot: Sendable {
    let state: String
    let detail: String?
    let stateChangedAt: Date
    let framesReceived: UInt64
    let lastFrameAt: Date?
    let sessionRequested: Bool
    let visibleConsumer: Bool
    let automaticProcessingConsumer: Bool
    let followConsumer: Bool
    let chessStudyConsumer: Bool
    let geminiConsumer: Bool
    let remoteMediaConsumer: Bool
    let videoServer: ROBVideoServerStatusSnapshot?
    let videoServerStartupError: String?
}

final class CameraViewController: NSViewController {
    @objc(setCameraStandby:completion:)
    static func setCameraStandby(_ standby: Bool, completion: @escaping (Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard standby == ROBCameraPower.isStandby else { completion(false); return }
        if standby {
            ROBLocalObservationStore.shared.discardFrames()
            ROBCopilotRoomAttention.invalidate()
        }
        let group = DispatchGroup()
        var stopped = true
        func collect(_ success: Bool) {
            dispatchPrecondition(condition: .onQueue(.main))
            stopped = stopped && success
            group.leave()
        }
        for manager in CameraManager.instances.allObjects {
            manager.reconcileAfterPowerChange?()
            if standby {
                group.enter()
                manager.stopForStandby(completion: collect)
            }
        }
        group.enter()
        ROBInsta360CameraService.shared.setCameraStandby(standby, completion: collect)
        group.notify(queue: .main) {
            completion(stopped && ROBCameraPower.isStandby == standby)
        }
    }
    /// Metadata only. Reading status does not capture, encode or share an image.
    @objc static var copilotFrontImageReady: Bool {
        guard let front = ROBLocalObservationStore.shared.statistics()["front"] as? [String: Any],
              let age = front["age_ms"] as? Double else { return false }
        return (0...1200).contains(age)
    }

    private var cameraManager: CameraManagerProtocol?
    private let faceContainerView = NSView()
    
    private let faceDepthPointCloudRenderer = ROBDepthPointCloudRenderer()
    
    private var videoServer: ROBVideoServer?
    private var cameraViewIsVisible = false
    private let latestFrameLock = NSLock()
    private var storedFrame: CameraFrameSet?
    private var latestFrameSet: CameraFrameSet? {
        get {
            latestFrameLock.lock(); defer { latestFrameLock.unlock() }
            return ROBCameraPower.isStandby ? nil : storedFrame
        }
        set {
            latestFrameLock.lock(); defer { latestFrameLock.unlock() }
            storedFrame = ROBCameraPower.isStandby ? nil : newValue
        }
    }
    private var lastActiveProject = ROBDatasetManager.shared.activeProject
    private var lastMainCameraResolution = ROBMLXRuntime.shared.mainCameraResolution
    private var remoteVideoIsActive = false
    private var geminiVideoIsActive = false
    private var followVideoIsActive = false
    private var bubbleVideoIsActive = false
    private var recordingDemandActive = false
    private var fixedHeadCalibrationCaptureID: UUID?
    private var cameraSessionIsRequested = false
    private var cameraStatusState = CameraSourceState.stopped
    private var cameraStatusDetail: String?
    private var cameraStatusChangedAt = Date()
    private var cameraFramesReceived: UInt64 = 0
    private var cameraLastFrameAt: Date?
    private var videoServerStartupError: String?
    
    @IBOutlet weak var skeletonView: SCNView!
    @IBOutlet weak var personMaskImageView: NSImageView!
    @IBOutlet weak var personMaskImageView_maskImage: NSImageView!
    @IBOutlet weak var poseView: PoseDrawingView!
    @objc public weak var robMainViewController: ROBMainViewController?
    
    var sceneCreated = false
    let renderer = HumanBodySkeletonRenderer()
    var viewModel: HumanBodyPose3DDetector = HumanBodyPose3DDetector()
    let context = CIContext()
    private let depthOverlayView = NSImageView()
    private var overlayManager: CameraOverlayManager?
    private var hasSetAspectRatio = false
    private var isCalibrationRequested = false
    private let calibrateButton = NSButton()
    private let avFoundationCameraLabel = NSTextField(labelWithString: "AVFoundation:")
    private let avFoundationCameraSelector = NSPopUpButton()
    private let hologramCapturePanel = NSVisualEffectView()
    private let hologramCaptureStatusLabel = NSTextField(labelWithString: "")
    private let hologramDetailButton = NSButton()
    private let hologramStillButton = NSButton()
    private let hologramRecordButton = NSButton()
    private let hologramAirDropButton = NSButton()
    private let processingSettings = ROBMainCameraProcessingSettings.shared
    private var latestHumanObservations: [VNHumanObservation] = []
    private var lastSceneSnapshotUpdate: CFTimeInterval = 0
    private var lastVisionProcessingUpdate: CFTimeInterval = 0
    private var last3DPoseProcessingUpdate: CFTimeInterval = 0
    private let visionAnalysisQueue = DispatchQueue(label: "com.orbitusrobotics.cerebro.realtime-pose", qos: .userInitiated)
    private let visionAdmissionLock = NSLock()
    private var visionAnalysisInFlight = false
    private let reversePoseEstimator = ROBReverseCameraPoseEstimator()
    private let swordTracker = ROBSwordTracker()
    private let swordWristLock = NSLock()
    private var swordWristAnchors: [CGPoint] = []
    private lazy var humanBodyPose3DRequest: VNDetectHumanBodyPose3DRequest = {
        VNDetectHumanBodyPose3DRequest { [weak self] request, error in
            guard error == nil, let observation = (request.results as? [VNHumanBodyPose3DObservation])?.first else { return }
            DispatchQueue.main.async { self?.process_humanBodyPose3D_Observation(observation) }
        }
    }()

    private var pose3DEnabled: Bool {
        processingSettings.pose3DEnabled
    }

    private var pose3DFPS: Double {
        processingSettings.pose3DFramesPerSecond
    }

    private var swordTrackerEnabled: Bool {
        processingSettings.swordTrackerEnabled
    }

    private var swordTrackerFPS: Double {
        processingSettings.swordTrackerFramesPerSecond
    }

    private var swordTrackerColor: ROBSwordTrackerColor {
        ROBSwordTrackerColor(rawValue: processingSettings.swordTrackerColorIdentifier)
            ?? .anyBright
    }
    
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        faceContainerView.frame = view.bounds
        faceContainerView.autoresizingMask = [.width, .height]
        view.addSubview(faceContainerView, positioned: .below, relativeTo: nil)
        
        skeletonView.frame = view.bounds
        skeletonView.autoresizingMask = [.width, .height]

        let manager = CameraManager(containerView: faceContainerView, role: .face)
        manager.delegate = self
        manager.reconcileAfterPowerChange = { [weak self] in
            if ROBCameraPower.isStandby {
                self?.latestFrameSet = nil
                self?.cameraLastFrameAt = nil
                self?.personMaskImageView?.image = nil
                self?.personMaskImageView_maskImage?.image = nil
                self?.depthOverlayView.image = nil
            }
            self?.cameraSessionIsRequested = false
            self?.reconcileCameraSession()
        }
        manager.recordingFrameHandler = { frameSet in
            ROBRecordingCoordinator.shared.offerCameraFrame(role: .face, frameSet: frameSet)
            ROBArmRoutineVision.shared.offer(frameSet, role: .face)
        }
        cameraManager = manager
        ROBLocalObservationStore.shared.frontCaptureDemandChanged = { [weak self] active in
            self?.copilotStillDemand = active
            self?.reconcileCameraSession()
        }
        
        setupCameraControls()
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(perceptionSettingsDidChange(_:)),
            name: .robMainCameraProcessingSettingsDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(perceptionSettingsDidChange(_:)),
            name: .robMLXRuntimeDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(perceptionSettingsDidChange(_:)),
            name: .robDetectorSettingsDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLearnObjectNotification(_:)),
            name: Notification.Name("ROBLearnObjectNotification"),
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hologramRecordingStateDidChange(_:)),
            name: Notification.Name("ROBHologramMovieRecordingStateDidChange"),
            object: ROBHologramExporter.shared
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(recordingDemandDidChange(_:)),
            name: .robRecordingDemandDidChange,
            object: ROBRecordingCoordinator.shared
        )
        NotificationCenter.default.addObserver(self, selector: #selector(recordingDemandDidChange(_:)),
                                               name: ROBTorsoControlCenter.cameraDemandChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(fixedHeadCalibrationDemandDidChange(_:)),
            name: ROBFixedHeadCalibrationWindowController.cameraDemandChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(chessStudyDemandDidChange(_:)),
            name: .robChessStudyDemandDidChange, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(remoteVideoDemandDidChange(_:)),
            name: .robVideoCameraDemandDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(avFoundationDevicesDidChange(_:)),
            name: AVCaptureDevice.wasConnectedNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(avFoundationDevicesDidChange(_:)),
            name: AVCaptureDevice.wasDisconnectedNotification,
            object: nil
        )

        do {
            let videoServer = try ROBVideoServer()
            try videoServer.start()
            self.videoServer = videoServer
            ROBVideoServerRegistry.shared.install(videoServer)
            manager.videoSampleHandler = { [weak videoServer] sampleBuffer in
                videoServer?.offer(cameraID: "front", sampleBuffer: sampleBuffer)
            }
        } catch {
            // Perception remains available if the optional media service fails.
            videoServerStartupError = error.localizedDescription
            print("ROBVideo startup failed: \(error.localizedDescription)")
        }
        
        setupSceneKitView()
        setupDepthOverlay()
        manager.setPreviewVisible(false)
        ROBBubbleRuntime.shared.cameraDemand = { [weak self] active in
            guard let self, self.bubbleVideoIsActive != active else { return }
            self.bubbleVideoIsActive = active
            self.reconcileCameraSession()
        }
        applyProcessingSettings()
        applyRecordingDemand()
        reconcileCameraSession()
    }
    
    /// Adds Gemini as an independent camera consumer. Controller/Vision Pro
    /// video demand remains owned by ROBVideoServer and cannot be disabled by
    /// the Gemini runtime switch.
    @objc(setGeminiVideoDemandActive:)
    func setGeminiVideoDemandActive(_ isActive: Bool) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.setGeminiVideoDemandActive(isActive)
            }
            return
        }
        guard geminiVideoIsActive != isActive else { return }
        geminiVideoIsActive = isActive
        applyRecordingDemand()
        reconcileCameraSession()
    }

    /// Follow owns capture independently of all local diagnostics and detectors.
    @objc(setFollowVideoDemandActive:)
    func setFollowVideoDemandActive(_ isActive: Bool) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.setFollowVideoDemandActive(isActive) }
            return
        }
        guard followVideoIsActive != isActive else { return }
        followVideoIsActive = isActive
        applyRecordingDemand()
        reconcileCameraSession()
    }

    /// Controls only the local diagnostics renderer. Camera capture remains
    /// governed by the independent perception, Gemini, recording, and remote
    /// media consumers.
    @objc(setDiagnosticsPreviewVisible:)
    func setDiagnosticsPreviewVisible(_ isVisible: Bool) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.setDiagnosticsPreviewVisible(isVisible)
            }
            return
        }
        cameraViewIsVisible = isVisible
        cameraManager?.setPreviewVisible(isVisible)
        reconcileCameraSession()
    }
    
    
    override var representedObject: Any? {
        didSet {
            // Update the view, if already loaded.
        }
    }
    
    override func viewDidAppear() {
        super.viewDidAppear()
        cameraViewIsVisible = true
        cameraManager?.setPreviewVisible(true)
        reconcileCameraSession()
    }
    
    override func viewDidDisappear() {
        super.viewDidDisappear()
        cameraViewIsVisible = false
        cameraManager?.setPreviewVisible(false)
        reconcileCameraSession()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let videoServer { ROBVideoServerRegistry.shared.remove(videoServer) }
        videoServer?.stop()
    }

    @objc private func applicationWillTerminate() {
        ROBHologramExporter.shared.stopAirDropSession()
        videoServer?.stop()
        try? cameraManager?.stopSession()
    }

    private var armRoutineDemand = false
    private var creditCameraDemand = false
    private var copilotStillDemand = false

    @objc func setCreditCameraDemandActive(_ active: Bool) {
        guard creditCameraDemand != active else { return }
        creditCameraDemand = active
        applyRecordingDemand()
        reconcileCameraSession()
    }

    private var localControlDemand = false

    @objc func setLocalControlDemandActive(_ active: Bool) {
        guard localControlDemand != active else { return }
        localControlDemand = active
        applyRecordingDemand(); reconcileCameraSession()
    }

    @objc func setArmRoutineDemandActive(_ active: Bool) {
        armRoutineDemand = active
        applyRecordingDemand()
        reconcileCameraSession()
    }

    @objc private func chessStudyDemandDidChange(_ notification: Notification) {
        reconcileCameraSession()
    }

    private func reconcileCameraSession() {
        guard !ROBCameraPower.isStandby, let cameraManager else { return }
        let shouldRun = cameraViewIsVisible
            || armRoutineDemand
            || creditCameraDemand || localControlDemand || copilotStillDemand
            || automaticProcessingNeedsFrames
            || followVideoIsActive
            || bubbleVideoIsActive
            || ROBChessStudyLiveSource.shared.isActive
            || remoteVideoIsActive
            || geminiVideoIsActive
            || recordingDemandActive
            || fixedHeadCalibrationCaptureID != nil
            || ROBTorsoControlCenter.shared.cameraDemandActive
            || ROBHologramExporter.shared.isMovieRecording
        guard shouldRun != cameraSessionIsRequested else { return }
        do {
            if shouldRun {
                try cameraManager.startSession()
            } else {
                try cameraManager.stopSession()
            }
            cameraSessionIsRequested = shouldRun
        } catch {
            print(error.localizedDescription)
        }
    }

    @objc private func remoteVideoDemandDidChange(_ notification: Notification) {
        guard notification.userInfo?[ROBVideoCameraDemandNotification.cameraIDKey]
                as? String == "front",
              let isActive = notification.userInfo?[
                ROBVideoCameraDemandNotification.isActiveKey
              ] as? Bool else { return }
        remoteVideoIsActive = isActive
        reconcileCameraSession()
    }

    private var automaticProcessingNeedsFrames: Bool {
        // Local room observations need the front stream even with the preview and
        // optional overlays closed. The main-camera processing rate remains the off switch.
        swordTrackerEnabled || ROBDynamicDetectorRegistry.shared.processingFramesPerSecond(for: .mainCamera) > 0
    }

    @objc private func perceptionSettingsDidChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.perceptionSettingsDidChange(notification)
            }
            return
        }
        applyProcessingSettings()
        
        let currentProject = ROBDatasetManager.shared.activeProject
        let currentResolution = ROBMLXRuntime.shared.mainCameraResolution
        
        if lastActiveProject != currentProject || lastMainCameraResolution != currentResolution {
            lastActiveProject = currentProject
            lastMainCameraResolution = currentResolution
            if cameraSessionIsRequested && !ROBCameraPower.isStandby {
                // Forcibly reboot camera session to hot-swap model blob and load new resolution parameters dynamically
                guard let cameraManager else {
                    cameraSessionIsRequested = false
                    let message = "Camera hot restart failed: camera manager is unavailable."
                    cameraStatusDetail = message
                    cameraStatusChangedAt = Date()
                    print(message)
                    return
                }
                do {
                    try cameraManager.stopSession()
                    cameraSessionIsRequested = false
                    try cameraManager.startSession()
                    cameraSessionIsRequested = true
                } catch {
                    // The flag represents a successfully acknowledged session,
                    // not merely intent. Clearing it allows reconciliation to
                    // retry instead of suppressing recovery after a failed start.
                    cameraSessionIsRequested = false
                    let message = "Camera hot restart failed: \(error.localizedDescription)"
                    cameraStatusDetail = message
                    cameraStatusChangedAt = Date()
                    print(message)
                    reconcileCameraSession()
                }
            }
        } else {
            reconcileCameraSession()
        }
    }

    @objc private func recordingDemandDidChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.recordingDemandDidChange(notification) }
            return
        }
        applyRecordingDemand()
        reconcileCameraSession()
    }

    @objc private func fixedHeadCalibrationDemandDidChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.fixedHeadCalibrationDemandDidChange(notification) }
            return
        }
        guard let active = notification.userInfo?["active"] as? Bool,
              let identifier = notification.userInfo?["captureID"] as? String,
              let token = UUID(uuidString: identifier) else { return }
        if active {
            guard let resolution = notification.userInfo?["resolution"] as? String,
                  ["640x400", "640x480"].contains(resolution),
                  let mode = notification.userInfo?["stereoMode"] as? String,
                  ["standard", "near_field"].contains(mode) else { return }
            fixedHeadCalibrationCaptureID = token
            cameraManager?.setCalibrationCaptureOverride(token: token, resolution: resolution, stereoMode: mode)
        } else {
            guard fixedHeadCalibrationCaptureID == token else { return }
            fixedHeadCalibrationCaptureID = nil
            cameraManager?.clearCalibrationCaptureOverride(token: token)
        }
        applyRecordingDemand(); reconcileCameraSession()
    }

    private func applyRecordingDemand() {
        let demand = ROBRecordingCoordinator.shared.cameraCaptureDemand(for: .face)
        recordingDemandActive = demand.active
        // Live conversation, following and arm motion share a small RGB-D
        // profile. Explicit footage resolution still has priority; freshness
        // gates may refuse motion if that recording configuration is too slow.
        let realtime = armRoutineDemand || creditCameraDemand || localControlDemand || geminiVideoIsActive || followVideoIsActive
        let taskResolution = armRoutineDemand && ROBArmRoutineVision.shared.fullHeightTaskObservationRequested
            ? "640x480" : "640x400"
        cameraManager?.setArmTaskCaptureConfiguration(resolution:demand.resolutionOverride ?? (realtime ? taskResolution : nil),
            stereoMode:armRoutineDemand ? ROBArmRoutineVision.shared.taskObservationStereoMode:nil)
    }

    private func applyProcessingSettings() {
        depthOverlayView.alphaValue = processingSettings.depthOverlayOpacity
        let processingEnabled = ROBDynamicDetectorRegistry.shared
            .processingFramesPerSecond(for: .mainCamera) > 0
        if !processingEnabled {
            ROBCopilotRoomAttention.invalidate()
            latestHumanObservations = []
            poseView.bodyPose_observations = []
            poseView.humanHandPose_observations = []
            poseView.dynamicDetectorOutput = nil
        }
        if !pose3DEnabled || !processingEnabled {
            skeletonView.isHidden = true
            skeletonView.scene = nil
            sceneCreated = false
            poseView.projectedPose3D = nil
        }
        if !swordTrackerEnabled {
            swordTracker.reset()
            swordWristLock.lock()
            swordWristAnchors = []
            swordWristLock.unlock()
            poseView.swordTrack = nil
            poseView.swordTrackingStatus = nil
        } else if poseView.swordTrackingStatus == nil {
            poseView.swordTrackingStatus = "Sword: waiting for camera frames"
        }
        poseView.needsDisplay = true
    }

    /// Cached state for the process grid. Reading this snapshot has no camera,
    /// permission, model-loading, or network side effects.
    @nonobjc func serviceStatusSnapshot() -> ROBCameraServiceStatusSnapshot {
        precondition(Thread.isMainThread, "Camera status is owned by the main thread")
        return ROBCameraServiceStatusSnapshot(
            state: cameraStatusState.rawValue,
            detail: cameraStatusDetail,
            stateChangedAt: cameraStatusChangedAt,
            framesReceived: cameraFramesReceived,
            lastFrameAt: cameraLastFrameAt,
            sessionRequested: cameraSessionIsRequested,
            visibleConsumer: cameraViewIsVisible,
            automaticProcessingConsumer: automaticProcessingNeedsFrames,
            followConsumer: followVideoIsActive,
            chessStudyConsumer: ROBChessStudyLiveSource.shared.isActive,
            geminiConsumer: geminiVideoIsActive,
            remoteMediaConsumer: remoteVideoIsActive,
            videoServer: videoServer?.statusSnapshot(),
            videoServerStartupError: videoServerStartupError
        )
    }

    @objc private func handleLearnObjectNotification(_ notification: Notification) {
        guard let className = notification.userInfo?["className"] as? String else { return }
        
        // Grab the latest index finger tip point and check if it's fresh (e.g. less than 2 seconds old)
        let store = ROBSceneSnapshotStore.shared
        guard let fingerPoint = store.latestIndexFingerPoint,
              let fingerTime = store.latestIndexFingerPointTime,
              ProcessInfo.processInfo.systemUptime - fingerTime <= 2.0 else {
            NSLog("[LearnObject] No fresh index finger pointing detected (must point and speak within 2 seconds).")
            return
        }
        
        // Grab the latest frame set
        guard let latestFrameSet = self.latestFrameSet else { return }
        
        // Convert CMSampleBuffer (rgbSampleBuffer) to NSImage
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(latestFrameSet.rgbSampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext()
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        
        // Calculate the relative bounding box for YOLO
        // Note: fingerPoint.x is between 0.0 and 1.0 (relative to width), fingerPoint.y is between 0.0 and 1.0 (relative to height, 0 is bottom)
        let boxWidth: CGFloat = 0.12
        let boxHeight: CGFloat = 0.18
        let xCenter = fingerPoint.x
        let yCenter = 1.0 - fingerPoint.y - 0.09 // Invert y because YOLO/Cocoa coordinate space has origin at top-left, and offset upwards
        
        let boundingBox = CGRect(
            x: xCenter,
            y: max(0.0, min(1.0, yCenter)),
            width: boxWidth,
            height: boxHeight
        )
        
        // Save to active project using ROBDatasetManager
        ROBDatasetManager.shared.saveSample(image: nsImage, boundingBox: boundingBox, className: className)
    }
}

extension CameraViewController: CameraManagerDelegate {
    
    func process_humanBodyPose3D_Observation(_ observation: VNHumanBodyPose3DObservation) {
        guard pose3DEnabled else { return }
        var projected: [VNHumanBodyPose3DObservation.JointName: CGPoint] = [:]
        for joint in observation.availableJointNames {
            guard let point = try? observation.pointInImage(joint) else { continue }
            projected[joint] = CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
        }
        var lines: [(CGPoint, CGPoint)] = []
        for joint in observation.availableJointNames {
            guard let parent = observation.parentJointName(joint) else { continue }
            if parent != joint, let childPoint = projected[joint], let parentPoint = projected[parent] {
                lines.append((childPoint, parentPoint))
            }
        }
        poseView.projectedPose3D = ROBProjectedPose3D(
            points: Array(projected.values), lines: lines, confidence: Double(observation.confidence))
        poseView.needsDisplay = true
        // The old SceneKit camera was centered in an unrelated coordinate
        // system. The live overlay uses Vision's calibrated image projection.
        skeletonView.isHidden = true
    }
    
    func updateScene(observation: VNHumanBodyPose3DObservation) {
        guard let myScene = self.skeletonView.scene else {
            return
        }
        let nodeDict = renderer.createSkeletonNodes(observation: observation)
        
        // Clear any previous skeleton from the scene
        myScene.rootNode.childNodes.forEach {
            if $0 != self.renderer.cameraNode {
                $0.removeFromParentNode()
            }
        }
        
        // Add skeleton nodes to the scene.
        let bodyAnchorNode = SCNNode()
        bodyAnchorNode.position = SCNVector3(0, 0, 0)
        myScene.rootNode.addChildNode(bodyAnchorNode)
        for jointName in nodeDict.keys {
            if let jointNode = nodeDict[jointName] {
                bodyAnchorNode.addChildNode(jointNode)
            }
        }
        
        // Give the head more spherical geometry.
        if let topHead = nodeDict[.topHead], let centerHeadNode = nodeDict[.centerHead], let centerShoulderNode = nodeDict[.centerShoulder] {
            let headHight = CGFloat(topHead.position.y - centerShoulderNode.position.y)
            centerHeadNode.geometry = SCNBox(width: 0.2,
                                             height: headHight,
                                             length: 0.2,
                                             chamferRadius: 0.4)
            centerHeadNode.geometry?.firstMaterial?.diffuse.contents = NSColor(ciColor: .red)
            topHead.isHidden = true
        }
        
        let jointOrderArray: [VNHumanBodyPose3DObservation.JointName] = [.leftWrist, .leftElbow, .leftShoulder,
                                                                         .rightWrist, .rightElbow, .rightShoulder,
                                                                         .centerShoulder, .spine, .rightAnkle,
                                                                         .rightKnee, .rightHip, .leftAnkle, .leftKnee, .leftHip]
        for jointName in jointOrderArray {
            connectNodeToParent(joint: jointName,
                                observation: observation,
                                nodeJointDict: nodeDict,
                                viewModel)
        }
    }
    
    func createScene(observation: VNHumanBodyPose3DObservation) -> SCNScene {
        let myScene = SCNScene()
        let nodeDict = renderer.createSkeletonNodes(observation: observation)
        myScene.rootNode.addChildNode(renderer.createCameraNode(observation: observation))
        
        // Add skeleton nodes to the scene.
        let bodyAnchorNode = SCNNode()
        bodyAnchorNode.position = SCNVector3(0, 0, 0)
        myScene.rootNode.addChildNode(bodyAnchorNode)
        for jointName in nodeDict.keys {
            if let jointNode = nodeDict[jointName] {
                bodyAnchorNode.addChildNode(jointNode)
            }
        }
        
        // Give the head more spherical geometry.
        if let topHead = nodeDict[.topHead], let centerHeadNode = nodeDict[.centerHead], let centerShoulderNode = nodeDict[.centerShoulder] {
            let headHight = CGFloat(topHead.position.y - centerShoulderNode.position.y)
            centerHeadNode.geometry = SCNBox(width: 0.2,
                                             height: headHight,
                                             length: 0.2,
                                             chamferRadius: 0.4)
            centerHeadNode.geometry?.firstMaterial?.diffuse.contents = NSColor(ciColor: .red)
            topHead.isHidden = true
        }
        
        let jointOrderArray: [VNHumanBodyPose3DObservation.JointName] = [.leftWrist, .leftElbow, .leftShoulder,
                                                                         .rightWrist, .rightElbow, .rightShoulder,
                                                                         .centerShoulder, .spine, .rightAnkle,
                                                                         .rightKnee, .rightHip, .leftAnkle, .leftKnee, .leftHip]
        for jointName in jointOrderArray {
            connectNodeToParent(joint: jointName,
                                observation: observation,
                                nodeJointDict: nodeDict,
                                viewModel)
        }
        return myScene
    }
    
    func setupSceneKitView() {
        self.skeletonView.isHidden = true
    }

    private func setupDepthOverlay() {
        self.overlayManager = CameraOverlayManager(
            attachingTo: view,
            role: .face,
            customPoseView: poseView,
            customDepthOverlayView: depthOverlayView
        )
        self.overlayManager?.onBodyPoseDetected = { [weak self] observations, frameUptime in
            let registry = ROBDynamicDetectorRegistry.shared
            registry.offerMainCameraBodyPoses(observations)
            let wrists = observations.flatMap { observation -> [CGPoint] in
                [VNHumanBodyPoseObservation.JointName.leftWrist,
                 VNHumanBodyPoseObservation.JointName.rightWrist].compactMap { name in
                    guard let point = try? observation.recognizedPoint(name), point.confidence >= 0.25 else { return nil }
                    return point.location
                }
            }
            self?.swordWristLock.lock()
            self?.swordWristAnchors = wrists
            self?.swordWristLock.unlock()
            guard registry.enabled("body-pose", source: .mainCamera) else { return }
            let trackingObservations = observations.compactMap {
                ROBPersonTrackingObservation.make(
                    from: $0,
                    source: "main-camera-pose", capturedAtUptime: frameUptime
                )
            }
            self?.robMainViewController?.updateCopilotCameraPerson(observations.count == 1 ? trackingObservations.first : nil)
            self?.robMainViewController?.didTrackHumanPoses(trackingObservations)
        }
        depthOverlayView.imageScaling = .scaleProportionallyUpOrDown
        depthOverlayView.alphaValue = CGFloat(processingSettings.depthOverlayOpacity)
        depthOverlayView.translatesAutoresizingMaskIntoConstraints = false
        depthOverlayView.isHidden = true
        view.addSubview(depthOverlayView, positioned: .below, relativeTo: poseView)
        NSLayoutConstraint.activate([
            depthOverlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            depthOverlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            depthOverlayView.topAnchor.constraint(equalTo: view.topAnchor),
            depthOverlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupCameraControls() {
        calibrateButton.title = "Calibrate Camera (Chessboard)"
        calibrateButton.bezelStyle = .rounded
        calibrateButton.target = self
        calibrateButton.action = #selector(calibrateButtonClicked(_:))
        calibrateButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(calibrateButton, positioned: .above, relativeTo: nil)

        avFoundationCameraLabel.translatesAutoresizingMaskIntoConstraints = false
        avFoundationCameraLabel.toolTip = "Camera used when the main RGB-D source is unavailable."
        view.addSubview(avFoundationCameraLabel, positioned: .above, relativeTo: nil)

        avFoundationCameraSelector.target = self
        avFoundationCameraSelector.action = #selector(avFoundationCameraSelected(_:))
        avFoundationCameraSelector.translatesAutoresizingMaskIntoConstraints = false
        avFoundationCameraSelector.setAccessibilityLabel("Main AVFoundation camera")
        view.addSubview(avFoundationCameraSelector, positioned: .above, relativeTo: nil)
        reloadAVFoundationCameraSelector()
        setupHologramCaptureControls()
        
        NSLayoutConstraint.activate([
            calibrateButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            calibrateButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            calibrateButton.widthAnchor.constraint(equalToConstant: 220),
            calibrateButton.heightAnchor.constraint(equalToConstant: 32),
            avFoundationCameraSelector.centerYAnchor.constraint(equalTo: calibrateButton.centerYAnchor),
            avFoundationCameraSelector.trailingAnchor.constraint(
                equalTo: calibrateButton.leadingAnchor,
                constant: -12
            ),
            avFoundationCameraSelector.widthAnchor.constraint(equalToConstant: 220),
            avFoundationCameraLabel.centerYAnchor.constraint(equalTo: calibrateButton.centerYAnchor),
            avFoundationCameraLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
            avFoundationCameraLabel.trailingAnchor.constraint(
                equalTo: avFoundationCameraSelector.leadingAnchor,
                constant: -8
            )
        ])
    }

    private func setupHologramCaptureControls() {
        hologramCapturePanel.material = .hudWindow
        hologramCapturePanel.blendingMode = .withinWindow
        hologramCapturePanel.state = .active
        hologramCapturePanel.wantsLayer = true
        hologramCapturePanel.layer?.cornerRadius = 12
        hologramCapturePanel.layer?.masksToBounds = true
        hologramCapturePanel.translatesAutoresizingMaskIntoConstraints = false
        hologramCapturePanel.setAccessibilityIdentifier("ROB.CameraCapture.HologramPanel")

        let icon = NSImageView()
        icon.image = NSImage(
            systemSymbolName: "cube.transparent",
            accessibilityDescription: "Hologram capture"
        )
        icon.contentTintColor = .controlAccentColor
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 30).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let title = NSTextField(labelWithString: "Hologram Capture")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let subtitle = NSTextField(labelWithString: "Create RGB-D stills or moving AR messages")
        subtitle.font = .systemFont(ofSize: 10.5)
        subtitle.textColor = .secondaryLabelColor
        let titleText = NSStackView(views: [title, subtitle])
        titleText.orientation = .vertical
        titleText.alignment = .leading
        titleText.spacing = 1
        let titleRow = NSStackView(views: [icon, titleText])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 8

        configureHologramButton(
            hologramStillButton,
            title: "Capture Still…",
            action: #selector(captureHologramStill(_:)),
            identifier: "ROB.CameraCapture.HologramStill"
        )
        configureHologramButton(
            hologramRecordButton,
            title: "Start Recording",
            action: #selector(toggleHologramRecording(_:)),
            identifier: "ROB.CameraCapture.HologramRecord"
        )
        let captureRow = NSStackView(views: [hologramStillButton, hologramRecordButton])
        captureRow.orientation = .horizontal
        captureRow.distribution = .fillEqually
        captureRow.spacing = 8

        configureHologramButton(
            hologramDetailButton,
            title: "Voxel Detail…",
            action: #selector(showHologramCaptureSettings(_:)),
            identifier: "ROB.CameraCapture.HologramDetail"
        )
        configureHologramButton(
            hologramAirDropButton,
            title: "AirDrop Latest…",
            action: #selector(shareLatestHologram(_:)),
            identifier: "ROB.CameraCapture.HologramAirDrop"
        )
        let utilityRow = NSStackView(views: [hologramDetailButton, hologramAirDropButton])
        utilityRow.orientation = .horizontal
        utilityRow.distribution = .fillEqually
        utilityRow.spacing = 8

        hologramCaptureStatusLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        hologramCaptureStatusLabel.textColor = .secondaryLabelColor
        hologramCaptureStatusLabel.lineBreakMode = .byTruncatingTail
        hologramCaptureStatusLabel.setAccessibilityIdentifier("ROB.CameraCapture.HologramStatus")

        let content = NSStackView(views: [titleRow, hologramCaptureStatusLabel, captureRow, utilityRow])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        captureRow.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        utilityRow.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        hologramCapturePanel.addSubview(content)
        view.addSubview(hologramCapturePanel, positioned: .above, relativeTo: nil)

        NSLayoutConstraint.activate([
            hologramCapturePanel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            hologramCapturePanel.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            hologramCapturePanel.widthAnchor.constraint(equalToConstant: 360),
            content.leadingAnchor.constraint(equalTo: hologramCapturePanel.leadingAnchor, constant: 14),
            content.trailingAnchor.constraint(equalTo: hologramCapturePanel.trailingAnchor, constant: -14),
            content.topAnchor.constraint(equalTo: hologramCapturePanel.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: hologramCapturePanel.bottomAnchor, constant: -12)
        ])
        updateHologramCaptureControls()
    }

    private func configureHologramButton(
        _ button: NSButton,
        title: String,
        action: Selector,
        identifier: String
    ) {
        button.title = title
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
        button.setAccessibilityIdentifier(identifier)
    }

    private func updateHologramCaptureControls() {
        let exporter = ROBHologramExporter.shared
        let recording = exporter.isMovieRecording
        let detailName: String
        switch exporter.voxelDetail {
        case 2: detailName = "High"
        case 3: detailName = "Ultra"
        default: detailName = "Standard"
        }
        hologramCaptureStatusLabel.stringValue = recording
            ? "Recording RGB-D hologram · stop within 15 seconds"
            : "Ready · \(detailName) voxel detail"
        hologramRecordButton.title = recording ? "Stop & Export…" : "Start Recording"
        hologramRecordButton.contentTintColor = recording ? .systemRed : .controlAccentColor
        hologramStillButton.isEnabled = !recording
        hologramDetailButton.isEnabled = !recording
        hologramAirDropButton.isEnabled = !recording
        hologramRecordButton.toolTip = recording
            ? "Stop recording and choose where to export the moving hologram"
            : "Record up to 15 seconds of synchronized RGB-D frames and microphone audio"
    }

    @objc private func captureHologramStill(_ sender: NSButton) {
        ROBHologramExporter.shared.exportInteractively()
    }

    @objc private func showHologramCaptureSettings(_ sender: NSButton) {
        ROBHologramExporter.shared.showCaptureSettings()
        updateHologramCaptureControls()
    }

    @objc private func toggleHologramRecording(_ sender: NSButton) {
        let exporter = ROBHologramExporter.shared
        if exporter.isMovieRecording {
            exporter.stopMovieRecordingInteractively()
        } else {
            hologramCaptureStatusLabel.stringValue = "Preparing hologram recording…"
            exporter.startMovieRecording()
        }
        updateHologramCaptureControls()
        reconcileCameraSession()
    }

    @objc private func shareLatestHologram(_ sender: NSButton) {
        ROBHologramExporter.shared.shareLatestHologramViaAirDrop()
    }

    @objc private func hologramRecordingStateDidChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.hologramRecordingStateDidChange(notification)
            }
            return
        }
        updateHologramCaptureControls()
        reconcileCameraSession()
    }

    @objc private func avFoundationCameraSelected(_ sender: NSPopUpButton) {
        cameraManager?.selectAVFoundationCamera(
            uniqueID: sender.selectedItem?.representedObject as? String
        )
        reloadAVFoundationCameraSelector()
    }

    @objc private func avFoundationDevicesDidChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.reloadAVFoundationCameraSelector() }
            return
        }
        reloadAVFoundationCameraSelector()
    }

    private func reloadAVFoundationCameraSelector() {
        guard let cameraManager else { return }
        let cameras = cameraManager.availableAVFoundationCameras()
        let selectedID = cameraManager.selectedAVFoundationCameraID

        avFoundationCameraSelector.removeAllItems()
        avFoundationCameraSelector.addItem(withTitle: "Automatic")
        for camera in cameras {
            avFoundationCameraSelector.addItem(withTitle: camera.localizedName)
            avFoundationCameraSelector.lastItem?.representedObject = camera.uniqueID
        }

        if let selectedID {
            if let item = avFoundationCameraSelector.itemArray.first(where: {
                ($0.representedObject as? String) == selectedID
            }) {
                avFoundationCameraSelector.select(item)
            } else {
                avFoundationCameraSelector.addItem(withTitle: "Selected camera unavailable")
                avFoundationCameraSelector.lastItem?.representedObject = selectedID
                avFoundationCameraSelector.select(avFoundationCameraSelector.lastItem)
            }
        } else {
            avFoundationCameraSelector.selectItem(at: 0)
        }

        avFoundationCameraSelector.isEnabled = !cameras.isEmpty || selectedID != nil
        avFoundationCameraSelector.toolTip = "Main-camera AVFoundation fallback: \(avFoundationCameraSelector.titleOfSelectedItem ?? "Automatic")"
    }
    
    @objc private func calibrateButtonClicked(_ sender: NSButton) {
        isCalibrationRequested = true
        sender.isEnabled = false
        sender.title = "Calibrating..."
    }
    
    func applySourceOverCompositing(inputImage: CIImage, backgroundImage: CIImage) -> CIImage? {
        // 1. Create a CISourceOverCompositing filter instance.
        let filter = CIFilter.sourceOverCompositing()

        // 2. Set the input images for the filter.
        filter.setValue(inputImage, forKey: kCIInputImageKey)
        filter.setValue(backgroundImage, forKey: kCIInputBackgroundImageKey)

        // 3. Retrieve the output image.
        guard let outputImage = filter.outputImage else {
            print("Failed to get output image from filter.")
            return nil
        }

        return outputImage
    }
    
    func cameraManager(_ manager: CameraManagerProtocol, didOutput frameSet: CameraFrameSet) {
        cameraFramesReceived &+= 1
        cameraLastFrameAt = Date()
        let sampleBuffer = frameSet.rgbSampleBuffer
        if ROBChessStudyLiveSource.shared.isActive {
            let depth = frameSet.alignedDepth.map {
                ROBChessStudyDepth(width: $0.width, height: $0.height,
                    millimetersLittleEndian: $0.millimetersLittleEndian,
                    fx: frameSet.intrinsics?.fx, fy: frameSet.intrinsics?.fy,
                    cx: frameSet.intrinsics?.cx, cy: frameSet.intrinsics?.cy,
                    cameraSequence: frameSet.sequence, cameraTimestampNanoseconds: frameSet.timestampNanoseconds)
            }
            ROBChessStudyLiveSource.shared.offer(sampleBuffer, depth: depth)
        }
        self.latestFrameSet = frameSet
        
        if isCalibrationRequested {
            isCalibrationRequested = false
            if let depth = frameSet.alignedDepth, let intrinsics = frameSet.intrinsics {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    do {
                        let rms = try ROBChessboardCalibration.performCalibration(
                            role: .face,
                            rgbSampleBuffer: sampleBuffer,
                            depth: depth,
                            intrinsics: intrinsics,
                            cols: 9,
                            rows: 6,
                            squareSizeMeters: 0.036909375
                        )
                        DispatchQueue.main.async {
                            self?.calibrateButton.isEnabled = true
                            self?.calibrateButton.title = "Calibrate Camera (Chessboard)"
                            let alert = NSAlert()
                            alert.messageText = "Calibration Succeeded!"
                            alert.informativeText = String(format: "Successfully calibrated the Face camera!\nSolved RMS Error: %.4f meters", rms)
                            alert.runModal()
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self?.calibrateButton.isEnabled = true
                            self?.calibrateButton.title = "Calibrate Camera (Chessboard)"
                            let alert = NSAlert()
                            alert.messageText = "Calibration Failed"
                            alert.informativeText = error.localizedDescription
                            alert.runModal()
                        }
                    }
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.calibrateButton.isEnabled = true
                    self?.calibrateButton.title = "Calibrate Camera (Chessboard)"
                    let alert = NSAlert()
                    alert.messageText = "Calibration Failed"
                    alert.informativeText = "Depth frame is currently unavailable."
                    alert.runModal()
                }
            }
        }
        
        if !hasSetAspectRatio {
            if let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
                let width = CGFloat(CVPixelBufferGetWidth(imageBuffer))
                let height = CGFloat(CVPixelBufferGetHeight(imageBuffer))
                if width > 0 && height > 0 {
                    hasSetAspectRatio = true
                    DispatchQueue.main.async { [weak self] in
                        self?.view.window?.contentAspectRatio = NSSize(width: width, height: height)
                    }
                }
            }
        }
        
        let sceneUpdateTime = CACurrentMediaTime()
        let shouldUpdateSceneSnapshot = sceneUpdateTime - lastSceneSnapshotUpdate >= 0.2
        if shouldUpdateSceneSnapshot {
            lastSceneSnapshotUpdate = sceneUpdateTime
            ROBSceneSnapshotStore.shared.updateCameraFrame(
                sequence: frameSet.sequence,
                timestampNanoseconds: frameSet.timestampNanoseconds,
                source: frameSet.source.rawValue,
                people: latestHumanObservations,
                depth: frameSet.alignedDepth
            )
            if let pieces = frameSet.chessPieces {
                ROBSceneSnapshotStore.shared.updateChessPieces(pieces)
            }
        }
        
        let detectorRegistry = ROBDynamicDetectorRegistry.shared
        let poseEnabled = detectorRegistry.enabled("body-pose", source: .mainCamera)
        let handWaveEnabled = detectorRegistry.enabled("hand-wave", source: .mainCamera)
        let processingFPS = detectorRegistry.processingFramesPerSecond(for: .mainCamera)
        overlayManager?.offer(
            sampleBuffer: sampleBuffer,
            depthFrame: frameSet.alignedDepth,
            poseEnabled: poseEnabled || handWaveEnabled,
            depthOpacity: processingSettings.depthOverlayOpacity,
            processingFPS: processingFPS,
            sensorTimeMilliseconds: frameSet.capturedAtMilliseconds
        )
        
        if let depth = frameSet.alignedDepth {
            let hologramFrame = ROBDepthCloudFrame(depth: depth, rgbSampleBuffer: sampleBuffer, isBelly: false,
                intrinsics: frameSet.intrinsics, capturedAtMilliseconds: frameSet.capturedAtMilliseconds,
                sourceSequence: frameSet.sequence, sourceCapturedAtMilliseconds: frameSet.capturedAtMilliseconds,
                sourceCaptureStreamID: frameSet.captureStreamID, sourceTimestampNanoseconds: frameSet.timestampNanoseconds,
                rectifiedLeft: frameSet.rectifiedLeft, rectifiedRight: frameSet.rectifiedRight,
                stereoSourceExtrinsics: frameSet.stereoSourceExtrinsics)
            ROBHologramExporter.shared.capture(hologramFrame)
            if cameraViewIsVisible {
                faceDepthPointCloudRenderer.offer(depth: depth, rgbSampleBuffer: sampleBuffer, in: skeletonView)
            }
            NotificationCenter.default.post(
                name: .ROBDepthCloudFrame,
                object: hologramFrame
            )
            robMainViewController?.didCaptureAlignedDepthData(
                depth.millimetersLittleEndian,
                width: UInt(depth.width),
                height: UInt(depth.height),
                sequence: frameSet.sequence,
                timestampNanoseconds: frameSet.timestampNanoseconds
            )
        } else {
            robMainViewController?.clearAlignedDepthFrame()
        }

        // ROBAI performs its own one-frame-per-second throttle and JPEG
        // encoding on a separate queue, so the capture callback stays cheap.
        robMainViewController?.didCaptureCameraSampleBuffer(sampleBuffer)

        // MLX applies a separate >=3 second sampling gate and performs VLM
        // inference on its actor. This call never enters the motor loop.
        ROBMLXRuntime.shared.offerCameraSampleBuffer(sampleBuffer)
        // Face identity owns its own newest-frame admission gate and continues
        // to operate when this diagnostic preview is hidden.
        ROBFaceRecognitionService.shared.offer(sampleBuffer)
        ROBDynamicDetectorRegistry.shared.offer(sampleBuffer, source: .mainCamera)
        // Follow tracking gets the low-latency main-camera RGB and its exact
        // aligned depth pair. The coordinator owns its own frame admission and
        // stops the base as soon as either the visual lock or depth goes stale.
        robMainViewController?.followPersonCoordinator.offerMainCameraFrame(
            sampleBuffer,
            depth: frameSet.alignedDepth
        )
        ROBBubbleRuntime.shared.offer(frameSet)
        if swordTrackerEnabled {
            swordWristLock.lock(); let wrists = swordWristAnchors; swordWristLock.unlock()
            let color = swordTrackerColor
            swordTracker.offer(
                sampleBuffer,
                wrists: wrists,
                maximumFPS: swordTrackerFPS,
                color: color
            ) { [weak self] track in
                self?.poseView.swordTrack = track
                self?.poseView.swordTrackingStatus = track == nil
                    ? (wrists.isEmpty
                        ? "Sword: searching \(color.title.lowercased()) (no wrist lock)"
                        : "Sword: searching \(color.title.lowercased()) near wrist")
                    : "Sword: locked (\(color.title.lowercased()))"
                self?.poseView.needsDisplay = true
                if let track {
                    let observation = ROBTrainingSwordObservation(
                        targetX: Double((track.grip.x + track.tip.x) * 0.5),
                        targetY: Double((track.grip.y + track.tip.y) * 0.5),
                        confidence: track.confidence,
                        capturedAtUptime: ProcessInfo.processInfo.systemUptime
                    )
                    NotificationCenter.default.post(
                        name: .robTrainingSwordDidUpdate,
                        object: self,
                        userInfo: ["observation": observation]
                    )
                }
            }
        }

        // Keep the legacy Vision requests under the same user-selected
        // analysis ceiling as MLX and the dynamic detector registry.
        guard processingFPS > 0 else { return }
        let visionProcessingTime = CACurrentMediaTime()
        guard visionProcessingTime - lastVisionProcessingUpdate >= 1 / processingFPS else { return }
        lastVisionProcessingUpdate = visionProcessingTime

        visionAdmissionLock.lock()
        guard !visionAnalysisInFlight else { visionAdmissionLock.unlock(); return }
        visionAnalysisInFlight = true
        visionAdmissionLock.unlock()

        // Vision can take longer than the requested sampling interval. Never
        // execute it on the camera callback or queue more than one analysis.
        visionAnalysisQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.visionAdmissionLock.lock()
                self.visionAnalysisInFlight = false
                self.visionAdmissionLock.unlock()
            }

        //process samplebuffer here
        let humanRectanglesRequest = VNDetectHumanRectanglesRequest { request, error in
            let observations = (request.results as? [VNHumanObservation]) ?? []
            DispatchQueue.main.async {
                self.latestHumanObservations = observations
                self.poseView.humanRect_observations = observations
                self.poseView.setNeedsDisplay(self.poseView.bounds)
            }
        }
        humanRectanglesRequest.revision = VNDetectHumanRectanglesRequestRevision2
        humanRectanglesRequest.upperBodyOnly = false
        
        let calibrationBarcodeRequest = VNDetectBarcodesRequest { request, error in
            let observations = (request.results as? [VNBarcodeObservation]) ?? []
            self.reversePoseEstimator.process(
                barcodes: observations,
                depth: frameSet.alignedDepth,
                intrinsics: frameSet.intrinsics
            )
        }
        calibrationBarcodeRequest.symbologies = [.qr]
        let trajectoriesRequest = VNDetectTrajectoriesRequest(frameAnalysisSpacing: CMTime(value: 1, timescale: 60), trajectoryLength: 5, completionHandler: { request, error in
            for observation in request.results as! [VNTrajectoryObservation] {
                print("trajectoriesRequest = \(observation)")
            }
        })
        let animalBodyPoseRequest = VNDetectAnimalBodyPoseRequest(completionHandler: { request, error in
            for observation in request.results as! [VNAnimalBodyPoseObservation] {
                print("animalBodyPoseRequest = \(observation)")
            }
        })
        
        let detectFaceRequest = VNDetectFaceRectanglesRequest { request, error in
            if let observations = request.results as? [VNFaceObservation] {
                print("detectFaceRequest = \(observations)")
                self.robMainViewController?.didSeeNewPeople(observations)
            }
        }
        
        let personInstanceRequest = VNGeneratePersonInstanceMaskRequest { request, error in
            for observation in request.results as! [VNInstanceMaskObservation] {
                print("personInstanceRequest = \(observation)")
                
                do {
                    // 4. Get the first person's mask.
                    // The observations are `VNInstanceMaskObservation` objects.
                    let firstPersonMaskObservation = observation as VNInstanceMaskObservation
                    
                    // 5. Generate a `CIImage` mask for the desired instance.
                    // We'll use the `allInstances` property to get a mask for all detected instances.
                    let maskPixelBuffer = try firstPersonMaskObservation.generateMask(forInstances: observation.allInstances)
                    var maskImage = CIImage(cvPixelBuffer: maskPixelBuffer)
                    
                    
                    guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                        return
                    }
                    let ciImage = CIImage(cvImageBuffer: imageBuffer)
                    
                    // 6. Scale the mask to match the size of the original image.
                    let scaleX = ciImage.extent.width / maskImage.extent.width
                    let scaleY = ciImage.extent.height / maskImage.extent.height
                    maskImage = maskImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                    
                    //------ Working draw mask after transform
                    let rep: NSCIImageRep = NSCIImageRep(ciImage: maskImage) //Render the mask image which looks good...
                    let mask_nsImage: NSImage = NSImage(size: rep.size)
                    mask_nsImage.addRepresentation(rep)

                    DispatchQueue.main.async {
                        self.personMaskImageView_maskImage.image = mask_nsImage
                    }
                    //------
                } catch {
                    print("Failed to perform Vision request: \(error.localizedDescription)")
                    return
                }
            }
        }
        let segmentationRequest = VNGeneratePersonSegmentationRequest { request, error in
            for observation in request.results as! [VNPixelBufferObservation] {
                print("segmentationRequest = \(observation)")
                DispatchQueue.main.async {
                    guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                        return
                    }
                    let ciImage = CIImage(cvImageBuffer: imageBuffer)
                    
                    self.processAndDrawMask(observation: observation, on: ciImage)
                }
            }
        }
        
        let imageRequestHandler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, options: [:])
        // Keep the real-time path deliberately narrow. Rectangles, hands,
        // faces, saliency, and semantic models run through lower-rate services.
        var requests: [VNRequest] = []
        if shouldUpdateSceneSnapshot {
            requests.append(calibrationBarcodeRequest)
        }
        let pose3DTime = CACurrentMediaTime()
        if self.pose3DEnabled,
           pose3DTime - self.last3DPoseProcessingUpdate >= 1 / self.pose3DFPS {
            self.last3DPoseProcessingUpdate = pose3DTime
            requests.append(self.humanBodyPose3DRequest)
        }
        try? imageRequestHandler.perform(requests)
        }
    }

    func cameraManager(
        _ manager: CameraManagerProtocol,
        didChange state: CameraSourceState,
        detail: String?
    ) {
        ROBCopilotRoomAttention.invalidate()
        cameraStatusState = state
        cameraStatusDetail = detail
        cameraStatusChangedAt = Date()
        videoServer?.updateCameraState(state)
        ROBSceneSnapshotStore.shared.updateCameraState(state.rawValue)
        if state != .streamingRGBD {
            robMainViewController?.clearAlignedDepthFrame()
        }
        if let detail, !detail.isEmpty {
            print("Camera state \(state.rawValue): \(detail)")
        } else {
            print("Camera state \(state.rawValue)")
        }
    }
    
    func processAndDrawMask(observation: VNPixelBufferObservation, on originalCIImage: CIImage) {
            let maskPixelBuffer = observation.pixelBuffer

            // Create a CIImage from the segmentation mask.
            let maskImage = CIImage(cvPixelBuffer: maskPixelBuffer)

            // The mask is the same size as the observation, not necessarily the original image.
            // Scale the mask to match the original image size.
            let scaleX = originalCIImage.extent.width / maskImage.extent.width
            let scaleY = originalCIImage.extent.height / maskImage.extent.height
            let scaledMaskImage = maskImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

            // Create a Core Image filter to blend the mask with the original image.
            let filter = CIFilter(name: "CISourceOverCompositing")
            filter?.setValue(scaledMaskImage, forKey: kCIInputImageKey)
            filter?.setValue(originalCIImage, forKey: kCIInputBackgroundImageKey)
            
            // Get the final output image.
            guard let outputCIImage = filter?.outputImage else {
                print("Error: Could not get output CIImage.")
                return
            }

            // 5. Convert CIImage to NSImage and display it.
            let context = CIContext(options: nil)
            if let cgImageResult = context.createCGImage(outputCIImage, from: outputCIImage.extent) {
                let finalImage = NSImage(cgImage: cgImageResult, size: CGSizeMake(originalCIImage.extent.width, originalCIImage.extent.height))
                self.personMaskImageView.image = finalImage
            }
        }
}


// MARK: - Redraws the skeleton upon model change.
func connectNodeToParent(joint: VNHumanBodyPose3DObservation.JointName, observation: VNHumanBodyPose3DObservation,
                         nodeJointDict: [VNHumanBodyPose3DObservation.JointName: SCNNode], _ viewModel: HumanBodyPose3DDetector) {
    if let parentJointName = observation.parentJointName(joint), let node = nodeJointDict[joint] {
        guard let parentNode = nodeJointDict[parentJointName] else {
            return
        }
        updateLineNode(node: node,
                       joint: joint,
                       fromPoint: node.simdPosition,
                       toPoint: parentNode.simdPosition,
                       detector: viewModel,
                       observation: observation)
    }
}

func updateLineNode(node: SCNNode,
                    joint: VNHumanBodyPose3DObservation.JointName,
                    fromPoint: simd_float3,
                    toPoint: simd_float3,
                    originalCubeWidth: Float = 0.05,
                    detector: HumanBodyPose3DDetector,
                    observation: VNHumanBodyPose3DObservation) {
    // Determine the distance between the child and parent nodes.
    let length = max(simd_length(toPoint - fromPoint), 1E-5)
    
    // The distance between the child and parent nodes serves as the length of the limb node geometry.
    let boxGeometry = SCNBox(width: CGFloat(Float(originalCubeWidth)),
                             height: CGFloat(Float(length)),
                             length: CGFloat(originalCubeWidth),
                             chamferRadius: 0.05)
    node.geometry = boxGeometry
    node.geometry?.firstMaterial?.diffuse.contents = NSColor(ciColor: .red)
    
    // The node is positioned between the child and parent nodes.
    node.simdPosition = (toPoint + fromPoint) / 2
    node.simdEulerAngles = detector.calculateLocalAngleToParent(joint: joint, observation: observation)
}

extension VNHumanBodyPoseObservation {
    func getJointPoints(for size: NSSize) -> [CGPoint] {
        var points: [CGPoint] = []
        let joints = availableJointNames
        
        for jointName in joints {
            if let recognizedPoint = try? recognizedPoint(jointName), recognizedPoint.confidence > 0.1 {
                // Convert normalized point to image coordinates
                let visionPoint = recognizedPoint.location
                var cgPoint = VNImagePointForNormalizedPoint(visionPoint, Int(size.width), Int(size.height))
                
                // Adjust for different coordinate systems (Vision's bottom-left vs AppKit's top-left)
                cgPoint.y = size.height - cgPoint.y
                points.append(cgPoint)
            }
        }
        return points
    }
}

struct BodyJoints {
    static let links: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
        (.neck, .rightShoulder),
        (.rightShoulder, .rightElbow),
        (.rightElbow, .rightWrist),
        (.neck, .leftShoulder),
        (.leftShoulder, .leftElbow),
        (.leftElbow, .leftWrist),
        (.rightShoulder, .rightHip),
        (.leftShoulder, .leftHip),
        (.rightHip, .rightKnee),
        (.rightKnee, .rightAnkle),
        (.leftHip, .leftKnee),
        (.leftKnee, .leftAnkle),
        (.rightHip, .leftHip)
    ]
}

class PoseDrawingView: NSView {
    var role: CameraRole = .face
    var humanHandPose_observations: [VNHumanHandPoseObservation] = []
    var humanRect_observations: [VNHumanObservation] = []
    var bodyPose_observations: [VNHumanBodyPoseObservation] = []
    var clearScreenTimer: Timer = Timer()
    var kClearScreenTimeInterval = 1.0
    var dynamicDetectorOutput: ROBDetectorOutput?
    fileprivate var swordTrack: ROBSwordTrack?
    fileprivate var swordTrackingStatus: String?
    fileprivate var projectedPose3D: ROBProjectedPose3D?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        observeDynamicDetectors()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeDynamicDetectors()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func observeDynamicDetectors() {
        NotificationCenter.default.addObserver(self, selector: #selector(dynamicDetectorChanged(_:)),
                                               name: .robDetectorOutputDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dynamicDetectorSettingChanged(_:)),
                                               name: .robDetectorSettingsDidChange, object: nil)
    }

    @objc private func dynamicDetectorChanged(_ notification: Notification) {
        guard let output = notification.userInfo?["output"] as? ROBDetectorOutput,
              output.source == .mainCamera else { return }
        dynamicDetectorOutput = output
        needsDisplay = true
    }

    @objc private func dynamicDetectorSettingChanged(_ notification: Notification) {
        guard let source = notification.userInfo?["source"] as? ROBDetectorSource,
              source == .mainCamera,
              notification.userInfo?["enabled"] as? Bool == false else { return }
        if notification.userInfo?["detector"] as? String == "body-pose" {
            bodyPose_observations = []
            humanHandPose_observations = []
        }
        dynamicDetectorOutput = nil
        needsDisplay = true
    }
    
    @objc func clearScreen() {
        self.humanHandPose_observations = []
        self.humanRect_observations = []
        self.bodyPose_observations = []
        self.swordTrack = nil
        self.setNeedsDisplay(self.bounds)
    }
    
    let fingerJoints: [[VNHumanHandPoseObservation.JointName]] = [
            [.thumbCMC, .thumbMP, .thumbIP, .thumbTip],
            [.wrist, .indexMCP, .indexPIP, .indexDIP, .indexTip],
            [.wrist, .middleMCP, .middlePIP, .middleDIP, .middleTip],
            [.wrist, .ringMCP, .ringPIP, .ringDIP, .ringTip],
            [.wrist, .littleMCP, .littlePIP, .littleDIP, .littleTip]
        ]
        
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        clearScreenTimer.invalidate()
        clearScreenTimer = Timer.scheduledTimer(timeInterval: kClearScreenTimeInterval, target: self, selector: #selector(clearScreen), userInfo: nil, repeats: false)
         
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        
        context.setLineWidth(4.0)
        
        //VNHumanHandPoseObservation
        for observation in humanHandPose_observations {
            guard let recognizedPoints = try? observation.recognizedPoints(.all) else { continue }
            
            let pointMap = recognizedPoints.filter { $0.value.confidence > 0.1 }.mapValues {
                // Convert normalized Vision coordinates to image-sized coordinates
                let cgPoint = VNImagePointForNormalizedPoint($0.location, Int(bounds.width), Int(bounds.height))
                return cgPoint
            }
            
            // Draw the connecting lines
            for finger in fingerJoints {
                let path = CGMutablePath()
                var firstPoint = true
                for jointName in finger {
                    if let point = pointMap[jointName] {
                        if firstPoint {
                            path.move(to: point)
                            firstPoint = false
                        } else {
                            path.addLine(to: point)
                        }
                    }
                }
                context.addPath(path)
            }
            
            // Draw the points (circles)
            for point in pointMap.values {
                context.addEllipse(in: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
            }
            
            context.setStrokeColor(CGColor(red: 1.0, green: 0, blue: 0, alpha: 1.0))
            context.setFillColor(CGColor(red: 1.0, green: 0, blue: 0, alpha: 1.0))
            context.setLineWidth(3.0)
            context.strokePath()
            context.fillPath()
        }
        
        // VNHumanObservation
        for observation in humanRect_observations {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            
            // Set up the drawing attributes.
            context.setStrokeColor(NSColor.red.cgColor)
            context.setLineWidth(2.0)

            let boundingBox = observation.boundingBox
            
            // Convert normalized coordinates to the view's coordinates.
            let rectInViewSpace = CGRect(
                x: boundingBox.origin.x * bounds.width,
                y: boundingBox.origin.y * bounds.height,
                width: boundingBox.size.width * bounds.width,
                height: boundingBox.size.height * bounds.height
            )
            
            // Draw the bounding box.
            context.stroke(rectInViewSpace)
        }
        
        // VNHumanBodyPose 2D
        context.setStrokeColor(NSColor.green.cgColor)
        
        for observation in bodyPose_observations {
            let bodyPoints = observation.getJointPoints(for: bounds.size)
            
            // Draw connections (lines)
            for (joint1Name, joint2Name) in BodyJoints.links {
                if let point1 = try? observation.recognizedPoint(joint1Name),
                   let point2 = try? observation.recognizedPoint(joint2Name),
                   point1.confidence > 0.1, point2.confidence > 0.1 {
                    
                    var cgPoint1 = VNImagePointForNormalizedPoint(point1.location, Int(bounds.width), Int(bounds.height))
                    cgPoint1.y = bounds.height - cgPoint1.y
                    
                    var cgPoint2 = VNImagePointForNormalizedPoint(point2.location, Int(bounds.width), Int(bounds.height))
                    cgPoint2.y = bounds.height - cgPoint2.y
                    
                    let fixed_cgPoint1 = cgPoint1.translateFromCoreImageToUIKitCoordinateSpace(using: bounds.height)
                    let fixed_cgPoint2 = cgPoint2.translateFromCoreImageToUIKitCoordinateSpace(using: bounds.height)
                    
                    context.move(to: fixed_cgPoint1)
                    context.addLine(to: fixed_cgPoint2)
                    context.strokePath()
                }
            }
            
            // Draw joints (circles)
            context.setFillColor(NSColor.red.cgColor)
            for point in bodyPoints {
                let fixed_point = point.translateFromCoreImageToUIKitCoordinateSpace(using: bounds.height)
                let rect = NSRect(x: fixed_point.x - 5, y: fixed_point.y - 5, width: 10, height: 10)
                context.fillEllipse(in: rect)
            }
        }

        if let swordTrack {
            let grip = CGPoint(x: swordTrack.grip.x * bounds.width, y: swordTrack.grip.y * bounds.height)
            let tip = CGPoint(x: swordTrack.tip.x * bounds.width, y: swordTrack.tip.y * bounds.height)
            context.saveGState()
            context.setShadow(offset: .zero, blur: 5, color: NSColor.black.cgColor)
            context.setStrokeColor(NSColor.systemCyan.cgColor)
            context.setLineWidth(7)
            context.setLineCap(.round)
            context.move(to: grip); context.addLine(to: tip); context.strokePath()
            context.setFillColor(NSColor.systemOrange.cgColor)
            context.fillEllipse(in: CGRect(x: grip.x - 7, y: grip.y - 7, width: 14, height: 14))
            context.setFillColor(NSColor.systemCyan.cgColor)
            context.fillEllipse(in: CGRect(x: tip.x - 5, y: tip.y - 5, width: 10, height: 10))
            context.restoreGState()
            ("sword \(Int(swordTrack.confidence * 100))%" as NSString).draw(
                at: CGPoint(x: tip.x + 8, y: tip.y + 8),
                withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold),
                                 .foregroundColor: NSColor.systemCyan,
                                 .backgroundColor: NSColor.black.withAlphaComponent(0.7)])
        }
        if let swordTrackingStatus {
            (swordTrackingStatus as NSString).draw(
                at: CGPoint(x: 18, y: bounds.height - 28),
                withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
                                 .foregroundColor: swordTrack == nil ? NSColor.systemYellow : NSColor.systemGreen,
                                 .backgroundColor: NSColor.black.withAlphaComponent(0.72)])
        }
        if let projectedPose3D {
            context.saveGState()
            context.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.9).cgColor)
            context.setLineWidth(3)
            for line in projectedPose3D.lines {
                context.move(to: CGPoint(x: line.0.x * bounds.width, y: line.0.y * bounds.height))
                context.addLine(to: CGPoint(x: line.1.x * bounds.width, y: line.1.y * bounds.height))
                context.strokePath()
            }
            context.setFillColor(NSColor.systemBlue.cgColor)
            for point in projectedPose3D.points {
                context.fillEllipse(in: CGRect(x: point.x * bounds.width - 4,
                                               y: point.y * bounds.height - 4,
                                               width: 8, height: 8))
            }
            context.restoreGState()
            ("3D projected \(Int(projectedPose3D.confidence * 100))%" as NSString).draw(
                at: CGPoint(x: 18, y: bounds.height - 48),
                withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
                                 .foregroundColor: NSColor.systemBlue,
                                 .backgroundColor: NSColor.black.withAlphaComponent(0.7)])
        }

        if role == .face, let output = dynamicDetectorOutput {
            context.setStrokeColor(NSColor.systemGreen.cgColor)
            context.setLineWidth(2)
            for line in output.lines {
                context.move(to: CGPoint(x: line.x1 * bounds.width, y: line.y1 * bounds.height))
                context.addLine(to: CGPoint(x: line.x2 * bounds.width, y: line.y2 * bounds.height))
                context.strokePath()
            }
            for point in output.points {
                let p = CGPoint(x: point.x * bounds.width, y: point.y * bounds.height)
                context.setFillColor(NSColor.systemOrange.cgColor)
                context.fillEllipse(in: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
                ("\(point.label) \(Int(point.confidence * 100))%" as NSString).draw(
                    at: CGPoint(x: p.x + 6, y: p.y + 5),
                    withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
                                     .foregroundColor: NSColor.white,
                                     .backgroundColor: NSColor.black.withAlphaComponent(0.65)])
            }
        }

        // Render Chessboard & Pieces overlays (Face camera only)
        if role == .face {
            let snapshot = ROBSceneSnapshotStore.shared.snapshot()
            let pieces = snapshot.chessPieces
            
            context.saveGState()
            let statusText: String
            let textColor: NSColor
            if !pieces.isEmpty {
                statusText = "CHESSBOARD DETECTED (\(pieces.count) pieces visible)"
                textColor = .systemGreen
                
                // Draw a small orange bounding circle/label for each detected chess piece in the 2D view!
                // Since our YOLO Spatial Chess model gives us 3D coordinates (x, y, z) in meters relative to the camera,
                // we perform a real-time 3D perspective projection to overlay them precisely onto the 2D view!
                for piece in pieces {
                    // Simple perspective projection:
                    // Screen X = centerX + (piece.x / piece.z * scale)
                    // Screen Y = centerY + (piece.y / piece.z * scale)
                    let scale: CGFloat = bounds.width * 0.8
                    let projX = (bounds.width / 2.0) + CGFloat(piece.x / piece.z) * scale
                    let projY = (bounds.height / 2.0) - CGFloat(piece.y / piece.z) * scale
                    
                    if projX >= 0, projX <= bounds.width, projY >= 0, projY <= bounds.height {
                        context.setStrokeColor(NSColor.systemOrange.cgColor)
                        context.setLineWidth(2.0)
                        context.strokeEllipse(in: CGRect(x: projX - 16, y: projY - 16, width: 32, height: 32))
                        
                        let pieceLabel = piece.type.replacingOccurrences(of: "_", with: " ").capitalized as NSString
                        pieceLabel.draw(
                            at: CGPoint(x: projX - 14, y: projY + 20),
                            withAttributes: [
                                .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .bold),
                                .foregroundColor: NSColor.systemOrange,
                                .backgroundColor: NSColor.black.withAlphaComponent(0.65)
                            ]
                        )
                    }
                }
            } else {
                statusText = "No model detections • use Chess Study for guided observation"
                textColor = .systemOrange
            }
            
            let nsText = "[OAK-D CNN: \(statusText)]" as NSString
            nsText.draw(
                at: CGPoint(x: 15, y: bounds.height - 25),
                withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold),
                    .foregroundColor: textColor,
                    .backgroundColor: NSColor.black.withAlphaComponent(0.7)
                ]
            )
            context.restoreGState()
        }

        // Render sidewalk centerline path overlay (Belly camera only)
        let settings = ROBMainCameraProcessingSettings.shared
        if role == .belly, settings.bellySidewalkOverlayEnabled {
            let snapshot = ROBSceneSnapshotStore.shared.snapshot()
            let confidence = snapshot.sidewalkConfidence
            let deviation = snapshot.sidewalkCenterDeviation

            // Draw a permanent diagnostic status overlay at the top left of the preview
            context.saveGState()
            let statusText: String
            let textColor: NSColor
            if confidence >= 0.5 {
                statusText = "SIDEWALK PATH DETECTED (Dev: \(String(format: "%.2f", deviation)), Conf: \(Int(confidence * 100))%)"
                textColor = .systemGreen
            } else {
                statusText = "NON-SIDEWALK TERRAIN (Searching...)"
                textColor = .systemOrange
            }
            let nsText = "[OAK-D CNN: \(statusText)]" as NSString
            nsText.draw(
                at: CGPoint(x: 15, y: bounds.height - 25),
                withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold),
                    .foregroundColor: textColor.withAlphaComponent(CGFloat(settings.bellySidewalkOverlayOpacity)),
                    .backgroundColor: NSColor.black.withAlphaComponent(0.7 * CGFloat(settings.bellySidewalkOverlayOpacity))
                ]
            )
            context.restoreGState()

            if confidence >= 0.5 {
                let deviation = snapshot.sidewalkCenterDeviation // between -1.0 and 1.0
                let confidence = snapshot.sidewalkConfidence
                
                context.saveGState()
                
                // Map the normalized deviation (-1.0 to 1.0) to x-coordinate in view bounds
                let centerX = bounds.width / 2.0
                let targetX = centerX + CGFloat(deviation) * (bounds.width / 2.0)
                
                // Draw a beautiful vertical guideline / path representing the sidewalk center-line
                context.setStrokeColor(NSColor.systemGreen.withAlphaComponent(CGFloat(settings.bellySidewalkOverlayOpacity)).cgColor)
                context.setLineWidth(12.0)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                
                // Draw a vertical guideline on the bottom 60% of the frame (forward lane prediction)
                context.move(to: CGPoint(x: targetX, y: 0))
                context.addLine(to: CGPoint(x: targetX, y: bounds.height * 0.6))
                context.strokePath()
                
                // Draw a small target/crosshair representing the centered point
                context.setFillColor(NSColor.systemGreen.withAlphaComponent(CGFloat(settings.bellySidewalkOverlayOpacity)).cgColor)
                context.fillEllipse(in: CGRect(x: targetX - 8, y: bounds.height * 0.3 - 8, width: 16, height: 16))
                
                // Draw a nice text label
                let text = "Sidewalk: \(Int(confidence * 100))%" as NSString
                text.draw(
                    at: CGPoint(x: targetX + 12, y: bounds.height * 0.3 - 6),
                    withAttributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold),
                        .foregroundColor: NSColor.systemGreen,
                        .backgroundColor: NSColor.black.withAlphaComponent(0.6 * CGFloat(settings.bellySidewalkOverlayOpacity))
                    ]
                )
                
                context.restoreGState()
            }
        }
    }
}

extension CGPoint {
    func translateFromCoreImageToUIKitCoordinateSpace(using height: CGFloat) -> CGPoint {
        let transform = CGAffineTransform(scaleX: 1, y: -1)
            .translatedBy(x: 0, y: -height);
        
        return self.applying(transform)
    }
}
