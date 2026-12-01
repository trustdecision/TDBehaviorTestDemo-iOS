#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

@interface VideoOutputHook : NSObject
+ (void)startHook;
+ (void)stopHook;
+ (void)setMockVideoPath:(NSString *)path;
@end
