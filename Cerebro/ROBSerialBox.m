//
//  ROBSerialBox.m
//  Cerebro
//
//  Created by Rob Makina on 1/2/18.
//  Copyright © 2018 Rob Makina. All rights reserved.
//
/*
 
 ORBITUSROBOTICS RHAPIv1.0
 
                                            brake  M1   brake  M2   brake  M3    LACT
INPUT: FULL BRAKE Command String         = ~+0001,+0000,+0001,+0000,+0001,+0000,+0000
Release Brakes Command String            = ~+0000,+0000,+0000,+0000,+0000,+0000,+0000
Full Motor Forward String                = ~+0000,+0100,+0000,+0100,+0000,+0000,+0000
Full Motor Backward String               = ~+0000,-0100,+0000,-0100,+0000,+0000,+0000

Turn Right                               = ~+0000,+0100,+0000,-0100,+0000,+0000,+0000
Turn Left                                = ~+0000,-0100,+0000,+0100,+0000,+0000,+0000

Left Motor Command String                = ~+0000,+0100,+0000,+0000,+0000,+0000,+0000
Right Motor Command String               = ~+0000,+0000,+0000,+0100,+0000,+0000,+0000
Flipper forwards MotorCommand String     = ~+0000,+0000,+0000,+0000,+0000,+0100,+0000
Flipper backwards MotorCommand String    = ~+0000,+0000,+0000,+0000,+0000,-0100,+0000
LACT forwards MotorCommand String        = ~+0000,+0000,+0000,+0000,+0000,+0000,+3200
LACT backwards MotorCommand String       = ~+0000,+0000,+0000,+0000,+0000,+0000,-3200


OUTPUT: ir sensor array in cm : (fl, fr, l, r, bl, br) from front left to back right
 
 IMU Pulse
 ax = 2.01 ay = -83.44 az = -1085.94 mg
 gx = -0.13 gy = 0.05 gz = -0.03 deg/s
 mx = -1600 my = -1261 mz = -420 mG
 q0 = 0.05 qx = 0.10 qy = -0.39 qz = 0.91
 Yaw, Pitch, Roll: 175.03, -12.40, -46.15
 Temperature is 28.9 degrees C
 rate = 0.21 Hz

*/

#import "ROBSerialBox.h"
#import "ROBPersonTrackingPolicy.h"
#import "ROBPersonTrackingPreferences.h"
#import "ROBMainViewController.h"
#import "ROBSpeechBox.h"
#import "ROBBaseControllerModel.h"
#import "ROBPythonRuntime.h"
#import "ROBSystemDependencyManager.h"
#import "ROBTaskLaunchGuard.h"
#import "Cerebro-Swift.h"

// Keep a small live console; the complete controller log remains on Amber.
// Repeated whole-history text layout and AX extraction delayed native input.
static void ROBAppendArmConsole(NSTextView *console, NSString *message) {
    if (console == nil || message.length == 0) return;
    NSString *tail = message.length > 4096 ? [message substringFromIndex:message.length - 4096] : message;
    NSString *combined = [console.string ?: @"" stringByAppendingString:tail];
    if (combined.length > 4096) combined = [combined substringFromIndex:combined.length - 4096];
    console.string = combined;
    if (console.window.visible && !console.window.miniaturized) [console scrollToEndOfDocument:nil];
}
static void ROBAppendBoundedCoreData(NSMutableData *buffer, NSData *data) {
    [buffer appendData:data];
    if (buffer.length > 65536) [buffer replaceBytesInRange:NSMakeRange(0, buffer.length - 65536) withBytes:NULL length:0];
}

#include <sys/select.h>
#include <errno.h>
#include <float.h>


#define kRHAPI_BAUDRATE 250000
// This exact line already exists in the long-running Base firmware. Head and Torso use
// their own role names, so Cerebro can identify Base without requiring a show-day flash.
static NSString * const kROBBaseLegacyStartupIdentity = @"BEGIN BASE STARTUP SEQUENCE";
static NSTimeInterval const kROBBaseProbeTimeoutSeconds = 15.0;
static NSTimeInterval const kMaestroReconnectDelaySeconds = 2.0;
static NSInteger const kPololuUSBVendorID = 0x1ffb;
static NSString * const kROBNeckSafetyConfigurationDefaultsKey = @"ROBNeckSafetyConfigurationV3";
static NSString * const kROBNeckSafetyV2ConfigurationDefaultsKey = @"ROBNeckSafetyConfigurationV2";
static NSString * const kROBNeckSafetyLegacyConfigurationDefaultsKey = @"ROBNeckSafetyConfigurationV1";
static NSString * const kROBMaestroServoSmoothingEnabledDefaultsKey = @"ROBMaestroServoSmoothingEnabled";
static NSString * const kROBMaestroServoSpeedLimitDefaultsKey = @"ROBMaestroServoSpeedLimit";
static NSString * const kROBMaestroServoAccelerationLimitDefaultsKey = @"ROBMaestroServoAccelerationLimit";
static NSString * const kROBMaestroServoMotionProfileVersionDefaultsKey = @"ROBMaestroServoMotionProfileVersion";
static NSString * const kROBLastVerifiedMaestroCommandPortDefaultsKey =
    @"ROB.Hardware.LastVerifiedMaestroCommandPort";
static NSString * const kROBLastVerifiedBaseSerialPortDefaultsKey =
    @"ROB.Hardware.LastVerifiedBaseSerialPort";
static NSString * const kROBTiccmdExecutablePathDefaultsKey =
    @"ROBTiccmdExecutablePath";
static NSString * const kROBLastVerifiedTicSerialNumberDefaultsKey =
    @"ROB.Hardware.LastVerifiedTicSerialNumber";
static NSTimeInterval const kROBNeckManualOverrideSeconds = 2.0;
static NSString * const kROBPersonTrackingCenteringSource = @"Torso face tracking";
static NSTimeInterval const kROBPersonTrackingObservationSettleSeconds = 0.1;
static NSTimeInterval const kROBNeckVisionAuthoritySeconds = 0.35;
static NSTimeInterval const kROBNeckPanRecenterSeconds = 1.0;
static NSTimeInterval const kROBNeckClearanceSettleSeconds = 0.75;
static NSTimeInterval const kROBNeckSupervisedRecoverySeconds = 5.0;
static NSTimeInterval const kROBServoControlSettleLeaseSeconds = 0.25;
static NSString * const kROBSafeNeckStartupLiftSource = @"Torso safe startup lift";
static NSString * const kROBSafeNeckStartupRestSource = @"Torso safe startup rest";
static NSString * const kROBServoControlSource = @"Torso servo control";
static NSString * const kROBFollowTrackingClearanceSource =
    @"Follow tracking clearance";
static NSString * const kROBPersonTrackingUprightSource =
    @"Person tracking upright endpoint";
static NSString * const kROBPersonTrackingPostureSource =
    @"Person tracking posture sequence";
static NSUInteger const kROBBaseConsoleMaximumCharacters = 256 * 1024;
enum { kROBMiniMaestroChannelCount = 24 };

typedef NS_ENUM(NSInteger, ROBSafeNeckStartupPhase) {
    ROBSafeNeckStartupPhaseInactive = 0,
    ROBSafeNeckStartupPhaseLifting,
    ROBSafeNeckStartupPhaseCentering,
    ROBSafeNeckStartupPhaseLowering,
};

static NSInteger const kROBMaestroServoMotionProfileDefaultsVersion = 3;
static NSInteger const kROBLegacyMaestroDefaultServoSpeedLimit = 40;
static NSInteger const kROBLegacyMaestroDefaultServoAccelerationLimit = 4;
NSInteger const ROBMaestroDefaultServoSpeedLimit = 20;
NSInteger const ROBMaestroDefaultServoAccelerationLimit = 2;
NSInteger const ROBMaestroResponsiveServoSpeedLimit = 35;
NSInteger const ROBMaestroResponsiveServoAccelerationLimit = 3;

static double ROBTargetOverflow(double target, double minimum, double maximum)
{
    if (target < minimum) return minimum - target;
    if (target > maximum) return target - maximum;
    return 0.0;
}

static BOOL ROBNeckPanBoundsAreValid(ROBNeckSafetyPanBounds bounds)
{
    return isfinite(bounds.minimumDegrees)
        && isfinite(bounds.maximumDegrees)
        && bounds.minimumDegrees <= bounds.maximumDegrees;
}

static BOOL ROBNeckPanBoundsContain(
    ROBNeckSafetyPanBounds outer,
    ROBNeckSafetyPanBounds inner
)
{
    return ROBNeckPanBoundsAreValid(outer)
        && ROBNeckPanBoundsAreValid(inner)
        && inner.minimumDegrees >= outer.minimumDegrees
        && inner.maximumDegrees <= outer.maximumDegrees;
}

static BOOL ROBNeckPanBoundsIntersect(
    ROBNeckSafetyPanBounds first,
    ROBNeckSafetyPanBounds second,
    ROBNeckSafetyPanBounds *intersectionOut
)
{
    if (!ROBNeckPanBoundsAreValid(first)
        || !ROBNeckPanBoundsAreValid(second)
        || intersectionOut == NULL) {
        return NO;
    }
    ROBNeckSafetyPanBounds intersection = {
        .minimumDegrees = fmax(first.minimumDegrees, second.minimumDegrees),
        .maximumDegrees = fmin(first.maximumDegrees, second.maximumDegrees),
    };
    if (!ROBNeckPanBoundsAreValid(intersection)) return NO;
    *intersectionOut = intersection;
    return YES;
}

static BOOL ROBNeckConservativeUnknownPanBounds(
    const ROBNeckSafetyConfig *configuration,
    ROBNeckSafetyPanBounds *boundsOut
)
{
    if (configuration == NULL || boundsOut == NULL) return NO;
    ROBNeckSafetyPanBounds unknownBounds = {0};
    ROBNeckSafetyPanBounds restrictedBounds = {0};
    ROBNeckSafetyPanBounds fullBounds = {0};
    if (!ROBNeckSafetyAllowedPanBounds(
            configuration,
            ROBNeckSafetyTargetOff,
            &unknownBounds
        )
        || !ROBNeckSafetyAllowedPanBounds(
            configuration,
            configuration->lowerMinimumTarget,
            &restrictedBounds
        )
        || !ROBNeckSafetyAllowedPanBounds(
            configuration,
            ROBNeckSafetyFullPanLowerThresholdTarget,
            &fullBounds
        )) {
        return NO;
    }
    ROBNeckSafetyPanBounds knownExtremes = {0};
    if (!ROBNeckPanBoundsIntersect(
            restrictedBounds,
            fullBounds,
            &knownExtremes
        )) {
        return NO;
    }
    return ROBNeckPanBoundsIntersect(unknownBounds, knownExtremes, boundsOut);
}

static BOOL ROBNeckClampPanResultToBounds(
    const ROBNeckSafetyConfig *configuration,
    ROBNeckSafetyPanBounds bounds,
    ROBNeckSafetyResult *result
)
{
    if (configuration == NULL
        || result == NULL
        || !ROBNeckPanBoundsAreValid(bounds)) {
        return NO;
    }
    result->allowedPanMinimumDegrees = bounds.minimumDegrees;
    result->allowedPanMaximumDegrees = bounds.maximumDegrees;
    if (result->panTarget == ROBNeckSafetyTargetOff) return YES;

    double degrees = NAN;
    if (!ROBNeckSafetyPanTargetToDegrees(configuration, result->panTarget, &degrees)) {
        return NO;
    }
    double boundedDegrees = fmax(
        bounds.minimumDegrees,
        fmin(bounds.maximumDegrees, degrees)
    );
    int32_t boundedTarget = ROBNeckSafetyTargetOff;
    if (!ROBNeckSafetyPanDegreesToTarget(
            configuration,
            boundedDegrees,
            &boundedTarget
        )) {
        return NO;
    }
    if (boundedTarget != result->panTarget) result->panClamped = true;
    result->panTarget = boundedTarget;
    return YES;
}

NSNotificationName const ROBSerialHardwareDidChangeNotification =
    @"ROBSerialHardwareDidChangeNotification";
NSNotificationName const ROBMaestroDidConnectNotification =
    @"ROBMaestroDidConnectNotification";
NSNotificationName const ROBSafeNeckStartupCommandDidChangeNotification =
    @"ROBSafeNeckStartupCommandDidChangeNotification";
NSNotificationName const ROBServoControlNeckDemandDidChangeNotification =
    @"ROBServoControlNeckDemandDidChangeNotification";
NSString * const ROBServoControlPanTargetUserInfoKey = @"panTarget";
NSString * const ROBServoControlLowerTargetUserInfoKey = @"lowerTarget";
NSString * const ROBServoControlUpperTargetUserInfoKey = @"upperTarget";

#define kRHAPI_SERIAL_PORT_BASE     @"/dev/cu.usbmodem21201"


#define kRHAPI_MAESTRO_BAUDRATE 9600

#define kMaxTurnSpeed 100
#define kMaxMovementSpeed 255

// ROBController publishes at 5 Hz. Three missed snapshots expire authority;
// after one neutral/braked write Cerebro stops writing so the Arduino hardware
// deadman can de-energize independently.
static NSTimeInterval const kControllerSnapshotFreshnessSeconds = 0.6;

#define kBaseSerialContext 2
#define kMaestroSerialContext 3

@interface ROBSerialBox()
@property (readwrite, assign) float actualSpeedL;
@property (readwrite, assign) float actualSpeedR;
@property (readwrite, assign) BOOL masterControllerInputWasFresh;
@property (atomic, readwrite) BOOL baseOutputMayBeMoving;
@property (readwrite, assign) NSTimeInterval lastControllerRenderUptime;
@property (readwrite, assign) int lastVisionNeckPanTarget;
@property (readwrite, assign) int lastVisionNeckTiltTarget;
@property (readwrite, assign) NSInteger commandedNeckPanTarget;
@property (readwrite, assign) NSInteger commandedLowerNeckTiltTarget;
@property (readwrite, assign) NSInteger commandedUpperNeckTiltTarget;
@property (readwrite, assign, getter=isNeckPanCommandKnown) BOOL neckPanCommandKnown;
@property (readwrite, assign, getter=isLowerNeckTiltCommandKnown) BOOL lowerNeckTiltCommandKnown;
@property (readwrite, assign, getter=isUpperNeckTiltCommandKnown) BOOL upperNeckTiltCommandKnown;
@property (readwrite, assign) double commandedNeckPanDegrees;
@property (readwrite, assign) double currentNeckPanMinimumDegrees;
@property (readwrite, assign) double currentNeckPanMaximumDegrees;
@property (readwrite, assign, getter=isNeckPanCommandLimited) BOOL neckPanCommandLimited;
@property (readwrite, assign, getter=isUpperNeckCommandCompensated) BOOL upperNeckCommandCompensated;
@property (readwrite, assign, getter=isNeckSafetyCalibrationConfirmed) BOOL neckSafetyCalibrationConfirmed;
@property (readwrite, copy) NSString *neckCommandSource;
@property (readwrite, copy) NSString *neckCommandSafetyStatus;
@property (readwrite, assign) ROBNeckSafetyConfig activeNeckSafetyConfiguration;
@property (readwrite, assign) BOOL neckLevelingReferenceIsValid;
@property (readwrite, assign) int neckLevelingReferenceLowerTarget;
@property (readwrite, assign) int panEnvelopeLowerTarget;
@property (readwrite, assign) BOOL panEnvelopeLowerTargetIsKnown;
@property (readwrite, assign) int pendingPanEnvelopeLowerTarget;
@property (readwrite, assign) NSTimeInterval pendingPanEnvelopeReadyAt;
@property (readwrite, assign) ROBNeckSafetySettleGate panRecenterSettleGate;
@property (readwrite, assign) NSTimeInterval commandedNeckPanTargetReadyAt;
@property (readwrite, assign) NSTimeInterval commandedLowerNeckTargetReadyAt;
@property (readwrite, assign) NSTimeInterval commandedUpperNeckTargetReadyAt;
@property (readwrite, assign) BOOL personFollowTrackingPrepared;
@property (readwrite, assign, getter=isPersonTrackingUprightTransitionActive)
    BOOL personTrackingUprightTransitionActive;
@property (readwrite, assign) int personTrackingUprightPanTarget;
@property (readwrite, assign) int personTrackingUprightLowerTarget;
@property (readwrite, assign) int personTrackingUprightUpperTarget;
@property (readwrite, assign) BOOL personTrackingUprightAdvanceScheduled;
@property (readwrite, assign) NSUInteger personTrackingUprightGeneration;
@property (readwrite, assign, getter=isPersonTrackingPostureSequenceActive)
    BOOL personTrackingPostureSequenceActive;
@property (readwrite, copy) NSArray<NSString *> *personTrackingPostureNames;
@property (readwrite, copy) NSArray<ROBServoCameraPosition *> *personTrackingPosturePositions;
@property (readwrite, assign) NSUInteger personTrackingPostureIndex;
@property (readwrite, assign) NSUInteger personTrackingPostureGeneration;
@property (readwrite, assign) BOOL personTrackingPostureAdvanceScheduled;
@property (readwrite, assign) NSTimeInterval personTrackingPostureDeadline;
@property (readwrite, assign) NSTimeInterval manualNeckOverrideUntil;
@property (readwrite, assign) NSTimeInterval visionNeckAuthorityUntil;
@property (readwrite, assign) NSTimeInterval gestureNeckAuthorityUntil;
@property (readwrite, assign) BOOL torsoNeckAuthorityRequiresOperatorAction;
@property (readwrite, assign) BOOL lastDesiredUpperNeckTargetIsKnown;
@property (readwrite, assign) int lastDesiredUpperNeckTarget;
@property (readwrite, assign) NSTimeInterval supervisedLowerRecoveryUntil;
@property (readwrite, assign) int supervisedLowerRecoveryPanTarget;
@property (readwrite, assign) int supervisedLowerRecoveryTarget;
@property (readwrite, assign) int supervisedLowerRecoveryUpperTarget;
@property (readwrite, assign, getter=isSafeNeckStartupInProgress) BOOL safeNeckStartupInProgress;
@property (readwrite, assign) ROBSafeNeckStartupPhase safeNeckStartupPhase;
@property (readwrite, assign) NSUInteger safeNeckStartupGeneration;
@property (readwrite, assign) NSTimeInterval safeNeckStartupReadyAt;
@property (readwrite, assign) NSTimeInterval lastNeckTraceWriteUptime;
@property (readwrite, retain) ROBServoSequencePhase *safeNeckStartupPhaseOne;
@property (readwrite, retain) ROBServoSequencePhase *safeNeckStartupPhaseTwo;
@property (readwrite, retain) ROBServoSequencePhase *safeNeckStartupPhaseThree;
@property (readwrite, assign) BOOL visionGripperStateIsKnown;
@property (readwrite, assign) BOOL lastVisionLeftGripperClosed;
@property (readwrite, assign) BOOL lastVisionRightGripperClosed;
- (ROBNeckCommandDisposition)advancePersonTrackingPostureSequence;
- (void)schedulePersonTrackingPostureAdvance;
- (void)publishAcceptedPersonTrackingNeckDemand;

@property (readwrite, retain) NSTimer *verbalInputTimer;
@property (readwrite, retain) NSTimer *controllerTimer;

@property (readwrite, retain) NSString *tempTextInput;
@property (readwrite, retain) NSMutableDictionary *controlModelDataDictionary;
@property (readwrite, retain) NSMutableDictionary *treadControlModelDataDictionary;
@property (readwrite, retain) NSMutableData* receivedData_R11_Core;
@property (readwrite, retain) NSMutableData* receivedData_R11_log;
@property (readwrite, retain) NSMutableData* receivedData_L10_Core;
@property (readwrite, retain) NSMutableData* receivedData_L10_log;
@property (readwrite, retain) NSMutableData *baseSerialReceiveBuffer;
@property (readwrite, assign) BOOL baseDetectionInProgress;
@property (readwrite, assign) BOOL maestroConnectionValid;
@property (readwrite, assign) NSUInteger neckWriteRevision;
@property (readwrite, assign) NSTimeInterval reviewedCameraPanHoldUntil;
@property (readwrite, assign) BOOL maestroReconnectScheduled;
@property (readwrite, assign) BOOL maestroReconnectInProgress;
@property (readwrite, assign) BOOL maestroMissingWasReported;
@property (readwrite, assign, getter=isMaestroServoSmoothingEnabled) BOOL maestroServoSmoothingEnabled;
@property (readwrite, assign) NSInteger maestroServoSpeedLimit;
@property (readwrite, assign) NSInteger maestroServoAccelerationLimit;
@property (readwrite, copy) NSString *maestroDevicePath;
@property (atomic, readwrite, copy) NSString *baseSerialStatusText;
@property (atomic, readwrite, copy) NSString *maestroSerialStatusText;
@property (readwrite, assign) BOOL core_R11_isOnline;
@property (readwrite, assign) BOOL core_L10_isOnline;
@property (readwrite, retain) NSTask *sshTask_R11_Core;
@property (readwrite, retain) NSTask *sshTask_L10_Core;
@property (readwrite, retain) NSTask *sshTask_R11_log;
@property (readwrite, retain) NSTask *sshTask_L10_log;

- (void)runPythonArguments:(NSArray<NSString *> *)arguments operation:(NSString *)operation;
- (NSString *)ticcmdExecutablePath;
- (void)refreshTicControllerSelection;
- (BOOL)runReadOnlyTiccmdAtPath:(NSString *)ticcmdPath
                      arguments:(NSArray<NSString *> *)arguments
                         output:(NSString **)output;
- (void)performSSHpassOperation:(NSString *)operation block:(dispatch_block_t)block;
- (BOOL)launchSSHpassTask:(NSTask *)task operation:(NSString *)operation;
- (void)reportSSHpassError:(NSError *)error operation:(NSString *)operation;
- (void)startSSHIntoAmberMasterAndRunTail_R11;
- (void)startSSHIntoAmberMasterAndRunCore_R11;
- (void)startShutdown_R11_core;
- (void)startSSHIntoAmberMasterAndRunTail_L10;
- (void)startSSHIntoAmberMasterAndRunCore_L10;
- (void)startShutdown_L10_core;
- (void)presentSupervisedAmberGripperControls;

- (NSString *) openSerialPort: (NSString *)serialPortFile baud: (speed_t)baudRate serialFileDescriptor:(int *)serialFileDescriptor contextInt:(int)context;
- (NSArray<NSString *> *)usbSerialPortPaths;
- (NSString *)lastVerifiedMaestroCommandPortPath;
- (NSString *)maestroCommandPortPath;
- (void)attemptMaestroReconnect;
- (void)scheduleMaestroReconnectAfterDelay:(NSTimeInterval)delay;
- (void)markMaestroDisconnectedForErrno:(int)errorNumber;
- (BOOL)writeMaestroBytes:(const void *)bytes length:(size_t)length;
- (BOOL)sendMaestroServoMotionSettingsEnabled:(BOOL)enabled
                                    speedLimit:(NSInteger)speedLimit
                             accelerationLimit:(NSInteger)accelerationLimit;
- (NSTimeInterval)maestroMotionDurationFromTarget:(int)fromTarget
                                         toTarget:(int)toTarget;
- (BOOL)sendMaestroTarget:(unsigned short)target channel:(unsigned char)channel;
- (BOOL)sendMaestroLowerTarget:(unsigned short)lowerTarget
                   upperTarget:(unsigned short)upperTarget;
- (void)traceNeckWriteForSource:(NSString *)source
                 firstChannel:(NSInteger)channel
                      targets:(NSArray<NSNumber *> *)targets;
- (ROBNeckCommandDisposition)applySafeNeckPanTarget:(int)panTarget
              lowerTiltTarget:(int)lowerTiltTarget
            desiredUpperTarget:(int)desiredUpperTarget
                  includeLower:(BOOL)includeLower
 allowSupervisedLowerRecovery:(BOOL)allowSupervisedLowerRecovery
                        source:(NSString *)source;
- (void)refreshSettledNeckEnvelopeAtTime:(NSTimeInterval)now;
- (void)refreshPersonTrackingUprightTransitionAtTime:(NSTimeInterval)now;
- (void)schedulePersonTrackingUprightTransitionAdvance;
- (void)advanceSafeNeckStartupForGeneration:(NSUInteger)generation;
- (void)scheduleSafeNeckStartupAdvanceForGeneration:(NSUInteger)generation
                                             atTime:(NSTimeInterval)readyAt;
- (void)invalidateNeckCommandStateWithStatus:(NSString *)status;
- (ROBNeckSafetyConfig)loadNeckSafetyConfiguration;
- (void)persistNeckSafetyConfiguration:(ROBNeckSafetyConfig)configuration;
- (void)connectToDetectedBase;
- (BOOL)probeBaseFirmwareAtPath:(NSString *)path fileDescriptor:(int *)matchedFileDescriptor;
- (void)consumeBaseSerialBytes:(const void *)bytes length:(NSUInteger)length;
- (void)handleBaseSerialLine:(NSString *)line;
- (void)renderControllerPrioritized:(BOOL)urgent;

- (void)appendToIncomingText_base: (id) text;


- (void)incomingTextUpdateThread_base: (NSThread *) parentThread;

- (void) refreshSerialList_base: (NSString *) selectedText;
- (void) refreshSerialList_maestro: (NSString *) selectedText;


- (void) writeString: (NSString *)str serialFileDescriptor:(int)serialFileDescriptor;
- (void) writeByte: (uint8_t *)val serialFileDescriptor:(int)serialFileDescriptor;


- (IBAction) refreshAction: (id) cntrl;
- (void) sendText:(id)cntrl serialInputField:(NSTextField *)serialInputField serialFileDescriptor:(int)serialFileDescriptor;

- (void) resetButton: (NSButton *) btn;


- (IBAction)forward:(id)sender;
- (IBAction)backward:(id)sender;
- (IBAction)left:(id)sender;
- (IBAction)right:(id)sender;
- (IBAction)up:(id)sender;
- (IBAction)down:(id)sender;
- (IBAction)leanforward:(id)sender;
- (IBAction)leanback:(id)sender;



@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *animationMaestroValues;
@property (nonatomic, assign) NSTimeInterval animationOutputUntil;
@property (nonatomic, assign) BOOL animationLACTActive;
@property (nonatomic, assign) BOOL animationNeckActive;
@property (nonatomic, assign) BOOL animationNeckPending;
@end


typedef enum : NSUInteger {
    head = 0,
    torso,
    base,
    maestro
} SerialContext;



@implementation ROBSerialBox

- (BOOL)basePortConnected { return serialFileDescriptor_base >= 0; }


- (instancetype)init
{
    self = [super init];
    if (self) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSInteger motionProfileVersion = [defaults
            integerForKey:kROBMaestroServoMotionProfileVersionDefaultsKey];
        if (motionProfileVersion
            < kROBMaestroServoMotionProfileDefaultsVersion) {
            NSNumber *savedSpeedLimit = [defaults
                objectForKey:kROBMaestroServoSpeedLimitDefaultsKey];
            NSNumber *savedAccelerationLimit = [defaults
                objectForKey:kROBMaestroServoAccelerationLimitDefaultsKey];
            // Migrate only complete factory profiles; retain custom tuning.
            BOOL formerFactoryProfile = savedSpeedLimit != nil
                && savedAccelerationLimit != nil
                && ((savedSpeedLimit.integerValue
                        == kROBLegacyMaestroDefaultServoSpeedLimit
                    && savedAccelerationLimit.integerValue
                        == kROBLegacyMaestroDefaultServoAccelerationLimit)
                    || (savedSpeedLimit.integerValue
                        == ROBMaestroResponsiveServoSpeedLimit
                    && savedAccelerationLimit.integerValue
                        == ROBMaestroResponsiveServoAccelerationLimit));
            if (formerFactoryProfile) {
                [defaults setInteger:ROBMaestroDefaultServoSpeedLimit
                              forKey:kROBMaestroServoSpeedLimitDefaultsKey];
                [defaults
                    setInteger:ROBMaestroDefaultServoAccelerationLimit
                        forKey:kROBMaestroServoAccelerationLimitDefaultsKey];
            }
            if ([defaults doubleForKey:ROBPersonTrackingPanSpeedDefaultsKey]
                    == (double)ROBPersonTrackingResponsivePanTargetsPerSecond) {
                [defaults setDouble:ROBPersonTrackingDefaultPanTargetsPerSecond
                             forKey:ROBPersonTrackingPanSpeedDefaultsKey];
            }
            if ([defaults doubleForKey:ROBPersonTrackingVerticalSpeedDefaultsKey]
                    == (double)ROBPersonTrackingResponsiveVerticalTargetsPerSecond) {
                [defaults setDouble:ROBPersonTrackingDefaultVerticalTargetsPerSecond
                             forKey:ROBPersonTrackingVerticalSpeedDefaultsKey];
            }
            [defaults
                setInteger:kROBMaestroServoMotionProfileDefaultsVersion
                    forKey:kROBMaestroServoMotionProfileVersionDefaultsKey];
        }
        [defaults registerDefaults:@{
            kROBMaestroServoSmoothingEnabledDefaultsKey: @YES,
            kROBMaestroServoSpeedLimitDefaultsKey:
                @(ROBMaestroDefaultServoSpeedLimit),
            kROBMaestroServoAccelerationLimitDefaultsKey:
                @(ROBMaestroDefaultServoAccelerationLimit),
        }];
        NSInteger speedLimit = [defaults
            integerForKey:kROBMaestroServoSpeedLimitDefaultsKey];
        NSInteger accelerationLimit = [defaults
            integerForKey:kROBMaestroServoAccelerationLimitDefaultsKey];
        self.maestroServoSmoothingEnabled = [defaults
            boolForKey:kROBMaestroServoSmoothingEnabledDefaultsKey];
        self.maestroServoSpeedLimit = speedLimit >= 1
                && speedLimit <= ROBNeckSafetyMaximumMaestroTarget
            ? speedLimit
            : ROBMaestroDefaultServoSpeedLimit;
        self.maestroServoAccelerationLimit = accelerationLimit >= 1
                && accelerationLimit <= UINT8_MAX
            ? accelerationLimit
            : ROBMaestroDefaultServoAccelerationLimit;
    }
    return self;
}

- (ROBNeckSafetyConfig)loadNeckSafetyConfiguration
{
    ROBNeckSafetyConfig configuration = ROBNeckSafetyDefaultConfig();
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *saved = [defaults
        dictionaryForKey:kROBNeckSafetyConfigurationDefaultsKey];
    NSInteger storedVersion = 3;
    if (saved == nil) {
        storedVersion = 2;
        saved = [defaults
            dictionaryForKey:kROBNeckSafetyV2ConfigurationDefaultsKey];
    }
    if (saved == nil) {
        storedVersion = 1;
        saved = [defaults
            dictionaryForKey:kROBNeckSafetyLegacyConfigurationDefaultsKey];
    }

    NSNumber *expectedVersion = @(storedVersion);
    NSArray<NSString *> *requiredCommonNumberKeys = @[
        @"panMinimumTarget", @"panCenterTarget", @"panMaximumTarget",
        @"panTargetsPerDegree", @"lowerMinimumTarget",
        @"lowerFullPanLowTarget", @"lowerFullPanHighTarget",
        @"lowerMaximumTarget", @"upperMinimumTarget", @"upperMaximumTarget",
        @"restrictedPanDegrees", @"upperCounterRotationGain"
    ];
    if (![saved[@"version"] isEqual:expectedVersion]
        || ![saved[@"calibrationConfirmed"] isKindOfClass:NSNumber.class]) {
        self.neckSafetyCalibrationConfirmed = NO;
        return configuration;
    }
    for (NSString *key in requiredCommonNumberKeys) {
        if (![saved[key] isKindOfClass:NSNumber.class]) {
            self.neckSafetyCalibrationConfirmed = NO;
            return configuration;
        }
    }
    if (storedVersion >= 2) {
        for (NSString *key in @[
            @"lowerForwardRestrictedTarget",
            @"forwardPanMinimumDegrees",
            @"forwardPanMaximumDegrees"
        ]) {
            if (![saved[key] isKindOfClass:NSNumber.class]) {
                self.neckSafetyCalibrationConfirmed = NO;
                return configuration;
            }
        }
    }
    if (storedVersion == 3
        && ![saved[@"cameraLevelingEnabled"] isKindOfClass:NSNumber.class]) {
        self.neckSafetyCalibrationConfirmed = NO;
        return configuration;
    }

    configuration.panMinimumTarget = [saved[@"panMinimumTarget"] intValue];
    configuration.panCenterTarget = [saved[@"panCenterTarget"] intValue];
    configuration.panMaximumTarget = [saved[@"panMaximumTarget"] intValue];
    configuration.panTargetsPerDegree = [saved[@"panTargetsPerDegree"] doubleValue];
    configuration.lowerMinimumTarget = [saved[@"lowerMinimumTarget"] intValue];
    configuration.lowerFullPanLowTarget = [saved[@"lowerFullPanLowTarget"] intValue];
    configuration.lowerFullPanHighTarget = [saved[@"lowerFullPanHighTarget"] intValue];
    configuration.lowerMaximumTarget = [saved[@"lowerMaximumTarget"] intValue];
    configuration.upperMinimumTarget = [saved[@"upperMinimumTarget"] intValue];
    configuration.upperMaximumTarget = [saved[@"upperMaximumTarget"] intValue];
    configuration.restrictedPanDegrees = [saved[@"restrictedPanDegrees"] doubleValue];
    if (storedVersion >= 2) {
        configuration.lowerForwardRestrictedTarget =
            [saved[@"lowerForwardRestrictedTarget"] intValue];
        configuration.forwardPanMinimumDegrees =
            [saved[@"forwardPanMinimumDegrees"] doubleValue];
        configuration.forwardPanMaximumDegrees =
            [saved[@"forwardPanMaximumDegrees"] doubleValue];
    } else {
        // V1 had no asymmetric forward envelope. Clip the shipped values to
        // its preserved restricted-pan magnitude.
        configuration.forwardPanMinimumDegrees =
            -fmin(15.0, configuration.restrictedPanDegrees);
        configuration.forwardPanMaximumDegrees =
            fmin(2.1, configuration.restrictedPanDegrees);
    }
    configuration.upperCounterRotationGain = [saved[@"upperCounterRotationGain"] doubleValue];
    if (storedVersion == 3) {
        configuration.cameraLevelingEnabled =
            [saved[@"cameraLevelingEnabled"] boolValue];
    } else {
        // Preserve V3's widened legacy band for migrated settings when it fits
        // the lower hard stops. Upright leveling now uses the fixed Maestro 24
        // target in ROBNeckSafetyPolicy.
        const int32_t shippedFullPanLowTarget = 5300;
        const int32_t shippedFullPanHighTarget = 6822;
        BOOL shippedFullPanBandFits =
            shippedFullPanLowTarget > configuration.lowerMinimumTarget
            && shippedFullPanHighTarget > shippedFullPanLowTarget
            && shippedFullPanHighTarget < configuration.lowerMaximumTarget;
        if (shippedFullPanBandFits) {
            configuration.lowerFullPanLowTarget = shippedFullPanLowTarget;
            configuration.lowerFullPanHighTarget = shippedFullPanHighTarget;
        }

        // Preserve V3's serialized legacy anchor when it fits the hard stops.
        // Known-position pan clearance now uses the fixed Maestro 24 threshold
        // in ROBNeckSafetyPolicy; this value remains for V3 compatibility.
        const int32_t shippedForwardAnchor = 6823;
        configuration.lowerForwardRestrictedTarget =
            shippedForwardAnchor > configuration.lowerFullPanHighTarget
                && shippedForwardAnchor <= configuration.lowerMaximumTarget
            ? shippedForwardAnchor
            : configuration.lowerMaximumTarget;
        configuration.cameraLevelingEnabled = true;
    }
    if (!ROBNeckSafetyConfigIsValid(&configuration)) {
        self.neckSafetyCalibrationConfirmed = NO;
        return ROBNeckSafetyDefaultConfig();
    }
    // V1/V2 never confirmed the widened legacy band or leveling toggle.
    // Preserve compatible calibration fields, but require V3 confirmation.
    self.neckSafetyCalibrationConfirmed = storedVersion == 3
        && [saved[@"calibrationConfirmed"] boolValue];
    return configuration;
}

