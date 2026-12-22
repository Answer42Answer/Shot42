#include "Pixels.h"
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#define SS_HAS_NEON 1
#else
#define SS_HAS_NEON 0
#endif
#if defined(__APPLE__)
#include <dispatch/dispatch.h>
#define SS_HAS_GCD 1
#else
#define SS_HAS_GCD 0
#endif

static int distance_int(int x) { return x<0?-x:x; }
static uint32_t mix(uint32_t v) {
    v ^= v>>16; v *= 0x7feb352du; v ^= v>>15; v *= 0x846ca68bu;
    return v ^ (v>>16);
}
static int tone(int i,int j,uint32_t s) {
    return (int)(mix((uint32_t)i*0x9e3779b9u ^ (uint32_t)j*0x85ebca6bu ^ s) & 63u);
}
int ss_fill(uint8_t *p,int w,int h,int x,int y,int width,int height,
            int mode,int step,uint32_t seed,int light) {
    return ss_fill_palette(p,w,h,x,y,width,height,mode,step,seed,light,0);
}
int ss_fill_palette(uint8_t *p,int w,int h,int x,int y,int width,int height,
                    int mode,int step,uint32_t seed,int light,int palette) {
    static const uint32_t colors[2][4][3]={
        {{0x514782,0x9386d1,0xc6bcfa},{0x495465,0x8692a2,0xbfcada},
         {0x25528c,0x489fbd,0x8adee1},{0xa45239,0xe8985e,0xffd891}},
        {{0x9385cc,0xc7bdf7,0xeeeaff},{0x8392a5,0xc6d0dc,0xeef3fa},
         {0x5d9cce,0x9edcec,0xdaf8f6},{0xda8958,0xfac995,0xffefd4}}
    };
    if(palette<0||palette>3||(light!=0&&light!=1)) return 0;
    const uint32_t *c=colors[light][palette];
    return ss_fill_tones(p,w,h,x,y,width,height,mode,step,seed,c[0],c[1],c[2]);
}

static inline void fill_u32_span(uint32_t *dst, int count, uint32_t value) {
#if SS_HAS_NEON
    uint32x4_t v = vdupq_n_u32(value);
    int i = 0;
    for (; i + 4 <= count; i += 4) {
        vst1q_u32(dst + i, v);
    }
    for (; i < count; i++) dst[i] = value;
#else
    for (int i = 0; i < count; i++) dst[i] = value;
#endif
}
#if SS_HAS_NEON
static inline uint32x4_t mix_vec4(uint32x4_t v) {
    v = veorq_u32(v, vshrq_n_u32(v, 16));
    v = vmulq_n_u32(v, 0x7feb352du);
    v = veorq_u32(v, vshrq_n_u32(v, 15));
    v = vmulq_n_u32(v, 0x846ca68bu);
    return veorq_u32(v, vshrq_n_u32(v, 16));
}
#endif
int ss_fill_tones(uint8_t *p,int w,int h,int x,int y,int width,int height,
                  int mode,int step,uint32_t seed,uint32_t low,uint32_t mid,uint32_t high) {
    if(!p||w<1||h<1||x<0||y<0||width<1||height<1||width>w-x||height>h-y||
       (size_t)w>SIZE_MAX/4/(size_t)h||mode<0||mode>4||step<1||step>128) return 0;
    uint32_t ramp32[64];
    for(int n=0;n<64;n++) {
        uint32_t a=n<32?low:mid, b=n<32?mid:high;
        int m=n<32?32:31, weight=n<32?n:n-32;
        uint32_t r=((a>>16)&255u)*(uint32_t)(m-weight)+((b>>16)&255u)*(uint32_t)weight;
        uint32_t g=((a>>8)&255u)*(uint32_t)(m-weight)+((b>>8)&255u)*(uint32_t)weight;
        uint32_t bl=(a&255u)*(uint32_t)(m-weight)+(b&255u)*(uint32_t)weight;
        ramp32[n]=(r/(uint32_t)m)|((g/(uint32_t)m)<<8)|((bl/(uint32_t)m)<<16)|0xff000000u;
    }
    const size_t stridePx=(size_t)w;
    uint32_t *base=(uint32_t *)(void *)p;
    switch(mode) {
        case 0: {
            // Compute one tone per step x step tile and replicate the completed row.
            for(int j=0;j<height;) {
                int v=j/step;
                int band=step-(j%step);
                if(band>height-j) band=height-j;
                int v2=v/2;
                uint32_t *firstRow=base+(size_t)(j+y)*stridePx+x;
                for(int i=0;i<width;i+=step) {
                    int u=i/step;
                    int span=step;
                    if(span>width-i) span=width-i;
                    int t=(3*tone(u,v,seed)+tone(u/2,v2,seed^0x983baf71u))/4;
                    fill_u32_span(firstRow+i,span,ramp32[t]);
                }
                for(int r=1;r<band;r++) {
                    memcpy(base+(size_t)(j+r+y)*stridePx+x,firstRow,(size_t)width*4);
                }
                j+=band;
            }
            break;
        }
        case 1: {
            int k=step*3;
            int k2=k*k;
            for(int j=0;j<height;j++) {
                int cy=j/k, ry=j%k, kv=k-ry;
                uint32_t rowSeed=(uint32_t)j*0x85ebca6bu ^ seed;
                uint32_t *dst=base+(size_t)(j+y)*stridePx+x;
                for(int i=0;i<width;) {
                    int cx=i/k, rx=i%k;
                    int cellSpan=k-rx;
                    if(cellSpan>width-i) cellSpan=width-i;
                    int t00=tone(cx,cy,seed), t10=tone(cx+1,cy,seed);
                    int t01=tone(cx,cy+1,seed), t11=tone(cx+1,cy+1,seed);
                    for(int dx=0;dx<cellSpan;dx++) {
                        int px=i+dx;
                        int u=rx+dx, ku=k-u;
                        int a=t00*ku+t10*u;
                        int b=t01*ku+t11*u;
                        int sm=(a*kv+b*ry)/k2;
                        int n=(int)(mix((uint32_t)px*0x9e3779b9u ^ rowSeed) & 63u);
                        dst[px]=ramp32[(sm*9+n)/10];
                    }
                    i+=cellSpan;
                }
            }
            break;
        }
        case 2: {
            uint32_t color=ramp32[32];
            for(int j=0;j<height;j++) {
                fill_u32_span(base+(size_t)(j+y)*stridePx+x,width,color);
            }
            break;
        }
        case 3: {
            for(int j=0;j<height;j++) {
                uint32_t rowSeed=(uint32_t)j*0x85ebca6bu ^ seed;
                uint32_t *dst=base+(size_t)(j+y)*stridePx+x;
                int i=0;
#if SS_HAS_NEON
                uint32x4_t vRow=vdupq_n_u32(rowSeed);
                uint32x4_t vMask=vdupq_n_u32(63u);
                const uint32_t c0=(uint32_t)0*0x9e3779b9u;
                const uint32_t c1=(uint32_t)1*0x9e3779b9u;
                const uint32_t c2=(uint32_t)2*0x9e3779b9u;
                const uint32_t c3=(uint32_t)3*0x9e3779b9u;
                uint32_t initLanes[4]={c0,c1,c2,c3};
                uint32x4_t vH=vld1q_u32(initLanes);
                uint32x4_t vStep=vdupq_n_u32(4u*0x9e3779b9u);
                uint32_t tones[4];
                for(;i+4<=width;i+=4) {
                    uint32x4_t h=vandq_u32(mix_vec4(veorq_u32(vH,vRow)),vMask);
                    vst1q_u32(tones,h);
                    dst[i]=ramp32[11+((int)tones[0]*2)/3];
                    dst[i+1]=ramp32[11+((int)tones[1]*2)/3];
                    dst[i+2]=ramp32[11+((int)tones[2]*2)/3];
                    dst[i+3]=ramp32[11+((int)tones[3]*2)/3];
                    vH=vaddq_u32(vH,vStep);
                }
#endif
                for(;i<width;i++) {
                    int n=(int)(mix((uint32_t)i*0x9e3779b9u ^ rowSeed) & 63u);
                    dst[i]=ramp32[11+(n*2)/3];
                }
            }
            break;
        }
        case 4: {
            unsigned ustep=(unsigned)step;
            unsigned half=ustep/2u;
            uint32_t c0=ramp32[12], c1=ramp32[44];
            for(int j=0;j<height;j++) {
                unsigned phase=(unsigned)j%ustep;
                uint32_t *dst=base+(size_t)(j+y)*stridePx+x;
                for(int i=0;i<width;i++) {
                    dst[i]=(phase<half)?c0:c1;
                    if(++phase==ustep) phase=0;
                }
            }
            break;
        }
    }
    return 1;
}
// Compare text and graphics only where pixels actually change. A fixed
// sidebar, sticky header, or floating button is not evidence against a scroll.
enum { SCROLL_MAX_COLS = 160 };

static int rgba_diff(const uint8_t *p, const uint8_t *q) {
    return distance_int((int)p[0] - (int)q[0])
         + distance_int((int)p[1] - (int)q[1])
         + distance_int((int)p[2] - (int)q[2]);
}

// Ignore subpixel rasterization noise (<= 6 across 3 channels) and cap
// high-contrast localized overlays so they cannot outweigh matching content.
static int cap_scroll_diff(int v) {
    return v <= 6 ? 0 : (v > 246 ? 240 : v - 6);
}

typedef struct {
    int delta;
    double score;
    int informative;
    int64_t denom;
    int mismatched_rows;
} SSScrollEval;

static void eval_scroll_fine(
    const uint8_t *rgbA, const uint8_t *rgbB, int nCols,
    const int *activeCols, int nActive,
    int viewTop, int viewBottom,
    const uint8_t *staticBlock, int bxSize, int bySize, int nBx, int nBy,
    int d, SSScrollEval *out
) {
    int span = viewBottom - viewTop - d;
    out->delta = d;
    out->score = 1e9;
    out->informative = 0;
    out->denom = 0;
    out->mismatched_rows = 0;
    if (span <= 0 || nActive < 2) return;

    int samples = span < 140 ? span : 140;
    int64_t totalErr = 0, totalDenom = 0;
    int informative = 0, mismatched = 0;
    int64_t rowDenomMin = (int64_t)nActive * 2;
    if (rowDenomMin < 48) rowDenomMin = 48;

    for (int i = 0; i < samples; i++) {
        int yB = viewTop + (int)(((int64_t)(2 * i + 1) * span) / (2 * samples));
        int yA = yB + d;
        const uint8_t *rB = rgbB + (size_t)yB * (size_t)nCols * 3;
        const uint8_t *rA = rgbA + (size_t)yA * (size_t)nCols * 3;
        const uint8_t *rA0 = rgbA + (size_t)yB * (size_t)nCols * 3;
        const uint8_t *rB1 = rgbB + (size_t)yA * (size_t)nCols * 3;
        int byB = 0, byA = 0;
        if (staticBlock) {
            byB = yB / bySize; if (byB >= nBy) byB = nBy - 1;
            byA = yA / bySize; if (byA >= nBy) byA = nBy - 1;
        }
        int64_t rowErr = 0, rowDenom = 0;
        int strongCols = 0;
        for (int k = 0; k < nActive; k++) {
            int c = activeCols[k];
            if (staticBlock) {
                int bx = c / bxSize; if (bx >= nBx) bx = nBx - 1;
                if (staticBlock[(size_t)byB * nBx + bx] || staticBlock[(size_t)byA * nBx + bx]) {
                    continue;
                }
            }
            const uint8_t *pB = rB + (size_t)c * 3;
            const uint8_t *pA = rA + (size_t)c * 3;
            int raw = rgba_diff(pB, pA);
            int e = cap_scroll_diff(raw);
            if (raw > 36) strongCols++;
            int den = cap_scroll_diff(rgba_diff(rA0 + (size_t)c * 3, pB))
                    + cap_scroll_diff(rgba_diff(pA, rB1 + (size_t)c * 3));
            rowErr += e;
            rowDenom += den;
        }
        totalErr += rowErr;
        totalDenom += rowDenom;
        if (rowDenom >= rowDenomMin) {
            informative++;
            if (strongCols >= 3 && 2.0 * (double)rowErr / (double)rowDenom > 0.55) {
                mismatched++;
            }
        }
    }
    out->informative = informative;
    out->denom = totalDenom;
    out->mismatched_rows = mismatched;
    if (informative >= 3 && totalDenom >= 360) {
        out->score = 2.0 * (double)totalErr / (double)totalDenom;
    }
}

