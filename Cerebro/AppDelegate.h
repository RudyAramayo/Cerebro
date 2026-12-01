//
//  AppDelegate.h
//  Cerebro
//
//  Created by Rob Makina on 1/1/18.
//  Copyright © 2018 Rob Makina. All rights reserved.
//

#import <Cocoa/Cocoa.h>

@interface AppDelegate : NSObject <NSApplicationDelegate>

- (void)applyLegacyCameraStandby:(BOOL)standby;
- (IBAction)showPythonSettings:(id)sender;
- (IBAction)showGeminiSettings:(id)sender;
- (IBAction)showInsta360Settings:(id)sender;
- (IBAction)showSystemStatus:(id)sender;
- (IBAction)toggleDevelopmentMode:(id)sender;
- (IBAction)showControllerInputDiagnostics:(id)sender;
- (IBAction)showCameraDiagnostics:(id)sender;
- (IBAction)showFaceIdentityControl:(id)sender;
- (IBAction)showAmberArmDiagnostics:(id)sender;
- (IBAction)showWakeUpCalibration:(id)sender;
- (IBAction)showTestingSandbox:(id)sender;
- (IBAction)showServoControl:(id)sender;
- (IBAction)showTorsoServoControls:(id)sender;
- (IBAction)showBaseControls:(id)sender;
- (IBAction)showTorsoRotation:(id)sender;

@end
