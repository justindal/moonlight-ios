//
//  MoonlightNetworkTest.m
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import "MoonlightNetworkTest.h"
#import "Connection.h"

#include <Limelight.h>

@implementation MoonlightNetworkTest

+ (NetworkTestResult) testAllPortsWithBlockedPorts:(NSString**)blockedPorts {
    unsigned int result = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_ALL);
    if (result == 0) {
        return NetworkTestResultPassed;
    }
    else if (result == ML_TEST_RESULT_INCONCLUSIVE) {
        return NetworkTestResultInconclusive;
    }
    
    if (blockedPorts != NULL) {
        char ports[512];
        LiStringifyPortFlags(result, "\n", ports, sizeof(ports));
        *blockedPorts = [NSString stringWithUTF8String:ports];
    }
    return NetworkTestResultBlocked;
}

+ (BOOL) isBlockingHostPorts {
    unsigned int result = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_TCP_47984 | ML_PORT_FLAG_TCP_47989);
    return result != ML_TEST_RESULT_INCONCLUSIVE && result != 0;
}

@end
