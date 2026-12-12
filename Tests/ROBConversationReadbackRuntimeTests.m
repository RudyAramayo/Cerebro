/// Link with AppKit. Pass the built Cerebro.debug.dylib to run without speakers or hardware.
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

@interface NSObject (ReadbackFixture)
- (void)readCopilotConversationReply:(NSString *)reply interaction:(NSUUID *)interaction;
- (void)acknowledgeCopilotWake:(NSUUID *)interaction;
- (void)queueCopilotReadback:(NSString *)reply interaction:(NSUUID *)interaction
        microphoneGeneration:(NSUInteger)generation deadline:(NSTimeInterval)deadline
                  completion:(void (^)(BOOL, BOOL))completion;
@end

@interface ReadbackSpeaker : NSObject
@property NSUInteger captureGeneration;
@property BOOL hasPendingLocalMicrophoneText;
@property BOOL isLocalCopilotVoiceReady;
@property BOOL busy;
@property NSUInteger attempts;
@property NSUInteger accepted;
@property (copy) NSString *lastAnswer;
@property (copy) void (^completion)(BOOL);
@end

@implementation ReadbackSpeaker
- (BOOL)sayCopilotReadback:(NSString *)text completion:(void (^)(BOOL))completion {
    self.attempts++;
    if (self.busy) return NO;
    self.accepted++;
    self.lastAnswer = text;
    self.completion = completion;
    return YES;
}
@end

static void check(BOOL condition, NSString *message) {
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}

static void pump(NSTimeInterval delay) {
    const NSTimeInterval end = NSProcessInfo.processInfo.systemUptime + delay;
    while (NSProcessInfo.processInfo.systemUptime < end)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}

static void replace(Class cls, NSString *selector, id block) {
    Method method = class_getInstanceMethod(cls, NSSelectorFromString(selector));
    check(method != NULL, selector);
    method_setImplementation(method, imp_implementationWithBlock(block));
}

static NSUUID *openInteraction(id controller) {
    NSUUID *token = NSUUID.UUID;
    [controller setValue:token forKey:@"copilotVoiceInteractionID"];
    [controller setValue:token forKey:@"copilotMayStartAttentionAfterReply"];
    [controller setValue:@(DBL_MAX) forKey:@"copilotVoiceAttentionUntil"];
    return token;
}

