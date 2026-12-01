//
//  CameraOverlayManager.swift
//  Cerebro
//
//  Shared manager for rendering 2D skeleton pose and depth overlays over a camera preview.
//

import AppKit
import Foundation
import Vision
import AVFoundation

/// A compact, Objective-C-visible head/body observation shared by the main
/// camera and panoramic detector. Joint points are reduced before crossing the
/// controller boundary so the tracking loop never retains Vision requests or
/// camera buffers.
@objcMembers public final class ROBPersonTrackingObservation: NSObject {
    public let source: String
    public private(set) var hasHeadLandmarks = false
    public let headX: Double
    public let headY: Double
    public let boundsX: Double
    public let boundsY: Double
    public let boundsWidth: Double
    public let boundsHeight: Double
    public let confidence: Double
    public let capturedAtUptime: TimeInterval

    public init(
        source: String,
        headX: Double,
        headY: Double,
        boundsX: Double,
        boundsY: Double,
        boundsWidth: Double,
        boundsHeight: Double,
        confidence: Double,
        capturedAtUptime: TimeInterval
    ) {
        self.source = source
        self.headX = headX
        self.headY = headY
        self.boundsX = boundsX
        self.boundsY = boundsY
        self.boundsWidth = boundsWidth
        self.boundsHeight = boundsHeight
        self.confidence = confidence
        self.capturedAtUptime = capturedAtUptime
    }

    @nonobjc static func make(
        from observation: VNHumanBodyPoseObservation,
        source: String,
        xOffset: Double = 0,
        xScale: Double = 1,
        capturedAtUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> ROBPersonTrackingObservation? {
        guard let recognized = try? observation.recognizedPoints(.all) else { return nil }
        let bodyPoints = recognized.values.filter { $0.confidence >= 0.20 }
        guard bodyPoints.count >= 4 else { return nil }

        let mapped: (CGPoint) -> CGPoint = { point in
            CGPoint(x: xOffset + Double(point.x) * xScale, y: point.y)
        }
        let locations = bodyPoints.map { mapped($0.location) }
        let minX = locations.map(\.x).min() ?? 0
        let maxX = locations.map(\.x).max() ?? 0
        let minY = locations.map(\.y).min() ?? 0
        let maxY = locations.map(\.y).max() ?? 0
        guard maxX > minX, maxY > minY else { return nil }

        let headNames: [VNHumanBodyPoseObservation.JointName] = [
            .nose, .leftEye, .rightEye, .leftEar, .rightEar,
        ]
        let headPoints = headNames.compactMap { name -> VNRecognizedPoint? in
            guard let point = recognized[name], point.confidence >= 0.20 else { return nil }
            return point
        }
        let headLocation: CGPoint
        if !headPoints.isEmpty {
            let mappedHead = headPoints.map { mapped($0.location) }
            headLocation = CGPoint(
                x: mappedHead.map(\.x).reduce(0, +) / Double(mappedHead.count),
                y: mappedHead.map(\.y).reduce(0, +) / Double(mappedHead.count)
            )
        } else {
            let shoulders = [
                recognized[.leftShoulder], recognized[.rightShoulder],
            ].compactMap { point -> VNRecognizedPoint? in
                guard let point, point.confidence >= 0.20 else { return nil }
                return point
            }
            guard !shoulders.isEmpty else { return nil }
            let mappedShoulders = shoulders.map { mapped($0.location) }
            headLocation = CGPoint(
                x: mappedShoulders.map(\.x).reduce(0, +) / Double(mappedShoulders.count),
                y: min(1, mappedShoulders.map(\.y).reduce(0, +) / Double(mappedShoulders.count)
                    + max(0.08, (maxY - minY) * 0.18))
            )
        }

        let confidencePoints = headPoints.isEmpty ? bodyPoints : headPoints
        let confidence = confidencePoints.map { Double($0.confidence) }.reduce(0, +)
            / Double(confidencePoints.count)
        let result = ROBPersonTrackingObservation(
            source: source,
            headX: min(1, max(0, headLocation.x)),
            headY: min(1, max(0, headLocation.y)),
            boundsX: minX,
            boundsY: minY,
            boundsWidth: maxX - minX,
            boundsHeight: maxY - minY,
            confidence: confidence,
            capturedAtUptime: capturedAtUptime
        )
        result.hasHeadLandmarks = !headPoints.isEmpty
        return result
    }
}

@available(macOS 10.15, *)
@objcMembers final class CameraOverlayManager: NSObject {
    let depthOverlayView: NSImageView
    let poseView: PoseDrawingView
    var onBodyPoseDetected: (([VNHumanBodyPoseObservation], TimeInterval) -> Void)?
    