- (void)persistNeckSafetyConfiguration:(ROBNeckSafetyConfig)configuration
{
    NSDictionary *saved = @{
        @"version": @3,
        @"calibrationConfirmed": @(self.neckSafetyCalibrationConfirmed),
        @"panMinimumTarget": @(configuration.panMinimumTarget),
        @"panCenterTarget": @(configuration.panCenterTarget),
        @"panMaximumTarget": @(configuration.panMaximumTarget),
        @"panTargetsPerDegree": @(configuration.panTargetsPerDegree),
        @"lowerMinimumTarget": @(configuration.lowerMinimumTarget),
        @"lowerFullPanLowTarget": @(configuration.lowerFullPanLowTarget),
        @"lowerFullPanHighTarget": @(configuration.lowerFullPanHighTarget),
        @"lowerForwardRestrictedTarget": @(configuration.lowerForwardRestrictedTarget),
        @"lowerMaximumTarget": @(configuration.lowerMaximumTarget),
        @"upperMinimumTarget": @(configuration.upperMinimumTarget),
        @"upperMaximumTarget": @(configuration.upperMaximumTarget),
        @"restrictedPanDegrees": @(configuration.restrictedPanDegrees),
        @"forwardPanMinimumDegrees": @(configuration.forwardPanMinimumDegrees),
        @"forwardPanMaximumDegrees": @(configuration.forwardPanMaximumDegrees),
        @"cameraLevelingEnabled": @(configuration.cameraLevelingEnabled),
        @"upperCounterRotationGain": @(configuration.upperCounterRotationGain)
    };
    [[NSUserDefaults standardUserDefaults] setObject:saved
                                              forKey:kROBNeckSafetyConfigurationDefaultsKey];
}

- (ROBNeckSafetyConfig)neckSafetyConfiguration
{
    if (!ROBNeckSafetyConfigIsValid(&_activeNeckSafetyConfiguration)) {
        self.activeNeckSafetyConfiguration = [self loadNeckSafetyConfiguration];
    }
    return self.activeNeckSafetyConfiguration;
}

- (BOOL)isNeckPanEnvelopeRestricted
{
    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    double fullPanDegrees = ROBNeckSafetyFullPanDegrees(&configuration);
    double minimumDegrees = NAN;
    double maximumDegrees = NAN;
    @synchronized (self) {
        minimumDegrees = self.currentNeckPanMinimumDegrees;
        maximumDegrees = self.currentNeckPanMaximumDegrees;
    }
    if (!isfinite(fullPanDegrees)
        || !isfinite(minimumDegrees)
        || !isfinite(maximumDegrees)) {
        return YES;
    }
    const double tolerance = 0.000001;
    return minimumDegrees > -fullPanDegrees + tolerance
        || maximumDegrees < fullPanDegrees - tolerance;
}

- (BOOL)isNeckCameraLevelingEnabled
{
    @synchronized (self) {
        return [self neckSafetyConfiguration].cameraLevelingEnabled;
    }
}

- (BOOL)setNeckCameraLevelingEnabled:(BOOL)enabled
{
    @synchronized (self) {
        ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
        if (configuration.cameraLevelingEnabled == enabled) return YES;

        configuration.cameraLevelingEnabled = enabled;
        if (!ROBNeckSafetyConfigIsValid(&configuration)) return NO;

        // The toggle owns a short manual lease and prevents passive torso
        // sliders, Vision, or a gesture from immediately overwriting the
        // explicitly preserved neck pose.
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        self.manualNeckOverrideUntil = now + kROBNeckManualOverrideSeconds;
        self.visionNeckAuthorityUntil = 0;
        self.gestureNeckAuthorityUntil = 0;
        self.torsoNeckAuthorityRequiresOperatorAction = YES;

        self.activeNeckSafetyConfiguration = configuration;
        BOOL activePoseIsKnown = self.neckCommandStateKnown
            && self.commandedNeckPanTarget != ROBNeckSafetyTargetOff
            && self.commandedLowerNeckTiltTarget != ROBNeckSafetyTargetOff
            && self.commandedUpperNeckTiltTarget != ROBNeckSafetyTargetOff;
        if (enabled && activePoseIsKnown) {
            self.neckLevelingReferenceLowerTarget =
                (int)self.commandedLowerNeckTiltTarget;
            self.neckLevelingReferenceIsValid = YES;
        } else {
            self.neckLevelingReferenceIsValid = NO;
        }
        if (self.upperNeckTiltCommandKnown
            && self.commandedUpperNeckTiltTarget != ROBNeckSafetyTargetOff) {
            self.lastDesiredUpperNeckTarget =
                (int)self.commandedUpperNeckTiltTarget;
            self.lastDesiredUpperNeckTargetIsKnown = YES;
            self.lastVisionNeckTiltTarget =
                (int)self.commandedUpperNeckTiltTarget;
        } else {
            self.lastDesiredUpperNeckTargetIsKnown = NO;
        }
        if (self.neckPanCommandKnown
            && self.commandedNeckPanTarget != ROBNeckSafetyTargetOff) {
            self.lastVisionNeckPanTarget = (int)self.commandedNeckPanTarget;
        }
        self.upperNeckCommandCompensated = NO;
        [self persistNeckSafetyConfiguration:configuration];

        if (!activePoseIsKnown) {
            self.neckCommandSafetyStatus = enabled
                ? @"Camera leveling enabled; no active known pose was moved."
                : @"Camera leveling disabled; no active known pose was moved.";
            return YES;
        }

        // Reapply only the three known neck channels through the shared
        // gateway. The already-applied upper target becomes the new desired
        // camera pose, preventing an ON/OFF transition jump without touching
        // any arm output.
        ROBNeckCommandDisposition disposition = [self
            applySafeNeckPanTarget:(int)self.commandedNeckPanTarget
            lowerTiltTarget:(int)self.commandedLowerNeckTiltTarget
            desiredUpperTarget:(int)self.commandedUpperNeckTiltTarget
            includeLower:YES
            allowSupervisedLowerRecovery:NO
            source:@"Torso leveling toggle"];
        self.torsoNeckAuthorityRequiresOperatorAction = YES;
        return disposition != ROBNeckCommandDispositionRejected;
    }
}

- (BOOL)isNeckCommandStateKnown
{
    return self.neckPanCommandKnown
        && self.lowerNeckTiltCommandKnown
        && self.upperNeckTiltCommandKnown;
}

- (BOOL)applyNeckSafetyConfiguration:(ROBNeckSafetyConfig)configuration
{
    @synchronized (self) {
    // Live calibration changes can otherwise jump an already compensated
    // upper target. Require a deliberate all-off state, then re-establish all
    // command-space references under the new configuration.
    if (!ROBNeckSafetyConfigIsValid(&configuration)
        || !self.neckCommandStateKnown
        || self.commandedNeckPanTarget != ROBNeckSafetyTargetOff
        || self.commandedLowerNeckTiltTarget != ROBNeckSafetyTargetOff
        || self.commandedUpperNeckTiltTarget != ROBNeckSafetyTargetOff) {
        return NO;
    }
    self.activeNeckSafetyConfiguration = configuration;
    self.neckSafetyCalibrationConfirmed = YES;
    [self persistNeckSafetyConfiguration:configuration];

    // Re-establish both command-space references conservatively. The next
    // accepted neck request starts without an upper-servo jump, while pan
    // remains in the tightest conservative window until the lower target has
    // settled.
    self.neckLevelingReferenceIsValid = NO;
    self.panEnvelopeLowerTargetIsKnown = NO;
    self.pendingPanEnvelopeLowerTarget = ROBNeckSafetyTargetOff;
    self.pendingPanEnvelopeReadyAt = 0;
    self.panRecenterSettleGate = (ROBNeckSafetySettleGate){0};
    self.commandedNeckPanTargetReadyAt = 0;
    self.commandedLowerNeckTargetReadyAt = 0;
    self.commandedUpperNeckTargetReadyAt = 0;
    self.lastNeckTraceWriteUptime = 0;
    self.personFollowTrackingPrepared = NO;
    self.personTrackingUprightTransitionActive = NO;
    self.personTrackingUprightAdvanceScheduled = NO;
    self.personTrackingUprightGeneration += 1;
    [self cancelPersonTrackingPostureSequence];
    self.supervisedLowerRecoveryUntil = 0;
    ROBNeckSafetyPanBounds conservativeBounds = {0};
    if (!ROBNeckConservativeUnknownPanBounds(
            &configuration,
            &conservativeBounds
        )) {
        return NO;
    }
    self.currentNeckPanMinimumDegrees = conservativeBounds.minimumDegrees;
    self.currentNeckPanMaximumDegrees = conservativeBounds.maximumDegrees;
    self.neckCommandSafetyStatus = [NSString stringWithFormat:
        @"Safety configuration saved; lower clearance is unverified, pan held %.1f°…%+.1f°.",
        conservativeBounds.minimumDegrees,
        conservativeBounds.maximumDegrees];
    return YES;
    }
}

- (void)invalidateNeckCommandStateWithStatus:(NSString *)status
{
    @synchronized (self) {
    self.neckWriteRevision++;
    self.safeNeckStartupGeneration += 1;
    self.safeNeckStartupInProgress = NO;
    self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseInactive;
    self.safeNeckStartupReadyAt = 0;
    self.safeNeckStartupPhaseOne = nil;
    self.safeNeckStartupPhaseTwo = nil;
    self.safeNeckStartupPhaseThree = nil;
    self.lastNeckTraceWriteUptime = 0;
    self.commandedNeckPanTarget = ROBNeckSafetyTargetOff;
    self.commandedLowerNeckTiltTarget = ROBNeckSafetyTargetOff;
    self.commandedUpperNeckTiltTarget = ROBNeckSafetyTargetOff;
    self.neckPanCommandKnown = NO;
    self.lowerNeckTiltCommandKnown = NO;
    self.upperNeckTiltCommandKnown = NO;
    self.commandedNeckPanDegrees = NAN;
    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    ROBNeckSafetyPanBounds conservativeBounds = {0};
    if (!ROBNeckConservativeUnknownPanBounds(
            &configuration,
            &conservativeBounds
        )) {
        conservativeBounds.minimumDegrees = 0.0;
        conservativeBounds.maximumDegrees = 0.0;
    }
    self.currentNeckPanMinimumDegrees = conservativeBounds.minimumDegrees;
    self.currentNeckPanMaximumDegrees = conservativeBounds.maximumDegrees;
    self.neckPanCommandLimited = NO;
    self.upperNeckCommandCompensated = NO;
    self.neckCommandSource = @"Unknown pose";
    self.neckCommandSafetyStatus = status ?: @"Neck command pose is unknown.";
    self.neckLevelingReferenceIsValid = NO;
    self.panEnvelopeLowerTargetIsKnown = NO;
    self.pendingPanEnvelopeLowerTarget = ROBNeckSafetyTargetOff;
    self.pendingPanEnvelopeReadyAt = 0;
    self.panRecenterSettleGate = (ROBNeckSafetySettleGate){0};
    self.commandedNeckPanTargetReadyAt = 0;
    self.commandedLowerNeckTargetReadyAt = 0;
    self.commandedUpperNeckTargetReadyAt = 0;
    self.personFollowTrackingPrepared = NO;
    self.personTrackingUprightTransitionActive = NO;
    self.personTrackingUprightAdvanceScheduled = NO;
    self.personTrackingUprightGeneration += 1;
    [self cancelPersonTrackingPostureSequence];
    self.lastDesiredUpperNeckTargetIsKnown = NO;
    self.supervisedLowerRecoveryUntil = 0;
    self.manualNeckOverrideUntil = 0;
    self.visionNeckAuthorityUntil = 0;
    self.gestureNeckAuthorityUntil = 0;
    self.torsoNeckAuthorityRequiresOperatorAction = YES;
    }
}


// executes after everything in the xib/nib is initiallized
- (void)initialize_connection {
    // we don't have a serial port open yet
    self.amberHostIP = [[NSUserDefaults standardUserDefaults] stringForKey:@"ROBAmberHostIP"] ?: @"10.0.0.26";
    serialFileDescriptor_base = -1;
    serialFileDescriptor_maestro = -1;
    self.maestroConnectionValid = NO;
    self.actualSpeedL = 0;
    self.actualSpeedR = 0;
    self.lastVisionNeckPanTarget = 6000;
    self.lastVisionNeckTiltTarget = ROBNeckSafetyUprightUpperTarget;
    self.activeNeckSafetyConfiguration = [self loadNeckSafetyConfiguration];
    [self invalidateNeckCommandStateWithStatus:@"No neck target has been sent; physical pose is unknown."];
    self.neckCommandSource = @"None";
    readThreadRunning_base = FALSE;
    readThreadRunning_maestro = FALSE;

    
    self.currentIncommingVerbalMessage = @"";
    self.baseSerialReceiveBuffer = [NSMutableData data];
    // Base is the only Arduino role presently installed.
    NSString *lastBasePath = [[NSUserDefaults standardUserDefaults]
        stringForKey:kROBLastVerifiedBaseSerialPortDefaultsKey];
    self.baseSerialStatusText = lastBasePath.length > 0
        ? [NSString stringWithFormat:
            @"Trying last verified Base Arduino channel %@…", lastBasePath]
        : @"Detecting Base firmware…";
    NSString *lastMaestroPath = [[NSUserDefaults standardUserDefaults]
        stringForKey:kROBLastVerifiedMaestroCommandPortDefaultsKey];
    self.maestroSerialStatusText = lastMaestroPath.length > 0
        ? [NSString stringWithFormat:
            @"Trying last verified Maestro channel %@…", lastMaestroPath]
        : @"Discovering Maestro by USB identity…";
    [self refreshSerialList_base:self.baseSerialStatusText];
    [self refreshSerialList_maestro:self.maestroSerialStatusText];
    self.controlModelDataDictionary = [NSMutableDictionary new];
    self.treadControlModelDataDictionary = [NSMutableDictionary new];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self connectToDetectedBase];
    });
    [self refreshTicControllerSelection];
    [self connectMaestro];
    
    self.controllerTimer = [NSTimer timerWithTimeInterval:0.1
                                                  target:self
                                                selector:@selector(renderController)
                                                userInfo:nil
                                                 repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.controllerTimer forMode:NSRunLoopCommonModes];
    
    //give the master controller a few seconds to boot up first
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self sshIntoAmberMasterAndRunTail_L10:self];
        [self sshIntoAmberMasterAndRunTail_R11:self];
    });
}

- (NSArray<NSString *> *)usbSerialPortPaths
{
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t result = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        IOServiceMatching(kIOSerialBSDServiceValue),
        &iterator
    );
    if (result != KERN_SUCCESS) {
        return paths;
    }

    io_object_t service;
    while ((service = IOIteratorNext(iterator))) {
        CFTypeRef value = IORegistryEntryCreateCFProperty(
            service,
            CFSTR(kIOCalloutDeviceKey),
            kCFAllocatorDefault,
            0
        );
        if (value != NULL && CFGetTypeID(value) == CFStringGetTypeID()) {
            NSString *path = CFBridgingRelease(value);
            // Limit probing to USB callout devices. Never touch Bluetooth, network, or dial-in
            // channels, and never send a probe byte that another controller could interpret.
            if ([path hasPrefix:@"/dev/cu.usbmodem"] || [path hasPrefix:@"/dev/cu.usbserial"]) {
                [paths addObject:path];
            }
        } else if (value != NULL) {
            CFRelease(value);
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return [paths sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

static CFTypeRef ROBRegistryProperty(io_object_t service, CFStringRef key)
{
    return IORegistryEntrySearchCFProperty(service,
                                           kIOServicePlane,
                                           key,
                                           kCFAllocatorDefault,
                                           kIORegistryIterateRecursively | kIORegistryIterateParents);
}

static NSDictionary<NSString *, id> *ROBMaestroSerialMatch(io_object_t service)
{
    CFTypeRef pathValue = IORegistryEntryCreateCFProperty(
        service,
        CFSTR(kIOCalloutDeviceKey),
        kCFAllocatorDefault,
        0
    );
    CFTypeRef vendorValue = ROBRegistryProperty(service, CFSTR("idVendor"));
    CFTypeRef productValue = ROBRegistryProperty(service, CFSTR("USB Product Name"));
    if (productValue == NULL) {
        productValue = ROBRegistryProperty(service, CFSTR("Product Name"));
    }
    CFTypeRef interfaceNameValue = ROBRegistryProperty(
        service,
        CFSTR("USB Interface Name")
    );
    CFTypeRef interfaceNumberValue = ROBRegistryProperty(
        service,
        CFSTR("bInterfaceNumber")
    );

    NSString *path = (pathValue != NULL
                      && CFGetTypeID(pathValue) == CFStringGetTypeID())
        ? (__bridge NSString *)pathValue : nil;
    NSNumber *vendor = (vendorValue != NULL
                        && CFGetTypeID(vendorValue) == CFNumberGetTypeID())
        ? (__bridge NSNumber *)vendorValue : nil;
    NSString *product = (productValue != NULL
                         && CFGetTypeID(productValue) == CFStringGetTypeID())
        ? (__bridge NSString *)productValue : @"";
    NSString *interfaceName = (interfaceNameValue != NULL
                               && CFGetTypeID(interfaceNameValue)
                                    == CFStringGetTypeID())
        ? (__bridge NSString *)interfaceNameValue : @"";
    NSNumber *interfaceNumber = (interfaceNumberValue != NULL
                                 && CFGetTypeID(interfaceNumberValue)
                                    == CFNumberGetTypeID())
        ? (__bridge NSNumber *)interfaceNumberValue : nil;

    NSDictionary<NSString *, id> *match = nil;
    BOOL isPololuMaestro = vendor.integerValue == kPololuUSBVendorID
        && [product rangeOfString:@"Maestro"
                         options:NSCaseInsensitiveSearch].location != NSNotFound;
    if (path.length > 0 && isPololuMaestro) {
        BOOL namedCommandPort = [interfaceName
            rangeOfString:@"Command"
                  options:NSCaseInsensitiveSearch].location != NSNotFound;
        BOOL primaryInterface = interfaceNumber != nil
            && interfaceNumber.integerValue == 0;
        NSInteger priority = namedCommandPort ? 0 : (primaryInterface ? 1 : 2);
        match = @{ @"path": path, @"priority": @(priority) };
    }

    if (pathValue != NULL) CFRelease(pathValue);
    if (vendorValue != NULL) CFRelease(vendorValue);
    if (productValue != NULL) CFRelease(productValue);
    if (interfaceNameValue != NULL) CFRelease(interfaceNameValue);
    if (interfaceNumberValue != NULL) CFRelease(interfaceNumberValue);
    return match;
}

- (NSString *)lastVerifiedMaestroCommandPortPath
{
    NSString *savedPath = [[NSUserDefaults standardUserDefaults]
        stringForKey:kROBLastVerifiedMaestroCommandPortDefaultsKey];
    BOOL isUSBCalloutPath = [savedPath hasPrefix:@"/dev/cu.usbmodem"]
        || [savedPath hasPrefix:@"/dev/cu.usbserial"];
    if (!isUSBCalloutPath) return nil;

    // Query only the previously verified BSD channel before enumerating all
    // serial devices. The USB identity is still checked before the path can
    // be opened, so a reassigned tty cannot receive Maestro commands.
    NSString *bsdName = savedPath.lastPathComponent;
    CFMutableDictionaryRef matching = IOBSDNameMatching(
        kIOMainPortDefault,
        0,
        bsdName.fileSystemRepresentation
    );
    if (matching == NULL) return nil;
    io_service_t service = IOServiceGetMatchingService(
        kIOMainPortDefault,
        matching
    );
    if (service == IO_OBJECT_NULL) return nil;
    NSDictionary<NSString *, id> *match = ROBMaestroSerialMatch(service);
    IOObjectRelease(service);
    NSString *verifiedPath = match[@"path"];
    return [verifiedPath isEqualToString:savedPath] ? savedPath : nil;
}

- (NSString *)maestroCommandPortPath
{
    NSString *lastVerifiedPath = [self lastVerifiedMaestroCommandPortPath];
    if (lastVerifiedPath.length > 0) {
        NSLog(@"Trying last verified Maestro channel %@ before full discovery.",
              lastVerifiedPath);
        return lastVerifiedPath;
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *matches = [NSMutableArray array];
    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t result = IOServiceGetMatchingServices(kIOMainPortDefault,
                                                         IOServiceMatching(kIOSerialBSDServiceValue),
                                                         &iterator);
    if (result != KERN_SUCCESS) {
        return nil;
    }

    io_object_t service;
    while ((service = IOIteratorNext(iterator))) {
        NSDictionary<NSString *, id> *match = ROBMaestroSerialMatch(service);
        if (match != nil) [matches addObject:match];
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);

    [matches sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        NSComparisonResult priorityOrder = [left[@"priority"] compare:right[@"priority"]];
        return priorityOrder != NSOrderedSame
            ? priorityOrder
            : [left[@"path"] localizedStandardCompare:right[@"path"]];
    }];
    return matches.firstObject[@"path"];
}

- (void)connectToDetectedBase
{
    @synchronized (self) {
        if (self.baseDetectionInProgress) {
            [self appendToIncomingText_base:@"\nBase firmware detection is already running.\n"];
            return;
        }
        self.baseDetectionInProgress = YES;
    }

    NSMutableArray<NSString *> *paths = [[self usbSerialPortPaths] mutableCopy];
    NSString *lastVerifiedPath = [[NSUserDefaults standardUserDefaults]
        stringForKey:kROBLastVerifiedBaseSerialPortDefaultsKey];
    if ([paths containsObject:lastVerifiedPath]) {
        [paths removeObject:lastVerifiedPath];
        [paths insertObject:lastVerifiedPath atIndex:0];
        [self appendToIncomingText_base:[NSString stringWithFormat:
            @"\nTrying last verified Base Arduino channel %@ before full detection…\n",
            lastVerifiedPath]];
    }
    for (NSString *path in paths) {
        int candidateFileDescriptor = -1;
        [self appendToIncomingText_base:[NSString stringWithFormat:@"\nDetecting Base firmware on %@…\n", path]];
        if ([self probeBaseFirmwareAtPath:path fileDescriptor:&candidateFileDescriptor]) {
            serialFileDescriptor_base = candidateFileDescriptor;
            [[NSUserDefaults standardUserDefaults]
                setObject:path
                   forKey:kROBLastVerifiedBaseSerialPortDefaultsKey];
            [self.baseSerialReceiveBuffer setLength:0];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self refreshSerialList_base:path];
            });
            [self appendToIncomingText_base:[NSString stringWithFormat:@"Base firmware verified on %@\n", path]];
            [self performSelectorInBackground:@selector(incomingTextUpdateThread_base:)
                                   withObject:[NSThread currentThread]];
            @synchronized (self) { self.baseDetectionInProgress = NO; }
            return;
        }
        if (candidateFileDescriptor != -1) {
            close(candidateFileDescriptor);
        }
    }

    NSString *message = paths.count == 0
        ? @"No USB serial devices were found. Connect the Base Arduino and refresh."
        : @"No USB serial device emitted the existing Base startup response. Check its power/IMU startup, then refresh or choose a port manually.";
    [self appendToIncomingText_base:[@"\n" stringByAppendingString:message]];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self refreshSerialList_base:message];
    });
    @synchronized (self) { self.baseDetectionInProgress = NO; }
}

- (BOOL)probeBaseFirmwareAtPath:(NSString *)path fileDescriptor:(int *)matchedFileDescriptor
{
    int candidateFileDescriptor = -1;
    NSString *error = [self openSerialPort:path
                                      baud:kRHAPI_BAUDRATE
                      serialFileDescriptor:&candidateFileDescriptor
                                contextInt:kBaseSerialContext];
    if (error != nil) {
        return NO;
    }

    // Opening an Arduino serial device commonly resets it, but make the reset pulse explicit so
    // the already-flashed sketch reliably reprints its existing role-specific startup line.
    // This changes no firmware and sends no serial command bytes.
    ioctl(candidateFileDescriptor, TIOCSDTR);
    struct timespec resetPulse = { .tv_sec = 0, .tv_nsec = 100 * 1000 * 1000 };
    nanosleep(&resetPulse, NULL);
    ioctl(candidateFileDescriptor, TIOCCDTR);

    NSData *identity = [kROBBaseLegacyStartupIdentity dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *received = [NSMutableData data];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:kROBBaseProbeTimeoutSeconds];
    while (deadline.timeIntervalSinceNow > 0) {
        fd_set readSet;
        FD_ZERO(&readSet);
        FD_SET(candidateFileDescriptor, &readSet);
        NSTimeInterval remaining = MAX(0, deadline.timeIntervalSinceNow);
        struct timeval timeout = {
            .tv_sec = (time_t)remaining,
            .tv_usec = (suseconds_t)((remaining - floor(remaining)) * 1000000.0)
        };
        int ready = select(candidateFileDescriptor + 1, &readSet, NULL, NULL, &timeout);
        if (ready <= 0) {
            break;
        }

        uint8_t bytes[256];
        ssize_t count = read(candidateFileDescriptor, bytes, sizeof(bytes));
        if (count <= 0) {
            break;
        }
        [received appendBytes:bytes length:(NSUInteger)count];
        if ([received rangeOfData:identity options:0 range:NSMakeRange(0, received.length)].location != NSNotFound) {
            *matchedFileDescriptor = candidateFileDescriptor;
            return YES;
        }
        if (received.length > 8192) {
            [received replaceBytesInRange:NSMakeRange(0, received.length - 4096)
                                withBytes:NULL
                                   length:0];
        }
    }
    close(candidateFileDescriptor);
    return NO;
}

- (void) connectMaestro
{
    [self attemptMaestroReconnect];
}

- (void)attemptMaestroReconnect
{
    @synchronized (self) {
        self.maestroReconnectScheduled = NO;
        if (self.maestroConnectionValid || self.maestroReconnectInProgress) return;
        self.maestroReconnectInProgress = YES;
    }

    NSString *path = [self maestroCommandPortPath];
    NSString *error = nil;
    if (path.length > 0) {
        error = [self openSerialPort:path
                                baud:kRHAPI_MAESTRO_BAUDRATE
                serialFileDescriptor:&serialFileDescriptor_maestro
                          contextInt:kMaestroSerialContext];
    }

    BOOL motionSettingsApplied = YES;
    @synchronized (self) {
        self.maestroReconnectInProgress = NO;
        self.maestroConnectionValid = path.length > 0 && error == nil && serialFileDescriptor_maestro >= 0;
        if (self.maestroConnectionValid) {
            self.maestroDevicePath = path;
            self.maestroMissingWasReported = NO;
            [self invalidateNeckCommandStateWithStatus:
                @"Maestro connected; neck pose must be re-established conservatively."];
            // Keep the connection lock until all controller-side ramp limits
            // are written. No target sender can observe a connected Maestro
            // in the gap between opening it and configuring its motion.
            motionSettingsApplied = [self
                sendMaestroServoMotionSettingsEnabled:
                    self.maestroServoSmoothingEnabled
                speedLimit:self.maestroServoSpeedLimit
                accelerationLimit:self.maestroServoAccelerationLimit];
        }
    }

    if (!motionSettingsApplied) {
        [self markMaestroDisconnectedForErrno:EIO];
        return;
    }

    if (self.maestroConnectionValid) {
        [[NSUserDefaults standardUserDefaults]
            setObject:path
               forKey:kROBLastVerifiedMaestroCommandPortDefaultsKey];
        NSLog(@"Maestro connected on %@", path);
        NSString *connectedPath = [path copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL connectionIsStillCurrent = NO;
            @synchronized (self) {
                connectionIsStillCurrent = self.maestroConnectionValid
                    && [self.maestroDevicePath isEqualToString:connectedPath];
            }
            if (!connectionIsStillCurrent) return;
            // Hardware readiness owns hardware startup. Do not make servo
            // activation depend on any window controller receiving the event.
            ROBNeckCommandDisposition startupDisposition = [self startAutomaticNeckStartup];
            [[ROBBubbleRuntime shared] maestroReconnected];
            if (startupDisposition == ROBNeckCommandDispositionRejected) {
                NSLog(@"Maestro connected, but automatic safe neck startup was rejected: %@",
                      self.neckCommandSafetyStatus);
            }
            [[NSNotificationCenter defaultCenter]
                postNotificationName:ROBMaestroDidConnectNotification
                              object:self
                            userInfo:@{
                                @"devicePath": connectedPath,
                                @"startupDisposition": @(startupDisposition),
                            }];
            [self refreshSerialList_maestro:connectedPath];
        });
        return;
    }

    @synchronized (self) {
        if (!self.maestroMissingWasReported) {
            NSLog(@"Maestro is unavailable; servo output is suppressed while Cerebro reconnects.");
            self.maestroMissingWasReported = YES;
        }
    }
    [self refreshSerialList_maestro:@"Maestro not detected; retrying automatically…"];
    [self scheduleMaestroReconnectAfterDelay:kMaestroReconnectDelaySeconds];
}

- (void)scheduleMaestroReconnectAfterDelay:(NSTimeInterval)delay
{
    @synchronized (self) {
        if (self.maestroReconnectScheduled || self.maestroConnectionValid) return;
        self.maestroReconnectScheduled = YES;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [self attemptMaestroReconnect];
    });
}

- (void)markMaestroDisconnectedForErrno:(int)errorNumber
{
    BOOL transitioned = NO;
    @synchronized (self) {
        if (self.maestroConnectionValid || serialFileDescriptor_maestro >= 0) {
            transitioned = YES;
        }
        self.maestroConnectionValid = NO;
        self.maestroDevicePath = nil;
        if (serialFileDescriptor_maestro >= 0) close(serialFileDescriptor_maestro);
        serialFileDescriptor_maestro = -1;
        [self invalidateNeckCommandStateWithStatus:
            @"Maestro disconnected; all neck pose assumptions were cleared."];
    }
    if (transitioned) {
        NSLog(@"Maestro disconnected (%s); servo output paused.", strerror(errorNumber));
    }
    [self refreshSerialList_maestro:@"Maestro disconnected; retrying automatically…"];
    [self scheduleMaestroReconnectAfterDelay:kMaestroReconnectDelaySeconds];
}

- (BOOL)writeMaestroBytes:(const void *)bytes length:(size_t)length
{
    @synchronized (self) {
        if (!self.maestroConnectionValid || serialFileDescriptor_maestro < 0) {
            [self scheduleMaestroReconnectAfterDelay:kMaestroReconnectDelaySeconds];
            return NO;
        }

        // Keep complete compact-protocol packets serialized. In particular,
        // a 24-channel motion profile cannot interleave with a target packet
        // from the renderer or a background control source.
        const uint8_t *cursor = bytes;
        size_t remaining = length;
        while (remaining > 0) {
            ssize_t count = write(serialFileDescriptor_maestro, cursor, remaining);
            if (count > 0) {
                cursor += count;
                remaining -= (size_t)count;
                continue;
            }
            int writeError = count < 0 ? errno : EIO;
            if (writeError == EINTR) continue;
            if (writeError == EBADF || writeError == EIO || writeError == ENXIO || writeError == ENODEV) {
                [self markMaestroDisconnectedForErrno:writeError];
            }
            return NO;
        }
        return YES;
    }
}

- (BOOL)sendMaestroServoMotionSettingsEnabled:(BOOL)enabled
                                    speedLimit:(NSInteger)speedLimit
                             accelerationLimit:(NSInteger)accelerationLimit
{
    if (speedLimit < 1
        || speedLimit > ROBNeckSafetyMaximumMaestroTarget
        || accelerationLimit < 1
        || accelerationLimit > UINT8_MAX) {
        return NO;
    }

    const unsigned short appliedSpeed = enabled
        ? (unsigned short)speedLimit
        : 0;
    const unsigned short appliedAcceleration = enabled
        ? (unsigned short)accelerationLimit
        : 0;
    unsigned char commands[kROBMiniMaestroChannelCount * 8] = {0};
    size_t offset = 0;
    for (unsigned char channel = 0;
         channel < kROBMiniMaestroChannelCount;
         channel++) {
        commands[offset++] = 0x87;
        commands[offset++] = channel;
        commands[offset++] = appliedSpeed & 0x7F;
        commands[offset++] = (appliedSpeed >> 7) & 0x7F;
        commands[offset++] = 0x89;
        commands[offset++] = channel;
        commands[offset++] = appliedAcceleration & 0x7F;
        commands[offset++] = (appliedAcceleration >> 7) & 0x7F;
    }
    return [self writeMaestroBytes:commands length:sizeof(commands)];
}

- (NSTimeInterval)maestroMotionDurationFromTarget:(int)fromTarget
                                         toTarget:(int)toTarget
{
    if (!self.maestroServoSmoothingEnabled) return 0.0;
    double duration = ROBNeckSafetyMaestroMotionDuration(
        fromTarget,
        toTarget,
        (uint16_t)self.maestroServoSpeedLimit,
        (uint8_t)self.maestroServoAccelerationLimit
    );
    return isfinite(duration) && duration >= 0.0 ? duration : 0.0;
}

- (BOOL)applyMaestroServoSmoothingEnabled:(BOOL)enabled
                               speedLimit:(NSInteger)speedLimit
                        accelerationLimit:(NSInteger)accelerationLimit
{
    if (speedLimit < 1
        || speedLimit > ROBNeckSafetyMaximumMaestroTarget
        || accelerationLimit < 1
        || accelerationLimit > UINT8_MAX) {
        return NO;
    }

    @synchronized (self) {
        if (self.maestroConnectionValid
            && ![self sendMaestroServoMotionSettingsEnabled:enabled
                                                 speedLimit:speedLimit
                                          accelerationLimit:accelerationLimit]) {
            return NO;
        }
        self.maestroServoSmoothingEnabled = enabled;
        self.maestroServoSpeedLimit = speedLimit;
        self.maestroServoAccelerationLimit = accelerationLimit;

        // A slower profile selected during an in-flight neck clearance move
        // must extend, never shorten, the fail-closed command-space timers.
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
        NSTimeInterval worstLowerDuration = [self
            maestroMotionDurationFromTarget:configuration.lowerMinimumTarget
            toTarget:configuration.lowerMaximumTarget];
        if (self.pendingPanEnvelopeLowerTarget != ROBNeckSafetyTargetOff) {
            self.pendingPanEnvelopeReadyAt = fmax(
                self.pendingPanEnvelopeReadyAt,
                now + kROBNeckClearanceSettleSeconds + worstLowerDuration
            );
        }
        if (self.commandedNeckPanTargetReadyAt > now) {
            NSTimeInterval worstPanDuration = [self
                maestroMotionDurationFromTarget:configuration.panMinimumTarget
                toTarget:configuration.panMaximumTarget];
            self.commandedNeckPanTargetReadyAt = fmax(
                self.commandedNeckPanTargetReadyAt,
                now + kROBNeckPanRecenterSeconds + worstPanDuration
            );
        }
        if (self.commandedLowerNeckTargetReadyAt > now) {
            self.commandedLowerNeckTargetReadyAt = fmax(
                self.commandedLowerNeckTargetReadyAt,
                now + kROBNeckClearanceSettleSeconds + worstLowerDuration
            );
        }
        if (self.commandedUpperNeckTargetReadyAt > now) {
            NSTimeInterval worstUpperDuration = [self
                maestroMotionDurationFromTarget:configuration.upperMinimumTarget
                toTarget:configuration.upperMaximumTarget];
            self.commandedUpperNeckTargetReadyAt = fmax(
                self.commandedUpperNeckTargetReadyAt,
                now + kROBNeckPanRecenterSeconds + worstUpperDuration
            );
        }
    }

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:enabled
               forKey:kROBMaestroServoSmoothingEnabledDefaultsKey];
    [defaults setInteger:speedLimit
                  forKey:kROBMaestroServoSpeedLimitDefaultsKey];
    [defaults setInteger:accelerationLimit
                  forKey:kROBMaestroServoAccelerationLimitDefaultsKey];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ROBSerialHardwareDidChangeNotification
                          object:self];
    });
    return YES;
}

