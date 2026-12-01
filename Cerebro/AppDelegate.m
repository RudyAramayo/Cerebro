//
//  AppDelegate.m
//  Cerebro
//
//  Created by Rob Makina on 1/1/18.
//  Copyright © 2018 Rob Makina. All rights reserved.
//

#import "AppDelegate.h"
#import "ROBPythonRuntime.h"
#import "ROBPythonSettingsWindowController.h"
#import "ROBMainViewController.h"
#import "ROBSystemDependencyManager.h"
#import "ROBTaskLaunchGuard.h"
#import "Cerebro-Swift.h"
#import <signal.h>
#import <unistd.h>

static NSString * const ROBDepthCameraSocketDefaultsKey = @"ROBDepthCameraSocketPath";
static NSString * const ROBDepthCameraServiceReadyNotification = @"ROBDepthCameraServiceReady";
static NSString * const ROBLegacyLuxonisUVCDefaultsKey = @"ROBAllowLuxonisUVCFallback";
static NSString * const ROBRPLidarAutoLaunchKey = @"ROBRPLidarAutoLaunchEnabled";
static NSString * const ROBDevelopmentModeDefaultsKey = @"ROBDevelopmentMode";
static NSString * const ROBShowControllerInputDiagnosticsNotification = @"ROBShowControllerInputDiagnostics";
static NSString * const ROBDevelopmentModeDidChangeNotification = @"ROBDevelopmentModeDidChange";

@interface AppDelegate ()
@property (readwrite, retain) NSTimer *rplidarCheckTimer;
@property (readwrite, retain) NSTimer *utcWebCamCheckTimer;
@property (readwrite, assign) BOOL utcWebCamIsOnline;
@property (readwrite, retain) NSTask *utcWebCamTask;
@property (readwrite, retain) NSPipe *utcWebCamPipe;
@property (readwrite, retain) NSMutableString *utcWebCamOutput;
@property (readwrite, strong) dispatch_queue_t utcWebCamOutputQueue;
@property (readwrite, retain) ROBPythonSettingsWindowController *pythonSettingsWindowController;
@property (readwrite, assign) BOOL presentedPythonSettingsForCurrentError;
@property (readwrite, assign) BOOL pythonEnvironmentNeedsAttention;
@property (readwrite, assign) BOOL utcWebCamPreflightRunning;
@property (readwrite, assign) BOOL restartUTCWebCamAfterTermination;
@property (readwrite, assign) NSUInteger pythonRuntimeGeneration;
@property (readwrite, assign) BOOL reportedMissingRPLidarApplication;
@property (readwrite, retain) NSMenuItem *developmentModeMenuItem;
@property (readwrite, retain) NSMenuItem *controllerDiagnosticsMenuItem;
@property (readwrite, retain) NSMenuItem *cameraDiagnosticsMenuItem;
@property (readwrite, retain) NSMenuItem *amberDiagnosticsMenuItem;
@property (readwrite, retain) NSMenuItem *wakeUpCalibrationMenuItem;
- (void)workspaceDidWake:(NSNotification *)notification;
- (void)workspaceWillSleep:(NSNotification *)notification;
- (ROBMainViewController *)mainViewControllerInViewController:(NSViewController *)viewController;

@end

@implementation AppDelegate

// How to set ROB's wake/sleep schedule:
//   sudo pmset repeat shutdown MTWRFSU 23:50:00 wakeorpoweron MTWRFSU 07:00:00

- (BOOL)applicationShouldSaveApplicationState:(NSApplication *)application
{
    return NO;
}

- (BOOL)applicationShouldRestoreApplicationState:(NSApplication *)application
{
    return NO;
}

