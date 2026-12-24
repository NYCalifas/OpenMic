#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block` and returns any Objective-C exception it raised instead of letting it
/// crash the app. Swift `do/catch` cannot catch NSException: AVAudioEngine raises one
/// from `installTap` when the mic changes under it (crash on build 202612171307).
/// Use only around Apple calls that are documented to raise, never as a general catch-all.
NSException * _Nullable OMCatchObjCException(NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
