//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "StreamFrameViewController.h"
#import "MainFrameViewController.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "ControllerSupport.h"
#import "DataManager.h"
#import "HttpManager.h"
#import "FoldDisplayMatch.h"
#import "FoldTheme.h"
#import "../Input/FoldKeyboard.h"
#import "../Input/WatchTouchpadBridge.h"

#import <AVFoundation/AVFoundation.h>

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <Limelight.h>

#if TARGET_OS_TV
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#endif

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

#if !TARGET_OS_TV
#pragma mark - Trackpad surface

// A laptop-style trackpad that drives the PC's mouse pointer:
// one finger moves, tap = left click (tap twice to double-click), two-finger
// tap = right click, three-finger tap = middle click, two fingers scroll
// (with a glide after a flick), press and hold then move to drag. With a
// keyboard handler set, a two-finger double tap opens the keyboard.
@interface FoldTrackpadSurface : UIView
// Light tap on every click (trackpad-only mode)
@property (nonatomic) BOOL clickHaptics;
// The button a one-finger tap at this point clicks (left when not set)
@property (nonatomic, copy) int (^buttonForTap)(CGPoint point);
// Two-finger double tap. A two-finger tap then waits a moment before it
// right clicks, to tell the two apart.
@property (nonatomic, copy) void (^keyboardHandler)(void);
// Every new touch on the trackpad
@property (nonatomic, copy) void (^touchHandler)(void);
// A strip (in this view's coordinates) where one finger scrolls the way two
// fingers do elsewhere. Empty for none.
@property (nonatomic) CGRect scrollStripFrame;
// The scroll strip started or stopped scrolling
@property (nonatomic, copy) void (^scrollStripHandler)(BOOL active);
- (void)click:(int)button;
@end

@implementation FoldTrackpadSurface {
    CGPoint _lastPan;
    CGPoint _lastScroll;
    CGPoint _lastDrag;
    float _accumX, _accumY;
    float _scrollAccumX, _scrollAccumY;
    CADisplayLink* _glide;
    CGPoint _glideVelocity;
    UIImpactFeedbackGenerator* _haptic;
    UITapGestureRecognizer* _twoTap;
    UITapGestureRecognizer* _twoDoubleTap;
    UIPanGestureRecognizer* _move;
    UIPanGestureRecognizer* _stripScroll;
    UILongPressGestureRecognizer* _drag;
    CGPoint _touchStart;
    BOOL _touchStartInStrip;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.multipleTouchEnabled = YES;

        UIPanGestureRecognizer* move = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(trackpadMoved:)];
        move.maximumNumberOfTouches = 1;
        [self addGestureRecognizer:move];
        _move = move;

        // One finger in the scroll strip scrolls like two fingers
        _stripScroll = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(trackpadStripScrolled:)];
        _stripScroll.maximumNumberOfTouches = 1;
        [self addGestureRecognizer:_stripScroll];

        UIPanGestureRecognizer* scroll = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(trackpadScrolled:)];
        scroll.minimumNumberOfTouches = 2;
        scroll.maximumNumberOfTouches = 2;
        [self addGestureRecognizer:scroll];

        // Tap = left click (tap twice to double-click), two-finger tap = right click
        UITapGestureRecognizer* tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(trackpadTapped:)];
        [self addGestureRecognizer:tap];

        UITapGestureRecognizer* twoTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(trackpadTwoFingerTapped:)];
        twoTap.numberOfTouchesRequired = 2;
        [self addGestureRecognizer:twoTap];
        _twoTap = twoTap;

        UITapGestureRecognizer* threeTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(trackpadThreeFingerTapped:)];
        threeTap.numberOfTouchesRequired = 3;
        [self addGestureRecognizer:threeTap];

        // Press and hold, then drag, to click-and-drag
        UILongPressGestureRecognizer* drag = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(trackpadDragged:)];
        drag.minimumPressDuration = 0.35;
        [self addGestureRecognizer:drag];
        [move requireGestureRecognizerToFail:drag];
        _drag = drag;
    }
    return self;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer*)g {
    // A finger that lands in the scroll strip only scrolls: it doesn't move
    // the pointer or start a drag
    BOOL inStrip = _touchStartInStrip && g.numberOfTouches <= 1;
    if (g == _stripScroll) {
        return inStrip;
    }
    if ((g == _move || g == _drag) && inStrip) {
        return NO;
    }
    return [super gestureRecognizerShouldBegin:g];
}

- (void)setKeyboardHandler:(void (^)(void))keyboardHandler {
    _keyboardHandler = [keyboardHandler copy];
    if (_keyboardHandler != nil && _twoDoubleTap == nil) {
        _twoDoubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(trackpadTwoFingerDoubleTapped:)];
        _twoDoubleTap.numberOfTouchesRequired = 2;
        _twoDoubleTap.numberOfTapsRequired = 2;
        [self addGestureRecognizer:_twoDoubleTap];
        [_twoTap requireGestureRecognizerToFail:_twoDoubleTap];
    }
}

- (void)tick {
    if (!_clickHaptics) {
        return;
    }
    if (_haptic == nil) {
        _haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    }
    [_haptic impactOccurred];
}

- (void)click:(int)button {
    [self tick];
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, button);
    usleep(20 * 1000);
    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, button);
}

// Pointer acceleration: slow movements stay precise, fast ones cover the screen
- (void)moveByDelta:(CGPoint)delta {
    float speed = hypotf(delta.x, delta.y);
    float gain = 1.6f + MIN(speed / 12.0f, 2.4f);
    _accumX += delta.x * gain;
    _accumY += delta.y * gain;
    short dx = (short)_accumX, dy = (short)_accumY;
    if (dx != 0 || dy != 0) {
        LiSendMouseMoveEvent(dx, dy);
        _accumX -= dx;
        _accumY -= dy;
    }
}

- (void)trackpadMoved:(UIPanGestureRecognizer*)g {
    CGPoint t = [g translationInView:self];
    if (g.state == UIGestureRecognizerStateBegan) {
        [self stopGlide];
        _lastPan = t;
        return;
    }
    [self moveByDelta:CGPointMake(t.x - _lastPan.x, t.y - _lastPan.y)];
    _lastPan = t;
}

// Natural scrolling: content follows the fingers, like an iPhone or a Mac trackpad
- (void)scrollByDelta:(CGPoint)delta {
    _scrollAccumY += delta.y * 8;
    _scrollAccumX += -delta.x * 8;
    short dy = (short)_scrollAccumY, dx = (short)_scrollAccumX;
    if (dy != 0) {
        LiSendHighResScrollEvent(dy);
        _scrollAccumY -= dy;
    }
    if (dx != 0) {
        LiSendHighResHScrollEvent(dx);
        _scrollAccumX -= dx;
    }
}

