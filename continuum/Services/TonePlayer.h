#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN

/// AVAudioPlayerNode reports "can't play now" (the hardware changed under the
/// engine, the app just left the screen) by raising an Objective-C exception,
/// which Swift can't catch: it killed the app mid-animation (Nov 2026). Only
/// iOS 27 has a version that returns an error, so catch it here.
@interface TonePlayer : NSObject
/// Starts `node` and schedules `buffer` `frames` from now. NO if AVFAudio refused.
+ (BOOL)play:(AVAudioPCMBuffer *)buffer on:(AVAudioPlayerNode *)node afterFrames:(AVAudioFramePosition)frames;
@end

NS_ASSUME_NONNULL_END