- (void)applicationDidFinishLaunching:(NSNotification *)aNotification
{
    [ROBCameraPower noteMacAwake];
    NSMenuItem *copilotItem = [[NSMenuItem alloc] initWithTitle:@"ChatGPT Copilot"
        action:@selector(showAstraCopilot:) keyEquivalent:@""];
    copilotItem.target = self;
    [NSApp.windowsMenu insertItem:copilotItem atIndex:0];
    [self installRecordingMenu];
    [self installFaceIdentityMenu];
    [self installServoControlMenu];
    [self installDevelopmentMenu];
    [[[NSWorkspace sharedWorkspace] notificationCenter]
        addObserver:self
           selector:@selector(workspaceDidWake:)
               name:NSWorkspaceDidWakeNotification
             object:nil];
    [[[NSWorkspace sharedWorkspace] notificationCenter]
        addObserver:self
           selector:@selector(workspaceWillSleep:)
               name:NSWorkspaceWillSleepNotification
             object:nil];
    self.utcWebCamIsOnline = NO;
    self.utcWebCamOutput = [NSMutableString string];
    self.utcWebCamOutputQueue = dispatch_queue_create("com.orbitusrobotics.Cerebro.UTCWebCamOutput", DISPATCH_QUEUE_SERIAL);
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(pythonRuntimeDidChange:)
                                                 name:ROBPythonRuntimeDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(pythonConfigurationRequired:)
                                                 name:ROBPythonRuntimeConfigurationRequiredNotification
                                               object:nil];
    ROBSystemDependencyManager *dependencyManager = [ROBSystemDependencyManager sharedManager];
    [dependencyManager refreshSSHpassAvailability];
    if (dependencyManager.sshpassPath.length > 0) {
        NSLog(@"Cerebro system dependency ready: sshpass at %@", dependencyManager.sshpassPath);
    } else {
        NSLog(@"Cerebro system dependency needs attention: choose Homebrew or MacPorts in Settings to install sshpass");
    }
    [[ROBAmberGatewayTunnel shared] connectIfConfigured];
    [self utcWebCamCheck];
    [[ROBInsta360CameraService shared] start];
    [[ROBMLXRuntime shared] prepareVisionModel];
    [NSUserDefaults.standardUserDefaults registerDefaults:@{ROBRPLidarAutoLaunchKey: @YES}];
    // Give the companion time to finish its own startup before supervising it.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self rpLidarCheck];
    });
}

