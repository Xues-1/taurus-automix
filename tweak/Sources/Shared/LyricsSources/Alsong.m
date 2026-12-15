// ALSong lyrics provider (SOAP over HTTP) + manual search support.
// Stacks original, pronunciation, and translation on shared LRC timestamps.
#import "Core/SGCore.h"
#import "LyricsSources.h"
#import "SGBoundedRequest.h"

static NSString *const kAlsongEndpoint = @"http://lyrics.alsong.co.kr/alsongwebservice/service1.asmx";
static NSString *const kAlsongEncData =
    @"7c2d15b8f51ac2f3b2a37d7a445c3158455defb8a58d621eb77a3ff8ae4921318e49cefe24e515f79892a4c29c9a3e20"
    @"4358698c1cfe79c151c04f9561e945096ccd1d1c0a8d8f265a2f3fa7995939b21d8f663b246bbc433c7589da7e680475"
    @"24b80e16f9671b6ea0faaf9d6cde1b7dbcf1b89aa8a1d67a8bbc566664342e12";

@interface SGAlsongXMLParser : NSObject <NSXMLParserDelegate>
@property (nonatomic) BOOL isSearch;
@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *items;
@property (nonatomic, strong) NSMutableDictionary *currentItem;
@property (nonatomic, copy) NSString *currentTag;
@property (nonatomic, strong) NSMutableString *buffer;
@property (nonatomic, copy) NSString *lyricText;
@end

@implementation SGAlsongXMLParser
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)elementName namespaceURI:(NSString *)namespaceURI qualifiedName:(NSString *)qName attributes:(NSDictionary<NSString *, NSString *> *)attributeDict {
    NSRange colon = [elementName rangeOfString:@":"];
    NSString *local = colon.location == NSNotFound ? elementName : [elementName substringFromIndex:NSMaxRange(colon)];
    self.currentTag = local;
    if (self.isSearch && [local isEqualToString:@"ST_SEARCHLYRIC_LIST"]) {
        self.currentItem = [NSMutableDictionary dictionary];
    } else if (self.isSearch && self.currentItem) {
        self.buffer = [NSMutableString string];
    } else if (!self.isSearch && ([local isEqualToString:@"strLyric"] || [local isEqualToString:@"lyric"])) {
        self.buffer = [NSMutableString string];
    } else {
        self.buffer = nil;
    }
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)string {
    [self.buffer appendString:string];
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)elementName namespaceURI:(NSString *)namespaceURI qualifiedName:(NSString *)qName {
    NSRange colon = [elementName rangeOfString:@":"];
    NSString *local = colon.location == NSNotFound ? elementName : [elementName substringFromIndex:NSMaxRange(colon)];
    if (self.isSearch && [local isEqualToString:@"ST_SEARCHLYRIC_LIST"]) {
        if (self.currentItem.count) [self.items addObject:self.currentItem];
        self.currentItem = nil;
    } else if (self.isSearch && self.currentItem && self.buffer) {
        self.currentItem[local] = [self.buffer copy];
    } else if (!self.isSearch && ([local isEqualToString:@"strLyric"] || [local isEqualToString:@"lyric"]) && self.buffer.length) {
        self.lyricText = [self.buffer copy];
    }
    self.buffer = nil;
}
@end

static NSString *xmlEscape(NSString *s) {
    if (!s.length) return @"";
    NSMutableString *m = [s mutableCopy];
    [m replaceOccurrencesOfString:@"&" withString:@"&amp;" options:0 range:NSMakeRange(0, m.length)];
    [m replaceOccurrencesOfString:@"<" withString:@"&lt;" options:0 range:NSMakeRange(0, m.length)];
    [m replaceOccurrencesOfString:@">" withString:@"&gt;" options:0 range:NSMakeRange(0, m.length)];
    [m replaceOccurrencesOfString:@"\"" withString:@"&quot;" options:0 range:NSMakeRange(0, m.length)];
    return m;
}

static void postSOAP(NSString *action, NSString *bodyXML, void (^done)(NSData *data)) {
    NSURL *url = [NSURL URLWithString:kAlsongEndpoint];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 12;
    [req setValue:@"application/soap+xml; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    [req setValue:[NSString stringWithFormat:@"\"ALSongWebServer/%@\"", action] forHTTPHeaderField:@"SOAPAction"];
    [req setValue:@"gSOAP/2.7" forHTTPHeaderField:@"User-Agent"];
    NSString *env = [NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        @"<SOAP-ENV:Envelope xmlns:SOAP-ENV=\"http://www.w3.org/2003/05/soap-envelope\" xmlns:ns1=\"ALSongWebServer\">"
        @"<SOAP-ENV:Body>%@</SOAP-ENV:Body></SOAP-ENV:Envelope>", bodyXML];
    req.HTTPBody = [env dataUsingEncoding:NSUTF8StringEncoding];
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        NSData *ok = (!err && code >= 200 && code < 300 && data.length > 0 && data.length < 512 * 1024) ? data : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ done(ok); });
    }] resume];
}

