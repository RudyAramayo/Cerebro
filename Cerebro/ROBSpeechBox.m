//
//  SpeechBox.m
//  Cerebro
//
//  Created by Rob Makina on 1/2/18.
//  Copyright © 2018 Rob Makina. All rights reserved.
//

#import "ROBSpeechBox.h"
#import "ROBMainViewController.h"
#import "ROBSpeechLanguageDetector.h"

//Emotions: 'anger', 'joy', 'neutral', 'sadness', 'fear'
#define anger @"anger"
#define joy @"joy"
#define neutral @"neutral"
#define sadness @"sadness"
#define fear @"fear"

@import Speech;
@import AVFoundation;

NSString * const ROBEnglishVoiceIdentifierDefaultsKey = @"ROBEnglishVoiceIdentifier";
NSString * const ROBJapaneseVoiceIdentifierDefaultsKey = @"ROBJapaneseVoiceIdentifier";
NSString * const ROBSpanishVoiceIdentifierDefaultsKey = @"ROBSpanishVoiceIdentifier";
NSString * const ROBChineseVoiceIdentifierDefaultsKey = @"ROBChineseVoiceIdentifier";
NSString * const ROBSpeechVoicePreferencesDidChangeNotification = @"ROBSpeechVoicePreferencesDidChange";
NSString * const ROBSpeechAcknowledgementPhraseDefaultsKey = @"ROBSpokenAcknowledgementPhrase";
NSString * const ROBDefaultSpeechAcknowledgementPhrase = @"I hear you.";

// Meter the loudest input channel without retaining the samples. Multi-channel USB
// devices can carry their microphone signal on a channel other than the first.
static double ROBLocalInputRMSDBFS(AVAudioPCMBuffer *buffer)
{
    AVAudioFormat *format = buffer.format;
    AVAudioFrameCount frames = buffer.frameLength;
    AVAudioCommonFormat commonFormat = format.commonFormat;
    if (!frames || !format.channelCount) return NAN;
    const AudioBufferList *list = buffer.audioBufferList;
    double loudestMeanSquare = 0;
    for (UInt32 i = 0; i < list->mNumberBuffers; i++) {
        const AudioBuffer audio = list->mBuffers[i];
        if (!audio.mData || !audio.mNumberChannels) return NAN;
        for (UInt32 channel = 0; channel < audio.mNumberChannels; channel++) {
            double sum = 0;
            for (AVAudioFrameCount frame = 0; frame < frames; frame++) {
                size_t index = (size_t)frame * audio.mNumberChannels + channel;
                double sample;
                switch (commonFormat) {
                    case AVAudioPCMFormatFloat32: sample = ((const float *)audio.mData)[index]; break;
                    case AVAudioPCMFormatFloat64: sample = ((const double *)audio.mData)[index]; break;
                    case AVAudioPCMFormatInt16: sample = ((const int16_t *)audio.mData)[index] / 32768.; break;
                    case AVAudioPCMFormatInt32: sample = ((const int32_t *)audio.mData)[index] / 2147483648.; break;
                    default: return NAN;
                }
                sum += sample * sample;
            }
            loudestMeanSquare = fmax(loudestMeanSquare, sum / frames);
        }
    }
    return fmax(-120., 10. * log10(loudestMeanSquare));
}

static NSNumber *ROBLocalAgeMilliseconds(NSTimeInterval now, NSTimeInterval timestamp)
{
    return timestamp > 0 ? @(llround(fmax(0, now - timestamp) * 1000)) : @(-1);
}

NSUInteger ROBLocalWakePrefixLength(NSString *transcript)
{
    if (!transcript.length) { return NSNotFound; }
    // Apple can transcribe "Rob, Rob" or "Hey Rob, hey Rob" in one recognition result.
    // Anchor to the start so a discussion about Rob does not open the microphone to Astra.
    static NSRegularExpression *address;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *separators = @"[\\s\\p{P}]*";
        NSString *name = @"(?:robb?ie|robb?y|robot|robb?|r[ .]+o[ .]+b)";
        NSString *pattern = [NSString stringWithFormat:@"^%@(?:(?:hey\\b%@)?%@\\b%@)+", separators, separators, name, separators];
        address = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSRange match = [address rangeOfFirstMatchInString:transcript options:0 range:NSMakeRange(0, transcript.length)];
    return match.location == NSNotFound ? NSNotFound : NSMaxRange(match);
}

static BOOL ROBLocalBareWake(NSString *text)
{
    return text.length > 0 && ROBLocalWakePrefixLength(text) == text.length;
}

// The body is shared by explicit names and current, controller-verified visitors.
static NSString *ROBLocalQuestionKind(NSString *text)
{
    if (!text.length || text.length > 400 || ROBLocalSpeechContainsPriorityStop(text) || ROBLocalConversationEndPhrase(text)) return @"excluded";
    NSUInteger prefix = ROBLocalWakePrefixLength(text);
    if (prefix == text.length) return @"bare_name";
    NSString *body = [[text substringFromIndex:prefix == NSNotFound ? 0 : prefix].lowercaseString stringByReplacingOccurrencesOfString:@"’" withString:@"'"];
    // On-device dictation can return "whats" as one token, including after an exact name.
    body = [body stringByReplacingOccurrencesOfString:@"^(what|where|who|how|when|why)s\\b"
                                            withString:@"$1 is" options:NSRegularExpressionSearch range:NSMakeRange(0, body.length)];
    NSArray<NSString *> *words = [[body componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    static NSSet *questionWords, *verbs, *incompleteEndings, *actions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        questionWords = [NSSet setWithArray:[@"what why who where when which whose how" componentsSeparatedByString:@" "]];
        verbs = [NSSet setWithArray:[@"s re is are was were do does did can could has have will would" componentsSeparatedByString:@" "]];
        incompleteEndings = [NSSet setWithArray:[@"a an the of and or to in at on for with from my your is are was were be do does did have has s re" componentsSeparatedByString:@" "]];
        actions = [NSSet setWithArray:[@"approve approval authorize confirm proceed cancel stop sleep close conversation record recording camera cameras film filming send share open enable disable move turn walk look grab pick grip release lift rotate laser arm arms motor servo execute run" componentsSeparatedByString:@" "]];
    });
    if (!words.count || ![questionWords containsObject:words.firstObject] || [actions intersectsSet:[NSSet setWithArray:words]]) return @"excluded";
    if (words.count < 3 || [incompleteEndings containsObject:words.lastObject]) return @"incomplete_question";
    for (NSUInteger i = 1; i < MIN(words.count - 1, 5U); i++) {
        if ([verbs containsObject:words[i]]) return @"complete_question";
    }
    return @"incomplete_question";
}

static NSString *ROBLocalPowerPhrase(NSString *transcript)
{
    if (!transcript.length || transcript.length > 80) return nil;
    static NSRegularExpression *grammar;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Do not strip quotations, questions, narration or other words before matching.
        grammar = [NSRegularExpression regularExpressionWithPattern:
            @"\\A\\h*(?:hey(?:\\h*,\\h*|\\h+))?rob(?:(?:\\h*[,!.]\\h*|\\h+)(?:(go\\h*to\\h+sleep)|cameras\\h+(off|on))\\h*[.!]?|\\h*[,!.]?)\\h*\\z"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSTextCheckingResult *match = [grammar firstMatchInString:transcript options:0 range:NSMakeRange(0, transcript.length)];
    if (!match) return nil;
    if ([match rangeAtIndex:1].location != NSNotFound) return @"sleep";
    if ([match rangeAtIndex:2].location == NSNotFound) return @"wake";
    NSString *state = [transcript substringWithRange:[match rangeAtIndex:2]].lowercaseString;
    return [state isEqual:@"off"] ? @"cameras_off" : @"cameras_on";
}

NSString *ROBLocalPowerCommand(NSString *transcript)
{
    NSString *phrase = ROBLocalPowerPhrase(transcript);
    return [phrase isEqual:@"wake"] ? nil : phrase;
}

static BOOL ROBLocalSleepContinuation(NSString *transcript)
{
    return transcript.length && transcript.length <= 72 &&
        [ROBLocalPowerCommand([@"Rob, " stringByAppendingString:transcript]) isEqual:@"sleep"];
}

BOOL ROBLocalConversationEndPhrase(NSString *transcript)
{
    if (!transcript.length || ROBLocalPowerCommand(transcript)) { return NO; }
    NSUInteger prefix = ROBLocalWakePrefixLength(transcript);
    NSString *body = prefix == NSNotFound ? transcript : [transcript substringFromIndex:prefix];
    NSArray *words = [[body.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    NSString *normalized = [words componentsJoinedByString:@" "];
    if ([normalized isEqual:@"stop listening"] || [normalized isEqual:@"end conversation"] ||
        [normalized isEqual:@"end this conversation"]) { return YES; }

    // An explicit sleep request closes the conversation locally. Quoted or narrated words stay conversational.
    if ([transcript rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"\"'“”‘’«»"]].location != NSNotFound) {
        return NO;
    }
    static NSRegularExpression *sleepDirective;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sleepDirective = [NSRegularExpression regularExpressionWithPattern:
            @"^(?:no )?(?:please )?(?:(?:can|could|will|would) you )?(?:please )?go ?to sleep(?: now)?(?: please)?$"
            options:0 error:nil];
    });
    return [sleepDirective firstMatchInString:normalized options:0 range:NSMakeRange(0, normalized.length)] != nil;
}

BOOL ROBLocalSpeechContainsPriorityStop(NSString *transcript)
{
    NSString *normalized = [[transcript lowercaseString] stringByReplacingOccurrencesOfString:@"’" withString:@"'"];
    NSArray<NSString *> *parts = [normalized componentsSeparatedByCharactersInSet:
        [[NSCharacterSet alphanumericCharacterSet] invertedSet]];
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    for (NSString *part in parts) { if (part.length > 0) { [tokens addObject:part]; } }
    if ([tokens containsObject:@"stop"] || [tokens containsObject:@"wait"]) { return YES; }
    NSString *words = [NSString stringWithFormat:@" %@ ", [tokens componentsJoinedByString:@" "]];
    return [words containsString:@" do not move "] || [words containsString:@" don t move "] ||
        [words containsString:@" dont move "];
}