- (void)showAstraCopilot:(id)sender
{
    for (NSWindow *window in NSApp.windows) {
        if ([self mainViewControllerInViewController:window.contentViewController] != nil) {
            [[NSNotificationCenter defaultCenter] postNotificationName:@"ROBAstraCopilotShowRequested" object:nil];
            return;
        }
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Open Cerebro’s main window to use ChatGPT Copilot.";
    [alert runModal];
}

- (void)installFaceIdentityMenu
{
    NSMenu *submenu = [[NSMenu alloc] initWithTitle:@"People"];
    NSMenuItem *openItem = [[NSMenuItem alloc]
        initWithTitle:@"People & Face Enrollment…"
               action:@selector(showFaceIdentityControl:)
        keyEquivalent:@""];
    openItem.target = self;
    [submenu addItem:openItem];

    NSMenuItem *peopleItem = [[NSMenuItem alloc] initWithTitle:@"People"
                                                        action:nil
                                                 keyEquivalent:@""];
    peopleItem.submenu = submenu;
    [NSApp.mainMenu addItem:peopleItem];
}

- (IBAction)showFaceIdentityControl:(id)sender
{
    [[ROBFaceIdentityWindowController shared] showWindow:sender];
}

- (void)installRecordingMenu
{
    NSMenu *submenu = [[NSMenu alloc] initWithTitle:@"Recording"];
    NSMenuItem *openItem = [[NSMenuItem alloc]
        initWithTitle:@"Open Recording Control…"
               action:@selector(showRecordingControl:)
        keyEquivalent:@"r"];
    openItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    openItem.target = self;
    [submenu addItem:openItem];

    NSMenuItem *recordingItem = [[NSMenuItem alloc] initWithTitle:@"Recording"
                                                           action:nil
                                                    keyEquivalent:@""];
    recordingItem.submenu = submenu;
    [NSApp.mainMenu addItem:recordingItem];
}

- (IBAction)showRecordingControl:(id)sender
{
    [[ROBRecordingWindowController shared] showWindow:sender];
}

- (void)installServoControlMenu
{
    // This panel must remain reachable when quiet startup skips diagnostics.
    NSMenu *windowMenu = NSApp.windowsMenu;
    for (NSMenuItem *item in windowMenu.itemArray) {
        if ([item.title isEqualToString:@"ShowControls"]) {
            item.title = @"Treads & Body Controls…";
            item.action = @selector(showBaseControls:);
            item.target = self;
        }
    }
    NSMenu *submenu = [[NSMenu alloc] initWithTitle:@"Servos"];
    NSMenuItem *baseItem = [[NSMenuItem alloc] initWithTitle:@"Treads & Body Controls…"
        action:@selector(showBaseControls:) keyEquivalent:@""];
    baseItem.target = self;
    [submenu addItem:baseItem];
    NSMenuItem *openItem = [[NSMenuItem alloc]
        initWithTitle:@"Open Servo Control…"
               action:@selector(showServoControl:)
        keyEquivalent:@"s"];
    openItem.keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagShift;
    openItem.target = self;
    [submenu addItem:openItem];

    NSMenuItem *torsoServosItem = [[NSMenuItem alloc] initWithTitle:@"Torso Servo Controls…"
        action:@selector(showTorsoServoControls:) keyEquivalent:@""];
    torsoServosItem.target = self;
    torsoServosItem.toolTip = @"Open arm, Maestro servo, and animation controls.";
    [submenu addItem:torsoServosItem];

    NSMenuItem *torsoRotationItem = [[NSMenuItem alloc] initWithTitle:@"Torso Rotation…"
        action:@selector(showTorsoRotation:) keyEquivalent:@""];
    torsoRotationItem.target = self;
    torsoRotationItem.toolTip = @"Open torso stepper power, alignment, and rotation controls.";
    [submenu addItem:torsoRotationItem];

    NSMenuItem *bubbleItem = [[NSMenuItem alloc] initWithTitle:@"Bubble Targeting…"
        action:@selector(showBubbleTargeting:) keyEquivalent:@""];
    bubbleItem.target = self;
    [submenu addItem:bubbleItem];

    NSMenuItem *servosItem = [[NSMenuItem alloc] initWithTitle:@"Servos"
                                                        action:nil
                                                 keyEquivalent:@""];
    servosItem.submenu = submenu;
    [NSApp.mainMenu addItem:servosItem];
}

- (IBAction)showServoControl:(id)sender
{
    ROBServoControlWindowController *controller =
        [ROBServoControlWindowController shared];
    for (NSWindow *window in NSApp.windows) {
        ROBMainViewController *mainViewController =
            [self mainViewControllerInViewController:window.contentViewController];
        if (mainViewController != nil) {
            controller.serialBox = mainViewController.serialBox;
            [controller showWindow:sender];
            return;
        }
    }
    NSBeep();
}

- (IBAction)showBubbleTargeting:(id)sender
{
    [[ROBBubbleWindowController shared] showWindow:sender];
}

- (IBAction)showTorsoServoControls:(id)sender
{
    for (NSWindow *window in NSApp.windows) {
        ROBMainViewController *mainViewController =
            [self mainViewControllerInViewController:window.contentViewController];
        if (mainViewController != nil) {
            [mainViewController showTorsoServoControls:sender];
            return;
        }
    }
    NSBeep();
}

- (IBAction)showBaseControls:(id)sender
{
    for (NSWindow *window in NSApp.windows) {
        ROBMainViewController *mainViewController =
            [self mainViewControllerInViewController:window.contentViewController];
        if (mainViewController != nil) {
            [mainViewController showControls:sender];
            return;
        }
    }
    NSBeep();
}

- (IBAction)showTorsoRotation:(id)sender
{
    [[ROBTorsoControlCenter shared] showControls:sender];
}

- (void)installDevelopmentMenu
{
    NSMenu *submenu = [[NSMenu alloc] initWithTitle:@"Development"];
    self.developmentModeMenuItem = [[NSMenuItem alloc]
        initWithTitle:@"Development Mode"
               action:@selector(toggleDevelopmentMode:)
        keyEquivalent:@""];
    self.developmentModeMenuItem.target = self;
    [submenu addItem:self.developmentModeMenuItem];
    [submenu addItem:NSMenuItem.separatorItem];

    NSMenuItem *sandboxItem = [[NSMenuItem alloc]
        initWithTitle:@"Testing Sandbox…"
               action:@selector(showTestingSandbox:)
        keyEquivalent:@""];
    sandboxItem.target = self;
    [submenu addItem:sandboxItem];

    NSMenuItem *latencyItem = [[NSMenuItem alloc]
        initWithTitle:@"Control Latency…"
               action:@selector(showControlLatency:)
        keyEquivalent:@""];
    latencyItem.target = self;
    [submenu addItem:latencyItem];

    self.controllerDiagnosticsMenuItem = [[NSMenuItem alloc]
        initWithTitle:@"Open Controller Input Scene…"
               action:@selector(showControllerInputDiagnostics:)
        keyEquivalent:@""];
    self.controllerDiagnosticsMenuItem.target = self;
    [submenu addItem:self.controllerDiagnosticsMenuItem];
    self.cameraDiagnosticsMenuItem = [[NSMenuItem alloc]
        initWithTitle:@"Open Camera Diagnostics…"
               action:@selector(showCameraDiagnostics:)
        keyEquivalent:@""];
    self.cameraDiagnosticsMenuItem.target = self;
    [submenu addItem:self.cameraDiagnosticsMenuItem];
    self.amberDiagnosticsMenuItem = [[NSMenuItem alloc]
        initWithTitle:@"Amber Arm Diagnostics…"
               action:@selector(showAmberArmDiagnostics:)
        keyEquivalent:@""];
    self.amberDiagnosticsMenuItem.target = self;
    [submenu addItem:self.amberDiagnosticsMenuItem];
    self.wakeUpCalibrationMenuItem = [[NSMenuItem alloc]
        initWithTitle:@"ROB Wake-Up Calibration (Dry Run)…"
               action:@selector(showWakeUpCalibration:)
        keyEquivalent:@""];
    self.wakeUpCalibrationMenuItem.target = self;
    [submenu addItem:self.wakeUpCalibrationMenuItem];
    NSMenuItem *geometryItem = [[NSMenuItem alloc]
        initWithTitle:@"Robot Geometry Lab (Simulation)…"
               action:@selector(showRobotGeometryLab:)
        keyEquivalent:@""];
    geometryItem.target = self;
    [submenu addItem:geometryItem];
    NSMenuItem *chessItem = [[NSMenuItem alloc] initWithTitle:@"Chess Study (Observe & Teach)…"
        action:@selector(showChessStudy:) keyEquivalent:@""];
    chessItem.target = self;
    [submenu addItem:chessItem];
    NSMenuItem *developmentItem = [[NSMenuItem alloc] initWithTitle:@"Development"
                                                             action:nil
                                                      keyEquivalent:@""];
    developmentItem.submenu = submenu;
    [NSApp.mainMenu addItem:developmentItem];
    [self updateDevelopmentMenuState];
}

- (void)updateDevelopmentMenuState
{
    BOOL enabled = [[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey];
    self.developmentModeMenuItem.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.controllerDiagnosticsMenuItem.enabled = enabled;
    self.cameraDiagnosticsMenuItem.enabled = enabled;
    self.amberDiagnosticsMenuItem.enabled = enabled;
    self.wakeUpCalibrationMenuItem.enabled = enabled;
}

- (IBAction)toggleDevelopmentMode:(id)sender
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL enabled = ![defaults boolForKey:ROBDevelopmentModeDefaultsKey];
    [defaults setBool:enabled forKey:ROBDevelopmentModeDefaultsKey];
    [self updateDevelopmentMenuState];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:ROBDevelopmentModeDidChangeNotification
                      object:self];
}

