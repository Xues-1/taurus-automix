#import <dlfcn.h>
#if __has_feature(ptrauth_calls)
#import <ptrauth.h>
#endif
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <stdatomic.h>
#import <os/lock.h>
#import <stdlib.h>
#import <string.h>
#import "SGRebind.h"
#import "SGLog.h"

static os_unfair_lock importLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock spotifyImageLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSValue *, NSValue *> *importSuccessors;

static BOOL importChainContains(void *head, void *replacement) {
    while (head) {
        if (head == replacement) return YES;
        head = [importSuccessors[[NSValue valueWithPointer:head]] pointerValue];
    }
    return NO;
}

// The slide from the image's own __TEXT, so it cannot come from a different dyld index than the header.
static BOOL imageSlide(const struct mach_header_64 *header, intptr_t *slide) {
    const struct load_command *command = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const struct load_command *)((const char *)command + command->cmdsize)) {
        if (command->cmd != LC_SEGMENT_64 || strcmp(((const struct segment_command_64 *)command)->segname, SEG_TEXT) != 0) continue;
        *slide = (intptr_t)header - (intptr_t)((const struct segment_command_64 *)command)->vmaddr;
        return YES;
    }
    return NO;
}

static const char *imageBaseName(const char *path) {
    const char *slash = path ? strrchr(path, '/') : NULL;
    return slash ? slash + 1 : NULL;
}

// Spotify's binary: the image named Spotify (a dylib under LiveContainer), else the one named as the
// bundle's executable (a normal install whose executable was renamed).
// Cache only a definitive preferred "Spotify" match so a miss or early host-executable fallback
// never freezes before Spotify loads.
static const struct mach_header_64 *spotifyImage(intptr_t *slide) {
    static const struct mach_header_64 *cachedHeader;
    static intptr_t cachedSlide;
    static const struct mach_header_64 *loggedHeader;
    static BOOL loggedMiss;

    os_unfair_lock_lock(&spotifyImageLock);
    if (cachedHeader) {
        *slide = cachedSlide;
        const struct mach_header_64 *header = cachedHeader;
        os_unfair_lock_unlock(&spotifyImageLock);
        return header;
    }
    os_unfair_lock_unlock(&spotifyImageLock);

    NSString *executable = NSBundle.mainBundle.infoDictionary[@"CFBundleExecutable"];
    const char *fallbackName = executable.UTF8String;
    if (fallbackName && strcmp(fallbackName, "Spotify") == 0) fallbackName = NULL;

    os_unfair_lock_lock(&spotifyImageLock);
    if (cachedHeader) {
        *slide = cachedSlide;
        const struct mach_header_64 *header = cachedHeader;
        os_unfair_lock_unlock(&spotifyImageLock);
        return header;
    }
    const struct mach_header_64 *fallbackHeader = NULL;
    intptr_t fallbackSlide = 0;
    const char *fallbackPath = NULL;
    BOOL shifted = NO;
    for (int attempt = 0; attempt < 4; attempt++) {
        fallbackHeader = NULL;
        fallbackSlide = 0;
        fallbackPath = NULL;
        shifted = NO;
        uint32_t count = _dyld_image_count();
        for (uint32_t i = 0; i < count; i++) {
            const struct mach_header *header = _dyld_get_image_header(i);
            const char *name = _dyld_get_image_name(i);
            const char *base = imageBaseName(name);
            if (!header || !base) continue;
            BOOL isSpotify = strcmp(base, "Spotify") == 0;
            BOOL isFallback = !isSpotify && fallbackName && !fallbackHeader && strcmp(base, fallbackName) == 0;
            if (!isSpotify && !isFallback) continue;

            // Verify (name, header, slide) stayed at index i across dyld calls so an image unload
            // cannot pair another image's header with Spotify's name.
            intptr_t dyldSlide = _dyld_get_image_vmaddr_slide(i);
            const char *nameAfter = _dyld_get_image_name(i);
            const struct mach_header *headerAfter = _dyld_get_image_header(i);
            intptr_t slideAfter = _dyld_get_image_vmaddr_slide(i);
            if (!nameAfter || header != headerAfter || dyldSlide != slideAfter || strcmp(name, nameAfter) != 0) {
                shifted = YES;
                break;
            }
            if (header->magic != MH_MAGIC_64) continue;
            intptr_t foundSlide = 0;
            if (!imageSlide((const struct mach_header_64 *)header, &foundSlide)) continue;
            if (foundSlide != dyldSlide) {
                shifted = YES;
                break;
            }
            Dl_info info = {0};
            if (dladdr(header, &info) != 0 && info.dli_fbase == (const void *)header && info.dli_fname) {
                const char *dlBase = imageBaseName(info.dli_fname);
                const char *expected = isSpotify ? "Spotify" : fallbackName;
                if (!dlBase || strcmp(dlBase, expected) != 0) {
                    shifted = YES;
                    break;
                }
            }
            const char *finalName = _dyld_get_image_name(i);
            if (_dyld_get_image_header(i) != header ||
                _dyld_get_image_vmaddr_slide(i) != dyldSlide ||
                !finalName || strcmp(name, finalName) != 0) {
                shifted = YES;
                break;
            }
            if (isSpotify) {
                cachedHeader = (const struct mach_header_64 *)header;
                cachedSlide = foundSlide;
                *slide = foundSlide;
                const char *logPath = loggedHeader != cachedHeader ? name : NULL;
                loggedHeader = cachedHeader;
                os_unfair_lock_unlock(&spotifyImageLock);
                if (logPath) SGLog(@"rebind: Spotify's binary is %s", logPath);
                return cachedHeader;
            }
            fallbackHeader = (const struct mach_header_64 *)header;
            fallbackSlide = foundSlide;
            fallbackPath = name;
        }
        if (!shifted) break;
    }
    if (!shifted && fallbackHeader) {
        *slide = fallbackSlide;
        const char *logPath = loggedHeader != fallbackHeader ? fallbackPath : NULL;
        loggedHeader = fallbackHeader;
        os_unfair_lock_unlock(&spotifyImageLock);
        if (logPath) SGLog(@"rebind: Spotify's binary is %s", logPath);
        return fallbackHeader;
    }
    BOOL logMiss = !loggedMiss && !loggedHeader;
    loggedMiss = YES;
    os_unfair_lock_unlock(&spotifyImageLock);
    if (logMiss) SGLog(@"rebind: no image named Spotify or %@ is loaded, nothing is rebound", executable);
    return NULL;
}

