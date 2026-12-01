#!/usr/bin/env python3
"""Run production neck gateway/startup code with a fake clock and byte recorder.

No app or serial port is opened, and Cerebro preferences are not modified.
Only the transport, clock, startup catalog and timer scheduling are substituted.
"""

from pathlib import Path
import re
import subprocess
import tempfile

from ROBNeckSafetyStaticTests import mask_c_comments_and_literals

ROOT = Path(__file__).resolve().parents[1]
serial = (ROOT / "Cerebro/ROBSerialBox.m").read_text()
header = (ROOT / "Cerebro/ROBSerialBox.h").read_text()
masked = mask_c_comments_and_literals(serial)


def method(selector):
    for match in re.finditer(r"(?m)^-\s*\([^\n)]+\)\s*" + re.escape(selector), masked):
        opening = masked.index("{", match.end())
        semicolon = masked.find(";", match.end())
        if 0 <= semicolon < opening:
            continue
        depth = 0
        for end in range(opening, len(masked)):
            depth += (masked[end] == "{") - (masked[end] == "}")
            if depth == 0:
                return serial[match.start():end + 1]
    raise AssertionError(selector)


selectors = [
    "isNeckCommandStateKnown", "neckSafetyConfiguration", "reviewedCameraPanState", "requestReviewedCameraPanTarget:",
    "invalidateNeckCommandStateWithStatus:", "cancelPersonTrackingPostureSequence",
    "sendMaestroTarget:", "sendMaestroLowerTarget:", "traceNeckWriteForSource:",
    "maestroMotionDurationFromTarget:", "refreshSettledNeckEnvelopeAtTime:",
    "refreshPersonTrackingUprightTransitionAtTime:", "neckCommandReadyAtUptime",
    "personTrackingMayUpdateNeck", "personTrackingCorrectionReadyAtUptime",
    "requestPersonTrackingPanTarget:", "requestOperatorNeckPosePanTarget:",
    "applySafeNeckPanTarget:", "startAutomaticNeckStartup", "startSafeNeckStartup",
    "advanceSafeNeckStartupForGeneration:", "cancelSafeNeckStartup",
    "prepareNeckForWorkspaceSearchWithPanDegrees:", "isNeckReadyForWorkspaceSearchWithPanDegrees:",
    "prepareNeckForPersonFollow", "prepareNeckForArmInspection",
    "prepareNeckForArmInspectionWithPanDegrees:", "isNeckReadyForArmInspectionWithPanDegrees:",
    "prepareNeckForArmInteraction", "isNeckReadyForArmInteraction",
    "stageNeckForArmViewWithPanDegrees:", "isNeckReadyForArmViewWithPanDegrees:",
    "torso_controllerPassthrough_head_pan:", "animationMaestroSnapshot", "applyAnimationMaestroValues:",
    "animationNeckReady", "endAnimationOutputs", "cancelNeckGestureAuthority", "upperNeckOperatorDemandTarget",

]
methods = [method(selector) for selector in selectors]
production = "\n".join(methods)
used = set(re.findall(r"self\.(\w+)", production))
properties = {}
for declaration in re.findall(r"@property\s*\([^;]+?\)\s*[^;]+;", header + "\n" + serial):
    name = re.search(r"(\w+)\s*;$", declaration).group(1)
    if name in used or "is" + name[0].upper() + name[1:] in used:
        properties[name] = declaration

constants = serial[serial.index("static NSTimeInterval const kROBNeckManualOverrideSeconds"):
                   serial.index("static double ROBTargetOverflow")]
helpers = serial[serial.index("static double ROBTargetOverflow"):
                 serial.index("NSNotificationName const ROBSerialHardwareDidChangeNotification")]
notifications = serial[serial.index("NSNotificationName const ROBSerialHardwareDidChangeNotification"):
                       serial.index("#define kRHAPI_SERIAL_PORT_BASE")]

