//
//  YLPSettingsManager.h
//  YouLyPlusTIDAL
//
//  Persistent settings for the tweak (mirrors userscript CONFIG).
//

#ifndef YLPSettingsManager_h
#define YLPSettingsManager_h

#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, YLPPreferredSource) {
    YLPPreferredSourceAuto = 0,
    YLPPreferredSourceKPoe,
    YLPPreferredSourceLRCLIB
};

@interface YLPSettingsManager : NSObject

+ (instancetype)shared;

// Display
@property (nonatomic, assign) BOOL wordByWord;
@property (nonatomic, assign) BOOL blurInactive;
@property (nonatomic, assign) BOOL lightweightMode;
@property (nonatomic, assign) CGFloat fontSize;

// Sync
@property (nonatomic, assign) NSInteger syncOffsetMs;

// Source
@property (nonatomic, assign) YLPPreferredSource preferredSource;

// Translation & Romanization
@property (nonatomic, assign) BOOL translationEnabled;
@property (nonatomic, assign) BOOL romanizationEnabled;
@property (nonatomic, copy) NSString *translationTargetLang;

// Save
- (void)save;

@end

#endif /* YLPSettingsManager_h */