- (BOOL)animationMaestroReady { return self.maestroConnectionValid; }
- (BOOL)animationLACTReady { return serialFileDescriptor_base >= 0; }
- (BOOL)animationNeckReady { return !self.animationNeckPending && self.neckCommandReadyAtUptime <= NSProcessInfo.processInfo.systemUptime; }

- (NSDictionary<NSString *, NSNumber *> *)animationMaestroSnapshot {
    NSMutableDictionary *values = [NSMutableDictionary dictionaryWithDictionary:self.animationMaestroValues ?: @{}];
    [values removeObjectsForKeys:@[@"maestro.0", @"maestro.1", @"maestro.2"]];
    if (self.neckPanCommandKnown && self.commandedNeckPanTarget != 0) values[@"maestro.0"] = @(self.commandedNeckPanTarget);
    if (self.lowerNeckTiltCommandKnown && self.commandedLowerNeckTiltTarget != 0) values[@"maestro.1"] = @(self.commandedLowerNeckTiltTarget);
    if (self.upperNeckTiltCommandKnown && self.commandedUpperNeckTiltTarget != 0) values[@"maestro.2"] = @(self.commandedUpperNeckTiltTarget);
    return values;
}

- (BOOL)applyAnimationMaestroValues:(NSDictionary<NSString *, NSNumber *> *)values {
    if (![NSThread isMainThread] || ![ROBAnimationPlayback shared].isRunning || !self.maestroConnectionValid) return NO;
    NSSet *allowed = [NSSet setWithArray:@[@"maestro.0",@"maestro.1",@"maestro.2",@"maestro.4",@"maestro.5",@"maestro.10",@"maestro.11",@"maestro.12",@"maestro.13",@"maestro.14",@"maestro.15",@"maestro.16",@"maestro.17"]];
    for (NSString *key in values) {
        double value = values[key].doubleValue;
        if (![allowed containsObject:key] || !isfinite(value) || value < 4000 || value > 8000) return NO;
    }
    if (values[@"maestro.0"] || values[@"maestro.1"] || values[@"maestro.2"]) {
        NSDictionary *start = [self animationMaestroSnapshot];
        NSNumber *pan = values[@"maestro.0"] ?: start[@"maestro.0"];
        NSNumber *lower = values[@"maestro.1"] ?: start[@"maestro.1"];
        NSNumber *upper = values[@"maestro.2"] ?: start[@"maestro.2"];
        if (!pan || !lower || !upper) return NO;
        ROBNeckCommandDisposition result = [self requestOperatorNeckPosePanTarget:pan.integerValue lowerTarget:lower.integerValue upperTarget:upper.integerValue];
        if (result == ROBNeckCommandDispositionRejected) return NO;
        self.animationNeckActive = YES;
        self.animationNeckPending = result != ROBNeckCommandDispositionAppliedCommand
            || self.commandedNeckPanTarget != pan.integerValue
            || self.commandedLowerNeckTiltTarget != lower.integerValue
            || self.upperNeckOperatorDemandTarget.integerValue != upper.integerValue;
    }
    for (NSString *key in values) {
        NSInteger channel = [key componentsSeparatedByString:@"."].lastObject.integerValue;
        if (channel > 2 && ![self sendMaestroTarget:(unsigned short)values[key].integerValue channel:(unsigned char)channel]) return NO;
    }
    NSMutableDictionary *stored = [NSMutableDictionary dictionaryWithDictionary:self.animationMaestroValues ?: @{}];
    [stored addEntriesFromDictionary:values]; self.animationMaestroValues = stored;
    self.animationOutputUntil = NSProcessInfo.processInfo.systemUptime + 0.5;
    [[NSNotificationCenter defaultCenter] postNotificationName:@"ROBAnimationMaestroDemand" object:self userInfo:@{@"values":values}];
    return YES;
}

- (BOOL)applyAnimationLACTPercent:(double)percent {
    if (![NSThread isMainThread] || ![ROBAnimationPlayback shared].isRunning || serialFileDescriptor_base < 0 || !isfinite(percent) || fabs(percent)>100) return NO;
    self.animationLACTActive = YES;
    self.animationOutputUntil = NSProcessInfo.processInfo.systemUptime + 0.5;
    NSString *command = [NSString stringWithFormat:@"~+0001,+0000,+0001,+0000,+0001,+0000,%+05d",(int)lround(percent*32)];
    if (percent != 0) [ROBFixedHeadBodyMotionIdentity invalidate];
    NSData *bytes = [command dataUsingEncoding:NSUTF8StringEncoding];
    ssize_t written = write(serialFileDescriptor_base, bytes.bytes, bytes.length);
    [self recordBasePowerDemand:command bytesWritten:written expected:bytes.length];
    return written == (ssize_t)bytes.length;
}

- (void)endAnimationOutputs {
    self.animationOutputUntil = 0;
    if (self.animationNeckActive) {
        [self cancelNeckGestureAuthority];
        // Discard any not-yet-issued staged target. Keep the accepted command
        // estimates visible; no additional servo movement is sent by Stop.
        NSMutableDictionary *accepted = [NSMutableDictionary dictionary];
        if (self.neckPanCommandKnown) accepted[@"maestro.0"] = @(self.commandedNeckPanTarget);
        if (self.lowerNeckTiltCommandKnown) accepted[@"maestro.1"] = @(self.commandedLowerNeckTiltTarget);
        if (self.upperNeckTiltCommandKnown) accepted[@"maestro.2"] = @(self.commandedUpperNeckTiltTarget);
        [[NSNotificationCenter defaultCenter] postNotificationName:@"ROBAnimationMaestroDemand" object:self userInfo:@{@"values":accepted}];
    }
    self.animationNeckActive = NO; self.animationNeckPending = NO;
    BOOL lactWasActive = self.animationLACTActive;
    self.animationLACTActive = NO;
    if (lactWasActive && serialFileDescriptor_base >= 0) {
        [self writeString:@"~+0001,+0000,+0001,+0000,+0001,+0000,+0000" serialFileDescriptor:serialFileDescriptor_base];
    }
}

- (BOOL)sendMaestroTarget:(unsigned short)target channel:(unsigned char)channel
{
    unsigned char command[] = { 0x84, channel, target & 0x7F, (target >> 7) & 0x7F };
    return [self writeMaestroBytes:command length:sizeof(command)];
}

- (void)traceNeckWriteForSource:(NSString *)source
                 firstChannel:(NSInteger)channel
                      targets:(NSArray<NSNumber *> *)targets
{
    self.neckWriteRevision++;
    // Opt in with the launch argument -ROBNeckCommandTrace YES. Log successful
    // wire writes, not render requests or assumed physical motion.
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"ROBNeckCommandTrace"]) {
        NSLog(@"Neck TX uptime=%.3f dt=%.3f source=%@ channel=%ld targets=%@ speed=%ld acceleration=%ld",
              now, self.lastNeckTraceWriteUptime > 0 ? now - self.lastNeckTraceWriteUptime : 0,
              source, (long)channel, [targets componentsJoinedByString:@","],
              (long)(self.maestroServoSmoothingEnabled ? self.maestroServoSpeedLimit : 0),
              (long)(self.maestroServoSmoothingEnabled ? self.maestroServoAccelerationLimit : 0));
    }
    self.lastNeckTraceWriteUptime = now;
}

- (BOOL)bubbleHardwareReady { return self.maestroConnectionValid; }

- (void)stopBubbleRelaysForWatchdog
{
    // User-confirmed rest: channels 8 and 9 both use 4000, not pulse-disable 0.
    unsigned char commands[] = { 0x87, 9, 0, 0, 0x89, 9, 0, 0, 0x84, 9, 0x20, 0x1F,
                                 0x87, 8, 0, 0, 0x89, 8, 0, 0, 0x84, 8, 0x20, 0x1F };
    [self writeMaestroBytes:commands length:sizeof(commands)];
}

- (BOOL)applyBubbleTarget:(NSInteger)target channel:(NSInteger)channel
{
    if (![NSThread isMainThread] || !self.maestroConnectionValid
        || ![[ROBBubbleRuntime shared] ownsChannel:channel]) return NO;
    BOOL mount = channel == 6 || channel == 7;
    if (!(target >= 4000 && target <= 8000) && !(mount && target == 0)) return NO;
    if (!mount) {
        // Relays must not inherit the motion smoothing used by actual servos.
        unsigned char profile[] = { 0x87, (unsigned char)channel, 0, 0,
                                    0x89, (unsigned char)channel, 0, 0 };
        if (![self writeMaestroBytes:profile length:sizeof(profile)]) return NO;
    }
    // Keep physical channel literals here so this gateway can never route a
    // configuration error into any of the separately protected neck channels.
    switch (channel) {
        case 6: return [self sendMaestroTarget:(unsigned short)target channel:6];
        case 7: return [self sendMaestroTarget:(unsigned short)target channel:7];
        case 8: return [self sendMaestroTarget:(unsigned short)target channel:8];
        case 9: return [self sendMaestroTarget:(unsigned short)target channel:9];
        default: return NO;
    }
}

- (BOOL)sendMaestroLowerTarget:(unsigned short)lowerTarget
                   upperTarget:(unsigned short)upperTarget
{
    // Mini Maestro compact protocol: update contiguous lower/upper neck
    // channels with one command so a coupled move is parsed as one unit.
    unsigned char command[] = {
        0x9F,
        2,
        1,
        lowerTarget & 0x7F,
        (lowerTarget >> 7) & 0x7F,
        upperTarget & 0x7F,
        (upperTarget >> 7) & 0x7F,
    };
    return [self writeMaestroBytes:command length:sizeof(command)];
}

- (void)refreshSettledNeckEnvelopeAtTime:(NSTimeInterval)now
{
    if (self.pendingPanEnvelopeLowerTarget != ROBNeckSafetyTargetOff
        && now >= self.pendingPanEnvelopeReadyAt
        && self.lowerNeckTiltCommandKnown
        && self.commandedLowerNeckTiltTarget == self.pendingPanEnvelopeLowerTarget) {
        ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
        ROBNeckSafetyPanBounds settledBounds = {0};
        if (!ROBNeckSafetyAllowedPanBounds(
                &configuration,
                self.pendingPanEnvelopeLowerTarget,
                &settledBounds
            )) {
            return;
        }
        self.panEnvelopeLowerTarget = self.pendingPanEnvelopeLowerTarget;
        self.panEnvelopeLowerTargetIsKnown = YES;
        self.currentNeckPanMinimumDegrees = settledBounds.minimumDegrees;
        self.currentNeckPanMaximumDegrees = settledBounds.maximumDegrees;
        self.pendingPanEnvelopeLowerTarget = ROBNeckSafetyTargetOff;
        self.pendingPanEnvelopeReadyAt = 0;
    }
}

- (void)scheduleSafeNeckStartupAdvanceForGeneration:(NSUInteger)generation
                                             atTime:(NSTimeInterval)readyAt
{
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval delay = isfinite(readyAt) ? readyAt - now : 0.1;
    delay = fmax(0.05, delay);
    __weak typeof(self) weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
        dispatch_get_main_queue(),
        ^{
            [weakSelf advanceSafeNeckStartupForGeneration:generation];
        }
    );
}

- (ROBNeckCommandDisposition)startAutomaticNeckStartup
{
    if (![ROBServoControlStore automaticStartupEnabled]) {
        self.torsoNeckAuthorityRequiresOperatorAction = YES;
        self.neckCommandSafetyStatus =
            @"Automatic neck startup disabled in Settings; saved startup values retained. No neck targets sent.";
        return ROBNeckCommandDispositionRejected;
    }
    return [self startSafeNeckStartup];
}

- (ROBNeckCommandDisposition)startSafeNeckStartup
{
    if (![NSThread isMainThread]) {
        self.neckCommandSafetyStatus =
            @"Safe neck startup rejected: operator action must arrive on the main thread.";
        return ROBNeckCommandDispositionRejected;
    }
    self.personTrackingUprightTransitionActive = NO;
    self.personTrackingUprightAdvanceScheduled = NO;
    self.personTrackingUprightGeneration += 1;
    [self cancelPersonTrackingPostureSequence];

    // Freeze one validated configuration snapshot for the entire motion. An
    // operator may keep editing drafts in the Servo Control window, but an
    // in-flight safety sequence must never change underneath the mechanism.
    ROBServoControlStore *store = [ROBServoControlStore shared];
    ROBServoSequencePhase *phaseOne = [store startupPhaseAtIndex:0];
    ROBServoSequencePhase *phaseTwo = [store startupPhaseAtIndex:1];
    ROBServoSequencePhase *phaseThree = [store startupPhaseAtIndex:2];
    BOOL phasesAreStructurallySafe = phaseOne != nil
        && phaseTwo != nil
        && phaseThree != nil
        && phaseOne.phaseIndex == 1
        && phaseTwo.phaseIndex == 2
        && phaseThree.phaseIndex == 3
        && phaseOne.panTarget == ROBNeckSafetyTargetOff
        && phaseTwo.panTarget != ROBNeckSafetyTargetOff
        && phaseTwo.lowerTarget == phaseOne.lowerTarget
        && phaseTwo.upperTarget == phaseOne.upperTarget
        && phaseThree.panTarget == phaseTwo.panTarget;

    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    ROBNeckSafetyConfig startupConfiguration = configuration;
    // Startup moves exact calibrated servo targets. Runtime camera leveling is
    // rebased after the final pose settles so it cannot alter any phase.
    startupConfiguration.cameraLevelingEnabled = false;
    ROBNeckSafetyResult phaseOnePose = {0};
    ROBNeckSafetyResult phaseTwoPose = {0};
    ROBNeckSafetyResult phaseThreePose = {0};
    BOOL targetsAreValid = phasesAreStructurallySafe
        && ROBNeckSafetyLowerTargetHasFullPanClearance(
            &startupConfiguration,
            (int)phaseOne.lowerTarget
        )
        && ROBNeckSafetyApply(
            &startupConfiguration,
            (int)phaseOne.panTarget,
            (int)phaseOne.lowerTarget,
            (int)phaseOne.upperTarget,
            &phaseOnePose
        )
        && ROBNeckSafetyApply(
            &startupConfiguration,
            (int)phaseTwo.panTarget,
            (int)phaseTwo.lowerTarget,
            (int)phaseTwo.upperTarget,
            &phaseTwoPose
        )
        && ROBNeckSafetyApply(
            &startupConfiguration,
            (int)phaseThree.panTarget,
            (int)phaseThree.lowerTarget,
            (int)phaseThree.upperTarget,
            &phaseThreePose
        )
        && phaseOnePose.panTarget == phaseOne.panTarget
        && phaseOnePose.lowerTarget == phaseOne.lowerTarget
        && phaseOnePose.upperTarget == phaseOne.upperTarget
        && phaseTwoPose.panTarget == phaseTwo.panTarget
        && phaseTwoPose.lowerTarget == phaseTwo.lowerTarget
        && phaseTwoPose.upperTarget == phaseTwo.upperTarget
        && phaseThreePose.panTarget == phaseThree.panTarget
        && phaseThreePose.lowerTarget == phaseThree.lowerTarget
        && phaseThreePose.upperTarget == phaseThree.upperTarget
        && !phaseOnePose.panClamped
        && !phaseOnePose.lowerClamped
        && !phaseOnePose.upperClamped
        && !phaseTwoPose.panClamped
        && !phaseTwoPose.lowerClamped
        && !phaseTwoPose.upperClamped
        && !phaseThreePose.panClamped
        && !phaseThreePose.lowerClamped
        && !phaseThreePose.upperClamped;
    if (!self.maestroConnectionValid || !targetsAreValid) {
        self.neckCommandSafetyStatus = self.maestroConnectionValid
            ? @"Safe neck startup rejected: calibrated defaults are outside the active safety configuration."
            : @"Safe neck startup waiting for the Maestro connection.";
        return ROBNeckCommandDispositionRejected;
    }

    @synchronized (self) {
        if (self.safeNeckStartupInProgress) {
            return ROBNeckCommandDispositionHeldForSafety;
        }
        self.safeNeckStartupGeneration += 1;
        self.safeNeckStartupInProgress = YES;
        self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseLifting;
        self.safeNeckStartupReadyAt = 0;
        self.safeNeckStartupPhaseOne = phaseOne;
        self.safeNeckStartupPhaseTwo = phaseTwo;
        self.safeNeckStartupPhaseThree = phaseThree;
        self.manualNeckOverrideUntil = DBL_MAX;
        self.visionNeckAuthorityUntil = 0;
        self.gestureNeckAuthorityUntil = 0;
        self.torsoNeckAuthorityRequiresOperatorAction = YES;
    }
    NSUInteger generation = self.safeNeckStartupGeneration;

    // Phase 1 deliberately leaves channel 0 OFF while the coupled lower/upper
    // packet lifts the mechanism into the operator-calibrated clearance pose.
    ROBNeckCommandDisposition disposition = [self
        applySafeNeckPanTarget:(int)phaseOne.panTarget
        lowerTiltTarget:(int)phaseOne.lowerTarget
        desiredUpperTarget:(int)phaseOne.upperTarget
        includeLower:YES
        allowSupervisedLowerRecovery:YES
        source:kROBSafeNeckStartupLiftSource];

    NSTimeInterval readyAt = 0;
    @synchronized (self) {
        if (!self.safeNeckStartupInProgress
            || self.safeNeckStartupGeneration != generation) {
            return ROBNeckCommandDispositionRejected;
        }
        if (disposition != ROBNeckCommandDispositionAppliedCommand) {
            self.safeNeckStartupGeneration += 1;
            self.safeNeckStartupInProgress = NO;
            self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseInactive;
            self.safeNeckStartupReadyAt = 0;
            self.safeNeckStartupPhaseOne = nil;
            self.safeNeckStartupPhaseTwo = nil;
            self.safeNeckStartupPhaseThree = nil;
            self.manualNeckOverrideUntil = 0;
            self.neckCommandSafetyStatus =
                @"Safe neck startup stopped before the clearance pose was established.";
            return disposition;
        }
        readyAt = fmax(
            self.pendingPanEnvelopeReadyAt,
            self.commandedLowerNeckTargetReadyAt
        );
        readyAt = fmax(
            readyAt,
            self.commandedUpperNeckTargetReadyAt
        );
        readyAt = fmax(
            readyAt,
            NSProcessInfo.processInfo.systemUptime + kROBNeckClearanceSettleSeconds
        );
        readyAt += phaseOne.holdSeconds;
        self.safeNeckStartupReadyAt = readyAt;
        self.neckCommandSource = @"Torso safe startup";
        self.neckCommandSafetyStatus = [NSString stringWithFormat:
            @"SAFE STARTUP 1/3: PAN OFF; LOWER %ld • UPPER %ld",
            (long)phaseOne.lowerTarget,
            (long)phaseOne.upperTarget];
    }
    [[NSNotificationCenter defaultCenter]
        postNotificationName:ROBSafeNeckStartupCommandDidChangeNotification
                      object:self];
    [self scheduleSafeNeckStartupAdvanceForGeneration:generation atTime:readyAt];
    return ROBNeckCommandDispositionAppliedCommand;
}

- (void)advanceSafeNeckStartupForGeneration:(NSUInteger)generation
{
    if (![NSThread isMainThread]) return;

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    ROBSafeNeckStartupPhase phase = ROBSafeNeckStartupPhaseInactive;
    NSTimeInterval readyAt = 0;
    ROBServoSequencePhase *phaseOne = nil;
    ROBServoSequencePhase *phaseTwo = nil;
    ROBServoSequencePhase *phaseThree = nil;
    @synchronized (self) {
        if (!self.safeNeckStartupInProgress
            || self.safeNeckStartupGeneration != generation) {
            return;
        }
        phase = self.safeNeckStartupPhase;
        readyAt = self.safeNeckStartupReadyAt;
        phaseOne = self.safeNeckStartupPhaseOne;
        phaseTwo = self.safeNeckStartupPhaseTwo;
        phaseThree = self.safeNeckStartupPhaseThree;
    }
    if (phaseOne == nil || phaseTwo == nil || phaseThree == nil) {
        [self cancelSafeNeckStartup];
        return;
    }
    if (now < readyAt) {
        [self scheduleSafeNeckStartupAdvanceForGeneration:generation atTime:readyAt];
        return;
    }

    if (phase == ROBSafeNeckStartupPhaseLowering) {
        ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
        ROBNeckSafetyPanBounds finalBounds = {0};
        BOOL finalCommandIsExact = self.neckPanCommandKnown
            && self.lowerNeckTiltCommandKnown
            && self.upperNeckTiltCommandKnown
            && self.commandedNeckPanTarget == phaseThree.panTarget
            && self.commandedLowerNeckTiltTarget == phaseThree.lowerTarget
            && self.commandedUpperNeckTiltTarget == phaseThree.upperTarget
            && ROBNeckSafetyAllowedPanBounds(
                &configuration,
                (int)phaseThree.lowerTarget,
                &finalBounds
            );
        @synchronized (self) {
            if (!self.safeNeckStartupInProgress
                || self.safeNeckStartupGeneration != generation) {
                return;
            }
            if (!finalCommandIsExact) {
                self.safeNeckStartupGeneration += 1;
                self.safeNeckStartupInProgress = NO;
                self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseInactive;
                self.safeNeckStartupReadyAt = 0;
                self.safeNeckStartupPhaseOne = nil;
                self.safeNeckStartupPhaseTwo = nil;
                self.safeNeckStartupPhaseThree = nil;
                self.manualNeckOverrideUntil = 0;
                self.torsoNeckAuthorityRequiresOperatorAction = YES;
                self.neckCommandSafetyStatus =
                    @"SAFE STARTUP INTERRUPTED: phase-3 command could not be verified.";
                return;
            }
            self.panEnvelopeLowerTarget = (int)phaseThree.lowerTarget;
            self.panEnvelopeLowerTargetIsKnown = YES;
            self.pendingPanEnvelopeLowerTarget = ROBNeckSafetyTargetOff;
            self.pendingPanEnvelopeReadyAt = 0;
            self.currentNeckPanMinimumDegrees = finalBounds.minimumDegrees;
            self.currentNeckPanMaximumDegrees = finalBounds.maximumDegrees;
            self.neckLevelingReferenceIsValid = NO;
            self.lastDesiredUpperNeckTarget = (int)phaseThree.upperTarget;
            self.lastDesiredUpperNeckTargetIsKnown = YES;
            self.upperNeckCommandCompensated = NO;
            self.safeNeckStartupInProgress = NO;
            self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseInactive;
            self.safeNeckStartupReadyAt = 0;
            self.safeNeckStartupPhaseOne = nil;
            self.safeNeckStartupPhaseTwo = nil;
            self.safeNeckStartupPhaseThree = nil;
            self.manualNeckOverrideUntil = now + kROBNeckManualOverrideSeconds;
            self.torsoNeckAuthorityRequiresOperatorAction = NO;
            self.neckCommandSource = @"Torso safe startup";
            self.neckCommandSafetyStatus = [NSString stringWithFormat:
                @"SAFE STARTUP COMPLETE: P %ld • L %ld • U %ld (COMMANDS SETTLED BY WORST-CASE TIMING)",
                (long)phaseThree.panTarget,
                (long)phaseThree.lowerTarget,
                (long)phaseThree.upperTarget];
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ROBSafeNeckStartupCommandDidChangeNotification
                          object:self];
        return;
    }

    if (phase == ROBSafeNeckStartupPhaseLifting) {
        @synchronized (self) {
            self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseCentering;
        }
        // Establish only the forward pan target while lower remains at the
        // configured full-clearance phase-1 pose. Asking for the final lower target in the
        // same request made the generic recenter latch responsible for phase
        // progression and could leave startup held indefinitely.
        ROBNeckCommandDisposition disposition = [self
            applySafeNeckPanTarget:(int)phaseTwo.panTarget
            lowerTiltTarget:(int)phaseTwo.lowerTarget
            desiredUpperTarget:(int)phaseTwo.upperTarget
            includeLower:YES
            allowSupervisedLowerRecovery:NO
            source:kROBSafeNeckStartupRestSource];

        NSTimeInterval nextReadyAt = 0;
        @synchronized (self) {
            if (!self.safeNeckStartupInProgress
                || self.safeNeckStartupGeneration != generation) {
                return;
            }
            BOOL centeringCommandIsExact =
                disposition != ROBNeckCommandDispositionRejected
                && self.commandedNeckPanTarget
                    == phaseTwo.panTarget
                && self.commandedLowerNeckTiltTarget
                    == phaseTwo.lowerTarget
                && self.commandedUpperNeckTiltTarget
                    == phaseTwo.upperTarget;
            if (!centeringCommandIsExact) {
                self.safeNeckStartupGeneration += 1;
                self.safeNeckStartupInProgress = NO;
                self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseInactive;
                self.safeNeckStartupReadyAt = 0;
                self.safeNeckStartupPhaseOne = nil;
                self.safeNeckStartupPhaseTwo = nil;
                self.safeNeckStartupPhaseThree = nil;
                self.manualNeckOverrideUntil = 0;
                self.torsoNeckAuthorityRequiresOperatorAction = YES;
                self.neckCommandSafetyStatus =
                    @"SAFE STARTUP INTERRUPTED: forward clearance command could not be verified; manual controls are available.";
                return;
            }
            nextReadyAt = fmax(
                self.commandedNeckPanTargetReadyAt,
                self.commandedLowerNeckTargetReadyAt
            );
            nextReadyAt = fmax(
                nextReadyAt,
                self.commandedUpperNeckTargetReadyAt
            );
            nextReadyAt = fmax(nextReadyAt, now + 0.05);
            nextReadyAt += phaseTwo.holdSeconds;
            self.safeNeckStartupReadyAt = nextReadyAt;
            self.neckCommandSource = @"Torso safe startup";
            self.neckCommandSafetyStatus = [NSString stringWithFormat:
                @"SAFE STARTUP 2/3: LOWER HELD AT %ld; CENTERING PAN TO %ld",
                (long)phaseTwo.lowerTarget,
                (long)phaseTwo.panTarget];
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ROBSafeNeckStartupCommandDidChangeNotification
                          object:self];
        [self scheduleSafeNeckStartupAdvanceForGeneration:generation
                                                   atTime:nextReadyAt];
        return;
    }

    if (phase != ROBSafeNeckStartupPhaseCentering) {
        [self cancelSafeNeckStartup];
        return;
    }

    // Pan has now settled at the reviewed phase-2 target. Submit the configured
    // final camera pose through the same gateway as a separate operation.
    ROBNeckCommandDisposition disposition = [self
        applySafeNeckPanTarget:(int)phaseThree.panTarget
        lowerTiltTarget:(int)phaseThree.lowerTarget
        desiredUpperTarget:(int)phaseThree.upperTarget
        includeLower:YES
        allowSupervisedLowerRecovery:NO
        source:kROBSafeNeckStartupRestSource];

    NSTimeInterval nextReadyAt = 0;
    @synchronized (self) {
        if (!self.safeNeckStartupInProgress
            || self.safeNeckStartupGeneration != generation) {
            return;
        }
        BOOL loweringCommandIsExact =
            disposition == ROBNeckCommandDispositionAppliedCommand
            && self.commandedNeckPanTarget
                == phaseThree.panTarget
            && self.commandedLowerNeckTiltTarget
                == phaseThree.lowerTarget
            && self.commandedUpperNeckTiltTarget
                == phaseThree.upperTarget;
        if (!loweringCommandIsExact) {
            self.safeNeckStartupGeneration += 1;
            self.safeNeckStartupInProgress = NO;
            self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseInactive;
            self.safeNeckStartupReadyAt = 0;
            self.safeNeckStartupPhaseOne = nil;
            self.safeNeckStartupPhaseTwo = nil;
            self.safeNeckStartupPhaseThree = nil;
            self.manualNeckOverrideUntil = 0;
            self.torsoNeckAuthorityRequiresOperatorAction = YES;
            self.neckCommandSafetyStatus =
                @"SAFE STARTUP INTERRUPTED: phase-3 command was held or rejected; manual controls are available.";
            return;
        }

        nextReadyAt = fmax(
            self.commandedNeckPanTargetReadyAt,
            self.commandedLowerNeckTargetReadyAt
        );
        nextReadyAt = fmax(nextReadyAt, self.commandedUpperNeckTargetReadyAt);
        nextReadyAt = fmax(nextReadyAt, now + kROBNeckClearanceSettleSeconds);
        nextReadyAt += phaseThree.holdSeconds;
        self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseLowering;
        self.neckCommandSafetyStatus = [NSString stringWithFormat:
            @"SAFE STARTUP 3/3: LEAN FORWARD • P %ld • L %ld • U %ld",
            (long)phaseThree.panTarget,
            (long)phaseThree.lowerTarget,
            (long)phaseThree.upperTarget];
        self.safeNeckStartupReadyAt = nextReadyAt;
        self.neckCommandSource = @"Torso safe startup";
    }
    [[NSNotificationCenter defaultCenter]
        postNotificationName:ROBSafeNeckStartupCommandDidChangeNotification
                      object:self];
    [self scheduleSafeNeckStartupAdvanceForGeneration:generation atTime:nextReadyAt];
}

- (void)cancelSafeNeckStartup
{
    @synchronized (self) {
        if (!self.safeNeckStartupInProgress) return;
        self.safeNeckStartupGeneration += 1;
        self.safeNeckStartupInProgress = NO;
        self.safeNeckStartupPhase = ROBSafeNeckStartupPhaseInactive;
        self.safeNeckStartupReadyAt = 0;
        self.safeNeckStartupPhaseOne = nil;
        self.safeNeckStartupPhaseTwo = nil;
        self.safeNeckStartupPhaseThree = nil;
        self.manualNeckOverrideUntil = 0;
        self.torsoNeckAuthorityRequiresOperatorAction = YES;
        self.neckCommandSource = @"Torso manual";
        self.neckCommandSafetyStatus =
            @"Safe startup cancelled by operator; current commanded targets were retained.";
    }
}

- (NSNumber *)upperNeckOperatorDemandTarget
{
    @synchronized (self) {
        if (!self.upperNeckTiltCommandKnown
            || self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff
            || !self.lastDesiredUpperNeckTargetIsKnown) {
            return nil;
        }
        return @(self.lastDesiredUpperNeckTarget);
    }
}

- (NSTimeInterval)neckCommandReadyAtUptime
{
    @synchronized (self) {
        NSTimeInterval readyAt = fmax(
            self.commandedNeckPanTargetReadyAt,
            self.commandedLowerNeckTargetReadyAt
        );
        readyAt = fmax(readyAt, self.commandedUpperNeckTargetReadyAt);
        readyAt = fmax(readyAt, self.pendingPanEnvelopeReadyAt);
        if (self.panRecenterSettleGate.active) {
            readyAt = fmax(readyAt, self.panRecenterSettleGate.readyAt);
        }
        return readyAt;
    }
}

- (NSDictionary *)reviewedCameraPanState
{
    @synchronized (self) {
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        [self refreshSettledNeckEnvelopeAtTime:now];
        NSString *reason = nil;
        ROBNeckSafetyConfig config = self.neckSafetyConfiguration;
        int32_t minTarget = 0, maxTarget = 0;
        if (!self.maestroConnectionValid) reason = @"The camera head's Maestro controller is disconnected.";
        else if (self.safeNeckStartupInProgress || self.personTrackingUprightTransitionActive ||
                 self.personTrackingPostureSequenceActive || self.animationNeckActive ||
                 now < self.manualNeckOverrideUntil || now < self.gestureNeckAuthorityUntil ||
                 now < self.visionNeckAuthorityUntil) reason = @"Another neck command owns the camera head.";
        else if (!self.neckCommandStateKnown || self.commandedNeckPanTarget <= 0 ||
                 self.commandedLowerNeckTiltTarget <= 0 || self.commandedUpperNeckTiltTarget <= 0)
            reason = @"The camera head needs an established active pan and tilt pose.";
        else if (!self.panEnvelopeLowerTargetIsKnown || self.panEnvelopeLowerTarget != self.commandedLowerNeckTiltTarget ||
                 !ROBNeckSafetyPanDegreesToTarget(&config, self.currentNeckPanMinimumDegrees, &minTarget) ||
                 !ROBNeckSafetyPanDegreesToTarget(&config, self.currentNeckPanMaximumDegrees, &maxTarget) ||
                 self.commandedNeckPanTarget < minTarget || self.commandedNeckPanTarget > maxTarget)
            reason = @"The current lower-neck pose has no established pan envelope.";
        BOOL settling = !reason && now < self.neckCommandReadyAtUptime;
        if (settling) reason = @"The previous neck command is still settling.";
        return @{@"status": reason ? @"blocked" : @"ready", @"detail": reason ?: @"Camera head ready.",
                 @"settling": @(settling), @"revision": @(self.neckWriteRevision), @"pan": @(self.commandedNeckPanTarget),
                 @"lower": @(self.commandedLowerNeckTiltTarget), @"upper": @(self.commandedUpperNeckTiltTarget),
                 @"min_pan": @(minTarget), @"max_pan": @(maxTarget), @"targets_per_degree": @(config.panTargetsPerDegree),
                 @"default_tilt_reference": @"level and upright (operator assumption)",
                 @"calibration_confirmed": @(self.neckSafetyCalibrationConfirmed),
                 @"framing_limits": @[@(config.panCenterTarget), @(config.lowerMinimumTarget), @(config.lowerMaximumTarget),
                                      @(config.upperMinimumTarget), @(config.upperMaximumTarget)],
                 @"measured_motion": @NO};
    }
}

- (BOOL)requestReviewedCameraPanTarget:(NSInteger)target expectedState:(NSDictionary *)expected
{
    @synchronized (self) {
        NSDictionary *state = self.reviewedCameraPanState;
        if (!NSThread.isMainThread || ![state[@"status"] isEqual:@"ready"] || ![state isEqual:expected] ||
            target < [state[@"min_pan"] integerValue] || target > [state[@"max_pan"] integerValue]) return NO;
        return [self applySafeNeckPanTarget:(int)target lowerTiltTarget:(int)self.commandedLowerNeckTiltTarget
                         desiredUpperTarget:(int)self.commandedUpperNeckTiltTarget includeLower:NO
              allowSupervisedLowerRecovery:NO source:@"Copilot camera head"] == ROBNeckCommandDispositionAppliedCommand;
    }
}