    private let depthOverlayRenderer = ROBDepthOverlayRenderer()
    private let visionAnalysisQueue = DispatchQueue(label: "com.orbitusrobotics.cerebro.realtime-pose-overlay", qos: .userInitiated)
    private let visionAdmissionLock = NSLock()
    private var visionAnalysisInFlight = false
    private var lastVisionProcessingUpdate: CFTimeInterval = 0
    private var lastRoomSample: CFTimeInterval = 0
    private let isFrontCamera: Bool
    
    private func humanBodyPoseRequest(frameUptime: TimeInterval) -> VNDetectHumanBodyPoseRequest {
        VNDetectHumanBodyPoseRequest { [weak self] request, error in
            let observations = (request.results as? [VNHumanBodyPoseObservation]) ?? []
            DispatchQueue.main.async {
                self?.poseView.bodyPose_observations = observations
                self?.poseView.needsDisplay = true
                self?.onBodyPoseDetected?(observations, frameUptime)
            }
        }
    }
    
    private lazy var humanHandPoseRequest: VNDetectHumanHandPoseRequest = {
        VNDetectHumanHandPoseRequest { [weak self] request, error in
            let observations = (request.results as? [VNHumanHandPoseObservation]) ?? []
            if let firstHand = observations.first,
               let indexTip = try? firstHand.recognizedPoint(.indexTip),
               indexTip.confidence > 0.3 {
                // CoreImage coordinate space has origin at bottom-left, top-right is (1,1).
                let normalizedPoint = CGPoint(x: indexTip.location.x, y: indexTip.location.y)
                ROBSceneSnapshotStore.shared.updateLatestIndexFingerPoint(normalizedPoint)
            }
            DispatchQueue.main.async {
                self?.poseView.humanHandPose_observations = observations
                self?.poseView.needsDisplay = true
            }
        }
    }()
    
    init(attachingTo parentView: NSView, role: CameraRole = .face, customPoseView: PoseDrawingView? = nil, customDepthOverlayView: NSImageView? = nil) {
        self.isFrontCamera = role == .face
        let resolvedPoseView = customPoseView ?? PoseDrawingView()
        resolvedPoseView.role = role
        self.poseView = resolvedPoseView
        self.depthOverlayView = customDepthOverlayView ?? NSImageView()
        super.init()
        
        // Setup Depth Overlay View
        if customDepthOverlayView == nil {
            depthOverlayView.imageScaling = .scaleProportionallyUpOrDown
            depthOverlayView.translatesAutoresizingMaskIntoConstraints = false
            depthOverlayView.isHidden = true
            parentView.addSubview(depthOverlayView)
            NSLayoutConstraint.activate([
                depthOverlayView.leadingAnchor.constraint(equalTo: parentView.leadingAnchor),
                depthOverlayView.trailingAnchor.constraint(equalTo: parentView.trailingAnchor),
                depthOverlayView.topAnchor.constraint(equalTo: parentView.topAnchor),
                depthOverlayView.bottomAnchor.constraint(equalTo: parentView.bottomAnchor)
            ])
        }
        
        // Setup Pose View
        if customPoseView == nil {
            poseView.translatesAutoresizingMaskIntoConstraints = false
            parentView.addSubview(poseView)
            NSLayoutConstraint.activate([
                poseView.leadingAnchor.constraint(equalTo: parentView.leadingAnchor),
                poseView.trailingAnchor.constraint(equalTo: parentView.trailingAnchor),
                poseView.topAnchor.constraint(equalTo: parentView.topAnchor),
                poseView.bottomAnchor.constraint(equalTo: parentView.bottomAnchor)
            ])
        }
    }
    
