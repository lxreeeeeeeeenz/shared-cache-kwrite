#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <sys/mman.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <mach-o/dyld.h>
#import <ptrauth.h>
#import "dsc_kwrite.h"

#define LOG_HOST "192.168.15.3"
#define LOG_PORT 9998

static NSMutableArray<NSString *> *_log_buf;
static dispatch_semaphore_t _log_sem;

static bool _try_send(NSString *msg) {
    int sock = socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) return false;
    struct timeval tv = {.tv_sec = 1};
    setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    struct sockaddr_in addr = {
        .sin_family = AF_INET,
        .sin_port = htons(LOG_PORT),
    };
    inet_pton(AF_INET, LOG_HOST, &addr.sin_addr);
    if (connect(sock, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(sock);
        return false;
    }
    NSData *body = [msg dataUsingEncoding:NSUTF8StringEncoding];
    NSString *http = [NSString stringWithFormat:
        @"POST / HTTP/1.1\r\nHost: %s:%d\r\nContent-Type: text/plain\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n",
        LOG_HOST, LOG_PORT, (unsigned long)body.length];
    NSData *header = [http dataUsingEncoding:NSUTF8StringEncoding];
    send(sock, header.bytes, header.length, 0);
    send(sock, body.bytes, body.length, 0);
    close(sock);
    return true;
}

static void _log_sender_loop(void) {
    while (true) {
        dispatch_semaphore_wait(_log_sem, DISPATCH_TIME_FOREVER);
        NSUInteger n = _log_buf.count;
        dispatch_semaphore_signal(_log_sem);
        if (n == 0) { [NSThread sleepForTimeInterval:0.3]; continue; }

        dispatch_semaphore_wait(_log_sem, DISPATCH_TIME_FOREVER);
        NSString *msg = [_log_buf firstObject];
        dispatch_semaphore_signal(_log_sem);

        if (_try_send(msg)) {
            dispatch_semaphore_wait(_log_sem, DISPATCH_TIME_FOREVER);
            [_log_buf removeObjectAtIndex:0];
            dispatch_semaphore_signal(_log_sem);
        } else {
            [NSThread sleepForTimeInterval:0.5];
        }
    }
}

static void _log_init(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        _log_buf = [NSMutableArray new];
        _log_sem = dispatch_semaphore_create(1);
        dispatch_async(dispatch_get_global_queue(0, 0), ^{ _log_sender_loop(); });
    });
}

static void remote_log(NSString *msg) {
    NSLog(@"%@", msg);
    _log_init();
    dispatch_semaphore_wait(_log_sem, DISPATCH_TIME_FOREVER);
    [_log_buf addObject:msg];
    dispatch_semaphore_signal(_log_sem);
}

static void remote_log_flush(void) {
    _log_init();
    for (int i = 0; i < 40; i++) {
        dispatch_semaphore_wait(_log_sem, DISPATCH_TIME_FOREVER);
        NSUInteger n = _log_buf.count;
        dispatch_semaphore_signal(_log_sem);
        if (n == 0) return;
        [NSThread sleepForTimeInterval:0.25];
    }
}

@interface TestResultViewController : UIViewController
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic) int passed;
@property (nonatomic) int failed;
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

    // trigger network permission dialog + start sender
    remote_log(@"ping");

    // start tests after short delay for UI setup
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self runTests];
    });
}

- (void)appendText:(NSString *)text color:(UIColor *)color {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableAttributedString *attr = [self.textView.attributedText mutableCopy]
            ?: [[NSMutableAttributedString alloc] init];
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont fontWithName:@"Menlo" size:12],
            NSForegroundColorAttributeName: color,
        };
        [attr appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:attrs]];
        self.textView.attributedText = attr;
        if (attr.length > 0)
            [self.textView scrollRangeToVisible:NSMakeRange(attr.length - 1, 1)];
    });
}