int ss_scroll_track(const uint8_t *a, const uint8_t *b, int w, int h, int min_cut, int *seam) {
    if (!a || !b || w < 32 || h < 64 || w > 32768 || h > 32768 ||
        min_cut < 0 || min_cut >= h) return -1;
    if ((size_t)w > SIZE_MAX / 4 / (size_t)h) return -1;
    if (!memcmp(a, b, (size_t)w * (size_t)h * 4)) return 0;

    const int margin = w / 24 < 18 ? w / 24 : 18;
    const int inner = w - 2 * margin;
    if (inner < 8) return -1;
    const int nCols = inner < SCROLL_MAX_COLS ? inner : SCROLL_MAX_COLS;

    int ret = -1;
    int xs[SCROLL_MAX_COLS];
    int colChanges[SCROLL_MAX_COLS] = {0};
    int activeCols[SCROLL_MAX_COLS];
    uint8_t *rgbA = NULL;
    uint8_t *rgbB = NULL;
    uint8_t *rowActive = NULL;
    uint8_t *rowStaticUI = NULL;
    int *activePrefix = NULL;
    int *staticUIPrefix = NULL;
    uint8_t *rawStatic = NULL;
    uint8_t *staticBlock = NULL;
    uint8_t *blockZeroChg = NULL;
    uint8_t *visited = NULL;
    int *queue = NULL;
    uint8_t *rowHasOverlay = NULL;
    int *overlayPrefix = NULL;
    uint8_t *ca = NULL;
    uint8_t *cb = NULL;
    uint8_t *cmask = NULL;
    double *cscores = NULL;

    for (int c = 0; c < nCols; c++) {
        xs[c] = margin + (int)(((int64_t)(2 * c + 1) * inner) / (2 * nCols));
    }

    size_t gridBytes = (size_t)h * (size_t)nCols * 3;
    rgbA = malloc(gridBytes);
    rgbB = malloc(gridBytes);
    rowActive = calloc((size_t)h, 1);
    rowStaticUI = calloc((size_t)h, 1);
    activePrefix = calloc((size_t)h + 1, sizeof(int));
    staticUIPrefix = calloc((size_t)h + 1, sizeof(int));
    if (!rgbA || !rgbB || !rowActive || !rowStaticUI || !activePrefix || !staticUIPrefix) {
        ret = -1;
        goto cleanup;
    }

    for (int y = 0; y < h; y++) {
        const uint8_t *srcA = a + (size_t)y * (size_t)w * 4;
        const uint8_t *srcB = b + (size_t)y * (size_t)w * 4;
        uint8_t *dstA = rgbA + (size_t)y * (size_t)nCols * 3;
        uint8_t *dstB = rgbB + (size_t)y * (size_t)nCols * 3;
        for (int c = 0; c < nCols; c++) {
            size_t off = (size_t)xs[c] * 4;
            const uint8_t *pA = srcA + off;
            const uint8_t *pB = srcB + off;
            dstA[c * 3] = pA[0]; dstA[c * 3 + 1] = pA[1]; dstA[c * 3 + 2] = pA[2];
            dstB[c * 3] = pB[0]; dstB[c * 3 + 1] = pB[1]; dstB[c * 3 + 2] = pB[2];
            if (rgba_diff(pA, pB) > 18) colChanges[c]++;
        }
    }

    int nActive = 0;
    for (int c = 0; c < nCols; c++) {
        if (colChanges[c] >= 2) activeCols[nActive++] = c;
    }
    if (nActive < 2) { ret = 0; goto cleanup; }

    int minRowChanged = nActive / 36; if (minRowChanged < 2) minRowChanged = 2;
    int minRowMotion = nActive * 2; if (minRowMotion < 64) minRowMotion = 64;
    int minRowStaticTex = nActive / 40; if (minRowStaticTex < 2) minRowStaticTex = 2;
    int firstActive = h, lastActive = -1;

    for (int y = 0; y < h; y++) {
        const uint8_t *rA = rgbA + (size_t)y * (size_t)nCols * 3;
        const uint8_t *rB = rgbB + (size_t)y * (size_t)nCols * 3;
        const uint8_t *rAPrev = y > 0 ? rgbA + (size_t)(y - 1) * (size_t)nCols * 3 : NULL;
        const uint8_t *rBPrev = y > 0 ? rgbB + (size_t)(y - 1) * (size_t)nCols * 3 : NULL;
        int changed = 0, staticTex = 0;
        int64_t motion = 0;
        for (int k = 0; k < nActive; k++) {
            int c = activeCols[k];
            const uint8_t *pA = rA + (size_t)c * 3;
            const uint8_t *pB = rB + (size_t)c * 3;
            int d = rgba_diff(pA, pB);
            if (d > 18) changed++;
            motion += cap_scroll_diff(d);
            if (d <= 12) {
                int tex = 0;
                if (c > 0) {
                    int ha = rgba_diff(pA, pA - 3);
                    int hb = rgba_diff(pB, pB - 3);
                    if (ha > tex) tex = ha;
                    if (hb > tex) tex = hb;
                }
                if (rAPrev && rBPrev) {
                    int va = rgba_diff(pA, rAPrev + (size_t)c * 3);
                    int vb = rgba_diff(pB, rBPrev + (size_t)c * 3);
                    if (va > tex) tex = va;
                    if (vb > tex) tex = vb;
                }
                if (tex > 24) staticTex++;
            }
        }
        if (changed >= minRowChanged && motion >= minRowMotion) {
            rowActive[y] = 1;
            if (y < firstActive) firstActive = y;
            lastActive = y;
        } else if (staticTex >= minRowStaticTex) {
            rowStaticUI[y] = 1;
        }
    }

    for (int y = 0; y < h; y++) {
        activePrefix[y + 1] = activePrefix[y] + rowActive[y];
        staticUIPrefix[y + 1] = staticUIPrefix[y] + rowStaticUI[y];
    }

    int totalActive = activePrefix[h];
    int minActiveSpan = h / 14; if (minActiveSpan < 8) minActiveSpan = 8;
    // A caret, hover highlight, or fading scrollbar is not a failed scroll.
    if (totalActive < 4 || lastActive - firstActive + 1 < minActiveSpan) {
        ret = 0;
        goto cleanup;
    }

    // Cap untextured leading/trailing whitespace to 20% while allowing textured
    // fixed headers/footers (browser toolbars, sticky navbars) up to 68%.
    int viewTop = firstActive < h / 5 ? firstActive : h / 5;
    int viewBottom = (lastActive + 1) > h - h / 5 ? (lastActive + 1) : h - h / 5;

    int minStretch = h / 28; if (minStretch < 12) minStretch = 12;
    int minUIRows = h / 160; if (minUIRows < 3) minUIRows = 3;
    int maxMinorActive = h / 12; if (maxMinorActive < 16) maxMinorActive = 16;

    int bestTopEnd = -1;
    int topLimit = (h * 68) / 100;
    int topStartLimit = (h * 12) / 100;
    for (int s = 0; s <= topStartLimit && s < topLimit; ) {
        if (rowActive[s]) { s++; continue; }
        int e = s;
        int bridged = 0;
        while (e < h) {
            if (!rowActive[e]) {
                e++;
            } else if (bridged < 2 && e > s && e + 1 < h && !rowActive[e + 1]) {
                bridged++;
                e++;
            } else {
                break;
            }
        }
        int eClamped = e < topLimit ? e : topLimit;
        if (eClamped - s >= minStretch) {
            int uiRows = staticUIPrefix[eClamped] - staticUIPrefix[s];
            int activeAbove = activePrefix[s];
            int activeBelow = totalActive - activePrefix[eClamped];
            if (uiRows >= minUIRows && activeBelow >= 4 &&
                activeAbove * 4 < activeBelow && activeAbove < maxMinorActive) {
                if (eClamped > bestTopEnd) bestTopEnd = eClamped;
            }
        }
        s = e;
    }
    if (bestTopEnd >= 0) {
        int vt = bestTopEnd;
        while (vt < h && !rowActive[vt]) vt++;
        if (vt < h) viewTop = vt;
    }

    int bestBotStart = h + 1;
    int botLimit = (h * 32) / 100;
    int botEndLimit = (h * 88) / 100;
    for (int s = 0; s < h; ) {
        if (rowActive[s]) { s++; continue; }
        int e = s;
        int bridged = 0;
        while (e < h) {
            if (!rowActive[e]) {
                e++;
            } else if (bridged < 2 && e > s && e + 1 < h && !rowActive[e + 1]) {
                bridged++;
                e++;
            } else {
                break;
            }
        }
        int sClamped = s > botLimit ? s : botLimit;
        if (e >= botEndLimit && e > botLimit && e - sClamped >= minStretch) {
            int uiRows = staticUIPrefix[e] - staticUIPrefix[sClamped];
            int activeAbove = activePrefix[sClamped];
            int activeBelow = totalActive - activePrefix[e];
            if (uiRows >= minUIRows && activeAbove >= 4 &&
                activeBelow * 4 < activeAbove && activeBelow < maxMinorActive) {
                if (sClamped < bestBotStart) bestBotStart = sClamped;
            }
        }
        s = e;
    }
    if (bestBotStart <= h) {
        int vb = bestBotStart;
        while (vb > viewTop && !rowActive[vb - 1]) vb--;
        viewBottom = vb;
    }

    int viewH = viewBottom - viewTop;
    int minViewH = h / 6; if (minViewH < 36) minViewH = 36;
    if (viewH < minViewH) { ret = 0; goto cleanup; }
    if (activePrefix[viewBottom] - activePrefix[viewTop] < 4) { ret = 0; goto cleanup; }

    // Stage 2: Coarse 2D static floating-overlay block mask inside [viewTop, viewBottom).
    int bxSize = nCols / 40; if (bxSize < 2) bxSize = 2;
    int bySize = h / 160; if (bySize < 4) bySize = 4;
    int nBx = (nCols + bxSize - 1) / bxSize;
    int nBy = (h + bySize - 1) / bySize;
    size_t nBlocks = (size_t)nBx * (size_t)nBy;

    rawStatic = calloc(nBlocks, 1);
    staticBlock = calloc(nBlocks, 1);
    blockZeroChg = calloc(nBlocks, 1);
    rowHasOverlay = calloc((size_t)h, 1);
    overlayPrefix = calloc((size_t)h + 1, sizeof(int));
    if (!rawStatic || !staticBlock || !blockZeroChg || !rowHasOverlay || !overlayPrefix) {
        ret = -1;
        goto cleanup;
    }

    int vpBlocks = 0;
    for (int by = 0; by < nBy; by++) {
        int y0 = by * bySize, y1 = y0 + bySize;
        if (y1 > h) y1 = h;
        if (y1 <= viewTop || y0 >= viewBottom) continue;
        if (y0 < viewTop) y0 = viewTop;
        if (y1 > viewBottom) y1 = viewBottom;
        for (int bx = 0; bx < nBx; bx++) {
            int c0 = bx * bxSize, c1 = c0 + bxSize;
            if (c1 > nCols) c1 = nCols;
            int blkTotal = 0, blkChanged = 0, blkStaticTex = 0;
            for (int y = y0; y < y1; y++) {
                const uint8_t *rA = rgbA + (size_t)y * (size_t)nCols * 3;
                const uint8_t *rB = rgbB + (size_t)y * (size_t)nCols * 3;
                const uint8_t *rAPrev = y > 0 ? rgbA + (size_t)(y - 1) * (size_t)nCols * 3 : NULL;
                const uint8_t *rBPrev = y > 0 ? rgbB + (size_t)(y - 1) * (size_t)nCols * 3 : NULL;
                for (int c = c0; c < c1; c++) {
                    const uint8_t *pA = rA + (size_t)c * 3;
                    const uint8_t *pB = rB + (size_t)c * 3;
                    int d = rgba_diff(pA, pB);
                    blkTotal++;
                    if (d > 18) blkChanged++;
                    if (d <= 12) {
                        int tex = 0;
                        if (c > 0) {
                            int ha = rgba_diff(pA, pA - 3);
                            int hb = rgba_diff(pB, pB - 3);
                            if (ha > tex) tex = ha;
                            if (hb > tex) tex = hb;
                        }
                        if (rAPrev && rBPrev) {
                            int va = rgba_diff(pA, rAPrev + (size_t)c * 3);
                            int vb = rgba_diff(pB, rBPrev + (size_t)c * 3);
                            if (va > tex) tex = va;
                            if (vb > tex) tex = vb;
                        }
                        if (tex > 24) blkStaticTex++;
                    }
                }
            }
            vpBlocks++;
            size_t idx = (size_t)by * nBx + bx;
            if (blkChanged == 0) blockZeroChg[idx] = 1;
            int minBlkTex = blkTotal / 20; if (minBlkTex < 2) minBlkTex = 2;
            if (blkTotal > 0 && blkChanged * 20 <= blkTotal && blkStaticTex >= minBlkTex) {
                rawStatic[idx] = 1;
            }
        }
    }

    for (int by = 0; by < nBy; by++) {
        int y0 = by * bySize, y1 = y0 + bySize;
        if (y1 > h) y1 = h;
        if (y1 <= viewTop || y0 >= viewBottom) continue;
        for (int bx = 0; bx < nBx; bx++) {
            size_t idx = (size_t)by * nBx + bx;
            staticBlock[idx] = rawStatic[idx];
            if (rawStatic[idx] || !blockZeroChg[idx]) continue;
            int hasL = 0, hasR = 0, hasU = 0, hasD = 0;
            for (int k = 1; k <= 4; k++) {
                if (bx - k >= 0 && rawStatic[(size_t)by * nBx + (bx - k)]) hasL = 1;
                if (bx + k < nBx && rawStatic[(size_t)by * nBx + (bx + k)]) hasR = 1;
                if (by - k >= 0 && rawStatic[(size_t)(by - k) * nBx + bx]) hasU = 1;
                if (by + k < nBy && rawStatic[(size_t)(by + k) * nBx + bx]) hasD = 1;
            }
            if (hasL && hasR && hasU && hasD) staticBlock[idx] = 1;
        }
    }

    visited = calloc(nBlocks, 1);
    queue = malloc(nBlocks * sizeof(int));
    if (!visited || !queue) { ret = -1; goto cleanup; }
    memset(rawStatic, 0, nBlocks);
    int maxOverlayW = (nBx * 55) / 100;
    int maxOverlayH = (nBy * 28) / 100;
    int maxThinLineW = (nBx * 48) / 100;
    int maxSidebarW = (nBx * 25) / 100;
    int minSidebarH = (nBy * 35) / 100;
    int overlayCompCount = 0;
    for (int by = 0; by < nBy; by++) {
        for (int bx = 0; bx < nBx; bx++) {
            size_t start = (size_t)by * nBx + bx;
            if (!staticBlock[start] || visited[start]) continue;
            int qHead = 0, qTail = 0;
            queue[qTail++] = (int)start;
            visited[start] = 1;
            int minX = bx, maxX = bx, minY = by, maxY = by;
            while (qHead < qTail) {
                int cur = queue[qHead++];
                int cx = cur % nBx, cy = cur / nBx;
                if (cx < minX) minX = cx;
                if (cx > maxX) maxX = cx;
                if (cy < minY) minY = cy;
                if (cy > maxY) maxY = cy;
                static const int dx[4] = {-1, 1, 0, 0};
                static const int dy[4] = {0, 0, -1, 1};
                for (int dir = 0; dir < 4; dir++) {
                    int nx = cx + dx[dir], ny = cy + dy[dir];
                    if (nx < 0 || nx >= nBx || ny < 0 || ny >= nBy) continue;
                    size_t nIdx = (size_t)ny * nBx + nx;
                    if (staticBlock[nIdx] && !visited[nIdx]) {
                        visited[nIdx] = 1;
                        queue[qTail++] = (int)nIdx;
                    }
                }
            }
            int compW = maxX - minX + 1;
            int compH = maxY - minY + 1;
            int isSidebar = (compW <= maxSidebarW && compH > minSidebarH);
            int isThinLine = (compH <= 3 && (compW > maxThinLineW || compW > compH * 4));
            int isOverlay = (!isSidebar && compW >= 2 && compH >= 2 && qTail >= 6 &&
                             compW <= maxOverlayW && compH <= maxOverlayH && !isThinLine);
            if (isSidebar) {
                // Keep full-height static sidebars/scrollbars masked.
            } else if (isOverlay) {
                overlayCompCount++;
                for (int i = 0; i < qTail; i++) rawStatic[queue[i]] = 1;
            } else {
                for (int i = 0; i < qTail; i++) staticBlock[queue[i]] = 0;
            }
        }
    }
    if (overlayCompCount > 3) {
        for (size_t idx = 0; idx < nBlocks; idx++) {
            if (rawStatic[idx]) staticBlock[idx] = 0;
        }
    }

    memcpy(rawStatic, staticBlock, nBlocks);
    int dilatedCount = 0;
    for (int by = 0; by < nBy; by++) {
        int y0 = by * bySize, y1 = y0 + bySize;
        if (y1 > h) y1 = h;
        if (y1 <= viewTop || y0 >= viewBottom) continue;
        for (int bx = 0; bx < nBx; bx++) {
            size_t idx = (size_t)by * nBx + bx;
            int m = rawStatic[idx];
            if (!m) {
                if (bx > 0 && rawStatic[idx - 1]) m = 1;
                else if (bx + 1 < nBx && rawStatic[idx + 1]) m = 1;
                else if (by > 0 && rawStatic[idx - nBx]) m = 1;
                else if (by + 1 < nBy && rawStatic[idx + nBx]) m = 1;
            }
            if (m) dilatedCount++;
        }
    }
    if (vpBlocks > 0 && dilatedCount * 100 <= vpBlocks * 45) {
        for (int by = 0; by < nBy; by++) {
            int y0 = by * bySize, y1 = y0 + bySize;
            if (y1 > h) y1 = h;
            if (y1 <= viewTop || y0 >= viewBottom) continue;
            for (int bx = 0; bx < nBx; bx++) {
                size_t idx = (size_t)by * nBx + bx;
                if (rawStatic[idx]) continue;
                if ((bx > 0 && rawStatic[idx - 1]) ||
                    (bx + 1 < nBx && rawStatic[idx + 1]) ||
                    (by > 0 && rawStatic[idx - nBx]) ||
                    (by + 1 < nBy && rawStatic[idx + nBx])) {
                    staticBlock[idx] = 1;
                }
            }
        }
    }

    int vpByStart = viewTop / bySize;
    int vpByEnd = (viewBottom + bySize - 1) / bySize;
    if (vpByEnd > nBy) vpByEnd = nBy;
    int vpByCount = vpByEnd - vpByStart;
    for (int bx = 0; bx < nBx; bx++) {
        int colMasked = 0;
        for (int by = vpByStart; by < vpByEnd; by++) {
            if (staticBlock[(size_t)by * nBx + bx]) colMasked++;
        }
        if (vpByCount > 0 && colMasked * 5 >= vpByCount * 4) continue;
        for (int by = vpByStart; by < vpByEnd; by++) {
            if (!staticBlock[(size_t)by * nBx + bx]) continue;
            int y0 = by * bySize, y1 = y0 + bySize;
            if (y0 < viewTop) y0 = viewTop;
            if (y1 > viewBottom) y1 = viewBottom;
            for (int y = y0; y < y1; y++) rowHasOverlay[y] = 1;
        }
    }
    for (int y = 0; y < h; y++) overlayPrefix[y + 1] = overlayPrefix[y] + rowHasOverlay[y];

    // Stage 3: Coarse box-averaged multi-peak search with NMS.
    int minOv = (h >= 160)
        ? (viewH / 8 > 64 ? viewH / 8 : 64)
        : (viewH * 2 / 5 > 24 ? viewH * 2 / 5 : 24);
    int dMax = viewH - minOv;
    if (dMax < 1) { ret = -1; goto cleanup; }

    int scaleY = viewH / 360;
    if (scaleY < 1) scaleY = 1;
    int hC = (h + scaleY - 1) / scaleY;
    int yStartC = viewTop / scaleY;
    int yEndC = (viewBottom + scaleY - 1) / scaleY;
    if (yEndC > hC) yEndC = hC;
    int minOvC = minOv / scaleY;
    if (minOvC < 4) minOvC = 4;
    int dMaxC = (dMax + scaleY - 1) / scaleY;
    if (dMaxC > hC - 1) dMaxC = hC - 1;

    ca = calloc((size_t)hC * (size_t)nActive * 3, 1);
    cb = calloc((size_t)hC * (size_t)nActive * 3, 1);
    cmask = calloc((size_t)hC * (size_t)nActive, 1);
    cscores = malloc((size_t)(hC + 1) * sizeof(double));
    if (!ca || !cb || !cmask || !cscores) { ret = -1; goto cleanup; }

    for (int yc = yStartC; yc < yEndC; yc++) {
        int y0 = yc * scaleY, y1 = y0 + scaleY;
        if (y1 > h) y1 = h;
        int cnt = y1 - y0;
        for (int k = 0; k < nActive; k++) {
            int c = activeCols[k];
            int bx = c / bxSize; if (bx >= nBx) bx = nBx - 1;
            int srA = 0, sgA = 0, sbA = 0, srB = 0, sgB = 0, sbB = 0;
            int masked = 0;
            for (int y = y0; y < y1; y++) {
                const uint8_t *pA = rgbA + ((size_t)y * (size_t)nCols + (size_t)c) * 3;
                const uint8_t *pB = rgbB + ((size_t)y * (size_t)nCols + (size_t)c) * 3;
                srA += pA[0]; sgA += pA[1]; sbA += pA[2];
                srB += pB[0]; sgB += pB[1]; sbB += pB[2];
                int by = y / bySize; if (by >= nBy) by = nBy - 1;
                if (staticBlock[(size_t)by * nBx + bx]) masked = 1;
            }
            size_t pos = (size_t)yc * (size_t)nActive + (size_t)k;
            ca[pos * 3] = (uint8_t)(srA / cnt);
            ca[pos * 3 + 1] = (uint8_t)(sgA / cnt);
            ca[pos * 3 + 2] = (uint8_t)(sbA / cnt);
            cb[pos * 3] = (uint8_t)(srB / cnt);
            cb[pos * 3 + 1] = (uint8_t)(sgB / cnt);
            cb[pos * 3 + 2] = (uint8_t)(sbB / cnt);
            if (masked) cmask[pos] = 1;
        }
    }

    for (int i = 0; i <= hC; i++) cscores[i] = 1e9;
    for (int dc = 1; dc <= dMaxC; dc++) {
        int ovLenC = yEndC - yStartC - dc;
        if (ovLenC < minOvC) break;
        int samples = ovLenC < 128 ? ovLenC : 128;
        int64_t error = 0, denom = 0;
        int informative = 0;
        for (int i = 0; i < samples; i++) {
            int yc = yStartC + (int)(((int64_t)(2 * i + 1) * ovLenC) / (2 * samples));
            int yca = yc + dc;
            const uint8_t *rB = cb + (size_t)yc * (size_t)nActive * 3;
            const uint8_t *rA = ca + (size_t)yca * (size_t)nActive * 3;
            const uint8_t *rA0 = ca + (size_t)yc * (size_t)nActive * 3;
            const uint8_t *rB1 = cb + (size_t)yca * (size_t)nActive * 3;
            const uint8_t *mB = cmask + (size_t)yc * (size_t)nActive;
            const uint8_t *mA = cmask + (size_t)yca * (size_t)nActive;
            int64_t rDen = 0;
            for (int k = 0; k < nActive; k++) {
                if (mB[k] || mA[k]) continue;
                const uint8_t *pB = rB + (size_t)k * 3;
                const uint8_t *pA = rA + (size_t)k * 3;
                error += cap_scroll_diff(rgba_diff(pB, pA));
                rDen += cap_scroll_diff(rgba_diff(rA0 + (size_t)k * 3, pB))
                      + cap_scroll_diff(rgba_diff(pA, rB1 + (size_t)k * 3));
            }
            denom += rDen;
            if (rDen >= 48) informative++;
        }
        if (informative >= 3 && denom >= 300) {
            cscores[dc] = 2.0 * (double)error / (double)denom;
        }
    }

    enum { MAX_SCROLL_PEAKS = 10 };
    int peaksC[MAX_SCROLL_PEAKS + 1];
    int nPeaks = 0;
    int viewHC = yEndC - yStartC;
    int sepC = viewHC / 70;
    if (sepC < 3) sepC = 3;

    for (int k = 0; k < MAX_SCROLL_PEAKS; k++) {
        double bestS = 0.65;
        int bestDC = -1;
        for (int dc = 1; dc <= dMaxC; dc++) {
            if (cscores[dc] >= bestS) continue;
            int tooClose = 0;
            for (int j = 0; j < nPeaks; j++) {
                if (distance_int(dc - peaksC[j]) < sepC) { tooClose = 1; break; }
            }
            if (!tooClose) {
                bestS = cscores[dc];
                bestDC = dc;
            }
        }
        if (bestDC < 0) break;
        peaksC[nPeaks++] = bestDC;
    }

    // Always include the micro-scroll window [1..scaleY+4] so tiny inertia steps are never missed.
    int hasSmall = 0;
    for (int j = 0; j < nPeaks; j++) {
        if (peaksC[j] <= 2) { hasSmall = 1; break; }
    }
    if (!hasSmall) peaksC[nPeaks++] = 1;

    // Stage 4: Fine native-pixel refinement and peak deduplication.
    SSScrollEval refined[MAX_SCROLL_PEAKS + 1];
    int nRefined = 0;
    for (int k = 0; k < nPeaks; k++) {
        int lo = peaksC[k] == 1 ? 1 : (peaksC[k] * scaleY - scaleY - 2);
        int hi = peaksC[k] == 1 ? (scaleY + 4) : (peaksC[k] * scaleY + scaleY + 2);
        if (lo < 1) lo = 1;
        if (hi > dMax) hi = dMax;
        SSScrollEval bestEval;
        bestEval.delta = lo;
        bestEval.score = 1e9;
        bestEval.informative = 0;
        bestEval.denom = 0;
        bestEval.mismatched_rows = 0;
        for (int d = lo; d <= hi; d++) {
            SSScrollEval cur;
            eval_scroll_fine(rgbA, rgbB, nCols, activeCols, nActive,
                             viewTop, viewBottom, staticBlock, bxSize, bySize, nBx, nBy,
                             d, &cur);
            if (cur.score < bestEval.score) bestEval = cur;
        }
        if (bestEval.score < 1e8) refined[nRefined++] = bestEval;
    }
    if (nRefined == 0) { ret = -1; goto cleanup; }

    for (int i = 0; i < nRefined; i++) {
        for (int j = i + 1; j < nRefined; j++) {
            if (refined[j].score < refined[i].score) {
                SSScrollEval tmp = refined[i];
                refined[i] = refined[j];
                refined[j] = tmp;
            }
        }
    }

    int sepF = viewH / 90;
    if (sepF < 5) sepF = 5;
    SSScrollEval unique[MAX_SCROLL_PEAKS + 1];
    int nUnique = 0;
    for (int i = 0; i < nRefined; i++) {
        int close = 0;
        for (int j = 0; j < nUnique; j++) {
            if (distance_int(refined[i].delta - unique[j].delta) < sepF) {
                close = 1;
                break;
            }
        }
        if (!close) unique[nUnique++] = refined[i];
    }

    SSScrollEval best = unique[0];
    double s1 = best.score;
    double s2 = nUnique > 1 ? unique[1].score : 1e9;
    int mismatch1 = best.mismatched_rows;
    int mismatch2 = nUnique > 1 ? unique[1].mismatched_rows : 0;

    double maxScore = best.delta <= 3 ? 0.46 : 0.42;
    double minGap = best.delta <= 3 ? 0.06 : 0.075;
    if (s1 > maxScore) { ret = -1; goto cleanup; }

    int uniqueOK = (s2 - s1 >= minGap) ||
                   (s1 <= 0.06 && s2 >= s1 * 2.6 && s2 - s1 >= 0.014) ||
                   (s1 <= 0.02 && s2 >= s1 * 2.8 + 0.004 && mismatch2 > mismatch1);
    if (!uniqueOK) { ret = -1; goto cleanup; }

    // Stage 5: Dense verification on full 4-byte pixels.
    int winner = best.delta;
    int span = viewBottom - viewTop - winner;
    if (span <= 0) { ret = -1; goto cleanup; }
    int strideX = 1 + inner / 480;
    int strideY = 1 + span / 360;
    int64_t denseMotion = 0, denseError = 0;
    int denseStrongRows = 0, sampledRows = 0, corruptedRows = 0;
    for (int y = viewTop; y < viewTop + span; y += strideY) {
        int byB = y / bySize; if (byB >= nBy) byB = nBy - 1;
        int byA = (y + winner) / bySize; if (byA >= nBy) byA = nBy - 1;
        int bad = 0, checked = 0;
        int64_t rowMotion = 0;
        for (int x = margin; x < w - margin; x += strideX) {
            int col = (int)(((int64_t)(x - margin) * nCols) / inner);
            if (col >= nCols) col = nCols - 1;
            if (colChanges[col] < 2) continue;
            int bx = col / bxSize; if (bx >= nBx) bx = nBx - 1;
            if (staticBlock[(size_t)byB * nBx + bx] || staticBlock[(size_t)byA * nBx + bx]) {
                continue;
            }
            size_t offset = 4 * ((size_t)y * (size_t)w + (size_t)x);
            size_t step = 4 * (size_t)w * (size_t)winner;
            const uint8_t *pA0 = a + offset;
            const uint8_t *pA1 = a + offset + step;
            const uint8_t *pB0 = b + offset;
            const uint8_t *pB1 = b + offset + step;
            int residual = cap_scroll_diff(rgba_diff(pA1, pB0));
            rowMotion += cap_scroll_diff(rgba_diff(pA0, pB0))
                       + cap_scroll_diff(rgba_diff(pB1, pA1));
            denseError += residual;
            checked++;
            if (residual > 110) bad++;
        }
        sampledRows++;
        if (y >= viewTop + h / 10 && y < viewTop + span - h / 10 &&
            checked >= 8 && bad * 2 > checked) {
            corruptedRows++;
        }
        denseMotion += rowMotion;
        if (rowMotion >= 120) denseStrongRows++;
    }
    int maxCorrupted = sampledRows / 14;
    if (maxCorrupted < 3) maxCorrupted = 3;
    if (corruptedRows >= maxCorrupted || denseStrongRows < 3 ||
        denseMotion < 500 || 2.0 * (double)denseError / (double)denseMotion > 0.48) {
        ret = -1;
        goto cleanup;
    }

    // Stage 6: min_cut-aware minimum-cost seam placement.
    int minValidCut = min_cut > winner ? min_cut : winner;
    int maxCut = viewBottom < h ? viewBottom : (h - 1);
    int yB_lo = viewTop > (minValidCut - winner) ? viewTop : (minValidCut - winner);
    int yB_hi = maxCut - winner;
    if (yB_lo > yB_hi) { ret = -1; goto cleanup; }

    double mid = 0.5 * (double)(yB_lo + yB_hi);
    double halfSpan = 0.5 * (double)(yB_hi - yB_lo);
    if (halfSpan < 1.0) halfSpan = 1.0;

    int bestYB = yB_lo;
    double bestCost = 1e18;
    for (int yB = yB_lo; yB <= yB_hi; yB++) {
        int yA = yB + winner;
        double cost = 0.0;
        if (rowHasOverlay[yA] || rowHasOverlay[yB]) cost += 10000.0;
        int keptInA = overlayPrefix[yA] - overlayPrefix[viewTop + winner];
        int keptInB = overlayPrefix[viewBottom] - overlayPrefix[yB];
        cost += 20.0 * (double)(keptInA + keptInB);

        const uint8_t *rA = rgbA + (size_t)yA * (size_t)nCols * 3;
        const uint8_t *rB = rgbB + (size_t)yB * (size_t)nCols * 3;
        const uint8_t *rBPrev = yB > 0 ? rgbB + (size_t)(yB - 1) * (size_t)nCols * 3 : NULL;
        int byA = yA / bySize; if (byA >= nBy) byA = nBy - 1;
        int byB = yB / bySize; if (byB >= nBy) byB = nBy - 1;
        double agreeSum = 0.0, gradSum = 0.0;
        int cols = 0;
        for (int k = 0; k < nActive; k++) {
            int c = activeCols[k];
            int bx = c / bxSize; if (bx >= nBx) bx = nBx - 1;
            if (staticBlock[(size_t)byA * nBx + bx] || staticBlock[(size_t)byB * nBx + bx]) {
                continue;
            }
            const uint8_t *pA = rA + (size_t)c * 3;
            const uint8_t *pB = rB + (size_t)c * 3;
            agreeSum += (double)rgba_diff(pA, pB);
            if (rBPrev) gradSum += (double)rgba_diff(pB, rBPrev + (size_t)c * 3);
            cols++;
        }
        if (cols > 0) {
            cost += 2.0 * (agreeSum / (double)cols);
            if (rBPrev) cost += 0.15 * (gradSum / (double)cols);
        }
        double t = ((double)yB - mid) / halfSpan;
        cost += 4.0 * t * t;
        if (cost < bestCost) {
            bestCost = cost;
            bestYB = yB;
        }
    }

    if (seam) *seam = bestYB + winner;
    ret = winner;

cleanup:
    free(rgbA);
    free(rgbB);
    free(rowActive);
    free(rowStaticUI);
    free(activePrefix);
    free(staticUIPrefix);
    free(rawStatic);
    free(staticBlock);
    free(blockZeroChg);
    free(visited);
    free(queue);
    free(rowHasOverlay);
    free(overlayPrefix);
    free(ca);
    free(cb);
    free(cmask);
    free(cscores);
    return ret;
}

