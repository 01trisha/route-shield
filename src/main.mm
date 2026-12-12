#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <Network/Network.h>
#import <QuartzCore/QuartzCore.h>
#import <ServiceManagement/ServiceManagement.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <UserNotifications/UserNotifications.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <arpa/inet.h>
#include <cerrno>
#include <cstdio>
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

static NSString *const GuardBundleID = @"local.vpnguard";
static NSString *const GuardName = @"Route Shield";
static NSString *const RepositoryURL = @"https://github.com/01trisha/route-shield";
static NSString *const TargetBundleIDKey = @"VPNGuardTargetBundleIdentifier";
static NSString *const NotifyIPChangesKey = @"NotifyIPChanges";
static NSString *const ForceCloseOnIPChangeKey = @"ForceCloseOnIPChange";
static NSString *const CloseOnSleepKey = @"CloseOnSleep";
static NSString *const SafeSleepCloseKey = @"SafeSleepClose";
static NSString *const SafeCloseKey = @"SafeClose";
static NSString *const MaskAddressesKey = @"MaskAddresses";
typedef NS_ENUM(NSInteger, AppCloseMode) {
    AppCloseEmergency, AppCloseSafe, AppCloseIndividual
};

static NSString *IndividualRulesKey(BOOL ipChange) {
    return ipChange ? @"IPClosingRules" : @"SleepClosingRules";
}

static NSString *IndividualModeKey(BOOL ipChange) {
    return ipChange ? @"IPIndividualClosing" : @"SleepIndividualClosing";
}

static AppCloseMode ClosingModeForEvent(BOOL ipChange) {
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    if ([settings boolForKey:IndividualModeKey(ipChange)]) return AppCloseIndividual;
    return [settings boolForKey:ipChange ? SafeCloseKey : SafeSleepCloseKey] ? AppCloseSafe : AppCloseEmergency;
}

static NSDictionary<NSString *, NSNumber *> *ClosingRules(BOOL ipChange) {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:IndividualRulesKey(ipChange)] ?: @{};
}
static NSString *const LanguageKey = @"InterfaceLanguage";
static NSString *const WelcomeCompletedKey = @"WelcomeCompleted";
static NSString *const ShowIPv4Key = @"ShowIPv4";
static NSString *const ShowIPv6Key = @"ShowIPv6";
static NSString *const ShowCountryKey = @"ShowCountry";
static NSString *const NotificationDetailsKey = @"NotificationDetails";
static NSString *const LastUpdateCheckKey = @"LastUpdateCheck";
static NSString *const LatestReleaseTagKey = @"LatestReleaseTag";
static NSString *const UpdateNotificationTagKey = @"UpdateReleaseTag";
static NSString *const DismissedUpdateTagKey = @"DismissedUpdateTag";
static NSString *const LastUpdateNoticeTagKey = @"LastUpdateNoticeTag";
static NSString *const LastUpdateNoticeDateKey = @"LastUpdateNoticeDate";
static const NSTimeInterval UpdateNoticeInterval = 48 * 60 * 60;
static const NSTimeInterval UpdateCheckInterval = 24 * 60 * 60;
static const NSTimeInterval FastIPCheckInterval = 15;
static const NSTimeInterval IdleIPCheckInterval = 120;
static const NSTimeInterval MinimumIPProbeSpacing = 0.5;
static NSString *const TrackedAppTileIdentifier = @"TrackedAppTile";

typedef NS_ENUM(NSInteger, NotificationDetails) {
    NotificationDetailsAddress,
    NotificationDetailsCountry,
    NotificationDetailsAddressAndCountry,
};

typedef NS_ENUM(NSInteger, WelcomeStep) {
    WelcomeStepLanguage = 1,
    WelcomeStepNotifications,
    WelcomeStepForceClose,
};

static NSUserDefaults *InterfacePreferences() {
    if (![NSBundle.mainBundle objectForInfoDictionaryKey:TargetBundleIDKey]) {
        return NSUserDefaults.standardUserDefaults;
    }

    // Dock shortcuts have separate bundle IDs and read the main app's preferences.
    static NSUserDefaults *preferences;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        preferences = [[NSUserDefaults alloc] initWithSuiteName:GuardBundleID];
    });
    return preferences;
}

static BOOL UsesEnglish() {
    NSString *saved = [InterfacePreferences() stringForKey:LanguageKey];
    if (saved) return [saved isEqualToString:@"en"];

    NSString *preferred = NSLocale.preferredLanguages.firstObject ?: @"en";
    NSString *language = [NSLocale componentsFromLocaleIdentifier:preferred][NSLocaleLanguageCode];
    return ![language isEqualToString:@"ru"];
}

static BOOL ShowsConnectionField(NSString *key) {
    NSUserDefaults *settings = InterfacePreferences();
    return ![settings objectForKey:key] || [settings boolForKey:key];
}

static NSString *L(NSString *russian) {
    if (!UsesEnglish()) return russian;
    static NSBundle *english;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *resources = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"en.lproj" isDirectory:YES];
        english = [NSBundle bundleWithURL:resources];
    });
    return [english localizedStringForKey:russian value:russian table:nil] ?: russian;
}

static NSURL *ConfigURL() {
    return [NSURL fileURLWithPath:[NSHomeDirectory()
        stringByAppendingPathComponent:@"Library/Application Support/VPN Guard/.env"]];
}

static NSURL *ConfigTemplateURL() {
    return [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@".env.example"];
}

static NSURL *LaunchersURL() {
    return [NSURL fileURLWithPath:[NSHomeDirectory()
        stringByAppendingPathComponent:@"Applications/Route Shield"] isDirectory:YES];
}

static NSString *Trim(NSString *value) {
    return [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSString *ReadConfig(NSURL *url, NSString **problem) {
    NSError *error = nil;
    NSString *contents = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:&error];
    if (contents) return contents;
    if ([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError) {
        return @"";
    }
    *problem = [NSString stringWithFormat:L(@"Не удалось прочитать .env. %@"), error.localizedDescription];
    return nil;
}

static BOOL IsTargetID(NSString *identifier) {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"];
    NSString *lowercase = identifier.lowercaseString;
    return identifier.length > 0 &&
           [identifier rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound &&
           ![lowercase isEqualToString:GuardBundleID] &&
           ![lowercase hasPrefix:[GuardBundleID stringByAppendingString:@"."]];
}

static NSArray<NSString *> *ParseApps(NSString *contents, NSRange *valueRange, NSString **problem) {
    NSMutableOrderedSet<NSString *> *identifiers = [NSMutableOrderedSet orderedSet];
    NSUInteger offset = 0;
    BOOL foundApps = NO;
    for (NSString *rawLine in [contents componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSUInteger lineStart = offset;
        offset += rawLine.length + 1;
        NSString *line = [[rawLine componentsSeparatedByString:@"#"] firstObject];
        if (Trim(line).length == 0) continue;
        NSRange equals = [line rangeOfString:@"="];
        if (equals.location == NSNotFound || foundApps ||
            ![Trim([line substringToIndex:equals.location]) isEqualToString:@"APPS"]) {
            *problem = L(@"В .env нужна одна строка APPS= со списком Bundle ID через запятую.");
            return nil;
        }

        foundApps = YES;
        NSString *rawValue = [line substringFromIndex:NSMaxRange(equals)];
        NSString *value = Trim(rawValue);
        if (valueRange) {
            NSUInteger start = value.length ? [rawValue rangeOfString:value options:NSLiteralSearch].location : 0;
            *valueRange = NSMakeRange(lineStart + NSMaxRange(equals) + start, value.length);
        }
        if (value.length >= 2 && (([value hasPrefix:@"\""] && [value hasSuffix:@"\""]) ||
                                  ([value hasPrefix:@"'"] && [value hasSuffix:@"'"]))) {
            value = Trim([value substringWithRange:NSMakeRange(1, value.length - 2)]);
        }
        if (value.length == 0) continue;
        for (NSString *rawID in [value componentsSeparatedByString:@","]) {
            NSString *identifier = Trim(rawID);
            if (!IsTargetID(identifier)) {
                *problem = [NSString stringWithFormat:L(@"Недопустимый Bundle ID в .env (%@)."), identifier];
                return nil;
            }
            [identifiers addObject:identifier];
        }
    }
    return identifiers.array;
}

static NSArray<NSString *> *ReadApps(NSString **problem) {
    NSString *contents = ReadConfig(ConfigURL(), problem);
    return contents ? ParseApps(contents, nullptr, problem) : nil;
}

static NSArray<NSRunningApplication *> *RunningTrackedApps(NSString **problem) {
    NSArray<NSString *> *identifiers = ReadApps(problem);
    if (!identifiers.count) return @[];
    NSSet<NSString *> *targets = [NSSet setWithArray:identifiers];
    NSMutableArray<NSRunningApplication *> *running = [NSMutableArray array];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if (app.bundleIdentifier && [targets containsObject:app.bundleIdentifier] && !app.terminated) {
            [running addObject:app];
        }
    }
    return running;
}

// Return an owned handle so the caller's scope controls when the lock is released.
static NSFileHandle *LockConfigDirectory(NSURL *config, NSError **error) NS_RETURNS_RETAINED {
    NSURL *directory = config.URLByDeletingLastPathComponent;
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory
           withIntermediateDirectories:YES attributes:nil error:error]) return nil;

    // Lock the directory so the lock survives atomic replacement of .env.
    int fd = open(directory.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd != -1 && flock(fd, LOCK_EX) == 0) {
        return [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    }
    *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
    if (fd != -1) close(fd);
    return nil;
}

static BOOL PrepareConfigForEditing(NSURL *config, NSError **error) {
    __attribute__((objc_precise_lifetime)) NSFileHandle *lock = LockConfigDirectory(config, error);
    if (!lock) return NO;
    NSFileManager *files = NSFileManager.defaultManager;
    if (![files fileExistsAtPath:config.path]) {
        return [files copyItemAtURL:ConfigTemplateURL() toURL:config error:error];
    }

    // Translate only comments generated by older builds. Leave user edits intact.
    NSString *contents = [NSString stringWithContentsOfURL:config encoding:NSUTF8StringEncoding error:nil];
    if (!contents) return YES;
    NSDictionary<NSString *, NSString *> *oldComments = @{
        @"# Укажите Bundle ID приложений через запятую.": @"# Enter app bundle IDs separated by commas.",
        @"# Пример: APPS=com.apple.Safari,com.google.Chrome": @"# Example: APPS=com.apple.Safari,com.google.Chrome"
    };
    NSMutableString *updated = [contents mutableCopy];
    [contents enumerateSubstringsInRange:NSMakeRange(0, contents.length)
        options:NSStringEnumerationByLines | NSStringEnumerationReverse
        usingBlock:^(NSString *line, NSRange range, NSRange enclosingRange, BOOL *stop) {
            (void)enclosingRange;
            (void)stop;
            NSString *replacement = oldComments[line];
            if (replacement) [updated replaceCharactersInRange:range withString:replacement];
        }];
    return [updated isEqualToString:contents] ||
        [updated writeToURL:config atomically:YES encoding:NSUTF8StringEncoding error:error];
}

static NSUInteger EditApps(NSURL *config, NSArray<NSString *> *identifiers, BOOL adding, NSString **problem) {
    NSError *error = nil;
    __attribute__((objc_precise_lifetime)) NSFileHandle *lock = LockConfigDirectory(config, &error);
    if (!lock) {
        *problem = error.localizedDescription;
        return 0;
    }
    BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:config.path];
    if (!exists && !adding) return 0;
    NSURL *source = exists ? config : ConfigTemplateURL();
    NSString *contents = ReadConfig(source, problem);
    NSRange range = NSMakeRange(NSNotFound, 0);
    NSArray<NSString *> *existing = contents ? ParseApps(contents, &range, problem) : nil;
    if (!existing) return 0;

    NSMutableOrderedSet<NSString *> *edited = [NSMutableOrderedSet orderedSetWithArray:existing];
    if (adding) {
        [edited addObjectsFromArray:identifiers];
    } else {
        [edited removeObjectsInArray:identifiers];
    }
    NSUInteger changed = adding ? edited.count - existing.count : existing.count - edited.count;
    if (!changed) return 0;

    NSString *value = [edited.array componentsJoinedByString:@","];
    NSString *updated;
    if (range.location == NSNotFound) {
        NSString *newline = contents.length > 0 &&
            ![NSCharacterSet.newlineCharacterSet characterIsMember:[contents characterAtIndex:contents.length - 1]]
            ? @"\n" : @"";
        updated = [contents stringByAppendingFormat:@"%@APPS=%@\n", newline, value];
    } else {
        NSString *original = [contents substringWithRange:range];
        if ([original hasPrefix:@"\""] || [original hasPrefix:@"'"]) {
            NSString *quote = [original substringToIndex:1];
            value = [NSString stringWithFormat:@"%@%@%@", quote, value, quote];
        }
        updated = [contents stringByReplacingCharactersInRange:range withString:value];
    }

    if (![updated writeToURL:config atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        *problem = error.localizedDescription;
        return 0;
    }
    return changed;
}

static NSString *BundleIDAtURL(NSURL *url) {
    if (!url.isFileURL || ![url.pathExtension.lowercaseString isEqualToString:@"app"]) return nil;
    return [NSBundle bundleWithURL:url].bundleIdentifier;
}

static BOOL IsAppWithID(NSURL *url, NSString *identifier) {
    return [BundleIDAtURL(url) isEqualToString:identifier];
}

static NSURL *FindApp(NSString *identifier) {
    NSURL *registered = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:identifier];
    if (IsAppWithID(registered, identifier)) return registered;

    // An installed app may not yet be registered with Launch Services.
    NSArray<NSString *> *directories = @[[NSHomeDirectory() stringByAppendingPathComponent:@"Applications"],
        @"/Applications", @"/System/Applications"];
    for (NSString *directory in directories) {
        NSURL *root = [NSURL fileURLWithPath:directory isDirectory:YES];
        for (NSURL *url in [NSFileManager.defaultManager enumeratorAtURL:root includingPropertiesForKeys:nil
             options:NSDirectoryEnumerationSkipsPackageDescendants | NSDirectoryEnumerationSkipsHiddenFiles
             errorHandler:nil]) {
            if (IsAppWithID(url, identifier)) return url;
        }
    }
    return nil;
}

static NSString *AppName(NSURL *url) {
    NSBundle *bundle = [NSBundle bundleWithURL:url];
    return [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?:
           [bundle objectForInfoDictionaryKey:@"CFBundleName"] ?:
           url.URLByDeletingPathExtension.lastPathComponent;
}

static BOOL WriteICNS(NSImage *icon, NSURL *destination) {
    const NSInteger sizes[] = {16, 32, 128, 256, 512};
    CGImageDestinationRef writer = CGImageDestinationCreateWithURL(
        (__bridge CFURLRef)destination, CFSTR("com.apple.icns"), sizeof(sizes) / sizeof(sizes[0]), nullptr);
    if (!writer) return NO;
    for (NSInteger size : sizes) {
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nullptr
            pixelsWide:size pixelsHigh:size bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
            colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
        NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
        [icon drawInRect:NSMakeRect(0, 0, size, size) fromRect:NSZeroRect
            operation:NSCompositingOperationCopy fraction:1.0];
        [NSGraphicsContext restoreGraphicsState];
        CGImageDestinationAddImage(writer, bitmap.CGImage, nullptr);
    }
    BOOL saved = CGImageDestinationFinalize(writer);
    CFRelease(writer);
    return saved;
}

static BOOL WriteLauncherIcon(NSURL *target, NSURL *destination, NSError **error) {
    NSBundle *bundle = [NSBundle bundleWithURL:target];
    NSString *iconFile = [bundle objectForInfoDictionaryKey:@"CFBundleIconFile"];
    if ([iconFile isKindOfClass:NSString.class] && [iconFile isEqualToString:iconFile.lastPathComponent]) {
        NSString *name = iconFile.pathExtension.length ? iconFile : [iconFile stringByAppendingPathExtension:@"icns"];
        NSURL *source = [[bundle.resourceURL URLByAppendingPathComponent:name] URLByResolvingSymlinksInPath];
        NSFileManager *files = NSFileManager.defaultManager;
        if ([name.pathExtension.lowercaseString isEqualToString:@"icns"] && [files fileExistsAtPath:source.path]) {
            return [files copyItemAtURL:source toURL:destination error:error];
        }
    }

    // Asset catalogs don't always include a standalone icon file.
    return WriteICNS([NSWorkspace.sharedWorkspace iconForFile:target.path], destination);
}

static NSString *LauncherBundleID(NSString *identifier) {
    return [NSString stringWithFormat:@"%@.launcher.%@", GuardBundleID, identifier];
}

static BOOL OwnsLauncher(NSURL *url, NSString *identifier) {
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:
        [url URLByAppendingPathComponent:@"Contents/Info.plist"]];
    return [info[TargetBundleIDKey] isEqualToString:identifier] &&
           [info[@"CFBundleIdentifier"] isEqualToString:LauncherBundleID(identifier)];
}

static BOOL InstallLauncher(NSURL *target, NSString *identifier, NSURL *destination,
                           NSBundle *guardBundle, BOOL replace, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *stage = [destination.URLByDeletingLastPathComponent URLByAppendingPathComponent:
        [@"." stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSURL *launcher = [stage URLByAppendingPathComponent:destination.lastPathComponent];
    NSURL *plist = [launcher URLByAppendingPathComponent:@"Contents/Info.plist"];
    NSURL *binFolder = [launcher URLByAppendingPathComponent:@"Contents/MacOS" isDirectory:YES];
    NSURL *resources = [launcher URLByAppendingPathComponent:@"Contents/Resources" isDirectory:YES];
    NSMutableDictionary *info = [guardBundle.infoDictionary mutableCopy];
    info[@"CFBundleIdentifier"] = LauncherBundleID(identifier);
    info[@"CFBundleName"] = [NSString stringWithFormat:@"%@ — %@", AppName(target), GuardName];
    info[@"CFBundleDisplayName"] = info[@"CFBundleName"];
    info[@"CFBundleIconFile"] = @"Target.icns";
    info[TargetBundleIDKey] = identifier;

    BOOL ready = [files createDirectoryAtURL:binFolder withIntermediateDirectories:YES attributes:nil error:error] &&
        [files createDirectoryAtURL:resources withIntermediateDirectories:YES attributes:nil error:error] &&
        [files copyItemAtURL:[guardBundle.resourceURL URLByAppendingPathComponent:@"en.lproj"]
            toURL:[resources URLByAppendingPathComponent:@"en.lproj"] error:error] &&
        [files copyItemAtURL:[guardBundle.resourceURL URLByAppendingPathComponent:@"LICENSE"]
            toURL:[resources URLByAppendingPathComponent:@"LICENSE"] error:error] &&
        [files copyItemAtURL:guardBundle.executableURL
            toURL:[binFolder URLByAppendingPathComponent:guardBundle.executableURL.lastPathComponent] error:error] &&
        WriteLauncherIcon(target, [resources URLByAppendingPathComponent:@"Target.icns"], error) &&
        [info writeToURL:plist error:error];
    if (ready) {
        NSTask *sign = [[NSTask alloc] init];
        sign.executableURL = [NSURL fileURLWithPath:@"/usr/bin/codesign"];
        sign.arguments = @[@"--force", @"--sign", @"-", launcher.path];
        ready = [sign launchAndReturnError:error];
        if (ready) {
            [sign waitUntilExit];
            ready = sign.terminationStatus == 0;
        }
    }

    BOOL installed = NO;
    if (ready && !replace) {
        installed = [files moveItemAtURL:launcher toURL:destination error:error];
    } else if (ready && OwnsLauncher(destination, identifier)) {
        // Preserve the path used by existing Dock items. The old bundle ends up in stage.
        installed = renamex_np(launcher.fileSystemRepresentation, destination.fileSystemRepresentation, RENAME_SWAP) == 0;
        if (!installed) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
    }
    [files removeItemAtURL:stage error:nil];
    return installed;
}

static NSColor *AppWindowBackground() {
    static NSColor *background;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        background = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
            NSString *style = [appearance bestMatchFromAppearancesWithNames:@[
                NSAppearanceNameAccessibilityHighContrastAqua, NSAppearanceNameAccessibilityHighContrastDarkAqua,
                NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
            if ([style isEqualToString:NSAppearanceNameDarkAqua])
                return [NSColor colorWithSRGBRed:44.0 / 255 green:44.0 / 255 blue:46.0 / 255 alpha:1];
            if ([style isEqualToString:NSAppearanceNameAqua])
                return [NSColor colorWithSRGBRed:0.98 green:0.98 blue:0.99 alpha:1];
            return NSColor.windowBackgroundColor;
        }];
    });
    return background;
}

@interface WindowSurface : NSView
@end

@implementation WindowSurface
- (void)drawRect:(NSRect)dirtyRect {
    [AppWindowBackground() setFill];
    NSRectFill(dirtyRect);
}
@end

@interface SettingsDocument : WindowSurface
@end
@implementation SettingsDocument
- (BOOL)isFlipped { return YES; }
@end

@interface SettingsCard : NSStackView
@end
@implementation SettingsCard
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSString *appearance = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[
        NSAppearanceNameAccessibilityHighContrastAqua, NSAppearanceNameAccessibilityHighContrastDarkAqua,
        NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    NSColor *color = NSColor.controlBackgroundColor;
    if ([appearance isEqualToString:NSAppearanceNameDarkAqua])
        color = [NSColor colorWithSRGBRed:0.12 green:0.12 blue:0.13 alpha:1];
    if ([appearance isEqualToString:NSAppearanceNameAqua])
        color = [NSColor colorWithSRGBRed:0.92 green:0.93 blue:0.95 alpha:1];
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:10 yRadius:10] fill];
}
@end

