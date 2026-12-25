#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block`; returns the description of the NSException it raised, or nil.
/// AVAudioEngine reports bad formats and lost devices this way, which Swift cannot catch.
NSString *_Nullable ObjCExceptionRaised(void (NS_NOESCAPE ^block)(void));

NS_ASSUME_NONNULL_END