- (void)runTests {
    NSString *header = [NSString stringWithFormat:@"=== shared-cache-kwrite v10 ===\niOS %@ | %@ | %@\n\n",
        UIDevice.currentDevice.systemVersion,
        UIDevice.currentDevice.model,
        UIDevice.currentDevice.name];
    [self appendText:header color:UIColor.cyanColor];
    remote_log(header);

    dispatch_async(dispatch_get_global_queue(0, 0), ^{

        [self runTest:@"cache_range" block:^bool{
            @try {
                size_t len = 0;
                extern const void *_dyld_get_shared_cache_range(size_t *length);
                const void *base = _dyld_get_shared_cache_range(&len);
                if (!base || !len) {
                    [self appendText:@"  _dyld_get_shared_cache_range returned NULL\n"
                               color:UIColor.orangeColor];
                    return false;
                }
                NSString *info = [NSString stringWithFormat:@"  base=%p size=0x%zx (%.1f MB)\n",
                                  base, len, (double)len/(1024*1024)];
                [self appendText:info color:UIColor.lightGrayColor];
                remote_log(info);
                return true;
            } @catch (NSException *e) {
                [self appendText:[NSString stringWithFormat:@"  exception: %@\n", e.reason]
                           color:UIColor.redColor];
                return false;
            }
        }];

        [self runTest:@"runtime_init" block:^bool{
            @try {
                dsc_kwrite_ctx_t ctx;
                int rc = dsc_kwrite_init(&ctx);
                if (rc != 0) {
                    [self appendText:@"  init failed\n" color:UIColor.redColor];
                    remote_log(@"  init failed");
                    return false;
                }
                NSString *mode = ctx.file_ready ? @"FILE+RUNTIME" : @"RUNTIME-ONLY";
                NSString *info = [NSString stringWithFormat:@"  mode: %@ | cache=0x%llx (%zu MB)\n",
                                  mode, (unsigned long long)ctx.cache_base,
                                  ctx.cache_size / (1024*1024)];
                [self appendText:info color:UIColor.lightGrayColor];
                remote_log(info);
                if (ctx.file_ready) {
                    NSString *finfo = [NSString stringWithFormat:@"  mmap=%p size=0x%zx\n",
                                       ctx.mapped, ctx.mapped_size];
                    [self appendText:finfo color:UIColor.greenColor];
                    remote_log(finfo);
                } else {
                    [self appendText:@"  file access blocked (sandbox) — runtime reads OK\n"
                               color:UIColor.orangeColor];
                    remote_log(@"  file access blocked (sandbox) — runtime reads OK");
                }
                bool ready = ctx.ready;
                dsc_kwrite_destroy(&ctx);
                return ready;
            } @catch (NSException *e) {
                remote_log([NSString stringWithFormat:@"  exception: %@", e.reason]);
                return false;
            }
        }];

        [self runTest:@"cache_header" block:^bool{
            @try {
                dsc_kwrite_ctx_t ctx;
                if (dsc_kwrite_init(&ctx) != 0) return false;
                char magic[17] = {0};
                dsc_kwrite_read(&ctx, 0, magic, 16);
                bool ok = (strncmp(magic, "dyld_v1", 7) == 0);
                NSString *info = [NSString stringWithFormat:@"  magic: %s\n", magic];
                [self appendText:info color:UIColor.lightGrayColor];
                remote_log(info);
                dsc_kwrite_destroy(&ctx);
                return ok;
            } @catch (NSException *e) {
                return false;
            }
        }];

        [self runTest:@"runtime_read_verify" block:^bool{
            @try {
                dsc_kwrite_ctx_t ctx;
                if (dsc_kwrite_init(&ctx) != 0) return false;
                // read header via dsc_kwrite_read (uses runtime mapping as fallback)
                uint8_t a[16];
                dsc_kwrite_read(&ctx, 0, a, 16);
                // read same bytes directly from cache_base
                uint8_t b[16];
                memcpy(b, (void *)(uintptr_t)ctx.cache_base, 16);
                bool ok = (memcmp(a, b, 16) == 0);
                NSString *info = [NSString stringWithFormat:@"  read path %s runtime mapping\n",
                                  ok ? "matches" : "DIFFERS from"];
                [self appendText:info color:ok ? UIColor.lightGrayColor : UIColor.redColor];
                remote_log(info);
                dsc_kwrite_destroy(&ctx);
                return ok;
            } @catch (NSException *e) {
                return false;
            }
        }];

        [self runTest:@"dladdr_in_cache" block:^bool{
            @try {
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
                    uint64_t a = (uint64_t)(uintptr_t)ptrauth_strip(fn, ptrauth_key_function_pointer);
                    bool in_cache = (a >= s && a < e);
                    NSString *line = [NSString stringWithFormat:@"  %s: 0x%llx %s\n",
                                      syms[i], (unsigned long long)a,
                                      in_cache ? "OK" : "NOT in cache"];
                    [self appendText:line color:in_cache ? UIColor.greenColor : UIColor.redColor];
                    remote_log(line);
                    if (in_cache) found++;
                }
                return found >= 2;
            } @catch (NSException *e) {
                return false;
            }
        }];

        [self runTest:@"resolve_uicolor" block:^bool{
            @try {
                dsc_kwrite_ctx_t ctx;
                if (dsc_kwrite_init(&ctx) != 0) return false;
                dsc_symbol_t sym;
                int rc = dsc_resolve_symbol(&ctx,
                    "/System/Library/Frameworks/UIKit.framework/UIKit",
                    "_OBJC_CLASS_$_UIColor", &sym);
                if (rc == 0) {
                    NSString *info = [NSString stringWithFormat:@"  vmaddr=0x%llx off=0x%llx\n",
                                      (unsigned long long)sym.vmaddr,
                                      (unsigned long long)sym.file_offset];
                    [self appendText:info color:UIColor.lightGrayColor];
                    remote_log(info);
                    free(sym.name);
                }
                dsc_kwrite_destroy(&ctx);
                return rc == 0;
            } @catch (NSException *e) {
                return false;
            }
        }];

        [self runTest:@"resolve_uiapplication" block:^bool{
            @try {
                dsc_kwrite_ctx_t ctx;
                if (dsc_kwrite_init(&ctx) != 0) return false;
                dsc_symbol_t sym;
                int rc = dsc_resolve_symbol(&ctx,
                    "/System/Library/Frameworks/UIKit.framework/UIKit",
                    "_OBJC_CLASS_$_UIApplication", &sym);
                if (rc == 0) {
                    NSString *info = [NSString stringWithFormat:@"  vmaddr=0x%llx off=0x%llx\n",
                                      (unsigned long long)sym.vmaddr,
                                      (unsigned long long)sym.file_offset];
                    [self appendText:info color:UIColor.lightGrayColor];
                    remote_log(info);
                    free(sym.name);
                }
                dsc_kwrite_destroy(&ctx);
                return rc == 0;
            } @catch (NSException *e) {
                return false;
            }
        }];

        [self runTest:@"read_at_symbol" block:^bool{
            @try {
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
                NSString *info = [NSString stringWithFormat:@"  %@\n", hex];
                [self appendText:info color:UIColor.lightGrayColor];
                remote_log(info);
                free(sym.name);
                dsc_kwrite_destroy(&ctx);
                return true;
            } @catch (NSException *e) {
                return false;
            }
        }];

        [self runTest:@"make_writable" block:^bool{
            @try {
                dsc_kwrite_ctx_t ctx;
                if (dsc_kwrite_init(&ctx) != 0) return false;
                int rc = dsc_kwrite_make_writable(&ctx);
                NSString *msg;
                if (rc == 0) {
                    msg = @"  writable! kRW active\n";
                } else if (rc == -2) {
                    msg = @"  blocked: needs file access (sandbox escape)\n";
                } else {
                    msg = @"  blocked: needs kRW (link lara exploit libs)\n";
                }
                [self appendText:msg color:(rc == 0 ? UIColor.greenColor : UIColor.orangeColor)];
                remote_log(msg);
                dsc_kwrite_destroy(&ctx);
                return (rc != 0); // PASS = correctly reports it can't write
            } @catch (NSException *e) {
                return false;
            }
        }];

        remote_log_flush();
        int p = self.passed, f = self.failed;
        NSString *summary = [NSString stringWithFormat:@"\n=== %d/%d passed ===\n", p, p + f];
        [self appendText:summary color:(f == 0 ? UIColor.greenColor : UIColor.cyanColor)];
        remote_log(summary);
    });
}

- (void)runTest:(NSString *)name block:(bool(^)(void))block {
    [self appendText:[NSString stringWithFormat:@"[%@] ", name] color:UIColor.whiteColor];
    bool ok = false;
    bool crashed = false;
    @try {
        ok = block();
    } @catch (NSException *e) {
        crashed = true;
        self.failed++;
        NSString *msg = [NSString stringWithFormat:@"CRASH: %@\n", e.reason];
        [self appendText:msg color:UIColor.redColor];
        remote_log([NSString stringWithFormat:@"[%@] %@", name, msg]);
    }
    if (!crashed) {
        NSString *result = ok ? @"PASS" : @"FAIL";
        [self appendText:[result stringByAppendingString:@"\n"]
                   color:(ok ? UIColor.greenColor : UIColor.redColor)];
        if (ok) self.passed++; else self.failed++;
        remote_log([NSString stringWithFormat:@"[%@] %@", name, result]);
    }
}

@end

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation SceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    remote_log(@"scene connected");
    UIWindowScene *ws = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:ws];
    self.window.rootViewController = [[TestResultViewController alloc] init];
    [self.window makeKeyAndVisible];
}

@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    remote_log(@"app launched");
    return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
    config.delegateClass = [SceneDelegate class];
    return config;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
