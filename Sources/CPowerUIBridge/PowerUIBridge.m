#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "CPowerUIBridge.h"

static const char *kVGPowerUIPath = "/System/Library/PrivateFrameworks/PowerUI.framework/Versions/A/PowerUI";

typedef id (*VGInitWithClientNameFn)(id, SEL, id);
typedef BOOL (*VGBoolFn)(id, SEL);
typedef unsigned char (*VGUCharErrFn)(id, SEL, NSError **);
typedef BOOL (*VGBoolUCharErrFn)(id, SEL, unsigned char, NSError **);
typedef unsigned long long (*VGULLErrFn)(id, SEL, NSError **);
typedef id (*VGIdErrFn)(id, SEL, NSError **);
typedef BOOL (*VGBoolErrFn)(id, SEL, NSError **);

static pthread_mutex_t gVGLock = PTHREAD_MUTEX_INITIALIZER;
static id gVGClient = nil;
static Class gVGClientClass = Nil;
static BOOL gVGFrameworkUnavailable = NO;

static void vg_set_error(char **err_out, NSString *message) {
    if (err_out == NULL) {
        return;
    }
    const char *utf8 = message != nil ? [message UTF8String] : "Unknown PowerUI error";
    *err_out = strdup(utf8 != NULL ? utf8 : "Unknown PowerUI error");
}

static void vg_set_ns_error(char **err_out, NSError *error, NSString *fallback) {
    vg_set_error(err_out, error != nil ? [error description] : fallback);
}

static BOOL vg_responds(id obj, const char *sel_name) {
    return obj != nil && [obj respondsToSelector:sel_registerName(sel_name)];
}

static BOOL vg_class_supports_required_selectors(Class cls) {
    if (cls == Nil) {
        return NO;
    }
    return [cls instancesRespondToSelector:sel_registerName("initWithClientName:")] &&
           [cls instancesRespondToSelector:sel_registerName("isMCLSupported")] &&
           [cls instancesRespondToSelector:sel_registerName("getMCLLimitWithError:")] &&
           [cls instancesRespondToSelector:sel_registerName("setMCLLimit:error:")] &&
           [cls instancesRespondToSelector:sel_registerName("isMCLCurrentlyEnabled:")] &&
           [cls instancesRespondToSelector:sel_registerName("availableChargeLimitsWithError:")] &&
           [cls instancesRespondToSelector:sel_registerName("disableMCL:")];
}

// Caller must hold gVGLock.
static id vg_client_locked(void) {
    if (gVGClient != nil) {
        return gVGClient;
    }
    if (gVGFrameworkUnavailable) {
        return nil;
    }

    if (gVGClientClass == Nil) {
        if (dlopen(kVGPowerUIPath, RTLD_NOW) == NULL) {
            gVGFrameworkUnavailable = YES;
            return nil;
        }
        Class cls = NSClassFromString(@"PowerUISmartChargeClient");
        if (!vg_class_supports_required_selectors(cls)) {
            gVGFrameworkUnavailable = YES;
            return nil;
        }
        gVGClientClass = cls;
    }

    id instance = ((VGInitWithClientNameFn)objc_msgSend)(
        [gVGClientClass alloc],
        sel_registerName("initWithClientName:"),
        @"voltguard"
    );
    if (instance == nil) {
        // Transient initialization failure (e.g., early boot before powerd/XPC is ready):
        // leave gVGFrameworkUnavailable == NO so subsequent calls can retry.
        return nil;
    }
    gVGClient = instance;
    return gVGClient;
}

int vg_powerui_is_supported(void) {
    @autoreleasepool {
        pthread_mutex_lock(&gVGLock);
        id c = vg_client_locked();
        int supported = 0;
        if (c != nil) {
            supported = ((VGBoolFn)objc_msgSend)(c, sel_registerName("isMCLSupported")) ? 1 : 0;
        }
        pthread_mutex_unlock(&gVGLock);
        return supported;
    }
}

int vg_powerui_supports_enable_mcl(void) {
    @autoreleasepool {
        pthread_mutex_lock(&gVGLock);
        id c = vg_client_locked();
        int supported = (c != nil && vg_responds(c, "enableMCL:")) ? 1 : 0;
        pthread_mutex_unlock(&gVGLock);
        return supported;
    }
}

