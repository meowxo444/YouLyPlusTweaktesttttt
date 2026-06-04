//
//  Tweak.xm
//  YouLyPlusTIDAL
//
//  Main hook file for YouLy+ TIDAL iOS tweak.
//  Hooks into WiMP.LyricsScene, WiMP.LyricsService, WiMP.PlayerScene,
//  and system classes to inject external lyrics from YouLy+ APIs.
//
//  Architecture (mirrors userscript flow):
//  1. MPNowPlayingInfoCenter detects song change -> extracts title/artist/duration
//  2. YLPAPIManager fetches lyrics from KPoe/Radiant/LRCLIB cascade
//  3. YLPLyricsService converts results to TIDAL-native LyricsSubtitle format
//  4. Data is injected directly into the active LyricsScene's properties
//  5. LyricsScene renders the lyrics natively via LyricsCollectionViewCell
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <AVFoundation/AVFoundation.h>
#import "YLPLyricsService.h"
#import "YLPAPIManager.h"
#import "YLPSettingsManager.h"
#import "YLPLyricsModel.h"

// ============================================================================
#pragma mark - TIDAL Class Declarations
// ============================================================================
// These are the Swift classes from the WiMP module, found via binary analysis.
// Swift classes are accessed via their mangled ObjC names _TtC4WiMP<ClassName>

// _TtC4WiMP11LyricsScene = WiMP.LyricsScene
@interface _TtC4WiMP11LyricsScene : UIViewController
@property (nonatomic, strong) NSArray *lyricsSubtitleArray;
@property (nonatomic, copy) NSString *lyricsMode;
@property (nonatomic, copy) NSString *lyricsProvider;
@property (nonatomic, copy) NSString *providerLyricsId;
@property (nonatomic, strong) id lyricsDataSource;
- (void)lyricsDidChange:(NSNotification *)notification;
@end

// _TtC4WiMP13LyricsService = WiMP.LyricsService
@interface _TtC4WiMP13LyricsService : NSObject
@property (nonatomic, copy) NSString *lyricsProvider;
@property (nonatomic, copy) NSString *providerLyricsId;
@end

// _TtC4WiMP11PlayerScene = WiMP.PlayerScene
@interface _TtC4WiMP11PlayerScene : UIViewController
@property (nonatomic, weak) IBOutlet UIButton *lyricsButton;
- (IBAction)didTapLyricsButton:(id)sender;
- (void)setLyricsButton:(UIButton *)lyricsButton;
@end

// _TtC4WiMP22NowPlayingPremiumScene = WiMP.NowPlayingPremiumScene
@interface _TtC4WiMP22NowPlayingPremiumScene : UIViewController
@property (nonatomic, strong) UIButton *nowPlayingLyricsButton;
@end

// ============================================================================
#pragma mark - Global State
// ============================================================================

static NSString *gCurrentTitle = nil;
static NSString *gCurrentArtist = nil;
static NSString *gCurrentAlbum = nil;
static NSTimeInterval gCurrentDuration = 0;
static NSString *gCurrentISRC = nil;
static BOOL gLyricsInjected = NO;
static BOOL gIsFetching = NO;
static NSArray *gLastInjectedSubtitles = nil;
static NSString *gLastInjectedMode = nil;
static NSString *gLastInjectedProvider = nil;
static __weak _TtC4WiMP11LyricsScene *gActiveLyricsScene = nil;

// ============================================================================
#pragma mark - Song Change Detection & Lyrics Fetch
// ============================================================================

static void ylp_fetchLyrics() {
    if (gIsFetching) return;
    if (!gCurrentTitle.length || !gCurrentArtist.length) return;
    
    gLyricsInjected = NO;
    gIsFetching = YES;
    
    NSLog(@"[YouLy+] Fetching lyrics for: %@ - %@ (album: %@, duration: %.0f)",
          gCurrentArtist, gCurrentTitle, gCurrentAlbum, gCurrentDuration);
    
    [[YLPLyricsService shared] fetchAndInjectLyricsForTitle:gCurrentTitle
                                                    artist:gCurrentArtist
                                                     album:gCurrentAlbum
                                                  duration:gCurrentDuration
                                                      isrc:gCurrentISRC ?: @""];
}

