#include "CZlib.h"

#include <limits.h>
#include <string.h>
#include <zlib.h>

static int ck_inflate(const unsigned char *src, size_t srcLen,
                      unsigned char *dst, size_t dstLen, size_t *outLen,
                      int windowBits) {
    if (src == NULL || dst == NULL || outLen == NULL) return 0;
    if (srcLen == 0 || srcLen > (size_t)UINT_MAX) return 0;
    if (dstLen > (size_t)UINT_MAX) return 0;
    *outLen = 0;

    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    strm.next_in = (Bytef *)src;
    strm.avail_in = (uInt)srcLen;
    strm.next_out = dst;
    strm.avail_out = (uInt)dstLen;

    if (inflateInit2(&strm, windowBits) != Z_OK) return 0;
    int ret = inflate(&strm, Z_FINISH);
    *outLen = (size_t)strm.total_out;
    inflateEnd(&strm);
    /* Success only if the stream ended cleanly inside the buffer. */
    return ret == Z_STREAM_END;
}

int ck_inflate_raw(const unsigned char *src, size_t srcLen,
                   unsigned char *dst, size_t dstLen, size_t *outLen) {
    /* windowBits -15 = raw deflate, no zlib header (ZIP method 8). */
    return ck_inflate(src, srcLen, dst, dstLen, outLen, -15);
}

int ck_inflate_zlib(const unsigned char *src, size_t srcLen,
                    unsigned char *dst, size_t dstLen, size_t *outLen) {
    /* windowBits 15 = zlib-wrapped deflate (RFC 1950). */
    return ck_inflate(src, srcLen, dst, dstLen, outLen, 15);
}