int main(int argc, char **argv) { @autoreleasepool {
    check(argc == 2 && dlopen(argv[1], RTLD_NOW | RTLD_LOCAL) != NULL, @"load application");
    Class cls = NSClassFromString(@"ROBMainViewController");
    id controller = [[cls alloc] init];
    ReadbackSpeaker *speech = [ReadbackSpeaker new];
    [controller setValue:speech forKey:@"speechBox"];
    __block NSUInteger idleCount = 0, attentionCount = 0, deadlineCount = 0, closedCount = 0;
    replace(cls, @"armCopilotConversationIdleTimer:awaitingFirstRequest:", ^(id owner, NSUUID *token, BOOL first) { idleCount++; });
    replace(cls, @"beginAutomaticCameraAttentionForInteraction:", ^(id owner, NSUUID *token) { attentionCount++; });
    replace(cls, @"publishCopilotVoiceStatus:", ^(id owner, NSString *message) { deadlineCount++; });
    replace(cls, @"closeCopilotVoiceConversationWithAcknowledgement:", ^(id owner, BOOL acknowledge) {
        check(!acknowledge, @"a capture change closes silently");
        [owner setValue:nil forKey:@"copilotVoiceInteractionID"];
        closedCount++;
    });

    NSUUID *token = openInteraction(controller);
    NSString *answer = @"Here is the original answer.";
    speech.busy = YES;
    [controller readCopilotConversationReply:answer interaction:token];
    check(speech.attempts == 1 && idleCount == 0, @"did not return to idle after a busy speaker");
    speech.hasPendingLocalMicrophoneText = YES;
    speech.busy = NO;
    pump(0.33);
    check(speech.attempts == 1, @"waiting for an unfinished user utterance");
    speech.hasPendingLocalMicrophoneText = NO;
    pump(0.33);
    check(speech.accepted == 1 && [speech.lastAnswer isEqual:answer] && idleCount == 0, @"queued exactly the original answer");
    speech.completion(YES);
    pump(0.3);
    check(speech.accepted == 1 && idleCount == 1 && attentionCount == 1, @"one readback, then normal follow-up");

    speech.busy = YES;
    token = openInteraction(controller);
    [controller readCopilotConversationReply:@"superseded" interaction:token];
    openInteraction(controller);
    speech.busy = NO;
    pump(0.33);
    check(speech.accepted == 1 && closedCount == 0, @"a new turn drops only the older pending reply");

    speech.busy = YES;
    token = openInteraction(controller);
    [controller readCopilotConversationReply:@"cancelled" interaction:token];
    [controller setValue:nil forKey:@"copilotVoiceInteractionID"];
    speech.busy = NO;
    pump(0.33);
    check(speech.accepted == 1, @"a closed turn does not play");

    speech.busy = YES;
    token = openInteraction(controller);
    [controller readCopilotConversationReply:@"old input device" interaction:token];
    speech.captureGeneration++;
    speech.busy = NO;
    pump(0.33);
    check(speech.accepted == 1 && closedCount == 1, @"capture replacement retires pending audio");

    token = openInteraction(controller);
    [controller readCopilotConversationReply:@"playing" interaction:token];
    openInteraction(controller);
    speech.completion(YES);
    check(idleCount == 1 && attentionCount == 1, @"superseded completion cannot reopen the microphone or start attention");

    speech.busy = YES;
    token = openInteraction(controller);
    NSUInteger previousAttempts = speech.attempts;
    __block BOOL expired = NO;
    [controller queueCopilotReadback:@"deadline" interaction:token microphoneGeneration:speech.captureGeneration
                            deadline:NSProcessInfo.processInfo.systemUptime + 0.05 completion:^(BOOL finished, BOOL timedOut) {
        check(!finished && timedOut, @"expired audio never starts");
        expired = YES;
    }];
    speech.busy = NO;
    pump(0.55);
    check(speech.attempts == previousAttempts + 1 && expired, @"deadline prevented late playback");

    speech.isLocalCopilotVoiceReady = YES;
    speech.busy = YES;
    token = openInteraction(controller);
    NSUInteger beforeWake = speech.accepted;
    [controller acknowledgeCopilotWake:token];
    check([[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] == 0 && idleCount == 1, @"bare wake did not arm follow-up on refusal");
    speech.busy = NO;
    pump(0.33);
    check(speech.accepted == beforeWake + 1 && [speech.lastAnswer isEqual:@"Listening."] && idleCount == 1,
          @"busy wake delivered one acknowledgement before opening follow-up");
    speech.completion(YES);
    check([[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] > 0 && idleCount == 2, @"completed wake opened follow-up");

    speech.busy = YES;
    token = openInteraction(controller);
    [controller acknowledgeCopilotWake:token];
    openInteraction(controller);
    speech.busy = NO;
    pump(0.33);
    check(speech.accepted == beforeWake + 1 && idleCount == 2, @"superseded wake was silent");
    speech.busy = YES;
    token = openInteraction(controller);
    [controller acknowledgeCopilotWake:token];
    pump(3.4);
    speech.busy = NO;
    pump(0.35);
    check(speech.accepted == beforeWake + 1 && idleCount == 2 && closedCount == 2 && deadlineCount == 1,
          @"long-busy wake expired once without opening a conversation or playing late");
    puts("Current-turn answer and bare wake readback, speaker contention, deadlines, cancellation and input replacement passed.");
    fflush(stdout);
    _Exit(0);
} }
