#import <Foundation/Foundation.h>

static inline NSString *SGSongMenuCanonicalURI(NSString *uri) {
    if (![uri isKindOfClass:NSString.class]) return nil;
    NSRange suffix = [uri rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    if (suffix.location == NSNotFound) return uri;
    if ([uri hasPrefix:@"spotify:local:"]) {
        // Only a suffix after the seconds is context; punctuation in the three tags is data.
        NSRange local = [uri rangeOfString:@"^spotify:local:[^:]*:[^:]*:[^:]*:[0-9]+(?=[?#])"
                                   options:NSRegularExpressionSearch];
        return local.location == NSNotFound ? uri : [uri substringWithRange:local];
    }
    return [uri substringToIndex:suffix.location];
}
