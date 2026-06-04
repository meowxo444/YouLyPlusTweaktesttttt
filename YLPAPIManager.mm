//
//  YLPAPIManager.mm
//  YouLyPlusTIDAL
//
//  Full implementation of all lyrics APIs from YouLy+ userscript v4.3.0-tidal3.
//  Ports: KPoe/LyricsPlus, Radiant/Atomix, LRCLIB, and catalog search fallback.
//

#import "YLPAPIManager.h"
#import "YLPSettingsManager.h"

static NSTimeInterval const kFetchTimeout = 8.0;

// ============================================================================
#pragma mark - Utility Functions
// ============================================================================

static NSString *normalizeText(NSString *s) {
    if (!s) return @"";
    NSMutableString *ms = [s lowercaseString].mutableCopy;
    [ms replaceOccurrencesOfString:@"\u2018" withString:@"'" options:0 range:NSMakeRange(0, ms.length)];
    [ms replaceOccurrencesOfString:@"\u2019" withString:@"'" options:0 range:NSMakeRange(0, ms.length)];
    [ms replaceOccurrencesOfString:@"\u201C" withString:@"\"" options:0 range:NSMakeRange(0, ms.length)];
    [ms replaceOccurrencesOfString:@"\u201D" withString:@"\"" options:0 range:NSMakeRange(0, ms.length)];
    NSString *result = [ms stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    // Collapse whitespace
    NSArray *parts = [result componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSMutableArray *filtered = [NSMutableArray array];
    for (NSString *p in parts) {
        if (p.length > 0) [filtered addObject:p];
    }
    return [filtered componentsJoinedByString:@" "];
}

static NSString *stripFeaturing(NSString *title) {
    if (!title) return @"";
    // Remove (feat. ...), (ft. ...), (with ...), (prod. ...)
    NSRegularExpression *featRegex = [NSRegularExpression
        regularExpressionWithPattern:@"\\s*\\((?:feat\\.|ft\\.|with|prod\\.)[^)]*\\)\\s*"
        options:NSRegularExpressionCaseInsensitive error:nil];
    NSString *result = [featRegex stringByReplacingMatchesInString:title
                                                         options:0
                                                           range:NSMakeRange(0, title.length)
                                                    withTemplate:@" "];
    // Remove [feat. ...], [ft. ...], etc.
    NSRegularExpression *bracketRegex = [NSRegularExpression
        regularExpressionWithPattern:@"\\s*\\[(?:feat\\.|ft\\.|with|prod\\.)[^]]*\\]\\s*"
        options:NSRegularExpressionCaseInsensitive error:nil];
    result = [bracketRegex stringByReplacingMatchesInString:result
                                                    options:0
                                                      range:NSMakeRange(0, result.length)
                                               withTemplate:@" "];
    return [result stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

static id jsonFromData(NSData *data) {
    if (!data) return nil;
    NSError *error;
    id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&error];
    if (error) return nil;
    return json;
}

// ============================================================================
#pragma mark - KPoe / LyricsPlus API
// ============================================================================

@interface YLPAPIManager ()
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *ipCache;
@property (nonatomic, strong) NSURLSessionDataTask *currentTask;
@property (nonatomic, assign) NSUInteger fetchGeneration;
@end

@implementation YLPAPIManager

+ (instancetype)shared {
    static YLPAPIManager *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[YLPAPIManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
        config.timeoutIntervalForRequest = kFetchTimeout;
        config.timeoutIntervalForResource = kFetchTimeout * 2;
        config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        config.HTTPShouldSetCookies = NO;
        config.HTTPAdditionalHeaders = @{
            @"Accept": @"application/json",
            @"User-Agent": @"YouLyPlus-TIDAL-iOS/1.0"
        };
        _session = [NSURLSession sessionWithConfiguration:config delegate:nil delegateQueue:[NSOperationQueue mainQueue]];
        _ipCache = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)cancelCurrentRequest {
    [_currentTask cancel];
    _currentTask = nil;
}

// ============================================================================
#pragma mark - Main Fetch (Userscript LyricsService.fetch)
// ============================================================================

- (void)fetchLyricsForSong:(YLPSongInfo *)songInfo
                completion:(void(^)(YLPLyrics * _Nullable, NSError * _Nullable))completion {
    [self cancelCurrentRequest];
    self.fetchGeneration++;
    
    YLPPreferredSource pref = [YLPSettingsManager shared].preferredSource;
    
    // Build the cascade based on preferredSource, exactly like the userscript
    NSMutableArray *steps = [NSMutableArray array];
    
    if (pref == YLPPreferredSourceAuto || pref == YLPPreferredSourceKPoe) {
        [steps addObject:@"kpoe"];
    }
    if (pref == YLPPreferredSourceAuto) {
        [steps addObject:@"radiant"];
    }
    if (pref == YLPPreferredSourceAuto || pref == YLPPreferredSourceLRCLIB) {
        [steps addObject:@"lrclib"];
    }
    // Fallback chain
    if (pref == YLPPreferredSourceKPoe) {
        [steps addObject:@"radiant"];
        [steps addObject:@"lrclib"];
    } else if (pref == YLPPreferredSourceLRCLIB) {
        [steps addObject:@"kpoe"];
        [steps addObject:@"radiant"];
    }
    // Last-resort catalog search
    if (pref != YLPPreferredSourceLRCLIB) {
        [steps addObject:@"catalog_search"];
    }
    
    [self executeCascade:steps songInfo:songInfo completion:completion];
}

- (void)executeCascade:(NSArray<NSString *> *)steps
              songInfo:(YLPSongInfo *)songInfo
            completion:(void(^)(YLPLyrics *, NSError *))completion {
    if (steps.count == 0) {
        completion(nil, nil);
        return;
    }
    
    NSUInteger gen = self.fetchGeneration;
    NSString *step = steps[0];
    NSArray *remaining = [steps subarrayWithRange:NSMakeRange(1, steps.count - 1)];
    
    void (^tryNext)(void) = ^{
        if (gen != self.fetchGeneration) return; // Stale request, abort
        [self executeCascade:remaining songInfo:songInfo completion:completion];
    };
    
    if ([step isEqualToString:@"kpoe"]) {
        [self fetchKPoe:songInfo completion:^(YLPLyrics *lyrics) {
            if (lyrics) {
                completion(lyrics, nil);
            } else {
                tryNext();
            }
        }];
    } else if ([step isEqualToString:@"radiant"]) {
        [self fetchRadiant:songInfo completion:^(YLPLyrics *lyrics) {
            if (lyrics) {
                completion(lyrics, nil);
            } else {
                tryNext();
            }
        }];
    } else if ([step isEqualToString:@"lrclib"]) {
        [self fetchLRCLIB:songInfo completion:^(YLPLyrics *lyrics) {
            if (lyrics) {
                completion(lyrics, nil);
            } else {
                tryNext();
            }
        }];
    } else if ([step isEqualToString:@"catalog_search"]) {
        [self catalogSearchAndRetry:songInfo completion:^(YLPLyrics *lyrics) {
            completion(lyrics, nil);
        }];
    } else {
        tryNext();
    }
}

// ============================================================================
#pragma mark - KPoe / LyricsPlus Mirrors
// ============================================================================

- (NSArray<NSString *> *)kpoeServers {
    return @[
        @"https://lyricsplus.binimum.org",
        @"https://lyricsplus-seven.vercel.app",
        @"https://lyricsplus.prjktla.workers.dev",
        @"https://lyrics-plus-backend.vercel.app"
    ];
}

- (NSString *)kpoeSourceOrder {
    return @"apple,lyricsplus,musixmatch,spotify,qq,deezer,musixmatch-word";
}

- (void)fetchKPoe:(YLPSongInfo *)songInfo
        completion:(void(^)(YLPLyrics * _Nullable))completion {
    [self fetchKPoe:songInfo stripped:NO completion:completion];
}

- (void)fetchKPoe:(YLPSongInfo *)songInfo
          stripped:(BOOL)alreadyStripped
        completion:(void(^)(YLPLyrics * _Nullable))completion {
    
    NSString *title = songInfo.title;
    NSString *artist = songInfo.artist;
    
    // Build attempts: exact first, then stripped title
    NSMutableArray<NSDictionary *> *attempts = [NSMutableArray array];
    [attempts addObject:@{
        @"title": title ?: @"",
        @"artist": artist ?: @"",
        @"album": songInfo.album ?: @"",
        @"duration": @(songInfo.duration),
        @"isrc": songInfo.isrc ?: @""
    }];
    
    NSString *strippedTitle = stripFeaturing(title);
    if (strippedTitle.length > 0 && ![strippedTitle isEqualToString:title] && !alreadyStripped) {
        [attempts addObject:@{
            @"title": strippedTitle,
            @"artist": artist ?: @"",
            @"album": songInfo.album ?: @"",
            @"duration": @(songInfo.duration),
            @"isrc": songInfo.isrc ?: @""
        }];
    }
    
    [self fetchKPOEWithAttempts:attempts attemptIndex:0 completion:completion];
}

- (void)fetchKPOEWithAttempts:(NSArray<NSDictionary *> *)attempts
                 attemptIndex:(NSUInteger)index
                    completion:(void(^)(YLPLyrics *))completion {
    if (index >= attempts.count) {
        completion(nil);
        return;
    }
    
    NSDictionary *attempt = attempts[index];
    [self fetchKPOEWithAttempt:attempt serverIndex:0 completion:^(YLPLyrics *lyrics) {
        if (lyrics) {
            completion(lyrics);
        } else {
            [self fetchKPOEWithAttempts:attempts attemptIndex:index + 1 completion:completion];
        }
    }];
}

- (void)fetchKPOEWithAttempt:(NSDictionary *)attempt
                   serverIndex:(NSUInteger)serverIdx
                    completion:(void(^)(YLPLyrics *))completion {
    NSArray *servers = [self kpoeServers];
    if (serverIdx >= servers.count) {
        completion(nil);
        return;
    }
    
    NSString *base = servers[serverIdx];
    NSString *normalizedBase = [base stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    
    NSMutableDictionary *params = [NSMutableDictionary dictionary];
    params[@"title"] = attempt[@"title"] ?: @"";
    params[@"artist"] = attempt[@"artist"] ?: @"";
    if ([attempt[@"duration"] doubleValue] > 0) {
        params[@"duration"] = [NSString stringWithFormat:@"%.0f", [attempt[@"duration"] doubleValue]];
    }
    if (attempt[@"album"] && [attempt[@"album"] length] > 0) {
        params[@"album"] = attempt[@"album"];
    }
    if (attempt[@"isrc"] && [attempt[@"isrc"] length] > 0) {
        params[@"isrc"] = attempt[@"isrc"];
    }
    params[@"source"] = [self kpoeSourceOrder];
    
    NSMutableArray *queryParts = [NSMutableArray array];
    [params enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *val, BOOL *stop) {
        [queryParts addObject:[NSString stringWithFormat:@"%@=%@",
            [key stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]],
            [val stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]]]];
    }];
    
    NSString *urlStr = [NSString stringWithFormat:@"%@/v2/lyrics/get?%@",
        normalizedBase, [queryParts componentsJoinedByString:@"&"]];
    
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        [self fetchKPOEWithAttempt:attempt serverIndex:serverIdx + 1 completion:completion];
        return;
    }
    
    NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:kFetchTimeout];
    
    _currentTask = [_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !data) {
            [self fetchKPOEWithAttempt:attempt serverIndex:serverIdx + 1 completion:completion];
            return;
        }
        
        NSHTTPURLResponse *httpResponse = (NSHTTPURLResponse *)response;
        if (httpResponse.statusCode < 200 || httpResponse.statusCode >= 300) {
            [self fetchKPOEWithAttempt:attempt serverIndex:serverIdx + 1 completion:completion];
            return;
        }
        
        NSDictionary *json = jsonFromData(data);
        NSArray *lyricsArray = json[@"lyrics"];
        if (!lyricsArray || ![lyricsArray isKindOfClass:[NSArray class]] || lyricsArray.count == 0) {
            [self fetchKPOEWithAttempt:attempt serverIndex:serverIdx + 1 completion:completion];
            return;
        }
        
        YLPLyrics *lyrics = [self parseKPoeResponse:json];
        completion(lyrics);
    }];
    [_currentTask resume];
}

