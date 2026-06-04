//
//  YLPSettingsManager.mm
//  YouLyPlusTIDAL
//
//  Implementation of persistent settings manager.
//

#import "YLPSettingsManager.h"

static NSString *const kSettingsKey = @"YouLyPlusTIDAL_Settings";

@interface YLPSettingsManager ()
@property (nonatomic, strong) NSMutableDictionary *defaults;
@end

@implementation YLPSettingsManager

+ (instancetype)shared {
    static YLPSettingsManager *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[YLPSettingsManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        [self loadSettings];
    }
    return self;
}

- (void)loadSettings {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSData *data = [ud dataForKey:kSettingsKey];
    if (data) {
        NSError *error;
        NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
        if (dict && !error) {
            [self applyDict:dict];
            return;
        }
    }
    // Defaults
    _wordByWord = YES;
    _blurInactive = YES;
    _lightweightMode = NO;
    _fontSize = 25.0;
    _syncOffsetMs = 0;
    _preferredSource = YLPPreferredSourceAuto;
    _translationEnabled = NO;
    _romanizationEnabled = NO;
    _translationTargetLang = @"en";
}

- (void)applyDict:(NSDictionary *)d {
    _wordByWord = d[@"wordByWord"] ? [d[@"wordByWord"] boolValue] : YES;
    _blurInactive = d[@"blurInactive"] ? [d[@"blurInactive"] boolValue] : YES;
    _lightweightMode = d[@"lightweightMode"] ? [d[@"lightweightMode"] boolValue] : NO;
    _fontSize = d[@"fontSize"] ? [d[@"fontSize"] doubleValue] : 25.0;
    _syncOffsetMs = d[@"syncOffsetMs"] ? [d[@"syncOffsetMs"] integerValue] : 0;
    _preferredSource = d[@"preferredSource"] ? [d[@"preferredSource"] integerValue] : YLPPreferredSourceAuto;
    _translationEnabled = d[@"translationEnabled"] ? [d[@"translationEnabled"] boolValue] : NO;
    _romanizationEnabled = d[@"romanizationEnabled"] ? [d[@"romanizationEnabled"] boolValue] : NO;
    _translationTargetLang = d[@"translationTargetLang"] ?: @"en";
}

- (NSDictionary *)toDict {
    return @{
        @"wordByWord": @(_wordByWord),
        @"blurInactive": @(_blurInactive),
        @"lightweightMode": @(_lightweightMode),
        @"fontSize": @(_fontSize),
        @"syncOffsetMs": @(_syncOffsetMs),
        @"preferredSource": @(_preferredSource),
        @"translationEnabled": @(_translationEnabled),
        @"romanizationEnabled": @(_romanizationEnabled),
        @"translationTargetLang": _translationTargetLang ?: @"en"
    };
}

- (void)save {
    @synchronized (self) {
        NSError *error;
        NSData *data = [NSJSONSerialization dataWithJSONObject:[self toDict] options:0 error:&error];
        if (data && !error) {
            [[NSUserDefaults standardUserDefaults] setObject:data forKey:kSettingsKey];
            [[NSUserDefaults standardUserDefaults] synchronize];
        }
    }
}

@end
