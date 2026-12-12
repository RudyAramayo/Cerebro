#!/usr/bin/env python3
"""Exercise the shipping microphone watchdog on a synthetic clock with no audio device."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def method(source, signature):
    start = source.index(signature + "\n{")
    end = source.index("{", start) + 1
    depth = 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


speech = (ROOT / "Cerebro/ROBSpeechBox.m").read_text()
controller = (ROOT / "Cerebro/ROBMainViewController.mm").read_text()
tap = method(speech, "- (void)startAudioCapture")
assert "generation != self.captureGeneration || buffer.frameLength == 0" in tap
feed = method(speech, "- (void)processCapturedMicrophoneBuffer:(AVAudioPCMBuffer *)buffer")
assert "generation == self.captureGeneration && request == self.speechRequest" in feed
assert "self.captureGeneration++" in method(speech, "- (void)teardownAudioCapture")
assert "self.recognitionGeneration += 1" in method(speech, "- (void)teardownSpeechRecognition")
assert "self.inputHealthTimer invalidate" in method(speech, "- (void)endRecognizer")

fixture = r'''
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>

__METER__
#import <Speech/SFSpeechRecognizer.h>
#import <Speech/SFSpeechRecognitionTask.h>
typedef void (^VoicePermissionReply)(SFSpeechRecognizerAuthorizationStatus);
static VoicePermissionReply pendingPermission;
static NSUInteger permissionCalls;
static SFSpeechRecognizerAuthorizationStatus authorization = SFSpeechRecognizerAuthorizationStatusAuthorized;
@interface FixtureSpeechProvider:NSObject
+ (SFSpeechRecognizerAuthorizationStatus)authorizationStatus;
+ (void)requestAuthorization:(VoicePermissionReply)reply;
@end
@implementation FixtureSpeechProvider
+ (SFSpeechRecognizerAuthorizationStatus)authorizationStatus { return authorization; }
+ (void)requestAuthorization:(VoicePermissionReply)reply {
    permissionCalls++;
    pendingPermission=[reply copy];
}
@end
@interface FakeEngine:NSObject
@property BOOL isRunning;
@end
@implementation FakeEngine @end
@interface Sink:NSObject
@property NSUInteger interruptions;
- (void)localMicrophoneInputWasInterrupted;
@end
@implementation Sink
- (void)localMicrophoneInputWasInterrupted { self.interruptions++; }
@end
@interface FixtureRequest:NSObject
@property NSUInteger ends;
@property BOOL requiresOnDeviceRecognition;
- (void)endAudio;
@end
@implementation FixtureRequest
- (void)endAudio { self.ends++; }
@end
@interface FixtureRecognizer:NSObject
@property BOOL isAvailable, supportsOnDeviceRecognition;
@property NSInteger state;
@end
@implementation FixtureRecognizer @end
@interface Box:NSObject
@property BOOL isShuttingDown, hologramRecordingOwnsMicrophone, localRecognitionUnavailable;
@property BOOL recognizerStartInProgress, recognizerRestartScheduled, assistantStatusInputSuppressed, copilotSpeechStopOnly;
@property BOOL microphoneTapInstalled, currentRequestFed;
@property BOOL isSpeaking, recognitionContainsSpeechOutput;
@property (strong) FixtureRecognizer *speechRecognizer, *task;
@property BOOL speechAuthorizationInFlight, requestedInitialSpeechAuthorization;
@property (copy) VoicePermissionReply voiceSetupCompletion;
@property NSUInteger inputRepairAttempts, speechTears, audioTears, starts;
@property NSTimeInterval lastCaptureBufferUptime, inputUnhealthySince, nextInputRepairUptime;
@property (strong) FixtureRequest *speechRequest;
@property (weak) FixtureRequest *endedLocalRequest, *lastFedLocalRequest;
@property NSTimeInterval lastLocalBufferUptime, localInputEndedUptime, localTaskStartUptime, localDecoderActivityUptime, localDecodedSeconds;
@property NSTimeInterval lastStalledDecoderRepairUptime, localSubmittedSeconds, lastInputSignalUptime, lastInputVariationUptime, decoderSignalWatchUptime;
@property NSUInteger stalledDecoderRepairs;
@property (strong) FakeEngine *audioEngine;
@property (strong) Sink *delegate;
@property (strong) NSTimer *debounceSpeechInputTimer;
@end
@implementation Box
- (instancetype)init {
    if ((self=[super init])) {
        self.audioEngine=[FakeEngine new]; self.audioEngine.isRunning=YES;
        self.microphoneTapInstalled=YES; self.speechRequest=[FixtureRequest new]; self.delegate=[Sink new];
    }
    return self;
}
__RECEIVES_AUDIO__
__VOICE_READY__
__END_INPUT__
- (void)teardownSpeechRecognition { self.speechTears++; self.speechRequest=nil; self.currentRequestFed=NO; }
- (void)teardownAudioCapture { self.audioTears++; self.microphoneTapInstalled=NO; self.lastCaptureBufferUptime=0; }
- (void)startRecognizer { self.starts++; self.speechRequest=[FixtureRequest new]; }
__WATCHDOG__
__SETUP__
@end

@interface FixtureTorso:NSObject
@property BOOL hasReviewedTurn;
+ (instancetype)shared;
@end
@implementation FixtureTorso
+ (instancetype)shared { static FixtureTorso *stub; if (!stub) stub=[FixtureTorso new]; return stub; }
@end
@interface Owner:NSObject
@property BOOL hasSpokenRoam;
@end
@implementation Owner @end
@interface Main:NSObject
@property (strong) id copilotReviewToken,copilotCameraSession,copilotSpokenTurn,copilotVoiceInteractionID;
@property (copy) NSString *voiceStatus;
@property (copy) NSString *localArmRoutineCallID;
@property (strong) Owner *autonomyCoordinator;
@property NSUInteger cancellations,holds,armHolds;
@end
@implementation Main
- (void)finishCopilotReview:(id)token status:(NSString *)status detail:(NSString *)detail {
    if (token == self.copilotReviewToken && [status isEqual:@"cancelled"]) {
        self.cancellations++; self.copilotReviewToken=nil;
    }
}
- (void)closeCopilotVoiceConversationWithAcknowledgement:(BOOL)acknowledge {
    self.copilotSpokenTurn=nil; self.copilotCameraSession=nil; self.copilotVoiceInteractionID=nil;
    if (self.copilotReviewToken) [self finishCopilotReview:self.copilotReviewToken status:@"cancelled" detail:@"Input closed"];
}
- (void)publishCopilotVoiceStatus:(NSString *)status { self.voiceStatus=status; }
- (void)applyPrioritySoftwareStopWithReason:(NSString *)reason { self.holds++; }
- (void)performOperatorPriorityStopWithReason:(NSString *)reason { self.armHolds++; }
__INTERRUPT__
@end

static void check(BOOL result, NSString *failure) {
    if (!result) { NSLog(@"FAIL %@", failure); exit(1); }
}
static void tick(Box *box, int t, BOOL pcm) {
    if (pcm) box.lastCaptureBufferUptime=t;
    if (pcm && box.currentRequestFed) {
        box.lastFedLocalRequest=box.speechRequest;
        box.lastLocalBufferUptime=NSProcessInfo.processInfo.systemUptime;
    }
    [box checkInputHealthAtUptime:t];
}
static void useImplementation(Method fixture, Method production, BOOL substituteFixture) {
    check(fixture && production, @"Missing selector in supplied Cerebro binary");
    if (substituteFixture) method_setImplementation(production, method_getImplementation(fixture));
    else method_setImplementation(fixture, method_getImplementation(production));
}
int main(int argc, char **argv) { @autoreleasepool {
    Box *ready = [Box new];
    ready.task = ready.speechRecognizer = [FixtureRecognizer new];
    ready.speechRecognizer.isAvailable = ready.speechRecognizer.supportsOnDeviceRecognition = YES;
    ready.speechRequest.requiresOnDeviceRecognition = YES;
    ready.lastFedLocalRequest = ready.speechRequest;
    ready.lastLocalBufferUptime = NSProcessInfo.processInfo.systemUptime;
    check([ready isLocalCopilotVoiceReady], @"Clean on-device listener did not report ready");
    for (NSString *gate in @[@"isSpeaking", @"assistantStatusInputSuppressed", @"recognitionContainsSpeechOutput"]) {
        [ready setValue:@YES forKey:gate];
        check(![ready isLocalCopilotVoiceReady] && [ready localSpeechRequestReceivesAudio],
              @"A Stop-only or contaminated recognition session advertised conversational readiness");
        [ready setValue:@NO forKey:gate];
    }
    for (NSNumber *interleaved in @[@NO, @YES]) {
        AVAudioFormat *format = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
            sampleRate:48000 channels:2 interleaved:interleaved.boolValue];
        AVAudioPCMBuffer *pcm = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:128];
        check(isnan(ROBLocalInputRMSDBFS(pcm)), @"No frames must not look like measured silence");
        pcm.frameLength = 128;
        for (int i = 0; i < 128; i++) {
            pcm.floatChannelData[0][i * pcm.stride] = 0;
            pcm.floatChannelData[1][i * pcm.stride] = 0;
        }
        check(ROBLocalInputRMSDBFS(pcm) == -120, @"Silent PCM did not meter at the floor");
        for (int i = 0; i < 128; i++) pcm.floatChannelData[1][i * pcm.stride] = i % 2 ? .01 : -.01;
        check(fabs(ROBLocalInputRMSDBFS(pcm) + 40) < .001, @"Missed signal on second PCM channel");
    }
    if (argc == 2) {
        check(dlopen(argv[1], RTLD_NOW | RTLD_LOCAL) != NULL, @"Unable to load app binary");
        Class speech = NSClassFromString(@"ROBSpeechBox");
        Class main = NSClassFromString(@"ROBMainViewController");
        Class torso = NSClassFromString(@"Cerebro.ROBTorsoControlCenter") ?: NSClassFromString(@"ROBTorsoControlCenter");
        useImplementation(class_getClassMethod([FixtureSpeechProvider class], @selector(authorizationStatus)),
            class_getClassMethod(NSClassFromString(@"SFSpeechRecognizer"), @selector(authorizationStatus)), YES);
        useImplementation(class_getClassMethod([FixtureSpeechProvider class], @selector(requestAuthorization:)),
            class_getClassMethod(NSClassFromString(@"SFSpeechRecognizer"), @selector(requestAuthorization:)), YES);
        useImplementation(class_getInstanceMethod([Box class], @selector(requestLocalVoiceInputAuthorization:)),
            class_getInstanceMethod(speech, @selector(requestLocalVoiceInputAuthorization:)), NO);
        useImplementation(class_getClassMethod([FixtureTorso class], @selector(shared)),
            class_getClassMethod(torso, @selector(shared)), YES);
        // Run the shipping methods on inert receivers.
        useImplementation(class_getInstanceMethod([Box class], @selector(checkInputHealthAtUptime:)),
            class_getInstanceMethod(speech, @selector(checkInputHealthAtUptime:)), NO);
        useImplementation(class_getInstanceMethod([Main class], @selector(localMicrophoneInputWasInterrupted)),
            class_getInstanceMethod(main, @selector(localMicrophoneInputWasInterrupted)), NO);
    }
    Box *setup=[Box new];
    authorization=SFSpeechRecognizerAuthorizationStatusNotDetermined;
    __block NSUInteger replies=0;
    __block SFSpeechRecognizerAuthorizationStatus reported=authorization;
    VoicePermissionReply userSetup = ^(SFSpeechRecognizerAuthorizationStatus result) {
        replies++;
        reported=result;
    };
    [setup requestLocalVoiceInputAuthorization:nil]; // Automatic first request.
    [setup requestLocalVoiceInputAuthorization:userSetup]; // Button while sheet is open.
    check(permissionCalls==1 && !setup.starts && !replies, @"Two requests opened during one system decision");
    for (NSNumber *status in @[@(SFSpeechRecognizerAuthorizationStatusDenied),
                               @(SFSpeechRecognizerAuthorizationStatusRestricted),
                               @(SFSpeechRecognizerAuthorizationStatusAuthorized)]) {
        if (replies) [setup requestLocalVoiceInputAuthorization:userSetup];
        authorization=status.integerValue;
        NSUInteger before=replies;
        check(pendingPermission != nil, @"Explicit check did not reach Speech authorization");
        pendingPermission(authorization);
        pendingPermission=nil;
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        check(replies==before+1 && reported==authorization && !setup.speechAuthorizationInFlight,
              @"The setup control did not receive the system decision");
        check(setup.starts==(authorization==SFSpeechRecognizerAuthorizationStatusAuthorized ? 1 : 0),
              @"Local listening started without authorization or failed to resume");
    }
    check(permissionCalls==3, @"Permission request count is incorrect");
    Box *quiet=[Box new]; quiet.currentRequestFed=YES;
    for (int i=1;i<=90;i++) tick(quiet,i,YES);
    check(quiet.starts==0,@"Silence producing PCM restarted healthy speech");
    Box *blocked=[Box new]; blocked.currentRequestFed=YES; blocked.localTaskStartUptime=1;
    blocked.localSubmittedSeconds=20; blocked.lastInputSignalUptime=20;
    tick(blocked,20,YES);
    check(!blocked.starts,@"A long idle or steady background interrupted a healthy starting task");
    blocked.lastInputVariationUptime=21; tick(blocked,21,YES); tick(blocked,26,YES);
    check(!blocked.starts,@"First speech after a long silence lost its decoding grace period");
    tick(blocked,27,YES);
    check(blocked.starts==1 && blocked.speechTears==1 && blocked.delegate.interruptions==1 &&
          blocked.stalledDecoderRepairs==1 && !blocked.audioTears, @"Unprocessed changing PCM failed to restart only ASR or cancel supervision");
    tick(blocked,28,YES);
    check(blocked.stalledDecoderRepairs==1,@"Decoder repair did not back off");
    Box *progress=[Box new]; progress.currentRequestFed=YES; progress.localTaskStartUptime=1;
    progress.localSubmittedSeconds=30; progress.lastInputVariationUptime=20; tick(progress,20,YES);
    progress.localDecodedSeconds=2; progress.localDecoderActivityUptime=24; tick(progress,27,YES); tick(progress,38,YES);
    check(!progress.starts,@"Recently processed audio or silence falsely restarted listening");
    Box *stall=[Box new]; stall.currentRequestFed=YES; FakeEngine *prior=stall.audioEngine;
    tick(stall,10,YES); tick(stall,12,NO); tick(stall,14,NO);
    check(!stall.starts,@"Transient loss restarted the route");
    tick(stall,15,NO);
    check(stall.audioTears==1 && stall.speechTears==1 && !stall.audioEngine && prior.isRunning &&
          stall.starts==1 && stall.delegate.interruptions==1,@"Stale running capture route was not rebuilt");
    for (int i=16;i<=80;i++) tick(stall,i,NO);
    check(stall.starts==6 && stall.nextInputRepairUptime==106 && stall.inputRepairAttempts==5,
          @"Persistent dead route did not back off to a 30 second retry");
    stall.audioEngine=[FakeEngine new]; stall.audioEngine.isRunning=YES; stall.microphoneTapInstalled=YES;
    stall.currentRequestFed=YES; tick(stall,81,YES);
    check(!stall.inputRepairAttempts && !stall.nextInputRepairUptime && !stall.inputUnhealthySince,
          @"Healthy frame delivery did not reset retry state");
    for (NSNumber *missingRequest in @[@YES,@NO]) {
        Box *feed=[Box new]; FakeEngine *engine=feed.audioEngine;
        if (missingRequest.boolValue) feed.speechRequest=nil;
        for (int i=20;i<24;i++) tick(feed,i,YES);
        check(feed.audioEngine==engine && !feed.audioTears && feed.starts==1 &&
              feed.speechTears==1 && feed.delegate.interruptions==1,@"Healthy PCM with stale or absent ASR did not restart ASR alone");
    }
    Box *ending=[Box new]; ending.currentRequestFed=YES;
    FixtureRequest *old=ending.speechRequest;
    tick(ending,10,YES);
    [ending endLocalRecognitionInput]; [ending endLocalRecognitionInput];
    tick(ending,11,YES); tick(ending,13,YES);
    check(old.ends==1 && ![ending localSpeechRequestReceivesAudio] && !ending.starts,
          @"Gave an ended request another buffer receipt or truncated its finalization window");
    tick(ending,14,YES);
    check(ending.speechRequest!=old && ending.starts==1 && !ending.audioTears &&
          ending.delegate.interruptions==1, @"Missing Apple final stalled on a healthy tap");
    ending.currentRequestFed=YES; tick(ending,15,YES);
    check([ending localSpeechRequestReceivesAudio] && !ending.inputRepairAttempts,
          @"An old endpoint prevented the replacement task from accepting input");
    Box *timely=[Box new]; timely.currentRequestFed=YES; tick(timely,1,YES);
    [timely endLocalRecognitionInput]; tick(timely,2,YES);
    // The recognition callback tears down the completed request and starts its replacement.
    [timely teardownSpeechRecognition]; [timely startRecognizer]; timely.currentRequestFed=YES;
    tick(timely,3,YES); tick(timely,7,YES);
    check(timely.starts==1 && !timely.delegate.interruptions && !timely.inputRepairAttempts,
          @"A normal final and replacement were interrupted by the previous endpoint");
    Box *brief=[Box new]; tick(brief,30,NO); tick(brief,31,NO);
    brief.currentRequestFed=YES; tick(brief,32,YES);
    check(!brief.starts && !brief.inputUnhealthySince,@"Transient interruption restarted a recovered route");
    for (NSString *flag in @[@"isShuttingDown",@"hologramRecordingOwnsMicrophone",@"localRecognitionUnavailable",
                             @"recognizerStartInProgress",@"recognizerRestartScheduled",@"assistantStatusInputSuppressed"]) {
        Box *paused=[Box new]; [paused setValue:@YES forKey:flag]; tick(paused,40,NO); tick(paused,60,NO);
        check(!paused.starts && !paused.inputUnhealthySince,flag);
    }
    authorization=SFSpeechRecognizerAuthorizationStatusDenied; Box *denied=[Box new]; tick(denied,40,NO); tick(denied,80,NO);
    check(!denied.starts,@"Unauthorized input was opened"); authorization=SFSpeechRecognizerAuthorizationStatusAuthorized;
    Box *review=[Box new]; review.assistantStatusInputSuppressed=YES; review.copilotSpeechStopOnly=YES;
    tick(review,50,NO); tick(review,53,NO);
    check(review.starts==1 && review.copilotSpeechStopOnly && review.assistantStatusInputSuppressed,
          @"Repair failed or broadened the priority-Stop lane");
    Main *m=[Main new]; m.autonomyCoordinator=[Owner new]; [m localMicrophoneInputWasInterrupted];
    check(!m.holds && !m.cancellations,@"Idle mic recovery commanded hardware");
    m.copilotVoiceInteractionID=[NSObject new]; [m localMicrophoneInputWasInterrupted];
    check(!m.copilotVoiceInteractionID && [m.voiceStatus isEqualToString:@"Microphone input was interrupted. When it resumes, say “Rob” and your request together."],
          @"A waiting operator received no interruption recovery guidance");
    m.copilotSpokenTurn=[NSObject new]; [m localMicrophoneInputWasInterrupted];
    check(!m.copilotSpokenTurn && !m.holds && !m.armHolds,@"A view-only spoken turn survived the loss of real microphone input");
    m.copilotReviewToken=[NSObject new]; [m localMicrophoneInputWasInterrupted];
    check(m.cancellations==1 && !m.copilotReviewToken && !m.holds,@"A voice challenge survived interruption");
    m.copilotCameraSession=[NSObject new]; [m localMicrophoneInputWasInterrupted]; m.copilotCameraSession=nil;
    m.localArmRoutineCallID=@"astra:fixture"; [m localMicrophoneInputWasInterrupted]; m.localArmRoutineCallID=nil;
    [FixtureTorso shared].hasReviewedTurn=YES; [m localMicrophoneInputWasInterrupted]; [FixtureTorso shared].hasReviewedTurn=NO;
    m.autonomyCoordinator.hasSpokenRoam=YES; [m localMicrophoneInputWasInterrupted];
    check(m.holds==3 && m.armHolds==1,@"A speech-supervised body action survived a confirmed microphone outage");
    puts("PASS synthetic microphone recovery: silent PCM, transient loss, dead running tap, missing final on ended ASR, missing or stale ASR, retry backoff, permission/lifecycle gates, Stop-only lane, cancelled challenge, four supervised body holds. No microphone or hardware was opened.");
} }
'''
fixture = fixture.replace("__METER__", method(speech, "static double ROBLocalInputRMSDBFS(AVAudioPCMBuffer *buffer)"))
fixture = fixture.replace("__VOICE_READY__", method(speech, "- (BOOL)isLocalCopilotVoiceReady")
                          .replace("[SFSpeechRecognizer ", "[FixtureSpeechProvider "))
for token, signature in [("__RECEIVES_AUDIO__", "- (BOOL)localSpeechRequestReceivesAudio"),
                         ("__END_INPUT__", "- (void)endLocalRecognitionInput")]:
    fixture = fixture.replace(token, method(speech, signature).replace("SFSpeechAudioBufferRecognitionRequest", "FixtureRequest"))
fixture = fixture.replace("__WATCHDOG__", method(speech, "- (void)checkInputHealthAtUptime:(NSTimeInterval)now")
                          .replace("[SFSpeechRecognizer ", "[FixtureSpeechProvider "))
fixture = fixture.replace("__SETUP__", method(speech, "- (void)requestLocalVoiceInputAuthorization:(void (^)(SFSpeechRecognizerAuthorizationStatus))completion")
                          .replace("[SFSpeechRecognizer ", "[FixtureSpeechProvider "))
fixture = fixture.replace("__INTERRUPT__", method(controller, "- (void)localMicrophoneInputWasInterrupted")
                          .replace("[ROBTorsoControlCenter ", "[FixtureTorso "))
with tempfile.TemporaryDirectory(prefix="rob-speech-recovery-") as temp:
    path = Path(temp)
    (path / "fixture.m").write_text(fixture)
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-fblocks", "-framework", "Foundation", "-framework", "AVFoundation",
                    str(path / "fixture.m"), "-o", str(path / "fixture")], check=True)
    subprocess.run([str(path / "fixture"), *sys.argv[1:]], check=True)