- (BOOL)personTrackingMayUpdateNeck
{
    @synchronized (self) {
        if ([ROBArmRoutineCoordinator shared].ownsPhysicalMotion || self.animationNeckActive) { return NO; }
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        return self.maestroConnectionValid
            && self.neckCommandStateKnown
            && self.commandedNeckPanTarget != ROBNeckSafetyTargetOff
            && self.commandedLowerNeckTiltTarget != ROBNeckSafetyTargetOff
            && self.commandedUpperNeckTiltTarget != ROBNeckSafetyTargetOff
            && !self.safeNeckStartupInProgress
            && !self.personTrackingUprightTransitionActive
            && !self.personTrackingPostureSequenceActive
            && !self.torsoNeckAuthorityRequiresOperatorAction
            && !([self.neckCommandSource isEqualToString:kROBFollowTrackingClearanceSource]
                 && !self.personFollowTrackingPrepared)
            && now >= self.manualNeckOverrideUntil
            && now >= self.gestureNeckAuthorityUntil
            && now >= self.visionNeckAuthorityUntil;
    }
}

- (NSTimeInterval)personTrackingCorrectionReadyAtUptime
{
    @synchronized (self) {
        // Pan/upper deadlines include a full collision staging margin. Normal
        // centering needs the configured ramp plus one fresh-observation beat,
        // while lower motion and envelope changes retain their full safety wait.
        NSTimeInterval rampEnd = fmax(0, fmax(
            self.commandedNeckPanTargetReadyAt - kROBNeckPanRecenterSeconds,
            self.commandedUpperNeckTargetReadyAt - kROBNeckPanRecenterSeconds));
        NSTimeInterval readyAt = fmax(
            rampEnd + kROBPersonTrackingObservationSettleSeconds,
            fmax(self.commandedLowerNeckTargetReadyAt, self.pendingPanEnvelopeReadyAt));
        if (self.panRecenterSettleGate.active) {
            readyAt = fmax(readyAt, self.panRecenterSettleGate.readyAt);
        }
        return readyAt;
    }
}

- (ROBNeckCommandDisposition)requestPersonTrackingPanTarget:(NSInteger)panTarget
                                       desiredUpperTarget:(NSInteger)upperTarget
{
    if (!NSThread.isMainThread
        || panTarget <= ROBNeckSafetyTargetOff
        || panTarget > ROBNeckSafetyMaximumMaestroTarget
        || upperTarget <= ROBNeckSafetyTargetOff
        || upperTarget > ROBNeckSafetyMaximumMaestroTarget) {
        return ROBNeckCommandDispositionRejected;
    }
    @synchronized (self) {
        if (!self.personTrackingMayUpdateNeck
            || NSProcessInfo.processInfo.systemUptime
                < self.personTrackingCorrectionReadyAtUptime) {
            return ROBNeckCommandDispositionHeldForSafety;
        }
        return [self applySafeNeckPanTarget:(int)panTarget
                           lowerTiltTarget:(int)self.commandedLowerNeckTiltTarget
                         desiredUpperTarget:(int)upperTarget
                               includeLower:NO
              allowSupervisedLowerRecovery:NO
                                    source:kROBPersonTrackingCenteringSource];
    }
}

- (ROBNeckCommandDisposition)requestOperatorNeckPosePanTarget:(NSInteger)panTarget
                                                  lowerTarget:(NSInteger)lowerTarget
                                                  upperTarget:(NSInteger)upperTarget
{
    if (![NSThread isMainThread]) {
        self.neckCommandSafetyStatus =
            @"Servo Control command rejected: operator action must arrive on the main thread.";
        return ROBNeckCommandDispositionRejected;
    }
    if (panTarget < ROBNeckSafetyTargetOff
        || panTarget > ROBNeckSafetyMaximumMaestroTarget
        || lowerTarget <= ROBNeckSafetyTargetOff
        || lowerTarget > ROBNeckSafetyMaximumMaestroTarget
        || upperTarget <= ROBNeckSafetyTargetOff
        || upperTarget > ROBNeckSafetyMaximumMaestroTarget) {
        self.neckCommandSafetyStatus =
            @"Servo Control command rejected: one or more targets are outside the Maestro range.";
        return ROBNeckCommandDispositionRejected;
    }
    if (!self.maestroConnectionValid) {
        self.neckCommandSafetyStatus =
            @"Servo Control command waiting for the Maestro connection.";
        return ROBNeckCommandDispositionRejected;
    }
    if (self.safeNeckStartupInProgress) {
        [self cancelSafeNeckStartup];
    }

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    @synchronized (self) {
        self.personTrackingUprightTransitionActive = NO;
        self.personTrackingUprightAdvanceScheduled = NO;
        self.personTrackingUprightGeneration += 1;
        [self cancelPersonTrackingPostureSequence];
        self.manualNeckOverrideUntil = now + kROBNeckManualOverrideSeconds;
        self.visionNeckAuthorityUntil = 0;
        self.gestureNeckAuthorityUntil = 0;
        self.torsoNeckAuthorityRequiresOperatorAction = NO;
    }
    ROBNeckCommandDisposition disposition = [self
        applySafeNeckPanTarget:(int)panTarget
        lowerTiltTarget:(int)lowerTarget
        desiredUpperTarget:(int)upperTarget
        includeLower:YES
        allowSupervisedLowerRecovery:YES
        source:kROBServoControlSource];
    if (disposition != ROBNeckCommandDispositionRejected) {
        // The passive Torso render loop normally reasserts its sliders at
        // 10 Hz. Keep that loop out of this staged move until the accepted
        // pan/lower/upper deadlines expire, then let it resume with the exact
        // demand mirrored by the notification below.
        NSTimeInterval readyAt = self.neckCommandReadyAtUptime;
        @synchronized (self) {
            self.manualNeckOverrideUntil = fmax(
                self.manualNeckOverrideUntil,
                readyAt + kROBServoControlSettleLeaseSeconds
            );
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ROBServoControlNeckDemandDidChangeNotification
                          object:self
                        userInfo:@{
                            ROBServoControlPanTargetUserInfoKey: @(panTarget),
                            ROBServoControlLowerTargetUserInfoKey: @(lowerTarget),
                            ROBServoControlUpperTargetUserInfoKey: @(upperTarget),
                        }];
    }
    return disposition;
}

- (void)refreshPersonTrackingUprightTransitionAtTime:(NSTimeInterval)now
{
    if (!self.personTrackingUprightTransitionActive) return;
    [self refreshSettledNeckEnvelopeAtTime:now];
    BOOL exactTargetsAccepted = self.neckPanCommandKnown
        && self.commandedNeckPanTarget == self.personTrackingUprightPanTarget
        && self.lowerNeckTiltCommandKnown
        && self.commandedLowerNeckTiltTarget
            == self.personTrackingUprightLowerTarget
        && self.upperNeckTiltCommandKnown
        && self.commandedUpperNeckTiltTarget
            == self.personTrackingUprightUpperTarget;
    BOOL envelopeSettled = self.panEnvelopeLowerTargetIsKnown
        && self.panEnvelopeLowerTarget == self.personTrackingUprightLowerTarget
        && self.pendingPanEnvelopeLowerTarget == ROBNeckSafetyTargetOff;
    if (exactTargetsAccepted
        && envelopeSettled
        && now >= self.neckCommandReadyAtUptime) {
        self.personTrackingUprightTransitionActive = NO;
    }
}

- (void)schedulePersonTrackingUprightTransitionAdvance
{
    if (!self.personTrackingUprightTransitionActive
        || self.personTrackingUprightAdvanceScheduled) {
        return;
    }
    self.personTrackingUprightAdvanceScheduled = YES;
    NSUInteger generation = self.personTrackingUprightGeneration;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval readyAt = self.neckCommandReadyAtUptime;
    NSTimeInterval delay = isfinite(readyAt) ? readyAt - now : 0.1;
    delay = fmax(0.05, delay);
    __weak typeof(self) weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
        dispatch_get_main_queue(),
        ^{
            typeof(self) strongSelf = weakSelf;
            if (strongSelf == nil) return;
            if (strongSelf.personTrackingUprightGeneration != generation) {
                return;
            }
            strongSelf.personTrackingUprightAdvanceScheduled = NO;
            if (!strongSelf.personTrackingUprightTransitionActive
                || ![strongSelf.neckCommandSource
                    isEqualToString:kROBPersonTrackingUprightSource]) {
                return;
            }
            [strongSelf
                requestPersonTrackingUprightPanTarget:
                    strongSelf.personTrackingUprightPanTarget
                lowerTarget:strongSelf.personTrackingUprightLowerTarget
                upperTarget:strongSelf.personTrackingUprightUpperTarget];
        }
    );
}

- (ROBNeckCommandDisposition)requestPersonTrackingUprightPanTarget:(NSInteger)panTarget
                                                        lowerTarget:(NSInteger)lowerTarget
                                                        upperTarget:(NSInteger)upperTarget
{
    if (![NSThread isMainThread]) {
        self.neckCommandSafetyStatus =
            @"Person tracking upright transition requires the main thread.";
        return ROBNeckCommandDispositionRejected;
    }
    if (panTarget <= ROBNeckSafetyTargetOff
        || panTarget > ROBNeckSafetyMaximumMaestroTarget
        || lowerTarget <= ROBNeckSafetyTargetOff
        || lowerTarget > ROBNeckSafetyMaximumMaestroTarget
        || upperTarget <= ROBNeckSafetyTargetOff
        || upperTarget > ROBNeckSafetyMaximumMaestroTarget) {
        self.neckCommandSafetyStatus =
            @"Person tracking upright endpoint is outside the Maestro range.";
        return ROBNeckCommandDispositionRejected;
    }

    ROBServoControlStore *servoControlStore = [ROBServoControlStore shared];
    ROBServoCameraPosition *uprightRight = [servoControlStore
        cameraPositionNamed:@"fully_upright_right"];
    ROBServoCameraPosition *uprightLeft = [servoControlStore
        cameraPositionNamed:@"fully_upright_left"];
    BOOL savedLimitsAreReviewed = uprightRight != nil
        && uprightLeft != nil
        && uprightRight.panTarget < uprightLeft.panTarget
        && uprightRight.lowerTarget == ROBNeckSafetyUprightLowerTarget
        && uprightRight.upperTarget == ROBNeckSafetyUprightUpperTarget
        && uprightLeft.lowerTarget == ROBNeckSafetyUprightLowerTarget
        && uprightLeft.upperTarget == ROBNeckSafetyUprightUpperTarget;
    BOOL panIsWithinSavedLimits = savedLimitsAreReviewed
        && panTarget >= uprightRight.panTarget
        && panTarget <= uprightLeft.panTarget;
    BOOL isReviewedUprightPose =
        lowerTarget == ROBNeckSafetyUprightLowerTarget
        && upperTarget == ROBNeckSafetyUprightUpperTarget;
    if (!panIsWithinSavedLimits || !isReviewedUprightPose) {
        self.personTrackingUprightTransitionActive = NO;
        self.personTrackingUprightAdvanceScheduled = NO;
        self.personTrackingUprightGeneration += 1;
        self.neckCommandSafetyStatus =
            @"Person tracking upright entry must use the reviewed pose within the saved left/right pan limits.";
        return ROBNeckCommandDispositionRejected;
    }

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    BOOL wasContinuingTransition = self.personTrackingUprightTransitionActive
        && [self.neckCommandSource
            isEqualToString:kROBPersonTrackingUprightSource];
    [self refreshPersonTrackingUprightTransitionAtTime:now];
    if (wasContinuingTransition
        && !self.personTrackingUprightTransitionActive) {
        return ROBNeckCommandDispositionAppliedCommand;
    }
    if (self.personTrackingUprightTransitionActive
        && ![self.neckCommandSource
            isEqualToString:kROBPersonTrackingUprightSource]) {
        self.personTrackingUprightTransitionActive = NO;
        self.personTrackingUprightAdvanceScheduled = NO;
        self.personTrackingUprightGeneration += 1;
    }
    BOOL continuingTransition = self.personTrackingUprightTransitionActive;
    if (continuingTransition
        && (self.personTrackingUprightPanTarget != panTarget
            || self.personTrackingUprightLowerTarget != lowerTarget
            || self.personTrackingUprightUpperTarget != upperTarget)) {
        self.neckCommandSafetyStatus =
            @"Person tracking is finishing the current upright endpoint before changing sides.";
        return ROBNeckCommandDispositionHeldForSafety;
    }
    if (!continuingTransition) {
        if (!self.maestroConnectionValid
            || !self.neckCommandStateKnown
            || self.commandedNeckPanTarget == ROBNeckSafetyTargetOff
            || self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff
            || self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff) {
            self.neckCommandSafetyStatus =
                @"Person tracking upright endpoint requires a known active neck.";
            return ROBNeckCommandDispositionRejected;
        }
        if (self.safeNeckStartupInProgress
            || self.personTrackingPostureSequenceActive
            || now < self.manualNeckOverrideUntil
            || now < self.gestureNeckAuthorityUntil
            || now < self.visionNeckAuthorityUntil
            || self.torsoNeckAuthorityRequiresOperatorAction) {
            self.neckCommandSafetyStatus =
                @"Person tracking upright endpoint is waiting for current neck authority to end.";
            return ROBNeckCommandDispositionHeldForSafety;
        }
        ROBNeckSafetyConfig exactConfiguration = [self neckSafetyConfiguration];
        exactConfiguration.cameraLevelingEnabled = false;
        ROBNeckSafetyResult exactPose = {0};
        BOOL endpointIsValid = ROBNeckSafetyLowerTargetHasFullPanClearance(
                &exactConfiguration,
                (int)lowerTarget
            )
            && ROBNeckSafetyApply(
                &exactConfiguration,
                (int)panTarget,
                (int)lowerTarget,
                (int)upperTarget,
                &exactPose
            )
            && exactPose.panTarget == panTarget
            && exactPose.lowerTarget == lowerTarget
            && exactPose.upperTarget == upperTarget;
        if (!endpointIsValid) {
            self.neckCommandSafetyStatus =
                @"Person tracking upright endpoint failed full-clearance validation.";
            return ROBNeckCommandDispositionRejected;
        }
        self.personTrackingUprightTransitionActive = YES;
        self.personTrackingUprightAdvanceScheduled = NO;
        self.personTrackingUprightGeneration += 1;
        self.personTrackingUprightPanTarget = (int)panTarget;
        self.personTrackingUprightLowerTarget = (int)lowerTarget;
        self.personTrackingUprightUpperTarget = (int)upperTarget;
    }

    ROBNeckCommandDisposition disposition = [self
        applySafeNeckPanTarget:(int)panTarget
        lowerTiltTarget:(int)lowerTarget
        desiredUpperTarget:(int)upperTarget
        includeLower:YES
        allowSupervisedLowerRecovery:NO
        source:kROBPersonTrackingUprightSource];
    if (disposition == ROBNeckCommandDispositionRejected) {
        self.personTrackingUprightTransitionActive = NO;
        self.personTrackingUprightAdvanceScheduled = NO;
        self.personTrackingUprightGeneration += 1;
        return disposition;
    }
    [self publishAcceptedPersonTrackingNeckDemand];
    [self refreshPersonTrackingUprightTransitionAtTime:now];
    [self schedulePersonTrackingUprightTransitionAdvance];
    return disposition;
}

- (ROBNeckCommandDisposition)requestPersonTrackingLeanForwardRest
{
    if (![NSThread isMainThread]) {
        self.neckCommandSafetyStatus =
            @"Person tracking rest requires the main thread.";
        return ROBNeckCommandDispositionRejected;
    }
    if (!ROBPersonTrackingAutomaticPostureChangesEnabledFromDefaults(
            NSUserDefaults.standardUserDefaults)) {
        self.neckCommandSafetyStatus =
            @"Upright lookaround keeps the lower neck steady; automatic lean gestures are disabled.";
        return ROBNeckCommandDispositionRejected;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.safeNeckStartupInProgress
        || self.personTrackingUprightTransitionActive
        || now < self.manualNeckOverrideUntil
        || now < self.gestureNeckAuthorityUntil
        || now < self.visionNeckAuthorityUntil
        || self.torsoNeckAuthorityRequiresOperatorAction) {
        self.neckCommandSafetyStatus =
            @"Person tracking idle rest is waiting for current neck authority to end.";
        return ROBNeckCommandDispositionHeldForSafety;
    }
    if (!self.maestroConnectionValid
        || !self.neckCommandStateKnown
        || self.commandedNeckPanTarget == ROBNeckSafetyTargetOff
        || self.commandedLowerNeckTiltTarget
            != ROBNeckSafetyUprightLowerTarget
        || self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff) {
        self.neckCommandSafetyStatus =
            @"Person tracking idle rest requires a known active upright neck.";
        return ROBNeckCommandDispositionRejected;
    }
    ROBServoControlStore *servoControlStore = [ROBServoControlStore shared];
    ROBServoSequencePhase *finalPhase =
        [servoControlStore startupPhaseAtIndex:2];
    ROBServoCameraPosition *leanForward = [servoControlStore
        cameraPositionNamed:@"lean_forward"];
    BOOL hasLeanForwardFinalPhase = finalPhase != nil
        && leanForward != nil
        && finalPhase.cameraPositionName.length > 0
        && [finalPhase.cameraPositionName
            caseInsensitiveCompare:@"lean_forward"] == NSOrderedSame
        && finalPhase.lowerTarget == leanForward.lowerTarget
        && finalPhase.upperTarget == leanForward.upperTarget;
    if (!hasLeanForwardFinalPhase) {
        self.neckCommandSafetyStatus =
            @"Person tracking idle rest requires startup phase 3 to match lean_forward.";
        return ROBNeckCommandDispositionRejected;
    }
    return [self startSafeNeckStartup];
}

- (void)cancelPersonTrackingMovements
{
    self.personTrackingUprightTransitionActive = NO;
    self.personTrackingUprightAdvanceScheduled = NO;
    self.personTrackingUprightGeneration += 1;
    [self cancelPersonTrackingPostureSequence];
}

- (void)cancelPersonTrackingPostureSequence
{
    self.personTrackingPostureSequenceActive = NO;
    self.personTrackingPostureAdvanceScheduled = NO;
    self.personTrackingPostureNames = nil;
    self.personTrackingPosturePositions = nil;
    self.personTrackingPostureIndex = 0;
    self.personTrackingPostureDeadline = 0;
    self.personTrackingPostureGeneration += 1;
}

- (void)publishAcceptedPersonTrackingNeckDemand
{
    if (!self.neckPanCommandKnown
        || !self.lowerNeckTiltCommandKnown
        || !self.upperNeckTiltCommandKnown
        || self.commandedNeckPanTarget == ROBNeckSafetyTargetOff
        || self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff
        || self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff) {
        return;
    }
    // Safety staging may accept only pan while holding the coupled lower and
    // upper joints. Publish the complete state actually accepted by the
    // gateway, never a future posture phase. Otherwise a timeout/cancellation
    // leaves the Torso sliders with a hybrid pose that ordinary tracking can
    // later send to the hardware.
    [[NSNotificationCenter defaultCenter]
        postNotificationName:ROBServoControlNeckDemandDidChangeNotification
                      object:self
                    userInfo:@{
                        ROBServoControlPanTargetUserInfoKey:
                            @(self.commandedNeckPanTarget),
                        ROBServoControlLowerTargetUserInfoKey:
                            @(self.commandedLowerNeckTiltTarget),
                        ROBServoControlUpperTargetUserInfoKey:
                            @(self.commandedUpperNeckTiltTarget),
                    }];
}

- (void)schedulePersonTrackingPostureAdvance
{
    if (!self.personTrackingPostureSequenceActive
        || self.personTrackingPostureAdvanceScheduled) {
        return;
    }
    self.personTrackingPostureAdvanceScheduled = YES;
    NSUInteger generation = self.personTrackingPostureGeneration;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval delay = fmax(0.05, self.neckCommandReadyAtUptime - now + 0.05);
    __weak typeof(self) weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
        dispatch_get_main_queue(),
        ^{
            typeof(self) strongSelf = weakSelf;
            if (strongSelf == nil
                || strongSelf.personTrackingPostureGeneration != generation) {
                return;
            }
            strongSelf.personTrackingPostureAdvanceScheduled = NO;
            [strongSelf advancePersonTrackingPostureSequence];
        }
    );
}

- (ROBNeckCommandDisposition)advancePersonTrackingPostureSequence
{
    if (!ROBPersonTrackingAutomaticPostureChangesEnabledFromDefaults(
            NSUserDefaults.standardUserDefaults)) {
        // A setting change also cancels queued steps, including the second
        // lean leg of a sequence that was already in progress.
        [self cancelPersonTrackingPostureSequence];
        self.neckCommandSafetyStatus =
            @"Automatic lean sequence cancelled for upright lookaround.";
        return ROBNeckCommandDispositionRejected;
    }
    if (!self.personTrackingPostureSequenceActive) {
        return ROBNeckCommandDispositionRejected;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now > self.personTrackingPostureDeadline) {
        [self cancelPersonTrackingPostureSequence];
        self.neckCommandSafetyStatus =
            @"Person tracking posture sequence timed out before all safe poses settled.";
        return ROBNeckCommandDispositionRejected;
    }

    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    while (self.personTrackingPostureIndex
            < self.personTrackingPosturePositions.count) {
        ROBServoCameraPosition *position = self.personTrackingPosturePositions[
            self.personTrackingPostureIndex];
        BOOL exactAndSettled = self.neckPanCommandKnown
            && self.commandedNeckPanTarget == configuration.panCenterTarget
            && self.lowerNeckTiltCommandKnown
            && self.commandedLowerNeckTiltTarget == position.lowerTarget
            && self.upperNeckTiltCommandKnown
            && self.commandedUpperNeckTiltTarget == position.upperTarget
            && now >= self.neckCommandReadyAtUptime;
        if (!exactAndSettled) break;
        self.personTrackingPostureIndex += 1;
    }
    if (self.personTrackingPostureIndex
        >= self.personTrackingPosturePositions.count) {
        NSArray<NSString *> *completedNames = self.personTrackingPostureNames;
        [self cancelPersonTrackingPostureSequence];
        self.neckCommandSafetyStatus = [NSString stringWithFormat:
            @"PERSON TRACKING POSTURE COMPLETE: %@",
            [completedNames componentsJoinedByString:@" → "]];
        return ROBNeckCommandDispositionAppliedCommand;
    }

    ROBServoCameraPosition *position = self.personTrackingPosturePositions[
        self.personTrackingPostureIndex];
    ROBNeckCommandDisposition disposition = [self
        applySafeNeckPanTarget:configuration.panCenterTarget
        lowerTiltTarget:(int)position.lowerTarget
        desiredUpperTarget:(int)position.upperTarget
        includeLower:YES
        allowSupervisedLowerRecovery:NO
        source:kROBPersonTrackingPostureSource];
    if (disposition == ROBNeckCommandDispositionRejected) {
        NSString *rejection = self.neckCommandSafetyStatus;
        [self cancelPersonTrackingPostureSequence];
        self.neckCommandSafetyStatus = [NSString stringWithFormat:
            @"Person tracking posture %@ rejected: %@",
            position.name,
            rejection ?: @"unknown safety error"];
        return disposition;
    }
    [self publishAcceptedPersonTrackingNeckDemand];
    self.neckCommandSafetyStatus = [NSString stringWithFormat:
        @"PERSON TRACKING POSTURE %lu/%lu: %@ • P%d L%ld U%ld",
        (unsigned long)(self.personTrackingPostureIndex + 1),
        (unsigned long)self.personTrackingPosturePositions.count,
        position.name,
        configuration.panCenterTarget,
        (long)position.lowerTarget,
        (long)position.upperTarget];
    [self schedulePersonTrackingPostureAdvance];
    return disposition;
}

- (ROBNeckCommandDisposition)requestPersonTrackingPostureSequence:
    (NSArray<NSString *> *)positionNames
{
    if (![NSThread isMainThread]) {
        self.neckCommandSafetyStatus =
            @"Person tracking posture sequence requires the main thread.";
        return ROBNeckCommandDispositionRejected;
    }
    if (!ROBPersonTrackingAutomaticPostureChangesEnabledFromDefaults(
            NSUserDefaults.standardUserDefaults)) {
        [self cancelPersonTrackingPostureSequence];
        self.neckCommandSafetyStatus =
            @"Automatic lean gestures are disabled for upright lookaround.";
        return ROBNeckCommandDispositionRejected;
    }
    NSArray<NSArray<NSString *> *> *allowedOrders = @[
        @[@"upright", @"lean_forward"],
        @[@"upright", @"lean_back"],
    ];
    BOOL orderIsReviewed = NO;
    for (NSArray<NSString *> *allowed in allowedOrders) {
        if ([positionNames isEqualToArray:allowed]) {
            orderIsReviewed = YES;
            break;
        }
    }
    if (!orderIsReviewed) {
        self.neckCommandSafetyStatus =
            @"Person tracking posture order is not one of the reviewed distance/search sequences.";
        return ROBNeckCommandDispositionRejected;
    }
    if (self.personTrackingPostureSequenceActive) {
        self.neckCommandSafetyStatus = [self.personTrackingPostureNames
            isEqualToArray:positionNames]
            ? @"Person tracking posture sequence is already advancing."
            : @"Person tracking is finishing its current posture sequence first.";
        return ROBNeckCommandDispositionHeldForSafety;
    }

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!self.maestroConnectionValid
        || !self.neckCommandStateKnown
        || self.commandedNeckPanTarget == ROBNeckSafetyTargetOff
        || self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff
        || self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff) {
        self.neckCommandSafetyStatus =
            @"Person tracking posture sequence requires a known active neck.";
        return ROBNeckCommandDispositionRejected;
    }
    if (self.safeNeckStartupInProgress
        || self.personTrackingUprightTransitionActive
        || now < self.manualNeckOverrideUntil
        || now < self.gestureNeckAuthorityUntil
        || now < self.visionNeckAuthorityUntil
        || self.torsoNeckAuthorityRequiresOperatorAction) {
        self.neckCommandSafetyStatus =
            @"Person tracking posture sequence is waiting for current neck authority to end.";
        return ROBNeckCommandDispositionHeldForSafety;
    }

    ROBServoControlStore *store = [ROBServoControlStore shared];
    ROBNeckSafetyConfig exactConfiguration = [self neckSafetyConfiguration];
    exactConfiguration.cameraLevelingEnabled = false;
    NSMutableArray<ROBServoCameraPosition *> *positions = [NSMutableArray array];
    for (NSString *name in positionNames) {
        ROBServoCameraPosition *position = [store cameraPositionNamed:name];
        ROBNeckSafetyResult exactPose = {0};
        BOOL positionIsExact = position != nil
            && ROBNeckSafetyApply(
                &exactConfiguration,
                exactConfiguration.panCenterTarget,
                (int)position.lowerTarget,
                (int)position.upperTarget,
                &exactPose
            )
            && exactPose.panTarget == exactConfiguration.panCenterTarget
            && exactPose.lowerTarget == position.lowerTarget
            && exactPose.upperTarget == position.upperTarget;
        if (!positionIsExact) {
            self.neckCommandSafetyStatus = [NSString stringWithFormat:
                @"Person tracking posture %@ is missing or outside the active safety configuration.",
                name];
            return ROBNeckCommandDispositionRejected;
        }
        [positions addObject:[position copyValue]];
    }

    self.personTrackingPostureSequenceActive = YES;
    self.personTrackingPostureAdvanceScheduled = NO;
    self.personTrackingPostureGeneration += 1;
    self.personTrackingPostureNames = [positionNames copy];
    self.personTrackingPosturePositions = [positions copy];
    self.personTrackingPostureIndex = 0;
    self.personTrackingPostureDeadline = now + 30.0;
    return [self advancePersonTrackingPostureSequence];
}

