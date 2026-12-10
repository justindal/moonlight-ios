//
//  MoonlightNetworkTest.h
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, NetworkTestResult) {
    NetworkTestResultPassed,
    NetworkTestResultBlocked,
    NetworkTestResultInconclusive,
};

@interface MoonlightNetworkTest : NSObject

// Checks whether this network blocks the ports Moonlight streams over. Blocks while it runs.
+ (NetworkTestResult) testAllPortsWithBlockedPorts:(NSString* _Nullable * _Nullable)blockedPorts;

// Checks only the ports needed to reach a PC, as when adding one by address. Blocks while it runs.
+ (BOOL) isBlockingHostPorts;

@end

NS_ASSUME_NONNULL_END