- (YLPLyrics *)parseKPoeResponse:(NSDictionary *)d {
    NSArray *rawLines = d[@"lyrics"];
    if (!rawLines || ![rawLines isKindOfClass:[NSArray class]] || rawLines.count == 0) return nil;
    
    NSDictionary *meta = d[@"metadata"] ?: @{};
    
    NSMutableArray<YLPLyricsLine *> *lines = [NSMutableArray array];
    for (NSDictionary *item in rawLines) {
        YLPLyricsLine *line = [[YLPLyricsLine alloc] init];
        line.text = item[@"text"] ?: @"";
        
        NSTimeInterval timeMs = [item[@"time"] doubleValue];
        NSTimeInterval durMs = [item[@"duration"] doubleValue];
        line.startTime = timeMs / 1000.0;
        line.duration = durMs / 1000.0;
        line.endTime = line.startTime + line.duration;
        
        NSString *text = line.text;
        line.isGap = (text.length == 0 || [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].length == 0);
        
        // Translation - handle both string and nested dict formats
        id translation = item[@"translation"];
        if ([translation isKindOfClass:[NSString class]]) {
            line.translation = translation;
        } else if ([translation isKindOfClass:[NSDictionary class]]) {
            line.translation = translation[@"text"] ?: @"";
        } else {
            line.translation = @"";
        }
        
        // Romanization / transliteration
        id romanization = item[@"romanization"];
        id transliteration = item[@"transliteration"];
        if ([romanization isKindOfClass:[NSString class]]) {
            line.romanization = romanization;
        } else if ([romanization isKindOfClass:[NSDictionary class]]) {
            line.romanization = romanization[@"text"] ?: @"";
        } else if ([transliteration isKindOfClass:[NSString class]]) {
            line.romanization = transliteration;
        } else if ([transliteration isKindOfClass:[NSDictionary class]]) {
            line.romanization = transliteration[@"text"] ?: @"";
        } else {
            line.romanization = @"";
        }
        
        // Syllabus (word-by-word data)
        NSArray *rawSyllabus = item[@"syllabus"];
        if (rawSyllabus && [rawSyllabus isKindOfClass:[NSArray class]]) {
            NSMutableArray<YLPSyllable *> *syllabus = [NSMutableArray array];
            for (NSDictionary *syl in rawSyllabus) {
                YLPSyllable *s = [[YLPSyllable alloc] init];
                s.text = syl[@"text"] ?: @"";
                s.time = [syl[@"time"] doubleValue];
                s.duration = [syl[@"duration"] doubleValue];
                s.isBackground = [syl[@"isBackground"] boolValue];
                syllabus.addObject(s);
            }
            line.syllabus = syllabus;
        } else {
            line.syllabus = @[];
        }
        
        [lines addObject:line];
    }
    
    YLPLyrics *lyrics = [[YLPLyrics alloc] init];
    NSString *typeStr = d[@"type"] ?: @"Line";
    if ([typeStr isEqualToString:@"Word"]) {
        lyrics.syncType = YLPLyricsSyncTypeWord;
    } else if ([typeStr isEqualToString:@"Line"]) {
        lyrics.syncType = YLPLyricsSyncTypeLine;
    } else {
        lyrics.syncType = YLPLyricsSyncTypeNone;
    }
    lyrics.lines = lines;
    
    YLPLyricsMetadata *metadata = [[YLPLyricsMetadata alloc] init];
    
    // Writers - handle both array and string
    id writers = meta[@"songWriters"] ?: meta[@"writers"];
    if ([writers isKindOfClass:[NSArray class]]) {
        metadata.writers = [writers componentsJoinedByString:@", "];
    } else if ([writers isKindOfClass:[NSString class]]) {
        metadata.writers = writers;
    } else {
        metadata.writers = @"";
    }
    
    metadata.source = meta[@"source"] ?: meta[@"provider"] ?: @"LyricsPlus (KPoe)";
    metadata.cached = d[@"cached"] ?: meta[@"cached"] ?: @"";
    metadata.title = meta[@"title"];
    metadata.artist = meta[@"artist"];
    metadata.album = meta[@"album"];
    
    lyrics.metadata = metadata;
    return lyrics;
}

