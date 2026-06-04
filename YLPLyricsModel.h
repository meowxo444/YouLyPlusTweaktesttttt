//
//  YLPLyricsModel.h
//  YouLyPlusTIDAL
//
//  Lyrics data model that mirrors the userscript's internal format
//  and can be converted to TIDAL's native LyricsSubtitle format.
//

#ifndef YLPLyricsModel_h
#define YLPLyricsModel_h

#import <Foundation/Foundation.h>

#pragma mark - Syllable Model (Word-by-Word)

@interface YLPSyllable : NSObject
@property (nonatomic, copy)   NSString *text;
@property (nonatomic, assign) NSTimeInterval time;       // ms from userscript
@property (nonatomic, assign) NSTimeInterval duration;   // ms
@property (nonatomic, assign) BOOL isBackground;
@property (nonatomic, copy)   NSString *romanization;
@end

#pragma mark - Lyrics Line Model

@interface YLPLyricsLine : NSObject
@property (nonatomic, copy)   NSString *text;
@property (nonatomic, assign) NSTimeInterval startTime;  // seconds
@property (nonatomic, assign) NSTimeInterval endTime;    // seconds
@property (nonatomic, assign) NSTimeInterval duration;   // seconds
@property (nonatomic, assign) BOOL isGap;
@property (nonatomic, copy)   NSString *translation;
@property (nonatomic, copy)   NSString *romanization;
@property (nonatomic, strong) NSArray<YLPSyllable *> *syllabus;
@end

#pragma mark - Lyrics Metadata

@interface YLPLyricsMetadata : NSObject
@property (nonatomic, copy)   NSString *source;
@property (nonatomic, copy)   NSString *writers;
@property (nonatomic, copy)   NSString *title;
@property (nonatomic, copy)   NSString *artist;
@property (nonatomic, copy)   NSString *album;
@property (nonatomic, assign) NSTimeInterval duration;
@property (nonatomic, copy)   NSString *cached;
@end

#pragma mark - Sync Type

typedef NS_ENUM(NSInteger, YLPLyricsSyncType) {
    YLPLyricsSyncTypeNone = 0,   // Plain/unsynced lyrics
    YLPLyricsSyncTypeLine = 1,   // Line-by-line synced
    YLPLyricsSyncTypeWord = 2    // Word-by-word (syllable) synced
};

#pragma mark - Complete Lyrics Result

@interface YLPLyrics : NSObject
@property (nonatomic, assign) YLPLyricsSyncType syncType;
@property (nonatomic, strong) NSArray<YLPLyricsLine *> *lines;
@property (nonatomic, strong) YLPLyricsMetadata *metadata;
@end

#pragma mark - Song Info (for API queries)

@interface YLPSongInfo : NSObject
@property (nonatomic, copy)   NSString *title;
@property (nonatomic, copy)   NSString *artist;
@property (nonatomic, copy)   NSString *album;
@property (nonatomic, assign) NSTimeInterval duration;  // seconds
@property (nonatomic, copy)   NSString *isrc;
@end

#endif /* YLPLyricsModel_h */