- (void)trackpadScrolled:(UIPanGestureRecognizer*)g {
    CGPoint t = [g translationInView:self];
    switch (g.state) {
        case UIGestureRecognizerStateBegan:
            [self stopGlide];
            _lastScroll = t;
            break;
        case UIGestureRecognizerStateChanged:
            [self scrollByDelta:CGPointMake(t.x - _lastScroll.x, t.y - _lastScroll.y)];
            _lastScroll = t;
            break;
        case UIGestureRecognizerStateEnded: {
            // Keep gliding after the fingers lift, slowing down like iOS scrolling
            CGPoint v = [g velocityInView:self];
            if (hypot(v.x, v.y) > 150) {
                [self stopGlide];
                _glideVelocity = v;
                _glide = [CADisplayLink displayLinkWithTarget:self selector:@selector(glideStep:)];
                [_glide addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
            }
            break;
        }
        default:
            break;
    }
}

- (void)trackpadStripScrolled:(UIPanGestureRecognizer*)g {
    CGPoint t = [g translationInView:self];
    switch (g.state) {
        case UIGestureRecognizerStateBegan:
            [self stopGlide];
            _lastScroll = t;
            if (self.scrollStripHandler) {
                self.scrollStripHandler(YES);
            }
            break;
        case UIGestureRecognizerStateChanged:
            // Up and down only, so a slightly slanted swipe doesn't scroll sideways
            [self scrollByDelta:CGPointMake(0, t.y - _lastScroll.y)];
            _lastScroll = t;
            break;
        default: {
            if (g.state == UIGestureRecognizerStateEnded) {
                CGPoint v = [g velocityInView:self];
                if (fabs(v.y) > 150) {
                    [self stopGlide];
                    _glideVelocity = CGPointMake(0, v.y);
                    _glide = [CADisplayLink displayLinkWithTarget:self selector:@selector(glideStep:)];
                    [_glide addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
                }
            }
            if (self.scrollStripHandler) {
                self.scrollStripHandler(NO);
            }
            break;
        }
    }
}

- (void)glideStep:(CADisplayLink*)link {
    CFTimeInterval dt = link.targetTimestamp - link.timestamp;
    if (dt <= 0 || dt > 0.1) {
        dt = 1.0 / 60;
    }
    [self scrollByDelta:CGPointMake(_glideVelocity.x * dt, _glideVelocity.y * dt)];
    double decay = pow(0.94, dt * 60);
    _glideVelocity = CGPointMake(_glideVelocity.x * decay, _glideVelocity.y * decay);
    if (hypot(_glideVelocity.x, _glideVelocity.y) < 30) {
        [self stopGlide];
    }
}

- (void)stopGlide {
    [_glide invalidate];
    _glide = nil;
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    // Touching the trackpad stops a glide, like touching the glass on iOS
    [self stopGlide];
    if ([[event touchesForView:self] count] <= touches.count) {
        // The first finger down decides whether this is a strip scroll
        _touchStart = [[touches anyObject] locationInView:self];
        _touchStartInStrip = !CGRectIsEmpty(_scrollStripFrame) && CGRectContainsPoint(_scrollStripFrame, _touchStart);
    }
    if (self.touchHandler) {
        self.touchHandler();
    }
    [super touchesBegan:touches withEvent:event];
}

- (void)willMoveToWindow:(UIWindow*)newWindow {
    [super willMoveToWindow:newWindow];
    if (newWindow == nil) {
        [self stopGlide];
    }
}

- (void)trackpadTapped:(UITapGestureRecognizer*)g {
    int button = BUTTON_LEFT;
    if (self.buttonForTap != nil) {
        button = self.buttonForTap([g locationInView:self]);
    }
    [self click:button];
}

- (void)trackpadTwoFingerTapped:(UITapGestureRecognizer*)g {
    [self click:BUTTON_RIGHT];
}

- (void)trackpadThreeFingerTapped:(UITapGestureRecognizer*)g {
    [self click:BUTTON_MIDDLE];
}

- (void)trackpadTwoFingerDoubleTapped:(UITapGestureRecognizer*)g {
    if (self.keyboardHandler) {
        [self tick];
        self.keyboardHandler();
    }
}

- (void)trackpadDragged:(UILongPressGestureRecognizer*)g {
    CGPoint p = [g locationInView:self];
    switch (g.state) {
        case UIGestureRecognizerStateBegan:
            [self stopGlide];
            [self tick];
            _lastDrag = p;
            LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
            break;
        case UIGestureRecognizerStateChanged:
            [self moveByDelta:CGPointMake(p.x - _lastDrag.x, p.y - _lastDrag.y)];
            _lastDrag = p;
            break;
        default:
            LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
            break;
    }
}

@end

#pragma mark - Fold input panel

// Shown on the half of a folded iPhone that isn't showing the stream, like the
// bottom half of a laptop: a full PC keyboard with a trackpad and mouse buttons.
@interface FoldInputPanel : UIView
@property (nonatomic, weak) StreamView* streamView;
@property (nonatomic, copy) void (^fullScreenHandler)(void);
@end

@implementation FoldInputPanel {
    FoldKeyboardView* _keyboard;
    FoldTrackpadSurface* _trackpad;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = FoldColorKeyboardBackground();
        self.multipleTouchEnabled = YES;

        _keyboard = [[FoldKeyboardView alloc] initWithStyle:FoldKeyboardStyleFull];
        __weak FoldInputPanel* weakSelf = self;
        _keyboard.actionHandler = ^(NSString* action) {
            FoldInputPanel* strongSelf = weakSelf;
            if ([action isEqualToString:@"fullscreen"] && strongSelf.fullScreenHandler) {
                strongSelf.fullScreenHandler();
            }
        };
        [self addSubview:_keyboard];

        _trackpad = [[FoldTrackpadSurface alloc] init];
        _trackpad.backgroundColor = FoldColorTrackpad();
        FoldRoundCorners(_trackpad.layer, 14);
        _trackpad.layer.borderWidth = 1;
        _trackpad.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.08].CGColor;
        [self addSubview:_trackpad];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat pad = 8;
    // Run the trackpad to the bottom edge; the home indicator can share that strip
    UIEdgeInsets insets = self.safeAreaInsets;
    insets.bottom = 0;
    CGRect area = UIEdgeInsetsInsetRect(self.bounds, insets);
    // The panel is laid out while hidden at zero size too; insetting a rect that
    // small produces a null (infinite) rect, which crashes Core Animation.
    if (area.size.width < 120 || area.size.height < 160) {
        return;
    }
    area = CGRectInset(area, pad, pad);

    CGRect keys, pad2;
    if (area.size.width > area.size.height * 2.2) {
        // Short and wide (laptop posture held sideways): keyboard left, trackpad right
        CGFloat kw = floor(area.size.width * 0.7);
        keys = CGRectMake(area.origin.x, area.origin.y, kw, area.size.height);
        pad2 = CGRectMake(area.origin.x + kw + pad, area.origin.y, area.size.width - kw - pad, area.size.height);
    } else {
        // Keyboard on top (next to the fold), trackpad below it like a laptop
        CGFloat kh = MIN(floor(area.size.height * 0.64), 320);
        keys = CGRectMake(area.origin.x, area.origin.y, area.size.width, kh);
        // Trackpad takes the full width of everything below the keyboard
        CGFloat top = CGRectGetMaxY(keys) + pad;
        pad2 = CGRectMake(area.origin.x, top, area.size.width, CGRectGetMaxY(area) - top);
    }
    _keyboard.frame = keys;
    _trackpad.frame = pad2;
}

- (void)willMoveToWindow:(UIWindow*)newWindow {
    [super willMoveToWindow:newWindow];
    if (newWindow == nil) {
        [FoldKeyboardView releaseAllModifiers];
    }
}

@end

#pragma mark - Trackpad-only mode

// Trackpad-only mode: no video. The whole screen, edge to edge, is a light
// trackpad for the PC. Its bottom-right corner is a right-click button that
// blends into the trackpad, the keyboard button sits in the bottom-left
// corner, and the status chip at the top opens settings (so does a swipe
// from the left edge).
@interface FoldTrackpadOnlyView : UIView
@property (nonatomic, copy) void (^keyboardHandler)(void);
@property (nonatomic, copy) void (^menuHandler)(void);
- (instancetype)initWithAppName:(NSString*)appName;
// Connecting or reconnecting: the step in progress
- (void)setStatus:(NSString*)status;
// Connected and ready
- (void)showConnected;
@end

@implementation FoldTrackpadOnlyView {
    FoldTrackpadSurface* _surface;
    CAShapeLayer* _corner;          // right-click corner
    CAShapeLayer* _cornerEdge;      // its soft edge
    UIImageView* _cornerGlyph;
    UIBezierPath* _cornerPath;      // in _surface's coordinates
    UIView* _scrollStrip;           // thin scroll bar on the right edge
    UIButton* _keyboardButton;
    UIButton* _statusChip;
    UIView* _statusDot;
    UILabel* _statusLabel;
    UIImageView* _statusGlyph;
    UILabel* _hint;
    BOOL _hintDismissed;
    NSString* _appName;
    CGRect _keyboardFrame;
    BOOL _keyboardUp;
}

- (instancetype)initWithAppName:(NSString*)appName {
    self = [super initWithFrame:CGRectMake(0, 0, 320, 480)];
    if (self) {
        _appName = appName.length > 0 ? appName : @"PC";
        self.backgroundColor = FoldColorTrackpad();
        self.multipleTouchEnabled = YES;

        _surface = [[FoldTrackpadSurface alloc] init];
        _surface.clickHaptics = YES;
        _surface.backgroundColor = FoldColorTrackpad();
        [self addSubview:_surface];

        // The right-click corner is drawn into the trackpad itself: moves can
        // start on it like anywhere else, and a tap on it right clicks
        _corner = [CAShapeLayer layer];
        _corner.fillColor = FoldColorTrackpadCorner().CGColor;
        [_surface.layer addSublayer:_corner];
        _cornerEdge = [CAShapeLayer layer];
        _cornerEdge.fillColor = nil;
        _cornerEdge.strokeColor = [UIColor colorWithWhite:1 alpha:0.1].CGColor;
        _cornerEdge.lineWidth = 1;
        [_surface.layer addSublayer:_cornerEdge];
        _cornerGlyph = [[UIImageView alloc] initWithImage:FoldSymbolFallback(@[@"contextualmenu.and.cursorarrow", @"cursorarrow.click", @"ellipsis"], 15, UIImageSymbolWeightMedium)];
        _cornerGlyph.tintColor = FoldColorTertiaryText();
        _cornerGlyph.userInteractionEnabled = NO;
        [_surface addSubview:_cornerGlyph];

        __weak FoldTrackpadOnlyView* weakSelf = self;
        _surface.buttonForTap = ^int(CGPoint point) {
            FoldTrackpadOnlyView* strongSelf = weakSelf;
            if (strongSelf != nil && [strongSelf->_cornerPath containsPoint:point]) {
                [strongSelf flashCorner];
                return BUTTON_RIGHT;
            }
            return BUTTON_LEFT;
        };
        _surface.keyboardHandler = ^{
            [weakSelf keyboardTapped];
        };
        _surface.touchHandler = ^{
            [weakSelf dismissHint];
        };

        // Scroll strip: a bar along the right edge. One finger on it
        // scrolls like two fingers anywhere else.
        _scrollStrip = [[UIView alloc] init];
        _scrollStrip.backgroundColor = FoldColorTrackpadCorner();
        _scrollStrip.layer.cornerCurve = kCACornerCurveContinuous;
        _scrollStrip.layer.borderWidth = 1;
        _scrollStrip.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.1].CGColor;
        _scrollStrip.userInteractionEnabled = NO;
        _scrollStrip.accessibilityLabel = @"Scroll strip";
        [_surface addSubview:_scrollStrip];
        _surface.scrollStripHandler = ^(BOOL active) {
            FoldTrackpadOnlyView* strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            UIView* strip = strongSelf->_scrollStrip;
            [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
                strip.backgroundColor = active ? FoldColorTrackpadCornerPressed() : FoldColorTrackpadCorner();
                strip.layer.borderColor = [UIColor colorWithWhite:1 alpha:(active ? 0.2 : 0.1)].CGColor;
            } completion:nil];
        };

        _hint = [[UILabel alloc] init];
        _hint.numberOfLines = 0;
        _hint.textAlignment = NSTextAlignmentCenter;
        _hint.textColor = FoldColorTertiaryText();
        _hint.font = FoldFont(13, UIFontWeightMedium);
        _hint.text = @"Move with one finger, tap to click\nScroll with two fingers, or one finger on the right bar\nTap the corner or with two fingers to right-click\nDouble-tap with two fingers for the keyboard";
        _hint.userInteractionEnabled = NO;
        [_surface addSubview:_hint];

        // Keyboard: a round button in the bottom-left corner
        _keyboardButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _keyboardButton.bounds = CGRectMake(0, 0, 52, 52);
        FoldAddGlass(_keyboardButton, 26);
        _keyboardButton.tintColor = FoldColorText();
        [_keyboardButton setImage:FoldSymbol(@"keyboard", 19, UIImageSymbolWeightMedium) forState:UIControlStateNormal];
        _keyboardButton.accessibilityLabel = @"Show keyboard";
        FoldApplyShadow(_keyboardButton.layer, 12, 0.35);
        [_keyboardButton addTarget:self action:@selector(keyboardTapped) forControlEvents:UIControlEventTouchUpInside];
        [_keyboardButton addTarget:self action:@selector(controlPressed:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
        [_keyboardButton addTarget:self action:@selector(controlReleased:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
        [self addSubview:_keyboardButton];

        // Status chip: connection state, and the way to settings and Disconnect
        _statusChip = [UIButton buttonWithType:UIButtonTypeCustom];
        _statusChip.bounds = CGRectMake(0, 0, 160, 32);
        FoldAddGlass(_statusChip, 16);
        _statusChip.accessibilityLabel = @"Settings";
        FoldApplyShadow(_statusChip.layer, 10, 0.3);
        [_statusChip addTarget:self action:@selector(menuTapped) forControlEvents:UIControlEventTouchUpInside];
        [_statusChip addTarget:self action:@selector(controlPressed:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
        [_statusChip addTarget:self action:@selector(controlReleased:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
        _statusDot = [[UIView alloc] init];
        _statusDot.userInteractionEnabled = NO;
        _statusDot.layer.cornerRadius = 4;
        _statusDot.backgroundColor = FoldColorWarning();
        [_statusChip addSubview:_statusDot];
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.userInteractionEnabled = NO;
        _statusLabel.font = FoldFont(13, UIFontWeightSemibold);
        _statusLabel.textColor = FoldColorText();
        _statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _statusLabel.text = [NSString stringWithFormat:@"Connecting to %@…", _appName];
        [_statusChip addSubview:_statusLabel];
        _statusGlyph = [[UIImageView alloc] initWithImage:FoldSymbol(@"slider.horizontal.3", 12, UIImageSymbolWeightSemibold)];
        _statusGlyph.tintColor = FoldColorSecondaryText();
        _statusGlyph.contentMode = UIViewContentModeScaleAspectFit;
        _statusGlyph.userInteractionEnabled = NO;
        [_statusChip addSubview:_statusGlyph];
        [self addSubview:_statusChip];

        _keyboardFrame = CGRectZero;
        // Pinned to the keyboard's top edge, so every keyboard move lays us out
        UIView* tracker = [[UIView alloc] init];
        tracker.hidden = YES;
        tracker.userInteractionEnabled = NO;
        tracker.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:tracker];
        [NSLayoutConstraint activateConstraints:@[
            [tracker.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [tracker.widthAnchor constraintEqualToConstant:1],
            [tracker.heightAnchor constraintEqualToConstant:1],
            [tracker.bottomAnchor constraintEqualToAnchor:self.keyboardLayoutGuide.topAnchor],
        ]];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillChangeFrameNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillHideNotification object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// Shrink the trackpad and lift the controls above the iPhone keyboard
- (void)keyboardWillChange:(NSNotification*)note {
    NSDictionary* info = note.userInfo;
    CGRect frame = CGRectZero;
    if (![note.name isEqualToString:UIKeyboardWillHideNotification]) {
        // Screen coordinates: convert through the screen, since the window
        // doesn't have to start at the screen's corner
        CGRect end = [info[UIKeyboardFrameEndUserInfoKey] CGRectValue];
        UIScreen* screen = self.window.windowScene.screen;
        frame = screen != nil ? [self convertRect:end fromCoordinateSpace:screen.coordinateSpace] : [self convertRect:end fromView:nil];
        if (CGRectIsEmpty(frame) || CGRectGetMinY(frame) >= CGRectGetMaxY(self.bounds) - 1) {
            frame = CGRectZero;
        }
    }
    if (CGRectEqualToRect(frame, _keyboardFrame)) {
        return;
    }
    _keyboardFrame = frame;
    NSTimeInterval duration = [info[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve = (UIViewAnimationCurve)[info[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    [self setNeedsLayout];
    if (duration <= 0 || self.window == nil) {
        [self layoutIfNeeded];
        return;
    }
    [UIView animateWithDuration:duration
                          delay:0
                        options:((UIViewAnimationOptions)curve << 16) | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        [self layoutIfNeeded];
    } completion:nil];
}

- (void)setStatus:(NSString*)status {
    _statusDot.backgroundColor = FoldColorWarning();
    _statusLabel.text = status.length > 0 ? status : [NSString stringWithFormat:@"Connecting to %@…", _appName];
    [self setNeedsLayout];
}

- (void)showConnected {
    _statusDot.backgroundColor = FoldColorSuccess();
    _statusLabel.text = _appName;
    [self setNeedsLayout];
}

- (void)keyboardTapped {
    [self dismissHint];
    if (self.keyboardHandler) {
        self.keyboardHandler();
    }
}

- (void)menuTapped {
    if (self.menuHandler) {
        self.menuHandler();
    }
}

- (void)controlPressed:(UIButton*)sender {
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        sender.transform = CGAffineTransformMakeScale(0.94, 0.94);
        sender.alpha = 0.85;
    } completion:nil];
}

- (void)controlReleased:(UIButton*)sender {
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        sender.transform = CGAffineTransformIdentity;
        sender.alpha = 1;
    } completion:nil];
}

// A right click in the corner darkens it for a moment
- (void)flashCorner {
    CABasicAnimation* flash = [CABasicAnimation animationWithKeyPath:@"fillColor"];
    flash.fromValue = (__bridge id)FoldColorTrackpadCornerPressed().CGColor;
    flash.toValue = (__bridge id)FoldColorTrackpadCorner().CGColor;
    flash.duration = 0.35;
    flash.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_corner addAnimation:flash forKey:@"flash"];
}

// The instructions go away once the trackpad is in use
- (void)dismissHint {
    if (_hintDismissed) {
        return;
    }
    _hintDismissed = YES;
    UILabel* hint = _hint;
    [UIView animateWithDuration:0.5 delay:0.8 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        hint.alpha = 0;
    } completion:nil];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    if (bounds.size.width < 120 || bounds.size.height < 160) {
        return;
    }
    UIEdgeInsets safe = self.safeAreaInsets;
    // Stop above the keyboard while it is open. UIKit's keyboard layout
    // guide is the source of truth; the notification's frame is the fallback.
    CGFloat kbTop = CGRectGetMaxY(bounds);
    CGRect guide = self.keyboardLayoutGuide.layoutFrame;
    if (CGRectGetHeight(guide) > safe.bottom + 1) {
        kbTop = CGRectGetMinY(guide);
    }
    else if (!CGRectIsEmpty(_keyboardFrame)) {
        kbTop = CGRectGetMinY(_keyboardFrame);
    }
    BOOL keyboardUp = kbTop < CGRectGetMaxY(bounds) - 1;
    CGFloat height = keyboardUp ? MAX(kbTop - CGRectGetMinY(bounds), 120) : bounds.size.height;

    // Edge to edge: the trackpad also runs under the status strip, the camera
    // and the home indicator. Only the controls keep clear of them.
    _surface.frame = CGRectMake(CGRectGetMinX(bounds), CGRectGetMinY(bounds), bounds.size.width, height);
    CGSize s = _surface.bounds.size;
    CGFloat margin = 16;
    // Lowest point for controls: above the home indicator, or the keyboard
    CGFloat bottom = s.height - (keyboardUp ? 0 : safe.bottom);

    // Right-click corner: a right triangle in the bottom-right corner. The
    // screen's rounded corner trims its tip, which is what makes it look like
    // part of the trackpad rather than a button on top of it.
    CGFloat leg = floor(MIN(MAX(MIN(s.width, s.height) * 0.3, 104), 150));
    leg = MIN(leg, floor(s.height * 0.45));
    UIBezierPath* corner = [UIBezierPath bezierPath];
    [corner moveToPoint:CGPointMake(s.width, s.height - leg)];
    [corner addLineToPoint:CGPointMake(s.width, s.height)];
    [corner addLineToPoint:CGPointMake(s.width - leg, s.height)];
    [corner closePath];
    _cornerPath = corner;
    UIBezierPath* edge = [UIBezierPath bezierPath];
    [edge moveToPoint:CGPointMake(s.width, s.height - leg)];
    [edge addLineToPoint:CGPointMake(s.width - leg, s.height)];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _corner.frame = _surface.bounds;
    _corner.path = corner.CGPath;
    _cornerEdge.frame = _surface.bounds;
    _cornerEdge.path = edge.CGPath;
    [CATransaction commit];
    [_cornerGlyph sizeToFit];
    _cornerGlyph.center = CGPointMake(s.width - leg * 0.36, MIN(s.height - leg * 0.36, bottom - 12));

    // Scroll strip: a visible bar along the right edge, under the status
    // strip. The zone runs from just inside the right safe edge to the screen
    // edge; the bar takes the outer half of it. The whole bar is the touch
    // area, from the top down to just above the right-click corner.
    CGFloat zoneW = MAX(safe.right, 0) + 8;
    CGFloat stripW = MAX(floor(zoneW / 2), 24);
    CGFloat stripInset = 4;
    CGFloat stripRight = s.width - stripInset;
    CGFloat stripLeft = stripRight - stripW;
    CGFloat stripTop = MAX(safe.top, 0) + 16;
    // Where the corner's slanted edge crosses the bar's right side
    CGFloat stripBottom = MIN(s.height - leg + (s.width - stripRight), bottom) - 12;
    if (stripBottom - stripTop >= 80) {
        CGRect stripFrame = CGRectMake(stripLeft, stripTop, stripW, stripBottom - stripTop);
        _surface.scrollStripFrame = stripFrame;
        _scrollStrip.hidden = NO;
        _scrollStrip.transform = CGAffineTransformIdentity;
        _scrollStrip.frame = stripFrame;
        _scrollStrip.layer.cornerRadius = MIN(stripW / 2, 16);
    } else {
        _surface.scrollStripFrame = CGRectZero;
        _scrollStrip.hidden = YES;
    }

    // Keyboard button: bottom-left corner
    CGFloat key = 52;
    _keyboardButton.bounds = CGRectMake(0, 0, key, key);
    _keyboardButton.center = CGPointMake(MAX(safe.left, 0) + margin + key / 2, bottom - margin - key / 2);
    _keyboardButton.layer.cornerRadius = key / 2;
    _keyboardButton.layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, key, key)].CGPath;
    if (keyboardUp != _keyboardUp) {
        _keyboardUp = keyboardUp;
        UIImage* image = FoldSymbol(keyboardUp ? @"keyboard.chevron.compact.down" : @"keyboard", 19, UIImageSymbolWeightMedium);
        if (image != nil) {
            [_keyboardButton setImage:image forState:UIControlStateNormal];
        }
        _keyboardButton.accessibilityLabel = keyboardUp ? @"Hide keyboard" : @"Show keyboard";
    }

    // Status chip: top-left, clear of the camera and any status bubble
    CGFloat chipH = 32;
    CGFloat dot = 8, glyph = 14, pad = 12;
    CGSize textSize = [_statusLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, chipH)];
    CGFloat maxChipW = MAX(s.width - MAX(safe.left, 0) - MAX(safe.right, 0) - margin * 2, 120);
    CGFloat chipW = MIN(pad + dot + 8 + ceil(textSize.width) + 10 + glyph + pad, maxChipW);
    CGRect chip = CGRectMake(MAX(safe.left, 0) + margin, MAX(safe.top, 0) + 12, chipW, chipH);
    chip = FoldFrameAvoidingOcclusions(chip, FoldOcclusionFrames(self), 6);
    // Keep the original transform out of the frame math while it is pressed
    _statusChip.bounds = CGRectMake(0, 0, chip.size.width, chip.size.height);
    _statusChip.center = CGPointMake(CGRectGetMidX(chip), CGRectGetMidY(chip));
    _statusChip.layer.cornerRadius = chipH / 2;
    _statusChip.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, chipW, chipH) cornerRadius:chipH / 2].CGPath;
    _statusDot.frame = CGRectMake(pad, (chipH - dot) / 2, dot, dot);
    CGFloat labelX = pad + dot + 8;
    _statusLabel.frame = CGRectMake(labelX, 0, MAX(chipW - labelX - 10 - glyph - pad, 20), chipH);
    _statusGlyph.frame = CGRectMake(chipW - pad - glyph, (chipH - glyph) / 2, glyph, glyph);

    // Instructions in the middle until the trackpad is first used
    CGFloat hintW = MIN(s.width - 48, 340);
    CGSize hintSize = [_hint sizeThatFits:CGSizeMake(hintW, CGFLOAT_MAX)];
    _hint.frame = CGRectMake(floor((s.width - hintW) / 2), floor((s.height - hintSize.height) / 2), hintW, ceil(hintSize.height));
    _hint.hidden = keyboardUp || s.height < hintSize.height + 220;
}

@end
#endif

typedef NS_ENUM(NSInteger, FoldLayout) {
    FoldLayoutFull,     // stream fills the screen
    FoldLayoutLaptop,   // fold is horizontal: stream on top, input panel below
    FoldLayoutBook,     // fold is vertical: stream on one side, input panel on the other
};

@implementation StreamFrameViewController {
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
    UITextView *_overlayView;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UIActivityIndicatorView *_spinner;
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;

    // On-screen keyboard: the stream slides up so the spot being typed into
    // stays visible above it, like a handheld PC (_foldKeyboardFrame is in
    // self.view's coordinates, empty when the keyboard is away)
    CGRect _foldKeyboardFrame;
    BOOL _foldKeyboardVisible;
    CGFloat _foldKeyboardShift;
    UIView* _foldKeyboardTracker;

    // Match display: restart the stream at the view's size when it changes
    CGSize _lastLayoutSize;
    NSTimer *_resizeTimer;
    BOOL _streamActive;
    BOOL _reconfiguring;
    NSMutableArray<CALayer*> *_staleVideoLayers;

    // Leaving the app keeps the stream; if the connection drops while we're
    // away it is picked up again on return (_backgroundPaused)
    BOOL _inBackground;
    CFTimeInterval _foregroundedAt;
    BOOL _backgroundPaused;
    BOOL _stopInFlight;
    BOOL _startWhenStopped;

    // Clipboard sent to the PC: the pasteboard changeCount last read, so the
    // same contents aren't read (and iOS doesn't ask to paste) again
    NSInteger _clipboardChangeCount;
    BOOL _clipboardSendInFlight;
    UILabel *_toastLabel;

    // Foldable postures
    FoldLayout _foldLayout;
    CGRect _foldDivision;          // fold band in self.view coordinates (when folded)
    BOOL _foldFullScreenOverride;  // user asked for full screen in the current posture
    NSInteger _hingeStatus;        // UIHingeStatus raw value, 0 when unknown / no hinge
#if !TARGET_OS_TV
    FoldInputPanel *_foldPanel;
    FoldTrackpadOnlyView *_trackpadOnlyView;  // trackpad-only mode (no video)
#endif
    
#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;
#endif
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
}

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


- (void)viewDidLoad
{
    [super viewDidLoad];
    
    [self.navigationController setNavigationBarHidden:YES animated:YES];
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    
    _settings = [[[DataManager alloc] init] getSettings];
    // Each connection starts on touchpad for Desktop, touchscreen for Virtual
    FoldSetSessionTouchscreen(self.streamConfig.foldVirtual);
    _settings.absoluteTouchMode = self.streamConfig.foldVirtual;
    
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
    [_stageLabel setText:[NSString stringWithFormat:@"Starting %@...", self.streamConfig.appName]];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
#if TARGET_OS_TV
    [_stageLabel sizeToFit];
    _stageLabel.textColor = [UIColor whiteColor];
#else
    // Fold build: a light chip, readable over the light connecting screen
    // and over video alike
    _stageLabel.textColor = FoldColorText();
    _stageLabel.font = FoldFont(15, UIFontWeightSemibold);
    _stageLabel.backgroundColor = [FoldColorCard() colorWithAlphaComponent:0.9];
    _stageLabel.layer.cornerRadius = 18;
    _stageLabel.layer.borderWidth = 0.5;
    _stageLabel.layer.borderColor = FoldColorSeparator().CGColor;
    _stageLabel.clipsToBounds = YES;
    [self foldSizeStageLabel];
    self.view.backgroundColor = self.streamConfig.foldTrackpadOnly ? FoldColorTrackpad() : FoldColorBackground();
#endif
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
#if TARGET_OS_TV
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleWhiteLarge];
#else
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleLarge];
    _spinner.color = FoldColorSecondaryText();