- (IBAction)showControllerInputDiagnostics:(id)sender
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey]) {
        NSBeep();
        return;
    }
    [[NSNotificationCenter defaultCenter]
        postNotificationName:ROBShowControllerInputDiagnosticsNotification
                      object:self];
}

- (IBAction)showCameraDiagnostics:(id)sender
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey]) {
        NSBeep();
        return;
    }
    for (NSWindow *window in NSApp.windows) {
        ROBMainViewController *mainViewController =
            [self mainViewControllerInViewController:window.contentViewController];
        if (mainViewController != nil) {
            [mainViewController showCameraDiagnostics:sender];
            return;
        }
    }
    NSBeep();
}

- (IBAction)showAmberArmDiagnostics:(id)sender
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey]) {
        NSBeep();
        return;
    }
    [[ROBAmberDiagnosticsWindowController shared] showWindow:sender];
}

- (IBAction)showWakeUpCalibration:(id)sender
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey:ROBDevelopmentModeDefaultsKey]) {
        NSBeep();
        return;
    }
    [[ROBWakeUpCalibrationWindowController shared] showWindow:sender];
}

- (IBAction)showTestingSandbox:(id)sender
{
    [[ROBTestingSandboxWindowController shared] showWindow:sender];
}

- (IBAction)showRobotGeometryLab:(id)sender
{
    [[ROBRobotGeometryWindowController shared] showWindow:sender];
}

