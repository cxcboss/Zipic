#pragma once
#include <stdint.h>
#include <stddef.h>

// The release links a verified, arm64-only static encoder. Development builds
// without it fall back to the original optional cwebp / ImageIO path.
int zipic_has_webp(void);
uint8_t *zipic_webp(const uint8_t *pixels, size_t length, int width, int height,
                    int stride, int alpha, int target, float quality, size_t *size);
void zipic_webp_free(uint8_t *data);
