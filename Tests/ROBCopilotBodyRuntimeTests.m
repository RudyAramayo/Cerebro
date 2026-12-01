// Run against the built app dylib. Every external service reachable from the dispatcher is replaced before allocating it.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>

typedef void (^Receipt)(NSDictionary *);
@interface NSObject (BodyEntry)
- (void)robAI:(id)ai copilotTool:(NSString *)tool arguments:(NSDictionary *)args reply:(Receipt)reply;
@end

static void check(BOOL ok, NSString *message) {
    if (!ok) { fprintf(stderr, "%s\n", message.UTF8String); exit(2); }
}
@interface BodyStandIn : NSObject
@property BOOL parked;
@property BOOL torsoReady;
@property BOOL personClear;
@property BOOL active;
@property BOOL basePortConnected;
@property (copy) NSString *command;
@property (strong) NSNumber *degrees;
@property (strong) NSNumber *duration;
@property (strong) NSNumber *radius;
@property (strong) NSArray *offset;
@end
@implementation BodyStandIn
- (BOOL)accessoryOutputsParkedForCamera { return self.parked; }
- (BOOL)copilotPersonClearance { return self.personClear; }
- (BOOL)isRunning { return NO; }
- (BOOL)isArmed { return NO; }
- (BOOL)isExecuting { return NO; }
- (BOOL)isPending { return NO; }
- (BOOL)isLocalLeverHeld { return NO; }
- (BOOL)hasReviewedTurn { return NO; }
- (BOOL)ownsPhysicalMotion { return NO; }
- (BOOL)cameraHoldActive { return NO; }
- (BOOL)standingLocalCanCampaignActive { return NO; }
- (BOOL)standingCanCampaignMayHoldPayload { return NO; }
- (BOOL)isPreparingPreviewedCanObservation { return NO; }
- (BOOL)isBasePortConnected { return self.basePortConnected; }
- (NSString *)masterControllerID { return @"Brain"; }
- (NSDictionary *)standingLocalCanCampaignState { return nil; }
- (NSDictionary *)lastReport { return @{}; }
- (NSDictionary *)copilotArmInventory { return @{@"left":@{}, @"right":@{}}; }
- (NSDictionary *)capabilitySnapshot { return @{@"status":@"idle"}; }
- (NSDictionary *)copilotStatus {
    return self.torsoReady ? @{@"status":@"ready",@"source":@"tic_count_estimate"} : @{@"status":@"blocked",@"detail":@"No fresh body feedback."};
}
- (void)startReviewedTurn:(double)degrees fromState:(NSDictionary *)state ownerAvailable:(BOOL (^)(void))owner completion:(Receipt)done {
    check(owner(), @"Torso review lost stand-in ownership"); self.degrees = @(degrees);
    done(@{@"status":@"completed",@"physical_arrival_verified":@NO});
}
- (void)performCopilotSpokenCommand:(NSString *)command target:(NSString *)target completion:(Receipt)done {
    self.command = command; done(@{@"status":@"accepted_unverified"});
}
- (void)previewReachForArm:(NSString *)side forwardCM:(double)x leftCM:(double)y upCM:(double)z completion:(Receipt)done {
    self.offset = @[side,@(x),@(y),@(z)]; done(@{@"status":@"simulated",@"motor_output":@NO,@"execution_available":@NO});
}
- (NSDictionary *)startSpokenCopilotRoamForSeconds:(NSInteger)duration radiusMeters:(double)radius {
    self.duration = @(duration); self.radius = @(radius); return @{@"status":@"accepted"};
}
- (NSDictionary *)applyLoiterControl:(NSDictionary *)args callID:(NSString *)call {
    self.command = args[@"command"]; return @{@"status":@"active", @"session_id":@"fixture-roam"};
}
@end