NSArray<NSString *> *ROBResolvedSpeechAcknowledgementPhrases(void)
{
    id storedValue = [[NSUserDefaults standardUserDefaults]
        objectForKey:ROBSpeechAcknowledgementPhraseDefaultsKey];
    if (![storedValue isKindOfClass:[NSString class]]) {
        return @[ROBDefaultSpeechAcknowledgementPhrase];
    }

    NSMutableArray<NSString *> *phrases = [NSMutableArray array];
    NSArray<NSString *> *lines = [(NSString *)storedValue
        componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    for (NSString *line in lines) {
        NSString *trimmed = [line
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (trimmed.length > 0 && ![phrases containsObject:trimmed]) {
            [phrases addObject:trimmed];
        }
    }
    return phrases.count > 0 ? [phrases copy] : @[ROBDefaultSpeechAcknowledgementPhrase];
}

NSString *ROBResolvedSpeechAcknowledgementPhrase(void)
{
    NSArray<NSString *> *phrases = ROBResolvedSpeechAcknowledgementPhrases();
    // Randomize each acknowledgement while avoiding an immediate repeat when
    // at least two distinct configured phrases are available.
    static NSString *previousPhrase = nil;
    @synchronized ([ROBSpeechBox class]) {
        if (phrases.count == 1) {
            previousPhrase = phrases.firstObject;
            return previousPhrase;
        }
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        for (NSString *phrase in phrases) {
            if (![phrase isEqualToString:previousPhrase]) {
                [candidates addObject:phrase];
            }
        }
        if (candidates.count == 0) {
            [candidates addObjectsFromArray:phrases];
        }
        NSString *selected = candidates[arc4random_uniform((uint32_t)candidates.count)];
        previousPhrase = selected;
        return selected;
    }
}

@interface ROBSpeechBox() <AVSpeechSynthesizerDelegate, SFSpeechRecognizerDelegate, SFSpeechRecognitionTaskDelegate, AVCaptureAudioDataOutputSampleBufferDelegate>

@property (nonatomic, strong) AVSpeechSynthesizer *avSpeechSynthesizer;
@property (nonatomic, strong) NSMapTable<AVSpeechUtterance *, id> *utteranceCompletions;
@property (nonatomic, strong) NSMutableArray<AVSpeechUtterance *> *pendingSpeechUtterances;
@property (nonatomic, weak) AVSpeechUtterance *lastConversationAnswer;
@property (nonatomic) NSUInteger answerSequence;
@property (nonatomic) NSTimeInterval answerQueuedUptime, answerEndedUptime;
@property (nonatomic, copy) NSString *answerState;

//new properties
@property (nonatomic, strong) AVCaptureSession *capture;
@property (nonatomic, strong) SFSpeechRecognizer *speechRecognizer;
@property (atomic, strong) SFSpeechAudioBufferRecognitionRequest *speechRequest;
@property (atomic, weak) SFSpeechAudioBufferRecognitionRequest *lastFedLocalRequest;
@property (atomic, weak) SFSpeechAudioBufferRecognitionRequest *endedLocalRequest;
@property (atomic, assign) NSTimeInterval lastLocalBufferUptime;
@property (atomic, assign) NSTimeInterval lastCaptureBufferUptime;
@property (atomic, assign) double lastCaptureDBFS;
@property (atomic, assign) NSTimeInterval lastInputSignalUptime, lastInputVariationUptime;
@property (nonatomic) NSTimeInterval decoderSignalWatchUptime;
@property (nonatomic) NSTimeInterval lastLocalPartialUptime, lastLocalFinalUptime, lastAddressedFinalUptime, lastLocalErrorUptime;
@property (nonatomic) NSTimeInterval lastRecoveredWakeUptime;
@property (nonatomic) NSTimeInterval localTaskStartUptime, localDecoderActivityUptime, localDecodedSeconds;
@property (nonatomic) NSTimeInterval lastStalledDecoderRepairUptime;
@property (nonatomic) NSUInteger stalledDecoderRepairs;
@property (atomic) NSTimeInterval localSubmittedSeconds;
@property (atomic) double captureSampleRate;
@property (atomic) NSUInteger captureChannelCount;
@property (nonatomic) NSTimeInterval lastLocalTextChangeUptime, lastLocalEndpointUptime, lastRecoveredQuestionUptime;
@property (nonatomic) NSTimeInterval localInputEndedUptime;
@property (nonatomic) NSUInteger endpointCaptureGeneration, localQuestionRecoveryCount;
@property (nonatomic, copy) NSString *settledLocalQuestion, *pendingRecoveredLocalQuestion;
@property (nonatomic, copy) NSString *lastLocalPartialKind, *lastQuestionRecoveryReason, *lastLocalEndpointDecision;
@property (nonatomic, copy) NSString *lastQuestionRecoveryScope, *settledLocalKind;
@property (nonatomic) BOOL pendingRecoveredQuestionIsVisitor, hadLocalVisitorWindowAtFirstWords;
@property (nonatomic) NSUInteger localVisitorWindowSnapshotGeneration;
@property (nonatomic) NSTimeInterval lastLocalRepeatUptime;
@property (nonatomic, copy) NSString *lastLocalFinalKind, *lastLocalErrorDomain;
@property (nonatomic) NSInteger lastLocalErrorCode;
@property (atomic, assign) NSUInteger captureGeneration;
@property (nonatomic, strong) NSTimer *inputHealthTimer;
@property (nonatomic, assign) NSTimeInterval inputUnhealthySince;
@property (nonatomic, assign) NSTimeInterval nextInputRepairUptime;
@property (nonatomic, assign) NSUInteger inputRepairAttempts;
@property (nonatomic, strong) SFSpeechRecognitionTask *task;
@property (nonatomic, strong) AVAudioEngine *audioEngine;


@property (readwrite, retain) NSMutableArray *localeArray;
@property (readwrite, assign) int selectedLocaleIndex;
@property (readwrite, retain) NSTimer *debounceSpeechInputTimer;
@property (readwrite, retain) NSString *currentTextInput;
@property (readwrite, retain) NSString *robsPersonalVoice;
@property (readwrite, retain) NSString *robsDefaultVoiceIdentifier;
@property (readwrite, retain) AVSpeechSynthesisVoice *robsDefaultVoice;
@property (readwrite, retain) AVSpeechSynthesisVoice *japaneseVoice;
@property (readwrite, retain) AVSpeechSynthesisVoice *spanishVoice;
@property (readwrite, retain) AVSpeechSynthesisVoice *chineseVoice;
// This must not be named outputLanguage: that property's generated setter
// would collide with the public -setOutputLanguage: method below.
@property (readwrite, copy) NSString *currentOutputLanguage;
@property (nonatomic, assign) BOOL microphoneTapInstalled;
@property (nonatomic, assign) BOOL recognizerStartInProgress;
@property (nonatomic, assign) BOOL speechAuthorizationInFlight;
@property (nonatomic, assign) BOOL requestedInitialSpeechAuthorization;
@property (nonatomic, copy) void (^voiceSetupCompletion)(SFSpeechRecognizerAuthorizationStatus);
@property (nonatomic, assign) BOOL recognizerRestartScheduled;
@property (nonatomic, assign) BOOL localRecognitionUnavailable;
@property (nonatomic, assign) BOOL speechQueueCancellationInProgress;
@property (nonatomic, assign) BOOL isShuttingDown;
@property (nonatomic, assign) NSUInteger recognitionGeneration;
@property (nonatomic, assign) BOOL hologramRecordingOwnsMicrophone;
@property (nonatomic, assign) BOOL localPriorityStopConsumed;
@property (nonatomic, assign) NSUInteger localPriorityStopRecognitionGeneration;
@property (atomic, assign) BOOL recognitionContainsSpeechOutput;
@property (atomic, readwrite) BOOL assistantStatusInputSuppressed;
@property (atomic, assign) BOOL copilotSpeechStopOnly;
@property (nonatomic, copy) void (^copilotSpeechCompletion)(BOOL);
@property (nonatomic, assign) BOOL copilotSpeechFinished;
@property (nonatomic, assign) BOOL fixedListeningAcknowledgement;
@property (nonatomic, assign) BOOL nativeCameraFilmingCue;
@property (nonatomic, copy) NSString *pendingLocalPowerCommand;
@property (nonatomic, readwrite) BOOL deliveringLocalPowerWake;
@property (nonatomic, assign) NSUInteger deliveredLocalFinalGeneration;
@property (nonatomic, assign) NSUInteger assistantStatusGeneration;
@property (nonatomic, assign) BOOL assistantStatusResumeRecognition;

- (void)beginRecognitionSession;
- (void)startAudioCapture;
- (void)processCapturedMicrophoneBuffer:(AVAudioPCMBuffer *)buffer;
- (void)processLocalRecognitionTranscript:(NSString *)transcription isFinal:(BOOL)isFinal generation:(NSUInteger)generation;
- (BOOL)consumeLocalPriorityStop:(NSString *)transcription generation:(NSUInteger)generation;
- (void)scheduleRecognizerRestart;
- (void)teardownSpeechRecognition;
- (void)teardownAudioCapture;
- (void)finishSpeechEventForSynthesizer:(AVSpeechSynthesizer *)synthesizer
                              utterance:(AVSpeechUtterance *)utterance
                                finished:(BOOL)finished;
- (void)enqueueSpeechUtterance:(AVSpeechUtterance *)utterance;
- (void)finishSpeechQueueIfIdle;
- (void)cancelPendingSpeech;
- (AVSpeechSynthesisVoice *)resolveROBVoice;
- (AVSpeechSynthesisVoice *)bestInstalledVoiceForLanguage:(NSString *)language;
- (AVSpeechSynthesisVoice *)bestInstalledVoiceForLanguagePrefixes:(NSArray<NSString *> *)languagePrefixes
                                                  preferredLanguage:(NSString *)preferredLanguage;
- (AVSpeechSynthesisVoice *)voiceForText:(NSString *)text;
@end


@implementation ROBSpeechBox



- (instancetype)init
{
    self = [super init];
    if (self) {
        NSLog(@"SpeechBox Init");
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(pauseForHologramRecording:)
                                                     name:@"ROBHologramWillBeginAudioRecording"
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(resumeAfterHologramRecording:)
                                                     name:@"ROBHologramDidEndAudioRecording"
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(voicePreferencesDidChange:)
                                                     name:ROBSpeechVoicePreferencesDidChangeNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(availableSpeechVoicesDidChange:)
                                                     name:AVSpeechSynthesisAvailableVoicesDidChangeNotification
                                                   object:nil];
        self.emotion = anger;
        self.commands = [@[@"robbie", @"robot", @"hey robbie", @"hey robot", @"rob",  @"robbie one"] mutableCopy];
        self.robsDefaultVoiceIdentifier = @"com.apple.voice.enhanced.en-GB.Oliver";
        self.currentOutputLanguage = @"en-US";
        [self reloadVoicePreferences];
        self.utteranceCompletions = [NSMapTable strongToStrongObjectsMapTable];
        self.pendingSpeechUtterances = [NSMutableArray array];
        [self setupSpeechSynthesizer];
        
        self.localeArray = @[
        //English
        @{@"locale_id":@"en-US",@"locale_string":@"English (United States)"},
        @{@"locale_id":@"en-ZA",@"locale_string":@"English (SouthAfrica)"},
        @{@"locale_id":@"en-PH",@"locale_string":@"English (Republic of the Philippines)"},
        @{@"locale_id":@"en-CA",@"locale_string":@"English (Canadian)"},
        @{@"locale_id":@"en-SG",@"locale_string":@"English (Singapore)"},
        @{@"locale_id":@"en-IN",@"locale_string":@"English (India)"},
        @{@"locale_id":@"en-NZ",@"locale_string":@"English (New Zealand)"},
        @{@"locale_id":@"en-GB",@"locale_string":@"English (British)"},
        @{@"locale_id":@"en-ID",@"locale_string":@"English (Indonesia)"},
        @{@"locale_id":@"en-AE",@"locale_string":@"English (Australia)"},
        @{@"locale_id":@"en-AU",@"locale_string":@"English (Australia)"},
        @{@"locale_id":@"en-IE",@"locale_string":@"English (Ireland"},
        @{@"locale_id":@"en-SA",@"locale_string":@"English (?)"},
        //Spanish
        @{@"locale_id":@"es-MX",@"locale_string":@"Mexican Spanish"},
        @{@"locale_id":@"es-CL",@"locale_string":@"Chilean Spanish"},
        @{@"locale_id":@"ca-ES",@"locale_string":@"Catalan Spain"},
        @{@"locale_id":@"es-ES",@"locale_string":@"Castilian Spanish"},
        @{@"locale_id":@"es-CO",@"locale_string":@"Colombian Spanish"},
        @{@"locale_id":@"es-US",@"locale_string":@"United States - Spanish"},
        //French
        @{@"locale_id":@"fr-FR",@"locale_string":@"French"},
        @{@"locale_id":@"fr-CH",@"locale_string":@"French (Switzerland)"},
        @{@"locale_id":@"fr-CA",@"locale_string":@"French (Canada)"},
        @{@"locale_id":@"fr-BE",@"locale_string":@"French (Belgium)"},
        //Chinese
        @{@"locale_id":@"zh-HK",@"locale_string":@"Chinese (Hong Kong)"},
        @{@"locale_id":@"zh-CN",@"locale_string":@"Chinese (Mainland China)"},
        @{@"locale_id":@"zh-TW",@"locale_string":@"Chinese (Taiwanese Mandarin)"},
        @{@"locale_id":@"yue-CN",@"locale_string":@"Chinese (?)"},
        //Portugese
        @{@"locale_id":@"pt-BR",@"locale_string":@"Portuguese (Brazilian)"},
        @{@"locale_id":@"pt-PT",@"locale_string":@"Portuguese (European)"},
        //German
        @{@"locale_id":@"de-DE",@"locale_string":@"German"},
        @{@"locale_id":@"de-CH",@"locale_string":@"German (Switzerland)"},
        //Dutch
        @{@"locale_id":@"nl-NL",@"locale_string":@"Dutch"},
        @{@"locale_id":@"nl-BE",@"locale_string":@"Dutch (Belgium"},
        //Danish
        @{@"locale_id":@"da-DK",@"locale_string":@"Danish (Denmark)"},
        @{@"locale_id":@"de-AT",@"locale_string":@"Danish (?)"},
        //Italian
        @{@"locale_id":@"it-IT",@"locale_string":@"Italian"},
        @{@"locale_id":@"it-CH",@"locale_string":@"Italian (Switzerland)"},

        //Single Locale ID Languages:
        @{@"locale_id":@"vi-VN",@"locale_string":@"Vietnamese"},

        @{@"locale_id":@"ko-KR",@"locale_string":@"Korean"},

        @{@"locale_id":@"ro-RO",@"locale_string":@"Romanian"},

        @{@"locale_id":@"sv-SE",@"locale_string":@"Swedish (Sweden"},

        @{@"locale_id":@"ar-SA",@"locale_string":@"Arabic (Saudi Arabia)"},

        @{@"locale_id":@"hu-HU",@"locale_string":@"Hungarian"},

        @{@"locale_id":@"ja-JP",@"locale_string":@"Japanese"},

        @{@"locale_id":@"fi-FI",@"locale_string":@"Finnish (Finland)"},

        @{@"locale_id":@"tr-TR",@"locale_string":@"Turkish"},

        @{@"locale_id":@"nb-NO",@"locale_string":@"Norwegian (Bokmål) - Norway"},

        @{@"locale_id":@"pl-PL",@"locale_string":@"Polish"},

        @{@"locale_id":@"id-ID",@"locale_string":@"Indonesian"},

        @{@"locale_id":@"ms-MY",@"locale_string":@"Malaysia (Malay)"},

        @{@"locale_id":@"el-GR",@"locale_string":@"Greek"},

        @{@"locale_id":@"cs-CZ",@"locale_string":@"Czech (Czech Republic)"},

        @{@"locale_id":@"hr-HR",@"locale_string":@"Croatian"},

        @{@"locale_id":@"he-IL",@"locale_string":@"Hebrew (Israel)"},

        @{@"locale_id":@"ru-RU",@"locale_string":@"Russian"},

        @{@"locale_id":@"th-TH",@"locale_string":@"Thai"},

        @{@"locale_id":@"sk-SK",@"locale_string":@"Slovak (Slovakia"},

        @{@"locale_id":@"uk-UA",@"locale_string":@"Ukrainian (Ukraine)"}
        ].mutableCopy;
        self.selectedLocaleIndex = 0;
        
        self.previousInputText_1 = @"";
        self.previousInputAnswer_1 = @"";
        self.previousInputText_2 = @"";
        self.previousInputAnswer_2 = @"";
        self.previousInputText_3 = @"";
        self.previousInputAnswer_3 = @"";
        
        [self resume_listening]; //Disables the internal speech mechanisms cause they suck ass
        
        [self handlePersonalVoiceAccess];
        
        [self sayIt:@"Orbitus Robot Online"];
    }
    return self;
}

- (AVSpeechSynthesisVoice *)resolveROBVoice
{
    AVSpeechSynthesisVoice *oliver =
        [AVSpeechSynthesisVoice voiceWithIdentifier:self.robsDefaultVoiceIdentifier];
    if (oliver != nil) {
        NSLog(@"ROB voice: %@ (%@)", oliver.name, oliver.identifier);
        return oliver;
    }

    for (AVSpeechSynthesisVoice *voice in AVSpeechSynthesisVoice.speechVoices) {
        if ([voice.name caseInsensitiveCompare:@"Oliver"] == NSOrderedSame
            && voice.quality == AVSpeechSynthesisVoiceQualityEnhanced) {
            NSLog(@"ROB voice: resolved Oliver Enhanced as %@", voice.identifier);
            return voice;
        }
    }

    NSLog(@"Oliver Enhanced is not installed; using the best available en-GB voice.");
    return [AVSpeechSynthesisVoice voiceWithLanguage:@"en-GB"];
}

- (AVSpeechSynthesisVoice *)bestInstalledVoiceForLanguage:(NSString *)language
{
    AVSpeechSynthesisVoice *bestVoice = [AVSpeechSynthesisVoice voiceWithLanguage:language];
    if (![bestVoice.language isEqualToString:language]) {
        bestVoice = nil;
    }
    for (AVSpeechSynthesisVoice *voice in AVSpeechSynthesisVoice.speechVoices) {
        if (![voice.language isEqualToString:language]) { continue; }
        if (bestVoice == nil || voice.quality > bestVoice.quality) {
            bestVoice = voice;
        }
    }
    return bestVoice;
}

- (BOOL)voice:(AVSpeechSynthesisVoice *)voice
matchesLanguagePrefixes:(NSArray<NSString *> *)languagePrefixes
{
    for (NSString *prefix in languagePrefixes) {
        if ([voice.language hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

- (AVSpeechSynthesisVoice *)bestInstalledVoiceForLanguagePrefixes:(NSArray<NSString *> *)languagePrefixes
                                                  preferredLanguage:(NSString *)preferredLanguage
{
    // Keep the expected accent/script unless that locale is unavailable. The
    // settings UI can deliberately select any other compatible installed
    // voice, including a Premium regional voice.
    AVSpeechSynthesisVoice *bestVoice =
        [self bestInstalledVoiceForLanguage:preferredLanguage];
    if (bestVoice != nil) {
        return bestVoice;
    }
    for (AVSpeechSynthesisVoice *voice in AVSpeechSynthesisVoice.speechVoices) {
        if (![self voice:voice matchesLanguagePrefixes:languagePrefixes]) { continue; }
        if (bestVoice == nil || voice.quality > bestVoice.quality) {
            bestVoice = voice;
        }
    }
    return bestVoice;
}

- (AVSpeechSynthesisVoice *)preferredVoiceForDefaultsKey:(NSString *)defaultsKey
                                        languagePrefixes:(NSArray<NSString *> *)languagePrefixes
                                       preferredLanguage:(NSString *)preferredLanguage
{
    NSString *identifier = [[NSUserDefaults standardUserDefaults] stringForKey:defaultsKey];
    AVSpeechSynthesisVoice *voice = identifier.length > 0
        ? [AVSpeechSynthesisVoice voiceWithIdentifier:identifier]
        : nil;
    if (voice != nil && [self voice:voice matchesLanguagePrefixes:languagePrefixes]) {
        return voice;
    }
    return [self bestInstalledVoiceForLanguagePrefixes:languagePrefixes
                                           preferredLanguage:preferredLanguage];
}

- (NSString *)qualityNameForVoice:(AVSpeechSynthesisVoice *)voice
{
    if (voice == nil) { return @"Unavailable"; }
    if (voice.quality == AVSpeechSynthesisVoiceQualityPremium) { return @"Premium"; }
    if (voice.quality == AVSpeechSynthesisVoiceQualityEnhanced) { return @"Enhanced"; }
    return @"Default";
}

- (void)reloadVoicePreferences
{
    NSString *savedEnglishIdentifier = [[NSUserDefaults standardUserDefaults]
        stringForKey:ROBEnglishVoiceIdentifierDefaultsKey];
    AVSpeechSynthesisVoice *englishVoice = nil;
    if (savedEnglishIdentifier.length > 0) {
        englishVoice = [self preferredVoiceForDefaultsKey:ROBEnglishVoiceIdentifierDefaultsKey
                                         languagePrefixes:@[@"en-"]
                                        preferredLanguage:@"en-GB"];
    }
    englishVoice = englishVoice ?: [self resolveROBVoice];
    self.japaneseVoice =
        [self preferredVoiceForDefaultsKey:ROBJapaneseVoiceIdentifierDefaultsKey
                          languagePrefixes:@[@"ja-"]
                         preferredLanguage:@"ja-JP"];
    self.spanishVoice =
        [self preferredVoiceForDefaultsKey:ROBSpanishVoiceIdentifierDefaultsKey
                          languagePrefixes:@[@"es-"]
                         preferredLanguage:@"es-ES"];
    self.chineseVoice =
        [self preferredVoiceForDefaultsKey:ROBChineseVoiceIdentifierDefaultsKey
                          languagePrefixes:@[@"zh-", @"yue-"]
                         preferredLanguage:@"zh-CN"];
    if (self.currentOutputLanguage.length == 0 || [self.currentOutputLanguage hasPrefix:@"en-"]) {
        self.robsDefaultVoice = englishVoice;
    } else if ([self.currentOutputLanguage hasPrefix:@"es-"]) {
        self.robsDefaultVoice = self.spanishVoice ?: englishVoice;
    } else if ([self.currentOutputLanguage hasPrefix:@"ja-"]) {
        self.robsDefaultVoice = self.japaneseVoice ?: englishVoice;
    } else if ([self.currentOutputLanguage hasPrefix:@"zh-"] ||
               [self.currentOutputLanguage hasPrefix:@"yue-"]) {
        self.robsDefaultVoice = self.chineseVoice ?: englishVoice;
    }
    NSLog(@"Speech preferences loaded: English=%@ (%@), Spanish=%@ (%@), Japanese=%@ (%@), Chinese=%@ (%@)",
          englishVoice.name ?: @"unavailable", [self qualityNameForVoice:englishVoice],
          self.spanishVoice.name ?: @"unavailable", [self qualityNameForVoice:self.spanishVoice],
          self.japaneseVoice.name ?: @"unavailable", [self qualityNameForVoice:self.japaneseVoice],
          self.chineseVoice.name ?: @"unavailable", [self qualityNameForVoice:self.chineseVoice]);
}

- (void)voicePreferencesDidChange:(NSNotification *)notification
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadVoicePreferences];
    });
}

- (void)availableSpeechVoicesDidChange:(NSNotification *)notification
{
    // A newly downloaded Enhanced/Premium asset becomes eligible without a
    // Cerebro restart. A persisted exact choice still wins.
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadVoicePreferences];
    });
}

