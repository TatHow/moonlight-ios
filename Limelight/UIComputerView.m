//
//  UIComputerView.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/22/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "UIComputerView.h"
#if !TARGET_OS_TV
#import "ViewControllers/FoldTheme.h"
#endif

@implementation UIComputerView {
    TemporaryHost* _host;
    UIImageView* _hostIcon;
    UILabel* _hostLabel;
    UIImageView* _hostOverlay;
    UIActivityIndicatorView* _hostSpinner;
    id<HostCallback> _callback;
    CGSize _labelSize;
#if !TARGET_OS_TV
    // Fold build: hosts are light cards (icon, name, status line)
    UIView* _iconBubble;
    UIView* _statusDot;
    UILabel* _statusLabel;
    CAShapeLayer* _dashedBorder;
#endif
}
static const float REFRESH_CYCLE = 2.0f;

#if TARGET_OS_TV
static const int ITEM_PADDING = 50;
static const int LABEL_DY = 40;
#else
static const int ITEM_PADDING = 0;
static const int LABEL_DY = 20;
#endif

#if !TARGET_OS_TV
+ (CGSize) foldCardSize {
    return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad ? CGSizeMake(160, 184) : CGSizeMake(128, 150);
}

- (id) foldInitCard {
    CGSize size = [UIComputerView foldCardSize];
    self.frame = CGRectMake(0, 0, size.width, size.height);
    FoldRoundCorners(self.layer, 20);
    FoldAddGlass(self, 20);
    FoldApplyShadow(self.layer, 14, 0.3);
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:20].CGPath;
    
    CGFloat bubble = 56;
    _iconBubble = [[UIView alloc] initWithFrame:CGRectMake((size.width - bubble) / 2, 20, bubble, bubble)];
    _iconBubble.backgroundColor = FoldColorAccentSoft();
    _iconBubble.layer.cornerRadius = bubble / 2;
    _iconBubble.userInteractionEnabled = NO;
    [self addSubview:_iconBubble];
    
    _hostIcon = [[UIImageView alloc] initWithFrame:CGRectInset(_iconBubble.bounds, 12, 12)];
    _hostIcon.image = FoldSymbol(@"desktopcomputer", 24, UIImageSymbolWeightMedium);
    _hostIcon.tintColor = FoldColorAccent();
    _hostIcon.contentMode = UIViewContentModeCenter;
    _hostIcon.userInteractionEnabled = NO;
    [_iconBubble addSubview:_hostIcon];
    
    _hostLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, CGRectGetMaxY(_iconBubble.frame) + 14, size.width - 20, 20)];
    _hostLabel.textColor = FoldColorText();
    _hostLabel.font = FoldFont(15, UIFontWeightSemibold);
    _hostLabel.textAlignment = NSTextAlignmentCenter;
    _hostLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _hostLabel.userInteractionEnabled = NO;
    [self addSubview:_hostLabel];
    
    _statusLabel = [[UILabel alloc] init];
    _statusLabel.textColor = FoldColorSecondaryText();
    _statusLabel.font = FoldFont(12, UIFontWeightMedium);
    _statusLabel.userInteractionEnabled = NO;
    [self addSubview:_statusLabel];
    
    _statusDot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 7, 7)];
    _statusDot.layer.cornerRadius = 3.5;
    _statusDot.userInteractionEnabled = NO;
    [self addSubview:_statusDot];
    
    _hostSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _hostSpinner.color = FoldColorTertiaryText();
    _hostSpinner.transform = CGAffineTransformMakeScale(0.7, 0.7);
    _hostSpinner.userInteractionEnabled = NO;
    _hostSpinner.hidesWhenStopped = YES;
    [self addSubview:_hostSpinner];
    
    // Kept for the shared code paths; the card shows state in its status line
    _hostOverlay = [[UIImageView alloc] init];
    
    [self addTarget:self action:@selector(hostButtonSelected:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [self addTarget:self action:@selector(hostButtonDeselected:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    self.pointerInteractionEnabled = YES;
    return self;
}

// Status line under the name: a colored dot and a word or two
- (void) foldSetStatus:(NSString*)text color:(UIColor*)color spinning:(BOOL)spinning {
    _statusLabel.text = text;
    [_statusLabel sizeToFit];
    CGSize size = self.bounds.size;
    CGFloat lead = spinning ? 16 : (color != nil ? 12 : 0);
    CGFloat width = MIN(ceil(_statusLabel.bounds.size.width), size.width - 20 - lead);
    CGFloat x = floor((size.width - width - lead) / 2);
    CGFloat y = CGRectGetMaxY(_hostLabel.frame) + 4;
    _statusLabel.frame = CGRectMake(x + lead, y, width, 16);
    _statusDot.hidden = spinning || color == nil;
    _statusDot.backgroundColor = color;
    _statusDot.center = CGPointMake(x + 3.5, y + 8);
    _hostSpinner.center = CGPointMake(x + 6, y + 8);
    if (spinning) {
        [_hostSpinner startAnimating];
    }
    else {
        [_hostSpinner stopAnimating];
    }
}
#endif

- (id) init {
    self = [super init];
        
#if !TARGET_OS_TV
    return [self foldInitCard];
#else
    self.frame = CGRectMake(0, 0, 400, 400);
    
    _hostIcon = [[UIImageView alloc] initWithFrame:self.frame];
    [_hostIcon setImage:[UIImage imageNamed:@"Computer"]];
    
    self.layer.shadowColor = [[UIColor blackColor] CGColor];
    self.layer.shadowOffset = CGSizeMake(5,8);
    self.layer.shadowOpacity = 0.3;

    [self addTarget:self action:@selector(hostButtonSelected:) forControlEvents:UIControlEventTouchDown];
    [self addTarget:self action:@selector(hostButtonDeselected:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    
    _hostLabel = [[UILabel alloc] init];
    _hostLabel.textColor = [UIColor whiteColor];
    
    _hostOverlay = [[UIImageView alloc] initWithFrame:CGRectMake(self.frame.size.width / 3, _hostIcon.frame.size.height / 4, _hostIcon.frame.size.width / 3, self.frame.size.height / 3)];
    _hostSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    [_hostSpinner setFrame:_hostOverlay.frame];
    _hostSpinner.userInteractionEnabled = NO;
    _hostSpinner.hidesWhenStopped = YES;

    [self addSubview:_hostLabel];
    [self addSubview:_hostIcon];
    
    _hostIcon.clipsToBounds = NO;
    _hostIcon.adjustsImageWhenAncestorFocused = YES;
    _hostIcon.masksFocusEffectToContents = YES;
    
    self.adjustsImageWhenHighlighted = NO;
    
    _hostOverlay.masksFocusEffectToContents = YES;
    _hostOverlay.adjustsImageWhenAncestorFocused = NO;
    
    [_hostIcon.overlayContentView addSubview:_hostOverlay];
    [_hostIcon.overlayContentView addSubview:_hostSpinner];
    
    return self;
#endif
}

- (void) hostButtonSelected:(id)sender {
#if !TARGET_OS_TV
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        self.transform = CGAffineTransformMakeScale(0.96, 0.96);
        self.alpha = 0.85;
    } completion:nil];
#else
    _hostIcon.layer.opacity = 0.5f;
    _hostSpinner.layer.opacity = 0.5f;
    _hostOverlay.layer.opacity = 0.5f;
#endif
}
- (void) hostButtonDeselected:(id)sender {
#if !TARGET_OS_TV
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        self.transform = CGAffineTransformIdentity;
        self.alpha = 1;
    } completion:nil];
#else
    _hostIcon.layer.opacity = 1.0f;
    _hostSpinner.layer.opacity = 1.0f;
    _hostOverlay.layer.opacity = 1.0f;
#endif
}

- (id) initForAddWithCallback:(id<HostCallback>)callback {
    self = [self init];
    _callback = callback;
    
    [self addTarget:self action:@selector(addClicked) forControlEvents:UIControlEventPrimaryActionTriggered];
    
#if !TARGET_OS_TV
    // An outlined card with a plus (no glass)
    for (UIView* sub in [self.subviews copy]) {
        if ([sub isKindOfClass:[UIVisualEffectView class]]) {
            [sub removeFromSuperview];
        }
    }
    self.backgroundColor = [UIColor clearColor];
    self.layer.shadowOpacity = 0;
    _dashedBorder = [CAShapeLayer layer];
    _dashedBorder.fillColor = nil;
    _dashedBorder.strokeColor = FoldColorTertiaryText().CGColor;
    _dashedBorder.lineWidth = 1.5;
    _dashedBorder.lineDashPattern = @[@6, @5];
    _dashedBorder.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, 0.75, 0.75) cornerRadius:20].CGPath;
    [self.layer addSublayer:_dashedBorder];
    _iconBubble.backgroundColor = FoldColorFill();
    _hostIcon.image = FoldSymbol(@"plus", 22, UIImageSymbolWeightSemibold);
    _hostIcon.tintColor = FoldColorSecondaryText();
    _hostLabel.text = @"Add PC";
    [self foldSetStatus:@"Enter address" color:nil spinning:NO];
