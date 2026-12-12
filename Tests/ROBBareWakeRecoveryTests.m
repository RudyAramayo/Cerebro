// clang -fobjc-arc -framework Foundation ROBBareWakeRecoveryTests.m -o bare-wake-test
// bare-wake-test /path/to/Cerebro.app/Contents/MacOS/Cerebro.debug.dylib
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>

@interface NSObject (BareWakeTest)
- (BOOL)recoverListeningWakeFromResult:(id)result error:(NSError *)error generation:(NSUInteger)generation;
- (void)finishSettledLocalInputForGeneration:(NSUInteger)generation;
- (BOOL)recoverSettledLocalQuestionForGeneration:(NSUInteger)generation reason:(NSString *)reason;
- (BOOL)recoverTerminalLocalQuestion:(NSString *)terminalText generation:(NSUInteger)generation reason:(NSString *)reason;
- (BOOL)consumeRecoveredLocalConversationQuestion:(NSString *)text;
@end

// Match the read-only Speech framework properties used by the recognizer callback.
@interface Segment : NSObject
@property (copy) NSString *substring;
@end
@implementation Segment @end

@interface Word : NSObject
@property (copy) NSString *formattedString;
- (NSArray *)segments;
@end
@implementation Word
- (NSArray *)segments {
    NSMutableArray *segments = [NSMutableArray array];
    for (NSString *token in [self.formattedString componentsSeparatedByString:@" "]) {
        Segment *part = [Segment new]; part.substring = token; [segments addObject:part];
    }
    return segments;
}
@end


@interface Result : NSObject
@property BOOL isFinal;
@property (copy) NSArray<Word *> *transcriptions;
- (Word *)bestTranscription;
@end
@implementation Result
- (Word *)bestTranscription { return self.transcriptions.firstObject; }
@end

@interface Listener : NSObject
@property (copy) NSString *received;
@property NSInteger count;
@property NSInteger recoveredQuestions;
- (void)didRecognizeLocalMicrophoneText:(NSString *)text;
@end
@implementation Listener
- (void)didRecognizeLocalMicrophoneText:(NSString *)text { self.received = text; self.count++; }
- (void)speechBox:(NSObject *)box didRecoverLocalConversationQuestion:(NSString *)text {
    if (![box consumeRecoveredLocalConversationQuestion:text] || [box consumeRecoveredLocalConversationQuestion:text]) abort();
    self.received = text; self.recoveredQuestions++;
}
@end

@interface Endpoint : NSObject
@property NSUInteger ends, finishes;
@end
@implementation Endpoint
- (void)endAudio { self.ends++; }
- (void)finish { self.finishes++; }
- (void)cancel {}
@end

static NSUInteger restarts;
static void restartTestRecognizer(id self, SEL selector) { restarts++; }

static void check(BOOL condition, NSString *message) {
    if (!condition) { fprintf(stderr, "FAILED: %s\n", message.UTF8String); exit(1); }
}

static Result *recognition(NSArray<NSString *> *phrases, BOOL final) {
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *phrase in phrases) {
        Word *word = [Word new]; word.formattedString = phrase;
        [words addObject:word];
    }
    Result *result = [Result new]; result.isFinal = final; result.transcriptions = words;
    return result;
}