static NSString *protectionOf(vm_address_t address) {
    vm_address_t region = address;
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t result = vm_region_64(mach_task_self(), &region, &size, VM_REGION_BASIC_INFO_64,
                                       (vm_region_info_t)&info, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (result != KERN_SUCCESS) return @"unknown";
    if (region > address) return @"unmapped";
    return [NSString stringWithFormat:@"now %d, at most %d, shared %d", info.protection, info.max_protection, info.shared];
}

// Never remap a refused page: replacing the mapping can unmap Spotify's imports and kill launch.
// A page dyld made read only after binding is copied and made read only again.
static BOOL writeSlot(void **slot, void *value, BOOL readOnly) {
    vm_size_t page = vm_page_size;
    vm_address_t start = (vm_address_t)slot & ~(page - 1);
    kern_return_t result = vm_protect(mach_task_self(), start, page, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    // A page an earlier slot already copied refuses a second copy; it only needs to be writable again.
    if (result == KERN_PROTECTION_FAILURE) {
        kern_return_t retry = vm_protect(mach_task_self(), start, page, FALSE, VM_PROT_READ | VM_PROT_WRITE);
        if (retry == KERN_SUCCESS) result = KERN_SUCCESS;
    }
    if (result != KERN_SUCCESS) {
        static atomic_uint logged;
        if (atomic_fetch_add_explicit(&logged, 1, memory_order_relaxed) < 3)
            SGLog(@"rebind: vm_protect failed (%d), the page %@", result, protectionOf(start));
        return NO;
    }
    *slot = value;
    if (readOnly) vm_protect(mach_task_self(), start, page, FALSE, VM_PROT_READ);
    return YES;
}

typedef struct {
    const char *symbol;
    void *replacement;
    void **original;
    SGImportSlots *stats;
    void *resolved;
} SGRebindSpec;

static BOOL rebindImageBatch(const struct mach_header_64 *header, intptr_t slide,
                             const SGRebindSpec *specs, size_t count) {
    for (size_t j = 0; j < count; j++) {
        if (specs[j].stats) *specs[j].stats = (SGImportSlots){0};
    }
    if (!header || !specs || count == 0) return NO;

    BOOL plainArm64 = header->cputype == CPU_TYPE_ARM64 &&
                      (header->cpusubtype & ~CPU_SUBTYPE_MASK) == CPU_SUBTYPE_ARM64_ALL;
    BOOL anyEligible = NO;
    for (size_t j = 0; j < count; j++) {
        // A resolved address alone says nothing about an arm64e slot's authentication schema.
        // The three IPA executables that import Encore all use the plain arm64 ABI.
        if (!specs[j].resolved || plainArm64) { anyEligible = YES; break; }
    }
    if (!anyEligible) return NO;

    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;
    const struct load_command *command = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const struct load_command *)((const char *)command + command->cmdsize)) {
        if (command->cmd == LC_SEGMENT_64 && strcmp(((const struct segment_command_64 *)command)->segname, SEG_LINKEDIT) == 0) {
            linkedit = (const struct segment_command_64 *)command;
        } else if (command->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)command;
        } else if (command->cmd == LC_DYSYMTAB) {
            dysymtab = (const struct dysymtab_command *)command;
        }
    }
    if (!linkedit || !symtab || !dysymtab) return NO;

    uint32_t stackWanted[16];
    BOOL stackUnbound[16];
    uint32_t *wanted = count <= 16 ? stackWanted : malloc(count * sizeof(*wanted));
    BOOL *unbound = count <= 16 ? stackUnbound : calloc(count, sizeof(*unbound));
    if (!wanted || !unbound) {
        if (wanted != stackWanted) free(wanted);
        if (unbound != stackUnbound) free(unbound);
        return NO;
    }

    size_t remaining = 0;
    BOOL hasResolved = NO;
    for (size_t j = 0; j < count; j++) {
        wanted[j] = UINT32_MAX;
        unbound[j] = NO;
        if (specs[j].resolved && !plainArm64) continue;
        if (specs[j].stats) specs[j].stats->inspected = YES;
        if (specs[j].resolved) hasResolved = YES;
        if (specs[j].symbol) remaining++;
    }

    uintptr_t base = (uintptr_t)slide + (uintptr_t)(linkedit->vmaddr - linkedit->fileoff);
    const struct nlist_64 *symbols = (const struct nlist_64 *)(base + symtab->symoff);
    const char *strings = (const char *)(base + symtab->stroff);
    const uint32_t *indirect = (const uint32_t *)(base + dysymtab->indirectsymoff);

    // Resolve every batch symbol's undefined-table index in one pass over the symtab.
    uint64_t undefLimit = (uint64_t)dysymtab->iundefsym + dysymtab->nundefsym;
    uint32_t undefEnd = undefLimit > symtab->nsyms ? symtab->nsyms : (uint32_t)undefLimit;
    for (uint32_t i = dysymtab->iundefsym; remaining > 0 && i < undefEnd; i++) {
        uint32_t offset = symbols[i].n_un.n_strx;
        if (offset >= symtab->strsize) continue;
        const char *name = strings + offset;
        if (name[0] != '_') continue;
        for (size_t j = 0; j < count; j++) {
            if (wanted[j] != UINT32_MAX || !specs[j].symbol) continue;
            if (specs[j].resolved && !plainArm64) continue;
            if (strcmp(name + 1, specs[j].symbol) == 0) {
                wanted[j] = i;
                remaining--;
            }
        }
    }

    BOOL anyActive = hasResolved;
    for (size_t j = 0; !anyActive && j < count; j++) {
        if (wanted[j] != UINT32_MAX) anyActive = YES;
    }

    BOOL rebound = NO;
    if (anyActive) {
        command = (const struct load_command *)(header + 1);
        for (uint32_t i = 0; i < header->ncmds; i++, command = (const struct load_command *)((const char *)command + command->cmdsize)) {
            if (command->cmd != LC_SEGMENT_64) continue;
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            BOOL readOnly = strcmp(segment->segname, "__DATA_CONST") == 0 || strcmp(segment->segname, "__AUTH_CONST") == 0;
            const struct section_64 *section = (const struct section_64 *)(segment + 1);
            for (uint32_t s = 0; s < segment->nsects; s++, section++) {
                uint32_t type = section->flags & SECTION_TYPE;
                if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
                BOOL resolvedSection = hasResolved && type == S_NON_LAZY_SYMBOL_POINTERS &&
                                       strcmp(section->sectname, "__got") == 0 &&
                                       (strcmp(segment->segname, SEG_DATA) == 0 ||
                                        strcmp(segment->segname, "__DATA_CONST") == 0);
                void **slots = (void **)((uintptr_t)slide + section->addr);
                uint64_t slotCount = section->size / sizeof(void *);
                for (uint64_t k = 0; k < slotCount; k++) {
                    uint64_t entry = (uint64_t)section->reserved1 + k;
                    if (entry >= dysymtab->nindirectsyms) continue;
                    uint32_t index = indirect[entry];
                    for (size_t j = 0; j < count; j++) {
                        void *resolved = specs[j].resolved;
                        if (resolved && (!plainArm64 || !resolvedSection)) continue;
                        BOOL named = wanted[j] != UINT32_MAX && index == wanted[j];
                        BOOL stripped = resolved && index == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS);
                        if ((!named && !stripped) || (resolved && slots[k] != resolved)) continue;
                        SGImportSlots *stats = specs[j].stats;
                        void **original = specs[j].original;
                        void *replacement = specs[j].replacement;
                        if (stats) stats->expected++;
                        if (importChainContains(slots[k], replacement)) {
                            if (stats) stats->installed++;
                            continue;
                        }
                        void *held = slots[k];
                        // Bit 63 marks a chained-fixup bind dyld has not applied; it would overwrite the slot later.
                        if ((uintptr_t)held >> 63) {
                            unbound[j] = YES;
                            if (stats) stats->deferred++;
                            continue;
                        }
                        if (stats && original && *original && *original != held) continue;
                        BOOL captured = original && !*original;
                        if (captured) *original = held;
                        if (!writeSlot(&slots[k], replacement, readOnly)) {
                            if (captured) *original = NULL;
                            continue;
                        }
                        if (original && *original) {
                            if (!importSuccessors) importSuccessors = [NSMutableDictionary dictionary];
                            importSuccessors[[NSValue valueWithPointer:replacement]] = [NSValue valueWithPointer:*original];
                        }
                        if (stats) stats->installed++;
                        rebound = YES;
                    }
                }
            }
        }
        for (size_t j = 0; j < count; j++) {
            if (unbound[j]) SGLog(@"rebind: %s is not bound yet, left as it is", specs[j].symbol);
        }
    }

    if (wanted != stackWanted) free(wanted);
    if (unbound != stackUnbound) free(unbound);
    return rebound;
}

