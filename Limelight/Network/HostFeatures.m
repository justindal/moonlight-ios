//
//  HostFeatures.m
//  Moonlight
//

#import "HostFeatures.h"
#import "HttpManager.h"
#import "HttpResponse.h"
#import "ServerInfoResponse.h"
#import "StreamConfiguration.h"

// Apollo's permission bits, which Apollo and Vibepollo report in serverinfo
static const NSInteger kPermissionClipboardSet = 1 << 16;
static const NSInteger kPermissionClipboardRead = 1 << 17;

@implementation HostFeatures {
    HttpManager* _http;
}

- (instancetype)initWithConfig:(StreamConfiguration*)config {
    self = [super init];
    _http = [[HttpManager alloc] initWithAddress:config.host httpsPort:config.httpsPort serverCert:config.serverCert];
    return self;
}

- (void)probeWithServerInfo:(ServerInfoResponse*)serverInfo {
    NSInteger permission = 0;
    if ([serverInfo getIntTag:@"Permission" value:&permission]) {
        _canSendClipboard = (permission & kPermissionClipboardSet) != 0;
        _canReadClipboard = (permission & kPermissionClipboardRead) != 0;
    }

    // Answers on foundation-sunshine, Vibeshine and Vibepollo. Stock Sunshine has no such route.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL runtimeBitrate = NO;
    [_http sendRequest:[_http newHttpsRequest:@"/api/abr/capabilities" method:@"GET" body:nil]
            completion:^(NSInteger status, NSData* data) {
        runtimeBitrate = status == 200;
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    _canChangeBitrate = runtimeBitrate;

    Log(LOG_I, @"Host features: clipboard send %d, read %d, runtime bitrate %d",
        _canSendClipboard, _canReadClipboard, _canChangeBitrate);
}

- (void)sendClipboardText:(NSString*)text completion:(void (^)(BOOL))completion {
    if (!_canSendClipboard) {
        completion(NO);
        return;
    }
    NSURLRequest* request = [_http newHttpsRequest:@"/actions/clipboard?type=text" method:@"POST"
                                              body:[text dataUsingEncoding:NSUTF8StringEncoding]];
    [_http sendRequest:request completion:^(NSInteger status, NSData* data) {
        completion(status == 200);
    }];
}

- (void)readClipboardText:(void (^)(NSString*))completion {
    if (!_canReadClipboard) {
        completion(nil);
        return;
    }
    [_http sendRequest:[_http newHttpsRequest:@"/actions/clipboard?type=text" method:@"GET" body:nil]
            completion:^(NSInteger status, NSData* data) {
        completion(status == 200 && data != nil ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil);
    }];
}

- (void)setBitrate:(int)kbps completion:(void (^)(int))completion {
    if (!_canChangeBitrate) {
        completion(0);
        return;
    }
    NSString* path = [NSString stringWithFormat:@"/bitrate?bitrate=%d", kbps];
    [_http sendRequest:[_http newHttpsRequest:path method:@"GET" body:nil] completion:^(NSInteger status, NSData* data) {
        HttpResponse* response = [[HttpResponse alloc] init];
        [response populateWithData:data];
        NSInteger applied = 0;
        if (status != 200 || ![response isStatusOk] || ![response getIntTag:@"bitrate" value:&applied]) {
            applied = 0;
        }
        completion((int)applied);
    }];
}

@end
