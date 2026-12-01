//
//  GameViewController.h
//  Cerebro
//
//  Created by Rob Makina on 1/1/18.
//  Copyright © 2018 Rob Makina. All rights reserved.
//

#import <SceneKit/SceneKit.h>
#import <Vision/Vision.h>
#import "ROBSpeechBox.h"


@interface ROBAlignedDepthFrame : NSObject

@property (nonatomic, readonly, copy) NSData *millimetersLittleEndian;
@property (nonatomic, readonly, assign) NSUInteger width;
@property (nonatomic, readonly, assign) NSUInteger height;
@property (nonatomic, readonly, assign) uint64_t sequence;
@property (nonatomic, readonly, assign) uint64_t timestampNanoseconds;

- (instancetype)initWithMillimetersLittleEndian:(NSData *)millimetersLittleEndian
                                          width:(NSUInteger)width
                                         height:(NSUInteger)height
                                       sequence:(uint64_t)sequence
                           timestampNanoseconds:(uint64_t)timestampNanoseconds NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@end


@class ROBSerialBox;
@class ROBControlPairedDevice;
@class ROBFollowPersonCoordinator;
@class ROBPersonTrackingObservation;

@interface ROBMainViewController : NSViewController <ROBSpeechDelegate>
{
    
}
@property (readwrite, assign) IBOutlet NSTextView *speechTextView;
@property (readwrite, assign) IBOutlet NSTextView *speechTranscriptTextView;
@property (readwrite, retain) ROBSerialBox *serialBox;

- (void)updateBaseIRFrontLeft:(NSInteger)frontLeft
                   frontRight:(NSInteger)frontRight
                         left:(NSInteger)left
                        right:(NSInteger)right
                     backLeft:(NSInteger)backLeft
                    backRight:(NSInteger)backRight
                     received:(NSTimeInterval)receivedAtUptime;
- (void)updateBaseLegacyIRWarningFront:(BOOL)front
                                  back:(BOOL)back
                              received:(NSTimeInterval)receivedAtUptime;
@property (readwrite, retain) ROBSpeechBox *speechBox;
/// Immutable latest depth snapshot aligned to RGB. UInt16 little-endian
/// millimeters; zero is invalid. Nil whenever RGB-D is not live.
@property (atomic, readonly, strong) ROBAlignedDepthFrame *latestAlignedDepthFrame;
/// Low-latency, visually authorized person-follow coordinator. Camera capture
/// feeds it the RGB-D pair directly; actuator writes still route through this
/// view controller and ROBSerialBox's safety gateways.
@property (nonatomic, readonly, strong) ROBFollowPersonCoordinator *followPersonCoordinator;

- (IBAction)showControls:(id)sender;
- (IBAction)showTorsoServoControls:(id)sender;
- (IBAction)showSerialDebug:(id)sender;
- (IBAction)showMainNavigation:(id)sender;
- (IBAction)showGeminiDiagnostics:(id)sender;
- (IBAction)showSettings:(id)sender;
- (nullable NSViewController *)geminiProviderSettingsViewController;
- (IBAction)showCameraCapture:(id)sender;
- (IBAction)showMainCameraDiagnostics:(id)sender;
- (IBAction)showCameraDiagnostics:(id)sender;
- (IBAction)showInsta360Diagnostics:(id)sender;
- (IBAction)showSystemStatus:(id)sender;
- (IBAction)showControlLatency:(id _Nullable)sender;
- (IBAction)showStageShow:(id)sender;
- (IBAction)showBaseSerialConsole:(id)sender;

- (IBAction)showControlPairingCode:(id)sender;
- (void)pairOperatorControlDevice:(id)sender;
- (void)pairLidarControlDevice:(id)sender;
- (BOOL)revokePairedControlDevice:(ROBControlPairedDevice *)device
                            error:(NSError **)error;

//Speech
- (void) makeTextViewFirstResponder:(NSTextView *)textView;
- (void) clearInputTextMessage;
- (void) inputText:(NSString *)textInput;
/// Local/operator Stop revokes queued work and requests holds; never lowers.
- (void)performOperatorPriorityStopWithReason:(NSString *)reason;
- (void) didRespond: (NSString *) responseText;
//Tracking
- (void) didSeeNewPeople:(NSArray<VNFaceObservation*>*)observations;
- (void)updateCopilotCameraPerson:(nullable ROBPersonTrackingObservation *)person;
- (void)didTrackHumanPoses:(NSArray<ROBPersonTrackingObservation *> *)observations;
- (void) didCaptureCameraSampleBuffer:(CMSampleBufferRef)sampleBuffer;
- (void)didCaptureAlignedDepthData:(NSData *)depthData
                             width:(NSUInteger)width
                            height:(NSUInteger)height
                          sequence:(uint64_t)sequence
              timestampNanoseconds:(uint64_t)timestampNanoseconds;
- (void)clearAlignedDepthFrame;

- (void) shutdownAudioInput;
- (void) didFinishProcessingSpeech;
- (void) willStartProcessingSpeech;
- (void) didOutputSerialResponse_Base:(NSString *)response;
- (void) resetSpeechResponseAttentionTimer;
- (void) setHeadTracking:(BOOL)headTrackingEnabled;

- (void) startListeningAgain;
- (void) beginToIgnore;

@end
