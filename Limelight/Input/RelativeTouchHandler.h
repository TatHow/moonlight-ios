//
//  RelativeTouchHandler.h
//  Moonlight
//
//  Created by Cameron Gutman on 11/1/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "StreamView.h"

NS_ASSUME_NONNULL_BEGIN

@interface RelativeTouchHandler : UIResponder

-(id)initWithView:(StreamView*)view;

#if !TARGET_OS_TV
// Fold build: a two-finger tap's right click is held back for a moment, so a
// two-finger double tap can open the keyboard without right clicking first.
- (BOOL)foldHasPendingRightClick;
- (void)foldCancelPendingRightClick;
#endif

@end

NS_ASSUME_NONNULL_END