- (AVSpeechSynthesisVoice *)voiceForText:(NSString *)text
{
    ROBSpeechDetectedLanguage detectedLanguage =
        [ROBSpeechLanguageDetector detectedLanguageForText:text];
    AVSpeechSynthesisVoice *voice = nil;
    NSString *languageName = nil;
    switch (detectedLanguage) {
        case ROBSpeechDetectedLanguageSpanish:
            voice = self.spanishVoice;
            languageName = @"Spanish";
            break;
        case ROBSpeechDetectedLanguageJapanese:
            voice = self.japaneseVoice;
            languageName = @"Japanese";
            break;
        case ROBSpeechDetectedLanguageChinese:
            voice = self.chineseVoice;
            languageName = @"Chinese";
            break;
        case ROBSpeechDetectedLanguageEnglish:
        case ROBSpeechDetectedLanguageUnknown:
            break;
    }
    if (voice != nil) {
        NSLog(@"Using %@ voice %@ (%@, %@, %@) for this utterance",
              languageName, voice.name, [self qualityNameForVoice:voice],
              voice.language, voice.identifier);
        return voice;
    }
    if (languageName != nil) {
        NSLog(@"A %@ response was detected, but no compatible voice is installed",
              languageName);
    }

    return self.robsDefaultVoice;
}

- (void) resume_listening
{
    [[NSApplication sharedApplication] becomeFirstResponder];

    // Audio capture and Apple Speech recognition have separate lifecycles. The
    // microphone can remain active for Gemini after the local recognition task
    // has ended, so always ask startRecognizer to ensure a task exists.
    [self setupSpeechRecognition];
    NSLog(@"Listening");
}

- (void)sayArmAuthorizationPrompt:(NSString *)question
{
    NSAssert(NSThread.isMainThread, @"Arm questions belong on the speech queue");
    // A new question needs a new utterance. Otherwise an earlier conversation
    // can remain prefixed to 'yes, proceed' in continuous Apple dictation.
    [self.debounceSpeechInputTimer invalidate];
    self.currentTextInput = @"";
    [self teardownSpeechRecognition];
    __weak typeof(self) weakSelf = self;
    [self sayIt:question completion:^(BOOL finished) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self != nil && !self.isShuttingDown) { [self startRecognizer]; }
    }];
    // The prompt can be interrupted too; its audio cannot grant approval.
    [self startRecognizer];
}


- (void) setupSpeechRecognition
{
    self.isShuttingDown = NO;
    if (!self.audioEngine) {
        self.audioEngine = [[AVAudioEngine alloc] init];
    }
    [self startAudioCapture];
    [self startRecognizer];

}

- (void) setupSpeechSynthesizer {
    self.avSpeechSynthesizer  = [[AVSpeechSynthesizer alloc] init];
    [self.avSpeechSynthesizer setDelegate:self];
}


#pragma mark - SFSpeechRecognizerDelegate


- (void) speechRecognizer:(SFSpeechRecognizer *)sf availabilityDidChange:(BOOL)available
{
    if (available)
    {
        NSLog(@"recognizer is available");
    }
    else{
        NSLog(@"recognizer is not available");
    }
}


#pragma mark - AVSpeechSynthesizer delegate


- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didStartSpeechUtterance:(AVSpeechUtterance *)utterance
{
    NSLog(@"didStartSpeechUtterance");
    self.isSpeaking = true;
    [self.delegate willStartProcessingSpeech];
}


- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didFinishSpeechUtterance:(AVSpeechUtterance *)utterance
{
    NSLog(@"didFinishSpeechUtterance");
    [self finishSpeechEventForSynthesizer:synthesizer utterance:utterance finished:YES];
}


- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didPauseSpeechUtterance:(AVSpeechUtterance *)utterance
{
    NSLog(@"didPauseSpeechUtterance");
}


- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didContinueSpeechUtterance:(AVSpeechUtterance *)utterance
{
    NSLog(@"didContinueSpeechUtterance");
}


- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didCancelSpeechUtterance:(AVSpeechUtterance *)utterance
{
    NSLog(@"didCancelSpeechUtterance");
    [self finishSpeechEventForSynthesizer:synthesizer utterance:utterance finished:NO];
}

- (void)finishSpeechEventForSynthesizer:(AVSpeechSynthesizer *)synthesizer
                              utterance:(AVSpeechUtterance *)utterance
                                finished:(BOOL)finished
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self finishSpeechEventForSynthesizer:synthesizer utterance:utterance finished:finished];
        });
        return;
    }

    if (utterance && utterance == self.lastConversationAnswer) {
        self.answerState = finished ? @"finished" : @"cancelled";
        self.answerEndedUptime = NSProcessInfo.processInfo.systemUptime;
        self.lastConversationAnswer = nil;
    }
    void (^completion)(BOOL) = [self.utteranceCompletions objectForKey:utterance];
    if (completion != nil) {
        [self.utteranceCompletions removeObjectForKey:utterance];
    }
    [self.pendingSpeechUtterances removeObjectIdenticalTo:utterance];
    if (completion != nil) {
        completion(finished);
    }

    if (self.speechQueueCancellationInProgress) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self finishSpeechQueueIfIdle];
    });
}

- (void)enqueueSpeechUtterance:(AVSpeechUtterance *)utterance
{
    NSAssert(NSThread.isMainThread, @"Speech utterances must be queued on the main thread");
    [self.pendingSpeechUtterances addObject:utterance];
    self.isSpeaking = true;
    [self.avSpeechSynthesizer speakUtterance:utterance];
}

