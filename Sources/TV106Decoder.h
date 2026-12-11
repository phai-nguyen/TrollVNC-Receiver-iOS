// SPDX-License-Identifier: GPL-2.0-or-later
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

@interface TV106Decoder : NSObject
@property(nonatomic, readonly) NSInteger hardwareActive;
- (void)reset;
// Payload is one access unit from the TrollVNC experimental full-frame sender.
- (CVPixelBufferRef)copyFrame:(NSData *)annexB
                       flags:(uint32_t)flags
                       width:(int)width
                      height:(int)height CF_RETURNS_RETAINED;
@end
