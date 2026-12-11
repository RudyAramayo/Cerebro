import AppKit
import AVFoundation

enum ROBCameraPower { static var isStandby = false }
enum CameraRole {case face,belly}
enum CameraSource:String {case depthAIService}
struct CameraInertialObservation:Codable {let stationary:Bool}
struct CameraIntrinsics {let fx:Double,fy:Double,cx:Double,cy:Double;var inertial:CameraInertialObservation?=nil}
struct CameraDepthFrame {let width:Int,height:Int;let millimetersLittleEndian:Data}
struct CameraFrameSet {let source=CameraSource.depthAIService;let sequence:UInt64;let rgbSampleBuffer:CMSampleBuffer;let alignedDepth:CameraDepthFrame?;let intrinsics:CameraIntrinsics?;let capturedAtMilliseconds:Double?;let captureStreamID:String?}
@main enum SnapshotTests {
 static func main()throws {
  var pixel:CVPixelBuffer?
  precondition(CVPixelBufferCreate(nil,64,40,kCVPixelFormatType_32BGRA,nil,&pixel)==kCVReturnSuccess)
  CVPixelBufferLockBaseAddress(pixel!,[])
  memset(CVPixelBufferGetBaseAddress(pixel!),128,CVPixelBufferGetDataSize(pixel!))
  CVPixelBufferUnlockBaseAddress(pixel!,[])
  var format:CMVideoFormatDescription?
  CMVideoFormatDescriptionCreateForImageBuffer(allocator:nil,imageBuffer:pixel!,formatDescriptionOut:&format)
  var sample:CMSampleBuffer?,timing=CMSampleTimingInfo(duration:.invalid,presentationTimeStamp:.zero,decodeTimeStamp:.invalid)
  CMSampleBufferCreateReadyWithImageBuffer(allocator:nil,imageBuffer:pixel!,formatDescription:format!,sampleTiming:&timing,sampleBufferOut:&sample)
  let store=ROBLocalObservationStore.shared
  let raw=Data(repeating:22,count:64*40*2)
  func offer(_ sequence:UInt64,_ time:Double) {
   store.offer(.init(sequence:sequence,rgbSampleBuffer:sample!,alignedDepth:.init(width:64,height:40,millimetersLittleEndian:raw),intrinsics:.init(fx:50,fy:50,cx:32,cy:20),capturedAtMilliseconds:time,captureStreamID:"fixture"),role:.face)
  }
  func get(_ camera:String, rgb:Bool=true)->Result<[String:Any],Error> {
   let wait=DispatchSemaphore(value:0);var result:Result<[String:Any],Error>!
   store.snapshot(camera:camera,includeDepth:true,maximumAge:1200,includeRGB:rgb){result=$0;wait.signal()}
   precondition(wait.wait(timeout:.now()+3) == .success)
   return result
  }
  let capture=Date().timeIntervalSince1970*1000
  offer(1,capture-3000);offer(2,capture)
  let result=try get("front").get()
  precondition(result["sequence"]as?UInt64==2 && result["captured_at_ms"]as?Double==capture)
  let jpeg=Data(base64Encoded:result["jpeg_base64"]as!String)!
  let image=NSBitmapImageRep(data:jpeg)!
  precondition(image.pixelsWide==64 && image.pixelsHigh==40)
  let depth=result["depth"]as![String:Any]
  precondition(Data(base64Encoded:depth["base64"]as!String)==raw)
  precondition(result["motion_authority"]as?Bool==false && result["robot_registration_verified"]as?Bool==false)
  let onlyDepth=try get("front",rgb:false).get()
  precondition(onlyDepth["jpeg_base64"]==nil && onlyDepth["rgb_included"]as?Bool==false)
  precondition(onlyDepth["sequence"]as?UInt64==2 && onlyDepth["captured_at_ms"]as?Double==capture)
  precondition(Data(base64Encoded:(onlyDepth["depth"]as![String:Any])["base64"]as!String)==raw)
  offer(3,capture-5000)
  if case .success=get("front") {fatalError("Stale pixels accepted")}
  if case .success=get("front",rgb:false) {fatalError("Stale depth accepted")}
  store.offerPanorama(jpeg:jpeg,receivedAt:Date(),sequence:8,generation:2)
  let pano=try get("panorama").get()
  precondition(pano["timestamp_kind"]as?String=="decoder_receipt_not_sensor_exposure" && pano["depth_available"]as?Bool==false)
  if case .success=get("panorama",rgb:false) {fatalError("Panorama invented depth")}
  ROBCameraPower.isStandby = true
  store.discardFrames()
  offer(4, Date().timeIntervalSince1970 * 1000)
  store.offerPanorama(jpeg:jpeg, receivedAt:Date(), sequence:9, generation:3)
  if case .success=get("front") {fatalError("Standby exposed front pixels")}
  if case .success=get("panorama") {fatalError("Standby exposed panorama pixels")}
  ROBCameraPower.isStandby = false
  if case .success=get("front") {fatalError("Standby retained a delayed camera frame")}
  if case .success=get("panorama") {fatalError("Standby retained a delayed panorama frame")}
  offer(5, Date().timeIntervalSince1970 * 1000)
  let resumed = try get("front").get()
  precondition(resumed["sequence"] as? UInt64 == 5)
  // Real store and encoder, synthetic pixels and timing. Run the main loop to
  // exercise capture ownership and whichever queue wins the arrival race.
  func waitUntil(_ condition: () -> Bool) {
   let until = Date().addingTimeInterval(2)
   while !condition() && Date() < until {
    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
   }
   precondition(condition(), "Timed out waiting for capture state")
  }
  var demand: [Bool] = []
  store.frontCaptureDemandChanged = { demand.append($0) }
  typealias Capture = Result<[String: Any], Error>
  var outcome: Capture?
  func requestFront(_ id: UUID = UUID(), wait: TimeInterval = 0.25) {
   outcome = nil
   store.captureFront(owner: id, maximumAge: 1200, maximumVisualEdge: 32, wait: wait) { outcome = $0 }
  }
  requestFront()
  waitUntil { outcome != nil }
  let instant = try outcome!.get()
  precondition(instant["sequence"] as? UInt64 == 5 && instant["jpeg_width"] as? Int == 32 && demand.isEmpty)
  store.discardFrames()
  requestFront()
  waitUntil { demand == [true] }
  store.offerPanorama(jpeg: jpeg, receivedAt: Date(), sequence: 10, generation: 2)
  store.offer(.init(sequence: 11, rgbSampleBuffer: sample!, alignedDepth: nil, intrinsics: nil,
                    capturedAtMilliseconds: nil, captureStreamID: "untimed"), role: .face)
  offer(12, Date().timeIntervalSince1970 * 1000 - 2500)
  offer(13, Date().timeIntervalSince1970 * 1000)
  waitUntil { outcome != nil }
  let recovered = try outcome!.get()
  precondition(recovered["sequence"] as? UInt64 == 13 && demand == [true, false])
  store.discardFrames(); demand = []
  requestFront(wait: 0.08)
  waitUntil { outcome != nil }
  guard case .failure(let missing)? = outcome else { fatalError("Timeout fabricated a frame") }
  precondition(missing.localizedDescription.contains("power and connection") && demand == [true, false])
  store.offer(.init(sequence: 14, rgbSampleBuffer: sample!, alignedDepth: nil, intrinsics: nil,
                    capturedAtMilliseconds: nil, captureStreamID: "untimed"), role: .face)
  requestFront(wait: 0.08)
  waitUntil { outcome != nil }
  guard case .failure(let untimed)? = outcome else { fatalError("Receipt time substituted for missing sensor clock") }
  precondition(untimed.localizedDescription.contains("capture time"))
  var empty: CMSampleBuffer?
  CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: true, makeDataReadyCallback: nil,
                       refcon: nil, formatDescription: nil, sampleCount: 0, sampleTimingEntryCount: 0,
                       sampleTimingArray: nil, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &empty)
  store.offer(.init(sequence: 15, rgbSampleBuffer: empty!, alignedDepth: nil, intrinsics: nil,
                    capturedAtMilliseconds: Date().timeIntervalSince1970 * 1000, captureStreamID: "no-pixels"), role: .face)
  requestFront(wait: 0.08)
  waitUntil { outcome != nil }
  guard case .failure(let noPixels)? = outcome else { fatalError("Invalid sample exposed as an image") }
  precondition(noPixels.localizedDescription.contains("no RGB pixels"))
  store.discardFrames(); demand = []
  let first = UUID(), contender = UUID()
  var firstOutcome: Capture?
  store.captureFront(owner: first, maximumAge: 1200, maximumVisualEdge: nil, wait: 0.25) { firstOutcome = $0 }
  waitUntil { demand == [true] }
  requestFront(contender)
  guard case .failure(let busy)? = outcome else { fatalError("Overlapping acquisition did not fail immediately") }
  precondition(busy.localizedDescription.contains("Another request") && firstOutcome == nil && demand == [true])
  store.cancelFrontCapture(owner: contender)
  offer(16, Date().timeIntervalSince1970 * 1000)
  waitUntil { firstOutcome != nil }
  let firstFrame = try firstOutcome!.get()
  precondition(firstFrame["sequence"] as? UInt64 == 16 && demand == [true, false])
  store.discardFrames(); demand = []
  let cancelled = UUID()
  var cancellationLeaked = false
  store.captureFront(owner: cancelled, maximumAge: 1200, maximumVisualEdge: nil, wait: 0.2) { _ in cancellationLeaked = true }
  waitUntil { demand == [true] }
  store.cancelFrontCapture(owner: cancelled)
  precondition(demand == [true, false])
  requestFront()
  waitUntil { demand == [true, false, true] }
  store.cancelFrontCapture(owner: cancelled)
  ROBCameraPower.isStandby = true; store.discardFrames()
  waitUntil { outcome != nil }
  guard case .failure(let privateCamera)? = outcome else { fatalError("Standby released an image") }
  precondition(privateCamera.localizedDescription.contains("standby") && !cancellationLeaked && demand == [true, false, true, false])
  print("PASS front capture: fast path, cold/stale recovery, deadline, missing timing/pixels, competing caller, owner cancellation and standby")
  print("PASS actual snapshot encoder: latest frame, JPEG geometry, independent depth-only copy, original timestamps, stale rejection, panorama provenance; no camera/device IO")
 }
}
