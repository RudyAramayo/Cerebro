/// Link with AppKit and run with the path to a built Cerebro.debug.dylib.
/// Exercises the production view-controller methods and challenge in an isolated process.
/// Microphone, synthesis, Messages and the motion dispatch are all substituted.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>

@interface NSObject (CopilotFixture)
- (void)reviewCopilotAction:(NSString *)action cue:(NSString *)cue perform:(void (^)(void))perform
                      reply:(void (^)(NSDictionary *))reply;
- (void)didRecognizeLocalMicrophoneText:(NSString *)text;
- (void)speechBox:(id)box didRecoverLocalConversationQuestion:(NSString *)text;
- (BOOL)canRecoverLocalVisitorQuestionFromSpeechBox:(id)box;
- (BOOL)speechBoxRequestsLocalRepeat:(id)box;
- (void)speechBox:(id)box didRecoverLocalVisitorQuestion:(NSString *)text;
- (void)checkForVisitorGreetingAtUptime:(NSTimeInterval)now;
- (void)didQueueAt:(NSTimeInterval)now;
- (BOOL)didFinishSpeakingAt:(NSTimeInterval)now microphoneGeneration:(NSUInteger)generation;
- (void)finishCopilotVoiceConversationWithAcknowledgement:(BOOL)acknowledge preserveVisitorQuestions:(BOOL)preserve;
- (void)pollAutonomousCamera;
- (BOOL)hasPendingLocalMicrophoneText;
- (void)localMicrophoneInputWasInterrupted;
- (BOOL)robAI:(id)ai hasCurrentSpokenInteraction:(NSString *)identifier;
- (BOOL)acceptLocalMicrophoneAuthorization:(NSString *)text;
- (void)finishCopilotReview:(NSUUID *)token status:(NSString *)status detail:(NSString *)detail;
- (BOOL)openMicrophoneWindow;
- (NSString *)decisionFor:(NSString *)text;
- (instancetype)initWithAction:(NSString *)action;
@end

@interface TestSpeech : NSObject
@property BOOL isSpeaking;
@property BOOL deliveringLocalPowerWake;
@property BOOL assistantStatusInputSuppressed;
@property BOOL isLocalCopilotVoiceReady;
@property BOOL hasPendingLocalMicrophoneText;
@property NSUInteger readbacks;
@property NSUInteger taggedAnswers;
@property (copy) NSString *recoveredQuestion;
@property (copy) NSString *recoveredVisitorQuestion;
@property NSUInteger captureGeneration;
@property NSUInteger busyReadbackAttempts;
@property(copy) NSString *utterance;
@property(copy) void (^completion)(BOOL);
@property BOOL delayReadback;
@end
@implementation TestSpeech
- (void)noteQueuedConversationAnswer { self.taggedAnswers++; }
- (BOOL)consumeRecoveredLocalConversationQuestion:(NSString *)text {
    if (![self.recoveredQuestion isEqual:text]) return NO;
    self.recoveredQuestion = nil;
    return YES;
}
- (BOOL)consumeRecoveredLocalVisitorQuestion:(NSString *)text {
    if (![self.recoveredVisitorQuestion isEqual:text]) return NO;
    self.recoveredVisitorQuestion = nil;
    return YES;
}
- (BOOL)sayCopilotCue:(NSString *)cue completion:(void (^)(BOOL))completion {
    self.utterance = cue;
    self.completion = completion;
    return YES;
}
- (BOOL)sayCopilotReadback:(NSString *)text completion:(void (^)(BOOL))completion {
    if (self.busyReadbackAttempts) { self.busyReadbackAttempts--; return NO; }
    self.readbacks++;
    self.utterance = text;
    if (self.delayReadback) { self.completion = completion; }
    else if (completion) { completion(YES); }
    return YES;
}
@end

@interface TestAI : NSObject
@property(copy) NSString *command;
@property(copy) NSDictionary *voiceContext;
@property BOOL image, delayReply;
@property BOOL isMicrophoneConversationActive;
@property(copy) void (^reply)(NSString *);
@property(copy) void (^observation)(NSString *);
@property NSUInteger count, cancellations;
@property(copy) NSString *localVisitorPrompt;
@property(copy) NSString *recoveredPrompt;
@end
@implementation TestAI
- (void)replyToRecoveredQuestion:(NSString *)text completion:(void (^)(NSString *))reply {
    self.recoveredPrompt = text;
    self.reply = reply;
}
- (void)cancelLocalConversationReply { self.reply = nil; }
- (void)replyToVisitorText:(NSString *)text completion:(void (^)(NSString *))reply {
    self.localVisitorPrompt = text;
    reply(@"An on-device fixture answer.");
}
- (void)cancelCopilot { self.cancellations++; }
- (void)pollCreditCameraWithReply:(void (^)(NSString *))reply { self.observation = reply; }
- (void)sendCopilotText:(NSString *)command includeFrontCamera:(BOOL)camera voiceContext:(NSDictionary *)context completion:(void (^)(NSString *))reply {
    self.voiceContext = context;
    self.command = command; self.image = camera; self.count++;
    if (self.delayReply) { self.reply = reply; } else { reply(@"Fixture reports camera offline."); }
}
@end