#endif
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
    
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    _streamView = [[StreamView alloc] initWithFrame:self.view.bounds];
    _streamView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _staleVideoLayers = [[NSMutableArray alloc] init];
    _lastLayoutSize = self.view.bounds.size;
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped)];
    _exitSwipeRecognizer.edges = UIRectEdgeLeft;
    _exitSwipeRecognizer.delaysTouchesBegan = NO;
    _exitSwipeRecognizer.delaysTouchesEnded = NO;
    
    [self.view addGestureRecognizer:_exitSwipeRecognizer];
#endif
    
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
#if TARGET_OS_TV
    [_tipLabel setText:@"Tip: Tap the Play/Pause button on the Apple TV Remote to disconnect from your PC"];
#else
    [_tipLabel setText:@"Tip: Swipe from the left edge for settings and Disconnect"];
#endif
    
#if TARGET_OS_TV
    _tipLabel.textColor = [UIColor whiteColor];
#else
    _tipLabel.textColor = FoldColorSecondaryText();
    _tipLabel.font = FoldFont(13, UIFontWeightMedium);
#endif
    [_tipLabel sizeToFit];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
    
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(foldSettingsClosed:)
                                                 name:kFoldSettingsClosedNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(foldDisconnectRequested:)
                                                 name:kFoldDisconnectNotification
                                               object:nil];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(foldOpenSettingsRequested:)
                                                 name:kFoldOpenSettingsNotification
                                               object:nil];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(foldApplyTouchMode)
                                                 name:kFoldTouchModeChangedNotification
                                               object:nil];

