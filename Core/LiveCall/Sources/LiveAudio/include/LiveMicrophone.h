// Modified by the NanoDive project (2026) from Skydive for iOS (JuanQuenga/skydive-ios, Apache-2.0),
// Examples/CellUseDemo/SkydiveAudio.h: renamed, and left out where WebRTC has no audio devices.
#pragma once
#import <Foundation/Foundation.h>
#if __has_include(<WebRTC/RTCAudioDevice.h>)
#import <WebRTC/RTCAudioDevice.h>

// The session owner explicitly starts and stops the physical microphone.
// WebRTC negotiation alone must never turn it on.
@interface LiveMicrophone : NSObject <RTCAudioDevice>
- (BOOL)startCapture;
- (void)stopCapture;
@property(nonatomic,readonly) uint64_t waveformSnapshot;
@property(nonatomic,readonly) NSUInteger inputFrames;
@property(nonatomic,readonly) NSUInteger deliveredFrames;
@property(nonatomic,readonly) BOOL hasSignal;
@property(nonatomic,readonly) int32_t lastStatus;
@end
#endif
