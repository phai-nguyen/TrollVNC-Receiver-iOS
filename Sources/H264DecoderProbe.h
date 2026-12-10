// SPDX-License-Identifier: GPL-2.0-only
#import <UIKit/UIKit.h>
void TVRunH264DecoderProbe(void (^log)(NSString *), BOOL (^cancelled)(void), void (^completion)(BOOL,NSString *,UIImage *));
void TVRunH264NetworkSample(NSString *host,uint16_t port,NSString *code,BOOL secure,void (^log)(NSString *),
                           BOOL (^cancelled)(void),void (^showFrame)(UIImage *,unsigned),
                           void (^completion)(BOOL,NSString *,UIImage *));