#if !TARGET_OS_TV
    _foldKeyboardFrame = CGRectZero;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(foldKeyboardWillChangeFrame:)
                                                 name:UIKeyboardWillChangeFrameNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(foldKeyboardWillHide:)
                                                 name:UIKeyboardWillHideNotification
                                               object:nil];
    // An invisible view pinned to the keyboard's top edge, so every move of
    // the keyboard runs a layout pass (and with it applyFoldLayout)
    _foldKeyboardTracker = [[UIView alloc] init];
    _foldKeyboardTracker.hidden = YES;
    _foldKeyboardTracker.userInteractionEnabled = NO;
    _foldKeyboardTracker.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_foldKeyboardTracker];
    [NSLayoutConstraint activateConstraints:@[
        [_foldKeyboardTracker.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_foldKeyboardTracker.widthAnchor constraintEqualToConstant:1],
        [_foldKeyboardTracker.heightAnchor constraintEqualToConstant:1],
        [_foldKeyboardTracker.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
    ]];
    __weak typeof(self) weakFocusSelf = self;
    _streamView.foldFocusChanged = ^{
        typeof(self) strongSelf = weakFocusSelf;
        if (strongSelf != nil && strongSelf->_foldKeyboardVisible) {
            // Tapped another text box while typing: slide to it
            [strongSelf foldAnimateKeyboardShiftWithDuration:0.25 curve:UIViewAnimationCurveEaseInOut];
        }
    };
#endif

    _clipboardChangeCount = -1;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(foldSendClipboardRequested:)
                                                 name:kFoldSendClipboardNotification
                                               object:nil];