- (ROBNeckCommandDisposition)applySafeNeckPanTarget:(int)panTarget
              lowerTiltTarget:(int)lowerTiltTarget
            desiredUpperTarget:(int)desiredUpperTarget
                  includeLower:(BOOL)includeLower
 allowSupervisedLowerRecovery:(BOOL)allowSupervisedLowerRecovery
                        source:(NSString *)source
{
    @synchronized (self) {
    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    BOOL calibrationConfirmed = self.neckSafetyCalibrationConfirmed;
    BOOL safeStartupCommand = self.safeNeckStartupInProgress
        && ([source isEqualToString:kROBSafeNeckStartupLiftSource]
            || [source isEqualToString:kROBSafeNeckStartupRestSource]);
    BOOL servoControlCommand = [source isEqualToString:kROBServoControlSource];
    BOOL personTrackingUprightCommand =
        [source isEqualToString:kROBPersonTrackingUprightSource];
    BOOL personTrackingPostureCommand =
        [source isEqualToString:kROBPersonTrackingPostureSource];
    BOOL safeStartupLiftCommand = safeStartupCommand
        && self.safeNeckStartupPhase == ROBSafeNeckStartupPhaseLifting
        && [source isEqualToString:kROBSafeNeckStartupLiftSource]
        && self.safeNeckStartupPhaseOne != nil
        && panTarget == self.safeNeckStartupPhaseOne.panTarget
        && lowerTiltTarget == self.safeNeckStartupPhaseOne.lowerTarget
        && desiredUpperTarget == self.safeNeckStartupPhaseOne.upperTarget
        && includeLower
        && allowSupervisedLowerRecovery;
    BOOL safeStartupFinalCommand = safeStartupCommand
        && self.safeNeckStartupPhase == ROBSafeNeckStartupPhaseCentering
        && [source isEqualToString:kROBSafeNeckStartupRestSource]
        && self.safeNeckStartupPhaseThree != nil
        && panTarget == self.safeNeckStartupPhaseThree.panTarget
        && lowerTiltTarget == self.safeNeckStartupPhaseThree.lowerTarget
        && desiredUpperTarget == self.safeNeckStartupPhaseThree.upperTarget
        && includeLower
        && !allowSupervisedLowerRecovery;
    BOOL reviewedFollowClearanceCommand =
        [source isEqualToString:kROBFollowTrackingClearanceSource]
        && panTarget == configuration.panCenterTarget
        && lowerTiltTarget == ROBNeckSafetyUprightLowerTarget
        && desiredUpperTarget == ROBPersonTrackingNeutralUpperTarget
        && includeLower
        && !allowSupervisedLowerRecovery;
    ROBNeckSafetyConfig effectiveConfiguration = configuration;
    if (!calibrationConfirmed) {
        // Unknown counter-rotation polarity must never be energized by a
        // guessed default. Arbitrary automatic lower motion stays blocked;
        // only separately reviewed exact-pose sequences may establish a
        // wider lower-dependent pan envelope.
        effectiveConfiguration.upperCounterRotationGain = 0.0;
    }
    if (safeStartupCommand
        || servoControlCommand
        || personTrackingUprightCommand
        || personTrackingPostureCommand) {
        // Startup, Servo Control, and tracking endpoint sequences command
        // explicit mechanical targets. Rebase optional camera leveling after
        // the exact pose rather than transforming a calibrated raw upper value.
        effectiveConfiguration.cameraLevelingEnabled = false;
    }

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    [self refreshSettledNeckEnvelopeAtTime:now];

    BOOL priorPanCommandIsActive = self.neckPanCommandKnown
        && self.commandedNeckPanTarget != ROBNeckSafetyTargetOff;
    int priorPanTarget = (int)self.commandedNeckPanTarget;
    BOOL priorLowerCommandIsActive = self.lowerNeckTiltCommandKnown
        && self.commandedLowerNeckTiltTarget != ROBNeckSafetyTargetOff;
    int priorLowerTarget = (int)self.commandedLowerNeckTiltTarget;
    BOOL priorUpperCommandIsActive = self.upperNeckTiltCommandKnown
        && self.commandedUpperNeckTiltTarget != ROBNeckSafetyTargetOff;
    int priorUpperTarget = (int)self.commandedUpperNeckTiltTarget;

    ROBNeckSafetyResult boundedJoints = {0};
    int requestedLower = includeLower
        ? lowerTiltTarget
        : (int)self.commandedLowerNeckTiltTarget;
    if (!ROBNeckSafetyApply(
            &effectiveConfiguration,
            ROBNeckSafetyTargetOff,
            requestedLower,
            ROBNeckSafetyTargetOff,
            &boundedJoints
        )) {
        self.neckCommandSafetyStatus = @"Neck command rejected: invalid safety configuration.";
        return ROBNeckCommandDispositionRejected;
    }
    int boundedLower = boundedJoints.lowerTarget;

    BOOL supervisedManualCommand = [source isEqualToString:@"Torso manual"]
        || servoControlCommand
        || safeStartupLiftCommand;
    BOOL torsoCommand = [source hasPrefix:@"Torso "];
    BOOL directSupervisedLowerRecovery = supervisedManualCommand
        && allowSupervisedLowerRecovery
        && includeLower
        && boundedLower != ROBNeckSafetyTargetOff;
    if (directSupervisedLowerRecovery) {
        // A lower-axis action authorizes only this exact composite demand. The
        // latch survives the configured pan/upper ramp plus passive renderer
        // ticks, but cannot be reused for a different tracking/slider target.
        NSTimeInterval supervisedRecoveryMotionDuration = fmax(
            [self maestroMotionDurationFromTarget:
                    effectiveConfiguration.panMinimumTarget
                                      toTarget:effectiveConfiguration.panMaximumTarget],
            [self maestroMotionDurationFromTarget:
                    effectiveConfiguration.upperMinimumTarget
                                      toTarget:effectiveConfiguration.upperMaximumTarget]
        );
        self.supervisedLowerRecoveryPanTarget = panTarget;
        self.supervisedLowerRecoveryTarget = boundedLower;
        self.supervisedLowerRecoveryUpperTarget = desiredUpperTarget;
        self.supervisedLowerRecoveryUntil = now
            + supervisedRecoveryMotionDuration
            + kROBNeckSupervisedRecoverySeconds;
    } else if (allowSupervisedLowerRecovery
               && boundedLower == ROBNeckSafetyTargetOff) {
        self.supervisedLowerRecoveryUntil = 0;
    }
    BOOL supervisedLowerRecovery = torsoCommand
        && includeLower
        && now <= self.supervisedLowerRecoveryUntil
        && panTarget == self.supervisedLowerRecoveryPanTarget
        && boundedLower == self.supervisedLowerRecoveryTarget
        && desiredUpperTarget == self.supervisedLowerRecoveryUpperTarget;
    if (torsoCommand
        && includeLower
        && self.supervisedLowerRecoveryUntil > 0
        && !supervisedLowerRecovery) {
        self.supervisedLowerRecoveryUntil = 0;
    }
    BOOL lowerChangeRequested = includeLower
        && (!self.lowerNeckTiltCommandKnown
            || boundedLower != self.commandedLowerNeckTiltTarget);
    BOOL knownLowerIsActive = self.lowerNeckTiltCommandKnown
        && self.commandedLowerNeckTiltTarget != ROBNeckSafetyTargetOff;
    BOOL lowerTurningOff = knownLowerIsActive
        && boundedLower == ROBNeckSafetyTargetOff;
    BOOL allNeckOffRequested = includeLower
        && panTarget == ROBNeckSafetyTargetOff
        && boundedLower == ROBNeckSafetyTargetOff
        && desiredUpperTarget == ROBNeckSafetyTargetOff;

    int effectivePanTarget = panTarget;
    int effectiveDesiredUpperTarget = desiredUpperTarget;
    BOOL panOffHeldForActiveLower = knownLowerIsActive
        && !lowerTurningOff
        && effectivePanTarget == ROBNeckSafetyTargetOff;
    BOOL upperOffHeldForActiveLower = knownLowerIsActive
        && !lowerTurningOff
        && effectiveDesiredUpperTarget == ROBNeckSafetyTargetOff;
    if (panOffHeldForActiveLower) {
        effectivePanTarget = self.neckPanCommandKnown
            && self.commandedNeckPanTarget != ROBNeckSafetyTargetOff
            ? (int)self.commandedNeckPanTarget
            : effectiveConfiguration.panCenterTarget;
    } else if (lowerTurningOff
               && effectivePanTarget == ROBNeckSafetyTargetOff) {
        // Recenter before releasing lower torque; a later render can send pan
        // OFF after the lower channel is confirmed OFF.
        effectivePanTarget = effectiveConfiguration.panCenterTarget;
    }
    if (upperOffHeldForActiveLower) {
        if (self.upperNeckTiltCommandKnown
            && self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff) {
            // This is possible only in the explicitly supervised,
            // uncompensated calibration path. Keeping OFF must not invent and
            // energize an upper target.
            effectiveDesiredUpperTarget = ROBNeckSafetyTargetOff;
        } else if (self.lastDesiredUpperNeckTargetIsKnown) {
            // Preserve the uncompensated camera demand. Feeding the already
            // compensated applied output back through the policy would apply
            // the lower-neck adjustment again on every render.
            effectiveDesiredUpperTarget = self.lastDesiredUpperNeckTarget;
        } else {
            self.neckCommandSafetyStatus =
                @"UPPER OFF HELD: prior uncompensated camera demand is unknown.";
            return ROBNeckCommandDispositionHeldForSafety;
        }
    }

    BOOL desiredUpperLeavesPersonTrackingBand =
        effectiveDesiredUpperTarget != ROBNeckSafetyTargetOff
        && (effectiveDesiredUpperTarget < ROBPersonTrackingMinimumUpperTarget
            || effectiveDesiredUpperTarget
                > ROBPersonTrackingMaximumUpperTarget);
    if (lowerChangeRequested || desiredUpperLeavesPersonTrackingBand) {
        // Any posture change that can invalidate the reviewed clearance must
        // earn a new settle latch before face/body tracking resumes.
        self.personFollowTrackingPrepared = NO;
    }

    BOOL levelingRequired = effectiveConfiguration.cameraLevelingEnabled
        && fabs(effectiveConfiguration.upperCounterRotationGain) > DBL_EPSILON;
    BOOL lowerHeldForDisabledUpper = lowerChangeRequested
        && boundedLower != ROBNeckSafetyTargetOff
        && levelingRequired
        && effectiveDesiredUpperTarget == ROBNeckSafetyTargetOff;
    BOOL lowerHeldForCalibration = lowerChangeRequested
        && boundedLower != ROBNeckSafetyTargetOff
        && !calibrationConfirmed
        && !supervisedLowerRecovery
        && !safeStartupFinalCommand
        && !reviewedFollowClearanceCommand
        && !personTrackingUprightCommand
        && !personTrackingPostureCommand;
    BOOL lowerHeldForRecovery = lowerChangeRequested
        && boundedLower != ROBNeckSafetyTargetOff
        && (!self.lowerNeckTiltCommandKnown
            || self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff)
        && !supervisedLowerRecovery;
    BOOL supervisedLowerReferenceRecovery = lowerChangeRequested
        && boundedLower != ROBNeckSafetyTargetOff
        && (!self.lowerNeckTiltCommandKnown
            || self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff)
        && supervisedLowerRecovery;
    BOOL coupledUpperPoseIsUnknown = lowerChangeRequested
        && boundedLower != ROBNeckSafetyTargetOff
        && levelingRequired
        && (!self.upperNeckTiltCommandKnown
            || self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff
            || now < self.commandedUpperNeckTargetReadyAt)
        && effectiveDesiredUpperTarget != ROBNeckSafetyTargetOff;

    ROBNeckSafetyPanBounds conservativeUnknownBounds = {0};
    if (!ROBNeckConservativeUnknownPanBounds(
            &effectiveConfiguration,
            &conservativeUnknownBounds
        )) {
        self.neckCommandSafetyStatus = @"Neck command rejected: invalid conservative pan bounds.";
        return ROBNeckCommandDispositionRejected;
    }
    ROBNeckSafetyPanBounds currentEnvelopeBounds = {
        .minimumDegrees = self.currentNeckPanMinimumDegrees,
        .maximumDegrees = self.currentNeckPanMaximumDegrees,
    };
    if (!ROBNeckPanBoundsAreValid(currentEnvelopeBounds)) {
        currentEnvelopeBounds = conservativeUnknownBounds;
    }
    if (!self.panEnvelopeLowerTargetIsKnown) {
        // No settled or deliberately tightened lower-envelope target exists.
        // Reassert the unknown-pose intersection instead of trusting stale
        // numeric bounds left by an earlier command path.
        currentEnvelopeBounds = conservativeUnknownBounds;
    }
    ROBNeckSafetyPanBounds requestedEnvelopeBounds = conservativeUnknownBounds;
    if (boundedLower != ROBNeckSafetyTargetOff
        && !ROBNeckSafetyAllowedPanBounds(
            &effectiveConfiguration,
            boundedLower,
            &requestedEnvelopeBounds
        )) {
        self.neckCommandSafetyStatus = @"Neck command rejected: invalid requested pan bounds.";
        return ROBNeckCommandDispositionRejected;
    }

    // The envelope target is promoted only after the lower command settles (or
    // immediately when moving to a tighter window). When it matches the active
    // lower command, rebuild the current bounds from that established target so
    // a stale prior intersection cannot keep pan limited indefinitely.
    BOOL establishedEnvelopeMatchesCurrentLower = knownLowerIsActive
        && self.panEnvelopeLowerTargetIsKnown
        && self.panEnvelopeLowerTarget == self.commandedLowerNeckTiltTarget
        && self.pendingPanEnvelopeLowerTarget == ROBNeckSafetyTargetOff;
    if (establishedEnvelopeMatchesCurrentLower) {
        ROBNeckSafetyPanBounds establishedBounds = {0};
        if (!ROBNeckSafetyAllowedPanBounds(
                &effectiveConfiguration,
                (int)self.commandedLowerNeckTiltTarget,
                &establishedBounds
            )) {
            self.neckCommandSafetyStatus =
                @"Neck command rejected: invalid established pan bounds.";
            return ROBNeckCommandDispositionRejected;
        }
        currentEnvelopeBounds = establishedBounds;
    }

    // Tighten each edge immediately. Widen either edge only after the lower
    // target settles. Persisting this explicit intersection is essential for
    // cross-branch moves whose envelopes are not nested (for example,
    // symmetric -45...+45 to forward -50...+40 remains -45...+40).
    ROBNeckSafetyPanBounds activeEnvelopeBounds = currentEnvelopeBounds;
    if (includeLower
        && !ROBNeckPanBoundsIntersect(
            currentEnvelopeBounds,
            requestedEnvelopeBounds,
            &activeEnvelopeBounds
        )) {
        self.neckCommandSafetyStatus = @"Neck command rejected: pan envelopes do not intersect.";
        return ROBNeckCommandDispositionRejected;
    }
    BOOL requestedEnvelopeIsContained = ROBNeckPanBoundsContain(
        currentEnvelopeBounds,
        requestedEnvelopeBounds
    );

    int envelopeLower = self.panEnvelopeLowerTargetIsKnown
        ? self.panEnvelopeLowerTarget
        : ROBNeckSafetyTargetOff;
    if (includeLower && boundedLower == ROBNeckSafetyTargetOff) {
        // OFF has no shaft feedback. Keep the current/unknown intersection and
        // never grant a wider pan range merely because torque was released.
        self.panEnvelopeLowerTargetIsKnown = NO;
        self.pendingPanEnvelopeLowerTarget = ROBNeckSafetyTargetOff;
        self.pendingPanEnvelopeReadyAt = 0;
        envelopeLower = ROBNeckSafetyTargetOff;
    } else if (includeLower
               && boundedLower != ROBNeckSafetyTargetOff
               && requestedEnvelopeIsContained) {
        self.panEnvelopeLowerTarget = boundedLower;
        self.panEnvelopeLowerTargetIsKnown = YES;
        self.pendingPanEnvelopeLowerTarget = ROBNeckSafetyTargetOff;
        self.pendingPanEnvelopeReadyAt = 0;
        envelopeLower = boundedLower;
    }
    // Before a lower move (including active -> OFF), establish pan inside the
    // destination envelope. The pure-C latch keeps its original monotonic
    // deadline across repeated continuous-slider events.
    BOOL lowerHeldForPanRecenter = NO;
    ROBNeckSafetySettleGate panGate = self.panRecenterSettleGate;
    BOOL bypassSequencingForUnknownAllOff = allNeckOffRequested
        && !self.lowerNeckTiltCommandKnown;
    if (lowerChangeRequested
        && !bypassSequencingForUnknownAllOff
        && !safeStartupLiftCommand
        && !lowerHeldForDisabledUpper
        && !lowerHeldForCalibration
        && !lowerHeldForRecovery) {
        ROBNeckSafetyResult candidatePan = {0};
        if (!ROBNeckSafetyApply(
            &effectiveConfiguration,
            self.neckPanCommandKnown
                ? (int)self.commandedNeckPanTarget
                : ROBNeckSafetyTargetOff,
            boundedLower,
            ROBNeckSafetyTargetOff,
            &candidatePan
        )) {
            self.neckCommandSafetyStatus = @"Neck command rejected by the pan safety envelope.";
            return ROBNeckCommandDispositionRejected;
        }
        ROBNeckSafetyResult stagedPan = {0};
        if (!ROBNeckSafetyApply(
                &effectiveConfiguration,
                effectivePanTarget,
                envelopeLower,
                ROBNeckSafetyTargetOff,
                &stagedPan
            )
            || !ROBNeckClampPanResultToBounds(
                &effectiveConfiguration,
                activeEnvelopeBounds,
                &stagedPan
            )) {
            self.neckCommandSafetyStatus = @"Neck command rejected by the staged pan envelope.";
            return ROBNeckCommandDispositionRejected;
        }
        BOOL panPoseIsUnknown =
            !self.neckPanCommandKnown
            || self.commandedNeckPanTarget == ROBNeckSafetyTargetOff;
        BOOL currentPanIsOutsideCandidateEnvelope =
            !panPoseIsUnknown
            && candidatePan.panTarget != self.commandedNeckPanTarget;
        BOOL requestedPanWillChange = !self.neckPanCommandKnown
            || stagedPan.panTarget != self.commandedNeckPanTarget;
        BOOL priorPanTargetIsStillSettling = self.neckPanCommandKnown
            && now < self.commandedNeckPanTargetReadyAt;
        BOOL sequencingRequired = panPoseIsUnknown
            || currentPanIsOutsideCandidateEnvelope
            || requestedPanWillChange
            || priorPanTargetIsStillSettling
            || coupledUpperPoseIsUnknown
            || panGate.active;
        if (sequencingRequired) {
            lowerHeldForPanRecenter = ROBNeckSafetySettleGateShouldHold(
                &panGate,
                boundedLower,
                stagedPan.panTarget,
                effectivePanTarget != ROBNeckSafetyTargetOff,
                !panPoseIsUnknown
                    && !currentPanIsOutsideCandidateEnvelope
                    && !requestedPanWillChange
                    && !priorPanTargetIsStillSettling
                    && !coupledUpperPoseIsUnknown,
                now,
                kROBNeckPanRecenterSeconds
            );
        } else {
            ROBNeckSafetySettleGateReset(&panGate);
        }
    } else {
        ROBNeckSafetySettleGateReset(&panGate);
    }
    self.panRecenterSettleGate = panGate;

    BOOL upperOffStagedForLowerShutdown = lowerTurningOff
        && lowerHeldForPanRecenter
        && desiredUpperTarget == ROBNeckSafetyTargetOff
        && self.upperNeckTiltCommandKnown
        && self.commandedUpperNeckTiltTarget != ROBNeckSafetyTargetOff;
    if (upperOffStagedForLowerShutdown) {
        if (!self.lastDesiredUpperNeckTargetIsKnown) {
            self.neckCommandSafetyStatus =
                @"LOWER OFF HELD: prior uncompensated camera demand is unknown.";
            return ROBNeckCommandDispositionHeldForSafety;
        }
        effectiveDesiredUpperTarget = self.lastDesiredUpperNeckTarget;
    }

    ROBNeckSafetyResult panResult = {0};
    if (!ROBNeckSafetyApply(
            &effectiveConfiguration,
            effectivePanTarget,
            envelopeLower,
            ROBNeckSafetyTargetOff,
            &panResult
        )
        || !ROBNeckClampPanResultToBounds(
            &effectiveConfiguration,
            activeEnvelopeBounds,
            &panResult
        )) {
        self.neckCommandSafetyStatus = @"Neck command rejected by the pan safety envelope.";
        return ROBNeckCommandDispositionRejected;
    }

    BOOL cameraPanOnly = [source isEqualToString:@"Copilot camera head"];
    if (cameraPanOnly && (includeLower || allowSupervisedLowerRecovery ||
        panResult.panTarget != panTarget || panTarget == ROBNeckSafetyTargetOff)) {
        return ROBNeckCommandDispositionRejected;
    }

    BOOL panTargetChanged = !self.neckPanCommandKnown
        || panResult.panTarget != self.commandedNeckPanTarget;
    BOOL panWriteSucceeded = !panTargetChanged
        || [self sendMaestroTarget:(unsigned short)panResult.panTarget
                                              channel:0];
    if (!panWriteSucceeded) {
        [self invalidateNeckCommandStateWithStatus:
            @"NECK OUTPUT FAILED; physical pose and prior targets are unknown."];
        return ROBNeckCommandDispositionRejected;
    }
    if (panTargetChanged) {
        [self traceNeckWriteForSource:source firstChannel:0 targets:@[@(panResult.panTarget)]];
    }
    self.commandedNeckPanTarget = panResult.panTarget;
    self.neckPanCommandKnown = YES;
    if (panTargetChanged) {
        NSTimeInterval panMotionDuration = panResult.panTarget
                == ROBNeckSafetyTargetOff
            ? 0.0
            : priorPanCommandIsActive
                ? [self maestroMotionDurationFromTarget:priorPanTarget
                                                toTarget:panResult.panTarget]
                : [self maestroMotionDurationFromTarget:
                        effectiveConfiguration.panMinimumTarget
                                                toTarget:
                        effectiveConfiguration.panMaximumTarget];
        self.commandedNeckPanTargetReadyAt = now
            + panMotionDuration
            + kROBNeckPanRecenterSeconds;
    }
    self.currentNeckPanMinimumDegrees = panResult.allowedPanMinimumDegrees;
    self.currentNeckPanMaximumDegrees = panResult.allowedPanMaximumDegrees;
    self.neckPanCommandLimited = panResult.panClamped;
    double degrees = NAN;
    self.commandedNeckPanDegrees = ROBNeckSafetyPanTargetToDegrees(
        &effectiveConfiguration,
        panResult.panTarget,
        &degrees
    ) ? degrees : NAN;

    if (cameraPanOnly) {
        // This caller owns pan alone. Leave the tilt commands and leveling demand intact.
        self.neckCommandSource = source;
        self.neckCommandSafetyStatus = @"Reviewed camera pan within the established neck envelope.";
        self.reviewedCameraPanHoldUntil = self.neckCommandReadyAtUptime + 0.4;
        return ROBNeckCommandDispositionAppliedCommand;
    }

    int lowerForLeveling = (lowerChangeRequested
                            && !lowerHeldForDisabledUpper
                            && !lowerHeldForPanRecenter)
        ? boundedLower
        : (int)self.commandedLowerNeckTiltTarget;
    if (lowerForLeveling == ROBNeckSafetyTargetOff && boundedLower != ROBNeckSafetyTargetOff) {
        lowerForLeveling = boundedLower;
    }

    if (levelingRequired
        && self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff
        && lowerForLeveling != ROBNeckSafetyTargetOff) {
        // Until the first lower target is actually issued, keep rebasing the
        // desired upper target so no compensation accumulates against an
        // unknown physical lower pose.
        self.neckLevelingReferenceLowerTarget = lowerForLeveling;
        self.neckLevelingReferenceIsValid = YES;
    } else if (levelingRequired
        && !self.neckLevelingReferenceIsValid
        && lowerForLeveling != ROBNeckSafetyTargetOff
        && effectiveDesiredUpperTarget != ROBNeckSafetyTargetOff) {
        self.neckLevelingReferenceLowerTarget = lowerForLeveling;
        self.neckLevelingReferenceIsValid = YES;
    }

    // The upper slider/controller value stays an uncompensated camera demand.
    // Shift that demand into the policy's configured reference frame so the
    // first accepted command never causes an automatic leveling jump.
    int adjustedDesiredUpper = effectiveDesiredUpperTarget;
    if (effectiveDesiredUpperTarget != ROBNeckSafetyTargetOff
        && lowerForLeveling != ROBNeckSafetyTargetOff
        && levelingRequired
        && self.neckLevelingReferenceIsValid) {
        double configuredReference = ROBNeckSafetyReferenceLowerTarget(&effectiveConfiguration);
        double referenceAdjustment = effectiveConfiguration.upperCounterRotationGain
            * (configuredReference - self.neckLevelingReferenceLowerTarget);
        double adjusted = (double)effectiveDesiredUpperTarget + referenceAdjustment;
        adjusted = fmax((double)INT32_MIN, fmin((double)INT32_MAX, adjusted));
        adjustedDesiredUpper = (int)lround(adjusted);
    }

    ROBNeckSafetyResult leveledResult = {0};
    if (!ROBNeckSafetyApply(
            &effectiveConfiguration,
            ROBNeckSafetyTargetOff,
            lowerForLeveling,
            adjustedDesiredUpper,
            &leveledResult
        )) {
        self.neckCommandSafetyStatus = @"Neck command rejected by camera-leveling safety.";
        return ROBNeckCommandDispositionRejected;
    }

    // If the requested lower move would exhaust the upper camera joint, keep
    // the lower joint where it is. Recompute the upper command for that held
    // lower pose so a rejected move does not unnecessarily drive the camera
    // into its stop.
    double configuredLowerReference = ROBNeckSafetyReferenceLowerTarget(
        &effectiveConfiguration
    );
    double requestedUnclampedUpper = (double)adjustedDesiredUpper;
    if (levelingRequired
        && lowerForLeveling != ROBNeckSafetyTargetOff) {
        requestedUnclampedUpper += effectiveConfiguration.upperCounterRotationGain
            * ((double)lowerForLeveling - configuredLowerReference);
    }
    double currentUnclampedUpper = (double)adjustedDesiredUpper;
    if (levelingRequired
        && self.lowerNeckTiltCommandKnown
        && self.commandedLowerNeckTiltTarget != ROBNeckSafetyTargetOff) {
        currentUnclampedUpper += effectiveConfiguration.upperCounterRotationGain
            * ((double)self.commandedLowerNeckTiltTarget - configuredLowerReference);
    }
    double requestedUpperOverflow = ROBTargetOverflow(
        requestedUnclampedUpper,
        effectiveConfiguration.upperMinimumTarget,
        effectiveConfiguration.upperMaximumTarget
    );
    double currentUpperOverflow = ROBTargetOverflow(
        currentUnclampedUpper,
        effectiveConfiguration.upperMinimumTarget,
        effectiveConfiguration.upperMaximumTarget
    );
    BOOL cameraLimitMoveImprovesRecovery = requestedUpperOverflow + 0.5
        < currentUpperOverflow;
    BOOL lowerHeldForCameraLimit = lowerChangeRequested
        && boundedLower != ROBNeckSafetyTargetOff
        && levelingRequired
        && !lowerHeldForDisabledUpper
        && !lowerHeldForCalibration
        && !lowerHeldForRecovery
        && !lowerHeldForPanRecenter
        && leveledResult.upperClamped
        && !cameraLimitMoveImprovesRecovery;
    BOOL requestedCameraLimitWasReached = leveledResult.upperClamped;
    if (lowerHeldForCameraLimit) {
        lowerForLeveling = (int)self.commandedLowerNeckTiltTarget;
        if (!ROBNeckSafetyApply(
                &effectiveConfiguration,
                ROBNeckSafetyTargetOff,
                lowerForLeveling,
                adjustedDesiredUpper,
                &leveledResult
            )) {
            self.neckCommandSafetyStatus = @"Neck command rejected by camera-leveling safety.";
            return ROBNeckCommandDispositionRejected;
        }
    }

    BOOL mayMoveLower = includeLower
        && !lowerHeldForDisabledUpper
        && !lowerHeldForCalibration
        && !lowerHeldForRecovery
        && !lowerHeldForPanRecenter
        && !lowerHeldForCameraLimit;
    BOOL lowerTargetChanged = mayMoveLower
        && (!self.lowerNeckTiltCommandKnown
            || boundedLower != self.commandedLowerNeckTiltTarget);
    BOOL coupledExactPoseCommand = safeStartupCommand
        || servoControlCommand
        || personTrackingUprightCommand
        || personTrackingPostureCommand;
    BOOL upperHeldWithCoupledLower = !mayMoveLower
        && lowerChangeRequested
        && coupledExactPoseCommand;
    BOOL upperTargetChanged = !self.upperNeckTiltCommandKnown
        || leveledResult.upperTarget != self.commandedUpperNeckTiltTarget;
    BOOL lowerWriteSucceeded = !lowerTargetChanged;
    BOOL upperWriteSucceeded = !upperTargetChanged;
    if (lowerTargetChanged) {
        // Once pan/unknown-pose staging has cleared, channels 1 and 2 receive
        // their lower and counter-rotated upper targets together. This keeps
        // an established camera from being pre-tilted to its final endpoint
        // before lower motion starts. The installed joints use matching
        // servos; with the calibrated -1 gain, equal and opposite target
        // deltas are issued together for nominally matched travel.
        BOOL coupledWriteSucceeded = [self
            sendMaestroLowerTarget:(unsigned short)boundedLower
            upperTarget:(unsigned short)leveledResult.upperTarget];
        lowerWriteSucceeded = coupledWriteSucceeded;
        upperWriteSucceeded = coupledWriteSucceeded;
        if (coupledWriteSucceeded) {
            [self traceNeckWriteForSource:source firstChannel:1
                                 targets:@[@(boundedLower), @(leveledResult.upperTarget)]];
        }
    } else if (upperHeldWithCoupledLower) {
        // Startup, Servo Control, and tracking endpoint poses are mechanically
        // coupled. If the gateway has not released the lower joint, do not
        // pre-position the upper joint by itself; the caller will resubmit the
        // complete pose after the safety deadline.
        upperWriteSucceeded = YES;
    } else if (upperTargetChanged) {
        // A held lower joint still permits an upper target to be established,
        // which is needed when that coupled axis was previously unknown/off.
        upperWriteSucceeded = [self
            sendMaestroTarget:(unsigned short)leveledResult.upperTarget
            channel:2];
        if (upperWriteSucceeded) {
            [self traceNeckWriteForSource:source firstChannel:2
                                 targets:@[@(leveledResult.upperTarget)]];
        }
    }
    if (!upperWriteSucceeded || (mayMoveLower && !lowerWriteSucceeded)) {
        [self invalidateNeckCommandStateWithStatus:
            @"NECK OUTPUT PARTIAL; physical pose and prior targets are unknown."];
        return ROBNeckCommandDispositionRejected;
    }
    if (!upperHeldWithCoupledLower) {
        self.commandedUpperNeckTiltTarget = leveledResult.upperTarget;
        self.upperNeckTiltCommandKnown = YES;
        if (upperTargetChanged) {
            if (leveledResult.upperTarget == ROBNeckSafetyTargetOff) {
                self.commandedUpperNeckTargetReadyAt = 0;
            } else {
                NSTimeInterval upperMotionDuration = priorUpperCommandIsActive
                    ? [self maestroMotionDurationFromTarget:priorUpperTarget
                                                    toTarget:leveledResult.upperTarget]
                    : [self maestroMotionDurationFromTarget:
                            effectiveConfiguration.upperMinimumTarget
                                                    toTarget:
                            effectiveConfiguration.upperMaximumTarget];
                self.commandedUpperNeckTargetReadyAt = now
                    + upperMotionDuration
                    + kROBNeckPanRecenterSeconds;
            }
        }
        self.lastDesiredUpperNeckTargetIsKnown =
            effectiveDesiredUpperTarget != ROBNeckSafetyTargetOff;
        self.lastDesiredUpperNeckTarget = MAX(
            effectiveConfiguration.upperMinimumTarget,
            MIN(effectiveConfiguration.upperMaximumTarget, effectiveDesiredUpperTarget)
        );
        double runtimeAdjustment = levelingRequired
            && self.neckLevelingReferenceIsValid
            ? effectiveConfiguration.upperCounterRotationGain
                * (lowerForLeveling - self.neckLevelingReferenceLowerTarget)
            : 0.0;
        self.upperNeckCommandCompensated =
            leveledResult.upperTarget != ROBNeckSafetyTargetOff
            && fabs(runtimeAdjustment) >= 0.5;
        if (leveledResult.upperTarget == ROBNeckSafetyTargetOff) {
            self.neckLevelingReferenceIsValid = NO;
        }
    }

    if (mayMoveLower) {
        self.commandedLowerNeckTiltTarget = boundedLower;
        self.lowerNeckTiltCommandKnown = YES;
        if (lowerTargetChanged) {
            if (boundedLower == ROBNeckSafetyTargetOff) {
                self.commandedLowerNeckTargetReadyAt = 0;
            } else {
                NSTimeInterval lowerMotionDuration = priorLowerCommandIsActive
                    ? [self maestroMotionDurationFromTarget:priorLowerTarget
                                                    toTarget:boundedLower]
                    : [self maestroMotionDurationFromTarget:
                            effectiveConfiguration.lowerMinimumTarget
                                                    toTarget:
                            effectiveConfiguration.lowerMaximumTarget];
                self.commandedLowerNeckTargetReadyAt = now
                    + lowerMotionDuration
                    + kROBNeckClearanceSettleSeconds;
            }
        }
        self.supervisedLowerRecoveryUntil = 0;
        self.panRecenterSettleGate = (ROBNeckSafetySettleGate){0};
        if (boundedLower == ROBNeckSafetyTargetOff) {
            self.panEnvelopeLowerTargetIsKnown = NO;
            self.pendingPanEnvelopeLowerTarget = ROBNeckSafetyTargetOff;
            self.pendingPanEnvelopeReadyAt = 0;
            self.neckLevelingReferenceIsValid = NO;
            if (panTarget == ROBNeckSafetyTargetOff
                && panResult.panTarget != ROBNeckSafetyTargetOff) {
                if (![self sendMaestroTarget:ROBNeckSafetyTargetOff channel:0]) {
                    [self invalidateNeckCommandStateWithStatus:
                        @"NECK OUTPUT PARTIAL; physical pose and prior targets are unknown."];
                    return ROBNeckCommandDispositionRejected;
                }
                self.commandedNeckPanTarget = ROBNeckSafetyTargetOff;
                [self traceNeckWriteForSource:source firstChannel:0 targets:@[@0]];
                self.neckPanCommandKnown = YES;
                self.commandedNeckPanTargetReadyAt = 0;
                self.commandedNeckPanDegrees = NAN;
                self.neckPanCommandLimited = NO;
            }
        } else if (!requestedEnvelopeIsContained) {
            if (self.pendingPanEnvelopeLowerTarget != boundedLower
                || self.pendingPanEnvelopeReadyAt <= 0) {
                // One or both destination edges widen only after settling.
                // Identical periodic/gesture demands must not postpone this
                // deadline forever; only a new lower target restarts it.
                self.pendingPanEnvelopeLowerTarget = boundedLower;
                NSTimeInterval lowerMotionDuration = priorLowerCommandIsActive
                    ? [self maestroMotionDurationFromTarget:priorLowerTarget
                                                    toTarget:boundedLower]
                    : [self maestroMotionDurationFromTarget:
                            effectiveConfiguration.lowerMinimumTarget
                                                    toTarget:
                            effectiveConfiguration.lowerMaximumTarget];
                self.pendingPanEnvelopeReadyAt = now
                    + lowerMotionDuration
                    + kROBNeckClearanceSettleSeconds;
            }
        } else {
            self.panEnvelopeLowerTarget = boundedLower;
            self.panEnvelopeLowerTargetIsKnown = YES;
        }
    }

    if ((servoControlCommand
            || personTrackingUprightCommand
            || personTrackingPostureCommand)
        && !upperHeldWithCoupledLower) {
        // The exact raw pose becomes the next camera-leveling baseline. This
        // prevents a later normal torso render from applying compensation
        // relative to the pose that preceded the Servo Control action.
        self.neckLevelingReferenceIsValid = NO;
        self.upperNeckCommandCompensated = NO;
    }

    self.neckCommandSource = source ?: @"Unknown";

    NSMutableArray<NSString *> *status = [NSMutableArray array];
    if (!calibrationConfirmed
        && !safeStartupCommand
        && !servoControlCommand
        && !reviewedFollowClearanceCommand
        && !personTrackingUprightCommand
        && !personTrackingPostureCommand) {
        [status addObject:[NSString stringWithFormat:
            @"CALIBRATION REQUIRED: AUTOMATIC LOWER MOTION HELD; PAN %.1f°…%+.1f°",
            panResult.allowedPanMinimumDegrees,
            panResult.allowedPanMaximumDegrees]];
    }
    if (reviewedFollowClearanceCommand) {
        [status addObject:@"REVIEWED TRACKING CLEARANCE"];
    }
    if (servoControlCommand) {
        [status addObject:@"SERVO CONTROL EXACT TARGETS"];
    }
    if (personTrackingUprightCommand) {
        [status addObject:@"PERSON TRACKING UPRIGHT ENDPOINT"];
    }
    if (personTrackingPostureCommand) {
        [status addObject:@"PERSON TRACKING EXACT POSTURE"];
    }
    if (panResult.panClamped) {
        [status addObject:[NSString stringWithFormat:
            @"PAN LIMITED %.1f°…%+.1f°",
            panResult.allowedPanMinimumDegrees,
            panResult.allowedPanMaximumDegrees]];
    }
    if (boundedJoints.lowerClamped) [status addObject:@"LOWER CLAMPED"];
    if (self.upperNeckCommandCompensated) [status addObject:@"CAMERA COUNTER-ROTATED"];
    if (requestedCameraLimitWasReached) [status addObject:@"CAMERA LIMIT REACHED"];
    if (lowerHeldForDisabledUpper) [status addObject:@"LOWER HELD: UPPER SERVO OFF"];
    if (lowerHeldForCalibration) [status addObject:@"LOWER HELD: CALIBRATION REQUIRED (USE SUPERVISED MANUAL JOG)"];
    if (lowerHeldForRecovery) [status addObject:@"LOWER HELD: MANUAL POSE RECOVERY REQUIRED"];
    if (supervisedLowerReferenceRecovery) [status addObject:@"SUPERVISED LOWER REFERENCE RECOVERY (NO SHAFT FEEDBACK)"];
    if (lowerHeldForPanRecenter) [status addObject:@"LOWER HELD: ESTABLISHING SAFE PAN/CAMERA TARGETS"];
    if (lowerHeldForCameraLimit) [status addObject:@"LOWER HELD: CAMERA COMPENSATION LIMIT"];
    if (upperHeldWithCoupledLower) [status addObject:@"UPPER HELD WITH COUPLED LOWER"];
    if (panOffHeldForActiveLower) [status addObject:@"PAN OFF HELD: LOWER SERVO ACTIVE"];
    if (upperOffHeldForActiveLower) [status addObject:@"UPPER OFF HELD: LOWER SERVO ACTIVE"];
    if (upperOffStagedForLowerShutdown) [status addObject:@"UPPER OFF STAGED UNTIL PAN RECENTERS"];
    if (self.pendingPanEnvelopeLowerTarget != ROBNeckSafetyTargetOff) {
        [status addObject:@"CLEARANCE SETTLING"];
    }
    if (status.count == 0) [status addObject:@"Within configured command envelope"];
    self.neckCommandSafetyStatus = [status componentsJoinedByString:@" • "];
    return (lowerHeldForDisabledUpper
            || lowerHeldForCalibration
            || lowerHeldForRecovery
            || lowerHeldForPanRecenter
            || lowerHeldForCameraLimit
            || upperHeldWithCoupledLower)
        ? ROBNeckCommandDispositionHeldForSafety
        : ROBNeckCommandDispositionAppliedCommand;
    }
}


// open the serial port
//   - nil is returned on success
//   - an error message is returned otherwise
- (NSString *) openSerialPort: (NSString *)serialPortFile baud: (speed_t)baudRate serialFileDescriptor:(int *)serialFileDescriptor contextInt:(int)contextInt{
    int success;
    
    // close the pousrt if it is already open
    if ((*serialFileDescriptor) != -1) {
        close((*serialFileDescriptor));
        (*serialFileDescriptor) = -1;
        
        switch (contextInt) {
            case 2:
                while(readThreadRunning_base);
                break;
            case 3:
                while(readThreadRunning_maestro);
                break;
                
            default:
                break;
        }
        
        // wait for the reading thread to die
        
        
        // re-opening the same port REALLY fast will fail spectacularly... better to sleep a sec
        sleep(0.5);
    }
    
    // c-string path to serial-port file
    const char *bsdPath = [serialPortFile cStringUsingEncoding:NSUTF8StringEncoding];
    
    // Hold the original termios attributes we are setting
    struct termios options;
    
    // receive latency ( in microseconds )
    unsigned long mics = 3;
    
    // error message string
    NSString *errorMessage = nil;
    
    // open the port
    //     O_NONBLOCK causes the port to open without any delay (we'll block with another call)
    (*serialFileDescriptor) = open(bsdPath, O_RDWR | O_NOCTTY | O_EXLOCK | O_NONBLOCK );
    
    if ((*serialFileDescriptor) == -1) {
        // check if the port opened correctly
        errorMessage = @"Error: couldn't open serial port";
    } else {
        // TIOCEXCL causes blocking of non-root processes on this serial-port
        success = ioctl((*serialFileDescriptor), TIOCEXCL);
        if ( success == -1) {
            errorMessage = @"Error: couldn't obtain lock on serial port";
        } else {
            success = fcntl((*serialFileDescriptor), F_SETFL, 0);
            if ( success == -1) {
                // clear the O_NONBLOCK flag; all calls from here on out are blocking for non-root processes
                errorMessage = @"Error: couldn't obtain lock on serial port";
            } else {
                // Get the current options and save them so we can restore the default settings later.
                success = tcgetattr((*serialFileDescriptor), &gOriginalTTYAttrs);
                if ( success == -1) {
                    errorMessage = @"Error: couldn't get serial attributes";
                } else {
                    // copy the old termios settings into the current
                    //   you want to do this so that you get all the control characters assigned
                    options = gOriginalTTYAttrs;
                    
                    /*
                     cfmakeraw(&options) is equivilent to:
                     options->c_iflag &= ~(IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR | ICRNL | IXON);
                     options->c_oflag &= ~OPOST;
                     options->c_lflag &= ~(ECHO | ECHONL | ICANON | ISIG | IEXTEN);
                     options->c_cflag &= ~(CSIZE | PARENB);
                     options->c_cflag |= CS8;
                     */
                    cfmakeraw(&options);
                    
                    // set tty attributes (raw-mode in this case)
                    success = tcsetattr((*serialFileDescriptor), TCSANOW, &options);
                    if ( success == -1) {
                        errorMessage = @"Error: coudln't set serial attributes";
                    } else {
                        // Set baud rate (any arbitrary baud rate can be set this way)
                        success = ioctl((*serialFileDescriptor), IOSSIOSPEED, &baudRate);
                        if ( success == -1) {
                            errorMessage = @"Error: Baud Rate out of bounds";
                        } else {
                            // Set the receive latency (a.k.a. don't wait to buffer data)
                            success = ioctl((*serialFileDescriptor), IOSSDATALAT, &mics);
                            if ( success == -1) {
                                errorMessage = @"Error: coudln't set serial latency";
                            }
                        }
                    }
                }
            }
        }
    }
    
    // make sure the port is closed if a problem happens
    if (((*serialFileDescriptor) != -1) && (errorMessage != nil)) {
        close((*serialFileDescriptor));
        (*serialFileDescriptor) = -1;
    }
    
    return errorMessage;
}

