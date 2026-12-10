//
//  StreamView.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "ControllerSupport.h"
#import "OnScreenControls.h"
#import "Moonlight-Swift.h"
#import "StreamConfiguration.h"

@protocol UserInteractionDelegate <NSObject>

- (void) userInteractionBegan;
- (void) userInteractionEnded;

@end

#if TARGET_OS_TV
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate>
#else
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate, UIPointerInteractionDelegate>
#endif

- (void) setupStreamView:(ControllerSupport*)controllerSupport
     interactionDelegate:(id<UserInteractionDelegate>)interactionDelegate
                  config:(StreamConfiguration*)streamConfig;
- (void) showOnScreenControls;
- (OnScreenControlsLevel) getCurrentOscState;

// Called after the view is resized or the stream is restarted at a new size
- (void) streamGeometryChanged:(StreamConfiguration*)streamConfig;

// Show or hide the software keyboard (same as the two-finger double tap)
- (void) toggleKeyboard;

#if !TARGET_OS_TV
- (void) updateCursorLocation:(CGPoint)location isMouse:(BOOL)isMouse;

// Fold build: switch between touchpad and touchscreen while streaming
- (void) foldSetTouchscreen:(BOOL)touchscreen;

// Fold build: apply a new on-screen controls setting while streaming
- (void) foldSetOnScreenControls:(OnScreenControlsLevel)level;

// Fold build: the spot the user last tapped or clicked on the PC screen, as a
// fraction of the view (0...1 on each axis). Used to keep the text being
// typed visible above the on-screen keyboard. Only known for touchscreen
// taps, pencil taps and real mouse clicks (not the trackpad, which moves a
// cursor whose position the client doesn't know).
@property (nonatomic, readonly) BOOL foldHasFocusPoint;
@property (nonatomic, readonly) CGPoint foldFocusPoint;
// Called on the main thread whenever foldFocusPoint changes
@property (nonatomic, copy) void (^foldFocusChanged)(void);
#endif

@end