#else
    [_hostLabel setText:@"Add Host Manually"];
    [_hostLabel sizeToFit];
    
    [_hostOverlay setImage:[UIImage imageNamed:@"AddOverlayIcon"]];
    
    [self updateBounds];
#endif
        
    return self;
}

- (id) initWithComputer:(TemporaryHost*)host andCallback:(id<HostCallback>)callback {
    self = [self init];
    _host = host;
    _callback = callback;
    
    // Use UIContextMenuInteraction on iOS 13.0+ and a standard UILongPressGestureRecognizer
    // for tvOS devices and iOS prior to 13.0.
#if !TARGET_OS_TV
    if (@available(iOS 13.0, *)) {
        UIContextMenuInteraction* rightClickInteraction = [[UIContextMenuInteraction alloc] initWithDelegate:self];
        [self addInteraction:rightClickInteraction];
    }
    else
#endif
    {
        UILongPressGestureRecognizer* longPressRecognizer = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(hostLongClicked:)];
        [self addGestureRecognizer:longPressRecognizer];
    }
    
    [self addTarget:self action:@selector(hostClicked) forControlEvents:UIControlEventPrimaryActionTriggered];
    
    [self updateContentsForHost:host];

    return self;
}

- (void)didMoveToSuperview {
    // Start our update loop when we are added to our cell
    if (self.superview != nil && _host != nil) {
        [self updateLoop];
    }
}