#if 0
    // FIXME: This doesn't work reliably on iPad for some reason. Showing and hiding the keyboard
    // several times in a row will not correctly restore the state of the UIScrollView.
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillShow:)
                                                 name: UIKeyboardWillShowNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillHide:)
                                                 name: UIKeyboardWillHideNotification
                                               object: nil];
#endif
    
    // Fold build: touchscreen mode sends real touches to the PC (two-finger
    // scroll and pinch included), so the local pan/zoom view is not used
    if (NO) {
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
        _scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
#if !TARGET_OS_TV
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:2];
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];
    
#if !TARGET_OS_TV
    if (self.streamConfig.foldTrackpadOnly) {
        // Trackpad-only mode: the video isn't decoded; the whole screen is a
        // trackpad. The stream view stays underneath for the keyboard input.
        _trackpadOnlyView = [[FoldTrackpadOnlyView alloc] initWithAppName:self.streamConfig.appName];
        _trackpadOnlyView.frame = self.view.bounds;
        __weak typeof(self) weakPadSelf = self;
        _trackpadOnlyView.keyboardHandler = ^{
            [[weakPadSelf streamViewForTrackpad] toggleKeyboard];
        };
        _trackpadOnlyView.menuHandler = ^{
            [weakPadSelf foldOpenSettings];
        };
        [self.view addSubview:_trackpadOnlyView];
        _stageLabel.hidden = YES;
        _tipLabel.hidden = YES;
        [_spinner stopAnimating];
        _spinner.hidden = YES;
    }
#endif
    
    [self setupFoldSupport];
}

- (StreamView*)streamViewForTrackpad {
    return _streamView;
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
        _reconfiguring = NO;
        _streamActive = NO; WATCH_SET_STREAMING(NO);
        [_resizeTimer invalidate];
        _resizeTimer = nil;
        [_streamView foldSetOnScreenControls:OnScreenControlsLevelOff];
        [_controllerSupport cleanup];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if !TARGET_OS_TV
- (void)foldKeyboardWillChangeFrame:(NSNotification *)notification {
    NSDictionary* info = notification.userInfo;
    CGRect end = [info[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    // The end frame is in the screen's coordinates. Convert through the
    // screen's coordinate space, not the window's: on a large or inner
    // screen the app's window doesn't have to start at the screen's corner.
    UIScreen* screen = self.view.window.windowScene.screen;
    CGRect frame = screen != nil ? [self.view convertRect:end fromCoordinateSpace:screen.coordinateSpace]
                                 : [self.view convertRect:end fromView:nil];
    CGRect onScreen = screen != nil ? screen.bounds : self.view.window.bounds;
    BOOL visible = !CGRectIsEmpty(end) && CGRectGetHeight(CGRectIntersection(end, onScreen)) > 1;
    if (!visible) {
        frame = CGRectZero;
    }
    Log(LOG_I, @"Keyboard frame %@ -> %@ in view %@ (guide %@)", NSStringFromCGRect(end), NSStringFromCGRect(frame),
        NSStringFromCGRect(self.view.bounds), NSStringFromCGRect(self.view.keyboardLayoutGuide.layoutFrame));
    if (visible == _foldKeyboardVisible && CGRectEqualToRect(frame, _foldKeyboardFrame)) {
        return;
    }
    _foldKeyboardVisible = visible;
    _foldKeyboardFrame = frame;
    [self foldAnimateKeyboardShiftWithDuration:[info[UIKeyboardAnimationDurationUserInfoKey] doubleValue]
                                         curve:(UIViewAnimationCurve)[info[UIKeyboardAnimationCurveUserInfoKey] integerValue]];
}

- (void)foldKeyboardWillHide:(NSNotification *)notification {
    if (!_foldKeyboardVisible) {
        return;
    }
    _foldKeyboardVisible = NO;
    _foldKeyboardFrame = CGRectZero;
    NSDictionary* info = notification.userInfo;
    [self foldAnimateKeyboardShiftWithDuration:[info[UIKeyboardAnimationDurationUserInfoKey] doubleValue]
                                         curve:(UIViewAnimationCurve)[info[UIKeyboardAnimationCurveUserInfoKey] integerValue]];
}

// Top edge of the docked on-screen keyboard in self.view, or the bottom of
// the view when there's none. UIKit's keyboard layout guide is the source of
// truth (it handles windowing, the key bar and rotation); the notification's
// frame is only used while the guide hasn't caught up yet.
- (CGFloat)foldKeyboardTop {
    CGRect bounds = self.view.bounds;
    if (!_foldKeyboardVisible) {
        return CGRectGetMaxY(bounds);
    }
    CGFloat top = CGRectGetMaxY(bounds);
    CGRect guide = self.view.keyboardLayoutGuide.layoutFrame;
    // Without a keyboard the guide still covers the home indicator strip
    if (CGRectGetHeight(guide) > self.view.safeAreaInsets.bottom + 1) {
        top = CGRectGetMinY(guide);
    }
    else if (!CGRectIsEmpty(_foldKeyboardFrame) && CGRectGetMaxY(_foldKeyboardFrame) >= CGRectGetMaxY(bounds) - 2 &&
             CGRectGetWidth(_foldKeyboardFrame) >= CGRectGetWidth(bounds) * 0.5) {
        // Docked to the bottom edge and wide (not the small floating iPad keyboard)
        top = CGRectGetMinY(_foldKeyboardFrame);
    }
    return MAX(MIN(top, CGRectGetMaxY(bounds)), CGRectGetMinY(bounds));
}

- (void)foldAnimateKeyboardShiftWithDuration:(NSTimeInterval)duration curve:(UIViewAnimationCurve)curve {
    [self.view setNeedsLayout];
    if (duration <= 0) {
        [self.view layoutIfNeeded];
        return;
    }
    [UIView animateWithDuration:duration
                          delay:0
                        options:((UIViewAnimationOptions)curve << 16) | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        [self.view layoutIfNeeded];
    } completion:nil];
}

// How far to slide the stream up so the spot being typed into sits just
// above the keyboard. Without a known spot (trackpad mode), the bottom of
// the PC screen is brought into view, where chat and search boxes usually are.
- (CGFloat)foldKeyboardShiftForStreamFrame:(CGRect)frame {
    CGFloat kbTop = [self foldKeyboardTop];
    if (kbTop >= CGRectGetMaxY(frame) - 1 || self.streamConfig.width <= 0 || self.streamConfig.height <= 0) {
        return 0;
    }
    // The video is aspect-fit in the frame: only its own bottom edge matters
    CGFloat aspect = (CGFloat)self.streamConfig.width / (CGFloat)self.streamConfig.height;
    CGFloat videoHeight = frame.size.width > frame.size.height * aspect ? frame.size.height : frame.size.width / aspect;
    CGFloat videoTop = CGRectGetMidY(frame) - videoHeight / 2;
    CGFloat videoBottom = videoTop + videoHeight;
    CGFloat visibleBottom = kbTop - 8;
    CGFloat maxShift = videoBottom - visibleBottom;
    if (maxShift <= 0) {
        return 0;
    }
    CGFloat shift = maxShift;
    if (_streamView.foldHasFocusPoint) {
        CGFloat focusY = frame.origin.y + _streamView.foldFocusPoint.y * frame.size.height;
        // Leave a little room under the line being typed (suggestions, the next line)
        CGFloat room = MIN(72, MAX(visibleBottom - frame.origin.y, 0) * 0.25);
        shift = focusY - (visibleBottom - room);
    }
    shift = MIN(MAX(shift, 0), maxShift);
    if (fabs(shift - _foldKeyboardShift) > 0.5) {
        Log(LOG_I, @"Keyboard top %.0f: stream slides up %.0f (focus %@)", kbTop, shift,
            _streamView.foldHasFocusPoint ? NSStringFromCGPoint(_streamView.foldFocusPoint) : @"none");
    }
    _foldKeyboardShift = shift;
    return shift;
}
#endif

#if 0
- (void)keyboardWillShow:(NSNotification *)notification {
    _keyboardSize = [[[notification userInfo] objectForKey:UIKeyboardFrameBeginUserInfoKey] CGRectValue].size;

    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height -= self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}

-(void)keyboardWillHide:(NSNotification *)notification {
    // NOTE: UIKeyboardFrameEndUserInfoKey returns a different keyboard size
    // than UIKeyboardFrameBeginUserInfoKey, so it's unsuitable for use here
    // to undo the changes made by keyboardWillShow.
    
    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height += self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}
#endif

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateOverlayText:overlayText];
    });
}

- (void)updateOverlayText:(NSString*)text {
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
}