    func offer(
        sampleBuffer: CMSampleBuffer,
        depthFrame: CameraDepthFrame?,
        poseEnabled: Bool,
        depthOpacity: Double,
        processingFPS: Double,
        sensorTimeMilliseconds: Double? = nil
    ) {
        // 1. Process Depth overlay if available
        if let depth = depthFrame {
            depthOverlayRenderer.offer(depth: depth) { [weak self] image in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.depthOverlayView.alphaValue = CGFloat(depthOpacity)
                    self.depthOverlayView.image = image
                    self.depthOverlayView.isHidden = false
                }
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.depthOverlayView.isHidden = true
            }
        }
        
        // Passive attention shares the front-camera inference pass. It never activates
        // an overlay, legacy tracking callback, person-follow session or a camera.
        let renderPose = poseEnabled && processingFPS > 0
        if !renderPose {
            DispatchQueue.main.async { [weak self] in
                self?.poseView.bodyPose_observations = []
                self?.poseView.humanHandPose_observations = []
                self?.poseView.needsDisplay = true
            }
        }
        guard processingFPS > 0, renderPose || isFrontCamera else { return }
        let now = CACurrentMediaTime()
        let cadence = renderPose ? processingFPS : min(2, processingFPS)
        guard now - lastVisionProcessingUpdate >= 1 / cadence else { return }

        visionAdmissionLock.lock()
        guard !visionAnalysisInFlight else { visionAdmissionLock.unlock(); return }
        visionAnalysisInFlight = true
        visionAdmissionLock.unlock()
        lastVisionProcessingUpdate = now

        let age: TimeInterval
        if let sensorTimeMilliseconds {
            age = Date().timeIntervalSince1970 - sensorTimeMilliseconds / 1000
        } else {
            // The RGB fallback uses the AVFoundation host-clock sample PTS.
            age = CMClockGetTime(CMClockGetHostTimeClock()).seconds - CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        }
        let timestamp = ProcessInfo.processInfo.systemUptime - age
        let sampleRoom = isFrontCamera && (0...1.25).contains(age) && now - lastRoomSample >= 0.45
        if sampleRoom { lastRoomSample = now }
        // Existing overlays also support capture sources that do not report a usable host timestamp.
        let overlayTime = sensorTimeMilliseconds == nil ? ProcessInfo.processInfo.systemUptime : timestamp
        visionAnalysisQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.visionAdmissionLock.lock()
                self.visionAnalysisInFlight = false
                self.visionAdmissionLock.unlock()
            }
            guard renderPose || sampleRoom else { return }
            let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, options: [:])
            let bodies = renderPose ? self.humanBodyPoseRequest(frameUptime: overlayTime) : VNDetectHumanBodyPoseRequest()
            let detail = sampleRoom ? VNGenerateAttentionBasedSaliencyImageRequest() : nil
            var requests: [VNRequest] = [bodies]
            if renderPose { requests.append(self.humanHandPoseRequest) }
            do {
                try handler.perform(requests)
                guard sampleRoom, let observations = bodies.results else { return }
                if observations.isEmpty, let detail { try? handler.perform([detail]) }
                let head = observations.count == 1 ? ROBPersonTrackingObservation.make(
                    from: observations[0], source: "main-camera-pose", capturedAtUptime: timestamp) : nil
                let headX = head?.hasHeadLandmarks == true && (head?.confidence ?? 0) >= 0.45 ? head?.headX : nil
                let region = detail?.results?.first?.salientObjects?.max { $0.confidence < $1.confidence }
                let interestX = region.flatMap { $0.confidence >= 0.45 ? Double($0.boundingBox.midX) : nil }
                ROBCopilotRoomAttention.record(captured: timestamp, people: observations.count, headX: headX, interestX: interestX)
            } catch {
                // A failed request is unknown, never a verified empty view.
                if sampleRoom { ROBCopilotRoomAttention.invalidate() }
            }
        }
    }
}