// updates the textarea for incoming text by appending text
- (void)appendToIncomingText_base: (id) text{
    // Give every appended run a semantic foreground. A bare attributed
    // string otherwise receives a fixed default that can remain dark when the
    // app moves into Dark Mode.
    NSString *outputText = [text isKindOfClass:[NSString class]]
        ? [(NSString *)text copy]
        : [[text description] copy];
    //TODO: DISPATCH GET MAIN THREAD HERE FOR USING TEXTSTORAGE
    dispatch_async(dispatch_get_main_queue(), ^(){
        [self.delegate didOutputSerialResponse_Base:outputText];
        // The console is intentionally opt-in. Serial parsing and robot state
        // continue headlessly, but output is not retained or rendered while
        // its separate diagnostics window is closed.
        NSTextView *outputArea = self.serialOutputArea_base;
        if (outputArea == nil) {
            return;
        }
        NSAttributedString *attrString = [[NSAttributedString alloc]
            initWithString:outputText
                 attributes:@{NSForegroundColorAttributeName: NSColor.labelColor}];
        NSTextStorage *textStorage = outputArea.textStorage;
        [textStorage beginEditing];
        [textStorage appendAttributedString:attrString];
        if (textStorage.length > kROBBaseConsoleMaximumCharacters) {
            NSUInteger excess = textStorage.length - kROBBaseConsoleMaximumCharacters;
            NSRange trimRange = [textStorage.string
                rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, excess)];
            [textStorage deleteCharactersInRange:trimRange];
        }
        [textStorage endEditing];
        
        // scroll to the bottom
        NSRange myRange;
        myRange.length = 0;
        myRange.location = [textStorage length];
        [outputArea scrollRangeToVisible:myRange];
    });
}

- (void)incomingTextUpdateThread_base: (NSThread *) parentThread{
    
    // mark that the thread is running
    readThreadRunning_base = TRUE;
    [NSThread sleepForTimeInterval:1];
    const int BUFFER_SIZE = 100;
    char byte_buffer[BUFFER_SIZE]; // buffer for holding incoming data
    long numBytes=0; // number of bytes read during read
    
    // assign a high priority to this thread
    [NSThread setThreadPriority:1.0];
    
    // this will loop unitl the serial port closes
    while(TRUE) {
        // read() blocks until some data is available or the port is closed
        numBytes = read(serialFileDescriptor_base, byte_buffer, BUFFER_SIZE); // read up to the size of the buffer
        if(numBytes>0) {
            [self consumeBaseSerialBytes:byte_buffer length:(NSUInteger)numBytes];
        } else {
            break; // Stop the thread if there is an error
        }
    }
    
    // make sure the serial port is closed
    if (serialFileDescriptor_base != -1) {
        close(serialFileDescriptor_base);
        serialFileDescriptor_base = -1;
    }
    
    // mark that the thread has quit
    readThreadRunning_base = FALSE;
    
}

- (void)consumeBaseSerialBytes:(const void *)bytes length:(NSUInteger)length
{
    [self.baseSerialReceiveBuffer appendBytes:bytes length:length];
    const uint8_t newline = '\n';
    while (self.baseSerialReceiveBuffer.length > 0) {
        NSRange newlineRange = [self.baseSerialReceiveBuffer rangeOfData:[NSData dataWithBytes:&newline length:1]
                                                                 options:0
                                                                   range:NSMakeRange(0, self.baseSerialReceiveBuffer.length)];
        if (newlineRange.location == NSNotFound) {
            // Malformed or noisy devices cannot grow the receive buffer without bound.
            if (self.baseSerialReceiveBuffer.length > 4096) {
                [self.baseSerialReceiveBuffer replaceBytesInRange:NSMakeRange(0, self.baseSerialReceiveBuffer.length - 2048)
                                                        withBytes:NULL
                                                           length:0];
            }
            return;
        }

        NSData *lineData = [self.baseSerialReceiveBuffer subdataWithRange:NSMakeRange(0, newlineRange.location)];
        [self.baseSerialReceiveBuffer replaceBytesInRange:NSMakeRange(0, NSMaxRange(newlineRange))
                                                withBytes:NULL
                                                   length:0];
        NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
        if (line != nil) {
            [self handleBaseSerialLine:[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
        }
    }
}

- (void)handleBaseSerialLine:(NSString *)line
{
    if (line.length > 0) {
        [self appendToIncomingText_base:[line stringByAppendingString:@"\n"]];
    }

    BOOL frontWarning = [line containsString:@"WARNING! FRONT"] ||
        [line containsString:@"OBSTACLE IS BLOCKING FRONT"];
    BOOL backWarning = [line containsString:@"WARNING! BACK"] ||
        [line containsString:@"OBSTACLE IS BLOCKING BACK"];
    if (frontWarning || backWarning) {
        NSTimeInterval received = NSProcessInfo.processInfo.systemUptime;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.delegate updateBaseLegacyIRWarningFront:frontWarning
                                                     back:backWarning
                                                 received:received];
        });
        return;
    }

    static NSString * const prefix = @"ROB:IR=";
    if (![line hasPrefix:prefix]) { return; }

    NSArray<NSString *> *fields = [[line substringFromIndex:prefix.length] componentsSeparatedByString:@","];
    if (fields.count != 6) { return; }
    NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:6];
    NSCharacterSet *nonDigits = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
    for (NSString *field in fields) {
        if (field.length == 0 || [field rangeOfCharacterFromSet:nonDigits].location != NSNotFound) { return; }
        NSInteger value = field.integerValue;
        if (value > 1000) { return; }
        [values addObject:@(value)];
    }

    NSTimeInterval received = NSProcessInfo.processInfo.systemUptime;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate updateBaseIRFrontLeft:values[0].integerValue
                                  frontRight:values[1].integerValue
                                        left:values[2].integerValue
                                       right:values[3].integerValue
                                    backLeft:values[4].integerValue
                                   backRight:values[5].integerValue
                                    received:received];
    });
}



- (void) refreshSerialList_base: (NSString *) selectedText {
    self.baseSerialStatusText = selectedText.length > 0
        ? selectedText
        : @"Base USB status unavailable";
    NSArray<NSString *> *paths = [self usbSerialPortPaths];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSPopUpButton *popup = self.serialListPullDown_base;
        if (popup != nil) {
            [popup removeAllItems];
            [popup addItemWithTitle:self.baseSerialStatusText];
            popup.itemArray.firstObject.enabled =
                [self.baseSerialStatusText hasPrefix:@"/dev/cu.usb"];
            for (NSString *path in paths) {
                if (![path isEqualToString:self.baseSerialStatusText]) {
                    [popup addItemWithTitle:path];
                }
            }
            [popup selectItemAtIndex:0];
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ROBSerialHardwareDidChangeNotification
                          object:self];
    });
}

- (void) refreshSerialList_maestro: (NSString *) selectedText {
    self.maestroSerialStatusText = selectedText.length > 0
        ? selectedText
        : @"Maestro USB status unavailable";
    NSArray<NSString *> *paths = [self usbSerialPortPaths];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSPopUpButton *popup = self.serialListPullDown_maestro;
        if (popup != nil) {
            [popup removeAllItems];
            [popup addItemWithTitle:self.maestroSerialStatusText];
            for (NSString *path in paths) {
                if (![path isEqualToString:self.maestroSerialStatusText]) {
                    [popup addItemWithTitle:path];
                }
            }
            [popup selectItemAtIndex:0];
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ROBSerialHardwareDidChangeNotification
                          object:self];
    });
}

- (void)refreshSerialPortControls
{
    [self refreshSerialList_base:self.baseSerialStatusText ?: @"Detecting Base firmware…"];
    [self refreshSerialList_maestro:self.maestroSerialStatusText ?: @"Discovering Maestro by USB identity…"];
}

// Keep command evidence separate from shaft feedback. An incomplete neutral packet
// cannot clear a previously commanded drive. Non-motion serial traffic has no effect.
- (void)recordBasePowerDemand:(NSString *)packet bytesWritten:(ssize_t)written expected:(NSUInteger)expected
{
    if (written <= 0 || ![packet hasPrefix:@"~"]) return;
    if ([ROBFixedHeadBodyMotionIdentity baseCommandMayMove:packet]) self.baseOutputMayBeMoving = YES;
    else if ((NSUInteger)written == expected) self.baseOutputMayBeMoving = NO;
}

// send a string to the serial port
- (void) writeString: (NSString *) str serialFileDescriptor:(int)serialFileDescriptor {
    if (serialFileDescriptor == serialFileDescriptor_base && self.animationLACTActive &&
        [ROBFixedHeadBodyMotionIdentity baseCommandMayMove:str]) {
        [[ROBAnimationPlayback shared] stopWithReason:@"Manual base control took over"];
    }
    if(serialFileDescriptor!=-1) {
        if (serialFileDescriptor == serialFileDescriptor_base &&
            [ROBFixedHeadBodyMotionIdentity baseCommandMayMove:str]) {
            [ROBFixedHeadBodyMotionIdentity invalidate];
        }
        NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
        NSUInteger byteCount = [str lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        ssize_t written = write(serialFileDescriptor, [str cStringUsingEncoding:NSUTF8StringEncoding], byteCount);
        if (serialFileDescriptor == serialFileDescriptor_base) {
            [self recordBasePowerDemand:str bytesWritten:written expected:byteCount];
            [[ROBControlLatencyDiagnostics shared]
                recordSerialWriteMilliseconds:(NSProcessInfo.processInfo.systemUptime - started) * 1000.0
                succeeded:written >= 0 && (NSUInteger)written == byteCount];
        }
    } else {
        [[ROBControlLatencyDiagnostics shared] recordSerialWriteMilliseconds:0 succeeded:NO];
        // make sure the user knows they should select a serial port
        [self appendToIncomingText_base:@"\n ERROR: Base Arduino is not connected\n"];
    }
}

// send a byte to the serial port
- (void) writeByte: (uint8_t *) val serialFileDescriptor:(int)serialFileDescriptor{
    if(serialFileDescriptor!=-1) {
        write(serialFileDescriptor, val, 1);
    } else {
        // make sure the user knows they should select a serial port
        [self appendToIncomingText_base:@"\n ERROR: Base Arduino is not connected\n"];
    }
}

- (void) serialPortSelected_base
{
    [self selectBaseSerialPort:self.serialListPullDown_base.titleOfSelectedItem];
}

- (void)selectBaseSerialPort:(NSString *)path
{
    NSString *selectedPath = [path copy] ?: @"";
    if (![selectedPath hasPrefix:@"/dev/cu.usb"] ||
        ![[self usbSerialPortPaths] containsObject:selectedPath]) {
        NSBeep();
        [self refreshSerialPortControls];
        return;
    }
    @synchronized (self) {
        if (self.baseDetectionInProgress) {
            NSBeep();
            [self appendToIncomingText_base:
                @"\nAutomatic Base USB detection is still running; try the override again when it finishes.\n"];
            return;
        }
        if (serialFileDescriptor_base >= 0) {
            // Never replace the descriptor underneath the live reader thread.
            // A manual choice is a recovery override only when automatic Base
            // discovery has not already established a connection.
            if (![self.baseSerialStatusText isEqualToString:selectedPath]) {
                NSBeep();
                [self appendToIncomingText_base:
                    @"\nBase is already connected; manual USB override was not applied.\n"];
            }
            [self refreshSerialPortControls];
            return;
        }
    }
    // open the serial port
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        NSString *error = [self openSerialPort:selectedPath baud:kRHAPI_BAUDRATE serialFileDescriptor:&serialFileDescriptor_base contextInt:kBaseSerialContext];
        
        if(error!=nil) {
            [self refreshSerialList_base:error];
            [self appendToIncomingText_base:error];
        } else {
            [self refreshSerialList_base:selectedPath];
            [self performSelectorInBackground:@selector(incomingTextUpdateThread_base:) withObject:[NSThread currentThread]];
        }
    });
}

- (void) serialPortSelected_maestro
{
}

// action from refresh button
- (IBAction) refreshAction: (id) cntrl {
    [self refreshSerialList_base:@"Select a Serial Port"];
    [self refreshSerialList_maestro:@"Select a Serial Port"];
    // close serial port if open
    if (serialFileDescriptor_base != -1) {
        close(serialFileDescriptor_base);
        serialFileDescriptor_base = -1;
    }

    [self refreshSerialList_base:@"Detecting Base firmware\u2026"];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        [self connectToDetectedBase];
    });
    
}

// action from send button and on return in the text field
- (void) sendText:(id)cntrl serialInputField:(NSTextField *)serialInputField serialFileDescriptor:(int)serialFileDescriptor{
    // send the text to the Arduino
    
    [self writeString:[serialInputField stringValue] serialFileDescriptor:serialFileDescriptor];
    
    // blank the field
    serialInputField.stringValue = @"";
}

- (float) animateLeftToTargetSpeed:(float)newTargetSpeed //0-100
{
    float targetSpeed_x5 = newTargetSpeed * 10;
    //animate the target value gently to the other value with steady fixed increments per animation point
    if (self.actualSpeedL < targetSpeed_x5)
        self.actualSpeedL += 1;
    
    if (self.actualSpeedL > targetSpeed_x5)
        self.actualSpeedL -= 1;
    
    //Testing to see what happens here!!!
    self.actualSpeedL = targetSpeed_x5;
    
    return self.actualSpeedL/10;
}

- (float) animateRightToTargetSpeed:(float)newTargetSpeed //0-100
{
    float targetSpeed_x5 = newTargetSpeed * 10;
    //animate the target value gently to the other value with steady fixed increments per animation point
    if (self.actualSpeedR < targetSpeed_x5)
        self.actualSpeedR += 1;
    
    if (self.actualSpeedR > targetSpeed_x5)
        self.actualSpeedR -= 1;
    //Testing to see what happens here!!!
    self.actualSpeedR = targetSpeed_x5;
    
    return self.actualSpeedR/10;
}


- (IBAction)controllerPassthrough:(CGPoint)touchPadPointL
                   touchPadPointR:(CGPoint)touchPadPointR
                              Lat:(float)Lat
                             Long:(float)Long
                    tredBrakeLock:(bool)tredBrakeLock
             flipperForwardIsDown:(bool)flipperForwardIsDown
                flipperRelaxBrake:(bool)flipperRelaxBrake
            flipperBackwardIsDown:(bool)flipperBackwardIsDown
                 flipperBrakeLock:(bool)flipperBrakeLock
                            lact1:(bool)lact1
                            lact2:(bool)lact2
                            lact3:(bool)lact3
                            speed:(float)speed
                  speed_playPause:(bool)speed_playPause
            speed_forward_reverse:(bool)speed_forward_reverse
                        textInput:(NSString *)textInput
{
    if (self.animationLACTActive && NSProcessInfo.processInfo.systemUptime < self.animationOutputUntil) return;
    //0 - 320 limit on touchPadPoint
    //Do we need independent brakes for each tred? or if its on only animate the tred that is asking for commands...
    //Can we make a tred lock pulse pattern to allow the robot to travel slowly downhill
    //Can we do this once we get interrupts working and tested for the speed controllers?!?!? lots of resoldering required
    int tredBrakeLockL = tredBrakeLock;
    int tredBrakeLockR = tredBrakeLock;
    
    float speedMagnitudeL = 0;
    float speedMagnitudeR = 0;
    NSString *motorDirection_forwardBackward_M1L = @"+";
    NSString *motorDirection_forwardBackward_M2R = @"+";
    NSString *actual_tred_speed_M1L = @"0000";
    NSString *actual_tred_speed_M2R = @"0000";
    
    int actual_speed_M1L = 0;
    int actual_speed_M2R = 0;
    
    ///------- DUPLICATED BLOCK IN ROBSerialBox.m ---------
    
    NSString *deltaText = [textInput stringByReplacingOccurrencesOfString:self.currentIncommingVerbalMessage withString:@""];
    
    if (![self.currentIncommingVerbalMessage isEqualToString:textInput] && ![self.tempTextInput isEqualToString:deltaText])
    {
        
        
        if (![self.tempTextInput isEqualToString:deltaText]) {
            //Only invalidate if the text is updated
            [self.verbalInputTimer invalidate];
            self.verbalInputTimer = nil;
            self.tempTextInput = deltaText;
        }
        
        dispatch_async(dispatch_get_main_queue(), ^(){
            if (self.verbalInputTimer) {
                [self.verbalInputTimer invalidate];
                self.verbalInputTimer = nil;
            }
            self.verbalInputTimer = [NSTimer scheduledTimerWithTimeInterval:0.8 repeats:false block:^(NSTimer *timer){
                if (deltaText != nil && ![deltaText isEqualToString:@""] && ![deltaText isEqualToString:@"(null)"])
                {
                    NSLog(@"heSaid: %@", deltaText);
                    [self.delegate resetSpeechResponseAttentionTimer];
                    [self.delegate inputText:deltaText];
                    [self.delegate clearInputTextMessage];
                    self.currentIncommingVerbalMessage = textInput;
                }
            }];
        });
        
    }
    //-----------------------------------------------------
    
    
    if (touchPadPointL.x > -999 && touchPadPointL.y > -999)
    {
        speedMagnitudeL = sqrt(touchPadPointL.x * touchPadPointL.x + touchPadPointL.y * touchPadPointL.y);
        float angleL = atan(touchPadPointL.y/touchPadPointL.x);
        float actualSpeedL = [self animateLeftToTargetSpeed:speed];
        
        //Set MotorDirection
        motorDirection_forwardBackward_M1L = (touchPadPointL.y > 0 ) ? @"+" : @"-";
        
        //Magnitude is between -0.5 and 0.5 so If we want 255 we have to multiply 0.5 * 2 for speed value
        actual_speed_M1L = (kMaxMovementSpeed*speedMagnitudeL*2)*actualSpeedL/100;
        actual_speed_M1L = (actual_speed_M1L > 255) ? 255 : actual_speed_M1L;
        
        actual_tred_speed_M1L = [NSString stringWithFormat:@"%04d", actual_speed_M1L];
        
        tredBrakeLockL = false;
        //  Animate target_speed to the actual_speed values 0-255
        
        //replace255 with touchPadPointMagnitude --- speed is from 0-100
    }
    
    //Right Tred Code
    
    if (touchPadPointR.x > -999 && touchPadPointR.y > -999)
    {
        speedMagnitudeR = sqrt(touchPadPointR.x * touchPadPointR.x + touchPadPointR.y * touchPadPointR.y);
        
        float angleR = atan(touchPadPointR.y/touchPadPointR.x);
        float actualSpeedR = [self animateRightToTargetSpeed:speed];
        
        //Set MotorDirection
        motorDirection_forwardBackward_M2R = (touchPadPointR.y > 0 ) ? @"+" : @"-";
        
        //Magnitude is between -0.5 and 0.5 so If we want 255 we have to multiply 0.5 * 2 for speed value
        actual_speed_M2R = (kMaxMovementSpeed*speedMagnitudeR*2)*actualSpeedR/100;
        actual_speed_M2R = (actual_speed_M2R > 255) ? 255 : actual_speed_M2R;
        actual_tred_speed_M2R = [NSString stringWithFormat:@"%04d", actual_speed_M2R];
        
        tredBrakeLockR = false;
        //  Animate target_speed to the actual_speed values 0-255
        
        //replace255 with touchPadPointMagnitude --- speed is from 0-100
    }
    
    if (speed_playPause)
    {
        int actual_speed_M1L = (kMaxMovementSpeed)*speed/100;
        int actual_speed_M2R = (kMaxMovementSpeed)*speed/100;
        
        actual_tred_speed_M1L = [NSString stringWithFormat:@"%04d", actual_speed_M1L];
        actual_tred_speed_M2R = [NSString stringWithFormat:@"%04d", actual_speed_M2R];
        
        motorDirection_forwardBackward_M1L = (speed_forward_reverse) ? @"+" : @"-";
        motorDirection_forwardBackward_M2R = (speed_forward_reverse) ? @"+" : @"-";
        
        tredBrakeLockL = false;
        tredBrakeLockR = false;
    }
    
    
    int actual_speed_flipper = 0;
    NSString *flipper_direction = (flipperForwardIsDown) ? @"+" : @"-";
    actual_speed_flipper = (flipperForwardIsDown || flipperBackwardIsDown) ? 255 : 0 ;
    NSString *actual_flipper_speed = [NSString stringWithFormat:@"%04d", actual_speed_flipper];
    
    if (actual_speed_flipper > 0 || flipperRelaxBrake)
        flipperBrakeLock = false;
    
    NSString *lactDirection = (lact1) ? @"-" : @"+";
    NSString *lactSpeed = (lact1 || lact3) ? @"3200" : @"0000";
    
    
    // Arm clearance assumes a fixed base and body. The controller can stop the
    // routine immediately; driving/leaning cannot race its camera inspection.
    if ([ROBArmRoutineCoordinator shared].ownsPhysicalMotion) {
        actual_tred_speed_M1L = @"0000"; actual_tred_speed_M2R = @"0000";
        actual_flipper_speed = @"0000"; lactSpeed = @"0000";
        tredBrakeLockL = YES; tredBrakeLockR = YES; flipperBrakeLock = YES;
    }
    NSString *base_command = [NSString stringWithFormat:@"~+000%i,%@%@,+000%i,%@%@,+000%i,%@%@,%@%@", (int)tredBrakeLockL,
                              motorDirection_forwardBackward_M1L, actual_tred_speed_M1L, (int)tredBrakeLockR, motorDirection_forwardBackward_M2R,
                              actual_tred_speed_M2R, (int)flipperBrakeLock, flipper_direction, actual_flipper_speed, lactDirection, lactSpeed];
    
    [self writeString:base_command serialFileDescriptor:serialFileDescriptor_base];
}


- (void) torso_controllerPassthrough_head_pan:(NSString *)head_pan
                                    head_tilt:(NSString *)head_tilt
                           head_upperNeckTilt:(NSString *)head_upperNeckTilt
                           arm_R_shoulder_pan:(NSString *)arm_R_shoulder_pan
                          arm_R_shoulder_tilt:(NSString *)arm_R_shoulder_tilt
                              arm_R_elbow_pan:(NSString *)arm_R_elbow_pan
                             arm_R_elbow_tilt:(NSString *)arm_R_elbow_tilt
                              arm_R_wrist_pan:(NSString *)arm_R_wrist_pan
                             arm_R_wrist_tilt:(NSString *)arm_R_wrist_tilt
                                arm_R_gripper:(NSString *)arm_R_gripper
                           arm_L_shoulder_pan:(NSString *)arm_L_shoulder_pan
                          arm_L_shoulder_tilt:(NSString *)arm_L_shoulder_tilt
                              arm_L_elbow_pan:(NSString *)arm_L_elbow_pan
                             arm_L_elbow_tilt:(NSString *)arm_L_elbow_tilt
                              arm_L_wrist_pan:(NSString *)arm_L_wrist_pan
                             arm_L_wrist_tilt:(NSString *)arm_L_wrist_tilt
                                arm_L_gripper:(NSString *)arm_L_gripper
                            operatorInitiated:(BOOL)operatorInitiated
                   lowerTiltOperatorInitiated:(BOOL)lowerTiltOperatorInitiated

{
    if (operatorInitiated && [ROBAnimationPlayback shared].isRunning) [[ROBAnimationPlayback shared] stopWithReason:@"Manual Maestro control took over"];
    //---
    //7790 max for upperNeckTilt, 4300 min for uppperNeckTilt
    //7675 max for headTilt, 4375 max for the headTilt

    if (!self.maestroConnectionValid) return;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (operatorInitiated) {
        self.personTrackingUprightTransitionActive = NO;
        self.personTrackingUprightAdvanceScheduled = NO;
        self.personTrackingUprightGeneration += 1;
        [self cancelPersonTrackingPostureSequence];
        self.manualNeckOverrideUntil = now + kROBNeckManualOverrideSeconds;
        self.gestureNeckAuthorityUntil = 0;
        self.torsoNeckAuthorityRequiresOperatorAction = NO;
    }
    [self refreshPersonTrackingUprightTransitionAtTime:now];
    BOOL gestureOwnsNeck = !operatorInitiated
        && now >= self.manualNeckOverrideUntil
        && now < self.gestureNeckAuthorityUntil;
    BOOL visionOwnsNeck = !operatorInitiated
        && !gestureOwnsNeck
        && now >= self.manualNeckOverrideUntil
        && now < self.visionNeckAuthorityUntil;
    BOOL torsoMayResumeNeck = operatorInitiated
        || !self.torsoNeckAuthorityRequiresOperatorAction;
    BOOL reviewedCameraOwnsNeck = !operatorInitiated && now < self.reviewedCameraPanHoldUntil;
    BOOL servoControlOwnsNeck = !operatorInitiated
        && [self.neckCommandSource isEqualToString:kROBServoControlSource]
        && now < self.manualNeckOverrideUntil;
    BOOL routineOwnsNeck = !operatorInitiated
        && [ROBArmRoutineCoordinator shared].ownsPhysicalMotion;
    BOOL followClearanceOwnsNeck = !operatorInitiated
        && [self.neckCommandSource
            isEqualToString:kROBFollowTrackingClearanceSource]
        && !self.personFollowTrackingPrepared;
    BOOL personTrackingUprightOwnsNeck = !operatorInitiated
        && [self.neckCommandSource
            isEqualToString:kROBPersonTrackingUprightSource]
        && self.personTrackingUprightTransitionActive;
    BOOL personTrackingPostureOwnsNeck = !operatorInitiated
        && [self.neckCommandSource
            isEqualToString:kROBPersonTrackingPostureSource]
        && self.personTrackingPostureSequenceActive;
    // A centering correction is already on the wire. Its mirrored sliders are
    // presentation only; a passive render must not become a second producer.
    BOOL personCenteringOwnsNeck = !operatorInitiated
        && [self.neckCommandSource isEqualToString:kROBPersonTrackingCenteringSource];
    if (!routineOwnsNeck
        && !reviewedCameraOwnsNeck
        && !servoControlOwnsNeck
        && !gestureOwnsNeck
        && !visionOwnsNeck
        && !followClearanceOwnsNeck
        && !personTrackingUprightOwnsNeck
        && !personTrackingPostureOwnsNeck
        && !personCenteringOwnsNeck
        && torsoMayResumeNeck) {
        NSString *source = (operatorInitiated || now < self.manualNeckOverrideUntil)
            ? @"Torso manual"
            : @"Torso tracking";
        [self applySafeNeckPanTarget:[head_pan intValue]
                    lowerTiltTarget:[head_tilt intValue]
                  desiredUpperTarget:[head_upperNeckTilt intValue]
                        includeLower:YES
       allowSupervisedLowerRecovery:lowerTiltOperatorInitiated
                              source:source];
    }

    NSMutableDictionary *servoSnapshot = [NSMutableDictionary dictionaryWithDictionary:self.animationMaestroValues ?: @{}];
    NSDictionary *demand = @{@"maestro.4":@([arm_L_elbow_pan intValue]),@"maestro.5":@([arm_R_elbow_pan intValue]),
        @"maestro.10":@([arm_R_wrist_tilt intValue]),@"maestro.11":@([arm_R_gripper intValue]),
        @"maestro.12":@([arm_L_shoulder_pan intValue]),@"maestro.13":@([arm_L_shoulder_tilt intValue]),
        @"maestro.14":@([arm_L_elbow_tilt intValue]),@"maestro.15":@([arm_L_wrist_pan intValue]),
        @"maestro.16":@([arm_L_wrist_tilt intValue]),@"maestro.17":@([arm_L_gripper intValue])};
    for (NSString *key in demand) {
        if ([demand[key] intValue] >= 4000 && [demand[key] intValue] <= 8000) servoSnapshot[key] = demand[key];
        else [servoSnapshot removeObjectForKey:key];
    }
    self.animationMaestroValues = servoSnapshot;
    [self sendMaestroTarget:[arm_L_elbow_pan intValue] channel:4];
    [self sendMaestroTarget:[arm_R_elbow_pan intValue] channel:5];

    // Channel 6 is exclusively owned by ROBBubbleRuntime; no timer bypass.
    // Channel 7 is exclusively owned by ROBBubbleRuntime; no timer bypass.
    // Channel 8 is exclusively owned by ROBBubbleRuntime; no timer bypass.
    // Channel 9 is exclusively owned by ROBBubbleRuntime; no timer bypass.
    [self sendMaestroTarget:[arm_R_wrist_tilt intValue] channel:10];
    [self sendMaestroTarget:[arm_R_gripper intValue] channel:11];
    [self sendMaestroTarget:[arm_L_shoulder_pan intValue] channel:12];
    [self sendMaestroTarget:[arm_L_shoulder_tilt intValue] channel:13];
    [self sendMaestroTarget:[arm_L_elbow_tilt intValue] channel:14];
    [self sendMaestroTarget:[arm_L_wrist_pan intValue] channel:15];
    [self sendMaestroTarget:[arm_L_wrist_tilt intValue] channel:16];
    [self sendMaestroTarget:[arm_L_gripper intValue] channel:17];
    
}

- (int)visionUpperNeutralTargetForLowerTarget:(int)lowerTarget
                                 configuration:(ROBNeckSafetyConfig)configuration
{
    const int uprightLower = ROBNeckSafetyUprightLowerTarget;
    const int uprightUpper = MAX(
        configuration.upperMinimumTarget,
        MIN(configuration.upperMaximumTarget,
            ROBNeckSafetyUprightUpperTarget)
    );
    ROBServoCameraPosition *leanForward = [[ROBServoControlStore shared]
        cameraPositionNamed:@"lean_forward"];
    if (leanForward == nil
        || leanForward.lowerTarget == uprightLower
        || leanForward.lowerTarget < configuration.lowerMinimumTarget
        || leanForward.lowerTarget > configuration.lowerMaximumTarget
        || leanForward.upperTarget < configuration.upperMinimumTarget
        || leanForward.upperTarget > configuration.upperMaximumTarget) {
        return uprightUpper;
    }

    // The camera mount needs a different raw upper target when the lower neck
    // leans forward. Blend between the two reviewed poses so lower-neck motion
    // cannot switch the camera neutral abruptly at a posture threshold.
    int32_t interpolatedUpper = uprightUpper;
    if (!ROBNeckSafetyInterpolateUpperTargetForLowerTarget(
            lowerTarget,
            uprightLower,
            uprightUpper,
            (int32_t)leanForward.lowerTarget,
            (int32_t)leanForward.upperTarget,
            configuration.upperMinimumTarget,
            configuration.upperMaximumTarget,
            &interpolatedUpper
        )) {
        return uprightUpper;
    }
    return (int)interpolatedUpper;
}

- (void)applyVisionNeckPan:(float)pan tilt:(float)tilt
{
    if (!isfinite(pan)
        || !isfinite(tilt)
        || !self.maestroConnectionValid
        || !self.neckSafetyCalibrationConfirmed
        || !self.neckCommandStateKnown
        || self.personTrackingPostureSequenceActive
        || self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff) {
        return;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now < self.manualNeckOverrideUntil
        || now < self.gestureNeckAuthorityUntil) {
        return;
    }
    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    int postureUpperNeutral = [self
        visionUpperNeutralTargetForLowerTarget:
            (int)self.commandedLowerNeckTiltTarget
        configuration:configuration];
    BOOL acquiringVisionAuthority = now >= self.visionNeckAuthorityUntil;
    if (acquiringVisionAuthority) {
        self.lastVisionNeckPanTarget = self.commandedNeckPanTarget != ROBNeckSafetyTargetOff
            ? (int)self.commandedNeckPanTarget
            : configuration.panCenterTarget;
        if (self.lastDesiredUpperNeckTargetIsKnown) {
            self.lastVisionNeckTiltTarget = self.lastDesiredUpperNeckTarget;
        } else if (self.commandedUpperNeckTiltTarget != ROBNeckSafetyTargetOff) {
            self.lastVisionNeckTiltTarget = (int)self.commandedUpperNeckTiltTarget;
        } else {
            self.lastVisionNeckTiltTarget = postureUpperNeutral;
        }
    }
    self.visionNeckAuthorityUntil = now + kROBNeckVisionAuthoritySeconds;
    self.torsoNeckAuthorityRequiresOperatorAction = YES;
    // Normalized Vision Pro demands are converted only here, behind Cerebro's
    // fresh-master-controller gate. Channel 0 is neck pan and channel 2 is the
    // upper camera tilt used by the existing face tracker.
    float boundedPan = MAX(-1.0f, MIN(1.0f, pan));
    float boundedTilt = MAX(-1.0f, MIN(1.0f, tilt));
    int32_t requestedPanTarget = configuration.panCenterTarget;
    double requestedPanDegrees = boundedPan
        * ROBNeckSafetyFullPanDegrees(&configuration);
    if (!ROBNeckSafetyPanDegreesToTarget(
            &configuration,
            requestedPanDegrees,
            &requestedPanTarget
        )) {
        return;
    }
    int requestedPan = requestedPanTarget;
    double postureUpper = (double)postureUpperNeutral;
    double tiltTargetSpan = boundedTilt >= 0.0f
        ? postureUpper - (double)configuration.upperMinimumTarget
        : (double)configuration.upperMaximumTarget - postureUpper;
    int requestedTilt = (int)lround(
        postureUpper - (double)boundedTilt * tiltTargetSpan
    );
    // renderController runs at 10 Hz. Limit each accepted step so a tracking
    // discontinuity or rapid head turn cannot command a full-range servo jump.
    int maximumStep = 80;
    int panDelta = MAX(-maximumStep, MIN(maximumStep, requestedPan - self.lastVisionNeckPanTarget));
    int tiltDelta = MAX(-maximumStep, MIN(maximumStep, requestedTilt - self.lastVisionNeckTiltTarget));
    self.lastVisionNeckPanTarget += panDelta;
    self.lastVisionNeckTiltTarget += tiltDelta;
    [self applySafeNeckPanTarget:self.lastVisionNeckPanTarget
                lowerTiltTarget:ROBNeckSafetyTargetOff
              desiredUpperTarget:self.lastVisionNeckTiltTarget
                    includeLower:NO
   allowSupervisedLowerRecovery:NO
                          source:@"Vision controller"];
    // Keep Vision's slew baseline at the applied safe pan target. If the
    // lower neck later clears the arms, pan expands at the existing 80-target
    // step instead of jumping from the edge of the restricted envelope.
    if (self.commandedNeckPanTarget != ROBNeckSafetyTargetOff) {
        self.lastVisionNeckPanTarget = (int)self.commandedNeckPanTarget;
    }
}