- (IBAction)showChessStudy:(id)sender
{
    [[ROBChessStudyWindowController shared] showWindow:sender];
}

- (void)applicationWillTerminate:(NSNotification *)notification
{
    [[ROBAmberGatewayTunnel shared] disconnect];
    [[ROBLocalAgentBridge shared] shutdown];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    [self.rplidarCheckTimer invalidate];
    [self.utcWebCamCheckTimer invalidate];
    [[ROBRecordingCoordinator shared] stopAllForApplicationTermination];
    [[ROBInsta360CameraService shared] stop];
    [self stopUTCWebCamTask];
}

- (void)workspaceWillSleep:(NSNotification *)notification
{
    [ROBCameraPower cancelPendingSleep];
    // Invalidate pending grants and request hold before closing the transport.
    // Wake establishes a new session; it cannot resume an old approved motion.
    [[ROBArmRoutineCoordinator shared] cancelWithReason:@"Cerebro is going to sleep"];
    [[ROBShowMotionCoordinator shared] stop];
    (void)[[ROBAmberGestureExecutor shared] cancelCurrentGestureWithReason:@"Cerebro is going to sleep"];
    (void)[[ROBAmberGestureExecutor shared] requestPriorityHold];
    [[ROBAmberDebugAuthority shared] revoke];
    [[ROBAmberGatewayTunnel shared] disconnect];
}

- (void)workspaceDidWake:(NSNotification *)notification
{
    [ROBCameraPower noteMacAwake];
    NSLog(@"Cerebro is recovering hardware and service health after system wake");

    ROBSystemDependencyManager *dependencyManager = [ROBSystemDependencyManager sharedManager];
    [dependencyManager refreshSSHpassAvailability];

    [[ROBAmberGatewayTunnel shared] connectIfConfigured];

    [self.rplidarCheckTimer invalidate];
    self.rplidarCheckTimer = nil;
    [self rpLidarCheck];

    [self.utcWebCamCheckTimer invalidate];
    self.utcWebCamCheckTimer = nil;
    self.utcWebCamPreflightRunning = NO;
    if (!self.utcWebCamTask.isRunning) {
        self.utcWebCamIsOnline = NO;
    }
    [self utcWebCamCheck];
    [[ROBInsta360CameraService shared] recoverAfterWake];
    [[ROBArmRoutineCoordinator shared] wakeIfEnabled];
}