static void ShowMessage(NSString *title, NSString *detail) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = detail ?: L(@"macOS не сообщила причину.");
    [alert addButtonWithTitle:@"OK"];
    [NSApp activateIgnoringOtherApps:YES];
    alert.window.backgroundColor = AppWindowBackground();
    [alert runModal];
}

// This journal never receives addresses, application names or paths.
@interface EventJournal : NSObject
@property (strong) NSMutableArray<NSString *> *entries;
@property (copy) void (^changed)(void);
- (void)add:(NSString *)event;
- (NSString *)text;
@end

@implementation EventJournal
- (void)add:(NSString *)event {
    if (!self.entries) self.entries = [NSMutableArray array];
    if (self.entries.count == 150) [self.entries removeObjectAtIndex:0];
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"HH:mm:ss.SSS";
    });
    NSString *time = [formatter stringFromDate:NSDate.date];
    [self.entries addObject:[NSString stringWithFormat:@"%@  %@", time, event]];
    if (self.changed) self.changed();
}
- (NSString *)text {
    return [self.entries componentsJoinedByString:@"\n"] ?: @"";
}
@end

static BOOL IsIPAddress(NSString *sample, int family);

@interface NetworkDetails : NSObject
@property (strong) NSDate *last4;
@property (strong) NSDate *last6;
@property BOOL failed4;
@property BOOL failed6;
@property BOOL checking;
@property BOOL rechecking;
- (void)record:(NSString *)sample family:(int)family;
- (NSString *)lineForFamily:(int)family;
@end

@implementation NetworkDetails
- (void)record:(NSString *)sample family:(int)family {
    BOOL valid = IsIPAddress(sample, family);
    if (family == AF_INET) {
        self.failed4 = !valid;
        if (valid) self.last4 = NSDate.date;
    } else {
        self.failed6 = !valid;
        if (valid) self.last6 = NSDate.date;
    }
}
- (NSString *)lineForFamily:(int)family {
    NSDate *last = family == AF_INET ? self.last4 : self.last6;
    BOOL failed = family == AF_INET ? self.failed4 : self.failed6;
    NSString *state = L(@"Ещё не проверен");
    if (last) {
        NSString *time = [NSDateFormatter localizedStringFromDate:last dateStyle:NSDateFormatterNoStyle
            timeStyle:NSDateFormatterMediumStyle];
        state = [NSString stringWithFormat:failed || -last.timeIntervalSinceNow > 150 ?
            L(@"Данные устарели · проверен в %@") : L(@"Проверен в %@"), time];
    }
    if (failed) state = last ? [NSString stringWithFormat:L(@"Недоступен · %@"), state] : L(@"Недоступен");
    return [NSString stringWithFormat:@"%@ · %@", family == AF_INET ? @"IPv4" : @"IPv6", state];
}
@end

static void RequestIPNotificationAuthorization(void (^completion)(BOOL, NSError *)) {
    [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert
        completionHandler:^(BOOL granted, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(granted, error); });
        }];
}

static void ShowNotificationAuthorizationError(NSError *error) {
    ShowMessage(L(@"Уведомления недоступны"), error.localizedDescription ?:
        L(@"Разрешите уведомления для Route Shield в системных настройках и включите этот пункт снова."));
}

static NSString *ReleaseVersion(id tag) {
    if (![tag isKindOfClass:NSString.class]) return nil;
    NSString *value = tag;
    if ([value rangeOfString:@"\\Av?[0-9]+\\.[0-9]+\\.[0-9]+\\z"
                    options:NSRegularExpressionSearch].location == NSNotFound) return nil;
    return [value hasPrefix:@"v"] ? [value substringFromIndex:1] : value;
}

static NSString *CurrentAppVersion() {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
}

static NSString *const LastSeenVersionKey = @"LastSeenAppVersion";

static NSString *ReleaseNotesForLanguage(NSString *document, BOOL english) {
    NSString *heading = english ? @"## English" : @"## Русский";
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    BOOL collecting = NO;
    for (NSString *line in [document componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if ([line hasPrefix:@"## "]) {
            if (collecting) break;
            collecting = [line isEqualToString:heading];
        } else if (collecting && [line hasPrefix:@"- "]) {
            NSString *entry = [[line substringFromIndex:2] stringByReplacingOccurrencesOfString:@"`" withString:@""];
            [lines addObject:[@"• " stringByAppendingString:entry]];
        }
    }
    return [lines componentsJoinedByString:@"\n\n"];
}

static NSString *AvailableUpdateTag() {
    NSString *tag = [NSUserDefaults.standardUserDefaults stringForKey:LatestReleaseTagKey];
    NSString *latest = ReleaseVersion(tag);
    NSString *current = ReleaseVersion(CurrentAppVersion());
    return latest && current && [latest compare:current options:NSNumericSearch] == NSOrderedDescending ? tag : nil;
}

static NSString *ReleaseTagFromResponse(NSData *data) {
    if (!data) return nil;
    id response = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![response isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *release = response;
    if ([release[@"draft"] isEqual:@YES] || [release[@"prerelease"] isEqual:@YES]) return nil;
    id tag = release[@"tag_name"];
    return ReleaseVersion(tag) ? tag : nil;
}

static NSURL *ReleaseURL(NSString *tag) {
    if (!ReleaseVersion(tag)) return nil;
    NSString *address = [NSString stringWithFormat:@"%@/releases/tag/%@", RepositoryURL, tag];
    return [NSURL URLWithString:address];
}

static void CheckLatestRelease(void (^complete)(NSString *)) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = 10;
        config.timeoutIntervalForResource = 20;
        session = [NSURLSession sessionWithConfiguration:config];
    });
    NSString *repositoryPath = [NSURL URLWithString:RepositoryURL].path;
    NSURL *endpoint = [NSURL URLWithString:
        [NSString stringWithFormat:@"https://api.github.com/repos%@/releases/latest", repositoryPath]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:endpoint];
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [request setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"Route-Shield" forHTTPHeaderField:@"User-Agent"];
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        NSString *tag = !error && http.statusCode == 200 ? ReleaseTagFromResponse(data) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ complete(tag); });
    }] resume];
}

static NSFileHandle *AcquireMainInstanceLock(int *failure) {
    NSString *name = [NSBundle.mainBundle.bundleIdentifier stringByAppendingString:@".lock"];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd == -1) {
        *failure = errno;
        return nil;
    }
    if (flock(fd, LOCK_EX | LOCK_NB) == -1) {
        *failure = errno;
        close(fd);
        return nil;
    }
    return [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
}

static NSTask *NetworkRequest(NSString *endpoint, NSArray<NSString *> *options, NSPipe *pipe) {
    NSTask *curl = [[NSTask alloc] init];
    curl.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
    NSMutableArray<NSString *> *arguments = [@[@"-q", @"--noproxy", @"*",
        @"--fail", @"--silent", @"--connect-timeout", @"3", @"--max-time", @"6",
        @"--max-filesize", @"1024"] mutableCopy];
    [arguments addObjectsFromArray:options];
    [arguments addObject:endpoint];
    curl.arguments = arguments;
    curl.standardOutput = pipe;
    return curl;
}

static NSData *ReadNetworkResponse(NSTask *curl, NSPipe *pipe, int *exitStatus) {
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [curl waitUntilExit];
    *exitStatus = curl.terminationStatus;
    return *exitStatus == 0 ? data : nil;
}

static NSData *FetchNetworkData(NSString *endpoint, NSArray<NSString *> *options, int *exitStatus) {
    NSPipe *pipe = [NSPipe pipe];
    NSTask *curl = NetworkRequest(endpoint, options, pipe);
    if ([curl launchAndReturnError:nil]) return ReadNetworkResponse(curl, pipe, exitStatus);
    *exitStatus = -1;
    return nil;
}

static NSTask *IPRequest(int family, NSPipe *pipe) {
    // Use a fixed source per family so a provider change can't trigger an IP change.
    NSString *endpoint = family == AF_INET ? @"https://api.ipify.org" : @"https://ifconfig.me/ip";
    return NetworkRequest(endpoint, @[family == AF_INET ? @"-4" : @"-6"], pipe);
}

static NSString *IPResult(NSData *data, int status, int family) {
    if (status == -1) return L(@"Не удалось запустить curl");
    if (!data) return [NSString stringWithFormat:L(@"Не удалось получить (curl %d)"), status];

    NSString *address = Trim([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
    struct in6_addr parsed = {};
    char normalized[INET6_ADDRSTRLEN];
    if (address.length == 0 || inet_pton(family, address.UTF8String, &parsed) != 1 ||
        !inet_ntop(family, &parsed, normalized, sizeof(normalized))) {
        return L(@"Сервис не вернул адрес этого семейства");
    }
    return [NSString stringWithUTF8String:normalized];
}

static void DeliverNetworkResult(dispatch_block_t result) {
    // Deliver results even while AppKit is tracking the open menu.
    CFRunLoopRef mainLoop = CFRunLoopGetMain();
    NSArray *modes = @[NSRunLoopCommonModes, NSEventTrackingRunLoopMode];
    CFRunLoopPerformBlock(mainLoop, (__bridge CFArrayRef)modes, result);
    CFRunLoopWakeUp(mainLoop);
}

static NSString *DisplayedAddress(NSString *sample, int family) {
    return [InterfacePreferences() boolForKey:MaskAddressesKey] && IsIPAddress(sample, family) ?
        L(@"Адрес скрыт") : sample;
}

static void RunNetworkChecks(NSString *(^lookup)(int), void (^complete)(NSString *, NSString *)) {
    dispatch_group_t checks = dispatch_group_create();
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    __block NSString *ipv4 = nil;
    __block NSString *ipv6 = nil;
    dispatch_group_async(checks, queue, ^{ ipv4 = lookup(AF_INET); });
    dispatch_group_async(checks, queue, ^{ ipv6 = lookup(AF_INET6); });
    dispatch_group_notify(checks, queue, ^{ DeliverNetworkResult(^{ complete(ipv4, ipv6); }); });
}

static NSTask *StartIPProbe(int family, void (^complete)(NSString *)) {
    NSPipe *pipe = [NSPipe pipe];
    NSTask *curl = IPRequest(family, pipe);
    if (![curl launchAndReturnError:nil]) {
        DeliverNetworkResult(^{ complete(IPResult(nil, -1, family)); });
        return nil;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int status;
        NSData *data = ReadNetworkResponse(curl, pipe, &status);
        NSString *sample = IPResult(data, status, family);
        DeliverNetworkResult(^{ complete(sample); });
    });
    return curl;
}

static void CheckIPs(void (^complete)(NSString *, NSString *)) {
    __block NSString *ipv4 = nil;
    __block NSString *ipv6 = nil;
    StartIPProbe(AF_INET, ^(NSString *sample) {
        ipv4 = sample;
        if (ipv6) complete(ipv4, ipv6);
    });
    StartIPProbe(AF_INET6, ^(NSString *sample) {
        ipv6 = sample;
        if (ipv4) complete(ipv4, ipv6);
    });
}

static BOOL IsIPAddress(NSString *sample, int family) {
    struct in6_addr parsed = {};
    return sample.length > 0 && inet_pton(family, sample.UTF8String, &parsed) == 1;
}

static NSString *CountryCodeFromResponse(NSData *data) {
    if (!data) return nil;
    id response = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    id code = [response isKindOfClass:NSDictionary.class] ? response[@"country"] : nil;
    return [code isKindOfClass:NSString.class] && [NSLocale.ISOCountryCodes containsObject:code] ? code : nil;
}

static NSString *LookupCountryCode(NSString *address) {
    static NSCache<NSString *, NSString *> *countries;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        countries = [[NSCache alloc] init];
        countries.countLimit = 64;
    });
    NSString *code = [countries objectForKey:address];
    if (code) return code;

    // The caller supplies a validated IP literal, so it is safe as a single URL path component.
    NSString *endpoint = [@"https://api.country.is/" stringByAppendingString:address];
    int status;
    code = CountryCodeFromResponse(FetchNetworkData(endpoint, @[], &status));
    if (code) [countries setObject:code forKey:address];
    return code;
}

static NSString *CountryLine(NSString *detail) {
    return [NSString stringWithFormat:L(@"Страна по IP: %@"), detail];
}

static NSString *CountryName(NSString *code) {
    if (!code) return L(@"не определена");
    NSLocale *locale = [NSLocale localeWithLocaleIdentifier:UsesEnglish() ? @"en" : @"ru"];
    return [locale localizedStringForCountryCode:code] ?: code;
}

static NSString *ConnectionCountryBlock(NSString *country4, NSString *country6) {
    return [NSString stringWithFormat:@"%@\nIPv4: %@\nIPv6: %@", L(@"Страна соединения:"), country4, country6];
}

static NSString *CountrySummary(NSString *code4, NSString *code6, BOOL hasIPv4, BOOL hasIPv6) {
    if (hasIPv4 && hasIPv6 && (code4 || code6) && ![code4 isEqualToString:code6]) {
        return CountryLine([NSString stringWithFormat:@"IPv4: %@ · IPv6: %@",
            CountryName(code4), CountryName(code6)]);
    }
    return CountryLine(CountryName(code4 ?: code6));
}

static void CheckCountries(NSString *ipv4, NSString *ipv6, void (^complete)(NSString *, NSString *)) {
    BOOL hasIPv4 = IsIPAddress(ipv4, AF_INET);
    BOOL hasIPv6 = IsIPAddress(ipv6, AF_INET6);
    if (!hasIPv4 && !hasIPv6) {
        complete(nil, nil);
        return;
    }
    RunNetworkChecks(^NSString *(int family) {
        if (family == AF_INET) return hasIPv4 ? LookupCountryCode(ipv4) : nil;
        return hasIPv6 ? LookupCountryCode(ipv6) : nil;
    }, complete);
}

