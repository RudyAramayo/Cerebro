import AppKit
import AVFoundation
import Vision

// Only the host views and unrelated services are replaced. The production camera overlay,
// front-room observation store and Apple's Vision inference process real synthetic pixel buffers.
enum CameraRole { case face, belly }
struct CameraDepthFrame {}
final class ROBDepthOverlayRenderer {
    func offer(depth: CameraDepthFrame, completion: (NSImage) -> Void) { fatalError("Unexpected depth work") }
}
final class ROBSceneSnapshotStore {
    static let shared = ROBSceneSnapshotStore()
    func updateLatestIndexFingerPoint(_ point: CGPoint) { fatalError("Passive attention used a legacy hand detector") }
}
final class PoseDrawingView: NSView {
    var role = CameraRole.face
    var bodyPose_observations: [VNHumanBodyPoseObservation] = []
    var humanHandPose_observations: [VNHumanHandPoseObservation] = []
}

@main enum ROBCopilotRoomCameraRuntimeTests {
    static func frame() -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), 0, CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        var description: CMVideoFormatDescription?
        precondition(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &description) == noErr)
        var timing = CMSampleTimingInfo(duration:.invalid, presentationTimeStamp:CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp:.invalid)
        var sample: CMSampleBuffer?
        precondition(CMSampleBufferCreateReadyWithImageBuffer(allocator:nil, imageBuffer:pixels, formatDescription:description!,
            sampleTiming:&timing, sampleBufferOut:&sample) == noErr)
        return sample!
    }

    static func main() {
        _ = NSApplication.shared
        func instance(_ role: CameraRole) -> CameraOverlayManager {
            let overlay = CameraOverlayManager(attachingTo:NSView(), role:role, customPoseView:PoseDrawingView(), customDepthOverlayView:NSImageView())
            overlay.onBodyPoseDetected = { _,_ in fatalError("Passive observations also ran a legacy controller") }
            return overlay
        }
        let front = instance(.face), belly = instance(.belly)
        func offer(_ detector: CameraOverlayManager, fps: Double, age: Double = 0) {
            detector.offer(sampleBuffer:frame(), depthFrame:nil, poseEnabled:false, depthOpacity:0, processingFPS:fps,
                           sensorTimeMilliseconds:Date().timeIntervalSince1970 * 1000 - age*1000)
        }
        ROBCopilotRoomAttention.invalidate()
        offer(belly,fps:2);offer(front,fps:0);offer(front,fps:2,age:10)
        RunLoop.main.run(until: Date(timeIntervalSinceNow:0.7))
        precondition(ROBCopilotRoomAttention.sceneStatus()["available"] as? Bool == false)
        let deadline = Date(timeIntervalSinceNow:14)
        repeat {
            offer(front,fps:2)
            RunLoop.main.run(until:Date(timeIntervalSinceNow:0.12))
            let status = ROBCopilotRoomAttention.sceneStatus()
            if status["available"] as? Bool == true {
                precondition(status["people_seen"] as? Int == 0)
                precondition(front.poseView.bodyPose_observations.isEmpty)
                print("Apple Vision processed a synthetic front image with overlays off. Belly images, stale data, zero FPS and legacy tracking were excluded.")
                return
            }
        } while Date() < deadline
        fatalError("The active front camera produced no fresh passive scene")
    }
}