- (IBAction)showPythonSettings:(id)sender
{
    if (self.pythonSettingsWindowController == nil) {
        self.pythonSettingsWindowController = [[ROBPythonSettingsWindowController alloc] init];
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self.pythonSettingsWindowController showWindow:sender];
}

- (IBAction)showInsta360Settings:(id)sender
{
    if (self.pythonSettingsWindowController == nil) {
        self.pythonSettingsWindowController = [[ROBPythonSettingsWindowController alloc] init];
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self.pythonSettingsWindowController showInsta360Settings:sender];
}

- (IBAction)showGeminiSettings:(id)sender
{
    if (self.pythonSettingsWindowController == nil) {
        self.pythonSettingsWindowController = [[ROBPythonSettingsWindowController alloc] init];
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self.pythonSettingsWindowController showGeminiSettings:sender];
}

- (IBAction)showSystemStatus:(id)sender
{
    for (NSWindow *window in NSApp.windows) {
        ROBMainViewController *mainViewController =
            [self mainViewControllerInViewController:window.contentViewController];
        if (mainViewController != nil) {
            [mainViewController showSystemStatus:sender];
            return;
        }
    }
    NSBeep();
}

- (IBAction)showControlLatency:(id)sender
{
    for (NSWindow *window in NSApp.windows) {
        ROBMainViewController *mainViewController =
            [self mainViewControllerInViewController:window.contentViewController];
        if (mainViewController != nil) {
            [mainViewController showControlLatency:sender];
            return;
        }
    }
    NSBeep();
}

- (ROBMainViewController *)mainViewControllerInViewController:(NSViewController *)viewController
{
    if ([viewController isKindOfClass:[ROBMainViewController class]]) {
        return (ROBMainViewController *)viewController;
    }
    for (NSViewController *childViewController in viewController.childViewControllers) {
        ROBMainViewController *mainViewController =
            [self mainViewControllerInViewController:childViewController];
        if (mainViewController != nil) {
            return mainViewController;
        }
    }
    return nil;
}

- (void)pythonConfigurationRequired:(NSNotification *)notification
{
    dispatch_async(dispatch_get_main_queue(), ^{
        NSError *error = notification.userInfo[@"error"];
        if (error != nil) {
            NSLog(@"Python configuration required: %@", error.localizedDescription);
        }
        self.pythonEnvironmentNeedsAttention = YES;
        if (!self.presentedPythonSettingsForCurrentError) {
            self.presentedPythonSettingsForCurrentError = YES;
            [self showPythonSettings:nil];
        }
    });
}

- (void)pythonRuntimeDidChange:(NSNotification *)notification
{
    dispatch_async(dispatch_get_main_queue(), ^{
        self.presentedPythonSettingsForCurrentError = NO;
        self.pythonEnvironmentNeedsAttention = NO;
        self.pythonRuntimeGeneration += 1;
        self.utcWebCamPreflightRunning = NO;
        self.utcWebCamIsOnline = NO;
        [self restartUTCWebCamForRuntimeChange];
    });
}


