#!/usr/bin/env python3
"""Run actual local speech policies/dispatch with stub audio and actuator seams."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
speech = (ROOT / "Cerebro/ROBSpeechBox.m").read_text()
main = (ROOT / "Cerebro/ROBMainViewController.mm").read_text()


def declaration(source, marker):
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    cursor = opening + 1
    while depth:
        depth += (source[cursor] == "{") - (source[cursor] == "}")
        cursor += 1
    return source[start:cursor]


matcher = "\n".join(declaration(speech, token) for token in (
    "NSUInteger ROBLocalWakePrefixLength(", "static NSString *ROBLocalPowerPhrase(", "NSString *ROBLocalPowerCommand(", "static BOOL ROBLocalSleepContinuation(", "BOOL ROBLocalConversationEndPhrase(", "BOOL ROBLocalSpeechContainsPriorityStop("))
speech_methods = "\n".join(declaration(speech, marker) for marker in [
    "- (BOOL)consumeLocalPowerCommand:(NSString *)command\n{",
    "- (BOOL)consumeLocalPriorityStop:(NSString *)transcription generation:(NSUInteger)generation\n{",
    "- (void)processLocalRecognitionTranscript:(NSString *)transcription isFinal:(BOOL)isFinal generation:(NSUInteger)generation\n{",
    "- (void)endLocalRecognitionInput\n{",
    "- (void)processCapturedMicrophoneBuffer:(AVAudioPCMBuffer *)buffer\n{",
])
stop_method = declaration(main, "- (void)didRecognizeLocalPriorityStop:(NSString *)transcript\n{")
operator_stop_method = "\n".join(declaration(main, marker) for marker in (
    "- (void)performOperatorPriorityStopWithReason:(NSString *)reason acknowledge:(BOOL)acknowledge\n{",
    "- (void)performOperatorPriorityStopWithReason:(NSString *)reason\n{"))
controller_stop_method = declaration(main, "- (void)controllerOperatorPriorityStopRequested:(NSNotification *)notification\n{")
accept_method = declaration(main, "- (BOOL)acceptLocalMicrophoneAuthorization:(NSString *)transcript\n{")
finalize_method = declaration(main, "- (BOOL)shouldFinalizeLocalMicrophoneAuthorization:(NSString *)transcript\n{")
observer_selector = main.index("selector:@selector(controllerOperatorPriorityStopRequested:)", main.index("- (void)viewDidLoad"))
observer_start = main.rindex("    [[NSNotificationCenter defaultCenter] addObserver:self", 0, observer_selector)
observer_registration = main[observer_start:main.index("];", observer_selector) + 2]
priority_method = declaration(main, "- (void)applyPrioritySoftwareStopWithReason:(NSString *)reason\n{")
input_method = declaration(main, "- (void) inputText:(NSString *)textInput\n{")
# Execute the original entry prefix, before its unrelated conversation/UI code.
input_prefix = input_method[:input_method.index("    // Only suppress duplicate local transcript turns")]
input_prefix += "    self.ordinaryInputs += 1;\n}"

fixture = r'''
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
__MATCHER__
@interface FixtureFormat:NSObject @property double sampleRate; @end
@implementation FixtureFormat @end
@interface AVAudioPCMBuffer:NSObject @property FixtureFormat *format; @property NSUInteger frameLength; @end
@implementation AVAudioPCMBuffer @end
@class ROBSpeechBox;
@protocol ROBSpeechDelegate <NSObject>
- (void)inputText:(NSString *)text;
@optional
- (void)didRecognizeLocalMicrophoneText:(NSString *)text;
- (BOOL)consumeFreshPowerWakeFromSpeechBox:(ROBSpeechBox *)source;
- (void)speechBox:(ROBSpeechBox *)source didRecognizeLocalPowerCommand:(NSString *)command;
- (void)didRecognizeLocalConversationEnd;
- (void)didRecognizeLocalPriorityStop:(NSString *)text;
- (BOOL)acceptLocalMicrophoneAuthorization:(NSString *)text;
- (BOOL)shouldFinalizeLocalMicrophoneAuthorization:(NSString *)text;
- (void)didCaptureAudioBuffer:(AVAudioPCMBuffer *)buffer;
@end
@interface Request:NSObject
@property NSUInteger appended,ended;
- (void)appendAudioPCMBuffer:(AVAudioPCMBuffer *)buffer;
- (void)endAudio;
@end
@implementation Request
- (void)appendAudioPCMBuffer:(AVAudioPCMBuffer *)buffer{self.appended+=1;}
- (void)endAudio{self.ended+=1;}
@end
@interface ROBSpeechBox:NSObject
@property NSString *pendingLocalPowerCommand;
@property BOOL deliveringLocalPowerWake;
@property NSTimeInterval lastInputSignalUptime;
- (BOOL)consumeLocalPowerCommand:(NSString *)command;
- (BOOL)sayCopilotReadback:(NSString *)text completion:(void (^)(BOOL))done;
@property id<ROBSpeechDelegate> delegate;
@property BOOL isSpeaking,isShuttingDown,hologramRecordingOwnsMicrophone,localPriorityStopConsumed,recognitionContainsSpeechOutput,assistantStatusInputSuppressed,copilotSpeechStopOnly,nativeCameraFilmingCue;
@property NSUInteger recognitionGeneration,localPriorityStopRecognitionGeneration,acknowledgements,speechCancellations,deliveredLocalFinalGeneration;
@property Request *speechRequest;
@property (weak) Request *endedLocalRequest, *lastFedLocalRequest;
@property NSTimeInterval localSubmittedSeconds, lastLocalBufferUptime, localInputEndedUptime;
@property NSUInteger captureGeneration;
#define SFSpeechAudioBufferRecognitionRequest Request
@property NSTimer *debounceSpeechInputTimer;
@property NSString *currentTextInput,*lastSpoken;
@property(copy) void (^pendingCompletion)(BOOL);
- (void)processLocalRecognitionTranscript:(NSString *)text isFinal:(BOOL)final generation:(NSUInteger)generation;
- (void)processCapturedMicrophoneBuffer:(AVAudioPCMBuffer *)buffer;
- (void)stopIt:(id)sender;
- (void)sayIt:(NSString *)text;
- (void)sayIt:(NSString *)text completion:(void(^)(BOOL))completion;
- (void)finishAcknowledgement:(BOOL)finished;
@end
@implementation ROBSpeechBox
- (void)finishSettledLocalInputForGeneration:(NSUInteger)generation { [self endLocalRecognitionInput]; }
- (BOOL)sayCopilotReadback:(NSString *)text completion:(void (^)(BOOL))done { return YES; }
__SPEECH_METHODS__
- (void)stopIt:(id)sender{self.speechCancellations+=1;self.isSpeaking=NO;}
- (void)sayIt:(NSString *)text{self.lastSpoken=text;self.acknowledgements+=1;self.isSpeaking=YES;}
- (void)sayIt:(NSString *)text completion:(void(^)(BOOL))completion{[self sayIt:text];self.pendingCompletion=completion;}
- (void)finishAcknowledgement:(BOOL)finished{self.isSpeaking=NO;void(^completion)(BOOL)=self.pendingCompletion;self.pendingCompletion=nil;if(completion){completion(finished);}}
@end
@interface ROBShowMotionCoordinator:NSObject
@property NSUInteger cancellations;
+ (instancetype)shared;
- (void)stop;
@end
@implementation ROBShowMotionCoordinator
+ (instancetype)shared{static id value;return value?: (value=[self new]);}
- (void)stop{self.cancellations+=1;}
@end
@interface ROBArmRoutineCoordinator:NSObject
@property NSUInteger cancellations;
+ (instancetype)shared;
- (void)cancelWithReason:(NSString *)reason;
@end
@implementation ROBArmRoutineCoordinator
+ (instancetype)shared{static id value;return value?: (value=[self new]);}
- (void)cancelWithReason:(NSString *)reason{self.cancellations+=1;}
@end
@interface ROBAnimationPlayback:ROBArmRoutineCoordinator
- (void)stopWithReason:(NSString *)reason;
@end
@implementation ROBAnimationPlayback
+ (instancetype)shared{static id value;return value?: (value=[self new]);}
- (void)stopWithReason:(NSString *)reason{self.cancellations+=1;}
@end
@interface ROBRecycleMissionCoordinator:ROBAnimationPlayback @end
@implementation ROBRecycleMissionCoordinator
+ (instancetype)shared{static id value;return value?: (value=[self new]);}
@end
@interface ROBControllerArmApproval:NSObject
@property NSUInteger approvals,restartCalls;
@property BOOL standingLocalCanCampaignActive,restartAllowed;
@property NSInteger spokenCanCampaignRestartTargetCanCount;
@property NSString *spokenCanCampaignRestartStatus;
@property NSDictionary *standingLocalCanCampaignState;
+ (instancetype)shared;
- (BOOL)isSpokenCanCampaignRestartCandidate:(NSString *)text;
- (BOOL)receiveSpokenCanCampaignRestart:(NSString *)text targetCanCount:(NSInteger)count;
- (BOOL)receiveSpokenAuthorization:(NSString *)text;
- (BOOL)isSpokenAuthorizationCandidate:(NSString *)text;
@end
@implementation ROBControllerArmApproval
+ (instancetype)shared{static id value;return value?: (value=[self new]);}
- (BOOL)isSpokenCanCampaignRestartCandidate:(NSString *)text{return [text isEqual:@"proceed with protections"];}
- (BOOL)receiveSpokenCanCampaignRestart:(NSString *)text targetCanCount:(NSInteger)count{
 self.restartCalls+=1;
 if(!self.restartAllowed||count<1||count>8){self.spokenCanCampaignRestartStatus=@"No stopped can task is available.";return NO;}
 self.restartAllowed=NO;self.standingLocalCanCampaignActive=YES;
 self.standingLocalCanCampaignState=@{@"campaignID":NSUUID.UUID.UUIDString,@"targetCanCount":@(count)};
 self.spokenCanCampaignRestartStatus=@"New protected campaign accepted.";return YES;
}
- (BOOL)receiveSpokenAuthorization:(NSString *)text{self.approvals+=1;return YES;}
- (BOOL)isSpokenAuthorizationCandidate:(NSString *)text{return [text isEqual:@"yes proceed"];}
@end
@interface ROBTestingSandboxWindowController:NSObject
@property NSUInteger runs;
@property NSInteger lastCount;
@property NSString *resumeStatus;
+ (instancetype)shared;
- (void)showStandingCanCampaignResumeStatus:(NSString *)detail;
- (void)resumeAuthorizedStandingCanCampaignWithTargetCanCount:(NSInteger)count;
@end
@implementation ROBTestingSandboxWindowController
+ (instancetype)shared{static id value;return value?: (value=[self new]);}
- (void)showStandingCanCampaignResumeStatus:(NSString *)detail{self.resumeStatus=detail;}
- (void)resumeAuthorizedStandingCanCampaignWithTargetCanCount:(NSInteger)count{self.lastCount=count;self.runs+=1;}
@end
@interface ROBTorsoControlCenter:NSObject
@property NSUInteger cancellations;
+ (instancetype)shared;
- (void)cancelReviewedTurn;
@end
@implementation ROBTorsoControlCenter
+ (instancetype)shared{static id value;return value?: (value=[self new]);}
- (void)cancelReviewedTurn{self.cancellations++;}
@end
@interface ROBAmberGestureExecutor:NSObject
@property NSUInteger cancellations,globalHolds;
+ (instancetype)shared;
- (NSDictionary *)cancelCurrentGestureWithReason:(NSString *)reason;
- (NSDictionary *)requestPriorityHold;
@end
@implementation ROBAmberGestureExecutor
+ (instancetype)shared{static id value;return value?: (value=[self new]);}
- (NSDictionary *)cancelCurrentGestureWithReason:(NSString *)reason{self.cancellations+=1;return @{};}
- (NSDictionary *)requestPriorityHold{self.globalHolds+=1;return @{@"hold_command_ids":@{@"left":@1,@"right":@2}};}
@end
@interface ROBFaceRecognitionService:NSObject
+ (instancetype)shared;
- (BOOL)noteConversationTranscript:(NSString *)text;
@end
@implementation ROBFaceRecognitionService
+ (instancetype)shared{static id value;return value?: (value=[self new]);}
- (BOOL)noteConversationTranscript:(NSString *)text{return NO;}
@end
@interface ROBCreditAutonomy:NSObject
@property BOOL active,queuedForLaunch;
+ (instancetype)shared;
- (void)stop:(NSString *)reason;
@end
@implementation ROBCreditAutonomy
+ (instancetype)shared { static id value; return value ?: (value=[self new]); }
- (void)stop:(NSString *)reason { self.active=NO; self.queuedForLaunch=NO; }
@end
@interface AI:NSObject
@property NSUInteger cancellations,copilotCancellations;
- (void)cancelCopilot;
- (void)cancelDualDialogue;
@end
@implementation AI
- (void)cancelCopilot{self.copilotCancellations+=1;}
- (void)cancelDualDialogue{self.cancellations+=1;}
@end
@interface Stage:NSObject
@property BOOL isRunning,active;
@property NSUInteger cancellations;
- (void)cancelWithReason:(NSString *)reason;
- (void)stopWithReason:(NSString *)reason;
@end
@implementation Stage
- (void)cancelWithReason:(NSString *)reason{self.cancellations+=1;self.isRunning=NO;}
- (void)stopWithReason:(NSString *)reason{self.cancellations+=1;self.active=NO;}
@end
@interface Serial:NSObject
@property NSUInteger stops;
- (void)stopBaseMotionAndDropHeartbeat;
- (void)switchToMasterControllerID:(NSString *)identifier;
@end
@implementation Serial
- (void)stopBaseMotionAndDropHeartbeat{self.stops+=1;}
- (void)switchToMasterControllerID:(NSString *)identifier{}
@end
// This fixture exercises Stop while the independent compiled review fixture checks the challenge.
@interface ROBCopilotMotionReview:NSObject
+ (BOOL)isReviewPhrase:(NSString *)text;
+ (BOOL)isCompleteReviewCandidate:(NSString *)text;
+ (BOOL)isCancelPhrase:(NSString *)text;
- (NSString *)decisionFor:(NSString *)text;
@end
@implementation ROBCopilotMotionReview
+ (BOOL)isReviewPhrase:(NSString *)text { return NO; }
+ (BOOL)isCompleteReviewCandidate:(NSString *)text { return NO; }
+ (BOOL)isCancelPhrase:(NSString *)text { return NO; }
- (NSString *)decisionFor:(NSString *)text { return @"closed"; }
@end
@interface ROBCameraPower:NSObject
+ (void)cancelPendingSleep;
@end
@implementation ROBCameraPower
+ (void)cancelPendingSleep {}
@end
@interface VisitorGreeting:NSObject
@property BOOL dismissed;
- (void)dismissVisit;
@end
@implementation VisitorGreeting
- (void)dismissVisit {self.dismissed=YES;}
@end
@interface Main:NSObject<ROBSpeechDelegate>
@property VisitorGreeting *visitorGreeting;
@property NSOperation *spokenInformation;
@property BOOL personHeadTrackingEnabled;
@property NSUInteger powerRequests; @property NSString *lastPower;
@property NSTimeInterval copilotVoiceAttentionUntil;
@property NSUUID *copilotSpokenTurn,*copilotReviewToken,*copilotVoiceInteractionID,*copilotMayStartAttentionAfterReply;
@property NSUInteger conversationEnds,cameraCancellations;
@property ROBCopilotMotionReview *copilotMotionReview;
@property(copy) void (^copilotVoiceDecision)(NSString *);
@property AI *robAI;
@property ROBSpeechBox *speechBox;
@property Stage *stageShowCoordinator,*autonomyCoordinator,*followPersonCoordinator;
@property Serial *serialBox;
@property NSInteger currentPersonTrackingID;
@property BOOL followingMode;
@property(nonatomic) NSUInteger approvals,cloudBuffers,ordinaryInputs;
- (void)applyPrioritySoftwareStopWithReason:(NSString *)reason;
- (void)performOperatorPriorityStopWithReason:(NSString *)reason;
- (void)controllerOperatorPriorityStopRequested:(NSNotification *)notification;
- (void)installStopObserver;
@end
@implementation Main
- (void)clearLocalPowerWake {}
- (void)speechBox:(ROBSpeechBox *)source didRecognizeLocalPowerCommand:(NSString *)command {
    if (source != self.speechBox || ![source consumeLocalPowerCommand:command]) return;
    self.powerRequests++; self.lastPower=command;
}
__OPERATOR_STOP_METHOD__
__STOP_METHOD__
__CONTROLLER_STOP_METHOD__
- (void)installStopObserver{__OBSERVER_REGISTRATION__}
__PRIORITY_METHOD__
__INPUT_PREFIX__
- (void)finishCopilotCamera:(NSString *)status detail:(NSString *)detail {self.cameraCancellations++;}
- (void)finishCopilotReview:(NSUUID *)token status:(NSString *)status detail:(NSString *)detail {self.copilotReviewToken=nil;}
- (void)endCopilotRoomAttention:(NSString *)detail {}
- (void)publishControlAuthorityState{}
- (void)didRecognizeLocalConversationEnd {self.conversationEnds++;self.copilotVoiceAttentionUntil=0;}
- (void)readCopilotConversationReply:(NSString *)text interaction:(NSUUID *)interaction {}
- (void)publishCopilotVoiceStatus:(NSString *)status {}
__ACCEPT_METHOD__
__FINALIZE_METHOD__
- (NSUInteger)approvals{return [ROBControllerArmApproval shared].approvals;}
- (void)didCaptureAudioBuffer:(AVAudioPCMBuffer *)buffer{self.cloudBuffers+=1;}
@end
int main(void){@autoreleasepool{
 NSUInteger checks=0;
 #define CHECK(c,message) do{NSCAssert((c),message);checks++;}while(0)
 CHECK(ROBLocalWakePrefixLength(@"Hey Rob, hey Rob.") == @"Hey Rob, hey Rob.".length,@"Repeated clean wake");
 CHECK(ROBLocalWakePrefixLength(@"Hey, Rob! What is the status?") == @"Hey, Rob! ".length,@"Punctuated direct wake");
 CHECK(ROBLocalWakePrefixLength(@"I heard Rob earlier") == NSNotFound && ROBLocalWakePrefixLength(@"Hey Robin") == NSNotFound,@"Do not wake on a mention or a longer name");
 CHECK(ROBLocalConversationEndPhrase(@"R.O.B., end this conversation!") && !ROBLocalConversationEndPhrase(@"Do not end conversation") && !ROBLocalConversationEndPhrase(@"Stop listening and move"),@"End conversation must be explicit and exact");
 for (NSString *directive in @[@"No go to sleep", @"Please go to sleep.",
         @"Hey Rob, would you please go to sleep?", @"Go to sleep now, please!"]) {
     CHECK(ROBLocalConversationEndPhrase(directive),@"Explicit sleep request missing");
 }
 for (NSString *mention in @[@"I should go to sleep", @"No one said go to sleep", @"Rob, don't go to sleep",
         @"Rob, say go to sleep", @"I heard Rob go to sleep", @"Go to sleep and tell me a story",
         @"Rob, “go to sleep”", @"'Go to sleep'", @"The words go to sleep", @"Did you go to sleep?"]) {
     CHECK(!ROBLocalConversationEndPhrase(mention),@"Conversational or quoted reference closed the microphone");
 }
 CHECK(!ROBLocalConversationEndPhrase(nil),@"Missing input closed the conversation");
 CHECK(ROBLocalSpeechContainsPriorityStop(@"ROB, STOP!"),@"Token Stop missing");
 CHECK(ROBLocalSpeechContainsPriorityStop(@"wait"),@"Wait token missing");
 CHECK(ROBLocalSpeechContainsPriorityStop(@"don't move"),@"Contraction missing");
 CHECK(ROBLocalSpeechContainsPriorityStop(@"Don’t move"),@"Curly contraction missing");
 CHECK(ROBLocalSpeechContainsPriorityStop(@"yes proceed but do not move"),@"Negative clause missing");
 CHECK(!ROBLocalSpeechContainsPriorityStop(@"desktop unstoppable waiting"),@"Substring false Stop");
 CHECK(!ROBLocalSpeechContainsPriorityStop(nil),@"Nil transcript interrupted");
 Main *owner=[Main new];owner.robAI=[AI new];owner.stageShowCoordinator=[Stage new];owner.stageShowCoordinator.isRunning=YES;
 owner.visitorGreeting=[VisitorGreeting new];owner.personHeadTrackingEnabled=YES;
 owner.autonomyCoordinator=[Stage new];owner.autonomyCoordinator.active=YES;
 owner.followPersonCoordinator=[Stage new];owner.followPersonCoordinator.active=YES;owner.serialBox=[Serial new];
 ROBSpeechBox *box=[ROBSpeechBox new];box.delegate=owner;owner.speechBox=box;
 box.speechRequest=[Request new];box.recognitionGeneration=10;
 box.recognitionGeneration=9; owner.copilotVoiceAttentionUntil=DBL_MAX;
 [box processLocalRecognitionTranscript:@"Hey Rob, stop listening" isFinal:NO generation:9];
 CHECK(owner.conversationEnds==1 && !owner.copilotVoiceAttentionUntil && [ROBAmberGestureExecutor shared].globalHolds==0,@"Complete privacy request should close conversation without motion or hold");
 for (NSString *bad in @[@"Rob, cameras off?", @"Rob, please go to sleep", @"Rob, turn the cameras off",
     @"‘Rob, cameras off’", @"Rob ‘go to sleep’", @"Say Rob cameras on", @"Rob cameras on and then come here",
     @"cameras off", @"go to sleep", @"Robby cameras off", @"Robot, go to sleep", @"Rob go to sleep now",
     @"I heard Rob go to sleep", @"Rob, don't go to sleep", @"Rob Rob cameras off", @"Hey Rob goto sleep?", @"Rob go to sleep,",@"Hey Rob, do not goto sleep"]) {
     CHECK(!ROBLocalPowerCommand(bad),@"Quotation, question, variant, narration or unaddressed text acquired power");
 }
 for (NSArray *parts in @[@[@"Rob, cameras off.",@"cameras_off"],@[@"HEY ROB CAMERAS ON!",@"cameras_on"],@[@"Rob, go to sleep",@"sleep"],
       @[@"Hey Rob, go to sleep!",@"sleep"], @[@"Hey Rob goto sleep",@"sleep"], @[@"Hey, Rob. Go to sleep.",@"sleep"], @[@"Rob! Goto sleep!",@"sleep"]]) {
     NSUInteger n=owner.powerRequests; NSUInteger g=++box.recognitionGeneration;
     box.speechRequest=[Request new]; owner.copilotVoiceAttentionUntil=DBL_MAX;
     [box processLocalRecognitionTranscript:parts[0] isFinal:NO generation:g];
     CHECK(owner.powerRequests==n && owner.conversationEnds==1,@"Partial gained power or closed conversation");
     [box processLocalRecognitionTranscript:parts[0] isFinal:YES generation:g-1];
     CHECK(owner.powerRequests==n,@"Old generation gained power");
     [box processLocalRecognitionTranscript:parts[0] isFinal:YES generation:g];
     [box processLocalRecognitionTranscript:parts[0] isFinal:YES generation:g];
     [owner speechBox:box didRecognizeLocalPowerCommand:parts[1]];
     CHECK(owner.powerRequests==n+1 && [owner.lastPower isEqual:parts[1]] && !box.pendingLocalPowerCommand &&
           !owner.ordinaryInputs && !owner.approvals,@"Clean final did not route once locally");
 }
 box.speechRequest=[Request new];box.recognitionGeneration=92;owner.copilotVoiceAttentionUntil=DBL_MAX;
 [box processLocalRecognitionTranscript:@"No go to sleep" isFinal:YES generation:92];
 CHECK(owner.conversationEnds==2 && !owner.copilotVoiceAttentionUntil && owner.powerRequests==7,@"Name-free sleep remains dialogue only");
 box.speechRequest=[Request new];box.recognitionGeneration=93;owner.copilotVoiceAttentionUntil=DBL_MAX;
 box.isSpeaking=YES;box.copilotSpeechStopOnly=YES;box.assistantStatusInputSuppressed=YES;box.recognitionContainsSpeechOutput=YES;
 [box processLocalRecognitionTranscript:@"Rob go to sleep" isFinal:YES generation:93];
 box.nativeCameraFilmingCue=YES;
 [box processLocalRecognitionTranscript:@"Rob cameras on" isFinal:YES generation:93];
 CHECK(owner.powerRequests==7 && owner.conversationEnds==2,@"Robot TTS or native cue echo entered a power lane");
 [box processLocalRecognitionTranscript:@"Go to sleep" isFinal:YES generation:93];
 CHECK(owner.conversationEnds==3 && !owner.copilotVoiceAttentionUntil && !owner.approvals && !owner.ordinaryInputs,@"Privacy-only close during camera cue did not remain local");
 box.isSpeaking=NO;box.copilotSpeechStopOnly=NO;box.assistantStatusInputSuppressed=NO;box.recognitionContainsSpeechOutput=NO;box.nativeCameraFilmingCue=NO;
 box.speechRequest=[Request new];box.recognitionGeneration=10;owner.copilotVoiceAttentionUntil=DBL_MAX;
 AVAudioPCMBuffer *mic=[AVAudioPCMBuffer new];
 box.isSpeaking=YES;[box processCapturedMicrophoneBuffer:mic];
 CHECK(box.speechRequest.appended==1 && owner.cloudBuffers==0,@"TTS must allow local Stop audio but mute cloud audio");
 [box processLocalRecognitionTranscript:@"yes proceed" isFinal:YES generation:10];
 CHECK(owner.approvals==0,@"TTS yielded positive approval");
 box.isSpeaking=NO;
 [box processLocalRecognitionTranscript:@"yes proceed" isFinal:YES generation:10];
 CHECK(owner.approvals==0,@"Delayed final of robot speech became positive authority after TTS");
 box.isSpeaking=YES;
 [box processLocalRecognitionTranscript:@"Stop" isFinal:NO generation:10];
 CHECK(owner.robAI.copilotCancellations==1 && owner.robAI.cancellations==1 && [ROBArmRoutineCoordinator shared].cancellations==1,@"Partial Stop did not immediately cancel local routines");
 CHECK([ROBAmberGestureExecutor shared].globalHolds==1 && [ROBAmberGestureExecutor shared].cancellations==1,@"Partial Stop did not invoke native global hold/cancel dispatch");
 CHECK(owner.visitorGreeting.dismissed && !owner.personHeadTrackingEnabled,@"Partial Stop did not suppress the visitor greeting and neck tracking");
 CHECK([ROBTorsoControlCenter shared].cancellations==1,@"Priority Stop missed the native reviewed torso runner");
 CHECK(owner.stageShowCoordinator.cancellations==1 && owner.serialBox.stops==1,@"Stage Stop skipped native global cancellation");
 CHECK(box.debounceSpeechInputTimer==nil && owner.approvals==0 && owner.ordinaryInputs==0,@"Stop entered approval/LLM/debounce route");
 CHECK(!owner.copilotVoiceAttentionUntil && owner.cameraCancellations==1,@"Partial Stop must close the conversation and cancel camera work");
 CHECK(box.speechRequest.ended==1 && box.acknowledgements==1,@"Stop did not endpoint the consumed utterance");
 CHECK(!ROBLocalSpeechContainsPriorityStop(box.lastSpoken),@"Acknowledgement can trigger an endless Stop loop");
 [box processLocalRecognitionTranscript:@"Stop stop" isFinal:YES generation:10];
 [box processLocalRecognitionTranscript:@"yes proceed" isFinal:YES generation:10];
 CHECK([ROBAmberGestureExecutor shared].globalHolds==1 && box.acknowledgements==1 && owner.approvals==0,@"Consumed utterance replayed Stop or later granted approval");
 [box processLocalRecognitionTranscript:@"Stop" isFinal:NO generation:9];
 CHECK([ROBAmberGestureExecutor shared].globalHolds==1,@"Old recognizer callback interrupted current session");
 box.speechRequest=[Request new];box.recognitionGeneration=11;box.isSpeaking=NO;box.currentTextInput=@"";box.recognitionContainsSpeechOutput=NO;
 [box processLocalRecognitionTranscript:@"yes proceed" isFinal:NO generation:11];
 [box.debounceSpeechInputTimer fire];
 CHECK(owner.approvals==0 && box.speechRequest.ended==1,@"Local endpoint promoted a partial or failed to await the final");
 [box processLocalRecognitionTranscript:@"yes proceed" isFinal:YES generation:11];
 CHECK(owner.approvals==1,@"Final-only positive path changed");
 box.recognitionGeneration=12;box.currentTextInput=@"";box.isSpeaking=NO;
 [box processLocalRecognitionTranscript:@"ordinary words" isFinal:NO generation:12];
 NSTimer *pending=box.debounceSpeechInputTimer;
 [box processLocalRecognitionTranscript:@"Stop" isFinal:NO generation:12];
 [pending fire];
 CHECK(owner.ordinaryInputs==0 && [ROBAmberGestureExecutor shared].globalHolds==2,@"Stop did not invalidate pending conversational turn");
 box.recognitionGeneration=13;box.speechRequest=[Request new];box.currentTextInput=@"";box.isSpeaking=NO;
 [box processLocalRecognitionTranscript:@"ordinary words" isFinal:NO generation:13];
 box.isSpeaking=YES;[box.debounceSpeechInputTimer fire];
 CHECK(owner.ordinaryInputs==0,@"Pending turn forwarded speaker audio during TTS");
 box.isSpeaking=NO;[box processCapturedMicrophoneBuffer:mic];
 CHECK(box.speechRequest.appended==1 && owner.cloudBuffers==1,@"Normal cloud capture did not resume");
 box.isShuttingDown=YES;[box processCapturedMicrophoneBuffer:mic];
 CHECK(box.speechRequest.appended==1,@"Shutdown still accepted microphone buffers");
 [owner inputText:@"Stop and wave your left arm"];
 CHECK(owner.ordinaryInputs==0 && [ROBAmberGestureExecutor shared].globalHolds==3,@"Stop did not preempt addressed arm/conversation routing");
 [owner inputText:@"the desktop is waiting"];
 CHECK(owner.ordinaryInputs==1 && [ROBAmberGestureExecutor shared].globalHolds==3,@"Ordinary words became a Stop");
 [owner installStopObserver];
 [[NSNotificationCenter defaultCenter] postNotificationName:@"ROBControllerOperatorPriorityStop" object:[NSObject new]];
 CHECK([ROBAmberGestureExecutor shared].globalHolds==3,@"Unrelated notification source entered controller Stop");
 [owner controllerOperatorPriorityStopRequested:[NSNotification notificationWithName:@"ROBControllerOperatorPriorityStop" object:[NSObject new]]];
 CHECK([ROBAmberGestureExecutor shared].globalHolds==3,@"Direct untrusted notification entered controller Stop");
 [[NSNotificationCenter defaultCenter] postNotificationName:@"ROBControllerOperatorPriorityStop" object:[ROBControllerArmApproval shared]
     userInfo:@{@"reason":@"Authenticated controller Stop"}];
 CHECK([ROBAmberGestureExecutor shared].globalHolds==4 && [ROBArmRoutineCoordinator shared].cancellations==4,
     @"Authenticated broker Stop did not synchronously reach native cancel/both-arm hold lane");
 CHECK(owner.approvals==1 && owner.ordinaryInputs==1,@"Controller Stop became a voice approval or conversation");
 [[NSNotificationCenter defaultCenter] removeObserver:owner];
 ROBControllerArmApproval *approval=[ROBControllerArmApproval shared];
 ROBTestingSandboxWindowController *sandbox=[ROBTestingSandboxWindowController shared];
 approval.restartAllowed=YES;approval.spokenCanCampaignRestartTargetCanCount=5;
 box.isShuttingDown=NO;box.isSpeaking=NO;box.recognitionContainsSpeechOutput=NO;box.recognitionGeneration=20;box.currentTextInput=@"";
 [box processLocalRecognitionTranscript:@"proceed with protections" isFinal:NO generation:20];
 CHECK(approval.restartCalls==0 && sandbox.runs==0,@"Partial restart phrase granted or ran a campaign");
 NSUInteger ended=box.speechRequest.ended;[box.debounceSpeechInputTimer fire];
 CHECK(box.speechRequest.ended==ended+1 && approval.restartCalls==0,@"Candidate endpoint did not remain non-authorizing");
 [box processLocalRecognitionTranscript:@"proceed with protections" isFinal:YES generation:20];
 CHECK(approval.restartCalls==1 && approval.standingLocalCanCampaignActive && sandbox.runs==0,@"Final clean microphone did not persist before any fresh run");
 CHECK([box.lastSpoken isEqual:@"Approval received. Rechecking the scene."],@"Accepted phrase lacked immediate exact acknowledgement");
 [box finishAcknowledgement:YES];
 CHECK(sandbox.runs==1 && sandbox.lastCount==5,@"Acknowledged campaign did not route fresh explicit-count run");
 box.recognitionGeneration=21;box.currentTextInput=@"";box.isSpeaking=NO;approval.restartAllowed=YES;approval.spokenCanCampaignRestartTargetCanCount=3;
 [box processLocalRecognitionTranscript:@"proceed with protections" isFinal:YES generation:21];
 approval.standingLocalCanCampaignActive=NO;[box finishAcknowledgement:YES];
 CHECK(sandbox.runs==1,@"Stop during acknowledgement allowed a queued run");
 box.recognitionGeneration=22;box.currentTextInput=@"";box.isSpeaking=NO;approval.restartAllowed=YES;
 [box processLocalRecognitionTranscript:@"proceed with protections" isFinal:YES generation:22];
 [box finishAcknowledgement:NO];
 CHECK(sandbox.runs==1,@"Cancelled acknowledgement allowed a queued run");
 box.recognitionGeneration=23;box.currentTextInput=@"";box.isSpeaking=NO;approval.restartAllowed=YES;
 [box processLocalRecognitionTranscript:@"proceed with protections" isFinal:YES generation:23];
 approval.standingLocalCanCampaignState=@{@"campaignID":@"different"};[box finishAcknowledgement:YES];
 CHECK(sandbox.runs==1,@"Replaced campaign allowed an old queued run");
 box.recognitionGeneration=24;box.currentTextInput=@"";box.isSpeaking=NO;approval.restartAllowed=YES;
 [box processLocalRecognitionTranscript:@"proceed with protections" isFinal:YES generation:24];
 [box finishAcknowledgement:YES];
 CHECK(sandbox.runs==2 && sandbox.lastCount==3,@"Resume reset remaining count to the previous original target");
 NSUInteger restartCalls=approval.restartCalls;box.recognitionGeneration=25;box.currentTextInput=@"";box.isSpeaking=YES;
 [box processLocalRecognitionTranscript:@"proceed with protections" isFinal:YES generation:25];
 CHECK(approval.restartCalls==restartCalls,@"TTS final granted a campaign restart");
 box.isSpeaking=NO;box.recognitionContainsSpeechOutput=YES;
 [box processLocalRecognitionTranscript:@"proceed with protections" isFinal:YES generation:25];
 CHECK(approval.restartCalls==restartCalls,@"Contaminated TTS final granted after speaker stopped");
 [owner inputText:@"proceed with protections"];
 CHECK(approval.restartCalls==restartCalls && owner.ordinaryInputs==2,@"Typed/model text entered microphone-only restart authority");
 box.recognitionGeneration=26;box.currentTextInput=@"";box.recognitionContainsSpeechOutput=NO;approval.restartAllowed=NO;
 [box processLocalRecognitionTranscript:@"proceed with protections" isFinal:YES generation:26];
 CHECK(approval.restartCalls==restartCalls+1 && sandbox.runs==2 && [box.lastSpoken isEqual:@"No stopped can task is available."],@"Unknown stopped intent was silently forwarded or started");
 NSLog(@"Speech priority Stop: %lu runtime checks PASS; actual policies/dispatch, stub microphone and actuator seams, no hardware",(unsigned long)checks);
 return 0;
}}
'''
for marker, value in {"__MATCHER__": matcher, "__SPEECH_METHODS__": speech_methods,
                      "__OPERATOR_STOP_METHOD__": operator_stop_method,
                      "__CONTROLLER_STOP_METHOD__": controller_stop_method,
                      "__ACCEPT_METHOD__": accept_method,
                      "__FINALIZE_METHOD__": finalize_method,
                      "__OBSERVER_REGISTRATION__": observer_registration,
                      "__STOP_METHOD__": stop_method, "__PRIORITY_METHOD__": priority_method,
                      "__INPUT_PREFIX__": input_prefix}.items():
    fixture = fixture.replace(marker, value)

with tempfile.TemporaryDirectory(prefix="rob-speech-stop-", dir="/private/tmp") as directory:
    path = Path(directory)
    (path / "fixture.mm").write_text(fixture)
    subprocess.run(["xcrun", "clang++", "-fobjc-arc", "-fblocks", "-framework", "Foundation",
                    str(path / "fixture.mm"), "-o", str(path / "fixture")], check=True)
    subprocess.run([str(path / "fixture")], check=True)
