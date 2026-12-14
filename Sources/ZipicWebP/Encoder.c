#include "ZipicWebP.h"

#ifdef ZIPIC_STATIC_WEBP
#include <webp/encode.h>

int zipic_has_webp(void) { return 1; }
void zipic_webp_free(uint8_t *data) { WebPFree(data); }

static inline uint32_t straight(unsigned c, unsigned a) {
    unsigned v = (c * 255u + a / 2u) / a;
    return v > 255 ? 255 : v;
}

// Input comes solely from the known sRGB 8-bpc RGBA/RGBX renderer. Convert
// directly into the encoder surface; never create intermediate files.
uint8_t *zipic_webp(const uint8_t *pixels, size_t length, int width, int height,
                    int stride, int alpha, int target, float quality, size_t *size) {
    if (!pixels || !size || width <= 0 || height <= 0 ||
        width > WEBP_MAX_DIMENSION || height > WEBP_MAX_DIMENSION ||
        stride < width * 4 || (size_t)stride * height > length) return NULL;
    *size = 0;
    WebPConfig config;
    WebPPicture image;
    if (!WebPConfigInit(&config) || !WebPPictureInit(&image)) return NULL;
    config.quality = quality;
    config.method = 3;
    if (target > 0) {
        config.target_size = target;
        config.pass = 3;
        config.qmin = 24;
        config.qmax = 94;
    }
    if (!WebPValidateConfig(&config)) return NULL;
    image.width = width;
    image.height = height;
    image.use_argb = 1;
    if (!WebPPictureAlloc(&image)) return NULL;
    for (int y = 0; y < height; y++) {
        const uint8_t *in = pixels + (size_t)y * stride;
        uint32_t *out = image.argb + (size_t)y * image.argb_stride;
        for (int x = 0; x < width; x++, in += 4) {
            const unsigned a = alpha ? in[3] : 255;
            if (!a) out[x] = 0;
            else if (a == 255) out[x] = 0xff000000u | (in[0] << 16) | (in[1] << 8) | in[2];
            else out[x] = (a << 24) | (straight(in[0], a) << 16)
                       | (straight(in[1], a) << 8) | straight(in[2], a);
        }
    }
    WebPMemoryWriter bytes;
    WebPMemoryWriterInit(&bytes);
    image.writer = WebPMemoryWrite;
    image.custom_ptr = &bytes;
    int ok = WebPEncode(&config, &image);
    WebPPictureFree(&image);
    if (!ok) {
        WebPMemoryWriterClear(&bytes);
        return NULL;
    }
    *size = bytes.size;
    return bytes.mem;
}
#else
int zipic_has_webp(void) { return 0; }
void zipic_webp_free(uint8_t *data) {}
uint8_t *zipic_webp(const uint8_t *pixels, size_t length, int width, int height,
                    int stride, int alpha, int target, float quality, size_t *size) { return NULL; }
#endif
