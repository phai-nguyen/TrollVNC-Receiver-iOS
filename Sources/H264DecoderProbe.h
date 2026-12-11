// SPDX-License-Identifier: GPL-2.0-only
#import <UIKit/UIKit.h>
#import <CoreVideo/CoreVideo.h>
void TVRunH264DecoderProbe(void (^log)(NSString *), BOOL (^cancelled)(void), void (^completion)(BOOL,NSString *,UIImage *));
void TVRunH264NetworkSample(NSString *host,uint16_t port,NSString *code,BOOL secure,BOOL runtime,BOOL live,void (^log)(NSString *),
                           BOOL (^cancelled)(void),void (^showFrame)(UIImage *,unsigned),
                           BOOL (^renderFrame)(CVPixelBufferRef,unsigned),
                           void (^completion)(BOOL,NSString *,UIImage *));
