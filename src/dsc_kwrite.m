#import "dsc_kwrite.h"
#import <Foundation/Foundation.h>
#import <sys/mman.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <ptrauth.h>

#define DSC_PATH "/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64e"

extern const void *_dyld_get_shared_cache_range(size_t *length);

int dsc_kwrite_init(dsc_kwrite_ctx_t *ctx) {
    if (!ctx) return -1;
    memset(ctx, 0, sizeof(*ctx));
    ctx->fd = -1;

    size_t cache_len = 0;
    const void *cache_base = _dyld_get_shared_cache_range(&cache_len);
    if (!cache_base || !cache_len) {
        NSLog(@"[dsc_kwrite] _dyld_get_shared_cache_range failed");
        return -1;
    }
    ctx->cache_base = (uint64_t)(uintptr_t)cache_base;
    ctx->cache_size = cache_len;
    ctx->ready = true;

    // try to open + mmap the file (will fail in sandbox)
    ctx->fd = open(DSC_PATH, O_RDONLY);
    if (ctx->fd >= 0) {
        off_t file_size = lseek(ctx->fd, 0, SEEK_END);
        if (file_size > 0) {
            ctx->mapped = mmap((void *)0x200000000ULL, file_size,
                               PROT_READ, MAP_SHARED, ctx->fd, 0);
            if (ctx->mapped != MAP_FAILED) {
                ctx->mapped_size = (size_t)file_size;
                ctx->file_ready = true;
            } else {
                ctx->mapped = NULL;
            }
        }
        if (!ctx->file_ready) {
            close(ctx->fd);
            ctx->fd = -1;
        }
    }

    return 0;
}

int dsc_kwrite_make_writable(dsc_kwrite_ctx_t *ctx) {
    if (!ctx || !ctx->ready) return -1;
    if (!ctx->file_ready) return -2; // -2 = needs file access (sandbox)

#if HAVE_KERNEL_RW
    uint64_t task = gettask();
    if (!task) return -1;
    uint64_t vm_map = findvmmap(task);
    if (!vm_map) return -1;
    uint64_t entry = findvmmapentry(vm_map, (uint64_t)ctx->mapped);
    if (!entry) return -1;
    patchentryprot(entry, PROT_READ | PROT_WRITE, PROT_READ | PROT_WRITE);
    return 0;
#else
    return -1;
#endif
}

int dsc_kwrite_patch(dsc_kwrite_ctx_t *ctx, uint64_t file_offset, const void *data, size_t len) {
    if (!ctx || !ctx->file_ready || !data || !len) return -1;
    if (file_offset + len > ctx->mapped_size) return -1;
    memcpy((uint8_t *)ctx->mapped + file_offset, data, len);
    return 0;
}

int dsc_kwrite_read(dsc_kwrite_ctx_t *ctx, uint64_t offset, void *out, size_t len) {
    if (!ctx || !ctx->ready || !out || !len) return -1;

    // prefer mmap'd file if available
    if (ctx->file_ready && offset + len <= ctx->mapped_size) {
        memcpy(out, (uint8_t *)ctx->mapped + offset, len);
        return 0;
    }

    // fallback: read from runtime mapping
    if (offset + len <= ctx->cache_size) {
        memcpy(out, (const uint8_t *)(uintptr_t)ctx->cache_base + offset, len);
        return 0;
    }

    return -1;
}

void dsc_kwrite_destroy(dsc_kwrite_ctx_t *ctx) {
    if (!ctx) return;
    if (ctx->mapped && ctx->mapped != MAP_FAILED)
        munmap(ctx->mapped, ctx->mapped_size);
    if (ctx->fd >= 0) close(ctx->fd);
    memset(ctx, 0, sizeof(*ctx));
}

int dsc_resolve_symbol(dsc_kwrite_ctx_t *ctx, const char *framework_path,
                       const char *symbol_name, dsc_symbol_t *out) {
    if (!ctx || !ctx->ready || !framework_path || !symbol_name || !out) return -1;
    memset(out, 0, sizeof(*out));

    void *handle = dlopen(framework_path, RTLD_NOLOAD);
    if (!handle) {
        NSString *name = [[NSString stringWithUTF8String:framework_path] lastPathComponent];
        handle = dlopen([name UTF8String], RTLD_NOLOAD);
    }

    if (handle) {
        const char *clean_name = symbol_name;
        if (clean_name[0] == '_') clean_name++;

        void *sym = dlsym(handle, clean_name);
        if (sym) {
            uint64_t addr = (uint64_t)(uintptr_t)ptrauth_strip(sym, ptrauth_key_function_pointer);
            if (addr >= ctx->cache_base && addr < ctx->cache_base + ctx->cache_size) {
                out->vmaddr = addr;
                out->file_offset = addr - ctx->cache_base;
                out->name = strdup(symbol_name);
                return 0;
            }
        }
    }

#if HAVE_CHOMA
    DyldSharedCache *dsc = dsc_init_from_path(DSC_PATH);
    if (!dsc) return -1;
    DyldSharedCacheImage *image = NULL;
    MachO *macho = dsc_lookup_macho_by_path(dsc, framework_path, &image);
    if (!macho || !image) { dsc_free(dsc); return -1; }
    __block int found = -1;
    dsc_image_enumerate_symbols(dsc, image, ^(const char *name, uint8_t type,
                                              uint64_t vmaddr, bool *stop) {
        if (strcmp(name, symbol_name) == 0) {
            out->vmaddr = vmaddr;
            out->type = type;
            out->name = strdup(name);
            DyldSharedCacheFile *file = NULL;
            out->file_offset = dsc_vmaddr_to_fileoff(dsc, vmaddr, &file);
            found = 0;
            *stop = true;
        }
    });
    dsc_free(dsc);
    return found;
#else
    return -1;
#endif
}

void dsc_run_tests(const dsc_test_t *tests, int count) {
    int passed = 0, failed = 0;
    for (int i = 0; i < count; i++) {
        bool ok = tests[i].fn();
        if (ok) passed++; else failed++;
    }
    NSLog(@"[test] results: %d passed, %d failed", passed, failed);
}