static BOOL UpdateKnownAddress(NSString *sample, int family, NSString *__strong *previous) {
    if (!IsIPAddress(sample, family)) return NO;
    BOOL changed = *previous && ![*previous isEqualToString:sample];
    *previous = sample;
    return changed;
}

static NSString *IPNotificationBody(NotificationDetails details, NSString *ipv4, NSString *ipv6, NSString *country) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (details != NotificationDetailsCountry) {
        if (ipv4) [lines addObject:[@"IPv4: " stringByAppendingString:ipv4]];
        if (ipv6) [lines addObject:[@"IPv6: " stringByAppendingString:ipv6]];
    }
    if (details != NotificationDetailsAddress && country) [lines addObject:country];
    return lines.count ? [lines componentsJoinedByString:@"\n"] : L(@"Внешний IP недоступен.");
}

static void CheckNotificationBody(NotificationDetails details, NSString *ipv4, NSString *ipv6,
                                  void (^complete)(NSString *)) {
    if (details == NotificationDetailsCountry || details == NotificationDetailsAddressAndCountry) {
        CheckCountries(ipv4, ipv6, ^(NSString *code4, NSString *code6) {
            NSString *country = CountrySummary(code4, code6, ipv4 != nil, ipv6 != nil);
            complete(IPNotificationBody(details, ipv4, ipv6, country));
        });
    } else {
        complete(IPNotificationBody(details, ipv4, ipv6, nil));
    }
}

static NSView *StackContent(NSArray<NSView *> *controls, CGFloat padding) {
    NSView *view = [[WindowSurface alloc] initWithFrame:NSZeroRect];
    NSStackView *stack = [NSStackView stackViewWithViews:controls];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:padding],
        [stack.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-padding],
        [stack.topAnchor constraintEqualToAnchor:view.topAnchor constant:padding],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:view.bottomAnchor constant:-padding]
    ]];
    return view;
}

static NSTabViewItem *SettingsTab(NSString *identifier, NSString *title, NSArray<NSView *> *controls) {
    NSTabViewItem *tab = [[NSTabViewItem alloc] initWithIdentifier:identifier];
    tab.label = title;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.scrollerStyle = NSScrollerStyleOverlay;
    scroll.drawsBackground = NO;
    SettingsDocument *document = [[SettingsDocument alloc] initWithFrame:NSZeroRect];
    document.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.documentView = document;
    NSStackView *stack = [NSStackView stackViewWithViews:controls];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [document addSubview:stack];
    for (NSView *control in controls) {
        if ([control isKindOfClass:SettingsCard.class] || [control isKindOfClass:NSScrollView.class])
            [control.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
    }
    [NSLayoutConstraint activateConstraints:@[
        [document.widthAnchor constraintEqualToAnchor:scroll.contentView.widthAnchor],
        [document.leadingAnchor constraintEqualToAnchor:scroll.contentView.leadingAnchor],
        [document.topAnchor constraintEqualToAnchor:scroll.contentView.topAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:document.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:document.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:document.topAnchor constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:document.bottomAnchor constant:-16]
    ]];
    tab.view = scroll;
    return tab;
}

static NSString *CloseModeHelp() {
    return L(@"Экстренное быстрее разрывает соединения, но может потерять несохранённые данные. Безопасное даёт приложению сохранить изменения, но оно может ждать ответа или остаться открытым.");
}

static NSTextField *CloseModeDescription() {
    NSTextField *label = [NSTextField wrappingLabelWithString:CloseModeHelp()];
    label.preferredMaxLayoutWidth = 460;
    label.textColor = NSColor.secondaryLabelColor;
    return label;
}

static NSPopUpButton *CloseModePicker(BOOL safe, id target, SEL action, NSString *label) {
    NSPopUpButton *mode = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [mode addItemsWithTitles:@[L(@"Экстренное"), L(@"Безопасное")]];
    [mode selectItemAtIndex:safe ? 1 : 0];
    mode.target = target;
    mode.action = action;
    [mode setAccessibilityLabel:label];
    return mode;
}

@interface SettingsHelpView : NSView
@end
@implementation SettingsHelpView
- (NSView *)hitTest:(NSPoint)point {
    // The entire padded view owns the tooltip, including the space inside the symbol.
    return [super hitTest:point] ? self : nil;
}
@end

static NSView *SettingsHelpIcon(NSString *help) {
    SettingsHelpView *view = [[SettingsHelpView alloc] initWithFrame:NSZeroRect];
    view.toolTip = help;
    [view setAccessibilityElement:YES];
    [view setAccessibilityLabel:help];
    [view.widthAnchor constraintEqualToConstant:24].active = YES;
    [view.heightAnchor constraintEqualToConstant:24].active = YES;

    NSImage *symbol = [NSImage imageWithSystemSymbolName:@"exclamationmark.circle" accessibilityDescription:nil];
    NSImageView *icon = [NSImageView imageViewWithImage:symbol];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.contentTintColor = NSColor.secondaryLabelColor;
    [icon setAccessibilityElement:NO];
    [view addSubview:icon];
    [NSLayoutConstraint activateConstraints:@[
        [icon.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:15],
        [icon.heightAnchor constraintEqualToConstant:15]
    ]];
    return view;
}

static NSView *SettingsRow(NSString *title, NSImage *icon, NSArray<NSView *> *controls,
                           NSString *help = nil, NSArray<NSString *> *subtitles = nil) {
    NSTextField *label = [NSTextField labelWithString:title];
    label.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.toolTip = title;
    [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSMutableArray<NSView *> *views = [NSMutableArray array];
    if (icon) {
        NSImageView *image = [NSImageView imageViewWithImage:icon];
        image.imageScaling = NSImageScaleProportionallyUpOrDown;
        [image.widthAnchor constraintEqualToConstant:18].active = YES;
        [image.heightAnchor constraintEqualToConstant:18].active = YES;
        [views addObject:image];
    }
    NSView *heading = label;
    if (subtitles.count) {
        NSMutableArray<NSView *> *lines = [NSMutableArray arrayWithObject:label];
        for (NSString *subtitle in subtitles) {
            NSTextField *secondary = [NSTextField labelWithString:subtitle];
            secondary.textColor = NSColor.secondaryLabelColor;
            secondary.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
            secondary.lineBreakMode = NSLineBreakByTruncatingTail;
            secondary.toolTip = subtitle;
            [secondary setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                forOrientation:NSLayoutConstraintOrientationHorizontal];
            [lines addObject:secondary];
        }
        NSStackView *text = [NSStackView stackViewWithViews:lines];
        text.orientation = NSUserInterfaceLayoutOrientationVertical;
        text.alignment = NSLayoutAttributeLeading;
        text.spacing = 3;
        heading = text;
    }
    [views addObject:heading];
    if (help) [views addObject:SettingsHelpIcon(help)];
    if (controls.count) {
        NSView *spacer = [[NSView alloc] initWithFrame:NSZeroRect];
        [spacer.widthAnchor constraintGreaterThanOrEqualToConstant:0].active = YES;
        [views addObject:spacer];
    }
    for (NSView *control in controls) {
        [control setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [views addObject:control];
    }
    NSStackView *row = [NSStackView stackViewWithViews:views];
    row.edgeInsets = NSEdgeInsetsMake(9, 12, 9, 12);
    row.spacing = 10;
    if (help) [row setCustomSpacing:3 afterView:heading];
    if (controls.count) {
        NSView *last = controls.lastObject;
        [last.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-12].active = YES;
    }
    return row;
}

static NSView *SettingsGroup(NSArray<NSView *> *rows) {
    SettingsCard *card = [[SettingsCard alloc] initWithFrame:NSZeroRect];
    card.orientation = NSUserInterfaceLayoutOrientationVertical;
    card.alignment = NSLayoutAttributeLeading;
    card.spacing = 0;
    for (NSView *row in rows) {
        if (card.arrangedSubviews.count) {
            NSBox *line = [[NSBox alloc] initWithFrame:NSZeroRect];
            line.boxType = NSBoxSeparator;
            [card addArrangedSubview:line];
            [line.widthAnchor constraintEqualToAnchor:card.widthAnchor constant:-12].active = YES;
        }
        [card addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:card.widthAnchor].active = YES;
    }
    return card;
}

// Keep the checked state visible when the settings window loses focus.
@interface AccentSwitch : NSButton
@end

@implementation AccentSwitch

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self setButtonType:NSButtonTypeSwitch];
        self.title = @"";
        self.bordered = NO;
        self.focusRingType = NSFocusRingTypeExterior;
    }
    return self;
}

- (NSSize)intrinsicContentSize {
    return NSMakeSize(38, 22);
}

- (NSRect)trackRect {
    NSSize size = self.intrinsicContentSize;
    return NSMakeRect(NSMidX(self.bounds) - size.width / 2, NSMidY(self.bounds) - size.height / 2,
        size.width, size.height);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect track = [self trackRect];
    BOOL on = self.state == NSControlStateValueOn;
    NSColor *fill = NSColor.tertiaryLabelColor;
    if (on && self.enabled) {
        NSColor *accent = [NSColor.controlAccentColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        fill = accent.saturationComponent > 0.1 ? accent : NSColor.systemBlueColor;
    }
    [fill setFill];
    CGFloat radius = NSHeight(track) / 2;
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:track xRadius:radius yRadius:radius];
    [outline fill];
    [NSColor.separatorColor setStroke];
    [outline stroke];

    CGFloat inset = 3;
    CGFloat diameter = NSHeight(track) - 2 * inset;
    CGFloat x = on ? NSMaxX(track) - inset - diameter : NSMinX(track) + inset;
    [(self.enabled ? NSColor.whiteColor : [NSColor.whiteColor colorWithAlphaComponent:0.6]) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x, NSMinY(track) + inset, diameter, diameter)] fill];
}

- (BOOL)sendAction:(SEL)action to:(id)target {
    [self setNeedsDisplay:YES];
    return [super sendAction:action to:target];
}

- (NSRect)focusRingMaskBounds {
    return [self trackRect];
}

- (void)drawFocusRingMask {
    [NSColor.blackColor setFill];
    NSRect track = [self trackRect];
    CGFloat radius = NSHeight(track) / 2;
    [[NSBezierPath bezierPathWithRoundedRect:track xRadius:radius yRadius:radius] fill];
}

@end

static AccentSwitch *SettingsSwitch(NSString *title, BOOL on, id target, SEL action) {
    AccentSwitch *toggle = [[AccentSwitch alloc] initWithFrame:NSZeroRect];
    toggle.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    toggle.target = target;
    toggle.action = action;
    [toggle setAccessibilityLabel:title];
    return toggle;
}

@interface ClosingRuleSwitch : AccentSwitch
@property (copy) NSString *appID;
@property BOOL ipChange;
@end
@implementation ClosingRuleSwitch
@end

@interface ClosingRulePicker : NSPopUpButton
@property (copy) NSString *appID;
@property BOOL ipChange;
@end
@implementation ClosingRulePicker
@end

typedef void (^IPChangeCompletion)(NSString *, NSString *);

@interface IPMonitor : NSObject
- (instancetype)initWithHandler:(IPChangeCompletion (^)(void))handler
    details:(NetworkDetails *)details journal:(EventJournal *)journal;
@property (copy) void (^statusChanged)(void);
- (void)checkWithResult:(void (^)(NSString *, NSString *))result;
- (void)stop;
- (void)networkChanged;
@end

static void NetworkChanged(SCDynamicStoreRef store, CFArrayRef keys, void *info) {
    (void)store;
    (void)keys;
    [(__bridge IPMonitor *)info networkChanged];
}

@implementation IPMonitor {
    IPChangeCompletion (^_handler)(void);
    void (^_showResult)(NSString *, NSString *);
    SCDynamicStoreRef _store;
    CFRunLoopSourceRef _source;
    nw_path_monitor_t _pathMonitor;
    NSTimer *_periodic;
    NSTimer *_debounce;
    NSTimer *_retry;
    NSTask *_ipv4Probe;
    NSTask *_ipv6Probe;
    id _wakeObserver;
    NSString *_lastIPv4;
    NSString *_lastIPv6;
    NSUInteger _networkRevision;
    NSTimeInterval _lastProbeStart;
    BOOL _checking;
    NetworkDetails *_details;
    EventJournal *_journal;
}

- (instancetype)initWithHandler:(IPChangeCompletion (^)(void))handler
    details:(NetworkDetails *)details journal:(EventJournal *)journal {
    self = [super init];
    if (!self) return nil;
    _handler = [handler copy];
    _details = details;
    _journal = journal;

    SCDynamicStoreContext context = {};
    context.info = (__bridge void *)self;
    _store = SCDynamicStoreCreate(nullptr, (__bridge CFStringRef)GuardName, NetworkChanged, &context);
    NSArray *patterns = @[@"State:/Network/(Global|Service/[^/]+|Interface/[^/]+)/(IPv4|IPv6|DNS|Link|PPP|IPSec|VPN|Proxies)$"];
    if (_store && SCDynamicStoreSetNotificationKeys(_store, nullptr, (__bridge CFArrayRef)patterns)) {
        _source = SCDynamicStoreCreateRunLoopSource(nullptr, _store, 0);
        if (_source) CFRunLoopAddSource(CFRunLoopGetMain(), _source, kCFRunLoopCommonModes);
    }

    __weak IPMonitor *weakSelf = self;
    _pathMonitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(_pathMonitor, dispatch_get_main_queue());
    __block BOOL receivedInitialPath = NO;
    nw_path_monitor_set_update_handler(_pathMonitor, ^(nw_path_t path) {
        (void)path;
        if (receivedInitialPath) [weakSelf networkChanged];
        receivedInitialPath = YES;
    });
    nw_path_monitor_start(_pathMonitor);
    _wakeObserver = [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *notification) {
            (void)notification;
            [weakSelf networkChanged];
        }];
    _periodic = [NSTimer timerWithTimeInterval:FastIPCheckInterval repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        IPMonitor *monitor = weakSelf;
        if (!monitor || monitor->_checking || monitor->_debounce.valid) return;
        NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - monitor->_lastProbeStart;
        NSString *problem = nil;
        BOOL shouldCheck = elapsed >= IdleIPCheckInterval;
        if (!shouldCheck && [NSUserDefaults.standardUserDefaults boolForKey:ForceCloseOnIPChangeKey]) {
            NSDictionary *rules = ClosingModeForEvent(YES) == AppCloseIndividual ? ClosingRules(YES) : nil;
            for (NSRunningApplication *app in RunningTrackedApps(&problem)) {
                if (!rules || [rules[app.bundleIdentifier] integerValue] > 0) {
                    shouldCheck = YES;
                    break;
                }
            }
        }
        if (shouldCheck) {
            [monitor checkAfterNetworkChange:NO];
        }
    }];
    _periodic.tolerance = 1;
    [NSRunLoop.mainRunLoop addTimer:_periodic forMode:NSRunLoopCommonModes];
    [self checkAfterNetworkChange:NO];
    return self;
}

- (void)stop {
    _details.checking = _details.rechecking = NO;
    _handler = nil;
    _showResult = nil;
    [self cancelProbes];
    if (_pathMonitor) {
        nw_path_monitor_cancel(_pathMonitor);
        _pathMonitor = nil;
    }
    [_periodic invalidate];
    [_debounce invalidate];
    [_retry invalidate];
    if (_wakeObserver) {
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:_wakeObserver];
        _wakeObserver = nil;
    }
    if (_source) {
        CFRunLoopSourceInvalidate(_source);
        CFRelease(_source);
        _source = nullptr;
    }
    if (_store) {
        CFRelease(_store);
        _store = nullptr;
    }
}

- (void)cancelProbes {
    _networkRevision++;
    if (_ipv4Probe.running) [_ipv4Probe terminate];
    if (_ipv6Probe.running) [_ipv6Probe terminate];
    _ipv4Probe = nil;
    _ipv6Probe = nil;
    _checking = NO;
}

- (void)networkChanged {
    if (!_handler || _debounce.valid) return;
    [_journal add:L(@"Изменение сети или выход из сна")];
    _details.rechecking = YES;
    if (self.statusChanged) self.statusChanged();
    [self cancelProbes];
    [_retry invalidate];
    NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - _lastProbeStart;
    NSTimeInterval delay = MAX(0.15, MinimumIPProbeSpacing - elapsed);
    __weak IPMonitor *weakSelf = self;
    _debounce = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
        (void)timer;
        IPMonitor *monitor = weakSelf;
        if (!monitor) return;
        monitor->_debounce = nil;
        [monitor checkAfterNetworkChange:YES];
    }];
    [NSRunLoop.mainRunLoop addTimer:_debounce forMode:NSRunLoopCommonModes];
}

- (void)checkWithResult:(void (^)(NSString *, NSString *))result {
    _showResult = [result copy];
    [self checkAfterNetworkChange:NO];
}

