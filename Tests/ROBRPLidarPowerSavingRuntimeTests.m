// clang -fobjc-arc -framework AppKit Tests/ROBRPLidarPowerSavingRuntimeTests.m -o lidar-test
// Pass a built Cerebro.debug.dylib. The enabled timer never fires while enabled.
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

@interface NSObject (RPLidarFixture)
- (void)rpLidarCheck;
- (NSTimer *)rplidarCheckTimer;
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) return 1;
        if (!dlopen(argv[1], RTLD_NOW | RTLD_LOCAL)) {
            fprintf(stderr, "%s\n", dlerror());
            return 1;
        }
        NSObject *delegate = [NSClassFromString(@"AppDelegate") new];
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSString *key = @"ROBRPLidarAutoLaunchEnabled";
        if (!delegate) { fputs("Cerebro AppDelegate was unavailable.\n", stderr); return 1; }
        [defaults setVolatileDomain:@{key: @NO} forName:NSArgumentDomain];
        [delegate rpLidarCheck];
        if (delegate.rplidarCheckTimer) return 2;
        [defaults setVolatileDomain:@{key: @YES} forName:NSArgumentDomain];
        [delegate rpLidarCheck];
        NSTimer *timer = delegate.rplidarCheckTimer;
        [delegate rpLidarCheck];
        if (!timer.valid || delegate.rplidarCheckTimer != timer) return 3;
        [defaults setVolatileDomain:@{key: @NO} forName:NSArgumentDomain];
        [timer fire];
        if (timer.valid) return 4;
        puts("RPLidar power-saving prevents helper supervision on launch/wake and cancels an existing watchdog. No helper or scanner was started.");
    }
    return 0;
}
