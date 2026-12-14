//
//  MDNSManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/14/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "MDNSManager.h"
#import "TemporaryHost.h"

#include <arpa/inet.h>
#include <dns_sd.h>
#include <Network/Network.h>

#include <Limelight.h>

// One Bonjour service being resolved to its host name and addresses
@interface MDNSResolution : NSObject
@property (nonatomic, copy) NSString* name;
@property (nonatomic) DNSServiceRef resolveRef;
@property (nonatomic) DNSServiceRef addressRef;
@property (nonatomic) uint16_t port;
@property (nonatomic, copy) NSString* hostName;
@property (nonatomic, strong) NSMutableArray<NSData*>* addresses;
@property (nonatomic) BOOL finishPending;
@property (nonatomic, weak) MDNSManager* manager;
@end

@implementation MDNSResolution

- (void)cancel {
    if (_resolveRef != NULL) {
        DNSServiceRefDeallocate(_resolveRef);
        _resolveRef = NULL;
    }
    if (_addressRef != NULL) {
        DNSServiceRefDeallocate(_addressRef);
        _addressRef = NULL;
    }
}

@end

@implementation MDNSManager {
    nw_browser_t browser;
    // Services found, by name, so each is resolved once
    NSMutableSet<NSString*>* services;
    NSMutableDictionary<NSString*, MDNSResolution*>* resolutions;
    // When each service last resolved, and to which addresses, to notice a PC that moved
    NSMutableDictionary<NSString*, NSDate*>* resolvedAt;
    NSMutableDictionary<NSString*, NSSet<NSData*>*>* resolvedAddresses;
    BOOL scanActive;
    BOOL timerPending;
}

static const char* NV_SERVICE_TYPE = "_nvstream._tcp";

// How often a known PC is resolved again, in case its address changed
static const NSTimeInterval kReresolveInterval = 30;

- (id) initWithCallback:(id<MDNSCallback>)callback {
    self = [super init];
    
    self.callback = callback;
    
    scanActive = FALSE;
    services = [[NSMutableSet alloc] init];
    resolutions = [[NSMutableDictionary alloc] init];
    resolvedAt = [[NSMutableDictionary alloc] init];
    resolvedAddresses = [[NSMutableDictionary alloc] init];
    
    return self;
}

- (void) searchForHosts {
    if (scanActive) {
        return;
    }
    
    Log(LOG_I, @"Starting mDNS discovery");
    scanActive = TRUE;

    if (!timerPending) {
        timerPending = TRUE;

        // Just invoke the timer callback to save a little code
        [self restartSearch];
    }
}

- (void) stopSearching {
    if (!scanActive) {
        return;
    }
    
    Log(LOG_I, @"Stopping mDNS discovery");
    scanActive = FALSE;
    [self stopBrowser];
    for (MDNSResolution* resolution in resolutions.allValues) {
        [resolution cancel];
    }
    [resolutions removeAllObjects];
}

- (void) dealloc {
    [self stopBrowser];
    for (MDNSResolution* resolution in resolutions.allValues) {
        [resolution cancel];
    }
}

- (void) forgetHosts {
    [services removeAllObjects];
    [resolvedAt removeAllObjects];
    [resolvedAddresses removeAllObjects];
}

+ (NSString*)sockAddrToString:(NSData*)addrData {
    char addrStr[INET6_ADDRSTRLEN];
    struct sockaddr* addr = (struct sockaddr*)[addrData bytes];
    if (addr->sa_family == AF_INET) {
        inet_ntop(addr->sa_family, &((struct sockaddr_in*)addr)->sin_addr, addrStr, sizeof(addrStr));
        unsigned short port = ntohs(((struct sockaddr_in*)addr)->sin_port);
        return [NSString stringWithFormat: @"%s:%u", addrStr, port];
    }
    else {
        struct sockaddr_in6* sin6 = (struct sockaddr_in6*)addr;
        inet_ntop(addr->sa_family, &sin6->sin6_addr, addrStr, sizeof(addrStr));
        unsigned short port = ntohs(((struct sockaddr_in6*)addr)->sin6_port);
        if (sin6->sin6_scope_id != 0) {
            // Link-local addresses with scope IDs are special
            return [NSString stringWithFormat: @"[%s%%%u]:%u", addrStr, sin6->sin6_scope_id, port];
        }
        else {
            return [NSString stringWithFormat: @"[%s]:%u", addrStr, port];
        }
    }
}

