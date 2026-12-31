# SPTM vs Shared Cache Global Writes — Research Findings

## Overview

SPTM (Secure Page Table Monitor) on iOS 27 enforces read-only protections on shared cache physical pages at the hardware level. This prevents all CPU-based global write paths.

## Approaches Tested

### 1. `needs_copy` Flag Clearing

**Theory:** Clear bit 2 (0x04) of `vm_map_entry.flags` at offset 0x38 to prevent copy-on-write. Writes would go to the shared backing page instead of a private copy.

**Implementation:** `vfs_dsc_patch_prot_global()` in vfs.m — walks the VM map entries for the shared cache region and clears the needs_copy flag.

**Result:** Kernel panic. The VM layer independently rejects writes to entries that shouldn't be writable, regardless of the needs_copy flag state.

### 2. Physmap Writes (VA → PA → Kernel VA → kwrite32)

**Theory:** Walk the user VA page tables to get the physical address backing a shared cache page, translate to the kernel physmap VA via `krw_ptov()`, then write through `kwrite32()`. This bypasses the entire VM layer.

**Implementation:**
```
user VA → page table walk (L0→L1→L2→L3) → physical address
physical address → krw_ptov() → kernel physmap VA
kernel physmap VA → kwrite32()
```

**Result:** Kernel panic.
- Panic: `"Unexpected fault in kernel physical aperture"`
- ESR: `0x9600004f` — Data abort, write, permission fault at level 3
- FAR: `0xfffffdf1f3b405c8` — kernel physical aperture address
- SPTM version: `SPTM-820.40.24`

**Root cause:** SPTM marks shared cache physical pages as **read-only in the kernel physmap L3 PTEs**. The CPU cannot write to them through any virtual address, including the kernel's own physmap. This is enforced by the hardware page table permissions that SPTM controls.

### 3. MAP_SHARED File Open

**Theory:** Open the shared cache file with `O_RDONLY` and `mmap(MAP_SHARED)` to get a mapping backed by the same physical pages as other processes.

**Result:** Sandbox blocks `open()` on the shared cache file path (`/System/Cryptexes/OS/System/Library/dyld/dyld_shared_cache_arm64e`). Even with VFS-based sandbox escape, the file open is denied.

## Conclusions

1. **SPTM is the wall.** It controls the page table permissions for shared cache pages at a level below the kernel. No kernel read/write primitive can bypass it because SPTM owns the PTEs.

2. **Local COW writes work.** `vfs_dsc_patch_prot()` (without the global flag) successfully makes the calling process's private COW copy writable. Changes are visible only in the calling process.

3. **Global shared cache patching on iOS 27 requires a SPTM bypass.** No known SPTM bypass exists on SPTM-820.40.24 (iPhone 17 Pro Max, iOS 27.2.1).

## Alternative: Per-App RemoteCall Injection

Instead of patching the shared cache globally, the viable approach is **per-app RemoteCall injection**:

1. Create a temporary RemoteCall session into each running UIKit app
2. Apply CAFilter colorMatrix to status bar view layers
3. Release the RemoteCall session — the 0.4s timer continues independently

This reuses the existing `status_bar_apply_colors()` function which is fully process-agnostic. It's more stable (no kernel panics, no SPTM interaction) and achieves the same end result — custom status bar colors in every app.

## Device Info

- iPhone 17 Pro Max (iPhone18,2)
- iOS 27.2.1 (24B156)
- SPTM-820.40.24
- ARM64e, 16KB page granule