- (void)rpLidarCheck
{
    if (![NSUserDefaults.standardUserDefaults boolForKey:ROBRPLidarAutoLaunchKey] || self.rplidarCheckTimer.valid) return;
    self.rplidarCheckTimer = [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer * _Nonnull timer) {
        if (![NSUserDefaults.standardUserDefaults boolForKey:ROBRPLidarAutoLaunchKey]) {
            [timer invalidate];
            return;
        }

        // NSWorkspace supplies the running GUI-app snapshot. Spawning ps and
        // draining its stdout here blocked the same main queue as ROBControl.
        BOOL rplidarIsRunning = NO;
        for (NSRunningApplication *application in NSWorkspace.sharedWorkspace.runningApplications) {
            if (!application.terminated &&
                [application.bundleURL.lastPathComponent isEqualToString:@"RPLidar.app"]) {
                rplidarIsRunning = YES;
                break;
            }
        }
        if (!rplidarIsRunning) {
            NSString *configuredPath = [[NSUserDefaults standardUserDefaults]
                stringForKey:@"ROBRPLidarApplicationPath"];
            NSArray<NSString *> *candidates = configuredPath.length > 0
                ? @[configuredPath]
                : @[@"/Applications/RPLidar.app", @"~/Applications/RPLidar.app"];
            NSString *rplidarApplicationPath = nil;
            for (NSString *candidate in candidates) {
                NSString *expandedPath = [[candidate stringByExpandingTildeInPath]
                    stringByStandardizingPath];
                BOOL isDirectory = NO;
                if ([[NSFileManager defaultManager] fileExistsAtPath:expandedPath
                                                         isDirectory:&isDirectory] && isDirectory) {
                    rplidarApplicationPath = expandedPath;
                    break;
                }
            }
            if (rplidarApplicationPath.length == 0) {
                if (!self.reportedMissingRPLidarApplication) {
                    NSLog(@"RPLidar application is unavailable; install it in Applications or set ROBRPLidarApplicationPath.");
                    self.reportedMissingRPLidarApplication = YES;
                }
                return;
            }
            self.reportedMissingRPLidarApplication = NO;
            NSLog(@"Launching RPLidar at %@...", rplidarApplicationPath);
            
            NSTask *launchRPLidar = [NSTask new];
            launchRPLidar.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
            launchRPLidar.arguments = @[rplidarApplicationPath];
            NSError *openError = nil;
            if (!ROBLaunchTaskSafely(launchRPLidar, &openError)) {
                NSLog(@"RPLidar launcher could not start: %@", openError.localizedDescription);
            }
        } else {
            //NSLog(@"RPLidar check passsed...");
        }
    }];
}

- (void)applyLegacyCameraStandby:(BOOL)standby
{
    if (standby) {
        [self.utcWebCamCheckTimer invalidate];
        self.utcWebCamCheckTimer = nil;
        self.pythonRuntimeGeneration += 1;
        self.utcWebCamPreflightRunning = NO;
        self.utcWebCamIsOnline = NO;
        [self stopUTCWebCamTask];
    } else {
        [self utcWebCamCheck];
    }
}

- (void) utcWebCamCheck {
    if (ROBCameraPower.isStandby || self.utcWebCamCheckTimer.valid) return;
    [self checkIfUTCWebcamIsOnline];
    self.utcWebCamCheckTimer = [NSTimer scheduledTimerWithTimeInterval:20 repeats:YES block:^(NSTimer * _Nonnull timer) {
        [self checkIfUTCWebcamIsOnline];
    }];
}

- (void) checkIfUTCWebcamIsOnline {
    if (ROBCameraPower.isStandby) return;
    if ([[NSUserDefaults standardUserDefaults] boolForKey:ROBLegacyLuxonisUVCDefaultsKey]) {
        if (self.utcWebCamTask.isRunning) {
            [self stopUTCWebCamTask];
        }
        self.utcWebCamIsOnline = NO;
        return;
    }
    if (self.pythonEnvironmentNeedsAttention || self.utcWebCamPreflightRunning ||
        self.utcWebCamIsOnline || self.utcWebCamTask.isRunning) {
        return;
    }

    self.utcWebCamPreflightRunning = YES;
    NSUInteger generation = self.pythonRuntimeGeneration;
    [[ROBPythonRuntime sharedRuntime] validateEnvironmentWithCompletion:^(BOOL success, NSString *output, NSError *error) {
        if (ROBCameraPower.isStandby || generation != self.pythonRuntimeGeneration) {
            return;
        }
        self.utcWebCamPreflightRunning = NO;
        if (!success) {
            self.pythonEnvironmentNeedsAttention = YES;
            NSError *configurationError = error ?: [NSError
                errorWithDomain:ROBPythonRuntimeErrorDomain
                           code:ROBPythonRuntimeErrorCommandFailed
                       userInfo:@{NSLocalizedDescriptionKey: @"The selected Python environment did not pass validation."}];
            [[NSNotificationCenter defaultCenter]
                postNotificationName:ROBPythonRuntimeConfigurationRequiredNotification
                              object:[ROBPythonRuntime sharedRuntime]
                            userInfo:@{@"error": configurationError}];
            return;
        }
        [self startUTCWebcamProcess];
    }];
}

