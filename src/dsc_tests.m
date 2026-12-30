#import "dsc_kwrite.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>

extern const void *_dyld_get_shared_cache_range(size_t *length);

// --- test: shared cache is mapped and accessible ---
static bool test_cache_range(void) {
    size_t len = 0;
    const void *base = _dyld_get_shared_cache_range(&len);
    if (!base || !len) return false;
    NSLog(@"  cache base=%p size=0x%zx (%.1f MB)", base, len, (double)len / (1024*1024));
    return true;
}

// --- test: can open and mmap the cache file ---
static bool test_mmap_init(void) {
    dsc_kwrite_ctx_t ctx;
    int rc = dsc_kwrite_init(&ctx);
    if (rc != 0) return false;
    bool ok = ctx.ready && ctx.mapped && ctx.mapped_size > 0;
    NSLog(@"  mapped=%p size=0x%zx (%.1f GB)", ctx.mapped, ctx.mapped_size,
          (double)ctx.mapped_size / (1024*1024*1024));
    dsc_kwrite_destroy(&ctx);
    return ok;
}

// --- test: cache header is valid (magic bytes) ---
static bool test_cache_header(void) {
    dsc_kwrite_ctx_t ctx;
    if (dsc_kwrite_init(&ctx) != 0) return false;

    char magic[16] = {0};
    if (dsc_kwrite_read(&ctx, 0, magic, 16) != 0) {
        dsc_kwrite_destroy(&ctx);
        return false;
    }
    // dyld shared cache starts with "dyld_v1  arm64e" or similar
    bool ok = (strncmp(magic, "dyld_v1", 7) == 0);
    NSLog(@"  magic: %.16s", magic);
    dsc_kwrite_destroy(&ctx);
    return ok;
}

// --- test: resolve a known UIKit symbol ---
static bool test_resolve_uicolor(void) {
    dsc_kwrite_ctx_t ctx;
    if (dsc_kwrite_init(&ctx) != 0) return false;

    dsc_symbol_t sym;
    int rc = dsc_resolve_symbol(&ctx,
        "/System/Library/Frameworks/UIKit.framework/UIKit",
        "_OBJC_CLASS_$_UIColor", &sym);

    if (rc == 0) {
        NSLog(@"  UIColor class: vmaddr=0x%llx fileoff=0x%llx",
              (unsigned long long)sym.vmaddr,
              (unsigned long long)sym.file_offset);
        free(sym.name);
    }

    dsc_kwrite_destroy(&ctx);
    return rc == 0;
}

// --- test: resolve UIApplication class ---
static bool test_resolve_uiapplication(void) {
    dsc_kwrite_ctx_t ctx;
    if (dsc_kwrite_init(&ctx) != 0) return false;

    dsc_symbol_t sym;
    int rc = dsc_resolve_symbol(&ctx,
        "/System/Library/Frameworks/UIKit.framework/UIKit",
        "_OBJC_CLASS_$_UIApplication", &sym);

    if (rc == 0) {
        NSLog(@"  UIApplication class: vmaddr=0x%llx fileoff=0x%llx",
              (unsigned long long)sym.vmaddr,
              (unsigned long long)sym.file_offset);
        free(sym.name);
    }

    dsc_kwrite_destroy(&ctx);
    return rc == 0;
}

// --- test: read bytes at a resolved symbol offset and dump ---
static bool test_read_at_symbol(void) {
    dsc_kwrite_ctx_t ctx;
    if (dsc_kwrite_init(&ctx) != 0) return false;

    dsc_symbol_t sym;
    int rc = dsc_resolve_symbol(&ctx,
        "/System/Library/Frameworks/UIKit.framework/UIKit",
        "_OBJC_CLASS_$_UIColor", &sym);
    if (rc != 0) {
        NSLog(@"  skipped (symbol not found)");
        dsc_kwrite_destroy(&ctx);
        return false;
    }

    uint8_t bytes[32];
    if (dsc_kwrite_read(&ctx, sym.file_offset, bytes, sizeof(bytes)) != 0) {
        free(sym.name);
        dsc_kwrite_destroy(&ctx);
        return false;
    }

    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < 32; i++) {
        [hex appendFormat:@"%02x ", bytes[i]];
        if (i == 15) [hex appendString:@"\n             "];
    }
    NSLog(@"  bytes at UIColor class (fileoff 0x%llx):\n             %@",
          (unsigned long long)sym.file_offset, hex);

    free(sym.name);
    dsc_kwrite_destroy(&ctx);
    return true;
}

