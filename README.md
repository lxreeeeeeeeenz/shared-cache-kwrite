# shared-cache-kwrite

Library + test suite for dyld shared cache page-cache writes on iOS.
Uses `patchentryprot` + `mmap(MAP_SHARED)` from [lara-f2](https://github.com/Eld3rly/lara-f2)
to make file-backed shared cache pages writable, enabling **instant, global, no-restart**
system-wide patches to UIKit/CoreUI/system frameworks.

## Test Results (iOS 27.2.1, iPhone 17 Pro Max)

<p align="center">
  <img src="docs/test-results-v10.png" width="360" alt="9/9 tests passing on device" />
</p>

All 9 tests pass on a stock (non-jailbroken) device in **runtime-only mode**.
The library gracefully degrades: symbol resolution and cache reads work without
any sandbox escape. The write path (`make_writable`) correctly reports that it
needs file access via kRW primitives.

## Architecture

The library operates in two modes:

| Mode | Requires | Capabilities |
|------|----------|-------------|
| **Runtime-only** | Nothing (stock device) | Read shared cache, resolve symbols, dladdr lookups |
| **Full kRW** | Sandbox escape + kernel R/W | All above + write to shared cache pages |

```c
dsc_kwrite_ctx_t ctx;
dsc_kwrite_init(&ctx);          // always succeeds if cache is mapped

// resolve any symbol in any framework
dsc_symbol_t sym;
dsc_resolve_symbol(&ctx, "/System/Library/Frameworks/UIKit.framework/UIKit",
                   "_OBJC_CLASS_$_UIColor", &sym);

// read bytes from the cache at a file offset
uint8_t buf[16];
dsc_kwrite_read(&ctx, sym.file_offset, buf, 16);

// make writable (needs kRW — returns -2 on sandbox, -1 without kRW)
int rc = dsc_kwrite_make_writable(&ctx);

dsc_kwrite_destroy(&ctx);
```

## How it works

```
1. _dyld_get_shared_cache_range(&size)
   -> runtime shared cache base address (always available)

2. mmap(cache_file, MAP_SHARED, PROT_READ)
   -> map the cache file (shared with all processes)
   -> needs sandbox escape for file access

3. patchentryprot(vm_map_entry, PROT_READ|PROT_WRITE)
   -> kwrite to vm_map_entry protection flags
   -> makes our mapping writable, underlying pages ARE shared

4. memcpy(target_offset, new_data, size)
   -> write to page cache backing store
   -> all processes see the change on next access
```

## Test suite

| Test | What it validates |
|------|------------------|
| `cache_range` | `_dyld_get_shared_cache_range` returns valid base + size |
| `runtime_init` | Library initializes in runtime-only mode (or full mode with kRW) |
| `cache_header` | Reads `dyld_v1  arm64e` magic from cache header |
| `runtime_read_verify` | `dsc_kwrite_read` matches direct memory read |
| `dladdr_in_cache` | PAC-stripped dlsym addresses fall within cache range |
| `resolve_uicolor` | Resolves `_OBJC_CLASS_$_UIColor` vmaddr + file offset |
| `resolve_uiapplication` | Resolves `_OBJC_CLASS_$_UIApplication` vmaddr + file offset |
| `read_at_symbol` | Reads raw bytes at a resolved symbol's offset |
| `make_writable` | Validates write-path gating (sandbox / kRW checks) |

## Building

```bash
./scripts/build_ipa.sh
```

Requires Xcode + a signing identity (p12 + mobileprovision).
Builds a fat arm64/arm64e binary with custom entitlements.

## Primitives from lara-f2

| Primitive | Source | Purpose |
|-----------|--------|---------|
| `patchentryprot` | `vfs.m:406` | kwrite vm_map_entry flags |
| `gettask` | `vfs.m:379` | Get task struct for vm_map lookup |
| `findvmmap` | `vfs.m:340` | Find our vm_map |
| `findvmmapentry` | `vfs.m:350` | Find vm_map_entry for mmap'd address |
| `ds_kwrite32` | `krw_bridge.h:61` | Kernel write primitive |

## What can be patched

- **UIColor class IMPs** - `+[UIColor systemBlueColor]`, `+[UIColor labelColor]`, etc.
- **CoreUI constants** - Compiled asset catalog lookup tables, style constants
- **Status bar styles** - `_UIStatusBarStyle` constants, foreground styles
- **NOT via shared cache** - Named colors from `.car` files (heap-allocated at runtime, use VFS overwrite instead)

## Risk

Writing the wrong offset corrupts **every process** on the device. Changes persist
until reboot (in-memory page cache only, sealed system volume is not modified).
Always resolve addresses at runtime via `dsc_resolve_symbol`.

## License

GPL-3.0