- (void)finishSpeechQueueIfIdle
{
    // AVSpeechSynthesizer can still report isSpeaking after its final
    // didFinish callback. Waiting for that flag left isSpeaking stuck forever
    // at startup and caused the shared microphone tap to discard every buffer.
    // Our own queue is authoritative and also accounts for paced stage speech.
    if (self.isShuttingDown) {
        self.isSpeaking = false;
        return;
    }
    if (self.pendingSpeechUtterances.count == 0 && self.isSpeaking) {
        self.isSpeaking = false;
        if (self.assistantStatusInputSuppressed) {
            [self finishAssistantStatusInputSuppression];
            return;
        }
        NSLog(@"Speech queue drained; microphone input resumed");
        [self.delegate didFinishProcessingSpeech];
    }
}

- (void)cancelPendingSpeech
{
    if (self.copilotSpeechStopOnly) { self.copilotSpeechFinished = NO; }
    NSArray<AVSpeechUtterance *> *utterances = [self.pendingSpeechUtterances copy];
    BOOL hadPendingSpeech = self.isSpeaking || utterances.count > 0;
    NSMutableArray *cancelledCompletions = [NSMutableArray array];
    [self.pendingSpeechUtterances removeAllObjects];
    for (AVSpeechUtterance *utterance in utterances) {
        void (^completion)(BOOL) = [self.utteranceCompletions objectForKey:utterance];
        if (completion != nil) {
            [self.utteranceCompletions removeObjectForKey:utterance];
            [cancelledCompletions addObject:[completion copy]];
        }
    }
    self.speechQueueCancellationInProgress = YES;
    [self.avSpeechSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    self.speechQueueCancellationInProgress = NO;

    for (id completionObject in cancelledCompletions) {
        void (^completion)(BOOL) = completionObject;
        completion(NO);
    }
    if (hadPendingSpeech) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self finishSpeechQueueIfIdle];
        });
    }
}


- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer willSpeakRangeOfSpeechString:(NSRange)characterRange utterance:(AVSpeechUtterance *)utterance
{
    self.isSpeaking = true;
    NSString *word = [utterance.speechString substringWithRange:characterRange];
    NSLog(@"willSpeakWord = %@", word);

    [self.delegate willSpeakWord:characterRange ofString:utterance.speechString];
}

#pragma mark -

- (void)startRecognizer
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self startRecognizer];
        });
        return;
    }
    if (self.isShuttingDown || self.hologramRecordingOwnsMicrophone ||
        (self.assistantStatusInputSuppressed && !self.copilotSpeechStopOnly)) {
        return;
    }

    // This method is also Cerebro's public "listen again" entry point. Restore
    // the shared microphone engine first, including after the input route changes.
    [self startAudioCapture];

    // The local recognizer listens through TTS only for negative interruption.
    // Discard that utterance before resuming positive/conversational input.
    if (!self.isSpeaking && !self.copilotSpeechStopOnly && self.recognitionContainsSpeechOutput && self.task != nil) {
        [self scheduleRecognizerRestart];
        return;
    }

    if (self.localRecognitionUnavailable || self.recognizerStartInProgress || self.task != nil) {
        return;
    }

    NSLog(@"Attempting to start Apple Speech recognizer");
    SFSpeechRecognizerAuthorizationStatus status = [SFSpeechRecognizer authorizationStatus];
    if (status == SFSpeechRecognizerAuthorizationStatusAuthorized) {
        self.recognizerStartInProgress = YES;
        [self beginRecognitionSession];
    } else if (status == SFSpeechRecognizerAuthorizationStatusNotDetermined && !self.requestedInitialSpeechAuthorization) {
        [self requestLocalVoiceInputAuthorization:nil];
    }
}

- (void)requestLocalVoiceInputAuthorization:(void (^)(SFSpeechRecognizerAuthorizationStatus))completion
{
    NSAssert(NSThread.isMainThread, @"Request voice input from the main thread");
    if (self.isShuttingDown) {
        if (completion) completion([SFSpeechRecognizer authorizationStatus]);
        return;
    }
    // A button press can arrive while the initial system sheet is still open.
    if (completion) self.voiceSetupCompletion = completion;
    if (self.speechAuthorizationInFlight) return;
    self.speechAuthorizationInFlight = YES;
    self.requestedInitialSpeechAuthorization = YES;
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus authorizationStatus) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.speechAuthorizationInFlight = NO;
            void (^reply)(SFSpeechRecognizerAuthorizationStatus) = self.voiceSetupCompletion;
            self.voiceSetupCompletion = nil;
            if (authorizationStatus == SFSpeechRecognizerAuthorizationStatusAuthorized && !self.isShuttingDown) {
                // An explicit retry can follow a Dictation change in System Settings.
                if (reply) self.localRecognitionUnavailable = NO;
                [self startRecognizer];
            }
            if (reply) reply(authorizationStatus);
        });
    }];
}

- (void)beginRecognitionSession
{
    self.recognizerStartInProgress = NO;
    self.recognizerRestartScheduled = NO;
    if (self.isShuttingDown || self.hologramRecordingOwnsMicrophone ||
        (self.assistantStatusInputSuppressed && !self.copilotSpeechStopOnly)) {
        return;
    }

    [self teardownSpeechRecognition];
    self.recognitionContainsSpeechOutput = self.isSpeaking || self.copilotSpeechStopOnly;
    self.settledLocalQuestion = nil;

    NSString *locale = [self.localeArray[self.selectedLocaleIndex] valueForKey:@"locale_id"];
    self.currentTextInput = @"";
    self.speechRecognizer = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:locale]];
    self.speechRecognizer.delegate = self;
    if (!self.speechRecognizer.supportsOnDeviceRecognition) {
        NSLog(@"On-device speech recognition is unavailable for locale %@", locale);
        self.speechRecognizer = nil;
        return;
    }
    self.speechRequest = [SFSpeechAudioBufferRecognitionRequest new];
    self.speechRequest.shouldReportPartialResults = YES;
    self.speechRequest.contextualStrings = @[@"Hey Rob", @"Rob", @"Hey Robbie", @"stop listening", @"Rob, cameras off", @"Rob, cameras on", @"Rob, go to sleep"];
    self.speechRequest.requiresOnDeviceRecognition = YES;

    self.speechRecognizer.queue = NSOperationQueue.mainQueue;
    self.localTaskStartUptime = NSProcessInfo.processInfo.systemUptime;
    self.localDecoderActivityUptime = 0;
    self.localDecodedSeconds = 0;
    self.decoderSignalWatchUptime = 0;
    self.task = [self.speechRecognizer recognitionTaskWithRequest:self.speechRequest delegate:self];

    NSLog(@"Starting speech recognizer with locale %@", locale);
}

- (BOOL)recoverListeningWakeFromResult:(SFSpeechRecognitionResult *)result error:(NSError *)error
                            generation:(NSUInteger)generation
{
    if (generation != self.recognitionGeneration || !self.speechRequest || self.isShuttingDown ||
        self.hologramRecordingOwnsMicrophone || self.isSpeaking || self.assistantStatusInputSuppressed ||
        self.recognitionContainsSpeechOutput || self.deliveredLocalFinalGeneration == generation ||
        (self.localPriorityStopConsumed && self.localPriorityStopRecognitionGeneration == generation) ||
        ![self.delegate respondsToSelector:@selector(didRecognizeLocalMicrophoneText:)]) return NO;

    NSString *best = result.bestTranscription.formattedString;
    if (error) {
        // Apple can end a request with "no speech" after already reporting the name.
        // Only recover a recent, settled name from this locally finalized request.
        NSTimeInterval age = NSProcessInfo.processInfo.systemUptime - self.lastLocalPartialUptime;
        if (![error.domain isEqual:@"kAFAssistantErrorDomain"] || error.code != 1110 ||
            best.length || self.endedLocalRequest != self.speechRequest || age < 0 || age > 5 ||
            !ROBLocalBareWake(self.currentTextInput)) return NO;
    } else {
        if (!result.isFinal || ROBLocalWakePrefixLength(best) != NSNotFound ||
            result.bestTranscription.segments.count != 1 || result.transcriptions.count < 2) return NO;
        NSString *word = result.bestTranscription.segments.firstObject.substring.lowercaseString;
        if (word.length < 2 || word.length > 5 || ![word hasPrefix:@"r"] ||
            !ROBLocalBareWake(result.transcriptions[1].formattedString)) return NO;
    }
    // A recovered name can ask for the next utterance. It never carries text,
    // a review answer, or a power-wake grant from the uncertain recognition.
    self.deliveredLocalFinalGeneration = generation;
    self.lastRecoveredWakeUptime = NSProcessInfo.processInfo.systemUptime;
    [self.debounceSpeechInputTimer invalidate];
    self.debounceSpeechInputTimer = nil;
    self.currentTextInput = @"";
    [self.delegate didRecognizeLocalMicrophoneText:@"Rob"];
    return YES;
}

- (void)endLocalRecognitionInput
{
    SFSpeechAudioBufferRecognitionRequest *request = self.speechRequest;
    if (!request || request == self.endedLocalRequest) return;
    // A quiet partial asks Apple for its final. Another tap buffer cannot reopen that request.
    self.endedLocalRequest = request;
    self.localInputEndedUptime = NSProcessInfo.processInfo.systemUptime;
    [request endAudio];
}

- (BOOL)consumeRecoveredLocalConversationQuestion:(NSString *)question
{
    if (!NSThread.isMainThread || self.pendingRecoveredQuestionIsVisitor || ![self.pendingRecoveredLocalQuestion isEqualToString:question]) return NO;
    self.pendingRecoveredLocalQuestion = nil;
    return YES;
}

- (BOOL)consumeRecoveredLocalVisitorQuestion:(NSString *)question
{
    if (!NSThread.isMainThread || !self.pendingRecoveredQuestionIsVisitor || ![self.pendingRecoveredLocalQuestion isEqualToString:question]) return NO;
    self.pendingRecoveredLocalQuestion = nil;
    return YES;
}

- (BOOL)hasLocalVisitorQuestionWindow
{
    return [self.delegate respondsToSelector:@selector(canRecoverLocalVisitorQuestionFromSpeechBox:)] &&
        [self.delegate canRecoverLocalVisitorQuestionFromSpeechBox:self];
}

- (void)snapshotLocalVisitorWindowAtFirstWords
{
    if (self.localVisitorWindowSnapshotGeneration == self.recognitionGeneration) return;
    self.localVisitorWindowSnapshotGeneration = self.recognitionGeneration;
    self.hadLocalVisitorWindowAtFirstWords = [self hasLocalVisitorQuestionWindow];
}

- (void)snapshotLocalEndpointCandidate
{
    self.settledLocalQuestion = nil;
    self.settledLocalKind = nil;
    NSString *text = self.currentTextInput;
    [self snapshotLocalVisitorWindowAtFirstWords];
    BOOL named = ROBLocalWakePrefixLength(text) != NSNotFound;
    NSString *kind = ROBLocalQuestionKind(text);
    if ([kind isEqual:@"complete_question"]) {
        if (!named && (!self.hadLocalVisitorWindowAtFirstWords || ![self hasLocalVisitorQuestionWindow])) {
            self.lastLocalEndpointDecision = @"no_visitor_window";
            return;
        }
        self.settledLocalKind = named ? @"named" : @"visitor";
    } else if (named && ([kind isEqual:@"bare_name"] || [kind isEqual:@"incomplete_question"])) {
        self.settledLocalKind = @"repeat";
    } else {
        self.lastLocalEndpointDecision = named ? @"ineligible_named_wording" : @"unaddressed_or_incomplete";
        return;
    }
    self.settledLocalQuestion = text;
    self.lastLocalEndpointDecision = [@"awaiting_final_" stringByAppendingString:self.settledLocalKind];
}

