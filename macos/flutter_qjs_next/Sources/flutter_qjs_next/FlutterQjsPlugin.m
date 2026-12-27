#import "include/FlutterQjsPlugin.h"
#include "ffi.h"

// Force static-archive linkers (CocoaPods :linkage => :static, SwiftPM) to
// extract every C++ bridge translation unit. Once an object file is linked in,
// every DLLEXPORT function carries __attribute__((used)) so -dead_strip keeps
// all FFI symbols alive for DynamicLibrary.process().
static const void *const kFlutterQjsFfiKeepAlive[] = {
    (const void *)&jsNewRuntime,
    (const void *)&jsEvalFast,
    (const void *)&jsNewClass,
    (const void *)&jsNewInterruptHandle,
    (const void *)&jsNewModuleSlot,
    (const void *)&jsSecureZero,
    (const void *)&jsNewWebNatives,
};

@implementation FlutterQjsPlugin

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  static const void *const *volatile kKeepAliveAnchor;
  kKeepAliveAnchor = kFlutterQjsFfiKeepAlive;
  (void)kKeepAliveAnchor;

  FlutterMethodChannel *channel =
      [FlutterMethodChannel methodChannelWithName:@"flutter_qjs_next"
                                  binaryMessenger:registrar.messenger];
  FlutterQjsPlugin *instance = [[FlutterQjsPlugin alloc] init];
  [registrar addMethodCallDelegate:instance channel:channel];
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  if ([@"getPlatformVersion" isEqualToString:call.method]) {
    NSOperatingSystemVersion version =
        [[NSProcessInfo processInfo] operatingSystemVersion];
    result([NSString
        stringWithFormat:@"macOS %ld.%ld.%ld", (long)version.majorVersion,
                         (long)version.minorVersion, (long)version.patchVersion]);
  } else {
    result(FlutterMethodNotImplemented);
  }
}

@end