// ============================================================================
#pragma mark - Radiant Lyrics / Atomix API
// ============================================================================

- (NSArray<NSDictionary *> *)radiantEndpoints {
    return @[
        @{@"url": @"https://api.atomix.one/rl-api", @"auth": @YES},
        @{@"url": @"https://rl-api.kineticsand.net/lyrics", @"auth": @NO}
    ];
}

- (NSString *)publicIP {
    NSString *cached = self.ipCache[@"public_ip"];
    if (cached) return cached;
    return @"null";
}

- (void)fetchPublicIP:(void(^)(NSString *))completion {
    NSString *cached = self.ipCache[@"public_ip"];
    if (cached) {
        completion(cached);
        return;
    }
    
    NSURL *url = [NSURL URLWithString:@"https://api.ipify.org?format=text"];
    NSURLRequest *req = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:2.5];
    
    [[_session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *ip = @"null";
        if (data && !error) {
            NSString *str = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (str.length > 0) ip = str;
        }
        self.ipCache[@"public_ip"] = ip;
        completion(ip);
    }] resume];
}

- (void)fetchRadiant:(YLPSongInfo *)songInfo
           completion:(void(^)(YLPLyrics * _Nullable))completion {
    [self fetchRadiant:songInfo stripped:NO completion:completion];
}