- (void)startUTCWebcamProcess
{
    // Redundant: CameraManager.swift now dynamically manages out-of-process Python services
    // for both Face and Belly roles within our multi-camera, dual-model architecture.
    return;
}

- (void)handleUTCWebCamOutput:(NSString *)output
{
    [self.utcWebCamOutput appendString:output];
    if (self.utcWebCamOutput.length > 32768) {
        [self.utcWebCamOutput deleteCharactersInRange:NSMakeRange(0, self.utcWebCamOutput.length - 32768)];
    }
    NSLog(@"DepthAI service: %@", [output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]);

    if (!self.pythonEnvironmentNeedsAttention &&
        ([self.utcWebCamOutput containsString:@"ModuleNotFoundError"] ||
         [self.utcWebCamOutput containsString:@"No module named 'depthai'"])) {
        NSError *dependencyError = [NSError
            errorWithDomain:ROBPythonRuntimeErrorDomain
                       code:ROBPythonRuntimeErrorCommandFailed
                   userInfo:@{
                       NSLocalizedDescriptionKey: @"The selected Python environment is missing the depthai dependency.",
                       NSLocalizedRecoverySuggestionErrorKey: @"Open Python Settings and install the managed dependencies."
                   }];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ROBPythonRuntimeConfigurationRequiredNotification
                          object:[ROBPythonRuntime sharedRuntime]
                        userInfo:@{@"error": dependencyError}];
    }

    if ([self.utcWebCamOutput containsString:@"CEREBRO_DEPTHCAM_READY "]) {
        if (self.utcWebCamIsOnline) {
            return;
        }
        NSLog(@"DepthAI RGB-D service is ready");
        self.utcWebCamIsOnline = YES;
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ROBDepthCameraServiceReadyNotification
                          object:nil
                        userInfo:@{ @"socketPath": [[NSUserDefaults standardUserDefaults]
                            stringForKey:ROBDepthCameraSocketDefaultsKey] ?: @"" }];
    }
}

- (void)restartUTCWebCamForRuntimeChange
{
    NSTask *task = self.utcWebCamTask;
    if (task.isRunning) {
        self.restartUTCWebCamAfterTermination = YES;
        self.utcWebCamPipe.fileHandleForReading.readabilityHandler = nil;
        pid_t processIdentifier = task.processIdentifier;
        [task terminate];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            if (task.isRunning && task.processIdentifier == processIdentifier && processIdentifier > 0) {
                NSLog(@"DepthAI service did not exit after SIGTERM; sending SIGKILL to child %d.", processIdentifier);
                kill(processIdentifier, SIGKILL);
            }
        });
        return;
    }
    [self stopUTCWebCamTask];
    [self checkIfUTCWebcamIsOnline];
}

- (void)stopUTCWebCamTask
{
    self.restartUTCWebCamAfterTermination = NO;
    NSTask *task = self.utcWebCamTask;
    self.utcWebCamTask = nil;
    self.utcWebCamPipe.fileHandleForReading.readabilityHandler = nil;
    self.utcWebCamPipe = nil;
    if (task.isRunning) {
        pid_t processIdentifier = task.processIdentifier;
        [task terminate];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1.5];
        while (task.isRunning && deadline.timeIntervalSinceNow > 0) {
            [NSThread sleepForTimeInterval:0.02];
        }
        if (task.isRunning && task.processIdentifier == processIdentifier && processIdentifier > 0) {
            NSLog(@"DepthAI service did not stop cleanly; sending SIGKILL to child %d.", processIdentifier);
            kill(processIdentifier, SIGKILL);
        }
    }
}

@end
