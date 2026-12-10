//
//  FoldTheme.h
//  Moonlight
//
//  Fold build: the app's light, minimal look in one place: colors, type and
//  a few small helpers for rounded cards, soft shadows and SF Symbols.
//  Header-only so it needs no project file changes.
//

#import <UIKit/UIKit.h>

static inline UIColor* FoldHex(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:alpha];
}

#pragma mark - Colors

// Surfaces
static inline UIColor* FoldColorBackground(void) { return FoldHex(0xF4F5F7, 1); }   // app background
static inline UIColor* FoldColorCard(void) { return [UIColor whiteColor]; }          // cards, panes
static inline UIColor* FoldColorFill(void) { return FoldHex(0xECEEF2, 1); }          // chips, tracks
static inline UIColor* FoldColorPressedFill(void) { return FoldHex(0xE2E5EA, 1); }
static inline UIColor* FoldColorSeparator(void) { return FoldHex(0xE3E6EB, 1); }

// Text
static inline UIColor* FoldColorText(void) { return FoldHex(0x111318, 1); }
static inline UIColor* FoldColorSecondaryText(void) { return FoldHex(0x6B7280, 1); }
static inline UIColor* FoldColorTertiaryText(void) { return FoldHex(0x9CA3AF, 1); }

// Accents
static inline UIColor* FoldColorAccent(void) { return FoldHex(0x2F6BFF, 1); }
static inline UIColor* FoldColorAccentSoft(void) { return FoldHex(0xE9F0FF, 1); }
static inline UIColor* FoldColorDanger(void) { return FoldHex(0xE5484D, 1); }
static inline UIColor* FoldColorDangerSoft(void) { return FoldHex(0xFDEDED, 1); }
static inline UIColor* FoldColorSuccess(void) { return FoldHex(0x22C55E, 1); }
static inline UIColor* FoldColorWarning(void) { return FoldHex(0xF5A524, 1); }

// Trackpad: a soft, light surface; the right-click corner is a shade deeper
static inline UIColor* FoldColorTrackpad(void) { return FoldHex(0xF1F2F5, 1); }
static inline UIColor* FoldColorTrackpadCorner(void) { return FoldHex(0xE3E6EB, 1); }
static inline UIColor* FoldColorTrackpadCornerPressed(void) { return FoldHex(0xD3D8E0, 1); }

// Keyboard bar and keys, matching the light iOS keyboard
static inline UIColor* FoldColorKeyboardBackground(void) { return FoldHex(0xD3D6DC, 1); }
static inline UIColor* FoldColorKey(void) { return [UIColor whiteColor]; }
static inline UIColor* FoldColorKeySpecial(void) { return FoldHex(0xADB3BD, 1); }

#pragma mark - Type

static inline UIFont* FoldFont(CGFloat size, UIFontWeight weight) {
    return [UIFont systemFontOfSize:size weight:weight];
}

// SF Pro Rounded, for titles
static inline UIFont* FoldRoundedFont(CGFloat size, UIFontWeight weight) {
    UIFont* font = [UIFont systemFontOfSize:size weight:weight];
    UIFontDescriptor* rounded = [font.fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
    return rounded != nil ? [UIFont fontWithDescriptor:rounded size:size] : font;
}

#pragma mark - Shapes

static inline void FoldRoundCorners(CALayer* layer, CGFloat radius) {
    layer.cornerRadius = radius;
    layer.cornerCurve = kCACornerCurveContinuous;
}

// A soft, wide shadow for cards and floating buttons on light backgrounds
static inline void FoldApplyShadow(CALayer* layer, CGFloat radius, float opacity) {
    layer.shadowColor = FoldHex(0x0F172A, 1).CGColor;
    layer.shadowOpacity = opacity;
    layer.shadowRadius = radius;
    layer.shadowOffset = CGSizeMake(0, MAX(1, radius / 3));
}

static inline UIImage* FoldSymbol(NSString* name, CGFloat pointSize, UIImageSymbolWeight weight) {
    UIImageSymbolConfiguration* config = [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:weight];
    return [UIImage systemImageNamed:name withConfiguration:config];
}

// The first symbol in the list that this iOS version has
static inline UIImage* FoldSymbolFallback(NSArray<NSString*>* names, CGFloat pointSize, UIImageSymbolWeight weight) {
    for (NSString* name in names) {
        UIImage* image = FoldSymbol(name, pointSize, weight);
        if (image != nil) {
            return image;
        }
    }
    return nil;
}

#pragma mark - Screen regions

// Frames (in the view's coordinates) of the hardware cutouts and status
// bubbles that cover part of this view, such as the iPhone Duo's outer
// camera. Controls are kept clear of them; surfaces can run under them.
static inline NSArray<NSValue*>* FoldOcclusionFrames(UIView* view) {
    NSMutableArray<NSValue*>* frames = [NSMutableArray array];
#if !TARGET_OS_TV && __has_include(<UIKit/UIHinge.h>)
    if (@available(iOS 27.1, *)) {
        for (UIViewReservedRegion* region in [view reservedRegionsOfKind:[UIViewReservedRegionKind occlusionRegionKind]]) {
            if (region.isActive && !CGRectIsEmpty(region.frame)) {
                [frames addObject:[NSValue valueWithCGRect:region.frame]];
            }
        }
    }
#endif
    return frames;
}

// Moves a control's frame straight down until it clears every occlusion
static inline CGRect FoldFrameAvoidingOcclusions(CGRect frame, NSArray<NSValue*>* occlusions, CGFloat gap) {
    BOOL moved = YES;
    for (int pass = 0; moved && pass < 4; pass++) {
        moved = NO;
        for (NSValue* value in occlusions) {
            CGRect region = [value CGRectValue];
            if (CGRectIntersectsRect(CGRectInset(frame, -gap, -gap), region)) {
                frame.origin.y = CGRectGetMaxY(region) + gap;
                moved = YES;
            }
        }
    }
    return frame;
}