static BOOL rebindImage(const struct mach_header_64 *header, intptr_t slide,
                        const char *symbol, void *replacement, void **original, SGImportSlots *stats, void *resolved) {
    SGRebindSpec spec = {
        .symbol = symbol,
        .replacement = replacement,
        .original = original,
        .stats = stats,
        .resolved = resolved,
    };
    return rebindImageBatch(header, slide, &spec, 1);
}

BOOL SGRebindImport(const char *symbol, void *replacement, void **original) {
    os_unfair_lock_lock(&importLock);
    intptr_t slide = 0;
    const struct mach_header_64 *header = spotifyImage(&slide);
    BOOL rebound = rebindImage(header, slide, symbol, replacement, original, NULL, NULL);
    os_unfair_lock_unlock(&importLock);
    return rebound;
}

BOOL SGRebindResolvedImport(const char *symbol, void *replacement, void **original) {
#if __has_feature(ptrauth_calls)
    // This installer passes plain arm64 function addresses, including its call-through.
    return NO;
#else
    void *resolved = dlsym(RTLD_DEFAULT, symbol);
    if (!resolved) return NO;
    os_unfair_lock_lock(&importLock);
    intptr_t slide = 0;
    const struct mach_header_64 *header = spotifyImage(&slide);
    SGImportSlots slots = {0};
    BOOL rebound = rebindImage(header, slide, symbol, replacement, original, &slots, resolved);
    os_unfair_lock_unlock(&importLock);
    return rebound;
#endif
}