- (void)fetchRadiant:(YLPSongInfo *)songInfo
             stripped:(BOOL)alreadyStripped
           completion:(void(^)(YLPLyrics * _Nullable))completion {
    
    NSString *title = songInfo.title;
    NSString *artist = songInfo.artist;
    if (!title.length || !artist.length) {
        completion(nil);
        return;
    }
    
    NSMutableArray<NSDictionary *> *attempts = [NSMutableArray array];
    [attempts addObject:@{@"title": title, @"artist": artist}];
    NSString *strippedTitle = stripFeaturing(title);
    if (strippedTitle.length > 0 && ![strippedTitle isEqualToString:title] && !alreadyStripped) {
        [attempts addObject:@{@"title": strippedTitle, @"artist": artist}];
    }
    
    [self fetchRadiantWithAttempts:attempts attemptIndex:0 songInfo:songInfo completion:completion];
}

- (void)fetchRadiantWithAttempts:(NSArray<NSDictionary *> *)attempts
                    attemptIndex:(NSUInteger)index
                        songInfo:(YLPSongInfo *)songInfo
                      completion:(void(^)(YLPLyrics *))completion {
    if (index >= attempts.count) {
        completion(nil);
        return;
    }
    
    NSDictionary *attempt = attempts[index];
    [self fetchRadiantWithAttempt:attempt endpointIndex:0 songInfo:songInfo completion:^(YLPLyrics *lyrics) {
        if (lyrics) {
            completion(lyrics);
        } else {
            [self fetchRadiantWithAttempts:attempts attemptIndex:index + 1 songInfo:songInfo completion:completion];
        }
    }];
}

