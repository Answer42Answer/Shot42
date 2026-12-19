// Temporary test host only. This file is never linked into Shot42.
#import <AppKit/AppKit.h>
#import <Sparkle/Sparkle.h>

@interface UpdateProbe : NSObject <NSApplicationDelegate, SPUUserDriver>
@property(nonatomic, strong) SPUUpdater *updater;
@end

@implementation UpdateProbe
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSBundle *bundle = NSBundle.mainBundle;
    if (![bundle.bundlePath hasPrefix:@"/private/tmp/shot42-update."] ||
        ![bundle.bundleIdentifier isEqualToString:@"studio.safeshot.mac"] ||
        ![bundle objectForInfoDictionaryKey:@"Shot42ExpectedBuild"]) exit(2);
    self.updater = [[SPUUpdater alloc] initWithHostBundle:bundle applicationBundle:bundle
                                               userDriver:self delegate:nil];
    NSError *error = nil;
    if (![self.updater startUpdater:&error]) { NSLog(@"Cannot start: %@", error); exit(3); }
    dispatch_async(dispatch_get_main_queue(), ^{ [self.updater checkForUpdates]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSLog(@"Update timeout"); exit(4);
    });
}
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request
                              reply:(void (^)(SUUpdatePermissionResponse *))reply { exit(5); }
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancel { NSLog(@"Checking signed feed"); }
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state
                                 reply:(void (^)(SPUUserUpdateChoice))reply {
    NSBundle *bundle = NSBundle.mainBundle;
    if (![item.versionString isEqual:[bundle objectForInfoDictionaryKey:@"Shot42ExpectedBuild"]] ||
        ![item.fileURL.absoluteString isEqual:[bundle objectForInfoDictionaryKey:@"Shot42ExpectedURL"]]) exit(6);
    NSLog(@"Found %@ (%@)", item.displayVersionString, item.versionString);
    reply(SPUUserUpdateChoiceInstall);
}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error { NSLog(@"Notes: %@", error); }
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))ack {
    NSLog(@"No update: %@", error);
    exit(error.code == SUNoUpdateError &&
         [error.userInfo[SPUNoUpdateFoundReasonKey] integerValue] == SPUNoUpdateFoundReasonOnLatestVersion &&
         [[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"]
           isEqual:[NSBundle.mainBundle objectForInfoDictionaryKey:@"Shot42ExpectedBuild"]] ? 0 : 7);
}
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))ack {
    NSLog(@"Update error: %@", error); exit(8);
}
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancel { NSLog(@"Downloading"); }
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length { NSLog(@"Size: %llu", length); }
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate { NSLog(@"Extracting"); }
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply {
    NSLog(@"Installing and relaunching"); reply(SPUUserUpdateChoiceInstall);
}
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated
                         retryTerminatingApplication:(void (^)(void))retry { NSLog(@"Installing"); }
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))ack { ack(); }
- (void)dismissUpdateInstallation {}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        __attribute__((objc_precise_lifetime)) UpdateProbe *probe = [UpdateProbe new];
        app.delegate = probe;
        [app run];
    }
    return 0;
}