int main(int argc, char **argv) { @autoreleasepool {
    check(argc == 2 && dlopen(argv[1], RTLD_NOW | RTLD_LOCAL), @"load installed implementation");
    // Allocate without starting an audio engine or synthesizer.
    NSObject *box = [NSClassFromString(@"ROBSpeechBox") alloc];
    Listener *sink = [Listener new];
    NSObject *request = [NSObject new];
    [box setValue:sink forKey:@"delegate"];
    [box setValue:request forKey:@"speechRequest"];
    [box setValue:@51 forKey:@"recognitionGeneration"];
    Result *wake = recognition(@[@"Rod", @"Rob"], YES);
    check(![box recoverListeningWakeFromResult:wake error:nil generation:50], @"stale callback");
    for (NSString *flag in @[@"assistantStatusInputSuppressed", @"recognitionContainsSpeechOutput",
                              @"hologramRecordingOwnsMicrophone", @"isSpeaking"]) {
        [box setValue:@YES forKey:flag];
        check(![box recoverListeningWakeFromResult:wake error:nil generation:51], flag);
        [box setValue:@NO forKey:flag];
    }
    check(![box recoverListeningWakeFromResult:recognition(@[@"Rob", @"Rod"],YES) error:nil generation:51], @"normal final keeps existing routing");
    check(![box recoverListeningWakeFromResult:recognition(@[@"Rod", @"Rob"],NO) error:nil generation:51], @"unfinished recognition");
    check(![box recoverListeningWakeFromResult:recognition(@[@"Read me a book", @"Rob"],YES) error:nil generation:51], @"substantive sentence");
    check(![box recoverListeningWakeFromResult:recognition(@[@"Rod", @"Rob cameras off"],YES) error:nil generation:51], @"command alternative");
    check([box recoverListeningWakeFromResult:wake error:nil generation:51], @"one-word runner-up");
    check(![box recoverListeningWakeFromResult:wake error:nil generation:51], @"duplicate wake");
    [box setValue:@52 forKey:@"recognitionGeneration"];
    [box setValue:request forKey:@"endedLocalRequest"];
    [box setValue:@(NSProcessInfo.processInfo.systemUptime - 1.5) forKey:@"lastLocalPartialUptime"];
    NSError *noSpeech = [NSError errorWithDomain:@"kAFAssistantErrorDomain" code:1110 userInfo:nil];
    [box setValue:@"Rob go to sleep" forKey:@"currentTextInput"];
    check(![box recoverListeningWakeFromResult:nil error:noSpeech generation:52], @"never recover a lost command");
    [box setValue:@"Rob" forKey:@"currentTextInput"];
    check([box recoverListeningWakeFromResult:nil error:noSpeech generation:52], @"locally ended bare-name partial");
    check(sink.count == 2 && [sink.received isEqual:@"Rob"] && ![[box valueForKey:@"deliveringLocalPowerWake"] boolValue], @"only the local listening prompt");
    // Exercise the shipping endpoint and its bounded fallback with inert audio objects.
    Class testBox = objc_allocateClassPair(NSClassFromString(@"ROBSpeechBox"), "EndpointOnlySpeechBox", 0);
    class_addMethod(testBox, NSSelectorFromString(@"startRecognizer"), (IMP)restartTestRecognizer, "v@:");
    objc_registerClassPair(testBox);
    NSObject *voice = [testBox alloc];
    Endpoint *endpoint = [Endpoint new];
    [voice setValue:sink forKey:@"delegate"];
    [voice setValue:endpoint forKey:@"speechRequest"];
    [voice setValue:endpoint forKey:@"task"];
    [voice setValue:@91 forKey:@"recognitionGeneration"];
    [voice setValue:@(NSProcessInfo.processInfo.systemUptime) forKey:@"lastCaptureBufferUptime"];
    NSString *question = @"Rob, what's the meaning of life?";
    for (NSString *text in @[@"What's the meaning of life?", @"I asked Rob what is gravity",
                             @"Rob, what's the meaning of", @"Rob, what is your camera filming?",
                             @"Rob, why would you move the arm?", @"Rob, yes proceed", @"Rob, stop listening"]) {
        [voice setValue:nil forKey:@"endedLocalRequest"];
        [voice setValue:text forKey:@"currentTextInput"];
        [voice finishSettledLocalInputForGeneration:91];
        check(![voice recoverSettledLocalQuestionForGeneration:91 reason:@"no_speech"], @"Ambiguous partial was discarded");
    }
    [voice setValue:nil forKey:@"endedLocalRequest"];
    [voice setValue:question forKey:@"currentTextInput"];
    [voice finishSettledLocalInputForGeneration:91];
    check(endpoint.ends == 8 && endpoint.finishes == 8 && sink.recoveredQuestions == 0, @"endpoint requests true final before answering");
    check(![voice recoverSettledLocalQuestionForGeneration:90 reason:@"no_speech"], @"stale recognition session");
    [voice setValue:@2 forKey:@"captureGeneration"];
    check(![voice recoverSettledLocalQuestionForGeneration:91 reason:@"no_speech"], @"replaced input");
    [voice setValue:@0 forKey:@"captureGeneration"];
    for (NSString *flag in @[@"isSpeaking", @"recognitionContainsSpeechOutput", @"assistantStatusInputSuppressed", @"hologramRecordingOwnsMicrophone"]) {
        [voice setValue:@YES forKey:flag];
        check(![voice recoverSettledLocalQuestionForGeneration:91 reason:@"no_speech"], flag);
        [voice setValue:@NO forKey:flag];
    }
    [voice setValue:@"Rob, actually something else" forKey:@"currentTextInput"];
    check(![voice recoverSettledLocalQuestionForGeneration:91 reason:@"no_speech"], @"later correction overrides the snapshot");
    [voice setValue:question forKey:@"currentTextInput"];
    [voice setValue:@91 forKey:@"deliveredLocalFinalGeneration"];
    check(![voice recoverSettledLocalQuestionForGeneration:91 reason:@"no_speech"], @"a final wins the race");
    [voice setValue:@0 forKey:@"deliveredLocalFinalGeneration"];
    check([voice recoverSettledLocalQuestionForGeneration:91 reason:@"no_speech"], @"settled failed question reaches dedicated lane");
    check(![voice recoverSettledLocalQuestionForGeneration:91 reason:@"no_speech"] && sink.recoveredQuestions == 1, @"once only");
    check([sink.received isEqual:question] && sink.count == 2, @"recovery never enters the normal microphone-command delegate");
    [voice setValue:@92 forKey:@"recognitionGeneration"];
    [voice setValue:nil forKey:@"endedLocalRequest"];
    [voice setValue:question forKey:@"currentTextInput"];
    [voice finishSettledLocalInputForGeneration:92];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [voice setValue:@(NSProcessInfo.processInfo.systemUptime) forKey:@"lastCaptureBufferUptime"];
    });
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:2.4]];
    check(sink.recoveredQuestions == 2 && restarts == 1, @"missing final recovers once and restores listening");
    for (NSString *variant in @[@"ROB whats the meaning of life", @"Rob, what’s the meaning of life?", @"Hey Rob, what is the meaning of life?"]) {
        NSUInteger generation = [[voice valueForKey:@"recognitionGeneration"] unsignedIntegerValue] + 1;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        [voice setValue:@(generation) forKey:@"recognitionGeneration"];
        [voice setValue:endpoint forKey:@"speechRequest"]; [voice setValue:nil forKey:@"endedLocalRequest"];
        [voice setValue:endpoint forKey:@"lastFedLocalRequest"]; [voice setValue:nil forKey:@"settledLocalQuestion"];
        [voice setValue:variant forKey:@"currentTextInput"];
        [voice setValue:@(now) forKey:@"lastCaptureBufferUptime"];
        [voice setValue:@(now) forKey:@"lastLocalTextChangeUptime"];
        check(![voice recoverTerminalLocalQuestion:nil generation:generation reason:@"no_speech"], @"unfinished revision remains ineligible");
        [voice setValue:@(now-1.5) forKey:@"lastLocalTextChangeUptime"];
        [voice setValue:@(now) forKey:@"lastInputSignalUptime"];
        check(![voice recoverTerminalLocalQuestion:nil generation:generation reason:@"no_speech"], @"speaker is still talking");
        [voice setValue:@(now-0.7) forKey:@"lastInputSignalUptime"];
        check(![voice recoverTerminalLocalQuestion:@"new words" generation:generation reason:@"no_speech"], @"error with a conflicting hypothesis");
        check([voice recoverTerminalLocalQuestion:nil generation:generation reason:@"no_speech"] && [sink.received isEqual:variant],
              @"natural terminal no-speech error recovers exact stable wording");
    }
    puts("Bare wake and named question endpoint recovery passed against installed SpeechBox.");
    return 0;
} }
