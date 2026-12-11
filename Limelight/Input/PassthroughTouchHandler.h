//
//  PassthroughTouchHandler.h
//  Moonlight
//

#import "StreamView.h"

NS_ASSUME_NONNULL_BEGIN

// Sends every finger to the host as a real touch, for games and apps that use multitouch.
// Falls back to direct touch on hosts that don't take touch events.
@interface PassthroughTouchHandler : UIResponder

-(id)initWithView:(StreamView*)view;

@end

NS_ASSUME_NONNULL_END
