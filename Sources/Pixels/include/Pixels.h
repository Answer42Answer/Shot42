#pragma once
#include <stdint.h>
// Tightly packed, top-down RGBA. Writes only. Caller provides the full allocation.
// Returns zero for an invalid request. Treat failure as fatal to the export.
int ss_fill(uint8_t *p, int w,int h,int x,int y,int width,int height,
            int mode,int step,uint32_t seed,int light);
// The three RGB stops come from a preset or public surroundings, never the covered bitmap.
int ss_fill_tones(uint8_t *p,int w,int h,int x,int y,int width,int height,
                  int mode,int step,uint32_t seed,uint32_t low,uint32_t mid,uint32_t high);
// 0 = no significant motion, -1 = inconclusive, positive = vertical displacement.
// On a positive result seam is the first row to replace in the previous frame.
int ss_scroll_match(const uint8_t *a,const uint8_t *b,int w,int h,int *seam);
int ss_shift(const uint8_t *a,const uint8_t *b,int w,int h);
int ss_fill_palette(uint8_t *p,int w,int h,int x,int y,int width,int height,
                    int mode,int step,uint32_t seed,int light,int palette);

// Sparse color samples in a top-down patch. Search a BGRA frame with row padding.
// Returns 1 for a unique translation, 0 for no match and -1 for ambiguous candidates.
typedef struct { int x, y; uint8_t r, g, b; } SSProbe;
int ss_locate(const uint8_t *bgra, int w, int h, int stride,
              const SSProbe *probes, int count, int pw, int ph,
              int left, int top, int right, int bottom, int *outX, int *outY);