- (void) updateBounds {
    float x = FLT_MAX;
    float y = FLT_MAX;
    float width = 0;
    float height;
    
    float iconX = _hostIcon.frame.origin.x + _hostIcon.frame.size.width / 2;
    _hostLabel.center = CGPointMake(iconX, _hostIcon.frame.origin.y + _hostIcon.frame.size.height + LABEL_DY);
    
    x = MIN(x, _hostIcon.frame.origin.x);
    x = MIN(x, _hostLabel.frame.origin.x);
    
    y = MIN(y, _hostIcon.frame.origin.y);
    y = MIN(y, _hostLabel.frame.origin.y);

    width = MAX(width, _hostIcon.frame.size.width);
    width = MAX(width, _hostLabel.frame.size.width);
    
    height = _hostIcon.frame.size.height +
        _hostLabel.frame.size.height +
        LABEL_DY / 2;
    
    self.bounds = CGRectMake(x - ITEM_PADDING, y - ITEM_PADDING, width + 2 * ITEM_PADDING, height + 2 * ITEM_PADDING);
}

- (void) updateContentsForHost:(TemporaryHost*)host {
#if !TARGET_OS_TV
    _hostLabel.text = _host.name;
    if (host.state == StateOnline) {
        if (host.pairState == PairStateUnpaired) {
            [self foldSetStatus:@"Not paired" color:FoldColorWarning() spinning:NO];
        }
        else {
            [self foldSetStatus:@"Online" color:FoldColorSuccess() spinning:NO];
        }
        _hostIcon.tintColor = FoldColorAccent();
        _iconBubble.backgroundColor = FoldColorAccentSoft();
    }
    else if (host.state == StateOffline) {
        [self foldSetStatus:@"Offline" color:FoldColorTertiaryText() spinning:NO];
        _hostIcon.tintColor = FoldColorTertiaryText();
        _iconBubble.backgroundColor = FoldColorFill();
    }
    else {
        [self foldSetStatus:@"Checking" color:nil spinning:YES];
        _hostIcon.tintColor = FoldColorAccent();
        _iconBubble.backgroundColor = FoldColorAccentSoft();
    }
#else
    _hostLabel.text = _host.name;
    [_hostLabel sizeToFit];
    
    if (host.state == StateOnline) {
        [_hostSpinner stopAnimating];

        if (host.pairState == PairStateUnpaired) {
            [_hostOverlay setImage:[UIImage imageNamed:@"LockedOverlayIcon"]];
        }
        else {
            [_hostOverlay setImage:nil];
        }
    }
    else if (host.state == StateOffline) {
        [_hostSpinner stopAnimating];
        [_hostOverlay setImage:[UIImage imageNamed:@"ErrorOverlayIcon"]];
    }
    else {
        [_hostSpinner startAnimating];
    }
    
    [self updateBounds];
#endif
}

- (void) updateLoop {
    // Stop immediately if the view has been detached
    if (self.superview == nil) {
        return;
    }
    
    [self updateContentsForHost:_host];
    
    // Queue the next refresh cycle
    [self performSelector:@selector(updateLoop) withObject:self afterDelay:REFRESH_CYCLE];
}

- (void) hostLongClicked:(UILongPressGestureRecognizer*)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        [_callback hostLongClicked:_host view:self];
    }
}

#if !TARGET_OS_TV
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location {
    // We don't want to trigger the primary action at this point, so cancel
    // tracking touch on this view now. This will also have the (intended)
    // effect of removing the touch highlight on this view.
    [self cancelTrackingWithEvent:nil];
    
    [_callback hostLongClicked:_host view:self];
    return nil;
}
#endif

- (void) hostClicked {
    [_callback hostClicked:_host view:self];
}

- (void) addClicked {
    [_callback addHostClicked];
}

@end
