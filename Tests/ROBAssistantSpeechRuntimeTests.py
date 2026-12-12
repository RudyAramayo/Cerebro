#!/usr/bin/env python3
"""Execute shipping assistant-speech methods with inert audio and input sinks."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / "Cerebro/ROBSpeechBox.m").read_text()


def method(marker):
    start = source.index(marker)
    opening = source.index("{", start)
    cursor, depth = opening + 1, 1
    while depth:
        depth += (source[cursor] == "{") - (source[cursor] == "}")
        cursor += 1
    return source[start:cursor]


methods = "\n".join(method(marker) for marker in [
    "- (void)sayIt:(NSString *)stringToSpeak completion:",
    "- (BOOL)sayAssistantStatus:(NSString *)text completion:",
    "- (BOOL)sayCopilotCue:(NSString *)text completion:",
    "- (void)noteQueuedConversationAnswer\n{",
    "- (BOOL)sayCopilotReadback:(NSString *)text completion:",
    "- (void)finishAssistantStatusInputSuppression\n{",
    "- (void)finishCopilotSpeechWhenReady:(NSUInteger)generation",
    "- (void)finishSpeechQueueIfIdle\n{",
    "- (void)cancelPendingSpeech\n{",
    "- (void)teardownSpeechRecognition\n{",
    "- (void)endLocalRecognitionInput\n{",
    "- (void)processCapturedMicrophoneBuffer:(AVAudioPCMBuffer *)buffer\n{",
    "- (void)processLocalRecognitionTranscript:(NSString *)transcription isFinal:(BOOL)isFinal generation:(NSUInteger)generation\n{",
    "- (BOOL)consumeLocalPriorityStop:(NSString *)transcription generation:(NSUInteger)generation\n{",
])
# Skip the private declaration and extract the implemented callback.
finish_start = source.index("- (void)finishSpeechEventForSynthesizer:", source.index("#pragma mark - AVSpeechSynthesizer delegate"))
saved = source
source = source[finish_start:]
methods += "\n" + method("- (void)finishSpeechEventForSynthesizer:")
source = saved
matcher = "\n".join(method(token) for token in (
    "NSUInteger ROBLocalWakePrefixLength(", "static NSString *ROBLocalPowerPhrase(", "NSString *ROBLocalPowerCommand(", "static BOOL ROBLocalSleepContinuation(", "BOOL ROBLocalConversationEndPhrase(", "BOOL ROBLocalSpeechContainsPriorityStop("))

fixture = r'''
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
__MATCHER__
@interface FixtureFormat:NSObject @property double sampleRate; @end
@implementation FixtureFormat @end
@interface AVAudioPCMBuffer:NSObject @property FixtureFormat *format; @property NSUInteger frameLength; @end
@implementation AVAudioPCMBuffer @end
@interface MockVoice:NSObject
@property NSString *language;
@end
@implementation MockVoice @end
@interface AVSpeechUtterance:NSObject
@property NSString *speechString;
@property MockVoice *voice;
+ (instancetype)speechUtteranceWithString:(NSString *)text;
@end
@implementation AVSpeechUtterance
+ (instancetype)speechUtteranceWithString:(NSString *)text {AVSpeechUtterance *v=[self new];v.speechString=text;return v;}
@end
enum {AVSpeechBoundaryImmediate=0};
@interface AVSpeechSynthesizer:NSObject
- (void)stopSpeakingAtBoundary:(NSInteger)boundary;
@end
@implementation AVSpeechSynthesizer
- (void)stopSpeakingAtBoundary:(NSInteger)boundary {}
@end
@interface Sink:NSObject
@property NSUInteger input,stop,approval,cloud,wake,appended;
@property BOOL acceptsAuthorization;
- (void)inputText:(NSString *)text;
- (void)didRecognizeLocalMicrophoneText:(NSString *)text;
- (BOOL)consumeFreshPowerWakeFromSpeechBox:(id)source;
- (void)speechBox:(id)box didRecognizeLocalPowerCommand:(NSString *)command;
- (void)didRecognizeLocalConversationEnd;
- (void)didRecognizeLocalPriorityStop:(NSString *)text;
- (BOOL)acceptLocalMicrophoneAuthorization:(NSString *)text;
- (BOOL)shouldFinalizeLocalMicrophoneAuthorization:(NSString *)text;
- (void)didCaptureAudioBuffer:(AVAudioPCMBuffer *)buffer;
- (void)didFinishProcessingSpeech;
- (void)appendAudioPCMBuffer:(AVAudioPCMBuffer *)buffer;
- (void)endAudio;
- (void)cancel;
@end
@implementation Sink
- (void)inputText:(NSString *)text {self.input++;}
- (void)didRecognizeLocalMicrophoneText:(NSString *)text {self.input++;}
- (BOOL)consumeFreshPowerWakeFromSpeechBox:(id)source { return NO; }
- (void)speechBox:(id)box didRecognizeLocalPowerCommand:(NSString *)command {}
- (void)didRecognizeLocalConversationEnd {}
- (void)didRecognizeLocalPriorityStop:(NSString *)text {self.stop++;}
- (BOOL)acceptLocalMicrophoneAuthorization:(NSString *)text {self.approval++;return self.acceptsAuthorization;}
- (BOOL)shouldFinalizeLocalMicrophoneAuthorization:(NSString *)text {return NO;}
- (void)didCaptureAudioBuffer:(AVAudioPCMBuffer *)buffer {self.cloud++;}
- (void)didFinishProcessingSpeech {self.wake++;}
- (void)appendAudioPCMBuffer:(AVAudioPCMBuffer *)buffer {self.appended++;}
- (void)endAudio {}
- (void)cancel {}
@end
@interface Box:NSObject
@property NSString *robsPersonalVoice;
- (void)sayIt:(NSString *)text completion:(void (^)(BOOL))done;
@property NSString *pendingLocalPowerCommand;
@property BOOL deliveringLocalPowerWake;
@property NSTimeInterval lastInputSignalUptime;
@property BOOL isSpeaking,isShuttingDown,hologramRecordingOwnsMicrophone,assistantStatusInputSuppressed;
@property BOOL copilotSpeechStopOnly,copilotSpeechFinished,fixedListeningAcknowledgement,nativeCameraFilmingCue;
@property BOOL isLocalCopilotVoiceReady;
@property(copy) void(^copilotSpeechCompletion)(BOOL);
@property BOOL assistantStatusResumeRecognition,microphoneTapInstalled,recognizerStartInProgress;
@property BOOL recognitionContainsSpeechOutput,speechQueueCancellationInProgress,localPriorityStopConsumed;
@property NSUInteger assistantStatusGeneration,recognitionGeneration,localPriorityStopRecognitionGeneration,restarts,deliveredLocalFinalGeneration;
@property Sink *delegate,*speechRequest,*task;
@property (weak) Sink *endedLocalRequest, *lastFedLocalRequest;
@property NSTimeInterval localSubmittedSeconds, lastLocalBufferUptime, localInputEndedUptime;
@property NSUInteger captureGeneration;
#define SFSpeechAudioBufferRecognitionRequest Sink
#define SFSpeechRecognitionTask Sink
@property NSString *currentTextInput;
@property NSTimer *debounceSpeechInputTimer;
@property NSMutableArray *pendingSpeechUtterances;
@property (weak) AVSpeechUtterance *lastConversationAnswer;
@property NSUInteger answerSequence;
@property NSTimeInterval answerQueuedUptime, answerEndedUptime;
@property (copy) NSString *answerState;
@property NSMapTable *utteranceCompletions;
@property AVSpeechSynthesizer *avSpeechSynthesizer;
- (BOOL)sayAssistantStatus:(NSString *)text completion:(void(^)(BOOL))completion;
- (void)finishAssistantStatusInputSuppression;
- (void)finishCopilotSpeechWhenReady:(NSUInteger)generation deadline:(NSTimeInterval)deadline completion:(void (^)(BOOL))completion;
- (void)finishSpeechQueueIfIdle;
- (void)cancelPendingSpeech;
- (void)startRecognizer;
- (void)enqueueSpeechUtterance:(AVSpeechUtterance *)utterance;
- (id)voiceForText:(NSString *)text;
- (void)teardownSpeechRecognition;
- (void)finishSpeechEventForSynthesizer:(AVSpeechSynthesizer *)s utterance:(AVSpeechUtterance *)u finished:(BOOL)finished;
@end
@implementation Box
- (void)finishSettledLocalInputForGeneration:(NSUInteger)generation { [self endLocalRecognitionInput]; }
- (instancetype)init {if((self=[super init])) {self.delegate=[Sink new];self.speechRequest=[Sink new];self.task=[Sink new];
 self.pendingSpeechUtterances=[NSMutableArray array];self.utteranceCompletions=[NSMapTable strongToStrongObjectsMapTable];
 self.avSpeechSynthesizer=[AVSpeechSynthesizer new];self.microphoneTapInstalled=YES;}return self;}
- (void)startRecognizer {self.restarts++;self.speechRequest=[Sink new];self.task=[Sink new];self.isLocalCopilotVoiceReady=YES;}
- (void)enqueueSpeechUtterance:(AVSpeechUtterance *)utterance {self.isSpeaking=YES;[self.pendingSpeechUtterances addObject:utterance];}
- (id)voiceForText:(NSString *)text {return nil;}
__METHODS__
@end
static NSUInteger checks=0;
#define CHECK(v) do {checks++;if(!(v)){NSLog(@"FAIL line %d",__LINE__);exit(1);}}while(0)
static void pump(double seconds) {NSDate *end=[NSDate dateWithTimeIntervalSinceNow:seconds];
 while(end.timeIntervalSinceNow>0) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];}
int main(){@autoreleasepool{
 Box *receipt=[Box new];
 CHECK([receipt sayCopilotReadback:@"An isolated answer." completion:nil]);
 [receipt noteQueuedConversationAnswer]; [receipt noteQueuedConversationAnswer];
 CHECK(receipt.answerSequence==1 && [receipt.answerState isEqual:@"queued"] && receipt.answerQueuedUptime>0);
 AVSpeechUtterance *tracked=receipt.pendingSpeechUtterances.lastObject;
 [receipt finishSpeechEventForSynthesizer:receipt.avSpeechSynthesizer utterance:[AVSpeechUtterance new] finished:YES];
 CHECK(receipt.answerEndedUptime==0);
 [receipt finishSpeechEventForSynthesizer:receipt.avSpeechSynthesizer utterance:tracked finished:YES];
 CHECK([receipt.answerState isEqual:@"finished"] && receipt.answerEndedUptime>=receipt.answerQueuedUptime);
 AVSpeechUtterance *cancelledAnswer=[AVSpeechUtterance new];
 [receipt enqueueSpeechUtterance:cancelledAnswer]; [receipt noteQueuedConversationAnswer];
 [receipt finishSpeechEventForSynthesizer:receipt.avSpeechSynthesizer utterance:cancelledAnswer finished:NO];
 CHECK(receipt.answerSequence==2 && [receipt.answerState isEqual:@"cancelled"] && receipt.answerEndedUptime>0);
 Box *overlap=[Box new]; [overlap sayIt:@"Hold requested." completion:nil];
 pump(.05); CHECK(overlap.isSpeaking && overlap.pendingSpeechUtterances.count==1);
 CHECK(![overlap sayCopilotReadback:@"Cameras are off. Mac sleep deferred." completion:nil]);
 Box *b=[Box new]; AVAudioPCMBuffer *mic=[AVAudioPCMBuffer new];
 b.recognitionGeneration=10;
 [b processLocalRecognitionTranscript:@"ordinary words" isFinal:NO generation:10];
 NSTimer *oldTimer=b.debounceSpeechInputTimer;
 __block NSUInteger completed=0,cancelled=0;
 CHECK([b sayAssistantStatus:@"Stop is a quoted status, yes proceed." completion:^(BOOL ok){if(ok)completed++;else cancelled++;}]);
 CHECK(b.assistantStatusInputSuppressed && b.speechRequest==nil && b.task==nil && !oldTimer.valid);
 [oldTimer fire];
 [b processLocalRecognitionTranscript:@"stop" isFinal:YES generation:10];
 [b processLocalRecognitionTranscript:@"yes proceed" isFinal:YES generation:b.recognitionGeneration];
 [b processCapturedMicrophoneBuffer:mic];
 CHECK(b.delegate.stop==0 && b.delegate.approval==0 && b.delegate.input==0 && b.delegate.cloud==0);
 AVSpeechUtterance *first=b.pendingSpeechUtterances.firstObject;
 [b finishSpeechEventForSynthesizer:b.avSpeechSynthesizer utterance:first finished:YES];pump(0.1);
 CHECK(completed==1 && b.assistantStatusInputSuppressed && b.restarts==0);
 // New status during the old acoustic tail must invalidate the old resume.
 CHECK([b sayAssistantStatus:@"Second status" completion:^(BOOL ok){if(ok)completed++;else cancelled++;}]);
 pump(0.5);CHECK(b.assistantStatusInputSuppressed && b.restarts==0);
 [b cancelPendingSpeech];pump(0.1);
 CHECK(cancelled==1 && b.assistantStatusInputSuppressed);
 pump(0.5);CHECK(!b.assistantStatusInputSuppressed && b.restarts==1 && b.delegate.wake==0);
 [b processCapturedMicrophoneBuffer:mic];CHECK(b.delegate.cloud==1 && b.speechRequest.appended==1);
 // Normal robot speech still permits local priority Stop and mutes cloud.
 b.isSpeaking=YES;[b processLocalRecognitionTranscript:@"stop" isFinal:NO generation:b.recognitionGeneration];
 CHECK(b.delegate.stop==1);
 Box *silent=[Box new];silent.microphoneTapInstalled=NO;
 CHECK([silent sayAssistantStatus:@"No microphone preference changes" completion:nil]);
 [silent cancelPendingSpeech];pump(0.6);CHECK(silent.restarts==0 && !silent.assistantStatusInputSuppressed && silent.delegate.wake==0);
 Box *shutdown=[Box new];CHECK([shutdown sayAssistantStatus:@"Shutdown" completion:nil]);
 [shutdown cancelPendingSpeech];pump(0.1);shutdown.isShuttingDown=YES;pump(0.5);CHECK(shutdown.restarts==0);
 Box *busy=[Box new];[busy enqueueSpeechUtterance:[AVSpeechUtterance speechUtteranceWithString:@"Ordinary response"]];
 CHECK(![busy sayAssistantStatus:@"Do not interrupt" completion:nil] && !busy.assistantStatusInputSuppressed);
 [busy cancelPendingSpeech];pump(0.1);CHECK(busy.delegate.wake==1);
 busy.hologramRecordingOwnsMicrophone=YES;CHECK(![busy sayAssistantStatus:@"Reject recording" completion:nil]);
 Box *voice=[Box new];voice.recognitionGeneration=4;
 CHECK(![voice sayCopilotCue:@"Please say Stop." completion:nil]);
 __block NSUInteger replies=0;
 CHECK([voice sayCopilotReadback:@"Wait for the check. Do not move. Then stop." completion:^(BOOL ok){if(ok) replies++;}]);
 AVSpeechUtterance *spoken=voice.pendingSpeechUtterances.lastObject;
 CHECK([spoken.speechString isEqual:@"pause for the check. remain still. Then halt."]);
 CHECK(![voice sayAssistantStatus:@"another announcement" completion:nil]);
 [voice processCapturedMicrophoneBuffer:mic];
 CHECK(voice.speechRequest.appended==1 && voice.delegate.cloud==0);
 [voice processLocalRecognitionTranscript:@"approve now" isFinal:YES generation:4];
 CHECK(voice.delegate.approval==0 && voice.delegate.input==0);
 [voice processLocalRecognitionTranscript:@"ROB stop" isFinal:NO generation:4];
 CHECK(voice.delegate.stop==1);
 [voice finishSpeechEventForSynthesizer:voice.avSpeechSynthesizer utterance:spoken finished:YES];pump(.1);
 CHECK(replies==0 && voice.assistantStatusInputSuppressed);
 voice.recognitionGeneration=5;
 [voice processLocalRecognitionTranscript:@"yes proceed" isFinal:YES generation:5];
 CHECK(voice.delegate.approval==0);
 [voice processLocalRecognitionTranscript:@"wait" isFinal:NO generation:5];
 CHECK(voice.delegate.stop==2);
 pump(.5);CHECK(replies==1 && !voice.copilotSpeechStopOnly && voice.restarts==1);
 [voice processLocalRecognitionTranscript:@"yes proceed" isFinal:YES generation:5];
 CHECK(voice.delegate.approval==0);
 [voice processLocalRecognitionTranscript:@"pick up the can" isFinal:NO generation:voice.recognitionGeneration];
 voice.lastInputSignalUptime=NSProcessInfo.processInfo.systemUptime;
 [voice.debounceSpeechInputTimer fire];
 CHECK(voice.delegate.input==0 && voice.endedLocalRequest!=voice.speechRequest && voice.debounceSpeechInputTimer.valid);
 voice.lastInputSignalUptime-=0.6;
 [voice.debounceSpeechInputTimer fire];
 CHECK(voice.delegate.input==0 && voice.endedLocalRequest==voice.speechRequest && !voice.debounceSpeechInputTimer.valid);
 [voice processLocalRecognitionTranscript:@"only describe the can" isFinal:YES generation:voice.recognitionGeneration];
 [voice processLocalRecognitionTranscript:@"only describe the can" isFinal:YES generation:voice.recognitionGeneration];
 CHECK(voice.delegate.input==1 && voice.delegate.approval==1);
 NSLog(@"PASS %lu assistant speech checks: both input sinks, stale transcripts, cancellation, overlapping tails, wake state and normal Stop; inert audio only",(unsigned long)checks);
 return 0;
}}
'''.replace("__MATCHER__", matcher).replace("__METHODS__", methods)
with tempfile.TemporaryDirectory(prefix="rob-assistant-speech-", dir="/private/tmp") as directory:
    path = Path(directory)
    (path / "fixture.m").write_text(fixture)
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-fblocks", "-framework", "Foundation",
                    str(path / "fixture.m"), "-o", str(path / "fixture")], check=True)
    subprocess.run([str(path / "fixture")], check=True)
