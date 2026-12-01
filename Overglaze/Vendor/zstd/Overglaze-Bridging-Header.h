#ifndef OVERGLAZE_BRIDGING_HEADER_H
#define OVERGLAZE_BRIDGING_HEADER_H

#include <stddef.h>

// Official single-file Zstandard decoder entry points (zstddeclib.c, v1.5.7, BSD-3-Clause).
size_t ZSTD_decompress(void *dst, size_t dstCapacity,
                       const void *src, size_t compressedSize);
size_t ZSTD_findFrameCompressedSize(const void *src, size_t srcSize);
unsigned ZSTD_isError(size_t result);
unsigned long long ZSTD_getFrameContentSize(const void *src, size_t srcSize);

#define ZSTD_CONTENTSIZE_UNKNOWN (0ULL - 1)
#define ZSTD_CONTENTSIZE_ERROR   (0ULL - 2)

// Streaming decoding, for frames that do not declare their content size.
typedef struct ZSTD_DCtx_s ZSTD_DCtx;
typedef struct ZSTD_inBuffer_s { const void *src; size_t size; size_t pos; } ZSTD_inBuffer;
typedef struct ZSTD_outBuffer_s { void *dst; size_t size; size_t pos; } ZSTD_outBuffer;
ZSTD_DCtx *ZSTD_createDCtx(void);
size_t ZSTD_freeDCtx(ZSTD_DCtx *dctx);
size_t ZSTD_decompressStream(ZSTD_DCtx *zds, ZSTD_outBuffer *output, ZSTD_inBuffer *input);

#endif /* OVERGLAZE_BRIDGING_HEADER_H */
