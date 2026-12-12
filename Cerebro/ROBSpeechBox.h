//
//  SpeechBox.h
//  Cerebro
//
//  Created by Rob Makina on 1/2/18.
//  Copyright © 2018 Rob Makina. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <Cocoa/Cocoa.h>
#import <AVFoundation/AVFoundation.h>
#import <Speech/SFSpeechRecognizer.h>

FOUNDATION_EXPORT NSString * _Nonnull const ROBEnglishVoiceIdentifierDefaultsKey;
FOUNDATION_EXPORT NSString * _Nonnull const ROBJapaneseVoiceIdentifierDefaultsKey;
FOUNDATION_EXPORT NSString * _Nonnull const ROBSpanishVoiceIdentifierDefaultsKey;
FOUNDATION_EXPORT NSString * _Nonnull const ROBChineseVoiceIdentifierDefaultsKey;
FOUNDATION_EXPORT NSString * _Nonnull const ROBSpeechVoicePreferencesDidChangeNotification;
FOUNDATION_EXPORT NSString * _Nonnull const ROBSpeechAcknowledgementPhraseDefaultsKey;
FOUNDATION_EXPORT NSString * _Nonnull const ROBDefaultSpeechAcknowledgementPhrase;
FOUNDATION_EXPORT NSArray<NSString *> * _Nonnull ROBResolvedSpeechAcknowledgementPhrases(void);
FOUNDATION_EXPORT NSString * _Nonnull ROBResolvedSpeechAcknowledgementPhrase(void);
/// Returns the end of a leading "Hey Rob" address, or NSNotFound for ordinary speech.
FOUNDATION_EXPORT NSUInteger ROBLocalWakePrefixLength(NSString * _Nullable transcript);
FOUNDATION_EXPORT BOOL ROBLocalConversationEndPhrase(NSString * _Nullable transcript);
/// Match only the dedicated addressed local command grammar. Matching text alone confers no authority.
FOUNDATION_EXPORT NSString * _Nullable ROBLocalPowerCommand(NSString * _Nullable transcript);
/// Local interruption only; this predicate never grants positive authority.
FOUNDATION_EXPORT BOOL ROBLocalSpeechContainsPriorityStop(NSString * _Nullable transcript);

@class ROBSpeechBox;
@protocol ROBSpeechDelegate <NSObject>

- (void)willStartProcessingSpeech;
- (void)didFinishProcessingSpeech;
- (void)inputText:(NSString *)textInput;
- (void)willSpeakWord:(NSRange)characterRange ofString:(NSString *)string;

@optional
- (void)localMicrophoneInputWasInterrupted;
- (void)didRecognizeLocalConversationEnd;
- (BOOL)consumeFreshPowerWakeFromSpeechBox:(ROBSpeechBox *)source;
- (void)speechBox:(ROBSpeechBox *)source didRecognizeLocalPowerCommand:(NSString *)command;
- (void)didRecognizeLocalPriorityStop:(NSString *)transcript;
/// Exactly one clean final transcript, captured by the on-device recognizer.
- (void)didRecognizeLocalMicrophoneText:(NSString *)transcript;
/// A settled question from an unsuccessful local endpoint may receive an on-device, text-only answer.
- (void)speechBox:(ROBSpeechBox *)source didRecoverLocalConversationQuestion:(NSString *)question;
/// The controller checks the live greeting and current anonymous presence before and after endpointing.
- (BOOL)canRecoverLocalVisitorQuestionFromSpeechBox:(ROBSpeechBox *)source;
- (void)speechBox:(ROBSpeechBox *)source didRecoverLocalVisitorQuestion:(NSString *)question;
/// An incomplete, settled named utterance may only request this fixed local repeat cue.
- (BOOL)speechBoxRequestsLocalRepeat:(ROBSpeechBox *)source;
- (BOOL)acceptLocalMicrophoneAuthorization:(NSString *)transcript;
- (BOOL)shouldFinalizeLocalMicrophoneAuthorization:(NSString *)transcript;
- (void)didCaptureAudioBuffer:(AVAudioPCMBuffer *)buffer;

@end