- (void) returnToMainFrame {
#if !TARGET_OS_TV
    // Close the settings pane if it was opened over the stream
    SWRevealViewController* reveal = self.revealViewController;
    if (reveal != nil && reveal.frontViewPosition != FrontViewPositionLeft) {
        [reveal setFrontViewPosition:FrontViewPositionLeft animated:NO];
    }
#endif
    _backgroundPaused = NO;
    _startWhenStopped = NO;
    
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    [self.navigationController popToRootViewControllerAnimated:YES];
}

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
    
    // Fold build: the stream is kept (paused in the background) instead of
    // being ended after a minute of inactivity
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    if (_inBackground) {
        _inBackground = NO;
        _foregroundedAt = CACurrentMediaTime();
        if (!_backgroundPaused && (_streamActive || _reconfiguring)) {
            // Still connected: the decoder was torn down by iOS, so ask the host for a
            // full frame and the renderer rebuilds its layer from it
            Log(LOG_I, @"Back in the foreground, stream still connected");
            [self ensureFreshVideo];
            [self scheduleResolutionMatch];
            // Something may have been copied in another app
            [self sendClipboardToHost:NO];
        }
    }
    
    if (_backgroundPaused) {
        Log(LOG_I, @"Back in the foreground, reconnecting to the running session");
        _backgroundPaused = NO;
        [UIApplication sharedApplication].idleTimerDisabled = YES;
        [self showStageText:@"Reconnecting..."];
        if (self.streamConfig.foldVirtual) {
            // The screen may have changed (folded, rotated) while we were away
            CGSize target = FoldStreamSizeForView([self streamContainer], [self maxStreamDimension]);
            self.streamConfig.width = (int)target.width;
            self.streamConfig.height = (int)target.height;
        }
        if (_stopInFlight) {
            _startWhenStopped = YES;
        }
        else {
            [self startReplacementStream];
        }
    }
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    // Fold build: keep the connection open (audio keeps the app running in the
    // background). Video isn't drawn while we're away; if the host drops us
    // anyway, we reconnect when we come back.
    Log(LOG_I, @"Entering background, keeping the stream connected");
    _inBackground = YES;
}

- (void)ensureFreshVideo {
    LiRequestIdrFrame();
    // A second request shortly after covers a renderer that was still failing
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self->_streamActive) {
            LiRequestIdrFrame();
        }
    });
}

// Stops the current connection; runs `then` (or a pending restart) once it is down
- (void)stopStreamThen:(void (^)(void))then {
    _stopInFlight = YES;
    [_streamMan stopStreamWithCompletion:^{
        self->_stopInFlight = NO;
        if (then != nil) {
            then();
        }
        if (self->_startWhenStopped) {
            self->_startWhenStopped = NO;
            [self startReplacementStream];
        }
    }];
}

// Starts a new connection to the session that is still running on the host,
// keeping the last frame on screen until the new stream draws
- (void)startReplacementStream {
    if (self.parentViewController == nil) {
        return;
    }
    _reconfiguring = YES;
    for (CALayer* layer in _streamView.layer.sublayers) {
        if ([layer isKindOfClass:[AVSampleBufferDisplayLayer class]] && ![_staleVideoLayers containsObject:layer]) {
            [_staleVideoLayers addObject:layer];
        }
    }
    [_streamView streamGeometryChanged:self.streamConfig];
    
    // StreamManager resumes the running app since the host reports it as busy
    _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                            renderView:_streamView
                                   connectionCallbacks:self];
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_streamMan];
}

// The stage text sits in a chip: size it to the text plus some padding
- (void)foldSizeStageLabel {
    [_stageLabel sizeToFit];
#if !TARGET_OS_TV
    CGRect bounds = _stageLabel.bounds;
    CGFloat maxWidth = MAX(self.view.bounds.size.width - 32, 120);
    _stageLabel.bounds = CGRectMake(0, 0, MIN(ceil(bounds.size.width) + 32, maxWidth), MAX(ceil(bounds.size.height) + 16, 36));
    _stageLabel.adjustsFontSizeToFitWidth = YES;
    _stageLabel.minimumScaleFactor = 0.75;
#endif
}

- (void)showStageText:(NSString*)text {
#if !TARGET_OS_TV
    if (_trackpadOnlyView != nil) {
        [_trackpadOnlyView setStatus:text];
        return;
    }
#endif
    [_stageLabel setText:text];
    [self foldSizeStageLabel];
    _stageLabel.center = CGPointMake(CGRectGetMidX([self streamContainer].frame), CGRectGetMidY([self streamContainer].frame));
    _stageLabel.hidden = NO;
    [self.view bringSubviewToFront:_stageLabel];
}

// Fold build: the left-edge swipe opens settings over the running stream
- (void)edgeSwiped {
#if !TARGET_OS_TV
    if (_exitSwipeRecognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }
    [self foldOpenSettings];
#else
    [self returnToMainFrame];
#endif
}

// The on-screen gamepad's gear button
- (void)foldOpenSettingsRequested:(NSNotification*)note {
#if !TARGET_OS_TV
    [self foldOpenSettings];
#endif
}

#if !TARGET_OS_TV
- (void)foldOpenSettings {
    SWRevealViewController* reveal = self.revealViewController;
    if (reveal == nil) {
        [self returnToMainFrame];
        return;
    }
    if (reveal.frontViewPosition == FrontViewPositionLeft) {
        Log(LOG_I, @"User swiped to open settings");
        [self.view endEditing:YES];
        CGFloat width = self.view.window ? self.view.window.bounds.size.width : self.view.bounds.size.width;
        reveal.rearViewRevealWidth = MIN(510.0f, MAX(260.0f, width - 64.0f));
        [reveal setFrontViewPosition:FrontViewPositionRight animated:YES];
        [self foldAddSettingsShield];
    }
}
#endif

// While settings are open, the visible strip of the stream closes them on tap
// (and doesn't send touches to the PC)
- (void)foldAddSettingsShield {
    [self foldRemoveSettingsShield];
    UIView* shield = [[UIView alloc] initWithFrame:self.view.bounds];
    shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    shield.backgroundColor = [UIColor colorWithWhite:0 alpha:0.25];
    shield.tag = 0xF01D;
    [shield addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(foldCloseSettings)]];
    [self.view addSubview:shield];
}

- (void)foldRemoveSettingsShield {
    [[self.view viewWithTag:0xF01D] removeFromSuperview];
}

- (void)foldCloseSettings {
    SWRevealViewController* reveal = self.revealViewController;
    if (reveal != nil && reveal.frontViewPosition != FrontViewPositionLeft) {
        [reveal setFrontViewPosition:FrontViewPositionLeft animated:YES];
    }
    [self foldRemoveSettingsShield];
}

- (void)foldDisconnectRequested:(NSNotification*)note {
    Log(LOG_I, @"User asked to disconnect from settings");
    [self returnToMainFrame];
}

- (void)foldApplyTouchMode {
    BOOL touchscreen = FoldSessionTouchscreen();
    if (self.parentViewController != nil && touchscreen != _settings.absoluteTouchMode) {
        _settings.absoluteTouchMode = touchscreen;
        [_streamView foldSetTouchscreen:touchscreen];
    }
}

// Apply settings changed while the stream was running
- (void)foldSettingsClosed:(NSNotification*)note {
    if (self.parentViewController == nil) {
        return;
    }
    TemporarySettings* fresh = [[[DataManager alloc] init] getSettings];
    
    [self foldRemoveSettingsShield];
    [self foldApplyTouchMode];
    [_streamView foldSetOnScreenControls:(OnScreenControlsLevel)[fresh.onscreenControls integerValue]];
    
    int width = self.streamConfig.width, height = self.streamConfig.height;
    int dpi = FoldVirtualDpi();
    if (!self.streamConfig.foldVirtual) {
        CGSize size = FoldDesktopStreamSize();
        if (size.width > [self maxStreamDimension]) {
            size = kFoldRenderScaleSizes[1];
        }
        width = (int)size.width;
        height = (int)size.height;
    }
    int fps = [fresh.framerate intValue];
    if (fps > [UIScreen mainScreen].maximumFramesPerSecond) {
        fps = (int)[UIScreen mainScreen].maximumFramesPerSecond;
    }
    int bitrate = self.streamConfig.foldTrackpadOnly ? kFoldTrackpadOnlyBitrate : [fresh.bitrate intValue];
    
    if (width == self.streamConfig.width && height == self.streamConfig.height && dpi == self.streamConfig.foldDpi &&
        fps == self.streamConfig.frameRate && bitrate == self.streamConfig.bitRate) {
        return;
    }
    
    Log(LOG_I, @"Settings changed, restarting stream at %dx%d %d FPS %d kbps (%d%%)", width, height, fps, bitrate, dpi);
    self.streamConfig.width = width;
    self.streamConfig.height = height;
    self.streamConfig.foldDpi = dpi;
    self.streamConfig.frameRate = fps;
    self.streamConfig.bitRate = bitrate;
    
    if (_backgroundPaused) {
        return;
    }
    _streamActive = NO; WATCH_SET_STREAMING(NO);
    _reconfiguring = YES;
    [_resizeTimer invalidate];
    _resizeTimer = nil;
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    [self showStageText:@"Applying settings..."];
    if (_stopInFlight) {
        _startWhenStopped = YES;
    }
    else {
        [self stopStreamThen:^{
            [self startReplacementStream];
        }];
    }
}

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_streamActive = YES; WATCH_SET_STREAMING(YES);
        self->_reconfiguring = NO;
        
        // A new connection starts out OKAY and only reports changes, so a
        // "slow connection" warning left over from the stream we just replaced
        // (resize, settings change, reconnect) would never be cleared.
        if (self->_statsUpdateTimer == nil) {
            [self updateOverlayText:nil];
        }
        
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
#if !TARGET_OS_TV
        [self->_trackpadOnlyView showConnected];
#endif
        
        [self->_streamView showOnScreenControls];
        
        [self->_controllerSupport connectionEstablished];
        
        if (self->_settings.statsOverlay && self->_statsUpdateTimer == nil) {
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                                       target:self
                                                                     selector:@selector(updateStatsOverlay)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
        
        // The view may have changed size again while we were reconnecting
        [self scheduleResolutionMatch];
        
        [self sendClipboardToHost:NO];
    });
}

#pragma mark - Clipboard to PC

- (void)foldSendClipboardRequested:(NSNotification*)note {
#if !TARGET_OS_TV
    [self foldCloseSettings];
#endif
    [self sendClipboardToHost:YES];
}

