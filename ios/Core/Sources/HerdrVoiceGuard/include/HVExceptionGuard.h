#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs a block and turns an Objective-C exception raised inside it into a text, because Swift cannot catch
/// one and the audio engine raises them (a tap whose format does not match the hardware, an engine that cannot
/// start). Returns nil when the block ran to the end, else "<name>: <reason>".
NSString *_Nullable HVCatchException(NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
