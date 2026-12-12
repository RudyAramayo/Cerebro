/// Load the built app in an isolated process. All power, motion, audio and network boundaries are stand-ins.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>

@interface NSObject (PowerFixture)
- (void)speechBox:(id)box didRecognizeLocalPowerCommand:(NSString *)command;
- (void)didRecognizeLocalMicrophoneText:(NSString *)transcript;
- (BOOL)consumeLocalPowerCommand:(NSString *)command;
- (BOOL)awaitingWakeFollowUp;
- (void)copilotWorkspaceWillSleep:(id)notification;
- (void)localMicrophoneInputWasInterrupted;
- (void)reviewCopilotAction:(NSString *)action cue:(NSString *)cue perform:(void (^)(void))perform reply:(void (^)(NSDictionary *))reply;
- (void)processLocalRecognitionTranscript:(NSString *)text isFinal:(BOOL)final generation:(NSUInteger)generation;
- (void)recordBasePowerDemand:(NSString *)packet bytesWritten:(ssize_t)written expected:(NSUInteger)expected;
- (BOOL)baseOutputMayBeMoving;
@end

@interface PowerSpeech : NSObject
@property(copy) NSString *pendingLocalPowerCommand, *said;
@property(copy) void (^finished)(BOOL);
@property BOOL delay, deliveringLocalPowerWake;
@property NSUInteger captureGeneration;
@property BOOL hasPendingLocalMicrophoneText;
@end
@implementation PowerSpeech
- (void)noteQueuedConversationAnswer {}
- (BOOL)isLocalCopilotVoiceReady { return YES; }
- (BOOL)isSpeaking { return NO; }
- (BOOL)sayCopilotReadback:(NSString *)message completion:(void (^)(BOOL))done {
    self.said = message; self.finished = done;
    if (done && !self.delay) done(YES);
    return YES;
}
- (BOOL)consumeLocalPowerCommand:(NSString *)command { abort(); } // replaced with production IMP
@end

@interface PowerAI : NSObject
@property NSUInteger cancellations, questions;
@property(copy) NSDictionary *voiceContext;
@end
@implementation PowerAI
- (void)cancelCopilot { self.cancellations++; }
- (void)sendCopilotText:(NSString *)text includeFrontCamera:(BOOL)camera voiceContext:(NSDictionary *)context completion:(void (^)(NSString *))done {
    self.questions++; self.voiceContext = context; done(@"A simulated spoken answer.");
}
@end

@interface OwnerStandIn : NSObject
@property BOOL standingCanCampaignMayHoldPayload;
@property NSUInteger revoked, cancelled;
@end
@implementation OwnerStandIn
- (BOOL)isRunning { return NO; }
- (BOOL)ownsPhysicalMotion { return NO; }
- (BOOL)active { return NO; }
- (BOOL)cameraHoldActive { return NO; }
- (BOOL)hasReviewedTurn { return NO; }
- (BOOL)isLocalLeverHeld { return NO; }
- (BOOL)isArmed { return NO; }
- (BOOL)isExecuting { return NO; }
- (BOOL)manualArmSessionActive { return NO; }
- (void)cancelWithReason:(NSString *)reason { self.cancelled++; }
- (void)revoke { self.revoked++; }
@end

typedef void (^Announce)(NSString *, void (^)(void));
static NSUInteger requests, slept, sleepCancellations, holds;
static NSString *requested;
static Announce sayBeforeSleep;
static void (^finalPowerResult)(NSString *);
static void check(BOOL ok, NSString *why) {
    if (!ok) { fprintf(stderr, "FAIL: %s\n", why.UTF8String); exit(1); }
}
static Class named(NSString *name) {
    Class cls = NSClassFromString(name) ?: NSClassFromString([@"Cerebro." stringByAppendingString:name]);
    check(cls != Nil, [@"Missing native class " stringByAppendingString:name]);
    return cls;
}
static void replace(Method m, id block) { check(m != NULL, @"Missing native selector"); method_setImplementation(m, imp_implementationWithBlock(block)); }
static void localPower(id controller, PowerSpeech *speech, NSString *command) {
    speech.pendingLocalPowerCommand = command;
    [controller speechBox:speech didRecognizeLocalPowerCommand:command];
}
static void announceSleep(void) {
    sayBeforeSleep(@"Fixture sleep announcement.", ^{
        slept++; finalPowerResult(@"");
    });
}