static NSUInteger performed, sent, replies;
static void (^filingResult)(BOOL);
static NSString *lastStatus;
static void clearCounts(void) { performed = 0; sent = 0; replies = 0; lastStatus = nil; filingResult = nil; }
static void propose(id controller) {
    clearCounts();
    [controller reviewCopilotAction:@"a fixture arm operation" cue:@"Start filming now. Simulated operation."
                          perform:^{ performed++; }
                            reply:^(NSDictionary *result) { lastStatus = result[@"status"]; replies++; }];
}
static NSString *answer(id controller) {
    id review = [controller valueForKey:@"copilotMotionReview"];
    return [@"Rob approve " stringByAppendingString:[review valueForKey:@"challenge"]];
}
static void check(BOOL ok, NSString *condition) {
    if (!ok) { fprintf(stderr, "FAILED: %s\n", condition.UTF8String); exit(1); }
}
// Wall time can jump while the Mac sleeps. Native review and listening deadlines use uptime.
static void runForUptime(double seconds) {
    double end = NSProcessInfo.processInfo.systemUptime + seconds;
    while (NSProcessInfo.processInfo.systemUptime < end) {
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
}
static NSString *voiceStatus(void) {
    return [NSClassFromString(@"Cerebro.ROBCopilotMotionReview") valueForKey:@"currentStatus"];
}

static void verifyRecoveredQuestion(id controller, TestSpeech *speech, TestAI *ai) {
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"localPowerHasActiveMotion")),
        imp_implementationWithBlock(^BOOL(id receiver) { return NO; }));
    NSString *question = @"Rob what's the meaning of life";
    TestSpeech *other = [TestSpeech new];
    check(![controller speechBoxRequestsLocalRepeat:other], @"stale microphone cannot request a repeat");
    speech.busyReadbackAttempts = 1;
    check(![controller speechBoxRequestsLocalRepeat:speech], @"busy speaker does not create a repeat receipt");
    check([controller speechBoxRequestsLocalRepeat:speech] &&
          [speech.utterance isEqual:@"I heard my name. Please repeat my name and the whole question."] &&
          ![controller valueForKey:@"copilotVoiceInteractionID"] && !ai.count && !ai.recoveredPrompt &&
          !speech.taggedAnswers && ![controller valueForKey:@"copilotPowerWakeInteraction"],
          @"repeat prompt is local, fixed and has no answer, follow-up or power authority");
    other.recoveredQuestion = question;
    [controller speechBox:other didRecoverLocalConversationQuestion:question];
    [controller speechBox:speech didRecoverLocalConversationQuestion:question];
    check(!ai.recoveredPrompt && !ai.count, @"another source and an unissued recovery cannot answer");
    speech.recoveredQuestion = question;
    [controller speechBox:speech didRecoverLocalConversationQuestion:question];
    NSUUID *token = [controller valueForKey:@"copilotVoiceInteractionID"];
    check(![controller speechBoxRequestsLocalRepeat:speech], @"a repeat cannot interrupt the pending real answer");
    check([ai.recoveredPrompt isEqual:@"what's the meaning of life"] && token &&
          ![controller robAI:ai hasCurrentSpokenInteraction:token.UUIDString] && !ai.count &&
          ![controller valueForKey:@"copilotReviewToken"] && ![controller valueForKey:@"copilotCameraSession"] &&
          ![[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue],
          @"complete recovered question uses only the isolated model without tool or follow-up authority");
    ai.reply(@"A synthetic local answer.");
    check([speech.utterance isEqual:@"A synthetic local answer."] && speech.taggedAnswers == 1 &&
          ![controller valueForKey:@"copilotVoiceInteractionID"], @"one tagged answer closes the isolated turn");
    ai.recoveredPrompt = nil;
    [controller speechBox:speech didRecoverLocalConversationQuestion:question];
    check(!ai.recoveredPrompt, @"replaying an endpoint token cannot generate again");
    speech.recoveredQuestion = question;
    [controller speechBox:speech didRecoverLocalConversationQuestion:question];
    void (^stale)(NSString *) = ai.reply;
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    stale(@"Superseded reply");
    check(speech.taggedAnswers == 1 && ![speech.utterance isEqual:@"Superseded reply"], @"late answer cannot speak after end");
    [controller didRecognizeLocalMicrophoneText:question];
    check(ai.count == 1 && [ai.command isEqual:question] && !ai.image && speech.taggedAnswers == 2,
          @"ordinary final still uses the configured provider once with no unsolicited image");
}
static void verifyRecoveredVisitorQuestion(id controller, TestSpeech *speech, TestAI *ai) {
    Class visitClass = NSClassFromString(@"ROBVisitorGreeting");
    __block BOOL fresh = YES;
    method_setImplementation(class_getClassMethod(visitClass, NSSelectorFromString(@"enabled")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return YES; }));
    method_setImplementation(class_getClassMethod(NSClassFromString(@"ROBCameraPower"), NSSelectorFromString(@"isStandby")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return NO; }));
    method_setImplementation(class_getInstanceMethod(NSClassFromString(@"ROBCreditAutonomy"), NSSelectorFromString(@"active")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return NO; }));
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"localPowerHasActiveMotion")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return NO; }));
    // Swift tests cover the same-visit clock and scene freshness. Substitute only those scene-dependent decisions.
    speech.captureGeneration = 5;
    NSString *question = @"what's the meaning of life";
    method_setImplementation(class_getInstanceMethod(visitClass, NSSelectorFromString(@"canResumeQuestionsAt:microphoneGeneration:")),
                             imp_implementationWithBlock(^BOOL(id receiver, double now, NSUInteger generation) {
        return fresh && generation == 5 && [[receiver valueForKey:@"hasGreetedVisit"] boolValue];
    }));
    method_setImplementation(class_getInstanceMethod(visitClass, NSSelectorFromString(@"canResumeQuestion:at:microphoneGeneration:")),
                             imp_implementationWithBlock(^BOOL(id receiver, NSString *text, double now, NSUInteger generation) {
        return fresh && generation == 5 && [text isEqual:question];
    }));
    id visit = [visitClass new];
    [controller setValue:visit forKey:@"visitorGreeting"];
    double now = NSProcessInfo.processInfo.systemUptime;
    [visit didQueueAt:now];
    speech.recoveredVisitorQuestion = question;
    [controller speechBox:speech didRecoverLocalVisitorQuestion:question];
    check(!ai.recoveredPrompt && ![controller canRecoverLocalVisitorQuestionFromSpeechBox:speech],
          @"an unplayed greeting cannot recover ambient speech");
    check([visit didFinishSpeakingAt:now microphoneGeneration:5], @"seed completed greeting");
    check([controller canRecoverLocalVisitorQuestionFromSpeechBox:speech], @"available to a freshly observed greeted visitor");
    speech.captureGeneration++;
    check(![controller canRecoverLocalVisitorQuestionFromSpeechBox:speech], @"capture route change vetoes recovery");
    speech.captureGeneration--;
    fresh = NO;
    check(![controller canRecoverLocalVisitorQuestionFromSpeechBox:speech], @"stale or absent person vetoes recovery");
    fresh = YES;
    [controller setValue:NSUUID.UUID forKey:@"copilotVoiceInteractionID"];
    check(![controller canRecoverLocalVisitorQuestionFromSpeechBox:speech], @"an unrelated active conversation vetoes recovery");
    [controller setValue:nil forKey:@"copilotVoiceInteractionID"];
    [controller didRecognizeLocalMicrophoneText:@"hello"];
    check([speech.utterance isEqual:@"Hi! How can I help?"] && [controller canRecoverLocalVisitorQuestionFromSpeechBox:speech],
          @"after acknowledging an actual hello the open visitor conversation can admit the next question");
    speech.recoveredQuestion = question;
    [controller speechBox:speech didRecoverLocalVisitorQuestion:question];
    check(!ai.recoveredPrompt, @"named question token cannot authorize an ambient question");
    speech.recoveredVisitorQuestion = @"the sky looks blue";
    [controller speechBox:speech didRecoverLocalVisitorQuestion:speech.recoveredVisitorQuestion];
    check(!ai.recoveredPrompt, @"the visitor grammar rejects background statements");
    speech.recoveredVisitorQuestion = question;
    [controller speechBox:speech didRecoverLocalVisitorQuestion:question];
    NSUUID *token = [controller valueForKey:@"copilotVoiceInteractionID"];
    check([ai.recoveredPrompt isEqual:question] && token && ![controller robAI:ai hasCurrentSpokenInteraction:token.UUIDString] &&
          ![controller valueForKey:@"copilotReviewToken"] && ![controller valueForKey:@"copilotCameraSession"] &&
          ![[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] &&
          !ai.localVisitorPrompt && !ai.count && !performed && !sent, @"recovered visitor question has only local no-tool inference");
    ai.reply(@"A local fixture reply.");
    check([speech.utterance isEqual:@"A local fixture reply."] && speech.taggedAnswers == 1 &&
          ![controller valueForKey:@"copilotVoiceInteractionID"], @"one tagged local readback completes the visitor turn");
    ai.recoveredPrompt = nil;
    [controller speechBox:speech didRecoverLocalVisitorQuestion:question];
    check(!ai.recoveredPrompt, @"duplicate delivery cannot generate a second answer");
    speech.recoveredVisitorQuestion = question;
    [controller speechBox:speech didRecoverLocalVisitorQuestion:question];
    fresh = NO;
    ai.reply(@"An interrupted answer.");
    check(speech.taggedAnswers == 1 && ![controller valueForKey:@"copilotVoiceInteractionID"],
          @"a visitor who left during generation does not receive a readback");
    fresh = YES;
    speech.recoveredVisitorQuestion = question;
    [controller speechBox:speech didRecoverLocalVisitorQuestion:question];
    speech.busyReadbackAttempts = 1;
    ai.reply(@"A late answer.");
    fresh = NO;
    runForUptime(.35);
    check(![speech.utterance isEqual:@"A late answer."] && speech.taggedAnswers == 1 &&
          ![controller valueForKey:@"copilotVoiceInteractionID"], @"departure while the speaker is busy discards pending audio");
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    fresh = YES;
    check(![controller canRecoverLocalVisitorQuestionFromSpeechBox:speech], @"explicit close revokes same-visit recovery");
}
static void verifyVisitorReply(id controller, TestSpeech *speech, TestAI *ai) {
    Class visit = NSClassFromString(@"ROBVisitorGreeting");
    __block BOOL enabled = YES;
    method_setImplementation(class_getClassMethod(visit, NSSelectorFromString(@"enabled")),
        imp_implementationWithBlock(^BOOL(id receiver) { return enabled; }));
    method_setImplementation(class_getInstanceMethod(visit, NSSelectorFromString(@"hasArrivalAt:")),
        imp_implementationWithBlock(^BOOL(id receiver, double now) { return YES; }));
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"localPowerHasActiveMotion")),
        imp_implementationWithBlock(^BOOL(id receiver) { return NO; }));
    method_setImplementation(class_getClassMethod(NSClassFromString(@"ROBCameraPower"), NSSelectorFromString(@"isStandby")),
        imp_implementationWithBlock(^BOOL(id receiver) { return NO; }));
    method_setImplementation(class_getInstanceMethod(NSClassFromString(@"ROBCreditAutonomy"), NSSelectorFromString(@"active")),
        imp_implementationWithBlock(^BOOL(id receiver) { return NO; }));
    __block NSUInteger cameraStarts = 0;
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"beginAutomaticCameraAttentionForInteraction:")),
        imp_implementationWithBlock(^(id receiver, NSUUID *interaction) { cameraStarts++; }));
    speech.delayReadback = YES;
    speech.captureGeneration = 5;
    [controller checkForVisitorGreetingAtUptime:NSProcessInfo.processInfo.systemUptime];
    check([speech.utterance isEqual:@"Hello!"], @"native arrival greeted locally");
    [controller didRecognizeLocalMicrophoneText:@"hello"];
    check(speech.readbacks == 1, @"ROB's greeting cannot acknowledge itself");
    speech.completion(YES);
    [controller didRecognizeLocalMicrophoneText:@"…"];
    check(speech.readbacks == 1 && ![controller valueForKey:@"copilotVoiceInteractionID"], @"nonverbal result ignored");
    [controller didRecognizeLocalMicrophoneText:@"Hello back."];
    check([speech.utterance isEqual:@"Hi! How can I help?"] && speech.readbacks == 2 &&
          ![[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue],
          @"one clean onsite reply gets a private local acknowledgement");
    speech.completion(YES);
    [controller didRecognizeLocalMicrophoneText:@"Hi, Rob."];
    check(speech.readbacks == 2 && !cameraStarts && !ai.count && !sent && !performed &&
          [[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] > NSProcessInfo.processInfo.systemUptime,
          @"greeting hands off once without a camera, Messages, hardware or planner turn");
    [controller didRecognizeLocalMicrophoneText:@"What's the weather?"];
    runForUptime(0.35);
    check([speech.utterance isEqual:@"What city or postal code should I use for the weather?"] && !ai.count && !cameraStarts,
          @"unaddressed follow-up after hello reaches local weather");
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    [controller checkForVisitorGreetingAtUptime:NSProcessInfo.processInfo.systemUptime];
    speech.completion(YES);
    [controller didRecognizeLocalMicrophoneText:@"What's the weather?"];
    runForUptime(0.35);
    check([speech.utterance isEqual:@"What city or postal code should I use for the weather?"] &&
          !ai.localVisitorPrompt && !ai.count && !cameraStarts, @"first visitor reply can be a direct local weather request");
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    [controller checkForVisitorGreetingAtUptime:NSProcessInfo.processInfo.systemUptime]; speech.completion(YES);
    [controller didRecognizeLocalMicrophoneText:@"It's lovely to see you."];
    check([ai.localVisitorPrompt isEqual:@"It's lovely to see you."] && [speech.utterance isEqual:@"An on-device fixture answer."],
          @"ordinary conversational first reply goes verbatim to local text");
    speech.completion(YES);
    check(!cameraStarts && !ai.count && !sent && !performed, @"first general visitor reply has no attention, camera, cloud, or actuator call");
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    [controller checkForVisitorGreetingAtUptime:NSProcessInfo.processInfo.systemUptime];
    speech.completion(YES);
    speech.captureGeneration++;
    NSUInteger count = speech.readbacks;
    [controller didRecognizeLocalMicrophoneText:@"hello"];
    check(speech.readbacks == count && ![controller valueForKey:@"copilotVoiceInteractionID"], @"recording route change revokes greeting");
    [controller checkForVisitorGreetingAtUptime:NSProcessInfo.processInfo.systemUptime];
    void (^stale)(BOOL) = speech.completion;
    [controller didRecognizeLocalMicrophoneText:@"end conversation"]; stale(YES);
    [controller didRecognizeLocalMicrophoneText:@"hello"];
    check(![controller valueForKey:@"copilotVoiceInteractionID"], @"a close during the visitor greeting revokes its pending handoff");
    [controller checkForVisitorGreetingAtUptime:NSProcessInfo.processInfo.systemUptime];
    speech.completion(YES); enabled = NO;
    [controller didRecognizeLocalMicrophoneText:@"hello"];
    check(![controller valueForKey:@"copilotVoiceInteractionID"], @"disabled greeting ignores a stale reply window");

    // The Swift fixture exercises time, question grammar, microphone generation and camera freshness.
    // Substitute just the anonymous scene decision here to exercise the installed controller without cameras.
    enabled = YES;
    id currentVisit = [controller valueForKey:@"visitorGreeting"];
    double now = NSProcessInfo.processInfo.systemUptime;
    [currentVisit didQueueAt:now - 62];
    check([currentVisit didFinishSpeakingAt:now - 61 microphoneGeneration:speech.captureGeneration], @"seed a completed prior greeting");
    Method resume = class_getInstanceMethod(visit, NSSelectorFromString(@"canResumeQuestion:at:microphoneGeneration:"));
    IMP priorResume = method_setImplementation(resume, imp_implementationWithBlock(^BOOL(id receiver, NSString *text, double t, NSUInteger generation) {
        return [[receiver valueForKey:@"hasGreetedVisit"] boolValue] && [text isEqual:@"How are rainbows made"];
    }));
    ai.localVisitorPrompt = nil;
    [controller didRecognizeLocalMicrophoneText:@"The sky looks bright."];
    check(!ai.localVisitorPrompt && ![controller valueForKey:@"copilotVoiceInteractionID"], @"idle background statement stays idle");
    [controller didRecognizeLocalMicrophoneText:@"How are rainbows made"];
    check([ai.localVisitorPrompt isEqual:@"How are rainbows made"] && !ai.count && !cameraStarts, @"late visible visitor question starts local text-only turn");
    speech.completion(YES);
    [controller didRecognizeLocalMicrophoneText:@"Tell me more about those colors."];
    check([ai.localVisitorPrompt isEqual:@"Tell me more about those colors."] && !ai.count && !cameraStarts, @"ongoing visitor follow-up stays on local text path");
    speech.completion(YES);
    [controller finishCopilotVoiceConversationWithAcknowledgement:NO preserveVisitorQuestions:YES];
    ai.localVisitorPrompt = nil;
    [controller didRecognizeLocalMicrophoneText:@"How are rainbows made"];
    check(ai.localVisitorPrompt && !ai.count, @"an ordinary idle timeout preserves same-visit questions");
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    ai.localVisitorPrompt = nil;
    [controller didRecognizeLocalMicrophoneText:@"How are rainbows made"];
    check(!ai.localVisitorPrompt && ![controller valueForKey:@"copilotVoiceInteractionID"], @"explicit close revokes same-visit questions");
    method_setImplementation(resume, priorResume);
}
static void verifyWakeHandoff(id controller, TestSpeech *speech, TestAI *ai) {
    // These synthetic controllers never start the hardware services which normal teardown would stop.
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"shutdownCerebroRuntime")),
                             imp_implementationWithBlock(^(id receiver) {}));
    // Allocate the shipping recognizer object without starting a microphone or Apple Speech task.
    id box = [NSClassFromString(@"ROBSpeechBox") alloc];
    [box setValue:[NSObject new] forKey:@"speechRequest"];
    [box setValue:@3 forKey:@"recognitionGeneration"];
    [box setValue:@"look over" forKey:@"currentTextInput"];
    check([box hasPendingLocalMicrophoneText], @"partial local recognition keeps the voice channel free");
    [box setValue:@3 forKey:@"deliveredLocalFinalGeneration"];
    check(![box hasPendingLocalMicrophoneText], @"completed recognition is no longer pending");
    [box setValue:nil forKey:@"speechRequest"];
    __block BOOL budgetActive = YES;
    NSMapTable *statuses = [NSMapTable weakToStrongObjectsMapTable];
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"publishCopilotVoiceStatus:")),
                             imp_implementationWithBlock(^(id receiver, NSString *text) { [statuses setObject:text forKey:receiver]; }));
    method_setImplementation(class_getInstanceMethod(NSClassFromString(@"ROBCreditAutonomy"), NSSelectorFromString(@"active")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return budgetActive; }));
    method_setImplementation(class_getClassMethod(NSClassFromString(@"ROBCameraPower"), NSSelectorFromString(@"isStandby")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return NO; }));
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"localPowerHasActiveMotion")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return NO; }));
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"beginAutomaticCameraAttentionForInteraction:")),
                             imp_implementationWithBlock(^(id receiver, NSUUID *interaction) {}));
    NSMutableArray *observations = [NSMutableArray array];
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"appendConversationText:fromUser:")),
                             imp_implementationWithBlock(^(id receiver, NSString *text, BOOL fromUser) {
        if (!fromUser) [observations addObject:text];
    }));
    ai.delayReply = YES;
    for (NSNumber *stillActive in @[@YES, @NO]) {
        budgetActive = YES;
        [controller pollAutonomousCamera];
        check(ai.observation != nil, @"idle camera turn submitted to the fixture");
        [controller didRecognizeLocalMicrophoneText:@"Hey Rob"];
        [controller didRecognizeLocalMicrophoneText:@"look over at me"];
        NSUUID *human = [controller valueForKey:@"copilotVoiceInteractionID"];
        check([ai.command isEqual:@"look over at me"] && [ai.voiceContext[@"source"] isEqual:@"local_microphone"] &&
              [human isEqual:[controller valueForKey:@"copilotSpokenTurn"]], @"spoken follow-up reached the planner");
        budgetActive = stillActive.boolValue;
        ai.observation(@"Late autonomous camera reply"); ai.observation = nil;
        check([observations.lastObject isEqual:@"Late autonomous camera reply"] && [speech.utterance isEqual:@"Listening."] &&
              [human isEqual:[controller valueForKey:@"copilotVoiceInteractionID"]],
              @"late funded or settled observation is retained without displacing the pending human turn");
        [controller localMicrophoneInputWasInterrupted];
        ai.reply(@"Late spoken fixture reply");
        check(![controller valueForKey:@"copilotVoiceInteractionID"] &&
              [[statuses objectForKey:controller] containsString:@"Microphone input was interrupted"],
              @"interruption discards pending replies and preserves its own status");
    }
    budgetActive = NO;
    speech.delayReadback = YES;
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob"];
    speech.isLocalCopilotVoiceReady = NO;
    speech.completion(NO);
    check(![controller valueForKey:@"copilotVoiceInteractionID"] && [[statuses objectForKey:controller] containsString:@"Set Up Voice Input"],
          @"unavailable microphone at wake handoff identifies voice setup");
    speech.isLocalCopilotVoiceReady = YES;
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob"];
    speech.completion(NO);
    check(![controller valueForKey:@"copilotVoiceInteractionID"] && [[statuses objectForKey:controller] containsString:@"interrupted"],
          @"interrupted wake acknowledgement leaves no listening window");
    speech.delayReadback = NO;
    // Run the three independent 45-second windows concurrently, each with its own synthetic microphone.
    id partial = [[[controller class] alloc] init];
    TestSpeech *partialSpeech = [TestSpeech new];
    partialSpeech.isLocalCopilotVoiceReady = YES;
    [partial setValue:partialSpeech forKey:@"speechBox"];
    [partial didRecognizeLocalMicrophoneText:@"Hey Rob"];
    partialSpeech.hasPendingLocalMicrophoneText = YES;
    id answered = [[[controller class] alloc] init];
    TestSpeech *answeredSpeech = [TestSpeech new];
    answeredSpeech.isLocalCopilotVoiceReady = YES;
    [answered setValue:answeredSpeech forKey:@"speechBox"];
    [answered setValue:[TestAI new] forKey:@"robAI"];
    [answered didRecognizeLocalMicrophoneText:@"Hey Rob"];
    [answered didRecognizeLocalMicrophoneText:@"look over at me"];
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob"];
    check([speech.utterance isEqual:@"Listening."] && [[statuses objectForKey:controller] containsString:@"next request"], @"ready wake opens listening");
    NSUInteger priorTurns = ai.count;
    NSUInteger priorReadbacks = speech.readbacks;
    runForUptime(45.3);
    check(![controller valueForKey:@"copilotVoiceInteractionID"] && ai.count == priorTurns &&
          [[statuses objectForKey:controller] containsString:@"didn’t catch your request"] && speech.readbacks == priorReadbacks + 1 &&
          [speech.utterance isEqual:@"I didn’t catch your request. Say my name and your request together."],
          @"unanswered wake closes, shows recovery and gives a single spoken cue without another model turn");
    check(![partial valueForKey:@"copilotVoiceInteractionID"] && partialSpeech.readbacks == 1,
          @"timeout does not speak over a pending local transcription");
    check(![answered valueForKey:@"copilotVoiceInteractionID"] && answeredSpeech.readbacks == 2 &&
          ![[statuses objectForKey:answered] containsString:@"didn’t catch"] &&
          [answeredSpeech.utterance isEqual:@"Fixture reports camera offline."], @"ordinary idle after an answer stays silent");
}
static void verifyRoomAttention(id controller, TestSpeech *speech, TestAI *ai) {
    // Exercise native voice entry and native scheduling. The isolated camera fixture
    // separately checks delivery, completion and motion guards for each actual cue.
    Class attention = NSClassFromString(@"ROBCopilotRoomAttention");
    __block BOOL available = YES;
    __block NSUInteger starts = 0;
    method_setImplementation(class_getClassMethod(attention, NSSelectorFromString(@"sceneStatus")),
        imp_implementationWithBlock(^NSDictionary *(id receiver) {
            return @{@"available":@(available), @"observation":available ? @"one_head" : @"stale",
                     @"people_seen":@1, @"view_region":@"left"};
        }));
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"copilotCameraHeadStatus")),
        imp_implementationWithBlock(^NSDictionary *(id receiver) { return @{@"status": @"ready"}; }));
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"handleCopilotCamera:conversational:reply:")),
        imp_implementationWithBlock(^(id receiver, NSDictionary *args, BOOL conversational, void (^reply)(NSDictionary *)) {
            check(conversational && [args isEqual:@{@"command":@"attention"}], @"voice setup can start only the native attention operation");
            starts++;
            id session = [[NSClassFromString(@"ROBCopilotCameraSession") alloc] init];
            [session setValue:@"attention" forKey:@"command"]; [session setValue:[attention new] forKey:@"attention"];
            [session setValue:[NSMutableArray array] forKey:@"commandedDegrees"];
            [receiver setValue:session forKey:@"copilotCameraSession"];
            reply(@{@"status":@"active"});
        }));
    ai.delayReply = NO; speech.delayReadback = NO; clearCounts();
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    NSUInteger before = ai.count;
    [controller didRecognizeLocalMicrophoneText:@"Someone mentioned Rob"];
    check(!starts && ai.count == before, @"nearby unaddressed words cannot open a conversation or camera");
    speech.busyReadbackAttempts = 2;
    [controller didRecognizeLocalMicrophoneText:@"ROB what's the weather"];
    runForUptime(0.85);
    check([speech.utterance isEqual:@"What city or postal code should I use for the weather?"] &&
          ai.count == before && !starts && !speech.busyReadbackAttempts,
          @"spoken weather survives a busy speaker without Astra or camera movement");
    speech.busyReadbackAttempts = 1;
    [controller didRecognizeLocalMicrophoneText:@"ROB what's the weather"];
    runForUptime(0.1);
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    NSUInteger closedReadbacks = speech.readbacks;
    runForUptime(0.4);
    check(speech.readbacks == closedReadbacks, @"closing a busy weather interaction discards its pending audio");
    [controller didRecognizeLocalMicrophoneText:@"Seattle"];
    check(ai.count == before && ![controller valueForKey:@"copilotVoiceInteractionID"],
          @"unaddressed place after closing cannot run a forecast");
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob"];
    check([speech.utterance isEqual:@"Listening."] && starts == 0 && ![controller valueForKey:@"copilotReviewToken"],
          @"bare wake acknowledges immediately without holding the microphone for the filming cue");
    [controller didRecognizeLocalMicrophoneText:@"Tell me a joke"];
    check([ai.command isEqual:@"Tell me a joke"] && !ai.voiceContext[@"attention_invitation"] &&
          [ai.voiceContext[@"source"] isEqual:@"local_microphone"] && [ai.voiceContext[@"interaction_id"] length] &&
          [ai.voiceContext[@"room_attention"][@"view_region"] isEqual:@"left"] &&
          ![ai.voiceContext[@"camera_attention"][@"active"] boolValue] && starts == 1,
          @"first substantive spoken question takes precedence and starts camera attention after the reply");
    [controller didRecognizeLocalMicrophoneText:@"Tell me more"];
    check([ai.voiceContext[@"camera_attention"][@"active"] boolValue] && starts == 1, @"ordinary follow-up keeps the same interval");
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    check(![controller valueForKey:@"copilotCameraSession"], @"privacy close revokes the background interval");
    available = NO;
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob what time is it"];
    check([ai.command isEqual:@"Hey Rob what time is it"] && [speech.utterance isEqual:@"Fixture reports camera offline."] &&
          starts == 1, @"first one-breath command answered verbatim with stale camera");
    available = YES;
    [controller didRecognizeLocalMicrophoneText:@"What is two plus two"];
    check(starts == 2, @"a later ordinary interaction can begin attention when vision recovers");
    id pendingRoom = [controller valueForKey:@"copilotCameraSession"];
    [pendingRoom setValue:@YES forKey:@"awaitingFilmingCue"];
    ai.delayReply = YES;
    [controller didRecognizeLocalMicrophoneText:@"Actually tell me about the camera"];
    check([ai.command isEqual:@"Actually tell me about the camera"] && ![controller valueForKey:@"copilotCameraSession"] &&
          ![ai.voiceContext[@"camera_attention"][@"pending_filming_cue"] boolValue],
          @"a follow-up reaches Astra while the earlier automatic filming notice is in flight");
    ai.delayReply = NO;
    [controller didRecognizeLocalMicrophoneText:@"end conversation"];
    check(![controller valueForKey:@"copilotCameraSession"] && ![controller valueForKey:@"copilotVoiceInteractionID"],
          @"sleep ends conversational camera participation immediately");
    available = NO; ai.delayReply = YES;
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob describe the camera view"];
    NSString *viewID = ai.voiceContext[@"interaction_id"];
    check([controller robAI:ai hasCurrentSpokenInteraction:viewID], @"pending spoken view begins with native live provenance");
    [controller localMicrophoneInputWasInterrupted];
    check(![controller robAI:ai hasCurrentSpokenInteraction:viewID] && ![controller valueForKey:@"copilotVoiceInteractionID"],
          @"input loss revokes the in-flight spoken view even before any movement");
    ai.reply(@"Late view-only result"); ai.delayReply = NO; available = YES;
    speech.delayReadback = YES;
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob"];
    check(starts == 2, @"bare wake keeps follow-up capture free");
    void (^oldWake)(BOOL) = speech.completion;
    [controller didRecognizeLocalMicrophoneText:@"end conversation"]; oldWake(YES);
    check(starts == 2 && ![controller valueForKey:@"copilotCameraSession"], @"a stale acknowledgment cannot start attention after privacy close");
    speech.delayReadback = NO;
}
int main(int argc, char **argv) { @autoreleasepool {
    check((argc == 2 || argc == 3) && dlopen(argv[1], RTLD_NOW | RTLD_LOCAL) != NULL, @"load built application implementation");
    Class notice = NSClassFromString(@"Cerebro.ROBCopilotFilmingNotice");
    check(notice != Nil, @"load real destination class");
    __block BOOL announcementsEnabled = YES;
    __block BOOL configured = YES;
    method_setImplementation(class_getClassMethod(notice, NSSelectorFromString(@"enabled")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return announcementsEnabled; }));
    method_setImplementation(class_getClassMethod(notice, NSSelectorFromString(@"configured")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return configured; }));
    method_setImplementation(class_getClassMethod(notice, NSSelectorFromString(@"sendCue:completion:")),
                             imp_implementationWithBlock(^(id receiver, NSString *cue, void (^done)(BOOL)) {
        sent++; filingResult = [done copy];
    }));
    id controller = [[NSClassFromString(@"ROBMainViewController") alloc] init];
    check(controller != nil, @"load real controller");
    TestSpeech *speech = [TestSpeech new];
    speech.isLocalCopilotVoiceReady = YES;
    [controller setValue:speech forKey:@"speechBox"];

    // Keep the normal transcript logger from writing demonstration data to the user's history.
    method_setImplementation(class_getInstanceMethod([controller class], NSSelectorFromString(@"appendConversationText:fromUser:")),
                             imp_implementationWithBlock(^(id receiver, NSString *text, BOOL fromUser) {}));
    TestAI *ai = [TestAI new];
    [controller setValue:ai forKey:@"robAI"];
    Class faces = NSClassFromString(@"Cerebro.ROBFaceRecognitionService");
    check(faces != Nil, @"load legacy non-addressed transcript handler");
    method_setImplementation(class_getInstanceMethod(faces, NSSelectorFromString(@"noteConversationTranscript:")),
                             imp_implementationWithBlock(^BOOL(id receiver, NSString *text) { return NO; }));
    if (argc == 3 && strcmp(argv[2], "--recovered-question") == 0) {
        verifyRecoveredQuestion(controller, speech, ai);
        puts("Source-bound local question, answer readback, cancellation and ordinary final route passed.");
        fflush(stdout); _Exit(0);
    }
    if (argc == 3 && strcmp(argv[2], "--recovered-visitor-question") == 0) {
        verifyRecoveredVisitorQuestion(controller, speech, ai);
        puts("Recovered visitor question, greeting, freshness, source, local-only reply and playback revocation passed.");
        fflush(stdout); _Exit(0);
    }
    if (argc == 3 && strcmp(argv[2], "--wake-handoff") == 0) {
        verifyWakeHandoff(controller, speech, ai);
        puts("Native wake, missed follow-up, microphone failure and autonomous reply arbitration passed.");
        fflush(stdout); _Exit(0);
    }
    if (argc == 3 && strcmp(argv[2], "--visitor-reply") == 0) {
        verifyVisitorReply(controller, speech, ai);
        puts("Native visitor greeting, echo rejection, unaddressed weather, one-use handoff and cancellation passed.");
        fflush(stdout); _Exit(0);
    }
    if (argc == 3 && strcmp(argv[2], "--attention") == 0) {
        verifyRoomAttention(controller, speech, ai);
        puts("Built native wake, automatic attention, verbatim follow-up, source identity, recovered scene, background continuity and privacy closure passed.");
        fflush(stdout); _Exit(0);
    }
    [controller didRecognizeLocalMicrophoneText:@"Rob, what is your camera status?"];
    check(ai.count == 1 && !ai.image && [speech.utterance isEqual:@"Fixture reports camera offline."], @"ordinary spoken request and spoken result");
    [controller didRecognizeLocalMicrophoneText:@"Hey Robbie, share front camera and identify the can."];
    check(ai.count == 2 && ai.image, @"explicit opt-in attaches one image");
    [controller didRecognizeLocalMicrophoneText:@"ROB pick this up"];
    check(ai.count == 3 && !ai.image && [ai.command isEqual:@"ROB pick this up"], @"dynamic intent reaches Astra once, camera permission expires");
    [controller acceptLocalMicrophoneAuthorization:@"ROB approve stale words"];
    check(ai.count == 3 && !performed, @"stray approval never becomes a conversation");
    [controller didRecognizeLocalMicrophoneText:@"ROB"];
    [controller didRecognizeLocalMicrophoneText:@"Pick this up"];
    check(ai.count == 4 && [ai.command isEqual:@"Pick this up"], @"wake then request without repeating name");
    [controller acceptLocalMicrophoneAuthorization:@"ROB cancel"];
    check(ai.cancellations == 1 && [speech.utterance isEqual:@"Astra turn cancelled."], @"cancel turn by voice");
    __block NSString *desktopDraft;
    Class panel = NSClassFromString(@"Cerebro.ROBAstraCopilotWindow");
    check(panel != Nil, @"load desktop handoff");
    method_setImplementation(class_getClassMethod(panel, NSSelectorFromString(@"openDesktopDraft:completion:")),
                             imp_implementationWithBlock(^(id receiver, NSString *draft, void (^done)(BOOL)) {
        desktopDraft = draft; done(YES);
    }));
    [controller didRecognizeLocalMicrophoneText:@"Rob, open ChatGPT with read my draft"];
    check([desktopDraft isEqual:@"read my draft"] && ai.count == 4 && !performed, @"spoken desktop draft never enters robot tools");
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob, hey Rob."];
    check(ai.count == 4 && [speech.utterance isEqual:@"Listening."], @"repeated wake is a local acknowledgement");
    speech.delayReadback = YES;
    [controller didRecognizeLocalMicrophoneText:@"Read the camera status"];
    check(ai.count == 5 && [[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] == DBL_MAX, @"follow-up remains active while reply is speaking");
    speech.completion(YES); speech.delayReadback = NO;
    NSTimeInterval remaining = [[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] - NSProcessInfo.processInfo.systemUptime;
    check(remaining > 44 && remaining <= 45, @"45 seconds of idle time begins after the completed readback");
    [controller didRecognizeLocalMicrophoneText:@"What else is available"];
    check(ai.count == 6, @"multiple follow-ups require no wake word");
    [controller setValue:@(NSProcessInfo.processInfo.systemUptime - 1) forKey:@"copilotVoiceAttentionUntil"];
    [controller didRecognizeLocalMicrophoneText:@"Read the camera status"];
    check(ai.count == 6, @"silence expiry blocks subsequent nameless commands");
    ai.delayReply = YES;
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob, give me a status update"];
    check(ai.count == 7 && ai.reply && [[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] == DBL_MAX, @"direct wake and request stays active during model processing");
    [controller didRecognizeLocalMicrophoneText:@"stop listening"];
    ai.reply(@"late model callback"); ai.delayReply = NO;
    check(![[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] && [speech.utterance isEqual:@"Conversation closed."], @"privacy request closes, cancels model, and discards stale reply");
    [controller didRecognizeLocalMicrophoneText:@"Read the camera status"];
    check(ai.count == 7, @"conversation stays closed after late model reply");
    speech.delayReadback = YES;
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob"];
    void (^oldWakeCue)(BOOL) = speech.completion;
    [controller didRecognizeLocalMicrophoneText:@"end conversation"]; speech.delayReadback = NO;
    oldWakeCue(YES);
    check(![[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue], @"a stale speech completion cannot reopen a closed conversation");
    [controller didRecognizeLocalMicrophoneText:@"They mentioned Rob at lunch"];
    check(ai.count == 7, @"embedded names do not wake");
    [controller didRecognizeLocalMicrophoneText:@"R.O.B., repeat that"];
    check(ai.count == 8, @"punctuated spelling starts a new conversation");
    propose(controller);
    NSString *privacyChallenge = answer(controller);
    [controller didRecognizeLocalMicrophoneText:@"stop listening"];
    [controller acceptLocalMicrophoneAuthorization:privacyChallenge];
    check(!sent && !performed && replies == 1 && [lastStatus isEqual:@"cancelled"], @"privacy request revokes an outstanding motion challenge");
    propose(controller);
    NSString *first = answer(controller);
    check([speech.utterance.lowercaseString containsString:first.lowercaseString], @"hear generated action-bound phrase");
    [controller acceptLocalMicrophoneAuthorization:first];
    check(sent == 0 && performed == 0, @"pre-readback transcript ignored");
    speech.completion(YES);
    [controller acceptLocalMicrophoneAuthorization:first];
    check(sent == 1 && performed == 0, @"filing precedes action");
    [controller acceptLocalMicrophoneAuthorization:first];
    check(sent == 1, @"duplicate cannot resend");
    filingResult(YES);
    check(performed == 0 && [speech.utterance hasPrefix:@"Start filming now."], @"speak cue before motion");
    speech.completion(YES); speech.completion(YES);
    check(performed == 1 && replies == 0, @"exactly one simulated native dispatch");

    announcementsEnabled = NO;
    configured = NO;
    propose(controller);
    NSString *withoutNotice = answer(controller);
    check(!sent && !performed && [speech.utterance.lowercaseString containsString:withoutNotice.lowercaseString],
          @"disabling filming keeps the spoken challenge without a configured group");
    speech.completion(YES);
    speech.isLocalCopilotVoiceReady = NO;
    [controller acceptLocalMicrophoneAuthorization:withoutNotice];
    check(!performed && !sent, @"wait for Stop input after approval finalizes");
    speech.isLocalCopilotVoiceReady = YES;
    runForUptime(.2);
    [controller acceptLocalMicrophoneAuthorization:withoutNotice];
    check(performed == 1 && !sent && !replies, @"dispatch once after microphone rollover without filming");

    propose(controller); speech.completion(YES);
    speech.isLocalCopilotVoiceReady = NO;
    [controller acceptLocalMicrophoneAuthorization:answer(controller)];
    [controller acceptLocalMicrophoneAuthorization:@"ROB cancel"];
    speech.isLocalCopilotVoiceReady = YES;
    runForUptime(.2);
    check(!performed && !sent && replies == 1, @"spoken cancellation revokes the approval while the input restarts");
    announcementsEnabled = YES;
    propose(controller);
    check(!sent && !performed && [lastStatus isEqual:@"blocked"], @"opted-in announcements still require a verified group");
    configured = YES;
    for (NSString *invalid in @[first, @"yes", @"ROB approve different phrase", @"ROB cancel"]) {
        propose(controller); speech.completion(YES);
        [controller acceptLocalMicrophoneAuthorization:invalid];
        check(sent == 0 && performed == 0 && replies == 1 && [lastStatus isEqual:@"cancelled"], @"stale or wrong reply fails closed");
    }
    propose(controller); speech.completion(NO);
    check(!sent && !performed && [lastStatus isEqual:@"blocked"], @"interrupted spoken readback");
    propose(controller); speech.completion(YES); [controller acceptLocalMicrophoneAuthorization:answer(controller)]; filingResult(NO);
    check(!performed && replies == 1 && [lastStatus isEqual:@"blocked"], @"group unavailable");
    propose(controller); speech.completion(YES); [controller acceptLocalMicrophoneAuthorization:answer(controller)]; filingResult(YES); speech.completion(NO);
    check(!performed && [lastStatus isEqual:@"blocked"], @"cue interrupted");
    propose(controller); speech.completion(YES); [controller acceptLocalMicrophoneAuthorization:answer(controller)];
    [controller finishCopilotReview:[controller valueForKey:@"copilotReviewToken"] status:@"cancelled" detail:@"Fixture cancellation"];
    filingResult(YES);
    check(!performed && replies == 1, @"late group callback after cancellation");
    speech.isLocalCopilotVoiceReady = NO;
    propose(controller);
    check(!sent && !performed && [lastStatus isEqual:@"blocked"], @"no microphone");
    speech.isLocalCopilotVoiceReady = YES;
    propose(controller); speech.completion(YES);
    runForUptime(15.3);
    check(!sent && !performed && replies == 1 && [lastStatus isEqual:@"cancelled"], @"15 second expiry");
    [controller didRecognizeLocalMicrophoneText:@"Hey Rob"];
    check([controller valueForKey:@"copilotVoiceInteractionID"] != nil, @"wake starts an actual idle timer");
    runForUptime(45.3);
    check(![controller valueForKey:@"copilotVoiceInteractionID"] && ![[controller valueForKey:@"copilotVoiceAttentionUntil"] doubleValue] &&
          [voiceStatus() containsString:@"didn’t catch your request"], @"real idle timer explains the missed follow-up");
    verifyRoomAttention(controller, speech, ai);
    puts("Built Cerebro voice checks passed. Wake, repeated follow-ups, 45-second silence, privacy, cancellation, late callbacks, spoken review and expiry used local fixtures only.");
    fflush(stdout); _Exit(0);
} }
