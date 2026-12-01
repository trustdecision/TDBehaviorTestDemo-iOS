#import "VideoOutputHook.h"
#import <objc/runtime.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <stdatomic.h>

@interface VideoOutputHook ()
+ (void)stopMockVideoFeed;
@end

static NSString *g_mockVideoPath = nil;

static BOOL g_isHooked = NO;
static IMP orig_setSampleBufferDelegate_queue = NULL;
static IMP orig_previewLayer_setSession = NULL;

static AVPlayer *g_mockPlayer = nil;
static AVPlayerItemVideoOutput *g_videoOutput = nil;
static dispatch_queue_t g_feedQueue = nil;
static atomic_bool g_feedRunning = ATOMIC_VAR_INIT(false);
static atomic_uint_fast64_t g_feedGeneration = ATOMIC_VAR_INIT(0);
static __weak id<AVCaptureVideoDataOutputSampleBufferDelegate> g_savedDelegate = nil;
static dispatch_queue_t g_savedDelegateQueue = nil;
static AVCaptureVideoDataOutput *g_hookedVideoOutput = nil;
static NSHashTable<AVCaptureVideoPreviewLayer *> *g_hookedPreviewLayers = nil;

static const void *kMockDisplayLayerKey = &kMockDisplayLayerKey;

static void feedMockFrameLoop(void);
static CMSampleBufferRef createSampleBufferFromPixelBuffer(CVPixelBufferRef pixBuf, CMTime pts);
static void installMockDisplayLayer(AVCaptureVideoPreviewLayer *previewLayer);
static void displayMockSampleBuffer(CMSampleBufferRef sampleBuffer, uint_fast64_t generation);

static void swizzled_setSampleBufferDelegate_queue(AVCaptureVideoDataOutput *self, SEL _cmd, id delegate, dispatch_queue_t queue)
{
    NSLog(@"[Hook] setSampleBufferDelegate:queue: 被调用，delegate=%@, queue=%@", delegate, queue);

    if (!delegate || !queue) {
        if (self == g_hookedVideoOutput) {
            [VideoOutputHook stopMockVideoFeed];
            g_savedDelegate = nil;
            g_savedDelegateQueue = nil;
            g_hookedVideoOutput = nil;
        }
        return;
    }

    g_hookedVideoOutput = self;
    g_savedDelegate = delegate;
    g_savedDelegateQueue = queue;

    // 每次 SDK 创建新的采集管理器时，都从视频开头建立一条全新的帧会话。
    feedMockFrameLoop();
}

static void swizzled_previewLayer_setSession(AVCaptureVideoPreviewLayer *self, SEL _cmd, AVCaptureSession *session)
{
    ((void (*)(id, SEL, AVCaptureSession *))orig_previewLayer_setSession)(self, _cmd, session);

    if (session && g_hookedVideoOutput && [session.outputs containsObject:g_hookedVideoOutput]) {
        installMockDisplayLayer(self);
    }
}

@implementation VideoOutputHook

+ (void)startHook
{
    if (g_isHooked) return;
    g_mockVideoPath = [[NSBundle mainBundle] pathForResource:@"TDBehavior_TEST_SYNTHETIC_liveness_replay" ofType:@"mp4"];

    Class cls = [AVCaptureVideoDataOutput class];
    SEL origSel = @selector(setSampleBufferDelegate:queue:);
    Method origMethod = class_getInstanceMethod(cls, origSel);
    if (!origMethod) {
        NSLog(@"[Hook Error] 找不到 AVCaptureVideoDataOutput setSampleBufferDelegate:queue:");
        return;
    }
    orig_setSampleBufferDelegate_queue = method_getImplementation(origMethod);
    method_setImplementation(origMethod, (IMP)swizzled_setSampleBufferDelegate_queue);

    Class previewLayerClass = [AVCaptureVideoPreviewLayer class];
    SEL setSessionSelector = @selector(setSession:);
    Method setSessionMethod = class_getInstanceMethod(previewLayerClass, setSessionSelector);
    if (!setSessionMethod) {
        method_setImplementation(origMethod, orig_setSampleBufferDelegate_queue);
        orig_setSampleBufferDelegate_queue = NULL;
        NSLog(@"[Hook Error] 找不到 AVCaptureVideoPreviewLayer setSession:");
        return;
    }
    orig_previewLayer_setSession = method_getImplementation(setSessionMethod);
    method_setImplementation(setSessionMethod, (IMP)swizzled_previewLayer_setSession);

    g_hookedPreviewLayers = [NSHashTable weakObjectsHashTable];
    g_isHooked = YES;
    NSLog(@"[Hook] 视频数据与预览同步 hook success");
}