- (BOOL)recoverSettledLocalQuestionForGeneration:(NSUInteger)generation reason:(NSString *)reason
{
    NSString *question = self.settledLocalQuestion;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval age = now - self.lastLocalEndpointUptime;
    if (!question || ![question isEqualToString:self.currentTextInput] || age < 0 || age > 5 ||
        self.isShuttingDown || self.hologramRecordingOwnsMicrophone || self.assistantStatusInputSuppressed ||
        self.isSpeaking || self.recognitionContainsSpeechOutput || !self.speechRequest ||
        self.endedLocalRequest != self.speechRequest || self.captureGeneration != self.endpointCaptureGeneration ||
        self.lastCaptureBufferUptime <= 0 || now - self.lastCaptureBufferUptime > 1.5 ||
        self.recognitionGeneration != generation || self.deliveredLocalFinalGeneration == generation ||
        (self.localPriorityStopConsumed && self.localPriorityStopRecognitionGeneration == generation)) return NO;
    BOOL visitor = [self.settledLocalKind isEqual:@"visitor"];
    BOOL repeat = [self.settledLocalKind isEqual:@"repeat"];
    SEL target = visitor ? @selector(speechBox:didRecoverLocalVisitorQuestion:) :
                 repeat ? @selector(speechBoxRequestsLocalRepeat:) : @selector(speechBox:didRecoverLocalConversationQuestion:);
    if ((visitor && ![self hasLocalVisitorQuestionWindow]) || ![self.delegate respondsToSelector:target]) {
        self.lastLocalEndpointDecision = @"delivery_unavailable";
        return NO;
    }
    if (repeat && self.lastLocalRepeatUptime > 0 && now - self.lastLocalRepeatUptime < 12) {
        self.lastLocalEndpointDecision = @"repeat_cooldown";
        return NO;
    }
    self.settledLocalQuestion = nil;
    self.deliveredLocalFinalGeneration = generation;
    self.currentTextInput = @"";
    if (repeat) {
        BOOL queued = [self.delegate speechBoxRequestsLocalRepeat:self];
        if (queued) self.lastLocalRepeatUptime = now;
        self.lastLocalEndpointDecision = queued ? @"repeat_queued" : @"repeat_declined";
        return YES;
    }
    self.pendingRecoveredLocalQuestion = question;
    self.pendingRecoveredQuestionIsVisitor = visitor;
    if (visitor) [self.delegate speechBox:self didRecoverLocalVisitorQuestion:question];
    else [self.delegate speechBox:self didRecoverLocalConversationQuestion:question];
    BOOL consumed = self.pendingRecoveredLocalQuestion == nil;
    self.pendingRecoveredLocalQuestion = nil;
    self.pendingRecoveredQuestionIsVisitor = NO;
    self.lastLocalEndpointDecision = consumed ? @"recovered_question" : @"delivery_declined";
    if (consumed) {
        self.localQuestionRecoveryCount++;
        self.lastRecoveredQuestionUptime = now;
        self.lastQuestionRecoveryReason = reason;
        self.lastQuestionRecoveryScope = visitor ? @"visitor" : @"named";
    }
    return YES;
}

- (BOOL)recoverTerminalLocalQuestion:(NSString *)terminalText generation:(NSUInteger)generation reason:(NSString *)reason
{
    if (!self.settledLocalQuestion) {
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        NSTimeInterval stable = now - self.lastLocalTextChangeUptime;
        BOOL ended = self.speechRequest && self.speechRequest == self.endedLocalRequest;
        if (!self.speechRequest || self.speechRequest != self.lastFedLocalRequest || generation != self.recognitionGeneration ||
            stable < 1.2 || stable > 5 || (!ended && now - self.lastInputSignalUptime < 0.45) ||
            (ended && self.captureGeneration != self.endpointCaptureGeneration) ||
            (terminalText.length && ![terminalText isEqualToString:self.currentTextInput])) return NO;
        [self snapshotLocalEndpointCandidate];
        if (!self.settledLocalQuestion) return NO;
        self.lastLocalEndpointUptime = now;
        self.endpointCaptureGeneration = self.captureGeneration;
        if (!ended) [self endLocalRecognitionInput];
    }
    return [self recoverSettledLocalQuestionForGeneration:generation reason:reason];
}

- (void)finishSettledLocalInputForGeneration:(NSUInteger)generation
{
    if (generation != self.recognitionGeneration || !self.speechRequest || self.deliveredLocalFinalGeneration == generation) return;
    BOOL ended = self.speechRequest == self.endedLocalRequest;
    if (ended && self.captureGeneration != self.endpointCaptureGeneration) return;
    self.lastLocalEndpointUptime = NSProcessInfo.processInfo.systemUptime;
    self.endpointCaptureGeneration = self.captureGeneration;
    [self snapshotLocalEndpointCandidate];
    if (!ended) {
        [self endLocalRecognitionInput];
        [self.task finish];
    }
    if (!self.settledLocalQuestion) return;
    NSTimeInterval endpointTime = self.lastLocalEndpointUptime;
    // A correction has its own quiet-word interval, but Apple already had time
    // to finalize this exact audio. Do not restart the grace on every revision.
    NSTimeInterval remaining = MAX(0, self.localInputEndedUptime + 2 - NSProcessInfo.processInfo.systemUptime);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.lastLocalEndpointUptime != endpointTime || ![self recoverSettledLocalQuestionForGeneration:generation reason:@"final_timeout"]) return;
        if (self.recognitionGeneration == generation) {
            [self teardownSpeechRecognition];
            [self startRecognizer];
        }
    });
}

- (BOOL)consumeLocalPriorityStop:(NSString *)transcription generation:(NSUInteger)generation
{
    if (!ROBLocalSpeechContainsPriorityStop(transcription)) { return NO; }
    [self.debounceSpeechInputTimer invalidate];
    self.debounceSpeechInputTimer = nil;
    self.currentTextInput = transcription;
    // Partial/final revisions of one ASR utterance must not repeat the hold
    // or its acknowledgement. A later recognition session can interrupt anew.
    if (self.localPriorityStopConsumed && self.localPriorityStopRecognitionGeneration == generation) { return YES; }
    self.localPriorityStopConsumed = YES;
    self.localPriorityStopRecognitionGeneration = generation;
    [self endLocalRecognitionInput];
    if ([self.delegate respondsToSelector:@selector(didRecognizeLocalPriorityStop:)]) {
        [self.delegate didRecognizeLocalPriorityStop:transcription];
    } else {
        [self.delegate inputText:transcription];
    }
    return YES;
}

- (BOOL)consumeLocalPowerCommand:(NSString *)command
{
    if (!NSThread.isMainThread || ![self.pendingLocalPowerCommand isEqual:command]) return NO;
    self.pendingLocalPowerCommand = nil;
    return YES;
}

- (void)processLocalRecognitionTranscript:(NSString *)transcription isFinal:(BOOL)isFinal generation:(NSUInteger)generation
{
    if (self.isShuttingDown || (self.assistantStatusInputSuppressed && !self.copilotSpeechStopOnly) ||
        generation != self.recognitionGeneration) { return; }
    if (self.localPriorityStopConsumed && self.localPriorityStopRecognitionGeneration == generation) { return; }
    BOOL cleanFinal = isFinal && transcription.length && self.speechRequest && !self.hologramRecordingOwnsMicrophone &&
        !self.isSpeaking && !self.assistantStatusInputSuppressed && !self.recognitionContainsSpeechOutput &&
        self.deliveredLocalFinalGeneration != generation;
    BOOL justWoke = cleanFinal && [self.delegate respondsToSelector:@selector(consumeFreshPowerWakeFromSpeechBox:)] &&
        [self.delegate consumeFreshPowerWakeFromSpeechBox:self];
    NSString *phrase = isFinal ? ROBLocalPowerPhrase(transcription) : nil;
    BOOL powerWake = [phrase isEqual:@"wake"];
    NSString *power = powerWake ? nil : phrase;
    if (!power && justWoke && ROBLocalSleepContinuation(transcription)) power = @"sleep";
    if (power) {
        if (cleanFinal) {
            self.deliveredLocalFinalGeneration = generation;
            [self.debounceSpeechInputTimer invalidate];
            self.debounceSpeechInputTimer = nil;
            self.currentTextInput = @"";
            self.pendingLocalPowerCommand = power;
            if ([self.delegate respondsToSelector:@selector(speechBox:didRecognizeLocalPowerCommand:)])
                [self.delegate speechBox:self didRecognizeLocalPowerCommand:power];
            self.pendingLocalPowerCommand = nil;
        }
        return;
    }
    // Negative interruption bypasses speech output, wake words, finalization,
    // authorization and conversational debounce. Nothing positive uses it.
    // A complete privacy request can close the conversation. A shorter "stop" hypothesis
    // always takes the immediate hold path below and closes dialogue at the same time.
    if (ROBLocalConversationEndPhrase(transcription) &&
        (!self.recognitionContainsSpeechOutput || (self.copilotSpeechStopOnly &&
            (ROBLocalSpeechContainsPriorityStop(transcription) || (self.nativeCameraFilmingCue && isFinal)))) &&
        (!self.isSpeaking || self.copilotSpeechStopOnly) &&
        (isFinal || ROBLocalSpeechContainsPriorityStop(transcription)) &&
        [self.delegate respondsToSelector:@selector(didRecognizeLocalConversationEnd)]) {
        self.localPriorityStopConsumed = YES;
        self.localPriorityStopRecognitionGeneration = generation;
        [self.debounceSpeechInputTimer invalidate];
        self.debounceSpeechInputTimer = nil;
        [self endLocalRecognitionInput];
        [self.delegate didRecognizeLocalConversationEnd];
        return;
    }
    if ([self consumeLocalPriorityStop:transcription generation:generation]) { return; }
    if (self.isSpeaking || self.assistantStatusInputSuppressed || self.recognitionContainsSpeechOutput ||
        self.deliveredLocalFinalGeneration == generation || transcription.length == 0) { return; }
    if (isFinal) {
        [self.debounceSpeechInputTimer invalidate];
        self.debounceSpeechInputTimer = nil;
        self.deliveredLocalFinalGeneration = generation;
        self.currentTextInput = transcription;
        if ([self.delegate respondsToSelector:@selector(acceptLocalMicrophoneAuthorization:)] &&
            [self.delegate acceptLocalMicrophoneAuthorization:transcription]) { return; }
        if ([self.delegate respondsToSelector:@selector(didRecognizeLocalMicrophoneText:)]) {
            self.deliveringLocalPowerWake = cleanFinal && powerWake;
            [self.delegate didRecognizeLocalMicrophoneText:transcription];
            self.deliveringLocalPowerWake = NO;
        } else {
            [self.delegate inputText:transcription];
        }
        return;
    }
    if ([transcription isEqualToString:self.currentTextInput]) { return; }
    self.currentTextInput = transcription;
    [self.debounceSpeechInputTimer invalidate];
    // Endpoint a quiet utterance. A partial hypothesis cannot dispatch a command.
    BOOL pendingAnswer = [self.delegate respondsToSelector:@selector(shouldFinalizeLocalMicrophoneAuthorization:)] &&
        [self.delegate shouldFinalizeLocalMicrophoneAuthorization:transcription];
    // The recognizer can temporarily report just the name in a continuous command.
    // Give it the same revision time as ordinary dictation before forcing an endpoint.
    NSTimeInterval silence = pendingAnswer ? 0.75 : 1.2;
    // Text updates can stall while a person is still speaking. Preserve those next
    // words, with a bounded extension for rooms where the background is always loud.
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + silence + 2;
    self.debounceSpeechInputTimer = [NSTimer timerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *timer) {
        if (self.isShuttingDown || self.assistantStatusInputSuppressed || self.isSpeaking ||
            self.recognitionContainsSpeechOutput || generation != self.recognitionGeneration) {
            [timer invalidate];
            return;
        }
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        NSTimeInterval lastSignal = self.lastInputSignalUptime;
        if (!pendingAnswer && self.speechRequest != self.endedLocalRequest && now < deadline && lastSignal > 0 && now - lastSignal < 0.45) return;
        [timer invalidate];
        [self finishSettledLocalInputForGeneration:generation];
    }];
    self.debounceSpeechInputTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:silence];
    [NSRunLoop.mainRunLoop addTimer:self.debounceSpeechInputTimer forMode:NSRunLoopCommonModes];
}

- (void)processCapturedMicrophoneBuffer:(AVAudioPCMBuffer *)buffer
{
    if (self.isShuttingDown || self.hologramRecordingOwnsMicrophone ||
        (self.assistantStatusInputSuppressed && !self.copilotSpeechStopOnly)) { return; }
    // Keep on-device interruption listening during TTS. Cloud conversation
    // remains muted so ROB's speaker output is not streamed back as a turn.
    if (self.isSpeaking || self.assistantStatusInputSuppressed) { self.recognitionContainsSpeechOutput = YES; }
    NSUInteger generation = self.captureGeneration;
    SFSpeechAudioBufferRecognitionRequest *request = self.speechRequest;
    if (request && request != self.endedLocalRequest) {
        [request appendAudioPCMBuffer:buffer];
        if (generation == self.captureGeneration && request == self.speechRequest && request != self.endedLocalRequest) {
            double rate = buffer.format.sampleRate;
            NSTimeInterval submitted = self.lastFedLocalRequest == request ? self.localSubmittedSeconds : 0;
            self.localSubmittedSeconds = submitted + (rate > 0 ? buffer.frameLength / rate : 0);
            self.lastLocalBufferUptime = NSProcessInfo.processInfo.systemUptime;
            self.lastFedLocalRequest = request;
        }
    }
    if (!self.isSpeaking && !self.assistantStatusInputSuppressed && [self.delegate respondsToSelector:@selector(didCaptureAudioBuffer:)]) {
        [self.delegate didCaptureAudioBuffer:buffer];
    }
}

