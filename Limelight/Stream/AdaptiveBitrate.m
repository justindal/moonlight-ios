//
//  AdaptiveBitrate.m
//  Moonlight
//

#import "AdaptiveBitrate.h"
#import "HostFeatures.h"

static const int kFloorKbps = 2000;
// Poor for this long before lowering, on hosts that change bitrate live
static const NSTimeInterval kLowerAfter = 4;
// Restarting interrupts the video for a moment, so stock hosts wait longer and do it less
static const NSTimeInterval kRestartAfter = 10;
static const int kMaxRestarts = 2;
// Between two changes, since some encoders rebuild on every change
static const NSTimeInterval kMinGap = 6;
// Calm for this long before stepping back up
static const NSTimeInterval kRaiseAfter = 30;

@implementation AdaptiveBitrate {
    __weak id<AdaptiveBitrateDelegate> _delegate;
    int _startKbps;
    int _restarts;
    BOOL _changing;
    CFTimeInterval _poorSince;
    CFTimeInterval _calmSince;
    CFTimeInterval _lastChange;
    NSTimer* _timer;
}

- (instancetype)initWithBitrate:(int)kbps delegate:(id<AdaptiveBitrateDelegate>)delegate {
    self = [super init];
    _bitrateKbps = _startKbps = kbps;
    _delegate = delegate;
    _calmSince = CACurrentMediaTime();
    __weak typeof(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer* timer) {
        [weakSelf tick];
    }];
    return self;
}

- (void)stop {
    [_timer invalidate];
    _timer = nil;
}

- (void)connectionPoor:(BOOL)poor fromNetwork:(BOOL)fromNetwork {
    CFTimeInterval now = CACurrentMediaTime();
    if (poor && fromNetwork) {
        if (_poorSince == 0) {
            _poorSince = now;
        }
        _calmSince = 0;
    }
    else {
        _poorSince = 0;
        if (!poor && _calmSince == 0) {
            _calmSince = now;
        }
    }
}

- (void)restartedAt:(int)kbps {
    _bitrateKbps = kbps;
    _poorSince = 0;
    _calmSince = CACurrentMediaTime();
    _lastChange = _calmSince;
}

- (void)tick {
    if (_hostFeatures == nil || _changing) {
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (now - _lastChange < kMinGap) {
        return;
    }
    BOOL live = _hostFeatures.canChangeBitrate;

    if (_poorSince != 0 && _bitrateKbps > kFloorKbps) {
        if (live && now - _poorSince >= kLowerAfter) {
            [self changeTo:MAX((int)(_bitrateKbps * 0.7), kFloorKbps)];
            // Give the lower bitrate a few seconds before judging it
            _poorSince = now;
        }
        else if (!live && _restarts < kMaxRestarts && now - _poorSince >= kRestartAfter) {
            _restarts++;
            _lastChange = now;
            _poorSince = 0;
            [_delegate adaptiveBitrateNeedsRestartAt:MAX((int)(_bitrateKbps * 0.6), kFloorKbps)];
        }
    }
    else if (live && _calmSince != 0 && now - _calmSince >= kRaiseAfter && _bitrateKbps < _startKbps) {
        [self changeTo:MIN((int)(_bitrateKbps * 1.15) + 1, _startKbps)];
        _calmSince = now;
    }
}

- (void)changeTo:(int)kbps {
    _changing = YES;
    _lastChange = CACurrentMediaTime();
    Log(LOG_I, @"Changing bitrate from %d to %d kbps", _bitrateKbps, kbps);
    __weak AdaptiveBitrate* weakSelf = self;
    [_hostFeatures setBitrate:kbps completion:^(int applied) {
        dispatch_async(dispatch_get_main_queue(), ^{
            AdaptiveBitrate* strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            strongSelf->_changing = NO;
            if (applied > 0 && applied != strongSelf->_bitrateKbps) {
                strongSelf->_bitrateKbps = applied;
                [strongSelf->_delegate adaptiveBitrateChanged:applied];
            }
        });
    }];
}

@end