static void ylp_handleSongChange(NSString *title, NSString *artist, NSString *album, NSTimeInterval duration, NSString *isrc) {
    if (!title.length || !artist.length) return;
    
    BOOL changed = (![title isEqualToString:gCurrentTitle] || ![artist isEqualToString:gCurrentArtist]);
    if (!changed) return;
    
    gCurrentTitle = [title copy];
    gCurrentArtist = [artist copy];
    gCurrentAlbum = [album copy] ?: @"";
    gCurrentDuration = duration;
    gCurrentISRC = [isrc copy] ?: @"";
    gLyricsInjected = NO;
    gIsFetching = NO;
    
    NSLog(@"[YouLy+] Song changed: %@ - %@", artist, title);
    
    // Small delay to let TIDAL's internal state settle
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ylp_fetchLyrics();
    });
}

/// Find the active LyricsScene in the view hierarchy
static _TtC4WiMP11LyricsScene *ylp_findActiveLyricsScene() {
    if (gActiveLyricsScene && gActiveLyricsScene.view.window) return gActiveLyricsScene;
    
    // Search all windows for LyricsScene
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        UIViewController *rootVC = window.rootViewController;
        if (!rootVC) continue;
        
        // BFS through the view controller hierarchy
        NSMutableArray *queue = [NSMutableArray arrayWithObject:rootVC];
        while (queue.count > 0) {
            UIViewController *vc = queue.firstObject;
            [queue removeObjectAtIndex:0];
            
            if ([vc isKindOfClass:%c(_TtC4WiMP11LyricsScene)]) {
                gActiveLyricsScene = (_TtC4WiMP11LyricsScene *)vc;
                return gActiveLyricsScene;
            }
            
            [queue addObjectsFromArray:vc.childViewControllers];
            
            // Also check presented view controllers
            if (vc.presentedViewController) {
                [queue addObject:vc.presentedViewController];
            }
        }
    }
    
    return nil;
}

/// Find the active PlayerScene in the view hierarchy
static _TtC4WiMP11PlayerScene *ylp_findActivePlayerScene() {
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        UIViewController *rootVC = window.rootViewController;
        if (!rootVC) continue;
        
        NSMutableArray *queue = [NSMutableArray arrayWithObject:rootVC];
        while (queue.count > 0) {
            UIViewController *vc = queue.firstObject;
            [queue removeObjectAtIndex:0];
            
            if ([vc isKindOfClass:%c(_TtC4WiMP11PlayerScene)]) {
                return (_TtC4WiMP11PlayerScene *)vc;
            }
            
            [queue addObjectsFromArray:vc.childViewControllers];
            if (vc.presentedViewController) {
                [queue addObject:vc.presentedViewController];
            }
        }
    }
    return nil;
}

/// Inject lyrics data directly into the active LyricsScene
static void ylp_injectLyricsIntoScene(NSArray *subtitleArray, NSString *mode, NSString *provider) {
    dispatch_async(dispatch_get_main_queue(), ^{
        _TtC4WiMP11LyricsScene *scene = ylp_findActiveLyricsScene();
        if (!scene) {
            NSLog(@"[YouLy+] No active LyricsScene found - lyrics will be injected when scene appears");
            return;
        }
        
        // Set properties directly on the LyricsScene
        @try {
            [scene setValue:subtitleArray forKey:@"lyricsSubtitleArray"];
            [scene setValue:mode forKey:@"lyricsMode"];
            [scene setValue:provider forKey:@"lyricsProvider"];
            [scene setValue:@"" forKey:@"providerLyricsId"];
            
            gLyricsInjected = YES;
            NSLog(@"[YouLy+] Injected %lu lyrics lines into active LyricsScene", (unsigned long)subtitleArray.count);
            
            // Force the collection view to reload
            UICollectionView *(*findCV)(UIView *) = ^UICollectionView*(UIView *view) {
                if ([view isKindOfClass:[UICollectionView class]]) return (UICollectionView *)view;
                for (UIView *sub in view.subviews) {
                    UICollectionView *found = findCV(sub);
                    if (found) return found;
                }
                return nil;
            };
            
            UICollectionView *cv = findCV(scene.view);
            if (cv) {
                [cv reloadData];
                NSLog(@"[YouLy+] Reloaded lyrics collection view");
            }
        } @catch (NSException *e) {
            NSLog(@"[YouLy+] Error injecting lyrics: %@", e);
        }
    });
}