int ss_scroll_match(const uint8_t *a,const uint8_t *b,int w,int h,int *seam) {
    return ss_scroll_track(a,b,w,h,0,seam);
}
int ss_shift(const uint8_t *a,const uint8_t *b,int w,int h) {
    return ss_scroll_track(a,b,w,h,0,NULL);
}

typedef struct {
    int best;
    int runner;
    int bx;
    int by;
} SSLocateResult;

typedef struct {
    const uint8_t *bgra;
    int stride;
    const SSProbe *probes;
    const size_t *offsets;
    int count;
    int channel;
    int anchors[3];
    size_t a;
    size_t b;
    size_t c;
    int limit;
    int margin;
    int left;
    int right;
    int top;
    int bottom;
    int strips;
    SSLocateResult results[8];
} SSLocateCtx;

static inline void locate_eval_pixel(const SSLocateCtx *ctx, const uint8_t *base,
                                     int x, int y, SSLocateResult *r) {
    const int count = ctx->count;
    const int limit = ctx->limit;
    const int margin = ctx->margin;
    const size_t *offsets = ctx->offsets;
    const SSProbe *probes = ctx->probes;
    int total = 0, i = 0;
    for (; i < count; i++) {
        const uint8_t *p = base + offsets[i];
        int cost = distance_int(p[2] - probes[i].r) + distance_int(p[1] - probes[i].g)
                 + distance_int(p[0] - probes[i].b);
        total += cost < 180 ? cost : 180;
        if ((i == 1 && total > 240) || (i == 7 && total > 440) ||
            total > limit + margin || total > r->best + margin) break;
    }
    if (i != count) return;
    int distinct = distance_int(x - r->bx) > 4 || distance_int(y - r->by) > 4;
    if (total < r->best) {
        if (distinct) r->runner = r->best;
        r->best = total; r->bx = x; r->by = y;
    } else if (distinct && total < r->runner) {
        r->runner = total;
    }
}