- (void)checkInputHealthAtUptime:(NSTimeInterval)now
{
    // Silence still produces PCM. Only sustained loss of real frames warrants rebuilding a route.
    if (self.isShuttingDown || self.hologramRecordingOwnsMicrophone || self.localRecognitionUnavailable ||
        self.recognizerStartInProgress || self.recognizerRestartScheduled ||
        (self.assistantStatusInputSuppressed && !self.copilotSpeechStopOnly) ||
        [SFSpeechRecognizer authorizationStatus] != SFSpeechRecognizerAuthorizationStatusAuthorized) {
        self.inputUnhealthySince = 0; return;
    }
    BOOL tapFresh = self.microphoneTapInstalled && self.audioEngine.isRunning &&
        self.lastCaptureBufferUptime > 0 && now - self.lastCaptureBufferUptime < 1.5;
    if (tapFresh && [self localSpeechRequestReceivesAudio]) {
        // Silence can leave a healthy Apple task in Starting. Repair only after
        // recent input signal and sustained, unprocessed PCM on this exact request.
        NSTimeInterval activity = MAX(self.localTaskStartUptime, self.localDecoderActivityUptime);
        // Arm only on changing, audible input. Allow a new speaker to finish before repairing:
        // a long idle request must not be replaced as soon as the next person starts talking.
        if (self.decoderSignalWatchUptime <= activity) self.decoderSignalWatchUptime = 0;
        if (!self.decoderSignalWatchUptime && self.lastInputVariationUptime > activity && now - self.lastInputVariationUptime < 2)
            self.decoderSignalWatchUptime = self.lastInputVariationUptime;
        BOOL decoderStalled = self.localTaskStartUptime > 0 && now - activity >= 12 &&
            self.decoderSignalWatchUptime > 0 && now - self.decoderSignalWatchUptime >= 6 &&
            self.localSubmittedSeconds - self.localDecodedSeconds >= 10 &&
            (self.lastStalledDecoderRepairUptime == 0 || now - self.lastStalledDecoderRepairUptime >= 30);
        if (decoderStalled) {
            self.stalledDecoderRepairs++;
            self.lastStalledDecoderRepairUptime = now;
            [self teardownSpeechRecognition];
            if ([self.delegate respondsToSelector:@selector(localMicrophoneInputWasInterrupted)]) {
                [self.delegate localMicrophoneInputWasInterrupted];
            }
            [self startRecognizer];
        }
        self.inputUnhealthySince = 0; self.nextInputRepairUptime = 0; self.inputRepairAttempts = 0; return;
    }
    if (self.inputUnhealthySince == 0) { self.inputUnhealthySince = now; return; }
    if (now - self.inputUnhealthySince < 3 || now < self.nextInputRepairUptime) { return; }
    self.inputUnhealthySince = now;
    self.inputRepairAttempts = MIN(self.inputRepairAttempts + 1, 5U);
    self.nextInputRepairUptime = now + MIN(30.0, 2.0 * (1U << (self.inputRepairAttempts - 1)));
    [self.debounceSpeechInputTimer invalidate];
    self.debounceSpeechInputTimer = nil;
    [self teardownSpeechRecognition];
    if ([self.delegate respondsToSelector:@selector(localMicrophoneInputWasInterrupted)]) {
        [self.delegate localMicrophoneInputWasInterrupted];
    }
    if (!tapFresh) {
        [self teardownAudioCapture];
        self.audioEngine = nil; // Re-resolve the current Core Audio route, even when its old engine reported running.
    }
    [self startRecognizer];
}

- (void)monitorMicrophoneInput
{
    if (self.inputHealthTimer) { return; }
    __weak typeof(self) weakSelf = self;
    self.inputHealthTimer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        [weakSelf checkInputHealthAtUptime:NSProcessInfo.processInfo.systemUptime];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.inputHealthTimer forMode:NSRunLoopCommonModes];
}

- (void)startAudioCapture
{
    if (self.isShuttingDown || self.hologramRecordingOwnsMicrophone) {
        return;
    }
    if (!self.audioEngine) {
        self.audioEngine = [[AVAudioEngine alloc] init];
    }

    [self monitorMicrophoneInput];
    AVAudioInputNode *inputNode = self.audioEngine.inputNode;
    if (!self.microphoneTapInstalled) {
        AVAudioFormat *format = [inputNode outputFormatForBus:0];
        if (!(format.sampleRate > 0) || !format.channelCount) { return; }
        NSUInteger generation = ++self.captureGeneration;
        __weak typeof(self) weakSelf = self;
        [inputNode installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || generation != self.captureGeneration || buffer.frameLength == 0) { return; }
            NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
            double dbfs = ROBLocalInputRMSDBFS(buffer);
            if (generation != self.captureGeneration) return;
            if (self.lastCaptureBufferUptime > 0 && dbfs >= -48 && fabs(dbfs - self.lastCaptureDBFS) >= 5)
                self.lastInputVariationUptime = now;
            self.lastCaptureDBFS = dbfs;
            if (dbfs >= -45.) self.lastInputSignalUptime = now;
            self.lastCaptureBufferUptime = now;
            self.captureSampleRate = buffer.format.sampleRate;
            self.captureChannelCount = buffer.format.channelCount;
            [self processCapturedMicrophoneBuffer:buffer];
        }];
        self.microphoneTapInstalled = YES;
    }

    if (!self.audioEngine.isRunning) {
        NSError *audioError = nil;
        [self.audioEngine prepare];
        BOOL started = [self.audioEngine startAndReturnError:&audioError];
        if (!started || audioError) {
            NSLog(@"Unable to start microphone capture: %@", audioError.localizedDescription);
        } else {
            NSLog(@"Microphone capture started for local speech recognition");
        }
    } else {
        NSLog(@"Microphone capture already running; shared audio tap is active");
    }
}

- (void)pauseForHologramRecording:(NSNotification *)notification
{
    self.hologramRecordingOwnsMicrophone = YES;
    self.recognizerRestartScheduled = NO;
    [self teardownSpeechRecognition];
    [self teardownAudioCapture];
}

- (void)resumeAfterHologramRecording:(NSNotification *)notification
{
    if (!self.hologramRecordingOwnsMicrophone) {
        return;
    }
    self.hologramRecordingOwnsMicrophone = NO;
    if (!self.isShuttingDown) {
        [self setupSpeechRecognition];
    }
}

- (void)scheduleRecognizerRestart
{
    if (self.isShuttingDown || (self.assistantStatusInputSuppressed && !self.copilotSpeechStopOnly) ||
        self.recognizerRestartScheduled) {
        return;
    }
    self.recognizerRestartScheduled = YES;
    [self teardownSpeechRecognition];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.recognizerRestartScheduled = NO;
        [self startRecognizer];
    });
}

- (void)teardownSpeechRecognition
{
    self.recognitionGeneration += 1;
    [self endLocalRecognitionInput];
    SFSpeechRecognitionTask *retired = self.task;
    self.task = nil;
    [retired cancel];
    self.speechRequest = nil;
}

- (void)teardownAudioCapture
{
    self.captureGeneration++;
    self.lastCaptureBufferUptime = 0;
    self.lastInputVariationUptime = 0;
    if (self.audioEngine) {
        [self.audioEngine stop];
        if (self.microphoneTapInstalled) {
            [self.audioEngine.inputNode removeTapOnBus:0];
            self.microphoneTapInstalled = NO;
        }
    }
}

- (void)endRecognizer
{
    [self.inputHealthTimer invalidate]; self.inputHealthTimer = nil;
    // END capture and END voice Reco
    // or Apple will terminate this task after 30000ms.
    [self endCapture];
    [self teardownSpeechRecognition];
    [self teardownAudioCapture];
}

- (void)startCapture
{
    NSError *error;
    self.capture = [[AVCaptureSession alloc] init];
    AVCaptureDevice *audioDev = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio];
    if (audioDev == nil){
        NSLog(@"Couldn't create audio capture device");
        return ;
    }
    
    // create mic device
    AVCaptureDeviceInput *audioIn = [AVCaptureDeviceInput deviceInputWithDevice:audioDev error:&error];
    if (error != nil){
        NSLog(@"Couldn't create audio input");
        return ;
    }
    
    // add mic device in capture object
    if ([self.capture canAddInput:audioIn] == NO){
        NSLog(@"Couldn't add audio input");
        return ;
    }
    [self.capture addInput:audioIn];
    // export audio data
    AVCaptureAudioDataOutput *audioOutput = [[AVCaptureAudioDataOutput alloc] init];
    [audioOutput setSampleBufferDelegate:self queue:dispatch_get_main_queue()];
    if ([self.capture canAddOutput:audioOutput] == NO){
        NSLog(@"Couldn't add audio output");
        return ;
    }
    [self.capture addOutput:audioOutput];
    [audioOutput connectionWithMediaType:AVMediaTypeAudio];
    [self.capture startRunning];
}

- (void)endCapture
{
    if (self.capture != nil && [self.capture isRunning]){
        [self.capture stopRunning];
    }
}

- (void)captureOutput:(AVCaptureOutput *)captureOutput didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer fromConnection:(AVCaptureConnection *)connection
{
    SFSpeechAudioBufferRecognitionRequest *request = self.speechRequest;
    if (!self.isSpeaking && !self.assistantStatusInputSuppressed && request != self.endedLocalRequest)
        [request appendAudioSampleBuffer:sampleBuffer];
}



// Speech delivers these callbacks on the configured main queue. Ignore callbacks
// from a task retired by a Stop, recording transition, speaker tail or route change.
- (void)speechRecognitionDidDetectSpeech:(SFSpeechRecognitionTask *)task
{
    if (task == self.task && !self.isShuttingDown) self.localDecoderActivityUptime = NSProcessInfo.processInfo.systemUptime;
}

- (void)speechRecognitionTask:(SFSpeechRecognitionTask *)task didProcessAudioDuration:(NSTimeInterval)duration
{
    if (task != self.task || self.isShuttingDown || !isfinite(duration) || duration <= self.localDecodedSeconds) return;
    self.localDecodedSeconds = duration;
    self.localDecoderActivityUptime = NSProcessInfo.processInfo.systemUptime;
}

- (void)speechRecognitionTask:(SFSpeechRecognitionTask *)task didHypothesizeTranscription:(SFTranscription *)transcription
{
    if (task != self.task || self.isShuttingDown) return;
    [self receiveLocalTranscription:transcription.formattedString result:nil final:NO error:nil];
}

- (void)speechRecognitionTask:(SFSpeechRecognitionTask *)task didFinishRecognition:(SFSpeechRecognitionResult *)result
{
    if (task != self.task || self.isShuttingDown) return;
    [self receiveLocalTranscription:result.bestTranscription.formattedString result:result final:YES error:task.error];
    if (task == self.task) [self endLocalRecognitionInput];
}

- (void)receiveLocalTranscription:(NSString *)transcription result:(SFSpeechRecognitionResult *)result
                          final:(BOOL)isFinal error:(NSError *)error
{
    NSUInteger generation = self.recognitionGeneration;
    self.localDecoderActivityUptime = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (transcription.length && isFinal) {
        self.lastLocalFinalUptime = now;
        if (self.isSpeaking || self.assistantStatusInputSuppressed || self.recognitionContainsSpeechOutput) {
            self.lastLocalFinalKind = @"during_output";
        } else if (ROBLocalWakePrefixLength(transcription) != NSNotFound) {
            self.lastLocalFinalKind = @"starts_with_name";
            self.lastAddressedFinalUptime = now;
        } else {
            self.lastLocalFinalKind = @"no_leading_name";
        }
    } else if (transcription.length) {
        [self snapshotLocalVisitorWindowAtFirstWords];
        self.lastLocalPartialUptime = now;
        if (![self.currentTextInput isEqualToString:transcription]) self.lastLocalTextChangeUptime = now;
        self.lastLocalPartialKind = (self.isSpeaking || self.assistantStatusInputSuppressed || self.recognitionContainsSpeechOutput)
            ? @"during_output" : (ROBLocalWakePrefixLength(transcription) == NSNotFound ? @"no_leading_name" : @"starts_with_name");
    }
    if (error) {
        self.lastLocalErrorUptime = now;
        self.lastLocalErrorDomain = error.domain;
        self.lastLocalErrorCode = error.code;
    }
    // A newer hypothesis (including Stop) supersedes the settled wording.
    if (transcription.length && ![self.settledLocalQuestion isEqualToString:transcription]) self.settledLocalQuestion = nil;
    BOOL noSpeech = [error.domain isEqual:@"kAFAssistantErrorDomain"] && error.code == 1110;
    BOOL emptyFinal = isFinal && !error && !transcription.length;
    BOOL recoveredQuestion = (noSpeech || emptyFinal) && [self recoverTerminalLocalQuestion:transcription generation:generation
        reason:noSpeech ? @"no_speech" : @"empty_final"];
    BOOL recoveredWake = !recoveredQuestion && [self recoverListeningWakeFromResult:result error:error generation:generation];
    // An error callback cannot authorize a positive action. Negative interruption remains available.
    if (!recoveredWake && !recoveredQuestion && (!error || ROBLocalSpeechContainsPriorityStop(transcription) || ROBLocalConversationEndPhrase(transcription))) {
        [self processLocalRecognitionTranscript:transcription isFinal:isFinal generation:generation];
    }
}

- (void)speechRecognitionTaskFinishedReadingAudio:(SFSpeechRecognitionTask *)task
{
    if (task != self.task || self.isShuttingDown || !self.speechRequest || self.speechRequest == self.endedLocalRequest) return;
    // Apple's own endpoint can precede our quiet timer. Stop submitting PCM to
    // this task while leaving buffered hypotheses and final delivery intact.
    self.endpointCaptureGeneration = self.captureGeneration;
    self.lastLocalEndpointUptime = NSProcessInfo.processInfo.systemUptime;
    [self endLocalRecognitionInput];
}

