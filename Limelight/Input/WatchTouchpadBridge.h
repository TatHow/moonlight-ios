//
//  WatchTouchpadBridge.h
//  Moonlight
//
//  Lets the Apple Watch companion app (MoonlightWatch/) act as a touchpad for
//  the PC while a stream is running. The watch sends small WatchConnectivity
//  messages (pointer deltas, clicks, button holds, scroll) and this bridge
//  turns them into Moonlight mouse input.
//
//  The implementation lives in WatchTouchpadBridgeImpl.h, compiled into
//  AppDelegate.m (header-only so no project file changes are needed).
//

#import <Foundation/Foundation.h>

#if TARGET_OS_IOS && !TARGET_OS_MACCATALYST

@interface WatchTouchpadBridge : NSObject

// Starts listening for the watch. Call once at launch.
+ (void)start;

// Tells the watch whether a stream is running, so it can show that.
+ (void)setStreaming:(BOOL)streaming;

@end

#define WATCH_SET_STREAMING(x) [WatchTouchpadBridge setStreaming:(x)]

#else

#define WATCH_SET_STREAMING(x) do {} while (0)

#endif