static void locate_strip(const SSLocateCtx *ctx, int y0, int y1, SSLocateResult *r) {
    r->best = ctx->limit + ctx->margin + 1;
    r->runner = r->best;
    r->bx = 0;
    r->by = 0;
    const int left = ctx->left, right = ctx->right;
    const size_t a = ctx->a, b = ctx->b, c = ctx->c;
    const int a0 = ctx->anchors[0], a1 = ctx->anchors[1], a2 = ctx->anchors[2];
#if SS_HAS_NEON
    const uint8x16_t va0 = vdupq_n_u8((uint8_t)a0);
    const uint8x16_t va1 = vdupq_n_u8((uint8_t)a1);
    const uint8x16_t va2 = vdupq_n_u8((uint8_t)a2);
    const uint8x16_t v42 = vdupq_n_u8(42);
    const size_t offA = ctx->offsets[0];
    const size_t offB = ctx->offsets[2];
    const size_t offC = ctx->offsets[4];
    const int ch = ctx->channel;
#endif
    for (int y = y0; y <= y1; y++) {
        const uint8_t *row = ctx->bgra + (size_t)y * ctx->stride;
        int x = left;
#if SS_HAS_NEON
        for (; x + 15 <= right; x += 16) {
            const uint8_t *base = row + 4 * x;
            uint8x16_t pA = vld4q_u8(base + offA).val[ch];
            uint8x16_t pB = vld4q_u8(base + offB).val[ch];
            uint8x16_t pC = vld4q_u8(base + offC).val[ch];
            uint8x16_t mA = vcgtq_u8(vabdq_u8(pA, va0), v42);
            uint8x16_t mB = vcgtq_u8(vabdq_u8(pB, va1), v42);
            uint8x16_t mC = vcgtq_u8(vabdq_u8(pC, va2), v42);
            uint8x16_t skip = vandq_u8(vandq_u8(mA, mB), mC);
            if (vminvq_u8(skip) == 0xffu) continue;
            uint8_t mask[16];
            vst1q_u8(mask, skip);
            for (int lane = 0; lane < 16; lane++) {
                if (mask[lane] == 0) {
                    locate_eval_pixel(ctx, base + 4 * lane, x + lane, y, r);
                }
            }
        }
#endif
        for (; x <= right; x++) {
            const uint8_t *base = row + 4 * x;
            if (distance_int(base[a] - a0) > 42 &&
                distance_int(base[b] - a1) > 42 &&
                distance_int(base[c] - a2) > 42) continue;
            locate_eval_pixel(ctx, base, x, y, r);
        }
    }
}

