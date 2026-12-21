#include "Pixels.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#define W 96
#define H 160
static unsigned char a[W*H*4*2],b[W*H*4],control[W*H*4];
int main(void){
    for(int mode=0;mode<5;mode++){
        for(int k=0;k<2000;k++){
            memset(b,177,sizeof b);
            for(int j=3;j<39;j++)for(int i=4;i<92;i++){
                unsigned value=(k+1u)*2654435761u+(unsigned)i*j;
                memcpy(b+4*(j*W+i),&value,4);
            }
            assert(ss_fill(b,W,H,4,3,88,36,mode,11,243,0));
            if(!k)memcpy(control,b,sizeof b);
            assert(!memcmp(b,control,sizeof b));
            assert(b[4*(38*W+91)+3]==255 && b[4*(39*W+91)]==177);
        }
    }
    assert(!ss_fill(b,W,H,-1,0,80,36,2,11,8,0));
    assert(!ss_fill(b,W,H,0,0,W+1,H,2,11,8,0));
    assert(ss_fill(b,W,H,0,0,W,H,4,128,8,1));
    unsigned state=489;
    for(size_t k=0;k<sizeof a;k++){state=state*1664525u+1013904223u; a[k]=state>>24;}
    for(int d=0;d<=96;d++) {
        int cut=-1;
        assert(ss_scroll_match(a,a+4*W*d,W,H,&cut)==d);
        if(d) assert(cut>=d && cut<H);
    }
    assert(ss_scroll_match(NULL,b,W,H,NULL)==-1);
    assert(ss_scroll_match(a,b,W,63,NULL)==-1);
    // Narrow controls may change without scrolling the page.
    memcpy(b,a,sizeof b);
    for(int y=50;y<94;y++)memset(b+(y*W+W-3)*4,0,3*4);
    assert(ss_shift(a,b,W,H)==0);
    assert(ss_shift(a,a+4*W*111,W,H)==-1);
    memcpy(b,a+4*W*50,sizeof b);
    memset(b,0,4*W*14);memset(b+4*W*146,0,4*W*14);
    assert(ss_shift(a,b,W,H)==50);
    // Repeating pattern: several offsets are exact matches, refuse to guess.
    for(int y=0;y<2*H;y++)memset(a+4*W*y,(y%12)*21,4*W);
    assert(ss_shift(a,a+4*W*5,W,H)==-1);
    memset(a,0,sizeof a); memset(b,255,sizeof b);
    assert(ss_shift(a,b,W,H)==-1);

    // Upgraded ss_scroll_track tests: smooth Retina gradients/headings (NMS),
    // large sticky header + animated tab spinner + bottom bar + FAB, and min_cut.
    {
        enum { SW = 200, SH = 400, SDOC_H = 1200 };
        static unsigned char sdoc[SW * SDOC_H * 4];
        static unsigned char sa[SW * SH * 4];
        static unsigned char sb[SW * SH * 4];
        // 1. Smooth anti-aliased Retina-like gradient & varied colored cards (d +/- 1 close to d).
        for (int y = 0; y < SDOC_H; y++) {
            int band = y / 56;
            for (int x = 0; x < SW; x++) {
                unsigned char *p = sdoc + (size_t)(y * SW + x) * 4;
                int baseR = (int)(120 + 90 * ((band * 37) % 11) / 10);
                int baseG = (int)(100 + 110 * ((band * 53 + x / 40) % 9) / 8);
                int baseB = (int)(110 + 100 * ((band * 19) % 7) / 6);
                int ramp = (y % 56) * 2;
                p[0] = (unsigned char)((baseR + ramp) & 255);
                p[1] = (unsigned char)((baseG + ramp / 2) & 255);
                p[2] = (unsigned char)((baseB + (56 - (y % 56))) & 255);
                p[3] = 255;
            }
        }
        int cut = -1;
        assert(ss_scroll_track(sdoc, sdoc + (size_t)84 * SW * 4, SW, SH, 0, &cut) == 84);
        assert(cut >= 84 && cut < SH);

        // 2. Large sticky top header (40%) + dynamic tab spinner (top 4%) + sticky bottom bar (12%) + FAB.
        int topHeader = (SH * 40) / 100; // 160
        int botBar = (SH * 12) / 100;    // 48
        int delta = 72;
        memcpy(sa, sdoc, sizeof sa);
        memcpy(sb, sdoc + (size_t)delta * SW * 4, sizeof sb);
        for (int y = 0; y < topHeader; y++) {
            for (int x = 0; x < SW; x++) {
                unsigned char v = (unsigned char)((x * 13 + y * 29) & 255);
                unsigned char *q1 = sa + (size_t)(y * SW + x) * 4;
                unsigned char *q2 = sb + (size_t)(y * SW + x) * 4;
                q1[0] = q2[0] = v;
                q1[1] = q2[1] = (unsigned char)(v ^ 0x5A);
                q1[2] = q2[2] = (unsigned char)(255 - v);
                q1[3] = q2[3] = 255;
            }
        }
        // Dynamic tab spinner in top 4%.
        for (int y = 3; y < 14; y++) {
            for (int x = 14; x < 54; x++) {
                unsigned char *q1 = sa + (size_t)(y * SW + x) * 4;
                unsigned char *q2 = sb + (size_t)(y * SW + x) * 4;
                q1[0] = 20; q1[1] = 20; q1[2] = 20;
                q2[0] = 235; q2[1] = 40; q2[2] = 40;
            }
        }
        // Sticky bottom bar (12%).
        for (int y = SH - botBar; y < SH; y++) {
            for (int x = 0; x < SW; x++) {
                unsigned char v = (unsigned char)((x * 7 + y * 19) & 255);
                unsigned char *q1 = sa + (size_t)(y * SW + x) * 4;
                unsigned char *q2 = sb + (size_t)(y * SW + x) * 4;
                q1[0] = q2[0] = v;
                q1[1] = q2[1] = v;
                q1[2] = q2[2] = (unsigned char)(v ^ 0x33);
                q1[3] = q2[3] = 255;
            }
        }
        // Floating button (FAB) inside scrollable region.
        int fabX0 = 144, fabX1 = 182, fabY0 = 296, fabY1 = 334;
        for (int y = fabY0; y < fabY1; y++) {
            for (int x = fabX0; x < fabX1; x++) {
                unsigned char *q1 = sa + (size_t)(y * SW + x) * 4;
                unsigned char *q2 = sb + (size_t)(y * SW + x) * 4;
                unsigned char v = (unsigned char)((x + y) & 1 ? 245 : 30);
                q1[0] = q2[0] = 230; q1[1] = q2[1] = v; q1[2] = q2[2] = 45;
            }
        }
        cut = -1;
        assert(ss_scroll_track(sa, sb, SW, SH, 0, &cut) == delta);
        assert(cut - delta >= topHeader);
        assert(cut <= SH - botBar);
        assert(cut <= fabY0 || cut - delta >= fabY1);

        // 3. min_cut progressive seam constraint.
        cut = -1;
        assert(ss_scroll_track(sdoc, sdoc + (size_t)30 * SW * 4, SW, SH, 320, &cut) == 30);
        assert(cut >= 320 && cut < SH);
    }
    // Two identical patches in a padded BGRA frame must not select one arbitrarily.
    SSProbe probes[16];
    uint8_t pixels[32*8*4];
    memset(pixels, 255, sizeof pixels);
    for (int i = 0; i < 16; i++) {
        probes[i] = (SSProbe){i%4, i/4, 128, (uint8_t)(i*8), 42};
        uint8_t *p = pixels + (32*(2+i/4) + 6+i%4)*4;
        p[0]=42; p[1]=(uint8_t)(i*8); p[2]=128;
    }
    int x=0,y=0;
    assert(ss_locate(pixels,26,8,128,probes,16,4,4,-1,-1,30,8,&x,&y)==1);
    assert(x==6 && y==2);
    for(int i=2;i<6;i++) memcpy(pixels+128*i+80,pixels+128*i+24,16);
    assert(ss_locate(pixels,26,8,128,probes,16,4,4,0,0,26,8,&x,&y)==-1);
    assert(!ss_locate(pixels,26,8,88,probes,16,4,4,0,0,26,8,&x,&y));
    probes[15].x=4;
    assert(!ss_locate(pixels,26,8,128,probes,16,4,4,0,0,26,8,&x,&y));

    // Photo stitching tests (ss_photo_match) on RGB888 buffers.
    {
        enum { PW = 160, PH = 400, DOC_H = 1200, PHB = 280 };
        static unsigned char doc[PW * DOC_H * 3];
        static unsigned char pa[PW * PH * 3];
        static unsigned char pb[PW * PH * 3];
        unsigned s = 12345u;
        for (int y = 0; y < DOC_H; y++) {
            for (int x = 0; x < PW; x++) {
                s = s * 1664525u + 1013904223u;
                unsigned char *p = doc + (y * PW + x) * 3;
                p[0] = (unsigned char)(s >> 24);
                p[1] = (unsigned char)(s >> 16);
                p[2] = (unsigned char)(s >> 8);
            }
        }
        SSPhotoMatch m;
        // 1. Large fixed top header (42%) + changing status bar (top 3%) + fixed bottom bar (10%).
        int topHeader = (PH * 42) / 100;   // 168
        int botBar = (PH * 10) / 100;      // 40
        int delta = 95;
        memcpy(pa, doc, sizeof pa);
        memcpy(pb, doc + (size_t)delta * PW * 3, sizeof pb);
        for (int y = 0; y < topHeader; y++) {
            for (int x = 0; x < PW; x++) {
                unsigned char v = (unsigned char)((x * 13 + y * 29) & 255);
                unsigned char *q1 = pa + (y * PW + x) * 3;
                unsigned char *q2 = pb + (y * PW + x) * 3;
                q1[0] = q2[0] = v;
                q1[1] = q2[1] = (unsigned char)(v ^ 0x5A);
                q1[2] = q2[2] = (unsigned char)(255 - v);
            }
        }
        // Changing clock/status bar rows at top 3%.
        for (int y = 2; y < 12; y++) {
            for (int x = 10; x < 60; x++) {
                pa[(y * PW + x) * 3 + 0] = 20;
                pa[(y * PW + x) * 3 + 1] = 20;
                pa[(y * PW + x) * 3 + 2] = 20;
                pb[(y * PW + x) * 3 + 0] = 240;
                pb[(y * PW + x) * 3 + 1] = 10;
                pb[(y * PW + x) * 3 + 2] = 10;
            }
        }
        // Fixed bottom bar (10%).
        for (int y = PH - botBar; y < PH; y++) {
            for (int x = 0; x < PW; x++) {
                unsigned char v = (unsigned char)((x * 7 + y * 17) & 255);
                unsigned char *q1 = pa + (y * PW + x) * 3;
                unsigned char *q2 = pb + (y * PW + x) * 3;
                q1[0] = q2[0] = v;
                q1[1] = q2[1] = v;
                q1[2] = q2[2] = (unsigned char)(v ^ 0x33);
            }
        }
        assert(ss_photo_match(pa, PH, pb, PH, PW, &m) == 1);
        assert(m.delta == delta);
        assert(m.head >= topHeader);
        assert(m.tail >= botBar);
        assert(m.head + m.delta + m.tail == PH);

        // 2. Floating button inside scrollable area -> exact delta and clean seam outside button.
        int fDelta = 120;
        memcpy(pa, doc, sizeof pa);
        memcpy(pb, doc + (size_t)fDelta * PW * 3, sizeof pb);
        int fabX0 = 112, fabX1 = 148, fabY0 = 310, fabY1 = 346;
        for (int y = fabY0; y < fabY1; y++) {
            for (int x = fabX0; x < fabX1; x++) {
                unsigned char *q1 = pa + (y * PW + x) * 3;
                unsigned char *q2 = pb + (y * PW + x) * 3;
                unsigned char v = (unsigned char)((x + y) & 1 ? 250 : 20);
                q1[0] = q2[0] = 230;
                q1[1] = q2[1] = v;
                q1[2] = q2[2] = 40;
            }
        }
        assert(ss_photo_match(pa, PH, pb, PH, PW, &m) == 1);
        assert(m.delta == fDelta);
        // Cut in A should be above the FAB (<= fabY0) so FAB only appears once (in B).
        assert(m.head + m.delta <= fabY0 || m.head >= fabY1);

        // 3. Periodic repeating stripes -> return -1 (refuse to guess).
        for (int y = 0; y < PH; y++) {
            unsigned char v = (unsigned char)((y % 16) * 15);
            memset(pa + y * PW * 3, v, PW * 3);
            memset(pb + y * PW * 3, (unsigned char)(((y + 4) % 16) * 15), PW * 3);
        }
        assert(ss_photo_match(pa, PH, pb, PH, PW, &m) == -1);

        // 4. Unrelated / solid frames -> return 0.
        memset(pa, 30, sizeof pa);
        memset(pb, 220, sizeof pb);
        assert(ss_photo_match(pa, PH, pb, PH, PW, &m) == 0);

        // 5. Different heights (hA != hB) -> exact delta.
        int dDiff = 140;
        memcpy(pa, doc, sizeof pa);
        memcpy(pb, doc + (size_t)dDiff * PW * 3, (size_t)PHB * PW * 3);
        assert(ss_photo_match(pa, PH, pb, PHB, PW, &m) == 1);
        assert(m.delta == dDiff);
        assert(m.head + m.delta + m.tail == PH);
        assert(ss_photo_match(NULL, PH, pb, PH, PW, &m) == -1);
    }
    puts("PASS 10000 redactions, bounds, 97 offsets, fixed bars, photo stitching, invalid and ambiguous matches");
}