- (BOOL)prepareNeckForPersonFollow
{
    if (![NSThread isMainThread]
        || !self.maestroConnectionValid
        || !self.neckCommandStateKnown
        || self.commandedNeckPanTarget == ROBNeckSafetyTargetOff
        || self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff
        || self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff) {
        self.personFollowTrackingPrepared = NO;
        self.neckCommandSafetyStatus =
            @"Follow tracking pose is waiting for a connected, known active neck state.";
        return NO;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.personTrackingPostureSequenceActive) {
        [self cancelPersonTrackingPostureSequence];
    }
    if (now < self.manualNeckOverrideUntil || now < self.gestureNeckAuthorityUntil) {
        self.personFollowTrackingPrepared = NO;
        self.neckCommandSafetyStatus =
            @"Follow tracking pose is waiting for the current manual or gesture neck lease to end.";
        return NO;
    }

    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    int lowerReference = (int)lround(
        ROBNeckSafetyReferenceLowerTarget(&configuration)
    );
    [self refreshSettledNeckEnvelopeAtTime:now];
    BOOL lowerCommandIsTrackingUpright =
        self.commandedLowerNeckTiltTarget == lowerReference;
    BOOL lowerCommandHasFullClearance =
        ROBNeckSafetyLowerTargetHasFullPanClearance(
            &configuration,
            (int)self.commandedLowerNeckTiltTarget
        );
    BOOL upperCommandIsInTrackingBand =
        self.commandedUpperNeckTiltTarget
            >= ROBPersonTrackingMinimumUpperTarget
        && self.commandedUpperNeckTiltTarget
            <= ROBPersonTrackingMaximumUpperTarget;
    BOOL trackingPoseIsStructurallyReady = lowerCommandIsTrackingUpright
        && lowerCommandHasFullClearance
        && upperCommandIsInTrackingBand
        && self.panEnvelopeLowerTargetIsKnown
        && self.panEnvelopeLowerTarget == self.commandedLowerNeckTiltTarget
        && self.pendingPanEnvelopeLowerTarget == ROBNeckSafetyTargetOff;
    if (!trackingPoseIsStructurallyReady) {
        self.personFollowTrackingPrepared = NO;
    }
    BOOL fullPanEnvelopeIsSettled = trackingPoseIsStructurallyReady
        && (self.personFollowTrackingPrepared
            || (now >= self.commandedLowerNeckTargetReadyAt
                && now >= self.commandedUpperNeckTargetReadyAt));
    if (fullPanEnvelopeIsSettled) {
        self.personFollowTrackingPrepared = YES;
        return YES;
    }

    // The policy may first recenter pan, then move lower tilt, then settle.
    // Repeated calls are intentional and remain fully mediated by the shared
    // collision gateway. This exact reviewed P-center/L-6011/U-7375 tuple
    // establishes tracking clearance and restores the camera-specific neutral
    // used before recognized-face tracking joined this gateway. No arbitrary
    // automatic lower demand receives that authority.
    int upperTarget = ROBPersonTrackingNeutralUpperTarget;
    ROBNeckCommandDisposition disposition = [self
        applySafeNeckPanTarget:configuration.panCenterTarget
        lowerTiltTarget:lowerReference
        desiredUpperTarget:upperTarget
        includeLower:YES
        allowSupervisedLowerRecovery:NO
        source:kROBFollowTrackingClearanceSource];
    if (disposition == ROBNeckCommandDispositionRejected) {
        return NO;
    }
    [self refreshSettledNeckEnvelopeAtTime:now];
    lowerCommandIsTrackingUpright =
        self.commandedLowerNeckTiltTarget == lowerReference;
    lowerCommandHasFullClearance = ROBNeckSafetyLowerTargetHasFullPanClearance(
        &configuration,
        (int)self.commandedLowerNeckTiltTarget
    );
    upperCommandIsInTrackingBand =
        self.commandedUpperNeckTiltTarget
            >= ROBPersonTrackingMinimumUpperTarget
        && self.commandedUpperNeckTiltTarget
            <= ROBPersonTrackingMaximumUpperTarget;
    trackingPoseIsStructurallyReady = lowerCommandIsTrackingUpright
        && lowerCommandHasFullClearance
        && upperCommandIsInTrackingBand
        && self.panEnvelopeLowerTargetIsKnown
        && self.panEnvelopeLowerTarget == self.commandedLowerNeckTiltTarget
        && self.pendingPanEnvelopeLowerTarget == ROBNeckSafetyTargetOff;
    fullPanEnvelopeIsSettled = trackingPoseIsStructurallyReady
        && now >= self.commandedLowerNeckTargetReadyAt
        && now >= self.commandedUpperNeckTargetReadyAt;
    if (fullPanEnvelopeIsSettled) {
        self.personFollowTrackingPrepared = YES;
    }
    if (!fullPanEnvelopeIsSettled) {
        self.neckCommandSource = @"Follow tracking clearance";
        self.neckCommandSafetyStatus =
            @"TRACKING WAIT: CENTER PAN FIRST, THEN SETTLE UPRIGHT LOWER 6011 AND CAMERA BEFORE FULL PAN";
    }
    return fullPanEnvelopeIsSettled;
}

- (BOOL)prepareNeckForArmInspection
{
    return [self prepareNeckForArmInspectionWithPanDegrees:0];
}

- (BOOL)isNeckReadyForArmInspectionWithPanDegrees:(double)panDegrees
{
    return [self isNeckReadyForArmViewWithPanDegrees:panDegrees upperTarget:5650];
}

- (BOOL)prepareNeckForArmInspectionWithPanDegrees:(double)panDegrees
{
    return [self stageNeckForArmViewWithPanDegrees:panDegrees upperTarget:5650];
}

- (BOOL)prepareNeckForArmInteraction
{
    return [self stageNeckForArmViewWithPanDegrees:0 upperTarget:ROBNeckSafetyArmInteractionUpperTarget];
}

- (BOOL)isNeckReadyForArmInteraction
{
    return [self isNeckReadyForArmViewWithPanDegrees:0 upperTarget:ROBNeckSafetyArmInteractionUpperTarget];
}

- (BOOL)isNeckReadyForWorkspaceSearchWithPanDegrees:(double)panDegrees upperTarget:(NSInteger)upperTarget
{
    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    int32_t panTarget = ROBNeckSafetyTargetOff;
    return NSThread.isMainThread && self.maestroConnectionValid && self.neckCommandStateKnown &&
        isfinite(panDegrees) && fabs(panDegrees) <= 70 && upperTarget >= 5300 && upperTarget <= 7500 &&
        ROBNeckSafetyPanDegreesToTarget(&configuration, panDegrees, &panTarget) &&
        self.commandedNeckPanTarget == panTarget &&
        self.commandedLowerNeckTiltTarget >= configuration.lowerMinimumTarget &&
        self.commandedLowerNeckTiltTarget <= configuration.lowerMaximumTarget &&
        self.commandedUpperNeckTiltTarget == upperTarget &&
        NSProcessInfo.processInfo.systemUptime >= self.neckCommandReadyAtUptime;
}

- (BOOL)prepareNeckForWorkspaceSearchWithPanDegrees:(double)panDegrees upperTarget:(NSInteger)upperTarget
{
    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    int32_t panTarget = ROBNeckSafetyTargetOff;
    if (!NSThread.isMainThread || !self.maestroConnectionValid || !self.neckCommandStateKnown ||
        !isfinite(panDegrees) || fabs(panDegrees) > 70 || upperTarget < 5300 || upperTarget > 7500 ||
        !ROBNeckSafetyPanDegreesToTarget(&configuration, panDegrees, &panTarget) ||
        self.commandedNeckPanTarget == ROBNeckSafetyTargetOff ||
        self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff ||
        self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff) { return NO; }
    if ([self isNeckReadyForWorkspaceSearchWithPanDegrees:panDegrees upperTarget:upperTarget]) { return YES; }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now < self.manualNeckOverrideUntil || now < self.gestureNeckAuthorityUntil ||
        now < self.visionNeckAuthorityUntil) { return NO; }
    self.torsoNeckAuthorityRequiresOperatorAction = YES;
    // Retain the operator's lower-neck viewpoint, including a forward lean
    // over the shoulder. Search owns pan/upper only; the existing envelope,
    // ramps and readiness checks still apply at this actual lower target.
    (void)[self applySafeNeckPanTarget:panTarget lowerTiltTarget:(int)self.commandedLowerNeckTiltTarget
                  desiredUpperTarget:(int)upperTarget includeLower:NO
       allowSupervisedLowerRecovery:NO source:@"Local workspace search"];
    return [self isNeckReadyForWorkspaceSearchWithPanDegrees:panDegrees upperTarget:upperTarget];
}

- (BOOL)isNeckReadyForArmViewWithPanDegrees:(double)panDegrees upperTarget:(int32_t)upperTarget
{
    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    int32_t target = ROBNeckSafetyTargetOff;
    return NSThread.isMainThread && self.maestroConnectionValid && self.neckCommandStateKnown &&
        (upperTarget == 5650 || upperTarget == ROBNeckSafetyArmInteractionUpperTarget) &&
        isfinite(panDegrees) && fabs(panDegrees) <= 10 &&
        ROBNeckSafetyPanDegreesToTarget(&configuration, panDegrees, &target) &&
        self.commandedNeckPanTarget == target && self.commandedLowerNeckTiltTarget == 6011 &&
        self.commandedUpperNeckTiltTarget == upperTarget &&
        NSProcessInfo.processInfo.systemUptime >= self.neckCommandReadyAtUptime;
}

- (BOOL)stageNeckForArmViewWithPanDegrees:(double)panDegrees upperTarget:(int32_t)upperTarget
{
    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    int32_t panTarget = ROBNeckSafetyTargetOff;
    if (!NSThread.isMainThread || !self.maestroConnectionValid || !self.neckCommandStateKnown ||
        (upperTarget != 5650 && upperTarget != ROBNeckSafetyArmInteractionUpperTarget) ||
        !isfinite(panDegrees) || fabs(panDegrees) > 10 ||
        !ROBNeckSafetyPanDegreesToTarget(&configuration, panDegrees, &panTarget) ||
        self.commandedNeckPanTarget == ROBNeckSafetyTargetOff ||
        self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff ||
        self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff) { return NO; }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.commandedLowerNeckTiltTarget == 6011 && self.commandedUpperNeckTiltTarget == upperTarget &&
        self.commandedNeckPanTarget == panTarget) {
        return [self isNeckReadyForArmViewWithPanDegrees:panDegrees upperTarget:upperTarget];
    }
    if (now < self.manualNeckOverrideUntil || now < self.gestureNeckAuthorityUntil ||
        now < self.visionNeckAuthorityUntil) { return NO; }
    // Keep passive torso renders from restoring their old camera slider value
    // between staging and inspection. An explicit manual action still wins.
    self.torsoNeckAuthorityRequiresOperatorAction = YES;
    // Reuse the existing exact upright/full-clearance staging, with its
    // center-first, lower-dependent envelope and command-space settle checks.
    // No new lower-neck recovery exception is added for arm startup.
    if (![self prepareNeckForPersonFollow]) { return NO; }
    (void)[self applySafeNeckPanTarget:panTarget
                     lowerTiltTarget:(int)self.commandedLowerNeckTiltTarget
                   desiredUpperTarget:upperTarget
                         includeLower:NO
        allowSupervisedLowerRecovery:NO
                              source:upperTarget == ROBNeckSafetyArmInteractionUpperTarget ? @"Arm interaction camera" : @"Arm inspection camera"];
    return [self isNeckReadyForArmViewWithPanDegrees:panDegrees upperTarget:upperTarget];
}

- (ROBNeckCommandDisposition)requestNeckGesturePanDegrees:(double)panDegrees
                                      lowerTiltRawTarget:(NSInteger)lowerTiltRawTarget
                                     cameraTiltRawTarget:(NSInteger)cameraTiltRawTarget
                                           leaseDuration:(NSTimeInterval)leaseDuration
                                                   source:(NSString *)source
{
    ROBNeckSafetyConfig configuration = [self neckSafetyConfiguration];
    if (![NSThread isMainThread]
        || !self.maestroConnectionValid
        || !self.neckSafetyCalibrationConfirmed
        || !self.neckCommandStateKnown
        || self.commandedNeckPanTarget == ROBNeckSafetyTargetOff
        || self.commandedLowerNeckTiltTarget == ROBNeckSafetyTargetOff
        || self.commandedUpperNeckTiltTarget == ROBNeckSafetyTargetOff
        || !isfinite(panDegrees)
        || !isfinite(leaseDuration)
        || leaseDuration < 0.1
        || leaseDuration > 2.0
        || source.length == 0
        || lowerTiltRawTarget < configuration.lowerMinimumTarget
        || lowerTiltRawTarget > configuration.lowerMaximumTarget
        || cameraTiltRawTarget < configuration.upperMinimumTarget
        || cameraTiltRawTarget > configuration.upperMaximumTarget) {
        self.neckCommandSafetyStatus =
            @"Gesture request rejected: connection, calibration, thread, target, or lease is invalid.";
        return ROBNeckCommandDispositionRejected;
    }

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now < self.manualNeckOverrideUntil) {
        self.neckCommandSafetyStatus = @"Gesture request rejected: manual neck control owns the lease.";
        return ROBNeckCommandDispositionRejected;
    }
    if (self.personTrackingPostureSequenceActive) {
        [self cancelPersonTrackingPostureSequence];
    }

    int32_t panTarget = ROBNeckSafetyTargetOff;
    if (!ROBNeckSafetyPanDegreesToTarget(&configuration, panDegrees, &panTarget)) {
        self.neckCommandSafetyStatus = @"Gesture request rejected: pan angle is outside calibration.";
        return ROBNeckCommandDispositionRejected;
    }

    self.visionNeckAuthorityUntil = 0;
    self.gestureNeckAuthorityUntil = now + leaseDuration;
    self.torsoNeckAuthorityRequiresOperatorAction = YES;
    NSString *commandSource = [@"Gesture: " stringByAppendingString:source];
    ROBNeckCommandDisposition disposition = [self
        applySafeNeckPanTarget:panTarget
        lowerTiltTarget:(int)lowerTiltRawTarget
        desiredUpperTarget:(int)cameraTiltRawTarget
        includeLower:YES
        allowSupervisedLowerRecovery:NO
        source:commandSource];
    if (disposition == ROBNeckCommandDispositionRejected) {
        self.gestureNeckAuthorityUntil = 0;
    }
    return disposition;
}

- (void)cancelNeckGestureAuthority
{
    self.gestureNeckAuthorityUntil = 0;
    self.torsoNeckAuthorityRequiresOperatorAction = YES;
    self.neckCommandSafetyStatus =
        @"Gesture authority released; holding the last commanded targets.";
}

- (void)applyVisionGrippersActive:(BOOL)active leftClosed:(BOOL)leftClosed rightClosed:(BOOL)rightClosed
{
    if (!active) {
        // Preserve the legacy controller-view edge semantics. This compatibility
        // route is render-only and never owns or commands a physical gripper.
        self.visionGripperStateIsKnown = NO;
        return;
    }
    BOOL updateLeft = !self.visionGripperStateIsKnown
        || leftClosed != self.lastVisionLeftGripperClosed;
    BOOL updateRight = !self.visionGripperStateIsKnown
        || rightClosed != self.lastVisionRightGripperClosed;
    self.visionGripperStateIsKnown = YES;
    self.lastVisionLeftGripperClosed = leftClosed;
    self.lastVisionRightGripperClosed = rightClosed;

    // Legacy snapshots remain available to the renderer for visual
    // compatibility only. Physical gripper control is exclusively owned by
    // the typed rob-gripper-control/1 path, which enforces its session,
    // sequence, lease, and dead-man requirements before reaching the gateway.
    if (updateLeft || updateRight) {
        NSLog(@"Legacy Vision gripper compatibility state updated (left=%@, right=%@); no actuator command was sent.",
              leftClosed ? @"closed" : @"open",
              rightClosed ? @"closed" : @"open");
    }
}

- (void)applyVisionTorsoActive:(BOOL)active rotation:(float)rotation
{
    [[ROBTorsoControlCenter shared] setRemoteActive:active rotation:rotation];
}

- (IBAction)forward:(id)sender
{
    [self writeString:@"~+0000,+0100,+0000,+0100,+0000,+0000,+0000" serialFileDescriptor:serialFileDescriptor_base];
}

- (IBAction)backward:(id)sender
{
    [self writeString:@"~+0000,-0100,+0000,-0100,+0000,+0000,+0000" serialFileDescriptor:serialFileDescriptor_base];
}

- (IBAction)left:(id)sender
{
    [self writeString:@"~+0000,-0100,+0000,+0100,+0000,+0000,+0000" serialFileDescriptor:serialFileDescriptor_base];
}

- (IBAction)right:(id)sender
{
    [self writeString:@"~+0000,+0100,+0000,-0100,+0000,+0000,+0000" serialFileDescriptor:serialFileDescriptor_base];
}


- (IBAction)flipperForwardPush:(id)sender
{
    [self writeString:@"~+0000,+0000,+0000,+0000,+0000,+0255,+0000" serialFileDescriptor:serialFileDescriptor_base];
}


- (IBAction)flipperBackwardPush:(id)sender
{
    [self writeString:@"~+0000,+0000,+0000,+0000,+0000,-0255,+0000" serialFileDescriptor:serialFileDescriptor_base];
}


- (IBAction)leanforward:(id)sender
{
    [self writeString:@"~+0000,+0000,+0000,+0000,+0000,+0000,+3200" serialFileDescriptor:serialFileDescriptor_base];
}

- (IBAction)leanback:(id)sender
{
    [self writeString:@"~+0000,+0000,+0000,+0000,+0000,+0000,-3200" serialFileDescriptor:serialFileDescriptor_base];
}

- (IBAction)speedSliderAction:(id)sender
{
    //we need to control a local speed value that is going to compete with the controller. who overrides who?
}

static BOOL ROBTicSerialNumberIsValid(NSString *serialNumber)
{
    if (serialNumber.length == 0 || serialNumber.length > 64) return NO;
    NSCharacterSet *invalidCharacters =
        NSCharacterSet.alphanumericCharacterSet.invertedSet;
    return [serialNumber rangeOfCharacterFromSet:invalidCharacters].location
        == NSNotFound;
}

static NSArray<NSString *> *ROBTicSerialNumbersFromListOutput(NSString *output)
{
    NSMutableOrderedSet<NSString *> *serialNumbers = [NSMutableOrderedSet
        orderedSet];
    [output enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
        NSRange separator = [line rangeOfString:@","];
        if (separator.location == NSNotFound) return;
        NSString *serialNumber = [[line substringToIndex:separator.location]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *description = [line substringFromIndex:NSMaxRange(separator)];
        BOOL isTic = [description rangeOfString:@"Tic"
                                       options:NSCaseInsensitiveSearch].location
            != NSNotFound;
        if (isTic && ROBTicSerialNumberIsValid(serialNumber)) {
            [serialNumbers addObject:serialNumber];
        }
    }];
    return serialNumbers.array;
}

- (NSString *)ticcmdExecutablePath
{
    NSString *selection = ROBTicCommandConfiguration.executablePath;
    NSString *ticcmdPath = [[selection stringByExpandingTildeInPath] stringByStandardizingPath];
    return [[NSFileManager defaultManager] isExecutableFileAtPath:ticcmdPath]
        ? ticcmdPath
        : nil;
}

- (BOOL)runReadOnlyTiccmdAtPath:(NSString *)ticcmdPath
                      arguments:(NSArray<NSString *> *)arguments
                         output:(NSString **)output
{
    NSTask *ticcmd = [[NSTask alloc] init];
    ticcmd.executableURL = [NSURL fileURLWithPath:ticcmdPath];
    ticcmd.arguments = arguments;
    NSPipe *pipe = [NSPipe pipe];
    ticcmd.standardOutput = pipe;
    ticcmd.standardError = pipe;

    NSError *launchError = nil;
    if (!ROBLaunchTaskSafely(ticcmd, &launchError)) {
        NSLog(@"Pololu ticcmd discovery could not start: %@",
              launchError.localizedDescription);
        if (output != NULL) *output = @"";
        return NO;
    }
    NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
    [ticcmd waitUntilExit];
    NSString *captured = [[NSString alloc]
        initWithData:data
            encoding:NSUTF8StringEncoding] ?: @"";
    if (output != NULL) *output = captured;
    return ticcmd.terminationStatus == 0;
}

- (void)refreshTicControllerSelection
{
    NSString *ticcmdPath = [self ticcmdExecutablePath];
    if (ticcmdPath.length == 0) {
        NSLog(@"Pololu ticcmd is unavailable. Install the Pololu Tic software or set %@.",
              kROBTiccmdExecutablePathDefaultsKey);
        return;
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSString *savedSerial = [defaults
            stringForKey:kROBLastVerifiedTicSerialNumberDefaultsKey];
        NSString *statusOutput = nil;
        if (ROBTicSerialNumberIsValid(savedSerial)
            && [self runReadOnlyTiccmdAtPath:ticcmdPath
                                  arguments:@[@"-d", savedSerial, @"--status"]
                                     output:&statusOutput]) {
            NSLog(@"Pololu Tic stepper controller %@ verified first from saved selection.",
                  savedSerial);
            return;
        }

        NSString *listOutput = nil;
        if (![self runReadOnlyTiccmdAtPath:ticcmdPath
                                arguments:@[@"--list"]
                                   output:&listOutput]) {
            NSLog(@"Pololu Tic controller discovery failed: %@", listOutput ?: @"");
            return;
        }
        NSArray<NSString *> *serialNumbers =
            ROBTicSerialNumbersFromListOutput(listOutput);
        if (serialNumbers.count == 1) {
            NSString *verifiedSerial = serialNumbers.firstObject;
            [defaults setObject:verifiedSerial
                         forKey:kROBLastVerifiedTicSerialNumberDefaultsKey];
            NSLog(@"Pololu Tic stepper controller %@ discovered and remembered.",
                  verifiedSerial);
        } else if (serialNumbers.count > 1) {
            NSLog(@"Multiple Pololu Tic controllers were found; retaining the prior explicit selection.");
        } else {
            NSLog(@"No Pololu Tic stepper controller was detected; retaining the prior selection for retry.");
        }
    });
}



- (IBAction)waistRotationResetAction:(id)sender
{
    // Re-acquire camera evidence. Never reset the Tic or invent a motor zero.
    [[ROBTorsoControlCenter shared] reobserve];
}

- (IBAction)waistRotationSliderAction:(NSSlider *)sender
{
    BOOL held = [sender isKindOfClass:[ROBTorsoVelocitySlider class]]
        && ((ROBTorsoVelocitySlider *)sender).isHeld;
    [[ROBTorsoControlCenter shared] setLever:sender.doubleValue held:held];
}

- (IBAction)exitSafeStartWaistRotationToggle:(id)sender
{
    [[ROBTorsoControlCenter shared] showControls:sender];
}

- (IBAction)energizeToggle:(id)sender
{
    [[ROBTorsoControlCenter shared] energize];
}

- (void)performSSHpassOperation:(NSString *)operation block:(dispatch_block_t)block
{
    ROBSystemDependencyManager *manager = [ROBSystemDependencyManager sharedManager];
    if (manager.sshpassPath.length == 0) {
        NSString *managerName = ROBSystemPackageManagerDisplayName(manager.preferredPackageManager);
        NSError *error = [NSError errorWithDomain:ROBSystemDependencyErrorDomain
                                             code:ROBSystemDependencyErrorToolUnavailable
                                         userInfo:@{
            NSLocalizedDescriptionKey: @"sshpass is not installed.",
            NSLocalizedRecoverySuggestionErrorKey: [NSString stringWithFormat:
                @"Open Cerebro Settings and explicitly install sshpass with %@.", managerName]
        }];
        [self reportSSHpassError:error operation:operation];
        return;
    }
    block();
}

- (BOOL)launchSSHpassTask:(NSTask *)task operation:(NSString *)operation
{
    NSError *error = nil;
    if (![[ROBSystemDependencyManager sharedManager] launchSSHpassTask:task
                                                              password:@"a"
                                                                 error:&error]) {
        [self reportSSHpassError:error operation:operation];
        return NO;
    }
    return YES;
}

- (void)reportSSHpassError:(NSError *)error operation:(NSString *)operation
{
    NSString *suggestion = error.userInfo[NSLocalizedRecoverySuggestionErrorKey];
    NSString *message = suggestion.length > 0
        ? [NSString stringWithFormat:@"%@ unavailable: %@ %@\n",
            operation,
            error.localizedDescription ?: @"unknown SSH error",
            suggestion]
        : [NSString stringWithFormat:@"%@ unavailable: %@\n",
            operation,
            error.localizedDescription ?: @"unknown SSH error"];
    NSLog(@"%@", [message stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]]);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.amberMasterCoreOutput_R11 != nil) {
            ROBAppendArmConsole(self.amberMasterCoreOutput_R11, message);
        }
        if (self.amberMasterCoreOutput_L10 != nil) {
            ROBAppendArmConsole(self.amberMasterCoreOutput_L10, message);
        }
    });
}

#pragma mark - R11 actions

- (IBAction) sshIntoAmberMasterAndRunTail_R11:(id)sender {
    if (self.sshTask_R11_log.isRunning) {
        return;
    }
    [self performSSHpassOperation:@"R11 log connection" block:^{
        [self startSSHIntoAmberMasterAndRunTail_R11];
    }];
}

- (void)startSSHIntoAmberMasterAndRunTail_R11
{
    if (self.sshTask_R11_log.isRunning) {
        return;
    }
    NSError *taskError = nil;
    self.sshTask_R11_log = [[ROBSystemDependencyManager sharedManager]
        newSSHpassTaskWithSSHArguments:@[
            [NSString stringWithFormat:@"amber@%@", self.amberHostIP],
            @"tail", @"-n", @"+1", @"-f", @"/home/amber/R-11/core.log"
        ]
        error:&taskError];
    if (self.sshTask_R11_log == nil) {
        [self reportSSHpassError:taskError operation:@"R11 log connection"];
        return;
    }
    NSPipe *pipe = [NSPipe pipe];
    self.sshTask_R11_log.standardOutput = pipe;
    self.sshTask_R11_log.standardError = pipe;
    
    self.receivedData_R11_log = [NSMutableData new];
    
    NSFileHandle *readFileHandle_R11 = [pipe fileHandleForReading];
    readFileHandle_R11.readabilityHandler = ^(NSFileHandle *handle) {
        NSData *data = [handle availableData];
        
        // If data is empty, the pipe has closed and we've reached EOF.
        if ([data length] == 0) {
            // Stop the handler to prevent further calls.
            handle.readabilityHandler = nil;
            self.core_R11_isOnline = false;
            // At this point, the task might still be running, but the pipe is closed.
            // You can process the final data here.
            NSString *finalOutput = @"\n[Core/log stream closed]\n";
            dispatch_async(dispatch_get_main_queue(), ^{
                ROBAppendArmConsole(self.amberMasterCoreOutput_R11, finalOutput);
            });

        } else {
            // Append the new data to our storage.
            self.core_R11_isOnline = true;
            ROBAppendBoundedCoreData(self.receivedData_R11_log, data);
            
            NSString *partialString = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            dispatch_async(dispatch_get_main_queue(), ^{
                ROBAppendArmConsole(self.amberMasterCoreOutput_R11, partialString);
            });
        }
    };

    if (![self launchSSHpassTask:self.sshTask_R11_log operation:@"R11 log connection"]) {
        readFileHandle_R11.readabilityHandler = nil;
        self.sshTask_R11_log = nil;
    }
}

- (IBAction) sshIntoAmberMasterAndRunCore_R11:(id)sender {
    if (self.sshTask_R11_Core.isRunning) {
        return;
    }
    [self performSSHpassOperation:@"R11 core connection" block:^{
        [self startSSHIntoAmberMasterAndRunCore_R11];
    }];
}

- (void)startSSHIntoAmberMasterAndRunCore_R11
{
    if (self.sshTask_R11_Core.isRunning) {
        return;
    }
    NSError *taskError = nil;
    self.sshTask_R11_Core = [[ROBSystemDependencyManager sharedManager]
        newSSHpassTaskWithSSHArguments:@[
            [NSString stringWithFormat:@"amber@%@", self.amberHostIP],
            @"cd", @"/home/amber/R-11/;", @"./amber_core_R"
        ]
        error:&taskError];
    if (self.sshTask_R11_Core == nil) {
        [self reportSSHpassError:taskError operation:@"R11 core connection"];
        return;
    }
    NSPipe *pipe = [NSPipe pipe];
    self.sshTask_R11_Core.standardOutput = pipe;
    self.sshTask_R11_Core.standardError = pipe;
    
    self.receivedData_R11_Core = [NSMutableData new];
    
    NSFileHandle *readFileHandle_R11 = [pipe fileHandleForReading];
    readFileHandle_R11.readabilityHandler = ^(NSFileHandle *handle) {
        NSData *data = [handle availableData];
        
        // If data is empty, the pipe has closed and we've reached EOF.
        if ([data length] == 0) {
            // Stop the handler to prevent further calls.
            handle.readabilityHandler = nil;
            self.core_R11_isOnline = false;
            // At this point, the task might still be running, but the pipe is closed.
            // You can process the final data here.
            NSString *finalOutput = @"\n[Core/log stream closed]\n";
            dispatch_async(dispatch_get_main_queue(), ^{
                ROBAppendArmConsole(self.amberMasterCoreOutput_R11, finalOutput);
            });
        } else {
            self.core_R11_isOnline = true;
            // Append the new data to our storage.
            ROBAppendBoundedCoreData(self.receivedData_R11_Core, data);
            
            NSString *partialString = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            dispatch_async(dispatch_get_main_queue(), ^{
                ROBAppendArmConsole(self.amberMasterCoreOutput_R11, partialString);
            });
        }
    };

    if (![self launchSSHpassTask:self.sshTask_R11_Core operation:@"R11 core connection"]) {
        readFileHandle_R11.readabilityHandler = nil;
        self.sshTask_R11_Core = nil;
    }
}

- (IBAction) shutdown_R11_core:(id)sender {
    if (self.sshTask_R11_Core.isRunning) {
        [self.sshTask_R11_Core terminate];
    }
    self.sshTask_R11_Core = nil;
    [self performSSHpassOperation:@"R11 core shutdown" block:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [self startShutdown_R11_core];
        });
    }];
}

- (void)startShutdown_R11_core
{
    NSError *taskError = nil;
    NSTask *sshTask_kill_R11_Core = [[ROBSystemDependencyManager sharedManager]
        newSSHpassTaskWithSSHArguments:@[
            [NSString stringWithFormat:@"amber@%@", self.amberHostIP],
            @"echo", @"a", @"|", @"sudo", @"-S", @"killall", @"amber_core_R"
        ]
        error:&taskError];
    if (sshTask_kill_R11_Core == nil) {
        [self reportSSHpassError:taskError operation:@"R11 core shutdown"];
        return;
    }
    NSPipe *pipe = [NSPipe pipe];
    sshTask_kill_R11_Core.standardOutput = pipe;
    sshTask_kill_R11_Core.standardError = pipe;

    if (![self launchSSHpassTask:sshTask_kill_R11_Core operation:@"R11 core shutdown"]) {
        return;
    }
    
    NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
    NSString *output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSLog(@"sshTask_kill_R11_Core: %@", output);
}

- (IBAction)zeroPosition_R11:(id)sender {
    [self zeroPosition:sender port:26002];
}

- (void)presentSupervisedAmberGripperControls
{
    dispatch_async(dispatch_get_main_queue(), ^{
        ROBAmberDiagnosticsWindowController *controller = [ROBAmberDiagnosticsWindowController shared];
        [controller showWindow:nil];
        [controller.window makeKeyAndOrderFront:nil];
        NSLog(@"Legacy Amber gripper control was redirected to the supervised diagnostics panel.");
    });
}

- (IBAction)calibrateGripper_R11:(id)sender {
    [self presentSupervisedAmberGripperControls];
}

- (IBAction)openGripper_R11:(id)sender {
    [self presentSupervisedAmberGripperControls];
}

- (IBAction)closeGripper_R11:(id)sender {
    [self presentSupervisedAmberGripperControls];
}

- (IBAction) watch_position_out_R11:(id)sender {
    [self watch_position_out:sender port:26002];
}

- (IBAction)set_position_mode_R11:(id)sender {
    [self set_position_mode_v2:sender port: 26002];
}

- (IBAction)set_current_mode_R11:(id)sender {
    [self set_current_mode_v2:sender port: 26002];
}

- (IBAction)update_arm_R11_cartesian_Action:(id)sender {
    double cmdTime = [self.arm_R11_cmdTime doubleValue]/10.0;
    double cmdSleep = [self.arm_R11_cmdSleep doubleValue]/10.0;
    double posX = [self.arm_R11_positionX doubleValue]/100.0;
    double posY = [self.arm_R11_positionY doubleValue]/100.0;
    double posZ = [self.arm_R11_positionZ doubleValue]/100.0;
    double roll = [self.arm_R11_roll doubleValue]/100.0;
    double pitch = [self.arm_R11_pitch doubleValue]/100.0;
    double yaw = [self.arm_R11_yaw doubleValue]/100.0;
    
    [self update_arm_cartesian_v1:sender
                             port:26002
                          cmdTime:cmdTime
                         cmdSleep:cmdSleep
                             posX:posX
                             posY:posY
                             posZ:posZ
                             roll:roll
                            pitch:pitch
                              yaw:yaw];
}

- (IBAction)update_arm_R11_position_Action:(id)sender {
    double cmdTime = [self.arm_R11_position_cmdTime doubleValue]/10.0;
    double cmdSleep = [self.arm_R11_position_cmdSleep doubleValue]/10.0;
    double servo1 = [self.arm_R11_position_servo1 doubleValue]/100.0;
    double servo2 = [self.arm_R11_position_servo2 doubleValue]/100.0;
    double servo3 = [self.arm_R11_position_servo3 doubleValue]/100.0;
    double servo4 = [self.arm_R11_position_servo4 doubleValue]/100.0;
    double servo5 = [self.arm_R11_position_servo5 doubleValue]/100.0;
    double servo6 = [self.arm_R11_position_servo6 doubleValue]/100.0;
    double servo7 = [self.arm_R11_position_servo7 doubleValue]/100.0;
    
    [self update_arm_position_v1:sender
                            port:26002
                         cmdTime:cmdTime
                        cmdSleep:cmdSleep
                          servo1:servo1
                          servo2:servo2
                          servo3:servo3
                          servo4:servo4
                          servo5:servo5
                          servo6:servo6
                          servo7:servo7];
}

- (IBAction)activate_R11:(id)sender {
    [self activate:(id)sender port: 26002];
}

- (IBAction)deactivate_R11:(id)sender {
    [self deactivate:(id)sender port: 26002];
}