harness = r'''
#import <Cocoa/Cocoa.h>
#import "ROBNeckSafetyPolicy.h"
#import "ROBPersonTrackingPolicy.h"
#include <assert.h>
#include <float.h>

static double fixtureNow = 100;
static BOOL fixtureAutomaticStartupEnabled = YES;
static BOOL fixtureIncidentSafetyConfiguration = NO;
typedef NS_ENUM(NSInteger, ROBNeckCommandDisposition) {
    ROBNeckCommandDispositionRejected,
    ROBNeckCommandDispositionAppliedCommand,
    ROBNeckCommandDispositionHeldForSafety,
};
/* CONSTANTS */
/* HELPERS */
/* NOTIFICATIONS */
@interface ROBArmRoutineCoordinator : NSObject
@property BOOL ownsPhysicalMotion;
+ (instancetype)shared;
@end
@implementation ROBArmRoutineCoordinator
+ (instancetype)shared {
    static ROBArmRoutineCoordinator *coordinator;
    if (!coordinator) coordinator = [self new];
    return coordinator;
}
@end
@interface ROBAnimationPlayback : NSObject
@property BOOL isRunning;
+ (instancetype)shared;
- (void)stopWithReason:(NSString *)reason;
@end
@implementation ROBAnimationPlayback
+ (instancetype)shared { static ROBAnimationPlayback *value; if (!value) value = [self new]; return value; }
- (void)stopWithReason:(NSString *)reason { self.isRunning = NO; }
@end
@class ROBServoCameraPosition;
@interface ROBServoSequencePhase : NSObject
@property NSInteger phaseIndex, panTarget, lowerTarget, upperTarget;
@property double holdSeconds;
@end
@implementation ROBServoSequencePhase
@end
@interface ROBServoControlStore : NSObject
+ (instancetype)shared;
+ (BOOL)automaticStartupEnabled;
- (ROBServoSequencePhase *)startupPhaseAtIndex:(NSInteger)index;
@end
@implementation ROBServoControlStore
+ (instancetype)shared { return [self new]; }
+ (BOOL)automaticStartupEnabled { return fixtureAutomaticStartupEnabled; }
- (ROBServoSequencePhase *)startupPhaseAtIndex:(NSInteger)index {
    ROBServoSequencePhase *phase = [ROBServoSequencePhase new];
    phase.phaseIndex = index + 1;
    phase.panTarget = index == 0 ? 0 : 5799;
    phase.lowerTarget = index == 2 ? 7014 : 6011;
    phase.upperTarget = index == 2 ? 7698 : 6906;
    return phase;
}
@end

@interface NeckFixture : NSObject { int serialFileDescriptor_base; }
/* PROPERTIES */
@property(strong) NSMutableArray<NSData *> *writes;
@property NSInteger failWriteNumber, attempts;
@property double scheduledAt;
/* DECLARATIONS */
- (BOOL)writeMaestroBytes:(const void *)bytes length:(size_t)length;
- (void)writeString:(NSString *)value serialFileDescriptor:(int)fd;
- (ROBNeckSafetyConfig)loadNeckSafetyConfiguration;
- (void)scheduleSafeNeckStartupAdvanceForGeneration:(NSUInteger)generation atTime:(double)time;
@end
@implementation NeckFixture
- (void)writeString:(NSString *)value serialFileDescriptor:(int)fd { assert(NO && "No base output expected in neck fixture"); }
- (BOOL)writeMaestroBytes:(const void *)bytes length:(size_t)length {
    self.attempts++;
    if (self.failWriteNumber == self.attempts) return NO;
    [self.writes addObject:[NSData dataWithBytes:bytes length:length]];
    return YES;
}
- (ROBNeckSafetyConfig)loadNeckSafetyConfiguration {
    ROBNeckSafetyConfig config = ROBNeckSafetyDefaultConfig();
    if (fixtureIncidentSafetyConfiguration) {
        config.lowerMinimumTarget = 4375;
        config.lowerFullPanLowTarget = 5300;
        config.lowerFullPanHighTarget = 6822;
        config.lowerForwardRestrictedTarget = 6823;
        config.lowerMaximumTarget = 7675;
        config.upperMinimumTarget = 4300;
        config.upperMaximumTarget = 7790;
        config.forwardPanMinimumDegrees = -15;
        config.forwardPanMaximumDegrees = 2.1;
        config.upperCounterRotationGain = -1;
        config.cameraLevelingEnabled = false;
    }
    return config;
}
- (void)scheduleSafeNeckStartupAdvanceForGeneration:(NSUInteger)generation atTime:(double)time {
    self.scheduledAt = time;
}
/* PRODUCTION */
@end

static NeckFixture *unknownNeck(void) {
    NeckFixture *box = [NeckFixture new];
    box.writes = [NSMutableArray array];
    box.maestroConnectionValid = YES;
    box.maestroServoSmoothingEnabled = YES;
    box.maestroServoSpeedLimit = 20;
    box.maestroServoAccelerationLimit = 2;
    [box invalidateNeckCommandStateWithStatus:@"fixture reconnect"];
    return box;
}
static void settle(NeckFixture *box) {
    fixtureNow = fmax(fixtureNow, box.neckCommandReadyAtUptime + 0.001);
    [box refreshSettledNeckEnvelopeAtTime:fixtureNow];
}
static NeckFixture *activeNeck(void) {
    NeckFixture *box = unknownNeck();
    box.neckSafetyCalibrationConfirmed = YES;
    box.neckPanCommandKnown = box.lowerNeckTiltCommandKnown = box.upperNeckTiltCommandKnown = YES;
    box.commandedNeckPanTarget = 6000;
    box.commandedLowerNeckTiltTarget = 6011;
    box.commandedUpperNeckTiltTarget = 6906;
    box.panEnvelopeLowerTarget = 6011;
    box.panEnvelopeLowerTargetIsKnown = YES;
    box.currentNeckPanMinimumDegrees = -60;
    box.currentNeckPanMaximumDegrees = 60;
    box.torsoNeckAuthorityRequiresOperatorAction = NO;
    return box;
}
static NSArray<NSArray<NSNumber *> *> *neckPackets(NeckFixture *box) {
    NSMutableArray *result = [NSMutableArray array];
    for (NSData *packet in box.writes) {
        const uint8_t *bytes = packet.bytes;
        if (bytes[0] == 0x84 && bytes[1] <= 2) {
            [result addObject:@[@(bytes[1]), @(bytes[2] | bytes[3] << 7)]];
        } else if (bytes[0] == 0x9F && bytes[2] <= 2) {
            assert(packet.length == 7 && bytes[1] == 2 && bytes[2] == 1);
            [result addObject:@[@1, @(bytes[3] | bytes[4] << 7), @(bytes[5] | bytes[6] << 7)]];
        }
    }
    return result;
}
static void render(NeckFixture *box, int pan, int lower, int upper, BOOL manual) {
    [box torso_controllerPassthrough_head_pan:@(pan).stringValue
        head_tilt:@(lower).stringValue head_upperNeckTilt:@(upper).stringValue
        arm_R_shoulder_pan:@"0" arm_R_shoulder_tilt:@"0" arm_R_elbow_pan:@"0"
        arm_R_elbow_tilt:@"0" arm_R_wrist_pan:@"0" arm_R_wrist_tilt:@"0" arm_R_gripper:@"0"
        arm_L_shoulder_pan:@"0" arm_L_shoulder_tilt:@"0" arm_L_elbow_pan:@"0"
        arm_L_elbow_tilt:@"0" arm_L_wrist_pan:@"0" arm_L_wrist_tilt:@"0" arm_L_gripper:@"0"
        operatorInitiated:manual lowerTiltOperatorInitiated:manual];
}

int main(void) { @autoreleasepool {
    // Reviewed camera motion uses only Maestro channel 0. Separate unconfirmed
    // lower/upper counter-rotation calibration cannot move either tilt axis.
    NeckFixture *camera = activeNeck();
    camera.neckSafetyCalibrationConfirmed = NO;
    camera.lastDesiredUpperNeckTarget = 6901;
    camera.lastDesiredUpperNeckTargetIsKnown = YES;
    NSDictionary *reviewed = camera.reviewedCameraPanState;
    assert([reviewed[@"status"] isEqual:@"ready"]);
    assert(![camera requestReviewedCameraPanTarget:10000 expectedState:reviewed]);
    assert([camera requestReviewedCameraPanTarget:6266 expectedState:reviewed]);
    assert(([neckPackets(camera) isEqual:@[@[@0, @6266]]]));
    assert(camera.lastDesiredUpperNeckTarget == 6901);
    assert(![camera requestReviewedCameraPanTarget:5734 expectedState:reviewed]);
    settle(camera);
    assert(![camera requestReviewedCameraPanTarget:5734 expectedState:reviewed]);
    assert([camera requestReviewedCameraPanTarget:5734 expectedState:camera.reviewedCameraPanState]);
    assert(([neckPackets(camera) isEqual:@[@[@0, @6266], @[@0, @5734]]]));
    settle(camera);
    camera.maestroConnectionValid = NO;
    assert([camera.reviewedCameraPanState[@"status"] isEqual:@"blocked"]);
    camera.maestroConnectionValid = YES;
    camera.gestureNeckAuthorityUntil = fixtureNow + 1;
    assert([camera.reviewedCameraPanState[@"status"] isEqual:@"blocked"]);
    camera.gestureNeckAuthorityUntil = 0;
    camera.panEnvelopeLowerTargetIsKnown = NO;
    assert([camera.reviewedCameraPanState[@"status"] isEqual:@"blocked"]);
    puts("Reviewed camera pan: actual safety gateway emitted pan alone, held both tilts, rejected stale reviews, busy/disconnected head and unknown envelope");
    // Exercise the actual automatic-connect gate with a byte recorder. An
    // explicit neck service setting emits no pulses and retains the operator
    // takeover guard; a stale periodic UI render cannot activate the neck.
    NeckFixture *automatic = unknownNeck();
    fixtureAutomaticStartupEnabled = NO;
    assert([automatic startAutomaticNeckStartup] == ROBNeckCommandDispositionRejected);
    assert(automatic.writes.count == 0 && !automatic.safeNeckStartupInProgress);
    assert(automatic.torsoNeckAuthorityRequiresOperatorAction);
    render(automatic, 5799, 7014, 7698, NO);
    assert(neckPackets(automatic).count == 0);
    fixtureAutomaticStartupEnabled = YES;
    automatic.maestroConnectionValid = NO;
    assert([automatic startAutomaticNeckStartup] == ROBNeckCommandDispositionRejected);
    assert(neckPackets(automatic).count == 0);
    automatic.maestroConnectionValid = YES;
    assert([automatic startAutomaticNeckStartup] == ROBNeckCommandDispositionAppliedCommand);
    assert(automatic.commandedNeckPanTarget == 0);
    assert(automatic.commandedLowerNeckTiltTarget == 6011);
    assert(automatic.commandedUpperNeckTiltTarget == 6906);
    [automatic cancelSafeNeckStartup];
    NSUInteger cancelledCount = automatic.writes.count;
    fixtureNow += 100;
    [automatic advanceSafeNeckStartupForGeneration:automatic.safeNeckStartupGeneration];
    assert(automatic.writes.count == cancelledCount);
    // Inspection survives the stale torso slider renderer throughout both
    // camera ramps; explicit manual intervention retains its normal priority.
    NeckFixture *inspection = activeNeck();
    assert(![inspection prepareNeckForArmInspection]);
    assert(inspection.commandedUpperNeckTiltTarget == 7375);
    render(inspection, 6000, 6011, 6807, NO);
    assert(inspection.commandedUpperNeckTiltTarget == 7375);
    settle(inspection);
    assert(![inspection prepareNeckForArmInspection]);
    assert(inspection.commandedUpperNeckTiltTarget == 5650);
    for (int tick = 0; tick < 100; tick++) render(inspection, 6000, 6011, 6807, NO);
    assert(inspection.commandedUpperNeckTiltTarget == 5650);
    settle(inspection);
    assert([inspection prepareNeckForArmInspection]);
    render(inspection, 6000, 6011, 6807, YES);
    assert(inspection.commandedUpperNeckTiltTarget == 6807);
    assert(![inspection prepareNeckForArmInspection]);

    // The inspection-only trim passes through the same clearance gateway and
    // settles at an exact target; invalid offsets emit no packet.
    inspection = activeNeck();
    assert(![inspection prepareNeckForArmInspectionWithPanDegrees:-10]);
    settle(inspection);
    assert(![inspection prepareNeckForArmInspectionWithPanDegrees:-10]);
    settle(inspection);
    assert([inspection prepareNeckForArmInspectionWithPanDegrees:-10]);
    assert(inspection.commandedNeckPanTarget == 5667);
    assert([inspection isNeckReadyForArmInspectionWithPanDegrees:-10]);
    assert(![inspection isNeckReadyForArmInspectionWithPanDegrees:0]);
    NSUInteger trimPackets = neckPackets(inspection).count;
    for (NSNumber *invalid in @[@(-11), @11, @(NAN), @(INFINITY)]) {
        assert(![inspection prepareNeckForArmInspectionWithPanDegrees:invalid.doubleValue]);
        assert(![inspection isNeckReadyForArmInspectionWithPanDegrees:invalid.doubleValue]);
    }
    assert(neckPackets(inspection).count == trimPackets);

    // Left-arm interactions use the slightly downward interaction camera,
    // retaining center-first staging, ramp settling and manual priority.
    inspection = activeNeck();
    inspection.commandedUpperNeckTiltTarget = 5650;
    assert(![inspection prepareNeckForArmInteraction]);
    assert(![inspection isNeckReadyForArmInteraction]);
    settle(inspection);
    assert(![inspection prepareNeckForArmInteraction]);
    assert(inspection.commandedLowerNeckTiltTarget == ROBNeckSafetyUprightLowerTarget);
    assert(inspection.commandedUpperNeckTiltTarget == ROBNeckSafetyArmInteractionUpperTarget);
    assert(![inspection isNeckReadyForArmInteraction]);
    render(inspection, 6000, 6011, 5650, NO);
    assert(inspection.commandedUpperNeckTiltTarget == ROBNeckSafetyArmInteractionUpperTarget);
    settle(inspection);
    assert([inspection prepareNeckForArmInteraction]);
    assert([inspection isNeckReadyForArmInteraction]);
    assert(![inspection isNeckReadyForArmInspectionWithPanDegrees:0]);
    NSUInteger interactionPackets = neckPackets(inspection).count;
    assert(![inspection stageNeckForArmViewWithPanDegrees:0 upperTarget:9000]);
    assert(![inspection isNeckReadyForArmViewWithPanDegrees:0 upperTarget:9000]);
    assert(neckPackets(inspection).count == interactionPackets);
    render(inspection, 6000, 6011, 6807, YES);
    assert(![inspection prepareNeckForArmInteraction]);

    // Each startup phase reaches the wire once despite passive renders and
    // face detections throughout the staged movement, with both the factory
    // limits and the incident's saved safety configuration.
    NeckFixture *box;
    for (int savedConfig = 0; savedConfig < 2; savedConfig++) {
    fixtureIncidentSafetyConfiguration = savedConfig;
    box = unknownNeck();
    assert([box startAutomaticNeckStartup] == ROBNeckCommandDispositionAppliedCommand);
    assert(neckPackets(box).count == 2);
    for (int phase = 0; phase < 3; phase++) {
        NSUInteger before = neckPackets(box).count;
        for (int tick = 0; tick < 100; tick++) {
            assert(!box.personTrackingMayUpdateNeck);
            assert([box requestPersonTrackingPanTarget:6200 desiredUpperTarget:6950]
                == ROBNeckCommandDispositionHeldForSafety);
            render(box, 6200, 7014, 6100, NO);
        }
        assert(neckPackets(box).count == before);
        fixtureNow = box.scheduledAt + 0.001;
        [box advanceSafeNeckStartupForGeneration:box.safeNeckStartupGeneration];
    }
    assert(!box.safeNeckStartupInProgress);
    assert(([neckPackets(box) isEqualToArray:@[@[@0, @0], @[@1, @6011, @6906],
                                               @[@0, @5799], @[@1, @7014, @7698]]]));
    for (int i = 0; i < 100; i++) render(box, 5799, 7014, 7698, NO);
    assert(neckPackets(box).count == 4);
    }
    fixtureIncidentSafetyConfiguration = NO;

    // A pan-only correction emits one packet. 100 competing observations and
    // stale UI renders during its ramp cannot reverse it or restart its clock.
    box = activeNeck();
    double startedAt = fixtureNow;
    assert([box requestPersonTrackingPanTarget:6066 desiredUpperTarget:6906]
        == ROBNeckCommandDispositionAppliedCommand);
    assert(([neckPackets(box) isEqualToArray:@[@[@0, @6066]]]));
    double readyAt = box.personTrackingCorrectionReadyAtUptime;
    double expectedWait = ROBNeckSafetyMaestroMotionDuration(6000, 6066, 20, 2) + 0.1;
    assert(fabs(readyAt - startedAt - expectedWait) < 0.000001);
    for (int tick = 0; tick < 100; tick++) {
        fixtureNow = startedAt + (readyAt - startedAt) * tick / 100.0;
        assert([box requestPersonTrackingPanTarget:5900 desiredUpperTarget:6910]
            == ROBNeckCommandDispositionHeldForSafety);
        render(box, 5800, 7014, 6100, NO);
    }
    assert(neckPackets(box).count == 1);
    assert(box.personTrackingCorrectionReadyAtUptime == readyAt);
    fixtureNow = readyAt + 0.001;
    assert([box requestPersonTrackingPanTarget:6066 desiredUpperTarget:6906]
        == ROBNeckCommandDispositionAppliedCommand);
    assert(neckPackets(box).count == 1); // steady pose writes nothing
    assert(box.personTrackingCorrectionReadyAtUptime == readyAt);
    assert([box requestPersonTrackingPanTarget:6066 desiredUpperTarget:6920]
        == ROBNeckCommandDispositionAppliedCommand);
    assert(([neckPackets(box).lastObject isEqualToArray:@[@2, @6920]]));

    // Manual changes bypass the tracking cadence immediately. Tracking cannot
    // steal any owner or issue a deferred command when that owner releases.
    render(box, 6030, 6011, 6920, YES);
    assert(box.commandedNeckPanTarget == 6030);
    assert(!box.personTrackingMayUpdateNeck);
    NSUInteger manualCount = neckPackets(box).count;
    assert([box requestPersonTrackingPanTarget:5900 desiredUpperTarget:6906]
        == ROBNeckCommandDispositionHeldForSafety);
    assert(neckPackets(box).count == manualCount);
    fixtureNow = box.manualNeckOverrideUntil + 1;
    settle(box);
    for (NSString *lease in @[@"gestureNeckAuthorityUntil", @"visionNeckAuthorityUntil",
                              @"manualNeckOverrideUntil"]) {
        [box setValue:@(fixtureNow + 1) forKey:lease];
        assert(!box.personTrackingMayUpdateNeck);
        [box setValue:@0 forKey:lease];
    }
    for (NSString *flag in @[@"safeNeckStartupInProgress", @"personTrackingUprightTransitionActive",
                             @"personTrackingPostureSequenceActive", @"torsoNeckAuthorityRequiresOperatorAction"]) {
        [box setValue:@YES forKey:flag];
        assert(!box.personTrackingMayUpdateNeck);
        [box setValue:@NO forKey:flag];
    }
    assert(box.personTrackingMayUpdateNeck);
    [ROBArmRoutineCoordinator shared].ownsPhysicalMotion = YES;
    assert(!box.personTrackingMayUpdateNeck);
    NSUInteger beforeRoutine = neckPackets(box).count;
    assert([box requestPersonTrackingPanTarget:5900 desiredUpperTarget:6906]
        == ROBNeckCommandDispositionHeldForSafety);
    render(box, 5800, 7014, 6100, NO);
    assert(neckPackets(box).count == beforeRoutine);
    [ROBArmRoutineCoordinator shared].ownsPhysicalMotion = NO;
    assert(box.personTrackingMayUpdateNeck);
    box.neckCommandSource = kROBFollowTrackingClearanceSource;
    assert(!box.personTrackingMayUpdateNeck);
    box.personFollowTrackingPrepared = YES;
    assert(box.personTrackingMayUpdateNeck);
    assert(neckPackets(box).count == manualCount);
    assert([box requestPersonTrackingPanTarget:0 desiredUpperTarget:6906]
        == ROBNeckCommandDispositionRejected);

    // A failed second packet invalidates every cached target. Reconnect/unknown
    // startup must resend even targets successfully written before the failure.
    box = activeNeck();
    box.failWriteNumber = 2;
    assert([box requestPersonTrackingPanTarget:6070 desiredUpperTarget:6930]
        == ROBNeckCommandDispositionRejected);
    assert(!box.neckCommandStateKnown && !box.personTrackingMayUpdateNeck);
    box.failWriteNumber = 0;
    NSUInteger beforeRecovery = neckPackets(box).count;
    assert([box startSafeNeckStartup] == ROBNeckCommandDispositionAppliedCommand);
    assert(neckPackets(box).count == beforeRecovery + 2);

    // A settled wide pan already lies inside the full-clearance band for a
    // small explicit lower-neck change. Preserve that pan, update lower/upper
    // together, and retain the actual ramp deadline without a centering packet.
    for (NSNumber *widePan in @[@4500, @7500]) {
        for (NSNumber *nearLower in @[@5811, @6211]) {
            box = activeNeck();
            box.commandedNeckPanTarget = widePan.intValue;
            box.commandedNeckPanDegrees = (widePan.doubleValue - 6000) / 33.3333333333;
            double beforeSmallLower = fixtureNow;
            assert([box requestOperatorNeckPosePanTarget:widePan.intValue
                        lowerTarget:nearLower.intValue upperTarget:6906]
                == ROBNeckCommandDispositionAppliedCommand);
            NSArray *expectedPair = @[@[@1, nearLower, @6906]];
            assert([neckPackets(box) isEqualToArray:expectedPair]);
            assert(box.commandedNeckPanTarget == widePan.intValue);
            assert(box.commandedLowerNeckTiltTarget == nearLower.intValue);
            assert(box.commandedUpperNeckTiltTarget == 6906);
            double smallLowerReadyAt = box.neckCommandReadyAtUptime;
            double expectedLowerWait = ROBNeckSafetyMaestroMotionDuration(6011, nearLower.intValue, 20, 2)
                + kROBNeckClearanceSettleSeconds;
            assert(fabs(smallLowerReadyAt - beforeSmallLower - expectedLowerWait) < 0.000001);
            for (int repeat = 0; repeat < 100; repeat++) {
                assert([box requestOperatorNeckPosePanTarget:widePan.intValue
                            lowerTarget:nearLower.intValue upperTarget:6906]
                    == ROBNeckCommandDispositionAppliedCommand);
            }
            assert([neckPackets(box) isEqualToArray:expectedPair]);
            assert(box.neckCommandReadyAtUptime == smallLowerReadyAt);
            settle(box);
            assert(fabs(box.currentNeckPanMinimumDegrees + 60) < 0.000001
                && fabs(box.currentNeckPanMaximumDegrees - 60) < 0.000001);

            // Retaining a near-upright pose must not grant arbitrary automatic
            // lower travel when the existing counter-rotation calibration is
            // unconfirmed. This is a different path from an explicit operator
            // endpoint request and still holds without sending any packet.
            box = activeNeck();
            box.neckSafetyCalibrationConfirmed = NO;
            box.commandedNeckPanTarget = widePan.intValue;
            assert([box applySafeNeckPanTarget:widePan.intValue lowerTiltTarget:nearLower.intValue
                        desiredUpperTarget:6906 includeLower:YES allowSupervisedLowerRecovery:NO
                        source:@"Gesture: unconfirmed near-upright fixture"]
                == ROBNeckCommandDispositionHeldForSafety);
            assert(box.commandedLowerNeckTiltTarget == 6011);
            assert(box.commandedNeckPanTarget == widePan.intValue);
            assert(neckPackets(box).count == 0);
            assert([box.neckCommandSafetyStatus containsString:@"LOWER HELD: CALIBRATION REQUIRED"]);
        }
    }

    // The bounded forward-overlook extension accepts the observed raw pan
    // endpoint without recentering. The gateway still sends one exact coupled
    // lower/upper packet, waits for its real ramp, and deduplicates repeats.
    box = activeNeck();
    box.commandedNeckPanTarget = 7333;
    box.commandedNeckPanDegrees = (7333.0 - 6000) / 33.3333333333;
    box.commandedLowerNeckTiltTarget = 6495;
    box.commandedUpperNeckTiltTarget = 5700;
    box.panEnvelopeLowerTarget = 6495;
    double beforeOverlook = fixtureNow;
    assert([box requestOperatorNeckPosePanTarget:7333 lowerTarget:6645 upperTarget:5700]
        == ROBNeckCommandDispositionAppliedCommand);
    NSArray *overlookPair = @[@[@1, @6645, @5700]];
    assert([neckPackets(box) isEqualToArray:overlookPair]);
    assert(box.commandedNeckPanTarget == 7333);
    assert(box.commandedLowerNeckTiltTarget == 6645);
    assert(box.commandedUpperNeckTiltTarget == 5700);
    double overlookReadyAt = box.neckCommandReadyAtUptime;
    double expectedOverlookWait = ROBNeckSafetyMaestroMotionDuration(6495, 6645, 20, 2)
        + kROBNeckClearanceSettleSeconds;
    assert(fabs(overlookReadyAt - beforeOverlook - expectedOverlookWait) < 0.000001);
    for (int repeat = 0; repeat < 100; repeat++) {
        assert([box requestOperatorNeckPosePanTarget:7333 lowerTarget:6645 upperTarget:5700]
            == ROBNeckCommandDispositionAppliedCommand);
    }
    assert([neckPackets(box) isEqualToArray:overlookPair]);
    assert(box.neckCommandReadyAtUptime == overlookReadyAt);
    settle(box);
    assert(fabs(box.currentNeckPanMinimumDegrees + 15) < 0.000001);
    assert(fabs(box.currentNeckPanMaximumDegrees - (7333.0 - 6000) / 33.3333333333) < 0.000001);

    // A single raw pan unit beyond the extension must stage before lowering;
    // a wider initial pan does the same. One lower unit beyond 6645 must instead
    // retain the existing asymmetric forward window (+2.1 degrees, raw 6070).
    for (NSArray<NSNumber *> *transition in @[@[@7334, @6645, @7333],
                                             @[@7500, @6645, @7333],
                                             @[@7333, @6646, @6070]]) {
        int originalPan = transition[0].intValue;
        int destinationLower = transition[1].intValue;
        int stagedPan = transition[2].intValue;
        box = activeNeck();
        box.commandedNeckPanTarget = originalPan;
        box.commandedNeckPanDegrees = (originalPan - 6000.0) / 33.3333333333;
        box.commandedLowerNeckTiltTarget = 6495;
        box.commandedUpperNeckTiltTarget = 5700;
        box.panEnvelopeLowerTarget = 6495;
        assert([box requestOperatorNeckPosePanTarget:originalPan lowerTarget:destinationLower upperTarget:5700]
            == ROBNeckCommandDispositionHeldForSafety);
        NSArray *panOnly = @[@[@0, @(stagedPan)]];
        assert([neckPackets(box) isEqualToArray:panOnly]);
        assert(box.commandedLowerNeckTiltTarget == 6495);
        assert(box.commandedUpperNeckTiltTarget == 5700);
        assert(box.commandedNeckPanTarget == stagedPan);
        double stagedReadyAt = box.neckCommandReadyAtUptime;
        for (int repeat = 0; repeat < 25; repeat++) {
            assert([box requestOperatorNeckPosePanTarget:originalPan lowerTarget:destinationLower upperTarget:5700]
                == ROBNeckCommandDispositionHeldForSafety);
        }
        assert([neckPackets(box) isEqualToArray:panOnly]);
        assert(box.neckCommandReadyAtUptime == stagedReadyAt);
        settle(box);
        assert([box requestOperatorNeckPosePanTarget:originalPan lowerTarget:destinationLower upperTarget:5700]
            == ROBNeckCommandDispositionAppliedCommand);
        NSArray *stagedThenCoupled = @[@[@0, @(stagedPan)], @[@1, @(destinationLower), @5700]];
        assert([neckPackets(box) isEqualToArray:stagedThenCoupled]);
        assert(box.commandedLowerNeckTiltTarget == destinationLower);
        assert(box.commandedUpperNeckTiltTarget == 5700);
        assert(box.commandedNeckPanTarget == stagedPan);
        settle(box);
        assert(fabs(box.currentNeckPanMinimumDegrees + 15) < 0.000001);
        double expectedMaximum = destinationLower == 6645
            ? (7333.0 - 6000) / 33.3333333333 : 2.1;
        assert(fabs(box.currentNeckPanMaximumDegrees - expectedMaximum) < 0.000001);
    }

    // Actual envelope tightening still stages pan first. The near-upright
    // retention behavior must not release lower motion while a wide pan lies
    // outside either the forward window or the below-clearance symmetric one.
    for (NSArray<NSNumber *> *transition in @[@[@4500, @7000, @5500], @[@7500, @4999, @7000]]) {
        int originalPan = transition[0].intValue;
        int destinationLower = transition[1].intValue;
        int stagedPan = transition[2].intValue;
        box = activeNeck();
        box.commandedNeckPanTarget = originalPan;
        assert([box requestOperatorNeckPosePanTarget:originalPan lowerTarget:destinationLower upperTarget:6906]
            == ROBNeckCommandDispositionHeldForSafety);
        NSArray *panOnly = @[@[@0, @(stagedPan)]];
        assert([neckPackets(box) isEqualToArray:panOnly]);
        assert(box.commandedLowerNeckTiltTarget == 6011);
        assert(box.commandedNeckPanTarget == stagedPan);
        double stagedReadyAt = box.neckCommandReadyAtUptime;
        for (int repeat = 0; repeat < 25; repeat++) {
            assert([box requestOperatorNeckPosePanTarget:originalPan lowerTarget:destinationLower upperTarget:6906]
                == ROBNeckCommandDispositionHeldForSafety);
        }
        assert([neckPackets(box) isEqualToArray:panOnly]);
        assert(box.neckCommandReadyAtUptime == stagedReadyAt);
        settle(box);
        assert([box requestOperatorNeckPosePanTarget:originalPan lowerTarget:destinationLower upperTarget:6906]
            == ROBNeckCommandDispositionAppliedCommand);
        NSArray *stagedThenCoupled = @[@[@0, @(stagedPan)], @[@1, @(destinationLower), @6906]];
        assert([neckPackets(box) isEqualToArray:stagedThenCoupled]);
        assert(box.commandedLowerNeckTiltTarget == destinationLower);
        assert(box.commandedNeckPanTarget == stagedPan);
    }

    // OFF and a changed lower pose retain the coupled safety path. Repeated
    // exact requests must not keep sending either channel or extend settling.
    box = activeNeck();
    assert([box requestOperatorNeckPosePanTarget:6000 lowerTarget:6100 upperTarget:6900]
        == ROBNeckCommandDispositionAppliedCommand);
    assert(([neckPackets(box) isEqualToArray:@[@[@1, @6100, @6900]]]));
    double settleAt = box.neckCommandReadyAtUptime;
    for (int i = 0; i < 100; i++) {
        [box requestOperatorNeckPosePanTarget:6000 lowerTarget:6100 upperTarget:6900];
    }
    assert(neckPackets(box).count == 1 && box.neckCommandReadyAtUptime == settleAt);
    settle(box);
    render(box, 0, 0, 0, YES);
    settle(box);
    render(box, 0, 0, 0, YES);
    assert(box.neckCommandStateKnown);
    assert(box.commandedNeckPanTarget == 0 && box.commandedLowerNeckTiltTarget == 0
           && box.commandedUpperNeckTiltTarget == 0);
    assert(!box.personTrackingMayUpdateNeck);
    NSUInteger offCount = neckPackets(box).count;
    render(box, 0, 0, 0, NO);
    assert(neckPackets(box).count == offCount);
    // Workspace search retains an explicitly selected forward lower-neck pose.
    // Pan and upper commands still use production output/ramp/envelope gates.
    for (NSNumber *lower in @[@6411, @6819]) {
        NeckFixture *scan = activeNeck();
        scan.neckSafetyCalibrationConfirmed = NO;
        scan.commandedLowerNeckTiltTarget = lower.intValue;
        scan.panEnvelopeLowerTarget = lower.intValue;
        ROBNeckSafetyConfig config = [scan neckSafetyConfiguration];
        int32_t center = 0;
        assert(ROBNeckSafetyPanDegreesToTarget(&config, 0, &center));
        scan.commandedNeckPanTarget = center;
        scan.commandedNeckPanDegrees = 0;
        for (int tick=0; tick<10; tick++) {
            [scan prepareNeckForWorkspaceSearchWithPanDegrees:0 upperTarget:6100];
            settle(scan);
        }
        assert([scan isNeckReadyForWorkspaceSearchWithPanDegrees:0 upperTarget:6100]);
        assert(scan.commandedLowerNeckTiltTarget == lower.intValue);
        for (NSArray *packet in neckPackets(scan)) assert([packet[0] intValue] != 1);
        NSUInteger count = neckPackets(scan).count;
        scan.manualNeckOverrideUntil = fixtureNow + 10;
        assert(![scan prepareNeckForWorkspaceSearchWithPanDegrees:0 upperTarget:6200]);
        assert(neckPackets(scan).count == count);
        scan.manualNeckOverrideUntil = 0;
        assert(![scan prepareNeckForWorkspaceSearchWithPanDegrees:90 upperTarget:6100]);
        assert(scan.commandedLowerNeckTiltTarget == lower.intValue);
        scan.lowerNeckTiltCommandKnown = NO;
        assert(![scan isNeckReadyForWorkspaceSearchWithPanDegrees:0 upperTarget:6100]);
        assert(![scan prepareNeckForWorkspaceSearchWithPanDegrees:0 upperTarget:6100]);
    }
    box = activeNeck();
    [ROBAnimationPlayback shared].isRunning = YES;
    assert([box applyAnimationMaestroValues:@{@"maestro.4":@6200}]);
    NSUInteger animationWrites = box.writes.count;
    assert(![box applyAnimationMaestroValues:@{@"maestro.8":@6000}]);
    assert(box.writes.count == animationWrites);
    assert([box applyAnimationMaestroValues:@{@"maestro.0":@6000}]);
    assert(box.animationNeckActive);
    [box endAnimationOutputs];
    assert(!box.animationNeckActive && box.torsoNeckAuthorityRequiresOperatorAction);
    assert(!box.personTrackingMayUpdateNeck);
    box.neckPanCommandKnown = NO;
    assert([box animationMaestroSnapshot][@"maestro.0"] == nil);
    box.lowerNeckTiltCommandKnown = NO;
    assert(![box applyAnimationMaestroValues:@{@"maestro.0":@6000}]);
    [ROBAnimationPlayback shared].isRunning = NO;
    assert(![box applyAnimationMaestroValues:@{@"maestro.4":@6300}]);
    puts("Animation Maestro gateway: reserved channels rejected, native run required, neck Stop discards future staging");
    puts("ROB neck output runtime fixtures passed: startup, pacing, deduplication, ownership, recovery, near-upright wide-pan pairs, forward-overlook endpoint/staging, tightening, unconfirmed automatic holds, OFF");
} }
'''