- (void)speechRecognitionTaskWasCancelled:(SFSpeechRecognitionTask *)task
{
    if (task == self.task && !self.isShuttingDown) [self scheduleRecognizerRestart];
}

- (void)speechRecognitionTask:(SFSpeechRecognitionTask *)task didFinishSuccessfully:(BOOL)success
{
    if (task != self.task || self.isShuttingDown) return;
    NSError *error = task.error;
    if (error || (success && self.deliveredLocalFinalGeneration != self.recognitionGeneration)) {
        [self receiveLocalTranscription:nil result:nil final:success error:error];
        if (task != self.task) return;
    }
    if (!success || error) {
        BOOL dictationIsDisabled = ([error.domain isEqual:@"kLSRErrorDomain"] && error.code == 201) ||
            [error.localizedDescription localizedCaseInsensitiveContainsString:@"Dictation are disabled"] ||
            [error.localizedDescription localizedCaseInsensitiveContainsString:@"Dictation is disabled"] ||
            [error.localizedDescription localizedCaseInsensitiveContainsString:@"Siri and Dictation are disabled"];
        if (dictationIsDisabled) {
            self.localRecognitionUnavailable = YES;
            [self teardownSpeechRecognition];
        } else {
            [self scheduleRecognizerRestart];
        }
        return;
    }
    // Roll over after Apple has finished the task, keeping the shared capture engine alive.
    [self teardownSpeechRecognition];
    [self startRecognizer];
}

#pragma mark - NSSpeechRecognizerDelegate


- (void)speechRecognizer:(NSSpeechRecognizer *)sender didRecognizeCommand:(NSString *)command
{
    if ([self.commands containsObject:command])
    {
        [[NSWorkspace sharedWorkspace] launchApplication:@"/Applications/Siri.app"];
    }
}


- (void) didSeeNewPerson:(NSString *)userID
{
    [self sayIt:[NSString stringWithFormat:@"Hello there person %@, I see you", userID]];
}


- (void) lostSightOfPerson:(NSString*)userID
{
    [self sayIt:[NSString stringWithFormat:@"Goodbye person %@", userID]];
}


- (void)sayIt:(NSString *)stringToSpeak
{
    [self sayIt:stringToSpeak completion:nil];
}

- (void)sayItIfNotQueued:(NSString *)stringToSpeak
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([stringToSpeak length] == 0) {
            NSLog(@"string is of zero-length");
            return;
        }

        for (AVSpeechUtterance *pendingUtterance in self.pendingSpeechUtterances) {
            if ([pendingUtterance.speechString isEqualToString:stringToSpeak]) {
                NSLog(@"Speech is already queued; suppressing duplicate: %@", stringToSpeak);
                return;
            }
        }

        AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:stringToSpeak];
        utterance.voice = [self voiceForText:stringToSpeak];
        if (![self.robsPersonalVoice isEqualToString:@""]) {
            NSLog(@"language = %@", utterance.voice.language);
        }
        [self enqueueSpeechUtterance:utterance];
        NSLog(@"Have started to say: %@", stringToSpeak);
    });
}

- (void)sayIt:(NSString *)stringToSpeak completion:(void (^)(BOOL finished))completion
{
    dispatch_async(dispatch_get_main_queue(), ^(){
        // Is the string zero-length?
        if ([stringToSpeak length] == 0) {
            NSLog(@"string is of zero-length");
            if (completion != nil) {
                completion(NO);
            }
            return;
        }
        AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:stringToSpeak];
        if (completion != nil) {
            [self.utteranceCompletions setObject:[completion copy] forKey:utterance];
        }
        utterance.voice = [self voiceForText:stringToSpeak];
        if (![self.robsPersonalVoice isEqualToString:@""]) {
            NSLog(@"language = %@", utterance.voice.language);
        }

        [self enqueueSpeechUtterance:utterance];
        NSLog(@"Have started to say: %@", stringToSpeak);
    });
}

- (BOOL)sayAssistantStatus:(NSString *)text completion:(void (^)(BOOL finished))completion
{
    if (!NSThread.isMainThread || self.isShuttingDown || self.hologramRecordingOwnsMicrophone || self.copilotSpeechStopOnly ||
        text.length == 0 || text.length > 2000 || self.pendingSpeechUtterances.count >= 8) { return NO; }
    // Do not interrupt an existing conversation or an authorization prompt.
    if (!self.assistantStatusInputSuppressed && (self.isSpeaking || self.pendingSpeechUtterances.count != 0)) { return NO; }
    if (!self.assistantStatusInputSuppressed) {
        self.assistantStatusResumeRecognition = self.microphoneTapInstalled;
    }
    self.assistantStatusInputSuppressed = YES;
    self.assistantStatusGeneration += 1;
    [self.debounceSpeechInputTimer invalidate];
    self.debounceSpeechInputTimer = nil;
    self.currentTextInput = @"";
    self.recognitionContainsSpeechOutput = YES;
    // Invalidate callbacks already queued before the announcement, including
    // the priority-Stop recognizer. UI/controller/hardware Stop stays live.
    [self teardownSpeechRecognition];
    self.recognizerStartInProgress = NO;
    AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:text];
    utterance.voice = [self voiceForText:text];
    if (completion) [self.utteranceCompletions setObject:[completion copy] forKey:utterance];
    [self enqueueSpeechUtterance:utterance];
    return YES;
}

- (BOOL)localSpeechRequestReceivesAudio
{
    SFSpeechAudioBufferRecognitionRequest *request = self.speechRequest;
    if (!request || self.endedLocalRequest == request || self.lastFedLocalRequest != request) { return NO; }
    return self.lastLocalBufferUptime > 0 && NSProcessInfo.processInfo.systemUptime - self.lastLocalBufferUptime < 1.5;
}

- (NSDictionary *)copilotVoiceInputDiagnostics
{
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    double dbfs = self.lastCaptureDBFS;
    BOOL recentTap = self.lastCaptureBufferUptime > 0 && now - self.lastCaptureBufferUptime < 1.5;
    return @{@"microphone_engine":@(self.audioEngine.isRunning), @"microphone_tap":@(self.microphoneTapInstalled),
             @"input_frames_recent":@([self localSpeechRequestReceivesAudio]),
             @"tap_frames_recent":@(recentTap),
             @"tap_rms_dbfs": recentTap && isfinite(dbfs) ? @(lround(dbfs)) : NSNull.null,
             @"tap_last_signal_age_ms": ROBLocalAgeMilliseconds(now, self.lastInputSignalUptime),
             @"asr_last_partial_age_ms": ROBLocalAgeMilliseconds(now, self.lastLocalPartialUptime),
             @"asr_last_final_age_ms": ROBLocalAgeMilliseconds(now, self.lastLocalFinalUptime),
             @"capture_sample_rate_hz": @(self.captureSampleRate), @"capture_channels": @(self.captureChannelCount),
             @"asr_request_generation": @(self.recognitionGeneration),
             @"asr_request_age_ms": ROBLocalAgeMilliseconds(now, self.localTaskStartUptime),
             @"asr_submitted_ms": @(self.speechRequest && self.lastFedLocalRequest == self.speechRequest ? llround(1000*self.localSubmittedSeconds) : 0),
             @"asr_processed_ms": @(llround(1000*self.localDecodedSeconds)),
             @"asr_decoder_activity_age_ms": ROBLocalAgeMilliseconds(now, self.localDecoderActivityUptime),
             @"asr_stalled_decoder_repairs": @(self.stalledDecoderRepairs),
             @"asr_last_final_kind": self.lastLocalFinalKind ?: @"none",
             @"asr_last_partial_kind": self.lastLocalPartialKind ?: @"none",
             @"asr_last_endpoint_age_ms": ROBLocalAgeMilliseconds(now, self.lastLocalEndpointUptime),
             @"asr_last_recovered_question_age_ms": ROBLocalAgeMilliseconds(now, self.lastRecoveredQuestionUptime),
             @"asr_recovered_question_count": @(self.localQuestionRecoveryCount),
             @"asr_last_question_recovery_reason": self.lastQuestionRecoveryReason ?: @"none",
             @"asr_last_question_recovery_scope": self.lastQuestionRecoveryScope ?: @"none",
             @"asr_last_endpoint_decision": self.lastLocalEndpointDecision ?: @"none",
             @"asr_last_repeat_age_ms": ROBLocalAgeMilliseconds(now, self.lastLocalRepeatUptime),
             @"asr_last_recovered_wake_age_ms": ROBLocalAgeMilliseconds(now, self.lastRecoveredWakeUptime),
             @"asr_last_addressed_final_age_ms": ROBLocalAgeMilliseconds(now, self.lastAddressedFinalUptime),
             @"asr_last_error_age_ms": ROBLocalAgeMilliseconds(now, self.lastLocalErrorUptime),
             @"asr_last_error_domain": self.lastLocalErrorDomain ?: @"",
             @"asr_last_error_code": @(self.lastLocalErrorCode),
             @"input_repair_attempts":@(self.inputRepairAttempts),
             @"speech_authorized":@([SFSpeechRecognizer authorizationStatus] == SFSpeechRecognizerAuthorizationStatusAuthorized),
             @"on_device_request":@(self.speechRequest.requiresOnDeviceRecognition),
             @"on_device_supported":@(self.speechRecognizer.supportsOnDeviceRecognition),
             @"recognizer_available":@(self.speechRecognizer.isAvailable), @"recognizer_disabled":@(self.localRecognitionUnavailable),
             @"task_state": self.task ? @(self.task.state) : @(-1), @"recording_owns_input":@(self.hologramRecordingOwnsMicrophone),
             @"answer_sequence": @(self.answerSequence), @"answer_state": self.answerState ?: @"none",
             @"answer_queued_uptime": @(self.answerQueuedUptime), @"answer_ended_uptime": @(self.answerEndedUptime)};
}

- (BOOL)hasPendingLocalMicrophoneText
{
    return self.speechRequest && !self.recognitionContainsSpeechOutput && self.currentTextInput.length &&
        self.deliveredLocalFinalGeneration != self.recognitionGeneration;
}

- (BOOL)isLocalCopilotVoiceReady
{
    // Apple can keep a live on-device request in Starting until the first words arrive.
    // Require recent microphone frames for this exact request, including after a TTS reset.
    BOOL acceptingAudio = self.task && (self.task.state == SFSpeechRecognitionTaskStateStarting ||
                                        self.task.state == SFSpeechRecognitionTaskStateRunning);
    return NSThread.isMainThread && !self.isShuttingDown && !self.hologramRecordingOwnsMicrophone &&
        !self.isSpeaking && !self.assistantStatusInputSuppressed && !self.recognitionContainsSpeechOutput &&
        !self.localRecognitionUnavailable && self.microphoneTapInstalled && self.audioEngine.isRunning &&
        self.speechRecognizer.isAvailable && self.speechRecognizer.supportsOnDeviceRecognition &&
        self.speechRequest.requiresOnDeviceRecognition && acceptingAudio && [self localSpeechRequestReceivesAudio] &&
        [SFSpeechRecognizer authorizationStatus] == SFSpeechRecognizerAuthorizationStatusAuthorized;
}

- (BOOL)sayConversationalCameraFilmingCue:(NSString *)text completion:(void (^)(BOOL finished))completion
{
    // This lane receives only the native camera notice. A final privacy close can be
    // honored over it because none of its own words is a privacy directive.
    if (![text hasPrefix:@"Start filming now. "] ||
        [text rangeOfString:@"sleep" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [text rangeOfString:@"end conversation" options:NSCaseInsensitiveSearch].location != NSNotFound) return NO;
    if (![self sayCopilotCue:text completion:completion]) return NO;
    self.nativeCameraFilmingCue = YES;
    return YES;
}

- (BOOL)sayCopilotCue:(NSString *)text completion:(void (^)(BOOL finished))completion
{
    // Native action descriptions and challenges must be spoken in full. Reject a
    // cue containing an actual interruption phrase rather than hearing our own Stop.
    if (!NSThread.isMainThread || self.isShuttingDown || self.hologramRecordingOwnsMicrophone ||
        self.assistantStatusInputSuppressed || self.isSpeaking || self.pendingSpeechUtterances.count != 0 ||
        text.length == 0 || text.length > 2000 || ROBLocalSpeechContainsPriorityStop(text)) { return NO; }
    [self.debounceSpeechInputTimer invalidate];
    self.debounceSpeechInputTimer = nil;
    self.currentTextInput = @"";
    self.assistantStatusGeneration += 1;
    self.assistantStatusResumeRecognition = self.microphoneTapInstalled;
    self.nativeCameraFilmingCue = NO;
    self.copilotSpeechStopOnly = YES;
    self.fixedListeningAcknowledgement = [text isEqual:@"Listening."];
    self.assistantStatusInputSuppressed = YES;
    self.recognitionContainsSpeechOutput = YES;
    self.copilotSpeechCompletion = completion;
    self.copilotSpeechFinished = NO;
    AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:text];
    utterance.voice = [self voiceForText:text];
    __weak typeof(self) weakSelf = self;
    [self.utteranceCompletions setObject:[^(BOOL finished) { weakSelf.copilotSpeechFinished = finished; } copy] forKey:utterance];
    [self enqueueSpeechUtterance:utterance];
    if (self.microphoneTapInstalled && !self.task) { [self startRecognizer]; }
    return YES;
}

