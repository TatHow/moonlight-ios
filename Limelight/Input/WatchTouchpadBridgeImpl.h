//
//  WatchTouchpadBridgeImpl.h
//  Moonlight
//
//  Implementation of WatchTouchpadBridge. Include from exactly one .m file
//  (AppDelegate.m).
//
//  Messages from the watch are dictionaries with a "t" (type) key:
//    move   dx, dy   finger movement in watch points (accelerated here)
//    click  b        click a button (1 = left, 3 = right)
//    down   b        press and hold a button (drag)
//    up     b        release a held button
//    scroll d        Digital Crown scroll, in crown rotations
//    hello           the watch app opened; we answer with the stream state
//

#import "WatchTouchpadBridge.h"

#if TARGET_OS_IOS && !TARGET_OS_MACCATALYST

#import <WatchConnectivity/WatchConnectivity.h>
#include <Limelight.h>
#include <unistd.h>

@interface WatchTouchpadBridge () <WCSessionDelegate>
@end

@implementation WatchTouchpadBridge {
    float _accumX, _accumY, _scrollAccum;
    BOOL _streaming;
}

+ (WatchTouchpadBridge*)shared {
    static WatchTouchpadBridge* bridge;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bridge = [[WatchTouchpadBridge alloc] init];
    });
    return bridge;
}

+ (void)start {
    if (![WCSession isSupported]) {
        return;
    }
    WCSession* session = [WCSession defaultSession];
    session.delegate = [self shared];
    [session activateSession];
}

+ (void)setStreaming:(BOOL)streaming {
    WatchTouchpadBridge* bridge = [self shared];
    @synchronized (bridge) {
        if (bridge->_streaming == streaming) {
            return;
        }
        bridge->_streaming = streaming;
    }
    [bridge pushState];
}

- (BOOL)streaming {
    @synchronized (self) {
        return _streaming;
    }
}

- (void)pushState {
    if (![WCSession isSupported]) {
        return;
    }
    WCSession* session = [WCSession defaultSession];
    if (session.activationState != WCSessionActivationStateActivated || !session.isPaired || !session.isWatchAppInstalled) {
        return;
    }
    NSDictionary* state = @{ @"streaming": @([self streaming]) };
    NSError* error = nil;
    [session updateApplicationContext:state error:&error];
    if (session.isReachable) {
        [session sendMessage:@{ @"t": @"state", @"streaming": @([self streaming]) } replyHandler:nil errorHandler:nil];
    }
}

static int WatchButton(id value) {
    switch ([value intValue]) {
        case 3: return BUTTON_RIGHT;
        case 2: return BUTTON_MIDDLE;
        default: return BUTTON_LEFT;
    }
}

- (void)handle:(NSDictionary<NSString*, id>*)message {
    NSString* type = message[@"t"];
    if ([type isEqualToString:@"move"]) {
        float x = [message[@"dx"] floatValue], y = [message[@"dy"] floatValue];
        // The watch screen is tiny, so movement is amplified more than on the
        // iPhone trackpad. Slow moves stay precise, quick flicks cross the screen.
        float speed = hypotf(x, y);
        float gain = 2.4f + MIN(speed / 5.0f, 5.0f);
        _accumX += x * gain;
        _accumY += y * gain;
        short dx = (short)_accumX, dy = (short)_accumY;
        if (dx != 0 || dy != 0) {
            LiSendMouseMoveEvent(dx, dy);
            _accumX -= dx;
            _accumY -= dy;
        }
    } else if ([type isEqualToString:@"click"]) {
        int button = WatchButton(message[@"b"]);
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, button);
        usleep(20 * 1000);
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, button);
    } else if ([type isEqualToString:@"down"]) {
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, WatchButton(message[@"b"]));
    } else if ([type isEqualToString:@"up"]) {
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, WatchButton(message[@"b"]));
    } else if ([type isEqualToString:@"scroll"]) {
        // One full crown turn scrolls about ten notches
        _scrollAccum += [message[@"d"] floatValue] * 120.0f * 10.0f;
        short d = (short)_scrollAccum;
        if (d != 0) {
            LiSendHighResScrollEvent(d);
            _scrollAccum -= d;
        }
    }
}

#pragma mark - WCSessionDelegate

- (void)session:(WCSession *)session activationDidCompleteWithState:(WCSessionActivationState)activationState error:(NSError *)error {
    if (activationState == WCSessionActivationStateActivated) {
        [self pushState];
    }
}

- (void)sessionDidBecomeInactive:(WCSession *)session {
}

- (void)sessionDidDeactivate:(WCSession *)session {
    // Switched to another watch: reactivate for it
    [session activateSession];
}

- (void)sessionWatchStateDidChange:(WCSession *)session {
    [self pushState];
}

- (void)session:(WCSession *)session didReceiveMessage:(NSDictionary<NSString *,id> *)message {
    [self handle:message];
}

- (void)session:(WCSession *)session didReceiveMessage:(NSDictionary<NSString *,id> *)message replyHandler:(void (^)(NSDictionary<NSString *,id> * _Nonnull))replyHandler {
    [self handle:message];
    replyHandler(@{ @"t": @"state", @"streaming": @([self streaming]) });
}

@end

#endif