- (void)fetchRadiantWithAttempt:(NSDictionary *)attempt
                   endpointIndex:(NSUInteger)epIdx
                       songInfo:(YLPSongInfo *)songInfo
                     completion:(void(^)(YLPLyrics *))completion {
    NSArray *endpoints = [self radiantEndpoints];
    if (epIdx >= endpoints.count) {
        completion(nil);
        return;
    }
    
    NSDictionary *endpoint = endpoints[epIdx];
    NSString *baseURL = endpoint[@"url"];
    BOOL needsAuth = [endpoint[@"auth"] boolValue];
    
    NSMutableDictionary *params = [NSMutableDictionary dictionary];
    params[@"title"] = attempt[@"title"] ?: @"";
    params[@"artist"] = attempt[@"artist"] ?: @"";
    params[@"platform"] = @"YouLy+ TIDAL iOS";
    if (songInfo.isrc.length > 0) params[@"isrc"] = songInfo.isrc;
    
    NSMutableArray *queryParts = [NSMutableArray array];
    [params enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *val, BOOL *stop) {
        [queryParts addObject:[NSString stringWithFormat:@"%@=%@",
            [key stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]],
            [val stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]]]];
    }];
    
    NSString *urlStr = [NSString stringWithFormat:@"%@?%@", baseURL, [queryParts componentsJoinedByString:@"&"]];
    
    void (^doFetch)(void) = ^{
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]
                                                               cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                           timeoutInterval:kFetchTimeout];
        [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [request setValue:@"YouLyPlus-TIDAL-iOS/1.0" forHTTPHeaderField:@"User-Agent"];
        
        if (needsAuth) {
            [request setValue:@"58hy4s86" forHTTPHeaderField:@"P-Access-Token-Id"];
            [request setValue:@"xjehy2lfg5h5mjwotoxrcqugam" forHTTPHeaderField:@"P-Access-Token"];
            [request setValue:[self publicIP] forHTTPHeaderField:@"x-client-ip"];
        }
        
        self.currentTask = [self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error || !data) {
                [self fetchRadiantWithAttempt:attempt endpointIndex:epIdx + 1 songInfo:songInfo completion:completion];
                return;
            }
            
            NSHTTPURLResponse *httpResponse = (NSHTTPURLResponse *)response;
            if (httpResponse.statusCode == 404) {
                completion(nil);
                return;
            }
            if (httpResponse.statusCode < 200 || httpResponse.statusCode >= 300) {
                [self fetchRadiantWithAttempt:attempt endpointIndex:epIdx + 1 songInfo:songInfo completion:completion];
                return;
            }
            
            NSDictionary *json = jsonFromData(data);
            NSArray *dataArray = json[@"data"];
            NSString *typeStr = json[@"type"] ?: @"";
            if (!dataArray || ![dataArray isKindOfClass:[NSArray class]] || dataArray.count == 0 ||
                (![typeStr isEqualToString:@"Word"] && ![typeStr isEqualToString:@"Line"])) {
                [self fetchRadiantWithAttempt:attempt endpointIndex:epIdx + 1 songInfo:songInfo completion:completion];
                return;
            }
            
            YLPLyrics *lyrics = [self parseRadiantResponse:json];
            completion(lyrics);
        }];
        [self.currentTask resume];
    };
    
    if (needsAuth) {
        [self fetchPublicIP:^(NSString *ip) {
            doFetch();
        }];
    } else {
        doFetch();
    }
}