- (void)noteQueuedConversationAnswer
{
    AVSpeechUtterance *utterance = self.pendingSpeechUtterances.lastObject;
    if (!utterance || utterance == self.lastConversationAnswer) return;
    self.lastConversationAnswer = utterance;
    self.answerSequence++;
    self.answerState = @"queued";
    self.answerQueuedUptime = NSProcessInfo.processInfo.systemUptime;
    self.answerEndedUptime = 0;
}

- (BOOL)sayCopilotReadback:(NSString *)text completion:(void (^)(BOOL finished))completion
{
    NSString *spoken = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!spoken.length) { return NO; }
    // Preserve the spoken meaning while keeping the interruption keywords free
    // for the human using the microphone during playback.
    NSArray *replacements = @[@[@"\\b(?:do not|don['’]?t)\\s+move\\b", @"remain still"],
                              @[@"\\bstop\\b", @"halt"], @[@"\\bwait\\b", @"pause"]];
    for (NSArray *pair in replacements) {
        spoken = [spoken stringByReplacingOccurrencesOfString:pair[0] withString:pair[1]
            options:NSRegularExpressionSearch | NSCaseInsensitiveSearch range:NSMakeRange(0, spoken.length)];
    }
    spoken = [spoken stringByReplacingOccurrencesOfString:@"**" withString:@""];
    spoken = [spoken stringByReplacingOccurrencesOfString:@"`" withString:@""];
    if (spoken.length > 500) {
        NSRange range = [spoken rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@".!?\n"]
                                                options:NSBackwardsSearch range:NSMakeRange(0, 460)];
        if (range.location == NSNotFound) {
            range = [spoken rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet
                                             options:NSBackwardsSearch range:NSMakeRange(0, 460)];
        }
        spoken = range.location == NSNotFound ? @"Astra returned a long reply." : [spoken substringToIndex:NSMaxRange(range)];
        spoken = [spoken stringByAppendingString:@" Ask me for more detail."];
    }
    return [self sayCopilotCue:spoken completion:completion];
}

- (void)finishAssistantStatusInputSuppression
{
    NSUInteger generation = self.assistantStatusGeneration;
    // Retain suppression through the acoustic tail and cancelled utterances.
    // The fixed single-word wake acknowledgement contains no command or approval.
    // Resume promptly after "Listening" so an immediate follow-up keeps its first word.
    NSTimeInterval speakerTail = self.copilotSpeechStopOnly && self.fixedListeningAcknowledgement ? 0.12 : 0.5;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(speakerTail * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.isShuttingDown || !self.assistantStatusInputSuppressed ||
            generation != self.assistantStatusGeneration || self.pendingSpeechUtterances.count != 0) { return; }
        BOOL resume = self.assistantStatusResumeRecognition;
        void (^copilotDone)(BOOL) = self.copilotSpeechCompletion;
        BOOL spoken = self.copilotSpeechFinished;
        self.copilotSpeechCompletion = nil;
        self.copilotSpeechFinished = NO;
        self.assistantStatusResumeRecognition = NO;
        [self teardownSpeechRecognition];
        self.recognitionContainsSpeechOutput = NO;
        self.currentTextInput = @"";
        self.assistantStatusInputSuppressed = NO;
        self.copilotSpeechStopOnly = NO;
        self.nativeCameraFilmingCue = NO;
        // Avoid didFinishProcessingSpeech: that delegate opens a Gemini wake
        // window. An assistant status must preserve the existing wake state.
        if (resume && self.microphoneTapInstalled && !self.hologramRecordingOwnsMicrophone) {
            [self startRecognizer];
        }
        if (copilotDone) {
            if (!spoken || !resume) { copilotDone(spoken); }
            else { [self finishCopilotSpeechWhenReady:generation deadline:NSProcessInfo.processInfo.systemUptime + 2
                                           completion:copilotDone]; }
        }
    });
}

- (void)finishCopilotSpeechWhenReady:(NSUInteger)generation deadline:(NSTimeInterval)deadline
                         completion:(void (^)(BOOL))completion
{
    if (self.isShuttingDown || self.hologramRecordingOwnsMicrophone || generation != self.assistantStatusGeneration) {
        completion(NO); return;
    }
    if (self.isLocalCopilotVoiceReady) { completion(YES); return; }
    if (NSProcessInfo.processInfo.systemUptime >= deadline) { completion(NO); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self finishCopilotSpeechWhenReady:generation deadline:deadline completion:completion];
    });
}

- (void)sayAnimationGreeting:(NSString *)text completion:(void (^)(BOOL finished))completion
{
    if (!NSThread.isMainThread || self.isShuttingDown || text.length == 0) {
        if (completion) completion(NO);
        return;
    }
    AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:text];
    utterance.voice = [self voiceForText:text];
    if (completion) [self.utteranceCompletions setObject:[completion copy] forKey:utterance];
    [self enqueueSpeechUtterance:utterance];
}

- (void)sayPersonalityText:(NSString *)text provider:(NSString *)provider completion:(void (^)(BOOL finished))completion
{
    void (^enqueue)(void) = ^{
        if (text.length == 0 || self.isShuttingDown) {
            if (completion) completion(NO);
            return;
        }
        AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:text];
        NSString *key = [@"com.orbitusrobotics.cerebro.realtime.voice." stringByAppendingString:provider];
        NSString *identifier = [NSUserDefaults.standardUserDefaults stringForKey:key];
        AVSpeechSynthesisVoice *voice = identifier.length > 0 ? [AVSpeechSynthesisVoice voiceWithIdentifier:identifier] : nil;
        utterance.voice = voice ?: [self voiceForText:text];
        utterance.pitchMultiplier = [provider isEqualToString:@"openai"] ? 0.93f : 1.08f;
        if (completion) [self.utteranceCompletions setObject:[completion copy] forKey:utterance];
        [self enqueueSpeechUtterance:utterance];
    };
    if (NSThread.isMainThread) enqueue();
    else dispatch_async(dispatch_get_main_queue(), enqueue);
}

- (void)sayStageShowText:(NSString *)stringToSpeak completion:(void (^)(BOOL finished))completion
{
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *trimmed = [stringToSpeak stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (trimmed.length == 0) {
            if (completion != nil) {
                completion(NO);
            }
            return;
        }

        NSMutableArray<NSString *> *sentences = [NSMutableArray array];
        [trimmed enumerateSubstringsInRange:NSMakeRange(0, trimmed.length)
                                   options:NSStringEnumerationBySentences
                                usingBlock:^(NSString *substring, NSRange substringRange, NSRange enclosingRange, BOOL *stop) {
            NSString *sentence = [substring stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (sentence.length > 0) {
                [sentences addObject:sentence];
            }
        }];
        if (sentences.count == 0) {
            [sentences addObject:trimmed];
        }

        [sentences enumerateObjectsUsingBlock:^(NSString *sentence, NSUInteger index, BOOL *stop) {
            AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:sentence];
            utterance.voice = [self voiceForText:sentence];
            // A third of a second is perceptible enough for a punchline or
            // explanation to land without making a live show feel sluggish.
            utterance.postUtteranceDelay = index + 1 == sentences.count ? 0.18 : 0.34;
            if (index + 1 == sentences.count && completion != nil) {
                [self.utteranceCompletions setObject:[completion copy] forKey:utterance];
            }
            [self enqueueSpeechUtterance:utterance];
        }];
        NSLog(@"Queued %lu paced stage-show sentence(s)", (unsigned long)sentences.count);
    });
}
- (void)handlePersonalVoiceAccess {
    AVSpeechSynthesisPersonalVoiceAuthorizationStatus status = [AVSpeechSynthesizer personalVoiceAuthorizationStatus];

    if (status == AVSpeechSynthesisPersonalVoiceAuthorizationStatusAuthorized) {
        NSLog(@"Personal Voice access is already authorized.");
        [self retrieveAndUsePersonalVoices];
    } else if (status == AVSpeechSynthesisPersonalVoiceAuthorizationStatusNotDetermined) {
        NSLog(@"Requesting Personal Voice authorization...");
        [AVSpeechSynthesizer requestPersonalVoiceAuthorizationWithCompletionHandler:^(AVSpeechSynthesisPersonalVoiceAuthorizationStatus newStatus) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (newStatus == AVSpeechSynthesisPersonalVoiceAuthorizationStatusAuthorized) {
                    NSLog(@"Authorization granted. Retrieving voices.");
                    [self retrieveAndUsePersonalVoices];
                } else {
                    NSLog(@"Authorization denied or unsupported.");
                }
            });
        }];
    } else {
        NSLog(@"Personal Voice access is denied or unsupported. Status: %ld", (long)status);
    }
}

- (void)retrieveAndUsePersonalVoices {
    NSArray<AVSpeechSynthesisVoice *> *availableVoices = [AVSpeechSynthesisVoice speechVoices];
    
    for (AVSpeechSynthesisVoice *voice in availableVoices) {
        if (voice.voiceTraits & AVSpeechSynthesisVoiceTraitIsPersonalVoice) {
            NSLog(@"Found personal voice: %@ - %@", voice.name, voice.identifier);
            self.robsPersonalVoice = voice.identifier;
            return;
        }
    }
    
    NSLog(@"No personal voices found.");
}
- (void) setOutputLanguage:(NSString *)language
{
    NSLog(@"language = %@", language);
    self.currentOutputLanguage = [language copy];
    [self reloadVoicePreferences];
    AVSpeechSynthesisVoice *newVoice = nil;
    if ([language hasPrefix:@"en-"]) {
        newVoice = [self preferredVoiceForDefaultsKey:ROBEnglishVoiceIdentifierDefaultsKey
                                     languagePrefixes:@[@"en-"]
                                    preferredLanguage:language];
    } else if ([language hasPrefix:@"es-"]) {
        newVoice = [self preferredVoiceForDefaultsKey:ROBSpanishVoiceIdentifierDefaultsKey
                                     languagePrefixes:@[@"es-"]
                                    preferredLanguage:language];
    } else if ([language hasPrefix:@"ja-"]) {
        newVoice = [self preferredVoiceForDefaultsKey:ROBJapaneseVoiceIdentifierDefaultsKey
                                     languagePrefixes:@[@"ja-"]
                                    preferredLanguage:@"ja-JP"];
    } else if ([language hasPrefix:@"zh-"] || [language hasPrefix:@"yue-"]) {
        NSString *preferredChineseLanguage = @"zh-CN";
        if ([language hasPrefix:@"zh-TW"] || [language hasPrefix:@"zh-Hant"]) {
            preferredChineseLanguage = @"zh-TW";
        } else if ([language hasPrefix:@"zh-HK"] || [language hasPrefix:@"yue-"]) {
            preferredChineseLanguage = @"yue-HK";
        }
        newVoice = [self preferredVoiceForDefaultsKey:ROBChineseVoiceIdentifierDefaultsKey
                                     languagePrefixes:@[@"zh-", @"yue-"]
                                    preferredLanguage:preferredChineseLanguage];
    } else {
        newVoice = [self bestInstalledVoiceForLanguage:language];
    }
    if (newVoice != nil) {
        self.robsDefaultVoice = newVoice;
    }
    [self sayIt:[NSString stringWithFormat:@"Language set to %@", language]];
}


- (void)stopIt:(id)sender {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self stopIt:sender];
        });
        return;
    }
    NSLog(@"stopping");
    // stopSpeaking clears AVSpeechSynthesizer's whole queue, but queued
    // utterances are not guaranteed to each produce a delegate callback.
    [self cancelPendingSpeech];
}

- (void)shutdown {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self shutdown];
        });
        return;
    }
    if (self.isShuttingDown) {
        return;
    }
    self.isShuttingDown = YES;
    [self.inputHealthTimer invalidate]; self.inputHealthTimer = nil;
    void (^copilotDone)(BOOL) = self.copilotSpeechCompletion;
    self.copilotSpeechCompletion = nil;
    self.copilotSpeechStopOnly = NO;
    self.nativeCameraFilmingCue = NO;
    self.copilotSpeechFinished = NO;
    self.assistantStatusGeneration += 1;
    self.assistantStatusInputSuppressed = NO;
    self.assistantStatusResumeRecognition = NO;
    self.recognizerRestartScheduled = NO;
    [self.debounceSpeechInputTimer invalidate];
    self.debounceSpeechInputTimer = nil;
    [self teardownSpeechRecognition];
    [self teardownAudioCapture];
    [self.pendingSpeechUtterances removeAllObjects];
    [self.utteranceCompletions removeAllObjects];
    self.isSpeaking = false;
    self.speechQueueCancellationInProgress = YES;
    [self.avSpeechSynthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    self.speechQueueCancellationInProgress = NO;
    if (copilotDone) { copilotDone(NO); }
}


#pragma mark - Switch Emotions


- (void) switchMood_anger
{
    self.emotion = anger;
}


- (void) switchMood_joy
{
    self.emotion = joy;
}


- (void) switchMood_neutral
{
    self.emotion = neutral;
}


- (void) switchMood_sadness
{
    self.emotion = sadness;
}


- (void) switchMood_fear
{
    self.emotion = fear;
}

@end
