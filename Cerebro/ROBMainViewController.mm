//
//  GameViewController.m
//  Cerebro
//
//  Created by Rob Makina on 1/1/18.
//  Copyright © 2018 Rob Makina. All rights reserved.
//
#import "AppDelegate.h"
#import "ROBMainViewController.h"
#import "ROBPersonTrackingPolicy.h"
#import "ROBPersonTrackingPreferences.h"
#import "ROBSerialBox.h"
#import "ROBBaseSerialConsoleWindowController.h"
#import "ROBBaseControllerModel.h"
#import "ROBSpeechBox.h"
#import "ROBKeyboardControlsViewController.h"
#import "ROBTorsoControlsViewController.h"
#import "ROBSCNViewController.h"
#import "ROBPythonRuntime.h"
#import "ROBSystemDependencyManager.h"

#import "ROBNiTEManager.h"
#import "ROBConsciousness.h"
#import "SimpleUserTrackerTaskController.h"
#import "AudioInputTaskController.h"
#import "JoinWifiTaskController.h"

#import <Vision/Vision.h>
#import <math.h>
#import <unistd.h>

// Acknowledging each controller frame must never perform DNS/reverse DNS.
// gethostname reads the local kernel hostname; cache it for this process.
static NSString *ROBControllerAcknowledgementHostName(void)
{
    static NSString *hostName;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        char name[256] = {0};
        if (gethostname(name, sizeof(name) - 1) == 0) {
            hostName = [NSString stringWithUTF8String:name];
        }
        if (hostName.length == 0) {
            hostName = @"Mac";
        }
    });
    return hostName;
}


#define kMaxFollowingSpeed 50
#define kMAXFOLLOWDISTANCE 1100
#define kTrackingMidpointX -200
#define kTrackingMidpointY 200

static NSTimeInterval const kRobotActionControllerFreshnessSeconds = 3.5;
static NSTimeInterval const kRobotActionApprovalLifetimeSeconds = 30.0;
static NSTimeInterval const kRobotActionExecutionLifetimeSeconds = 60.0;
static NSTimeInterval const kROBConversationContinuationWindowSeconds = 15.0;
static NSTimeInterval const kROBPersonTrackingFilterResetSeconds = 0.5;
static double const kROBPersonTrackingApproachFilterAlpha = 0.65;
static double const kROBPersonTrackingRetreatFilterAlpha = 0.25;
static double const kROBPersonTrackingFilterCenter = 0.5;
static double const kROBPersonTrackingFilterStopBand = 0.06;
static int const kROBPersonTrackingMaximumUpperDownOffset = 40;
static int const kROBPersonTrackingMaximumUpperUpOffset = 200;
static int const kROBPersonTrackingUprightEntryPanStepTargets = 100;
static NSTimeInterval const kROBPersonTrackingUprightRestSeconds = 15.0;
static double const kROBPersonTrackingDownwardSpeedRatio = 0.2;
static NSTimeInterval const kROBPersonTrackingFaceFreshnessSeconds = 0.75;
static NSTimeInterval const kROBPersonTrackingMainPoseFreshnessSeconds = 1.0;
static NSTimeInterval const kROBPersonTrackingInstaPoseFreshnessSeconds = 3.0;
static NSTimeInterval const kROBPersonTrackingAttentionReturnSeconds = 8.0;
static NSTimeInterval const kROBPersonTrackingDistanceDwellSeconds = 0.75;
static NSTimeInterval const kROBPersonTrackingHighPoseDwellSeconds = 0.5;
static double const kROBPersonTrackingHighPoseEntryY = 0.72;
static double const kROBPersonTrackingHighPoseResetY = 0.62;
static double const kROBPersonTrackingTooCloseMeters = 0.9;
static double const kROBPersonTrackingTooFarMeters = 2.8;
static NSTimeInterval const kROBTrainingSwordFreshnessSeconds = 0.5;
static NSString * const ROBDevelopmentModeDefaultsKey = @"ROBDevelopmentMode";
static NSString * const ROBShowControllerInputDiagnosticsNotification = @"ROBShowControllerInputDiagnostics";
static NSString * const ROBDevelopmentModeDidChangeNotification = @"ROBDevelopmentModeDidChange";
static NSString * const ROBGeminiVideoSourceSettingsDidChangeNotification = @"ROBGeminiVideoSourceSettingsDidChange";
static NSString * const ROBFaceIdentityConversationCueNotification = @"ROBFaceIdentityConversationCue";
static NSString * const ROBFaceIdentityTrackingDidUpdateNotification = @"ROBFaceIdentityTrackingDidUpdate";
static NSString * const ROBStageShowStateDidChangeNotification = @"ROBStageShowStateDidChange";
static NSString * const ROBHeadlessLiveStartupStopRequestedNotification = @"ROBHeadlessLiveStartupStopRequested";
static NSString * const ROBInsta360HumanPoseDidUpdateNotification = @"ROBInsta360HumanPoseDidUpdate";
static NSString * const ROBHandWaveDidDetectNotification = @"ROBHandWaveDidDetect";
static NSString * const ROBTrainingSwordDidUpdateNotification = @"ROBTrainingSwordDidUpdate";

static double ROBPersonTrackingFilterCoordinate(
    double previous,
    double observed
) {
    const double previousError = previous - kROBPersonTrackingFilterCenter;
    const double observedError = observed - kROBPersonTrackingFilterCenter;
    if (fabs(observedError) <= kROBPersonTrackingFilterStopBand
        || previousError * observedError <= 0.0) {
        // Do not let filter lag continue driving after the camera has centered
        // the face or the observation has crossed the center line.
        return observed;
    }
    const BOOL approachingCenter = fabs(observedError) < fabs(previousError);
    const double alpha = approachingCenter
        ? kROBPersonTrackingApproachFilterAlpha
        : kROBPersonTrackingRetreatFilterAlpha;
    return previous + alpha * (observed - previous);
}

static int ROBCompareUInt16(const void *left, const void *right) {
    const uint16_t lhs = *(const uint16_t *)left;
    const uint16_t rhs = *(const uint16_t *)right;
    return lhs < rhs ? -1 : (lhs > rhs ? 1 : 0);
}

#import "AVFoundation/AVFoundation.h"
#import "Cerebro-Swift.h"

@implementation ROBAlignedDepthFrame

- (instancetype)initWithMillimetersLittleEndian:(NSData *)millimetersLittleEndian
                                          width:(NSUInteger)width
                                         height:(NSUInteger)height
                                       sequence:(uint64_t)sequence
                           timestampNanoseconds:(uint64_t)timestampNanoseconds
{
    self = [super init];
    if (self) {
        _millimetersLittleEndian = [millimetersLittleEndian copy];
        _width = width;
        _height = height;
        _sequence = sequence;
        _timestampNanoseconds = timestampNanoseconds;
    }
    return self;
}

@end

@interface ROBConversationMessage : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) BOOL fromUser;
@property (nonatomic, strong) NSDate *date;
@end

@implementation ROBConversationMessage
@end

static const NSUInteger ROBConversationLogMaximumMessages = 300;
static const NSTimeInterval ROBConversationLogRetentionInterval = 7 * 24 * 60 * 60;

/// A compact, native AppKit action tile for the main workspace header. The
/// symbol carries the meaning at a glance while the restrained accent fill
/// keeps the communication workspace visually dominant.
@interface ROBWorkspaceHeaderButton : NSButton
@property (nonatomic, strong) NSColor *robAccentColor;
@property (nonatomic, assign) BOOL robEmphasized;
@property (nonatomic, assign) BOOL robCircular;
@property (nonatomic, assign) BOOL robPointerInside;
@property (nonatomic, strong) NSTrackingArea *robTrackingArea;
- (instancetype)initWithTitle:(NSString *)title
                    symbolName:(NSString *)symbolName
                fallbackSymbol:(NSString *)fallbackSymbol
                   accentColor:(NSColor *)accentColor
                    emphasized:(BOOL)emphasized
                        target:(id)target
                        action:(SEL)action;
- (void)refreshContentAppearance;
@end

@implementation ROBWorkspaceHeaderButton

- (instancetype)initWithTitle:(NSString *)title
                    symbolName:(NSString *)symbolName
                fallbackSymbol:(NSString *)fallbackSymbol
                   accentColor:(NSColor *)accentColor
                    emphasized:(BOOL)emphasized
                        target:(id)target
                        action:(SEL)action
{
    self = [super initWithFrame:NSZeroRect];
    if (self) {
        self.title = title;
        self.target = target;
        self.action = action;
        self.robAccentColor = accentColor;
        self.robEmphasized = emphasized;
        self.bordered = NO;
        self.wantsLayer = YES;
        self.focusRingType = NSFocusRingTypeExterior;
        self.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        self.imageScaling = NSImageScaleProportionallyDown;
        self.imagePosition = title.length > 0 ? NSImageLeading : NSImageOnly;
        self.imageHugsTitle = YES;
        [self setButtonType:NSButtonTypeMomentaryChange];

        NSImage *symbol = [NSImage imageWithSystemSymbolName:symbolName
                                   accessibilityDescription:title];
        if (symbol == nil && fallbackSymbol.length > 0) {
            symbol = [NSImage imageWithSystemSymbolName:fallbackSymbol
                               accessibilityDescription:title];
        }
        NSImageSymbolConfiguration *symbolConfiguration = [NSImageSymbolConfiguration
            configurationWithPointSize:title.length > 0 ? 14 : 25
                                  weight:NSFontWeightSemibold];
        symbol = [symbol imageWithSymbolConfiguration:symbolConfiguration];
        self.image = symbol;
        [self refreshContentAppearance];
    }
    return self;
}

- (BOOL)wantsUpdateLayer
{
    return YES;
}

- (void)refreshContentAppearance
{
    NSColor *foreground = self.robEmphasized ? NSColor.whiteColor : NSColor.labelColor;
    if (self.title.length > 0) {
        self.attributedTitle = [[NSAttributedString alloc]
            initWithString:self.title
                attributes:@{
                    NSFontAttributeName: self.font,
                    NSForegroundColorAttributeName: foreground
                }];
    }
    self.contentTintColor = self.robEmphasized
        ? NSColor.whiteColor
        : (self.robAccentColor ?: NSColor.controlAccentColor);
    [self setNeedsDisplay:YES];
}

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (self.robTrackingArea != nil) {
        [self removeTrackingArea:self.robTrackingArea];
    }
    self.robTrackingArea = [[NSTrackingArea alloc]
        initWithRect:NSZeroRect
             options:(NSTrackingMouseEnteredAndExited |
                      NSTrackingActiveInActiveApp |
                      NSTrackingInVisibleRect)
               owner:self
            userInfo:nil];
    [self addTrackingArea:self.robTrackingArea];
}

- (void)mouseEntered:(NSEvent *)event
{
    self.robPointerInside = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event
{
    self.robPointerInside = NO;
    [self setNeedsDisplay:YES];
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    [self setNeedsDisplay:YES];
}

- (void)viewDidChangeEffectiveAppearance
{
    [super viewDidChangeEffectiveAppearance];
    [self refreshContentAppearance];
}

- (void)updateLayer
{
    [super updateLayer];
    NSColor *accent = self.robAccentColor ?: NSColor.controlAccentColor;
    CGFloat fillAlpha;
    if (!self.enabled) {
        fillAlpha = 0.06;
    } else if (self.highlighted) {
        fillAlpha = self.robEmphasized ? 0.62 : 0.22;
    } else if (self.robPointerInside) {
        fillAlpha = self.robEmphasized ? 0.96 : 0.18;
    } else {
        fillAlpha = self.robEmphasized ? 0.82 : 0.11;
    }
    self.layer.backgroundColor = [accent colorWithAlphaComponent:fillAlpha].CGColor;
    self.layer.borderWidth = 1;
    self.layer.borderColor = [accent colorWithAlphaComponent:
        self.robEmphasized ? 0.95 : 0.30].CGColor;
    self.layer.cornerRadius = self.robCircular
        ? MIN(NSWidth(self.bounds), NSHeight(self.bounds)) / 2.0
        : 10.0;
    self.layer.shadowColor = accent.CGColor;
    self.layer.shadowOpacity = self.robEmphasized ? 0.20 : 0.06;
    self.layer.shadowRadius = self.robPointerInside ? 7 : 4;
    self.layer.shadowOffset = CGSizeMake(0, -1);
}

@end

static const CGFloat ROBConversationBubbleHorizontalTextInset = 16.0;
static const CGFloat ROBConversationBubbleVerticalTextInset = 8.0;
static const CGFloat ROBConversationBubbleTopMargin = 23.0;
static const CGFloat ROBConversationBubbleBottomMargin = 6.0;

static CGFloat ROBConversationBubbleWidth(CGFloat cellWidth)
{
    return MAX(1, MIN(floor((cellWidth - 28) * 0.78), 430));
}

static NSTextField *ROBConversationWrappingLabel(void)
{
    NSTextField *label = [NSTextField wrappingLabelWithString:@""];
    label.font = [NSFont systemFontOfSize:14];
    label.selectable = YES;
    label.maximumNumberOfLines = 0;
    label.lineBreakMode = NSLineBreakByWordWrapping;
    label.cell.wraps = YES;
    label.cell.scrollable = NO;
    label.drawsBackground = NO;
    return label;
}

@interface ROBConversationBubbleView : NSTableCellView
@property (nonatomic, strong) NSTextField *senderLabel;
@property (nonatomic, strong) NSView *bubbleBackgroundView;
@property (nonatomic, strong) NSTextField *bubbleLabel;
@property (nonatomic, assign) BOOL fromUser;
@end

@implementation ROBConversationBubbleView

- (instancetype)initWithFrame:(NSRect)frameRect
{
    self = [super initWithFrame:frameRect];
    if (self) {
        self.senderLabel = [NSTextField labelWithString:@""];
        self.senderLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
        self.senderLabel.textColor = NSColor.secondaryLabelColor;
        self.bubbleBackgroundView = [[NSView alloc] initWithFrame:NSZeroRect];
        self.bubbleBackgroundView.wantsLayer = YES;
        self.bubbleBackgroundView.layer.cornerRadius = 14;
        self.bubbleBackgroundView.layer.masksToBounds = YES;
        [self.bubbleBackgroundView setAccessibilityElement:NO];
        self.bubbleLabel = ROBConversationWrappingLabel();
        [self addSubview:self.bubbleBackgroundView];
        [self addSubview:self.senderLabel];
        [self.bubbleBackgroundView addSubview:self.bubbleLabel];
    }
    return self;
}

- (void)layout
{
    [super layout];
    CGFloat bubbleWidth = ROBConversationBubbleWidth(NSWidth(self.bounds));
    CGFloat x = self.fromUser ? NSWidth(self.bounds) - bubbleWidth - 14 : 14;
    self.senderLabel.alignment = self.fromUser ? NSTextAlignmentRight : NSTextAlignmentLeft;
    self.senderLabel.frame = NSMakeRect(x + 4, NSHeight(self.bounds) - 21, bubbleWidth - 8, 16);
    self.bubbleBackgroundView.frame = NSMakeRect(x, ROBConversationBubbleBottomMargin, bubbleWidth,
        MAX(0, NSHeight(self.bounds) - ROBConversationBubbleTopMargin - ROBConversationBubbleBottomMargin));
    self.bubbleLabel.frame = NSInsetRect(self.bubbleBackgroundView.bounds,
                                         ROBConversationBubbleHorizontalTextInset,
                                         ROBConversationBubbleVerticalTextInset);
}

@end


@interface ROBCopilotCameraSession : NSObject
@property (nonatomic, copy) NSString *command;
@property (nonatomic, copy) NSDictionary *startingState;
@property (nonatomic, copy) NSArray<NSNumber *> *targets;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *commandedDegrees;
@property (nonatomic, copy) void (^reply)(NSDictionary *);
@property (nonatomic) NSUInteger expectedRevision;
@property (nonatomic) NSInteger expectedPan;
@property (nonatomic) NSTimeInterval deadline;
@property (nonatomic) NSTimeInterval observationAfter;
@property (nonatomic, strong) ROBCopilotRoomAttention *attention;
@property (nonatomic, copy) NSString *viewpoint;
@property (nonatomic) NSUInteger frameStages;
@property (nonatomic) BOOL clipped;
@property (nonatomic) BOOL awaitingFilmingCue;
@end
@implementation ROBCopilotCameraSession
@end

@interface ROBMainViewController () <HumanTrackingDelegate, TrackingDelegate, AutoNetServerDataDelegate, NSTextViewDelegate, NSTableViewDataSource, NSTableViewDelegate, ROBAIDelegate, ROBAutonomyCoordinatorDelegate, ROBFollowPersonCoordinatorDelegate, ROBStageShowCoordinatorDelegate, ROBGeminiRuntimeControlDelegate>

@property (readwrite, retain) ROBSCNViewController *scnViewController;
@property (readwrite, retain) NSWindowController *controllerDiagnosticsWindowController;
@property (readwrite, retain) NSTimer *niteHeartbeatTimer;

@property (readwrite, retain) IBOutlet SCNView *robo_scnView;
@property (readwrite, retain) NSWindowController *controlsWindowController;
@property (readwrite, retain) NSWindowController *torsoControlsWindowController;
@property (readwrite, retain) ROBTorsoControlsViewController *torsoControlsViewController;

@property (readwrite, retain) NSWindowController *cameraWindowController;
@property (readwrite, retain) CameraViewController *cameraViewController;
@property (readwrite, retain) ROBBellyCameraWindowController *bellyCameraWindowController;
@property (readwrite, retain) ROBBaseSerialConsoleWindowController *baseSerialConsoleWindowController;
@property (atomic, readwrite, strong) ROBAlignedDepthFrame *latestAlignedDepthFrame;

@property (readwrite, retain) NSWindowController *tastsWindowController;
@property (readwrite, retain) NSTimer *speechResponseAttentionTimer;

@property (readwrite, retain) AutoNetServer *autoNetServer;
@property (readwrite, retain) ROBAI *robAI;
@property (readwrite, retain) ROBGeminiSettingsViewController *geminiSettingsViewController;
@property (nonatomic, strong) ROBCopilotMotionReview *copilotMotionReview;
@property (nonatomic, copy) void (^copilotVoiceDecision)(NSString *);
@property (nonatomic, copy) void (^copilotReviewReply)(NSDictionary *);
@property (nonatomic, strong) NSUUID *copilotSpokenTurn;
@property (nonatomic, strong) NSUUID *localSleepAnnouncement;
@property (nonatomic, strong) NSUUID *copilotPowerWakeInteraction;
@property (nonatomic) NSTimeInterval copilotPowerWakeUntil;
@property (nonatomic, assign) NSTimeInterval copilotVoiceAttentionUntil;
@property (nonatomic, strong) NSUUID *copilotVoiceInteractionID;
@property (nonatomic, strong) ROBSpokenCurrentInformation *spokenInformation;
@property (nonatomic, strong) NSUUID *copilotReviewToken;
@property (nonatomic, strong) ROBCopilotCameraSession *copilotCameraSession;
@property (nonatomic, copy) NSDictionary *copilotLastAttentionOutcome;
@property (nonatomic, strong) NSUUID *copilotMayStartAttentionAfterReply;
@property (nonatomic, strong) ROBPersonTrackingObservation *copilotCameraPerson;
@property (nonatomic, strong) ROBVisitorGreeting *visitorGreeting;
@property (nonatomic, strong) NSUUID *visitorReplyInteraction;
@property (nonatomic, strong) NSUUID *spokenAnswerInteraction;
@property (nonatomic, strong) NSUUID *recoveredQuestionInteraction;
@property (nonatomic, strong) ROBVisitorGreeting *recoveredQuestionVisit;
@property (nonatomic, assign) NSUInteger visitorReplyMicrophoneGeneration;
@property (nonatomic) BOOL copilotPreviewRunning;
@property (readwrite, retain) ROBInsta360DiagnosticsWindowController *insta360DiagnosticsWindowController;
@property (readwrite, retain) ROBMessagesWorkspaceViewController *messagesWorkspaceViewController;
@property (readwrite, retain) ROBSystemStatusCoordinator *systemStatusCoordinator;
@property (readwrite, retain) ROBStageShowWindowController *stageShowWindowController;
@property (readwrite, retain) ROBStageShowCoordinator *stageShowCoordinator;
@property (readwrite, retain) ROBAutonomyCoordinator *autonomyCoordinator;
@property (nonatomic, readwrite, strong) ROBFollowPersonCoordinator *followPersonCoordinator;
@property (readwrite, assign) NSUInteger saberChoreographyGeneration;
- (void)speakConfiguredAcknowledgementIfNotQueued;
- (void)publishControlAuthorityState;
- (void)ensureMainCameraRuntime;
- (void)synchronizeDevelopmentCameraDiagnostics;
- (void)mainCameraDiagnosticsWindowWillClose:(NSNotification *)notification;
- (void)executeSaberTransforms:(NSArray<ROBSaberTransform *> *)transforms
                         index:(NSUInteger)index
                    generation:(NSUInteger)generation
                   coordinator:(ROBStageShowCoordinator *)coordinator;

// Gemini proposes high-level actions. Normal actions continue through
// ROBController approval. An accepted play_gesture is executed once by
// Cerebro's deterministic Amber executor; the short-lived local arm-debug
// grant remains a separate no-controller development path. Both accept only
// immutable operator-approved named poses.
@property (readwrite, copy) NSString *robotActionSenderID;
@property (readwrite, copy) NSString *robotActionControllerID;
@property (readwrite, copy) NSString *localShowMotionCallID;
@property (readwrite, retain) NSDate *robotActionControllerLastSeen;
@property (readwrite, assign) BOOL robotActionControllerAcceptsActions;
@property (readwrite, copy) NSArray<NSString *> *robotActionControllerCapabilities;
@property (readwrite, retain) NSMutableDictionary<NSString *, ROBAIRobotToolCall *> *pendingRobotToolCalls;
@property (readwrite, retain) NSMutableDictionary<NSString *, ROBRobotActionMessage *> *pendingRobotActionRequests;
@property (readwrite, retain) NSMutableDictionary<NSString *, ROBRobotActionMessage *> *pendingRobotActionCancellations;
@property (readwrite, retain) NSMutableDictionary<NSString *, NSDate *> *robotActionExecutionDeadlines;
@property (readwrite, retain) NSMutableSet<NSString *> *geminiCancellingRobotToolCallIDs;
@property (readwrite, retain) NSMutableSet<NSString *> *timedOutRobotToolCallIDs;
@property (readwrite, retain) NSTimer *robotActionBridgeTimer;
@property (readwrite, retain) NSTimer *handWaveFocusTimer;
@property (readwrite, copy) NSString *localAmberGestureCallID;
@property (readwrite, copy) NSString *localArmRoutineCallID;
@property (readwrite, copy) NSString *controllerApprovedAmberGestureCallID;
@property (readwrite, retain) ROBRobotActionMessage *controllerApprovedAmberGestureExecutingStatus;
@property (readwrite, copy) NSString *controllerApprovedLiveStartupCallID;
@property (readwrite, retain) ROBRobotActionMessage *controllerApprovedLiveStartupExecutingStatus;

@property (readwrite, retain) SimpleUserTrackerTaskController *simpleUserTrackerTaskController;
@property (readwrite, retain) AudioInputTaskController *audioInputTaskController;
@property (readwrite, retain) JoinWifiTaskController *joinWifiTaskController;

@property (readwrite, retain) IBOutlet NSTextView *simpleUserTrackerTaskTextView;

@property (readwrite, assign) bool followingMode;
@property (readwrite, assign) bool ignoreText;
@property (readwrite, assign) int currentPersonTrackingID;
@property (readwrite, assign) int followingSpeed;

@property (readwrite, assign) float currentPerson_positionX;
@property (readwrite, assign) float currentPerson_positionY;
@property (readwrite, assign) float currentPerson_positionZ;
@property (readwrite, assign) float currentPerson_pan;
@property (readwrite, assign) float currentPerson_tilt;
@property (readwrite, assign) float currentPerson_upperNeckTilt;
@property (readwrite, assign) NSTimeInterval lastPersonTrackingUpdateUptime;
@property (readwrite, assign) NSTimeInterval lastPersonTrackingObservationUptime;
@property (nonatomic) BOOL personHeadTrackingEnabled;
@property (readwrite, assign) BOOL faceIdentityTrackingActive;
@property (readwrite, assign) BOOL faceDetectionTrackingActive;
@property (readwrite, assign) BOOL personTrackingFilterInitialized;
@property (readwrite, assign) double filteredPersonTrackingX;
@property (readwrite, assign) double filteredPersonTrackingY;
@property (readwrite, assign) int32_t personTrackingUpperBaselineTarget;
@property (readwrite, copy) NSString *personTrackingSourceID;
@property (readwrite, assign) NSTimeInterval lastPersonTrackingDiagnosticsUptime;
@property (readwrite, assign) BOOL personTrackingUprightPostureActive;
@property (readwrite, retain) NSValue *lastFaceTrackingBoundingBoxValue;
@property (readwrite, assign) NSTimeInterval lastFaceTrackingObservationUptime;
@property (readwrite, strong) ROBPersonTrackingObservation *lastMainPoseTrackingObservation;
@property (readwrite, assign) NSTimeInterval lastMainPoseTrackingObservationUptime;
@property (readwrite, assign) NSTimeInterval lastInstaPoseTrackingObservationUptime;
@property (readwrite, assign) NSTimeInterval personTrackingLostSinceUptime;
@property (readwrite, assign) BOOL personTrackingHasAcquiredSubject;
@property (readwrite, assign) NSTimeInterval lastPersonTrackingAttentionReturnUptime;
@property (readwrite, assign) NSTimeInterval latestAlignedDepthReceivedUptime;
@property (readwrite, assign) NSInteger personTrackingDistanceBand;
@property (readwrite, assign) NSTimeInterval personTrackingDistanceBandEnteredUptime;
@property (readwrite, assign) BOOL personTrackingHighPoseActive;
@property (readwrite, assign) NSTimeInterval personTrackingHighPoseEnteredUptime;
@property (readwrite, assign) NSTimeInterval personTrackingHighPoseLastObservationUptime;

@property (readwrite, assign) int actualValue;
@property (readwrite, assign) int targetValue;
@property (readwrite, retain) NSString *inputLanguage;
@property (readwrite, retain) NSString *outputLanguage;

@property (readwrite, assign) int pulse_count;
@property (readwrite, assign) bool NiTE_IS_ON;
@property (readwrite, assign) BOOL runtimeIsShuttingDown;

@property (readwrite, retain) NSTableView *conversationTableView;
@property (nonatomic, strong) NSTextField *conversationSizingLabel;
@property (readwrite, retain) NSMutableArray<ROBConversationMessage *> *conversationMessages;
@property (readwrite, assign) BOOL conversationHasStartedThisSession;
@property (readwrite, assign) NSTimeInterval lastHandWaveObservationUptime;
@property (readwrite, assign) NSTimeInterval handWaveFocusDeadlineUptime;
@property (readwrite, copy) NSString *handWaveFocusSource;
@property (readwrite, assign) double handWaveFocusX;
@property (readwrite, assign) double handWaveFocusY;
@property (readwrite, assign) NSTimeInterval lastSwordTrackingObservationUptime;
@property (readwrite, copy) NSString *lastConversationUserText;
@property (readwrite, retain) NSDate *lastConversationUserDate;
@property (readwrite, retain) IBOutlet NSButton *mainAISendButton;
@property (readwrite, retain) IBOutlet NSButton *resetConversationButton;
@property (readwrite, retain) ROBWorkspaceHeaderButton *workspaceSettingsButton;
- (void)applicationWillTerminate:(NSNotification *)notification;
- (void)maestroDidConnect:(NSNotification *)notification;
- (void)shutdownCerebroRuntime;
- (BOOL)sendRobotActionMessage:(ROBRobotActionMessage *)message;
- (void)handleRobotActionMessage:(ROBRobotActionMessage *)message;
- (void)robotActionBridgeTick:(NSTimer *)timer;
- (void)updatePersonTrackingUprightRestAtUptime:(NSTimeInterval)now;
- (void)updatePersonTrackingAttentionAtUptime:(NSTimeInterval)now;
- (NSString *)robotActionStateString:(ROBRobotActionState)state;
- (BOOL)robotActionMessageIsAddressedToCerebro:(ROBRobotActionMessage *)message;
- (void)cancelPendingGeminiRobotActionsWithReason:(NSString *)reason;
- (BOOL)robotActionControllerIsFreshForRequest:(ROBRobotActionMessage *)request;
- (void)startControllerApprovedAmberGestureForRequest:(ROBRobotActionMessage *)request
                                                 call:(ROBAIRobotToolCall *)call;
- (void)cancelControllerApprovedAmberGestureCallID:(NSString *)callID
                                             reason:(NSString *)reason
                                           timedOut:(BOOL)timedOut;
- (void)finishControllerApprovedAmberGestureCallID:(NSString *)callID
                                             result:(NSDictionary *)result;
- (void)requestArmedHeadlessLiveStartupIfReady;
- (void)startControllerApprovedLiveStartupForRequest:(ROBRobotActionMessage *)request;
- (void)cancelControllerApprovedLiveStartupCallID:(NSString *)callID
                                             reason:(NSString *)reason
                                           timedOut:(BOOL)timedOut;
- (void)finishControllerApprovedLiveStartupCallID:(NSString *)callID
                                             state:(ROBRobotActionState)state
                                            detail:(NSString *)detail;
- (void)stageShowStateDidChange:(NSNotification *)notification;
- (void)headlessLiveStartupStopRequested:(NSNotification *)notification;
- (void)controllerOperatorPriorityStopRequested:(NSNotification *)notification;
- (void)updateGeminiCameraDemand;
- (void)faceIdentityConversationCue:(NSNotification *)notification;
- (void)faceIdentityTrackingDidUpdate:(NSNotification *)notification;
- (void)trackFaceBoundingBox:(CGRect)boundingBox;
- (void)insta360HumanPoseDidUpdate:(NSNotification *)notification;
- (void)handWaveDidDetect:(NSNotification *)notification;
- (void)trainingSwordDidUpdate:(NSNotification *)notification;
- (void)handWaveFocusTick:(NSTimer *)timer;
- (void)stopHandWaveFocus;
- (double)personTrackingDistanceMetersInNormalizedRect:(CGRect)rect;
- (void)updatePersonTrackingPostureForDistance:(double)distance
                                       atUptime:(NSTimeInterval)now;
- (void)geminiVideoSourceSettingsDidChange:(NSNotification *)notification;
- (void)configureConversationTranscript;
- (void)configureMainWorkspace;
- (void)appendConversationText:(NSString *)text fromUser:(BOOL)fromUser;
- (void)loadConversationLog;
- (void)saveConversationLog;
- (void)pruneConversationLog;
- (NSURL *)conversationLogURL;
- (IBAction)sendROBChatText:(id)sender;
- (IBAction)showSettings:(id)sender;
- (void)workspaceDependencyStatusDidChange:(NSNotification *)notification;
- (void)updateWorkspaceSettingsButton;
@end

@implementation ROBMainViewController

- (void)configureConversationTranscript
{
    self.conversationMessages = [NSMutableArray array];
    NSScrollView *scrollView = self.speechTranscriptTextView.enclosingScrollView;
    if (scrollView == nil) { return; }

    NSTableView *tableView = [[NSTableView alloc] initWithFrame:scrollView.contentView.bounds];
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"Conversation"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    column.width = scrollView.contentSize.width;
    [tableView addTableColumn:column];
    tableView.headerView = nil;
    tableView.backgroundColor = NSColor.clearColor;
    tableView.gridStyleMask = NSTableViewGridNone;
    tableView.intercellSpacing = NSMakeSize(0, 4);
    tableView.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    tableView.usesAlternatingRowBackgroundColors = NO;
    tableView.dataSource = self;
    tableView.delegate = self;
    tableView.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    tableView.autoresizingMask = NSViewWidthSizable;
    scrollView.documentView = tableView;
    scrollView.drawsBackground = NO;
    scrollView.hasVerticalScroller = YES;
    self.conversationTableView = tableView;

    self.speechTextView.font = [NSFont systemFontOfSize:15];
    self.speechTextView.textColor = NSColor.labelColor;
    self.speechTextView.backgroundColor = NSColor.textBackgroundColor;
    self.speechTextView.insertionPointColor = NSColor.controlAccentColor;
    // Give typed chat text a little breathing room below the top edge. The
    // previous inset made the first baseline look unnaturally high.
    self.speechTextView.textContainerInset = NSMakeSize(9, 11);
    self.speechTextView.automaticQuoteSubstitutionEnabled = NO;
    self.speechTextView.automaticDashSubstitutionEnabled = NO;

    [self loadConversationLog];
}

- (NSView *)workspaceCardView
{
    NSView *card = [[NSView alloc] initWithFrame:NSZeroRect];
    card.wantsLayer = YES;
    card.layer.cornerRadius = 14;
    card.layer.borderWidth = 1;
    card.layer.borderColor = NSColor.separatorColor.CGColor;
    card.layer.backgroundColor = NSColor.controlBackgroundColor.CGColor;
    return card;
}

- (NSButton *)workspaceButtonForAction:(SEL)action fallbackTitle:(NSString *)fallbackTitle
{
    for (NSView *subview in self.view.subviews) {
        if (![subview isKindOfClass:NSButton.class]) { continue; }
        NSButton *button = (NSButton *)subview;
        if (button.action == action ||
            (fallbackTitle.length > 0 && [button.title isEqualToString:fallbackTitle])) {
            return button;
        }
    }
    return nil;
}

- (void)configureMainWorkspace
{
    NSScrollView *conversationScrollView = self.conversationTableView.enclosingScrollView;
    if (conversationScrollView == nil) {
        conversationScrollView = self.speechTranscriptTextView.enclosingScrollView;
    }
    if (conversationScrollView == nil) {
        NSLog(@"Unable to install the communication workspace: Main AI transcript is missing");
        return;
    }

    // Recover the composer directly from the storyboard hierarchy when its
    // outlet is unavailable. The transcript table gives us an unambiguous
    // scroll view to exclude.
    if (self.speechTextView == nil) {
        for (NSView *subview in self.view.subviews) {
            if (![subview isKindOfClass:NSScrollView.class] || subview == conversationScrollView) {
                continue;
            }
            NSView *documentView = ((NSScrollView *)subview).documentView;
            if ([documentView isKindOfClass:NSTextView.class]) {
                self.speechTextView = (NSTextView *)documentView;
                break;
            }
        }
    }
    NSScrollView *composerScrollView = self.speechTextView.enclosingScrollView;
    if (composerScrollView == nil) {
        composerScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        composerScrollView.hasVerticalScroller = YES;
        self.speechTextView = [[NSTextView alloc] initWithFrame:NSZeroRect];
        self.speechTextView.verticallyResizable = YES;
        self.speechTextView.horizontallyResizable = NO;
        self.speechTextView.autoresizingMask = NSViewWidthSizable;
        self.speechTextView.textContainer.widthTracksTextView = YES;
        self.speechTextView.delegate = self;
        composerScrollView.documentView = self.speechTextView;
    }

    // These two controls originated in the storyboard, but private extension
    // outlets are not guaranteed to reconnect when an older compiled nib is
    // restored by Xcode. Recover the existing controls by action and create a
    // replacement as a final fallback. A missing button must never prevent the
    // entire Main AI + Text Messages workspace from being installed.
    if (self.mainAISendButton == nil) {
        self.mainAISendButton = [self workspaceButtonForAction:@selector(sendROBChatText:)
                                                 fallbackTitle:@"Send"];
    }
    if (self.mainAISendButton == nil) {
        self.mainAISendButton = [NSButton buttonWithTitle:@"Send"
                                                   target:self
                                                   action:@selector(sendROBChatText:)];
    }
    if (self.resetConversationButton == nil) {
        self.resetConversationButton = [self workspaceButtonForAction:@selector(resetTranscript:)
                                                         fallbackTitle:@"Reset Transcript"];
    }
    if (self.resetConversationButton == nil) {
        self.resetConversationButton = [NSButton buttonWithTitle:@"Clear"
                                                          target:self
                                                          action:@selector(resetTranscript:)];
    }

    [conversationScrollView removeFromSuperview];
    [composerScrollView removeFromSuperview];
    [self.mainAISendButton removeFromSuperview];
    [self.resetConversationButton removeFromSuperview];

    self.view.wantsLayer = YES;
    self.view.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;

    NSVisualEffectView *background = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    background.material = NSVisualEffectMaterialUnderWindowBackground;
    background.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    background.state = NSVisualEffectStateActive;
    background.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:background positioned:NSWindowBelow relativeTo:nil];

    ROBWorkspaceHeaderButton *servicesButton = [[ROBWorkspaceHeaderButton alloc]
        initWithTitle:@""
             symbolName:@"brain.head.profile"
         fallbackSymbol:@"cpu"
            accentColor:NSColor.systemBlueColor
             emphasized:YES
                 target:self
                 action:@selector(showSystemStatus:)];
    servicesButton.robCircular = YES;
    servicesButton.toolTip = @"System Services — inspect AI, cameras, perception, media, and controllers";
    [servicesButton setAccessibilityLabel:@"System Services"];
    [servicesButton setAccessibilityIdentifier:@"ROB.MainWorkspace.SystemServices"];
    [servicesButton.widthAnchor constraintEqualToConstant:46].active = YES;
    [servicesButton.heightAnchor constraintEqualToConstant:46].active = YES;

    NSTextField *titleLabel = [NSTextField labelWithString:@"Cerebro"];
    titleLabel.font = [NSFont systemFontOfSize:24 weight:NSFontWeightSemibold];
    NSTextField *subtitleLabel = [NSTextField
        labelWithString:@"Robot communication center"];
    subtitleLabel.font = [NSFont systemFontOfSize:12];
    subtitleLabel.textColor = NSColor.secondaryLabelColor;
    NSStackView *titleStack = [NSStackView stackViewWithViews:@[titleLabel, subtitleLabel]];
    titleStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    titleStack.alignment = NSLayoutAttributeLeading;
    titleStack.spacing = 1;

    ROBWorkspaceHeaderButton *showModeButton = [[ROBWorkspaceHeaderButton alloc]
        initWithTitle:@"Show Mode"
             symbolName:@"theatermasks.fill"
         fallbackSymbol:@"play.rectangle.fill"
            accentColor:NSColor.systemPurpleColor
             emphasized:YES
                 target:self
                 action:@selector(showStageShow:)];
    showModeButton.toolTip = @"Open Show Mode to validate, rehearse, and run a stage show";
    [showModeButton setAccessibilityIdentifier:@"ROB.MainWorkspace.ShowMode"];

    ROBWorkspaceHeaderButton *insta360Button = [[ROBWorkspaceHeaderButton alloc]
        initWithTitle:@"360° Live View"
             symbolName:@"pano.fill"
         fallbackSymbol:@"viewfinder"
            accentColor:NSColor.systemTealColor
             emphasized:NO
                 target:self
                 action:@selector(showInsta360Diagnostics:)];
    insta360Button.toolTip = @"Open the live stitched panorama, orientation guide, and 360° diagnostics";
    [insta360Button setAccessibilityIdentifier:@"ROB.MainWorkspace.Insta360"];

    ROBWorkspaceHeaderButton *cameraCaptureButton = [[ROBWorkspaceHeaderButton alloc]
        initWithTitle:@"Camera Capture"
             symbolName:@"camera.viewfinder"
         fallbackSymbol:@"camera.fill"
            accentColor:NSColor.systemBlueColor
             emphasized:NO
                 target:self
                 action:@selector(showCameraCapture:)];
    cameraCaptureButton.toolTip = @"Open the main RGB-D camera, hologram capture, recording, and camera controls";
    [cameraCaptureButton setAccessibilityIdentifier:@"ROB.MainWorkspace.CameraCapture"];

    self.workspaceSettingsButton = [[ROBWorkspaceHeaderButton alloc]
        initWithTitle:@"Settings"
             symbolName:@"gearshape.fill"
         fallbackSymbol:@"gearshape"
            accentColor:NSColor.systemGrayColor
             emphasized:NO
                 target:self
                 action:@selector(showSettings:)];
    [self.workspaceSettingsButton setAccessibilityIdentifier:@"ROB.MainWorkspace.Settings"];
    [self updateWorkspaceSettingsButton];

    NSView *headerSpacer = [[NSView alloc] initWithFrame:NSZeroRect];
    NSStackView *header = [NSStackView stackViewWithViews:@[
        servicesButton, titleStack, headerSpacer, showModeButton,
        cameraCaptureButton, insta360Button, self.workspaceSettingsButton
    ]];
    header.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    header.alignment = NSLayoutAttributeCenterY;
    header.spacing = 10;
    [headerSpacer setContentHuggingPriority:NSLayoutPriorityDefaultLow
                             forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self.workspaceSettingsButton setContentHuggingPriority:NSLayoutPriorityRequired
                                             forOrientation:NSLayoutConstraintOrientationHorizontal];
    [showModeButton setContentHuggingPriority:NSLayoutPriorityRequired
                               forOrientation:NSLayoutConstraintOrientationHorizontal];
    [insta360Button setContentHuggingPriority:NSLayoutPriorityRequired
                               forOrientation:NSLayoutConstraintOrientationHorizontal];
    [cameraCaptureButton setContentHuggingPriority:NSLayoutPriorityRequired
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    [NSLayoutConstraint activateConstraints:@[
        [showModeButton.heightAnchor constraintEqualToConstant:36],
        [showModeButton.widthAnchor constraintGreaterThanOrEqualToConstant:126],
        [cameraCaptureButton.heightAnchor constraintEqualToConstant:36],
        [cameraCaptureButton.widthAnchor constraintGreaterThanOrEqualToConstant:138],
        [insta360Button.heightAnchor constraintEqualToConstant:36],
        [insta360Button.widthAnchor constraintGreaterThanOrEqualToConstant:138],
        [self.workspaceSettingsButton.heightAnchor constraintEqualToConstant:36],
        [self.workspaceSettingsButton.widthAnchor constraintGreaterThanOrEqualToConstant:104]
    ]];

    self.messagesWorkspaceViewController = [[ROBMessagesWorkspaceViewController alloc] init];
    [self addChildViewController:self.messagesWorkspaceViewController];
    NSView *messagesView = self.messagesWorkspaceViewController.view;
    messagesView.translatesAutoresizingMaskIntoConstraints = NO;

    NSView *aiCard = [self workspaceCardView];
    aiCard.translatesAutoresizingMaskIntoConstraints = NO;
    [aiCard setAccessibilityIdentifier:@"ROB.MainWorkspace.MainAI"];
    NSTextField *aiTitle = [NSTextField labelWithString:@"Main AI"];
    aiTitle.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
    NSTextField *aiSubtitle = [NSTextField
        labelWithString:@"Talk directly with ROB’s primary intelligence"];
    aiSubtitle.font = [NSFont systemFontOfSize:11];
    aiSubtitle.textColor = NSColor.secondaryLabelColor;
    NSStackView *aiTitleStack = [NSStackView stackViewWithViews:@[aiTitle, aiSubtitle]];
    aiTitleStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    aiTitleStack.alignment = NSLayoutAttributeLeading;
    aiTitleStack.spacing = 1;

    self.resetConversationButton.title = @"Clear";
    self.resetConversationButton.image = [NSImage imageWithSystemSymbolName:@"trash"
                                                   accessibilityDescription:@"Clear Main AI conversation"];
    self.resetConversationButton.imagePosition = NSImageLeading;
    self.resetConversationButton.bezelStyle = NSBezelStyleTexturedRounded;
    self.resetConversationButton.toolTip = @"Clear the local Main AI conversation history";
    NSView *aiHeaderSpacer = [[NSView alloc] initWithFrame:NSZeroRect];
    NSStackView *aiHeader = [NSStackView stackViewWithViews:@[
        aiTitleStack, aiHeaderSpacer, self.resetConversationButton
    ]];
    aiHeader.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    aiHeader.alignment = NSLayoutAttributeCenterY;
    aiHeader.spacing = 8;

    conversationScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    conversationScrollView.borderType = NSNoBorder;
    conversationScrollView.wantsLayer = YES;
    conversationScrollView.layer.cornerRadius = 10;
    conversationScrollView.layer.masksToBounds = YES;
    conversationScrollView.layer.backgroundColor =
        [NSColor.textBackgroundColor colorWithAlphaComponent:0.72].CGColor;

    composerScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    composerScrollView.borderType = NSNoBorder;
    composerScrollView.drawsBackground = NO;
    composerScrollView.wantsLayer = YES;
    composerScrollView.layer.cornerRadius = 10;
    composerScrollView.layer.borderWidth = 1;
    composerScrollView.layer.borderColor = NSColor.separatorColor.CGColor;
    self.speechTextView.backgroundColor = NSColor.clearColor;

    self.mainAISendButton.title = @"Send to ROB";
    self.mainAISendButton.bezelStyle = NSBezelStyleRounded;
    self.mainAISendButton.keyEquivalent = @"\r";
    self.mainAISendButton.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    self.mainAISendButton.toolTip = @"Send an operator message to Astra Copilot (Command-Return)";
    [self.mainAISendButton setAccessibilityIdentifier:@"ROB.MainWorkspace.SendAI"];

    NSStackView *composerRow = [NSStackView stackViewWithViews:@[
        composerScrollView, self.mainAISendButton
    ]];
    composerRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    composerRow.alignment = NSLayoutAttributeCenterY;
    composerRow.spacing = 10;
    NSTextField *composerHint = [NSTextField
        labelWithString:@"Command-Return sends • Return adds a new line"];
    composerHint.font = [NSFont systemFontOfSize:10];
    composerHint.textColor = NSColor.tertiaryLabelColor;

    for (NSView *subview in @[aiHeader, conversationScrollView, composerRow, composerHint]) {
        subview.translatesAutoresizingMaskIntoConstraints = NO;
        [aiCard addSubview:subview];
    }
    [NSLayoutConstraint activateConstraints:@[
        [aiHeader.topAnchor constraintEqualToAnchor:aiCard.topAnchor constant:14],
        [aiHeader.leadingAnchor constraintEqualToAnchor:aiCard.leadingAnchor constant:16],
        [aiHeader.trailingAnchor constraintEqualToAnchor:aiCard.trailingAnchor constant:-16],
        [conversationScrollView.topAnchor constraintEqualToAnchor:aiHeader.bottomAnchor constant:12],
        [conversationScrollView.leadingAnchor constraintEqualToAnchor:aiCard.leadingAnchor constant:12],
        [conversationScrollView.trailingAnchor constraintEqualToAnchor:aiCard.trailingAnchor constant:-12],
        [composerRow.topAnchor constraintEqualToAnchor:conversationScrollView.bottomAnchor constant:10],
        [composerRow.leadingAnchor constraintEqualToAnchor:aiCard.leadingAnchor constant:12],
        [composerRow.trailingAnchor constraintEqualToAnchor:aiCard.trailingAnchor constant:-12],
        [composerScrollView.heightAnchor constraintEqualToConstant:76],
        [self.mainAISendButton.widthAnchor constraintEqualToConstant:108],
        [composerHint.topAnchor constraintEqualToAnchor:composerRow.bottomAnchor constant:5],
        [composerHint.leadingAnchor constraintEqualToAnchor:composerRow.leadingAnchor constant:4],
        [composerHint.trailingAnchor constraintLessThanOrEqualToAnchor:aiCard.trailingAnchor constant:-12],
        [composerHint.bottomAnchor constraintEqualToAnchor:aiCard.bottomAnchor constant:-11]
    ]];

    // Keep both communication channels on screen and let the operator decide
    // how much room each transcript needs. Main AI leads; text conversations
    // stay visible and replyable instead of hiding behind a history button.
    NSSplitView *workspace = [[NSSplitView alloc] initWithFrame:NSZeroRect];
    workspace.vertical = YES;
    workspace.dividerStyle = NSSplitViewDividerStyleThin;
    workspace.autosaveName = @"ROBMainCommunicationWorkspaceSplit";
    [workspace addArrangedSubview:aiCard];
    [workspace addArrangedSubview:messagesView];
    [workspace setHoldingPriority:NSLayoutPriorityDefaultHigh forSubviewAtIndex:0];
    workspace.translatesAutoresizingMaskIntoConstraints = NO;
    [messagesView.heightAnchor constraintEqualToAnchor:workspace.heightAnchor].active = YES;
    [aiCard.heightAnchor constraintEqualToAnchor:workspace.heightAnchor].active = YES;
    [messagesView.widthAnchor constraintGreaterThanOrEqualToConstant:430].active = YES;
    [aiCard.widthAnchor constraintGreaterThanOrEqualToConstant:500].active = YES;
    NSLayoutConstraint *preferredAIWidth =
        [aiCard.widthAnchor constraintEqualToAnchor:messagesView.widthAnchor multiplier:1.2];
    preferredAIWidth.priority = NSLayoutPriorityDefaultLow;
    preferredAIWidth.active = YES;

    header.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:header];
    [self.view addSubview:workspace];
    [NSLayoutConstraint activateConstraints:@[
        [background.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [background.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [background.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [background.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [header.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:18],
        [header.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [header.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-24],
        [header.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        [workspace.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:14],
        [workspace.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [workspace.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-24],
        [workspace.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-20]
    ]];
}

- (void)workspaceDependencyStatusDidChange:(NSNotification *)notification
{
    [self updateWorkspaceSettingsButton];
}

- (void)updateWorkspaceSettingsButton
{
    if (self.workspaceSettingsButton == nil) { return; }

    BOOL pythonNeedsAttention = [ROBPythonRuntime sharedRuntime].effectivePythonPath.length == 0;
    ROBSystemDependencyManager *dependencyManager = [ROBSystemDependencyManager sharedManager];
    BOOL systemDependencyNeedsAttention = dependencyManager.sshpassPath.length == 0;
    BOOL unresolvedSystemDependency =
        systemDependencyNeedsAttention && !dependencyManager.isInstallingSSHpass;
    BOOL needsAttention = pythonNeedsAttention || unresolvedSystemDependency;

    self.workspaceSettingsButton.title = needsAttention ? @"Settings  ⚠" : @"Settings";
    if (dependencyManager.isInstallingSSHpass && pythonNeedsAttention) {
        NSString *packageManager = ROBSystemPackageManagerDisplayName(
            dependencyManager.installingPackageManager);
        self.workspaceSettingsButton.toolTip = [NSString stringWithFormat:
            @"Python needs attention; installing sshpass with %@…", packageManager];
    } else if (dependencyManager.isInstallingSSHpass) {
        NSString *packageManager = ROBSystemPackageManagerDisplayName(
            dependencyManager.installingPackageManager);
        self.workspaceSettingsButton.toolTip = [NSString stringWithFormat:
            @"Installing sshpass with %@…", packageManager];
    } else if (pythonNeedsAttention && systemDependencyNeedsAttention) {
        self.workspaceSettingsButton.toolTip = @"Python and sshpass dependencies need attention";
    } else if (pythonNeedsAttention) {
        self.workspaceSettingsButton.toolTip = @"The Python environment needs attention";
    } else if (systemDependencyNeedsAttention) {
        self.workspaceSettingsButton.toolTip = @"sshpass is unavailable; open Settings for installation status";
    } else {
        self.workspaceSettingsButton.toolTip =
            @"Configure AI providers, Messages, cameras, and robot services";
    }
    [self.workspaceSettingsButton refreshContentAppearance];
    [self.workspaceSettingsButton setAccessibilityValue:
        needsAttention ? @"Attention required" : @"Ready"];
}

- (NSURL *)conversationLogURL
{
    NSURL *applicationSupportURL = [[NSFileManager defaultManager]
        URLForDirectory:NSApplicationSupportDirectory
               inDomain:NSUserDomainMask
      appropriateForURL:nil
                 create:YES
                  error:nil];
    if (applicationSupportURL == nil) { return nil; }

    NSURL *cerebroDirectory = [applicationSupportURL URLByAppendingPathComponent:@"Cerebro" isDirectory:YES];
    NSError *directoryError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtURL:cerebroDirectory
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:&directoryError]) {
        NSLog(@"Unable to create conversation log directory: %@", directoryError.localizedDescription);
        return nil;
    }
    return [cerebroDirectory URLByAppendingPathComponent:@"ConversationLog.json"];
}

- (void)pruneConversationLog
{
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-ROBConversationLogRetentionInterval];
    NSIndexSet *expiredIndexes = [self.conversationMessages indexesOfObjectsPassingTest:
        ^BOOL(ROBConversationMessage *message, NSUInteger index, BOOL *stop) {
            return message.date == nil || [message.date compare:cutoff] == NSOrderedAscending;
        }];
    if (expiredIndexes.count > 0) {
        [self.conversationMessages removeObjectsAtIndexes:expiredIndexes];
    }
    if (self.conversationMessages.count > ROBConversationLogMaximumMessages) {
        NSUInteger overflow = self.conversationMessages.count - ROBConversationLogMaximumMessages;
        [self.conversationMessages removeObjectsInRange:NSMakeRange(0, overflow)];
    }
}

- (void)loadConversationLog
{
    NSURL *logURL = [self conversationLogURL];
    NSData *data = logURL != nil ? [NSData dataWithContentsOfURL:logURL] : nil;
    if (data.length == 0) { return; }

    NSError *jsonError = nil;
    id jsonObject = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
    NSDictionary *document = [jsonObject isKindOfClass:[NSDictionary class]] ? jsonObject : nil;
    NSArray *storedMessages = [document[@"messages"] isKindOfClass:[NSArray class]] ? document[@"messages"] : nil;
    if (storedMessages == nil) {
        NSLog(@"Unable to read conversation log: %@", jsonError.localizedDescription ?: @"invalid format");
        return;
    }

    for (NSDictionary *storedMessage in storedMessages) {
        if (![storedMessage isKindOfClass:[NSDictionary class]]) { continue; }
        NSString *text = [storedMessage[@"text"] isKindOfClass:[NSString class]] ? storedMessage[@"text"] : nil;
        NSNumber *timestamp = [storedMessage[@"timestamp"] isKindOfClass:[NSNumber class]] ? storedMessage[@"timestamp"] : nil;
        NSNumber *fromUser = [storedMessage[@"from_user"] isKindOfClass:[NSNumber class]] ? storedMessage[@"from_user"] : nil;
        if (text.length == 0 || timestamp == nil || fromUser == nil) { continue; }

        ROBConversationMessage *message = [ROBConversationMessage new];
        message.text = text;
        message.fromUser = fromUser.boolValue;
        message.date = [NSDate dateWithTimeIntervalSince1970:timestamp.doubleValue];
        [self.conversationMessages addObject:message];
    }
    [self pruneConversationLog];
    [self.conversationTableView reloadData];
    if (self.conversationMessages.count > 0) {
        [self.conversationTableView scrollRowToVisible:self.conversationMessages.count - 1];
    }
    [self saveConversationLog];
}

- (void)saveConversationLog
{
    [self pruneConversationLog];
    NSMutableArray<NSDictionary *> *storedMessages = [NSMutableArray arrayWithCapacity:self.conversationMessages.count];
    for (ROBConversationMessage *message in self.conversationMessages) {
        if (message.text.length == 0 || message.date == nil) { continue; }
        [storedMessages addObject:@{
            @"text": message.text,
            @"from_user": @(message.fromUser),
            @"timestamp": @([message.date timeIntervalSince1970])
        }];
    }

    NSDictionary *document = @{ @"version": @1, @"messages": storedMessages };
    NSError *jsonError = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:document options:0 error:&jsonError];
    NSURL *logURL = [self conversationLogURL];
    if (data == nil || logURL == nil || ![data writeToURL:logURL options:NSDataWritingAtomic error:&jsonError]) {
        NSLog(@"Unable to save conversation log: %@", jsonError.localizedDescription ?: @"unknown error");
    }
}

- (void)appendConversationText:(NSString *)text fromUser:(BOOL)fromUser
{
    void (^appendBlock)(void) = ^{
        NSString *cleanText = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (cleanText.length == 0) { return; }

        NSDate *now = [NSDate date];
        if (fromUser && self.lastConversationUserDate != nil &&
            [now timeIntervalSinceDate:self.lastConversationUserDate] < 4.0 &&
            [cleanText caseInsensitiveCompare:self.lastConversationUserText] == NSOrderedSame) {
            return;
        }

        ROBConversationMessage *message = [ROBConversationMessage new];
        message.text = cleanText;
        message.fromUser = fromUser;
        message.date = now;
        [self.conversationMessages addObject:message];
        self.conversationHasStartedThisSession = YES;
        [self stopHandWaveFocus];
        [self pruneConversationLog];
        if (fromUser) {
            self.lastConversationUserText = cleanText;
            self.lastConversationUserDate = now;
        }
        [self.conversationTableView reloadData];
        NSInteger finalRow = self.conversationMessages.count - 1;
        if (finalRow >= 0) {
            [self.conversationTableView scrollRowToVisible:finalRow];
        }
        [self saveConversationLog];
    };
    if (NSThread.isMainThread) appendBlock();
    else dispatch_async(dispatch_get_main_queue(), appendBlock);
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
    return self.conversationMessages.count;
}

- (CGFloat)tableView:(NSTableView *)tableView heightOfRow:(NSInteger)row
{
    ROBConversationMessage *message = self.conversationMessages[row];
    // AppKit insets the column within the table. The cell's own layout also
    // reserves space for selectable text, which NSString measurement misses.
    CGFloat bubbleWidth = ROBConversationBubbleWidth(tableView.tableColumns.firstObject.width);
    CGFloat textWidth = MAX(1, bubbleWidth - 2 * ROBConversationBubbleHorizontalTextInset);
    if (!self.conversationSizingLabel) self.conversationSizingLabel = ROBConversationWrappingLabel();
    self.conversationSizingLabel.stringValue = message.text;
    CGFloat textHeight = [self.conversationSizingLabel.cell cellSizeForBounds:
        NSMakeRect(0, 0, textWidth, CGFLOAT_MAX)].height;
    return MAX(68, ceil(textHeight) + 2 * ROBConversationBubbleVerticalTextInset
                    + ROBConversationBubbleTopMargin + ROBConversationBubbleBottomMargin);
}

- (NSView *)tableView:(NSTableView *)tableView
    viewForTableColumn:(NSTableColumn *)tableColumn
                   row:(NSInteger)row
{
    ROBConversationBubbleView *view = [tableView makeViewWithIdentifier:@"ConversationBubble" owner:self];
    if (view == nil) {
        view = [[ROBConversationBubbleView alloc] initWithFrame:NSMakeRect(0, 0, tableView.bounds.size.width, 68)];
        view.identifier = @"ConversationBubble";
    }
    ROBConversationMessage *message = self.conversationMessages[row];
    view.fromUser = message.fromUser;
    NSString *senderName = message.fromUser ? @"YOU" : @"ROB AI";
    NSString *timestamp = [NSDateFormatter localizedStringFromDate:message.date
                                                         dateStyle:NSDateFormatterShortStyle
                                                         timeStyle:NSDateFormatterShortStyle];
    view.senderLabel.stringValue = [NSString stringWithFormat:@"%@  •  %@", senderName, timestamp];
    NSColor *textColor = message.fromUser ? NSColor.whiteColor : NSColor.labelColor;
    view.bubbleLabel.stringValue = message.text;
    view.bubbleLabel.textColor = textColor;
    NSColor *bubbleColor = message.fromUser
        ? NSColor.systemBlueColor
        : [NSColor.systemPurpleColor colorWithAlphaComponent:0.24];
    view.bubbleBackgroundView.layer.backgroundColor = bubbleColor.CGColor;
    view.toolTip = [NSDateFormatter localizedStringFromDate:message.date
                                                  dateStyle:NSDateFormatterNoStyle
                                                  timeStyle:NSDateFormatterShortStyle];
    view.needsLayout = YES;
    return view;
}

- (void)tableViewColumnDidResize:(NSNotification *)notification
{
    if (notification.object != self.conversationTableView || self.conversationMessages.count == 0) {
        return;
    }
    NSIndexSet *allRows = [NSIndexSet indexSetWithIndexesInRange:
        NSMakeRange(0, self.conversationMessages.count)];
    [self.conversationTableView noteHeightOfRowsWithIndexesChanged:allRows];
}

- (void) didRespond: (NSString *) responseText {
    [self.speechBox sayIt:responseText];
}

- (void)faceIdentityConversationCue:(NSNotification *)notification
{
    NSString *kind = [notification.userInfo[@"kind"] isKindOfClass:NSString.class]
        ? notification.userInfo[@"kind"] : @"";
    NSString *text = [notification.userInfo[@"text"] isKindOfClass:NSString.class]
        ? notification.userInfo[@"text"] : @"";
    if (text.length == 0) { return; }

    if ([kind isEqualToString:@"speak"]) {
        [self appendConversationText:text fromUser:NO];
        [self didRespond:text];
        return;
    }
    if ([kind isEqualToString:@"prompt"]) {
        NSInteger wordiness = self.torsoControlsViewController.speechWordinessChoice.selectedSegment;
        if (![self.robAI sendText:text speechWordiness:wordiness]) {
            NSLog(@"Face identity conversation cue could not be submitted: %@", text);
        }
    }
}

- (void)faceIdentityTrackingDidUpdate:(NSNotification *)notification
{
    BOOL active = [notification.userInfo[@"active"] boolValue];
    if (!active) {
        // Preserve the controller cadence while the identity tracker hands
        // authority back to legacy human tracking. Resetting the shared clock
        // here let a second detector apply an immediate extra correction.
        self.faceIdentityTrackingActive = NO;
        return;
    }
    NSNumber *confidence = [notification.userInfo[@"confidence"] isKindOfClass:NSNumber.class]
        ? notification.userInfo[@"confidence"] : nil;
    NSValue *boxValue = [notification.userInfo[@"boundingBox"] isKindOfClass:NSValue.class]
        ? notification.userInfo[@"boundingBox"] : nil;
    if (confidence.floatValue < 0.42 || boxValue == nil) { return; }
    self.faceIdentityTrackingActive = YES;
    [self trackFaceBoundingBox:boxValue.rectValue];
}

#pragma mark - ROBAIDelegate

- (void)robAI:(ROBAI *)robAI didReceiveResponseText:(NSString *)text
{
    // Explicit operator replies and background on-device conversation share the transcript.
    NSLog(@"ROB AI response: %@", text);
    [self appendConversationText:text fromUser:NO];
    if (self.audioInputTaskController.textView != nil) {
        self.audioInputTaskController.textView.string =
            [self.audioInputTaskController.textView.string
                stringByAppendingString:[NSString stringWithFormat:@"\nROB: %@\n", text]];
    }
    [self didRespond:text];
}

- (void)robAI:(ROBAI *)robAI
        didReceiveResponseText:(NSString *)text
                    contextID:(NSString *)contextID
{
    if ([contextID hasPrefix:@"stage:"]) {
        // A late stage response is deliberately swallowed after its authored
        // fallback has started; it must not interrupt a later show cue.
        (void)[self.stageShowCoordinator acceptGeminiResponse:text requestID:contextID];
        return;
    }
    [self appendConversationText:text fromUser:NO];
    [self didRespond:text];
}

- (void)robAI:(ROBAI *)robAI didReceiveInputTranscription:(NSString *)text
{
    // This is server-originated confirmation of what Gemini understood, not
    // the separate on-device Apple speech-recognition transcript.
    if (!robAI.isMicrophoneConversationActive) {
        NSLog(@"Gemini Robotics transcript ignored outside ROB wake window: %@", text);
        return;
    }
    NSLog(@"Gemini Robotics heard: %@", text);
    [self resetSpeechResponseAttentionTimer];
    [self appendConversationText:text fromUser:YES];
    if ([[ROBFaceRecognitionService shared] noteConversationTranscript:text]) {
        return;
    }
    [self speakConfiguredAcknowledgementIfNotQueued];
}

- (void)robAI:(ROBAI *)robAI didReceivePersonalityText:(NSString *)text
     provider:(NSString *)provider utteranceID:(NSString *)utteranceID
{
    if (robAI != self.robAI || self.stageShowCoordinator.isRunning) {
        [robAI finishPersonalitySpeechWithUtteranceID:utteranceID finished:NO];
        return;
    }
    NSString *label = [provider isEqualToString:@"openai"] ? @"OpenAI" : @"Gemini";
    NSLog(@"ROB %@ response: %@", label, text);
    [self appendConversationText:[NSString stringWithFormat:@"%@: %@", label, text] fromUser:NO];
    if (self.audioInputTaskController.textView != nil) {
        self.audioInputTaskController.textView.string =
            [self.audioInputTaskController.textView.string
                stringByAppendingString:[NSString stringWithFormat:@"\nROB (%@): %@\n", label, text]];
    }
    __weak ROBAI *weakAI = robAI;
    [self.speechBox sayPersonalityText:text provider:provider completion:^(BOOL finished) {
        [weakAI finishPersonalitySpeechWithUtteranceID:utteranceID finished:finished];
    }];
}

- (void)speakConfiguredAcknowledgementIfNotQueued
{
    if (self.speechBox.isSpeaking) {
        return;
    }
    [self.speechBox sayItIfNotQueued:ROBResolvedSpeechAcknowledgementPhrase()];
}

- (void)robAI:(ROBAI *)robAI didFailRequestWithDetail:(NSString *)detail
{
    NSLog(@"Gemini Robotics request failed: %@", detail);
    if ([detail containsString:@"turned off"]) {
        return;
    }
    [self.speechBox sayItIfNotQueued:@"I'm still here, but that online request did not finish. Please say ROB and try again."];
}

- (void)robAI:(ROBAI *)robAI
        didFailRequestWithDetail:(NSString *)detail
                       contextID:(NSString *)contextID
{
    NSLog(@"Gemini Robotics request failed for %@: %@", contextID, detail);
    if ([contextID hasPrefix:@"stage:"]) {
        (void)[self.stageShowCoordinator failGeminiTurn:detail requestID:contextID];
        return;
    }
    if ([detail containsString:@"turned off"]) {
        return;
    }
    [self.speechBox sayItIfNotQueued:@"I'm still here, but that online request did not finish. Please say ROB and try again."];
}

- (void)robAI:(ROBAI *)robAI didChangeConnectionState:(NSString *)state detail:(NSString *)detail
{
    if (detail.length > 0) {
        NSLog(@"Gemini Robotics state: %@ (%@)", state, detail);
    } else {
        NSLog(@"Gemini Robotics state: %@", state);
    }
    [self updateGeminiCameraDemand];
}

- (void)robAIRuntimePolicyDidApply:(ROBAI *)robAI
{
    [self updateGeminiCameraDemand];
}

#pragma mark - Gemini Runtime Controls

- (void)reloadRealtimeConfiguration
{
    [self.robAI cancelDualDialogue];
    [self.speechBox stopIt:nil];
    if (self.stageShowCoordinator.isRunning) {
        [self.stageShowCoordinator cancelWithReason:@"Operator changed AI personality"];
    }
    [self cancelPendingGeminiRobotActionsWithReason:@"Operator changed the active AI provider"];
    [self applyPrioritySoftwareStopWithReason:@"Operator changed the active AI provider"];
    (void)[[ROBAmberGestureExecutor shared] cancelCurrentGestureWithReason:@"AI provider handoff"];
    [self.robAI reloadRealtimeConfiguration];
    [self updateGeminiCameraDemand];
}

- (void)setGeminiConnectionEnabled:(BOOL)enabled
{
    if (!enabled) {
        [self cancelPendingGeminiRobotActionsWithReason:
            @"Live AI was turned off; stop or hold safely"];
    }
    [self.robAI setGeminiConnectionEnabled:enabled];
    [self updateGeminiCameraDemand];
}

- (void)setGeminiMicrophoneStreamingEnabled:(BOOL)enabled
{
    [self.robAI setMicrophoneStreamingEnabled:enabled];
}

- (void)setGeminiCameraStreamingEnabled:(BOOL)enabled
{
    [self.robAI setCameraStreamingEnabled:enabled];
    [self updateGeminiCameraDemand];
}

- (void)cancelPendingGeminiRobotActionsWithReason:(NSString *)reason
{
    NSMutableArray<NSString *> *geminiCallIDs = [NSMutableArray array];
    for (NSString *callID in self.pendingRobotActionRequests.allKeys) {
        if (self.pendingRobotToolCalls[callID] != nil) {
            [geminiCallIDs addObject:callID];
        }
    }
    NSArray<NSString *> *callIDs = [geminiCallIDs copy];
    if (self.localArmRoutineCallID != nil) {
        [[ROBArmRoutineCoordinator shared] cancelWithReason:reason];
    }
    if (self.localShowMotionCallID != nil) { [[ROBShowMotionCoordinator shared] stop]; }
    BOOL hasLocalAmberGesture = self.localAmberGestureCallID.length > 0;
    if (callIDs.count == 0 && !hasLocalAmberGesture) {
        return;
    }

    // Apply the deterministic local stop before any best-effort network
    // cancellation so turning Gemini off cannot leave motion waiting on I/O.
    [self applyPrioritySoftwareStopWithReason:reason];
    if (hasLocalAmberGesture) {
        (void)[[ROBAmberGestureExecutor shared] cancelCurrentGestureWithReason:reason];
    }

    for (NSString *callID in callIDs) {
        ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
        if (request == nil) {
            continue;
        }
        ROBRobotActionMessage *cancellation = self.pendingRobotActionCancellations[callID];
        if (cancellation == nil) {
            cancellation = [ROBRobotActionMessage actionCancelWithCallID:callID
                                                                   reason:reason
                                                                 senderID:self.robotActionSenderID
                                                              recipientID:request.recipientID];
            self.pendingRobotActionCancellations[callID] = cancellation;
        }
        [self.geminiCancellingRobotToolCallIDs addObject:callID];
        [self sendRobotActionMessage:cancellation];
        if ([self.controllerApprovedAmberGestureCallID isEqualToString:callID]) {
            [self cancelControllerApprovedAmberGestureCallID:callID
                                                       reason:reason
                                                     timedOut:NO];
        }
    }
}

- (void)updateGeminiCameraDemand
{
    BOOL geminiLiveIsReady = self.robAI.isGeminiConnectionEnabled &&
        self.robAI.isLiveSessionReady;
    BOOL mainCameraIsActive = geminiLiveIsReady &&
        self.robAI.streamsMainCameraVideo;
    BOOL insta360IsActive = geminiLiveIsReady &&
        self.robAI.streamsInsta360Video;
    [self.cameraViewController setGeminiVideoDemandActive:mainCameraIsActive];
    [[ROBInsta360CameraService shared]
        setGeminiVideoDemandActive:insta360IsActive];
}

- (void)geminiVideoSourceSettingsDidChange:(NSNotification *)notification
{
    [self.robAI synchronizeVideoSourceSettings];
    [self updateGeminiCameraDemand];
}

- (void)robAIWasInterrupted:(ROBAI *)robAI
{
    [self.speechBox stopIt:nil];
}

- (NSArray<NSString *> *)copilotCameraCommands
{
    return @[@"status", @"orient", @"frame", @"attention"];
}

- (NSString *)copilotCameraOwnerBlock
{
    if (ROBCameraPower.isStandby)
        return @"Camera capture is in standby. Use the local microphone to turn cameras on.";
    if (![[ROBBubbleRuntime shared] accessoryOutputsParkedForCamera])
        return @"Camera head paused. The accessory startup must finish with both relay outputs commanded off.";
    if (![self.serialBox.masterControllerID isEqual:@"Brain"] || self.runtimeIsShuttingDown ||
        self.followPersonCoordinator.active || self.autonomyCoordinator.active || self.stageShowCoordinator.isRunning ||
        self.localArmRoutineCallID || self.pendingRobotActionRequests.count || self.handWaveFocusTimer ||
        [ROBLocalAgentBridge shared].cameraHoldActive || [ROBTorsoControlCenter shared].isLocalLeverHeld ||
        [ROBTorsoControlCenter shared].isArmed || [ROBTorsoControlCenter shared].hasReviewedTurn || [ROBArmRoutineCoordinator shared].ownsPhysicalMotion ||
        [ROBControllerArmApproval shared].isPending || [ROBRecycleMissionCoordinator shared].active ||
        [ROBAnimationPlayback shared].isRunning || [ROBShowMotionCoordinator shared].isRunning ||
        [ROBLeftArmTrial shared].isRunning || [ROBLeftArmTrial shared].isPreparingPreviewedCanObservation ||
        [ROBNeckQRCalibration shared].isRunning || [ROBAmberGestureExecutor shared].isExecuting ||
        [ROBGripperStartupCalibration shared].isRunning || [ROBAmberStackMaintenanceController shared].isRunning)
        return @"Another native controller or routine owns the robot. The camera head is unavailable.";
    return nil;
}

- (void)updateCopilotCameraPerson:(ROBPersonTrackingObservation *)person
{
    NSAssert(NSThread.isMainThread, @"Camera attention uses main-queue observations");
    self.copilotCameraPerson = [person.source isEqual:@"main-camera-pose"] && person.hasHeadLandmarks &&
        person.confidence >= 0.45 && isfinite(person.headX) && person.headX >= 0 && person.headX <= 1 ? person : nil;
    if (!self.copilotCameraPerson && [self.copilotCameraSession.command isEqual:@"track_person"]) {
        [self finishCopilotCamera:@"blocked" detail:@"Tracking ended because one visible head could no longer be isolated."];
    }
}

- (BOOL)hasFreshCopilotCameraPerson
{
    NSTimeInterval age = NSProcessInfo.processInfo.systemUptime - self.copilotCameraPerson.capturedAtUptime;
    return self.copilotCameraPerson && age >= 0 && age <= 0.75;
}

// The standalone voice path may request native, calibrated camera framing. It
// never borrows the uncalibrated exceptions used by specific controller routines.
- (NSString *)copilotFramingBlock:(NSDictionary *)state viewpoint:(NSString *)viewpoint
{
    if (![state[@"calibration_confirmed"] boolValue])
        return @"Standalone lower/upper neck framing requires confirmed neck calibration. Arbitrary lower and upper tilt angles are uncalibrated.";
    NSArray<NSNumber *> *limits = state[@"framing_limits"];
    NSInteger target = [viewpoint isEqual:@"hands"] ? ROBNeckSafetyArmInteractionUpperTarget : 5650;
    if (limits.count != 5 || limits[1].integerValue > ROBNeckSafetyUprightLowerTarget ||
        limits[2].integerValue < ROBNeckSafetyUprightLowerTarget || limits[3].integerValue > target ||
        limits[4].integerValue < ROBPersonTrackingNeutralUpperTarget)
        return @"Saved neck limits do not cover the native upright and camera framing positions.";
    return nil;
}

- (NSDictionary *)copilotRoomAttentionStatus
{
    ROBCopilotCameraSession *session = self.copilotCameraSession;
    NSMutableDictionary *status = [@{@"active":@(session.attention && !session.awaitingFilmingCue),
        @"pending_filming_cue":@(session.attention && session.awaitingFilmingCue)} mutableCopy];
    if (session.attention && !session.awaitingFilmingCue) {
        status[@"remaining_seconds"] = @(MAX(0.0, session.deadline - NSProcessInfo.processInfo.systemUptime));
        status[@"legs_commanded"] = @(session.commandedDegrees.count);
    }
    if (self.copilotLastAttentionOutcome) status[@"last_outcome"] = self.copilotLastAttentionOutcome;
    return status;
}

- (NSDictionary *)copilotCameraHeadStatus
{
    NSMutableDictionary *state = [self.serialBox.reviewedCameraPanState mutableCopy] ?: [@{
        @"status":@"blocked", @"detail":@"The camera head controller is unavailable.", @"measured_motion":@NO
    } mutableCopy];
    if ([state[@"status"] isEqual:@"ready"]) {
        NSString *reason = self.copilotCameraSession && !self.copilotCameraSession.attention ? @"A reviewed camera session is active." : [self copilotCameraOwnerBlock];
        if (reason) { state[@"status"] = @"blocked"; state[@"detail"] = reason; }
    }
    double scale = [state[@"targets_per_degree"] doubleValue];
    if ([state[@"min_pan"] integerValue] > 0 && scale > 0) {
        double origin = [state[@"pan"] doubleValue];
        state[@"pan_offset_range_degrees"] = @[@(([state[@"min_pan"] doubleValue] - origin) / scale),
                                                @(([state[@"max_pan"] doubleValue] - origin) / scale)];
    }
    NSMutableArray *availableViews = [NSMutableArray array];
    NSMutableDictionary *viewBlocks = [NSMutableDictionary dictionary];
    for (NSString *viewpoint in @[@"hands", @"work_surface"]) {
        NSString *reason = [self copilotFramingBlock:state viewpoint:viewpoint];
        if (!reason && ![state[@"status"] isEqual:@"ready"]) reason = state[@"detail"];
        if (reason) viewBlocks[viewpoint] = reason; else [availableViews addObject:viewpoint];
    }
    state[@"neck_framing"] = @{@"status":availableViews.count ? @"ready" : @"blocked",
        @"viewpoints":availableViews, @"blocked_viewpoints":viewBlocks, @"axes":@[@"pan", @"lower_neck", @"upper_neck"],
        @"detail":availableViews.count ? @"Reviewed native camera viewpoints are available." : viewBlocks[@"hands"]};
    state[@"attention_scene"] = ROBCopilotRoomAttention.sceneStatus;
    state[@"room_attention"] = self.copilotRoomAttentionStatus;
    state[@"camera_power_standby"] = @(ROBCameraPower.isStandby);
    state[@"camera_power_status"] = ROBCameraPower.statusText;
    state[@"last_camera_power_operation"] = ROBCameraPower.lastOperation;
    state[@"front_image_ready"] = @([CameraViewController copilotFrontImageReady]);
    state[@"single_fresh_person"] = @([self hasFreshCopilotCameraPerson]);
    return state;
}

- (void)finishCopilotCamera:(NSString *)status detail:(NSString *)detail
{
    ROBCopilotCameraSession *session = self.copilotCameraSession;
    if (!session) return;
    self.copilotCameraSession = nil;
    NSMutableDictionary *result = [@{@"status":status, @"detail":detail, @"command":session.command,
        @"legs_commanded":@(session.commandedDegrees.count), @"commanded_offsets_degrees":session.commandedDegrees.copy,
        @"positive_is_left":@YES, @"clipped_to_envelope":@(session.clipped), @"measured_motion":@NO} mutableCopy];
    if (session.viewpoint) {
        result[@"viewpoint"] = session.viewpoint;
        result[@"command_stages_sent"] = @(session.frameStages);
        NSDictionary *state = self.serialBox.reviewedCameraPanState;
        if (state) result[@"commanded_neck"] = [state dictionaryWithValuesForKeys:@[@"pan", @"lower", @"upper"]];
    }
    if (session.attention) self.copilotLastAttentionOutcome = result.copy;
    if (session.reply) session.reply(result);
}

- (void)advanceCopilotFraming:(ROBCopilotCameraSession *)session
{
    NSDictionary *state = self.serialBox.reviewedCameraPanState;
    NSString *block = [self copilotCameraOwnerBlock] ?: [self copilotFramingBlock:state viewpoint:session.viewpoint];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    BOOL settling = now < self.serialBox.neckCommandReadyAtUptime;
    if (!block && ([state[@"revision"] unsignedIntegerValue] != session.expectedRevision ||
         ![state[@"framing_limits"] isEqual:session.startingState[@"framing_limits"]]))
        block = @"The reviewed camera framing pose or configuration changed.";
    if (!block && now >= session.deadline) block = @"The native camera framing sequence timed out.";
    if (!block && !settling && ![state[@"status"] isEqual:@"ready"]) block = state[@"detail"] ?: @"Neck unavailable.";
    if (block) { [self finishCopilotCamera:@"blocked" detail:block]; return; }
    if (!settling) {
        BOOL hands = [session.viewpoint isEqual:@"hands"];
        BOOL ready = hands ? self.serialBox.prepareNeckForArmInteraction : self.serialBox.prepareNeckForArmInspection;
        NSDictionary *updated = self.serialBox.reviewedCameraPanState;
        NSUInteger revision = [updated[@"revision"] unsignedIntegerValue];
        if (revision != session.expectedRevision) session.frameStages++;
        session.expectedRevision = revision;
        if (ready) {
            [self finishCopilotCamera:session.frameStages ? @"commanded" : @"completed"
                detail:@"The native neck command reached its reviewed framing targets and settling time."];
            return;
        }
    }
    NSTimeInterval delay = MIN(0.25, MAX(0.08, self.serialBox.neckCommandReadyAtUptime - now + 0.05));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.copilotCameraSession == session) [self advanceCopilotFraming:session];
    });
}

- (void)advanceCopilotCamera:(ROBCopilotCameraSession *)session
{
    if (self.copilotCameraSession != session || session.awaitingFilmingCue) return;
    if (session.viewpoint) { [self advanceCopilotFraming:session]; return; }
    BOOL track = [session.command isEqual:@"track_person"];
    BOOL observing = track || session.attention != nil;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSDictionary *state = self.serialBox.reviewedCameraPanState;
    NSString *block = [self copilotCameraOwnerBlock];
    BOOL settling = now < self.serialBox.neckCommandReadyAtUptime;
    if (!block && [state[@"status"] isEqual:@"blocked"] && ![state[@"settling"] boolValue]) block = state[@"detail"];
    NSDictionary *start = session.startingState;
    if (!block && ([state[@"revision"] unsignedIntegerValue] != session.expectedRevision ||
        [state[@"pan"] integerValue] != session.expectedPan ||
        ![state[@"lower"] isEqual:start[@"lower"]] || ![state[@"upper"] isEqual:start[@"upper"]] ||
        ![state[@"min_pan"] isEqual:start[@"min_pan"]] || ![state[@"max_pan"] isEqual:start[@"max_pan"]] ||
        ![state[@"targets_per_degree"] isEqual:start[@"targets_per_degree"]]))
        block = @"The reviewed head pose or pan envelope changed. Remaining camera commands were cancelled.";
    if (!block && track && ![self hasFreshCopilotCameraPerson])
        block = @"Tracking ended because the front camera lost its single fresh body-pose observation.";
    if (!block && session.attention && ![ROBCopilotRoomAttention.sceneStatus[@"available"] boolValue])
        block = @"Room attention ended because a fresh front-camera scene is unavailable.";
    if (block) { [self finishCopilotCamera:@"blocked" detail:block]; return; }
    if (!observing && now >= session.deadline) {
        [self finishCopilotCamera:@"blocked" detail:@"The reviewed pan sequence expired before its remaining commands."]; return;
    }
    if (observing && now >= session.deadline) {
        [self finishCopilotCamera:session.commandedDegrees.count ? @"commanded" : @"completed"
            detail:session.attention ? @"The forty-five-second camera attention window ended." : @"The eight-second camera tracking window ended."]; return;
    }
    NSInteger origin = [start[@"pan"] integerValue];
    double scale = [start[@"targets_per_degree"] doubleValue];
    NSInteger next = session.expectedPan;
    if (!settling && track && self.copilotCameraPerson.capturedAtUptime > session.observationAfter) {
        session.observationAfter = self.copilotCameraPerson.capturedAtUptime;
        double x = self.copilotCameraPerson.headX;
        if (fabs(x - 0.5) > 0.1) {
            NSInteger step = (NSInteger)floor(fmin(3.0, fabs(x - 0.5) * 12.0) * scale);
            next = MAX(session.targets.firstObject.integerValue, MIN(session.targets.lastObject.integerValue,
                       session.expectedPan + (x < 0.5 ? step : -step)));
        }
    } else if (!settling && session.attention) {
        NSNumber *offset = [session.attention nextPanAt:now since:session.observationAfter
            current:(session.expectedPan - origin) / scale leftLimit:(session.targets.lastObject.integerValue - origin) / scale
            rightLimit:(session.targets.firstObject.integerValue - origin) / scale];
        if (offset && isfinite(offset.doubleValue)) {
            double target = MAX(session.targets.firstObject.doubleValue, MIN(session.targets.lastObject.doubleValue,
                                origin + offset.doubleValue * scale));
            next = (NSInteger)lround(target);
        }
    } else if (!settling && !observing) {
        next = session.targets[session.commandedDegrees.count].integerValue;
    }
    if (next != session.expectedPan) {
        if (![self.serialBox requestReviewedCameraPanTarget:next expectedState:state]) {
            [self finishCopilotCamera:@"blocked" detail:@"The native neck controller declined the reviewed pan command."]; return;
        }
        session.expectedPan = next;
        session.expectedRevision = [self.serialBox.reviewedCameraPanState[@"revision"] unsignedIntegerValue];
        // Mirror pan alone. Never change a tilt slider or its enabled state.
        self.torsoControlsViewController.headPan.integerValue = next;
        [session.commandedDegrees addObject:@((next - origin) / scale)];
        session.observationAfter = self.serialBox.neckCommandReadyAtUptime;
        if (!observing && session.commandedDegrees.count == session.targets.count) {
            [self finishCopilotCamera:@"commanded" detail:@"The native controller sent the reviewed camera-head targets."]; return;
        }
    }
    NSTimeInterval delay = observing ? 0.12 : MAX(0.08, self.serialBox.neckCommandReadyAtUptime - now + 0.1);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self advanceCopilotCamera:session];
    });
}

// The reserved session invalidates delayed callbacks when attention closes or the operator stops.
- (void)cueConversationalCamera:(NSString *)cue session:(ROBCopilotCameraSession *)session perform:(void (^)(void))perform
{
    if (self.copilotReviewToken || !self.speechBox.isLocalCopilotVoiceReady || self.speechBox.assistantStatusInputSuppressed) {
        [self finishCopilotCamera:@"blocked" detail:@"Conversational head motion needs a ready microphone and no pending motion review."];
        return;
    }
    if (!ROBCopilotFilmingNotice.enabled) {
        perform();
        return;
    }
    if (!ROBCopilotFilmingNotice.configured) {
        [self finishCopilotCamera:@"blocked" detail:@"Verify a filming group in Astra Copilot settings to use filming announcements."];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self.copilotCameraSession == session && session.awaitingFilmingCue)
            [self finishCopilotCamera:@"blocked" detail:@"The camera filming cue expired before dispatch."];
    });
    [ROBCopilotFilmingNotice sendCue:cue completion:^(BOOL sent) {
        if (self.copilotCameraSession != session || !session.awaitingFilmingCue) return;
        if (!sent || !ROBCopilotFilmingNotice.enabled) {
            [self finishCopilotCamera:@"blocked" detail:@"The camera filming notice could not be sent."];
            return;
        }
        BOOL queued = [self.speechBox sayConversationalCameraFilmingCue:cue completion:^(BOOL spoken) {
            if (self.copilotCameraSession != session || !session.awaitingFilmingCue) return;
            if (!spoken || !ROBCopilotFilmingNotice.enabled || !self.speechBox.isLocalCopilotVoiceReady ||
                self.speechBox.assistantStatusInputSuppressed || self.copilotReviewToken) {
                [self finishCopilotCamera:@"blocked" detail:@"The camera filming cue or local microphone was interrupted."];
                return;
            }
            perform();
        }];
        if (!queued && self.copilotCameraSession == session && session.awaitingFilmingCue)
            [self finishCopilotCamera:@"blocked" detail:@"The spoken camera filming cue was unavailable."];
    }];
}

- (BOOL)robAI:(ROBAI *)robAI hasCurrentSpokenInteraction:(NSString *)identifier
{
    return !self.runtimeIsShuttingDown && robAI && robAI == self.robAI &&
        [self.copilotSpokenTurn.UUIDString isEqual:identifier] &&
        [self.copilotSpokenTurn isEqual:self.copilotVoiceInteractionID];
}

- (void)robAI:(ROBAI *)robAI cameraForSpokenInteraction:(NSString *)identifier arguments:(NSDictionary *)args
        reply:(void (^)(NSDictionary *))reply
{
    if (![self robAI:robAI hasCurrentSpokenInteraction:identifier]) {
        reply(@{@"status":@"cancelled", @"detail":@"That spoken camera request is no longer current."});
        return;
    }
    [self handleCopilotCamera:args conversational:YES reply:reply];
}

- (void)handleCopilotCamera:(NSDictionary *)args conversational:(BOOL)conversational reply:(void (^)(NSDictionary *))reply
{
    NSString *command = args[@"command"];
    BOOL orient = [command isEqual:@"orient"], frame = [command isEqual:@"frame"];
    NSArray *legacy = @[@"pan_left", @"pan_right", @"pan_left_right", @"glance", @"track_person"];
    if (![[self copilotCameraCommands] containsObject:command ?: @""] && ![legacy containsObject:command ?: @""]) {
        reply(@{@"status":@"rejected", @"detail":@"Unknown camera operation."}); return;
    }
    NSArray *offsets = args[@"pan_offsets_degrees"];
    NSString *viewpoint = args[@"viewpoint"];
    BOOL valid = args.count == ((orient || frame) ? 2 : 1);
    if (orient) {
        valid = valid && [offsets isKindOfClass:NSArray.class] && offsets.count >= 1 && offsets.count <= 4;
        if (valid) for (id v in offsets) {
            if (![v isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID() ||
                !isfinite([v doubleValue]) || fabs([v doubleValue]) > 360) { valid = NO; break; }
        }
    }
    if (frame) valid = valid && [@[@"hands", @"work_surface"] containsObject:viewpoint ?: @""];
    if (!valid) { reply(@{@"status":@"rejected", @"detail":@"Camera arguments do not match the requested operation."}); return; }
    if ([command isEqual:@"attention"] && self.copilotCameraSession.attention) {
        BOOL pending = self.copilotCameraSession.awaitingFilmingCue;
        reply(@{@"status":pending ? @"pending" : @"active", @"room_attention":self.copilotRoomAttentionStatus,
                @"detail":pending ? @"Room attention is waiting for the filming cue." : @"Room attention is already active."}); return;
    }
    if (![command isEqual:@"status"]) self.copilotMayStartAttentionAfterReply = nil;
    if (![command isEqual:@"status"] && ![command isEqual:@"attention"])
        [self endCopilotRoomAttention:@"A new camera request superseded room attention."];
    NSDictionary *head = [self copilotCameraHeadStatus];
    if ([command isEqual:@"status"] || ![head[@"status"] isEqual:@"ready"]) { reply(head); return; }
    NSDictionary *start = self.serialBox.reviewedCameraPanState;
    NSString *framingBlock = frame ? [self copilotFramingBlock:start viewpoint:viewpoint] : nil;
    if (framingBlock) { reply(@{@"status":@"blocked", @"detail":framingBlock}); return; }
    BOOL track = [command isEqual:@"track_person"], attention = [command isEqual:@"attention"];
    if (track && ![self hasFreshCopilotCameraPerson]) {
        reply(@{@"status":@"blocked", @"detail":@"Tracking needs one visible person and fresh main-camera Body Pose detections."}); return;
    }
    if (attention && ![head[@"attention_scene"][@"available"] boolValue]) {
        reply(@{@"status":@"blocked", @"detail":@"Room attention needs a fresh local front-camera scene."}); return;
    }
    NSInteger origin = [start[@"pan"] integerValue], minimum = [start[@"min_pan"] integerValue], maximum = [start[@"max_pan"] integerValue];
    double scale = [start[@"targets_per_degree"] doubleValue];
    if (!(isfinite(scale) && scale > 0 && minimum > 0 && origin >= minimum && origin <= maximum)) {
        reply(@{@"status":@"blocked", @"detail":@"The starting neck pose has no usable pan envelope."}); return;
    }
    NSMutableArray<NSNumber *> *targets = [NSMutableArray array];
    NSMutableArray<NSString *> *directions = [NSMutableArray array];
    BOOL clipped = NO;
    NSString *action;
    if (frame) {
        action = [NSString stringWithFormat:@"centering the head, staging the lower neck upright and tilting the upper camera toward %@",
            [viewpoint isEqual:@"hands"] ? @"the hands" : @"the work surface"];
    } else if (attention || track) {
        NSInteger radius = (NSInteger)floor(8 * scale + 1e-7);
        NSInteger lower = MAX(minimum, origin - radius), upper = MIN(maximum, origin + radius);
        if (lower == upper) { reply(@{@"status":@"blocked", @"detail":@"The camera head has no pan travel."}); return; }
        [targets addObjectsFromArray:@[@(lower), @(upper)]];
        NSString *behavior = attention ? @"observing the room, surveying empty views and orienting toward one visible head for up to forty-five seconds" :
            @"tracking one person's head horizontally for up to eight seconds";
        action = [NSString stringWithFormat:@"%@, within %.1f degrees left and %.1f degrees right of the starting camera position",
            behavior, (upper - origin) / scale, (origin - lower) / scale];
    } else {
        // Older native callers retain their reviewed movements. Astra supplies its own offsets.
        if (!orient) offsets = @{@"pan_left":@[@8], @"pan_right":@[@(-8)], @"pan_left_right":@[@8,@(-8)], @"glance":@[@4,@0]}[command];
        NSInteger previous = origin;
        for (NSNumber *offset in offsets) {
            double raw = offset.doubleValue * scale;
            NSInteger delta = (NSInteger)copysign(floor(MIN(fabs(raw), 32768.0) + 1e-7), raw);
            NSInteger requested = origin + delta;
            NSInteger target = MAX(minimum, MIN(maximum, requested));
            clipped |= target != requested;
            if (!orient && offset.doubleValue != 0 && target == origin) {
                reply(@{@"status":@"blocked", @"detail":@"The starting head pose has no travel on a requested side."}); return;
            }
            if (target == previous) continue;
            [targets addObject:@(target)];
            NSString *direction = target == origin ? @"back to the starting position" :
                [NSString stringWithFormat:@"%.1f degrees %@", fabs((target - origin) / scale), target > origin ? @"left" : @"right"];
            [directions addObject:direction];
            previous = target;
        }
        if (!targets.count) { reply(@{@"status":clipped ? @"blocked" : @"completed", @"detail":clipped ?
            @"The head is already at the achievable limit for that request." : @"The requested offsets already match the starting head command.",
            @"legs_commanded":@0, @"clipped_to_envelope":@(clipped), @"measured_motion":@NO}); return; }
        action = [NSString stringWithFormat:@"turning the front camera head %@ relative to its starting position",
                  [directions componentsJoinedByString:@", then "]];
    }
    NSString *cue = conversational && attention
        ? @"Start filming now. Camera head attention, within eight degrees for up to forty-five seconds."
        : [NSString stringWithFormat:@"Start filming now. ROB will begin %@.", action];
    ROBCopilotCameraSession *session = [ROBCopilotCameraSession new];
    session.command = command; session.startingState = start; session.targets = targets.copy;
    session.clipped = clipped; session.viewpoint = viewpoint;
    if (attention) session.attention = [ROBCopilotRoomAttention new];
    session.expectedPan = origin; session.expectedRevision = [start[@"revision"] unsignedIntegerValue];
    session.commandedDegrees = [NSMutableArray array]; session.reply = reply;
    void (^startSession)(void) = ^{
        if ((self.copilotCameraSession && self.copilotCameraSession != session) ||
            ![self.serialBox.reviewedCameraPanState isEqual:start] || [self copilotCameraOwnerBlock]) {
            NSString *reason = @"Camera head readiness or ownership changed before dispatch.";
            if (self.copilotCameraSession == session) [self finishCopilotCamera:@"blocked" detail:reason];
            else reply(@{@"status":@"blocked", @"detail":reason});
            return;
        }
        session.awaitingFilmingCue = NO;
        session.observationAfter = NSProcessInfo.processInfo.systemUptime;
        session.deadline = session.observationAfter + (track ? 8 : attention ? 45 : 30);
        self.copilotCameraSession = session;
        [self advanceCopilotCamera:session];
        if (attention && self.copilotCameraSession == session) {
            session.reply = nil;
            reply(@{@"status":@"active", @"room_attention":self.copilotRoomAttentionStatus,
                    @"detail":@"Room attention began for up to forty-five seconds. The microphone can receive the next request."});
        }
    };
    if (conversational && (orient || attention)) {
        session.awaitingFilmingCue = ROBCopilotFilmingNotice.enabled;
        self.copilotCameraSession = session;
        [self cueConversationalCamera:cue session:session perform:startSession];
    } else {
        [self reviewCopilotAction:action cue:cue perform:startSession reply:reply];
    }
}

static BOOL ROBCopilotFiniteNumber(id value, double minimum, double maximum)
{
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID() &&
        isfinite([value doubleValue]) && [value doubleValue] >= minimum && [value doubleValue] <= maximum;
}

- (NSString *)copilotTorsoOwnerBlockAllowingRoomAttention:(BOOL)preemptible
{
    if (![[ROBBubbleRuntime shared] accessoryOutputsParkedForCamera])
        return @"The accessory relay outputs must remain parked for a torso turn.";
    if (![self.serialBox.masterControllerID isEqual:@"Brain"] || self.runtimeIsShuttingDown ||
        (self.copilotCameraSession && !(preemptible && self.copilotCameraSession.attention)) ||
        self.followPersonCoordinator.active || self.autonomyCoordinator.active ||
        self.stageShowCoordinator.isRunning || self.localArmRoutineCallID || self.pendingRobotActionRequests.count ||
        [ROBLocalAgentBridge shared].cameraHoldActive || [ROBArmRoutineCoordinator shared].ownsPhysicalMotion ||
        [ROBControllerArmApproval shared].isPending || [ROBControllerArmApproval shared].standingLocalCanCampaignActive ||
        [ROBControllerArmApproval shared].standingCanCampaignMayHoldPayload ||
        [ROBRecycleMissionCoordinator shared].active || [ROBAnimationPlayback shared].isRunning ||
        [ROBShowMotionCoordinator shared].isRunning || [ROBAmberGestureExecutor shared].isExecuting ||
        [ROBGripperStartupCalibration shared].isRunning || [ROBNeckQRCalibration shared].isRunning ||
        [ROBAmberStackMaintenanceController shared].isRunning)
        return @"Another controller, routine or unresolved arm payload owns body motion.";
    if (![ROBArmRoutineCoordinator shared].copilotPersonClearance)
        return @"Fresh front-camera person and hand clearance is required for a torso turn.";
    return nil;
}

- (NSDictionary *)copilotTorsoStatus
{
    NSMutableDictionary *result = [[[ROBTorsoControlCenter shared] copilotStatus] mutableCopy];
    if ([result[@"status"] isEqual:@"ready"]) {
        NSString *block = [self copilotTorsoOwnerBlockAllowingRoomAttention:YES];
        if (block) { result[@"status"] = @"blocked"; result[@"detail"] = block; }
    }
    if (self.copilotCameraSession.attention) result[@"room_attention_yields_to_turn"] = @YES;
    return result;
}

- (void)handleCopilotTorso:(NSDictionary *)arguments reply:(void (^)(NSDictionary *))reply
{
    id command = arguments[@"command"];
    if ([command isEqual:@"status"] && arguments.count == 1) { reply([self copilotTorsoStatus]); return; }
    id amount = arguments[@"degrees"];
    if (![command isEqual:@"turn_relative"] || arguments.count != 2 || !ROBCopilotFiniteNumber(amount, -15, 15) ||
        [amount doubleValue] == 0) {
        reply(@{@"status":@"rejected", @"detail":@"Request one relative turn of up to fifteen degrees."}); return;
    }
    [self endCopilotRoomAttention:@"A torso request superseded room attention."];
    NSDictionary *state = [self copilotTorsoStatus];
    if (![state[@"status"] isEqual:@"ready"]) { reply(state); return; }
    double degrees = [amount doubleValue];
    NSString *motion = [NSString stringWithFormat:@"turning the torso %@ degrees %@ with both arms held, at up to eight degrees per second. Watch the entire arm sweep and approve only with people, objects and cables clear",
                        @(fabs(degrees)), degrees > 0 ? @"left" : @"right"];
    NSString *cue = [NSString stringWithFormat:@"Start filming now. ROB will turn its torso %@ degrees %@.", @(fabs(degrees)), degrees > 0 ? @"left" : @"right"];
    [self reviewCopilotAction:motion cue:cue perform:^{
        [[ROBTorsoControlCenter shared] startReviewedTurn:degrees fromState:state ownerAvailable:^BOOL{
            return [self copilotTorsoOwnerBlockAllowingRoomAttention:NO] == nil;
        } completion:reply];
    } reply:reply];
}

- (void)robAI:(ROBAI *)robAI copilotTool:(NSString *)name arguments:(NSDictionary *)arguments
        reply:(void (^)(NSDictionary *))reply
{
    NSAssert([NSThread isMainThread], @"Copilot native tools use the main thread");
    if ([name isEqual:@"torso_control"]) { [self handleCopilotTorso:arguments reply:reply]; return; }
    if ([name isEqual:@"arm_reach_preview"]) {
        id side = arguments[@"arm"];
        if (arguments.count != 4 || ![@[@"left", @"right"] containsObject:side ?: NSNull.null] ||
            !ROBCopilotFiniteNumber(arguments[@"forward_cm"], -10, 10) ||
            !ROBCopilotFiniteNumber(arguments[@"left_cm"], -10, 10) || !ROBCopilotFiniteNumber(arguments[@"up_cm"], -10, 10)) {
            reply(@{@"status":@"rejected", @"detail":@"A reach preview needs the physical arm and three numeric centimeter offsets."}); return;
        }
        [[ROBArmRoutineCoordinator shared] previewReachForArm:side forwardCM:[arguments[@"forward_cm"] doubleValue]
                leftCM:[arguments[@"left_cm"] doubleValue] upCM:[arguments[@"up_cm"] doubleValue] completion:reply]; return;
    }
    if ([name isEqualToString:@"camera_control"]) {
        [self handleCopilotCamera:arguments conversational:NO reply:reply];
        return;
    }
    if ([name isEqualToString:@"pour_preview"] && arguments.count == 0) {
        self.copilotPreviewRunning = YES;
        [[ROBTestingSandboxWindowController shared] runCopilotPourPreviewWithCompletion:^(NSDictionary *result) {
            self.copilotPreviewRunning = NO;
            reply(result);
        }];
        return;
    }
    BOOL capabilities = [name isEqualToString:@"robot_capabilities"];
    BOOL arm = [name isEqualToString:@"arm_control"];
    BOOL loiter = [name isEqualToString:@"loiter_control"];
    NSString *command = [arguments[@"command"] isKindOfClass:NSString.class] ? arguments[@"command"] : @"";
    NSArray *arms = @[@"status", @"prepare", @"grab", @"left_search_workspace", @"left_recycle_can", @"right_pickup_can", @"right_recycle_can"];
    NSArray *base = @[@"status", @"start", @"pause", @"resume", @"turn_left", @"turn_right"];
    NSString *target = [arguments[@"object"] isKindOfClass:NSString.class] ? arguments[@"object"] : @"";
    BOOL hasObject = arguments[@"object"] != nil;
    BOOL validArm = arm && [arms containsObject:command] && arguments.count == (hasObject ? 2 : 1) &&
        (!hasObject || ([command isEqualToString:@"grab"] && target.length > 0 && target.length <= 160));
    id duration = arguments[@"duration_seconds"] ?: @30;
    id radius = arguments[@"radius_m"] ?: @1;
    BOOL validStart = [command isEqual:@"start"] && arguments.count == 1 + (arguments[@"duration_seconds"] != nil) + (arguments[@"radius_m"] != nil) &&
        ROBCopilotFiniteNumber(duration, 1, 30) && floor([duration doubleValue]) == [duration doubleValue] && ROBCopilotFiniteNumber(radius, 0.25, 1);
    BOOL validLoiter = loiter && [base containsObject:command] &&
        ([command isEqual:@"start"] ? validStart : [command isEqual:@"status"] ? arguments.count == 1 :
         (arguments.count == 2 && [arguments[@"session_id"] isKindOfClass:NSString.class]));
    if (!(capabilities && arguments.count == 0) && !validArm && !validLoiter) {
        reply(@{@"status": @"rejected", @"detail": @"Unsupported copilot tool or arguments."});
        return;
    }
    if (validArm && ![command isEqual:@"status"] && ![command isEqual:@"prepare"] && ROBCameraPower.isStandby) {
        reply(@{@"status":@"blocked", @"detail":@"This arm operation needs camera capture. The cameras are in standby."});
        return;
    }
    if ((validArm || validLoiter) && ![command isEqual:@"status"]) {
        [self endCopilotRoomAttention:@"A new physical task superseded room attention."];
    }
    if (capabilities || (arm && [command isEqualToString:@"status"])) {
        NSDictionary *current = [[ROBArmRoutineCoordinator shared] capabilitySnapshot];
        NSDictionary *campaign = [ROBControllerArmApproval shared].standingLocalCanCampaignState;
        reply(@{@"status": capabilities ? @"available" : (current[@"status"] ?: @"unknown"), @"arm_status": current[@"status"] ?: @"unknown", @"arm_commands": arms, @"loiter_commands": base,
                @"room_attention": [ROBCopilotRoomAttention sceneStatus],
                @"physical_arms": [[ROBArmRoutineCoordinator shared] copilotArmInventory], @"torso_yaw": [self copilotTorsoStatus],
                @"treads": @{@"physical_sides":@[@"left", @"right"], @"tool":@"loiter_control", @"base_link_connected":@(self.serialBox.basePortConnected),
                             @"roam_active":@(self.autonomyCoordinator.active), @"fresh_lidar_required":@YES, @"direct_tread_speeds":@NO},
                @"camera_head": [self copilotCameraHeadStatus], @"camera_commands": [self copilotCameraCommands],
                @"arm_vision_ready": current[@"camera_ready"] ?: @NO, @"arm_gateway_ready": current[@"gateway_ready"] ?: @NO,
                @"camera_ready": current[@"camera_ready"] ?: @NO, @"gateway_ready": current[@"gateway_ready"] ?: @NO,
                @"can_campaign_active": @([campaign[@"state"] isEqual:@"active"]),
                @"can_campaign_may_hold_payload": @([ROBControllerArmApproval shared].standingCanCampaignMayHoldPayload),
                @"controller_approval_pending": @([ROBControllerArmApproval shared].isPending),
                @"motion_authority": @"Reviewed motion needs a fresh spoken challenge from the local microphone. Filming announcements follow the operator setting.",
                @"offline_pour_preview": @YES, @"physical_pour_available": @NO,
                @"base_travel": @"Spoken start: up to 30 seconds, one meter, 10 percent speed; active sessions support bounded steering"});
        return;
    }
    NSString *owner = [@"astra:" stringByAppendingString:NSUUID.UUID.UUIDString];
    if (loiter && [@[@"status", @"pause"] containsObject:command]) {
        reply([self.autonomyCoordinator applyLoiterControl:arguments callID:owner]);
        return;
    }
    BOOL startsRoam = loiter && [command isEqual:@"start"];
    BOOL (^ownedElsewhere)(void) = ^BOOL{
        NSString *baseOwner = self.serialBox.masterControllerID;
        BOOL validBaseOwner = [baseOwner isEqual:@"Brain"] || (!startsRoam && loiter && [baseOwner isEqual:@"Autonomous"]);
        return ![[ROBBubbleRuntime shared] accessoryOutputsParkedForCamera] || self.copilotCameraSession || [ROBTorsoControlCenter shared].hasReviewedTurn || [ROBTorsoControlCenter shared].isArmed || !validBaseOwner || (loiter && !self.serialBox.basePortConnected) ||
            [ROBAmberGestureExecutor shared].isExecuting || [ROBGripperStartupCalibration shared].isRunning ||
            [ROBTorsoControlCenter shared].isLocalLeverHeld || self.runtimeIsShuttingDown || self.stageShowCoordinator.isRunning ||
            self.localArmRoutineCallID != nil || self.pendingRobotActionRequests.count > 0 ||
            self.followPersonCoordinator.active || [ROBRecycleMissionCoordinator shared].active ||
            [ROBArmRoutineCoordinator shared].ownsPhysicalMotion || [ROBAnimationPlayback shared].isRunning ||
            [ROBControllerArmApproval shared].isPending ||
            ((arm || startsRoam) && self.autonomyCoordinator.active);
    };
    if (ownedElsewhere()) {
        reply(@{@"status": @"busy", @"detail": @"Motion needs an available native controller, an idle owner and a connected base for travel."});
        return;
    }
    if (loiter && !startsRoam) {
        NSDictionary *state = [self.autonomyCoordinator applyLoiterControl:@{@"command":@"status"} callID:owner];
        if (![state[@"session_id"] isEqual:arguments[@"session_id"]]) {
            reply(@{@"status": @"blocked", @"detail": @"Read current roam status and use its active session."});
            return;
        }
    }
    NSDictionary *campaign = [ROBControllerArmApproval shared].standingLocalCanCampaignState;
    NSString *campaignID = [campaign[@"campaignID"] copy];
    NSArray *unavailableStates = @[@"paused", @"executing", @"recovering", @"waiting_for_intervention", @"blocked"];
    if (campaign[@"state"] && [unavailableStates containsObject:campaign[@"state"]]) {
        reply(@{@"status": @"blocked", @"detail": @"The native can campaign is paused or occupied. Resolve it at its operator controls."});
        return;
    }
    if ([command isEqual:@"right_pickup_can"] &&
        [ROBControllerArmApproval shared].standingCanCampaignMayHoldPayload) {
        reply(@{@"status": @"blocked", @"detail": @"The arm may already hold a payload."});
        return;
    }
    NSDictionary *actions = @{
        @"prepare": @"bringing both empty arms to their taught front pose, calibrating the grippers if needed and opening both jaws. Approve only with both jaws empty and people, cables and the entire route clear",
        @"grab": @"bringing both arms forward, calibrating the empty grippers if needed, opening both grippers, and attempting a camera-checked grip of the centered object. Approve only with both jaws empty and people clear",
        @"left_search_workspace": @"a neck-camera search for a can and an orange bucket",
        @"left_recycle_can": @"a left-arm experimental empty-can search, pickup and transfer to the orange bucket",
        @"right_pickup_can": @"a right-arm search for one nearby empty can, a grasp attempt and a short lift ending in hold. Approve only with both jaws visibly empty and people clear",
        @"right_recycle_can": @"a right-arm experimental empty-can search, pickup and transfer to the orange bucket",
        @"start": [NSString stringWithFormat:@"a base roam for up to %@ seconds within %@ meters at ten percent speed, subject to fresh lidar and obstacle checks", duration, radius],
        @"resume": @"resuming the existing authorized base roam",
        @"turn_left": @"a bounded left base turn in the existing roam session",
        @"turn_right": @"a bounded right base turn in the existing roam session"
    };
    NSString *action = actions[command];
    NSString *cue = [NSString stringWithFormat:@"Start filming now. ROB will request %@.", action];
    if ([command isEqual:@"grab"] && target.length) {
        NSString *label = [ROBCopilotMotionReview targetLabel:target];
        if (!label) {
            reply(@{@"status":@"rejected", @"detail":@"Give a short object label for the centered item."});
            return;
        }
        action = [action stringByAppendingFormat:@". The requested target is %@", label];
    }
    [self reviewCopilotAction:action cue:cue perform:^{
        if (ownedElsewhere()) {
            reply(@{@"status":@"blocked", @"detail":@"Robot ownership changed during review."});
            return;
        }
        NSDictionary *currentCampaign = [ROBControllerArmApproval shared].standingLocalCanCampaignState;
        NSString *currentID = currentCampaign[@"campaignID"];
        if ((currentCampaign[@"state"] && [unavailableStates containsObject:currentCampaign[@"state"]]) ||
            ((campaignID || currentID) && ![campaignID isEqual:currentID])) {
            reply(@{@"status":@"blocked", @"detail":@"Campaign ownership changed or paused during review."});
            return;
        }
        if (loiter) {
            reply(startsRoam ? [self.autonomyCoordinator startSpokenCopilotRoamForSeconds:[duration integerValue] radiusMeters:[radius doubleValue]] :
                  [self.autonomyCoordinator applyLoiterControl:arguments callID:owner]);
            return;
        }
        self.localArmRoutineCallID = owner;
        NSString *previousSearchID = [ROBWorkspaceSearch shared].lastReport[@"search_id"];
        void (^finish)(NSDictionary *) = ^(NSDictionary *result) {
            if (![self.localArmRoutineCallID isEqualToString:owner]) { return; }
            self.localArmRoutineCallID = nil;
            // Raw receipts can contain local paths and camera records.
            NSMutableDictionary *summary = [NSMutableDictionary dictionary];
            summary[@"status"] = [result[@"status"] isKindOfClass:NSString.class] ? result[@"status"] : @"unknown";
            for (NSString *key in @[@"measured", @"arm_motion_sent", @"jaw_command_sent", @"reach_sent",
                                   @"gripper_measured", @"motion_completed", @"grasp_attempted", @"grasp_visually_supported",
                                   @"transfer_completed", @"requires_intervention", @"possible_payload_held"]) {
                if ([result[key] isKindOfClass:NSNumber.class]) { summary[key] = result[key]; }
            }
            NSDictionary *search = [result[@"workspace_search"] isKindOfClass:NSDictionary.class] ? result[@"workspace_search"] : nil;
            if (!search && [command isEqual:@"left_search_workspace"]) { search = [ROBWorkspaceSearch shared].lastReport; }
            // Preflight failures can return the cached report from an earlier search.
            NSString *searchID = search[@"search_id"];
            NSDictionary *evidence = [searchID isKindOfClass:NSString.class] && ![searchID isEqual:previousSearchID]
                ? [ROBCopilotSearchEvidence summary:search] : nil;
            if (evidence) { summary[@"workspace_search"] = evidence; }
            NSString *detail = [result[@"detail"] isKindOfClass:NSString.class] ? result[@"detail"] : nil;
            if (detail.length > 0) {
                [self appendConversationText:detail fromUser:NO];
                // Return a fixed explanation for known preflight failures. Transport errors may contain private paths.
                NSDictionary *reasons = @{
                    @"An unresolved payload may be held.": @"The grippers may hold an object.",
                    @"A can campaign is paused or occupied.": @"A can campaign is paused or occupied.",
                    @"A current, active right-arm can campaign with empty jaws is required.":
                        @"This pickup route needs an active right-arm can campaign and empty jaws.",
                    @"A fresh camera frame is still required before dispatch.":
                        @"A fresh camera frame is required before dispatch.",
                    @"A fresh enrolled RGB-D frame is required to prepare this local recycling job.":
                        @"Recycling needs a fresh registered color and depth image.",
                    @"The arm gateway is not authenticated.": @"The arm gateway is not authenticated.",
                    @"The arm gateway session is not authenticated.": @"The arm gateway is not authenticated.",
                    @"The gateway session changed during arm preflight.": @"The arm gateway changed during the check.",
                    @"The live camera detector cannot confirm person and hand clearance. Keep hands away from the arms and grippers.":
                        @"The live camera could not confirm person and hand clearance."
                };
                if (reasons[detail]) { summary[@"detail"] = reasons[detail]; }
            }
            reply(summary);
        };
        [[ROBArmRoutineCoordinator shared] performCopilotSpokenCommand:command target:target completion:finish];
    } reply:reply];
}

- (void)publishCopilotVoiceStatus:(NSString *)status
{
    [ROBCopilotMotionReview publishStatus:status];
}

- (void)finishCopilotReview:(NSUUID *)token status:(NSString *)status detail:(NSString *)detail
{
    if (![token isEqual:self.copilotReviewToken]) { return; }
    void (^reply)(NSDictionary *) = self.copilotReviewReply;
    self.copilotReviewToken = nil;
    self.copilotReviewReply = nil;
    self.copilotMotionReview = nil;
    self.copilotVoiceDecision = nil;
    [self publishCopilotVoiceStatus:detail];
    if (reply) { reply(@{@"status":status, @"detail":detail}); }
}

// A final approval can arrive while its recognition request is ending. Keep the
// review revocable until the next on-device request can receive a spoken Stop.
- (void)dispatchApprovedCopilotAction:(void (^)(void))perform token:(NSUUID *)token
                    filmingAnnounced:(BOOL)announced microphoneDeadline:(NSTimeInterval)deadline
{
    if (![token isEqual:self.copilotReviewToken]) return;
    if (self.runtimeIsShuttingDown || self.speechBox.assistantStatusInputSuppressed || self.speechBox.isSpeaking ||
        announced != ROBCopilotFilmingNotice.enabled) {
        [self finishCopilotReview:token status:@"blocked" detail:@"Voice review was interrupted or filming settings changed."];
        return;
    }
    if (!self.speechBox.isLocalCopilotVoiceReady) {
        if (NSProcessInfo.processInfo.systemUptime >= deadline) {
            [self finishCopilotReview:token status:@"blocked" detail:@"The local microphone is unavailable for Stop."];
        } else {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                [self dispatchApprovedCopilotAction:perform token:token filmingAnnounced:announced microphoneDeadline:deadline];
            });
        }
        return;
    }
    self.copilotReviewToken = nil;
    self.copilotMotionReview = nil;
    self.copilotReviewReply = nil;
    [self publishCopilotVoiceStatus:@"Voice approval complete. Checking native motion conditions."];
    perform();
}

- (void)reviewCopilotAction:(NSString *)action cue:(NSString *)cue perform:(void (^)(void))perform
                      reply:(void (^)(NSDictionary *))reply
{
    [self clearLocalPowerWake];
    self.copilotMayStartAttentionAfterReply = nil;
    BOOL missingFilmingGroup = ROBCopilotFilmingNotice.enabled && !ROBCopilotFilmingNotice.configured;
    if (self.copilotReviewToken || !self.speechBox.isLocalCopilotVoiceReady || missingFilmingGroup) {
        NSString *why = missingFilmingGroup
            ? @"Verify a filming group in Astra Copilot settings to use filming announcements."
            : @"The local microphone is unavailable or a voice review is already active.";
        [self publishCopilotVoiceStatus:why];
        reply(@{@"status":@"blocked", @"detail":why});
        return;
    }
    NSUUID *token = NSUUID.UUID;
    ROBCopilotMotionReview *review = [[ROBCopilotMotionReview alloc] initWithAction:action];
    self.copilotReviewToken = token;
    self.copilotMotionReview = review;
    self.copilotReviewReply = reply;
    [self publishCopilotVoiceStatus:review.prompt];
    // The model never receives the challenge. No window, controller, or text input can answer it.
    self.copilotVoiceDecision = ^(NSString *decision) {
        if (![token isEqual:self.copilotReviewToken]) { return; }
        if (![decision isEqual:@"approved"]) {
            [self finishCopilotReview:token status:@"cancelled" detail:@"Voice review closed. No action was dispatched. Ask again for a fresh review."];
            return;
        }
        self.copilotVoiceDecision = nil;
        if (!ROBCopilotFilmingNotice.enabled) {
            [self dispatchApprovedCopilotAction:perform token:token filmingAnnounced:NO
                            microphoneDeadline:NSProcessInfo.processInfo.systemUptime + 3.0];
            return;
        }
        [self publishCopilotVoiceStatus:@"Voice approval received. Sending the filming notice."];
        [ROBCopilotFilmingNotice sendCue:cue completion:^(BOOL sent) {
            if (![token isEqual:self.copilotReviewToken]) { return; }
            if (!sent || !ROBCopilotFilmingNotice.enabled) {
                [self finishCopilotReview:token status:@"blocked" detail:@"Filming notice or microphone unavailable. No action was dispatched."];
                return;
            }
            BOOL queued = [self.speechBox sayCopilotCue:cue completion:^(BOOL spoken) {
                if (![token isEqual:self.copilotReviewToken]) { return; }
                if (!spoken) {
                    [self finishCopilotReview:token status:@"blocked" detail:@"Filming cue interrupted. No action was dispatched."];
                    return;
                }
                [self dispatchApprovedCopilotAction:perform token:token filmingAnnounced:YES
                                microphoneDeadline:NSProcessInfo.processInfo.systemUptime];
            }];
            if (!queued) { [self finishCopilotReview:token status:@"blocked" detail:@"Filming cue unavailable. No action was dispatched."]; }
        }];
    };
    BOOL started = [self.speechBox sayCopilotCue:review.prompt completion:^(BOOL spoken) {
        if (![token isEqual:self.copilotReviewToken]) { return; }
        if (!spoken || !self.speechBox.isLocalCopilotVoiceReady || ![review openMicrophoneWindow]) {
            [self finishCopilotReview:token status:@"blocked" detail:@"Spoken review interrupted. No action was dispatched."];
            return;
        }
        [self publishCopilotVoiceStatus:[NSString stringWithFormat:@"Listening. Say ROB approve %@ or ROB cancel.", review.challenge]];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (self.copilotVoiceDecision) {
                [self finishCopilotReview:token status:@"cancelled" detail:@"Voice approval expired. Ask again for a fresh review."];
            }
        });
    }];
    if (!started) { [self finishCopilotReview:token status:@"blocked" detail:@"Voice readback unavailable. No action was dispatched."]; }
    // Also close if the synthesizer or a system permission dialog stops returning callbacks.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 85 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self finishCopilotReview:token status:@"cancelled" detail:@"Voice review timed out. Ask again for a fresh review."];
    });
}

- (void)endCopilotRoomAttention:(NSString *)reason
{
    self.copilotMayStartAttentionAfterReply = nil;
    if (self.copilotCameraSession.attention) [self finishCopilotCamera:@"cancelled" detail:reason];
}

- (void)copilotAttentionTransportEnded:(NSNotification *)notification
{
    [self endCopilotRoomAttention:@"The signed-in conversation was interrupted."];
}

- (void)copilotToolCancelled:(NSNotification *)notification
{
    [[ROBTorsoControlCenter shared] cancelReviewedTurn];
    [self finishCopilotCamera:@"cancelled" detail:@"Camera session cancelled."];
    if (self.copilotReviewToken) {
        [self finishCopilotReview:self.copilotReviewToken status:@"cancelled" detail:@"Current voice review cancelled."];
    }
    if (self.copilotPreviewRunning) { [[ROBTestingSandboxWindowController shared] cancelCopilotPourPreview]; }
    if ([self.localArmRoutineCallID hasPrefix:@"astra:"]) {
        [[ROBArmRoutineCoordinator shared] cancelWithReason:@"Astra Copilot turn ended"];
    }
}

- (void)copilotWorkspaceWillSleep:(NSNotification *)notification
{
    [self.visitorGreeting dismissVisit];
    if (ROBCreditAutonomy.shared.active) { [ROBCreditAutonomy.shared stop:@"Mac sleep ended the credit session."]; [self.robAI cancelCopilot]; }
    [ROBCameraPower cancelPendingSleep];
    self.copilotVoiceAttentionUntil = 0;
    self.copilotVoiceInteractionID = nil;
    [self clearLocalPowerWake];
    self.copilotMayStartAttentionAfterReply = nil;
    self.copilotSpokenTurn = nil;
    [self finishCopilotCamera:@"cancelled" detail:@"The Mac is going to sleep."];
    [self.robAI cancelCopilot];
}

- (void)showAstraCopilot:(NSNotification *)notification
{
    [ROBAstraCopilotWindow showFor:self.robAI speechBox:self.speechBox];
}

- (void)copilotStopRequested:(NSNotification *)notification
{
    [self performOperatorPriorityStopWithReason:@"Astra Copilot Stop"];
}

- (void)robAI:(ROBAI *)robAI didReceiveToolCall:(ROBAIRobotToolCall *)call
{
    if ([call.name isEqualToString:@"robot_capabilities"]) {
        NSDictionary *result = call.arguments.count == 0 ? @{
            @"status": @"available",
            @"approval": @{@"required_for_motion": @YES, @"surface": @"authenticated Vision Pro or iPhone",
                @"pending": @([ROBControllerArmApproval shared].isPending), @"detail": [ROBControllerArmApproval shared].status},
            @"arms": [[ROBArmRoutineCoordinator shared] capabilitySnapshot],
            @"recorded_clips": [[ROBArmImitationStore shared] summaries],
            @"show_paths": [[ROBShowMotionCoordinator shared] capabilitySnapshot],
            @"named_gestures": [ROBAmberGestureCatalog shared].approvedGestureNames,
            @"treads": @{@"tool": @"loiter_control", @"session_active": @(self.autonomyCoordinator.active),
                @"limits": @"Only an existing controller-authorized social_roam session, with Lidar and zone vetoes. Read status for session_id. No arbitrary motor speeds or measured distance completion."},
            @"neck": @{@"live_model_executor": @NO, @"command_state_known": @(self.serialBox.neckCommandStateKnown),
                @"limits": @"Use only rehearsed named show_paths via play_gesture. General look_at and measured neck shaft position are unavailable."},
            @"torso_yaw": @{@"live_model_executor": @NO, @"armed": @([ROBTorsoControlCenter shared].isArmed),
                @"detail": [ROBTorsoControlCenter shared].status,
                @"limits": @"Controller-driven camera-feedback velocity control only. Whole-body and arm collision integration is not validated."},
            @"lean": @{@"live_model_executor": @NO, @"limits": @"Reviewed neck posture presets exist; model-directed body lean is unavailable."}
        } : @{@"status": @"rejected", @"detail": @"robot_capabilities takes no arguments"};
        [robAI sendToolResponseWithCallID:call.callID name:call.name result:result];
        return;
    }
    NSString *showPath = [call.arguments[@"gesture"] isKindOfClass:NSString.class] ? call.arguments[@"gesture"] : nil;
    if ([call.name isEqualToString:@"robot_action"] && [call.arguments[@"action"] isEqual:@"play_gesture"] &&
        [showPath hasPrefix:@"show."]) {
        if ([self.localShowMotionCallID isEqualToString:call.callID]) { return; }
        if (self.localShowMotionCallID != nil || call.isStageOrigin || self.stageShowCoordinator.isRunning || self.pendingRobotActionRequests.count > 0 ||
            ![[NSSet setWithArray:call.arguments.allKeys] isEqualToSet:[NSSet setWithArray:@[@"action", @"gesture"]]]) {
            [robAI sendToolResponseWithCallID:call.callID name:call.name result:
                @{@"status": @"rejected", @"detail": @"Another action owns motion, or the show path arguments are invalid."}];
            return;
        }
        self.localShowMotionCallID = call.callID;
        __weak ROBMainViewController *weakSelf = self;
        [[ROBShowMotionCoordinator shared] performPath:showPath rehearsal:NO completion:^(NSDictionary *result) {
            if ([weakSelf.localShowMotionCallID isEqualToString:call.callID]) { weakSelf.localShowMotionCallID = nil; }
            [robAI sendToolResponseWithCallID:call.callID name:call.name result:result];
        }];
        return;
    }
    BOOL armTool = [call.name isEqualToString:@"arm_control"];
    BOOL pickTool = [call.name isEqualToString:@"robot_action"] &&
        [call.arguments[@"action"] isEqual:@"request_pick"];
    if (armTool || pickTool) {
        NSString *command = pickTool ? @"grab" : call.arguments[@"command"];
        // Stop stays immediate even during another operation or stage dialogue.
        if (armTool && ( [command isEqual:@"stop"] || [command isEqual:@"end_arm_session"] )) {
            if (self.stageShowCoordinator.isRunning) {
                [self.stageShowCoordinator cancelWithReason:@"Live model requested arm stop"];
            } else {
                [self applyPrioritySoftwareStopWithReason:@"Live model requested arm stop"];
            }
            (void)[[ROBAmberGestureExecutor shared] cancelCurrentGestureWithReason:@"Live model requested arm stop"];
            NSDictionary *result = [[ROBAmberGestureExecutor shared] requestPriorityHold];
            [robAI sendToolResponseWithCallID:call.callID name:call.name result:
                @{@"status": @"hold_requested", @"measured": @NO, @"detail": @"Local motion stopped; fresh measured-pose holds requested without activating inactive arms.", @"arm_result": result}];
            return;
        }
        NSString *object = call.arguments[@"object"] ?: call.arguments[@"target_id"] ?: @"";
        NSString *clip = call.arguments[@"clip_id"] ?: @"last";
        NSSet *allowed = [NSSet setWithArray:armTool ? @[@"command", @"object", @"clip_id"] : @[@"action", @"target_id"]];
        if (![command isKindOfClass:NSString.class] || ![object isKindOfClass:NSString.class] ||
            ![clip isKindOfClass:NSString.class] || clip.length > 36 ||
            ![[NSSet setWithArray:call.arguments.allKeys] isSubsetOfSet:allowed] || object.length > 160 ||
            ![@[@"prepare", @"grab", @"hold", @"relax", @"status", @"wave", @"teach", @"replay", @"left_wave", @"left_prepare", @"left_grip", @"left_release", @"left_relax", @"left_object_cycle", @"left_pick_place", @"left_recycle_can", @"left_search_workspace", @"left_check_hanging", @"arm_session", @"end_arm_session"] containsObject:command] ||
            (call.arguments[@"clip_id"] && ![command isEqual:@"replay"]) ||
            (call.arguments[@"object"] && ![@[@"grab", @"hold", @"teach"] containsObject:command])) {
            [robAI sendToolResponseWithCallID:call.callID name:call.name result:
                @{@"status": @"rejected", @"detail": @"Invalid arm command, object description or clip_id"}];
            return;
        }
        if ([command isEqualToString:@"status"]) {
            [robAI sendToolResponseWithCallID:call.callID name:call.name result:[[ROBArmRoutineCoordinator shared] capabilitySnapshot]];
            return;
        }
        if (call.isStageOrigin || self.stageShowCoordinator.isRunning || self.pendingRobotActionRequests.count > 0) {
            [robAI sendToolResponseWithCallID:call.callID name:call.name result:
                @{@"status": @"rejected", @"detail": @"Another physical action or stage show owns the robot"}];
            return;
        }
        if ([self.localArmRoutineCallID isEqualToString:call.callID]) { return; }
        // A model proposes intent; only the authenticated controller can grant
        // motion. No additional transcript-derived or desktop confirmation.
        if (self.localArmRoutineCallID != nil && ![command isEqualToString:@"relax"]) {
            [robAI sendToolResponseWithCallID:call.callID name:call.name result:
                @{@"status": @"busy", @"detail": [ROBArmRoutineCoordinator shared].status}];
            return;
        }
        self.localArmRoutineCallID = call.callID;
        NSString *target = [command isEqual:@"replay"] ? clip : object;
        __weak ROBMainViewController *weakSelf = self;
        [[ROBArmRoutineCoordinator shared] performCommand:command target:target completion:^(NSDictionary *result) {
            if ([weakSelf.localArmRoutineCallID isEqualToString:call.callID]) { weakSelf.localArmRoutineCallID = nil; }
            [robAI sendToolResponseWithCallID:call.callID name:call.name result:result];
        }];
        return;
    }
    if ([call.name isEqualToString:@"loiter_control"]) {
        NSDictionary *result;
        if (call.isStageOrigin || self.stageShowCoordinator.isRunning) {
            result = @{@"status": @"rejected", @"detail": @"Stage dialogue cannot control loiter motion"};
        } else {
            result = [self.autonomyCoordinator applyLoiterControl:call.arguments callID:call.callID];
        }
        [robAI sendToolResponseWithCallID:call.callID name:call.name result:result];
        return;
    }
    if (![call.name isEqualToString:@"robot_action"]) {
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"rejected",
                                       @"reason": @"Unsupported tool"
                                   }];
        return;
    }

    NSString *action = [call.arguments[@"action"] isKindOfClass:[NSString class]]
        ? call.arguments[@"action"] : nil;
    if (action.length == 0) {
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"rejected",
                                       @"reason": @"robot_action requires an action"
                                   }];
        return;
    }
    if ([action isEqualToString:@"run_startup_test"]) {
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"rejected",
                                       @"reason": @"run_startup_test is reserved for Cerebro's locally armed, controller-authorized one-shot workflow"
                                   }];
        return;
    }

    if ([action isEqualToString:@"stop_motion"]) {
        // Stop is a preemptive local safety lane. It does not wait behind the
        // controller ledger. The Amber executor only asks arms already in
        // verified position mode to hold their fresh measured pose; it never
        // activates an arm from this path.
        NSSet *stopArgumentKeys = [NSSet setWithArray:call.arguments.allKeys];
        BOOL stopHasOnlyAction = stopArgumentKeys.count == 1 &&
            [stopArgumentKeys containsObject:@"action"];
        if (self.stageShowCoordinator.isRunning) {
            [self.stageShowCoordinator cancelWithReason:@"Gemini requested stop_motion"];
        } else {
            [self applyPrioritySoftwareStopWithReason:@"Gemini requested stop_motion"];
        }
        (void)[[ROBAmberGestureExecutor shared]
            cancelCurrentGestureWithReason:@"Gemini requested stop_motion"];
        NSDictionary *armResult = [[ROBAmberGestureExecutor shared] requestPriorityHold];
        NSString *armStatus = armResult[@"arm_status"];
        if (armStatus == nil) {
            armStatus = @"unavailable";
        }
        NSString *stopDetail = stopHasOnlyAction
            ? @"Cerebro stopped local coordinators and requested a measured-pose hold for each Amber arm already verified in position mode."
            : @"Cerebro stopped local coordinators and requested a measured-pose hold for each Amber arm already verified in position mode. Unexpected stop_motion arguments were ignored and could not suppress the stop.";
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"partial",
                                       @"base_status": @"software_stopped",
                                       @"arm_status": armStatus,
                                       @"arm_result": armResult,
                                       @"detail": stopDetail
                                   }];
        return;
    }

    // Origin travels with the tool call even if the blocking queue releases it
    // after the stage cue has timed out or the show has stopped. Stage dialogue
    // is never an implicit motion authorization. Stop remains available through
    // the priority lane above.
    if (call.isStageOrigin) {
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"rejected",
                                       @"reason": @"Stage-originated dialogue cannot authorize physical robot actions"
                                   }];
        return;
    }

    // Continue to fail closed for uncorrelated calls while the deterministic
    // stage runner owns the performance, even if they came from another input.
    if (self.stageShowCoordinator.isRunning) {
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"rejected",
                                       @"reason": @"Physical-action tools are disabled while a stage show is running"
                                   }];
        return;
    }

    // All proposed arm gestures use the connected controller's approval flow,
    // including requests made while local debug authority is enabled.
    // Once the operator activates an autonomy session, the local coordinator
    // owns all bounded robot behavior without per-action controller prompts.
    // Unsupported physical actions fail honestly instead of being presented
    // as though a grasp or trajectory executor exists.
    if (self.autonomyCoordinator.active) {
        NSString *reason = [action isEqualToString:@"request_pick"]
            ? @"Picking is not enabled: the robot still needs calibrated camera-to-arm transforms, IK, collision checking, and joint feedback"
            : @"This action does not yet have a local deterministic executor in autonomy mode";
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"failed",
                                       @"detail": reason
                                   }];
        return;
    }

    // A duplicate delivery reuses its original call ID and request. This is an
    // idempotent retransmission, never a second physical operation.
    ROBRobotActionMessage *existingRequest = self.pendingRobotActionRequests[call.callID];
    if (existingRequest != nil) {
        [self sendRobotActionMessage:existingRequest];
        return;
    }

    // A Live-session reconnect must not erase the robot's physical blocking
    // boundary. Wait for the prior controller action (including a requested
    // cancellation) to reach a terminal state before admitting a new call ID.
    if (self.pendingRobotActionRequests.count > 0) {
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"rejected",
                                       @"reason": @"A previous robot action is still active or awaiting confirmed cancellation"
                                   }];
        return;
    }

    BOOL controllerIsFresh = self.robotActionControllerLastSeen != nil &&
        [[NSDate date] timeIntervalSinceDate:self.robotActionControllerLastSeen] < kRobotActionControllerFreshnessSeconds;
    BOOL controllerSupportsAction = [self.robotActionControllerCapabilities containsObject:action];
    if (!controllerIsFresh || !self.robotActionControllerAcceptsActions ||
        self.robotActionControllerID.length == 0 || !controllerSupportsAction) {
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"rejected",
                                       @"reason": @"No fresh ROBController session is accepting this action"
                                   }];
        return;
    }

    NSMutableDictionary *arguments = [call.arguments mutableCopy];
    [arguments removeObjectForKey:@"action"];
    ROBRobotActionMessage *request =
        [ROBRobotActionMessage actionRequestWithCallID:call.callID
                                                action:action
                                             arguments:arguments
                                              senderID:self.robotActionSenderID
                                           recipientID:self.robotActionControllerID
                                             expiresAt:[NSDate dateWithTimeIntervalSinceNow:kRobotActionApprovalLifetimeSeconds]];
    if (request.validationError.length > 0) {
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"rejected",
                                       @"reason": request.validationError
                                   }];
        return;
    }

    self.pendingRobotToolCalls[call.callID] = call;
    self.pendingRobotActionRequests[call.callID] = request;
    if (![self sendRobotActionMessage:request]) {
        [self.pendingRobotToolCalls removeObjectForKey:call.callID];
        [self.pendingRobotActionRequests removeObjectForKey:call.callID];
        [robAI sendToolResponseWithCallID:call.callID
                                     name:call.name
                                   result:@{
                                       @"status": @"failed",
                                       @"reason": @"Could not encode or send the ROBController request"
                                   }];
        return;
    }
    NSLog(@"Gemini action %@ (%@) is awaiting ROBController approval", action, call.callID);
}

- (void)robAI:(ROBAI *)robAI didCancelToolCallIDs:(NSArray<NSString *> *)callIDs
{
    [self.autonomyCoordinator cancelLoiterControlCalls:callIDs];
    for (NSString *callID in callIDs) {
        if ([self.localShowMotionCallID isEqualToString:callID]) {
            [[ROBShowMotionCoordinator shared] stop];
            self.localShowMotionCallID = nil;
            [robAI confirmToolCallCancellation:callID];
            continue;
        }
        if ([self.localArmRoutineCallID isEqualToString:callID]) {
            [[ROBArmRoutineCoordinator shared] cancelWithReason:@"The arm request was cancelled"];
            self.localArmRoutineCallID = nil;
            [robAI confirmToolCallCancellation:callID];
            continue;
        }
        if ([self.localAmberGestureCallID isEqualToString:callID]) {
            self.localAmberGestureCallID = nil;
            (void)[[ROBAmberGestureExecutor shared]
                cancelCurrentGestureWithReason:@"Gemini cancelled the Amber gesture"];
            [robAI confirmToolCallCancellation:callID];
            continue;
        }
        ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
        if (request == nil) {
            [robAI confirmToolCallCancellation:callID];
            continue;
        }

        [self.geminiCancellingRobotToolCallIDs addObject:callID];
        ROBRobotActionMessage *cancellation =
            [ROBRobotActionMessage actionCancelWithCallID:callID
                                                   reason:@"Gemini cancelled the tool call; stop or hold safely"
                                                 senderID:self.robotActionSenderID
                                              recipientID:request.recipientID];
        self.pendingRobotActionCancellations[callID] = cancellation;
        [self sendRobotActionMessage:cancellation];
        if ([self.controllerApprovedAmberGestureCallID isEqualToString:callID]) {
            [self cancelControllerApprovedAmberGestureCallID:callID
                                                       reason:@"Gemini cancelled the controller-approved Amber gesture; stop or hold safely"
                                                     timedOut:NO];
        }
    }
    NSLog(@"Forwarded Gemini robot-action cancellations: %@", callIDs);
}

#pragma mark - ROBController robot-action bridge

- (NSString *)robotActionStateString:(ROBRobotActionState)state
{
    switch (state) {
        case ROBRobotActionStatePending: return @"pending";
        case ROBRobotActionStateAccepted: return @"accepted";
        case ROBRobotActionStateExecuting: return @"executing";
        case ROBRobotActionStateCompleted: return @"completed";
        case ROBRobotActionStateRejected: return @"rejected";
        case ROBRobotActionStateCancelled: return @"cancelled";
        case ROBRobotActionStateFailed: return @"failed";
        case ROBRobotActionStateExpired: return @"expired";
        case ROBRobotActionStateNone: return @"none";
    }
}

- (BOOL)robotActionMessageIsAddressedToCerebro:(ROBRobotActionMessage *)message
{
    return message.recipientID.length == 0 || [message.recipientID isEqualToString:self.robotActionSenderID];
}

- (BOOL)sendRobotActionMessage:(ROBRobotActionMessage *)message
{
    NSData *archive = [ROBRobotActionWireCodec archiveMessage:message legacySender:self.robotActionSenderID];
    if (archive == nil || self.autoNetServer == nil) {
        return NO;
    }
    return [self.autoNetServer sendMessage:archive];
}

- (BOOL)robotActionControllerIsFreshForRequest:(ROBRobotActionMessage *)request
{
    if (request.recipientID.length == 0 ||
        ![request.recipientID isEqualToString:self.robotActionControllerID] ||
        !self.robotActionControllerAcceptsActions ||
        request.action.length == 0 ||
        ![self.robotActionControllerCapabilities containsObject:request.action] ||
        self.robotActionControllerLastSeen == nil) {
        return NO;
    }
    return [[NSDate date] timeIntervalSinceDate:self.robotActionControllerLastSeen] <
        kRobotActionControllerFreshnessSeconds;
}

- (void)finishControllerApprovedAmberGestureCallID:(NSString *)callID
                                             result:(NSDictionary *)result
{
    ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
    ROBAIRobotToolCall *call = self.pendingRobotToolCalls[callID];
    if (request == nil || ![request.action isEqualToString:@"play_gesture"]) {
        return;
    }
    if (self.controllerApprovedAmberGestureCallID.length > 0 &&
        ![self.controllerApprovedAmberGestureCallID isEqualToString:callID]) {
        return;
    }

    BOOL wasLocallyExecuting =
        [self.controllerApprovedAmberGestureCallID isEqualToString:callID];
    BOOL timedOut = wasLocallyExecuting &&
        [self.timedOutRobotToolCallIDs containsObject:callID];
    BOOL geminiCancelled = [self.geminiCancellingRobotToolCallIDs containsObject:callID];
    NSMutableDictionary *finalResult = [NSMutableDictionary dictionaryWithDictionary:result ?: @{}];
    NSString *reportedStatus = [finalResult[@"status"] isKindOfClass:[NSString class]]
        ? finalResult[@"status"] : @"failed";
    ROBRobotActionState terminalState = ROBRobotActionStateFailed;
    if (timedOut) {
        finalResult[@"detail"] = @"The controller-approved Amber gesture exceeded its execution deadline and a measured-pose hold was requested.";
        terminalState = ROBRobotActionStateExpired;
    } else if ([reportedStatus isEqualToString:@"completed"]) {
        terminalState = ROBRobotActionStateCompleted;
    } else if ([reportedStatus isEqualToString:@"rejected"]) {
        terminalState = ROBRobotActionStateRejected;
    } else if ([reportedStatus isEqualToString:@"cancelled"]) {
        terminalState = ROBRobotActionStateCancelled;
    } else if ([reportedStatus isEqualToString:@"expired"]) {
        terminalState = ROBRobotActionStateExpired;
    }
    finalResult[@"status"] = [self robotActionStateString:terminalState];
    finalResult[@"execution_owner"] = @"Cerebro";
    finalResult[@"authorization"] = @"controller_approved_one_shot";
    NSString *detail = [finalResult[@"detail"] isKindOfClass:[NSString class]]
        ? finalResult[@"detail"] : @"Cerebro's supervised Amber gesture executor reached a terminal state.";

    // Clear every local ownership record before sending callbacks. A duplicate
    // executor callback or replayed controller packet then has no request to
    // complete and cannot produce a second physical operation or tool result.
    if ([self.controllerApprovedAmberGestureCallID isEqualToString:callID]) {
        self.controllerApprovedAmberGestureCallID = nil;
        self.controllerApprovedAmberGestureExecutingStatus = nil;
    }
    [self.pendingRobotToolCalls removeObjectForKey:callID];
    [self.pendingRobotActionRequests removeObjectForKey:callID];
    [self.pendingRobotActionCancellations removeObjectForKey:callID];
    [self.robotActionExecutionDeadlines removeObjectForKey:callID];
    [self.timedOutRobotToolCallIDs removeObject:callID];
    [self.geminiCancellingRobotToolCallIDs removeObject:callID];

    ROBRobotActionMessage *terminal = [ROBRobotActionMessage
        actionStatusWithCallID:callID
                        state:terminalState
                       detail:detail
                       result:finalResult
                     senderID:self.robotActionSenderID
                  recipientID:request.recipientID];
    [self sendRobotActionMessage:terminal];

    if (call == nil) {
        NSLog(@"Controller-approved Amber gesture %@ finished after its Gemini call was released", callID);
    } else if (geminiCancelled) {
        [self.robAI confirmToolCallCancellation:callID];
    } else {
        [self.robAI sendToolResponseWithCallID:callID name:call.name result:finalResult];
    }
}

- (void)cancelControllerApprovedAmberGestureCallID:(NSString *)callID
                                             reason:(NSString *)reason
                                           timedOut:(BOOL)timedOut
{
    if (![self.controllerApprovedAmberGestureCallID isEqualToString:callID]) {
        return;
    }
    ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
    if (request == nil) {
        return;
    }
    if (timedOut) {
        [self.timedOutRobotToolCallIDs addObject:callID];
    }
    ROBRobotActionMessage *cancellation = self.pendingRobotActionCancellations[callID];
    if (cancellation == nil) {
        cancellation = [ROBRobotActionMessage actionCancelWithCallID:callID
                                                               reason:reason
                                                             senderID:self.robotActionSenderID
                                                          recipientID:request.recipientID];
        self.pendingRobotActionCancellations[callID] = cancellation;
    }
    [self sendRobotActionMessage:cancellation];

    NSDictionary *holdResult = [[ROBAmberGestureExecutor shared]
        cancelCurrentGestureWithReason:reason];
    if ([self.controllerApprovedAmberGestureCallID isEqualToString:callID]) {
        // Defensive fallback for an inconsistent executor state. The normal
        // cancellation path invokes the run completion synchronously.
        [self finishControllerApprovedAmberGestureCallID:callID
                                                   result:@{
                                                       @"status": timedOut ? @"expired" : @"cancelled",
                                                       @"detail": reason,
                                                       @"arm_result": holdResult ?: @{}
                                                   }];
    }
}

- (void)startControllerApprovedAmberGestureForRequest:(ROBRobotActionMessage *)request
                                                 call:(ROBAIRobotToolCall *)call
{
    NSString *callID = request.callID;
    if (callID.length == 0 || call == nil ||
        self.pendingRobotActionRequests[callID] != request ||
        self.pendingRobotToolCalls[callID] != call) {
        return;
    }
    if (request.isExpired) {
        [self finishControllerApprovedAmberGestureCallID:callID
                                                   result:@{
                                                       @"status": @"expired",
                                                       @"detail": @"ROBController approval arrived after the play_gesture deadline; no arm trajectory was submitted."
                                                   }];
        return;
    }
    if (self.pendingRobotActionCancellations[callID] != nil) {
        [self finishControllerApprovedAmberGestureCallID:callID
                                                   result:@{
                                                       @"status": @"cancelled",
                                                       @"detail": @"The play_gesture call was cancelled before Cerebro could submit an arm trajectory."
                                                   }];
        return;
    }
    if (![self robotActionControllerIsFreshForRequest:request]) {
        [self finishControllerApprovedAmberGestureCallID:callID
                                                   result:@{
                                                       @"status": @"rejected",
                                                       @"detail": @"The accepting ROBController is no longer the fresh, current action console; no arm trajectory was submitted."
                                                   }];
        return;
    }
    if (self.controllerApprovedAmberGestureCallID.length > 0) {
        [self finishControllerApprovedAmberGestureCallID:callID
                                                   result:@{
                                                       @"status": @"failed",
                                                       @"detail": @"Another controller-approved Amber gesture still owns the executor."
                                                   }];
        return;
    }
    NSString *gesture = [request.arguments[@"gesture"] isKindOfClass:[NSString class]]
        ? request.arguments[@"gesture"] : nil;
    if (gesture.length == 0) {
        [self finishControllerApprovedAmberGestureCallID:callID
                                                   result:@{
                                                       @"status": @"rejected",
                                                       @"detail": @"The approved action did not contain a valid immutable gesture name."
                                                   }];
        return;
    }

    self.robotActionExecutionDeadlines[callID] =
        [NSDate dateWithTimeIntervalSinceNow:kRobotActionExecutionLifetimeSeconds];
    self.controllerApprovedAmberGestureCallID = callID;
    self.controllerApprovedAmberGestureExecutingStatus = [ROBRobotActionMessage
        actionStatusWithCallID:callID
                        state:ROBRobotActionStateExecuting
                       detail:@"Cerebro is executing the controller-approved immutable Amber gesture and awaiting measured completion."
                       result:@{
                           @"gesture": gesture,
                           @"execution_owner": @"Cerebro",
                           @"authorization": @"controller_approved_one_shot"
                       }
                     senderID:self.robotActionSenderID
                  recipientID:request.recipientID];

    __weak ROBMainViewController *weakSelf = self;
    [[ROBAmberGestureExecutor shared]
        executeControllerApprovedGesture:gesture
        completion:^(NSDictionary *result) {
            ROBMainViewController *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            [strongSelf finishControllerApprovedAmberGestureCallID:callID result:result];
        }];

    if (![self.controllerApprovedAmberGestureCallID isEqualToString:callID]) {
        return;
    }
    if (![self sendRobotActionMessage:self.controllerApprovedAmberGestureExecutingStatus]) {
        [self cancelControllerApprovedAmberGestureCallID:callID
                                                   reason:@"The accepting ROBController disconnected before Cerebro could report execution; hold safely."
                                                 timedOut:NO];
    }
}

- (void)requestArmedHeadlessLiveStartupIfReady
{
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"ROBPassiveHardwareStartup"]) return;
    ROBHeadlessLiveStartupAuthorization *authorization =
        [ROBHeadlessLiveStartupAuthorization shared];
    if (!authorization.isArmed || self.runtimeIsShuttingDown ||
        self.pendingRobotActionRequests.count > 0 ||
        self.stageShowCoordinator.isRunning ||
        [ROBAmberGestureExecutor shared].isExecuting) {
        return;
    }

    NSString *gesture = authorization.gestureName;
    BOOL controllerIsFresh = self.robotActionControllerLastSeen != nil &&
        [[NSDate date] timeIntervalSinceDate:self.robotActionControllerLastSeen] <
            kRobotActionControllerFreshnessSeconds;
    if (gesture.length == 0 || !controllerIsFresh ||
        !self.robotActionControllerAcceptsActions ||
        self.robotActionControllerID.length == 0 ||
        ![self.robotActionControllerCapabilities containsObject:@"run_startup_test"]) {
        return;
    }

    NSDictionary *preflight = [[ROBAmberGestureExecutor shared]
        preflightLocallyConfirmedGesture:gesture];
    NSArray *arms = [preflight[@"arms"] isKindOfClass:NSArray.class]
        ? preflight[@"arms"] : @[];
    BOOL coversBothArms = [[NSSet setWithArray:arms]
        isEqualToSet:[NSSet setWithArray:@[@"left", @"right"]]];
    if (![preflight[@"status"] isEqualToString:@"ready"] || !coversBothArms) {
        NSString *detail = [preflight[@"detail"] isKindOfClass:NSString.class]
            ? preflight[@"detail"]
            : @"The selected gesture is not a ready two-arm Amber gesture.";
        [authorization updateStatus:[NSString stringWithFormat:
            @"Remote startup remains armed but hardware preflight is blocked: %@", detail]];
        return;
    }

    NSString *callID = [NSString stringWithFormat:@"headless-startup:%@",
                        NSUUID.UUID.UUIDString];
    ROBRobotActionMessage *request = [ROBRobotActionMessage
        actionRequestWithCallID:callID
                         action:@"run_startup_test"
                      arguments:@{@"gesture": gesture}
                       senderID:self.robotActionSenderID
                    recipientID:self.robotActionControllerID
                      expiresAt:[NSDate dateWithTimeIntervalSinceNow:
                          kRobotActionApprovalLifetimeSeconds]];
    if (request.validationError.length > 0) {
        [authorization updateStatus:[NSString stringWithFormat:
            @"Remote startup request failed validation: %@", request.validationError]];
        return;
    }

    self.controllerApprovedLiveStartupCallID = callID;
    self.pendingRobotActionRequests[callID] = request;
    if (![self sendRobotActionMessage:request]) {
        self.controllerApprovedLiveStartupCallID = nil;
        [self.pendingRobotActionRequests removeObjectForKey:callID];
        [authorization updateStatus:
            @"Could not send the remote startup request; the one-shot latch remains armed."];
        return;
    }

    if (![authorization consumeIfGestureNameMatches:gesture]) {
        // The persisted latch changed while this request was being assembled.
        // Cancel the exact request and never permit it to become authority.
        ROBRobotActionMessage *cancellation = [ROBRobotActionMessage
            actionCancelWithCallID:callID
                            reason:@"Remote startup arming changed before request submission"
                          senderID:self.robotActionSenderID
                       recipientID:request.recipientID];
        self.pendingRobotActionCancellations[callID] = cancellation;
        [self sendRobotActionMessage:cancellation];
        return;
    }
    NSLog(@"Monitorless live startup %@ is awaiting controller approval", callID);
}

- (void)finishControllerApprovedLiveStartupCallID:(NSString *)callID
                                             state:(ROBRobotActionState)state
                                            detail:(NSString *)detail
{
    ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
    if (request == nil || ![request.action isEqualToString:@"run_startup_test"] ||
        ![self.controllerApprovedLiveStartupCallID isEqualToString:callID]) {
        return;
    }
    NSString *gesture = [request.arguments[@"gesture"] isKindOfClass:NSString.class]
        ? request.arguments[@"gesture"] : @"";
    BOOL completed = state == ROBRobotActionStateCompleted;
    NSDictionary *result = @{
        @"status": [self robotActionStateString:state],
        @"gesture": gesture,
        @"arms": @[@"left", @"right"],
        @"measured": @(completed),
        @"execution_owner": @"Cerebro",
        @"authorization": @"controller_approved_one_shot"
    };

    self.controllerApprovedLiveStartupCallID = nil;
    self.controllerApprovedLiveStartupExecutingStatus = nil;
    [self.pendingRobotActionRequests removeObjectForKey:callID];
    [self.pendingRobotActionCancellations removeObjectForKey:callID];
    [self.robotActionExecutionDeadlines removeObjectForKey:callID];
    [self.timedOutRobotToolCallIDs removeObject:callID];

    ROBRobotActionMessage *terminal = [ROBRobotActionMessage
        actionStatusWithCallID:callID
                        state:state
                       detail:detail
                       result:result
                     senderID:self.robotActionSenderID
                  recipientID:request.recipientID];
    [self sendRobotActionMessage:terminal];
    [[ROBHeadlessLiveStartupAuthorization shared]
        updateStatus:[NSString stringWithFormat:@"Remote startup %@: %@",
                      [self robotActionStateString:state], detail]];
}

- (void)cancelControllerApprovedLiveStartupCallID:(NSString *)callID
                                             reason:(NSString *)reason
                                           timedOut:(BOOL)timedOut
{
    if (![self.controllerApprovedLiveStartupCallID isEqualToString:callID]) {
        return;
    }
    ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
    if (request == nil) {
        return;
    }
    if (timedOut) {
        [self.timedOutRobotToolCallIDs addObject:callID];
    }
    ROBRobotActionMessage *cancellation = self.pendingRobotActionCancellations[callID];
    if (cancellation == nil) {
        cancellation = [ROBRobotActionMessage
            actionCancelWithCallID:callID
                            reason:reason
                          senderID:self.robotActionSenderID
                       recipientID:request.recipientID];
        self.pendingRobotActionCancellations[callID] = cancellation;
    }
    [self sendRobotActionMessage:cancellation];

    if (self.stageShowCoordinator.isRunning &&
        self.stageShowCoordinator.liveStartupIsControllerAuthorized) {
        [self.stageShowCoordinator cancelWithReason:reason];
        return;
    }
    (void)[[ROBAmberGestureExecutor shared] cancelCurrentGestureWithReason:reason];
    (void)[[ROBAmberGestureExecutor shared] requestPriorityHold];
    [self finishControllerApprovedLiveStartupCallID:callID
                                              state:(timedOut
                                                  ? ROBRobotActionStateExpired
                                                  : ROBRobotActionStateCancelled)
                                             detail:reason];
}

- (void)startControllerApprovedLiveStartupForRequest:(ROBRobotActionMessage *)request
{
    NSString *callID = request.callID;
    if (callID.length == 0 ||
        ![self.controllerApprovedLiveStartupCallID isEqualToString:callID] ||
        self.pendingRobotActionRequests[callID] != request) {
        return;
    }
    if (request.isExpired) {
        [self finishControllerApprovedLiveStartupCallID:callID
                                                  state:ROBRobotActionStateExpired
                                                 detail:@"Controller approval arrived after the startup deadline; no motion was submitted."];
        return;
    }
    if (self.pendingRobotActionCancellations[callID] != nil) {
        [self finishControllerApprovedLiveStartupCallID:callID
                                                  state:ROBRobotActionStateCancelled
                                                 detail:@"The startup request was cancelled before any motion was submitted."];
        return;
    }
    if (![self robotActionControllerIsFreshForRequest:request]) {
        [self finishControllerApprovedLiveStartupCallID:callID
                                                  state:ROBRobotActionStateRejected
                                                 detail:@"The approving controller is no longer fresh and current; no motion was submitted."];
        return;
    }
    if (self.stageShowCoordinator.isRunning || [ROBAmberGestureExecutor shared].isExecuting) {
        [self finishControllerApprovedLiveStartupCallID:callID
                                                  state:ROBRobotActionStateFailed
                                                 detail:@"Another show or Amber gesture already owns physical execution."];
        return;
    }

    NSString *gesture = [request.arguments[@"gesture"] isKindOfClass:NSString.class]
        ? request.arguments[@"gesture"] : nil;
    NSDictionary *preflight = gesture.length > 0
        ? [[ROBAmberGestureExecutor shared] preflightLocallyConfirmedGesture:gesture]
        : @{};
    NSArray *arms = [preflight[@"arms"] isKindOfClass:NSArray.class]
        ? preflight[@"arms"] : @[];
    BOOL coversBothArms = [[NSSet setWithArray:arms]
        isEqualToSet:[NSSet setWithArray:@[@"left", @"right"]]];
    if (![preflight[@"status"] isEqualToString:@"ready"] || !coversBothArms) {
        NSString *failure = [preflight[@"detail"] isKindOfClass:NSString.class]
            ? preflight[@"detail"]
            : @"The approved startup gesture failed its final two-arm preflight.";
        [self finishControllerApprovedLiveStartupCallID:callID
                                                  state:ROBRobotActionStateRejected
                                                 detail:failure];
        return;
    }

    self.robotActionExecutionDeadlines[callID] =
        [NSDate dateWithTimeIntervalSinceNow:kRobotActionExecutionLifetimeSeconds];
    self.controllerApprovedLiveStartupExecutingStatus = [ROBRobotActionMessage
        actionStatusWithCallID:callID
                        state:ROBRobotActionStateExecuting
                       detail:@"Cerebro owns the fixed startup sequence and will report terminal state only after measured two-arm completion or a safe stop."
                       result:@{
                           @"gesture": gesture,
                           @"execution_owner": @"Cerebro",
                           @"authorization": @"controller_approved_one_shot"
                       }
                     senderID:self.robotActionSenderID
                  recipientID:request.recipientID];

    NSError *error = nil;
    if (![self.stageShowCoordinator
            startControllerAuthorizedLiveStartupTestWithGestureName:gesture
                                                              error:&error]) {
        [self finishControllerApprovedLiveStartupCallID:callID
                                                  state:ROBRobotActionStateFailed
                                                 detail:error.localizedDescription
                                                     ?: @"The fixed controller-authorized startup sequence could not start."];
        return;
    }
    [self sendRobotActionMessage:self.controllerApprovedLiveStartupExecutingStatus];
    [[ROBHeadlessLiveStartupAuthorization shared]
        updateStatus:[NSString stringWithFormat:
            @"Controller approved %@; fixed LIVE startup is executing.", gesture]];
}

- (void)stageShowStateDidChange:(NSNotification *)notification
{
    if (notification.object != self.stageShowCoordinator ||
        self.controllerApprovedLiveStartupCallID.length == 0) {
        return;
    }
    NSString *state = [notification.userInfo[@"state"] isKindOfClass:NSString.class]
        ? notification.userInfo[@"state"] : self.stageShowCoordinator.state;
    NSString *detail = [notification.userInfo[@"detail"] isKindOfClass:NSString.class]
        ? notification.userInfo[@"detail"] : self.stageShowCoordinator.detail;
    if ([state isEqualToString:@"completed"]) {
        [self finishControllerApprovedLiveStartupCallID:self.controllerApprovedLiveStartupCallID
                                                  state:ROBRobotActionStateCompleted
                                                 detail:@"The controller-authorized LIVE startup passed with measured completion on both Amber arms."];
    } else if ([state isEqualToString:@"failed"]) {
        [self finishControllerApprovedLiveStartupCallID:self.controllerApprovedLiveStartupCallID
                                                  state:ROBRobotActionStateFailed
                                                 detail:detail];
    } else if ([state isEqualToString:@"cancelled"]) {
        BOOL timedOut = [self.timedOutRobotToolCallIDs
            containsObject:self.controllerApprovedLiveStartupCallID];
        [self finishControllerApprovedLiveStartupCallID:self.controllerApprovedLiveStartupCallID
                                                  state:(timedOut
                                                      ? ROBRobotActionStateExpired
                                                      : ROBRobotActionStateCancelled)
                                                 detail:detail];
    }
}

- (void)headlessLiveStartupStopRequested:(NSNotification *)notification
{
    NSString *callID = self.controllerApprovedLiveStartupCallID;
    if (callID.length == 0) {
        return;
    }
    NSString *reason = [notification.userInfo[@"reason"] isKindOfClass:NSString.class]
        ? notification.userInfo[@"reason"]
        : @"STOP + HOLD requested; stop and hold safely";
    if (self.controllerApprovedLiveStartupExecutingStatus != nil) {
        [self cancelControllerApprovedLiveStartupCallID:callID
                                                  reason:reason
                                                timedOut:NO];
        return;
    }
    ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
    if (request != nil) {
        ROBRobotActionMessage *cancellation = [ROBRobotActionMessage
            actionCancelWithCallID:callID
                            reason:reason
                          senderID:self.robotActionSenderID
                       recipientID:request.recipientID];
        [self sendRobotActionMessage:cancellation];
        [self finishControllerApprovedLiveStartupCallID:callID
                                                  state:ROBRobotActionStateCancelled
                                                 detail:reason];
    }
}

- (void)handleRobotActionMessage:(ROBRobotActionMessage *)message
{
    if (![self robotActionMessageIsAddressedToCerebro:message]) {
        return;
    }

    if (message.kind == ROBRobotActionMessageKindControllerHello) {
        BOOL currentControllerIsFresh = self.robotActionControllerLastSeen != nil &&
            [[NSDate date] timeIntervalSinceDate:self.robotActionControllerLastSeen] < kRobotActionControllerFreshnessSeconds;
        BOOL isCurrentController = [message.senderID isEqualToString:self.robotActionControllerID];
        if (self.robotActionControllerID.length == 0 || !currentControllerIsFresh || isCurrentController) {
            self.robotActionControllerID = message.senderID;
            self.robotActionControllerLastSeen = [NSDate date];
            self.robotActionControllerAcceptsActions = message.acceptsActions;
            self.robotActionControllerCapabilities = message.capabilities;
        }
        return;
    }

    if (message.callID.length == 0) {
        return;
    }

    // Bind every status/cancellation to the controller that received this
    // exact call. The selected controller may legitimately change while an
    // older call is waiting for a physical terminal result, and receipt of
    // this packet is itself fresh evidence from that original controller.
    // The v2 transport authenticates the operator role, but this application
    // sender string remains self-reported. Treat it as correlation, not as the
    // transport identity used by the server's authorization registry.
    ROBRobotActionMessage *request = self.pendingRobotActionRequests[message.callID];
    ROBAIRobotToolCall *call = self.pendingRobotToolCalls[message.callID];
    BOOL senderMatchesRequest = request.recipientID.length > 0 &&
        [message.senderID isEqualToString:request.recipientID];
    BOOL isHeadlessLiveStartup =
        [self.controllerApprovedLiveStartupCallID isEqualToString:message.callID] &&
        [request.action isEqualToString:@"run_startup_test"];
    if (request == nil || (!isHeadlessLiveStartup && call == nil) || !senderMatchesRequest) {
        return;
    }

    if (isHeadlessLiveStartup) {
        BOOL isExecuting = self.controllerApprovedLiveStartupExecutingStatus != nil;
        if (message.kind == ROBRobotActionMessageKindActionCancel) {
            [self cancelControllerApprovedLiveStartupCallID:message.callID
                                                      reason:message.detail.length > 0
                                                          ? message.detail
                                                          : @"Controller cancelled the LIVE startup; stop and hold safely"
                                                    timedOut:NO];
            return;
        }
        if (message.kind != ROBRobotActionMessageKindActionStatus) {
            return;
        }
        if (message.state == ROBRobotActionStateAccepted) {
            if (isExecuting) {
                // Approval replay after packet loss: report the existing run,
                // never create a second startup sequence.
                [self sendRobotActionMessage:self.controllerApprovedLiveStartupExecutingStatus];
            } else {
                [self startControllerApprovedLiveStartupForRequest:request];
            }
            return;
        }
        if (message.isTerminal) {
            if (isExecuting) {
                NSString *reason = [NSString stringWithFormat:
                    @"Controller reported %@ during LIVE startup; stop and hold safely",
                    [self robotActionStateString:message.state]];
                [self cancelControllerApprovedLiveStartupCallID:message.callID
                                                          reason:reason
                                                        timedOut:(message.state == ROBRobotActionStateExpired)];
            } else {
                ROBRobotActionState terminalState =
                    [self.timedOutRobotToolCallIDs containsObject:message.callID]
                        ? ROBRobotActionStateExpired
                        : message.state;
                [self finishControllerApprovedLiveStartupCallID:message.callID
                                                          state:terminalState
                                                         detail:message.detail.length > 0
                                                             ? message.detail
                                                             : @"The controller closed the startup request before execution."];
            }
            return;
        }
        if (message.state == ROBRobotActionStateExecuting ||
            message.state == ROBRobotActionStateCompleted) {
            [self finishControllerApprovedLiveStartupCallID:message.callID
                                                      state:ROBRobotActionStateFailed
                                                     detail:@"The controller must send one Accepted decision and let Cerebro own the fixed startup run and measured completion."];
        }
        return;
    }

    BOOL isControllerExecutableGesture = [request.action isEqualToString:@"play_gesture"];
    BOOL isLocallyExecutingGesture = isControllerExecutableGesture &&
        [self.controllerApprovedAmberGestureCallID isEqualToString:message.callID];
    if (isLocallyExecutingGesture) {
        if (message.kind == ROBRobotActionMessageKindActionCancel) {
            [self cancelControllerApprovedAmberGestureCallID:message.callID
                                                       reason:message.detail.length > 0
                                                           ? message.detail
                                                           : @"ROBController cancelled the approved Amber gesture; stop or hold safely"
                                                     timedOut:NO];
            return;
        }
        if (message.kind != ROBRobotActionMessageKindActionStatus) {
            return;
        }
        if (message.state == ROBRobotActionStateAccepted) {
            // An immutable approval may be replayed after packet loss. Report
            // the existing execution; never enter the executor a second time.
            if (self.controllerApprovedAmberGestureExecutingStatus != nil) {
                [self sendRobotActionMessage:self.controllerApprovedAmberGestureExecutingStatus];
            }
            return;
        }
        if (message.isTerminal) {
            // Once accepted, Cerebro owns physical completion. A controller
            // terminal packet is treated as a stop request, never as evidence
            // that the measured arm target or hold was reached.
            NSString *reason = [NSString stringWithFormat:
                @"ROBController reported %@ while Cerebro owned Amber execution; stop or hold safely",
                [self robotActionStateString:message.state]];
            [self cancelControllerApprovedAmberGestureCallID:message.callID
                                                       reason:reason
                                                     timedOut:NO];
            return;
        }
        NSLog(@"Ignored controller-owned %@ status for locally executing play_gesture %@",
              [self robotActionStateString:message.state], message.callID);
        return;
    }

    if (isControllerExecutableGesture &&
        message.kind == ROBRobotActionMessageKindActionStatus) {
        if (message.state == ROBRobotActionStateAccepted) {
            [self startControllerApprovedAmberGestureForRequest:request call:call];
            return;
        }
        if (message.state == ROBRobotActionStateExecuting ||
            message.state == ROBRobotActionStateCompleted) {
            // ROBController approves this action but does not execute it. Do not
            // let a premature remote lifecycle status stand in for Cerebro's
            // gateway ACK and measured completion checks.
            [self finishControllerApprovedAmberGestureCallID:message.callID
                                                       result:@{
                                                           @"status": @"failed",
                                                           @"detail": @"ROBController must explicitly accept play_gesture and let Cerebro own execution and measured completion. No arm trajectory was submitted."
                                                       }];
            return;
        }
    }

    // Only an explicit terminal status can acknowledge physical disposition.
    // A peer-originated cancellation is merely a request and must never free
    // Gemini's blocking action slot.
    if (message.kind != ROBRobotActionMessageKindActionStatus) {
        return;
    }

    if ((message.state == ROBRobotActionStateAccepted || message.state == ROBRobotActionStateExecuting) &&
        self.robotActionExecutionDeadlines[message.callID] == nil) {
        if (request.isExpired) {
            ROBRobotActionMessage *cancellation = self.pendingRobotActionCancellations[message.callID];
            if (cancellation == nil) {
                cancellation = [ROBRobotActionMessage
                    actionCancelWithCallID:message.callID
                                    reason:@"Approval arrived after its deadline; stop or hold safely"
                                  senderID:self.robotActionSenderID
                               recipientID:request.recipientID];
                self.pendingRobotActionCancellations[message.callID] = cancellation;
            }
            [self.timedOutRobotToolCallIDs addObject:message.callID];
            [self sendRobotActionMessage:cancellation];
            return;
        }
        self.robotActionExecutionDeadlines[message.callID] =
            [NSDate dateWithTimeIntervalSinceNow:kRobotActionExecutionLifetimeSeconds];
    }

    if (!message.isTerminal) {
        NSLog(@"ROBController action %@ is %@: %@",
              message.callID, [self robotActionStateString:message.state],
              message.detail.length > 0 ? message.detail : @"");
        return;
    }

    [self.pendingRobotToolCalls removeObjectForKey:message.callID];
    [self.pendingRobotActionRequests removeObjectForKey:message.callID];
    [self.pendingRobotActionCancellations removeObjectForKey:message.callID];
    [self.robotActionExecutionDeadlines removeObjectForKey:message.callID];

    if ([self.geminiCancellingRobotToolCallIDs containsObject:message.callID]) {
        [self.geminiCancellingRobotToolCallIDs removeObject:message.callID];
        [self.timedOutRobotToolCallIDs removeObject:message.callID];
        // The controller's terminal cancellation is the acknowledgement that
        // releases the blocking Gemini tool slot.
        [self.robAI confirmToolCallCancellation:message.callID];
        return;
    }

    NSDictionary *messageResult = message.result != nil ? message.result : @{};
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:messageResult];
    result[@"status"] = [self robotActionStateString:message.state];
    result[@"controller_id"] = message.senderID;
    if (message.detail.length > 0) {
        result[@"detail"] = message.detail;
    }
    if ([self.timedOutRobotToolCallIDs containsObject:message.callID]) {
        [self.timedOutRobotToolCallIDs removeObject:message.callID];
        result[@"status"] = @"expired";
        result[@"detail"] = @"The approved action exceeded its deadline and ROBController confirmed cancellation";
    }
    [self.robAI sendToolResponseWithCallID:message.callID name:call.name result:result];
}

- (void)updatePersonTrackingUprightRestAtUptime:(NSTimeInterval)now
{
    if ([ROBArmRoutineCoordinator shared].ownsPhysicalMotion) { return; }
    if (!ROBPersonTrackingAutomaticPostureChangesEnabledFromDefaults(
            NSUserDefaults.standardUserDefaults)) {
        return;
    }
    if (self.copilotCameraSession || [ROBLocalAgentBridge shared].cameraHoldActive) return;
    if (!self.personHeadTrackingEnabled || !self.personTrackingUprightPostureActive || self.serialBox == nil) {
        return;
    }
    if (!self.serialBox.lowerNeckTiltCommandKnown
        || self.serialBox.commandedLowerNeckTiltTarget
            != ROBNeckSafetyUprightLowerTarget) {
        // A manual or other authorized posture change already left the
        // tracking-upright pose, so it owns the resulting rest posture.
        self.personTrackingUprightPostureActive = NO;
        return;
    }
    if (self.lastPersonTrackingUpdateUptime <= 0
        || now - self.lastPersonTrackingUpdateUptime
            < kROBPersonTrackingUprightRestSeconds
        || self.serialBox.personTrackingUprightTransitionActive
        || self.serialBox.safeNeckStartupInProgress) {
        return;
    }

    ROBNeckCommandDisposition disposition =
        [self.serialBox requestPersonTrackingLeanForwardRest];
    if (disposition == ROBNeckCommandDispositionHeldForSafety) {
        return;
    }
    self.personTrackingUprightPostureActive = NO;
    if (disposition == ROBNeckCommandDispositionRejected) {
        NSLog(
            @"Person tracking idle lean-forward rest rejected: %@",
            self.serialBox.neckCommandSafetyStatus
        );
        return;
    }
    self.lastPersonTrackingUpdateUptime = 0;
    self.personTrackingFilterInitialized = NO;
    self.personTrackingUpperBaselineTarget = 0;
    self.personTrackingSourceID = nil;
    NSLog(
        @"Person tracking was idle for %.0f seconds; returning through the safe centered lean-forward sequence",
        kROBPersonTrackingUprightRestSeconds
    );
}

- (void)updatePersonTrackingAttentionAtUptime:(NSTimeInterval)now
{
    if (self.copilotCameraSession || [ROBLocalAgentBridge shared].cameraHoldActive) return;
    if (self.serialBox == nil
        || !ROBPersonTrackingAutomaticPostureChangesEnabledFromDefaults(
            NSUserDefaults.standardUserDefaults)
        || !self.personHeadTrackingEnabled) {
        self.personTrackingLostSinceUptime = 0;
        return;
    }
    if (!self.personTrackingHasAcquiredSubject) return;
    BOOL mainFaceIsFresh = self.lastFaceTrackingObservationUptime > 0
        && now - self.lastFaceTrackingObservationUptime
            <= kROBPersonTrackingFaceFreshnessSeconds;
    BOOL mainPoseIsFresh = self.lastMainPoseTrackingObservationUptime > 0
        && now - self.lastMainPoseTrackingObservationUptime
            <= kROBPersonTrackingMainPoseFreshnessSeconds;
    BOOL panoramicPoseIsFresh = self.lastInstaPoseTrackingObservationUptime > 0
        && now - self.lastInstaPoseTrackingObservationUptime
            <= kROBPersonTrackingInstaPoseFreshnessSeconds;
    if (mainFaceIsFresh || mainPoseIsFresh || panoramicPoseIsFresh) {
        self.personTrackingLostSinceUptime = 0;
        return;
    }
    if (self.personTrackingLostSinceUptime <= 0) {
        self.personTrackingLostSinceUptime = now;
        return;
    }
    if (now - self.personTrackingLostSinceUptime
            < kROBPersonTrackingAttentionReturnSeconds
        || now - self.lastPersonTrackingAttentionReturnUptime
            < kROBPersonTrackingAttentionReturnSeconds
        || self.serialBox.personTrackingUprightTransitionActive
        || self.serialBox.personTrackingPostureSequenceActive
        || self.serialBox.safeNeckStartupInProgress) {
        return;
    }

    ROBNeckCommandDisposition disposition = [self.serialBox
        requestPersonTrackingPostureSequence:@[@"upright", @"lean_forward"]];
    if (disposition == ROBNeckCommandDispositionAppliedCommand
        || self.serialBox.personTrackingPostureSequenceActive) {
        self.lastPersonTrackingAttentionReturnUptime = now;
        self.personTrackingLostSinceUptime = now;
        self.personTrackingHasAcquiredSubject = NO;
        self.personTrackingFilterInitialized = NO;
        self.personTrackingUpperBaselineTarget = 0;
        self.personTrackingSourceID = nil;
        self.personTrackingUprightPostureActive = NO;
        NSLog(
            @"Person tracking attention expired after %.0f seconds without a main or panoramic human pose; returning to the centered forward search pose",
            kROBPersonTrackingAttentionReturnSeconds
        );
    }
}

- (void)creditAllocationEnded:(NSNotification *)notification
{
    [self.cameraViewController setCreditCameraDemandActive:NO];
    if (self.autonomyCoordinator.hasSpokenRoam) [self.autonomyCoordinator stopWithReason:@"Credit allocation ended"];
    if (self.copilotCameraSession || self.copilotReviewToken || [self.localArmRoutineCallID hasPrefix:@"astra:"] ||
        [ROBTorsoControlCenter shared].hasReviewedTurn) [self copilotToolCancelled:notification];
}

- (BOOL)copilotVoiceChannelOccupied
{
    return self.copilotVoiceInteractionID || self.copilotSpokenTurn || self.copilotReviewToken ||
        self.speechBox.isSpeaking || self.speechBox.assistantStatusInputSuppressed;
}

- (void)checkForVisitorGreetingAtUptime:(NSTimeInterval)now
{
    if (!ROBVisitorGreeting.enabled) {
        self.visitorGreeting = nil;
        if ([self.visitorReplyInteraction isEqual:self.copilotVoiceInteractionID])
            [self closeCopilotVoiceConversationWithAcknowledgement:NO];
        return;
    }
    if (self.runtimeIsShuttingDown || ROBCameraPower.isStandby) {
        [self.visitorGreeting cancelGreetingReply];
        if ([self.visitorReplyInteraction isEqual:self.copilotVoiceInteractionID])
            [self closeCopilotVoiceConversationWithAcknowledgement:NO];
        return;
    }
    if (!self.visitorGreeting) self.visitorGreeting = [ROBVisitorGreeting new];
    BOOL arrival = [self.visitorGreeting hasArrivalAt:now];
    if (!self.visitorGreeting.hasGreetedVisit && [self.visitorReplyInteraction isEqual:self.copilotVoiceInteractionID])
        [self closeCopilotVoiceConversationWithAcknowledgement:NO];
    if (!arrival) return;
    if ([self copilotVoiceChannelOccupied] || self.speechBox.hasPendingLocalMicrophoneText ||
        self.robAI.isMicrophoneConversationActive || self.copilotCameraSession ||
        ROBCreditAutonomy.shared.active || [self localPowerHasActiveMotion]) return;

    NSString *greeting = @"Hello!";
    ROBVisitorGreeting *visit = self.visitorGreeting;
    NSUInteger microphone = self.speechBox.captureGeneration;
    BOOL queued = [self.speechBox sayCopilotReadback:greeting completion:^(BOOL finished) {
        if (!finished || self.visitorGreeting != visit || !ROBVisitorGreeting.enabled ||
            self.runtimeIsShuttingDown || ROBCameraPower.isStandby || !self.speechBox.isLocalCopilotVoiceReady ||
            self.speechBox.captureGeneration != microphone ||
            ![visit didFinishSpeakingAt:NSProcessInfo.processInfo.systemUptime microphoneGeneration:microphone]) return;
        [self appendConversationText:greeting fromUser:NO];
        [self publishCopilotVoiceStatus:@"Greeted someone in view. Listening for a reply."];
    }];
    if (queued) [visit didQueueAt:now];
}

- (void)pollAutonomousCamera
{
    ROBCreditAutonomy *budget = ROBCreditAutonomy.shared;
    [self.cameraViewController setCreditCameraDemandActive:budget.active && !ROBCameraPower.isStandby];
    if (!budget.active || self.runtimeIsShuttingDown) return;
    if (ROBCameraPower.isStandby) {
        [budget stop:@"Cameras are in standby. Say Rob, cameras on, then start a credit session."];
        [self.robAI cancelCopilot];
        return;
    }
    if ([self copilotVoiceChannelOccupied]) return;
    if (self.copilotCameraSession || [self localPowerHasActiveMotion]) {
        [budget report:@"Waiting for the current robot operation or camera hold to finish."];
        return;
    }
    [self.robAI pollCreditCameraWithReply:^(NSString *answer) {
        if (self.runtimeIsShuttingDown || ROBCameraPower.isStandby) return;
        [self appendConversationText:answer fromUser:NO];
        // The operator may have started speaking while the autonomous request was in flight.
        if ([self copilotVoiceChannelOccupied]) return;
        if (!budget.active) { [self.speechBox sayCopilotReadback:answer completion:nil]; return; }
        NSUUID *interaction = NSUUID.UUID;
        self.copilotVoiceInteractionID = interaction;
        self.copilotVoiceAttentionUntil = DBL_MAX;
        self.copilotMayStartAttentionAfterReply = nil;
        [self readCopilotConversationReply:answer interaction:interaction];
    }];
}

- (void)robotActionBridgeTick:(NSTimer *)timer
{
    NSDate *now = [NSDate date];
    NSTimeInterval nowUptime = NSProcessInfo.processInfo.systemUptime;
    [self pollAutonomousCamera];
    [self checkForVisitorGreetingAtUptime:nowUptime];
    [self updatePersonTrackingUprightRestAtUptime:nowUptime];
    [self updatePersonTrackingAttentionAtUptime:nowUptime];
    NSArray<NSString *> *callIDs = [self.pendingRobotActionRequests.allKeys copy];
    for (NSString *callID in callIDs) {
        ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
        if (request == nil) {
            continue;
        }

        ROBRobotActionMessage *existingCancellation = self.pendingRobotActionCancellations[callID];
        NSDate *executionDeadline = self.robotActionExecutionDeadlines[callID];
        BOOL deadlineExpired = executionDeadline != nil
            ? [now compare:executionDeadline] != NSOrderedAscending
            : request.isExpired;
        if ([self.controllerApprovedLiveStartupCallID isEqualToString:callID] &&
            self.controllerApprovedLiveStartupExecutingStatus != nil) {
            if (existingCancellation != nil) {
                [self cancelControllerApprovedLiveStartupCallID:callID
                                                          reason:existingCancellation.detail.length > 0
                                                              ? existingCancellation.detail
                                                              : @"The controller-authorized startup was cancelled; stop and hold safely"
                                                        timedOut:[self.timedOutRobotToolCallIDs containsObject:callID]];
                continue;
            }
            if (deadlineExpired) {
                [self cancelControllerApprovedLiveStartupCallID:callID
                                                          reason:@"The controller-authorized startup deadline expired; stop and hold safely"
                                                        timedOut:YES];
                continue;
            }
            if (![self robotActionControllerIsFreshForRequest:request]) {
                [self cancelControllerApprovedLiveStartupCallID:callID
                                                          reason:@"The approving controller is no longer fresh or current; stop and hold safely"
                                                        timedOut:NO];
                continue;
            }
            [self sendRobotActionMessage:self.controllerApprovedLiveStartupExecutingStatus];
            continue;
        }
        if ([self.controllerApprovedAmberGestureCallID isEqualToString:callID]) {
            if (existingCancellation != nil) {
                [self cancelControllerApprovedAmberGestureCallID:callID
                                                           reason:existingCancellation.detail.length > 0
                                                               ? existingCancellation.detail
                                                               : @"The controller-approved Amber gesture was cancelled; stop or hold safely"
                                                         timedOut:[self.timedOutRobotToolCallIDs containsObject:callID]];
                continue;
            }
            if (deadlineExpired) {
                [self cancelControllerApprovedAmberGestureCallID:callID
                                                           reason:@"Cerebro's controller-approved Amber gesture deadline expired; stop or hold safely"
                                                         timedOut:YES];
                continue;
            }
            if (![self robotActionControllerIsFreshForRequest:request]) {
                [self cancelControllerApprovedAmberGestureCallID:callID
                                                           reason:@"The approving ROBController is no longer fresh or current; stop or hold safely"
                                                         timedOut:NO];
                continue;
            }
            if (self.controllerApprovedAmberGestureExecutingStatus != nil) {
                [self sendRobotActionMessage:self.controllerApprovedAmberGestureExecutingStatus];
            }
            continue;
        }

        if (existingCancellation != nil) {
            // Retransmit the exact same immutable cancellation ID after
            // reconnects until a terminal result arrives.
            [self sendRobotActionMessage:existingCancellation];
            continue;
        }

        if (!deadlineExpired) {
            // Reusing both message_id and call_id makes loss recovery
            // idempotent. ROBController replays its latest status/result.
            [self sendRobotActionMessage:request];
            continue;
        }

        ROBRobotActionMessage *cancellation =
            [ROBRobotActionMessage actionCancelWithCallID:callID
                                                   reason:@"Cerebro action deadline expired; stop or hold safely"
                                                 senderID:self.robotActionSenderID
                                              recipientID:request.recipientID];
        self.pendingRobotActionCancellations[callID] = cancellation;
        [self.timedOutRobotToolCallIDs addObject:callID];
        [self sendRobotActionMessage:cancellation];
        // Never free a physical action slot merely because its request or
        // status packet may have been lost. Wait for a terminal controller
        // status, even if Cerebro still believes the state was only pending.
    }

    BOOL controllerIsFresh = self.robotActionControllerLastSeen != nil &&
        [now timeIntervalSinceDate:self.robotActionControllerLastSeen] < kRobotActionControllerFreshnessSeconds;
    if (!controllerIsFresh) {
        self.robotActionControllerAcceptsActions = NO;
    }
    [self requestArmedHeadlessLiveStartupIfReady];
}

#pragma mark - ROBSpeechDelegate

- (void) willStartProcessingSpeech
{
    NSLog(@"willStartProcessingSpeech ROBMainViewController");
    [self.robAI sendAudioStreamEnd];
}

- (void) didFinishProcessingSpeech
{
    NSLog(@"didFinishProcessingSpeech ROBMainViewController");
    // Every ROB response suppresses cloud-conversation microphone buffers to
    // avoid feeding the speaker output back to Gemini. Local Stop keeps
    // listening during TTS. Explicitly restore conversational capture
    // after the final queued utterance instead of only resetting the text gate.
    [self startListeningAgain];
}

- (void) willSpeakWord:(NSRange)characterRange ofString:(NSString *)string {
    NSLog(@"willSpeakWord ROBMainViewController");
}

- (void)didCaptureAudioBuffer:(AVAudioPCMBuffer *)buffer
{
    [self.robAI sendAudioBuffer:buffer];
}

- (void)armCopilotConversationIdleTimer:(NSUUID *)interaction awaitingFirstRequest:(BOOL)awaitingFirstRequest
{
    if (![interaction isEqual:self.copilotVoiceInteractionID] || self.copilotVoiceAttentionUntil == 0 ||
        self.runtimeIsShuttingDown) { return; }
    const NSTimeInterval idleSeconds = 45;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + idleSeconds;
    self.copilotVoiceAttentionUntil = deadline;
    NSString *status = self.speechBox.isLocalCopilotVoiceReady ? @"Listening for your next request." : @"Waiting for local microphone input.";
    [self publishCopilotVoiceStatus:status];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(idleSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if ([interaction isEqual:self.copilotVoiceInteractionID] && self.copilotVoiceAttentionUntil == deadline) {
            [self finishCopilotVoiceConversationWithAcknowledgement:NO preserveVisitorQuestions:YES];
            if (awaitingFirstRequest) {
                [self publishCopilotVoiceStatus:@"I didn’t catch your request. Say “Rob” and your request together."];
                if (!self.runtimeIsShuttingDown && ![self copilotVoiceChannelOccupied] &&
                    self.speechBox.isLocalCopilotVoiceReady && !self.speechBox.hasPendingLocalMicrophoneText) {
                    [self.speechBox sayCopilotReadback:@"I didn’t catch your request. Say my name and your request together." completion:nil];
                }
            }
        }
    });
}

- (void)beginAutomaticCameraAttentionForInteraction:(NSUUID *)interaction
{
    if (![interaction isEqual:self.copilotVoiceInteractionID] || ![interaction isEqual:self.copilotMayStartAttentionAfterReply] ||
        self.runtimeIsShuttingDown || self.copilotReviewToken || self.copilotCameraSession ||
        ![ROBCopilotRoomAttention.sceneStatus[@"available"] boolValue] ||
        ![[self copilotCameraHeadStatus][@"status"] isEqual:@"ready"]) return;
    self.copilotMayStartAttentionAfterReply = nil;
    [self handleCopilotCamera:@{@"command":@"attention"} conversational:YES reply:^(NSDictionary *result) {
        // Future turns can inspect the outcome in camera status.
    }];
}

- (BOOL)hasCurrentSpeechInteraction:(NSUUID *)interaction microphoneGeneration:(NSUInteger)generation
{
    if (![interaction isEqual:self.copilotVoiceInteractionID] || self.runtimeIsShuttingDown) return NO;
    if (self.speechBox.captureGeneration != generation) {
        [self closeCopilotVoiceConversationWithAcknowledgement:NO];
        return NO;
    }
    return YES;
}

- (void)queueCopilotReadback:(NSString *)text interaction:(NSUUID *)interaction
        microphoneGeneration:(NSUInteger)generation deadline:(NSTimeInterval)deadline
                  completion:(void (^)(BOOL finished, BOOL timedOut))completion
{
    if (![self hasCurrentSpeechInteraction:interaction microphoneGeneration:generation]) return;
    if (self.recoveredQuestionVisit && ![self canReadRecoveredVisitorAnswerForGeneration:generation]) {
        [self finishCopilotVoiceConversationWithAcknowledgement:NO preserveVisitorQuestions:YES];
        return;
    }
    if (NSProcessInfo.processInfo.systemUptime >= deadline) { completion(NO, YES); return; }

    // Keep this already-generated line until the speaker and the user's input are both clear.
    BOOL tracksAnswer = [interaction isEqual:self.spokenAnswerInteraction];
    BOOL queued = !self.speechBox.hasPendingLocalMicrophoneText &&
        [self.speechBox sayCopilotReadback:text completion:^(BOOL finished) {
            if ([self hasCurrentSpeechInteraction:interaction microphoneGeneration:generation]) completion(finished, NO);
        }];
    if (queued && tracksAnswer) [self.speechBox noteQueuedConversationAnswer];
    if (!queued) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
            [self queueCopilotReadback:text interaction:interaction microphoneGeneration:generation
                              deadline:deadline completion:completion];
        });
    }
}

- (void)acknowledgeCopilotWake:(NSUUID *)interaction
{
    if (![interaction isEqual:self.copilotVoiceInteractionID]) return;
    // The name is recognized. Only the finished acknowledgement opens untargeted follow-ups.
    self.copilotVoiceAttentionUntil = 0;
    [self queueCopilotReadback:@"Listening." interaction:interaction microphoneGeneration:self.speechBox.captureGeneration
                      deadline:NSProcessInfo.processInfo.systemUptime + 3 completion:^(BOOL finished, BOOL timedOut) {
        BOOL ready = self.speechBox.isLocalCopilotVoiceReady;
        if (!finished || !ready) {
            [self closeCopilotVoiceConversationWithAcknowledgement:NO];
            NSString *status = timedOut ? @"The speaker was busy. Say “Rob” again."
                : (ready ? @"Wake acknowledgement interrupted. Say “Rob” and your request together."
                         : @"The microphone wasn’t ready. Choose Set Up Voice Input in ChatGPT Copilot.");
            [self publishCopilotVoiceStatus:status];
            return;
        }
        self.copilotVoiceAttentionUntil = DBL_MAX;
        if ([interaction isEqual:self.copilotPowerWakeInteraction])
            self.copilotPowerWakeUntil = NSProcessInfo.processInfo.systemUptime + 10;
        [self armCopilotConversationIdleTimer:interaction awaitingFirstRequest:YES];
    }];
}

- (void)readCopilotConversationReply:(NSString *)reply interaction:(NSUUID *)interaction
{
    if (self.copilotVoiceAttentionUntil == 0) return;
    [self queueCopilotReadback:reply interaction:interaction microphoneGeneration:self.speechBox.captureGeneration
                      deadline:NSProcessInfo.processInfo.systemUptime + 45 completion:^(BOOL finished, BOOL timedOut) {
        [self armCopilotConversationIdleTimer:interaction awaitingFirstRequest:NO];
        if (timedOut) {
            [self publishCopilotVoiceStatus:@"The speaker was busy. Check the conversation window for the reply."];
        } else if (finished && [interaction isEqual:self.copilotMayStartAttentionAfterReply]) {
            [self beginAutomaticCameraAttentionForInteraction:interaction];
        }
    }];
}

- (void)setCopilotVoiceInteractionID:(NSUUID *)interaction
{
    if (![interaction isEqual:_copilotVoiceInteractionID]) {
        if (self.recoveredQuestionInteraction) [self.robAI cancelLocalConversationReply];
        self.recoveredQuestionInteraction = nil;
        self.recoveredQuestionVisit = nil;
        self.spokenAnswerInteraction = nil;
        self.visitorReplyInteraction = nil;
    }
    _copilotVoiceInteractionID = interaction;
    if (!interaction) [self.spokenInformation cancel];
}

- (void)closeCopilotVoiceConversationWithAcknowledgement:(BOOL)acknowledge
{
    [self finishCopilotVoiceConversationWithAcknowledgement:acknowledge preserveVisitorQuestions:NO];
}

- (void)finishCopilotVoiceConversationWithAcknowledgement:(BOOL)acknowledge preserveVisitorQuestions:(BOOL)preserve
{
    if (preserve) [self.visitorGreeting cancelImmediateReply];
    else [self.visitorGreeting cancelGreetingReply];
    BOOL pending = self.copilotSpokenTurn || self.copilotReviewToken;
    BOOL active = self.copilotVoiceInteractionID || pending;
    if (!active && !self.copilotCameraSession) { return; }
    self.copilotVoiceAttentionUntil = 0;
    self.copilotVoiceInteractionID = nil;
    [self clearLocalPowerWake];
    self.copilotMayStartAttentionAfterReply = nil;
    self.copilotSpokenTurn = nil;
    [self finishCopilotCamera:@"cancelled" detail:@"The spoken conversation ended."];
    if (self.copilotReviewToken) {
        [self finishCopilotReview:self.copilotReviewToken status:@"cancelled" detail:@"Voice conversation closed. No approval was granted."];
    }
    if (pending) { [self.robAI cancelCopilot]; }
    if (acknowledge && self.speechBox.isSpeaking) { [self.speechBox stopIt:nil]; }
    BOOL visitorCanResume = preserve && [self.visitorGreeting canResumeQuestionsAt:NSProcessInfo.processInfo.systemUptime
                                                              microphoneGeneration:self.speechBox.captureGeneration];
    [self publishCopilotVoiceStatus:visitorCanResume ? @"Conversation paused. You can still ask a question while in view." :
                                                      @"Conversation closed. Say “Rob” to begin again."];
    if (acknowledge) { [self.speechBox sayCopilotReadback:@"Conversation closed." completion:nil]; }
}

- (void)localMicrophoneInputWasInterrupted
{
    // Save the stop obligations before closing the conversation clears its camera
    // session. The closure first invalidates the live speech ID, including when
    // the model has only a pending still or an unanswered question.
    BOOL hadConversation = self.copilotVoiceInteractionID != nil;
    BOOL stopArm = [self.localArmRoutineCallID hasPrefix:@"astra:"];
    BOOL stopOther = self.copilotCameraSession || [ROBTorsoControlCenter shared].hasReviewedTurn ||
                     self.autonomyCoordinator.hasSpokenRoam;
    [self closeCopilotVoiceConversationWithAcknowledgement:NO];
    NSString *reason = @"Local microphone input lost during supervised motion";
    if (stopArm) [self performOperatorPriorityStopWithReason:reason];
    else if (stopOther) [self applyPrioritySoftwareStopWithReason:reason];
    if (hadConversation && !stopArm && !stopOther)
        [self publishCopilotVoiceStatus:@"Microphone input was interrupted. When it resumes, say “Rob” and your request together."];
}

// Only motion with a live owner needs the physical stop path. A queued review
// or a model turn can be revoked without issuing an idle arm/base command.
- (BOOL)localPowerHasActiveMotion
{
    return self.localArmRoutineCallID || self.localAmberGestureCallID || self.localShowMotionCallID ||
        self.stageShowCoordinator.isRunning || self.autonomyCoordinator.active || self.followPersonCoordinator.active ||
        self.followingMode || self.serialBox.baseOutputMayBeMoving || [ROBLocalAgentBridge shared].cameraHoldActive ||
        [ROBArmRoutineCoordinator shared].ownsPhysicalMotion || [ROBRecycleMissionCoordinator shared].active ||
        [ROBTorsoControlCenter shared].hasReviewedTurn || [ROBTorsoControlCenter shared].isLocalLeverHeld ||
        [ROBTorsoControlCenter shared].isArmed || [ROBAmberGestureExecutor shared].isExecuting ||
        [ROBAnimationPlayback shared].isRunning || [ROBGripperStartupCalibration shared].isRunning ||
        [ROBControllerArmApproval shared].manualArmSessionActive;
}

- (BOOL)localPowerMustDeferSleep
{
    return [self localPowerHasActiveMotion] || self.pendingRobotActionRequests.count || self.handWaveFocusTimer ||
        [ROBNeckQRCalibration shared].isRunning || self.serialBox.safeNeckStartupInProgress ||
        self.serialBox.neckCommandReadyAtUptime > NSProcessInfo.processInfo.systemUptime ||
        [ROBControllerArmApproval shared].standingCanCampaignMayHoldPayload;
}

- (void)publishLocalPowerResult:(NSString *)message
{
    if (!message.length || self.runtimeIsShuttingDown) return;
    [self publishCopilotVoiceStatus:message];
    [self.speechBox sayCopilotReadback:message completion:nil];
}

- (void)clearLocalPowerWake
{
    self.copilotPowerWakeInteraction = nil;
    self.copilotPowerWakeUntil = 0;
}

- (BOOL)awaitingWakeFollowUp
{
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    return self.copilotPowerWakeInteraction && [self.copilotPowerWakeInteraction isEqual:self.copilotVoiceInteractionID] &&
        !self.runtimeIsShuttingDown && !self.copilotReviewToken && !self.copilotSpokenTurn &&
        now < self.copilotVoiceAttentionUntil && now < self.copilotPowerWakeUntil;
}

- (BOOL)consumeFreshPowerWakeFromSpeechBox:(ROBSpeechBox *)source
{
    if (!source || source != self.speechBox) return NO;
    BOOL available = self.awaitingWakeFollowUp;
    // Only the first clean final after the acknowledged microphone wake can use its address.
    [self clearLocalPowerWake];
    return available;
}

- (void)speechBox:(ROBSpeechBox *)source didRecognizeLocalPowerCommand:(NSString *)command
{
    if (!source || source != self.speechBox || self.runtimeIsShuttingDown || !NSThread.isMainThread ||
        ![@[@"sleep", @"cameras_off", @"cameras_on"] containsObject:command ?: @""] || ![source consumeLocalPowerCommand:command]) return;
    BOOL sleep = [command isEqual:@"sleep"];
    BOOL deferSleep = sleep && [self localPowerMustDeferSleep];
    BOOL moving = [self localPowerHasActiveMotion];
    BOOL hadPendingTurn = self.copilotSpokenTurn || self.copilotReviewToken;
    [self closeCopilotVoiceConversationWithAcknowledgement:NO];
    if (!hadPendingTurn) [self.robAI cancelCopilot];  // Also cancels a pending typed turn or camera request.
    if (![command isEqual:@"cameras_on"]) {
        if (ROBCreditAutonomy.shared.active || ROBCreditAutonomy.shared.queuedForLaunch) {
            [ROBCreditAutonomy.shared stop:@"Camera standby ended the credit allocation."];
        }
        NSString *reason = @"Local microphone requested camera standby";
        if ([ROBNeckQRCalibration shared].isRunning) [[ROBNeckQRCalibration shared] stop];
        if (self.handWaveFocusTimer) [self stopHandWaveFocus];
        if (moving) {
            [self performOperatorPriorityStopWithReason:reason acknowledge:NO];
        } else {
            [[ROBArmRoutineCoordinator shared] cancelWithReason:reason];
        }
        [[ROBAmberDebugAuthority shared] revoke];
        [self cancelPendingGeminiRobotActionsWithReason:reason];
        for (NSString *callID in self.pendingRobotActionRequests.allKeys) {
            ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
            if (!request || self.pendingRobotActionCancellations[callID]) continue;
            ROBRobotActionMessage *cancel = [ROBRobotActionMessage actionCancelWithCallID:callID reason:reason
                senderID:self.robotActionSenderID recipientID:request.recipientID];
            self.pendingRobotActionCancellations[callID] = cancel;
            [self sendRobotActionMessage:cancel];
        }
    }
    NSUUID *dialogue = nil;
    if (!sleep) {
        // Power state is independent from speech. Keep a bounded ordinary conversation
        // open even while capture devices or recordings are finishing asynchronously.
        dialogue = NSUUID.UUID;
        self.copilotVoiceInteractionID = dialogue;
        self.copilotVoiceAttentionUntil = DBL_MAX;
        [self armCopilotConversationIdleTimer:dialogue awaitingFirstRequest:NO];
    }
    if (deferSleep) command = @"cameras_off";
    __block NSUUID *announcement = nil;
    [ROBCameraPower performCommand:command announce:^(NSString *message, void (^proceed)(void)) {
        announcement = NSUUID.UUID;
        self.localSleepAnnouncement = announcement;
        [self publishCopilotVoiceStatus:message];
        void (^afterAnnouncement)(BOOL) = ^(BOOL spoken) {
            if (![announcement isEqual:self.localSleepAnnouncement]) return;
            if (!spoken || self.runtimeIsShuttingDown || [self localPowerMustDeferSleep] ||
                self.copilotVoiceInteractionID || self.copilotReviewToken || self.copilotCameraSession) {
                [ROBCameraPower cancelPendingSleep];  // The coordinator reports the cancellation once.
                return;
            }
            proceed();
        };
        if (![self.speechBox sayCopilotReadback:message completion:afterAnnouncement]) afterAnnouncement(NO);
    } completion:^(NSString *message) {
        if ([announcement isEqual:self.localSleepAnnouncement]) self.localSleepAnnouncement = nil;
        if (!message.length || self.runtimeIsShuttingDown) return;
        NSString *outcome = deferSleep ? [message stringByAppendingString:@" Mac sleep deferred while the robot settles. Ask again when it is idle."] : message;
        if (moving && ![command isEqual:@"cameras_on"]) outcome = [@"Motion hold requested. " stringByAppendingString:outcome];
        if (!dialogue) { [self publishLocalPowerResult:outcome]; return; }
        if ([dialogue isEqual:self.copilotVoiceInteractionID]) {
            [self publishCopilotVoiceStatus:outcome];
            [self readCopilotConversationReply:outcome interaction:dialogue];
        }
    }];
}

- (void)didRecognizeLocalConversationEnd
{
    [self.visitorGreeting dismissVisit];
    if (ROBCreditAutonomy.shared.active) { [ROBCreditAutonomy.shared stop:@"Conversation closed. Autonomous observation stopped."]; [self.robAI cancelCopilot]; }
    [self closeCopilotVoiceConversationWithAcknowledgement:YES];
}

- (BOOL)canStartRecoveredQuestionFromSpeechBox:(ROBSpeechBox *)source
{
    return NSThread.isMainThread && source && source == self.speechBox && !self.runtimeIsShuttingDown &&
        !self.copilotSpokenTurn && !self.copilotReviewToken && !self.copilotCameraSession &&
        !self.robAI.isMicrophoneConversationActive && !source.isSpeaking && !source.assistantStatusInputSuppressed &&
        !ROBCreditAutonomy.shared.active && ![self localPowerHasActiveMotion];
}

- (BOOL)canRecoverLocalVisitorQuestionFromSpeechBox:(ROBSpeechBox *)source
{
    if (!NSThread.isMainThread || !source || source != self.speechBox || !ROBVisitorGreeting.enabled ||
        ROBCameraPower.isStandby || !self.visitorGreeting.hasGreetedVisit) return NO;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.copilotVoiceInteractionID &&
        (![self.visitorReplyInteraction isEqual:self.copilotVoiceInteractionID] || self.copilotVoiceAttentionUntil <= now))
        return NO;
    return [self.visitorGreeting canResumeQuestionsAt:now microphoneGeneration:source.captureGeneration] &&
        [self canStartRecoveredQuestionFromSpeechBox:source];
}

- (BOOL)speechBoxRequestsLocalRepeat:(ROBSpeechBox *)source
{
    if (![self canStartRecoveredQuestionFromSpeechBox:source] || self.copilotVoiceInteractionID ||
        self.localSleepAnnouncement) return NO;
    NSString *prompt = @"I heard my name. Please repeat my name and the whole question.";
    if (![source sayCopilotReadback:prompt completion:nil]) return NO;
    [self publishCopilotVoiceStatus:prompt];
    return YES;
}

- (void)speechBox:(ROBSpeechBox *)source didRecoverLocalConversationQuestion:(NSString *)text
{
    if (!NSThread.isMainThread || source != self.speechBox || ![source consumeRecoveredLocalConversationQuestion:text] ||
        ![self canStartRecoveredQuestionFromSpeechBox:source]) return;
    NSUInteger prefix = ROBLocalWakePrefixLength(text);
    if (prefix == NSNotFound || prefix >= text.length) return;
    [self answerRecoveredQuestion:[text substringFromIndex:prefix] transcript:text visit:nil];
}

- (void)speechBox:(ROBSpeechBox *)source didRecoverLocalVisitorQuestion:(NSString *)text
{
    if (!NSThread.isMainThread || source != self.speechBox || ![source consumeRecoveredLocalVisitorQuestion:text] ||
        ![self canRecoverLocalVisitorQuestionFromSpeechBox:source] || ROBLocalWakePrefixLength(text) != NSNotFound)
        return;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    ROBVisitorGreeting *visit = self.visitorGreeting;
    if (![visit canResumeQuestion:text at:now microphoneGeneration:source.captureGeneration]) return;
    [visit cancelImmediateReply];
    [visit didAcceptConversationAt:now microphoneGeneration:source.captureGeneration];
    [self answerRecoveredQuestion:text transcript:text visit:visit];
}

- (BOOL)canReadRecoveredVisitorAnswerForGeneration:(NSUInteger)generation
{
    return self.recoveredQuestionVisit == self.visitorGreeting && ROBVisitorGreeting.enabled && !ROBCameraPower.isStandby &&
        [self.recoveredQuestionVisit canResumeQuestionsAt:NSProcessInfo.processInfo.systemUptime microphoneGeneration:generation];
}

- (void)answerRecoveredQuestion:(NSString *)question transcript:(NSString *)text visit:(ROBVisitorGreeting *)visit
{
    NSUInteger microphone = self.speechBox.captureGeneration;
    NSUUID *interaction = NSUUID.UUID;
    self.copilotVoiceInteractionID = interaction;
    self.recoveredQuestionInteraction = interaction;
    self.recoveredQuestionVisit = visit;
    self.spokenAnswerInteraction = interaction;
    self.copilotVoiceAttentionUntil = 0;
    self.copilotMayStartAttentionAfterReply = nil;
    [self clearLocalPowerWake];
    self.conversationHasStartedThisSession = YES;
    [self appendConversationText:text fromUser:YES];
    [self publishCopilotVoiceStatus:@"Answering the recovered question on this Mac."];
    [self.robAI replyToRecoveredQuestion:question completion:^(NSString *result) {
        if (![self hasCurrentSpeechInteraction:interaction microphoneGeneration:microphone]) return;
        if (visit && ![self canReadRecoveredVisitorAnswerForGeneration:microphone]) {
            [self finishCopilotVoiceConversationWithAcknowledgement:NO preserveVisitorQuestions:YES];
            return;
        }
        [self appendConversationText:result fromUser:NO];
        [self publishCopilotVoiceStatus:result];
        // This isolated turn has neither a tool-capable interaction nor an open follow-up window.
        [self queueCopilotReadback:result interaction:interaction microphoneGeneration:microphone
                          deadline:NSProcessInfo.processInfo.systemUptime + 45 completion:^(BOOL finished, BOOL timedOut) {
            self.copilotVoiceInteractionID = nil;
            if (timedOut) [self publishCopilotVoiceStatus:@"The speaker was busy. Check the conversation window for the reply."];
        }];
    }];
}

- (void)didRecognizeLocalMicrophoneText:(NSString *)transcript
{
    // Only a final recognition from the local on-device microphone enters here.
    NSString *text = [transcript stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length || self.runtimeIsShuttingDown) { return; }
    // Main receives ordinary dictated words, never the authority to replay a reserved power phrase.
    if (ROBLocalPowerCommand(text)) return;
    if (ROBLocalConversationEndPhrase(text)) { [self didRecognizeLocalConversationEnd]; return; }
    if (ROBLocalSpeechContainsPriorityStop(text)) { [self didRecognizeLocalPriorityStop:text]; return; }
    NSUInteger prefix = ROBLocalWakePrefixLength(text);
    BOOL addressed = prefix != NSNotFound;
    BOOL continuingVisitor = [self.visitorReplyInteraction isEqual:self.copilotVoiceInteractionID];
    if (continuingVisitor) {
        if (!ROBVisitorGreeting.enabled || ROBCameraPower.isStandby || self.speechBox.captureGeneration != self.visitorReplyMicrophoneGeneration) {
            [self closeCopilotVoiceConversationWithAcknowledgement:NO];
            continuingVisitor = NO;
        } else if ([ROBVisitorGreeting isGreetingReply:text]) return;
    }
    ROBVisitorGreeting *visit = self.visitorGreeting;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    BOOL visitorReply = visit && ROBVisitorGreeting.enabled && !ROBCameraPower.isStandby &&
        ![self copilotVoiceChannelOccupied] && !self.robAI.isMicrophoneConversationActive && !self.copilotCameraSession &&
        ![ROBCopilotMotionReview isReviewPhrase:text] &&
        ([visit consumeGreetingReply:text at:now microphoneGeneration:self.speechBox.captureGeneration] ||
         (!addressed && [visit canResumeQuestion:text at:now microphoneGeneration:self.speechBox.captureGeneration] &&
          !ROBCreditAutonomy.shared.active && ![self localPowerHasActiveMotion]));
    if (visitorReply && [ROBVisitorGreeting isGreetingReply:text]) {
        NSUUID *interaction = NSUUID.UUID;
        NSUInteger microphone = self.speechBox.captureGeneration;
        [visit didAcceptConversationAt:now microphoneGeneration:microphone];
        self.copilotVoiceInteractionID = interaction;
        self.visitorReplyInteraction = interaction;
        self.visitorReplyMicrophoneGeneration = microphone;
        self.copilotVoiceAttentionUntil = 0;
        self.copilotMayStartAttentionAfterReply = nil;
        [self appendConversationText:text fromUser:YES];
        NSString *reply = @"Hi! How can I help?";
        [self publishCopilotVoiceStatus:reply];
        BOOL queued = [self.speechBox sayCopilotReadback:reply completion:^(BOOL finished) {
            if (![interaction isEqual:self.copilotVoiceInteractionID]) return;
            if (!finished || self.runtimeIsShuttingDown || !ROBVisitorGreeting.enabled || self.visitorGreeting != visit ||
                ROBCameraPower.isStandby || !self.speechBox.isLocalCopilotVoiceReady || self.speechBox.captureGeneration != microphone) {
                [self closeCopilotVoiceConversationWithAcknowledgement:NO];
                return;
            }
            [self appendConversationText:reply fromUser:NO];
            self.copilotVoiceAttentionUntil = DBL_MAX;
            [self armCopilotConversationIdleTimer:interaction awaitingFirstRequest:NO];
        }];
        if (!queued) [self closeCopilotVoiceConversationWithAcknowledgement:NO];
        return;
    }
    if (addressed) [visit cancelImmediateReply];
    if (addressed) [ROBCameraPower cancelPendingSleep];
    if (!addressed && !visitorReply && NSProcessInfo.processInfo.systemUptime >= self.copilotVoiceAttentionUntil) {
        if (self.stageShowCoordinator.isRunning) { [self inputText:text]; return; }
        if ([[ROBFaceRecognitionService shared] noteConversationTranscript:text]) { [self appendConversationText:text fromUser:YES]; }
        return;
    }
    if (self.copilotReviewToken || [ROBCopilotMotionReview isReviewPhrase:text]) { return; }
    NSString *command = addressed ? [text substringFromIndex:prefix] : text;
    if (self.copilotSpokenTurn) {
        [self.speechBox sayCopilotReadback:@"Astra is still working. Say ROB cancel to end its turn, then give your next request." completion:nil];
        return;
    }
    NSUUID *interaction = NSUUID.UUID;
    self.copilotVoiceInteractionID = interaction;
    // A turn, its approval, and its spoken reply can take longer than the idle window.
    self.copilotVoiceAttentionUntil = DBL_MAX;
    if (self.copilotCameraSession.attention && self.copilotCameraSession.awaitingFilmingCue)
        [self endCopilotRoomAttention:@"Fresh speech took priority over the queued room-attention cue."];
    BOOL visitorConversationOnly = (visitorReply || continuingVisitor) && !addressed;
    if (visitorConversationOnly) {
        self.visitorReplyInteraction = interaction;
        self.visitorReplyMicrophoneGeneration = self.speechBox.captureGeneration;
    }
    self.copilotMayStartAttentionAfterReply = visitorConversationOnly ? nil : interaction;
    if (!command.length) {
        [self.spokenInformation cancel];
        // A wake alone opens the microphone. A first substantive turn can start
        // camera attention without delaying or speaking over that first command.
        self.copilotMayStartAttentionAfterReply = nil;
        self.copilotPowerWakeInteraction = self.speechBox.deliveringLocalPowerWake ? interaction : nil;
        self.copilotPowerWakeUntil = 0;
        [self acknowledgeCopilotWake:interaction];
        return;
    }
    self.conversationHasStartedThisSession = YES;
    self.spokenAnswerInteraction = interaction;
    [visit didAcceptConversationAt:now microphoneGeneration:self.speechBox.captureGeneration];
    [self appendConversationText:text fromUser:YES];
    NSString *desktopDraft = visitorConversationOnly ? nil :
        [ROBCopilotMotionReview desktopDraftFor:[@"Rob " stringByAppendingString:command]];
    if (desktopDraft) {
        [self.spokenInformation cancel];
        self.copilotMayStartAttentionAfterReply = nil;
        [ROBAstraCopilotWindow openDesktopDraft:desktopDraft completion:^(BOOL opened) {
            if (![interaction isEqual:self.copilotVoiceInteractionID]) { return; }
            NSString *message = opened ? @"ChatGPT opened with your draft." : @"ChatGPT desktop could not open.";
            [self publishCopilotVoiceStatus:message];
            [self readCopilotConversationReply:message interaction:interaction];
        }];
        return;
    }
    if (!self.spokenInformation) self.spokenInformation = [ROBSpokenCurrentInformation new];
    NSString *lookupStatus = [self.spokenInformation handleCommand:command reply:^(NSString *result) {
        if (![interaction isEqual:self.copilotVoiceInteractionID] || self.runtimeIsShuttingDown) return;
        [self appendConversationText:result fromUser:NO];
        [self publishCopilotVoiceStatus:result];
        self.copilotMayStartAttentionAfterReply = nil;
        [self readCopilotConversationReply:result interaction:interaction];
    }];
    if (lookupStatus) {
        self.copilotMayStartAttentionAfterReply = nil;
        [self publishCopilotVoiceStatus:lookupStatus];
        return;
    }
    if (visitorConversationOnly) {
        self.copilotSpokenTurn = interaction;
        [self publishCopilotVoiceStatus:@"Responding to your visitor reply on this Mac."];
        [self.robAI replyToVisitorText:command completion:^(NSString *result) {
            if (![interaction isEqual:self.copilotSpokenTurn] || ![interaction isEqual:self.copilotVoiceInteractionID]) return;
            self.copilotSpokenTurn = nil;
            if (!ROBVisitorGreeting.enabled || self.runtimeIsShuttingDown || ROBCameraPower.isStandby ||
                self.speechBox.captureGeneration != self.visitorReplyMicrophoneGeneration) {
                [self closeCopilotVoiceConversationWithAcknowledgement:NO];
                return;
            }
            [self appendConversationText:result fromUser:NO];
            [self publishCopilotVoiceStatus:result];
            [self readCopilotConversationReply:result interaction:interaction];
        }];
        return;
    }
    [self publishCopilotVoiceStatus:@"Spoken command received. Astra is responding."];
    // An explicit prefix applies to just this turn's image.
    NSArray *pieces = [[command.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    NSString *normalized = [pieces componentsJoinedByString:@" "];
    BOOL includeCamera = ([normalized isEqual:@"share front camera"] || [normalized hasPrefix:@"share front camera "] ||
        [normalized isEqual:@"attach front camera"] || [normalized hasPrefix:@"attach front camera "]);
    self.copilotSpokenTurn = interaction;
    NSDictionary *voiceContext = @{@"source":@"local_microphone", @"interaction_id":interaction.UUIDString,
        @"room_attention":[ROBCopilotRoomAttention sceneStatus],
        @"camera_attention":self.copilotRoomAttentionStatus};
    BOOL creditTurn = ROBCreditAutonomy.shared.active;
    [self.robAI sendCopilotText:text includeFrontCamera:includeCamera voiceContext:voiceContext.copy completion:^(NSString *result) {
        if (![interaction isEqual:self.copilotSpokenTurn] || ![interaction isEqual:self.copilotVoiceInteractionID]) { return; }
        self.copilotSpokenTurn = nil;
        [self appendConversationText:result fromUser:NO];
        [self publishCopilotVoiceStatus:result];
        if (creditTurn && !ROBCreditAutonomy.shared.active) {
            [self closeCopilotVoiceConversationWithAcknowledgement:NO];
            [self.speechBox sayCopilotReadback:result completion:nil];
            return;
        }
        [self readCopilotConversationReply:result interaction:interaction];
    }];
}

- (void) inputText:(NSString *)textInput
{
    textInput = [[textInput stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if (ROBLocalPowerCommand(textInput)) return;
    NSLog(@"Apple Speech heard: %@", textInput);
    // Interrupt before wake-word, local arm-command and online turn routing.
    if (ROBLocalSpeechContainsPriorityStop(textInput)) {
        [self performOperatorPriorityStopWithReason:@"Local Stop request"];
        return;
    }
    // Only suppress duplicate local transcript turns while the raw-audio Live
    // session is actually ready. During reconnects, realtime text remains a
    // useful bounded fallback and is queued by ROBAI until setup completes.
    BOOL geminiMicrophoneAvailable = self.robAI.isLiveSessionReady && self.robAI.streamsMicrophoneAudio;
    BOOL rawConversationWasActive = self.robAI.isMicrophoneConversationActive;
    NSArray<NSString *> *addressTokens = [textInput componentsSeparatedByCharactersInSet:
        [[NSCharacterSet alphanumericCharacterSet] invertedSet]];
    BOOL addressesROB = [addressTokens containsObject:@"robbie"] ||
        [addressTokens containsObject:@"rob"] ||
        [addressTokens containsObject:@"robot"];
    BOOL shouldAcknowledgeAcceptedTurn = NO;

    if (!self.stageShowCoordinator.isRunning && (addressesROB || !self.ignoreText)) {
        NSString *armCommand = [ROBArmRoutineCoordinator operatorShortcutForText:textInput];
        if (armCommand != nil) {
            [self performLocalArmText:textInput command:armCommand];
            return;
        }
    }


    if ([[ROBFaceRecognitionService shared] noteConversationTranscript:textInput]) {
        [self appendConversationText:textInput fromUser:YES];
        self.audioInputTaskController.textView.string =
            [self.audioInputTaskController.textView.string
                stringByAppendingString:[NSString stringWithFormat:@"\n%@\n", textInput]];
        return;
    }

    if (addressesROB)
    {
        self.conversationHasStartedThisSession = YES;
        [self stopHandWaveFocus];
        self.ignoreText = false;
        [self.robAI setMicrophoneConversationActive:YES];
        NSLog(@"Listening for spoken input");
        [self resetSpeechResponseAttentionTimer];
        
        NSArray *greeting_acknowledgements = @[@"Hey there", @"How are you", @"What's up!", @"Greetings"];
        NSString *greeting_acknowledgement = [greeting_acknowledgements objectAtIndex:arc4random_uniform((uint32_t)greeting_acknowledgements.count)];
        
        
        if ([textInput isEqualToString:@"robbie"] || [textInput isEqualToString:@"hey rob"] || [textInput isEqualToString:@"rob"] || [textInput isEqualToString:@"robot"])
        {
            // A wake-only utterance is acknowledged locally and immediately;
            // it must never wait on provider VAD or a network round trip.
            [self.speechBox sayIt:greeting_acknowledgement];
            return;
        } else {
            shouldAcknowledgeAcceptedTurn = YES;
        }
    }
    if (!self.ignoreText) {
        BOOL submitAddressedWakeTurnAsText = addressesROB && !rawConversationWasActive;
        if (geminiMicrophoneAvailable && !submitAddressedWakeTurnAsText) {
            // Do not resend the transcript. It is only a local signal that a
            // raw-audio turn should receive a bounded Gemini response.
            if (!self.speechBox.isSpeaking) {
                [self resetSpeechResponseAttentionTimer];
                [self.robAI noteMicrophoneTurnAwaitingResponseForTranscript:textInput];
                [self speakConfiguredAcknowledgementIfNotQueued];
            }
        } else {
            // Raw provider audio was closed before the wake phrase, so submit
            // the complete recognized request once as text. The newly opened
            // gate handles only subsequent conversational turns.
            NSLog(@"textInput = %@", textInput);
            BOOL accepted = [self.robAI sendOperatorText:textInput];
            if (accepted) {
                [self appendConversationText:textInput fromUser:YES];
            }
            if (accepted && shouldAcknowledgeAcceptedTurn) {
                [self speakConfiguredAcknowledgementIfNotQueued];
            }
        }
    } else if (self.ignoreText) {
        NSLog(@"!!!!!!!!!!!!  IGNORING TEXT !!!!!!!!!!!!!!!");
        NSLog(@"textInput = %@", textInput);
    }
    
    self.audioInputTaskController.textView.string = [self.audioInputTaskController.textView.string stringByAppendingString:[NSString stringWithFormat:@"\n%@\n",textInput]];
}

- (void)performOperatorPriorityStopWithReason:(NSString *)reason acknowledge:(BOOL)acknowledge
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self performOperatorPriorityStopWithReason:reason acknowledge:acknowledge]; });
        return;
    }
    [self.robAI cancelDualDialogue];
    if (self.stageShowCoordinator.isRunning) {
        [self.stageShowCoordinator cancelWithReason:reason];
    }
    // Always cancel the native routines/broker, including queued startup and
    // standing-campaign retries; stage cancellation is not a substitute.
    [self applyPrioritySoftwareStopWithReason:reason];
    (void)[[ROBAmberGestureExecutor shared] cancelCurrentGestureWithReason:reason];
    (void)[[ROBAmberGestureExecutor shared] requestPriorityHold];
    // Hold only: no lowering, gripper command or automatic return is scheduled.
    // The acknowledgement contains no token that can trigger local Stop.
    if (acknowledge) [self.speechBox sayIt:@"Hold requested."];
}

- (void)performOperatorPriorityStopWithReason:(NSString *)reason
{
    [self performOperatorPriorityStopWithReason:reason acknowledge:YES];
}

- (void)didRecognizeLocalPriorityStop:(NSString *)transcript
{
    // Only the on-device microphone callback enters this spoken-provenance lane.
    [self performOperatorPriorityStopWithReason:@"Local spoken Stop"];
    if ([transcript.lowercaseString containsString:@"stop"]) {
        (void)[[ROBFaceRecognitionService shared] noteConversationTranscript:transcript];
    }
}

- (void)controllerOperatorPriorityStopRequested:(NSNotification *)notification
{
    // The broker emits this only after authenticated transport/peer checks and
    // synchronous permission revocation. Never turn it into a spoken approval.
    if (notification.object != [ROBControllerArmApproval shared]) { return; }
    NSString *reason = [notification.userInfo[@"reason"] isKindOfClass:NSString.class]
        ? notification.userInfo[@"reason"] : @"Controller Stop";
    [self performOperatorPriorityStopWithReason:reason];
}

- (void)localManualControlRequested:(NSNotification *)notification
{
    if (notification.object != [ROBControllerArmApproval shared] &&
        notification.object != [ROBTorsoControlCenter shared]) { return; }
    NSString *reason = @"Operator took control at the local panel";
    [self.robAI cancelDualDialogue];
    if (self.stageShowCoordinator.isRunning) {
        [self.stageShowCoordinator cancelWithReason:reason];
    }
    [self applyPrioritySoftwareStopWithReason:reason];
    (void)[[ROBAmberGestureExecutor shared] cancelCurrentGestureWithReason:reason];
    (void)[[ROBAmberGestureExecutor shared] requestPriorityHold];
}

- (BOOL)acceptLocalMicrophoneAuthorization:(NSString *)transcript
{
    // This delegate is called only by SpeechBox's final on-device microphone
    // recognition. Typed/controller text and serial/model transcripts use the
    // ordinary inputText path and cannot authorize a pending operation.
    if (self.speechBox.isSpeaking || self.stageShowCoordinator.isRunning) { return NO; }
    if (self.copilotReviewToken || [ROBCopilotMotionReview isReviewPhrase:transcript]) {
        NSString *decision = [self.copilotMotionReview decisionFor:transcript];
        if (self.copilotVoiceDecision && ![decision isEqual:@"unopened"]) { self.copilotVoiceDecision(decision); }
        else if ([ROBCopilotMotionReview isCancelPhrase:transcript]) {
            if (self.copilotReviewToken) {
                [self finishCopilotReview:self.copilotReviewToken status:@"cancelled" detail:@"The operator cancelled motion review."];
            }
            [self.spokenInformation cancel];
            [self endCopilotRoomAttention:@"The operator cancelled room attention."];
            self.copilotSpokenTurn = nil;
            [self.robAI cancelCopilot];
            [self publishCopilotVoiceStatus:@"Astra turn cancelled."];
            if (self.copilotVoiceInteractionID) {
                NSUUID *interaction = NSUUID.UUID;
                self.copilotVoiceInteractionID = interaction;
                self.copilotVoiceAttentionUntil = DBL_MAX;
                [self readCopilotConversationReply:@"Astra turn cancelled." interaction:interaction];
            } else {
                [self.speechBox sayCopilotReadback:@"Astra turn cancelled." completion:nil];
            }
        }
        return YES;
    }
    ROBControllerArmApproval *approval = [ROBControllerArmApproval shared];
    if ([approval isSpokenCanCampaignRestartCandidate:transcript]) {
        NSInteger count = approval.spokenCanCampaignRestartTargetCanCount;
        BOOL accepted = [approval receiveSpokenCanCampaignRestart:transcript targetCanCount:count];
        ROBTestingSandboxWindowController *sandbox = [ROBTestingSandboxWindowController shared];
        [sandbox showStandingCanCampaignResumeStatus:approval.spokenCanCampaignRestartStatus];
        if (accepted) {
            NSString *campaignID = [approval.standingLocalCanCampaignState[@"campaignID"] copy];
            __weak typeof(self) weakSelf = self;
            [self.speechBox sayIt:@"Approval received. Rechecking the scene." completion:^(BOOL finished) {
                __strong typeof(weakSelf) self = weakSelf;
                // Stop, a cancelled acknowledgement or a replacement campaign
                // cannot start this queued fresh run. No waypoint is resumed.
                if (!self || !finished || !approval.standingLocalCanCampaignActive ||
                    ![approval.standingLocalCanCampaignState[@"campaignID"] isEqual:campaignID]) { return; }
                [sandbox resumeAuthorizedStandingCanCampaignWithTargetCanCount:count];
            }];
        } else {
            [self.speechBox sayIt:approval.spokenCanCampaignRestartStatus];
        }
        return YES; // Recognized locally; a rejection must not become an LLM approval.
    }
    return [approval receiveSpokenAuthorization:transcript];
}

- (BOOL)shouldFinalizeLocalMicrophoneAuthorization:(NSString *)transcript
{
    return !self.speechBox.isSpeaking && !self.stageShowCoordinator.isRunning &&
        ([ROBCopilotMotionReview isCompleteReviewCandidate:transcript] ||
         [[ROBControllerArmApproval shared] isSpokenAuthorizationCandidate:transcript] ||
         [[ROBControllerArmApproval shared] isSpokenCanCampaignRestartCandidate:transcript]);
}

- (void) resetSpeechResponseAttentionTimer {
    if (self.speechResponseAttentionTimer) {
        [self.speechResponseAttentionTimer invalidate];
    }
    self.speechResponseAttentionTimer = [NSTimer scheduledTimerWithTimeInterval:kROBConversationContinuationWindowSeconds repeats:NO block:^(NSTimer * _Nonnull timer) {
        NSLog(@"Ignoring spoken input");
        self.ignoreText = true;
        [self.robAI setMicrophoneConversationActive:NO];
    }];
}

- (void) makeTextViewFirstResponder:(NSTextView *)textView {
    [[[self tastsWindowController] window] makeFirstResponder:textView];
}

- (void) clearInputTextMessage
{
    [self.autoNetServer sendString:@"Clear input text message"];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.personHeadTrackingEnabled = ROBPersonHeadTrackingAtLaunch(NSUserDefaults.standardUserDefaults);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(creditAllocationEnded:)
        name:@"ROBCreditAutonomyEnded" object:ROBCreditAutonomy.shared];
    [self configureConversationTranscript];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(copilotWorkspaceWillSleep:)
        name:NSWorkspaceWillSleepNotification object:nil];
    [self configureMainWorkspace];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(copilotToolCancelled:)
        name:@"ROBAstraCopilotTurnCancelled" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(copilotAttentionTransportEnded:)
        name:@"ROBAstraCopilotAttentionEnded" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showAstraCopilot:)
        name:@"ROBAstraCopilotShowRequested" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(copilotStopRequested:)
        name:@"ROBAstraCopilotOperatorStop" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillTerminate:)
                                                 name:NSApplicationWillTerminateNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(showControllerInputDiagnostics:)
                                                 name:ROBShowControllerInputDiagnosticsNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(developmentModeDidChange:)
                                                 name:ROBDevelopmentModeDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(faceIdentityConversationCue:)
                                                 name:ROBFaceIdentityConversationCueNotification
                                               object:[ROBFaceRecognitionService shared]];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(faceIdentityTrackingDidUpdate:)
                                                 name:ROBFaceIdentityTrackingDidUpdateNotification
                                               object:[ROBFaceRecognitionService shared]];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(insta360HumanPoseDidUpdate:)
                                                 name:ROBInsta360HumanPoseDidUpdateNotification
                                               object:[ROBDynamicDetectorRegistry shared]];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handWaveDidDetect:)
                                                 name:ROBHandWaveDidDetectNotification
                                               object:[ROBDynamicDetectorRegistry shared]];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(trainingSwordDidUpdate:)
                                                 name:ROBTrainingSwordDidUpdateNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(geminiVideoSourceSettingsDidChange:)
                                                 name:ROBGeminiVideoSourceSettingsDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(workspaceDependencyStatusDidChange:)
                                                 name:ROBPythonRuntimeDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(workspaceDependencyStatusDidChange:)
                                                 name:ROBPythonRuntimeConfigurationRequiredNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(workspaceDependencyStatusDidChange:)
                                                 name:ROBSystemDependenciesDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(stageShowStateDidChange:)
                                                 name:ROBStageShowStateDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(headlessLiveStartupStopRequested:)
                                                 name:ROBHeadlessLiveStartupStopRequestedNotification
                                               object:[ROBHeadlessLiveStartupAuthorization shared]];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(controllerOperatorPriorityStopRequested:)
                                                 name:@"ROBControllerOperatorPriorityStop"
                                               object:[ROBControllerArmApproval shared]];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(localManualControlRequested:)
                                                 name:@"ROBLocalManualControlRequested"
                                               object:nil];
    // Register before ROBSerialBox begins discovery so the first successful
    // connection and every later reconnect can establish the approved pose.
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(maestroDidConnect:)
                                                 name:ROBMaestroDidConnectNotification
                                               object:nil];
    //-----------------------------
    //---- Setup User Defaults ----
    if (![[NSUserDefaults standardUserDefaults] valueForKey:@"inputLanguage"])
    {
        [[NSUserDefaults standardUserDefaults] setValue:@"en-US" forKey:@"inputLanguage"];
    }
    if (![[NSUserDefaults standardUserDefaults] valueForKey:@"outputLanguage"])
    {
        [[NSUserDefaults standardUserDefaults] setValue:@"en-US" forKey:@"outputLanguage"];
    }
    //-----------------------------
    self.NiTE_IS_ON = false;
    self.actualValue = 0.0;
    self.targetValue = 0.0;
    self.inputLanguage = [[NSUserDefaults standardUserDefaults] valueForKey:@"inputLanguage"];
    self.followingMode = false;
    self.followingSpeed = 0;
    self.currentPersonTrackingID = 1;
    self.ignoreText = true;
    NSString *hostName = ROBControllerAcknowledgementHostName();
    self.robotActionSenderID = [NSString stringWithFormat:@"Cerebro:%@", hostName];
    self.autonomyCoordinator = [[ROBAutonomyCoordinator alloc] initWithRobotID:self.robotActionSenderID];
    self.autonomyCoordinator.delegate = self;
    __weak ROBMainViewController *missionOwner = self;
    [ROBRecycleMissionCoordinator shared].sendStatus = ^(NSData *data, NSUUID *device, NSUUID *session) {
        [missionOwner.autoNetServer sendFollowTargetMessage:data toDeviceID:device sessionID:session];
    };
    [ROBRecycleMissionCoordinator shared].stopBase = ^{
        ROBBaseControllerModel *stopped = [ROBBaseControllerModel new];
        stopped.touchPadPointL = CGPointMake(-1000, -1000);
        stopped.touchPadPointR = CGPointMake(-1000, -1000);
        stopped.tredBrakeLock = YES; stopped.flipperBrakeLock = YES;
        stopped.speed = 0; stopped.textInput = @"";
        [missionOwner.serialBox controllerId:@"Recycle Cans" controllerModelData:stopped];
        [missionOwner.serialBox stopBaseMotionAndDropHeartbeat];
    };
    [ROBRecycleMissionCoordinator shared].setCameraDemand = ^(BOOL active) {
        [missionOwner ensureBellyCameraRuntime];
        [missionOwner.bellyCameraWindowController setNavigationDemandActive:
            active || missionOwner.autonomyCoordinator.active || missionOwner.followPersonCoordinator.active];
    };
    [ROBRecycleMissionCoordinator shared].takeControl = ^{
        [missionOwner.autonomyCoordinator stopWithReason:@"Recycle Cans mission started"];
        [missionOwner.followPersonCoordinator stopWithReason:@"Recycle Cans mission started"];
        [missionOwner.serialBox switchToMasterControllerID:@"Recycle Cans"];
        [missionOwner publishControlAuthorityState];
    };
    [ROBRecycleMissionCoordinator shared].driveTreads = ^(NSInteger left, NSInteger right) {
        if (![ROBRecycleMissionCoordinator shared].active) { return; }
        ROBBaseControllerModel *model = [ROBBaseControllerModel new];
        model.touchPadPointL = CGPointMake(0, MAX(-255, MIN(255, left)) / 510.0);
        model.touchPadPointR = CGPointMake(0, MAX(-255, MIN(255, right)) / 510.0);
        model.speed = 100; // The mission already ramped and bounded signed demand.
        model.flipperBrakeLock = YES;
        model.textInput = @"";
        [missionOwner.serialBox controllerId:@"Recycle Cans" controllerModelData:model];
    };
    self.followPersonCoordinator = [[ROBFollowPersonCoordinator alloc] initWithRobotID:self.robotActionSenderID];
    self.followPersonCoordinator.delegate = self;
    self.stageShowCoordinator = [[ROBStageShowCoordinator alloc] init];
    self.stageShowCoordinator.delegate = self;
    [self.stageShowCoordinator reloadLocalImprovisationProvider];
    self.robotActionControllerCapabilities = @[];
    self.pendingRobotToolCalls = [NSMutableDictionary dictionary];
    self.pendingRobotActionRequests = [NSMutableDictionary dictionary];
    self.pendingRobotActionCancellations = [NSMutableDictionary dictionary];
    self.robotActionExecutionDeadlines = [NSMutableDictionary dictionary];
    self.geminiCancellingRobotToolCallIDs = [NSMutableSet set];
    self.timedOutRobotToolCallIDs = [NSMutableSet set];
    //-----
    //Initialize AutoNet
    self.autoNetServer = [[AutoNetServer alloc] initWithService:ROBControlPairing.serviceType
                                                          port:12345
                                                  dataDelegate:self];
    NSError *error = nil;
    [self.autoNetServer startAndReturnError:&error];
    if (error != nil) {
        NSLog(@"AutoNetServer Error, %@", [error localizedDescription]);
    }
    self.robotActionBridgeTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                                   target:self
                                                                 selector:@selector(robotActionBridgeTick:)
                                                                 userInfo:nil
                                                                  repeats:YES];
    //-----
    //Initilze R.O.B.
    self.robAI = [[ROBAI alloc] init];
    self.robAI.delegate = self;
    [self.robAI setMicrophoneConversationActive:NO];
    [[ROBInsta360CameraService shared] setGeminiFrameConsumer:self.robAI];
    
    self.serialBox = [ROBSerialBox new];
    [ROBBubbleRuntime shared].serialBox = self.serialBox;
    self.serialBox.delegate = self;
    [self.serialBox initialize_connection];
    [self configureArmRoutines];
    
    //---------------------------------------------------------
    //Enable one of these to auto allow a controller to take over... otherwise a controller is required to intiate robot control!
    //VRController
    [self.serialBox switchToMasterControllerID:@"Brain"];
    //---------------------------------------------------------
    
    self.speechBox = [ROBSpeechBox new];
    self.speechBox.delegate = self;

    // Hardware health announcements stay local and work without a Live model
    // or a diagnostics window. Use physical arm names, never Amber's swapped keys.
    __weak ROBMainViewController *weakArmSpeechOwner = self;
    [ROBArmFeedbackAlerts shared].announce = ^(NSString *text, BOOL isFault) {
        ROBMainViewController *owner = weakArmSpeechOwner;
        if (owner == nil || owner.runtimeIsShuttingDown) { return; }
        if (isFault) { [owner.speechBox stopIt:nil]; }
        [owner appendConversationText:text fromUser:NO];
        [owner.speechBox sayIt:text];
    };
    [[ROBArmFeedbackAlerts shared] start];

    // Start capture in wake-word mode. A recognized ROB/Robbie/Robot address
    // opens the bounded continuation window; unrelated room speech at launch
    // must not be treated as a failed Gemini turn.
    self.ignoreText = YES;
    [self.speechBox startRecognizer];
    
    self.outputLanguage = [[NSUserDefaults standardUserDefaults] valueForKey:@"outputLanguage"];
    [self.speechBox setOutputLanguage:self.outputLanguage];
    [self.robAI start];
    // The Messages bridge owns isolated text-only AI sessions. It never uses
    // this controller's SpeechBox or the embodied room-conversation session.
    [[ROBMessagesBridge shared] start];
    
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"ROBLowOverheadDiagnostics"]) {
        [self showROBControls];
        [self showROB_Torso_Controls];
        [self showROBNavigation];
    }
    [self ensureMainCameraRuntime];
    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"ROBLowOverheadDiagnostics"]) {
        [self synchronizeDevelopmentCameraDiagnostics];
    }

    [[ROBLocalControlService shared] configureWithSerial:self.serialBox speech:self.speechBox recordAssistantStatus:^(NSString *text) {
        [missionOwner appendConversationText:[NSString stringWithFormat:@"Codex assistant status: %@", text] fromUser:NO];
    } cameraDemand:^(BOOL active) {
        [missionOwner ensureMainCameraRuntime];
        [missionOwner.cameraViewController setLocalControlDemandActive:active];
    } stopBase:^{
        [missionOwner.serialBox stopBaseMotionAndDropHeartbeat];
    }];
    [[ROBLocalAgentBridge shared] setDelegate:(id<ROBLocalAgentDelegate>)self];
    [[ROBLocalAgentBridge shared] start];
    
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [NSApp activateIgnoringOtherApps:YES];
        [[self.tastsWindowController window] makeKeyAndOrderFront:nil];
        if (self.runtimeIsShuttingDown) return;
        [ROBCreditAutonomy.shared launch];
        [ROBAstraCopilotWindow showFor:self.robAI speechBox:self.speechBox];
        if (!self.speechBox.isSpeaking && !self.copilotVoiceInteractionID && ![self localPowerHasActiveMotion]) {
            NSString *ready = ROBCreditAutonomy.shared.active ? @"Cerebro is ready. Checking the camera for the scheduled task." :
                @"Cerebro is ready. Choose a credit percentage in ChatGPT Copilot, or say Rob to talk.";
            [self.speechBox sayCopilotReadback:ROBAstraCopilotWindow.speechPermissionNotice ?: ready completion:nil];
        }
    });
}

- (void)showControllerInputDiagnostics:(NSNotification *)notification
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey] &&
        notification.userInfo[@"ghostPreset"] == nil && notification.userInfo[@"animationPreview"] == nil) {
        return;
    }
    if (self.controllerDiagnosticsWindowController == nil) {
        SCNView *view = [[SCNView alloc] initWithFrame:NSMakeRect(0, 0, 960, 620)];
        // SceneKit's thousands of mesh descendants are not UI controls. Expose
        // one viewport element so reading the adjacent controls remains bounded.
        view.accessibilityElement = YES;
        view.accessibilityRole = NSAccessibilityImageRole;
        view.accessibilityLabel = @"ROB 3D model and planned arm path";
        view.accessibilityChildren = @[];
        NSWindow *window = [[NSWindow alloc]
            initWithContentRect:NSMakeRect(0, 0, 1330, 820)
                      styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                 NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable)
                        backing:NSBackingStoreBuffered
                          defer:NO];
        window.title = @"ROB Received VR Controller Diagnostics";
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(controllerDiagnosticsWindowWillClose:)
                                                     name:NSWindowWillCloseNotification
                                                   object:window];
        self.controllerDiagnosticsWindowController = [[NSWindowController alloc] initWithWindow:window];
        self.scnViewController = [[ROBSCNViewController alloc] initWithRobo_scnView:view];
        self.scnViewController.serialBox = self.serialBox;
        // Anchor both panes to the window. A root stack's fitting size can
        // change with live HUD/status text and repeatedly resize the SCNView.
        NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1330, 820)];
        content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        NSView *panel = self.scnViewController.ghostGesturePanel;
        view.translatesAutoresizingMaskIntoConstraints = NO;
        panel.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:view];
        [content addSubview:panel];
        [NSLayoutConstraint activateConstraints:@[
            [view.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [view.topAnchor constraintEqualToAnchor:content.topAnchor],
            [view.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
            [view.widthAnchor constraintGreaterThanOrEqualToConstant:650],
            [view.trailingAnchor constraintEqualToAnchor:panel.leadingAnchor],
            [panel.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
            [panel.topAnchor constraintEqualToAnchor:content.topAnchor],
            [panel.bottomAnchor constraintEqualToAnchor:content.bottomAnchor]
        ]];
        window.minSize = NSMakeSize(1020, 650);
        window.contentView = content;
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self.controllerDiagnosticsWindowController showWindow:self];
    NSString *ghostPreset = notification.userInfo[@"ghostPreset"];
    if ([ghostPreset isKindOfClass:NSString.class]) {
        [self.scnViewController reviewGhostPreset:ghostPreset];
    }
}

- (void)updateBaseIRFrontLeft:(NSInteger)frontLeft
                   frontRight:(NSInteger)frontRight
                         left:(NSInteger)left
                        right:(NSInteger)right
                     backLeft:(NSInteger)backLeft
                    backRight:(NSInteger)backRight
                     received:(NSTimeInterval)receivedAtUptime
{
    [self.scnViewController updateWithIRDistances:@[@(frontLeft), @(frontRight), @(left), @(right), @(backLeft), @(backRight)]
                                  receivedAtUptime:receivedAtUptime];
}

- (void)updateBaseLegacyIRWarningFront:(BOOL)front
                                  back:(BOOL)back
                              received:(NSTimeInterval)receivedAtUptime
{
    [self.scnViewController updateWithLegacyIRWarningFront:front
                                                      back:back
                                          receivedAtUptime:receivedAtUptime];
}

- (void)controllerDiagnosticsWindowWillClose:(NSNotification *)notification
{
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:NSWindowWillCloseNotification
                                                  object:notification.object];
    [self.scnViewController invalidate];
    self.scnViewController = nil;
    self.controllerDiagnosticsWindowController = nil;
}

- (void)developmentModeDidChange:(NSNotification *)notification
{
    [self synchronizeDevelopmentCameraDiagnostics];
    if (![[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey]) {
        [self.controllerDiagnosticsWindowController close];
    }
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self shutdownCerebroRuntime];
}

- (void)applicationWillTerminate:(NSNotification *)notification
{
    [self shutdownCerebroRuntime];
}

- (void)maestroDidConnect:(NSNotification *)notification
{
    ROBSerialBox *connectedSerialBox = notification.object;
    if (self.runtimeIsShuttingDown
        || connectedSerialBox == nil
        || connectedSerialBox != self.serialBox) {
        return;
    }

    // Startup is attempted before this event, but may be disabled or rejected.
    // Show only accepted commands as enabled. Slider drafts use the saved final
    // phase; neither a skipped startup nor opening a window grants motion.
    ROBTorsoControlsViewController *controls = self.torsoControlsViewController;
    if (controls != nil) {
        ROBServoSequencePhase *rest = [[ROBServoControlStore shared] startupPhaseAtIndex:2];
        BOOL starting = connectedSerialBox.isSafeNeckStartupInProgress;
        controls.headPan_enabled.state = (starting || (connectedSerialBox.neckPanCommandKnown
            && connectedSerialBox.commandedNeckPanTarget != ROBNeckSafetyTargetOff))
            ? NSControlStateValueOn : NSControlStateValueOff;
        controls.headTilt_enabled.state = (starting || (connectedSerialBox.lowerNeckTiltCommandKnown
            && connectedSerialBox.commandedLowerNeckTiltTarget != ROBNeckSafetyTargetOff))
            ? NSControlStateValueOn : NSControlStateValueOff;
        controls.headUpperNeckTilt_enabled.state = (starting || (connectedSerialBox.upperNeckTiltCommandKnown
            && connectedSerialBox.commandedUpperNeckTiltTarget != ROBNeckSafetyTargetOff))
            ? NSControlStateValueOn : NSControlStateValueOff;
        controls.headPan.integerValue = connectedSerialBox.neckPanCommandKnown
                && connectedSerialBox.commandedNeckPanTarget
                    != ROBNeckSafetyTargetOff
            ? connectedSerialBox.commandedNeckPanTarget
            : rest.panTarget;
        controls.headTilt.integerValue =
            connectedSerialBox.lowerNeckTiltCommandKnown
                && connectedSerialBox.commandedLowerNeckTiltTarget
                    != ROBNeckSafetyTargetOff
            ? connectedSerialBox.commandedLowerNeckTiltTarget
            : rest.lowerTarget;
        controls.headUpperNeckTilt.integerValue =
            connectedSerialBox.upperNeckTiltCommandKnown
                && connectedSerialBox.commandedUpperNeckTiltTarget
                    != ROBNeckSafetyTargetOff
            ? connectedSerialBox.commandedUpperNeckTiltTarget
            : rest.upperTarget;
    }

    // ROBSerialBox owns startup and reports any disabled/rejected state.
    // This observer only mirrors its accepted commands and saved drafts.
}

- (void)shutdownCerebroRuntime
{
    [ROBCameraPower cancelPendingSleep];
    if (self.runtimeIsShuttingDown) {
        return;
    }
    self.runtimeIsShuttingDown = YES;
    if (ROBCreditAutonomy.shared.active) [ROBCreditAutonomy.shared stop:@"Cerebro closed the active allocation."];
    self.copilotVoiceAttentionUntil = 0;
    self.copilotVoiceInteractionID = nil;
    [self clearLocalPowerWake];
    self.copilotMayStartAttentionAfterReply = nil;
    self.copilotSpokenTurn = nil;
    [self finishCopilotCamera:@"cancelled" detail:@"Cerebro is shutting down."];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [self.robAI cancelCopilot];
    [[ROBLocalControlService shared] shutdown];
    [[ROBArmFeedbackAlerts shared] stop];
    [self.robotActionBridgeTimer invalidate];
    self.robotActionBridgeTimer = nil;
    [self stopHandWaveFocus];

    for (NSString *callID in self.pendingRobotActionRequests.allKeys) {
        ROBRobotActionMessage *request = self.pendingRobotActionRequests[callID];
        ROBRobotActionMessage *cancellation =
            [ROBRobotActionMessage actionCancelWithCallID:callID
                                                   reason:@"Cerebro is shutting down; stop or hold safely"
                                                 senderID:self.robotActionSenderID
                                              recipientID:request.recipientID];
        [self sendRobotActionMessage:cancellation];
    }
    self.localAmberGestureCallID = nil;
    (void)[[ROBAmberGestureExecutor shared]
        cancelCurrentGestureWithReason:@"Cerebro is shutting down"];
    (void)[[ROBAmberGestureExecutor shared] requestPriorityHold];
    [[ROBAmberDebugAuthority shared] revoke];
    [[ROBArmRoutineCoordinator shared] suspendForApplicationRestartWithReason:@"Cerebro is shutting down"];
    [[ROBAmberGatewayTunnel shared] disconnect];
    [[ROBMessagesBridge shared] stop];
    [self.baseSerialConsoleWindowController close];
    self.baseSerialConsoleWindowController = nil;
    [[ROBInsta360CameraService shared] setGeminiVideoDemandActive:NO];
    [[ROBInsta360CameraService shared] setGeminiFrameConsumer:nil];
    [self.robAI disconnect];
    if (self.stageShowCoordinator.isRunning) {
        [self.stageShowCoordinator cancelWithReason:@"Cerebro is shutting down"];
    }
    [[ROBRecycleMissionCoordinator shared] stopWithReason:@"Cerebro shutting down"];
    [self.autonomyCoordinator shutdown];
    [self.followPersonCoordinator shutdown];
    [self.bellyCameraWindowController setNavigationDemandActive:NO];
    [self.speechBox shutdown];
}

#pragma mark - Local agent camera interface

- (NSDictionary *)localAgentStatus
{
    ROBSerialBox *serial = self.serialBox;
    BOOL known = serial.neckCommandStateKnown;
    BOOL idle = !self.copilotCameraSession && ![ROBTorsoControlCenter shared].hasReviewedTurn && !self.followPersonCoordinator.active && !self.autonomyCoordinator.active
        && ![ROBArmRoutineCoordinator shared].ownsPhysicalMotion
        && ![ROBRecycleMissionCoordinator shared].active && ![ROBAnimationPlayback shared].isRunning
        && !self.stageShowCoordinator.isRunning && self.pendingRobotActionRequests.count == 0;
    BOOL settled = known && !serial.safeNeckStartupInProgress
        && !serial.personTrackingUprightTransitionActive && !serial.personTrackingPostureSequenceActive
        && NSProcessInfo.processInfo.systemUptime >= serial.neckCommandReadyAtUptime;
    return @{
        @"appVersion": [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"",
        @"build": [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"",
        @"copilotMicrophoneReady": @(self.speechBox.isLocalCopilotVoiceReady),
        @"visitorGreetingEnabled": @(ROBVisitorGreeting.enabled),
        @"visitorGreetingsCompleted": @(self.visitorGreeting.completedGreetings),
        @"visitorGreetingScene": ROBVisitorGreeting.enabled ? ROBCopilotRoomAttention.sceneStatus : @{},
        @"awaitingWakeFollowUp": @(self.awaitingWakeFollowUp),
        @"cameraPowerStandby": @(ROBCameraPower.isStandby),
        @"cameraPowerStatus": ROBCameraPower.statusText,
        @"lastCameraPowerOperation": ROBCameraPower.lastOperation,
        @"copilotVoiceInput": self.speechBox.copilotVoiceInputDiagnostics ?: @{},
        @"copilotFilmingAnnouncementsEnabled": @(ROBCopilotFilmingNotice.enabled),
        @"copilotFilmingGroupConfigured": @(ROBCopilotFilmingNotice.configured),
        @"copilotVoiceReviewPending": @(self.copilotReviewToken != nil),
        @"cameraHoldAvailable": @(idle),
        @"headTrackingEnabled": @(self.personHeadTrackingEnabled),
        @"cameraAdjustmentAvailable": @(idle && settled),
        @"followActive": @(self.followPersonCoordinator.active),
        @"autonomyActive": @(self.autonomyCoordinator.active),
        @"showActive": @(self.stageShowCoordinator.isRunning),
        @"neck": @{@"known": @(known), @"pan": @(serial.commandedNeckPanTarget),
            @"lower": @(serial.commandedLowerNeckTiltTarget), @"upper": @(serial.commandedUpperNeckTiltTarget),
            @"readyAtUptime": @(serial.neckCommandReadyAtUptime),
            @"safetyStatus": serial.neckCommandSafetyStatus ?: @"Unavailable",
            @"measuredShaftFeedback": @NO}
    };
}

- (NSDictionary *)localAgentNudgeAxis:(NSString *)axis delta:(NSInteger)delta expected:(NSDictionary<NSString *, NSNumber *> *)expected
{
    if (ROBCameraPower.isStandby || ![NSThread isMainThread] || ![ROBLocalAgentBridge shared].cameraHoldActive
        || delta == 0 || delta < -100 || delta > 100
        || (![[self localAgentStatus][@"cameraAdjustmentAvailable"] boolValue])) {
        return @{@"accepted": @NO, @"error": @"Camera is not held, idle and settled, or the nudge is outside its bound."};
    }
    ROBSerialBox *serial = self.serialBox;
    NSInteger pan = serial.commandedNeckPanTarget;
    NSInteger lower = serial.commandedLowerNeckTiltTarget;
    NSInteger upper = serial.commandedUpperNeckTiltTarget;
    if (pan != expected[@"pan"].integerValue || lower != expected[@"lower"].integerValue
        || upper != expected[@"upper"].integerValue) {
        return @{@"accepted": @NO, @"error": @"Neck command changed after the status read. Read status again."};
    }
    ROBNeckSafetyConfig config = serial.neckSafetyConfiguration;
    if ([axis isEqualToString:@"upper"]) upper += delta;
    else if ([axis isEqualToString:@"pan"]) pan += delta;
    else return @{@"accepted": @NO, @"error": @"Only pan and upper tilt are available."};
    ROBNeckSafetyResult checked;
    config.cameraLevelingEnabled = false; // operator targets are exact, as in Servo Control
    if (!ROBNeckSafetyApply(&config, (int32_t)pan, (int32_t)lower, (int32_t)upper, &checked)
        || checked.panTarget != pan || checked.lowerTarget != lower || checked.upperTarget != upper) {
        return @{@"accepted": @NO, @"error": @"Requested nudge reaches a configured neck limit. No command submitted."};
    }
    ROBNeckCommandDisposition disposition = [serial requestOperatorNeckPosePanTarget:pan lowerTarget:lower upperTarget:upper];
    return @{@"accepted": @(disposition == ROBNeckCommandDispositionAppliedCommand),
        @"disposition": @(disposition), @"status": [self localAgentStatus],
        @"detail": @"Commanded targets only; inspect a fresh camera frame after settling."};
}

- (void)localAgentStop
{
    [self.stageShowCoordinator cancelWithReason:@"Local agent software stop"];
    [self applyPrioritySoftwareStopWithReason:@"Local agent software stop"];
}

#pragma mark - Controller-authorized autonomy

- (void)applyPrioritySoftwareStopWithReason:(NSString *)reason
{
    self.personHeadTrackingEnabled = NO;
    [self.visitorGreeting dismissVisit];
    if (ROBCreditAutonomy.shared.active || ROBCreditAutonomy.shared.queuedForLaunch) { [ROBCreditAutonomy.shared stop:@"Robot Stop ended the credit session."]; [self.robAI cancelCopilot]; }
    [ROBCameraPower cancelPendingSleep];
    [[ROBTorsoControlCenter shared] cancelReviewedTurn];
    self.copilotVoiceAttentionUntil = 0;
    self.copilotVoiceInteractionID = nil;
    [self clearLocalPowerWake];
    self.copilotMayStartAttentionAfterReply = nil;
    self.copilotSpokenTurn = nil;
    [self finishCopilotCamera:@"cancelled" detail:reason];
    [self.robAI cancelCopilot];
    [[ROBAnimationPlayback shared] stopWithReason:reason];
    [[ROBRecycleMissionCoordinator shared] stopWithReason:reason];
    [[ROBShowMotionCoordinator shared] stop];
    [[ROBArmRoutineCoordinator shared] cancelWithReason:reason];
    self.currentPersonTrackingID = -1;
    self.followingMode = false;
    [self.speechBox stopIt:nil];
    if (self.autonomyCoordinator.active) {
        [self.autonomyCoordinator stopWithReason:reason];
    }
    if (self.followPersonCoordinator.active) {
        [self.followPersonCoordinator stopWithReason:reason];
    }
    [self.serialBox stopBaseMotionAndDropHeartbeat];
    [self.serialBox switchToMasterControllerID:@"Brain"];
    [self publishControlAuthorityState];
    NSLog(@"Priority software stop applied: %@. Amber hold is handled by the explicit arm stop lane.", reason);
}

#pragma mark - Stage show coordinator

- (void)stageShowCoordinatorWillStart:(ROBStageShowCoordinator *)coordinator
{
    [self.robAI cancelDualDialogue];
    [self.speechBox stopIt:nil];
    [self applyPrioritySoftwareStopWithReason:@"Stage show is acquiring motion authority"];
    (void)[[ROBAmberGestureExecutor shared] cancelCurrentGestureWithReason:@"Stage show is starting"];
}

- (void)stageShowCoordinator:(ROBStageShowCoordinator *)coordinator
                       speak:(NSString *)text
                       cueID:(NSString *)cueID
{
    __weak ROBStageShowCoordinator *weakCoordinator = coordinator;
    [self.speechBox sayStageShowText:text completion:^(BOOL finished) {
        ROBStageShowCoordinator *strongCoordinator = weakCoordinator;
        if (strongCoordinator == nil) {
            return;
        }
        // A cancellation is still a terminal synthesizer event. If the show
        // itself was stopped, speechDidFinish safely ignores this callback.
        [strongCoordinator speechDidFinish];
    }];
}

- (void)stageShowCoordinator:(ROBStageShowCoordinator *)coordinator
           requestGeminiTurn:(NSString *)prompt
                       cueID:(NSString *)cueID
                   requestID:(NSString *)requestID
                     timeout:(NSTimeInterval)timeout
{
    if (self.robAI.isLiveSessionReady) {
        [self.robAI sendText:prompt contextID:requestID];
    } else {
        (void)[coordinator failGeminiTurn:@"The selected live AI is unavailable" requestID:requestID];
    }
}

- (void)stageShowCoordinator:(ROBStageShowCoordinator *)coordinator
            cancelGeminiTurn:(NSString *)requestID
{
    [self.robAI cancelTextTurnWithContextID:requestID];
}

- (void)stageShowCoordinator:(ROBStageShowCoordinator *)coordinator
              requestGesture:(NSString *)name
                       cueID:(NSString *)cueID
                     timeout:(NSTimeInterval)timeout
{
    NSString *gestureRequestID = [coordinator.currentGestureRequestID copy];
    // The startup workflow retains its separate two-arm completion requirement.
    if ([coordinator.liveStartupGestureName isEqualToString:name]) {
        NSDictionary *preflight = [[ROBAmberGestureExecutor shared]
            preflightLocallyConfirmedGesture:name];
        NSArray *preflightArms = [preflight[@"arms"] isKindOfClass:NSArray.class]
            ? preflight[@"arms"] : @[];
        BOOL coversBothArms = [[NSSet setWithArray:preflightArms]
            isEqualToSet:[NSSet setWithArray:@[@"left", @"right"]]];
        if (![preflight[@"status"] isEqualToString:@"ready"] || !coversBothArms) {
            NSString *detail = [preflight[@"detail"] isKindOfClass:NSString.class]
                ? preflight[@"detail"]
                : @"The locally confirmed wake gesture did not pass its final two-arm preflight.";
            (void)[coordinator completeGestureWithSuccess:NO detail:detail];
            return;
        }

        __weak ROBStageShowCoordinator *weakCoordinator = coordinator;
        NSString *expectedGesture = [name copy];
        void (^completion)(NSDictionary *) = ^(NSDictionary *result) {
            ROBStageShowCoordinator *strongCoordinator = weakCoordinator;
            if (strongCoordinator == nil ||
                ![strongCoordinator.liveStartupGestureName isEqualToString:expectedGesture]) {
                return;
            }
            NSString *status = [result[@"status"] isKindOfClass:NSString.class]
                ? result[@"status"] : @"failed";
            BOOL measured = [result[@"measured"] boolValue];
            NSArray *arms = [result[@"arms"] isKindOfClass:NSArray.class]
                ? result[@"arms"] : @[];
            BOOL measuredBothArms = [[NSSet setWithArray:arms]
                isEqualToSet:[NSSet setWithArray:@[@"left", @"right"]]];
            BOOL success = [status isEqualToString:@"completed"]
                && measured && measuredBothArms;
            NSString *detail = [result[@"detail"] isKindOfClass:NSString.class]
                ? result[@"detail"] : nil;
            if (detail.length == 0 && success) {
                NSNumber *maximumError = result[@"maximum_tracking_error_rad"];
                detail = [NSString stringWithFormat:
                    @"Two-arm wake gesture reached measured completion (maximum error %@ rad).",
                    maximumError ?: @"unknown"];
            } else if (detail.length == 0) {
                detail = @"The two-arm wake gesture did not produce a measured terminal result.";
            }
            (void)[strongCoordinator completeGestureWithSuccess:success detail:detail requestID:gestureRequestID];
        };
        if (coordinator.liveStartupIsControllerAuthorized) {
            [[ROBAmberGestureExecutor shared]
                executeControllerApprovedGesture:name
                completion:completion];
        } else {
            [[ROBAmberGestureExecutor shared]
                executeLocallyConfirmedGesture:name
                completion:completion];
        }
        return;
    }

    NSData *revision = [[ROBAmberGestureCatalog shared] stageRevisionForGesture:name];
    if (revision != nil) {
        if (![coordinator authorizesStageGesture:name revision:revision]) {
            (void)[coordinator completeGestureWithSuccess:NO
                detail:@"This approved arm pose was not authorized for this show run, or its revision changed."
                requestID:gestureRequestID];
            return;
        }
        __weak ROBStageShowCoordinator *weakCoordinator = coordinator;
        [[ROBAmberGestureExecutor shared] executeStageApprovedGesture:name revision:revision completion:^(NSDictionary *result) {
            BOOL success = [result[@"status"] isEqualToString:@"completed"] && [result[@"measured"] boolValue];
            NSString *detail = [result[@"detail"] isKindOfClass:NSString.class] ? result[@"detail"]
                : (success ? @"Approved arm pose reached measured completion." : @"Arm pose did not reach measured completion.");
            (void)[weakCoordinator completeGestureWithSuccess:success detail:detail requestID:gestureRequestID];
        }];
        return;
    }

    NSArray<ROBSaberTransform *> *transforms =
        [[ROBSaberChoreographyCatalog shared] transformsForGesture:name];
    if (transforms == nil) {
        (void)[coordinator completeGestureWithSuccess:NO
                                                detail:@"Gesture is not in the calibrated Stage Show choreography catalog"];
        return;
    }
    if (![ROBSaberSafetyGate shared].isArmed) {
        (void)[coordinator completeGestureWithSuccess:NO
                                                detail:@"Supervised saber choreography is not armed by the operator"];
        return;
    }
    if (self.serialBox == nil) {
        (void)[coordinator completeGestureWithSuccess:NO detail:@"Amber arm controller is unavailable"];
        return;
    }
    NSTimeInterval sequenceDuration = 0;
    for (ROBSaberTransform *transform in transforms) sequenceDuration += transform.duration;
    if (sequenceDuration > timeout) {
        (void)[coordinator completeGestureWithSuccess:NO detail:@"Gesture cue is shorter than its bounded choreography"];
        return;
    }
    self.saberChoreographyGeneration += 1;
    [self executeSaberTransforms:transforms index:0
                      generation:self.saberChoreographyGeneration coordinator:coordinator];
}

- (void)executeSaberTransforms:(NSArray<ROBSaberTransform *> *)transforms
                         index:(NSUInteger)index
                    generation:(NSUInteger)generation
                   coordinator:(ROBStageShowCoordinator *)coordinator
{
    if (generation != self.saberChoreographyGeneration || ![ROBSaberSafetyGate shared].isArmed) return;
    if (index >= transforms.count) {
        (void)[coordinator completeGestureWithSuccess:YES detail:@"Supervised saber choreography completed"];
        return;
    }
    ROBSaberTransform *transform = transforms[index];
    BOOL accepted = [self.serialBox commandRightAmberSaberX:transform.x y:transform.y z:transform.z
                                                       roll:transform.roll pitch:transform.pitch yaw:transform.yaw
                                                   duration:transform.duration];
    if (!accepted) {
        (void)[coordinator completeGestureWithSuccess:NO detail:@"Saber transform failed the actuator-side bounds check"];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(transform.duration * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self executeSaberTransforms:transforms index:index + 1 generation:generation coordinator:coordinator];
    });
}

- (void)stageShowCoordinatorDidRequestStop:(ROBStageShowCoordinator *)coordinator
{
    self.saberChoreographyGeneration += 1;
    [ROBSaberSafetyGate shared].isArmed = NO;
    (void)[[ROBAmberGestureExecutor shared]
        cancelCurrentGestureWithReason:@"Stage show stopped; hold the measured arm pose"];
    (void)[[ROBAmberGestureExecutor shared] requestPriorityHold];
    [self applyPrioritySoftwareStopWithReason:@"Stage show stopped"];
}

- (void)autonomyCoordinator:(ROBAutonomyCoordinator *)coordinator
             applyLeftTread:(double)leftTread
                 rightTread:(double)rightTread
                 speedScale:(double)speedScale
{
    if (!coordinator.active || self.serialBox == nil) {
        return;
    }

    ROBBaseControllerModel *model = [ROBBaseControllerModel new];
    model.touchPadPointL = CGPointMake(0.0, MAX(-0.25, MIN(0.25, leftTread)));
    model.touchPadPointR = CGPointMake(0.0, MAX(-0.25, MIN(0.25, rightTread)));
    model.Lat = 0;
    model.Long = 0;
    model.tredBrakeLock = false;
    model.flipperForwardIsDown = false;
    model.flipperRelaxBrake = false;
    model.flipperBackwardIsDown = false;
    model.flipperBrakeLock = true;
    model.lact1 = false;
    model.lact2 = false;
    model.lact3 = false;
    model.speed = MAX(5.0, MIN(35.0, speedScale * 100.0));
    model.speed_playPause = false;
    model.speed_forward_reverse = true;
    model.textInput = @"";
    [self.serialBox controllerId:@"Autonomous" controllerModelData:model];
    if (![self.serialBox.masterControllerID isEqualToString:@"Autonomous"]) {
        [self.serialBox switchToMasterControllerID:@"Autonomous"];
        [self publishControlAuthorityState];
    }
}

#pragma mark - Controller-authorized person follow

- (void)followPersonCoordinator:(ROBFollowPersonCoordinator *)coordinator
        setMainCameraDemandActive:(BOOL)active
{
    if (active) {
        [self ensureMainCameraRuntime];
    }
    [self.cameraViewController setFollowVideoDemandActive:active];
}

- (BOOL)followPersonCoordinatorPrepareTrackingPose:(ROBFollowPersonCoordinator *)coordinator
{
    if (!coordinator.active || self.serialBox == nil) {
        return NO;
    }
    [[ROBRecycleMissionCoordinator shared] stopWithReason:@"Visual follow mode was authorized"];
    if (self.autonomyCoordinator.active) {
        [self.autonomyCoordinator stopWithReason:@"Visual follow mode was authorized"];
    }
    return [self.serialBox prepareNeckForPersonFollow];
}

- (void)followPersonCoordinator:(ROBFollowPersonCoordinator *)coordinator
                 applyLeftTread:(double)leftTread
                     rightTread:(double)rightTread
                     speedScale:(double)speedScale
{
    if (!coordinator.active || self.serialBox == nil) {
        return;
    }
    ROBBaseControllerModel *model = [ROBBaseControllerModel new];
    model.touchPadPointL = CGPointMake(0.0, MAX(-0.20, MIN(0.20, leftTread)));
    model.touchPadPointR = CGPointMake(0.0, MAX(-0.20, MIN(0.20, rightTread)));
    model.Lat = 0;
    model.Long = 0;
    model.tredBrakeLock = false;
    model.flipperForwardIsDown = false;
    model.flipperRelaxBrake = false;
    model.flipperBackwardIsDown = false;
    model.flipperBrakeLock = true;
    model.lact1 = false;
    model.lact2 = false;
    model.lact3 = false;
    model.speed = MAX(5.0, MIN(20.0, speedScale * 100.0));
    model.speed_playPause = false;
    model.speed_forward_reverse = true;
    model.textInput = @"";
    [self.serialBox controllerId:@"Follow" controllerModelData:model];
    if (![self.serialBox.masterControllerID isEqualToString:@"Follow"]) {
        [self.serialBox switchToMasterControllerID:@"Follow"];
        [self publishControlAuthorityState];
    }
}

- (void)followPersonCoordinatorDidRequestBaseStop:(ROBFollowPersonCoordinator *)coordinator
{
    if ([self.serialBox.masterControllerID isEqualToString:@"Follow"]) {
        [self.serialBox stopBaseMotionAndDropHeartbeat];
        [self.serialBox switchToMasterControllerID:@"Brain"];
        [self publishControlAuthorityState];
    }
}

- (void)followPersonCoordinator:(ROBFollowPersonCoordinator *)coordinator
                    applyNeckPan:(float)pan
                            tilt:(float)tilt
{
    if (coordinator.active) {
        [self.serialBox applyVisionNeckPan:pan tilt:tilt];
    }
}

- (void)followPersonCoordinator:(ROBFollowPersonCoordinator *)coordinator
             applyTorsoRotation:(float)rotation
{
    if (coordinator.active) {
        [self.serialBox applyVisionTorsoActive:YES rotation:rotation];
    }
}

- (void)followPersonCoordinatorDidRequestActuatorRelease:(ROBFollowPersonCoordinator *)coordinator
{
    [self.serialBox applyVisionTorsoActive:NO rotation:0];
}

- (void)followPersonCoordinator:(ROBFollowPersonCoordinator *)coordinator
                    publishData:(NSData *)data
                   controllerID:(NSUUID *)controllerID
                      sessionID:(NSUUID *)sessionID
{
    [self.autoNetServer sendFollowTargetMessage:data
                                     toDeviceID:controllerID
                                       sessionID:sessionID];
}

- (void)autonomyCoordinatorDidRequestBaseStop:(ROBAutonomyCoordinator *)coordinator
{
    [self.serialBox stopBaseMotionAndDropHeartbeat];
    if ([self.serialBox.masterControllerID isEqualToString:@"Autonomous"]) {
        [self.serialBox switchToMasterControllerID:@"Brain"];
        [self publishControlAuthorityState];
    }
}

- (void)autonomyCoordinator:(ROBAutonomyCoordinator *)coordinator
              publishStatus:(ROBAutonomySessionMessage *)status
{
    NSData *archive = [ROBAutonomySessionWireCodec archiveMessage:status
                                                     legacySender:self.robotActionSenderID];
    if (archive != nil) {
        [self.autoNetServer sendMessage:archive];
    }
}

- (void)autonomyCoordinator:(ROBAutonomyCoordinator *)coordinator
   requestConversationPrompt:(NSString *)prompt
{
    NSInteger wordiness = self.torsoControlsViewController.speechWordinessChoice.selectedSegment;
    [self.robAI sendText:prompt speechWordiness:wordiness];
}


- (void) startListeningAgain
{
    self.ignoreText = NO;
    [self.robAI setMicrophoneConversationActive:YES];
    [self.speechBox startRecognizer];
    [self resetSpeechResponseAttentionTimer];
}


- (void) beginToIgnore
{
    self.ignoreText = YES;
    [self.robAI setMicrophoneConversationActive:NO];
}

- (void) didSeeNewPeople:(NSArray *)observations {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.autonomyCoordinator updatePersonVisible:observations.count > 0];
        VNFaceObservation *best = nil;
        for (VNFaceObservation *observation in observations) {
            if (observation.confidence > 0.6
                && (best == nil || observation.confidence > best.confidence)) {
                best = observation;
            }
        }
        self.faceDetectionTrackingActive = best != nil;
        if (best != nil && !self.faceIdentityTrackingActive) {
            // Generic face detection is a fallback for acquisition only. Once
            // identity tracking is active, its spatial box has sole authority.
            NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
            self.lastFaceTrackingBoundingBoxValue =
                [NSValue valueWithRect:best.boundingBox];
            self.lastFaceTrackingObservationUptime = now;
            double distance = [self
                personTrackingDistanceMetersInNormalizedRect:best.boundingBox];
            [self trackingPerson:@"detected-face"
                               x:(float)CGRectGetMidX(best.boundingBox)
                               y:(float)CGRectGetMidY(best.boundingBox)
                               z:isfinite(distance) ? (float)distance : -1.0f];
        }
    });
}

- (void)trackFaceBoundingBox:(CGRect)boundingBox
{
    NSAssert(NSThread.isMainThread, @"Face tracking targets are main-thread owned");
    if (!self.personHeadTrackingEnabled) {
        self.lastPersonTrackingUpdateUptime = 0;
        return;
    }

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    self.lastFaceTrackingBoundingBoxValue = [NSValue valueWithRect:boundingBox];
    self.lastFaceTrackingObservationUptime = now;

    ROBPersonTrackingObservation *pose = self.lastMainPoseTrackingObservation;
    BOOL poseIsFresh = pose != nil
        && now - self.lastMainPoseTrackingObservationUptime
            <= kROBPersonTrackingMainPoseFreshnessSeconds;
    CGFloat faceX = CGRectGetMidX(boundingBox);
    CGFloat faceY = CGRectGetMidY(boundingBox);
    BOOL poseMatchesFace = poseIsFresh
        && fabs(pose.headX - faceX) <= MAX(0.12, boundingBox.size.width * 2.5)
        && fabs(pose.headY - faceY) <= MAX(0.16, boundingBox.size.height * 2.5);
    if (poseMatchesFace) {
        CGRect bodyBounds = CGRectMake(
            pose.boundsX,
            pose.boundsY,
            pose.boundsWidth,
            pose.boundsHeight
        );
        double distance = [self personTrackingDistanceMetersInNormalizedRect:bodyBounds];
        // The face owns angular tracking while its observations are fresh.
        // A matching body supplies depth/association, not a second head aim.
        // An unchanged face box can simply mean the person is holding still.
        [self trackingPerson:@"main-camera-face-pose"
                           x:(float)faceX
                           y:(float)faceY
                           z:isfinite(distance) ? (float)distance : -1.0f];
        return;
    }
    double distance = [self personTrackingDistanceMetersInNormalizedRect:boundingBox];
    [self trackingPerson:@"recognized-face"
                       x:(float)faceX
                       y:(float)faceY
                       z:isfinite(distance) ? (float)distance : -1.0f];
}

- (void)didTrackHumanPoses:(NSArray<ROBPersonTrackingObservation *> *)observations
{
    NSAssert(NSThread.isMainThread, @"Main-camera pose tracking is main-thread owned");
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSMutableArray<ROBPersonTrackingObservation *> *usable = [NSMutableArray array];
    for (ROBPersonTrackingObservation *candidate in observations) {
        if (candidate.confidence >= 0.25) {
            [usable addObject:candidate];
        }
    }
    if (usable.count == 0) return;

    CGRect faceBounds = self.lastFaceTrackingBoundingBoxValue.rectValue;
    BOOL faceIsFresh = self.lastFaceTrackingBoundingBoxValue != nil
        && now - self.lastFaceTrackingObservationUptime
            <= kROBPersonTrackingFaceFreshnessSeconds;
    ROBPersonTrackingObservation *selected = nil;
    double bestScore = DBL_MAX;
    for (ROBPersonTrackingObservation *candidate in usable) {
        double referenceX = faceIsFresh
            ? CGRectGetMidX(faceBounds)
            : (self.lastMainPoseTrackingObservation != nil
                ? self.lastMainPoseTrackingObservation.headX : 0.5);
        double referenceY = faceIsFresh
            ? CGRectGetMidY(faceBounds)
            : (self.lastMainPoseTrackingObservation != nil
                ? self.lastMainPoseTrackingObservation.headY : 0.5);
        double dx = candidate.headX - referenceX;
        double dy = candidate.headY - referenceY;
        double score = dx * dx + dy * dy;
        if (!faceIsFresh && self.lastMainPoseTrackingObservation == nil) {
            score -= candidate.confidence * 0.08;
        }
        if (score < bestScore) {
            selected = candidate;
            bestScore = score;
        }
    }
    if (selected == nil) return;
    if (faceIsFresh
        && (fabs(selected.headX - CGRectGetMidX(faceBounds))
                > MAX(0.12, faceBounds.size.width * 2.5)
            || fabs(selected.headY - CGRectGetMidY(faceBounds))
                > MAX(0.16, faceBounds.size.height * 2.5))) {
        // A different body must not steal a fresh recognized face lock.
        return;
    }

    self.lastMainPoseTrackingObservation = selected;
    self.lastMainPoseTrackingObservationUptime = now;
    // Keep body observations available for distance and reacquisition, but
    // never let an independent pose callback compete with a fresh face.
    if (faceIsFresh) return;

    CGRect bodyBounds = CGRectMake(
        selected.boundsX,
        selected.boundsY,
        selected.boundsWidth,
        selected.boundsHeight
    );
    double distance = [self personTrackingDistanceMetersInNormalizedRect:bodyBounds];
    float x = (float)selected.headX;
    float y = (float)selected.headY;
    NSString *source = @"main-camera-pose";
    [self trackingPerson:source
                       x:x
                       y:y
                       z:isfinite(distance) ? (float)distance : -1.0f];
}

- (double)personTrackingDistanceMetersInNormalizedRect:(CGRect)rect
{
    ROBAlignedDepthFrame *frame = self.latestAlignedDepthFrame;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (frame == nil
        || now - self.latestAlignedDepthReceivedUptime > 1.0
        || frame.width == 0
        || frame.height == 0) {
        return NAN;
    }
    CGRect clipped = CGRectIntersection(
        CGRectMake(0, 0, 1, 1),
        CGRectInset(rect, rect.size.width * 0.22, rect.size.height * 0.16)
    );
    if (CGRectIsNull(clipped) || clipped.size.width <= 0 || clipped.size.height <= 0) {
        return NAN;
    }

    NSUInteger x0 = MIN(frame.width - 1, (NSUInteger)floor(clipped.origin.x * frame.width));
    NSUInteger x1 = MIN(frame.width - 1, (NSUInteger)ceil(CGRectGetMaxX(clipped) * frame.width));
    // Vision uses a lower-left origin; aligned depth rows use upper-left.
    NSUInteger y0 = MIN(frame.height - 1, (NSUInteger)floor((1.0 - CGRectGetMaxY(clipped)) * frame.height));
    NSUInteger y1 = MIN(frame.height - 1, (NSUInteger)ceil((1.0 - clipped.origin.y) * frame.height));
    NSUInteger xStep = MAX(1, (x1 - x0) / 6);
    NSUInteger yStep = MAX(1, (y1 - y0) / 7);
    const uint16_t *pixels = (const uint16_t *)frame.millimetersLittleEndian.bytes;
    uint16_t samples[80] = {0};
    NSUInteger count = 0;
    for (NSUInteger y = y0; y <= y1 && count < 80; y += yStep) {
        for (NSUInteger x = x0; x <= x1 && count < 80; x += xStep) {
            uint16_t millimeters = CFSwapInt16LittleToHost(pixels[y * frame.width + x]);
            if (millimeters >= 300 && millimeters <= 8000) {
                samples[count++] = millimeters;
            }
            if (x1 - x < xStep) break;
        }
        if (y1 - y < yStep) break;
    }
    if (count < 5) return NAN;
    qsort(samples, count, sizeof(uint16_t), ROBCompareUInt16);
    return (double)samples[count / 2] / 1000.0;
}

- (void)insta360HumanPoseDidUpdate:(NSNotification *)notification
{
    NSAssert(NSThread.isMainThread, @"Insta360 pose selection is main-thread owned");
    if (!self.personHeadTrackingEnabled) {
        return;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    BOOL mainTargetIsFresh = now - self.lastFaceTrackingObservationUptime
            <= kROBPersonTrackingFaceFreshnessSeconds
        || now - self.lastMainPoseTrackingObservationUptime
            <= kROBPersonTrackingMainPoseFreshnessSeconds;
    if (mainTargetIsFresh) return;

    NSArray<ROBPersonTrackingObservation *> *observations =
        [notification.userInfo[@"observations"] isKindOfClass:NSArray.class]
            ? notification.userInfo[@"observations"] : @[];
    ROBPersonTrackingObservation *selected = nil;
    double selectedDelta = 0;
    double bestScore = DBL_MAX;
    for (ROBPersonTrackingObservation *candidate in observations) {
        if (candidate.confidence < 0.25
            || now - candidate.capturedAtUptime
                > kROBPersonTrackingInstaPoseFreshnessSeconds) {
            continue;
        }
        // This camera stream is face-relative. Its fixed optical center is
        // slightly right of the stitched midpoint so a coarse panoramic re-aim
        // hands the face to the middle of the main camera instead of its edge.
        double delta = (candidate.headX
            - [ROBInsta360TrackingCalibration forwardCenterX]) * 360.0;
        double score = fabs(delta) - candidate.confidence * 12.0;
        if (score < bestScore) {
            selected = candidate;
            selectedDelta = delta;
            bestScore = score;
        }
    }
    if (selected == nil) return;

    // The panorama authorizes only a coarse horizontal re-aim. Main-camera
    // face/body pose must reacquire before vertical or distance tracking resumes.
    float syntheticX = (float)MAX(0.0, MIN(1.0, 0.5 + selectedDelta / 120.0));
    self.lastInstaPoseTrackingObservationUptime = now;
    [self trackingPerson:@"insta360-pose" x:syntheticX y:0.5f z:-1.0f];
}

- (void)handWaveDidDetect:(NSNotification *)notification
{
    NSAssert(NSThread.isMainThread, @"Hand-wave attention is main-thread owned");
    if (![ROBDynamicDetectorRegistry shared].focusOnHandWaveWhenConversationIdle
        || self.conversationHasStartedThisSession
        || self.speechBox.isSpeaking
        || !self.personHeadTrackingEnabled) {
        return;
    }
    ROBHandWaveObservation *wave =
        [notification.userInfo[@"observation"]
            isKindOfClass:ROBHandWaveObservation.class]
            ? notification.userInfo[@"observation"] : nil;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (wave == nil
        || now - wave.capturedAtUptime > 1.6
        || (![wave.source isEqualToString:@"mainCamera"]
            && ![wave.source isEqualToString:@"insta360"])) {
        return;
    }

    self.handWaveFocusSource = wave.source;
    self.handWaveFocusX = MAX(0.0, MIN(1.0, wave.targetX));
    self.handWaveFocusY = MAX(0.0, MIN(1.0, wave.targetY));
    self.lastHandWaveObservationUptime = now;
    if (self.handWaveFocusTimer == nil) {
        self.handWaveFocusDeadlineUptime = now + 4.5;
        self.handWaveFocusTimer = [NSTimer
            scheduledTimerWithTimeInterval:0.1
            target:self
            selector:@selector(handWaveFocusTick:)
            userInfo:nil
            repeats:YES];
        NSLog(
            @"Idle hand wave detected on %@ at (%.3f, %.3f); focusing until conversation begins",
            wave.source,
            wave.targetX,
            wave.targetY
        );
    }
    if ([wave.source isEqualToString:@"insta360"]) {
        self.lastInstaPoseTrackingObservationUptime = now;
    }
    [self handWaveFocusTick:self.handWaveFocusTimer];
}

- (void)trainingSwordDidUpdate:(NSNotification *)notification
{
    NSAssert(NSThread.isMainThread, @"Training-sword tracking is main-thread owned");
    if (!self.personHeadTrackingEnabled) {
        return;
    }
    ROBTrainingSwordObservation *sword =
        [notification.userInfo[@"observation"]
            isKindOfClass:ROBTrainingSwordObservation.class]
            ? notification.userInfo[@"observation"] : nil;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (sword == nil
        || sword.confidence < 0.30
        || now - sword.capturedAtUptime
            > kROBTrainingSwordFreshnessSeconds) {
        return;
    }
    if (!ROBPersonTrackingAutomaticPostureChangesEnabledFromDefaults(
            NSUserDefaults.standardUserDefaults)) {
        self.lastSwordTrackingObservationUptime = now;
        [self trackingPerson:@"main-camera-sword"
                           x:(float)MAX(0.0, MIN(1.0, sword.targetX))
                           y:(float)MAX(0.0, MIN(1.0, sword.targetY))
                           z:-1.0f];
        return;
    }
    ROBServoCameraPosition *leanBack = [[ROBServoControlStore shared]
        cameraPositionNamed:@"lean_back"];
    if (leanBack == nil) return;
    self.lastSwordTrackingObservationUptime = now;
    BOOL leanBackReady = self.serialBox.lowerNeckTiltCommandKnown
        && self.serialBox.commandedLowerNeckTiltTarget
            == leanBack.lowerTarget
        && self.serialBox.upperNeckTiltCommandKnown
        && self.serialBox.commandedUpperNeckTiltTarget
            >= leanBack.upperTarget
                - kROBPersonTrackingMaximumUpperDownOffset
        && self.serialBox.commandedUpperNeckTiltTarget
            <= leanBack.upperTarget
                + kROBPersonTrackingMaximumUpperUpOffset;
    if (!leanBackReady) {
        if (!self.serialBox.personTrackingPostureSequenceActive) {
            ROBNeckCommandDisposition disposition = [self.serialBox
                requestPersonTrackingPostureSequence:
                    @[@"upright", @"lean_back"]];
            if (disposition == ROBNeckCommandDispositionRejected) {
                if (now - self.lastPersonTrackingDiagnosticsUptime >= 1.0) {
                    self.lastPersonTrackingDiagnosticsUptime = now;
                    NSLog(
                        @"Sword tracking lean-back entry rejected: %@",
                        self.serialBox.neckCommandSafetyStatus
                    );
                }
                return;
            }
            if (self.serialBox.personTrackingPostureSequenceActive) {
                self.personTrackingFilterInitialized = NO;
                self.personTrackingUpperBaselineTarget = 0;
                self.personTrackingSourceID = nil;
                NSLog(
                    @"Training sword detected; entering centered lean_back before blade tracking"
                );
            }
        }
        return;
    }

    [self trackingPerson:@"main-camera-sword"
                       x:(float)MAX(0.0, MIN(1.0, sword.targetX))
                       y:(float)MAX(0.0, MIN(1.0, sword.targetY))
                       z:-1.0f];
}

- (void)handWaveFocusTick:(NSTimer *)timer
{
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (timer != self.handWaveFocusTimer
        || ![ROBDynamicDetectorRegistry shared].focusOnHandWaveWhenConversationIdle
        || self.conversationHasStartedThisSession
        || self.speechBox.isSpeaking
        || now > self.handWaveFocusDeadlineUptime
        || now - self.lastHandWaveObservationUptime > 1.6) {
        [self stopHandWaveFocus];
        return;
    }
    if ([self.handWaveFocusSource isEqualToString:@"insta360"]) {
        double deltaDegrees = (self.handWaveFocusX
            - [ROBInsta360TrackingCalibration forwardCenterX]) * 360.0;
        float syntheticX = (float)MAX(
            0.0,
            MIN(1.0, 0.5 + deltaDegrees / 120.0)
        );
        [self trackingPerson:@"insta360-wave"
                           x:syntheticX
                           y:0.5f
                           z:-1.0f];
    } else {
        [self trackingPerson:@"main-camera-wave"
                           x:(float)self.handWaveFocusX
                           y:(float)self.handWaveFocusY
                           z:-1.0f];
    }
}

- (void)stopHandWaveFocus
{
    [self.handWaveFocusTimer invalidate];
    self.handWaveFocusTimer = nil;
    self.handWaveFocusDeadlineUptime = 0;
    self.lastHandWaveObservationUptime = 0;
    self.handWaveFocusSource = nil;
}

- (void)updatePersonTrackingPostureForDistance:(double)distance
                                       atUptime:(NSTimeInterval)now
{
    if (!ROBPersonTrackingAutomaticPostureChangesEnabledFromDefaults(
            NSUserDefaults.standardUserDefaults)) {
        self.personTrackingDistanceBand = 0;
        self.personTrackingDistanceBandEnteredUptime = 0;
        return;
    }
    if (!isfinite(distance) || distance <= 0 || self.serialBox == nil) return;
    NSInteger nextBand = self.personTrackingDistanceBand;
    if (distance >= kROBPersonTrackingTooFarMeters) {
        nextBand = 1;
    } else if (distance <= kROBPersonTrackingTooCloseMeters) {
        nextBand = -1;
    } else if (distance > kROBPersonTrackingTooCloseMeters + 0.20
        && distance < kROBPersonTrackingTooFarMeters - 0.30) {
        nextBand = 0;
    }
    if (nextBand == 0) {
        self.personTrackingDistanceBand = 0;
        self.personTrackingDistanceBandEnteredUptime = 0;
        return;
    }
    if (nextBand != self.personTrackingDistanceBand) {
        self.personTrackingDistanceBand = nextBand;
        self.personTrackingDistanceBandEnteredUptime = now;
        return;
    }
    if (!isfinite(self.personTrackingDistanceBandEnteredUptime)
        || self.personTrackingDistanceBandEnteredUptime <= 0
        || now - self.personTrackingDistanceBandEnteredUptime
            < kROBPersonTrackingDistanceDwellSeconds
        || self.serialBox.personTrackingPostureSequenceActive) {
        return;
    }

    NSArray<NSString *> *sequence = nextBand > 0
        ? @[@"upright", @"lean_forward"]
        : @[@"upright", @"lean_back"];
    ROBNeckCommandDisposition disposition = [self.serialBox
        requestPersonTrackingPostureSequence:sequence];
    if (disposition == ROBNeckCommandDispositionAppliedCommand
        || self.serialBox.personTrackingPostureSequenceActive) {
        self.personTrackingDistanceBandEnteredUptime = INFINITY;
        self.personTrackingFilterInitialized = NO;
        self.personTrackingUpperBaselineTarget = 0;
        self.personTrackingSourceID = nil;
        self.personTrackingUprightPostureActive = NO;
        NSLog(
            @"Person tracking distance %.2f m started %@ posture sequence",
            distance,
            nextBand > 0 ? @"upright → lean_forward"
                         : @"upright → lean_back"
        );
    }
}

- (BOOL)updatePersonTrackingHighPoseAtUptime:(NSTimeInterval)now
                                      source:(NSString *)source
{
    BOOL sourceIncludesMainPose =
        [source isEqualToString:@"main-camera-pose"]
        || [source isEqualToString:@"main-camera-face-pose"];
    ROBPersonTrackingObservation *pose =
        self.lastMainPoseTrackingObservation;
    NSTimeInterval observationUptime =
        self.lastMainPoseTrackingObservationUptime;
    if (!sourceIncludesMainPose
        || pose == nil
        || observationUptime <= 0
        || now - observationUptime
            > kROBPersonTrackingMainPoseFreshnessSeconds) {
        return NO;
    }

    // Only a newly delivered body-pose sample advances the dwell. Face updates
    // may reuse the latest pose briefly, but must not turn one high sample into
    // a persistent high-head signal.
    if (observationUptime
        <= self.personTrackingHighPoseLastObservationUptime) {
        return self.personTrackingHighPoseActive;
    }
    if (self.personTrackingHighPoseLastObservationUptime <= 0
        || observationUptime
                - self.personTrackingHighPoseLastObservationUptime
            > kROBPersonTrackingMainPoseFreshnessSeconds) {
        self.personTrackingHighPoseActive = NO;
        self.personTrackingHighPoseEnteredUptime = 0;
    }
    self.personTrackingHighPoseLastObservationUptime = observationUptime;

    if (self.personTrackingHighPoseActive) {
        if (pose.headY <= kROBPersonTrackingHighPoseResetY) {
            self.personTrackingHighPoseActive = NO;
            self.personTrackingHighPoseEnteredUptime = 0;
        }
        return self.personTrackingHighPoseActive;
    }
    if (pose.headY < kROBPersonTrackingHighPoseEntryY) {
        self.personTrackingHighPoseEnteredUptime = 0;
        return NO;
    }
    if (self.personTrackingHighPoseEnteredUptime <= 0) {
        self.personTrackingHighPoseEnteredUptime = observationUptime;
        return NO;
    }
    if (observationUptime - self.personTrackingHighPoseEnteredUptime
        >= kROBPersonTrackingHighPoseDwellSeconds) {
        self.personTrackingHighPoseActive = YES;
    }
    return self.personTrackingHighPoseActive;
}

- (void)didCaptureCameraSampleBuffer:(CMSampleBufferRef)sampleBuffer
{
    [self.robAI sendVideoSampleBuffer:sampleBuffer];
}

- (void)didCaptureAlignedDepthData:(NSData *)depthData
                             width:(NSUInteger)width
                            height:(NSUInteger)height
                          sequence:(uint64_t)sequence
              timestampNanoseconds:(uint64_t)timestampNanoseconds
{
    if (width == 0 || height == 0 || width > NSUIntegerMax / height) {
        return;
    }
    NSUInteger pixels = width * height;
    if (pixels > NSUIntegerMax / sizeof(uint16_t) ||
        depthData.length != pixels * sizeof(uint16_t)) {
        return;
    }
    self.latestAlignedDepthFrame = [[ROBAlignedDepthFrame alloc]
        initWithMillimetersLittleEndian:depthData
                                 width:width
                                height:height
                              sequence:sequence
                  timestampNanoseconds:timestampNanoseconds];
    self.latestAlignedDepthReceivedUptime = NSProcessInfo.processInfo.systemUptime;
}

- (void)clearAlignedDepthFrame
{
    self.latestAlignedDepthFrame = nil;
    self.latestAlignedDepthReceivedUptime = 0;
}

- (void) trackingPerson:(NSString *)userID position:(NSRect)headPosition
{
    //Is tracking enabled?
    
        if (self.personHeadTrackingEnabled) {
            float center_x = headPosition.origin.x + headPosition.size.width/2.0;
            float center_y = headPosition.origin.y + headPosition.size.height/2.0;
            [self trackingPerson:userID x:center_x y:center_y z:1.0];
        }
}

- (void) trackingPerson:(NSString *)userID x:(float)x y:(float)y z:(float)z
{
    void (^updateTrackingTargets)(void) = ^{
        if (self.copilotCameraSession || [ROBLocalAgentBridge shared].cameraHoldActive) return;
        if (!self.personHeadTrackingEnabled) {
            self.lastPersonTrackingUpdateUptime = 0;
            self.personTrackingFilterInitialized = NO;
            self.personTrackingUpperBaselineTarget = 0;
            self.personTrackingSourceID = nil;
            self.personTrackingHighPoseActive = NO;
            self.personTrackingHighPoseEnteredUptime = 0;
            self.personTrackingHighPoseLastObservationUptime = 0;
            return;
        }
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        BOOL keepLowerNeckUpright =
            !ROBPersonTrackingAutomaticPostureChangesEnabledFromDefaults(
                NSUserDefaults.standardUserDefaults
            );
        ROBTorsoControlsViewController *controls = self.torsoControlsViewController;
        BOOL panelPermitsTracking = controls == nil || (controls.headPan_enabled.state == NSControlStateValueOn
            && controls.headTilt_enabled.state == NSControlStateValueOn
            && controls.headUpperNeckTilt_enabled.state == NSControlStateValueOn);
        if (!self.serialBox.personTrackingMayUpdateNeck || !panelPermitsTracking) {
            // Do not build hidden slider corrections during startup, a manual
            // move, or another owner's sequence and replay them at handoff.
            self.lastPersonTrackingUpdateUptime = 0;
            self.personTrackingFilterInitialized = NO;
            self.personTrackingSourceID = nil;
            return;
        }
        BOOL handWaveFocusSource = [userID hasSuffix:@"-wave"];
        BOOL swordFocusSource = [userID isEqualToString:@"main-camera-sword"];
        BOOL handWaveFocusOwnsAttention = self.handWaveFocusTimer != nil
            && now <= self.handWaveFocusDeadlineUptime;
        if (handWaveFocusOwnsAttention && !handWaveFocusSource) {
            return;
        }
        BOOL swordFocusOwnsAttention =
            self.lastSwordTrackingObservationUptime > 0
            && now - self.lastSwordTrackingObservationUptime
                <= kROBTrainingSwordFreshnessSeconds;
        if (!handWaveFocusOwnsAttention
            && swordFocusOwnsAttention
            && !swordFocusSource) {
            return;
        }
        BOOL faceTrackFresh = self.lastFaceTrackingObservationUptime > 0
            && now - self.lastFaceTrackingObservationUptime
                <= kROBPersonTrackingFaceFreshnessSeconds;
        BOOL fusedMainPose = [userID isEqualToString:@"main-camera-face-pose"];
        // Fresh face observations own the aim. The face-pose source is a face
        // callback using its associated body for depth, never a second aim.
        BOOL recognizedFace = [userID isEqualToString:@"recognized-face"];
        if (!recognizedFace && !handWaveFocusSource && !swordFocusSource
            && self.faceIdentityTrackingActive
            && faceTrackFresh && !fusedMainPose) {
            return;
        }
        BOOL detectedFace = [userID isEqualToString:@"detected-face"];
        // A single missed detection may clear the active flags. Preserve the
        // last fresh face's ownership until its observation actually expires,
        // including against the legacy human-box callback.
        if (!recognizedFace
            && !detectedFace
            && !handWaveFocusSource
            && !swordFocusSource
            && faceTrackFresh
            && !fusedMainPose) {
            return;
        }
        // Face acquisition starts inside the currently settled collision-safe
        // pan envelope. At an outward edge, a calibrated active neck may
        // animate to the direction's saved fully-upright endpoint through the
        // same gateway before ordinary centering resumes.
        self.currentPerson_positionX = x;
        self.currentPerson_positionY = y;
        self.currentPerson_positionZ = z;

        self.personTrackingHasAcquiredSubject = YES;
        self.personTrackingLostSinceUptime = 0;
        BOOL trackingWasInterrupted = self.lastPersonTrackingObservationUptime <= 0
            || now - self.lastPersonTrackingObservationUptime
                > kROBPersonTrackingFilterResetSeconds;
        self.lastPersonTrackingObservationUptime = now;
        if (trackingWasInterrupted) self.personTrackingFilterInitialized = NO;
        if (z > 0) {
            [self updatePersonTrackingPostureForDistance:z atUptime:now];
            if (self.serialBox.personTrackingPostureSequenceActive) {
                return;
            }
        }
        // Drop observations while the previous accepted target is ramping.
        // Never accumulate missed deltas or queue a delayed camera correction.
        if (now < self.serialBox.personTrackingCorrectionReadyAtUptime) return;
        NSTimeInterval elapsed = self.lastPersonTrackingUpdateUptime > 0
            ? now - self.lastPersonTrackingUpdateUptime
            : 0.1;
        // Face identity and legacy human observations can arrive on the same
        // camera frame. Use one deterministic 10 Hz controller so duplicate
        // detections cannot double the servo correction.
        if (self.lastPersonTrackingUpdateUptime > 0 && elapsed < 0.1) {
            return;
        }
        // The serial gate requires three known, energized axes. Base each step
        // on current commands even when quiet launch omitted the Torso panel.
        int32_t currentPanTarget = (int32_t)self.serialBox.commandedNeckPanTarget;
        int32_t currentLowerTarget = (int32_t)self.serialBox.commandedLowerNeckTiltTarget;
        NSNumber *upperDemand = self.serialBox.upperNeckOperatorDemandTarget;
        if (!upperDemand) return;
        int32_t currentUpperTarget = upperDemand.intValue;
        // These are observation providers for the same main-camera subject,
        // not new acquisitions. Reinitializing on every detector handoff lets
        // the upper-camera baseline creep toward its hard limit and discards
        // the filter that should absorb disagreement between observations.
        BOOL mainCameraPersonSource = recognizedFace || detectedFace
            || fusedMainPose || [userID isEqualToString:@"main-camera-pose"]
            || [userID isEqualToString:@"person1"];
        NSString *trackingSourceID = mainCameraPersonSource
            ? @"main-camera-person" : userID;
        BOOL trackingSourceChanged = self.personTrackingSourceID == nil
            || ![self.personTrackingSourceID isEqualToString:trackingSourceID];
        // Waiting for a slow servo is not a new acquisition. Keep the original
        // upper-camera band while observations continue during the ramp wait.
        if (!self.personTrackingFilterInitialized
            || trackingSourceChanged
            || trackingWasInterrupted) {
            self.filteredPersonTrackingX = x;
            self.filteredPersonTrackingY = y;
            self.personTrackingFilterInitialized = YES;
            self.personTrackingSourceID = trackingSourceID;
            self.personTrackingUpperBaselineTarget = currentUpperTarget;
        } else {
            self.filteredPersonTrackingX = ROBPersonTrackingFilterCoordinate(
                self.filteredPersonTrackingX,
                x
            );
            self.filteredPersonTrackingY = ROBPersonTrackingFilterCoordinate(
                self.filteredPersonTrackingY,
                y
            );
        }
        self.lastPersonTrackingUpdateUptime = now;
        BOOL highMainPoseRequestsUpright = [self
            updatePersonTrackingHighPoseAtUptime:now
            source:userID];

        ROBPersonTrackingConfig configuration =
            ROBPersonTrackingDefaultConfig();
        configuration.panTargetsPerSecond =
            ROBPersonTrackingPanTargetsPerSecondFromDefaults(
                NSUserDefaults.standardUserDefaults
            );
        configuration.upperTargetsPerSecond =
            ROBPersonTrackingVerticalTargetsPerSecondFromDefaults(
                NSUserDefaults.standardUserDefaults
            );
        configuration.upperDownTargetsPerSecond =
            configuration.upperTargetsPerSecond
                * kROBPersonTrackingDownwardSpeedRatio;
        ROBNeckSafetyConfig neckConfiguration = [self.serialBox neckSafetyConfiguration];
        int32_t hardPanMinimum = neckConfiguration.panMinimumTarget;
        int32_t hardPanMaximum = neckConfiguration.panMaximumTarget;
        ROBServoControlStore *servoControlStore =
            [ROBServoControlStore shared];
        ROBServoCameraPosition *uprightRight = [servoControlStore
            cameraPositionNamed:@"fully_upright_right"];
        ROBServoCameraPosition *uprightLeft = [servoControlStore
            cameraPositionNamed:@"fully_upright_left"];
        BOOL namedPanEndpointsAvailable = uprightRight != nil
            && uprightLeft != nil
            && uprightRight.panTarget >= hardPanMinimum
            && uprightRight.panTarget < uprightLeft.panTarget
            && uprightLeft.panTarget <= hardPanMaximum;
        configuration.panMinimumTarget = namedPanEndpointsAvailable
            ? (int32_t)uprightRight.panTarget
            : hardPanMinimum;
        configuration.panMaximumTarget = namedPanEndpointsAvailable
            ? (int32_t)uprightLeft.panTarget
            : hardPanMaximum;
        int32_t envelopeTargetA = 0;
        int32_t envelopeTargetB = 0;
        if (ROBNeckSafetyPanDegreesToTarget(
                &neckConfiguration,
                self.serialBox.currentNeckPanMinimumDegrees,
                &envelopeTargetA
            )
            && ROBNeckSafetyPanDegreesToTarget(
                &neckConfiguration,
                self.serialBox.currentNeckPanMaximumDegrees,
                &envelopeTargetB
            )) {
            configuration.panMinimumTarget = MAX(
                configuration.panMinimumTarget,
                MIN(envelopeTargetA, envelopeTargetB)
            );
            configuration.panMaximumTarget = MIN(
                configuration.panMaximumTarget,
                MAX(envelopeTargetA, envelopeTargetB)
            );
        }
        int32_t hardUpperMinimum = neckConfiguration.upperMinimumTarget;
        int32_t hardUpperMaximum = neckConfiguration.upperMaximumTarget;
        self.personTrackingUpperBaselineTarget = MAX(
            hardUpperMinimum,
            MIN(hardUpperMaximum, self.personTrackingUpperBaselineTarget)
        );
        configuration.upperMinimumTarget = MAX(
            hardUpperMinimum,
            self.personTrackingUpperBaselineTarget
                - kROBPersonTrackingMaximumUpperDownOffset
        );
        configuration.upperMaximumTarget = MIN(
            hardUpperMaximum,
            self.personTrackingUpperBaselineTarget
                + kROBPersonTrackingMaximumUpperUpOffset
        );
        configuration.lowerMinimumTarget = neckConfiguration.lowerMinimumTarget;
        configuration.lowerMaximumTarget = neckConfiguration.lowerMaximumTarget;
        ROBServoCameraPosition *requestedUprightEndpoint =
            self.filteredPersonTrackingX >= configuration.centerX
                ? uprightRight
                : uprightLeft;
        BOOL requestedEndpointIsReviewedUpright =
            requestedUprightEndpoint != nil
            && requestedUprightEndpoint.lowerTarget
                == ROBNeckSafetyUprightLowerTarget
            && requestedUprightEndpoint.upperTarget
                == ROBNeckSafetyUprightUpperTarget;
        BOOL requestedEndpointHasFullClearance =
            namedPanEndpointsAvailable
            && requestedEndpointIsReviewedUpright
            && ROBNeckSafetyLowerTargetHasFullPanClearance(
                &neckConfiguration,
                (int32_t)requestedUprightEndpoint.lowerTarget
            );
        BOOL uprightTransitionAuthorized =
            requestedEndpointHasFullClearance
            && self.serialBox.lowerNeckTiltCommandKnown
            && self.serialBox.commandedLowerNeckTiltTarget
                != ROBNeckSafetyTargetOff
            && self.serialBox.upperNeckTiltCommandKnown
            && self.serialBox.commandedUpperNeckTiltTarget
                != ROBNeckSafetyTargetOff;
        BOOL lowerAlreadyAtUprightEndpoint = uprightTransitionAuthorized
            && currentLowerTarget == requestedUprightEndpoint.lowerTarget;
        BOOL currentLowerHasFullPanClearance =
            ROBNeckSafetyLowerTargetHasFullPanClearance(
                &neckConfiguration, currentLowerTarget
            );
        configuration.uprightTransitionEnabled =
            (!keepLowerNeckUpright || !currentLowerHasFullPanClearance)
            && !swordFocusSource
            && uprightTransitionAuthorized
            && !lowerAlreadyAtUprightEndpoint;

        ROBPersonTrackingResult result = {0};
        if (!ROBPersonTrackingApply(
                &configuration,
                currentPanTarget,
                currentLowerTarget,
                currentUpperTarget,
                self.filteredPersonTrackingX,
                self.filteredPersonTrackingY,
                elapsed,
                &result
            )) {
            return;
        }
        if (self.serialBox.personTrackingUprightTransitionActive
            || self.serialBox.personTrackingPostureSequenceActive) {
            return;
        }
        // Enter upright lookaround once, retaining an established bounded
        // lower-neck offset within its existing pan envelope. At a restricted
        // outward edge, the reviewed upright transition below restores pan
        // clearance; ordinary centering still preserves the accepted lower.
        // Scan-mode high-pose recovery retains its exact upright entry.
        BOOL lowerAtUprightTrackingPose = keepLowerNeckUpright
            ? ROBNeckSafetyLowerTargetIsInUprightLookaroundBand(
                &neckConfiguration, currentLowerTarget)
            : currentLowerTarget == ROBNeckSafetyUprightLowerTarget;
        if ((keepLowerNeckUpright || highMainPoseRequestsUpright)
            && uprightTransitionAuthorized
            && !lowerAtUprightTrackingPose) {
            int32_t highPosePanTarget = currentPanTarget;
            if (highPosePanTarget < uprightRight.panTarget) {
                highPosePanTarget = (int32_t)uprightRight.panTarget;
            } else if (highPosePanTarget > uprightLeft.panTarget) {
                highPosePanTarget = (int32_t)uprightLeft.panTarget;
            }
            ROBNeckCommandDisposition disposition = [self.serialBox
                requestPersonTrackingUprightPanTarget:highPosePanTarget
                lowerTarget:ROBNeckSafetyUprightLowerTarget
                upperTarget:ROBNeckSafetyUprightUpperTarget];
            if (disposition != ROBNeckCommandDispositionRejected) {
                if (self.serialBox.personTrackingUprightTransitionActive) {
                    self.personTrackingUpperBaselineTarget =
                        ROBNeckSafetyUprightUpperTarget;
                    self.personTrackingUprightPostureActive = YES;
                }
                if (now - self.lastPersonTrackingDiagnosticsUptime >= 1.0) {
                    self.lastPersonTrackingDiagnosticsUptime = now;
                    NSLog(
                        @"%@; lifting upright at preserved safe pan P%d, then resuming face centering (%@)",
                        keepLowerNeckUpright ? @"Upright lookaround"
                                            : @"Main-camera head remained high",
                        highPosePanTarget,
                        self.serialBox.neckCommandSafetyStatus
                    );
                }
                return;
            }
            if (now - self.lastPersonTrackingDiagnosticsUptime >= 1.0) {
                self.lastPersonTrackingDiagnosticsUptime = now;
                NSLog(
                    @"Person tracking upright entry rejected at P%d, L%d U%d: %@",
                    highPosePanTarget,
                    ROBNeckSafetyUprightLowerTarget,
                    ROBNeckSafetyUprightUpperTarget,
                    self.serialBox.neckCommandSafetyStatus
                );
            }
        }
        if (result.uprightTransitionRequested
            && requestedUprightEndpoint != nil) {
            int32_t endpointPanTarget =
                (int32_t)requestedUprightEndpoint.panTarget;
            int32_t uprightEntryPanTarget = currentPanTarget;
            if (endpointPanTarget < currentPanTarget) {
                uprightEntryPanTarget = MAX(
                    endpointPanTarget,
                    currentPanTarget
                        - kROBPersonTrackingUprightEntryPanStepTargets
                );
            } else if (endpointPanTarget > currentPanTarget) {
                uprightEntryPanTarget = MIN(
                    endpointPanTarget,
                    currentPanTarget
                        + kROBPersonTrackingUprightEntryPanStepTargets
                );
            }
            ROBNeckCommandDisposition disposition = [self.serialBox
                requestPersonTrackingUprightPanTarget:
                    uprightEntryPanTarget
                lowerTarget:requestedUprightEndpoint.lowerTarget
                upperTarget:requestedUprightEndpoint.upperTarget];
            if (disposition != ROBNeckCommandDispositionRejected) {
                if (self.serialBox.personTrackingUprightTransitionActive) {
                    self.personTrackingUpperBaselineTarget =
                        (int32_t)requestedUprightEndpoint.upperTarget;
                    self.personTrackingUprightPostureActive = YES;
                }
                NSLog(
                    @"Person tracking reached a restricted edge at P%ld; lifting with %@ entry P%d toward final limit P%ld, L%ld U%ld (%@)",
                    (long)result.panTarget,
                    requestedUprightEndpoint.name,
                    uprightEntryPanTarget,
                    (long)requestedUprightEndpoint.panTarget,
                    (long)requestedUprightEndpoint.lowerTarget,
                    (long)requestedUprightEndpoint.upperTarget,
                    self.serialBox.neckCommandSafetyStatus
                );
                return;
            }
            NSLog(
                @"Person tracking upright entry rejected P%d toward P%ld, L%ld U%ld: %@",
                uprightEntryPanTarget,
                (long)requestedUprightEndpoint.panTarget,
                (long)requestedUprightEndpoint.lowerTarget,
                (long)requestedUprightEndpoint.upperTarget,
                self.serialBox.neckCommandSafetyStatus
            );
        }
        int32_t lowerTarget = currentLowerTarget;
        if (now - self.lastPersonTrackingDiagnosticsUptime >= 1.0) {
            self.lastPersonTrackingDiagnosticsUptime = now;
            NSLog(
                @"Person tracking %@ raw=(%.3f, %.3f) filtered=(%.3f, %.3f) pan=%d->%d hSpeed=%.0f envelope=%d...%d endpoints=%@ lower=%d upper=%d->%d vSpeed=%.0f baseline=%d mirrored=%@",
                userID,
                x,
                y,
                self.filteredPersonTrackingX,
                self.filteredPersonTrackingY,
                currentPanTarget,
                result.panTarget,
                configuration.panTargetsPerSecond,
                configuration.panMinimumTarget,
                configuration.panMaximumTarget,
                namedPanEndpointsAvailable ? @"NAMED" : @"FALLBACK",
                currentLowerTarget,
                currentUpperTarget,
                result.upperTarget,
                configuration.upperTargetsPerSecond,
                self.personTrackingUpperBaselineTarget,
                configuration.mirrorHorizontalCoordinate ? @"YES" : @"NO"
            );
        }
        ROBNeckCommandDisposition centeringDisposition = [self.serialBox
            requestPersonTrackingPanTarget:result.panTarget
            desiredUpperTarget:result.upperTarget];
        if (centeringDisposition != ROBNeckCommandDispositionAppliedCommand) return;
        self.currentPerson_pan = result.panTarget;
        self.currentPerson_tilt = lowerTarget;
        self.currentPerson_upperNeckTilt = result.upperTarget;
        self.torsoControlsViewController.headPan.integerValue = result.panTarget;
        self.torsoControlsViewController.headUpperNeckTilt.integerValue =
            result.upperTarget;
    };

    if (NSThread.isMainThread) {
        updateTrackingTargets();
    } else {
        dispatch_async(dispatch_get_main_queue(), updateTrackingTargets);
    }

    return;
    
    
    if (self.followingMode)
    {
        float xOffset_L = (x > kTrackingMidpointX) ? 0.8 : -0.8;
        float xOffset_R = (x > kTrackingMidpointX) ? -0.8 : 0.8;
        
        float controller_LeftStick_reducer = 0.0;
        float controller_RightStick_reducer = 0.0;
        float controller_zLeftStick = 0.0;
        float controller_zRightStick = 0.0;
        
        
        if (y < kTrackingMidpointY - 50)
        {
            //Head Should Look Down
        }
        else if (y > kTrackingMidpointY + 50)
        {
            //Head Should Look Up
        }
        else if (x > kTrackingMidpointX + 50)
        {
            controller_LeftStick_reducer = 0.0;
            controller_RightStick_reducer = xOffset_R;
        }
        else if (x < kTrackingMidpointX - 50)
        {
            controller_LeftStick_reducer = xOffset_L;
            controller_RightStick_reducer = 0.0;
        }
        else if (z > kMAXFOLLOWDISTANCE)
        {
            //Send forward commands
            controller_zLeftStick = 0.5;
            controller_zRightStick = 0.5;
        }
        else if (z < kMAXFOLLOWDISTANCE - 25)
        {
            //Send backward commands
            controller_zLeftStick = -0.5;
            controller_zRightStick = -0.5;
        }
        
        
        
        
        //Send backwards commandss
        ROBBaseControllerModel *controllerModelData = [ROBBaseControllerModel new];
        controllerModelData.touchPadPointL = CGPointMake(controller_zLeftStick, controller_LeftStick_reducer);
        controllerModelData.touchPadPointR = CGPointMake(controller_zRightStick, controller_RightStick_reducer);
        controllerModelData.Lat = 0;
        controllerModelData.Long = 0;
        controllerModelData.tredBrakeLock = false;
        controllerModelData.flipperForwardIsDown = false;
        controllerModelData.flipperRelaxBrake = false;
        controllerModelData.flipperBackwardIsDown = false;
        controllerModelData.flipperBrakeLock = false;
        controllerModelData.lact1 = true;
        controllerModelData.lact2 = false;
        controllerModelData.lact3 = false;
        controllerModelData.speed = kMaxFollowingSpeed;
        controllerModelData.speed_playPause = false;
        controllerModelData.speed_forward_reverse = false;
        controllerModelData.textInput = @"";
        
        [self.serialBox controllerId:@"Autonomous" controllerModelData:controllerModelData];
        //user1 = 517.31, 174.51, 1825.00
    }
}

#pragma mark - HumanTrackingDelegate

- (void) heartbeat_NiTE
{
    self.pulse_count++;
}


- (void) startHeartbeatNiTE_ResetTimer
{
}

- (void) didTrackHumans:(NSArray *)humanObservations
{
    for (VNDetectedObjectObservation *observation in humanObservations)
    {
        CGRect boundingBox = observation.boundingBox;
        CGFloat midx = CGRectGetMidX(boundingBox);
        CGFloat midy = CGRectGetMidY(boundingBox);
        NSLog(@"human = (%f, %f) --- %@", midx, midy, observation.uuid.UUIDString);
        [self trackingPerson:@"person1" x:midx y:midy z:1];
        break;
    }
}

#pragma mark - AudioInputMethods - NSTextViewDelegate

- (IBAction)resetTranscript:(id)sender
{
    [self.conversationMessages removeAllObjects];
    self.lastConversationUserText = nil;
    self.lastConversationUserDate = nil;
    self.conversationHasStartedThisSession = NO;
    [self stopHandWaveFocus];
    [self.conversationTableView reloadData];
    [self saveConversationLog];
    [self.audioInputTaskController resetTranscript];
    
}

- (IBAction)sendROBChatText:(id)sender
{
    NSString *text = [self.speechTextView.string
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length == 0) {
        NSBeep();
        return;
    }
    if (ROBLocalPowerCommand(text)) {
        [self publishLocalPowerResult:@"Use the microphone for local power commands."];
        self.speechTextView.string = @"";
        return;
    }
    NSString *shortCommand = [text.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.punctuationCharacterSet];
    if ([@[@"stop", @"robot stop", @"rob stop", @"stop the robot", @"do not move"] containsObject:shortCommand]) {
        [self appendConversationText:text fromUser:YES];
        [self performOperatorPriorityStopWithReason:@"Typed operator Stop"];
        self.speechTextView.string = @"";
        return;
    }
    NSString *armCommand = [ROBArmRoutineCoordinator operatorShortcutForText:text];
    if (armCommand != nil && !self.stageShowCoordinator.isRunning) {
        [self performLocalArmText:text command:armCommand];
        self.speechTextView.string = @"";
        return;
    }
    if ([self.robAI sendOperatorText:text]) {
        [self appendConversationText:text fromUser:YES];
        self.speechTextView.string = @"";
        [self.view.window makeFirstResponder:self.speechTextView];
    } else {
        NSBeep();
    }
}

- (void)textDidChange:(NSNotification *)notification {
    // The lower editor is a message composer. Text is submitted only by the
    // Send button so partial keystrokes never become separate ROB AI turns.
}

#pragma mark -


- (void) setVolume:(int)volume
{
    NSAppleScript *script = [[NSAppleScript alloc] initWithSource:[NSString stringWithFormat:@"set volume output volume %i --100%", volume]];
    [script executeAndReturnError:nil];
}


- (void) setROBInputLanguage:(NSString *)language
{
    if (self.inputLanguage != language)
    {
        [[NSUserDefaults standardUserDefaults] setValue:language forKey:@"inputLanguage"];
        self.inputLanguage = language;
    }
}


- (void) setROBOutputLanguage:(NSString *)language
{
    if (self.outputLanguage != language)
    {
        [[NSUserDefaults standardUserDefaults] setValue:language forKey:@"outputLanguage"];
        self.outputLanguage = language;
        [self.speechBox setOutputLanguage:language];
    }
}



- (void) joinWifi:(NSString *)wifiCredentials
{
    // Using airport private framework app
    // @"/System/Library/PrivateFrameworks/Apple80211.framework/Versions/A/Resources/airport -s -x"
    
    // List all Networks
    // @"/usr/sbin/networksetup -listnetworkserviceorder"
    
    // Join Network Example
    // @"/usr/sbin/networksetup -setairportnetwork en0 Internet"
    
    NSArray *wifiElements = [wifiCredentials componentsSeparatedByString:@":"];
    
    NSString *ssid = wifiElements[0];
    NSString *password = wifiElements[1];
    
    NSString *joining_wifiString = [NSString stringWithFormat:@"Joining %@", ssid];
    [self.speechBox sayIt:joining_wifiString];
    
    self.joinWifiTaskController = [JoinWifiTaskController new];
    self.joinWifiTaskController.delegate = self;
    [self.joinWifiTaskController startTask:self withDevice:@"en1" ssid:ssid password:password];
}

- (NSString *)pairingDeviceNameWithDefault:(NSString *)defaultName
                                      role:(NSString *)roleDescription
{
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Name this %@", roleDescription];
    alert.informativeText = @"Use a name that identifies one physical device. Cerebro issues a unique credential so this device can be revoked independently.";
    NSTextField *nameField = [NSTextField textFieldWithString:defaultName];
    nameField.frame = NSMakeRect(0, 0, 420, 24);
    alert.accessoryView = nameField;
    [alert addButtonWithTitle:@"Issue Credential"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) {
        return nil;
    }
    NSString *name = [nameField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return name.length > 0 ? name : defaultName;
}

- (void)showPairingCode:(NSString *)pairingCode
                  title:(NSString *)title
            destination:(NSString *)destination
{
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = [NSString stringWithFormat:@"On %@, open Pairing and enter this one-device code. Treat it like a password; it is never logged or advertised over Bonjour.", destination];
    NSTextField *codeField = [NSTextField labelWithString:pairingCode];
    codeField.selectable = YES;
    codeField.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    codeField.frame = NSMakeRect(0, 0, 560, 110);
    codeField.lineBreakMode = NSLineBreakByCharWrapping;
    codeField.maximumNumberOfLines = 0;
    alert.accessoryView = codeField;
    [alert addButtonWithTitle:@"Done"];
    [alert runModal];
}

- (void)showPairingFailure:(NSError *)error
{
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleCritical;
    alert.messageText = @"Robot-control pairing failed";
    alert.informativeText = error.localizedDescription ?: @"Cerebro could not update its pairing registry in Keychain.";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

- (void)revokePairedDevice
{
    NSArray<ROBControlPairedDevice *> *allDevices = [ROBControlPairing pairedDevices];
    NSMutableArray<ROBControlPairedDevice *> *devices = [NSMutableArray array];
    for (ROBControlPairedDevice *device in allDevices) {
        if (!device.isRevoked) {
            [devices addObject:device];
        }
    }
    if (devices.count == 0) {
        NSAlert *emptyAlert = [NSAlert new];
        emptyAlert.messageText = @"No active paired devices";
        emptyAlert.informativeText = @"Revoked devices remain as tombstones, but there is no active credential to revoke.";
        [emptyAlert addButtonWithTitle:@"OK"];
        [emptyAlert runModal];
        return;
    }

    NSPopUpButton *devicePicker = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 480, 28) pullsDown:NO];
    for (ROBControlPairedDevice *device in devices) {
        NSString *title = [NSString stringWithFormat:@"%@ — %@ — %@", device.deviceName, device.roleName, device.deviceID];
        [devicePicker addItemWithTitle:title];
        NSMenuItem *item = devicePicker.itemArray.lastObject;
        item.representedObject = device;
    }

    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"Revoke a paired device";
    alert.informativeText = @"Revocation is persistent and disconnects the selected device immediately. Re-enrollment requires a newly issued credential.";
    alert.accessoryView = devicePicker;
    [alert addButtonWithTitle:@"Revoke"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) {
        return;
    }

    ROBControlPairedDevice *device = devicePicker.selectedItem.representedObject;
    if (device == nil) {
        return;
    }
    NSError *error = nil;
    if (![self revokePairedControlDevice:device error:&error]) {
        [self showPairingFailure:error];
        return;
    }
}

- (BOOL)revokePairedControlDevice:(ROBControlPairedDevice *)device
                            error:(NSError **)error
{
    if (device == nil || device.isRevoked) {
        return YES;
    }
    if (![ROBControlPairing revokeDeviceWithDeviceID:device.deviceID error:error]) {
        return NO;
    }
    if ([device.roleName isEqualToString:@"operatorController"]) {
        // Revoking control authority ends motion and any session that authority
        // approved. The Arduino tread heartbeat remains an independent deadman.
        [self.serialBox stopBaseMotionAndDropHeartbeat];
        [self.serialBox switchToMasterControllerID:@"Brain"];
        [self publishControlAuthorityState];
        if (self.autonomyCoordinator.active) {
            [self.autonomyCoordinator stopWithReason:[NSString stringWithFormat:@"Operator device %@ was revoked", device.deviceName]];
        }
        if (self.followPersonCoordinator.active) {
            [self.followPersonCoordinator stopWithReason:[NSString stringWithFormat:@"Operator device %@ was revoked", device.deviceName]];
        }
        self.robotActionControllerAcceptsActions = NO;
        self.robotActionControllerLastSeen = nil;
        self.robotActionControllerID = nil;
        self.robotActionControllerCapabilities = @[];
        if (self.controllerApprovedAmberGestureCallID.length > 0) {
            [self cancelControllerApprovedAmberGestureCallID:self.controllerApprovedAmberGestureCallID
                                                       reason:@"The approving operator credential was revoked; stop or hold safely"
                                                     timedOut:NO];
        }
    } else if (self.autonomyCoordinator.active) {
        // A manual controller remains usable, but autonomous motion must not
        // continue after its obstacle source is revoked.
        [self.autonomyCoordinator stopWithReason:[NSString stringWithFormat:@"RPLidar device %@ was revoked", device.deviceName]];
    } else if (self.followPersonCoordinator.active) {
        [self.followPersonCoordinator stopWithReason:[NSString stringWithFormat:@"RPLidar device %@ was revoked", device.deviceName]];
    }
    return YES;
}

- (void)issueControlPairingCredentialForLidar:(BOOL)isLidar
{
    NSString *deviceName = [self pairingDeviceNameWithDefault:(isLidar ? @"RPLidar" : @"ROBController")
                                                         role:(isLidar ? @"RPLidar publisher" : @"ROBController")];
    if (deviceName == nil) {
        return;
    }

    NSError *error = nil;
    NSString *pairingCode = isLidar
        ? [ROBControlPairing issueLidarPairingCodeWithDeviceName:deviceName error:&error]
        : [ROBControlPairing issueOperatorPairingCodeWithDeviceName:deviceName error:&error];
    if (pairingCode.length == 0) {
        [self showPairingFailure:error];
        return;
    }
    [self showPairingCode:pairingCode
                    title:(isLidar ? @"Pair RPLidar" : @"Pair ROBController")
              destination:(isLidar ? @"the RPLidar publisher" : @"ROBController")];
}

- (void)pairOperatorControlDevice:(id)sender
{
    [self issueControlPairingCredentialForLidar:NO];
}

- (void)pairLidarControlDevice:(id)sender
{
    [self issueControlPairingCredentialForLidar:YES];
}

- (IBAction)showControlPairingCode:(id)sender
{
    NSAlert *menu = [NSAlert new];
    menu.messageText = @"Manage Paired Devices";
    menu.informativeText = @"Issue a unique role-limited credential for one device, or revoke an existing device without affecting the others.";
    [menu addButtonWithTitle:@"Pair ROBController"];
    [menu addButtonWithTitle:@"Pair RPLidar"];
    [menu addButtonWithTitle:@"Revoke Device…"];
    [menu addButtonWithTitle:@"Cancel"];
    NSModalResponse choice = [menu runModal];

    if (choice == NSAlertThirdButtonReturn) {
        [self revokePairedDevice];
        return;
    }
    if (choice != NSAlertFirstButtonReturn && choice != NSAlertSecondButtonReturn) {
        return;
    }

    [self issueControlPairingCredentialForLidar:(choice == NSAlertSecondButtonReturn)];
}

- (void)didReceiveLidarTelemetry:(NSData *)data deviceID:(NSString *)deviceID
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [[ROBRecycleMissionCoordinator shared] updateLidarScanData:data];
        [self.autonomyCoordinator updateLidarScanData:data];
        [self.followPersonCoordinator updateLidarScanData:data];
    });
}

- (void)publishControlAuthorityState
{
    NSString *activeControllerID = self.serialBox.masterControllerID;
    if (activeControllerID.length == 0) {
        activeControllerID = @"Brain";
    }
    NSDictionary *messageDictionary = @{
        @"message": @"ROBControlAuthorityStateV1",
        @"sender": @"Cerebro",
        @"control.authority.version": @"1",
        @"control.authority.controller_id": activeControllerID,
    };
    NSError *error = nil;
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:messageDictionary
                                         requiringSecureCoding:YES
                                                         error:&error];
    if (data == nil || error != nil) {
        NSLog(@"Unable to publish ROB control authority state: %@", error.localizedDescription);
        return;
    }
    [self.autoNetServer sendMessage:data];
}

- (void) didReceiveData:(NSData *)data {
    if ([self.followPersonCoordinator handleWireData:data]) {
        return;
    }
    ROBAutonomySessionMessage *autonomyMessage = [ROBAutonomySessionWireCodec decodeEnvelopeData:data];
    if (autonomyMessage != nil) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (autonomyMessage.kind == ROBAutonomySessionMessageKindStart && !autonomyMessage.isExpired &&
                (autonomyMessage.recipientID == nil || [autonomyMessage.recipientID isEqualToString:self.robotActionSenderID]) &&
                self.stageShowCoordinator.isRunning) {
                [self.stageShowCoordinator cancelWithReason:@"Operator requested autonomy"];
            }
            [self.autonomyCoordinator handleSessionMessage:autonomyMessage];
        });
        return;
    }

    ROBRobotActionMessage *robotActionMessage = [ROBRobotActionWireCodec decodeEnvelopeData:data];
    if (robotActionMessage != nil) {
        if ([NSThread isMainThread]) {
            [self handleRobotActionMessage:robotActionMessage];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self handleRobotActionMessage:robotActionMessage];
            });
        }
        return;
    }

    NSError *error = nil;
    NSSet *classSet = [NSSet setWithObjects:[NSDictionary class], [NSString class], [NSData class], nil];
    NSDictionary *messageDictionary = (NSDictionary*) [NSKeyedUnarchiver unarchivedObjectOfClasses:classSet
                                                                                          fromData:data error:&error];
    NSString *msg = [messageDictionary valueForKey:@"message"];
    NSString *sender = [messageDictionary valueForKey:@"sender"];
    NSString *motionVersion = messageDictionary[@"controller.motion.version"];
    NSString *motionState = messageDictionary[@"controller.motion.state"];
    NSString *motionInhibitReason = messageDictionary[@"controller.motion.inhibit_reason"];
    NSSet<NSString *> *validMotionInhibitReasons = [NSSet setWithArray:@[
        @"disconnected", @"operatorDisarmed", @"deadManReleased", @"inputExpired",
        @"sceneInactive", @"controllerDisconnected", @"emergencyStop",
        @"transportFailure", @"userRequested", @"robotWatchdog"
    ]];
    BOOL hasMotionMetadata = motionVersion != nil || motionState != nil || motionInhibitReason != nil;
    BOOL motionMetadataValid = !hasMotionMetadata || (
        [motionVersion isEqualToString:@"1"]
        && ([motionState isEqualToString:@"drive"] || [motionState isEqualToString:@"stopped"])
        && (motionInhibitReason == nil || [validMotionInhibitReasons containsObject:motionInhibitReason])
        && (![motionState isEqualToString:@"drive"] || motionInhibitReason == nil)
    );

    if ([msg isEqualToString:@"ROBControllerTreadSnapshotV1"])
    {
        BOOL (^parseFiniteTreadDouble)(id, double *) = ^BOOL(id rawValue, double *output) {
            if (![rawValue isKindOfClass:NSString.class] || [(NSString *)rawValue length] == 0) {
                return NO;
            }
            NSScanner *scanner = [NSScanner scannerWithString:(NSString *)rawValue];
            double parsed = 0;
            if (![scanner scanDouble:&parsed] || !scanner.isAtEnd || !isfinite(parsed)) {
                return NO;
            }
            *output = parsed;
            return YES;
        };
        BOOL (^isWireBoolean)(id) = ^BOOL(id value) {
            return [value isEqualToString:@"0"] || [value isEqualToString:@"1"];
        };

        double leftX = 0;
        double leftY = 0;
        double rightX = 0;
        double rightY = 0;
        double speed = 0;
        NSString *leftActiveText = messageDictionary[@"controller.tread.left.active"];
        NSString *rightActiveText = messageDictionary[@"controller.tread.right.active"];
        NSString *brakeText = messageDictionary[@"controller.tread.brake_lock"];
        NSString *playText = messageDictionary[@"controller.tread.play"];
        NSString *forwardText = messageDictionary[@"controller.tread.forward"];
        NSString *sequenceText = messageDictionary[@"controller.tread.sequence"];
        NSString *sentAtText = messageDictionary[@"controller.tread.sent_at_ms"];
        unsigned long long sequence = 0;
        unsigned long long sentAtMilliseconds = 0;
        NSScanner *sequenceScanner = [sequenceText isKindOfClass:NSString.class]
            ? [NSScanner scannerWithString:sequenceText]
            : nil;
        NSScanner *sentAtScanner = [sentAtText isKindOfClass:NSString.class]
            ? [NSScanner scannerWithString:sentAtText]
            : nil;
        BOOL sequenceIsValid = sequenceScanner != nil
            && [sequenceScanner scanUnsignedLongLong:&sequence]
            && sequenceScanner.isAtEnd
            && sequence > 0;
        BOOL timestampIsValid = sentAtScanner != nil
            && [sentAtScanner scanUnsignedLongLong:&sentAtMilliseconds]
            && sentAtScanner.isAtEnd
            && sentAtMilliseconds > 0;
        BOOL valid = error == nil
            && [messageDictionary[@"controller.tread.version"] isEqualToString:@"1"]
            && [sender isKindOfClass:NSString.class] && sender.length > 0 && sender.length <= 128
            && sequenceIsValid && timestampIsValid
            && isWireBoolean(leftActiveText) && isWireBoolean(rightActiveText)
            && isWireBoolean(brakeText) && isWireBoolean(playText) && isWireBoolean(forwardText)
            && parseFiniteTreadDouble(messageDictionary[@"controller.tread.left.x"], &leftX)
            && parseFiniteTreadDouble(messageDictionary[@"controller.tread.left.y"], &leftY)
            && parseFiniteTreadDouble(messageDictionary[@"controller.tread.right.x"], &rightX)
            && parseFiniteTreadDouble(messageDictionary[@"controller.tread.right.y"], &rightY)
            && parseFiniteTreadDouble(messageDictionary[@"controller.tread.speed"], &speed)
            && leftX >= -1.0 && leftX <= 1.0 && leftY >= -1.0 && leftY <= 1.0
            && rightX >= -1.0 && rightX <= 1.0 && rightY >= -1.0 && rightY <= 1.0
            && speed >= 0.0 && speed <= 100.0;
        if (!valid) {
            NSLog(@"Ignoring malformed prioritized tread snapshot");
            return;
        }

        BOOL leftActive = [leftActiveText isEqualToString:@"1"];
        BOOL rightActive = [rightActiveText isEqualToString:@"1"];
        CGPoint leftPoint = leftActive
            ? CGPointMake(leftX, leftY)
            : CGPointMake(-1000.0, -1000.0);
        CGPoint rightPoint = rightActive
            ? CGPointMake(rightX, rightY)
            : CGPointMake(-1000.0, -1000.0);
        [[ROBControlLatencyDiagnostics shared] recordController:sender
            sequence:sequenceText left:leftPoint right:rightPoint
            brake:[brakeText isEqualToString:@"1"] speed:speed
            sentAtMilliseconds:(double)sentAtMilliseconds];
        [self.serialBox controllerId:sender
                         treadPointL:leftPoint
                         treadPointR:rightPoint
                       tredBrakeLock:[brakeText isEqualToString:@"1"]
                                speed:(float)speed
                      speedPlayPause:[playText isEqualToString:@"1"]
                  speedForwardReverse:[forwardText isEqualToString:@"1"]];
        return;
    }

    BOOL (^parseControllerPose)(id, double[8]) = ^BOOL(id rawValue, double output[8]) {
        if (![rawValue isKindOfClass:NSString.class]) {
            return NO;
        }
        NSArray<NSString *> *parts = [(NSString *)rawValue componentsSeparatedByString:@","];
        if (parts.count != 8) {
            return NO;
        }
        for (NSUInteger index = 0; index < parts.count; index++) {
            NSScanner *scanner = [NSScanner scannerWithString:parts[index]];
            if (![scanner scanDouble:&output[index]] || !scanner.isAtEnd || !isfinite(output[index])) {
                return NO;
            }
        }
        if (fabs(output[0]) > 20 || fabs(output[1]) > 20 || fabs(output[2]) > 20 || output[7] < 0) {
            return NO;
        }
        double quaternionMagnitude = sqrt(
            output[3] * output[3] + output[4] * output[4]
                + output[5] * output[5] + output[6] * output[6]
        );
        if (quaternionMagnitude <= 0.5 || quaternionMagnitude >= 1.5) {
            return NO;
        }
        for (NSUInteger index = 3; index <= 6; index++) {
            output[index] /= quaternionMagnitude;
        }
        return YES;
    };
    double leftControllerPose[8] = {0};
    double rightControllerPose[8] = {0};
    BOOL controllerPoseVersionIsValid = [messageDictionary[@"controller.pose.version"] isEqualToString:@"1"];
    BOOL leftControllerPoseValid = controllerPoseVersionIsValid
        && parseControllerPose(messageDictionary[@"controller.pose.left"], leftControllerPose);
    BOOL rightControllerPoseValid = controllerPoseVersionIsValid
        && parseControllerPose(messageDictionary[@"controller.pose.right"], rightControllerPose);
    BOOL gripperControlVersionIsValid = [messageDictionary[@"gripper.control.version"] isEqualToString:@"1"];
    NSString *leftGripperClosedText = messageDictionary[@"gripper.left.closed"];
    NSString *rightGripperClosedText = messageDictionary[@"gripper.right.closed"];
    BOOL gripperControlValid = gripperControlVersionIsValid
        && ([leftGripperClosedText isEqualToString:@"0"] || [leftGripperClosedText isEqualToString:@"1"])
        && ([rightGripperClosedText isEqualToString:@"0"] || [rightGripperClosedText isEqualToString:@"1"]);
    NSString *torsoRotationText = messageDictionary[@"torso.rotation.normalized"];
    double torsoRotation = 0;
    NSScanner *torsoScanner = [torsoRotationText isKindOfClass:NSString.class]
        ? [NSScanner scannerWithString:torsoRotationText]
        : nil;
    BOOL torsoControlValid = [messageDictionary[@"torso.control.version"] isEqualToString:@"1"]
        && torsoScanner != nil
        && [torsoScanner scanDouble:&torsoRotation]
        && torsoScanner.isAtEnd
        && isfinite(torsoRotation)
        && torsoRotation >= -1.0
        && torsoRotation <= 1.0;

    if (error != nil) {
        NSLog(@"Error data recieved: %@", [error localizedDescription]);
    }

    if ([msg isEqualToString:@"ROBWatchVoiceText"])
    {
        id rawWatchText = [messageDictionary valueForKey:@"watch.text"];
        if (![rawWatchText isKindOfClass:[NSString class]]) {
            NSLog(@"Ignoring malformed Watch voice message");
            return;
        }
        NSString *watchText = [(NSString *)rawWatchText
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (watchText.length == 0 || watchText.length > 1024) {
            NSLog(@"Ignoring empty or oversized Watch voice message");
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            // Watch dictation is an explicit text turn. Responses use the native speech box.
            [self startListeningAgain];
            if ([self.robAI sendOperatorText:watchText]) {
                [self appendConversationText:watchText fromUser:YES];
            }
            self.audioInputTaskController.textView.string =
                [self.audioInputTaskController.textView.string
                    stringByAppendingString:[NSString stringWithFormat:@"\n%@\n", watchText]];
        });
        return;
    }

    if ([msg isEqualToString:@"ROBOperatorTextV1"])
    {
        NSString *version = messageDictionary[@"operator.text.version"];
        NSString *mode = messageDictionary[@"operator.text.mode"];
        id rawText = messageDictionary[@"operator.text.value"];
        NSString *operatorText = [rawText isKindOfClass:NSString.class]
            ? [(NSString *)rawText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            : nil;
        NSCharacterSet *forbiddenControls = [[NSCharacterSet controlCharacterSet] mutableCopy];
        [(NSMutableCharacterSet *)forbiddenControls removeCharactersInString:@"\n\t"];
        BOOL valid = [version isEqualToString:@"1"]
            && [sender isKindOfClass:NSString.class] && sender.length > 0 && sender.length <= 128
            && operatorText.length > 0 && operatorText.length <= 1024
            && [operatorText rangeOfCharacterFromSet:forbiddenControls].location == NSNotFound
            && ([mode isEqualToString:@"command"] || [mode isEqualToString:@"puppetSpeech"]);
        if (!valid) {
            NSLog(@"Ignoring malformed Vision Pro operator text");
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([mode isEqualToString:@"puppetSpeech"]) {
                [self.speechBox sayIt:operatorText];
            } else {
                [self inputText:operatorText];
            }
            self.audioInputTaskController.textView.string =
                [self.audioInputTaskController.textView.string
                    stringByAppendingString:[NSString stringWithFormat:@"\nVision Pro (%@): %@\n", mode, operatorText]];
        });
        return;
    }

    if ([msg isEqualToString:@"ROBWatchDriveSnapshotV1"])
    {
        NSString *version = messageDictionary[@"watch.drive.version"];
        NSString *leftText = messageDictionary[@"watch.drive.left"];
        NSString *rightText = messageDictionary[@"watch.drive.right"];
        NSString *speedText = messageDictionary[@"watch.drive.speed"];
        NSString *brakeText = messageDictionary[@"watch.drive.brake"];
        BOOL (^parseFiniteDouble)(NSString *, double *) = ^BOOL(NSString *value, double *output) {
            if (![value isKindOfClass:[NSString class]] || value.length == 0) {
                return NO;
            }
            NSScanner *scanner = [NSScanner scannerWithString:value];
            double parsed = 0;
            if (![scanner scanDouble:&parsed] || !scanner.isAtEnd || !isfinite(parsed)) {
                return NO;
            }
            *output = parsed;
            return YES;
        };

        double left = 0;
        double right = 0;
        double speed = 0;
        BOOL valid = [version isEqualToString:@"1"] &&
            [sender isKindOfClass:[NSString class]] && sender.length > 0 && sender.length <= 128 &&
            parseFiniteDouble(leftText, &left) && left >= -1.0 && left <= 1.0 &&
            parseFiniteDouble(rightText, &right) && right >= -1.0 && right <= 1.0 &&
            parseFiniteDouble(speedText, &speed) && speed >= 5.0 && speed <= 35.0 &&
            ([brakeText isEqualToString:@"0"] || [brakeText isEqualToString:@"1"]);
        if (!valid) {
            NSLog(@"Ignoring malformed Watch drive snapshot");
            return;
        }

        BOOL brake = [brakeText isEqualToString:@"1"];
        ROBBaseControllerModel *controller = [ROBBaseControllerModel new];
        controller.touchPadPointL = brake ? CGPointMake(-1000.0, -1000.0) : CGPointMake(0.0, left * 0.5);
        controller.touchPadPointR = brake ? CGPointMake(-1000.0, -1000.0) : CGPointMake(0.0, right * 0.5);
        controller.Lat = 0;
        controller.Long = 0;
        controller.tredBrakeLock = brake;
        controller.flipperForwardIsDown = false;
        controller.flipperRelaxBrake = false;
        controller.flipperBackwardIsDown = false;
        controller.flipperBrakeLock = true;
        controller.lact1 = false;
        controller.lact2 = false;
        controller.lact3 = false;
        controller.speed = speed;
        controller.speed_playPause = false;
        controller.speed_forward_reverse = true;
        controller.textInput = @"";
        [self.serialBox controllerId:sender controllerModelData:controller];
        return;
    }
    
    if ([msg hasPrefix:@"JoinWifi:"])
    {
        NSString *wifiCredentials = [msg stringByReplacingOccurrencesOfString:@"JoinWifi:" withString:@""];
        [self joinWifi:wifiCredentials];
        return;
    }
    
    if ([msg hasPrefix:@"SetInputLanguage:"])
    {
        NSString *language = [msg stringByReplacingOccurrencesOfString:@"SetInputLanguage:" withString:@""];
        [self setROBInputLanguage:language];
        return;
    }
    if ([msg hasPrefix:@"SetOutputLanguage:"])
    {
        NSString *language = [msg stringByReplacingOccurrencesOfString:@"SetOutputLanguage:" withString:@""];
        [self setROBOutputLanguage:language];
        return;
    }
    if ([msg hasPrefix:@"ShutUp"])
    {
        [self.speechBox stopIt:nil];
        return;
    }
    if ([msg hasPrefix:@"SetVolume:"])
    {
        NSString *volume = [msg stringByReplacingOccurrencesOfString:@"SetVolume:" withString:@""];
        [self setVolume:volume.intValue];
        return;
    }
    if ([msg hasPrefix:@"SwitchMood_Anger"])
    {
        [self.speechBox switchMood_anger];
        return;
    }
    if ([msg hasPrefix:@"SwitchMood_Joy"])
    {
        [self.speechBox switchMood_joy];
        return;
    }
    if ([msg hasPrefix:@"SwitchMood_Neutral"])
    {
        [self.speechBox switchMood_neutral];
        return;
    }
    if ([msg hasPrefix:@"SwitchMood_Sadness"])
    {
        [self.speechBox switchMood_sadness];
        return;
    }
    if ([msg hasPrefix:@"SwitchMood_Fear"])
    {
        [self.speechBox switchMood_fear];
        return;
    }
    
    if ([msg isEqualToString:@"PermitAutonomousMasterController"])
    {
        // V2 autonomy uses a versioned session message. Never grant persistent
        // motion authority from this legacy unauthenticated string.
        NSLog(@"Ignoring deprecated PermitAutonomousMasterController message");
        return;
    }
    if ([msg isEqualToString:@"RequestToBeMasterController"])
    {
        if (ROBCreditAutonomy.shared.active) {
            [ROBCreditAutonomy.shared stop:@"A manual controller took over."];
            [self.robAI cancelCopilot];
        }
        if (self.copilotCameraSession || self.copilotReviewToken || [self.localArmRoutineCallID hasPrefix:@"astra:"]) {
            [self.robAI cancelCopilot];
        }
        if (self.stageShowCoordinator.isRunning) {
            [self.stageShowCoordinator cancelWithReason:@"Manual controller requested motion authority"];
        }
        [[ROBRecycleMissionCoordinator shared] stopWithReason:@"Manual controller requested motion authority"];
        if (self.autonomyCoordinator.active) {
            [self.autonomyCoordinator stopWithReason:@"Manual controller requested motion authority"];
        }
        if (self.followPersonCoordinator.active) {
            [self.followPersonCoordinator stopWithReason:@"Manual controller requested motion authority"];
        }
        [self.serialBox switchToMasterControllerID:sender];
        [self publishControlAuthorityState];
        return;
    }
    if ([msg isEqualToString:@"ReleaseMasterController"])
    {
        if ([self.serialBox.masterControllerID isEqualToString:sender]) {
            [self.serialBox stopBaseMotionAndDropHeartbeat];
            [self.serialBox switchToMasterControllerID:@"Brain"];
            [self publishControlAuthorityState];
        }
        return;
    }
    
    if ([sender isEqualToString:@"rpLidar"]){
        NSLog(@"Ignoring obsolete text RPLidar envelope; binary frame 7 is required");
        return;
    }
    /*
    0.32,-0.90,-0.28,                   Matrix row 1
    0.94,0.27,0.21,                     Matrix row 2
    -0.11,-0.33,0.94,                   Matrix row 3
    yaw=-1.292633
    pitch=0.211758
    roll=0.292573
    touchPad - -1.000000,-1.000000
    (Lat,Long):30.646698:-96.321426
    tredBrakeLock=0
    flipper=0,0,0,0
    lact=0,0,0
    speed=50.000000,play=0,forward-reverse=1
    TEXT=Testing testing 123
    */
    
    NSArray *command_components = [msg componentsSeparatedByString:@"\n"];
    
    if (command_components.count == 14)
    {
        
        NSArray *matrixRow1_array = [command_components[0] componentsSeparatedByString:@","];
        NSArray *matrixRow2_array = [command_components[1] componentsSeparatedByString:@","];
        NSArray *matrixRow3_array = [command_components[2] componentsSeparatedByString:@","];
        float m11 = [matrixRow1_array[0] floatValue];
        float m12 = [matrixRow1_array[1] floatValue];
        float m13 = [matrixRow1_array[2] floatValue];
        
        float m21 = [matrixRow2_array[0] floatValue];
        float m22 = [matrixRow2_array[1] floatValue];
        float m23 = [matrixRow2_array[2] floatValue];
        
        float m31 = [matrixRow3_array[0] floatValue];
        float m32 = [matrixRow3_array[1] floatValue];
        float m33 = [matrixRow3_array[2] floatValue];
        
        float yaw = [[command_components[3] componentsSeparatedByString:@"yaw="][1] floatValue];
        float pitch = [[command_components[4] componentsSeparatedByString:@"pitch="][1] floatValue];
        float roll = [[command_components[5] componentsSeparatedByString:@"roll="][1] floatValue];
        
        NSArray *touchPadL_array = [[command_components[6] componentsSeparatedByString:@"touchPadL - "][1] componentsSeparatedByString:@","];
        CGPoint touchPadPointL = CGPointMake([touchPadL_array[0] floatValue], [touchPadL_array[1] floatValue]);

        NSArray *touchPadR_array = [[command_components[7] componentsSeparatedByString:@"touchPadR - "][1] componentsSeparatedByString:@","];
        CGPoint touchPadPointR = CGPointMake([touchPadR_array[0] floatValue], [touchPadR_array[1] floatValue]);

        
        
        NSArray *geoPosition_array = [command_components[8] componentsSeparatedByString:@":"];
        float Lat = [geoPosition_array[0] floatValue];
        float Long = [geoPosition_array[1] floatValue];
        
        bool tredBrakeLock = [[command_components[9] componentsSeparatedByString:@"tredBrakeLock="][1] boolValue];
        if (!motionMetadataValid
            || ([motionState isEqualToString:@"drive"] && tredBrakeLock)
            || ([motionState isEqualToString:@"stopped"] && !tredBrakeLock)) {
            NSLog(@"Ignoring controller snapshot with contradictory motion metadata");
            return;
        }
        NSArray *flipper1_array = [[command_components[10] componentsSeparatedByString:@"flipper="][1] componentsSeparatedByString:@","];
        
        bool flipperForwardIsDown = [flipper1_array[0] boolValue];
        bool flipperRelaxBrake = [flipper1_array[1] boolValue];
        bool flipperBackwardIsDown = [flipper1_array[2] boolValue];
        
        bool flipperBrakeLock = [flipper1_array[3] boolValue];
        
        
        NSArray *lact_array = [[command_components[11] componentsSeparatedByString:@"lact="][1] componentsSeparatedByString:@","];
        
        bool lact1 = [lact_array[0] boolValue];
        bool lact2 = [lact_array[1] boolValue];
        bool lact3 = [lact_array[2] boolValue];
        
        NSArray *speed_array = [[command_components[12] componentsSeparatedByString:@"speed="][1] componentsSeparatedByString:@","];

        float speed = [speed_array[0] floatValue];
        bool speed_playPause = [[speed_array[1] componentsSeparatedByString:@"play="][1]  boolValue];
        bool speed_forward_reverse = [[speed_array[2] componentsSeparatedByString:@"forward-reverse="][1] boolValue] ;
        
        NSString *textInput = [command_components[13] componentsSeparatedByString:@"TEXT="][1];
        ROBBaseControllerModel *controllerModelData = [ROBBaseControllerModel new];
        controllerModelData.touchPadPointL = touchPadPointL;
        controllerModelData.touchPadPointR = touchPadPointR;
        controllerModelData.Lat = Lat;
        controllerModelData.Long = Long;
        controllerModelData.tredBrakeLock = tredBrakeLock;
        controllerModelData.motionInhibitReason = motionInhibitReason;
        controllerModelData.flipperForwardIsDown = flipperForwardIsDown;
        controllerModelData.flipperRelaxBrake = flipperRelaxBrake;
        controllerModelData.flipperBackwardIsDown = flipperBackwardIsDown;
        controllerModelData.flipperBrakeLock = flipperBrakeLock;
        controllerModelData.lact1 = lact1;
        controllerModelData.lact2 = lact2;
        controllerModelData.lact3 = lact3;
        controllerModelData.speed = speed;
        controllerModelData.speed_playPause = speed_playPause;
        controllerModelData.speed_forward_reverse = speed_forward_reverse;
        controllerModelData.textInput = textInput;
        controllerModelData.neckControlActive = isfinite(yaw) && isfinite(pitch)
            && yaw >= -1.0f && yaw <= 1.0f
            && pitch >= -1.0f && pitch <= 1.0f
            && roll >= 0.5f;
        controllerModelData.neckPan = controllerModelData.neckControlActive ? yaw : 0;
        controllerModelData.neckTilt = controllerModelData.neckControlActive ? pitch : 0;
        controllerModelData.gripperControlActive = gripperControlValid;
        controllerModelData.leftGripperClosed = gripperControlValid && [leftGripperClosedText isEqualToString:@"1"];
        controllerModelData.rightGripperClosed = gripperControlValid && [rightGripperClosedText isEqualToString:@"1"];
        controllerModelData.torsoControlActive = torsoControlValid;
        controllerModelData.torsoRotation = torsoControlValid ? (float)torsoRotation : 0;
        controllerModelData.leftControllerPoseValid = leftControllerPoseValid;
        controllerModelData.leftControllerPositionX = (float)leftControllerPose[0];
        controllerModelData.leftControllerPositionY = (float)leftControllerPose[1];
        controllerModelData.leftControllerPositionZ = (float)leftControllerPose[2];
        controllerModelData.leftControllerOrientationX = (float)leftControllerPose[3];
        controllerModelData.leftControllerOrientationY = (float)leftControllerPose[4];
        controllerModelData.leftControllerOrientationZ = (float)leftControllerPose[5];
        controllerModelData.leftControllerOrientationW = (float)leftControllerPose[6];
        controllerModelData.leftControllerPoseTimestamp = leftControllerPose[7];
        controllerModelData.rightControllerPoseValid = rightControllerPoseValid;
        controllerModelData.rightControllerPositionX = (float)rightControllerPose[0];
        controllerModelData.rightControllerPositionY = (float)rightControllerPose[1];
        controllerModelData.rightControllerPositionZ = (float)rightControllerPose[2];
        controllerModelData.rightControllerOrientationX = (float)rightControllerPose[3];
        controllerModelData.rightControllerOrientationY = (float)rightControllerPose[4];
        controllerModelData.rightControllerOrientationZ = (float)rightControllerPose[5];
        controllerModelData.rightControllerOrientationW = (float)rightControllerPose[6];
        controllerModelData.rightControllerPoseTimestamp = rightControllerPose[7];
        
        [[ROBControlLatencyDiagnostics shared] recordController:sender
            sequence:@"full snapshot" left:touchPadPointL right:touchPadPointR
            brake:tredBrakeLock speed:speed sentAtMilliseconds:0];
        [self.serialBox controllerId:sender controllerModelData:controllerModelData];
        [self.scnViewController updateWithControllerModel:controllerModelData sender:sender];
        
        NSDictionary *messageDict = @{@"message": @"Hey I got your message",
                                      @"sender": ROBControllerAcknowledgementHostName()};
        NSError *error = nil;
        [self.autoNetServer sendMessage:[NSKeyedArchiver archivedDataWithRootObject:messageDict requiringSecureCoding:false error:&error]]; //ACK acknowledge receipt to controller
    }
}

#pragma mark -

- (void) showROBNavigation
{
    // Keep RGB-D perception alive without requiring a diagnostics window.
    [self ensureBellyCameraRuntime];
    [self.bellyCameraWindowController setNavigationDemandActive:YES];
}

- (void)configureArmRoutines
{
    __weak ROBMainViewController *weakSelf = self;
    ROBArmRoutineCoordinator *routine = [ROBArmRoutineCoordinator shared];
    __block BOOL armViewPreparationStarted = NO;
    routine.cameraDemand = ^(BOOL active) {
        ROBMainViewController *strongSelf = weakSelf;
        if (active) { armViewPreparationStarted = NO; }
        if (active) { [strongSelf ensureMainCameraRuntime]; }
        [strongSelf.cameraViewController setArmRoutineDemandActive:active];
    };
    routine.prepareView = ^BOOL {
        ROBMainViewController *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.stageShowCoordinator.isRunning ||
            strongSelf.pendingRobotActionRequests.count > 0 ||
            [ROBAmberStackMaintenanceController shared].isRunning) { return NO; }
        if (!armViewPreparationStarted) {
            armViewPreparationStarted = YES;
            [strongSelf.serialBox stopBaseMotionAndDropHeartbeat];
            if (strongSelf.autonomyCoordinator.active) { [strongSelf.autonomyCoordinator stopWithReason:@"Arm inspection"]; }
            if (strongSelf.followPersonCoordinator.active) { [strongSelf.followPersonCoordinator stopWithReason:@"Arm inspection"]; }
            strongSelf.personHeadTrackingEnabled = NO;
        }
        if ([ROBLeftArmTrial shared].preservesRegisteredHeadView) {
            return strongSelf.serialBox.neckCommandStateKnown &&
                NSProcessInfo.processInfo.systemUptime >= strongSelf.serialBox.neckCommandReadyAtUptime;
        }
        return [ROBLeftArmTrial shared].isRunning
            ? [strongSelf.serialBox prepareNeckForArmInteraction]
            : [strongSelf.serialBox prepareNeckForArmInspectionWithPanDegrees:routine.inspectionPanDegrees];
    };
    routine.viewIsStationary = ^BOOL {
        ROBSerialBox *serial = weakSelf.serialBox;
        return serial != nil && ![ROBTorsoControlCenter shared].isArmed &&
            fabs([ROBTorsoControlCenter shared].commandedVelocity) < 0.001 &&
            ([ROBLeftArmTrial shared].preservesRegisteredHeadView ?
                serial.neckCommandStateKnown && NSProcessInfo.processInfo.systemUptime >= serial.neckCommandReadyAtUptime :
                [ROBLeftArmTrial shared].isRunning ? [serial isNeckReadyForArmInteraction]
                : [serial isNeckReadyForArmInspectionWithPanDegrees:routine.inspectionPanDegrees]);
    };
    routine.viewStatus = ^NSString * {
        ROBSerialBox *serial = weakSelf.serialBox;
        return [NSString stringWithFormat:@"P %ld, L %ld, U %ld; %@; %@",
            (long)serial.commandedNeckPanTarget, (long)serial.commandedLowerNeckTiltTarget,
            (long)serial.commandedUpperNeckTiltTarget, serial.neckCommandSource ?: @"unknown source",
            serial.neckCommandSafetyStatus ?: @"unknown neck state"];
    };
    ROBWorkspaceSearch *workspace = [ROBWorkspaceSearch shared];
    [ROBControllerArmApproval shared].announceApproval = ^(NSString *text) { [weakSelf.speechBox sayArmAuthorizationPrompt:text]; };
    workspace.prepareView = ^BOOL(double pan, NSInteger upper) {
        ROBMainViewController *owner = weakSelf;
        if (owner == nil || (![ROBLeftArmTrial shared].isRunning &&
            ![ROBLeftArmTrial shared].isPreparingPreviewedCanObservation && ![ROBNeckQRCalibration shared].isRunning &&
            ![ROBRecycleMissionCoordinator shared].ownsWorkspaceSearchView) || owner.stageShowCoordinator.isRunning ||
            owner.pendingRobotActionRequests.count > 0 || [ROBAmberStackMaintenanceController shared].isRunning ||
            [ROBTorsoControlCenter shared].isArmed) { return NO; }
        if (!armViewPreparationStarted) {
            armViewPreparationStarted = YES;
            [owner.serialBox stopBaseMotionAndDropHeartbeat];
            if (owner.autonomyCoordinator.active) { [owner.autonomyCoordinator stopWithReason:@"Local workspace search"]; }
            if (owner.followPersonCoordinator.active) { [owner.followPersonCoordinator stopWithReason:@"Local workspace search"]; }
            owner.personHeadTrackingEnabled = NO;
        }
        return [owner.serialBox prepareNeckForWorkspaceSearchWithPanDegrees:pan upperTarget:upper];
    };
    workspace.viewReady = ^BOOL(double pan, NSInteger upper) {
        ROBSerialBox *serial = weakSelf.serialBox;
        return serial != nil && ![ROBTorsoControlCenter shared].isArmed &&
            fabs([ROBTorsoControlCenter shared].commandedVelocity) < 0.001 &&
            [serial isNeckReadyForWorkspaceSearchWithPanDegrees:pan upperTarget:upper];
    };
    workspace.canUseView = ^BOOL(double pan, NSInteger upper) {
        ROBSerialBox *serial = weakSelf.serialBox;
        return serial != nil && serial.neckCommandStateKnown &&
            pan >= serial.currentNeckPanMinimumDegrees && pan <= serial.currentNeckPanMaximumDegrees;
    };
    workspace.boundedPan = ^double(double pan) {
        ROBSerialBox *serial = weakSelf.serialBox;
        return serial == nil ? 0 : MAX(serial.currentNeckPanMinimumDegrees, MIN(serial.currentNeckPanMaximumDegrees, pan));
    };
    workspace.panTargetForView = ^NSNumber *(double pan) {
        ROBSerialBox *serial = weakSelf.serialBox;
        if (serial == nil || !serial.neckCommandStateKnown || !isfinite(pan) ||
            pan < serial.currentNeckPanMinimumDegrees || pan > serial.currentNeckPanMaximumDegrees) { return nil; }
        ROBNeckSafetyConfig config = [serial neckSafetyConfiguration];
        int32_t target = 0;
        return ROBNeckSafetyPanDegreesToTarget(&config, pan, &target) ? @(target) : nil;
    };
    ROBNeckQRCalibration *qrCalibration = [ROBNeckQRCalibration shared];
    qrCalibration.cameraDemand = routine.cameraDemand;
    qrCalibration.prepareView = workspace.prepareView;
    qrCalibration.viewReady = workspace.viewReady;
    qrCalibration.canUseView = workspace.canUseView;
    qrCalibration.boundedPan = workspace.boundedPan;
    qrCalibration.calibrationViewAllowed = ^BOOL(double pan, NSInteger lower, NSInteger upper) {
        ROBSerialBox *serial = weakSelf.serialBox;
        if (serial == nil || lower < 5811 ||
            lower > ROBNeckSafetyForwardOverlookLowerMaximumTarget ||
            upper < 5300 || upper > 7500 || fabs(pan) > 70) { return NO; }
        ROBNeckSafetyConfig config = [serial neckSafetyConfiguration];
        config.cameraLevelingEnabled = false;
        int32_t target = 0;
        ROBNeckSafetyResult checked;
        return ROBNeckSafetyPanDegreesToTarget(&config, pan, &target) &&
            ROBNeckSafetyApply(&config, target, (int32_t)lower, (int32_t)upper, &checked) &&
            checked.panTarget == target && checked.lowerTarget == lower && checked.upperTarget == upper;
    };
    qrCalibration.calibrationViewReady = ^BOOL(double pan, NSInteger lower, NSInteger upper) {
        ROBSerialBox *serial = weakSelf.serialBox;
        if (serial == nil) { return NO; }
        ROBNeckSafetyConfig config = [serial neckSafetyConfiguration];
        int32_t target = 0;
        return serial != nil && serial.neckCommandStateKnown &&
            ![ROBTorsoControlCenter shared].isArmed && fabs([ROBTorsoControlCenter shared].commandedVelocity) < 0.001 &&
            ROBNeckSafetyPanDegreesToTarget(&config, pan, &target) &&
            serial.commandedNeckPanTarget == target && serial.commandedLowerNeckTiltTarget == lower &&
            serial.commandedUpperNeckTiltTarget == upper &&
            NSProcessInfo.processInfo.systemUptime >= serial.neckCommandReadyAtUptime;
    };
    qrCalibration.prepareCalibrationView = ^BOOL(double pan, NSInteger lower, NSInteger upper) {
        ROBMainViewController *owner = weakSelf;
        ROBSerialBox *serial = owner.serialBox;
        if (owner == nil || serial == nil || ![ROBNeckQRCalibration shared].isRunning ||
            owner.stageShowCoordinator.isRunning || owner.pendingRobotActionRequests.count > 0 ||
            [ROBAmberStackMaintenanceController shared].isRunning || [ROBTorsoControlCenter shared].isArmed ||
            fabs([ROBTorsoControlCenter shared].commandedVelocity) >= 0.001 || !serial.neckCommandStateKnown) { return NO; }
        if (!armViewPreparationStarted) {
            armViewPreparationStarted = YES;
            [serial stopBaseMotionAndDropHeartbeat];
            if (owner.autonomyCoordinator.active) { [owner.autonomyCoordinator stopWithReason:@"Neck calibration"]; }
            if (owner.followPersonCoordinator.active) { [owner.followPersonCoordinator stopWithReason:@"Neck calibration"]; }
            owner.personHeadTrackingEnabled = NO;
        }
        ROBNeckSafetyConfig config = [serial neckSafetyConfiguration];
        int32_t target = 0;
        if (!ROBNeckSafetyPanDegreesToTarget(&config, pan, &target) ||
            ![ROBNeckQRCalibration shared].calibrationViewAllowed(pan, lower, upper)) { return NO; }
        if ([ROBNeckQRCalibration shared].calibrationViewReady(pan, lower, upper)) { return YES; }
        if (NSProcessInfo.processInfo.systemUptime < serial.neckCommandReadyAtUptime) { return NO; }
        // Servo Control requests exact raw targets; that gateway intentionally
        // disables automatic leveling while retaining staged mechanical limits.
        config.cameraLevelingEnabled = false;
        int32_t desired = (int32_t)upper;
        ROBNeckSafetyResult checked;
        if (!ROBNeckSafetyApply(&config, target, (int32_t)lower, desired, &checked) ||
            checked.panTarget != target || checked.lowerTarget != lower || checked.upperTarget != upper) { return NO; }
        (void)[serial requestOperatorNeckPosePanTarget:target lowerTarget:lower upperTarget:desired];
        return [ROBNeckQRCalibration shared].calibrationViewReady(pan, lower, upper);
    };
    qrCalibration.readNeck = ^NSDictionary * {
        ROBSerialBox *serial = weakSelf.serialBox;
        if (serial == nil) { return @{@"known": @NO}; }
        ROBNeckSafetyConfig config = [serial neckSafetyConfiguration];
        double pan = 0;
        BOOL known = serial.neckCommandStateKnown &&
            ROBNeckSafetyPanTargetToDegrees(&config, (int32_t)serial.commandedNeckPanTarget, &pan);
        return @{@"known": @(known), @"pan_degrees": @(pan),
            @"lower": @(serial.commandedLowerNeckTiltTarget), @"upper": @(serial.commandedUpperNeckTiltTarget),
            @"ready_at": @(serial.neckCommandReadyAtUptime)};
    };
    ROBFixedHeadCalibrationWindowController *fixedHead = [ROBFixedHeadCalibrationWindowController shared];
    fixedHead.cameraDemand = routine.cameraDemand;
    fixedHead.holdCurrentView = ^BOOL {
        ROBMainViewController *owner = weakSelf;
        if (owner == nil || owner.stageShowCoordinator.isRunning ||
            owner.pendingRobotActionRequests.count > 0 || [ROBAmberStackMaintenanceController shared].isRunning ||
            [ROBTorsoControlCenter shared].isArmed || fabs([ROBTorsoControlCenter shared].commandedVelocity) >= 0.001 ||
            !owner.serialBox.neckCommandStateKnown) { return NO; }
        [owner.serialBox stopBaseMotionAndDropHeartbeat];
        if (owner.autonomyCoordinator.active) { [owner.autonomyCoordinator stopWithReason:@"Fixed-head registration"]; }
        if (owner.followPersonCoordinator.active) { [owner.followPersonCoordinator stopWithReason:@"Fixed-head registration"]; }
        owner.personHeadTrackingEnabled = NO;
        [owner.serialBox cancelPersonTrackingPostureSequence];
        return NSProcessInfo.processInfo.systemUptime >= owner.serialBox.neckCommandReadyAtUptime;
    };
    fixedHead.readNeck = ^NSDictionary * {
        ROBSerialBox *serial = weakSelf.serialBox;
        if (serial == nil) { return @{@"known":@NO}; }
        ROBNeckSafetyConfig config = [serial neckSafetyConfiguration];
        double pan = 0;
        BOOL known = serial.neckCommandStateKnown && ROBNeckSafetyPanTargetToDegrees(&config,
            (int32_t)serial.commandedNeckPanTarget, &pan);
        return @{@"known":@(known), @"stationary":@(![ROBTorsoControlCenter shared].isArmed &&
            fabs([ROBTorsoControlCenter shared].commandedVelocity) < 0.001),
            @"pan":@(serial.commandedNeckPanTarget), @"pan_degrees":@(pan),
            @"lower":@(serial.commandedLowerNeckTiltTarget), @"upper":@(serial.commandedUpperNeckTiltTarget),
            @"ready_at":@(serial.neckCommandReadyAtUptime)};
    };
    workspace.announce = ^(NSString *text) { [weakSelf.speechBox sayIt:text]; };
    ROBShowMotionCoordinator *rehearsal = [ROBShowMotionCoordinator shared];
    rehearsal.cameraDemand = routine.cameraDemand;
    rehearsal.prepare = ^BOOL {
        ROBMainViewController *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.stageShowCoordinator.isRunning ||
            strongSelf.pendingRobotActionRequests.count > 0 || [ROBTorsoControlCenter shared].isArmed ||
            [ROBAmberStackMaintenanceController shared].isRunning) { return NO; }
        [strongSelf.serialBox stopBaseMotionAndDropHeartbeat];
        if (strongSelf.autonomyCoordinator.active) { [strongSelf.autonomyCoordinator stopWithReason:@"Show rehearsal"]; }
        if (strongSelf.followPersonCoordinator.active) { [strongSelf.followPersonCoordinator stopWithReason:@"Show rehearsal"]; }
        strongSelf.personHeadTrackingEnabled = NO;
        [strongSelf.serialBox cancelPersonTrackingPostureSequence];
        return YES;
    };
    rehearsal.readNeck = ^NSDictionary * {
        ROBSerialBox *serial = weakSelf.serialBox;
        ROBServoControlStore *poses = [ROBServoControlStore shared];
        ROBServoCameraPosition *center = [poses cameraPositionNamed:@"fully_upright_center"];
        ROBServoCameraPosition *left = [poses cameraPositionNamed:@"fully_upright_left"];
        ROBServoCameraPosition *right = [poses cameraPositionNamed:@"fully_upright_right"];
        BOOL uprightMatches = center.lowerTarget == 6011 && center.upperTarget == 6906 &&
            left.lowerTarget == 6011 && left.upperTarget == 6906 &&
            right.lowerTarget == 6011 && right.upperTarget == 6906;
        return @{@"known": @(serial.neckCommandStateKnown && serial.commandedNeckPanTarget > 0 &&
                            serial.commandedLowerNeckTiltTarget > 0 && serial.commandedUpperNeckTiltTarget > 0),
                 @"saved_upright_valid": @(uprightMatches),
                 @"saved_center": @(center.panTarget), @"saved_left": @(left.panTarget),
                 @"saved_right": @(right.panTarget),
                 @"pan": @(serial.commandedNeckPanTarget), @"lower": @(serial.commandedLowerNeckTiltTarget),
                 @"upper": @(serial.commandedUpperNeckTiltTarget), @"ready_at": @(serial.neckCommandReadyAtUptime),
                 @"source": serial.neckCommandSource ?: @"", @"detail": serial.neckCommandSafetyStatus ?: @""};
    };
    rehearsal.commandNeck = ^NSInteger(NSInteger pan, NSInteger lower, NSInteger upper) {
        ROBSerialBox *serial = weakSelf.serialBox;
        if (serial == nil || !serial.neckCommandStateKnown) { return ROBNeckCommandDispositionRejected; }
        return [serial requestOperatorNeckPosePanTarget:pan lowerTarget:lower upperTarget:upper];
    };
    rehearsal.releaseNeck = ^{ [weakSelf.serialBox cancelNeckGestureAuthority]; };
    [routine wakeIfEnabled];
}

- (void)performLocalArmText:(NSString *)text command:(NSString *)command
{
    [self appendConversationText:text fromUser:YES];
    if ([command isEqual:@"teach"]) {
        [self.speechBox sayIt:@"Show both shoulders, hips and wrists to the main camera. I will record five seconds of slow arm movement."];
    }
    __weak ROBMainViewController *weakSelf = self;
    [[ROBArmRoutineCoordinator shared] performCommand:command target:([command isEqual:@"replay"] ? @"last" : text) completion:^(NSDictionary *result) {
        NSString *detail = result[@"detail"] ?: @"The arm routine ended.";
        [weakSelf appendConversationText:detail fromUser:NO];
        [weakSelf.speechBox sayIt:detail];
    }];
}

- (void)ensureMainCameraRuntime
{
    if (self.cameraWindowController != nil && self.cameraViewController != nil) {
        return;
    }
    NSStoryboard *storyBoard = [NSStoryboard storyboardWithName:@"Main" bundle:nil];
    self.cameraWindowController = [storyBoard instantiateControllerWithIdentifier:@"CameraWindowController"];
    (void)self.cameraWindowController.window;
    self.cameraViewController = (CameraViewController *)self.cameraWindowController.contentViewController;
    (void)self.cameraViewController.view;
    self.cameraViewController.robMainViewController = self;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(mainCameraDiagnosticsWindowWillClose:)
                                                 name:NSWindowWillCloseNotification
                                               object:self.cameraWindowController.window];
    [self updateGeminiCameraDemand];
}

- (void)ensureBellyCameraRuntime
{
    if (self.bellyCameraWindowController != nil) {
        return;
    }
    self.bellyCameraWindowController = [[ROBBellyCameraWindowController alloc] init];
}

- (IBAction)showMainCameraDiagnostics:(id)sender
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey]) {
        return;
    }
    [self showCameraCapture:sender];
}

- (IBAction)showCameraCapture:(id)sender
{
    [self ensureMainCameraRuntime];
    self.cameraWindowController.window.title = @"Camera Capture";
    [self.cameraViewController setDiagnosticsPreviewVisible:YES];
    [self.cameraWindowController showWindow:sender];
    [self.cameraWindowController.window makeKeyAndOrderFront:sender];
}

- (void)mainCameraDiagnosticsWindowWillClose:(NSNotification *)notification
{
    [self.cameraViewController setDiagnosticsPreviewVisible:NO];
}

- (IBAction)showCameraDiagnostics:(id)sender
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey]) {
        return;
    }
    [self showMainCameraDiagnostics:sender];
    [self showInsta360Diagnostics:sender];
    [self ensureBellyCameraRuntime];
    [self.bellyCameraWindowController showWindow:sender];
}

- (void)synchronizeDevelopmentCameraDiagnostics
{
    if ([[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey]) {
        [self showCameraDiagnostics:self];
    } else {
        [self.cameraViewController setDiagnosticsPreviewVisible:NO];
        [self.cameraWindowController close];
        [self.insta360DiagnosticsWindowController close];
        [self.bellyCameraWindowController close];
    }
}

- (void)setPersonHeadTrackingEnabled:(BOOL)enabled
{
    _personHeadTrackingEnabled = enabled;
    self.torsoControlsViewController.headTracking_enabled.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    if (!enabled) {
        self.personTrackingFilterInitialized = NO;
        self.personTrackingUpperBaselineTarget = 0;
        self.lastPersonTrackingUpdateUptime = 0;
        self.personTrackingHasAcquiredSubject = NO;
        self.personTrackingUprightPostureActive = NO;
        [self.serialBox cancelPersonTrackingMovements];
    }
}

- (void)changePersonHeadTracking:(NSButton *)sender
{
    self.personHeadTrackingEnabled = sender.state == NSControlStateValueOn;
    [NSUserDefaults.standardUserDefaults setBool:self.personHeadTrackingEnabled forKey:ROBPersonHeadTrackingDefaultsKey];
}

- (void) showROB_Torso_Controls
{
    if (self.torsoControlsWindowController == nil) {
        NSStoryboard *storyBoard = [NSStoryboard storyboardWithName:@"Main" bundle:nil];
        self.torsoControlsWindowController = [storyBoard instantiateControllerWithIdentifier:@"TorsoControlsWindowController"];
        self.torsoControlsViewController = (ROBTorsoControlsViewController *)self.torsoControlsWindowController.contentViewController;
        (void)self.torsoControlsViewController.view;
        [self.torsoControlsViewController setRobMainViewController:self];
        [self.torsoControlsViewController bindArm_controls];
        NSButton *tracking = self.torsoControlsViewController.headTracking_enabled;
        tracking.state = self.personHeadTrackingEnabled ? NSControlStateValueOn : NSControlStateValueOff;
        tracking.target = self;
        tracking.action = @selector(changePersonHeadTracking:);
    }
    [self.torsoControlsWindowController showWindow:self];
    [self.torsoControlsWindowController.window makeKeyAndOrderFront:self];
}

- (IBAction)showTorsoServoControls:(id)sender
{
    [self showROB_Torso_Controls];
}


- (void) showROBControls
{
    if (self.controlsWindowController == nil) {
        NSStoryboard *storyBoard = [NSStoryboard storyboardWithName:@"Main" bundle:nil];
        self.controlsWindowController = [storyBoard instantiateControllerWithIdentifier:@"ControlsWindowController"];
        [(ROBKeyboardControlsViewController *)self.controlsWindowController.contentViewController setRobMainViewController:self];
    }
    [self.controlsWindowController showWindow:self];
    [self.controlsWindowController.window makeKeyAndOrderFront:self];
}

- (IBAction)showBaseSerialConsole:(id)sender
{
    if (self.baseSerialConsoleWindowController == nil) {
        self.baseSerialConsoleWindowController =
            [[ROBBaseSerialConsoleWindowController alloc] initWithSerialBox:self.serialBox];
    } else {
        [self.baseSerialConsoleWindowController bindSerialBox:self.serialBox];
    }
    [self.baseSerialConsoleWindowController showWindow:sender];
}

- (void) shutdownAudioInput
{
}

- (void) didOutputSerialResponse_Base:(NSString *)response
{
}




- (IBAction)showControls:(id)sender
{
    [self showROBControls];
}


- (IBAction)showSerialDebug:(id)sender
{
    NSLog(@"show serial debug");
}

- (IBAction)showGeminiDiagnostics:(id)sender
{
    id appDelegate = NSApp.delegate;
    if ([appDelegate respondsToSelector:@selector(showGeminiSettings:)]) {
        [appDelegate showGeminiSettings:sender];
    }
}

- (IBAction)showSettings:(id)sender
{
    id appDelegate = NSApp.delegate;
    if ([appDelegate respondsToSelector:@selector(showPythonSettings:)]) {
        [appDelegate showPythonSettings:sender];
    }
}

- (NSViewController *)geminiProviderSettingsViewController
{
    if (self.robAI == nil) {
        return nil;
    }
    if (self.geminiSettingsViewController == nil) {
        self.geminiSettingsViewController =
            [[ROBGeminiSettingsViewController alloc] initWithRobAI:self.robAI];
        self.geminiSettingsViewController.controlDelegate = self;
    }
    return self.geminiSettingsViewController;
}

- (IBAction)showInsta360Diagnostics:(id)sender
{
    if (self.insta360DiagnosticsWindowController == nil) {
        self.insta360DiagnosticsWindowController =
            [[ROBInsta360DiagnosticsWindowController alloc] init];
    }
    [self.insta360DiagnosticsWindowController showWindow:sender];
}

- (IBAction)showSystemStatus:(id)sender
{
    [self ensureSystemStatusCoordinator];
    [self.systemStatusCoordinator showWindow:sender];
}

- (IBAction)showControlLatency:(id)sender
{
    [self ensureSystemStatusCoordinator];
    [self.systemStatusCoordinator showControlLatency:sender];
}

- (void)ensureSystemStatusCoordinator
{
    if (self.systemStatusCoordinator == nil) {
        self.systemStatusCoordinator = [[ROBSystemStatusCoordinator alloc]
            initWithRobAI:self.robAI
            cameraViewController:self.cameraViewController
            autoNetServer:self.autoNetServer
            stageShowCoordinator:self.stageShowCoordinator];
    }
}

- (IBAction)showStageShow:(id)sender
{
    if (self.stageShowCoordinator == nil) {
        return;
    }
    if (self.stageShowWindowController == nil) {
        self.stageShowWindowController =
            [[ROBStageShowWindowController alloc] initWithStageShowCoordinator:self.stageShowCoordinator];
    }
    [self.stageShowWindowController showWindow:sender];
}


- (IBAction)showMainNavigation:(id)sender
{
    [self ensureBellyCameraRuntime];
    [self.bellyCameraWindowController showWindow:sender];
}

@end
