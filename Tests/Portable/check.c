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
    puts("PASS 10000 redactions, bounds, 97 offsets, fixed bars, invalid and ambiguous matches");
}