int vg_powerui_available_limits(int *limits, int max_count, int *out_count, char **err_out) {
    if (limits == NULL || out_count == NULL || max_count <= 0) {
        vg_set_error(err_out, @"Invalid buffer passed to vg_powerui_available_limits");
        return -1;
    }
    @autoreleasepool {
        pthread_mutex_lock(&gVGLock);
        id c = vg_client_locked();
        if (c == nil) {
            pthread_mutex_unlock(&gVGLock);
            vg_set_error(err_out, @"PowerUI smart charge client is unavailable");
            return -1;
        }
        NSError *error = nil;
        id result = ((VGIdErrFn)objc_msgSend)(c, sel_registerName("availableChargeLimitsWithError:"), &error);
        if (result == nil || ![result isKindOfClass:[NSArray class]]) {
            vg_set_ns_error(err_out, error, @"availableChargeLimitsWithError: returned no limits");
            pthread_mutex_unlock(&gVGLock);
            return -1;
        }
        int n = 0;
        for (id value in (NSArray *)result) {
            if (n >= max_count) {
                break;
            }
            if ([value respondsToSelector:@selector(intValue)]) {
                limits[n++] = [value intValue];
            }
        }
        *out_count = n;
        pthread_mutex_unlock(&gVGLock);
        return 0;
    }
}

int vg_powerui_get_limit(int *out_limit, int *out_enabled, char **err_out) {
    if (out_limit == NULL || out_enabled == NULL) {
        vg_set_error(err_out, @"Invalid output pointers passed to vg_powerui_get_limit");
        return -1;
    }
    @autoreleasepool {
        pthread_mutex_lock(&gVGLock);
        id c = vg_client_locked();
        if (c == nil) {
            pthread_mutex_unlock(&gVGLock);
            vg_set_error(err_out, @"PowerUI smart charge client is unavailable");
            return -1;
        }
        NSError *error = nil;
        unsigned char value = ((VGUCharErrFn)objc_msgSend)(c, sel_registerName("getMCLLimitWithError:"), &error);
        if (error != nil) {
            vg_set_ns_error(err_out, error, @"getMCLLimitWithError: failed");
            pthread_mutex_unlock(&gVGLock);
            return -1;
        }
        error = nil;
        unsigned long long on = ((VGULLErrFn)objc_msgSend)(c, sel_registerName("isMCLCurrentlyEnabled:"), &error);
        if (error != nil) {
            vg_set_ns_error(err_out, error, @"isMCLCurrentlyEnabled: failed");
            pthread_mutex_unlock(&gVGLock);
            return -1;
        }
        *out_limit = (int)value;
        *out_enabled = on != 0 ? 1 : 0;
        pthread_mutex_unlock(&gVGLock);
        return 0;
    }
}

int vg_powerui_set_limit(int limit, char **err_out) {
    if (limit < 0 || limit > 100) {
        vg_set_error(err_out, @"Native charge limit must be between 0 and 100");
        return -1;
    }
    @autoreleasepool {
        pthread_mutex_lock(&gVGLock);
        id c = vg_client_locked();
        if (c == nil) {
            pthread_mutex_unlock(&gVGLock);
            vg_set_error(err_out, @"PowerUI smart charge client is unavailable");
            return -1;
        }
        NSError *error = nil;
        BOOL ok = ((VGBoolUCharErrFn)objc_msgSend)(
            c,
            sel_registerName("setMCLLimit:error:"),
            (unsigned char)limit,
            &error
        );
        if (!ok || error != nil) {
            vg_set_ns_error(err_out, error, @"setMCLLimit:error: failed");
            pthread_mutex_unlock(&gVGLock);
            return -1;
        }
        pthread_mutex_unlock(&gVGLock);
        return 0;
    }
}

int vg_powerui_disable(char **err_out) {
    @autoreleasepool {
        pthread_mutex_lock(&gVGLock);
        id c = vg_client_locked();
        if (c == nil) {
            pthread_mutex_unlock(&gVGLock);
            vg_set_error(err_out, @"PowerUI smart charge client is unavailable");
            return -1;
        }
        NSError *error = nil;
        BOOL ok = ((VGBoolErrFn)objc_msgSend)(c, sel_registerName("disableMCL:"), &error);
        if (!ok || error != nil) {
            vg_set_ns_error(err_out, error, @"disableMCL: failed");
            pthread_mutex_unlock(&gVGLock);
            return -1;
        }
        pthread_mutex_unlock(&gVGLock);
        return 0;
    }
}

void vg_powerui_free_error(char *err) {
    if (err != NULL) {
        free(err);
    }
}