/// Ensure the lyrics button is always visible on the PlayerScene
static void ylp_ensureLyricsButtonVisible() {
    dispatch_async(dispatch_get_main_queue(), ^{
        _TtC4WiMP11PlayerScene *playerScene = ylp_findActivePlayerScene();
        if (!playerScene) return;
        
        @try {
            UIButton *lyricsButton = [playerScene valueForKey:@"lyricsButton"];
            if (lyricsButton) {
                lyricsButton.hidden = NO;
                lyricsButton.alpha = 1.0;
                lyricsButton.userInteractionEnabled = YES;
            }
        } @catch (NSException *e) {
            // Key might not exist on all player configurations
        }
    });
}

// ============================================================================
#pragma mark - LyricsScene Hook
// ============================================================================

%hook _TtC4WiMP11LyricsScene

- (void)viewDidLoad {
    %orig;
    gActiveLyricsScene = self;
    NSLog(@"[YouLy+] LyricsScene loaded and tracked");
    
    // Register for our external lyrics notification
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(ylp_externalLyricsChanged:)
                                                 name:@"YouLyPlusLyricsReady"
                                               object:nil];
}

- (void)ylp_externalLyricsChanged:(NSNotification *)notification {
    NSDictionary *userInfo = notification.userInfo;
    if (!userInfo) return;
    
    NSArray *subtitleArray = userInfo[@"lyricsSubtitleArray"];
    if (!subtitleArray || ![subtitleArray isKindOfClass:[NSArray class]] || subtitleArray.count == 0) return;
    
    NSLog(@"[YouLy+] LyricsScene received external lyrics (%lu lines)", (unsigned long)subtitleArray.count);
    
    // Set the properties directly
    self.lyricsSubtitleArray = subtitleArray;
    self.lyricsMode = userInfo[@"lyricsMode"] ?: @"timeSynced";
    self.lyricsProvider = userInfo[@"lyricsProvider"] ?: @"YouLy+";
    self.providerLyricsId = userInfo[@"providerLyricsId"] ?: @"";
    
    gLyricsInjected = YES;
    
    // Cache for re-injection
    gLastInjectedSubtitles = subtitleArray;
    gLastInjectedMode = userInfo[@"lyricsMode"] ?: @"timeSynced";
    gLastInjectedProvider = userInfo[@"lyricsProvider"] ?: @"YouLy+";
    
    // Reload the collection view to display new lyrics
    UICollectionView *(*findCV)(UIView *) = ^UICollectionView*(UIView *view) {
        if ([view isKindOfClass:[UICollectionView class]]) return (UICollectionView *)view;
        for (UIView *sub in view.subviews) {
            UICollectionView *found = findCV(sub);
            if (found) return found;
        }
        return nil;
    };
    
    UICollectionView *cv = findCV(self.view);
    if (cv) {
        [cv reloadData];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    gActiveLyricsScene = self;
}

- (void)dealloc {
    if (gActiveLyricsScene == self) gActiveLyricsScene = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:@"YouLyPlusLyricsReady"
                                                  object:nil];
    %orig;
}

// When TIDAL's native lyricsDidChange: is called, check if we should override
- (void)lyricsDidChange:(NSNotification *)notification {
    %orig;
    
    // If TIDAL's native lyrics are empty/absent, and we have external lyrics,
    // re-inject ours directly
    if ((!self.lyricsSubtitleArray || self.lyricsSubtitleArray.count == 0) && gLyricsInjected && gLastInjectedSubtitles) {
        self.lyricsSubtitleArray = gLastInjectedSubtitles;
        self.lyricsMode = gLastInjectedMode ?: @"timeSynced";
        self.lyricsProvider = gLastInjectedProvider ?: @"YouLy+";
        self.providerLyricsId = @"";
        
        UICollectionView *(*findCV)(UIView *) = ^UICollectionView*(UIView *view) {
            if ([view isKindOfClass:[UICollectionView class]]) return (UICollectionView *)view;
            for (UIView *sub in view.subviews) {
                UICollectionView *found = findCV(sub);
                if (found) return found;
            }
            return nil;
        };
        UICollectionView *cv = findCV(self.view);
        if (cv) [cv reloadData];
    }
}