- (void)checkAfterNetworkChange:(BOOL)networkChange {
    if (!_handler || _debounce.valid || _checking) return;
    [_retry invalidate];
    _checking = YES;
    _details.checking = YES;
    [_journal add:L(@"Начата проверка IP")];
    if (self.statusChanged) self.statusChanged();
    _lastProbeStart = NSProcessInfo.processInfo.systemUptime;
    NSUInteger revision = _networkRevision;
    __weak IPMonitor *weakSelf = self;
    __block NSInteger outstanding = 2;
    __block NSString *ipv4 = nil;
    __block NSString *ipv6 = nil;
    __block NSString *changed4 = nil;
    __block NSString *changed6 = nil;
    __block IPChangeCompletion finishChange = nil;
    void (^receive)(int, NSString *) = ^(int family, NSString *sample) {
        IPMonitor *monitor = weakSelf;
        BOOL current = monitor && monitor->_handler && revision == monitor->_networkRevision;
        if (current) {
            [monitor->_details record:sample family:family];
            [monitor->_journal add:[NSString stringWithFormat:@"%@ · %@", family == AF_INET ? @"IPv4" : @"IPv6",
                IsIPAddress(sample, family) ? L(@"адрес получен") : L(@"запрос не удался")]];
            if (monitor.statusChanged) monitor.statusChanged();
            if (family == AF_INET) {
                ipv4 = sample;
                if (UpdateKnownAddress(sample, family, &monitor->_lastIPv4)) changed4 = sample;
            } else {
                ipv6 = sample;
                if (UpdateKnownAddress(sample, family, &monitor->_lastIPv6)) changed6 = sample;
            }
            // Start termination on the first confirmed change and finish the alert with both results.
            if ((changed4 || changed6) && !finishChange) finishChange = monitor->_handler();
        }
        if (--outstanding != 0) return;
        if (finishChange) finishChange(changed4, changed6);
        if (!current) return;
        monitor->_checking = NO;
        monitor->_details.checking = monitor->_details.rechecking = NO;
        if (monitor.statusChanged) monitor.statusChanged();
        monitor->_ipv4Probe = nil;
        monitor->_ipv6Probe = nil;
        void (^showResult)(NSString *, NSString *) = monitor->_showResult;
        monitor->_showResult = nil;
        if (showResult) showResult(ipv4, ipv6);
        if (networkChange && !finishChange) [monitor retryAfterNetworkChange];
    };
    _ipv4Probe = StartIPProbe(AF_INET, ^(NSString *sample) { receive(AF_INET, sample); });
    _ipv6Probe = StartIPProbe(AF_INET6, ^(NSString *sample) { receive(AF_INET6, sample); });
}

- (void)retryAfterNetworkChange {
    __weak IPMonitor *weakSelf = self;
    _retry = [NSTimer timerWithTimeInterval:0.75 repeats:NO block:^(NSTimer *timer) {
        (void)timer;
        [weakSelf checkAfterNetworkChange:NO];
    }];
    [NSRunLoop.mainRunLoop addTimer:_retry forMode:NSRunLoopCommonModes];
}
@end

@interface TrackedAppTile : NSCollectionViewItem
@property (strong) NSButton *removeButton;
@end

@implementation TrackedAppTile

- (void)loadView {
    NSView *view = [[NSView alloc] initWithFrame:NSZeroRect];
    self.view = view;

    NSImageView *icon = [[NSImageView alloc] initWithFrame:NSZeroRect];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    self.imageView = icon;
    [view addSubview:icon];

    NSTextField *name = [NSTextField wrappingLabelWithString:@""];
    name.alignment = NSTextAlignmentCenter;
    name.preferredMaxLayoutWidth = 104;
    name.maximumNumberOfLines = 2;
    name.lineBreakMode = NSLineBreakByWordWrapping;
    ((NSTextFieldCell *)name.cell).truncatesLastVisibleLine = YES;
    name.translatesAutoresizingMaskIntoConstraints = NO;
    self.textField = name;
    [view addSubview:name];

    NSImage *cross = [NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:nil];
    [cross setTemplate:YES];
    self.removeButton = [NSButton buttonWithImage:cross target:nil action:nullptr];
    self.removeButton.bordered = NO;
    self.removeButton.contentTintColor = NSColor.systemRedColor;
    self.removeButton.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:self.removeButton];

    [NSLayoutConstraint activateConstraints:@[
        [icon.topAnchor constraintEqualToAnchor:view.topAnchor constant:9],
        [icon.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],
        [icon.widthAnchor constraintEqualToConstant:48],
        [icon.heightAnchor constraintEqualToConstant:48],
        [name.topAnchor constraintEqualToAnchor:icon.bottomAnchor constant:6],
        [name.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:3],
        [name.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-3],
        [name.bottomAnchor constraintLessThanOrEqualToAnchor:view.bottomAnchor],
        [self.removeButton.centerXAnchor constraintEqualToAnchor:icon.trailingAnchor],
        [self.removeButton.topAnchor constraintEqualToAnchor:view.topAnchor],
        [self.removeButton.widthAnchor constraintEqualToConstant:26],
        [self.removeButton.heightAnchor constraintEqualToConstant:26]
    ]];
}

@end

@interface AppStatusMenuRow : NSView
@property (strong) NSImage *appIcon;
@property (copy) NSString *appTitle;
@property BOOL running;
- (NSRect)activityRect;
@end

@implementation AppStatusMenuRow

- (NSRect)activityRect {
    return NSMakeRect(NSMaxX(self.bounds) - 19, NSMidY(self.bounds) - 4, 8, 8);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSMenuItem *item = self.enclosingMenuItem;
    BOOL highlighted = item.enabled && item.highlighted;
    if (highlighted) {
        [NSColor.selectedContentBackgroundColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 4, 0) xRadius:6 yRadius:6] fill];
    }
    if (self.appIcon) {
        [self.appIcon drawInRect:NSMakeRect(16, NSMidY(self.bounds) - 7, 14, 14)
            fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1
            respectFlipped:YES hints:nil];
    }
    NSFont *font = [NSFont menuFontOfSize:0];
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineBreakMode = NSLineBreakByTruncatingTail;
    NSColor *color = highlighted ? NSColor.alternateSelectedControlTextColor :
        item.enabled ? NSColor.labelColor : NSColor.disabledControlTextColor;
    NSDictionary *attributes = @{NSFontAttributeName:font, NSForegroundColorAttributeName:color,
        NSParagraphStyleAttributeName:style};
    CGFloat height = ceil([self.appTitle sizeWithAttributes:attributes].height);
    // AppKit places the text baseline below the visual center of the menu font's line box.
    CGFloat textY = floor(NSMidY(self.bounds) - height / 2 + 3);
    [self.appTitle drawWithRect:NSMakeRect(37, textY,
        MAX(0, NSMinX([self activityRect]) - 45), height) options:NSStringDrawingTruncatesLastVisibleLine
        attributes:attributes];
    [(self.running ? NSColor.systemGreenColor : NSColor.systemRedColor) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:[self activityRect]] fill];
}

- (void)mouseDown:(NSEvent *)event {
    (void)event;
}

- (BOOL)accessibilityPerformPress {
    NSMenuItem *item = self.enclosingMenuItem;
    if (!item.enabled || !item.action) return NO;
    [item.menu cancelTracking];
    return [NSApp sendAction:item.action to:item.target from:item];
}

- (void)mouseUp:(NSEvent *)event {
    if (NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds))
        [self accessibilityPerformPress];
}

@end

@interface GuardApp : NSObject <NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, NSDraggingDestination,
    NSCollectionViewDataSource, UNUserNotificationCenterDelegate, NSTabViewDelegate>
@property (copy) NSString *shortcutTarget;
@property (strong) NSStatusItem *statusItem;
@property (strong) NSPanel *addPanel;
@property (strong) NSWindow *settingsWindow;
@property (strong) NSTabView *settingsTabs;
@property (strong) NSWindow *welcomeWindow;
@property WelcomeStep welcomeStep;
@property BOOL welcomeNotificationsEnabled;
@property NotificationDetails welcomeNotificationDetails;
@property BOOL welcomeForceCloseEnabled;
@property BOOL welcomeSafeClose;
@property (strong) id sleepObserver;
@property (strong) NSBox *dropBox;
@property (strong) NSTextField *dropStatus;
@property (strong) NSCollectionView *trackedAppsGrid;
@property (strong) NSTextField *trackedAppsEmptyLabel;
@property (copy) NSArray<NSString *> *trackedAppIDs;
@property (strong) NSMutableDictionary<NSString *, NSURL *> *droppedAppURLs;
@property (strong) NSWindow *prompt;
@property (strong) NSTextField *ipv4;
@property (strong) NSTextField *ipv6;
@property (strong) NSTextField *country;
@property (strong) NSTextField *promptHelp;
@property NSUInteger promptCheckRevision;
@property (strong) NSButton *refreshButton;
@property (strong) NSButton *openButton;
@property (copy) NSArray<NSString *> *pendingTargets;
@property BOOL opening;
@property BOOL requestingNotifications;
@property BOOL testingNotification;
@property BOOL checkingForUpdate;
@property BOOL updateResultRequested;
@property BOOL checkingUpdateNoticePermission;
@property (weak) NSButton *updateButton;
@property (strong) NSTimer *updateCheckTimer;
@property (strong) NSTimer *updateNoticeTimer;
@property (strong) IPMonitor *ipMonitor;
@property (strong) NSDate *lastIPChange;
@property (weak) NSMenuItem *ipChangeItem;
@property (weak) NSMenuItem *highlightedAppItem;
@property (strong) NetworkDetails *networkDetails;
@property (strong) EventJournal *journal;
@property (weak) NSTextView *journalView;
@property (weak) NSMenu *detailsMenu;
@property (copy) NSArray<NSString *> *reopenApps;
@property (weak) NSMenuItem *reopenItem;
@property NSUInteger closeEvent;
@property BOOL checkingMenu;
@property (copy) void (^displayMenuResult)(NSString *, NSString *);
@property (strong) NSMutableSet<NSNumber *> *closingPIDs;
@end

@implementation GuardApp

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    (void)notification;
    if (![NSBundle.mainBundle objectForInfoDictionaryKey:TargetBundleIDKey]) {
        UNUserNotificationCenter.currentNotificationCenter.delegate = self;
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    self.shortcutTarget = [NSBundle.mainBundle objectForInfoDictionaryKey:TargetBundleIDKey];
    if (self.shortcutTarget) {
        [self askToOpen:self.shortcutTarget];
        return;
    }
    NSUserDefaults *settings = InterfacePreferences();
    if (![settings objectForKey:WelcomeCompletedKey]) {
        BOOL hasPreviousSetup = [settings objectForKey:LanguageKey] ||
            [settings objectForKey:NotifyIPChangesKey] || [settings objectForKey:ForceCloseOnIPChangeKey] ||
            [NSFileManager.defaultManager fileExistsAtPath:ConfigURL().path];
        [settings setBool:hasPreviousSetup forKey:WelcomeCompletedKey];
    }
    if ([settings boolForKey:WelcomeCompletedKey]) {
        [self startMenuBar];
        [self showReleaseNotesAfterUpdate];
    } else {
        [self showWelcome];
    }
}

- (void)showReleaseNotesAfterUpdate {
    NSUserDefaults *settings = InterfacePreferences();
    NSString *version = ReleaseVersion(CurrentAppVersion());
    // Versions without this preference predate the release notes window.
    NSString *previous = ReleaseVersion([settings stringForKey:LastSeenVersionKey]) ?: @"1.4.1";
    if (!version || [version compare:previous options:NSNumericSearch] != NSOrderedDescending) return;

    NSURL *resource = [NSBundle.mainBundle URLForResource:@"RELEASE_NOTES" withExtension:@"md"];
    NSString *document = resource ? [NSString stringWithContentsOfURL:resource encoding:NSUTF8StringEncoding error:nil] : nil;
    NSString *notes = ReleaseNotesForLanguage(document, UsesEnglish());
    if (!notes.length) return;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:L(@"Что нового в Route Shield %@"), version];
    [alert addButtonWithTitle:@"OK"];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 460, 290)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    NSTextView *text = [[NSTextView alloc] initWithFrame:scroll.contentView.bounds];
    text.editable = NO;
    text.verticallyResizable = YES;
    text.autoresizingMask = NSViewWidthSizable;
    text.textContainer.widthTracksTextView = YES;
    text.textContainerInset = NSMakeSize(10, 10);
    text.font = [NSFont systemFontOfSize:NSFont.systemFontSize];
    text.backgroundColor = AppWindowBackground();
    text.string = notes;
    scroll.documentView = text;
    alert.accessoryView = scroll;
    [NSApp activateIgnoringOtherApps:YES];
    alert.window.backgroundColor = AppWindowBackground();
    [alert runModal];
    [settings setObject:version forKey:LastSeenVersionKey];
}

- (void)startMenuBar {
    self.networkDetails = [NetworkDetails new];
    self.journal = [EventJournal new];
    __weak GuardApp *owner = self;
    self.journal.changed = ^{
        NSTextView *view = owner.journalView;
        if (!view.window.visible || ![owner.settingsTabs.selectedTabViewItem.identifier isEqual:@"diagnostics"]) return;
        view.string = [owner.journal text];
        [view scrollRangeToVisible:NSMakeRange(view.string.length, 0)];
    };
    self.statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    self.statusItem.button.image = [NSImage imageWithSystemSymbolName:@"shield" accessibilityDescription:GuardName];
    self.statusItem.menu = [[NSMenu alloc] initWithTitle:GuardName];
    self.statusItem.menu.delegate = self;
    self.statusItem.menu.autoenablesItems = NO;
    self.statusItem.menu.showsStateColumn = NO;
    __weak GuardApp *weakSelf = self;
    self.sleepObserver = [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceWillSleepNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *notification) {
            (void)notification;
            [weakSelf closeAppsForSleep];
        }];
    [self updateIPMonitoring];
    [self updateAvailableReleaseIndicator];
    [self scheduleUpdateCheck];
    [self remindAboutUpdate];
}

- (NSMenuItem *)addItem:(NSString *)title action:(SEL)action toMenu:(NSMenu *)menu {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    item.enabled = action != nullptr;
    return item;
}

- (void)updateNetworkDetails {
    NetworkDetails *details = self.networkDetails;
    NSString *status = !self.ipMonitor ? L(@"Мониторинг выключен") :
        details.rechecking ? L(@"Перепроверка после изменения сети…") :
        details.checking ? L(@"Проверяю соединение…") : L(@"Мониторинг включён");
    if (self.checkingMenu && !details.rechecking) status = [status stringByAppendingFormat:@" · %@", L(@"Проверяю соединение…")];
    if (self.detailsMenu.numberOfItems != 3) return;
    [self.detailsMenu itemAtIndex:0].title = status;
    [self.detailsMenu itemAtIndex:1].title = [details lineForFamily:AF_INET];
    [self.detailsMenu itemAtIndex:2].title = [details lineForFamily:AF_INET6];
}

- (NSString *)ipChangeTitle {
    if (!self.lastIPChange) return L(@"Смена IP: не обнаружена");
    NSString *time = [NSDateFormatter localizedStringFromDate:self.lastIPChange
        dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle];
    return [NSString stringWithFormat:L(@"Смена IP: %@"), time];
}

- (void)menu:(NSMenu *)menu willHighlightItem:(NSMenuItem *)item {
    if (menu != self.statusItem.menu) return;
    [self.highlightedAppItem.view setNeedsDisplay:YES];
    [item.view setNeedsDisplay:YES];
    self.highlightedAppItem = item;
}

- (void)menuDidClose:(NSMenu *)menu {
    if (menu != self.statusItem.menu) return;
    if (self.reopenItem.representedObject == self.reopenApps) self.reopenApps = nil;
    self.reopenItem = nil;
    self.ipChangeItem = nil;
    self.highlightedAppItem = nil;
    self.displayMenuResult = nil;
}