+ (BOOL)isAddress:(uint8_t*)address inSubnet:(uint8_t*)subnet netmask:(int)bits {
    for (int i = 0; i < bits; i++) {
        // Prefixes count from the most significant bit
        uint8_t mask = 0x80 >> (i % 8);
        if ((address[i / 8] & mask) != (subnet[i / 8] & mask)) {
            return NO;
        }
    }
    return YES;
}

+ (BOOL)isLocalIpv6Address:(NSData*)addrData {
    struct sockaddr_in6* sin6 = (struct sockaddr_in6*)[addrData bytes];
    if (sin6->sin6_family != AF_INET6) {
        return NO;
    }
    
    uint8_t* addrBytes = sin6->sin6_addr.s6_addr;
    uint8_t prefix[2];
    
    // fe80::/10
    prefix[0] = 0xfe;
    prefix[1] = 0x80;
    if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:10]) {
        // Link-local
        return YES;
    }
    
    // fec0::/10
    prefix[0] = 0xfe;
    prefix[1] = 0xc0;
    if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:10]) {
        // Site local
        return YES;
    }
    
    // fc00::/7
    prefix[0] = 0xfc;
    prefix[1] = 0x00;
    if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:7]) {
        // ULA
        return YES;
    }
    
    return NO;
}

+ (NSString*)getBestIpv6Address:(NSArray<NSData*>*)addresses {
    for (NSData* addrData in addresses) {
        struct sockaddr_in6* sin6 = (struct sockaddr_in6*)[addrData bytes];
        if (sin6->sin6_family != AF_INET6) {
            continue;
        }
        
        if ([MDNSManager isLocalIpv6Address:addrData]) {
            // Skip non-global addresses
            continue;
        }
        
        uint8_t* addrBytes = sin6->sin6_addr.s6_addr;
        uint8_t prefix[2];
        
        // 2002::/16
        prefix[0] = 0x20;
        prefix[1] = 0x02;
        if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:16]) {
            Log(LOG_I, @"Ignoring 6to4 address: %@", [MDNSManager sockAddrToString:addrData]);
            continue;
        }
        
        // 2001::/32
        prefix[0] = 0x20;
        prefix[1] = 0x01;
        if ([MDNSManager isAddress:addrBytes inSubnet:prefix netmask:32]) {
            Log(LOG_I, @"Ignoring Teredo address: %@", [MDNSManager sockAddrToString:addrData]);
            continue;
        }
        
        return [MDNSManager sockAddrToString:addrData];
    }
    
    return nil;
}

- (void)resolvedHostName:(NSString*)hostName addresses:(NSArray<NSData*>*)addresses {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        
        for (NSData* addrData in addresses) {
            Log(LOG_I, @"Resolved address: %@ -> %@", hostName, [MDNSManager sockAddrToString: addrData]);
        }
        
        TemporaryHost* host = [[TemporaryHost alloc] init];
        
        // First, look for an IPv4 record for the local address
        for (NSData* addrData in addresses) {
            struct sockaddr_in* sin = (struct sockaddr_in*)[addrData bytes];
            if (sin->sin_family != AF_INET) {
                continue;
            }
            
            // Don't send a STUN request if we're connected to a VPN. We'll likely get the VPN
            // gateway's external address rather than the external address of the LAN.
            if (![Utils isActiveNetworkVPN]) {
                // Since we discovered this host over IPv4 mDNS, we know we're on the same network
                // as the PC and we can use our current WAN address as a likely candidate
                // for our PC's external address.
                struct in_addr wanAddr;
                int err = LiFindExternalAddressIP4("stun.moonlight-stream.org", 3478, &wanAddr.s_addr);
                if (err == 0) {
                    char addrStr[INET_ADDRSTRLEN];
                    inet_ntop(AF_INET, &wanAddr, addrStr, sizeof(addrStr));
                    host.externalAddress = [NSString stringWithFormat: @"%s", addrStr];
                    Log(LOG_I, @"External IPv4 address (STUN): %@ -> %@", hostName, host.externalAddress);
                }
                else {
                    Log(LOG_E, @"STUN failed to get WAN address: %d", err);
                }
            }
            
            host.localAddress = [MDNSManager sockAddrToString:addrData];
            Log(LOG_I, @"Local address chosen: %@ -> %@", hostName, host.localAddress);
            break;
        }
        
        if (host.localAddress == nil) {
            // If we didn't find an IPv4 record, look for a local IPv6 record
            for (NSData* addrData in addresses) {
                if ([MDNSManager isLocalIpv6Address:addrData]) {
                    host.localAddress = [MDNSManager sockAddrToString:addrData];
                    Log(LOG_I, @"Local address chosen: %@ -> %@", hostName, host.localAddress);
                    break;
                }
            }
        }
        
        host.ipv6Address = [MDNSManager getBestIpv6Address:addresses];
        Log(LOG_I, @"IPv6 address chosen: %@ -> %@", hostName, host.ipv6Address);
        
        host.activeAddress = host.localAddress;
        host.name = hostName;
        [self.callback updateHost:host];
    });
}