static SGLyricsResult *parseAlsongLRC(NSString *raw) {
    if (!raw.length) return nil;
    NSString *normalized = [raw stringByReplacingOccurrencesOfString:@"<br>" withString:@"\n" options:NSCaseInsensitiveSearch range:NSMakeRange(0, raw.length)];
    normalized = [normalized stringByReplacingOccurrencesOfString:@"<br/>" withString:@"\n" options:NSCaseInsensitiveSearch range:NSMakeRange(0, normalized.length)];
    normalized = [normalized stringByReplacingOccurrencesOfString:@"<br />" withString:@"\n" options:NSCaseInsensitiveSearch range:NSMakeRange(0, normalized.length)];
    SGLyricsResult *res = SGLyricsLRCResult(normalized);
    if (!res) return nil;
    res.provider = @"ALSong";
    return res;
}

void SGAlsongSearch(NSString *title, NSString *artist, void (^done)(NSArray<NSDictionary *> *records)) {
    NSString *t = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    NSString *a = [artist stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if (!t.length) { done(@[]); return; }
    NSString *body = [NSString stringWithFormat:
        @"<ns1:GetResembleLyric2><ns1:stQuery>"
        @"<ns1:strTitle>%@</ns1:strTitle>"
        @"<ns1:strArtistName>%@</ns1:strArtistName>"
        @"<ns1:nCurPage>0</ns1:nCurPage>"
        @"<ns1:strEncData>%@</ns1:strEncData>"
        @"</ns1:stQuery></ns1:GetResembleLyric2>",
        xmlEscape(t), xmlEscape(a), kAlsongEncData];
    postSOAP(@"GetResembleLyric2", body, ^(NSData *data) {
        if (!data) { done(@[]); return; }
        SGAlsongXMLParser *p = [SGAlsongXMLParser new];
        p.isSearch = YES;
        p.items = [NSMutableArray array];
        NSXMLParser *xml = [[NSXMLParser alloc] initWithData:data];
        xml.delegate = p;
        [xml parse];
        NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
        for (NSDictionary *item in p.items) {
            NSString *lid = item[@"strInfoID"] ?: item[@"nInfoID"];
            NSString *itTitle = item[@"strTitle"] ?: @"";
            NSString *itArtist = item[@"strArtistName"] ?: @"";
            if (!lid.length || !itTitle.length) continue;
            [out addObject:@{
                @"id": lid,
                @"trackName": itTitle,
                @"artistName": itArtist,
                @"albumName": item[@"strAlbumName"] ?: @"",
                @"source": @"alsong",
            }];
            if (out.count >= 25) break;
        }
        done(out);
    });
}

void SGAlsongFetchByID(NSString *lyricID, void (^done)(SGLyricsResult *result)) {
    if (!lyricID.length) { done(nil); return; }
    NSString *body = [NSString stringWithFormat:
        @"<ns1:GetLyricByID2><ns1:stQuery>"
        @"<ns1:strInfoID>%@</ns1:strInfoID>"
        @"<ns1:strEncData>%@</ns1:strEncData>"
        @"</ns1:stQuery></ns1:GetLyricByID2>",
        xmlEscape(lyricID), kAlsongEncData];
    postSOAP(@"GetLyricByID2", body, ^(NSData *data) {
        if (!data) { done(nil); return; }
        SGAlsongXMLParser *p = [SGAlsongXMLParser new];
        p.isSearch = NO;
        NSXMLParser *xml = [[NSXMLParser alloc] initWithData:data];
        xml.delegate = p;
        [xml parse];
        done(parseAlsongLRC(p.lyricText));
    });
}

SGLyricsAsk SGAlsongAsk = ^(SGLyricsQuery *query, void (^done)(SGLyricsResult *result)) {
    NSString *title = SGLyricsSimplifiedTitle(query.title);
    if (!title.length) { done(nil); return; }
    SGAlsongSearch(title, query.artist ?: @"", ^(NSArray<NSDictionary *> *records) {
        if (!records.count) { done(nil); return; }
        NSString *leadArtist = SGLyricsLeadArtist(query.artist ?: @"");
        NSDictionary *best = records.firstObject;
        for (NSDictionary *rec in records) {
            if (leadArtist.length && SGLyricsSameArtist(rec[@"artistName"], leadArtist)) {
                best = rec;
                break;
            }
        }
        SGAlsongFetchByID(best[@"id"], done);
    });
};
