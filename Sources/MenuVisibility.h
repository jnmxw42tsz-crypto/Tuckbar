#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A single temporary request to the macOS menu bar host. The host stops
/// filtering when the request is invalidated or the app exits.
NS_SWIFT_UI_ACTOR
@interface TBMenuVisibility : NSObject
@property(class, nonatomic, readonly) BOOL supported;
- (void)showOnlyBundles:(NSArray<NSString *> *)identifiers
             completion:(void (NS_SWIFT_UI_ACTOR ^)(NSError * _Nullable error))completion;
- (void)invalidate;
@end

NS_ASSUME_NONNULL_END
