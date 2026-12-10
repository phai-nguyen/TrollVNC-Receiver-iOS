// SPDX-License-Identifier: GPL-2.0-only
#import "H264DecoderProbe.h"
#import "TV101Offline.inc"
void TVRunH264DecoderProbe(void (^log)(NSString *), BOOL (^cancelled)(void), void (^completion)(BOOL,NSString *,UIImage *)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        @autoreleasepool {
            UIImage *preview=nil;NSString *summary=nil;
            BOOL pass=TV101RunFixture(@"A14",log,cancelled,&preview,&summary);
            dispatch_async(dispatch_get_main_queue(),^{if(completion)completion(pass,summary,preview);});
        }
    });
}
