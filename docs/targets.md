# Patch Targets

Catalog of shared cache locations that could be patched for system-wide effects.

## UIColor class methods

These return singleton `UIColor` objects. The IMPs live in the UIKit image
in the shared cache.

| Method | Effect | Notes |
|--------|--------|-------|
| `+[UIColor systemBackgroundColor]` | App background color | Most visible change |
| `+[UIColor labelColor]` | Primary text color | |
| `+[UIColor secondaryLabelColor]` | Secondary text | |
| `+[UIColor systemBlueColor]` | Tint / accent color | Links, buttons, selections |
| `+[UIColor systemRedColor]` | Destructive actions | |
| `+[UIColor separatorColor]` | Table/list separators | |
| `+[UIColor systemGroupedBackgroundColor]` | Settings-style grouped background | |

### Resolution path

```
dsc_lookup_macho_by_path(dsc, ".../UIKit.framework/UIKit", &image)
  → dsc_image_enumerate_symbols(dsc, image, ^(name, type, vmaddr, stop) { ... })
    → find "+[UIColor systemBlueColor]"
    → vmaddr is the IMP address in the cache
    → dsc_vmaddr_to_fileoff(dsc, vmaddr, &file) gives the file offset
    → mapped + fileoff = writable pointer to the IMP
```

### What the IMP looks like (arm64e)

Typical UIColor class method IMP pattern:
```
; +[UIColor systemBlueColor]
adrp   x8, _kSystemBlueColor@PAGE
ldr    x0, [x8, _kSystemBlueColor@PAGEOFF]
cbz    x0, _create_and_cache
ret

_create_and_cache:
; ... allocates UIColor, caches in global, returns
```

**Patch option A**: Change the `adrp`+`ldr` to point at a different cached color.
**Patch option B**: Replace the first instruction with a branch to a different
color method's IMP (e.g., redirect `systemBlueColor` → `systemRedColor`).
**Patch option C**: Patch the cached color object's RGBA data directly
(the `_kSystemBlueColor` global in `__DATA_CONST`).

## Status bar style constants

| Symbol | Effect |
|--------|--------|
| `_UIStatusBarStyleDefault` | Default status bar appearance |
| `_UIStatusBarStyleLightContent` | Light content style |
| `_STUIStatusBarForegroundStyleDefault` | iOS 17+ status bar foreground |

## CoreUI constants

| Symbol | Effect |
|--------|--------|
| `_CUISystemAppearanceLight` | Light mode system appearance |
| `_CUISystemAppearanceDark` | Dark mode system appearance |
| Various `_CUI*` color tables | Named color defaults |

Note: Most named colors from `.car` files go through `CUICatalog` heap
lookups, not direct shared-cache constants. The `.car` overwrite + kill
path is better for those.

## Offset infrastructure from lara-f2

lara-f2's offset profiles (JSON files in `offsets/`) carry:

- `vm_map_entry` struct layout (for `patchentryprot`)
- `task` struct layout (for `gettask`)
- `vnode` struct layout (for VFS operations)
- `proc` struct layout
- Kernel base address

The kernel struct offsets are what we need for `patchentryprot`.
The shared cache symbol resolution is done entirely in userland via
`choma` — no kernel offsets needed for that part.

### Per-build considerations

The shared cache is rebuilt per iOS build. Symbol addresses (vmaddrs)
change between builds. Always resolve at runtime via `dsc_image_enumerate_symbols`
rather than hardcoding. The `choma` APIs handle this.

The kernel struct offsets for `vm_map_entry` are also per-build but are
already carried in lara-f2's offset profiles. If integrating with lara,
those offsets are available. For standalone use, the offsets would need
to be sourced independently.

## TODO

- [ ] PoC: resolve `+[UIColor systemBlueColor]` IMP address at runtime
- [ ] PoC: dump the first 16 bytes of the IMP to understand the instruction sequence
- [ ] PoC: find the `_kSystemBlueColor` global data address
- [ ] PoC: patch a color constant and verify it takes effect in another app
- [ ] Document the arm64e instruction encoding for color-loading sequences
- [ ] Build a safe "patch + verify + rollback" wrapper