+ (void)stopHook
{
    if (!g_isHooked) return;
    Class cls = [AVCaptureVideoDataOutput class];
    SEL origSel = @selector(setSampleBufferDelegate:queue:);
    Method origMethod = class_getInstanceMethod(cls, origSel);
    if (origMethod && orig_setSampleBufferDelegate_queue) {
        method_setImplementation(origMethod, orig_setSampleBufferDelegate_queue);
    }

    Method setSessionMethod = class_getInstanceMethod([AVCaptureVideoPreviewLayer class], @selector(setSession:));
    if (setSessionMethod && orig_previewLayer_setSession) {
        method_setImplementation(setSessionMethod, orig_previewLayer_setSession);
    }

    [self stopMockVideoFeed];
    g_savedDelegate = nil;
    g_savedDelegateQueue = nil;
    g_hookedVideoOutput = nil;
    orig_setSampleBufferDelegate_queue = NULL;
    orig_previewLayer_setSession = NULL;
    g_isHooked = NO;
    NSLog(@"[Hook] restore original method");
}

+ (void)setMockVideoPath:(NSString *)path
{
    g_mockVideoPath = path;
}

+ (void)stopMockVideoFeed
{
    atomic_store(&g_feedRunning, false);
    atomic_fetch_add(&g_feedGeneration, 1);
    if (g_mockPlayer) {
        [g_mockPlayer pause];
        g_mockPlayer = nil;
    }
    g_videoOutput = nil;
    g_feedQueue = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];

    void (^removeDisplayLayers)(void) = ^{
        for (AVCaptureVideoPreviewLayer *previewLayer in g_hookedPreviewLayers.allObjects) {
            AVSampleBufferDisplayLayer *displayLayer = objc_getAssociatedObject(previewLayer, kMockDisplayLayerKey);
            [displayLayer flushAndRemoveImage];
            [displayLayer removeFromSuperlayer];
            objc_setAssociatedObject(previewLayer, kMockDisplayLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [g_hookedPreviewLayers removeAllObjects];
    };

    if (NSThread.isMainThread) {
        removeDisplayLayers();
    } else {
        dispatch_async(dispatch_get_main_queue(), removeDisplayLayers);
    }
}

+ (void)onVideoEnd:(NSNotification *)notify
{
    AVPlayerItem *item = notify.object;
    [item seekToTime:kCMTimeZero completionHandler:^(BOOL finished) {
        if (finished && g_mockPlayer.currentItem == item) {
            [g_mockPlayer play];
        }
    }];
}

@end

static void feedMockFrameLoop(void)
{
    [VideoOutputHook stopMockVideoFeed];

    if (g_mockVideoPath.length == 0) {
        NSLog(@"[Hook Error] 模拟视频不存在");
        return;
    }

    NSURL *videoURL = [NSURL fileURLWithPath:g_mockVideoPath];
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:videoURL];

    NSDictionary *pixAttr = @{
        (NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)
    };
    g_videoOutput = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:pixAttr];
    [item addOutput:g_videoOutput];

    g_mockPlayer = [AVPlayer playerWithPlayerItem:item];
    g_mockPlayer.volume = 0;
    g_mockPlayer.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    [[NSNotificationCenter defaultCenter] addObserver:[VideoOutputHook class]
                                             selector:@selector(onVideoEnd:)
                                                 name:AVPlayerItemDidPlayToEndTimeNotification
                                               object:item];

    g_feedQueue = dispatch_queue_create("com.mock.camera.feed", DISPATCH_QUEUE_SERIAL);
    uint_fast64_t generation = atomic_fetch_add(&g_feedGeneration, 1) + 1;
    atomic_store(&g_feedRunning, true);
    [g_mockPlayer play];

    AVPlayerItemVideoOutput *videoOutputForSession = g_videoOutput;
    dispatch_queue_t feedQueueForSession = g_feedQueue;
    dispatch_async(feedQueueForSession, ^{
        CMTime lastPts = kCMTimeZero;
        while (atomic_load(&g_feedRunning) && atomic_load(&g_feedGeneration) == generation) {
            CFTimeInterval hostTS = CACurrentMediaTime();
            CMTime itemTime = [videoOutputForSession itemTimeForHostTime:hostTS];

            // 播放器循环到开头后 PTS 会变小，必须同步重置比较基准。
            if (CMTIME_IS_NUMERIC(itemTime) && CMTimeCompare(itemTime, lastPts) < 0) {
                lastPts = kCMTimeZero;
            }

            if (CMTIME_IS_NUMERIC(itemTime) &&
                CMTimeCompare(itemTime, lastPts) > 0 &&
                [videoOutputForSession hasNewPixelBufferForItemTime:itemTime]) {
                CVPixelBufferRef pixBuf = [videoOutputForSession copyPixelBufferForItemTime:itemTime
                                                                          itemTimeForDisplay:NULL];
                if (pixBuf) {
                    CMSampleBufferRef sb = createSampleBufferFromPixelBuffer(pixBuf, itemTime);
                    if (sb) {
                        displayMockSampleBuffer(sb, generation);

                        id<AVCaptureVideoDataOutputSampleBufferDelegate> delegate = g_savedDelegate;
                        dispatch_queue_t delegateQueue = g_savedDelegateQueue;
                        AVCaptureVideoDataOutput *videoOutput = g_hookedVideoOutput;
                        AVCaptureConnection *connection = [videoOutput connectionWithMediaType:AVMediaTypeVideo];
                        if (delegate && delegateQueue && videoOutput && connection) {
                            CFRetain(sb);
                            dispatch_async(delegateQueue, ^{
                                if (atomic_load(&g_feedGeneration) == generation) {
                                    [delegate captureOutput:videoOutput
                                     didOutputSampleBuffer:sb
                                           fromConnection:connection];
                                }
                                CFRelease(sb);
                            });
                        }
                        CFRelease(sb);
                    }
                    CVPixelBufferRelease(pixBuf);
                }
                lastPts = itemTime;
            }
            usleep(16000);
        }
    });
}

