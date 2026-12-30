#import <UIKit/UIKit.h>
#import "dsc_kwrite.h"

@interface TestResultViewController : UIViewController
@property (nonatomic, strong) UITextView *textView;
@end

@implementation TestResultViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;

    self.textView = [[UITextView alloc] initWithFrame:self.view.bounds];
    self.textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.textView.editable = NO;
    self.textView.backgroundColor = UIColor.blackColor;
    self.textView.textColor = UIColor.greenColor;
    self.textView.font = [UIFont fontWithName:@"Menlo" size:12];
    self.textView.contentInset = UIEdgeInsetsMake(60, 10, 40, 10);
    [self.view addSubview:self.textView];

    [self runTests];
}

- (void)appendText:(NSString *)text color:(UIColor *)color {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableAttributedString *attr = [self.textView.attributedText mutableCopy] ?: [[NSMutableAttributedString alloc] init];
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont fontWithName:@"Menlo" size:12],
            NSForegroundColorAttributeName: color,
        };
        [attr appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:attrs]];
        self.textView.attributedText = attr;
        [self.textView scrollRangeToVisible:NSMakeRange(attr.length - 1, 1)];
    });
}

- (void)runTests {
    [self appendText:@"=== shared-cache-kwrite test suite ===\n\n" color:UIColor.cyanColor];

    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [self runTest:@"cache_range" block:^bool{
            size_t len = 0;
            extern const void *_dyld_get_shared_cache_range(size_t *length);
            const void *base = _dyld_get_shared_cache_range(&len);
            if (!base || !len) return false;
            [self appendText:[NSString stringWithFormat:@"  base=%p size=0x%zx (%.1f MB)\n",
                              base, len, (double)len/(1024*1024)]
                       color:UIColor.lightGrayColor];
            return true;
        }];

        [self runTest:@"mmap_init" block:^bool{
            dsc_kwrite_ctx_t ctx;
            int rc = dsc_kwrite_init(&ctx);
            if (rc != 0) return false;
            bool ok = ctx.ready && ctx.mapped && ctx.mapped_size > 0;
            [self appendText:[NSString stringWithFormat:@"  mapped=%p size=0x%zx (%.1f GB)\n",
                              ctx.mapped, ctx.mapped_size, (double)ctx.mapped_size/(1024*1024*1024)]
                       color:UIColor.lightGrayColor];
            dsc_kwrite_destroy(&ctx);
            return ok;
        }];

        [self runTest:@"cache_header" block:^bool{
            dsc_kwrite_ctx_t ctx;
            if (dsc_kwrite_init(&ctx) != 0) return false;
            char magic[17] = {0};
            dsc_kwrite_read(&ctx, 0, magic, 16);
            bool ok = (strncmp(magic, "dyld_v1", 7) == 0);
            [self appendText:[NSString stringWithFormat:@"  magic: %s\n", magic]
                       color:UIColor.lightGrayColor];
            dsc_kwrite_destroy(&ctx);
            return ok;
        }];

        [self runTest:@"mmap_matches_runtime" block:^bool{
            dsc_kwrite_ctx_t ctx;
            if (dsc_kwrite_init(&ctx) != 0) return false;
            uint8_t a[16], b[16];
            dsc_kwrite_read(&ctx, 0, a, 16);
            memcpy(b, (void *)(uintptr_t)ctx.cache_base, 16);
            bool ok = (memcmp(a, b, 16) == 0);
            dsc_kwrite_destroy(&ctx);
            return ok;
        }];

        [self runTest:@"dladdr_in_cache" block:^bool{
            size_t len = 0;
            extern const void *_dyld_get_shared_cache_range(size_t *length);
            const void *base = _dyld_get_shared_cache_range(&len);
            if (!base || !len) return false;
            uint64_t s = (uint64_t)(uintptr_t)base, e = s + len;
            const char *syms[] = { "objc_msgSend", "NSLog", "dispatch_async" };
            int found = 0;
            for (int i = 0; i < 3; i++) {
                void *fn = dlsym(RTLD_DEFAULT, syms[i]);
                if (!fn) continue;
                uint64_t a = (uint64_t)(uintptr_t)fn;
                bool in = (a >= s && a < e);
                [self appendText:[NSString stringWithFormat:@"  %s: 0x%llx %s\n",
                                  syms[i], (unsigned long long)a, in ? "✓ in cache" : "✗ NOT in cache"]
                           color:in ? UIColor.greenColor : UIColor.redColor];
                if (in) found++;
            }
            return found >= 2;
        }];

        [self runTest:@"resolve_uicolor" block:^bool{
            dsc_kwrite_ctx_t ctx;
            if (dsc_kwrite_init(&ctx) != 0) return false;
            dsc_symbol_t sym;
            int rc = dsc_resolve_symbol(&ctx,
                "/System/Library/Frameworks/UIKit.framework/UIKit",
                "_OBJC_CLASS_$_UIColor", &sym);
            if (rc == 0) {
                [self appendText:[NSString stringWithFormat:@"  UIColor: vmaddr=0x%llx off=0x%llx\n",
                                  (unsigned long long)sym.vmaddr, (unsigned long long)sym.file_offset]
                           color:UIColor.lightGrayColor];
                free(sym.name);
            }
            dsc_kwrite_destroy(&ctx);
            return rc == 0;
        }];

        [self runTest:@"resolve_uiapplication" block:^bool{
            dsc_kwrite_ctx_t ctx;
            if (dsc_kwrite_init(&ctx) != 0) return false;
            dsc_symbol_t sym;
            int rc = dsc_resolve_symbol(&ctx,
                "/System/Library/Frameworks/UIKit.framework/UIKit",
                "_OBJC_CLASS_$_UIApplication", &sym);
            if (rc == 0) {
                [self appendText:[NSString stringWithFormat:@"  UIApplication: vmaddr=0x%llx off=0x%llx\n",
                                  (unsigned long long)sym.vmaddr, (unsigned long long)sym.file_offset]
                           color:UIColor.lightGrayColor];
                free(sym.name);
            }
            dsc_kwrite_destroy(&ctx);
            return rc == 0;
        }];

        [self runTest:@"read_at_symbol" block:^bool{
            dsc_kwrite_ctx_t ctx;
            if (dsc_kwrite_init(&ctx) != 0) return false;
            dsc_symbol_t sym;
            if (dsc_resolve_symbol(&ctx,
                "/System/Library/Frameworks/UIKit.framework/UIKit",
                "_OBJC_CLASS_$_UIColor", &sym) != 0) {
                dsc_kwrite_destroy(&ctx);
                return false;
            }
            uint8_t bytes[16];
            dsc_kwrite_read(&ctx, sym.file_offset, bytes, 16);
            NSMutableString *hex = [NSMutableString string];
            for (int i = 0; i < 16; i++) [hex appendFormat:@"%02x ", bytes[i]];
            [self appendText:[NSString stringWithFormat:@"  bytes: %@\n", hex]
                       color:UIColor.lightGrayColor];
            free(sym.name);
            dsc_kwrite_destroy(&ctx);
            return true;
        }];

        [self runTest:@"make_writable_stub" block:^bool{
            dsc_kwrite_ctx_t ctx;
            if (dsc_kwrite_init(&ctx) != 0) return false;
            int rc = dsc_kwrite_make_writable(&ctx);
            dsc_kwrite_destroy(&ctx);
            return (rc == -1); // expected without kernel R/W
        }];

        [self appendText:@"\n=== done ===\n" color:UIColor.cyanColor];
    });
}

- (void)runTest:(NSString *)name block:(bool(^)(void))block {
    [self appendText:[NSString stringWithFormat:@"[%@] ", name] color:UIColor.whiteColor];
    bool ok = block();
    [self appendText:(ok ? @"PASS\n" : @"FAIL\n")
               color:(ok ? UIColor.greenColor : UIColor.redColor)];
}

@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [[TestResultViewController alloc] init];
    [self.window makeKeyAndVisible];
    return YES;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