#pragma mark - Browsing

- (void)stopBrowser {
    if (browser != nil) {
        nw_browser_cancel(browser);
        browser = nil;
    }
}

- (void)restartSearch {
    // Check if we've been stopped since this was queued
    if (!scanActive) {
        timerPending = FALSE;
        return;
    }
    
    Log(LOG_D, @"Restarting mDNS search");
    [self stopBrowser];
    
    nw_browse_descriptor_t descriptor = nw_browse_descriptor_create_bonjour_service(NV_SERVICE_TYPE, "local.");
    nw_parameters_t parameters = nw_parameters_create();
    browser = nw_browser_create(descriptor, parameters);
    nw_browser_set_queue(browser, dispatch_get_main_queue());
    
    __weak MDNSManager* weakSelf = self;
    nw_browser_t thisBrowser = browser;
    nw_browser_set_state_changed_handler(browser, ^(nw_browser_state_t state, nw_error_t error) {
        if (state == nw_browser_state_failed) {
            // We'll retry on the next restart
            Log(LOG_W, @"Did not perform search: %@", error);
        }
    });
    nw_browser_set_browse_results_changed_handler(browser, ^(nw_browse_result_t oldResult, nw_browse_result_t newResult, bool batchComplete) {
        MDNSManager* strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf->browser != thisBrowser) {
            return;
        }
        nw_browse_result_change_t change = nw_browse_result_get_changes(oldResult, newResult);
        if (change & nw_browse_result_change_result_added) {
            [strongSelf foundResult:newResult];
        }
        else if (change & nw_browse_result_change_result_removed) {
            [strongSelf lostResult:oldResult];
        }
    });
    nw_browser_start(browser);
    
    // The browser only reports a PC once, so resolve known ones again now and then
    for (NSString* name in services) {
        NSDate* last = resolvedAt[name];
        if (last != nil && -last.timeIntervalSinceNow >= kReresolveInterval) {
            [self resolveService:name];
        }
    }
    
    // Search again in 5 seconds. We need to do this because
    // we want more aggressive querying than Bonjour will normally
    // do for when we're at the hosts screen. This also covers scenarios
    // where discovery didn't work, like if WiFi was disabled.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weakSelf restartSearch];
    });
}

static NSString* serviceName(nw_browse_result_t result) {
    nw_endpoint_t endpoint = nw_browse_result_copy_endpoint(result);
    if (endpoint == nil || nw_endpoint_get_type(endpoint) != nw_endpoint_type_bonjour_service) {
        return nil;
    }
    const char* name = nw_endpoint_get_bonjour_service_name(endpoint);
    return name != NULL ? [NSString stringWithUTF8String:name] : nil;
}

- (void)foundResult:(nw_browse_result_t)result {
    NSString* name = serviceName(result);
    if (name == nil || [services containsObject:name]) {
        return;
    }
    
    Log(LOG_I, @"Found new host: %@", name);
    [services addObject:name];
    [self resolveService:name];
}

- (void)lostResult:(nw_browse_result_t)result {
    NSString* name = serviceName(result);
    if (name != nil) {
        Log(LOG_I, @"Removing service: %@", name);
        [services removeObject:name];
        [resolutions[name] cancel];
        [resolutions removeObjectForKey:name];
        [resolvedAt removeObjectForKey:name];
        [resolvedAddresses removeObjectForKey:name];
    }
}

#pragma mark - Resolving

