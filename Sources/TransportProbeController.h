// SPDX-License-Identifier: GPL-2.0-only
#import <UIKit/UIKit.h>
@interface TransportProbeController : UIViewController
@property(nonatomic,copy) void (^log)(NSString *line);
@end
