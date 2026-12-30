#ifndef DSC_KWRITE_H
#define DSC_KWRITE_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

// shared cache kwrite context
typedef struct {
    void *mapped;           // mmap'd shared cache base (NULL in runtime-only mode)
    size_t mapped_size;     // mmap'd region size
    int fd;                 // file descriptor for the cache (-1 in runtime-only mode)
    uint64_t cache_base;    // runtime shared cache base (_dyld_get_shared_cache_range)
    size_t cache_size;      // runtime shared cache length
    bool ready;             // runtime info available
    bool file_ready;        // mmap'd file available (needs sandbox escape)
} dsc_kwrite_ctx_t;

// init: always succeeds if shared cache is mapped in memory
// opens + mmaps the DSC file if sandbox allows, otherwise runtime-only mode
int dsc_kwrite_init(dsc_kwrite_ctx_t *ctx);

// make the mmap writable via patchentryprot (needs kernel R/W)
int dsc_kwrite_make_writable(dsc_kwrite_ctx_t *ctx);

// write bytes at a file offset in the shared cache
// all processes see the change immediately (shared UBC pages)
int dsc_kwrite_patch(dsc_kwrite_ctx_t *ctx, uint64_t file_offset, const void *data, size_t len);

// read bytes from the mmap'd cache (for verification)
int dsc_kwrite_read(dsc_kwrite_ctx_t *ctx, uint64_t file_offset, void *out, size_t len);

// cleanup
void dsc_kwrite_destroy(dsc_kwrite_ctx_t *ctx);

// --- symbol resolution (uses choma if available, otherwise dlsym) ---

typedef struct {
    char *name;
    uint64_t vmaddr;        // virtual address in the cache
    uint64_t file_offset;   // file offset for patching
    uint8_t type;           // nlist type
} dsc_symbol_t;

// resolve a symbol in a framework image to its file offset
// framework_path: e.g. "/System/Library/Frameworks/UIKit.framework/UIKit"
// symbol_name:    e.g. "_OBJC_CLASS_$_UIColor" or "+[UIColor systemBlueColor]"
int dsc_resolve_symbol(dsc_kwrite_ctx_t *ctx, const char *framework_path,
                       const char *symbol_name, dsc_symbol_t *out);

// --- test helpers ---

typedef struct {
    const char *name;
    bool (*fn)(void);
} dsc_test_t;

void dsc_run_tests(const dsc_test_t *tests, int count);

#endif
