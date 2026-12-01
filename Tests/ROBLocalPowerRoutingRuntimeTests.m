/// Load the built app in an isolated process. All power, motion, audio and network boundaries are stand-ins.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>

@interface NSObject (PowerFixture)
- (void)speechBox:(id)box didRecognizeLocalPowerCommand:(NSString *)command;
- (void)didRecognizeLocalMicrophoneText:(NSString *)transcript;
- (BOOL)consumeLocalPowerCommand:(NSString *)command;
- (void)recordBasePowerDemand:(NSString *)packet bytesWritten:(ssize_t)written expected:(NSUInteger)expected;
- (BOOL)baseOutputMayBeMoving;
@end

@interface PowerSpeech : NSObject
@property(copy) NSString *pendingLocalPowerCommand, *said;
@property(copy) void (^finished)(BOOL);
@property BOOL delay;
@end
@implementation PowerSpeech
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
    puts("PASS built local power routing: source and replay rejection, no model routing, closed grants, bounded microphone continuity, sleep sequencing and vetoes, manual tread/cruise/flipper/LACT command receipts. No system power, hardware or microphone I/O.");
    fflush(stdout); _Exit(0);
} }
