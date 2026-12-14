//
//  HttpManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/16/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "HttpResponse.h"
#import "HttpRequest.h"
#import "StreamConfiguration.h"
#import "TemporaryHost.h"

@interface HttpManager : NSObject <NSURLSessionDelegate>

- (id) initWithHost:(TemporaryHost*) host;
- (id) initWithAddress:(NSString*) hostAddressPortString httpsPort:(unsigned short) httpsPort serverCert:(NSData*) serverCert;
- (id) initWithAddress:(NSString*) hostAddressPortString
             httpsPort:(unsigned short) httpsPort
            serverCert:(NSData*) serverCert
            useTrueUid:(BOOL) useTrueUid;
- (void) setUseTrueUid:(BOOL) useTrueUid;
- (NSString*) uniqueId;
- (NSURLRequest*) newAppListRequest;
- (NSURLRequest*) newServerInfoRequest:(bool)fastFail;
- (NSURLRequest*) newHttpServerInfoRequest:(bool)fastFail;
- (NSURLRequest*) newHttpServerInfoRequest;
- (NSURLRequest*) newLaunchOrResumeRequest:(NSString*)verb config:(StreamConfiguration*)config;
- (NSURLRequest*) newQuitAppRequest;
- (NSURLRequest*) newAppAssetRequestWithAppId:(NSString*)appId;
- (void) executeRequestSynchronously:(HttpRequest*)request;
- (NSData*) executeRawRequestWithPath:(NSString*)path
                                query:(NSString*)query
                             useHttps:(BOOL)useHttps
                             postBody:(NSData*)postBody
                          contentType:(NSString*)contentType
                            timeoutMs:(uint32_t)timeoutMs
                           pinnedCert:(NSData*)pinnedCert
                                error:(NSError**)error;

// For routes some hosts add on top of GameStream, such as Apollo's clipboard.
// The path may carry a query; uniqueid is added. Nil when the HTTPS port is unknown.
- (NSURLRequest*) newHttpsRequest:(NSString*)pathAndQuery method:(NSString*)method body:(NSData*)body;
// Runs a request and hands back the HTTP status and body, off the main thread.
// The status is 0 when the host couldn't be reached.
- (void) sendRequest:(NSURLRequest*)request completion:(void (^)(NSInteger status, NSData* data))completion;

@end