SGImportSlots SGRebindImageImport(const struct mach_header_64 *header, intptr_t slide,
                                 const char *symbol, void *replacement, void **original) {
    os_unfair_lock_lock(&importLock);
    SGImportSlots slots = {0};
    rebindImage(header, slide, symbol, replacement, original, &slots, NULL);
    os_unfair_lock_unlock(&importLock);
    return slots;
}

void SGRebindImageImports(const struct mach_header_64 *header, intptr_t slide,
                          SGImportRebind *rebinds, size_t count) {
    if (!rebinds || count == 0) return;
    SGRebindSpec stackSpecs[16];
    SGRebindSpec *specs = count <= 16 ? stackSpecs : malloc(count * sizeof(*specs));
    if (!specs) {
        for (size_t j = 0; j < count; j++) rebinds[j].slots = (SGImportSlots){0};
        return;
    }
    for (size_t j = 0; j < count; j++) {
        specs[j] = (SGRebindSpec){
            .symbol = rebinds[j].symbol,
            .replacement = rebinds[j].replacement,
            .original = rebinds[j].original,
            .stats = &rebinds[j].slots,
            .resolved = NULL,
        };
    }
    os_unfair_lock_lock(&importLock);
    rebindImageBatch(header, slide, specs, count);
    os_unfair_lock_unlock(&importLock);
    if (specs != stackSpecs) free(specs);
}

