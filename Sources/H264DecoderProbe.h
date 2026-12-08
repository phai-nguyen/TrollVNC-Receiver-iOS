// SPDX-License-Identifier: GPL-2.0-only
#import <UIKit/UIKit.h>
void TVRunH264DecoderProbe(void (^log)(NSString *line), void (^completion)(BOOL pass, NSString *summary, UIImage *preview));
