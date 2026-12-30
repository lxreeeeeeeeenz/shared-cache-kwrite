# shared-cache-kwrite

System-wide tweak injection via dyld shared cache page-cache write.
Uses the `patchentryprot` + `mmap(MAP_SHARED)` technique from [lara-f2](https://github.com/Eld3rly/lara-f2)
to make file-backed shared cache pages writable, then `memcpy` to patch
UIKit/CoreUI/system framework data in-place — affecting **every process**
that maps the same pages, with no restart needed.

## Why

RemoteCall-based tweaks only affect the target process (SpringBoard).
VFS `.car` file overwrites affect all apps but need an app restart to reload.
Shared cache kwrite is the only path that gives **instant, global, no-restart**
system-wide changes — because every process maps the same physical pages
from the dyld shared cache.

## How it works

```
1. _dyld_get_shared_cache_range(&size)   // already in RemoteCall.m:36
   → get the shared cache base address and length in our address space

2. mmap(cache_file, MAP_SHARED, PROT_READ)
   → map the cache file into our address space (shared with all processes)

3. patchentryprot(vm_map_entry, PROT_READ|PROT_WRITE)
   → kwrite to the vm_map_entry's protection flags via kernel R/W
   → makes our mapping writable without changing other processes' mappings
   → BUT the underlying page-cache pages ARE shared

4. memcpy(target_offset, new_data, size)
   → write directly to the page cache backing store
   → all processes that have the same pages mapped see the change
   → takes effect on next access (no flush needed for UBC pages)
```

This is the same technique `vfs_overwritefile()` uses for `.car` file patching —
but applied to the shared cache binary itself.

## What can be patched

### UIColor class method IMPs
`+[UIColor systemBlueColor]`, `+[UIColor labelColor]`, `+[UIColor systemBackgroundColor]`
etc. live as method implementations in the shared cache. Patching the IMP's
return instruction to load a different color constant changes the color for
every caller in every process.

### CoreUI framework constants
Compiled asset catalog lookup tables, default style constants, appearance
mode selectors. These are framework-level data, not per-app.

### Status bar rendering
`_UIStatusBarStyle` constants, `STUIStatusBarForegroundStyle` defaults.
Patching these changes status bar appearance globally.

### NOT patchable via shared cache
Named colors from `.car` files — these are loaded into **heap-allocated**
`CUICatalog` caches at runtime, not read directly from the shared cache.
For those, the VFS `.car` overwrite + app-kill path is correct
(see [PR #10 on Eld3rly/lara-f2](https://github.com/Eld3rly/lara-f2/pull/10)).

## Offset resolution

The [choma](https://github.com/nicklausw/choma) library (bundled in lara-f2 at `lara/lib/choma/`)
provides full shared cache parsing:

| API | Purpose |
|-----|---------|
| `dsc_init_from_path(path)` | Open and parse the cache |
| `dsc_lookup_image_by_path(dsc, "/System/Library/Frameworks/UIKit.framework/UIKit")` | Find a framework in the cache |
| `dsc_image_enumerate_symbols(dsc, image, ^(name, type, vmaddr, stop))` | Find any symbol by name |
| `dsc_lookup_mapping(dsc, vmaddr, size)` | Resolve vmaddr to mapping |
| `dsc_find_buffer(dsc, vmaddr, size)` | Get a pointer to data at vmaddr |
| `dsc_enumerate_chained_fixups(dsc, ^(pointer, stop))` | Walk pointer fixups |

Combined with lara-f2's offset profiles (which carry kernel struct offsets
for `vm_map_entry`, `vnode`, `proc`, etc.), we have everything needed to:

1. Parse the on-disk shared cache
2. Find the target symbol/data
3. Calculate the file offset
4. Apply `patchentryprot` + write

### Cache slide

The shared cache is loaded at a randomized slide per boot.
`rc_term_local_cache_slide()` in `RemoteCall.m:1125` already computes the
local slide via `dladdr` on a known shared-cache function. The delta between
local and target process slide is tracked in `cacheSlideDelta` (line 1190).
For our use case (patching the file backing, not a specific process's VA),
we work with **file offsets** from the `dsc_` APIs — no slide needed.

## Primitives needed from lara-f2

| Primitive | Source | Purpose |
|-----------|--------|---------|
| `patchentryprot(entry, prot, maxprot)` | `vfs.m:406` | kwrite vm_map_entry flags to make mapping writable |
| `gettask()` | `vfs.m:379` | Get our task struct for vm_map lookup |
| `findvmmap(task)` | `vfs.m:340` | Find our vm_map |
| `findvmmapentry(vm_map, uaddr)` | `vfs.m:350` | Find the vm_map_entry for our mmap'd address |
| `ds_kwrite32(addr, value)` | `krw_bridge.h:61` | Kernel write (used by patchentryprot) |
| `_dyld_get_shared_cache_range(&size)` | `RemoteCall.m:36` | Get shared cache base |

All exist and are battle-tested in lara-f2's VFS overwrite path.

## Status

**Research phase.** This repo documents the approach and will contain
proof-of-concept code for specific patches as they're developed.

See also:
- [Eld3rly/lara-f2 PR #10](https://github.com/Eld3rly/lara-f2/pull/10) — cross-app tweak visibility RFC + jinsb integration
- [34306/jinsb](https://github.com/34306/jinsb) — JS tweak engine
- [lara-f2 VFS overwrite](https://github.com/Eld3rly/lara-f2) — the `patchentryprot` technique origin

## Risk

Writing the wrong offset in the shared cache corrupts **every process** on the
device. A bad write can panic the kernel or force a reboot. Changes persist
until reboot (the system volume is sealed, so the on-disk cache is not modified —
only the in-memory page cache is affected).

Always validate target addresses before writing. Use `dsc_image_enumerate_symbols`
to resolve at runtime rather than hardcoding offsets.

## License

GPL-3.0 — matches lara-f2 and jinsb.
