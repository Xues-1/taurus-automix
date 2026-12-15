#import "SGSpotifyMetadata.h"

static const uint64_t SGSpotifyTrackV4 = 10;

static inline NSArray<SGPBField *> *SGTrackFields(NSArray<SGPBField *> *fields, uint32_t number, uint8_t wire) {
    NSMutableArray *found = [NSMutableArray array];
    for (SGPBField *field in fields) {
        if (field.number == number && field.wire == wire) [found addObject:field];
    }
    return found;
}

static inline NSArray<SGPBField *> *SGTrackMessage(NSArray<SGPBField *> *fields, uint32_t number) {
    SGPBField *field = SGTrackFields(fields, number, 2).firstObject;
    return field ? SGPBParse(field.payload) : nil;
}

static inline NSArray<SGPBField *> *SGSpotifyTrackInReply(NSData *reply, NSString *trackURI) {
    enum { kReplyArrays = 2, kArrayHeader = 1, kArrayKind = 2, kArrayData = 3, kArrayStatus = 1 };
    enum { kDataHeader = 1, kDataURI = 2, kDataAny = 3, kDataStatus = 1, kAnyType = 1, kAnyValue = 2 };
    for (SGPBField *arrayField in SGTrackFields(SGPBParse(reply), kReplyArrays, 2)) {
        NSArray<SGPBField *> *array = SGPBParse(arrayField.payload);
        SGPBField *status = SGTrackFields(SGTrackMessage(array, kArrayHeader), kArrayStatus, 0).firstObject;
        if (status && status.varint != 200) continue;
        SGPBField *kind = SGTrackFields(array, kArrayKind, 0).firstObject;
        if (kind && kind.varint != SGSpotifyTrackV4) continue;
        for (SGPBField *dataField in SGTrackFields(array, kArrayData, 2)) {
            NSArray<SGPBField *> *data = SGPBParse(dataField.payload);
            if (![SGPBText(SGTrackFields(data, kDataURI, 2).firstObject) isEqualToString:trackURI]) continue;
            if (SGTrackFields(SGTrackMessage(data, kDataHeader), kDataStatus, 0).firstObject.varint != 200) continue;
            NSArray<SGPBField *> *any = SGTrackMessage(data, kDataAny);
            if (![SGPBText(SGTrackFields(any, kAnyType, 2).firstObject) isEqualToString:@"type.googleapis.com/spotify.metadata.Track"]) continue;
            NSArray *track = SGTrackMessage(any, kAnyValue);
            if (track) return track;
        }
    }
    return nil;
}