@interface WakeTestRequest : NSObject
- (void)endAudio;
@end
@implementation WakeTestRequest
- (void)endAudio {}
@end

static void testSplitWake(id controller, PowerAI *ai)
{
    Class speechClass = named(@"ROBSpeechBox");
    // Run the two production objects from the ASR callback forward. Allocation skips
    // device discovery. Synthesized output, Speech requests and power have no I/O.
    id speech = [speechClass alloc];
    [speech setValue:controller forKey:@"delegate"];
    [speech setValue:[WakeTestRequest new] forKey:@"speechRequest"];
    [controller setValue:speech forKey:@"speechBox"];
    __block BOOL delay = NO;
    __block void (^readBack)(BOOL);
    __block NSString *lastSpoken;
    replace(class_getInstanceMethod(speechClass, NSSelectorFromString(@"isLocalCopilotVoiceReady")), ^BOOL(id receiver) { return YES; });
    replace(class_getInstanceMethod(speechClass, NSSelectorFromString(@"sayCopilotReadback:completion:")),
        ^BOOL(id receiver, NSString *message, void (^done)(BOOL)) {
            lastSpoken = [message copy]; readBack = done; if (done && !delay) done(YES); return YES;
        });
    replace(class_getInstanceMethod(named(@"ROBMainViewController"), NSSelectorFromString(@"acceptLocalMicrophoneAuthorization:")),
            ^BOOL(id receiver, NSString *text) { return NO; });
    replace(class_getInstanceMethod(named(@"ROBMainViewController"), NSSelectorFromString(@"shouldFinalizeLocalMicrophoneAuthorization:")),
            ^BOOL(id receiver, NSString *text) { return NO; });
    NSUInteger anchor = requests;
    __block NSUInteger generation = 500;
    void (^final)(NSString *) = ^(NSString *text) {
        [speech setValue:@(++generation) forKey:@"recognitionGeneration"];
        [speech processLocalRecognitionTranscript:text isFinal:YES generation:generation];
    };
    requested=nil; sayBeforeSleep=nil; finalPowerResult=nil;
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob"]; // ordinary text callback bypasses the real microphone
    check(![controller awaitingWakeFollowUp], @"injected or replayed wake cannot authorize split sleep");
    final(@"Go to sleep"); check(requests==anchor, @"unaddressed conversation close stays local");
    delay=YES; final(@"Hey, Rob!"); check(![controller awaitingWakeFollowUp], @"no authority before Listening finishes");
    void (^staleWakeReply)(BOOL) = readBack;
    final(@"end conversation"); staleWakeReply(YES); delay=NO;
    check(![controller awaitingWakeFollowUp], @"late acknowledgement cannot reopen a privacy-closed wake");
    final(@"Hey Rob");
    check([controller awaitingWakeFollowUp] && [controller awaitingWakeFollowUp], @"status is non-consuming while first final is pending");
    double remaining = [[controller valueForKey:@"copilotPowerWakeUntil"] doubleValue] - NSProcessInfo.processInfo.systemUptime;
    check(remaining > 9 && remaining <= 10, @"brief wake interval begins after readback");
    [speech processLocalRecognitionTranscript:@"goto sleep" isFinal:YES generation:generation-1];
    check([controller awaitingWakeFollowUp] && requests==anchor, @"an older ASR callback cannot consume the fresh address");
    [speech setValue:@(++generation) forKey:@"recognitionGeneration"];
    [speech processLocalRecognitionTranscript:@"go to sleep" isFinal:NO generation:generation];
    check(requests==anchor && [controller awaitingWakeFollowUp], @"a partial sleep hypothesis grants no power");
    [speech processLocalRecognitionTranscript:@"Goto sleep." isFinal:YES generation:generation];
    [speech processLocalRecognitionTranscript:@"Goto sleep." isFinal:YES generation:generation];
    check(requests==++anchor && [requested isEqual:@"sleep"] && ![controller awaitingWakeFollowUp],
          @"first clean bare goto sleep uses the actual microphone address exactly once");
    requested=nil; finalPowerResult=nil;
    final(@"Hey Rob"); final(@"Tell me the time"); final(@"go to sleep");
    check(requests==anchor && ![controller awaitingWakeFollowUp], @"ordinary intervening words consume the address");
    final(@"Hey Rob"); final(@"Go to sleep?"); final(@"go to sleep");
    check(requests==anchor, @"a question cannot invoke power or leave an address for later");
    final(@"Hey Rob"); final(@"‘go to sleep’"); final(@"go to sleep");
    check(requests==anchor, @"quoted follow-up has no power");
    final(@"Hey Rob"); final(@"cameras on");
    check(requests==anchor && ![controller awaitingWakeFollowUp], @"camera restore still requires its full own address");
    final(@"Hey Rob"); [controller setValue:@(NSProcessInfo.processInfo.systemUptime-1) forKey:@"copilotPowerWakeUntil"];
    final(@"go to sleep"); check(requests==anchor, @"expired wake cannot request sleep");
    final(@"Hey Rob"); [controller copilotWorkspaceWillSleep:nil];
    check(![controller awaitingWakeFollowUp] && ![controller valueForKey:@"copilotPowerWakeInteraction"], @"system sleep discards the slot before wake");
    final(@"go to sleep"); check(requests==anchor, @"post-system-wake sleep requires a new address");
    final(@"Hey Rob"); [controller setValue:NSUUID.UUID forKey:@"copilotReviewToken"];
    [controller reviewCopilotAction:@"fixture" cue:@"fixture" perform:^{ abort(); } reply:^(NSDictionary *unused) {}];
    [controller setValue:nil forKey:@"copilotReviewToken"]; final(@"go to sleep");
    check(requests==anchor, @"a motion review revokes the previous address even after that review ends");
    final(@"Hey Rob"); [controller localMicrophoneInputWasInterrupted];
    final(@"go to sleep"); check(requests==anchor, @"microphone route recovery cannot resume an old wake");
    final(@"Hey Rob"); [speech setValue:@YES forKey:@"recognitionContainsSpeechOutput"];
    final(@"go to sleep"); [speech setValue:@NO forKey:@"recognitionContainsSpeechOutput"];
    check(requests==anchor, @"recognition containing speaker output cannot initiate sleep");
    final(@"Rob, goto sleep"); check(requests==++anchor && [requested isEqual:@"sleep"], @"joined addressed spelling in one turn");
    requested=nil; finalPowerResult=nil;
    final(@"Hey, Rob. Go to sleep!"); check(requests==++anchor && [requested isEqual:@"sleep"], @"punctuated one-breath wake stays together");

    requested = nil; finalPowerResult = nil;
    final(@"end conversation");
    NSMutableArray<NSString *> *accepted = [NSMutableArray array];
    replace(class_getInstanceMethod([controller class], NSSelectorFromString(@"appendConversationText:fromUser:")),
            ^(id receiver, NSString *text, BOOL fromUser) { if (fromUser) [accepted addObject:text]; });
    replace(class_getInstanceMethod(named(@"ROBFaceRecognitionService"), NSSelectorFromString(@"noteConversationTranscript:")),
            ^BOOL(id receiver, NSString *text) { return NO; });
    for (NSString *unaddressed in @[@"What's the weather?", @"I asked Rob for the weather", @"Robert, what's the weather?", @"…?!"]) {
        final(unaddressed);
        check(accepted.count == 0 && ![controller valueForKey:@"copilotVoiceInteractionID"],
              @"Idle conversation requires a leading, complete robot name");
    }
    [speech setValue:@YES forKey:@"recognitionContainsSpeechOutput"];
    final(@"ROB!");
    check(![controller valueForKey:@"copilotVoiceInteractionID"], @"A punctuated name in speaker output cannot reopen the conversation");
    [speech setValue:@NO forKey:@"recognitionContainsSpeechOutput"];
    final(@"ROB");
    check([lastSpoken isEqual:@"Listening."] && [controller awaitingWakeFollowUp], @"The name alone opens the spoken follow-up");
    final(@"Tell me a story");
    check([accepted isEqual:@[@"Tell me a story"]], @"A bare-name wake accepts a follow-up without another address");
    for (NSString *addressed in @[@"Rob, tell me a joke.", @"Hey Rob, tell me a joke.", @"ROB whats the weather"]) {
        final(@"end conversation");
        NSUInteger before = accepted.count;
        NSUInteger modelTurnsBefore = ai.questions;
        [speech setValue:@(++generation) forKey:@"recognitionGeneration"];
        [speech processLocalRecognitionTranscript:addressed isFinal:NO generation:generation];
        check(accepted.count == before, @"A partial addressed question waits for a final");
        [speech processLocalRecognitionTranscript:addressed isFinal:YES generation:generation];
        [speech processLocalRecognitionTranscript:addressed isFinal:YES generation:generation];
        check(accepted.count == before + 1 && [accepted.lastObject isEqual:addressed], @"Final addressed question accepted verbatim exactly once");
        BOOL weather = [addressed isEqual:@"ROB whats the weather"];
        check(ai.questions == modelTurnsBefore + (weather ? 0 : 1), @"Weather stays local and a general ROB question reaches the planner exactly once");
    }
    puts("PASS spoken ROB address: one-breath weather, general request, bare-name follow-up, name boundary, final-only delivery and replay rejection.");
}