- (void)reopenClosedApps:(NSMenuItem *)item {
    [self askToOpenTargets:item.representedObject];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    [self remindAboutUpdate];
    BOOL showIPv4 = ShowsConnectionField(ShowIPv4Key);
    BOOL showIPv6 = ShowsConnectionField(ShowIPv6Key);
    BOOL showCountry = ShowsConnectionField(ShowCountryKey);
    BOOL showConnection = showIPv4 || showIPv6 || showCountry;
    if (showConnection) [self addItem:L(@"Текущее соединение") action:nullptr toMenu:menu];
    NSMenuItem *ipv4Item = showIPv4 ? [self addItem:L(@"IPv4   Проверяю…") action:nullptr toMenu:menu] : nil;
    NSMenuItem *ipv6Item = showIPv6 ? [self addItem:L(@"IPv6   Проверяю…") action:nullptr toMenu:menu] : nil;
    NSMenuItem *country4Item = nil;
    NSMenuItem *country6Item = nil;
    if (showCountry) {
        [self addItem:L(@"Страна соединения:") action:nullptr toMenu:menu];
        country4Item = [self addItem:[@"IPv4: " stringByAppendingString:L(@"Определяю…")] action:nullptr toMenu:menu];
        country6Item = [self addItem:[@"IPv6: " stringByAppendingString:L(@"Определяю…")] action:nullptr toMenu:menu];
        country4Item.indentationLevel = 1;
        country6Item.indentationLevel = 1;
    }
    self.ipChangeItem = [self addItem:[self ipChangeTitle] action:nullptr toMenu:menu];
    NSMenuItem *detailsItem = [self addItem:L(@"Подробнее о сети") action:nullptr toMenu:menu];
    NSMenu *details = [[NSMenu alloc] initWithTitle:detailsItem.title];
    details.autoenablesItems = NO;
    for (int i = 0; i < 3; i++) [self addItem:@" " action:nullptr toMenu:details];
    detailsItem.submenu = details;
    detailsItem.enabled = YES;
    self.detailsMenu = details;
    [self updateNetworkDetails];

    if (self.reopenApps.count) {
        NSMenuItem *reopen = [self addItem:L(@"Открыть закрытые приложения…")
            action:@selector(reopenClosedApps:) toMenu:menu];
        reopen.representedObject = self.reopenApps;
        self.reopenItem = reopen;
    }
    __weak GuardApp *weakSelf = self;
    void (^display)(NSString *, NSString *) = ^(NSString *ipv4, NSString *ipv6) {
        ipv4Item.title = [@"IPv4   " stringByAppendingString:DisplayedAddress(ipv4, AF_INET)];
        ipv6Item.title = [@"IPv6   " stringByAppendingString:DisplayedAddress(ipv6, AF_INET6)];
        if (country4Item.menu) {
            CheckCountries(ipv4, ipv6, ^(NSString *code4, NSString *code6) {
                country4Item.title = [@"IPv4: " stringByAppendingString:CountryName(code4)];
                country6Item.title = [@"IPv6: " stringByAppendingString:CountryName(code6)];
            });
        }
    };
    if (self.ipMonitor) {
        [self.ipMonitor checkWithResult:display];
    } else {
        self.displayMenuResult = display;
        if (!self.checkingMenu) {
            self.checkingMenu = YES;
            [self.journal add:L(@"Начата проверка IP")];
            [self updateNetworkDetails];
            CheckIPs(^(NSString *ipv4, NSString *ipv6) {
                GuardApp *owner = weakSelf;
                if (!owner) return;
                owner.checkingMenu = NO;
                if (!owner.ipMonitor) {
                    [owner.networkDetails record:ipv4 family:AF_INET];
                    [owner.networkDetails record:ipv6 family:AF_INET6];
                    for (NSNumber *family in @[@(AF_INET), @(AF_INET6)]) {
                        BOOL four = family.intValue == AF_INET;
                        [owner.journal add:[NSString stringWithFormat:@"%@ · %@", four ? @"IPv4" : @"IPv6",
                            IsIPAddress(four ? ipv4 : ipv6, family.intValue) ?
                            L(@"адрес получен") : L(@"запрос не удался")]];
                    }
                }
                [owner updateNetworkDetails];
                if (owner.displayMenuResult) owner.displayMenuResult(ipv4, ipv6);
                owner.displayMenuResult = nil;
            });
        }
    }
    [menu addItem:NSMenuItem.separatorItem];

    NSString *problem = nil;
    NSArray<NSString *> *identifiers = ReadApps(&problem);
    if (identifiers.count == 0) {
        [self addItem:problem ?: L(@"Список приложений пуст") action:nullptr toMenu:menu];
    }
    NSSet *running = [NSSet setWithArray:[NSWorkspace.sharedWorkspace.runningApplications valueForKey:@"bundleIdentifier"]];
    for (NSString *identifier in identifiers) {
        NSURL *url = FindApp(identifier);
        NSString *title = url ? AppName(url) : [identifier stringByAppendingString:L(@" (не найдено)")];
        NSMenuItem *item = [self addItem:title action:url ? @selector(selectApp:) : nullptr toMenu:menu];
        item.representedObject = identifier;
        BOOL active = [running containsObject:identifier];
        NSString *state = active ? L(@"Запущено") : L(@"Не запущено");
        item.toolTip = state;
        CGFloat titleWidth = [title sizeWithAttributes:@{NSFontAttributeName:[NSFont menuFontOfSize:0]}].width;
        AppStatusMenuRow *row = [[AppStatusMenuRow alloc] initWithFrame:NSMakeRect(0, 0,
            MAX(165, MIN(315, ceil(titleWidth) + 65)), 24)];
        row.autoresizingMask = NSViewWidthSizable;
        row.appTitle = title;
        row.appIcon = url ? [NSWorkspace.sharedWorkspace iconForFile:url.path] : nil;
        row.running = active;
        row.toolTip = [NSString stringWithFormat:@"%@ · %@", title, state];
        [row setAccessibilityElement:YES];
        [row setAccessibilityRole:NSAccessibilityMenuItemRole];
        [row setAccessibilityLabel:[NSString stringWithFormat:@"%@, %@", title, state]];
        [row setAccessibilityEnabled:item.enabled];
        item.view = row;
    }

    [menu addItem:NSMenuItem.separatorItem];
    [self addItem:L(@"Добавить приложения…") action:@selector(showAddPanel) toMenu:menu];
    [self addItem:L(@"Создать или обновить ярлыки для Dock")
        action:identifiers.count ? @selector(createLaunchers) : nullptr toMenu:menu];
    [menu addItem:NSMenuItem.separatorItem];
    [self addItem:L(@"Настройки…") action:@selector(showSettings) toMenu:menu];
    [self addItem:[L(@"Выйти из ") stringByAppendingString:GuardName] action:@selector(quit) toMenu:menu];
    NSString *update = AvailableUpdateTag();
    if (update && ![update isEqualToString:[NSUserDefaults.standardUserDefaults stringForKey:DismissedUpdateTagKey]]) {
        [menu addItem:NSMenuItem.separatorItem];
        NSString *title = [NSString stringWithFormat:L(@"Доступна версия %@"), ReleaseVersion(update)];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(showUpdateSettings) keyEquivalent:@""];
        item.target = self;
        NSButton *open = [NSButton buttonWithTitle:title target:self action:@selector(openUpdateBanner)];
        open.bordered = NO;
        open.alignment = NSTextAlignmentLeft;
        open.contentTintColor = NSColor.controlAccentColor;
        NSButton *dismiss = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark"
            accessibilityDescription:L(@"Скрыть сообщение об обновлении")] target:self action:@selector(dismissUpdateBanner:)];
        dismiss.bordered = NO;
        dismiss.toolTip = L(@"Скрыть сообщение об обновлении");
        dismiss.identifier = update;
        CGFloat width = open.intrinsicContentSize.width + 60;
        NSView *row = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, MAX(225, width), 32)];
        open.frame = NSMakeRect(14, 0, row.bounds.size.width - 48, 32);
        open.autoresizingMask = NSViewWidthSizable;
        dismiss.frame = NSMakeRect(row.bounds.size.width - 30, 3, 24, 26);
        dismiss.autoresizingMask = NSViewMinXMargin;
        [row addSubview:open];
        [row addSubview:dismiss];
        item.view = row;
        [menu addItem:item];
    }
}

- (NSPopUpButton *)languagePicker {
    NSPopUpButton *languages = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [languages addItemsWithTitles:@[@"Русский", @"English"]];
    [languages selectItemAtIndex:UsesEnglish() ? 1 : 0];
    languages.target = self;
    languages.action = @selector(changeLanguage:);
    [languages setAccessibilityLabel:L(@"Язык интерфейса")];
    return languages;
}

- (NSStackView *)languageRow {
    NSPopUpButton *languages = [self languagePicker];
    NSStackView *row = [NSStackView stackViewWithViews:
        @[[NSTextField labelWithString:L(@"Язык интерфейса")], languages]];
    row.spacing = 12;
    return row;
}

- (void)showWelcome {
    NSUserDefaults *settings = InterfacePreferences();
    self.welcomeStep = WelcomeStepLanguage;
    self.welcomeNotificationsEnabled = [settings boolForKey:NotifyIPChangesKey];
    self.welcomeNotificationDetails = (NotificationDetails)[settings integerForKey:NotificationDetailsKey];
    self.welcomeForceCloseEnabled = [settings boolForKey:ForceCloseOnIPChangeKey];
    self.welcomeSafeClose = [settings boolForKey:SafeCloseKey];
    self.welcomeWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 530, 350)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.welcomeWindow.backgroundColor = AppWindowBackground();
    self.welcomeWindow.releasedWhenClosed = NO;
    self.welcomeWindow.delegate = self;
    self.welcomeWindow.title = GuardName;
    [self.welcomeWindow center];
    [self refreshWelcome];
    [NSApp activateIgnoringOtherApps:YES];
    [self.welcomeWindow makeKeyAndOrderFront:nil];
}

- (void)refreshWelcome {
    NSString *title;
    NSString *description;
    NSArray<NSView *> *options;
    switch (self.welcomeStep) {
        case WelcomeStepLanguage:
            title = L(@"Добро пожаловать в Route Shield");
            description = L(@"Route Shield показывает внешний IP в строке меню и перед запуском выбранных приложений. При смене IP он может уведомить вас и завершить эти приложения.");
            options = @[[self languageRow]];
            break;
        case WelcomeStepNotifications: {
            title = L(@"Уведомления о смене IP");
            description = L(@"Получайте уведомление при смене внешнего IP, например после подключения или отключения VPN.");
            NSButton *notify = [NSButton checkboxWithTitle:L(@"Уведомлять при смене IP")
                target:self action:@selector(changeWelcomeNotifications:)];
            notify.state = self.welcomeNotificationsEnabled ? NSControlStateValueOn : NSControlStateValueOff;
            notify.enabled = !self.requestingNotifications;
            options = @[notify, [self notificationDetailsRowWithSelection:self.welcomeNotificationDetails
                action:@selector(changeWelcomeNotificationDetails:)]];
            break;
        }
        case WelcomeStepForceClose: {
            title = L(@"Закрытие приложений");
            description = L(@"Route Shield может закрыть приложения из списка при смене внешнего IP, например после подключения или отключения VPN.");
            NSButton *forceClose = [NSButton checkboxWithTitle:L(@"Закрывать приложения при смене IP")
                target:self action:@selector(changeWelcomeForceClose:)];
            forceClose.state = self.welcomeForceCloseEnabled ? NSControlStateValueOn : NSControlStateValueOff;
            options = @[forceClose, CloseModePicker(self.welcomeSafeClose, self, @selector(changeWelcomeCloseMode:), L(@"Режим закрытия при смене IP")),
                CloseModeDescription()];
            break;
        }
    }

    NSTextField *progress = [NSTextField labelWithString:
        [NSString stringWithFormat:L(@"Шаг %ld из 3"), (long)self.welcomeStep]];
    progress.textColor = NSColor.secondaryLabelColor;
    NSTextField *heading = [NSTextField labelWithString:title];
    heading.font = [NSFont boldSystemFontOfSize:21];
    NSTextField *intro = [NSTextField wrappingLabelWithString:description];
    intro.preferredMaxLayoutWidth = 482;
    NSButton *back = [NSButton buttonWithTitle:L(@"Назад") target:self action:@selector(goBackWelcome)];
    back.enabled = !self.requestingNotifications;
    NSButton *proceed = [NSButton buttonWithTitle:self.welcomeStep == WelcomeStepForceClose ? L(@"Готово") : L(@"Продолжить")
        target:self action:@selector(continueWelcome)];
    proceed.enabled = !self.requestingNotifications;
    proceed.keyEquivalent = @"\r";
    NSStackView *buttons = [NSStackView stackViewWithViews:
        self.welcomeStep == WelcomeStepLanguage ? @[proceed] : @[back, proceed]];
    buttons.spacing = 8;
    NSArray<NSView *> *content = [@[progress, heading, intro] arrayByAddingObjectsFromArray:options];
    self.welcomeWindow.contentView = StackContent([content arrayByAddingObject:buttons], 24);
}

- (void)goBackWelcome {
    if (self.requestingNotifications || self.welcomeStep == WelcomeStepLanguage) return;
    self.welcomeStep = self.welcomeStep == WelcomeStepForceClose ? WelcomeStepNotifications : WelcomeStepLanguage;
    [self refreshWelcome];
}

- (void)changeWelcomeNotifications:(NSButton *)sender {
    self.welcomeNotificationsEnabled = sender.state == NSControlStateValueOn;
}

- (void)changeWelcomeNotificationDetails:(NSPopUpButton *)sender {
    self.welcomeNotificationDetails = (NotificationDetails)sender.indexOfSelectedItem;
}

- (void)changeWelcomeCloseMode:(NSPopUpButton *)sender {
    self.welcomeSafeClose = sender.indexOfSelectedItem == 1;
}

- (void)changeWelcomeForceClose:(NSButton *)sender {
    self.welcomeForceCloseEnabled = sender.state == NSControlStateValueOn;
}

- (void)continueWelcome {
    if (self.requestingNotifications || !self.welcomeWindow) return;
    if (self.welcomeStep == WelcomeStepLanguage) {
        self.welcomeStep = WelcomeStepNotifications;
        [self refreshWelcome];
        return;
    }
    if (self.welcomeStep == WelcomeStepForceClose) {
        [self finishWelcome];
        return;
    }
    if (!self.welcomeNotificationsEnabled) {
        self.welcomeStep = WelcomeStepForceClose;
        [self refreshWelcome];
        return;
    }

    self.requestingNotifications = YES;
    [self refreshWelcome];
    RequestIPNotificationAuthorization(^(BOOL granted, NSError *error) {
        self.requestingNotifications = NO;
        if (!self.welcomeWindow) return;
        self.welcomeNotificationsEnabled = granted;
        if (granted) self.welcomeStep = WelcomeStepForceClose;
        [self refreshWelcome];
        if (!granted) ShowNotificationAuthorizationError(error);
    });
}

- (void)finishWelcome {
    NSUserDefaults *settings = InterfacePreferences();
    [settings setObject:UsesEnglish() ? @"en" : @"ru" forKey:LanguageKey];
    [settings setBool:self.welcomeNotificationsEnabled forKey:NotifyIPChangesKey];
    [settings setInteger:self.welcomeNotificationDetails forKey:NotificationDetailsKey];
    [settings setBool:self.welcomeForceCloseEnabled forKey:ForceCloseOnIPChangeKey];
    [settings setBool:self.welcomeSafeClose forKey:SafeCloseKey];
    [settings setObject:CurrentAppVersion() forKey:LastSeenVersionKey];
    [settings setBool:YES forKey:WelcomeCompletedKey];
    NSWindow *window = self.welcomeWindow;
    self.welcomeWindow = nil;
    [window close];
    [self startMenuBar];
    [self openStatusMenuWhenReady:20];
}

- (void)openStatusMenuWhenReady:(NSUInteger)retries {
    NSStatusBarButton *button = self.statusItem.button;
    NSWindow *window = button.window;
    NSScreen *screen = window.screen;
    NSRect anchor = screen ? [window convertRectToScreen:[button convertRect:button.bounds toView:nil]] : NSZeroRect;
    // AppKit initially reports a placeholder frame until the system places the item.
    if (window.visible && screen && !NSIsEmptyRect(anchor) && NSContainsRect(screen.frame, anchor)) {
        [button performClick:nil];
    } else if (retries > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
            [self openStatusMenuWhenReady:retries - 1];
        });
    }
}

- (void)showSettings {
    if (!self.settingsWindow) {
        self.settingsWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 530, 575)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
        self.settingsWindow.backgroundColor = AppWindowBackground();
        self.settingsWindow.releasedWhenClosed = NO;
        [self.settingsWindow center];
    }
    [self refreshSettings];
    [NSApp activateIgnoringOtherApps:YES];
    [self.settingsWindow makeKeyAndOrderFront:nil];
}

- (void)showUpdateSettings {
    [self showSettings];
    [self.settingsTabs selectTabViewItemWithIdentifier:@"general"];
    [self.settingsWindow makeFirstResponder:self.updateButton];
}

- (void)openUpdateBanner {
    [self.statusItem.menu cancelTracking];
    [self showUpdateSettings];
}

- (void)dismissUpdateBanner:(NSButton *)sender {
    [NSUserDefaults.standardUserDefaults setObject:sender.identifier forKey:DismissedUpdateTagKey];
    [self.statusItem.menu cancelTracking];
}

- (NSView *)connectionToggle:(NSString *)title key:(NSString *)key {
    AccentSwitch *toggle = SettingsSwitch(title, ShowsConnectionField(key), self, @selector(changeConnectionField:));
    toggle.identifier = key;
    return SettingsRow(title, nil, @[toggle]);
}

- (NSArray<NSView *> *)closingControlsForIPChange:(BOOL)ipChange {
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    NSString *title = ipChange ? L(@"При смене IP") : L(@"При уходе в сон");
    BOOL enabled = [settings boolForKey:ipChange ? ForceCloseOnIPChangeKey : CloseOnSleepKey];
    AccentSwitch *toggle = SettingsSwitch(title, enabled, self,
        ipChange ? @selector(toggleForceClose) : @selector(toggleCloseOnSleep:));
    ClosingRulePicker *picker = [[ClosingRulePicker alloc] initWithFrame:NSZeroRect pullsDown:NO];
    picker.ipChange = ipChange;
    [picker addItemsWithTitles:@[L(@"Экстренное"), L(@"Безопасное"), L(@"Для каждого приложения")]];
    AppCloseMode mode = ClosingModeForEvent(ipChange);
    [picker selectItemAtIndex:mode];
    [picker setAccessibilityLabel:title];
    picker.target = self;
    picker.action = @selector(changeEventClosingMode:);
    NSString *help = ipChange ? nil :
        L(@"При закрытии крышки настройка срабатывает, если компьютер уходит в сон. Приложение может не успеть закрыться до сна.");
    NSMutableArray *rows = [NSMutableArray arrayWithObject:SettingsRow(title, nil, @[picker, toggle], help)];
    if (mode == AppCloseIndividual) {
        NSString *problem = nil;
        NSArray<NSString *> *apps = ReadApps(&problem);
        NSDictionary *rules = ClosingRules(ipChange);
        for (NSString *identifier in apps) {
            NSURL *url = FindApp(identifier);
            NSString *name = url ? AppName(url) : identifier;
            NSInteger rule = [rules[identifier] integerValue];
            ClosingRuleSwitch *choice = [[ClosingRuleSwitch alloc] initWithFrame:NSZeroRect];
            choice.target = self;
            choice.action = @selector(changeAppClosingRule:);
            choice.appID = identifier;
            choice.ipChange = ipChange;
            choice.state = rule > 0;
            [choice setAccessibilityLabel:name];
            ClosingRulePicker *method = [[ClosingRulePicker alloc] initWithFrame:NSZeroRect pullsDown:NO];
            method.appID = identifier;
            method.ipChange = ipChange;
            method.target = self;
            method.action = @selector(changeAppClosingRule:);
            [method addItemsWithTitles:@[L(@"Экстренное"), L(@"Безопасное")]];
            [method selectItemAtIndex:ABS(rule) == 1 ? 0 : 1];
            [method setAccessibilityLabel:name];
            NSImage *icon = url ? [NSWorkspace.sharedWorkspace iconForFile:url.path] : nil;
            [rows addObject:SettingsRow(name, icon, @[method, choice])];
        }
        if (!apps.count) [rows addObject:SettingsRow(problem ?: L(@"Список приложений пуст"), nil, @[])];
    }
    return @[SettingsGroup(rows)];
}

