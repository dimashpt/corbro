#import <Foundation/Foundation.h>
#import <UserNotifications/UserNotifications.h>
#import <AppKit/AppKit.h>
#include <node_api.h>
#include <string.h>
#include <stdlib.h>

static NSString *const kIdPrefix = @"corbro-msg-";
static napi_threadsafe_function g_tsfn = NULL;

@interface CorbroNotificationDelegate : NSObject <UNUserNotificationCenterDelegate>
@property (nonatomic, weak) id<UNUserNotificationCenterDelegate> previousDelegate;
@end

static CorbroNotificationDelegate *g_delegate = nil;

static void call_js_click(napi_env env, napi_value js_cb, void *context, void *data) {
  (void)context;
  char *notifId = (char *)data;
  if (env != NULL && js_cb != NULL && notifId != NULL) {
    napi_value undefined, arg;
    napi_get_undefined(env, &undefined);
    if (napi_create_string_utf8(env, notifId, NAPI_AUTO_LENGTH, &arg) == napi_ok) {
      napi_call_function(env, undefined, js_cb, 1, &arg, NULL);
    }
  }
  free(notifId);
}

@implementation CorbroNotificationDelegate

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions options))completionHandler {
  if ([notification.request.identifier hasPrefix:kIdPrefix]) {
    UNNotificationPresentationOptions opts = notification.request.content.sound != nil
      ? UNNotificationPresentationOptionSound : 0;
    if (@available(macOS 11.0, *)) {
      opts |= UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList;
    }
    completionHandler(opts);
    return;
  }
  id<UNUserNotificationCenterDelegate> prev = self.previousDelegate;
  if (prev && [prev respondsToSelector:@selector(userNotificationCenter:willPresentNotification:withCompletionHandler:)]) {
    [prev userNotificationCenter:center willPresentNotification:notification withCompletionHandler:completionHandler];
  } else {
    if (@available(macOS 11.0, *)) {
      completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound | UNNotificationPresentationOptionList);
    } else {
      completionHandler(UNNotificationPresentationOptionSound);
    }
  }
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler {
  NSString *ident = response.notification.request.identifier;
  if ([ident hasPrefix:kIdPrefix]) {
    if ([response.actionIdentifier isEqualToString:UNNotificationDefaultActionIdentifier] && g_tsfn != NULL) {
      char *copy = strdup([ident UTF8String]);
      if (copy != NULL) {
        if (napi_call_threadsafe_function(g_tsfn, copy, napi_tsfn_nonblocking) != napi_ok) {
          free(copy);
        }
      }
    }
    completionHandler();
    return;
  }
  id<UNUserNotificationCenterDelegate> prev = self.previousDelegate;
  if (prev && [prev respondsToSelector:@selector(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:)]) {
    [prev userNotificationCenter:center didReceiveNotificationResponse:response withCompletionHandler:completionHandler];
  } else {
    completionHandler();
  }
}

@end

static NSString *get_prop_string(napi_env env, napi_value obj, const char *key) {
  napi_value val;
  bool has = false;
  if (napi_has_named_property(env, obj, key, &has) != napi_ok || !has) return nil;
  if (napi_get_named_property(env, obj, key, &val) != napi_ok) return nil;
  napi_valuetype type;
  if (napi_typeof(env, val, &type) != napi_ok || type != napi_string) return nil;
  size_t len = 0;
  if (napi_get_value_string_utf8(env, val, NULL, 0, &len) != napi_ok) return nil;
  char *buf = (char *)malloc(len + 1);
  if (!buf) return nil;
  napi_get_value_string_utf8(env, val, buf, len + 1, &len);
  NSString *res = [NSString stringWithUTF8String:buf];
  free(buf);
  return res;
}

static bool get_prop_bool(napi_env env, napi_value obj, const char *key, bool fallback) {
  napi_value val;
  bool has = false;
  if (napi_has_named_property(env, obj, key, &has) != napi_ok || !has) return fallback;
  if (napi_get_named_property(env, obj, key, &val) != napi_ok) return fallback;
  napi_valuetype type;
  if (napi_typeof(env, val, &type) != napi_ok || type != napi_boolean) return fallback;
  bool res = fallback;
  napi_get_value_bool(env, val, &res);
  return res;
}

static NSData *get_prop_buffer(napi_env env, napi_value obj, const char *key) {
  napi_value val;
  bool has = false;
  if (napi_has_named_property(env, obj, key, &has) != napi_ok || !has) return nil;
  if (napi_get_named_property(env, obj, key, &val) != napi_ok) return nil;
  bool isBuf = false;
  if (napi_is_buffer(env, val, &isBuf) != napi_ok || !isBuf) return nil;
  void *data = NULL;
  size_t len = 0;
  if (napi_get_buffer_info(env, val, &data, &len) != napi_ok || data == NULL || len == 0) return nil;
  return [NSData dataWithBytes:data length:len];
}

