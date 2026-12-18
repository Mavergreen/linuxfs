/* Included by source.c after its little-endian accessors.
 * Both inputs are complete 16 KiB leaves. mappings() has already checked
 * the chunk keys, item bounds and nonoverlapping physical ranges. */
static int device_extents(const unsigned char *chunks, const unsigned char *device)
{
    enum { HEADER=101, KEY=25, STATS=40, RECORD=48 };
    static const unsigned char zero[STATS];
    uint32_t count=le32(device+96), end=NODE-HEADER;
    if (device[100] || count<2 || count>(NODE-HEADER)/KEY ||
        !memcmp(chunks+64,zero,16) || memcmp(chunks+64,device+64,16)) return 0;
    uint32_t needed=1;
    for (uint32_t i=1; i<le32(chunks+96); ++i)
        needed+=(le32(chunks+HEADER+KEY*i+21)-48)/32;
    if (count!=needed) return 0;

    uint64_t previous=0;
    for (uint32_t i=0; i<count; ++i) {
        const unsigned char *key=device+HEADER+KEY*i;
        uint32_t pos=le32(key+17), size=le32(key+21);
        if (pos<count*KEY || pos>=end || size!=end-pos) return 0;
        end=pos;
        const unsigned char *record=device+HEADER+pos;
        if (!i) {
            if (le64(key) || key[8]!=249 || le64(key+9)!=1 ||
                size!=STATS || memcmp(record,zero,STATS)) return 0;
            continue;
        }
        uint64_t physical=le64(key+9);
        if (le64(key)!=1 || key[8]!=204 || physical<=previous ||
            size!=RECORD || le64(record)!=3 || le64(record+8)!=256 ||
            memcmp(record+32,chunks+64,16)) return 0;
        previous=physical;

        /* Equal counts and strictly increasing physical keys mean a
         * matching record for every key covers every stripe exactly once. */
        int found=0;
        for (uint32_t j=1; j<le32(chunks+96); ++j) {
            const unsigned char *mapping=chunks+HEADER+KEY*j;
            if (le64(mapping+9)!=le64(record+16)) continue;
            const unsigned char *chunk=chunks+HEADER+le32(mapping+17);
            if (le64(chunk)!=le64(record+24)) return 0;
            unsigned copies=(le32(mapping+21)-48)/32;
            for (unsigned k=0; k<copies; ++k)
                if (le64(chunk+56+k*32)==physical) ++found;
        }
        if (found!=1) return 0;
    }
    return 1;
}
