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
- (BOOL)robAI:(id)ai hasCurrentSpokenInteraction:(NSString *)identifier;
- (void)robAI:(id)ai cameraForSpokenInteraction:(NSString *)identifier arguments:(NSDictionary *)args reply:(void (^)(NSDictionary *))done;
- (void)closeCopilotVoiceConversationWithAcknowledgement:(BOOL)acknowledge;
@end

@interface CameraStandIn : NSObject
@property NSInteger pan;
@property NSInteger maxPan;
@property NSUInteger revision;
@property NSTimeInterval neckCommandReadyAtUptime;
@property BOOL connected;
@property BOOL calibration;
@property NSInteger lower, upper, minimumUpper;
@property (strong) NSMutableArray *writes;
@end
@implementation CameraStandIn
- (NSDictionary *)reviewedCameraPanState {
    BOOL settling = self.connected && self.neckCommandReadyAtUptime > NSProcessInfo.processInfo.systemUptime;
    return @{@"status":self.connected && !settling ? @"ready" : @"blocked", @"detail":self.connected ? @"Fixture" : @"Disconnected",
             @"settling":@(settling), @"pan":@(self.pan), @"lower":@(self.lower), @"upper":@(self.upper), @"revision":@(self.revision),
             @"calibration_confirmed":@(self.calibration), @"framing_limits":@[@6000,@4375,@7675,@(self.minimumUpper),@7790],
             @"min_pan":@5500, @"max_pan":@(self.maxPan), @"targets_per_degree":@33.3333333333, @"measured_motion":@NO};
}
- (BOOL)prepareNeckForArmInteraction {
    if (self.lower == 6011 && self.upper == 6306) return YES;
    self.lower = 6011; self.upper = 6306; self.pan = 6000; self.revision++;
    self.neckCommandReadyAtUptime = NSProcessInfo.processInfo.systemUptime + 0.02;
    [self.writes addObject:@"hands"];
    return NO;
}
- (BOOL)prepareNeckForArmInspection {
    if (self.lower == 6011 && self.upper == 5650) return YES;
    self.lower = 6011; self.upper = 5650; self.pan = 6000; self.revision++;
    self.neckCommandReadyAtUptime = NSProcessInfo.processInfo.systemUptime + 0.02;
    [self.writes addObject:@"work_surface"];
    return NO;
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

@interface FixtureCameraSpeech : NSObject
@property BOOL isLocalCopilotVoiceReady, assistantStatusInputSuppressed;
@property(copy) NSString *cue;
@property(copy) void (^spoken)(BOOL);
@end
@implementation FixtureCameraSpeech
- (BOOL)sayConversationalCameraFilmingCue:(NSString *)cue completion:(void (^)(BOOL))spoken {
    self.cue = cue; self.spoken = spoken; return YES;
}
@end

@interface FixtureCameraAI : NSObject @end
@implementation FixtureCameraAI
- (void)cancelCopilot {}
@end

static NSString *action, *ownerBlock;
static void (^grant)(void);
static NSDictionary *receipt;
static int replies;
static NSDictionary *syntheticScene;
static double attentionOffset, frameTime;
static void check(BOOL ok, NSString *message) {
    if (!ok) { fprintf(stderr, "FAILED %s\n", message.UTF8String); exit(1); }
}
static CameraStandIn *reset(id controller) {
    grant = nil; receipt = nil; replies = 0; ownerBlock = nil; action = nil;
    CameraStandIn *serial = [CameraStandIn new];
    serial.pan = 6000; serial.lower = 7014; serial.upper = 6906; serial.minimumUpper = 4300; serial.maxPan = 6070; serial.connected = YES;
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
    NSArray *range = receipt[@"pan_offset_range_degrees"];
    check(fabs([range[0] doubleValue] + 15.0) < .01 && fabs([range[1] doubleValue] - 2.1) < .01 &&
          [receipt[@"neck_framing"][@"detail"] containsString:@"confirmed neck calibration"], @"live range and tilt eligibility");
    for (id bad in @[@[], @[@YES], @[@"5"], @[@361], @[@(NAN)], @[@1,@2,@3,@4,@5]]) {
        request(controller, @{@"command":@"orient", @"pan_offsets_degrees":bad});
        check([receipt[@"status"] isEqual:@"rejected"] && !grant && !serial.writes.count, @"invalid model waypoint");
    }
    serial = reset(controller);
    request(controller, @{@"command":@"orient", @"pan_offsets_degrees":@[@180,@25,@(-7.5),@0]});
    check(!serial.writes.count && [action containsString:@"2.1 degrees left, then 7.5 degrees right, then back"], @"duplicate clipped target omitted; achievable direction reviewed");
    grant(); tick(.42);
    check(([serial.writes isEqual:@[@6070,@5750,@6000]]) && [receipt[@"clipped_to_envelope"] boolValue] &&
          [receipt[@"status"] isEqual:@"commanded"], @"dynamic arbitrary path and clipping receipt");
    serial = reset(controller);
    request(controller, @{@"command":@"orient", @"pan_offsets_degrees":@[@0]});
    check([receipt[@"status"] isEqual:@"completed"] && !grant && !serial.writes.count, @"zero offset is already satisfied");
    request(controller, @{@"command":@"frame", @"viewpoint":@"hands"});
    check([receipt[@"status"] isEqual:@"blocked"] && !grant && !serial.writes.count, @"unconfirmed framing calibration");
    serial = reset(controller); serial.calibration = YES; serial.minimumUpper = 6000;
    request(controller, @{@"command":@"status"});
    check(([receipt[@"neck_framing"][@"viewpoints"] isEqual:@[@"hands"]]) &&
          receipt[@"neck_framing"][@"blocked_viewpoints"][@"work_surface"], @"viewpoint eligibility respects individual saved limits");
    for (NSString *view in @[@"hands", @"work_surface"]) {
        serial = reset(controller); serial.calibration = YES;
        request(controller, @{@"command":@"frame", @"viewpoint":view});
        check(!serial.writes.count && [action containsString:@"upper camera"], @"framing reviewed before output");
        grant(); tick(.35);
        check(([serial.writes isEqual:@[view]]) && [receipt[@"status"] isEqual:@"commanded"] &&
            [receipt[@"command_stages_sent"] integerValue] == 1 && ![receipt[@"measured_motion"] boolValue],
            @"framing uses native upright stage and viewpoint");
    }
    serial = reset(controller); serial.calibration = YES;
    request(controller, @{@"command":@"frame", @"viewpoint":@"hands"}); serial.calibration = NO; grant();
    check([receipt[@"status"] isEqual:@"blocked"] && !serial.writes.count, @"framing calibration changed during review");
    serial = reset(controller);
    request(controller, @{@"command":@"attention"});
    check([receipt[@"status"] isEqual:@"blocked"] && !grant && !serial.writes.count, @"missing local scene blocks automatic eye movement");
    serial = reset(controller);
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
    // Use clocked local observations and the actual camera executor. The separate
    // room-attention policy tests exercise the Vision-derived decision itself.
    Class attentionClass = NSClassFromString(@"ROBCopilotRoomAttention");
    Method status = class_getClassMethod(attentionClass, NSSelectorFromString(@"sceneStatus"));
    Method plan = class_getInstanceMethod(attentionClass, NSSelectorFromString(@"nextPanAt:since:current:leftLimit:rightLimit:"));
    check(status && plan, @"loaded production attention interface");
    method_setImplementation(status, imp_implementationWithBlock(^NSDictionary *(id receiver) { return syntheticScene; }));
    method_setImplementation(plan, imp_implementationWithBlock(^NSNumber *(id receiver, double now, double since, double current, double left, double right) {
        return frameTime > since && now >= frameTime ? @(attentionOffset) : nil;
    }));
    serial = reset(controller); serial.maxPan = 6500;
    syntheticScene = @{@"available":@YES, @"observation":@"room_detail"};
    frameTime = NSProcessInfo.processInfo.systemUptime; attentionOffset = 5;
    request(controller, @{@"command":@"attention"});
    check(!serial.writes.count && [action containsString:@"forty-five seconds"] && [action containsString:@"8.0 degrees"], @"bounded attention review");
    grant();
    check(!serial.writes.count && replies == 1 && [receipt[@"status"] isEqual:@"active"],
        @"active receipt releases original turn without a pre-grant frame");
    double remaining = [receipt[@"room_attention"][@"remaining_seconds"] doubleValue];
    check(remaining > 44 && remaining <= 45, @"original finite attention interval");
    request(controller, @{@"command":@"attention"});
    check(replies == 2 && [receipt[@"room_attention"][@"remaining_seconds"] doubleValue] <= remaining, @"repeat does not renew the interval");
    request(controller, @{@"command":@"status"});
    check([receipt[@"status"] isEqual:@"ready"] && [receipt[@"room_attention"][@"active"] boolValue],
        @"a ready preemptible head can accept an explicit next motion");
    frameTime = NSProcessInfo.processInfo.systemUptime; tick(.15);
    check(serial.writes.count == 1 && [serial.writes.firstObject intValue] == 6167, @"frame-driven camera correction");
    syntheticScene = @{@"available":@NO, @"observation":@"stale"}; tick(.15);
    check(replies == 3 && serial.writes.count == 1, @"no second completion on the original turn");
    request(controller, @{@"command":@"status"});
    check(![receipt[@"room_attention"][@"active"] boolValue] &&
        [receipt[@"room_attention"][@"last_outcome"][@"status"] isEqual:@"blocked"], @"status retains scene-loss outcome");
    serial = reset(controller);
    syntheticScene = @{@"available":@YES, @"observation":@"one_head"}; frameTime = 0;
    request(controller, @{@"command":@"attention"}); grant();
    ownerBlock = @"Another controller took ownership."; frameTime = NSProcessInfo.processInfo.systemUptime;
    tick(.15);
    request(controller, @{@"command":@"status"});
    check(!serial.writes.count && ![receipt[@"room_attention"][@"active"] boolValue] &&
        [receipt[@"room_attention"][@"last_outcome"][@"status"] isEqual:@"blocked"], @"attention revokes before writing after ownership change");
    serial = reset(controller); frameTime = 0;
    request(controller, @{@"command":@"attention"}); grant();
    [[controller valueForKey:@"copilotCameraSession"] setValue:@(NSProcessInfo.processInfo.systemUptime - 1) forKey:@"deadline"];
    tick(.16); request(controller, @{@"command":@"status"});
    check(![receipt[@"room_attention"][@"active"] boolValue] &&
        [receipt[@"room_attention"][@"last_outcome"][@"status"] isEqual:@"completed"], @"background attention expires independently");
    // A real spoken-origin delegate call skips only the approval challenge for pan/attention.
    // Simulate both filming transports separately to exercise cancellation and stale callbacks.
    Class notice = NSClassFromString(@"Cerebro.ROBCopilotFilmingNotice");
    __block BOOL configured = YES, announcementsEnabled = YES;
    method_setImplementation(class_getClassMethod(notice, NSSelectorFromString(@"enabled")),
        imp_implementationWithBlock(^BOOL(id receiver) { return announcementsEnabled; }));
    __block NSUInteger notices = 0;
    __block void (^sent)(BOOL) = nil;
    method_setImplementation(class_getClassMethod(notice, NSSelectorFromString(@"configured")),
        imp_implementationWithBlock(^BOOL(id receiver) { return configured; }));
    method_setImplementation(class_getClassMethod(notice, NSSelectorFromString(@"sendCue:completion:")),
        imp_implementationWithBlock(^(id receiver, NSString *cue, void (^done)(BOOL)) {
            check([cue hasPrefix:@"Start filming now."], @"conversational camera has a real notice description");
            notices++; sent = [done copy];
        }));
    FixtureCameraSpeech *speech = [FixtureCameraSpeech new];
    speech.isLocalCopilotVoiceReady = YES;
    FixtureCameraAI *ai = [FixtureCameraAI new];
    [controller setValue:speech forKey:@"speechBox"]; [controller setValue:ai forKey:@"robAI"];
    NSUUID *interaction = NSUUID.UUID;
    [controller setValue:interaction forKey:@"copilotSpokenTurn"];
    [controller setValue:interaction forKey:@"copilotVoiceInteractionID"];
    void (^spokenRequest)(NSDictionary *) = ^(NSDictionary *args) {
        [controller robAI:ai cameraForSpokenInteraction:interaction.UUIDString arguments:args
            reply:^(NSDictionary *result) { receipt = result; replies++; }];
    };
    serial = reset(controller); NSDictionary *left = @{@"command":@"orient", @"pan_offsets_degrees":@[@2]};
    check(![controller robAI:nil hasCurrentSpokenInteraction:interaction.UUIDString] &&
        ![controller robAI:ai hasCurrentSpokenInteraction:NSUUID.UUID.UUIDString] &&
        [controller robAI:ai hasCurrentSpokenInteraction:interaction.UUIDString], @"live turn and native sender identity");
    [controller robAI:ai cameraForSpokenInteraction:NSUUID.UUID.UUIDString arguments:left
        reply:^(NSDictionary *r) { receipt = r; }];
    check([receipt[@"status"] isEqual:@"cancelled"] && !notices && !serial.writes.count, @"stale spoken request cannot use camera");
    spokenRequest(left);
    check(notices == 1 && !grant && !serial.writes.count && ![controller valueForKey:@"copilotReviewToken"], @"no verbal approval or write before group cue");
    sent(YES);
    check([speech.cue containsString:@"degrees left"] && !serial.writes.count, @"spoken filming notice before pan");
    speech.spoken(YES); speech.spoken(YES);
    check(serial.writes.count == 1 && replies == 1 && [receipt[@"status"] isEqual:@"commanded"], @"one conversational pan dispatch");
    serial = reset(controller); spokenRequest(left); sent(NO);
    check(!serial.writes.count && [receipt[@"status"] isEqual:@"blocked"], @"failed filming notice blocks pan");
    serial = reset(controller); spokenRequest(left); sent(YES); speech.spoken(NO);
    check(!serial.writes.count && [receipt[@"status"] isEqual:@"blocked"], @"interrupted spoken cue blocks pan");
    serial = reset(controller); spokenRequest(left); sent(YES);
    ownerBlock = @"A shoulder accessory became active."; speech.spoken(YES);
    check(!serial.writes.count && [receipt[@"status"] isEqual:@"blocked"], @"accessory interlock after filming");
    serial = reset(controller); configured = NO; spokenRequest(left);
    check(!serial.writes.count && [receipt[@"status"] isEqual:@"blocked"], @"no configured group means no pan"); configured = YES;
    announcementsEnabled = NO; configured = NO;
    NSUInteger noticesBefore = notices;
    serial = reset(controller); speech.cue = nil; spokenRequest(left);
    check(serial.writes.count == 1 && notices == noticesBefore && !speech.cue &&
          [receipt[@"status"] isEqual:@"commanded"], @"spoken pan without filming needs no group or cue");
    serial = reset(controller); speech.isLocalCopilotVoiceReady = NO; spokenRequest(left);
    check(!serial.writes.count && notices == noticesBefore && [receipt[@"status"] isEqual:@"blocked"],
          @"spoken pan without filming still needs a live Stop microphone");
    speech.isLocalCopilotVoiceReady = YES;
    serial = reset(controller); frameTime = 0; spokenRequest(@{@"command":@"attention"});
    check([receipt[@"room_attention"][@"active"] boolValue] && ![receipt[@"room_attention"][@"pending_filming_cue"] boolValue] &&
          notices == noticesBefore && !serial.writes.count, @"optional filming opens bounded attention with no notice");
    [controller closeCopilotVoiceConversationWithAcknowledgement:NO];
    [controller setValue:interaction forKey:@"copilotSpokenTurn"]; [controller setValue:interaction forKey:@"copilotVoiceInteractionID"];
    configured = YES; announcementsEnabled = YES;
    serial = reset(controller); serial.calibration = YES; NSUInteger prev = notices;
    spokenRequest(@{@"command":@"frame", @"viewpoint":@"hands"});
    check(grant && notices == prev && !serial.writes.count, @"lower/upper framing still reviewed in spoken conversations");
    serial = reset(controller); frameTime = 0;
    spokenRequest(@{@"command":@"attention"});
    check(notices == prev + 1 && !grant && !replies, @"spoken attention cues without opening a challenge");
    spokenRequest(@{@"command":@"attention"});
    check(notices == prev + 1 && [receipt[@"status"] isEqual:@"pending"] && ![receipt[@"room_attention"][@"active"] boolValue],
        @"duplicate while cue pending sends no second notice");
    sent(YES); speech.spoken(YES);
    check([receipt[@"status"] isEqual:@"active"] && !serial.writes.count, @"attention opens after the complete notice");
    double originalRemaining = [receipt[@"room_attention"][@"remaining_seconds"] doubleValue];
    spokenRequest(@{@"command":@"attention"});
    check(notices == prev + 1 && [receipt[@"status"] isEqual:@"active"] &&
          [receipt[@"room_attention"][@"remaining_seconds"] doubleValue] <= originalRemaining && !serial.writes.count,
          @"an already active camera serves a second spoken attention request with no filming notice or renewal");
    [controller closeCopilotVoiceConversationWithAcknowledgement:NO];
    frameTime = NSProcessInfo.processInfo.systemUptime; tick(.2);
    check(![controller valueForKey:@"copilotCameraSession"] && !serial.writes.count, @"spoken close revokes automatic session");
    [controller setValue:interaction forKey:@"copilotSpokenTurn"]; [controller setValue:interaction forKey:@"copilotVoiceInteractionID"];
    serial = reset(controller); spokenRequest(left); void (^late)(BOOL) = sent;
    [controller closeCopilotVoiceConversationWithAcknowledgement:NO]; late(YES);
    check(replies == 1 && !serial.writes.count && [receipt[@"status"] isEqual:@"cancelled"], @"sleep discards delayed filing for explicit pan");
    puts("Built camera control passed: dynamic degree paths and clipping, native framing calibration and posture checks, passive observation availability, readiness, current spoken camera origin, filming without a challenge, typed and posture review, cancellation, relay veto, fresh corrections, loss and expiry. Isolated stand-ins only.");
    fflush(stdout); _Exit(0);
} }