// Convert arbitrary image bytes (PNG, JPEG, ICO, GIF, TIFF, WebP) to PNG data for INImage.
static NSData *to_png_data(NSData *rawData) {
  if (!rawData || rawData.length == 0) return nil;
  NSImage *img = [[NSImage alloc] initWithData:rawData];
  if (!img || !img.isValid) return nil;
  CGImageRef cgRef = [img CGImageForProposedRect:NULL context:nil hints:nil];
  if (!cgRef) return nil;
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:cgRef];
  if (!rep) return nil;
  return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

static void ensure_delegate_and_auth(void) {
  UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
  if (g_delegate == nil) {
    g_delegate = [[CorbroNotificationDelegate alloc] init];
  }
  if (center.delegate != g_delegate) {
    g_delegate.previousDelegate = center.delegate;
    center.delegate = g_delegate;
  }
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                          completionHandler:^(BOOL granted, NSError * _Nullable error) {
      (void)granted;
      if (error) {
        NSLog(@"[corbro-notify] authorization error: %@", error);
      }
    }];
  });
}

// init(onClickCallback) -> boolean
static napi_value js_init(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);

  napi_value result;
  if (NSRunningApplication.currentApplication.bundleIdentifier == nil) {
    napi_get_boolean(env, false, &result);
    return result;
  }

  if (argc >= 1) {
    napi_valuetype type;
    if (napi_typeof(env, args[0], &type) == napi_ok && type == napi_function) {
      if (g_tsfn != NULL) {
        napi_release_threadsafe_function(g_tsfn, napi_tsfn_abort);
        g_tsfn = NULL;
      }
      napi_value workName;
      napi_create_string_utf8(env, "corbro-notify-click", NAPI_AUTO_LENGTH, &workName);
      if (napi_create_threadsafe_function(env, args[0], NULL, workName, 0, 1, NULL, NULL, NULL, call_js_click, &g_tsfn) == napi_ok) {
        napi_unref_threadsafe_function(env, g_tsfn);
      }
    }
  }

  ensure_delegate_and_auth();
  napi_get_boolean(env, true, &result);
  return result;
}

// send({ id, senderName, subtitle, body, conversationId, iconData }) -> boolean
static napi_value js_send(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);

  napi_value result;
  if (argc < 1 || NSRunningApplication.currentApplication.bundleIdentifier == nil) {
    napi_get_boolean(env, false, &result);
    return result;
  }

  napi_valuetype type;
  if (napi_typeof(env, args[0], &type) != napi_ok || type != napi_object) {
    napi_get_boolean(env, false, &result);
    return result;
  }

  ensure_delegate_and_auth();

  NSString *notifId = get_prop_string(env, args[0], "id");
  if (!notifId || notifId.length == 0) {
    notifId = [NSString stringWithFormat:@"%@%@", kIdPrefix, [[NSUUID UUID] UUIDString]];
  } else if (![notifId hasPrefix:kIdPrefix]) {
    notifId = [kIdPrefix stringByAppendingString:notifId];
  }

  NSString *senderName = get_prop_string(env, args[0], "senderName");
  if (!senderName || senderName.length == 0) senderName = @"Corbro";
  NSString *subtitle = get_prop_string(env, args[0], "subtitle");
  NSString *body = get_prop_string(env, args[0], "body");
  if (!body) body = @"";
  NSString *convId = get_prop_string(env, args[0], "conversationId");
  if (!convId || convId.length == 0) convId = @"default";
  bool silent = get_prop_bool(env, args[0], "silent", false);
  NSData *rawIcon = get_prop_buffer(env, args[0], "iconData");

  @autoreleasepool {
    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = senderName;
    if (subtitle && subtitle.length > 0) {
      content.subtitle = subtitle;
    }
    content.body = body;
    if (!silent) {
      content.sound = [UNNotificationSound defaultSound];
    }
    content.threadIdentifier = convId;

    NSData *pngData = to_png_data(rawIcon);
    if (pngData != nil) {
      NSString *tmpPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%@.png", [[NSUUID UUID] UUIDString]]];
      if ([pngData writeToFile:tmpPath atomically:YES]) {
        NSURL *fileURL = [NSURL fileURLWithPath:tmpPath];
        NSError *attErr = nil;
        UNNotificationAttachment *att = [UNNotificationAttachment attachmentWithIdentifier:@"icon"
                                                                                         URL:fileURL
                                                                                     options:@{ UNNotificationAttachmentOptionsTypeHintKey: @"public.png" }
                                                                                       error:&attErr];
        if (att != nil) {
          content.attachments = @[att];
        } else {
          if (attErr) NSLog(@"[corbro-notify] attachment error: %@", attErr);
          [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
        }
      }
    }

    UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:notifId content:content trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:req withCompletionHandler:^(NSError * _Nullable addErr) {
      if (addErr) NSLog(@"[corbro-notify] addNotificationRequest error: %@", addErr);
    }];
  }

  napi_get_boolean(env, true, &result);
  return result;
}

static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor props[] = {
    { "init", NULL, js_init, NULL, NULL, NULL, napi_default, NULL },
    { "send", NULL, js_send, NULL, NULL, NULL, napi_default, NULL },
  };
  napi_define_properties(env, exports, sizeof(props) / sizeof(props[0]), props);
  return exports;
}

NAPI_MODULE(NODE_GYP_MODULE_NAME, Init)