@interface ROBSpeechBox : NSObject <NSSpeechRecognizerDelegate>
{
    
}
@property (nonatomic, weak) id<ROBSpeechDelegate> delegate;
@property (atomic, assign) BOOL isSpeaking;
/// Assistant announcements temporarily suppress both microphone consumers.
@property (atomic, readonly) BOOL assistantStatusInputSuppressed;
/// Availability of this Mac's on-device microphone recognizer, not speaker identity.
@property (nonatomic, readonly, getter=isLocalCopilotVoiceReady) BOOL localCopilotVoiceReady;
/// Changes when the microphone is released or replaced, including exclusive recording.
@property (atomic, readonly) NSUInteger captureGeneration;
@property (nonatomic, readonly) BOOL hasPendingLocalMicrophoneText;
@property (nonatomic, readonly, copy) NSDictionary *copilotVoiceInputDiagnostics;

@property (readwrite, retain) NSString *emotion;
@property (readwrite, retain) NSMutableArray *commands;
@property (readwrite, retain) NSString *previousInputText_1;
@property (readwrite, retain) NSString *previousInputAnswer_1;
@property (readwrite, retain) NSString *previousInputText_2;
@property (readwrite, retain) NSString *previousInputAnswer_2;
@property (readwrite, retain) NSString *previousInputText_3;
@property (readwrite, retain) NSString *previousInputAnswer_3;

- (void) didSeeNewPerson:(NSString *)userID;
- (void) lostSightOfPerson:(NSString*)userID;
- (void) sayIt:(NSString *)stringToSpeak;
- (void)sayArmAuthorizationPrompt:(NSString *)question;
- (void) sayItIfNotQueued:(NSString *)stringToSpeak;
- (void)sayIt:(NSString *)stringToSpeak completion:(void (^ _Nullable)(BOOL finished))completion;
/// Main-thread, local speech only. Never routes text to Gemini or authorization.
/// True only during delivery of a clean, addressed, wake-only microphone final.
@property (nonatomic, readonly) BOOL deliveringLocalPowerWake;
/// Available exactly once while delivering a clean final microphone power directive to its delegate.
- (BOOL)consumeLocalPowerCommand:(NSString *)command;
- (BOOL)consumeRecoveredLocalConversationQuestion:(NSString *)question;
- (BOOL)consumeRecoveredLocalVisitorQuestion:(NSString *)question;
- (BOOL)sayAssistantStatus:(NSString *)text completion:(void (^ _Nullable)(BOOL finished))completion;
/// These local utterances preserve the microphone's priority Stop lane. Completion
/// runs after the speaker tail and restoration of a fresh recognition request.
- (BOOL)sayCopilotReadback:(NSString *)text completion:(void (^ _Nullable)(BOOL finished))completion;
/// Tag the just-accepted spoken answer for text-free synthesis diagnostics.
- (void)noteQueuedConversationAnswer;
- (BOOL)sayConversationalCameraFilmingCue:(NSString *)text completion:(void (^ _Nullable)(BOOL finished))completion;
- (BOOL)sayCopilotCue:(NSString *)text completion:(void (^ _Nullable)(BOOL finished))completion;
- (void)sayPersonalityText:(NSString *)text provider:(NSString *)provider completion:(void (^ _Nullable)(BOOL finished))completion;
/// Stage delivery keeps normal ROB speech responsive while adding a small
/// punctuation-aware pause between sentences and before the next show cue.
- (void)sayStageShowText:(NSString *)stringToSpeak completion:(void (^ _Nullable)(BOOL finished))completion;
/// Enqueued synchronously on the main thread so animation Stop cannot race a deferred enqueue.
- (void)sayAnimationGreeting:(NSString *)text completion:(void (^ _Nullable)(BOOL finished))completion;
- (void) stopIt:(id)sender;
- (void) setOutputLanguage:(NSString *)language;
- (void) startRecognizer;
/// Checks Apple's permission from Cerebro and starts the local listener if allowed.
- (void)requestLocalVoiceInputAuthorization:(void (^ _Nullable)(SFSpeechRecognizerAuthorizationStatus))completion
    NS_SWIFT_NAME(requestLocalVoiceInputAuthorization(_:));
- (void) reloadVoicePreferences;
- (void) shutdown;

- (void) switchMood_anger;
- (void) switchMood_joy;
- (void) switchMood_neutral;
- (void) switchMood_sadness;
- (void) switchMood_fear;

@end
