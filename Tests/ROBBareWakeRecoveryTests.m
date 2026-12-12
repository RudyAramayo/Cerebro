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
- (BOOL)consumeRecoveredLocalVisitorQuestion:(NSString *)text;
- (void)speechRecognitionTask:(id)task didProcessAudioDuration:(NSTimeInterval)duration;
- (void)speechRecognitionTask:(id)task didHypothesizeTranscription:(id)word;
- (void)speechRecognitionTaskFinishedReadingAudio:(id)task;
- (void)speechRecognitionTask:(id)task didFinishRecognition:(id)result;
- (void)speechRecognitionTask:(id)task didFinishSuccessfully:(BOOL)success;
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

@interface VisitorListener : Listener
@property BOOL visitorWindow, allowRepeat;
@property NSUInteger visitorReplies, repeats;
@end
@implementation VisitorListener
- (BOOL)canRecoverLocalVisitorQuestionFromSpeechBox:(id)source { return self.visitorWindow; }
- (void)speechBox:(NSObject *)box didRecoverLocalVisitorQuestion:(NSString *)text {
    if ([box consumeRecoveredLocalConversationQuestion:text] || [box consumeRecoveredLocalVisitorQuestion:@"other question"] ||
        ![box consumeRecoveredLocalVisitorQuestion:text] || [box consumeRecoveredLocalVisitorQuestion:text]) abort();
    self.received = text;
    self.visitorReplies++;
}
- (BOOL)speechBoxRequestsLocalRepeat:(id)source {
    if (!self.allowRepeat) return NO;
    self.repeats++;
    return YES;
}
@end