- (NSArray<NSView *> *)generalControls {
    BOOL waitingForUpdate = self.checkingForUpdate && self.updateResultRequested;
    NSString *tag = AvailableUpdateTag();
    NSString *title = tag ? L(@"Установить…") : waitingForUpdate ? L(@"Проверяю…") : L(@"Проверить");
    NSButton *checkUpdates = [NSButton buttonWithTitle:title target:self
        action:tag ? @selector(openAvailableUpdate) : @selector(checkForUpdates)];
    checkUpdates.enabled = tag != nil || !waitingForUpdate;
    if (tag) {
        checkUpdates.bezelColor = NSColor.controlAccentColor;
        checkUpdates.toolTip = L(@"Открыть страницу релиза");
    }
    self.updateButton = checkUpdates;
    NSMutableArray<NSString *> *versions = [NSMutableArray arrayWithObject:
        [NSString stringWithFormat:L(@"Версия %@"), CurrentAppVersion()]];
    if (tag) [versions addObject:[NSString stringWithFormat:L(@"Доступна версия %@"), ReleaseVersion(tag)]];
    NSView *updates = SettingsGroup(@[SettingsRow(L(@"Проверка обновлений"), nil, @[checkUpdates], nil, versions)]);
    NSView *language = SettingsGroup(@[SettingsRow(L(@"Язык интерфейса"), nil, @[[self languagePicker]])]);
    NSTextField *connection = [NSTextField labelWithString:L(@"Информация о соединении")];
    connection.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    NSTextField *closing = [NSTextField labelWithString:L(@"Закрытие приложений")];
    closing.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    NSStackView *closingHeading = [NSStackView stackViewWithViews:@[closing, SettingsHelpIcon(CloseModeHelp())]];
    closingHeading.spacing = 6;
    SMAppServiceStatus status = SMAppService.mainAppService.status;
    NSString *loginTitle = L(@"Запускать при входе");
    AccentSwitch *login = SettingsSwitch(loginTitle, status == SMAppServiceStatusEnabled, self, @selector(toggleLogin));
    NSTextField *startup = [NSTextField labelWithString:L(@"Автозапуск")];
    startup.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    NSMutableArray<NSView *> *startupRows = [NSMutableArray arrayWithObject:SettingsRow(loginTitle, nil, @[login])];
    if (status == SMAppServiceStatusRequiresApproval) {
        login.enabled = NO;
        NSButton *approve = [NSButton buttonWithTitle:L(@"Разрешить…") target:self action:@selector(toggleLogin)];
        [startupRows addObject:SettingsRow(L(@"Разрешение на автозапуск"), nil, @[approve])];
    }
    NSMutableArray<NSView *> *controls = [@[updates, language, startup, SettingsGroup(startupRows)] mutableCopy];
    [controls addObjectsFromArray:@[connection, SettingsGroup(@[
        [self connectionToggle:L(@"Показывать IPv4") key:ShowIPv4Key],
        [self connectionToggle:L(@"Показывать IPv6") key:ShowIPv6Key],
        [self connectionToggle:L(@"Показывать страну") key:ShowCountryKey]
    ]), closingHeading]];
    [controls addObjectsFromArray:[self closingControlsForIPChange:YES]];
    [controls addObjectsFromArray:[self closingControlsForIPChange:NO]];
    NSButton *config = [NSButton buttonWithTitle:L(@"Открыть…") target:self action:@selector(editConfig)];
    [controls addObject:SettingsGroup(@[SettingsRow(L(@"Конфигурационный файл"), nil, @[config])])];
    return controls;
}

- (NSPopUpButton *)notificationDetailsPickerWithSelection:(NSInteger)selection action:(SEL)action {
    NSPopUpButton *details = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [details addItemsWithTitles:@[L(@"IP-адрес"), L(@"Страна"), L(@"IP-адрес и страна")]];
    [details selectItemAtIndex:selection];
    details.target = self;
    details.action = action;
    [details setAccessibilityLabel:L(@"Содержимое уведомления")];
    return details;
}

- (NSStackView *)notificationDetailsRowWithSelection:(NSInteger)selection action:(SEL)action {
    NSPopUpButton *details = [self notificationDetailsPickerWithSelection:selection action:action];
    NSStackView *row = [NSStackView stackViewWithViews:
        @[[NSTextField labelWithString:L(@"Содержимое уведомления")], details]];
    row.spacing = 12;
    return row;
}

- (NSArray<NSView *> *)notificationControls {
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    BOOL enabled = [settings boolForKey:NotifyIPChangesKey];
    NSString *notifyTitle = L(@"Уведомлять при смене IP");
    AccentSwitch *notify = SettingsSwitch(notifyTitle, enabled, self, @selector(toggleIPNotifications));
    notify.enabled = !self.requestingNotifications;
    NSPopUpButton *details = [self notificationDetailsPickerWithSelection:[settings integerForKey:NotificationDetailsKey]
        action:@selector(changeNotificationDetails:)];
    NSButton *test = [NSButton buttonWithTitle:self.testingNotification ? L(@"Проверяю…") : L(@"Проверить")
        target:self action:@selector(testIPNotification)];
    test.enabled = enabled && !self.testingNotification;
    return @[SettingsGroup(@[
        SettingsRow(notifyTitle, nil, @[notify]),
        SettingsRow(L(@"Содержимое уведомления"), nil, @[details]),
        SettingsRow(L(@"Проверка уведомлений"), nil, @[test])
    ])];
}

- (NSArray<NSView *> *)diagnosticsControls {
    NSString *title = L(@"Скрывать IP-адреса на экране");
    AccentSwitch *mask = SettingsSwitch(title, [InterfacePreferences() boolForKey:MaskAddressesKey],
        self, @selector(toggleAddressMask:));
    NSString *description = L(@"Последние 150 записей за этот запуск. IP-адреса и пути к файлам в журнал не записываются.");
    NSScrollView *log = [NSTextView scrollableTextView];
    log.borderType = NSNoBorder;
    log.scrollerStyle = NSScrollerStyleOverlay;
    log.drawsBackground = NO;
    NSTextView *text = (NSTextView *)log.documentView;
    text.editable = NO;
    text.drawsBackground = NO;
    text.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    text.string = self.journal.text ?: @"";
    text.textContainerInset = NSMakeSize(12, 8);
    [log.heightAnchor constraintEqualToConstant:248].active = YES;
    self.journalView = text;
    NSView *journal = SettingsGroup(@[SettingsRow(L(@"Журнал событий"), nil, @[], description), log]);
    journal.wantsLayer = YES;
    journal.layer.cornerRadius = 10;
    journal.layer.masksToBounds = YES;
    NSButton *copy = [NSButton buttonWithTitle:L(@"Копировать") target:self action:@selector(copyDiagnostics)];
    return @[SettingsGroup(@[SettingsRow(title, nil, @[mask],
        L(@"Скрывает адреса в меню и окне проверки перед запуском. Уведомления о смене IP используют свои настройки."))]), journal,
        SettingsGroup(@[SettingsRow(L(@"Скопировать диагностику"), nil, @[copy])])];
}

- (void)copyDiagnostics {
    NSPasteboard *clipboard = NSPasteboard.generalPasteboard;
    [clipboard clearContents];
    [clipboard setString:self.journal.text ?: @"" forType:NSPasteboardTypeString];
}

- (void)toggleAddressMask:(AccentSwitch *)sender {
    [InterfacePreferences() setBool:sender.state == NSControlStateValueOn forKey:MaskAddressesKey];
    if (self.prompt) [self refreshIPs];
}

- (void)refreshSettings {
    if (!self.settingsWindow) return;
    self.settingsWindow.title = L(@"Настройки Route Shield");
    BOOL focusedUpdate = self.updateButton && self.settingsWindow.firstResponder == self.updateButton;
    NSTabViewItem *current = self.settingsTabs.selectedTabViewItem;
    NSString *selected = current.identifier;
    NSPoint offset = [(NSScrollView *)current.view contentView].bounds.origin;
    NSTabView *tabs = [[NSTabView alloc] initWithFrame:self.settingsWindow.contentView.bounds];
    [tabs addTabViewItem:SettingsTab(@"general", L(@"Основные"), [self generalControls])];
    [tabs addTabViewItem:SettingsTab(@"notifications", L(@"Уведомления"), [self notificationControls])];
    [tabs addTabViewItem:SettingsTab(@"diagnostics", L(@"Диагностика"), [self diagnosticsControls])];
    NSButton *about = [NSButton buttonWithTitle:L(@"Открыть…") target:self action:@selector(openRepository)];
    NSArray<NSString *> *subtitle = @[[NSString stringWithFormat:L(@"Версия %@"), CurrentAppVersion()]];
    NSView *aboutCard = SettingsGroup(@[
        SettingsRow(GuardName, NSApp.applicationIconImage, @[], nil, subtitle),
        SettingsRow(L(@"Репозиторий на GitHub"), nil, @[about])
    ]);
    [tabs addTabViewItem:SettingsTab(@"about", L(@"О нас"), @[aboutCard])];
    if (selected) [tabs selectTabViewItemWithIdentifier:selected];
    tabs.delegate = self;
    self.settingsTabs = tabs;
    self.settingsWindow.contentView = tabs;
    [tabs layoutSubtreeIfNeeded];
    NSScrollView *scroll = (NSScrollView *)tabs.selectedTabViewItem.view;
    [scroll.contentView scrollToPoint:[scroll.contentView constrainBoundsRect:
        NSMakeRect(offset.x, offset.y, scroll.contentView.bounds.size.width, scroll.contentView.bounds.size.height)].origin];
    [scroll reflectScrolledClipView:scroll.contentView];
    if (focusedUpdate) [self.settingsWindow makeFirstResponder:self.updateButton];
}

- (void)tabView:(NSTabView *)tabView didSelectTabViewItem:(NSTabViewItem *)item {
    (void)tabView;
    if ([item.identifier isEqual:@"diagnostics"]) self.journalView.string = self.journal.text ?: @"";
}

- (void)openRepository {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:RepositoryURL]];
}

- (void)openAvailableUpdate {
    NSURL *url = ReleaseURL(AvailableUpdateTag());
    if (url) [NSWorkspace.sharedWorkspace openURL:url];
}

- (void)updateAvailableReleaseIndicator {
    BOOL available = AvailableUpdateTag() != nil;
    NSStatusBarButton *button = self.statusItem.button;
    button.imagePosition = available ? NSImageLeft : NSImageOnly;
    button.title = available ? @" •" : @"";
    NSString *label = available ? L(@"Доступно обновление Route Shield") : GuardName;
    button.toolTip = label;
    [button setAccessibilityLabel:label];
}

- (void)scheduleUpdateCheck {
    [self.updateCheckTimer invalidate];
    self.updateCheckTimer = nil;
    id lastCheck = [NSUserDefaults.standardUserDefaults objectForKey:LastUpdateCheckKey];
    NSTimeInterval elapsed = [lastCheck isKindOfClass:NSDate.class] ? -[lastCheck timeIntervalSinceNow] : UpdateCheckInterval;
    NSTimeInterval delay = UpdateCheckInterval - MAX(0, elapsed);
    if (delay <= 0) {
        [self runUpdateCheck:NO];
        return;
    }

    __weak GuardApp *weakSelf = self;
    self.updateCheckTimer = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
        (void)timer;
        [weakSelf runUpdateCheck:NO];
    }];
    self.updateCheckTimer.tolerance = 60;
    [NSRunLoop.mainRunLoop addTimer:self.updateCheckTimer forMode:NSRunLoopCommonModes];
}

- (void)checkForUpdates {
    [self runUpdateCheck:YES];
}

- (void)runUpdateCheck:(BOOL)manual {
    if (manual) self.updateResultRequested = YES;
    if (self.checkingForUpdate) {
        if (manual) [self refreshSettings];
        return;
    }

    self.checkingForUpdate = YES;
    if (manual) [self refreshSettings];
    [NSUserDefaults.standardUserDefaults setObject:NSDate.date forKey:LastUpdateCheckKey];
    [self scheduleUpdateCheck];
    __weak GuardApp *weakSelf = self;
    CheckLatestRelease(^(NSString *tag) { [weakSelf finishUpdateCheck:tag]; });
}

- (void)finishUpdateCheck:(NSString *)tag {
    if (tag) [NSUserDefaults.standardUserDefaults setObject:tag forKey:LatestReleaseTagKey];
    NSString *available = AvailableUpdateTag();
    BOOL showResult = self.updateResultRequested;
    self.checkingForUpdate = NO;
    self.updateResultRequested = NO;
    [self updateAvailableReleaseIndicator];
    if (self.settingsWindow.visible) [self refreshSettings];
    if (showResult && !available) {
        [self showUpdateCheckResult:tag != nil];
    } else if (showResult && self.settingsWindow.visible) {
        [self showUpdateSettings];
    }
    [self remindAboutUpdate];
}

- (void)showUpdateCheckResult:(BOOL)succeeded {
    if (!self.settingsWindow.visible) return;
    NSAlert *alert = [[NSAlert alloc] init];
    if (!succeeded) {
        alert.messageText = L(@"Не удалось проверить обновления");
        alert.informativeText = L(@"Проверьте подключение к интернету и попробуйте ещё раз.");
    } else {
        alert.messageText = L(@"Обновлений нет");
        alert.informativeText = [NSString stringWithFormat:L(@"Установлена версия %@."), CurrentAppVersion()];
    }
    [alert addButtonWithTitle:@"OK"];
    alert.window.backgroundColor = AppWindowBackground();
    [alert beginSheetModalForWindow:self.settingsWindow completionHandler:nil];
}

- (void)remindAboutUpdate {
    NSString *tag = AvailableUpdateTag();
    NSUserDefaults *preferences = NSUserDefaults.standardUserDefaults;
    [self.updateNoticeTimer invalidate];
    self.updateNoticeTimer = nil;
    if (!tag || self.checkingUpdateNoticePermission) return;
    NSDate *last = [preferences objectForKey:LastUpdateNoticeDateKey];
    if ([tag isEqualToString:[preferences stringForKey:LastUpdateNoticeTagKey]] && [last isKindOfClass:NSDate.class]) {
        NSTimeInterval delay = UpdateNoticeInterval + MIN(0, last.timeIntervalSinceNow);
        if (delay > 0) {
            __weak GuardApp *weakSelf = self;
            self.updateNoticeTimer = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
                (void)timer;
                [weakSelf remindAboutUpdate];
            }];
            self.updateNoticeTimer.tolerance = 60;
            [NSRunLoop.mainRunLoop addTimer:self.updateNoticeTimer forMode:NSRunLoopCommonModes];
            return;
        }
    }
    self.checkingUpdateNoticePermission = YES;
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (settings.authorizationStatus == UNAuthorizationStatusNotDetermined && [AvailableUpdateTag() isEqualToString:tag]) {
                RequestIPNotificationAuthorization(^(BOOL granted, NSError *error) {
                    (void)error;
                    self.checkingUpdateNoticePermission = NO;
                    if (granted) [self remindAboutUpdate];
                });
                return;
            }
            if ((settings.authorizationStatus != UNAuthorizationStatusAuthorized &&
                 settings.authorizationStatus != UNAuthorizationStatusProvisional) ||
                ![AvailableUpdateTag() isEqualToString:tag]) {
                self.checkingUpdateNoticePermission = NO;
                return;
            }
            UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
            content.title = L(@"Доступно обновление Route Shield");
            content.body = [NSString stringWithFormat:L(@"Доступна версия %@"), ReleaseVersion(tag)];
            content.userInfo = @{UpdateNotificationTagKey: tag};
            UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:@"route-shield-update"
                content:content trigger:nil];
            [center addNotificationRequest:request withCompletionHandler:^(NSError *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.checkingUpdateNoticePermission = NO;
                    if (!error) {
                        [preferences setObject:tag forKey:LastUpdateNoticeTagKey];
                        [preferences setObject:NSDate.date forKey:LastUpdateNoticeDateKey];
                        [self remindAboutUpdate];
                    }
                });
            }];
        });
    }];
}

- (void)changeConnectionField:(AccentSwitch *)sender {
    [InterfacePreferences() setBool:sender.state == NSControlStateValueOn forKey:sender.identifier];
    if (self.prompt) [self refreshIPs];
}

- (void)changeNotificationDetails:(NSPopUpButton *)sender {
    [NSUserDefaults.standardUserDefaults setInteger:sender.indexOfSelectedItem forKey:NotificationDetailsKey];
}

- (void)changeLanguage:(NSPopUpButton *)sender {
    [InterfacePreferences() setObject:sender.indexOfSelectedItem == 1 ? @"en" : @"ru" forKey:LanguageKey];
    [self.addPanel close];
    self.addPanel = nil;
    self.dropBox = nil;
    self.dropStatus = nil;
    self.trackedAppsGrid = nil;
    self.trackedAppsEmptyLabel = nil;
    if (self.welcomeWindow) [self refreshWelcome];
    [self refreshSettings];
    [self updateAvailableReleaseIndicator];
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    if (self.settingsWindow.visible) [self refreshSettings];
}