static Class native(NSString *name) {
    Class cls = NSClassFromString(name) ?: NSClassFromString([@"Cerebro." stringByAppendingString:name]);
    check(cls != Nil, [@"Missing class " stringByAppendingString:name]); return cls;
}
static void replace(Class cls, NSString *selector, id block, BOOL classMethod) {
    SEL s = NSSelectorFromString(selector);
    Method m = classMethod ? class_getClassMethod(cls, s) : class_getInstanceMethod(cls, s);
    check(m != NULL, [@"Missing selector " stringByAppendingString:selector]);
    method_setImplementation(m, imp_implementationWithBlock(block));
}
int main(int argc, char **argv) { @autoreleasepool {
    check(argc == 2 && dlopen(argv[1], RTLD_NOW|RTLD_LOCAL), @"Expected the built Cerebro dylib");
    BodyStandIn *fake = [BodyStandIn new];
    fake.parked = fake.personClear = fake.torsoReady = fake.basePortConnected = YES;
    for (NSString *name in @[@"ROBArmRoutineCoordinator", @"ROBTorsoControlCenter", @"ROBBubbleRuntime", @"ROBControllerArmApproval",
        @"ROBLocalAgentBridge", @"ROBRecycleMissionCoordinator", @"ROBAnimationPlayback", @"ROBShowMotionCoordinator", @"ROBAmberGestureExecutor",
        @"ROBGripperStartupCalibration", @"ROBNeckQRCalibration", @"ROBAmberStackMaintenanceController", @"ROBWorkspaceSearch", @"ROBLeftArmTrial"]) {
        replace(native(name), @"shared", ^id(id self) { return fake; }, YES);
    }
    Class main = native(@"ROBMainViewController");
    replace(main, @"shutdownCerebroRuntime", ^(id self) {}, NO);
    replace(main, @"copilotCameraHeadStatus", ^id(id self) { return @{@"status":@"blocked"}; }, NO);
    replace(main, @"appendConversationText:fromUser:", ^(id self, NSString *text, BOOL user) {}, NO);
    __block void (^pending)(void); __block NSString *action; __block NSString *cue;
    replace(main, @"reviewCopilotAction:cue:perform:reply:", ^(id self, NSString *a, NSString *c, void (^perform)(void), Receipt r) {
        pending = [perform copy]; action = a; cue = c;
    }, NO);
    id controller = class_createInstance(main, 0);
    [controller setValue:fake forKey:@"serialBox"]; [controller setValue:fake forKey:@"autonomyCoordinator"];
    __block NSDictionary *result;
    void (^route)(NSString *,NSDictionary *) = ^(NSString *name, NSDictionary *args) {
        pending = nil; result = nil; action = nil; cue = nil;
        [controller robAI:nil copilotTool:name arguments:args reply:^(NSDictionary *r) { result = r; }];
    };
    route(@"robot_capabilities", @{});
    check(result[@"physical_arms"][@"left"] && result[@"physical_arms"][@"right"] &&
          [result[@"treads"][@"physical_sides"] isEqual:@[@"left",@"right"]] && [result[@"torso_yaw"][@"status"] isEqual:@"ready"] &&
          [result[@"arm_commands"] containsObject:@"prepare"] && [result[@"arm_commands"] containsObject:@"right_recycle_can"], @"Body inventory missing an axis or task");
    for (NSString *cmd in @[@"prepare",@"grab",@"left_search_workspace",@"left_recycle_can",@"right_pickup_can",@"right_recycle_can"]) {
        fake.command = nil; route(@"arm_control", @{@"command":cmd});
        check(pending && !fake.command && [cue hasPrefix:@"Start filming now."], @"Arm ran before review");
        pending(); check([fake.command isEqual:cmd] && [result[@"status"] isEqual:@"accepted_unverified"], @"Arm dispatch/receipt changed physical task");
    }
    route(@"torso_control", @{@"command":@"turn_relative",@"degrees":@-7.5});
    check(pending && !fake.degrees && [action containsString:@"7.5 degrees right"], @"Reviewed torso sign or scope changed");
    pending(); check([fake.degrees isEqual:@-7.5] && ![result[@"physical_arrival_verified"] boolValue], @"Torso dispatch sign or evidence incorrect");
    fake.parked = NO;
    route(@"torso_control", @{@"command":@"turn_relative",@"degrees":@3}); check(!pending && [result[@"status"] isEqual:@"blocked"], @"Live accessory bypassed torso interlock");
    fake.parked = YES; fake.torsoReady = NO;
    route(@"torso_control", @{@"command":@"status"}); check([result[@"detail"] isEqual:@"No fresh body feedback."], @"Unavailable torso status obscured reason");
    for (id bad in @[@YES, @"4", @16, @0]) { route(@"torso_control", @{@"command":@"turn_relative",@"degrees":bad}); check([result[@"status"] isEqual:@"rejected"], @"Invalid torso value accepted"); }
    for (NSString *side in @[@"left",@"right"]) {
        route(@"arm_reach_preview", @{@"arm":side,@"forward_cm":@2,@"left_cm":@-3,@"up_cm":@4});
        check(!pending && [fake.offset isEqual:@[side,@2,@-3,@4]] && result[@"execution_available"] && ![result[@"execution_available"] boolValue], @"Arm preview signs, physical side or execution scope lost");
    }
    route(@"arm_control", @{@"command":@"move_xyz"}); check([result[@"status"] isEqual:@"rejected"], @"Unreviewed XYZ motion exposed");
    route(@"loiter_control", @{@"command":@"start",@"duration_seconds":@4,@"radius_m":@0.35}); check(pending && !fake.duration && [action containsString:@"4 seconds within 0.35 meters"], @"Custom roam scope missing from review");
    pending(); check([fake.duration isEqual:@4] && [fake.radius isEqual:@0.35], @"Custom roam scope not passed to native planner");
    for (NSString *command in @[@"status", @"pause", @"resume", @"turn_left", @"turn_right"]) {
        NSDictionary *args = [command isEqual:@"status"] ? @{@"command":command} : @{@"command":command,@"session_id":@"fixture-roam"};
        route(@"loiter_control",args); if (pending) pending(); check([fake.command isEqual:command], @"Wrong high-level tread command");
    }
    route(@"loiter_control", @{@"command":@"start",@"duration_seconds":@1.5}); check([result[@"status"] isEqual:@"rejected"], @"Fractional duration accepted");
    route(@"loiter_control", @{@"command":@"start",@"radius_m":@YES}); check([result[@"status"] isEqual:@"rejected"], @"Boolean radius accepted");
    puts("Built body dispatcher passed: body inventory, six reviewed arm tasks, left/right model preview, unsupported XYZ denial, signed torso scope, relay and feedback vetoes, scoped roam duration and radius, steering, malformed values. All devices and approvals replaced.");
    return 0;
} }
