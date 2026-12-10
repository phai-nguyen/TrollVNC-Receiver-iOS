// SPDX-License-Identifier: GPL-2.0-only
#import <UIKit/UIKit.h>
void TVRunH264DecoderProbe(void (^log)(NSString *), BOOL (^cancelled)(void), void (^completion)(BOOL,NSString *,UIImage *));
