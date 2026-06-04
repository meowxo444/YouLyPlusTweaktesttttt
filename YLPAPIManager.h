//
//  YLPAPIManager.h
//  YouLyPlusTIDAL
//
//  Central API manager that ports ALL lyrics fetching logic from the
//  YouLy+ userscript (v4.3.0-tidal3) to native iOS Objective-C.
//
//  API sources implemented:
//    1. KPoe / LyricsPlus mirrors  (primary)
//    2. Radiant Lyrics / Atomix    (secondary fallback)
//    3. LRCLIB                     (tertiary fallback)
//    4. KPoe Catalog Search        (last-resort metadata enrichment)
//

#ifndef YLPAPIManager_h
#define YLPAPIManager_h

#import <Foundation/Foundation.h>
#import "YLPLyricsModel.h"

@interface YLPAPIManager : NSObject

+ (instancetype)shared;

/// Fetch lyrics using the same cascading logic as the userscript.
/// Returns nil if no lyrics found from any source.
- (void)fetchLyricsForSong:(YLPSongInfo *)songInfo
                completion:(void(^)(YLPLyrics * _Nullable lyrics, NSError * _Nullable error))completion;

/// Cancel any in-flight request.
- (void)cancelCurrentRequest;

@end

#endif /* YLPAPIManager_h */