#if SS_HAS_GCD
static void locate_strip_worker(void *raw, size_t idx) {
    SSLocateCtx *ctx = (SSLocateCtx *)raw;
    int totalRows = ctx->bottom - ctx->top + 1;
    int y0 = ctx->top + (int)((idx * (size_t)totalRows) / (size_t)ctx->strips);
    int y1 = ctx->top + (int)(((idx + 1) * (size_t)totalRows) / (size_t)ctx->strips) - 1;
    if (y0 > y1) {
        ctx->results[idx].best = ctx->limit + ctx->margin + 1;
        ctx->results[idx].runner = ctx->results[idx].best;
        ctx->results[idx].bx = 0;
        ctx->results[idx].by = 0;
        return;
    }
    locate_strip(ctx, y0, y1, &ctx->results[idx]);
}
#endif

static void locate_merge_candidate(int score, int x, int y, SSLocateResult *acc) {
    if (score > acc->runner) return;
    int distinct = distance_int(x - acc->bx) > 4 || distance_int(y - acc->by) > 4;
    if (score < acc->best) {
        if (distinct) acc->runner = acc->best;
        acc->best = score; acc->bx = x; acc->by = y;
    } else if (distinct && score < acc->runner) {
        acc->runner = score;
    }
}

int ss_locate(const uint8_t *bgra, int w, int h, int stride,
              const SSProbe *probes, int count, int pw, int ph,
              int left, int top, int right, int bottom, int *outX, int *outY) {
    if (!bgra || !probes || !outX || !outY || count < 16 || count > 256 ||
        w < 1 || w > 32768 || h < 1 || h > 32768 || stride < 4*w ||
        pw < 1 || ph < 1 || pw > w || ph > h) return 0;
    if (left < 0) left = 0;
    if (top < 0) top = 0;
    if (right > w-pw) right = w-pw;
    if (bottom > h-ph) bottom = h-ph;
    if (left > right || top > bottom) return 0;
    size_t offsets[256];
    for (int i = 0; i < count; i++) {
        if (probes[i].x < 0 || probes[i].x >= pw || probes[i].y < 0 || probes[i].y >= ph)
            return 0;
        offsets[i] = (size_t)probes[i].y * stride + 4 * probes[i].x;
    }
    // Reject uniform desktop areas before the full comparison. Pick the
    // strongest channel of the first high-contrast pair, tolerating two outliers.
    int channel = 0, range = -1;
    int anchors[3] = {0, 0, 0};
    for (int c = 0; c < 3; c++) {
        int colors[4];
        for (int k = 0; k < 4; k++) {
            SSProbe v = probes[k == 3 ? 1 : k*2];
            colors[k] = c == 0 ? v.b : c == 1 ? v.g : v.r;
        }
        int delta = distance_int(colors[0] - colors[3]);
        if (delta > range) {
            range = delta;
            channel = c;
            for (int k = 0; k < 3; k++) anchors[k] = colors[k];
        }
    }
    SSLocateCtx ctx;
    ctx.bgra = bgra;
    ctx.stride = stride;
    ctx.probes = probes;
    ctx.offsets = offsets;
    ctx.count = count;
    ctx.channel = channel;
    ctx.anchors[0] = anchors[0];
    ctx.anchors[1] = anchors[1];
    ctx.anchors[2] = anchors[2];
    ctx.a = offsets[0] + (size_t)channel;
    ctx.b = offsets[2] + (size_t)channel;
    ctx.c = offsets[4] + (size_t)channel;
    ctx.limit = 27 * count;
    ctx.margin = 6 * count;
    ctx.left = left;
    ctx.right = right;
    ctx.top = top;
    ctx.bottom = bottom;
    ctx.strips = 1;

    SSLocateResult merged;
    merged.best = ctx.limit + ctx.margin + 1;
    merged.runner = merged.best;
    merged.bx = 0;
    merged.by = 0;

    size_t area = (size_t)(right - left + 1) * (size_t)(bottom - top + 1);
#if SS_HAS_GCD
    if (area >= 120000 && bottom - top >= 16) {
        ctx.strips = 8;
        dispatch_apply_f(8, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                         &ctx, locate_strip_worker);
        for (int s = 0; s < 8; s++) {
            SSLocateResult r = ctx.results[s];
            if (r.best <= ctx.limit + ctx.margin) {
                locate_merge_candidate(r.best, r.bx, r.by, &merged);
            }
            if (r.runner <= ctx.limit + ctx.margin) {
                locate_merge_candidate(r.runner, r.bx + 8, r.by + 8, &merged);
            }
        }
    } else
#endif
    {
        (void)area;
        locate_strip(&ctx, top, bottom, &merged);
    }
    if (merged.best > ctx.limit) return 0;
    if (merged.runner <= merged.best + ctx.margin) return -1;
    *outX = merged.bx; *outY = merged.by;
    return 1;
}

static int rgb_diff(const uint8_t *p, const uint8_t *q) {
    return distance_int((int)p[0] - (int)q[0])
         + distance_int((int)p[1] - (int)q[1])
         + distance_int((int)p[2] - (int)q[2]);
}

static int cap_rgb_diff(int d) {
    return d <= 9 ? 0 : (d > 249 ? 240 : d - 9);
}

typedef struct {
    int delta;
    double score;
    int informative;
    int64_t denom;
    double good_ratio;
    int64_t strong_err;
    int mismatched_rows;
} SSFineEval;

static void eval_fine_shift(
    const uint8_t *a, int hA, const uint8_t *b, int hB, int w,
    int viewTop, int viewBottom, int sameHeight,
    const uint8_t *staticBlock, int bxSize, int bySize, int nBx, int nBy,
    int marginX, int innerW, int d, int dense, SSFineEval *res
) {
    int ovTop = sameHeight ? viewTop : 0;
    int ovEnd = (sameHeight ? viewBottom : (hB < hA ? hB : hA)) - d;
    if (ovEnd > hB) ovEnd = hB;
    if (ovEnd > hA - d) ovEnd = hA - d;
    int span = ovEnd - ovTop;
    res->delta = d;
    res->score = 1e9;
    res->informative = 0;
    res->denom = 0;
    res->good_ratio = 0.0;
    res->strong_err = 0;
    res->mismatched_rows = 0;
    if (span <= 0) return;

    int maxRows = dense ? 220 : 96;
    int samples = span < maxRows ? span : maxRows;
    int strideX = dense ? 1 : (innerW > 128 ? 2 : 1);
    size_t rowBytes = (size_t)w * 3;
    int64_t totalErr = 0;
    int64_t totalDenom = 0;
    int64_t strongErr = 0;
    int informative = 0;
    int goodRows = 0;
    int mismatchedRows = 0;
    int64_t rowDenomMin = (int64_t)innerW * 2;
    if (strideX > 1) rowDenomMin /= strideX;
    if (rowDenomMin < 64) rowDenomMin = 64;

    for (int i = 0; i < samples; i++) {
        int yB = ovTop + (int)(((int64_t)(2 * i + 1) * span) / (2 * samples));
        int yA = yB + d;
        const uint8_t *rowB = b + (size_t)yB * rowBytes;
        const uint8_t *rowA = a + (size_t)yA * rowBytes;
        const uint8_t *rowA0 = sameHeight ? (a + (size_t)yB * rowBytes) : NULL;
        const uint8_t *rowB1 = sameHeight ? (b + (size_t)yA * rowBytes) : NULL;
        const uint8_t *rowBPrev = (!sameHeight && yB > 0) ? (b + (size_t)(yB - 1) * rowBytes) : NULL;
        const uint8_t *rowAPrev = (!sameHeight && yA > 0) ? (a + (size_t)(yA - 1) * rowBytes) : NULL;
        int byB = 0, byA = 0;
        if (sameHeight && staticBlock) {
            byB = yB / bySize;
            if (byB >= nBy) byB = nBy - 1;
            byA = yA / bySize;
            if (byA >= nBy) byA = nBy - 1;
        }
        int64_t rowErr = 0;
        int64_t rowDenom = 0;
        int rowStrongCount = 0;
        for (int x = marginX; x < w - marginX; x += strideX) {
            if (sameHeight && staticBlock) {
                int bx = x / bxSize;
                if (bx >= nBx) bx = nBx - 1;
                if (staticBlock[(size_t)byB * nBx + bx] || staticBlock[(size_t)byA * nBx + bx]) {
                    continue;
                }
            }
            const uint8_t *pB = rowB + (size_t)x * 3;
            const uint8_t *pA = rowA + (size_t)x * 3;
            int rawDiff = rgb_diff(pB, pA);
            int e = cap_rgb_diff(rawDiff);
            if (dense && rawDiff > 30) {
                strongErr += (int64_t)(rawDiff - 24);
                rowStrongCount++;
            }
            int den = 0;
            if (sameHeight) {
                const uint8_t *pA0 = rowA0 + (size_t)x * 3;
                const uint8_t *pB1 = rowB1 + (size_t)x * 3;
                den = cap_rgb_diff(rgb_diff(pA0, pB)) + cap_rgb_diff(rgb_diff(pA, pB1));
            } else {
                if (x > marginX) {
                    den += cap_rgb_diff(rgb_diff(pB, pB - 3 * strideX))
                         + cap_rgb_diff(rgb_diff(pA, pA - 3 * strideX));
                }
                if (rowBPrev && rowAPrev) {
                    den += cap_rgb_diff(rgb_diff(pB, rowBPrev + (size_t)x * 3))
                         + cap_rgb_diff(rgb_diff(pA, rowAPrev + (size_t)x * 3));
                }
            }
            rowErr += e;
            rowDenom += den;
        }
        totalErr += rowErr;
        totalDenom += rowDenom;
        if (dense && rowStrongCount >= 3) {
            mismatchedRows++;
        }
        if (rowDenom >= rowDenomMin) {
            informative++;
            if (2.0 * (double)rowErr / (double)rowDenom <= 0.48) {
                goodRows++;
            }
        }
    }

    res->informative = informative;
    res->denom = totalDenom;
    res->strong_err = strongErr;
    res->mismatched_rows = mismatchedRows;
    if (informative > 0 && totalDenom > 0) {
        res->score = 2.0 * (double)totalErr / (double)totalDenom;
        res->good_ratio = (double)goodRows / (double)informative;
    }
}