#pragma mark - L10 actions

- (IBAction) sshIntoAmberMasterAndRunTail_L10:(id)sender {
    if (self.sshTask_L10_log.isRunning) {
        return;
    }
    [self performSSHpassOperation:@"L10 log connection" block:^{
        [self startSSHIntoAmberMasterAndRunTail_L10];
    }];
}

- (void)startSSHIntoAmberMasterAndRunTail_L10
{
    if (self.sshTask_L10_log.isRunning) {
        return;
    }
    NSError *taskError = nil;
    self.sshTask_L10_log = [[ROBSystemDependencyManager sharedManager]
        newSSHpassTaskWithSSHArguments:@[
            [NSString stringWithFormat:@"amber@%@", self.amberHostIP],
            @"tail", @"-n", @"+1", @"-f", @"/home/amber/L-10/core.log"
        ]
        error:&taskError];
    if (self.sshTask_L10_log == nil) {
        [self reportSSHpassError:taskError operation:@"L10 log connection"];
        return;
    }
    NSPipe *pipe = [NSPipe pipe];
    self.sshTask_L10_log.standardOutput = pipe;
    self.sshTask_L10_log.standardError = pipe;
    
    self.receivedData_L10_log = [NSMutableData new];
    
    NSFileHandle *readFileHandle_L10 = [pipe fileHandleForReading];
    readFileHandle_L10.readabilityHandler = ^(NSFileHandle *handle) {
        NSData *data = [handle availableData];
        
        // If data is empty, the pipe has closed and we've reached EOF.
        if ([data length] == 0) {
            // Stop the handler to prevent further calls.
            handle.readabilityHandler = nil;
            self.core_L10_isOnline = false;
            // At this point, the task might still be running, but the pipe is closed.
            // You can process the final data here.
            NSString *finalOutput = @"\n[Core/log stream closed]\n";
            dispatch_async(dispatch_get_main_queue(), ^{
                ROBAppendArmConsole(self.amberMasterCoreOutput_L10, finalOutput);
            });

        } else {
            // Append the new data to our storage.
            self.core_L10_isOnline = true;
            ROBAppendBoundedCoreData(self.receivedData_L10_log, data);
            
            NSString *partialString = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            dispatch_async(dispatch_get_main_queue(), ^{
                ROBAppendArmConsole(self.amberMasterCoreOutput_L10, partialString);
            });
        }
    };

    if (![self launchSSHpassTask:self.sshTask_L10_log operation:@"L10 log connection"]) {
        readFileHandle_L10.readabilityHandler = nil;
        self.sshTask_L10_log = nil;
    }
}

- (IBAction) sshIntoAmberMasterAndRunCore_L10:(id)sender {
    if (self.sshTask_L10_Core.isRunning) {
        return;
    }
    [self performSSHpassOperation:@"L10 core connection" block:^{
        [self startSSHIntoAmberMasterAndRunCore_L10];
    }];
}

- (void)startSSHIntoAmberMasterAndRunCore_L10
{
    if (self.sshTask_L10_Core.isRunning) {
        return;
    }
    NSError *taskError = nil;
    self.sshTask_L10_Core = [[ROBSystemDependencyManager sharedManager]
        newSSHpassTaskWithSSHArguments:@[
            [NSString stringWithFormat:@"amber@%@", self.amberHostIP],
            @"cd", @"/home/amber/L-10/;", @"./amber_core_L"
        ]
        error:&taskError];
    if (self.sshTask_L10_Core == nil) {
        [self reportSSHpassError:taskError operation:@"L10 core connection"];
        return;
    }
    NSPipe *pipe = [NSPipe pipe];
    self.sshTask_L10_Core.standardOutput = pipe;
    self.sshTask_L10_Core.standardError = pipe;
    
    self.receivedData_L10_Core = [NSMutableData new];
    
    NSFileHandle *readFileHandle_L10 = [pipe fileHandleForReading];
    readFileHandle_L10.readabilityHandler = ^(NSFileHandle *handle) {
        NSData *data = [handle availableData];
        
        // If data is empty, the pipe has closed and we've reached EOF.
        if ([data length] == 0) {
            // Stop the handler to prevent further calls.
            handle.readabilityHandler = nil;
            self.core_L10_isOnline = false;
            // At this point, the task might still be running, but the pipe is closed.
            // You can process the final data here.
            NSString *finalOutput = @"\n[Core/log stream closed]\n";
            dispatch_async(dispatch_get_main_queue(), ^{
                ROBAppendArmConsole(self.amberMasterCoreOutput_L10, finalOutput);
            });

        } else {
            // Append the new data to our storage.
            self.core_L10_isOnline = true;
            ROBAppendBoundedCoreData(self.receivedData_L10_Core, data);
            
            NSString *partialString = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            dispatch_async(dispatch_get_main_queue(), ^{
                ROBAppendArmConsole(self.amberMasterCoreOutput_L10, partialString);
            });
        }
    };

    if (![self launchSSHpassTask:self.sshTask_L10_Core operation:@"L10 core connection"]) {
        readFileHandle_L10.readabilityHandler = nil;
        self.sshTask_L10_Core = nil;
    }
}

- (IBAction) shutdown_L10_core:(id)sender {
    if (self.sshTask_L10_Core.isRunning) {
        [self.sshTask_L10_Core terminate];
    }
    self.sshTask_L10_Core = nil;
    [self performSSHpassOperation:@"L10 core shutdown" block:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [self startShutdown_L10_core];
        });
    }];
}

- (void)startShutdown_L10_core
{
    NSError *taskError = nil;
    NSTask *sshTask_kill_L10_Core = [[ROBSystemDependencyManager sharedManager]
        newSSHpassTaskWithSSHArguments:@[
            [NSString stringWithFormat:@"amber@%@", self.amberHostIP],
            @"echo", @"a", @"|", @"sudo", @"-S", @"killall", @"amber_core_L"
        ]
        error:&taskError];
    if (sshTask_kill_L10_Core == nil) {
        [self reportSSHpassError:taskError operation:@"L10 core shutdown"];
        return;
    }
    NSPipe *pipe = [NSPipe pipe];
    sshTask_kill_L10_Core.standardOutput = pipe;
    sshTask_kill_L10_Core.standardError = pipe;

    if (![self launchSSHpassTask:sshTask_kill_L10_Core operation:@"L10 core shutdown"]) {
        return;
    }
    
    NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
    NSString *output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSLog(@"sshTask_kill_L10_Core: %@", output);
}

- (IBAction)zeroPosition_L10:(id)sender {
    [self zeroPosition:sender port:26001];
}

- (IBAction)calibrateGripper_L10:(id)sender {
    [self presentSupervisedAmberGripperControls];
}

- (IBAction)openGripper_L10:(id)sender {
    [self presentSupervisedAmberGripperControls];
}

- (IBAction)closeGripper_L10:(id)sender {
    [self presentSupervisedAmberGripperControls];
}

- (IBAction) watch_position_out_L10:(id)sender {
    [self watch_position_out:sender port:26001];
}

- (IBAction)set_position_mode_L10:(id)sender {
    [self set_position_mode_v2:sender port: 26001];
}

- (IBAction)set_current_mode_L10:(id)sender {
    [self set_current_mode_v2:sender port: 26001];
}

- (IBAction)update_arm_L10_cartesian_Action:(id)sender {
    double cmdTime = [self.arm_L10_cartesian_cmdTime doubleValue]/10.0;
    double cmdSleep = [self.arm_L10_cartesian_cmdSleep doubleValue]/10.0;
    double posX = [self.arm_L10_cartesian_positionX doubleValue]/100.0;
    double posY = [self.arm_L10_cartesian_positionY doubleValue]/100.0;
    double posZ = [self.arm_L10_cartesian_positionZ doubleValue]/100.0;
    double roll = [self.arm_L10_cartesian_roll doubleValue]/100.0;
    double pitch = [self.arm_L10_cartesian_pitch doubleValue]/100.0;
    double yaw = [self.arm_L10_cartesian_yaw doubleValue]/100.0;
    
    [self update_arm_cartesian_v1:sender
                             port:26001
                          cmdTime:cmdTime
                         cmdSleep:cmdSleep
                             posX:posX
                             posY:posY
                             posZ:posZ
                             roll:roll
                            pitch:pitch
                              yaw:yaw];
}

- (IBAction)update_arm_L10_position_Action:(id)sender {
    double cmdTime = [self.arm_L10_position_cmdTime doubleValue]/10.0;
    double cmdSleep = [self.arm_L10_position_cmdSleep doubleValue]/10.0;
    double servo1 = [self.arm_L10_position_servo1 doubleValue]/100.0;
    double servo2 = [self.arm_L10_position_servo2 doubleValue]/100.0;
    double servo3 = [self.arm_L10_position_servo3 doubleValue]/100.0;
    double servo4 = [self.arm_L10_position_servo4 doubleValue]/100.0;
    double servo5 = [self.arm_L10_position_servo5 doubleValue]/100.0;
    double servo6 = [self.arm_L10_position_servo6 doubleValue]/100.0;
    double servo7 = [self.arm_L10_position_servo7 doubleValue]/100.0;
    
    [self update_arm_position_v1:sender
                            port:26001
                         cmdTime:cmdTime
                        cmdSleep:cmdSleep
                          servo1:servo1
                          servo2:servo2
                          servo3:servo3
                          servo4:servo4
                          servo5:servo5
                          servo6:servo6
                          servo7:servo7];
}

- (IBAction)activate_L10:(id)sender {
    [self activate:(id)sender port: 26001];
}

- (IBAction)deactivate_L10:(id)sender {
    [self deactivate:(id)sender port: 26001];
}

#pragma mark -

- (void)runPythonArguments:(NSArray<NSString *> *)arguments operation:(NSString *)operation
{
    if ([operation isEqualToString:@"watch_position_out"]) {
        NSError *error = nil;
        NSString *output = [[ROBPythonRuntime sharedRuntime] runPythonWithArguments:arguments error:&error];
        NSLog(@"%@: %@", operation, error.localizedDescription ?: output);
        return;
    }
    // Capture the local operator's targets at the click; later edits cannot
    // alter an already dispatched command. No voice authorization is needed.
    NSArray<NSString *> *capturedArguments = [arguments copy];
    NSUInteger portIndex = [capturedArguments indexOfObject:@"--port"];
    NSInteger port = portIndex != NSNotFound && portIndex + 1 < capturedArguments.count
        ? [capturedArguments[portIndex + 1] integerValue] : 0;
    if (port != 26001 && port != 26002) { return; }
    NSString *physicalArm = port == 26001 ? @"right" : @"left";
    NSString *gatewayArm = port == 26001 ? @"left" : @"right";
    NSMutableDictionary *execution = [@{@"cancelled": @NO} mutableCopy];
    dispatch_async(dispatch_get_main_queue(), ^{
        ROBAmberGatewayClient *gateway = ROBAmberGatewayClient.shared;
        unsigned long long generation = [gateway.connectionSnapshot[@"sessionGeneration"] unsignedLongLongValue];
        NSString *summary = [NSString stringWithFormat:@"Physical %@ arm: %@ (%@). Mode changes can remove torque; clear the workspace and support the arm as needed.",
            physicalArm, operation, [[capturedArguments subarrayWithRange:NSMakeRange(1, capturedArguments.count - 1)] componentsJoinedByString:@" "]];
        [[ROBControllerArmApproval shared] performLocalPanelArmCommandWithOperation:operation arm:physicalArm summary:summary
            execute:^(void (^done)(NSDictionary *)) {
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    NSMutableArray *immediate = [capturedArguments mutableCopy];
                    NSUInteger sleepIndex = [immediate indexOfObject:@"--cmd_sleep"];
                    double delay = sleepIndex != NSNotFound && sleepIndex + 1 < immediate.count
                        ? [immediate[sleepIndex + 1] doubleValue] : 0;
                    NSString *failure = nil;
                    if (!isfinite(delay) || delay < 0 || delay > 60 || generation == 0) {
                        failure = @"Invalid delay or unavailable gateway session.";
                    }
                    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + delay;
                    do {
                        @synchronized (execution) {
                            if ([execution[@"cancelled"] boolValue]) { failure = @"Controller cancelled the manual command."; }
                        }
                        if (failure != nil) { break; }
                        NSDictionary *admission = [gateway manualArmControlReadinessForUDPPort:port expectedSessionGeneration:generation];
                        if (![admission[@"allowed"] boolValue]) { failure = admission[@"reason"]; break; }
                        NSTimeInterval remaining = deadline - NSProcessInfo.processInfo.systemUptime;
                        if (remaining <= 0) { break; }
                        [NSThread sleepForTimeInterval:MIN(0.05, remaining)];
                    } while (YES);
                    if (sleepIndex != NSNotFound && sleepIndex + 1 < immediate.count) { immediate[sleepIndex + 1] = @"0"; }
                    NSError *error = nil;
                    NSTask *task = failure == nil ? [[ROBPythonRuntime sharedRuntime] newTaskWithArguments:immediate error:&error] : nil;
                    NSPipe *pipe = [NSPipe pipe];
                    task.standardOutput = pipe; task.standardError = pipe;
                    BOOL launched = NO;
                    @synchronized (execution) {
                        if ([execution[@"cancelled"] boolValue]) { failure = @"Controller cancelled before dispatch."; }
                        if (task != nil && failure == nil) {
                            execution[@"task"] = task;
                            launched = ROBLaunchTaskSafely(task, &error);
                        }
                    }
                    NSString *output = @"";
                    if (launched) {
                        output = [[NSString alloc] initWithData:[pipe.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding] ?: @"";
                        [task waitUntilExit];
                    }
                    @synchronized (execution) { [execution removeObjectForKey:@"task"]; }
                    BOOL accepted = launched && task.terminationStatus == 0 && failure == nil;
                    NSString *detail = failure ?: error.localizedDescription ?: (accepted
                        ? @"Manual SDK command returned successfully; measured completion is unverified." : output);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        done(@{@"status": accepted ? @"accepted_unverified" : @"blocked", @"detail": detail ?: @"Manual command failed."});
                    });
                });
            } cancel:^{
                @synchronized (execution) {
                    execution[@"cancelled"] = @YES;
                    NSTask *task = execution[@"task"];
                    if (task.running) { [task terminate]; }
                }
                (void)[gateway priorityHoldForArm:gatewayArm];
            } completion:^(NSDictionary *result) {
                NSString *message = [NSString stringWithFormat:@"\n%@: %@\n", operation, result[@"detail"]];
                NSLog(@"%@", message);
                NSTextView *console = port == 26001 ? self.amberMasterCoreOutput_L10 : self.amberMasterCoreOutput_R11;
                if (console != nil) {
                    ROBAppendArmConsole(console, message);
                }
            }];
    });
}

- (void) watch_position_out:(id)sender port:(int)port {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        
        NSMutableArray *arguments = @[].mutableCopy;
        
        NSString *watch_position_out = [[NSBundle mainBundle] pathForResource:@"watch_position_out" ofType:@"py"];
        //cmd_deactivate_mode_v2.py --ip 10.0.0.5 --port 26002
        
        [arguments addObject:watch_position_out];
        
        
        [arguments addObject:@"--ip"];
        [arguments addObject:self.amberHostIP];
        
        [arguments addObject:@"--port"];
        [arguments addObject:[NSString stringWithFormat:@"%i", port]];
        
        NSLog(@"args = %@", arguments);
        
        [self runPythonArguments:arguments operation:@"watch_position_out"];
    });
}

- (void) deactivate:(id)sender port:(int)port {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        
        NSMutableArray *arguments = @[].mutableCopy;
        
        NSString *cmd_deactivate_mode_v2 = [[NSBundle mainBundle] pathForResource:@"cmd_deactivate_mode_v2" ofType:@"py"];
        //cmd_deactivate_mode_v2.py --ip 10.0.0.5 --port 26002
        
        [arguments addObject:cmd_deactivate_mode_v2];
        
        
        [arguments addObject:@"--ip"];
        [arguments addObject:self.amberHostIP];
        
        [arguments addObject:@"--port"];
        [arguments addObject:[NSString stringWithFormat:@"%i", port]];
        
        NSLog(@"args = %@", arguments);
        
        [self runPythonArguments:arguments operation:@"cmd_deactivate_mode_v2"];
    });
}


- (void) activate:(id)sender port:(int)port {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        
        NSMutableArray *arguments = @[].mutableCopy;
        
        NSString *cmd_activate_mode_v2 = [[NSBundle mainBundle] pathForResource:@"cmd_activate_mode_v2" ofType:@"py"];
        //cmd_activate_mode_v2.py --ip 10.0.0.5 --port 26002
        
        [arguments addObject:cmd_activate_mode_v2];
        
        
        [arguments addObject:@"--ip"];
        [arguments addObject:self.amberHostIP];
        
        [arguments addObject:@"--port"];
        [arguments addObject:[NSString stringWithFormat:@"%i", port]];
        
        NSLog(@"args = %@", arguments);
        
        [self runPythonArguments:arguments operation:@"cmd_activate_mode_v2"];
    });
}

- (void) zeroPosition:(id)sender port:(int)port {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        
        NSMutableArray *arguments = @[].mutableCopy;
        
        NSString *zero_position_mode_v2 = [[NSBundle mainBundle] pathForResource:@"zero_position_mode_v2" ofType:@"py"];
        //zero_position_mode_v2.py --ip 10.0.0.5 --port 26002
        
        [arguments addObject:zero_position_mode_v2];
        
        [arguments addObject:@"--cmd_time"];
        [arguments addObject:[NSString stringWithFormat:@"%f", 2.0]];
        
        [arguments addObject:@"--cmd_sleep"];
        [arguments addObject:[NSString stringWithFormat:@"%f", 0.0]];

        [arguments addObject:@"--ip"];
        [arguments addObject:self.amberHostIP];
        
        [arguments addObject:@"--port"];
        [arguments addObject:[NSString stringWithFormat:@"%i", port]];
        
        NSLog(@"args = %@", arguments);
        
        [self runPythonArguments:arguments operation:@"zero_position_mode_v2"];
    });
}

- (void)set_position_mode_v2:(id)sender port:(int)port {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        
        NSMutableArray *arguments = @[].mutableCopy;
        
        NSString *cmd_position_mode_v2 = [[NSBundle mainBundle] pathForResource:@"cmd_position_mode_v2" ofType:@"py"];
        //cmd_position_mode_v2.py --ip 10.0.0.5 --port 26002
        
        [arguments addObject:cmd_position_mode_v2];
        
        
        [arguments addObject:@"--ip"];
        [arguments addObject:self.amberHostIP];
        
        [arguments addObject:@"--port"];
        [arguments addObject:[NSString stringWithFormat:@"%i", port]];
        
        NSLog(@"args = %@", arguments);
        
        [self runPythonArguments:arguments operation:@"cmd_position_mode_v2"];
    });
}

- (void)set_current_mode_v2:(id)sender port:(int)port {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        
        
        NSMutableArray *arguments = @[].mutableCopy;
        
        NSString *cmd_current_mode_v2 = [[NSBundle mainBundle] pathForResource:@"cmd_current_mode_v2" ofType:@"py"];
        //cmd_current_mode_v2.py --ip 10.0.0.5 --port 26002
        
        [arguments addObject:cmd_current_mode_v2];
        
        
        [arguments addObject:@"--ip"];
        [arguments addObject:self.amberHostIP];
        
        [arguments addObject:@"--port"];
        [arguments addObject:[NSString stringWithFormat:@"%i", port]];
        
        NSLog(@"args = %@", arguments);
        
        [self runPythonArguments:arguments operation:@"cmd_current_mode_v2"];
    });
    
}

- (void) update_arm_position_v1:(id)sender port:(int)port cmdTime:(double)cmdTime cmdSleep:(double)cmdSleep servo1:(double)servo1  servo2:(double)servo2 servo3:(double)servo3 servo4:(double)servo4 servo5:(double)servo5 servo6:(double)servo6 servo7:(double)servo7 {
    
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        
        NSLog(@"arm_R11_servo1 = %f", servo1);
        NSLog(@"arm_R11_servo2 = %f", servo2);
        NSLog(@"arm_R11_servo3 = %f", servo3);
        NSLog(@"arm_R11_servo4 = %f", servo4);
        NSLog(@"arm_R11_servo5 = %f", servo5);
        NSLog(@"arm_R11_servo6 = %f", servo6);
        NSLog(@"arm_R11_servo7 = %f", servo7);
        
        
        NSMutableArray *arguments = @[].mutableCopy;
        
        NSString *cmd_position_input = [[NSBundle mainBundle] pathForResource:@"cmd_position_input_v2" ofType:@"py"];
        //cmd_cartesian_input.py --ip 10.0.0.5 --port 26002 --cmd_time 2 --cmd_sleep 2 --pos_x 0.1 --pos_y -0.33 --pos_z 0.2 --roll 0.0 --pitch -1.5 --yaw 0.5
        
        [arguments addObject:cmd_position_input];
        
        
        [arguments addObject:@"--ip"];
        [arguments addObject:self.amberHostIP];
        
        [arguments addObject:@"--port"];
        [arguments addObject:[NSString stringWithFormat:@"%i", port]];
        
        [arguments addObject:@"--cmd_time"];
        [arguments addObject:[NSString stringWithFormat:@"%f", cmdTime]];
        
        [arguments addObject:@"--cmd_sleep"];
        [arguments addObject:[NSString stringWithFormat:@"%f", cmdSleep]];
        
        [arguments addObject:@"--servo1"];
        [arguments addObject:[NSString stringWithFormat:@"%f", servo1]];
        
        [arguments addObject:@"--servo2"];
        [arguments addObject:[NSString stringWithFormat:@"%f", servo2]];
        
        [arguments addObject:@"--servo3"];
        [arguments addObject:[NSString stringWithFormat:@"%f", servo3]];
        
        [arguments addObject:@"--servo4"];
        [arguments addObject:[NSString stringWithFormat:@"%f", servo4]];
        
        [arguments addObject:@"--servo5"];
        [arguments addObject:[NSString stringWithFormat:@"%f", servo5]];
        
        [arguments addObject:@"--servo6"];
        [arguments addObject:[NSString stringWithFormat:@"%f", servo6]];
        
        [arguments addObject:@"--servo7"];
        [arguments addObject:[NSString stringWithFormat:@"%f", servo7]];
        
        NSLog(@"args = %@", arguments);
        
        [self runPythonArguments:arguments operation:@"cmd_position_input"];
    });
}

- (void) update_arm_cartesian_v1:(id)sender port:(int)port cmdTime:(double)cmdTime cmdSleep:(double)cmdSleep posX:(double)posX posY:(double)posY posZ:(double)posZ roll:(double)roll pitch:(double)pitch yaw:(double)yaw {
    
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        
        NSLog(@"arm_R11_cmdTime = %f", cmdTime);
        NSLog(@"arm_R11_cmdSleep = %f", cmdSleep);
        NSLog(@"arm_R11_positionX = %f", posX);
        NSLog(@"arm_R11_positionY = %f", posY);
        NSLog(@"arm_R11_positionZ = %f", posZ);
        NSLog(@"arm_R11_roll = %f", roll);
        NSLog(@"arm_R11_pitch = %f", pitch);
        NSLog(@"arm_R11_yaw = %f", yaw);
        
        
        NSMutableArray *arguments = @[].mutableCopy;
        
        NSString *cmd_cartesian_input = [[NSBundle mainBundle] pathForResource:@"cmd_cartesian_input" ofType:@"py"];
        //cmd_cartesian_input.py --ip 10.0.0.5 --port 26002 --cmd_time 2 --cmd_sleep 2 --pos_x 0.1 --pos_y -0.33 --pos_z 0.2 --roll 0.0 --pitch -1.5 --yaw 0.5
        
        [arguments addObject:cmd_cartesian_input];
        
        
        [arguments addObject:@"--ip"];
        [arguments addObject:self.amberHostIP];
        
        [arguments addObject:@"--port"];
        [arguments addObject:[NSString stringWithFormat:@"%i", port]];
        
        [arguments addObject:@"--cmd_time"];
        [arguments addObject:[NSString stringWithFormat:@"%f", cmdTime]];
        
        [arguments addObject:@"--cmd_sleep"];
        [arguments addObject:[NSString stringWithFormat:@"%f", cmdSleep]];
        
        [arguments addObject:@"--pos_x"];
        [arguments addObject:[NSString stringWithFormat:@"%f", posX]];
        
        [arguments addObject:@"--pos_y"];
        [arguments addObject:[NSString stringWithFormat:@"%f", posY]];
        
        [arguments addObject:@"--pos_z"];
        [arguments addObject:[NSString stringWithFormat:@"%f", posZ]];
        
        [arguments addObject:@"--roll"];
        [arguments addObject:[NSString stringWithFormat:@"%f", roll]];
        
        [arguments addObject:@"--pitch"];
        [arguments addObject:[NSString stringWithFormat:@"%f", pitch]];
        
        [arguments addObject:@"--yaw"];
        [arguments addObject:[NSString stringWithFormat:@"%f", yaw]];
        
        NSLog(@"args = %@", arguments);
        
        [self runPythonArguments:arguments operation:@"cmd_cartesian_input"];
    });
}

- (BOOL)commandRightAmberSaberX:(double)x y:(double)y z:(double)z
                           roll:(double)roll pitch:(double)pitch yaw:(double)yaw
                       duration:(NSTimeInterval)duration
{
    if (!isfinite(x) || !isfinite(y) || !isfinite(z) || !isfinite(roll) ||
        !isfinite(pitch) || !isfinite(yaw) || !isfinite(duration) ||
        x < -0.18 || x > 0.18 || y < -0.38 || y > -0.18 ||
        z < 0.12 || z > 0.38 || fabs(roll) > 1.2 ||
        pitch < -1.8 || pitch > -0.7 || fabs(yaw) > 1.0 ||
        duration < 0.65 || duration > 2.0) {
        NSLog(@"Rejected out-of-bounds supervised saber transform");
        return NO;
    }
    [self update_arm_cartesian_v1:nil port:26002 cmdTime:duration cmdSleep:0
                             posX:x posY:y posZ:z roll:roll pitch:pitch yaw:yaw];
    return YES;
}

#pragma mark -

- (void) sendBaseCommand:(NSString *)command
{
    [self writeString:command serialFileDescriptor:serialFileDescriptor_base];
}


// action from the reset button
- (void) resetButton: (NSButton *) btn{
    // set and clear DTR to reset an arduino
    struct timespec interval = {0,100000000}, remainder;
    if(serialFileDescriptor_base!=-1) {
        ioctl(serialFileDescriptor_base, TIOCSDTR);
        nanosleep(&interval, &remainder); // wait 0.1 seconds
        ioctl(serialFileDescriptor_base, TIOCCDTR);
    }
}




- (void)renderController
{
    [self renderControllerPrioritized:NO];
}

- (void)renderControllerPrioritized:(BOOL)urgent
{
    //render should fire the code [below here:]
    ROBBaseControllerModel *controllerModelData = [self.controlModelDataDictionary valueForKey:self.masterControllerID];
    ROBBaseControllerModel *treadModelData = [self.treadControlModelDataDictionary valueForKey:self.masterControllerID];
    
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!urgent && self.lastControllerRenderUptime > 0
        && now - self.lastControllerRenderUptime < 0.075) {
        return;
    }
    BOOL snapshotIsFresh = controllerModelData != nil &&
        controllerModelData.receivedAtUptime > 0 &&
        now - controllerModelData.receivedAtUptime <= kControllerSnapshotFreshnessSeconds;
    BOOL treadSnapshotIsFresh = treadModelData != nil &&
        treadModelData.receivedAtUptime > 0 &&
        now - treadModelData.receivedAtUptime <= kControllerSnapshotFreshnessSeconds;

    if (snapshotIsFresh || treadSnapshotIsFresh)
    {
        ROBBaseControllerModel *treads = treadSnapshotIsFresh ? treadModelData : controllerModelData;
        //MasterControllerId data should go through
        [self controllerPassthrough:treads.touchPadPointL
                     touchPadPointR:treads.touchPadPointR
                                Lat:snapshotIsFresh ? controllerModelData.Lat : 0
                               Long:snapshotIsFresh ? controllerModelData.Long : 0
                      tredBrakeLock:treads.tredBrakeLock
               flipperForwardIsDown:snapshotIsFresh ? controllerModelData.flipperForwardIsDown : false
                  flipperRelaxBrake:snapshotIsFresh ? controllerModelData.flipperRelaxBrake : false
              flipperBackwardIsDown:snapshotIsFresh ? controllerModelData.flipperBackwardIsDown : false
                   flipperBrakeLock:snapshotIsFresh ? controllerModelData.flipperBrakeLock : true
                              lact1:snapshotIsFresh ? controllerModelData.lact1 : false
                              lact2:snapshotIsFresh ? controllerModelData.lact2 : false
                              lact3:snapshotIsFresh ? controllerModelData.lact3 : false
                              speed:treads.speed
                    speed_playPause:treads.speed_playPause
              speed_forward_reverse:treads.speed_forward_reverse
                          textInput:snapshotIsFresh ? controllerModelData.textInput : @""];
        if (snapshotIsFresh && controllerModelData.neckControlActive) {
            [self applyVisionNeckPan:controllerModelData.neckPan tilt:controllerModelData.neckTilt];
        }
        // Mirror legacy gripper intent into render compatibility state only;
        // this method deliberately has no actuator authority.
        [self applyVisionGrippersActive:snapshotIsFresh && controllerModelData.gripperControlActive
                             leftClosed:snapshotIsFresh && controllerModelData.leftGripperClosed
                            rightClosed:snapshotIsFresh && controllerModelData.rightGripperClosed];
        [self applyVisionTorsoActive:snapshotIsFresh && controllerModelData.torsoControlActive
                           rotation:snapshotIsFresh ? controllerModelData.torsoRotation : 0];
        self.masterControllerInputWasFresh = YES;
        self.lastControllerRenderUptime = now;
    }
    else if (self.masterControllerInputWasFresh)
    {
        [self stopBaseMotionAndDropHeartbeat];
        self.lastControllerRenderUptime = now;
    }
}

- (void)stopBaseMotionAndDropHeartbeat
{
    [[ROBTorsoControlCenter shared] stop];
    [self applyVisionTorsoActive:NO rotation:0];
    // Values below -999 bypass joystick processing so the requested tread
    // brake bits remain set. This is written exactly once; renderController
    // then stays silent until a fresh authorized snapshot arrives.
    [self controllerPassthrough:CGPointMake(-1000.0, -1000.0)
                  touchPadPointR:CGPointMake(-1000.0, -1000.0)
                             Lat:0
                            Long:0
                   tredBrakeLock:true
            flipperForwardIsDown:false
               flipperRelaxBrake:false
           flipperBackwardIsDown:false
                flipperBrakeLock:true
                           lact1:false
                           lact2:false
                           lact3:false
                           speed:0.0
                 speed_playPause:false
           speed_forward_reverse:false
                       textInput:@""];
    self.masterControllerInputWasFresh = NO;
}


//Sent by the controller to authorize autonomous mode or become the masterController input
- (void) switchToMasterControllerID:(NSString *)controllerID
{
    if (![controllerID isEqualToString:@"Recycle Cans"]) {
        [[ROBRecycleMissionCoordinator shared] stopWithReason:@"Motion control changed to another controller"];
    }
    if (![self.masterControllerID isEqualToString:controllerID] && self.masterControllerInputWasFresh) {
        [self stopBaseMotionAndDropHeartbeat];
    }
    self.masterControllerID = controllerID;
}


- (void) controllerId:(NSString *)controllerId controllerModelData:(ROBBaseControllerModel *)controllerModelData
{
    ROBBaseControllerModel *previous = [self.controlModelDataDictionary valueForKey:controllerId];
    BOOL previousLeftActive = previous != nil && previous.touchPadPointL.x > -999.0
        && previous.touchPadPointL.y > -999.0;
    BOOL previousRightActive = previous != nil && previous.touchPadPointR.x > -999.0
        && previous.touchPadPointR.y > -999.0;
    BOOL leftActive = controllerModelData.touchPadPointL.x > -999.0
        && controllerModelData.touchPadPointL.y > -999.0;
    BOOL rightActive = controllerModelData.touchPadPointR.x > -999.0
        && controllerModelData.touchPadPointR.y > -999.0;
    BOOL urgent = previous == nil
        || previousLeftActive != leftActive
        || previousRightActive != rightActive
        || previous.tredBrakeLock != controllerModelData.tredBrakeLock
        || previous.speed_playPause != controllerModelData.speed_playPause
        || previous.speed_forward_reverse != controllerModelData.speed_forward_reverse;
    //store the control model data in the dictionary of data
    controllerModelData.receivedAtUptime = NSProcessInfo.processInfo.systemUptime;
    [self.controlModelDataDictionary setValue:controllerModelData forKey:controllerId];
    [[ROBRecordingCoordinator shared]
        recordTreadCommandWithControllerID:controllerId
                                     model:controllerModelData
                              activeMaster:[self.masterControllerID isEqualToString:controllerId]];
    // Full Vision snapshots are the authoritative tread path. Render the
    // current master immediately just like the dedicated tread path; the
    // shared 75 ms limiter still bounds serial traffic, while brake/active
    // transitions bypass it so releasing the dead-man stops without delay.
    if ([self.masterControllerID isEqualToString:controllerId]) {
        [self renderControllerPrioritized:urgent];
    }
}

- (void)controllerId:(NSString *)controllerId
        treadPointL:(CGPoint)treadPointL
        treadPointR:(CGPoint)treadPointR
      tredBrakeLock:(bool)tredBrakeLock
               speed:(float)speed
     speedPlayPause:(bool)speedPlayPause
 speedForwardReverse:(bool)speedForwardReverse
{
    ROBBaseControllerModel *previous = [self.treadControlModelDataDictionary valueForKey:controllerId];
    BOOL previousLeftActive = previous != nil && previous.touchPadPointL.x > -999.0
        && previous.touchPadPointL.y > -999.0;
    BOOL previousRightActive = previous != nil && previous.touchPadPointR.x > -999.0
        && previous.touchPadPointR.y > -999.0;
    BOOL leftActive = treadPointL.x > -999.0 && treadPointL.y > -999.0;
    BOOL rightActive = treadPointR.x > -999.0 && treadPointR.y > -999.0;
    BOOL urgent = previous == nil
        || previousLeftActive != leftActive
        || previousRightActive != rightActive
        || previous.tredBrakeLock != tredBrakeLock
        || previous.speed_playPause != speedPlayPause
        || previous.speed_forward_reverse != speedForwardReverse;
    ROBBaseControllerModel *treadModel = [ROBBaseControllerModel new];
    treadModel.touchPadPointL = treadPointL;
    treadModel.touchPadPointR = treadPointR;
    treadModel.tredBrakeLock = tredBrakeLock;
    treadModel.speed = speed;
    treadModel.speed_playPause = speedPlayPause;
    treadModel.speed_forward_reverse = speedForwardReverse;
    treadModel.receivedAtUptime = NSProcessInfo.processInfo.systemUptime;
    [self.treadControlModelDataDictionary setValue:treadModel forKey:controllerId];
    [[ROBRecordingCoordinator shared]
        recordTreadCommandWithControllerID:controllerId
                                     model:treadModel
                              activeMaster:[self.masterControllerID isEqualToString:controllerId]];
    if ([self.masterControllerID isEqualToString:controllerId]) {
        [self renderControllerPrioritized:urgent];
    }
}


@end
