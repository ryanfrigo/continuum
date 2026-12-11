#import "TonePlayer.h"

@implementation TonePlayer

+ (BOOL)play:(AVAudioPCMBuffer *)buffer on:(AVAudioPlayerNode *)node afterFrames:(AVAudioFramePosition)frames {
    @try {
        [node play];
        AVAudioTime *start = nil;
        if (frames > 0) {
            start = [AVAudioTime timeWithSampleTime:node.lastRenderTime.sampleTime + frames
                                             atRate:buffer.format.sampleRate];
        }
        [node scheduleBuffer:buffer atTime:start options:0 completionHandler:nil];
        return YES;
    } @catch (NSException *exception) {
        NSLog(@"Tone skipped: %@", exception.reason);
        return NO;
    }
}

@end