static void addressCallback(DNSServiceRef ref, DNSServiceFlags flags, uint32_t interfaceIndex, DNSServiceErrorType error,
                            const char* hostName, const struct sockaddr* address, uint32_t ttl, void* context) {
    MDNSResolution* resolution = (__bridge MDNSResolution*)context;
    __weak MDNSManager* manager = resolution.manager;
    
    if (error == kDNSServiceErr_NoError && (flags & kDNSServiceFlagsAdd) && address != NULL) {
        NSMutableData* data = nil;
        if (address->sa_family == AF_INET) {
            data = [NSMutableData dataWithBytes:address length:sizeof(struct sockaddr_in)];
            ((struct sockaddr_in*)data.mutableBytes)->sin_port = htons(resolution.port);
        }
        else if (address->sa_family == AF_INET6) {
            data = [NSMutableData dataWithBytes:address length:sizeof(struct sockaddr_in6)];
            ((struct sockaddr_in6*)data.mutableBytes)->sin6_port = htons(resolution.port);
        }
        if (data != nil && ![resolution.addresses containsObject:data]) {
            [resolution.addresses addObject:data];
        }
    }
    
    if (!(flags & kDNSServiceFlagsMoreComing) && resolution.addresses.count > 0 && !resolution.finishPending) {
        // IPv4 and IPv6 answers can come apart, so give the other a moment before using what we have
        resolution.finishPending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [manager finishResolution:resolution];
        });
    }
}

static void resolveCallback(DNSServiceRef ref, DNSServiceFlags flags, uint32_t interfaceIndex, DNSServiceErrorType error,
                            const char* fullName, const char* hostTarget, uint16_t port,
                            uint16_t txtLength, const unsigned char* txtRecord, void* context) {
    MDNSResolution* resolution = (__bridge MDNSResolution*)context;
    if (error != kDNSServiceErr_NoError || resolution.addressRef != NULL) {
        return;
    }
    
    resolution.hostName = [NSString stringWithUTF8String:hostTarget];
    resolution.port = ntohs(port);
    
    DNSServiceRef addressRef = NULL;
    if (DNSServiceGetAddrInfo(&addressRef, 0, interfaceIndex, kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6,
                              hostTarget, addressCallback, context) == kDNSServiceErr_NoError) {
        DNSServiceSetDispatchQueue(addressRef, dispatch_get_main_queue());
        resolution.addressRef = addressRef;
    }
}

- (void)resolveService:(NSString*)name {
    if (!scanActive || ![services containsObject:name] || resolutions[name] != nil) {
        return;
    }
    
    MDNSResolution* resolution = [[MDNSResolution alloc] init];
    resolution.name = name;
    resolution.addresses = [NSMutableArray array];
    resolution.manager = self;
    
    DNSServiceRef resolveRef = NULL;
    DNSServiceErrorType error = DNSServiceResolve(&resolveRef, 0, kDNSServiceInterfaceIndexAny, name.UTF8String,
                                                  NV_SERVICE_TYPE, "local.", resolveCallback, (__bridge void*)resolution);
    if (error != kDNSServiceErr_NoError) {
        Log(LOG_W, @"Did not resolve address for %@: %d", name, error);
        [self retryResolveLater:name];
        return;
    }
    DNSServiceSetDispatchQueue(resolveRef, dispatch_get_main_queue());
    resolution.resolveRef = resolveRef;
    resolutions[name] = resolution;
    
    // Give up after 5 seconds and try again
    __weak MDNSManager* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        MDNSManager* strongSelf = weakSelf;
        if (strongSelf != nil && strongSelf->resolutions[name] == resolution && !resolution.finishPending) {
            Log(LOG_W, @"Did not resolve address for: %@", name);
            [resolution cancel];
            [strongSelf->resolutions removeObjectForKey:name];
            [strongSelf retryResolveLater:name];
        }
    });
}

- (void)retryResolveLater:(NSString*)name {
    // Schedule a retry in 2 seconds
    __weak MDNSManager* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        Log(LOG_I, @"Retrying mDNS resolution for %@", name);
        [weakSelf resolveService:name];
    });
}

- (void)finishResolution:(MDNSResolution*)resolution {
    if (resolutions[resolution.name] != resolution) {
        return;
    }
    [resolution cancel];
    [resolutions removeObjectForKey:resolution.name];
    resolvedAt[resolution.name] = [NSDate date];
    
    // Reporting a host costs a STUN request, so only do it when something changed
    NSSet<NSData*>* addresses = [NSSet setWithArray:resolution.addresses];
    if ([resolvedAddresses[resolution.name] isEqualToSet:addresses]) {
        return;
    }
    if (resolvedAddresses[resolution.name] != nil) {
        Log(LOG_I, @"Address changed for %@", resolution.name);
    }
    resolvedAddresses[resolution.name] = addresses;
    [self resolvedHostName:resolution.hostName addresses:resolution.addresses];
}

@end