%end

// ============================================================================
#pragma mark - LyricsService Hook
// ============================================================================

%hook _TtC4WiMP13LyricsService

- (id)init {
    id orig = %orig;
    
    // Listen for song changes to proactively fetch external lyrics
    [[NSNotificationCenter defaultCenter] addObserverForName:@"YouLyPlusSongChanged"
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        NSDictionary *info = note.userInfo;
        if (!info) return;
        NSString *title = info[@"title"];
        NSString *artist = info[@"artist"];
        if (!title.length || !artist.length) return;
        [[YLPLyricsService shared] fetchAndInjectLyricsForTitle:title
                                                        artist:artist
                                                         album:info[@"album"] ?: @""
                                                      duration:[info[@"duration"] doubleValue]
                                                          isrc:info[@"isrc"] ?: @""];
    }];
    
    return orig;
}

%end

// ============================================================================
#pragma mark - PlayerScene Hook
// ============================================================================

%hook _TtC4WiMP11PlayerScene

- (void)viewDidLoad {
    %orig;
    NSLog(@"[YouLy+] PlayerScene loaded");
}

- (IBAction)didTapLyricsButton:(id)sender {
    NSLog(@"[YouLy+] Lyrics button tapped");
    
    // If no lyrics injected yet, trigger a fetch
    if (!gLyricsInjected && gCurrentTitle.length > 0 && gCurrentArtist.length > 0 && !gIsFetching) {
        [[YLPLyricsService shared] fetchAndInjectLyricsForTitle:gCurrentTitle
                                                        artist:gCurrentArtist
                                                         album:gCurrentAlbum
                                                      duration:gCurrentDuration
                                                          isrc:gCurrentISRC ?: @""];
    }
    
    %orig;
}

// Always show the lyrics button
- (UIButton *)lyricsButton {
    UIButton *btn = %orig;
    if (btn) {
        btn.hidden = NO;
        btn.alpha = 1.0;
        btn.userInteractionEnabled = YES;
    }
    return btn;
}

- (void)viewDidLayoutSubviews {
    %orig;
    
    @try {
        UIButton *btn = [self valueForKey:@"lyricsButton"];
        if (btn) {
            btn.hidden = NO;
            btn.alpha = 1.0;
            btn.userInteractionEnabled = YES;
        }
    } @catch (NSException *e) {}
}

%end

// ============================================================================
#pragma mark - NowPlayingPremiumScene Hook
// ============================================================================

%hook _TtC4WiMP22NowPlayingPremiumScene

- (void)viewDidLoad {
    %orig;
    NSLog(@"[YouLy+] NowPlayingPremiumScene loaded");
}

- (UIButton *)nowPlayingLyricsButton {
    UIButton *btn = %orig;
    if (btn) {
        btn.hidden = NO;
        btn.alpha = 1.0;
        btn.userInteractionEnabled = YES;
    }
    return btn;
}

%end

// ============================================================================
#pragma mark - MPNowPlayingInfoCenter Hook - Primary Song Change Detection
// ============================================================================

%hook MPNowPlayingInfoCenter

- (void)setNowPlayingInfo:(NSDictionary *)nowPlayingInfo {
    %orig;
    
    if (!nowPlayingInfo) return;
    
    NSString *title = nowPlayingInfo[MPMediaItemPropertyTitle];
    NSString *artist = nowPlayingInfo[MPMediaItemPropertyArtist];
    NSString *album = nowPlayingInfo[MPMediaItemPropertyAlbumTitle];
    NSNumber *duration = nowPlayingInfo[MPMediaItemPropertyPlaybackDuration];
    
    ylp_handleSongChange(title, artist, album, duration ? [duration doubleValue] : 0, nil);
    
    // Post song change notification for LyricsService hook
    [[NSNotificationCenter defaultCenter] postNotificationName:@"YouLyPlusSongChanged"
                                                        object:nil
                                                      userInfo:@{
        @"title": title ?: @"",
        @"artist": artist ?: @"",
        @"album": album ?: @"",
        @"duration": duration ?: @(0),
        @"isrc": @""
    }];
    
    // Ensure lyrics button stays visible
    ylp_ensureLyricsButtonVisible();
}