int main(int argc, char **argv) { @autoreleasepool {
    check(argc == 2 && dlopen(argv[1], RTLD_NOW | RTLD_LOCAL), @"load built app");
    Class main = named(@"ROBMainViewController"), power = named(@"ROBCameraPower");
    OwnerStandIn *owner = [OwnerStandIn new];
    for (NSString *name in @[@"ROBControllerArmApproval", @"ROBArmRoutineCoordinator", @"ROBAmberDebugAuthority",
                              @"ROBLocalAgentBridge", @"ROBRecycleMissionCoordinator", @"ROBTorsoControlCenter",
                              @"ROBAmberGestureExecutor", @"ROBAnimationPlayback", @"ROBGripperStartupCalibration", @"ROBNeckQRCalibration"]) {
        replace(class_getClassMethod(named(name), @selector(shared)), ^id(id receiver) { return owner; });
    }
    replace(class_getInstanceMethod(main, NSSelectorFromString(@"publishCopilotVoiceStatus:")), ^(id receiver, NSString *s) {});
    replace(class_getInstanceMethod(main, NSSelectorFromString(@"appendConversationText:fromUser:")), ^(id receiver, NSString *s, BOOL u) {});
    replace(class_getInstanceMethod(main, NSSelectorFromString(@"performOperatorPriorityStopWithReason:acknowledge:")), ^(id receiver, NSString *reason, BOOL acknowledge) {
        check(!acknowledge, @"Power route combines hold and power result in one audible receipt"); holds++;
    });
    replace(class_getClassMethod(power, NSSelectorFromString(@"performCommand:announce:completion:")),
        ^(id receiver, NSString *command, Announce announce, void (^done)(NSString *)) {
            requests++; requested = command; sayBeforeSleep = announce; finalPowerResult = done;
            if (![command isEqual:@"sleep"]) done([command isEqual:@"cameras_off"] ? @"Cameras are off." : @"Cameras are on.");
        });
    replace(class_getClassMethod(power, NSSelectorFromString(@"cancelPendingSleep")), ^(id receiver) {
        sleepCancellations++;
        if ([requested isEqual:@"sleep"] && finalPowerResult) finalPowerResult(@"Sleep canceled.");
    });
    replace(class_getClassMethod(named(@"ROBCopilotRoomAttention"), NSSelectorFromString(@"sceneStatus")), ^NSDictionary *(id receiver) {
        return @{@"available":@NO};
    });
    method_setImplementation(class_getInstanceMethod(PowerSpeech.class, @selector(consumeLocalPowerCommand:)),
        method_getImplementation(class_getInstanceMethod(named(@"ROBSpeechBox"), @selector(consumeLocalPowerCommand:))));
    id controller = [[main alloc] init]; PowerSpeech *speech = [PowerSpeech new]; PowerAI *ai = [PowerAI new];
    [controller setValue:speech forKey:@"speechBox"]; [controller setValue:ai forKey:@"robAI"];
    // Allocate zeroed serial state without the hardware-discovery initializer. Only record hypothetical write receipts.
    id serial = [named(@"ROBSerialBox") alloc]; [controller setValue:serial forKey:@"serialBox"];
    [controller didRecognizeLocalMicrophoneText:@"Rob, cameras off"];
    [controller speechBox:speech didRecognizeLocalPowerCommand:@"sleep"];
    PowerSpeech *other = [PowerSpeech new]; localPower(controller, other, @"cameras_off");
    check(!requests && !ai.questions, @"ordinary transcripts, forged source or replay cannot enter local power path");
    NSUUID *pending = NSUUID.UUID; [controller setValue:pending forKey:@"copilotSpokenTurn"];
    [controller setValue:pending forKey:@"copilotVoiceInteractionID"]; [controller setValue:NSUUID.UUID forKey:@"copilotReviewToken"];
    localPower(controller, speech, @"cameras_off"); [controller speechBox:speech didRecognizeLocalPowerCommand:@"cameras_off"];
    check(requests == 1 && [requested isEqual:@"cameras_off"] && ai.cancellations && !holds &&
          ![controller valueForKey:@"copilotReviewToken"] && ![controller valueForKey:@"copilotSpokenTurn"] &&
          [controller valueForKey:@"copilotVoiceInteractionID"] && owner.cancelled && owner.revoked,
          @"off revokes grants without sending an idle hold and opens the bounded voice window");
    [controller didRecognizeLocalMicrophoneText:@"How are you"];
    check(ai.questions == 1 && requests == 1, @"conversation continues without a second wake or camera restore");
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob"];
    check(requests == 1 && [speech.said isEqual:@"Listening."], @"wake alone cannot turn cameras on");
    localPower(controller, speech, @"cameras_on");
    check(requests == 2 && [requested isEqual:@"cameras_on"], @"explicit reversible return");
    double remaining = [[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] - NSProcessInfo.processInfo.systemUptime;
    check(remaining > 43 && remaining <= 45, @"on receipt keeps an ordinary bounded conversation open");
    localPower(controller, speech, @"sleep"); check(![controller valueForKey:@"copilotVoiceInteractionID"] && !slept, @"sleep awaits native close and announcement");
    speech.delay = YES; announceSleep(); check(!slept, @"before speech completion"); speech.finished(YES);
    check(slept == 1, @"idle announced sleep can proceed");
    NSString *neutral=@"~+0001,+0000,+0001,+0000,+0001,+0000,+0000";
    for (NSString *moving in @[@"~+0000,+0200,+0000,+0200,+0001,+0000,+0000",
            @"~+0001,+0000,+0001,+0000,+0001,+0000,-3200", @"~+0001,+0000,+0001,+0000,+0000,+0255,+0000"]) {
        [serial recordBasePowerDemand:moving bytesWritten:moving.length expected:moving.length];
        [serial recordBasePowerDemand:neutral bytesWritten:1 expected:neutral.length];
        check([serial baseOutputMayBeMoving], @"partial brake cannot clear a tread/flipper/LACT demand");
        NSUInteger oldHolds=holds; localPower(controller,speech,@"sleep");
        check(holds == oldHolds+1 && [requested isEqual:@"cameras_off"] && slept==1 && [speech.said containsString:@"Motion hold requested."], @"active manual drive inhibits Mac sleep and requests a hold");
        [serial recordBasePowerDemand:neutral bytesWritten:neutral.length expected:neutral.length];
        check(![serial baseOutputMayBeMoving], @"complete commanded neutral clears recorded demand");
    }
    owner.standingCanCampaignMayHoldPayload = YES; localPower(controller,speech,@"sleep");
    check([requested isEqual:@"cameras_off"] && slept == 1, @"possible payload defers sleep");
    owner.standingCanCampaignMayHoldPayload = NO;
    localPower(controller,speech,@"sleep"); announceSleep(); NSUInteger beforeCancel=sleepCancellations;
    owner.standingCanCampaignMayHoldPayload = YES; speech.finished(YES);
    check(slept == 1 && sleepCancellations == beforeCancel+1, @"changed state during announcement revokes sleep");
    owner.standingCanCampaignMayHoldPayload = NO;
    localPower(controller,speech,@"sleep"); announceSleep(); beforeCancel=sleepCancellations; speech.finished(NO);
    check(slept==1 && sleepCancellations==beforeCancel+1, @"interrupted announcement cannot dispatch sleep");
    testSplitWake(controller, ai);
    puts("PASS built local power routing: one-breath goto, fresh split wake, expiry, intervening turns, privacy and microphone/suspend invalidation, source and replay rejection, no model routing, closed grants, bounded microphone continuity, sleep sequencing and vetoes, manual tread/cruise/flipper/LACT command receipts. No system power, hardware or microphone I/O.");
    fflush(stdout); _Exit(0);
} }
