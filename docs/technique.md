# Technique: patchentryprot + MAP_SHARED page-cache write

## Background

On iOS, the dyld shared cache (`/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64e`)
is mapped into every process from the same physical pages via the Unified Buffer Cache (UBC).
The system volume is sealed (SSV), so the on-disk file cannot be modified — but the in-memory
page cache CAN be patched if you can make the mapping writable.

## The patchentryprot technique

This is how lara-f2's `vfs_overwritefile()` works for `.car` files, and it
applies identically to the shared cache:

### Step 1: mmap the target file MAP_SHARED

```c
int fd = open("/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64e", O_RDONLY);
off_t file_size = lseek(fd, 0, SEEK_END);
char *mapped = mmap((void *)0x100000000ULL, file_size,
                    PROT_READ, MAP_SHARED, fd, 0);
```

`MAP_SHARED` is critical — `MAP_PRIVATE` would give us a copy-on-write page
that only affects our process. `MAP_SHARED` maps the same UBC page that
backs the file for all processes.

### Step 2: Find the vm_map_entry

```c
uint64_t task = gettask();                              // our task struct
uint64_t vm_map = findvmmap(task);                      // our vm_map
uint64_t entry = findvmmapentry(vm_map, (uint64_t)mapped);  // the entry
```

### Step 3: Patch protection flags via kwrite

```c
// patchentryprot reads the entry's flags, clears the prot/maxprot bits,
// and writes new ones via ds_kwrite32
patchentryprot(entry, PROT_READ | PROT_WRITE, PROT_READ | PROT_WRITE);
```

This modifies the vm_map_entry's `flags` field in kernel memory:
- Bits 4-6: `prot` (current protection)
- Bits 8-11: `maxprot` (maximum protection)

After this kwrite, our `mmap`'d region is writable — but it's still backed
by the same shared UBC pages.

### Step 4: Write to the shared pages

```c
// This write hits the page cache backing store, shared with all processes
memcpy(mapped + target_offset, new_data, size);
```

The write goes to the **page cache**, not to disk (SSV prevents disk writes).
Any process that subsequently accesses the same page sees the new data.
Processes that already have the page in their TLB may need a context switch
or page fault to pick up the change — but in practice, shared cache pages
are accessed frequently enough that changes propagate within milliseconds.

### Step 5: Cleanup

```c
munmap(mapped, file_size);
close(fd);
```

The page cache retains the patched data until reboot.

## Why this works for the shared cache specifically

1. **Same physical pages**: All processes map the shared cache from the same
   file-backed UBC pages. A write to those pages is visible everywhere.

2. **No SSV violation**: We modify in-memory pages, not the on-disk file.
   The cryptographic seal is on the disk image, not on page-cache contents.

3. **Survives process restarts**: When a killed app relaunches and maps the
   shared cache, it gets the same (patched) UBC pages. The patch persists
   until reboot.

4. **No per-process work**: Unlike RemoteCall (which needs a session per process)
   or file-overwrite + kill (which needs app restart), a shared cache write
   is one operation that affects everything.

## Finding targets with choma

The `choma` library provides shared cache parsing:

```c
// Open the cache
DyldSharedCache *dsc = dsc_init_from_path(
    "/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64e");

// Find UIKit
DyldSharedCacheImage *image = NULL;
MachO *macho = dsc_lookup_macho_by_path(dsc,
    "/System/Library/Frameworks/UIKit.framework/UIKit", &image);

// Find +[UIColor systemBlueColor] IMP
__block uint64_t target_vmaddr = 0;
dsc_image_enumerate_symbols(dsc, image, ^(const char *name, uint8_t type,
                                          uint64_t vmaddr, bool *stop) {
    if (strcmp(name, "+[UIColor systemBlueColor]") == 0) {
        target_vmaddr = vmaddr;
        *stop = true;
    }
});

// Convert vmaddr to file offset
DyldSharedCacheFile *file = NULL;
uint64_t fileoff = dsc_vmaddr_to_fileoff(dsc, target_vmaddr, &file);
// Now: mapped + fileoff is the IMP in our mmap'd region
```

## Target categories

### Category 1: Method IMP patching (UIColor class methods)

Replace a color method's IMP to return a different constant.
The IMP is a function pointer in `__objc_const` — patch the method list
entry to point at a different IMP, or patch the first few instructions
of the IMP to load a different immediate.

**Complexity**: need to understand ARM64 instruction encoding for the
color-loading sequence. Typically:
```asm
adrp  x0, page_of_color_constant
ldr   x0, [x0, #offset]
ret
```
Patching the `ldr` offset or replacing with `movz`/`movk` for an inline color.

### Category 2: Constant data patching (style tables)

CoreUI and UIKit store style/appearance constants in `__DATA_CONST` segments.
If a color is stored as a 4-float RGBA tuple in a constant section, patching
those 16 bytes changes the color everywhere.

**Complexity**: lower than IMP patching. Find the constant via symbol
enumeration, patch the floats.

### Category 3: Selector/class metadata

Redirect a selector to a different IMP by patching the objc method list.
This is essentially method swizzling at the shared-cache level — it
affects every process without needing in-process injection.

**Complexity**: high. Need to understand the objc method list format in
the shared cache (which uses relative method selectors on arm64e).

## Comparison with other approaches

| Approach | Scope | Latency | Restart needed | Risk |
|----------|-------|---------|----------------|------|
| VFS `.car` overwrite | All apps | Delayed | Yes (app restart) | Low |
| Shared cache kwrite | All processes | Instant | No | High |
| Multi-process RemoteCall | Per-app | ~200ms per app | No | Medium |
| Real status bar injection | Status bar only | Instant | No | Low |