- (YLPLyrics *)parseRadiantResponse:(NSDictionary *)d {
    NSArray *dataArray = d[@"data"];
    if (!dataArray || ![dataArray isKindOfClass:[NSArray class]]) return nil;
    
    NSDictionary *meta = d[@"metadata"] ?: @{};
    
    NSMutableArray<YLPLyricsLine *> *lines = [NSMutableArray array];
    for (NSDictionary *item in dataArray) {
        YLPLyricsLine *line = [[YLPLyricsLine alloc] init];
        
        id stVal = item[@"startTime"] ?: item[@"time"];
        NSTimeInterval stMs = stVal ? [stVal doubleValue] : 0;
        NSTimeInterval durMs = item[@"duration"] ? [item[@"duration"] doubleValue] : 0;
        id endVal = item[@"endTime"];
        NSTimeInterval endMs = endVal ? [endVal doubleValue] : (stMs + durMs);
        
        line.text = item[@"text"] ?: @"";
        line.startTime = stMs / 1000.0;
        line.duration = durMs / 1000.0;
        line.endTime = endMs / 1000.0;
        line.isGap = ([line.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].length == 0);
        
        line.translation = item[@"translation"] ?: @"";
        
        id romanization = item[@"romanized"] ?: item[@"romanization"];
        if ([romanization isKindOfClass:[NSString class]]) {
            line.romanization = romanization;
        } else {
            line.romanization = @"";
        }
        
        // Syllabus
        NSArray *rawSyllabus = item[@"syllabus"];
        if (rawSyllabus && [rawSyllabus isKindOfClass:[NSArray class]]) {
            NSMutableArray<YLPSyllable *> *syllabus = [NSMutableArray array];
            for (NSDictionary *syl in rawSyllabus) {
                YLPSyllable *s = [[YLPSyllable alloc] init];
                s.text = syl[@"text"] ?: @"";
                s.time = [syl[@"time"] doubleValue];
                s.duration = [syl[@"duration"] doubleValue];
                s.isBackground = [syl[@"isBackground"] boolValue];
                id sylRoman = syl[@"romanized"] ?: syl[@"romanization"];
                s.romanization = [sylRoman isKindOfClass:[NSString class]] ? sylRoman : @"";
                syllabus.addObject(s);
            }
            line.syllabus = syllabus;
        } else {
            line.syllabus = @[];
        }
        
        [lines addObject:line];
    }
    
    YLPLyrics *lyrics = [[YLPLyrics alloc] init];
    NSString *typeStr = d[@"type"] ?: @"Line";
    if ([typeStr isEqualToString:@"Word"]) {
        lyrics.syncType = YLPLyricsSyncTypeWord;
    } else if ([typeStr isEqualToString:@"Line"]) {
        lyrics.syncType = YLPLyricsSyncTypeLine;
    } else {
        lyrics.syncType = YLPLyricsSyncTypeNone;
    }
    lyrics.lines = lines;
    
    YLPLyricsMetadata *metadata = [[YLPLyricsMetadata alloc] init];
    metadata.source = meta[@"source"] ? [NSString stringWithFormat:@"Radiant Lyrics / %@", meta[@"source"]] : @"Radiant Lyrics";
    metadata.cached = d[@"_cached"] ? @"Radiant" : @"";
    metadata.title = meta[@"title"];
    metadata.artist = meta[@"artist"];
    metadata.album = meta[@"album"];
    lyrics.metadata = metadata;
    
    return lyrics;
}

// ============================================================================
#pragma mark - LRCLIB API
// ============================================================================

- (void)fetchLRCLIB:(YLPSongInfo *)songInfo
          completion:(void(^)(YLPLyrics * _Nullable))completion {
    // First try exact match, then search fallback (mirrors userscript logic)
    [self fetchLRCLIBExact:songInfo completion:^(YLPLyrics *lyrics) {
        if (lyrics) {
            completion(lyrics);
        } else {
            [self fetchLRCLIBSearch:songInfo completion:completion];
        }
    }];
}

- (void)fetchLRCLIBExact:(YLPSongInfo *)songInfo
              completion:(void(^)(YLPLyrics * _Nullable))completion {
    NSMutableDictionary *params = [NSMutableDictionary dictionary];
    params[@"artist_name"] = songInfo.artist ?: @"";
    params[@"track_name"] = songInfo.title ?: @"";
    if (songInfo.album.length > 0) params[@"album_name"] = songInfo.album;
    if (songInfo.duration > 0) params[@"duration"] = [NSString stringWithFormat:@"%.0f", songInfo.duration];
    
    NSMutableArray *queryParts = [NSMutableArray array];
    [params enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *val, BOOL *stop) {
        [queryParts addObject:[NSString stringWithFormat:@"%@=%@",
            [key stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]],
            [val stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]]]];
    }];
    
    NSString *urlStr = [NSString stringWithFormat:@"https://lrclib.net/api/get?%@", [queryParts componentsJoinedByString:@"&"]];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) { completion(nil); return; }
    
    NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:kFetchTimeout];
    
    _currentTask = [_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !data) { completion(nil); return; }
        NSHTTPURLResponse *httpResponse = (NSHTTPURLResponse *)response;
        if (httpResponse.statusCode < 200 || httpResponse.statusCode >= 300) { completion(nil); return; }
        
        NSDictionary *json = jsonFromData(data);
        YLPLyrics *lyrics = [self parseLRCLIBResponse:json];
        completion(lyrics);
    }];
    [_currentTask resume];
}

