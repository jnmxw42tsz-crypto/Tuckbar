#import "MenuVisibility.h"
#import <dlfcn.h>

// macOS 27 hosts the entire bar in MenuBarAgent. Keep the private client
// interface isolated here and leave the bar alone when it isn't available.
@protocol TBHostConfiguration
- (instancetype)initWithAllowedSystemItems:(NSArray<NSNumber *> *)items
                   allowedBundleIdentifiers:(NSArray<NSString *> *)bundles;
@end

@protocol TBHostRequest
- (void)activateWithConfiguration:(id<TBHostConfiguration>)configuration
                completionHandler:(void (^)(NSError *error))completion;
- (void)invalidate;
@end

@implementation TBMenuVisibility {
    id<TBHostRequest> _request;
}

+ (BOOL)supported {
    // The bridge is also callable independently of BarMode selection.
    // Never probe or load the private client outside its verified major OS.
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != 27) return NO;
    static BOOL available;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore",
                    RTLD_LOCAL | RTLD_LAZY)) return;
        Class config = NSClassFromString(@"MBAssessmentModeConfiguration");
        Class request = NSClassFromString(@"MBAssessmentModeAssertion");
        available = [config instancesRespondToSelector:@selector(initWithAllowedSystemItems:allowedBundleIdentifiers:)]
            && [request instancesRespondToSelector:@selector(activateWithConfiguration:completionHandler:)]
            && [request instancesRespondToSelector:@selector(invalidate)];
    });
    return available;
}

- (void)showOnlyBundles:(NSArray<NSString *> *)identifiers
             completion:(void (^)(NSError *))completion {
    NSParameterAssert(NSThread.isMainThread);
    void (^finish)(NSError *) = ^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error); });
    };
    @try {
        if (TBMenuVisibility.supported && identifiers.count && !_request) {
            Class configClass = NSClassFromString(@"MBAssessmentModeConfiguration");
            // Battery, Bluetooth, clock, displays, keyboard brightness,
            // sound, Wi-Fi, screen mirroring and Control Center.
            NSArray *systemItems = @[@0, @1, @2, @3, @4, @5, @6, @7, @8];
            id<TBHostConfiguration> config =
                [(id<TBHostConfiguration>)[configClass alloc] initWithAllowedSystemItems:systemItems
                                                               allowedBundleIdentifiers:identifiers];
            _request = [NSClassFromString(@"MBAssessmentModeAssertion") new];
            if (config && _request) {
                [_request activateWithConfiguration:config completionHandler:finish];
                return;
            }
        }
    } @catch (NSException *exception) {
        [self invalidate];
    }
    finish([NSError errorWithDomain:@"Tuckbar.Host" code:1 userInfo:nil]);
}

- (void)invalidate {
    id<TBHostRequest> request = _request;
    _request = nil;
    [request invalidate];
}

- (void)dealloc {
    [_request invalidate];
}
@end
