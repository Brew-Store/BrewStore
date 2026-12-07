#ifndef CZLIB_H
#define CZLIB_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Inflate one raw-deflate stream (ZIP method 8, RFC 1951) into dst.
   Returns 1 on success (stream ended exactly, *outLen bytes produced),
   0 on any failure. dst must hold dstLen bytes. */
int ck_inflate_raw(const unsigned char *src, size_t srcLen,
                   unsigned char *dst, size_t dstLen, size_t *outLen);

/* Inflate one zlib-wrapped deflate stream (RFC 1950) into dst.
   Same contract as ck_inflate_raw. Fallback for odd zlib-wrapped entries. */
int ck_inflate_zlib(const unsigned char *src, size_t srcLen,
                    unsigned char *dst, size_t dstLen, size_t *outLen);

#ifdef __cplusplus
}
#endif

#endif /* CZLIB_H */
