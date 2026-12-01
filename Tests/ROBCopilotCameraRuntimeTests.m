/// Compile with clang -fobjc-arc -framework AppKit and pass Cerebro.debug.dylib.
/// Uses the production tool dispatcher, replacing the microphone review,
/// external-owner check and serial object. No hardware, model or Messages I/O.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>

@interface NSObject (CameraFixture)
- (void)robAI:(id)ai copilotTool:(NSString *)tool arguments:(NSDictionary *)args reply:(void (^)(NSDictionary *))done;
- (void)copilotToolCancelled:(NSNotification *)notification;
- (void)updateCopilotCameraPerson:(id)person;
@end

@interface CameraStandIn : NSObject
@property NSInteger pan;
@property NSInteger maxPan;
@property NSUInteger revision;
@property NSTimeInterval neckCommandReadyAtUptime;
@property BOOL connected;
@property (strong) NSMutableArray *writes;
@end
@implementation CameraStandIn
- (NSDictionary *)reviewedCameraPanState {
    BOOL settling = self.connected && self.neckCommandReadyAtUptime > NSProcessInfo.processInfo.systemUptime;
    return @{@"status":self.connected && !settling ? @"ready" : @"blocked", @"detail":self.connected ? @"Fixture" : @"Disconnected",
             @"settling":@(settling), @"pan":@(self.pan), @"lower":@7014, @"upper":@6906, @"revision":@(self.revision),
             @"min_pan":@5500, @"max_pan":@(self.maxPan), @"targets_per_degree":@33.3333333333, @"measured_motion":@NO};
}
- (BOOL)requestReviewedCameraPanTarget:(NSInteger)target expectedState:(NSDictionary *)expected {
    if (![expected isEqual:self.reviewedCameraPanState] || ![expected[@"status"] isEqual:@"ready"]) return NO;
    self.revision++; self.pan = target; [self.writes addObject:@(target)];
    self.neckCommandReadyAtUptime = NSProcessInfo.processInfo.systemUptime + 0.03;
    return YES;
}
@end

@interface FixtureHead : NSObject
@property double headX, confidence, capturedAtUptime;
@property BOOL hasHeadLandmarks;
@property (copy) NSString *source;
@end
@implementation FixtureHead @end