- (void)fetchLRCLIBSearch:(YLPSongInfo *)songInfo
               completion:(void(^)(YLPLyrics * _Nullable))completion {
    NSString *q = [NSString stringWithFormat:@"%@ %@", songInfo.artist ?: @"", songInfo.title ?: @""];
    q = [q stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (q.length == 0) { completion(nil); return; }
    
    NSString *urlStr = [NSString stringWithFormat:@"https://lrclib.net/api/search?q=%@",
        [q stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]]];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) { completion(nil); return; }
    
    NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:kFetchTimeout];
    
    _currentTask = [_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !data) { completion(nil); return; }
        NSHTTPURLResponse *httpResponse = (NSHTTPURLResponse *)response;
        if (httpResponse.statusCode < 200 || httpResponse.statusCode >= 300) { completion(nil); return; }
        
        NSDictionary *json = jsonFromData(data);
        if (![json isKindOfClass:[NSArray class]]) { completion(nil); return; }
        NSArray *results = (NSArray *)json;
        if (results.count == 0) { completion(nil); return; }
        
        // Score and rank results (same algorithm as userscript)
        NSString *normTitle = normalizeText(songInfo.title);
        NSString *normArtist = normalizeText(songInfo.artist);
        
        NSDictionary *best = nil;
        NSInteger bestScore = -1;
        
        for (NSDictionary *item in results) {
            NSInteger score = 0;
            NSString *itemTitle = normalizeText(item[@"trackName"]);
            NSString *itemArtist = normalizeText(item[@"artistName"]);
            
            if (item[@"syncedLyrics"] && [item[@"syncedLyrics"] length] > 0) score += 100;
            if ([itemTitle isEqualToString:normTitle]) score += 35;
            else if ([itemTitle containsString:normTitle] || [normTitle containsString:itemTitle]) score += 15;
            if ([itemArtist isEqualToString:normArtist]) score += 30;
            else if ([itemArtist containsString:normArtist] || [normArtist containsString:itemArtist]) score += 15;
            
            if (songInfo.duration > 0 && item[@"duration"]) {
                double diff = fabs([item[@"duration"] doubleValue] - songInfo.duration);
                if (diff <= 2) score += 25;
                else if (diff <= 5) score += 12;
            }
            
            if (score > bestScore) {
                bestScore = score;
                best = item;
            }
        }
        
        YLPLyrics *lyrics = [self parseLRCLIBResponse:best];
        completion(lyrics);
    }];
    [_currentTask resume];
}

- (YLPLyrics *)parseLRCLIBResponse:(NSDictionary *)d {
    if (!d) return nil;
    
    // Try synced lyrics first (LRC format)
    NSString *syncedLyrics = d[@"syncedLyrics"];
    if (syncedLyrics.length > 0) {
        NSMutableArray<YLPLyricsLine *> *lines = [NSMutableArray array];
        
        // Parse LRC format: [mm:ss.xx]text
        NSRegularExpression *lrcRegex = [NSRegularExpression
            regularExpressionWithPattern:@"^\\[(\\d{1,3}):(\\d{2})\\.(\\d{2,3})\\](.*)$"
            options:NSRegularExpressionAnchorsMatchLines error:nil];
        
        NSArray *rawLines = [syncedLyrics componentsSeparatedByString:@"\n"];
        NSMutableArray *parsed = [NSMutableArray array];
        
        for (NSString *rawLine in rawLines) {
            NSTextCheckingResult *match = [lrcRegex firstMatchInString:rawLine options:0 range:NSMakeRange(0, rawLine.length)];
            if (match) {
                NSString *minStr = [rawLine substringWithRange:[match rangeAtIndex:1]];
                NSString *secStr = [rawLine substringWithRange:[match rangeAtIndex:2]];
                NSString *msStr = [rawLine substringWithRange:[match rangeAtIndex:3]];
                NSString *text = [rawLine substringWithRange:[match rangeAtIndex:4]];
                
                NSTimeInterval startTime = [minStr integerValue] * 60 + [secStr integerValue] +
                    [msStr integerValue] / ([msStr length] == 2 ? 100.0 : 1000.0);
                text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                
                [parsed addObject:@{@"startTime": @(startTime), @"text": text}];
            }
        }
        
        if (parsed.count > 0) {
            for (NSUInteger i = 0; i < parsed.count; i++) {
                NSDictionary *curr = parsed[i];
                NSTimeInterval startTime = [curr[@"startTime"] doubleValue];
                NSString *text = curr[@"text"] ?: @"";
                
                NSTimeInterval endTime;
                if (i < parsed.count - 1) {
                    endTime = [parsed[i + 1][@"startTime"] doubleValue];
                } else {
                    endTime = startTime + 5.0;
                }
                
                BOOL isGap = (text.length == 0 || [text isEqualToString:@"♪"] || [text isEqualToString:@"..."] || [text isEqualToString:@"…"]);
                
                YLPLyricsLine *line = [[YLPLyricsLine alloc] init];
                line.text = isGap ? @"" : text;
                line.startTime = startTime;
                line.endTime = endTime;
                line.duration = endTime - startTime;
                line.isGap = isGap;
                line.syllabus = @[];
                [lines addObject:line];
            }
            
            YLPLyrics *lyrics = [[YLPLyrics alloc] init];
            lyrics.syncType = YLPLyricsSyncTypeLine;
            lyrics.lines = lines;
            
            YLPLyricsMetadata *metadata = [[YLPLyricsMetadata alloc] init];
            metadata.source = @"LRCLIB";
            metadata.title = d[@"trackName"];
            metadata.artist = d[@"artistName"];
            metadata.album = d[@"albumName"];
            metadata.duration = [d[@"duration"] doubleValue];
            lyrics.metadata = metadata;
            
            return lyrics;
        }
    }
    
    // Fallback: plain lyrics
    NSString *plainLyrics = d[@"plainLyrics"];
    if (plainLyrics.length > 0) {
        NSMutableArray<YLPLyricsLine *> *lines = [NSMutableArray array];
        NSArray *rawLines = [plainLyrics componentsSeparatedByString:@"\n"];
        
        for (NSString *rawLine in rawLines) {
            YLPLyricsLine *line = [[YLPLyricsLine alloc] init];
            line.text = rawLine;
            line.startTime = 0;
            line.endTime = 0;
            line.duration = 0;
            line.isGap = ([rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].length == 0);
            line.syllabus = @[];
            [lines addObject:line];
        }
        
        YLPLyrics *lyrics = [[YLPLyrics alloc] init];
        lyrics.syncType = YLPLyricsSyncTypeNone;
        lyrics.lines = lines;
        
        YLPLyricsMetadata *metadata = [[YLPLyricsMetadata alloc] init];
        metadata.source = @"LRCLIB (Plain)";
        metadata.title = d[@"trackName"];
        metadata.artist = d[@"artistName"];
        metadata.album = d[@"albumName"];
        metadata.duration = [d[@"duration"] doubleValue];
        lyrics.metadata = metadata;
        
        return lyrics;
    }
    
    return nil;
}