replacements = {
    "CONSTANTS": constants, "HELPERS": helpers, "NOTIFICATIONS": notifications,
    "PROPERTIES": "\n".join(properties.values()),
    "DECLARATIONS": "\n".join(m[:m.index("{")].strip() + ";" for m in methods),
    "PRODUCTION": production.replace("NSProcessInfo.processInfo.systemUptime", "fixtureNow"),
}
for key, value in replacements.items():
    harness = harness.replace("/* " + key + " */", value)

with tempfile.TemporaryDirectory(prefix="rob-neck-output-") as directory:
    source = Path(directory) / "fixture.m"
    binary = Path(directory) / "ROBNeckOutputFixture"
    source.write_text(harness)
    subprocess.run([
        "clang", "-fobjc-arc", "-framework", "Cocoa", "-I", str(ROOT / "Cerebro"),
        str(source), str(ROOT / "Cerebro/ROBNeckSafetyPolicy.c"), "-o", str(binary),
    ], check=True)
    result = subprocess.run(
        [str(binary), "-ROBNeckCommandTrace", "YES"], capture_output=True, text=True,
    )
    if result.returncode:
        print(result.stdout + result.stderr)
        result.check_returncode()
    assert "Neck TX" in result.stderr
    assert "source=Torso face tracking channel=0 targets=6066" in result.stderr
    assert "channel=1 targets=6011,6906" in result.stderr
    print(result.stdout, end="")
