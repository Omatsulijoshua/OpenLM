#import "SdIosWrapper.h"
#include "stable-diffusion.h"

static sd_ctx_t* g_sd_ctx = nullptr;
static SdProgressBlock g_progress_block = nil;
static NSMutableString *g_last_logs = nil;

static void ios_sd_progress_cb(int step, int steps, float time, void* data) {
    (void)time;
    (void)data;
    if (g_progress_block) {
        g_progress_block(step, steps);
    }
}

static void ios_sd_log_cb(enum sd_log_level_t level, const char* text, void* data) {
    (void)level;
    (void)data;
    if (!text) return;
    NSString *line = [NSString stringWithUTF8String:text];
    if (!line) return;
    NSLog(@"[SD-CPP] %@", line);
    if (g_last_logs) {
        [g_last_logs appendString:line];
        [g_last_logs appendString:@"\n"];
    }
}

@implementation SdIosWrapper

- (NSString *)loadModel:(NSString *)path {
    if (g_sd_ctx) {
        sd_ctx_free(g_sd_ctx);
        g_sd_ctx = nullptr;
    }

    g_last_logs = [NSMutableString string];

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) {
        NSString *err = [NSString stringWithFormat:@"Model file does NOT exist at path: %@", path];
        NSLog(@"[SD-iOS] ERROR: %@", err);
        return err;
    }

    NSError *err = nil;
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:&err];
    if (attrs) {
        NSLog(@"[SD-iOS] Model file exists, size: %llu bytes", [attrs fileSize]);
    } else {
        NSLog(@"[SD-iOS] WARNING: Cannot read file attributes: %@", err);
    }

    sd_set_log_callback(ios_sd_log_cb, NULL);

    sd_ctx_opt_t* ctx_opt = sd_ctx_opt_create();
    if (!ctx_opt) {
        return @"Failed to allocate sd_ctx_opt_t";
    }

    sd_status_t st = sd_opt_set_string(ctx_opt, "model_path", [path UTF8String]);
    if (st == SD_STATUS_OK) {
        st = sd_opt_set_int(ctx_opt, "n_threads", sd_get_num_physical_cores());
    }
    if (st == SD_STATUS_OK) {
        NSLog(@"[SD-iOS] Calling sd_ctx_create...");
        st = sd_ctx_create(ctx_opt, &g_sd_ctx);
    }
    sd_opt_free(ctx_opt);

    if (st == SD_STATUS_OK && g_sd_ctx) {
        st = sd_ctx_prepare(g_sd_ctx);
    }

    if (st != SD_STATUS_OK || !g_sd_ctx) {
        const char* lastErr = sd_get_last_error();
        NSString *errStr = lastErr ? [NSString stringWithUTF8String:lastErr] : @"unknown error";
        if (g_sd_ctx) {
            sd_ctx_free(g_sd_ctx);
            g_sd_ctx = nullptr;
        }
        NSString *errorMsg = [NSString stringWithFormat:@"sd_ctx_create/prepare failed (%d: %@). Logs:\n%@", (int)st, errStr, g_last_logs];
        NSLog(@"[SD-iOS] ERROR: %@", errorMsg);
        return errorMsg;
    }

    NSLog(@"[SD-iOS] SUCCESS: sd_ctx_create prepared valid context");
    return @"true";
}

- (NSData *)generateImage:(NSString *)prompt steps:(int)steps {
    if (!g_sd_ctx) return nil;

    sd_img_gen_opt_t* img_opt = sd_img_gen_opt_create();
    if (!img_opt) return nil;

    sd_status_t st = sd_opt_set_string(img_opt, "prompt", [prompt UTF8String]);
    if (st == SD_STATUS_OK) st = sd_opt_set_int(img_opt, "width", 512);
    if (st == SD_STATUS_OK) st = sd_opt_set_int(img_opt, "height", 512);
    if (st == SD_STATUS_OK) st = sd_opt_set_int(img_opt, "sample.steps", steps);
    if (st == SD_STATUS_OK) st = sd_opt_set_string(img_opt, "sample.method", "euler_a");

    if (st != SD_STATUS_OK) {
        const char* lastErr = sd_get_last_error();
        NSLog(@"[SD-iOS] ERROR configuring image options: %s", lastErr ? lastErr : "unknown");
        sd_opt_free(img_opt);
        return nil;
    }

    g_progress_block = self.onProgress;
    sd_set_progress_callback(ios_sd_progress_cb, NULL);

    sd_result_t* result = nullptr;
    st = sd_generate_image(g_sd_ctx, img_opt, &result);

    g_progress_block = nil;
    sd_set_progress_callback(NULL, NULL);
    sd_opt_free(img_opt);

    if (st != SD_STATUS_OK || !result || sd_result_get_image_count(result) == 0) {
        const char* lastErr = sd_get_last_error();
        NSLog(@"[SD-iOS] ERROR generating image (%d): %s", (int)st, lastErr ? lastErr : "unknown");
        if (result) sd_result_free(result);
        return nil;
    }

    const sd_tensor_t* image = sd_result_get_image(result, 0);
    const void* pixels = image ? sd_tensor_data(image) : nullptr;
    size_t byteSize = image ? sd_tensor_byte_size(image) : 0;

    NSData *data = (pixels && byteSize > 0)
        ? [NSData dataWithBytes:pixels length:byteSize]
        : nil;

    sd_result_free(result);
    return data;
}

- (void)unloadModel {
    if (g_sd_ctx) {
        sd_ctx_free(g_sd_ctx);
        g_sd_ctx = nullptr;
    }
}

@end
