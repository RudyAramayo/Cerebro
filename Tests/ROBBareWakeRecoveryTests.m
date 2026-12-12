// clang -fobjc-arc -framework Foundation ROBBareWakeRecoveryTests.m -o bare-wake-test
// bare-wake-test /path/to/Cerebro.app/Contents/MacOS/Cerebro.debug.dylib
#import <Foundation/Foundation.h>
#import <dlfcn.h>

@interface NSObject (BareWakeTest)
- (BOOL)recoverListeningWakeFromResult:(id)result error:(NSError *)error generation:(NSUInteger)generation;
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
- (void)didRecognizeLocalMicrophoneText:(NSString *)text;
@end
@implementation Listener
- (void)didRecognizeLocalMicrophoneText:(NSString *)text { self.received = text; self.count++; }
@end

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
    puts("Bare-name recognition passed against installed SpeechBox.");
    return 0;
} }