// Puts the iPhone's clipboard text on the PC's clipboard (Apollo's
// /actions/clipboard). Automatic sends only happen when the clipboard changed
// since the last one, so iOS asks to paste at most once per copy.
- (void)sendClipboardToHost:(BOOL)userAsked {
#if !TARGET_OS_TV
    if (!_streamActive) {
        if (userAsked) {
            [self showToast:@"Not connected to the PC yet"];
        }
        return;
    }
    UIPasteboard* pasteboard = [UIPasteboard generalPasteboard];
    NSInteger changeCount = pasteboard.changeCount;
    if (!userAsked) {
        if (!FoldClipboardAuto() || changeCount == _clipboardChangeCount) {
            return;
        }
        // hasStrings doesn't trigger the paste prompt
        if (!pasteboard.hasStrings) {
            _clipboardChangeCount = changeCount;
            return;
        }
    }
    if (_clipboardSendInFlight) {
        return;
    }
    // Reading may show iOS's "Allow Paste" prompt; nil if the user declined
    NSString* text = pasteboard.string;
    _clipboardChangeCount = changeCount;
    if (text.length == 0) {
        if (userAsked) {
            [self showToast:@"No text on the clipboard"];
        }
        return;
    }
    
    _clipboardSendInFlight = YES;
    StreamConfiguration* config = self.streamConfig;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        HttpManager* hMan = [[HttpManager alloc] initWithAddress:config.host httpsPort:config.httpsPort serverCert:config.serverCert];
        NSInteger status = [hMan sendClipboardText:text];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_clipboardSendInFlight = NO;
            if (status == 200) {
                [self showToast:@"Clipboard sent to PC"];
            }
            else if (status == 401) {
                [self showToast:@"PC refused the clipboard: in Apollo's Clients page, allow \"Set clipboard\" for this iPhone"];
            }
            else if (status == 403) {
                [self showToast:@"PC refused the clipboard: this iPhone isn't streaming from it"];
            }
            else if (status == 404) {
                [self showToast:@"This host doesn't support receiving the clipboard (needs Apollo)"];
            }
            else {
                [self showToast:status > 0 ? [NSString stringWithFormat:@"Couldn't send clipboard (error %ld)", (long)status]
                                           : @"Couldn't send clipboard to PC"];
                // Let the next automatic attempt try the same contents again
                self->_clipboardChangeCount = -1;
            }
        });
    });
#endif
}

- (void)showToast:(NSString*)text {
    if (_toastLabel == nil) {
        _toastLabel = [[UILabel alloc] init];
        _toastLabel.userInteractionEnabled = NO;
#if TARGET_OS_TV
        _toastLabel.textColor = [UIColor whiteColor];
        _toastLabel.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.85];
#else
        _toastLabel.textColor = FoldColorText();
        _toastLabel.backgroundColor = [FoldColorCard() colorWithAlphaComponent:0.9];
        _toastLabel.layer.borderWidth = 0.5;
        _toastLabel.layer.borderColor = FoldColorSeparator().CGColor;
#endif
        _toastLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        _toastLabel.textAlignment = NSTextAlignmentCenter;
        _toastLabel.numberOfLines = 0;
        _toastLabel.layer.cornerRadius = 16;
        _toastLabel.clipsToBounds = YES;
    }
    [_toastLabel.layer removeAllAnimations];
    _toastLabel.text = text;
    // Only the part of the stream that's on screen (it slides up under the keyboard)
    CGRect area = CGRectIntersection(_streamView.frame, self.view.bounds);
    if (CGRectIsEmpty(area)) {
        area = self.view.bounds;
    }
    CGFloat maxWidth = MIN(area.size.width - 40, 420);
    CGSize size = [_toastLabel sizeThatFits:CGSizeMake(maxWidth - 28, CGFLOAT_MAX)];
    CGFloat width = MIN(size.width + 28, maxWidth);
    CGFloat height = size.height + 16;
    _toastLabel.frame = CGRectMake(CGRectGetMidX(area) - width / 2, area.origin.y + MAX(self.view.safeAreaInsets.top, 12) + 12, width, height);
    [self.view addSubview:_toastLabel];
    [self.view bringSubviewToFront:_toastLabel];
    _toastLabel.alpha = 1;
    UILabel* label = _toastLabel;
    [UIView animateWithDuration:0.4 delay:(text.length > 40 ? 4.0 : 1.6) options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        label.alpha = 0;
    } completion:^(BOOL finished) {
        if (finished) {
            [label removeFromSuperview];
        }
    }];
}

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);
    
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        if (errorCode != ML_ERROR_GRACEFUL_TERMINATION &&
            (self->_inBackground || CACurrentMediaTime() - self->_foregroundedAt < 8)) {
            // Dropped because iOS suspended us: reconnect quietly instead of an error
            Log(LOG_I, @"Connection dropped around backgrounding, will reconnect");
            self->_streamActive = NO; WATCH_SET_STREAMING(NO);
            self->_reconfiguring = YES;
            [self->_statsUpdateTimer invalidate];
            self->_statsUpdateTimer = nil;
            if (self->_inBackground) {
                self->_backgroundPaused = YES;
                [self stopStreamThen:nil];
            }
            else {
                [self showStageText:@"Reconnecting..."];
                [self stopStreamThen:^{
                    [self startReplacementStream];
                }];
            }
            return;
        }
        
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* title;
        NSString* message;
        
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            title = @"Connection Error";
            message = @"Your device's network connection is blocking Moonlight. Streaming may not work while connected to this network.";
        }
        else {
            switch (errorCode) {
                case ML_ERROR_GRACEFUL_TERMINATION:
                    [self returnToMainFrame];
                    return;
                    
                case ML_ERROR_NO_VIDEO_TRAFFIC:
                    title = @"Connection Error";
                    message = @"No video received from host.";
                    if (portFlags != 0) {
                        char failingPorts[256];
                        LiStringifyPortFlags(portFlags, "\n", failingPorts, sizeof(failingPorts));
                        message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
                    }
                    break;
                    
                case ML_ERROR_NO_VIDEO_FRAME:
                    title = @"Connection Error";
                    message = @"Your network connection isn't performing well. Reduce your video bitrate setting or try a faster connection.";
                    break;
                    
                case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
                case ML_ERROR_PROTECTED_CONTENT:
                    title = @"Connection Error";
                    message = @"Something went wrong on your host PC when starting the stream.\n\nMake sure you don't have any DRM-protected content open on your host PC. You can also try restarting your host PC.\n\nIf the issue persists, try reinstalling your GPU drivers and GeForce Experience.";
                    break;
                    
                case ML_ERROR_FRAME_CONVERSION:
                    title = @"Connection Error";
                    message = @"The host PC reported a fatal video encoding error.\n\nTry disabling HDR mode, changing the streaming resolution, or changing your host PC's display resolution.";
                    break;
                    
                default:
                {
                    NSString* errorString;
                    if (abs(errorCode) > 1000) {
                        // We'll assume large errors are hex values
                        errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                    }
                    else {
                        // Smaller values will just be printed as decimal (probably errno.h values)
                        errorString = [NSString stringWithFormat:@"%d", errorCode];
                    }
                    
                    title = @"Connection Terminated";
                    message = [NSString stringWithFormat: @"The connection was terminated\n\nError code: %@", errorString];
                    break;
                }
            }
        }
        
        UIAlertController* conTermAlert = [UIAlertController alertControllerWithTitle:title
                                                                              message:message
                                                                       preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:conTermAlert];
        [conTermAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:conTermAlert animated:YES completion:nil];
    });

    [_streamMan stopStream];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString* lowerCase = [NSString stringWithFormat:@"%s in progress...", stageName];
        NSString* titleCase = [[[lowerCase substringToIndex:1] uppercaseString] stringByAppendingString:[lowerCase substringFromIndex:1]];
        [self->_stageLabel setText:titleCase];
        [self foldSizeStageLabel];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
#if !TARGET_OS_TV
        [self->_trackpadOnlyView setStatus:titleCase];
#endif
    });
}

- (void) stageComplete:(const char*)stageName {
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);
    
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);

    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        NSString* message = [NSString stringWithFormat:@"%s failed with error %d", stageName, errorCode];
        if (portTestFlags != 0) {
            char failingPorts[256];
            LiStringifyPortFlags(portTestFlags, "\n", failingPorts, sizeof(failingPorts));
            message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
        }
        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
            message = [message stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
        }
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Failed"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
    
    [_streamMan stopStream];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Connection Error"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [Utils addHelpOptionToDialog:alert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self returnToMainFrame];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        // The stats overlay may have started while this was queued
        if (self->_statsUpdateTimer != nil) {
            return;
        }
        
        // Drop a late warning from a connection that is being torn down or
        // replaced: the next connection would never send OKAY to clear it.
        if (status == CONN_STATUS_POOR && (!self->_streamActive || self->_reconfiguring)) {
            return;
        }
        
        switch (status) {
            case CONN_STATUS_OKAY:
                [self updateOverlayText:nil];
                break;
                
            case CONN_STATUS_POOR:
                if (self->_streamConfig.bitRate > 5000) {
                    [self updateOverlayText:@"Slow connection to PC\nReduce your bitrate"];
                }
                else {
                    [self updateOverlayText:@"Poor connection to PC"];
                }
                break;
        }
    });
}

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    if (@available(tvOS 11.2, *)) {
        UIWindow* window = [[[UIApplication sharedApplication] delegate] window];
        AVDisplayManager* displayManager = [window avDisplayManager];
        
        // This logic comes from Kodi and MrMC
        if (streamActive) {
            int dynamicRange;
            
            if (LiGetCurrentHostDisplayHdrMode()) {
                dynamicRange = 2; // HDR10
            }
            else {
                dynamicRange = 0; // SDR
            }
            
            AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:[_settings.framerate floatValue]
                                                                              videoDynamicRange:dynamicRange];
            displayManager.preferredDisplayCriteria = displayCriteria;
        }
        else {
            // Switch back to the default display mode
            displayManager.preferredDisplayCriteria = nil;
        }
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