- (void)showAddPanel {
    if (!self.addPanel) {
        self.addPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 550, 405)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskUtilityWindow |
                      NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        self.addPanel.contentMinSize = NSMakeSize(365, 280);
        self.addPanel.backgroundColor = AppWindowBackground();
        self.addPanel.title = L(@"Добавить приложения");
        self.addPanel.floatingPanel = YES;
        self.addPanel.hidesOnDeactivate = NO;
        self.addPanel.releasedWhenClosed = NO;
        self.addPanel.delegate = self;
        [self.addPanel registerForDraggedTypes:@[NSPasteboardTypeFileURL]];

        self.dropBox = [[NSBox alloc] init];
        self.dropBox.boxType = NSBoxCustom;
        self.dropBox.cornerRadius = 12;
        self.dropBox.borderColor = NSColor.separatorColor;
        self.dropBox.fillColor = AppWindowBackground();
        self.dropBox.translatesAutoresizingMaskIntoConstraints = NO;

        NSTextField *heading = [NSTextField labelWithString:L(@"Перетащите приложения сюда")];
        heading.font = [NSFont boldSystemFontOfSize:17];
        NSTextField *detail = [NSTextField labelWithString:L(@"Можно выбрать несколько значков в Finder.")];
        detail.textColor = NSColor.secondaryLabelColor;
        NSButton *choose = [NSButton buttonWithTitle:L(@"Выбрать приложение…") target:self action:@selector(chooseApps)];
        NSStackView *labels = [NSStackView stackViewWithViews:@[heading, detail, choose]];
        labels.orientation = NSUserInterfaceLayoutOrientationVertical;
        labels.alignment = NSLayoutAttributeCenterX;
        labels.spacing = 8;
        labels.translatesAutoresizingMaskIntoConstraints = NO;
        NSView *boxContent = self.dropBox.contentView;
        [boxContent addSubview:labels];

        NSTextField *appsTitle = [NSTextField labelWithString:L(@"Добавленные приложения")];
        appsTitle.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
        appsTitle.translatesAutoresizingMaskIntoConstraints = NO;

        NSScrollView *scroll = [[NSScrollView alloc] init];
        scroll.drawsBackground = NO;
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        NSCollectionViewFlowLayout *layout = [[NSCollectionViewFlowLayout alloc] init];
        layout.itemSize = NSMakeSize(110, 98);
        layout.minimumInteritemSpacing = 8;
        layout.minimumLineSpacing = 8;
        layout.sectionInset = NSEdgeInsetsMake(4, 0, 4, 0);
        self.trackedAppsGrid = [[NSCollectionView alloc] initWithFrame:NSMakeRect(0, 0, 510, 0)];
        self.trackedAppsGrid.collectionViewLayout = layout;
        self.trackedAppsGrid.autoresizingMask = NSViewWidthSizable;
        self.trackedAppsGrid.backgroundColors = @[NSColor.clearColor];
        self.trackedAppsGrid.dataSource = self;
        [self.trackedAppsGrid registerClass:TrackedAppTile.class forItemWithIdentifier:TrackedAppTileIdentifier];
        [self.trackedAppsGrid setAccessibilityLabel:appsTitle.stringValue];
        scroll.documentView = self.trackedAppsGrid;

        self.trackedAppsEmptyLabel = [NSTextField labelWithString:L(@"Список приложений пуст")];
        self.trackedAppsEmptyLabel.textColor = NSColor.secondaryLabelColor;
        self.trackedAppsEmptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
        self.dropStatus = [NSTextField wrappingLabelWithString:@""];
        self.dropStatus.maximumNumberOfLines = 2;
        self.dropStatus.lineBreakMode = NSLineBreakByTruncatingTail;
        self.dropStatus.textColor = NSColor.secondaryLabelColor;
        self.dropStatus.translatesAutoresizingMaskIntoConstraints = NO;
        NSView *view = self.addPanel.contentView;
        [view addSubview:self.dropBox];
        [view addSubview:appsTitle];
        [view addSubview:scroll];
        [view addSubview:self.trackedAppsEmptyLabel];
        [view addSubview:self.dropStatus];
        [NSLayoutConstraint activateConstraints:@[
            [labels.centerXAnchor constraintEqualToAnchor:boxContent.centerXAnchor],
            [labels.centerYAnchor constraintEqualToAnchor:boxContent.centerYAnchor],
            [self.dropBox.topAnchor constraintEqualToAnchor:view.topAnchor constant:20],
            [self.dropBox.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:20],
            [self.dropBox.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-20],
            [self.dropBox.heightAnchor constraintEqualToConstant:112],
            [appsTitle.topAnchor constraintEqualToAnchor:self.dropBox.bottomAnchor constant:14],
            [appsTitle.leadingAnchor constraintEqualToAnchor:self.dropBox.leadingAnchor],
            [scroll.topAnchor constraintEqualToAnchor:appsTitle.bottomAnchor constant:6],
            [scroll.leadingAnchor constraintEqualToAnchor:self.dropBox.leadingAnchor],
            [scroll.trailingAnchor constraintEqualToAnchor:self.dropBox.trailingAnchor],
            [self.trackedAppsEmptyLabel.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
            [self.trackedAppsEmptyLabel.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
            [self.dropStatus.topAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:8],
            [self.dropStatus.leadingAnchor constraintEqualToAnchor:self.dropBox.leadingAnchor],
            [self.dropStatus.trailingAnchor constraintEqualToAnchor:self.dropBox.trailingAnchor],
            [self.dropStatus.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:-16],
            [self.dropStatus.heightAnchor constraintGreaterThanOrEqualToConstant:16]
        ]];
        [self.addPanel center];
    }
    [self refreshTrackedAppsWithStatus:@""];
    [NSApp activateIgnoringOtherApps:YES];
    [self.addPanel makeKeyAndOrderFront:nil];
}

- (void)refreshTrackedAppsWithStatus:(NSString *)status {
    NSString *problem = nil;
    self.trackedAppIDs = ReadApps(&problem) ?: @[];
    [self.trackedAppsGrid reloadData];
    self.trackedAppsEmptyLabel.hidden = problem != nil || self.trackedAppIDs.count > 0;
    self.dropStatus.stringValue = problem ?: status;
}

- (NSInteger)collectionView:(NSCollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    (void)collectionView;
    (void)section;
    return self.trackedAppIDs.count;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)collectionView itemForRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath {
    NSString *identifier = self.trackedAppIDs[indexPath.item];
    NSURL *url = FindApp(identifier);
    NSURL *droppedURL = self.droppedAppURLs[identifier];
    if (!url && IsAppWithID(droppedURL, identifier)) url = droppedURL;
    NSString *name = url ? AppName(url) : [identifier stringByAppendingString:L(@" (не найдено)")];
    TrackedAppTile *tile = (TrackedAppTile *)[collectionView makeItemWithIdentifier:TrackedAppTileIdentifier
        forIndexPath:indexPath];
    tile.imageView.image = url ? [NSWorkspace.sharedWorkspace iconForFile:url.path] :
        [NSImage imageWithSystemSymbolName:@"app" accessibilityDescription:nil];
    tile.textField.stringValue = name;
    tile.textField.toolTip = name;
    tile.removeButton.identifier = identifier;
    tile.removeButton.target = self;
    tile.removeButton.action = @selector(removeTrackedApp:);
    NSString *removeLabel = [NSString stringWithFormat:L(@"Убрать «%@» из списка"), name];
    tile.removeButton.toolTip = removeLabel;
    [tile.removeButton setAccessibilityLabel:removeLabel];
    return tile;
}

- (void)removeTrackedApp:(NSButton *)sender {
    NSString *identifier = sender.identifier;
    NSString *problem = nil;
    NSUInteger removed = EditApps(ConfigURL(), @[identifier], NO, &problem);
    if (problem) {
        self.dropStatus.stringValue = [NSString stringWithFormat:L(@"Не удалось убрать приложение. %@"), problem];
        return;
    }
    [self.droppedAppURLs removeObjectForKey:identifier];
    [self refreshTrackedAppsWithStatus:removed ? L(@"Приложение убрано из списка.") : @""];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSDragOperation copy = [self draggingUpdated:sender];
    if (copy) self.dropBox.borderColor = NSColor.controlAccentColor;
    return copy;
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return sender.draggingSourceOperationMask & NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.dropBox.borderColor = NSColor.separatorColor;
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return [self draggingUpdated:sender] != NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    self.dropBox.borderColor = NSColor.separatorColor;
    NSArray<NSURL *> *urls = [sender.draggingPasteboard readObjectsForClasses:@[[NSURL class]]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    return [self addAppsAtURLs:urls];
}

- (void)chooseApps {
    NSOpenPanel *picker = [NSOpenPanel openPanel];
    picker.directoryURL = [NSURL fileURLWithPath:@"/Applications" isDirectory:YES];
    picker.allowedContentTypes = @[UTTypeApplicationBundle];
    picker.canChooseFiles = YES;
    picker.canChooseDirectories = NO;
    picker.allowsMultipleSelection = YES;
    picker.treatsFilePackagesAsDirectories = NO;
    picker.prompt = L(@"Добавить");
    [picker beginSheetModalForWindow:self.addPanel completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK) [self addAppsAtURLs:picker.URLs];
    }];
}

- (BOOL)addAppsAtURLs:(NSArray<NSURL *> *)urls {
    NSMutableOrderedSet<NSString *> *identifiers = [NSMutableOrderedSet orderedSet];
    NSMutableDictionary<NSString *, NSURL *> *urlsByID = [NSMutableDictionary dictionary];
    NSUInteger skipped = 0;
    for (NSURL *url in urls) {
        NSString *identifier = BundleIDAtURL(url);
        if (IsTargetID(identifier)) {
            [identifiers addObject:identifier];
            urlsByID[identifier] = url;
        } else {
            skipped++;
        }
    }
    if (identifiers.count == 0) {
        self.dropStatus.stringValue = L(@"Выберите приложения (.app).");
        return NO;
    }

    NSString *problem = nil;
    NSUInteger added = EditApps(ConfigURL(), identifiers.array, YES, &problem);
    if (problem) {
        self.dropStatus.stringValue = [NSString stringWithFormat:L(@"Не удалось добавить приложения. %@"), problem];
        return NO;
    }
    if (!self.droppedAppURLs) self.droppedAppURLs = [NSMutableDictionary dictionary];
    [self.droppedAppURLs addEntriesFromDictionary:urlsByID];
    NSString *status = [NSString stringWithFormat:
        L(@"Добавлено: %lu. Уже в списке: %lu. Пропущено: %lu."),
        (unsigned long)added, (unsigned long)(identifiers.count - added), (unsigned long)skipped];
    [self refreshTrackedAppsWithStatus:status];
    if (added && self.trackedAppIDs.count) {
        [self.addPanel.contentView layoutSubtreeIfNeeded];
        NSIndexPath *last = [NSIndexPath indexPathForItem:self.trackedAppIDs.count - 1 inSection:0];
        [self.trackedAppsGrid scrollToItemsAtIndexPaths:[NSSet setWithObject:last]
            scrollPosition:NSCollectionViewScrollPositionBottom];
    }
    return YES;
}

- (void)quit {
    [NSApp terminate:nil];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [self.ipMonitor stop];
    [self.updateCheckTimer invalidate];
    [self.updateNoticeTimer invalidate];
    if (self.sleepObserver) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self.sleepObserver];
}

- (void)updateIPMonitoring {
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    if (![settings boolForKey:NotifyIPChangesKey] && ![settings boolForKey:ForceCloseOnIPChangeKey]) {
        [self.ipMonitor stop];
        self.ipMonitor = nil;
    } else if (!self.ipMonitor) {
        __weak GuardApp *weakSelf = self;
        self.ipMonitor = [[IPMonitor alloc] initWithHandler:^IPChangeCompletion {
            return [weakSelf beginIPChange];
        } details:self.networkDetails journal:self.journal];
        self.ipMonitor.statusChanged = ^{ [weakSelf updateNetworkDetails]; };
    }
}

- (void)toggleIPNotifications {
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    if ([settings boolForKey:NotifyIPChangesKey]) {
        [settings setBool:NO forKey:NotifyIPChangesKey];
        [self updateIPMonitoring];
        [self refreshSettings];
        return;
    }
    if (self.requestingNotifications) return;
    self.requestingNotifications = YES;
    [self refreshSettings];
    RequestIPNotificationAuthorization(^(BOOL granted, NSError *error) {
        self.requestingNotifications = NO;
        if (granted) {
            [settings setBool:YES forKey:NotifyIPChangesKey];
            [self updateIPMonitoring];
        } else {
            ShowNotificationAuthorizationError(error);
        }
        [self refreshSettings];
    });
}

- (void)toggleForceClose {
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    BOOL enabled = [settings boolForKey:ForceCloseOnIPChangeKey];
    if (!enabled && ClosingModeForEvent(YES) == AppCloseEmergency) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = L(@"Принудительно закрывать приложения при смене IP?");
        alert.informativeText = L(@"Route Shield принудительно завершит запущенные приложения из списка. Несохранённые данные могут потеряться.");
        [alert addButtonWithTitle:L(@"Отмена")];
        [alert addButtonWithTitle:L(@"Включить")];
        [NSApp activateIgnoringOtherApps:YES];
        alert.window.backgroundColor = AppWindowBackground();
        if ([alert runModal] != NSAlertSecondButtonReturn) {
            [self refreshSettings];
            return;
        }
    }
    [settings setBool:!enabled forKey:ForceCloseOnIPChangeKey];
    [self updateIPMonitoring];
    [self refreshSettings];
}

- (void)toggleCloseOnSleep:(AccentSwitch *)sender {
    [NSUserDefaults.standardUserDefaults setBool:sender.state == NSControlStateValueOn forKey:CloseOnSleepKey];
}

- (void)changeEventClosingMode:(ClosingRulePicker *)sender {
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    NSInteger mode = sender.indexOfSelectedItem;
    [settings setBool:mode == AppCloseIndividual forKey:IndividualModeKey(sender.ipChange)];
    if (mode != AppCloseIndividual)
        [settings setBool:mode == AppCloseSafe forKey:sender.ipChange ? SafeCloseKey : SafeSleepCloseKey];
    [self refreshSettings];
}

- (void)changeAppClosingRule:(NSControl *)sender {
    BOOL isToggle = [sender isKindOfClass:ClosingRuleSwitch.class];
    ClosingRuleSwitch *toggle = isToggle ? (ClosingRuleSwitch *)sender : nil;
    ClosingRulePicker *picker = isToggle ? nil : (ClosingRulePicker *)sender;
    BOOL ipChange = toggle ? toggle.ipChange : picker.ipChange;
    NSString *appID = toggle ? toggle.appID : picker.appID;
    NSMutableDictionary *rules = [ClosingRules(ipChange) mutableCopy];
    NSInteger old = [rules[appID] integerValue];
    NSInteger method = picker ? picker.indexOfSelectedItem + 1 : (ABS(old) ?: 2);
    BOOL enabled = toggle ? toggle.state == NSControlStateValueOn : old > 0;
    rules[appID] = @(enabled ? method : -method);
    [NSUserDefaults.standardUserDefaults setObject:rules forKey:IndividualRulesKey(ipChange)];
}

- (void)closeAppsForSleep {
    if (![NSUserDefaults.standardUserDefaults boolForKey:CloseOnSleepKey]) return;
    [self.journal add:L(@"Уход в сон")];
    [self closeTrackedAppsForIPChange:NO completion:^(NSArray<NSString *> *identifiers, NSString *body) {
        (void)identifiers;
        if (body.length && [NSUserDefaults.standardUserDefaults boolForKey:NotifyIPChangesKey])
            [self postIPNotification:L(@"Закрытие приложений при уходе в сон") body:body completion:nil];
    }];
}

- (void)closeTrackedAppsForIPChange:(BOOL)ipChange
    completion:(void (^)(NSArray<NSString *> *, NSString *))completion {
    AppCloseMode eventMode = ClosingModeForEvent(ipChange);
    NSDictionary *rules = eventMode == AppCloseIndividual ? ClosingRules(ipChange) : nil;
    NSString *problem = nil;
    NSArray<NSRunningApplication *> *running = RunningTrackedApps(&problem);
    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary dictionary];
    NSMutableArray<NSRunningApplication *> *pending = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSNumber *> *deadlines = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *unconfirmed = [NSMutableSet set];
    NSMutableSet<NSString *> *rejected = [NSMutableSet set];
    if (!self.closingPIDs) self.closingPIDs = [NSMutableSet set];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    for (NSRunningApplication *app in running) {
        NSString *identifier = app.bundleIdentifier;
        NSInteger rule = [rules[identifier] integerValue];
        if (rules && rule <= 0) continue;
        BOOL safe = rules ? rule == 2 : eventMode == AppCloseSafe;
        names[identifier] = app.localizedName ?: identifier;
        NSNumber *pid = @(app.processIdentifier);
        if ([self.closingPIDs containsObject:pid] && (ipChange || safe)) {
            [unconfirmed addObject:identifier];
            continue;
        }
        if (!(safe ? [app terminate] : [app forceTerminate])) {
            [rejected addObject:identifier];
            continue;
        }
        [self.closingPIDs addObject:pid];
        [pending addObject:app];
        deadlines[pid] = @(now + (safe ? 60 : 5));
    }
    if (names.count || problem)
        [self.journal add:[NSString stringWithFormat:L(@"Запросов на закрытие: %lu"), (unsigned long)deadlines.count]];
    void (^finish)(void) = ^{
        NSMutableArray<NSString *> *ids = [NSMutableArray array];
        NSMutableArray<NSString *> *closed = [NSMutableArray array];
        NSMutableArray<NSString *> *remaining = [NSMutableArray array];
        NSMutableArray<NSString *> *failed = [NSMutableArray array];
        for (NSString *identifier in [names keysSortedByValueUsingSelector:@selector(localizedStandardCompare:)]) {
            if ([rejected containsObject:identifier]) [failed addObject:names[identifier]];
            else if ([unconfirmed containsObject:identifier]) [remaining addObject:names[identifier]];
            else {
                [ids addObject:identifier];
                [closed addObject:names[identifier]];
            }
        }
        NSMutableArray *lines = [NSMutableArray array];
        if (closed.count) [lines addObject:[NSString stringWithFormat:L(@"Закрыты: %@"), [closed componentsJoinedByString:@", "]]];
        if (remaining.count) [lines addObject:[NSString stringWithFormat:L(@"Закрытие не подтверждено: %@"), [remaining componentsJoinedByString:@", "]]];
        if (failed.count) [lines addObject:[NSString stringWithFormat:L(@"Не удалось отправить запрос: %@"), [failed componentsJoinedByString:@", "]]];
        if (problem) [lines addObject:L(@"Не удалось прочитать список приложений.")];
        if (lines.count) [self.journal add:[NSString stringWithFormat:L(@"Закрытие: завершено %lu, не подтверждено %lu"),
            (unsigned long)closed.count, (unsigned long)(remaining.count + failed.count)]];
        completion(ids, [lines componentsJoinedByString:@"\n"]);
    };
    if (!deadlines.count) {
        finish();
        return;
    }
    NSTimer *confirmation = [NSTimer timerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *timer) {
        NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime;
        for (NSRunningApplication *app in [pending copy]) {
            NSNumber *pid = @(app.processIdentifier);
            BOOL terminated = app.terminated;
            if (!terminated && elapsed < deadlines[pid].doubleValue) continue;
            if (!terminated) [unconfirmed addObject:app.bundleIdentifier];
            [self.closingPIDs removeObject:pid];
            [deadlines removeObjectForKey:pid];
            [pending removeObjectIdenticalTo:app];
        }
        if (deadlines.count) return;
        [timer invalidate];
        finish();
    }];
    [NSRunLoop.mainRunLoop addTimer:confirmation forMode:NSRunLoopCommonModes];
}