@interface Endpoint : NSObject
@property NSUInteger ends, finishes;
@property (strong) NSError *error;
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
    VisitorListener *visitor = [VisitorListener new];
    [voice setValue:visitor forKey:@"delegate"];
    NSUInteger generation = 301;
    void (^reset)(NSString *, NSUInteger) = ^(NSString *text, NSUInteger token) {
        [voice setValue:@(token) forKey:@"recognitionGeneration"];
        [voice setValue:endpoint forKey:@"task"]; [voice setValue:endpoint forKey:@"speechRequest"];
        [voice setValue:endpoint forKey:@"lastFedLocalRequest"]; [voice setValue:nil forKey:@"endedLocalRequest"];
        [voice setValue:nil forKey:@"settledLocalQuestion"]; [voice setValue:nil forKey:@"settledLocalKind"];
        [voice setValue:text forKey:@"currentTextInput"];
        [voice setValue:@(NSProcessInfo.processInfo.systemUptime) forKey:@"lastCaptureBufferUptime"];
    };
    NSString *followUp = @"what is the meaning of life";
    reset(followUp, generation);
    [voice finishSettledLocalInputForGeneration:generation];
    visitor.visitorWindow = YES;
    check(![voice recoverSettledLocalQuestionForGeneration:generation reason:@"no_speech"], @"A newly opened visit did not capture old speech");
    reset(followUp, ++generation);
    [voice finishSettledLocalInputForGeneration:generation];
    visitor.visitorWindow = NO;
    check(![voice recoverSettledLocalQuestionForGeneration:generation reason:@"no_speech"], @"Visitor left during finalization");
    visitor.visitorWindow = YES;
    reset(followUp, ++generation);
    [voice finishSettledLocalInputForGeneration:generation];
    check([voice recoverSettledLocalQuestionForGeneration:generation reason:@"empty_final"] &&
          visitor.visitorReplies == 1 && !visitor.recoveredQuestions && !visitor.count && [visitor.received isEqual:followUp],
          @"Same live visitor gets exact unaddressed question through isolated one-shot");
    reset(@"Rob whats the meaning of", ++generation);
    [voice finishSettledLocalInputForGeneration:generation];
    visitor.allowRepeat = YES;
    check([voice recoverSettledLocalQuestionForGeneration:generation reason:@"no_speech"] && visitor.repeats == 1 &&
          !visitor.count && ![[voice valueForKey:@"deliveringLocalPowerWake"] boolValue], @"Incomplete named wording may ask only for a repeat");
    reset(@"Rob whats the", ++generation);
    [voice finishSettledLocalInputForGeneration:generation];
    check(![voice recoverSettledLocalQuestionForGeneration:generation reason:@"no_speech"] && visitor.repeats == 1, @"Repeat cue cooldown");
    for (NSString *prohibited in @[@"Rob move the arm", @"Rob when can you move an arm", @"Rob go to sleep", @"what is the meaning of"]) {
        reset(prohibited, ++generation); [voice finishSettledLocalInputForGeneration:generation];
        check(![voice recoverSettledLocalQuestionForGeneration:generation reason:@"no_speech"], @"Excluded/incomplete room speech never prompts");
    }
    reset(@"Rob whats the", ++generation);
    [voice finishSettledLocalInputForGeneration:generation];
    NSUInteger ends = endpoint.ends;
    Word *revision = recognition(@[question], NO).bestTranscription;
    [voice speechRecognitionTask:endpoint didHypothesizeTranscription:revision];
    check(![voice recoverTerminalLocalQuestion:nil generation:generation reason:@"empty_final"], @"New revision cannot be answered immediately");
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.4]];
    [voice setValue:@(NSProcessInfo.processInfo.systemUptime) forKey:@"lastCaptureBufferUptime"];
    check(endpoint.ends == ends && [voice recoverTerminalLocalQuestion:nil generation:generation reason:@"empty_final"] &&
          visitor.recoveredQuestions == 1 && visitor.repeats == 1 && [visitor.received isEqual:question],
          @"A later complete correction after endAudio can settle without closing the request twice");
    reset(@"Rob whats the", ++generation);
    [voice finishSettledLocalInputForGeneration:generation];
    [voice setValue:@(NSProcessInfo.processInfo.systemUptime-1.95) forKey:@"localInputEndedUptime"];
    [voice speechRecognitionTask:endpoint didHypothesizeTranscription:revision];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.4]];
    check(visitor.recoveredQuestions == 2 && [visitor.received isEqual:question],
          @"Settled revision uses the original audio-final grace and beats the stuck-request watchdog");
    reset(@"", ++generation);
    [voice setValue:@0 forKey:@"localDecodedSeconds"];
    Endpoint *retired = [Endpoint new];
    [voice speechRecognitionTask:retired didProcessAudioDuration:100];
    [voice speechRecognitionTask:endpoint didProcessAudioDuration:.625];
    [voice speechRecognitionTask:endpoint didProcessAudioDuration:.4];
    check(fabs([[voice valueForKey:@"localDecodedSeconds"] doubleValue]-.625)<.0001, @"Decoder receipt belongs to this task and never moves backward");
    [voice speechRecognitionTaskFinishedReadingAudio:retired];
    check(![voice valueForKey:@"endedLocalRequest"], @"Old Apple endpoint never closes next task");
    [voice speechRecognitionTaskFinishedReadingAudio:endpoint];
    check([voice valueForKey:@"endedLocalRequest"] == endpoint, @"Apple endpoint stops newer PCM reaching finished reader");
    NSUInteger priorRestarts = restarts;
    [voice speechRecognitionTask:retired didFinishRecognition:recognition(@[@"Rob stale words"], YES)];
    check(!visitor.count, @"An old delegate cannot deliver a final");
    [voice speechRecognitionTask:endpoint didFinishRecognition:recognition(@[question], YES)];
    check(visitor.count == 1 && [visitor.received isEqual:question] && restarts == priorRestarts, @"Real final enters ordinary lane before retiring task");
    [voice speechRecognitionTask:endpoint didFinishSuccessfully:YES];
    [voice speechRecognitionTask:endpoint didFinishSuccessfully:YES];
    check(visitor.count == 1 && restarts == priorRestarts+1, @"Finish rolls exactly once without losing the final");
    puts("PASS native SpeechBox endpoint: current-task audio decoding, authoritative final, stable named and visitor recovery, corrected endpoint, repeat cue, cancellation and duplicate gates.");
    return 0;
} }