#pragma mark - the jailbreak's hooker

typedef void (*SGMSHookFunction)(void *symbol, void *replacement, void **original);
static uintptr_t spotifyTextStart, spotifyTextEnd;

static SGMSHookFunction hooker(void) {
    static SGMSHookFunction found;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *paths[] = {"/var/jb/usr/lib/libellekit.dylib", "/var/jb/usr/lib/libsubstrate.dylib",
                               "/usr/lib/libellekit.dylib", "/usr/lib/libsubstrate.dylib"};
        for (size_t i = 0; !found && i < sizeof paths / sizeof *paths; i++) {
            void *handle = dlopen(paths[i], RTLD_NOW);
            if (handle) {
                found = (SGMSHookFunction)dlsym(handle, "MSHookFunction");
                if (!found) dlclose(handle);
            }
        }
        if (!found) found = (SGMSHookFunction)dlsym(RTLD_DEFAULT, "MSHookFunction");
        SGLog(@"rebind: MSHookFunction %@", found ? @"is there" : @"is not there");
    });
    return found;
}

static NSString *canonicalHookPath(NSString *path) {
    path = path.stringByResolvingSymlinksInPath.stringByStandardizingPath;
    // dyld and NSBundle can spell the same container with different /private prefixes.
    if ([path hasPrefix:@"/private/var/"] || [path isEqualToString:@"/private/var"])
        path = [path substringFromIndex:@"/private".length];
    return path;
}

BOOL SGJailbroken(void) {
    static BOOL jailbroken;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SGMSHookFunction hook = hooker();
        Dl_info info;
        if (!hook || !dladdr((const void *)hook, &info) || !info.dli_fname) return;
        NSString *image = canonicalHookPath([NSString stringWithUTF8String:info.dli_fname]);
        NSString *bundle = canonicalHookPath(NSBundle.mainBundle.bundlePath);
        // LiveContainer's app lives under /mobile/Containers; roothide's .jbroot under
        // /var/containers/Bundle/Application is deliberately not excluded.
        jailbroken = !(bundle.length && [image hasPrefix:[bundle stringByAppendingString:@"/"]])
                     && ![image containsString:@"/mobile/Containers/"];
        SGLog(@"rebind: MSHookFunction comes from %@, %@", image, jailbroken ? @"the jailbreak's" : @"the app's own: no jailbreak");
    });
    return jailbroken;
}

BOOL SGHookFunctionInline(SGInlineHook *hook) {
    if (!SGJailbroken()) return NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        intptr_t slide = 0;
        const struct mach_header_64 *header = spotifyImage(&slide);
        if (!header) return;
        unsigned long size = 0;
        spotifyTextStart = (uintptr_t)getsegmentdata(header, SEG_TEXT, &size);
        spotifyTextEnd = spotifyTextStart + size;
    });
    if (spotifyTextStart == spotifyTextEnd) return NO;
    void *trampoline = NULL;
    hooker()(hook->function, hook->replacement, &trampoline);
    *hook->original = trampoline;
    atomic_store_explicit(&hook->published, true, memory_order_release);
    return trampoline != NULL;
}

void *SGInlineHookOriginal(const SGInlineHook *hook) {
    return atomic_load_explicit(&hook->published, memory_order_acquire) ? *hook->original : NULL;
}

BOOL SGHookFunctionsInline(SGInlineHook *hooks, size_t count) {
    for (size_t i = 0; i < count; i++)
        if (!SGHookFunctionInline(&hooks[i])) return NO;
    return YES;
}

BOOL SGCalledFromMainExecutable(void *returnAddress) {
#if __has_feature(ptrauth_calls)
    returnAddress = ptrauth_strip(returnAddress, ptrauth_key_return_address);
#endif
    uintptr_t address = (uintptr_t)returnAddress;
    return address >= spotifyTextStart && address < spotifyTextEnd;
}
