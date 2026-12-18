#include "Pixels.h"
#include <stddef.h>

static int distance_int(int x) { return x<0?-x:x; }
static uint32_t mix(uint32_t v) {
    v ^= v>>16; v *= 0x7feb352du; v ^= v>>15; v *= 0x846ca68bu;
    return v ^ (v>>16);
}
static int tone(int i,int j,uint32_t s) {
    return (int)(mix((uint32_t)i*0x9e3779b9u ^ (uint32_t)j*0x85ebca6bu ^ s) & 63u);
}
static int smooth(int x,int y,int k,uint32_t s) {
    int i=x/k,j=y/k,u=x%k,v=y%k;
    int a=tone(i,j,s)*(k-u)+tone(i+1,j,s)*u;
    int b=tone(i,j+1,s)*(k-u)+tone(i+1,j+1,s)*u;
    return (a*(k-v)+b*v)/(k*k);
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

int ss_fill_tones(uint8_t *p,int w,int h,int x,int y,int width,int height,
                  int mode,int step,uint32_t seed,uint32_t low,uint32_t mid,uint32_t high) {
    if(!p||w<1||h<1||x<0||y<0||width<1||height<1||width>w-x||height>h-y||
       (size_t)w>SIZE_MAX/4/(size_t)h||mode<0||mode>4||step<1||step>128) return 0;
    uint8_t ramp[64][3];
    for(int n=0;n<64;n++) {
        uint32_t a=n<32?low:mid, b=n<32?mid:high;
        int m=n<32?32:31, weight=n<32?n:n-32;
        for(int k=0;k<3;k++) {
            int shift=16-k*8;
            ramp[n][k]=(uint8_t)((((a>>shift)&255u)*(m-weight)+((b>>shift)&255u)*weight)/m);
        }
    }
    for(int j=0;j<height;j++) {
        uint8_t *dst=p+4*((size_t)(j+y)*w+x);
        for(int i=0;i<width;i++,dst+=4) {
            int t=0;
            switch(mode) {
                case 0:{
                    int u=i/step,v=j/step;
                    // Neighbouring tiles share a coarse tone, with independently varied facets.
                    t=(3*tone(u,v,seed)+tone(u/2,v/2,seed^0x983baf71u))/4;
                    break;
                }
                case 1:t=(smooth(i,j,step*3,seed)*9+tone(i,j,seed))/10;break;
                case 2:t=32;break;
                case 3:t=11+tone(i,j,seed)*2/3;break;
                case 4:t=(((unsigned)i+(unsigned)j)%(unsigned)step<(unsigned)step/2)?12:44;break;
            }
            for(int k=0;k<3;k++) dst[k]=ramp[t][k];
            dst[3]=255;
        }
    }
    return 1;
}
// Sample both frames, disregarding pinned chrome at the top and bottom.
// A duplicate must be identical (not merely have similar blank samples).
static int same_row(const uint8_t *a,const uint8_t *b,int w) {
    for(int x=0;x<w*4;x++) if(a[x]!=b[x]) return 0;
    return 1;
}
int ss_shift(const uint8_t *a,const uint8_t *b,int w,int h) {
    if(!a||!b||w<32||h<64||w>32768||h>32768) return -1;
    size_t stride=(size_t)w*4;
    int first=0, last=h;
    while(first<h && same_row(a+stride*first,b+stride*first,w)) first++;
    if(first==h) return 0;
    while(last>first && same_row(a+stride*(last-1),b+stride*(last-1),w)) last--;
    int trim=h/10, maxTrim=h/4;
    int top=first>maxTrim?maxTrim:first, bottom=h-last>maxTrim?maxTrim:h-last;
    if(top<trim) top=trim;
    if(bottom<trim) bottom=trim;
    int limit=h*6/10, winner=-1;
    double best=1e9,second=1e9;
    // Include zero as a competing hypothesis, never as an accepted displacement.
    for(int d=0;d<=limit;d++) {
        int span=h-top-bottom-d;
        if(span<h/7) break;
        int n=0,contrast=0;
        int64_t error=0;
        int rows=span<96?span:96;
        for(int r=0;r<rows;r++) {
            int y=top+r*span/rows;
            for(int c=0;c<72;c++) {
                int x=((2*c+1)*w)/144;
                size_t off=stride*y+4*x;
                for(int channel=0;channel<3;channel++) {
                    int q=b[off+channel];
                    error+=distance_int(q-a[off+stride*d+channel]);
                    contrast+=distance_int(q-b[off+stride+channel])>10;
                    n++;
                }
            }
            if(error>n*16 && r>=15) break;
        }
        double score=(double)error/n;
        if(contrast<24 || score>10) continue;
        if(score<best) { second=best; best=score; winner=d; }
        else if(score<second) second=score;
    }
    if(winner<=0 || best>3.5 || second-best<=0.32) return -1;
    // Independent dense verification around the actual seam rejects transient
    // layouts and changes missed by the sparse search.
    int cut=(h+winner)/2;
    int margin=h/20;
    if(cut+margin>h-bottom || cut-winner-margin<top) return -1;
    int64_t count=0, error=0, changed=0;
    for(int y=cut-margin;y<cut+margin;y++) {
        for(int x=0;x<w;x+=w>1800?3:1) {
            size_t off=stride*y+4*x;
            for(int channel=0;channel<3;channel++) {
                int e=distance_int(a[off+channel]-b[off-stride*winner+channel]);
                error+=e;
                changed+=(e>32);
                count++;
            }
        }
    }
    return error<=count*3 && changed*50<=count ? winner : -1;
}