%end

// ============================================================================
#pragma mark - AVPlayer Hook - Secondary Song Change Detection
// ============================================================================

%hook AVPlayer

- (void)replaceCurrentItemWithPlayerItem:(AVPlayerItem *)item {
    %orig;
    
    if (!item) return;
    
    // Extract metadata from the player item's asset after a short delay
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSArray<AVMetadataItem *> *metadata = item.asset.commonMetadata;
        
        NSString *title = nil;
        NSString *artist = nil;
        NSString *album = nil;
        NSTimeInterval duration = CMTimeGetSeconds(item.duration);
        
        for (AVMetadataItem *metaItem in metadata) {
            if (![metaItem.commonKey isKindOfClass:[NSString class]]) continue;
            NSString *key = metaItem.commonKey;
            NSString *value = metaItem.stringValue;
            
            if ([key isEqualToString:AVMetadataCommonKeyTitle] && value.length > 0) title = value;
            else if ([key isEqualToString:AVMetadataCommonKeyArtist] && value.length > 0) artist = value;
            else if ([key isEqualToString:AVMetadataCommonKeyAlbumName] && value.length > 0) album = value;
        }
        
        if (title.length > 0 && artist.length > 0) {
            ylp_handleSongChange(title, artist, album, isfinite(duration) ? duration : 0, nil);
            ylp_ensureLyricsButtonVisible();
        }
    });
}

%end

// ============================================================================
#pragma mark - YLPLyricsService Notification Observer
// ============================================================================

// Listen for when our lyrics service has results ready, and inject them
// into the active LyricsScene.

%ctor {
    NSLog(@"[YouLy+] v1.0.0 TIDAL iOS loaded");
    NSLog(@"[YouLy+] APIs: KPoe/LyricsPlus, Radiant/Atomix, LRCLIB");
    
    // Initialize all services
    [YLPSettingsManager shared];
    [YLPAPIManager shared];
    [YLPLyricsService shared];
    
    // Observe lyrics ready notifications from YLPLyricsService
    [[NSNotificationCenter defaultCenter] addObserverForName:@"YouLyPlusLyricsReady"
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        NSLog(@"[YouLy+] Lyrics ready notification received");
        gIsFetching = NO;
        ylp_ensureLyricsButtonVisible();
    }];
    
    // Observe WMPLyricsChangedNotification to intercept and augment
    [[NSNotificationCenter defaultCenter] addObserverForName:@"WMPLyricsChangedNotification"
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        NSDictionary *userInfo = note.userInfo;
        gIsFetching = NO;
        
        if (userInfo[@"unavailable"]) {
            gLyricsInjected = NO;
            // Clear any stale lyrics from the scene
            _TtC4WiMP11LyricsScene *scene = ylp_findActiveLyricsScene();
            if (scene) {
                scene.lyricsSubtitleArray = @[];
                scene.lyricsMode = @"None";
            }
            return;
        }
        
        if (userInfo[@"isExternal"]) {
            NSArray *subtitles = userInfo[@"lyricsSubtitleArray"];
            NSString *mode = userInfo[@"lyricsMode"];
            NSString *provider = userInfo[@"lyricsProvider"];
            
            if (subtitles && [subtitles isKindOfClass:[NSArray class]] && subtitles.count > 0) {
                ylp_injectLyricsIntoScene(subtitles, mode, provider);
            }
        }
    }];
    
    // Periodic enforcement of lyrics button visibility using GCD timer
    static dispatch_source_t buttonVisibilityTimer;
    buttonVisibilityTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                    dispatch_get_main_queue());
    dispatch_source_set_timer(buttonVisibilityTimer,
                              dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                              3 * NSEC_PER_SEC,
                              0.5 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(buttonVisibilityTimer, ^{
        ylp_ensureLyricsButtonVisible();
    });
    dispatch_resume(buttonVisibilityTimer);
}