static CMSampleBufferRef createSampleBufferFromPixelBuffer(CVPixelBufferRef pixBuf, CMTime pts)
{
    if (!pixBuf) return NULL;
    CMVideoFormatDescriptionRef fmtDesc = NULL;
    CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixBuf, &fmtDesc);
    if (!fmtDesc) return NULL;

    CMSampleTimingInfo timingInfo;
    timingInfo.duration = CMTimeMake(1, 30);
    timingInfo.presentationTimeStamp = pts;
    timingInfo.decodeTimeStamp = pts;

    CMSampleBufferRef sampleBuffer = NULL;
    CMSampleBufferCreateForImageBuffer(kCFAllocatorDefault, pixBuf, YES, NULL, NULL, fmtDesc, &timingInfo, &sampleBuffer);
    CFRelease(fmtDesc);
    return sampleBuffer;
}

static void installMockDisplayLayer(AVCaptureVideoPreviewLayer *previewLayer)
{
    void (^installation)(void) = ^{
        AVSampleBufferDisplayLayer *displayLayer = objc_getAssociatedObject(previewLayer, kMockDisplayLayerKey);
        if (!displayLayer) {
            displayLayer = [[AVSampleBufferDisplayLayer alloc] init];
            displayLayer.videoGravity = previewLayer.videoGravity;
            displayLayer.backgroundColor = UIColor.blackColor.CGColor;
            displayLayer.frame = previewLayer.bounds;
            [previewLayer addSublayer:displayLayer];
            objc_setAssociatedObject(previewLayer,
                                     kMockDisplayLayerKey,
                                     displayLayer,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        displayLayer.frame = previewLayer.bounds;
        if (![g_hookedPreviewLayers containsObject:previewLayer]) {
            [g_hookedPreviewLayers addObject:previewLayer];
        }
    };

    if (NSThread.isMainThread) {
        installation();
    } else {
        dispatch_async(dispatch_get_main_queue(), installation);
    }
}

static void displayMockSampleBuffer(CMSampleBufferRef sampleBuffer, uint_fast64_t generation)
{
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, YES);
    if (attachments && CFArrayGetCount(attachments) > 0) {
        CFMutableDictionaryRef attachment = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
        CFDictionarySetValue(attachment, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
    }

    CFRetain(sampleBuffer);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (atomic_load(&g_feedGeneration) != generation) {
            CFRelease(sampleBuffer);
            return;
        }

        for (AVCaptureVideoPreviewLayer *previewLayer in g_hookedPreviewLayers.allObjects) {
            AVSampleBufferDisplayLayer *displayLayer = objc_getAssociatedObject(previewLayer, kMockDisplayLayerKey);
            if (!displayLayer) {
                continue;
            }

            displayLayer.frame = previewLayer.bounds;
            if (displayLayer.status == AVQueuedSampleBufferRenderingStatusFailed) {
                NSLog(@"[Hook] 预览渲染失败，正在刷新: %@", displayLayer.error);
                [displayLayer flush];
            }
            if (displayLayer.readyForMoreMediaData) {
                [displayLayer enqueueSampleBuffer:sampleBuffer];
            }
        }
        CFRelease(sampleBuffer);
    });
}