- (IPChangeCompletion)beginIPChange {
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    [self.journal add:L(@"Подтверждена смена IP")];
    NSUInteger revision = ++self.closeEvent;
    self.reopenApps = nil;
    self.lastIPChange = NSDate.date;
    self.ipChangeItem.title = [self ipChangeTitle];
    BOOL notify = [settings boolForKey:NotifyIPChangesKey];
    dispatch_group_t event = dispatch_group_create();
    __block NSString *closeBody = nil;
    if ([settings boolForKey:ForceCloseOnIPChangeKey]) {
        dispatch_group_enter(event);
        [self closeTrackedAppsForIPChange:YES completion:^(NSArray<NSString *> *identifiers, NSString *body) {
            closeBody = body;
            if (self.closeEvent == revision) self.reopenApps = identifiers;
            dispatch_group_leave(event);
        }];
    }
    return ^(NSString *ipv4, NSString *ipv6) {
        if (!notify || ![settings boolForKey:NotifyIPChangesKey]) return;
        NotificationDetails details = (NotificationDetails)[settings integerForKey:NotificationDetailsKey];
        dispatch_group_enter(event);
        CheckNotificationBody(details, ipv4, ipv6, ^(NSString *body) {
            if (![settings boolForKey:NotifyIPChangesKey]) {
                dispatch_group_leave(event);
                return;
            }
            [self postIPNotification:L(@"Внешний IP изменился")
                body:body completion:^(NSError *error) {
                    (void)error;
                    dispatch_group_leave(event);
                }];
        });
        dispatch_group_notify(event, dispatch_get_main_queue(), ^{
            if (closeBody.length && [settings boolForKey:NotifyIPChangesKey])
                [self postIPNotification:L(@"Результат закрытия приложений") body:closeBody completion:nil];
        });
    };
}

- (void)postIPNotification:(NSString *)title body:(NSString *)body completion:(void (^)(NSError *))completion {
    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = title;
    content.body = body;
    UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString
        content:content trigger:nil];
    [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:request withCompletionHandler:completion];
}

- (void)testIPNotification {
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    if (self.testingNotification || ![settings boolForKey:NotifyIPChangesKey]) return;
    NotificationDetails details = (NotificationDetails)[settings integerForKey:NotificationDetailsKey];
    self.testingNotification = YES;
    [self refreshSettings];
    CheckIPs(^(NSString *ipv4, NSString *ipv6) {
        NSString *address4 = IsIPAddress(ipv4, AF_INET) ? ipv4 : nil;
        NSString *address6 = IsIPAddress(ipv6, AF_INET6) ? ipv6 : nil;
        CheckNotificationBody(details, address4, address6, ^(NSString *body) {
            self.testingNotification = NO;
            [self refreshSettings];
            if (![settings boolForKey:NotifyIPChangesKey]) return;
            [self postIPNotification:[GuardName stringByAppendingString:L(@" · проверка")]
                body:body completion:^(NSError *error) {
                    if (!error) return;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        ShowMessage(L(@"Не удалось отправить уведомление"), error.localizedDescription);
                    });
                }];
        });
    });
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    (void)center;
    (void)notification;
    completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler {
    (void)center;
    NSString *tag = response.notification.request.content.userInfo[UpdateNotificationTagKey];
    if (ReleaseVersion(tag) && [response.actionIdentifier isEqualToString:UNNotificationDefaultActionIdentifier]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showUpdateSettings];
            completionHandler();
        });
    } else {
        completionHandler();
    }
}

- (void)toggleLogin {
    SMAppService *service = SMAppService.mainAppService;
    if (service.status == SMAppServiceStatusRequiresApproval) {
        [SMAppService openSystemSettingsLoginItems];
        [self refreshSettings];
        return;
    }

    NSError *error = nil;
    BOOL success = service.status == SMAppServiceStatusEnabled ?
        [service unregisterAndReturnError:&error] : [service registerAndReturnError:&error];
    if (!success) {
        ShowMessage(L(@"Не удалось изменить автозапуск"), error.localizedDescription);
    } else if (service.status == SMAppServiceStatusRequiresApproval) {
        [SMAppService openSystemSettingsLoginItems];
    }
    [self refreshSettings];
}

- (void)editConfig {
    NSURL *url = ConfigURL();
    NSError *error = nil;
    if (!PrepareConfigForEditing(url, &error)) {
        ShowMessage(L(@"Не удалось открыть конфигурационный файл"), error.localizedDescription);
        return;
    }

    NSURL *editor = FindApp(@"com.apple.TextEdit");
    if (!editor) {
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]];
        return;
    }
    [NSWorkspace.sharedWorkspace openURLs:@[url] withApplicationAtURL:editor
        configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:^(
            NSRunningApplication *app, NSError *openError) {
        (void)app;
        if (openError) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]];
            });
        }
    }];
}

- (void)selectApp:(NSMenuItem *)item {
    [self askToOpen:item.representedObject];
}

- (void)askToOpen:(NSString *)identifier {
    [self askToOpenTargets:@[identifier]];
}

- (void)askToOpenTargets:(NSArray<NSString *> *)targets {
    if (self.prompt || self.opening) {
        [NSApp activateIgnoringOtherApps:YES];
        [self.prompt makeKeyAndOrderFront:nil];
        return;
    }

    NSString *problem = nil;
    NSArray<NSString *> *identifiers = ReadApps(&problem);
    NSMutableArray<NSString *> *valid = [NSMutableArray array];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *identifier in targets) {
        NSURL *url = [identifiers containsObject:identifier] ? FindApp(identifier) : nil;
        if (url) { [valid addObject:identifier]; [urls addObject:url]; }
    }
    if (!urls.count) {
        ShowMessage(L(@"Запуск отменён"), problem ?: L(@"Приложение не установлено или его Bundle ID отсутствует в .env."));
        if (self.shortcutTarget) [self quit];
        return;
    }

    self.pendingTargets = valid;
    const CGFloat textWidth = 412;
    const CGFloat iconSize = 108;
    self.prompt = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 592, urls.count > 1 ? 365 : 324)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.prompt.backgroundColor = AppWindowBackground();
    self.prompt.releasedWhenClosed = NO;
    self.prompt.title = GuardName;
    self.prompt.delegate = self;

    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSURL *url in urls) [names addObject:AppName(url)];
    NSString *appName = [names componentsJoinedByString:@", "];
    NSTextField *heading = [NSTextField wrappingLabelWithString:urls.count == 1 ?
        [NSString stringWithFormat:L(@"Открыть «%@»?"), appName] :
        [NSString stringWithFormat:L(@"Открыть приложения (%lu)?"), (unsigned long)urls.count]];
    heading.font = [NSFont systemFontOfSize:21 weight:NSFontWeightBold];
    heading.maximumNumberOfLines = 2;
    ((NSTextFieldCell *)heading.cell).truncatesLastVisibleLine = YES;
    heading.toolTip = appName;
    NSString *guidance = L(@"Сверьте внешние адреса с адресами VPN перед запуском.");
    if (urls.count > 1) {
        guidance = [[appName stringByAppendingString:@"\n"] stringByAppendingString:guidance];
    }
    self.promptHelp = [NSTextField wrappingLabelWithString:guidance];
    if (urls.count > 1) {
        self.promptHelp.maximumNumberOfLines = 3;
        ((NSTextFieldCell *)self.promptHelp.cell).truncatesLastVisibleLine = YES;
        self.promptHelp.toolTip = appName;
    }
    self.promptHelp.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    self.country = [NSTextField wrappingLabelWithString:@""];
    self.country.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    self.country.selectable = YES;
    self.ipv4 = [NSTextField wrappingLabelWithString:@""];
    self.ipv6 = [NSTextField wrappingLabelWithString:@""];
    for (NSTextField *label in @[self.ipv4, self.ipv6]) {
        label.font = [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightSemibold];
        label.selectable = YES;
    }

    self.refreshButton = [NSButton buttonWithTitle:L(@"Проверить ещё раз") target:self action:@selector(refreshIPs)];
    NSButton *cancel = [NSButton buttonWithTitle:L(@"Отмена") target:self action:@selector(cancelOpen)];
    cancel.keyEquivalent = @"\e";
    self.openButton = [NSButton buttonWithTitle:L(@"Открыть") target:self action:@selector(confirmOpen)];
    NSStackView *buttons = [NSStackView stackViewWithViews:@[self.refreshButton, cancel, self.openButton]];
    buttons.spacing = 9;

    NSArray<NSView *> *details = @[heading, self.promptHelp, self.country, self.ipv4, self.ipv6];
    NSStackView *stack = [NSStackView stackViewWithViews:[details arrayByAddingObject:buttons]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 12;
    [stack setCustomSpacing:16 afterView:self.country];
    [stack setCustomSpacing:16 afterView:self.ipv6];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    for (NSTextField *label in details) {
        label.preferredMaxLayoutWidth = textWidth;
        [label.widthAnchor constraintEqualToConstant:textWidth].active = YES;
    }

    NSImageView *icon = [[NSImageView alloc] initWithFrame:NSZeroRect];
    icon.image = urls.count == 1 ? [NSWorkspace.sharedWorkspace iconForFile:urls.firstObject.path] :
        [NSImage imageWithSystemSymbolName:@"square.grid.2x2" accessibilityDescription:appName];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    [icon setAccessibilityLabel:appName];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *view = self.prompt.contentView;
    [view addSubview:stack];
    [view addSubview:icon];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:24],
        [stack.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
        [stack.topAnchor constraintGreaterThanOrEqualToAnchor:view.topAnchor constant:20],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:view.bottomAnchor constant:-20],
        [icon.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
        [icon.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-24],
        [icon.leadingAnchor constraintGreaterThanOrEqualToAnchor:stack.trailingAnchor constant:20],
        [icon.widthAnchor constraintEqualToConstant:iconSize],
        [icon.heightAnchor constraintEqualToConstant:iconSize]
    ]];

    [self refreshIPs];
    [self.prompt center];
    [NSApp activateIgnoringOtherApps:YES];
    [self.prompt makeKeyAndOrderFront:nil];
    [self.prompt makeFirstResponder:cancel];
}

- (void)refreshIPs {
    NSWindow *prompt = self.prompt;
    NSUInteger revision = ++self.promptCheckRevision;
    self.ipv4.hidden = !ShowsConnectionField(ShowIPv4Key);
    self.ipv6.hidden = !ShowsConnectionField(ShowIPv6Key);
    self.country.hidden = !ShowsConnectionField(ShowCountryKey);
    BOOL showConnection = !self.ipv4.hidden || !self.ipv6.hidden || !self.country.hidden;
    self.promptHelp.hidden = !showConnection && self.pendingTargets.count < 2;
    self.refreshButton.hidden = !showConnection;
    self.openButton.enabled = !showConnection;
    if (!showConnection) return;

    self.ipv4.stringValue = L(@"IPv4   Проверяю…");
    self.ipv6.stringValue = L(@"IPv6   Проверяю…");
    self.country.stringValue = ConnectionCountryBlock(L(@"Определяю…"), L(@"Определяю…"));
    self.refreshButton.enabled = NO;
    CheckIPs(^(NSString *ipv4, NSString *ipv6) {
        if (self.prompt != prompt || self.promptCheckRevision != revision) return;
        self.ipv4.stringValue = [@"IPv4   " stringByAppendingString:DisplayedAddress(ipv4, AF_INET)];
        self.ipv6.stringValue = [@"IPv6   " stringByAppendingString:DisplayedAddress(ipv6, AF_INET6)];
        self.refreshButton.enabled = YES;
        self.openButton.enabled = YES;
        if (!self.country.hidden) {
            CheckCountries(ipv4, ipv6, ^(NSString *code4, NSString *code6) {
                if (self.prompt == prompt && self.promptCheckRevision == revision) {
                    self.country.stringValue = ConnectionCountryBlock(CountryName(code4), CountryName(code6));
                }
            });
        }
    });
}

- (void)cancelOpen {
    [self.prompt close];
}

- (void)windowWillClose:(NSNotification *)notification {
    if (notification.object == self.welcomeWindow) {
        self.welcomeWindow = nil;
        [self quit];
        return;
    }
    if (notification.object != self.prompt) return;
    self.prompt = nil;
    self.pendingTargets = nil;
    if (self.shortcutTarget && !self.opening) [self quit];
}

- (void)confirmOpen {
    if (!self.openButton.enabled || !self.prompt || self.opening) return;
    self.opening = YES;
    NSArray<NSString *> *targets = self.pendingTargets;
    [self.prompt close];

    NSString *problem = nil;
    NSArray<NSString *> *identifiers = ReadApps(&problem);
    dispatch_group_t launches = dispatch_group_create();
    NSMutableArray<NSString *> *errors = [NSMutableArray array];
    for (NSString *identifier in targets) {
        NSURL *url = [identifiers containsObject:identifier] ? FindApp(identifier) : nil;
        if (!url) {
            [errors addObject:problem ?: L(@"Приложение не установлено или удалено из .env.")];
            continue;
        }
        dispatch_group_enter(launches);
        [NSWorkspace.sharedWorkspace openApplicationAtURL:url
            configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:^(
                NSRunningApplication *app, NSError *error) {
            (void)app;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error) [errors addObject:error.localizedDescription];
                dispatch_group_leave(launches);
            });
        }];
    }
    dispatch_group_notify(launches, dispatch_get_main_queue(), ^{
        self.opening = NO;
        if (errors.count) ShowMessage(L(@"Не удалось открыть приложение"), [errors componentsJoinedByString:@"\n"]);
        if (self.shortcutTarget) [self quit];
    });
}

- (void)createLaunchers {
    NSString *problem = nil;
    NSArray<NSString *> *identifiers = ReadApps(&problem);
    if (problem) {
        ShowMessage(L(@"Не удалось создать ярлыки"), problem);
        return;
    }

    NSError *error = nil;
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *folder = LaunchersURL();
    if (![files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:&error]) {
        ShowMessage(L(@"Не удалось создать папку с ярлыками"), error.localizedDescription);
        return;
    }

    NSMutableArray<NSString *> *issues = [NSMutableArray array];
    for (NSString *identifier in identifiers) {
        NSURL *target = FindApp(identifier);
        if (!target) {
            [issues addObject:[NSString stringWithFormat:L(@"%@ — приложение не найдено."), identifier]];
            continue;
        }
        NSString *name = [AppName(target) stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        NSURL *dest = [folder URLByAppendingPathComponent:
            [NSString stringWithFormat:@"%@ — %@.app", name, GuardName]];
        BOOL replace = [files fileExistsAtPath:dest.path];
        if (replace && !OwnsLauncher(dest, identifier)) {
            [issues addObject:[NSString stringWithFormat:L(@"%@ — такой ярлык уже есть."), name]];
            continue;
        }

        error = nil;
        if (!InstallLauncher(target, identifier, dest, NSBundle.mainBundle, replace, &error)) {
            [issues addObject:[NSString stringWithFormat:@"%@ — %@", name,
                error.localizedDescription ?: L(@"не удалось сохранить или подписать ярлык.")]];
        }
    }

    if (issues.count) ShowMessage(L(@"Часть ярлыков недоступна"), [issues componentsJoinedByString:@"\n"]);
    [NSWorkspace.sharedWorkspace openURL:folder];
}
@end

int main() {
    @autoreleasepool {
        __attribute__((objc_precise_lifetime)) NSFileHandle *mainLock = nil;
        if (![NSBundle.mainBundle objectForInfoDictionaryKey:TargetBundleIDKey]) {
            int failure = 0;
            mainLock = AcquireMainInstanceLock(&failure);
            if (!mainLock) {
                if (failure == EWOULDBLOCK) return 0;
                (void)NSApplication.sharedApplication;
                ShowMessage(L(@"Не удалось запустить Route Shield"),
                    [NSError errorWithDomain:NSPOSIXErrorDomain code:failure userInfo:nil].localizedDescription);
                return 1;
            }
        }
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) GuardApp *delegate = [[GuardApp alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