static NSString *action, *ownerBlock;
static void (^grant)(void);
static NSDictionary *receipt;
static int replies;
static void check(BOOL ok, NSString *message) {
    if (!ok) { fprintf(stderr, "FAILED %s\n", message.UTF8String); exit(1); }
}
static CameraStandIn *reset(id controller) {
    grant = nil; receipt = nil; replies = 0; ownerBlock = nil; action = nil;
    CameraStandIn *serial = [CameraStandIn new];
    serial.pan = 6000; serial.maxPan = 6070; serial.connected = YES;
    serial.writes = [NSMutableArray array];
    [controller setValue:serial forKey:@"serialBox"];
    return serial;
}
static void request(id controller, NSDictionary *args) {
    [controller robAI:nil copilotTool:@"camera_control" arguments:args reply:^(NSDictionary *result) { receipt = result; replies++; }];
}
static void tick(double seconds) { [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }
static void pose(id controller, double x, double age) {
    FixtureHead *head = [FixtureHead new];
    head.headX = x; head.confidence = .9; head.hasHeadLandmarks = YES; head.source = @"main-camera-pose";
    head.capturedAtUptime = NSProcessInfo.processInfo.systemUptime - age;
    [controller updateCopilotCameraPerson:head];
}
int main(int argc, char **argv) { @autoreleasepool {
    check(argc == 2 && dlopen(argv[1], RTLD_NOW | RTLD_LOCAL) != NULL, @"load built application");
    Class cls = NSClassFromString(@"ROBMainViewController");
    method_setImplementation(class_getInstanceMethod(cls, NSSelectorFromString(@"copilotCameraOwnerBlock")),
        imp_implementationWithBlock(^NSString *(id receiver) { return ownerBlock; }));
    method_setImplementation(class_getInstanceMethod(cls, NSSelectorFromString(@"reviewCopilotAction:cue:perform:reply:")),
        imp_implementationWithBlock(^(id receiver, NSString *review, NSString *cue, void (^perform)(void), void (^reply)(NSDictionary *)) {
        check([cue hasPrefix:@"Start filming now."], @"filming cue");
        action = review; grant = [perform copy];
    }));
    id controller = [[cls alloc] init];
    CameraStandIn *serial = reset(controller);
    request(controller, @{@"command":@"status"});
    check([receipt[@"status"] isEqual:@"ready"] && [receipt[@"front_image_ready"] isEqual:@NO] &&
        ![receipt[@"single_fresh_person"] boolValue] && !serial.writes.count, @"head ready while front image unavailable");
    request(controller, @{@"command":@"pan_left", @"angle":@90});
    check([receipt[@"status"] isEqual:@"rejected"] && !grant, @"invalid motion never enters review");
    serial = reset(controller);
    request(controller, @{@"command":@"pan_left_right"});
    check(!serial.writes.count && [action containsString:@"2.1 degrees left, then 8.0 degrees right"], @"actual clipped sweep spoken before dispatch");
    grant(); check(([serial.writes isEqual:@[@6070]]) && !receipt, @"left first");
    tick(.26);
    check(([serial.writes isEqual:@[@6070, @5734]]) && [receipt[@"status"] isEqual:@"commanded"] &&
        [receipt[@"legs_commanded"] intValue] == 2 && ![receipt[@"measured_motion"] boolValue], @"clearly bounded unmeasured sweep");
    serial = reset(controller); serial.maxPan = 6500;
    request(controller, @{@"command":@"glance"}); grant(); tick(.25);
    check(([serial.writes isEqual:@[@6133, @6000]]) && replies == 1, @"small expressive glance and return");
    serial = reset(controller); serial.maxPan = serial.pan;
    request(controller, @{@"command":@"pan_left_right"});
    check([receipt[@"status"] isEqual:@"blocked"] && !grant && !serial.writes.count, @"no partial sweep at initial limit");
    serial = reset(controller); serial.connected = NO; request(controller, @{@"command":@"pan_right"});
    check(!grant && [receipt[@"status"] isEqual:@"blocked"], @"disconnected");
    serial = reset(controller); request(controller, @{@"command":@"pan_left_right"}); serial.revision++; grant();
    check([receipt[@"status"] isEqual:@"blocked"] && !serial.writes.count, @"pose changed during review");
    serial = reset(controller); request(controller, @{@"command":@"pan_left_right"}); grant();
    [controller copilotToolCancelled:nil]; tick(.23);
    check(replies == 1 && [receipt[@"status"] isEqual:@"cancelled"] && serial.writes.count == 1, @"late second leg discarded");
    serial = reset(controller); request(controller, @{@"command":@"pan_left_right"}); grant(); ownerBlock = @"Relay no longer commanded off."; tick(.25);
    check([receipt[@"status"] isEqual:@"blocked"] && [receipt[@"legs_commanded"] intValue] == 1 && serial.writes.count == 1, @"owner or interlock revoked between legs");
    serial = reset(controller); pose(controller, .1, 2); request(controller, @{@"command":@"track_person"});
    check(!grant && !serial.writes.count && [receipt[@"status"] isEqual:@"blocked"], @"stale observation blocks tracking");
    serial = reset(controller); pose(controller, .1, .01); request(controller, @{@"command":@"track_person"}); grant();
    check(!serial.writes.count, @"pre-grant observation cannot drive output");
    pose(controller,.1,0); tick(.18);
    check(([serial.writes isEqual:@[@6070]]), @"one fresh left observation commands pan");
    pose(controller,.9,0); tick(.21);
    check(serial.writes.count == 2 && [serial.writes.lastObject integerValue] < 6070, @"fresh right head observation corrects direction");
    [controller updateCopilotCameraPerson:nil]; tick(.22);
    check([receipt[@"status"] isEqual:@"blocked"] && serial.writes.count == 2 && replies == 1, @"visible head lost ends session and invalidates scheduled work");
    serial = reset(controller); pose(controller,.5,.01); request(controller,@{@"command":@"track_person"}); grant();
    for (int i=0; i<42; i++) { pose(controller,.5,0); tick(.2); }
    check(!serial.writes.count && [receipt[@"status"] isEqual:@"completed"] && replies == 1, @"centered person, eight-second expiry, no output");
    puts("Built camera control passed: readiness, clipped sweep, glance, review, cancellation, relay veto, live pose corrections, loss and expiry. Isolated stand-ins only.");
    fflush(stdout); _Exit(0);
} }
