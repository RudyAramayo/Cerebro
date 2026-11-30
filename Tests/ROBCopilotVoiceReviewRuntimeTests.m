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
- (BOOL)acceptLocalMicrophoneAuthorization:(NSString *)text;
- (void)finishCopilotReview:(NSUUID *)token status:(NSString *)status detail:(NSString *)detail;
- (BOOL)openMicrophoneWindow;
- (NSString *)decisionFor:(NSString *)text;
- (instancetype)initWithAction:(NSString *)action;
@end

@interface TestSpeech : NSObject
@property BOOL isSpeaking;
@property BOOL assistantStatusInputSuppressed;
@property BOOL isLocalCopilotVoiceReady;
@property(copy) NSString *utterance;
@property(copy) void (^completion)(BOOL);
@end
@implementation TestSpeech
- (BOOL)sayCopilotCue:(NSString *)cue completion:(void (^)(BOOL))completion {
    self.utterance = cue;
    self.completion = completion;
    return YES;
}
- (BOOL)sayCopilotReadback:(NSString *)text completion:(void (^)(BOOL))completion {
    self.utterance = text;
    if (completion) { completion(YES); }
    return YES;
}
@end

@interface TestAI : NSObject
@property(copy) NSString *command;
@property BOOL image;
@property NSUInteger count, cancellations;
@end
@implementation TestAI
- (void)cancelCopilot { self.cancellations++; }
- (void)sendCopilotText:(NSString *)command includeFrontCamera:(BOOL)camera completion:(void (^)(NSString *))reply {
    self.command = command; self.image = camera; self.count++; reply(@"Fixture reports camera offline.");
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
int main(int argc, char **argv) { @autoreleasepool {
    check(argc == 2 && dlopen(argv[1], RTLD_NOW | RTLD_LOCAL) != NULL, @"load built application implementation");
    Class notice = NSClassFromString(@"Cerebro.ROBCopilotFilmingNotice");
    check(notice != Nil, @"load real destination class");
    method_setImplementation(class_getClassMethod(notice, NSSelectorFromString(@"configured")),
                             imp_implementationWithBlock(^BOOL(id receiver) { return YES; }));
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
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:15.3]];
    check(!sent && !performed && replies == 1 && [lastStatus isEqual:@"cancelled"], @"15 second expiry");
    puts("Built Cerebro voice review passed: completed dispatch, replay, mismatch, cancellation, cue failures, late callback, unavailable microphone and expiry. No hardware or Messages send.");
    fflush(stdout); _Exit(0);
} }