// ============================================================================
#pragma mark - KPoe Catalog Search (Last-Resort)
// ============================================================================

- (void)searchKPoeCatalog:(NSString *)query
                completion:(void(^)(NSDictionary * _Nullable))completion {
    NSArray *servers = [self kpoeServers];
    [self searchKPoeCatalogWithServers:servers serverIndex:0 query:query completion:completion];
}

- (void)searchKPoeCatalogWithServers:(NSArray<NSString *> *)servers
                          serverIndex:(NSUInteger)idx
                               query:(NSString *)query
                          completion:(void(^)(NSDictionary *))completion {
    if (idx >= servers.count) {
        completion(nil);
        return;
    }
    
    NSString *base = [servers[idx] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    NSString *urlStr = [NSString stringWithFormat:@"%@/v1/songlist/search?q=%@",
        base, [query stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]]];
    
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        [self searchKPoeCatalogWithServers:servers serverIndex:idx + 1 query:query completion:completion];
        return;
    }
    
    NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:kFetchTimeout];
    
    [[_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || !data) {
            [self searchKPoeCatalogWithServers:servers serverIndex:idx + 1 query:query completion:completion];
            return;
        }
        
        NSHTTPURLResponse *httpResponse = (NSHTTPURLResponse *)response;
        if (httpResponse.statusCode < 200 || httpResponse.statusCode >= 300) {
            [self searchKPoeCatalogWithServers:servers serverIndex:idx + 1 query:query completion:completion];
            return;
        }
        
        NSDictionary *json = jsonFromData(data);
        NSArray *results = nil;
        
        if ([json[@"results"] isKindOfClass:[NSArray class]]) {
            results = json[@"results"];
        } else if ([json isKindOfClass:[NSArray class]]) {
            results = (NSArray *)json;
        }
        
        if (!results || results.count == 0) {
            [self searchKPoeCatalogWithServers:servers serverIndex:idx + 1 query:query completion:completion];
            return;
        }
        
        // Prefer result with Apple Music ID
        NSDictionary *withApple = nil;
        for (NSDictionary *item in results) {
            NSDictionary *ids = item[@"id"];
            if ([ids isKindOfClass:[NSDictionary class]] && ids[@"appleMusic"]) {
                withApple = item;
                break;
            }
        }
        completion(withApple ?: results[0]);
    }] resume];
}

- (void)catalogSearchAndRetry:(YLPSongInfo *)songInfo
                   completion:(void(^)(YLPLyrics * _Nullable))completion {
    NSString *query = [NSString stringWithFormat:@"%@ %@", songInfo.title ?: @"", songInfo.artist ?: @""];
    query = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (query.length == 0) { completion(nil); return; }
    
    [self searchKPoeCatalog:query completion:^(NSDictionary *catalog) {
        if (!catalog) {
            completion(nil);
            return;
        }
        
        // Enrich song info with catalog data and retry KPoe fetch
        NSString *catalogTitle = catalog[@"title"];
        NSString *catalogArtist = catalog[@"artist"];
        if (!catalogTitle.length || !catalogArtist.length) {
            completion(nil);
            return;
        }
        
        YLPSongInfo *enriched = [[YLPSongInfo alloc] init];
        enriched.title = catalogTitle;
        enriched.artist = catalogArtist;
        enriched.album = catalog[@"album"] ?: songInfo.album;
        enriched.duration = catalog[@"durationMs"] ? [catalog[@"durationMs"] doubleValue] / 1000.0 : songInfo.duration;
        enriched.isrc = catalog[@"isrc"] ?: songInfo.isrc;
        
        [self fetchKPoe:enriched stripped:YES completion:^(YLPLyrics *lyrics) {
            completion(lyrics);
        }];
    }];
}

@end