// --- test: verify mmap'd content matches runtime cache content ---
static bool test_mmap_matches_runtime(void) {
    dsc_kwrite_ctx_t ctx;
    if (dsc_kwrite_init(&ctx) != 0) return false;

    // read the first 256 bytes from our mmap and from the runtime mapping
    // they should contain the same header data (modulo slide)
    uint8_t mmap_header[256];
    if (dsc_kwrite_read(&ctx, 0, mmap_header, 256) != 0) {
        dsc_kwrite_destroy(&ctx);
        return false;
    }

    // the runtime cache starts at ctx->cache_base
    uint8_t runtime_header[256];
    memcpy(runtime_header, (void *)(uintptr_t)ctx->cache_base, 256);

    // first 16 bytes (magic) should match
    bool ok = (memcmp(mmap_header, runtime_header, 16) == 0);
    NSLog(@"  mmap magic:    %.16s", (char *)mmap_header);
    NSLog(@"  runtime magic: %.16s", (char *)runtime_header);

    dsc_kwrite_destroy(&ctx);
    return ok;
}

// --- test: enumerate dladdr to verify symbols live in shared cache ---
static bool test_dladdr_in_cache(void) {
    size_t len = 0;
    const void *base = _dyld_get_shared_cache_range(&len);
    if (!base || !len) return false;

    uint64_t cache_start = (uint64_t)(uintptr_t)base;
    uint64_t cache_end = cache_start + len;

    // check that common system functions are in the shared cache
    struct { const char *lib; const char *sym; } checks[] = {
        { NULL, "objc_msgSend" },
        { NULL, "NSLog" },
        { NULL, "dispatch_async" },
    };

    int in_cache = 0;
    for (int i = 0; i < 3; i++) {
        void *fn = dlsym(RTLD_DEFAULT, checks[i].sym);
        if (!fn) continue;
        uint64_t addr = (uint64_t)(uintptr_t)fn;
        bool inside = (addr >= cache_start && addr < cache_end);
        NSLog(@"  %s: 0x%llx %s", checks[i].sym,
              (unsigned long long)addr,
              inside ? "(in cache)" : "(NOT in cache)");
        if (inside) in_cache++;
    }
    return in_cache >= 2;
}

// --- test: make_writable returns expected result ---
static bool test_make_writable_stub(void) {
    dsc_kwrite_ctx_t ctx;
    if (dsc_kwrite_init(&ctx) != 0) return false;

    int rc = dsc_kwrite_make_writable(&ctx);
    // without kernel R/W, this returns -1 (expected)
    // with kernel R/W (HAVE_KERNEL_RW), it should return 0
#if HAVE_KERNEL_RW
    bool ok = (rc == 0);
#else
    bool ok = (rc == -1); // stub is expected to fail
    NSLog(@"  make_writable stub returned -1 (expected without kernel R/W)");
#endif
    dsc_kwrite_destroy(&ctx);
    return ok;
}

// --- entry point ---

static const dsc_test_t all_tests[] = {
    { "cache_range",           test_cache_range },
    { "mmap_init",             test_mmap_init },
    { "cache_header",          test_cache_header },
    { "mmap_matches_runtime",  test_mmap_matches_runtime },
    { "dladdr_in_cache",       test_dladdr_in_cache },
    { "resolve_uicolor",       test_resolve_uicolor },
    { "resolve_uiapplication", test_resolve_uiapplication },
    { "read_at_symbol",        test_read_at_symbol },
    { "make_writable_stub",    test_make_writable_stub },
};

int main(int argc, char *argv[]) {
    @autoreleasepool {
        NSLog(@"=== shared-cache-kwrite test suite ===");
        NSLog(@"running %lu tests", (unsigned long)(sizeof(all_tests) / sizeof(all_tests[0])));
        dsc_run_tests(all_tests, sizeof(all_tests) / sizeof(all_tests[0]));
        return 0;
    }
}