int ss_photo_match(const uint8_t *a, int hA, const uint8_t *b, int hB, int w,
                   SSPhotoMatch *out) {
    if (!a || !b || !out || w < 32 || w > 4096) return -1;
    int hMin = hA < hB ? hA : hB;
    int hMax = hA > hB ? hA : hB;
    if (hMin < 64 || hMax > 32768) return -1;
    if ((size_t)w > SIZE_MAX / 3 / (size_t)hMax) return -1;
    memset(out, 0, sizeof(*out));

    int sameHeight = (hA == hB);
    size_t rowBytes = (size_t)w * 3;
    if (sameHeight && memcmp(a, b, rowBytes * (size_t)hA) == 0) return 0;

    int ret = 0;
    uint8_t *rowActive = NULL;
    uint8_t *rowStaticUI = NULL;
    int *activePrefix = NULL;
    int *staticUIPrefix = NULL;
    uint8_t *rawStatic = NULL;
    uint8_t *staticBlock = NULL;
    uint8_t *blockZeroChg = NULL;
    uint8_t *visited = NULL;
    int *queue = NULL;
    uint8_t *rowHasOverlay = NULL;
    int *overlayPrefix = NULL;
    uint8_t *ca = NULL;
    uint8_t *cb = NULL;
    uint8_t *cmask = NULL;
    double *cscores = NULL;
    int *colXs = NULL;

    int marginX = w / 48;
    if (marginX < 1) marginX = 1;
    int innerW = w - 2 * marginX;
    if (innerW < 8) { ret = -1; goto cleanup; }

    int viewTop = 0;
    int viewBottom = hMin;
    int bxSize = 4, bySize = 4, nBx = 0, nBy = 0;

    if (sameHeight) {
        int h = hA;
        rowActive = calloc((size_t)h, 1);
        rowStaticUI = calloc((size_t)h, 1);
        activePrefix = calloc((size_t)h + 1, sizeof(int));
        staticUIPrefix = calloc((size_t)h + 1, sizeof(int));
        if (!rowActive || !rowStaticUI || !activePrefix || !staticUIPrefix) {
            ret = -1;
            goto cleanup;
        }

        int minChanged = innerW / 40; if (minChanged < 3) minChanged = 3;
        int minStaticTex = innerW / 45; if (minStaticTex < 3) minStaticTex = 3;
        int minMotion = innerW * 2;
        int firstActive = h, lastActive = -1;

        for (int y = 0; y < h; y++) {
            const uint8_t *ra = a + (size_t)y * rowBytes;
            const uint8_t *rb = b + (size_t)y * rowBytes;
            const uint8_t *raPrev = y > 0 ? a + (size_t)(y - 1) * rowBytes : NULL;
            const uint8_t *rbPrev = y > 0 ? b + (size_t)(y - 1) * rowBytes : NULL;
            int changed = 0, staticTex = 0;
            int64_t motion = 0;
            for (int x = marginX; x < w - marginX; x++) {
                const uint8_t *pa = ra + (size_t)x * 3;
                const uint8_t *pb = rb + (size_t)x * 3;
                int d = rgb_diff(pa, pb);
                if (d > 18) changed++;
                motion += cap_rgb_diff(d);
                if (d <= 12) {
                    int tex = 0;
                    if (x > marginX) {
                        int ha = rgb_diff(pa, pa - 3);
                        int hb = rgb_diff(pb, pb - 3);
                        if (ha > tex) tex = ha;
                        if (hb > tex) tex = hb;
                    }
                    if (raPrev && rbPrev) {
                        int va = rgb_diff(pa, raPrev + (size_t)x * 3);
                        int vb = rgb_diff(pb, rbPrev + (size_t)x * 3);
                        if (va > tex) tex = va;
                        if (vb > tex) tex = vb;
                    }
                    if (tex > 24) staticTex++;
                }
            }
            if (changed >= minChanged && motion >= minMotion) {
                rowActive[y] = 1;
                if (y < firstActive) firstActive = y;
                lastActive = y;
            } else if (staticTex >= minStaticTex) {
                rowStaticUI[y] = 1;
            }
        }

        for (int y = 0; y < h; y++) {
            activePrefix[y + 1] = activePrefix[y] + rowActive[y];
            staticUIPrefix[y + 1] = staticUIPrefix[y] + rowStaticUI[y];
        }

        int totalActive = activePrefix[h];
        if (totalActive < 4) { ret = 0; goto cleanup; }

        viewTop = firstActive;
        viewBottom = lastActive + 1;

        int minStretch = h / 28; if (minStretch < 14) minStretch = 14;
        int minUIRows = h / 160; if (minUIRows < 3) minUIRows = 3;
        int maxMinorActive = h / 12; if (maxMinorActive < 16) maxMinorActive = 16;

        // Collect non-active stretches allowing at most 1 isolated active row inside.
        // Only accept stretches anchored in the top system chrome zone so we never
        // jump past scrolling cards when two frames share repeating labels.
        int bestTopEnd = -1;
        int topLimit = (h * 72) / 100;
        int topStartLimit = (h * 11) / 100;
        for (int s = 0; s <= topStartLimit && s < topLimit; ) {
            if (rowActive[s]) { s++; continue; }
            int e = s;
            int bridged = 0;
            while (e < h) {
                if (!rowActive[e]) {
                    e++;
                } else if (!bridged && e > s && e + 1 < h && !rowActive[e + 1]) {
                    bridged = 1;
                    e++;
                } else {
                    break;
                }
            }
            int eClamped = e < topLimit ? e : topLimit;
            if (eClamped - s >= minStretch) {
                int uiRows = staticUIPrefix[eClamped] - staticUIPrefix[s];
                int activeAbove = activePrefix[s];
                int activeBelow = totalActive - activePrefix[eClamped];
                if (uiRows >= minUIRows && activeBelow >= 4 &&
                    activeAbove * 4 < activeBelow && activeAbove < maxMinorActive) {
                    if (eClamped > bestTopEnd) bestTopEnd = eClamped;
                }
            }
            s = e;
        }
        if (bestTopEnd >= 0) {
            int vt = bestTopEnd;
            while (vt < h && !rowActive[vt]) vt++;
            if (vt < h) viewTop = vt;
        }

        int bestBotStart = h + 1;
        int botLimit = (h * 28) / 100;
        int botEndLimit = (h * 89) / 100;
        for (int s = 0; s < h; ) {
            if (rowActive[s]) { s++; continue; }
            int e = s;
            int bridged = 0;
            while (e < h) {
                if (!rowActive[e]) {
                    e++;
                } else if (!bridged && e > s && e + 1 < h && !rowActive[e + 1]) {
                    bridged = 1;
                    e++;
                } else {
                    break;
                }
            }
            int sClamped = s > botLimit ? s : botLimit;
            if (e >= botEndLimit && e > botLimit && e - sClamped >= minStretch) {
                int uiRows = staticUIPrefix[e] - staticUIPrefix[sClamped];
                int activeAbove = activePrefix[sClamped];
                int activeBelow = totalActive - activePrefix[e];
                if (uiRows >= minUIRows && activeAbove >= 4 &&
                    activeBelow * 4 < activeAbove && activeBelow < maxMinorActive) {
                    if (sClamped < bestBotStart) bestBotStart = sClamped;
                }
            }
            s = e;
        }
        if (bestBotStart <= h) {
            int vb = bestBotStart;
            while (vb > viewTop && !rowActive[vb - 1]) vb--;
            viewBottom = vb;
        }

        int viewH = viewBottom - viewTop;
        int minViewH = h / 7; if (minViewH < 36) minViewH = 36;
        if (viewH < minViewH) { ret = 0; goto cleanup; }
        int activeInView = activePrefix[viewBottom] - activePrefix[viewTop];
        if (activeInView < 4) { ret = 0; goto cleanup; }
        int firstInView = viewTop;
        while (firstInView < viewBottom && !rowActive[firstInView]) firstInView++;
        int lastInView = viewBottom - 1;
        while (lastInView >= viewTop && !rowActive[lastInView]) lastInView--;
        int minSpan = viewH / 12; if (minSpan < 12) minSpan = 12;
        if (lastInView - firstInView + 1 < minSpan) { ret = 0; goto cleanup; }

        // Stage 2: 2D static overlay block mask.
        bxSize = w / 48; if (bxSize < 4) bxSize = 4;
        bySize = h / 160; if (bySize < 4) bySize = 4;
        nBx = (w + bxSize - 1) / bxSize;
        nBy = (h + bySize - 1) / bySize;
        size_t nBlocks = (size_t)nBx * (size_t)nBy;

        rawStatic = calloc(nBlocks, 1);
        staticBlock = calloc(nBlocks, 1);
        blockZeroChg = calloc(nBlocks, 1);
        rowHasOverlay = calloc((size_t)h, 1);
        overlayPrefix = calloc((size_t)h + 1, sizeof(int));
        if (!rawStatic || !staticBlock || !blockZeroChg || !rowHasOverlay || !overlayPrefix) {
            ret = -1;
            goto cleanup;
        }

        int vpBlocks = 0;
        int rawStaticCount = 0;
        for (int by = 0; by < nBy; by++) {
            int y0 = by * bySize;
            int y1 = y0 + bySize;
            if (y1 > h) y1 = h;
            if (y1 <= viewTop || y0 >= viewBottom) continue;
            if (y0 < viewTop) y0 = viewTop;
            if (y1 > viewBottom) y1 = viewBottom;
            for (int bx = 0; bx < nBx; bx++) {
                int x0 = bx * bxSize;
                int x1 = x0 + bxSize;
                if (x1 > w) x1 = w;
                int blkTotal = 0, blkChanged = 0, blkStaticTex = 0;
                for (int y = y0; y < y1; y++) {
                    const uint8_t *ra = a + (size_t)y * rowBytes;
                    const uint8_t *rb = b + (size_t)y * rowBytes;
                    const uint8_t *raPrev = y > 0 ? a + (size_t)(y - 1) * rowBytes : NULL;
                    const uint8_t *rbPrev = y > 0 ? b + (size_t)(y - 1) * rowBytes : NULL;
                    for (int x = x0; x < x1; x++) {
                        const uint8_t *pa = ra + (size_t)x * 3;
                        const uint8_t *pb = rb + (size_t)x * 3;
                        int d = rgb_diff(pa, pb);
                        blkTotal++;
                        if (d > 18) blkChanged++;
                        if (d <= 12) {
                            int tex = 0;
                            if (x > 0) {
                                int ha = rgb_diff(pa, pa - 3);
                                int hb = rgb_diff(pb, pb - 3);
                                if (ha > tex) tex = ha;
                                if (hb > tex) tex = hb;
                            }
                            if (raPrev && rbPrev) {
                                int va = rgb_diff(pa, raPrev + (size_t)x * 3);
                                int vb = rgb_diff(pb, rbPrev + (size_t)x * 3);
                                if (va > tex) tex = va;
                                if (vb > tex) tex = vb;
                            }
                            if (tex > 24) blkStaticTex++;
                        }
                    }
                }
                vpBlocks++;
                size_t idx = (size_t)by * nBx + bx;
                if (blkChanged == 0) blockZeroChg[idx] = 1;
                int minBlkTex = blkTotal / 20; if (minBlkTex < 2) minBlkTex = 2;
                if (blkTotal > 0 && blkChanged * 20 <= blkTotal && blkStaticTex >= minBlkTex) {
                    rawStatic[idx] = 1;
                    rawStaticCount++;
                }
            }
        }

        // Interior fill for solid-colored floating button interiors.
        for (int by = 0; by < nBy; by++) {
            int y0 = by * bySize, y1 = y0 + bySize;
            if (y1 > h) y1 = h;
            if (y1 <= viewTop || y0 >= viewBottom) continue;
            for (int bx = 0; bx < nBx; bx++) {
                size_t idx = (size_t)by * nBx + bx;
                staticBlock[idx] = rawStatic[idx];
                if (rawStatic[idx] || !blockZeroChg[idx]) continue;
                int hasL = 0, hasR = 0, hasU = 0, hasD = 0;
                for (int k = 1; k <= 4; k++) {
                    if (bx - k >= 0 && rawStatic[(size_t)by * nBx + (bx - k)]) hasL = 1;
                    if (bx + k < nBx && rawStatic[(size_t)by * nBx + (bx + k)]) hasR = 1;
                    if (by - k >= 0 && rawStatic[(size_t)(by - k) * nBx + bx]) hasU = 1;
                    if (by + k < nBy && rawStatic[(size_t)(by + k) * nBx + bx]) hasD = 1;
                }
                if (hasL && hasR && hasU && hasD) {
                    staticBlock[idx] = 1;
                    rawStaticCount++;
                }
            }
        }

        // Always classify 4-connected static components so repeating card labels
        // aligned at d ≈ k * cardHeight are never mistaken for floating buttons.
        visited = calloc(nBlocks, 1);
        queue = malloc(nBlocks * sizeof(int));
        if (!visited || !queue) { ret = -1; goto cleanup; }
        memset(rawStatic, 0, nBlocks);
        int maxOverlayW = (nBx * 55) / 100;
        int maxOverlayH = (nBy * 28) / 100;
        int maxThinLineW = (nBx * 48) / 100;
        int maxSidebarW = (nBx * 25) / 100;
        int minSidebarH = (nBy * 35) / 100;
        int overlayComponentCount = 0;
        for (int by = 0; by < nBy; by++) {
            for (int bx = 0; bx < nBx; bx++) {
                size_t start = (size_t)by * nBx + bx;
                if (!staticBlock[start] || visited[start]) continue;
                int qHead = 0, qTail = 0;
                queue[qTail++] = (int)start;
                visited[start] = 1;
                int minX = bx, maxX = bx, minY = by, maxY = by;
                while (qHead < qTail) {
                    int cur = queue[qHead++];
                    int cx = cur % nBx, cy = cur / nBx;
                    if (cx < minX) minX = cx;
                    if (cx > maxX) maxX = cx;
                    if (cy < minY) minY = cy;
                    if (cy > maxY) maxY = cy;
                    static const int dx[4] = {-1, 1, 0, 0};
                    static const int dy[4] = {0, 0, -1, 1};
                    for (int dir = 0; dir < 4; dir++) {
                        int nx = cx + dx[dir], ny = cy + dy[dir];
                        if (nx < 0 || nx >= nBx || ny < 0 || ny >= nBy) continue;
                        size_t nIdx = (size_t)ny * nBx + nx;
                        if (staticBlock[nIdx] && !visited[nIdx]) {
                            visited[nIdx] = 1;
                            queue[qTail++] = (int)nIdx;
                        }
                    }
                }
                int compW = maxX - minX + 1;
                int compH = maxY - minY + 1;
                int isSidebar = (compW <= maxSidebarW && compH > minSidebarH);
                int isThinLine = (compH <= 3 && (compW > maxThinLineW || compW > compH * 4));
                int isOverlay = (!isSidebar && compW >= 3 && compH >= 3 && qTail >= 8 &&
                                 compW <= maxOverlayW && compH <= maxOverlayH && !isThinLine);
                if (isSidebar) {
                    // Keep narrow full-height sidebars/scrollbars.
                } else if (isOverlay) {
                    overlayComponentCount++;
                    for (int i = 0; i < qTail; i++) rawStatic[queue[i]] = 1;
                } else {
                    for (int i = 0; i < qTail; i++) staticBlock[queue[i]] = 0;
                }
            }
        }
        // More than 3 compact static spots indicates repeating card labels, not FABs.
        if (overlayComponentCount > 3) {
            for (size_t idx = 0; idx < nBlocks; idx++) {
                if (rawStatic[idx]) staticBlock[idx] = 0;
            }
        }
        (void)rawStaticCount;

        // Shadow dilation by 1 block (4-neighborhood) if masked fraction stays <= 0.45.
        memcpy(rawStatic, staticBlock, nBlocks);
        int dilatedCount = 0;
        for (int by = 0; by < nBy; by++) {
            int y0 = by * bySize, y1 = y0 + bySize;
            if (y1 > h) y1 = h;
            if (y1 <= viewTop || y0 >= viewBottom) continue;
            for (int bx = 0; bx < nBx; bx++) {
                size_t idx = (size_t)by * nBx + bx;
                int m = rawStatic[idx];
                if (!m) {
                    if (bx > 0 && rawStatic[idx - 1]) m = 1;
                    else if (bx + 1 < nBx && rawStatic[idx + 1]) m = 1;
                    else if (by > 0 && rawStatic[idx - nBx]) m = 1;
                    else if (by + 1 < nBy && rawStatic[idx + nBx]) m = 1;
                }
                if (m) dilatedCount++;
            }
        }
        if (vpBlocks > 0 && dilatedCount * 100 <= vpBlocks * 45) {
            for (int by = 0; by < nBy; by++) {
                int y0 = by * bySize, y1 = y0 + bySize;
                if (y1 > h) y1 = h;
                if (y1 <= viewTop || y0 >= viewBottom) continue;
                for (int bx = 0; bx < nBx; bx++) {
                    size_t idx = (size_t)by * nBx + bx;
                    if (rawStatic[idx]) continue;
                    if ((bx > 0 && rawStatic[idx - 1]) ||
                        (bx + 1 < nBx && rawStatic[idx + 1]) ||
                        (by > 0 && rawStatic[idx - nBx]) ||
                        (by + 1 < nBy && rawStatic[idx + nBx])) {
                        staticBlock[idx] = 1;
                    }
                }
            }
        }

        // Build rowHasOverlay[y] ignoring full-height sidebar columns.
        int vpByStart = viewTop / bySize;
        int vpByEnd = (viewBottom + bySize - 1) / bySize;
        if (vpByEnd > nBy) vpByEnd = nBy;
        int vpByCount = vpByEnd - vpByStart;
        for (int bx = 0; bx < nBx; bx++) {
            int colMasked = 0;
            for (int by = vpByStart; by < vpByEnd; by++) {
                if (staticBlock[(size_t)by * nBx + bx]) colMasked++;
            }
            // Ignore columns that stay masked across >= 80% of viewport height (sidebars/scrollbars).
            if (vpByCount > 0 && colMasked * 5 >= vpByCount * 4) continue;
            for (int by = vpByStart; by < vpByEnd; by++) {
                if (!staticBlock[(size_t)by * nBx + bx]) continue;
                int y0 = by * bySize;
                int y1 = y0 + bySize;
                if (y0 < viewTop) y0 = viewTop;
                if (y1 > viewBottom) y1 = viewBottom;
                for (int y = y0; y < y1; y++) rowHasOverlay[y] = 1;
            }
        }
        for (int y = 0; y < h; y++) {
            overlayPrefix[y + 1] = overlayPrefix[y] + rowHasOverlay[y];
        }
    }

    // Stage 3: Coarse box-averaged multi-peak search.
    int viewH = viewBottom - viewTop;
    int minOvA = viewH / 9;
    int minOvB = hMin / 18;
    int minOv = minOvA < minOvB ? minOvA : minOvB;
    if (minOv < 48) minOv = 48;
    int dMin = viewH / 150;
    if (dMin < 1) dMin = 1;
    int dMax = sameHeight ? (viewH - minOv) : (hA - minOv);
    if (dMax < dMin) { ret = 0; goto cleanup; }

    int scaleY = hMin / 480;
    if (scaleY < 1) scaleY = 1;
    int nCols = innerW < 96 ? innerW : 96;
    int hAc = (hA + scaleY - 1) / scaleY;
    int hBc = (hB + scaleY - 1) / scaleY;
    int minOvC = minOv / scaleY;
    if (minOvC < 4) minOvC = 4;

    colXs = malloc((size_t)nCols * sizeof(int));
    ca = calloc((size_t)hAc * nCols * 3, 1);
    cb = calloc((size_t)hBc * nCols * 3, 1);
    cmask = calloc((size_t)(hAc > hBc ? hAc : hBc) * nCols, 1);
    cscores = malloc((size_t)(hAc + 1) * sizeof(double));
    if (!colXs || !ca || !cb || !cmask || !cscores) { ret = -1; goto cleanup; }

    for (int c = 0; c < nCols; c++) {
        colXs[c] = marginX + (int)(((int64_t)(2 * c + 1) * innerW) / (2 * nCols));
    }

    for (int yc = 0; yc < hAc; yc++) {
        int y0 = yc * scaleY;
        int y1 = y0 + scaleY;
        if (y1 > hA) y1 = hA;
        int cnt = y1 - y0;
        for (int c = 0; c < nCols; c++) {
            int x = colXs[c];
            int sr = 0, sg = 0, sb = 0;
            int masked = 0;
            for (int y = y0; y < y1; y++) {
                const uint8_t *p = a + (size_t)y * rowBytes + (size_t)x * 3;
                sr += p[0]; sg += p[1]; sb += p[2];
                if (sameHeight && staticBlock) {
                    int by = y / bySize; if (by >= nBy) by = nBy - 1;
                    int bx = x / bxSize; if (bx >= nBx) bx = nBx - 1;
                    if (staticBlock[(size_t)by * nBx + bx]) masked = 1;
                }
            }
            size_t pos = (size_t)yc * nCols + c;
            ca[pos * 3] = (uint8_t)(sr / cnt);
            ca[pos * 3 + 1] = (uint8_t)(sg / cnt);
            ca[pos * 3 + 2] = (uint8_t)(sb / cnt);
            if (masked) cmask[pos] = 1;
        }
    }
    for (int yc = 0; yc < hBc; yc++) {
        int y0 = yc * scaleY;
        int y1 = y0 + scaleY;
        if (y1 > hB) y1 = hB;
        int cnt = y1 - y0;
        for (int c = 0; c < nCols; c++) {
            int x = colXs[c];
            int sr = 0, sg = 0, sb = 0;
            for (int y = y0; y < y1; y++) {
                const uint8_t *p = b + (size_t)y * rowBytes + (size_t)x * 3;
                sr += p[0]; sg += p[1]; sb += p[2];
            }
            size_t pos = (size_t)yc * nCols + c;
            cb[pos * 3] = (uint8_t)(sr / cnt);
            cb[pos * 3 + 1] = (uint8_t)(sg / cnt);
            cb[pos * 3 + 2] = (uint8_t)(sb / cnt);
        }
    }

    int yStartC = sameHeight ? (viewTop / scaleY) : 0;
    int yEndC = sameHeight ? ((viewBottom + scaleY - 1) / scaleY) : hBc;
    if (yEndC > hBc) yEndC = hBc;
    int dMinC = dMin / scaleY;
    int dMaxC = (dMax + scaleY - 1) / scaleY;
    if (dMaxC > hAc - 1) dMaxC = hAc - 1;
    for (int i = 0; i <= hAc; i++) cscores[i] = 1e9;

    for (int dc = dMinC; dc <= dMaxC; dc++) {
        int ovLenC = sameHeight
            ? (yEndC - yStartC - dc)
            : ((hBc < hAc - dc) ? hBc : (hAc - dc));
        if (ovLenC < minOvC) break;
        if (yStartC + ovLenC + dc > hAc) ovLenC = hAc - dc - yStartC;
        if (ovLenC < minOvC) break;

        int samples = ovLenC < 160 ? ovLenC : 160;
        int64_t error = 0, denom = 0;
        int informative = 0;
        for (int i = 0; i < samples; i++) {
            int yc = yStartC + (int)(((int64_t)(2 * i + 1) * ovLenC) / (2 * samples));
            int yca = yc + dc;
            int64_t rDen = 0;
            const uint8_t *rb = cb + (size_t)yc * nCols * 3;
            const uint8_t *ra = ca + (size_t)yca * nCols * 3;
            const uint8_t *ra0 = ca + (size_t)yc * nCols * 3;
            const uint8_t *rb1 = sameHeight ? (cb + (size_t)yca * nCols * 3) : NULL;
            const uint8_t *mb = cmask + (size_t)yc * nCols;
            const uint8_t *ma = cmask + (size_t)yca * nCols;
            for (int c = 0; c < nCols; c++) {
                if (sameHeight && (mb[c] || ma[c])) continue;
                const uint8_t *pB = rb + c * 3;
                const uint8_t *pA = ra + c * 3;
                error += cap_rgb_diff(rgb_diff(pB, pA));
                int den = 0;
                if (sameHeight) {
                    den = cap_rgb_diff(rgb_diff(ra0 + c * 3, pB))
                        + cap_rgb_diff(rgb_diff(pA, rb1 + c * 3));
                } else if (c > 0) {
                    den = cap_rgb_diff(rgb_diff(pB, pB - 3))
                        + cap_rgb_diff(rgb_diff(pA, pA - 3));
                }
                rDen += den;
            }
            denom += rDen;
            if (rDen >= 48) informative++;
        }
        if (informative >= 3 && denom >= 300) {
            cscores[dc] = 2.0 * (double)error / (double)denom;
        }
    }

    // Greedy NMS peak extraction (up to K=12).
    enum { MAX_PEAKS = 12 };
    int peaksC[MAX_PEAKS];
    int nPeaks = 0;
    int hMinC = hAc < hBc ? hAc : hBc;
    int sepC = hMinC / 80;
    if (sepC < 3) sepC = 3;

    for (int k = 0; k < MAX_PEAKS; k++) {
        double bestS = 0.60;
        int bestDC = -1;
        for (int dc = dMinC; dc <= dMaxC; dc++) {
            if (cscores[dc] >= bestS) continue;
            int tooClose = 0;
            for (int j = 0; j < nPeaks; j++) {
                if (distance_int(dc - peaksC[j]) < sepC) { tooClose = 1; break; }
            }
            if (!tooClose) {
                bestS = cscores[dc];
                bestDC = dc;
            }
        }
        if (bestDC < 0) break;
        peaksC[nPeaks++] = bestDC;
    }

    if (nPeaks == 0) { ret = 0; goto cleanup; }

    // Stage 4: Fine native-pixel refinement and dense verification.
    SSFineEval refined[MAX_PEAKS];
    for (int k = 0; k < nPeaks; k++) {
        int lo = peaksC[k] * scaleY - scaleY - 2;
        int hi = peaksC[k] * scaleY + scaleY + 2;
        if (lo < dMin) lo = dMin;
        if (hi > dMax) hi = dMax;
        SSFineEval bestEval;
        bestEval.delta = lo;
        bestEval.score = 1e9;
        bestEval.informative = 0;
        bestEval.denom = 0;
        bestEval.good_ratio = 0.0;
        bestEval.strong_err = 0;
        bestEval.mismatched_rows = 0;
        for (int d = lo; d <= hi; d++) {
            SSFineEval cur;
            eval_fine_shift(a, hA, b, hB, w, viewTop, viewBottom, sameHeight,
                            staticBlock, bxSize, bySize, nBx, nBy,
                            marginX, innerW, d, 0, &cur);
            if (cur.informative >= 3 && cur.denom >= 300 && cur.score < bestEval.score) {
                bestEval = cur;
            }
        }
        // Dense verification for the refined candidate.
        eval_fine_shift(a, hA, b, hB, w, viewTop, viewBottom, sameHeight,
                        staticBlock, bxSize, bySize, nBx, nBy,
                        marginX, innerW, bestEval.delta, 1, &refined[k]);
    }

    // Sort refined peaks ascending by score.
    for (int i = 0; i < nPeaks; i++) {
        for (int j = i + 1; j < nPeaks; j++) {
            if (refined[j].score < refined[i].score) {
                SSFineEval tmp = refined[i];
                refined[i] = refined[j];
                refined[j] = tmp;
            }
        }
    }

    // Deduplicate refined peaks within sepF pixels.
    int sepF = hMin / 100;
    if (sepF < 6) sepF = 6;
    SSFineEval uniquePeaks[MAX_PEAKS];
    int nUnique = 0;
    for (int i = 0; i < nPeaks; i++) {
        int close = 0;
        for (int j = 0; j < nUnique; j++) {
            if (distance_int(refined[i].delta - uniquePeaks[j].delta) < sepF) {
                close = 1;
                break;
            }
        }
        if (!close) uniquePeaks[nUnique++] = refined[i];
    }

    SSFineEval best = uniquePeaks[0];
    double s1 = best.score;
    double s2 = (nUnique > 1) ? uniquePeaks[1].score : 1e9;
    int64_t strongErr1 = best.strong_err;
    int64_t strongErr2 = (nUnique > 1) ? uniquePeaks[1].strong_err : 0;
    int mismatch1 = best.mismatched_rows;
    int mismatch2 = (nUnique > 1) ? uniquePeaks[1].mismatched_rows : 0;

    double minGoodRatio = (s1 <= 0.05) ? 0.78 : 0.85;
    int qualityOK = (best.informative >= 4 && best.denom >= 600 &&
                     s1 <= 0.14 && best.good_ratio >= minGoodRatio);
    if (!qualityOK) { ret = 0; goto cleanup; }

    int uniqueOK = (s2 - s1 >= 0.08) ||
                   (s1 <= 0.045 && s2 >= s1 * 3.0 && s2 - s1 >= 0.015) ||
                   (s1 <= 0.015 && s2 >= s1 * 3.0 + 0.004 &&
                    mismatch2 >= mismatch1 + 2 &&
                    strongErr2 >= strongErr1 * 4 + 2400);
    if (!uniqueOK) { ret = -1; goto cleanup; }

    // Stage 5: Intelligent seam placement.
    int d = best.delta;
    int ovTop = sameHeight ? viewTop : 0;
    int ovBot = (sameHeight ? viewBottom : (hB < hA ? hB : hA)) - d - 1;
    if (ovBot > hB - 1) ovBot = hB - 1;
    if (ovBot > hA - 1 - d) ovBot = hA - 1 - d;
    if (ovBot < ovTop) { ret = 0; goto cleanup; }

    int strideSeam = innerW / 96;
    if (strideSeam < 1) strideSeam = 1;
    double mid = 0.5 * (double)(ovTop + ovBot);
    double halfSpan = 0.5 * (double)(ovBot - ovTop);
    if (halfSpan < 1.0) halfSpan = 1.0;

    int bestYB = ovTop;
    double bestCost = 1e18;
    for (int yB = ovTop; yB <= ovBot; yB++) {
        int yA = yB + d;
        double cost = 0.0;
        if (sameHeight && rowHasOverlay && overlayPrefix) {
            if (rowHasOverlay[yA] || rowHasOverlay[yB]) cost += 10000.0;
            int keptInA = overlayPrefix[yA] - overlayPrefix[ovTop + d];
            int keptInB = overlayPrefix[ovBot + 1] - overlayPrefix[yB];
            cost += 20.0 * (double)(keptInA + keptInB);
        }
        const uint8_t *rA = a + (size_t)yA * rowBytes;
        const uint8_t *rB = b + (size_t)yB * rowBytes;
        const uint8_t *rBPrev = yB > 0 ? b + (size_t)(yB - 1) * rowBytes : NULL;
        int byA = 0, byB = 0;
        if (sameHeight && staticBlock) {
            byA = yA / bySize; if (byA >= nBy) byA = nBy - 1;
            byB = yB / bySize; if (byB >= nBy) byB = nBy - 1;
        }
        double agreeSum = 0.0, gradSum = 0.0;
        int cols = 0;
        for (int x = marginX; x < w - marginX; x += strideSeam) {
            if (sameHeight && staticBlock) {
                int bx = x / bxSize; if (bx >= nBx) bx = nBx - 1;
                if (staticBlock[(size_t)byA * nBx + bx] || staticBlock[(size_t)byB * nBx + bx]) {
                    continue;
                }
            }
            const uint8_t *pA = rA + (size_t)x * 3;
            const uint8_t *pB = rB + (size_t)x * 3;
            agreeSum += (double)rgb_diff(pA, pB);
            if (rBPrev) gradSum += (double)rgb_diff(pB, rBPrev + (size_t)x * 3);
            cols++;
        }
        if (cols > 0) {
            cost += 2.0 * (agreeSum / (double)cols);
            if (rBPrev) cost += 0.15 * (gradSum / (double)cols);
        }
        double t = ((double)yB - mid) / halfSpan;
        cost += 4.0 * t * t;
        if (cost < bestCost) {
            bestCost = cost;
            bestYB = yB;
        }
    }

    out->delta = d;
    out->head = bestYB;
    out->tail = hA - (bestYB + d);
    out->min_head = ovTop;
    out->max_head = ovBot;
    out->score = s1;
    ret = 1;

cleanup:
    free(rowActive);
    free(rowStaticUI);
    free(activePrefix);
    free(staticUIPrefix);
    free(rawStatic);
    free(staticBlock);
    free(blockZeroChg);
    free(visited);
    free(queue);
    free(rowHasOverlay);
    free(overlayPrefix);
    free(ca);
    free(cb);
    free(cmask);
    free(cscores);
    free(colXs);
    return ret;
}