- (void) videoContentShown {
    // The new stream is on screen, so drop the frozen frame from the previous one
    for (CALayer* layer in _staleVideoLayers) {
        [layer removeFromSuperlayer];
    }
    [_staleVideoLayers removeAllObjects];
    
    [_spinner stopAnimating];
#if !TARGET_OS_TV
    if (_trackpadOnlyView != nil) {
        return;
    }
#endif
    [self.view setBackgroundColor:[UIColor blackColor]];
}

#pragma mark - Match display (dynamic resolution)

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    
    [self applyFoldLayout];
    
    UIView* container = [self streamContainer];
    if (!CGSizeEqualToSize(container.bounds.size, _lastLayoutSize)) {
        _lastLayoutSize = container.bounds.size;
        [self viewSizeChanged];
    }
}

- (UIView*)streamContainer {
    return _scrollView != nil ? _scrollView : _streamView;
}

#pragma mark - Foldable postures

- (void)setupFoldSupport {
#if !TARGET_OS_TV
    _foldPanel = [[FoldInputPanel alloc] initWithFrame:CGRectMake(0, 0, 320, 320)];
    _foldPanel.streamView = _streamView;
    _foldPanel.hidden = YES;
    __weak typeof(self) weakSelf = self;
    _foldPanel.fullScreenHandler = ^{
        typeof(self) strongSelf = weakSelf;
        if (strongSelf) {
            strongSelf->_foldFullScreenOverride = YES;
            [strongSelf.view setNeedsLayout];
        }
    };
    [self.view addSubview:_foldPanel];
    
#if __has_include(<UIKit/UIHinge.h>)
    if (@available(iOS 27.1, *)) {
        UIHingeInteraction* hinge = [[UIHingeInteraction alloc] initWithUpdateHandler:^(UIHingeInteraction* interaction, UIHingeInteractionUpdate* update) {
            typeof(self) strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            NSInteger status = update.hinge != nil ? (NSInteger)update.hinge.status : 0;
            if (status != strongSelf->_hingeStatus) {
                Log(LOG_I, @"Hinge status %ld -> %ld (angle %.2f rad)", (long)strongSelf->_hingeStatus, (long)status, update.hinge.angle);
                strongSelf->_hingeStatus = status;
                // A new posture clears the "full screen" override
                strongSelf->_foldFullScreenOverride = NO;
                [strongSelf.view setNeedsLayout];
            }
        }];
        [self.view addInteraction:hinge];
    }
#endif
#endif
}

// Works out the layout from the fold region UIKit reports for this view.
- (FoldLayout)currentFoldLayout {
#if !TARGET_OS_TV && __has_include(<UIKit/UIHinge.h>)
    if (@available(iOS 27.1, *)) {
        if (_foldFullScreenOverride || _hingeStatus != UIHingeStatusPartiallyOpen) {
            return FoldLayoutFull;
        }
        NSArray<UIViewReservedRegion*>* regions = [self.view reservedRegionsOfKind:[UIViewReservedRegionKind divisionRegionKind]];
        for (UIViewReservedRegion* region in regions) {
            if (!region.isActive) {
                continue;
            }
            CGRect fold = region.frame;
            // Ignore a fold that doesn't split the view into two usable halves
            if (CGRectGetWidth(fold) >= CGRectGetHeight(fold)) {
                if (CGRectGetMinY(fold) < 120 || CGRectGetMaxY(fold) > self.view.bounds.size.height - 120) {
                    continue;
                }
                _foldDivision = fold;
                return FoldLayoutLaptop;
            } else {
                if (CGRectGetMinX(fold) < 120 || CGRectGetMaxX(fold) > self.view.bounds.size.width - 120) {
                    continue;
                }
                _foldDivision = fold;
                return FoldLayoutBook;
            }
        }
    }
#endif
    return FoldLayoutFull;
}

- (void)applyFoldLayout {
#if !TARGET_OS_TV
    if (_trackpadOnlyView != nil) {
        // No video to place: the trackpad fills the screen in every posture
        [self streamContainer].frame = self.view.bounds;
        _foldPanel.hidden = YES;
        _trackpadOnlyView.frame = self.view.bounds;
        return;
    }
#endif
    FoldLayout layout = [self currentFoldLayout];
    CGRect bounds = self.view.bounds;
    CGRect streamFrame = bounds;
    CGRect panelFrame = CGRectZero;
    
    switch (layout) {
        case FoldLayoutLaptop:
            streamFrame = CGRectMake(0, 0, bounds.size.width, CGRectGetMinY(_foldDivision));
            panelFrame = CGRectMake(0, CGRectGetMaxY(_foldDivision), bounds.size.width, bounds.size.height - CGRectGetMaxY(_foldDivision));
            break;
        case FoldLayoutBook:
            streamFrame = CGRectMake(0, 0, CGRectGetMinX(_foldDivision), bounds.size.height);
            panelFrame = CGRectMake(CGRectGetMaxX(_foldDivision), 0, bounds.size.width - CGRectGetMaxX(_foldDivision), bounds.size.height);
            break;
        case FoldLayoutFull:
            break;
    }
    if (layout != _foldLayout) {
        Log(LOG_I, @"Fold layout %ld -> %ld", (long)_foldLayout, (long)layout);
        _foldLayout = layout;
    }
    
#if !TARGET_OS_TV
    streamFrame = CGRectOffset(streamFrame, 0, -[self foldKeyboardShiftForStreamFrame:streamFrame]);
#endif
    UIView* container = [self streamContainer];
    if (!CGRectEqualToRect(container.frame, streamFrame)) {
        container.frame = streamFrame;
        if (_scrollView != nil) {
            _streamView.frame = _scrollView.bounds;
        }
    }
#if !TARGET_OS_TV
    _foldPanel.hidden = (layout == FoldLayoutFull);
    if (!_foldPanel.hidden) {
        _foldPanel.frame = panelFrame;
        [self.view bringSubviewToFront:_foldPanel];
    }
#endif
}

- (void)viewSizeChanged {
    Log(LOG_I, @"Stream view resized to %.0fx%.0f points", self.view.bounds.size.width, self.view.bounds.size.height);
    
    // Keep showing the current video, aspect-fit into the new bounds, until
    // the stream has been restarted at the new size.
    [_streamView streamGeometryChanged:self.streamConfig];
    [self fitVideoLayers];
    
    CGRect area = [self streamContainer].frame;
    _stageLabel.center = CGPointMake(CGRectGetMidX(area), CGRectGetMidY(area));
    _spinner.center = CGPointMake(CGRectGetMidX(area), CGRectGetMidY(area) - _stageLabel.frame.size.height - _spinner.frame.size.height);
    _tipLabel.center = CGPointMake(CGRectGetMidX(area), area.origin.y + area.size.height * 0.9);
    
    [self scheduleResolutionMatch];
}

- (void)fitVideoLayers {
    float aspect = (float)self.streamConfig.width / (float)self.streamConfig.height;
    CGRect bounds = _streamView.bounds;
    CGSize videoSize;
    if (bounds.size.width > bounds.size.height * aspect) {
        videoSize = CGSizeMake(bounds.size.height * aspect, bounds.size.height);
    } else {
        videoSize = CGSizeMake(bounds.size.width, bounds.size.width / aspect);
    }
    
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer* layer in _streamView.layer.sublayers) {
        if ([layer isKindOfClass:[AVSampleBufferDisplayLayer class]]) {
            layer.position = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
            layer.bounds = CGRectMake(0, 0, videoSize.width, videoSize.height);
        }
    }
    [CATransaction commit];
}

- (int)maxStreamDimension {
    return (self.streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_H265) ? 8192 : 4096;
}

- (void)scheduleResolutionMatch {
#if !TARGET_OS_TV
    if (!self.streamConfig.foldVirtual || !_streamActive || _reconfiguring) {
        return;
    }
    
    CGSize target = FoldStreamSizeForView([self streamContainer], [self maxStreamDimension]);
    [_resizeTimer invalidate];
    _resizeTimer = nil;
    
    if ((int)target.width == self.streamConfig.width && (int)target.height == self.streamConfig.height) {
        return;
    }
    
    // Wait briefly for the size to settle (rotation or a fold in progress) before reconnecting
    _resizeTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                    target:self
                                                  selector:@selector(resizeTimerFired:)
                                                  userInfo:nil
                                                   repeats:NO];
#endif
}

- (void)resizeTimerFired:(NSTimer*)timer {
    _resizeTimer = nil;
    if (!_streamActive || _reconfiguring) {
        return;
    }
    
    CGSize target = FoldStreamSizeForView([self streamContainer], [self maxStreamDimension]);
    int width = (int)target.width;
    int height = (int)target.height;
    if (width == self.streamConfig.width && height == self.streamConfig.height) {
        return;
    }
    
    Log(LOG_I, @"Match display: restarting stream at %dx%d (was %dx%d)", width, height, self.streamConfig.width, self.streamConfig.height);
    
    _streamActive = NO; WATCH_SET_STREAMING(NO);
    _reconfiguring = YES;
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    // No message: the last frame stays up until the resized stream draws
    
    if (_stopInFlight) {
        self.streamConfig.width = width;
        self.streamConfig.height = height;
        _startWhenStopped = YES;
        return;
    }
    [self stopStreamThen:^{
        if (!self->_reconfiguring || self->_backgroundPaused) {
            // The user left the stream while we were stopping
            return;
        }
        self.streamConfig.width = width;
        self.streamConfig.height = height;
        [self startReplacementStream];
    }];
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 14.0, *)) {
        [self setNeedsUpdateOfPrefersPointerLocked];
    }
#endif
}

- (void) streamExitRequested {
    Log(LOG_I, @"Gamepad combo requested stream exit");
    
    [self returnToMainFrame];
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return [GCMouse mice].count > 0;
}
#endif

@end
