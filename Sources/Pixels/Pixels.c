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
    static const int rgb[4][3]={{3,0,14},{0,0,0},{-14,4,16},{15,0,-18}};
    if(palette<0||palette>3||(light!=0&&light!=1)) return 0;
    if(!p||w<1||h<1||x<0||y<0||width<1||height<1||width>w-x||height>h-y||
       (size_t)w>SIZE_MAX/4/(size_t)h||mode<0||mode>4||step<1||step>128) return 0;
    for(int j=0;j<height;j++) {
        uint8_t *dst=p+4*((size_t)(j+y)*w+x);
        for(int i=0;i<width;i++,dst+=4) {
            int t=0;
            switch(mode) {
                case 0:t=tone(i/step,j/step,seed);break;
                case 1:t=smooth(i,j,step*3,seed)+tone(i,j,seed)/9;break;
                case 2:t=0;break;
                case 3:t=tone(i,j,seed);break;
                case 4:t=(((unsigned)i+(unsigned)j)%(unsigned)step<(unsigned)step/2)?12:44;break;
            }
            int base=light?235-t:30+t;
            for(int k=0;k<3;k++) dst[k]=(uint8_t)(base+rgb[palette][k]);
            dst[3]=255;
        }
    }
    return 1;
}
// Match central content. Deliberately reject blank/repeating or unstable overlaps.
int ss_shift(const uint8_t *a,const uint8_t *b,int w,int h) {
    if(!a||!b||w<32||h<64||w>32768||h>32768) return -1;
    int trim=h/10,limit=h*6/10, winner=-1;
    double best=1e9,second=1e9;
    for(int d=0;d<=limit;d++) {
        int n=0, contrast=0; long error=0;
        int span=h-2*trim-d;
        for(int r=0;r<64;r++) {
            int y=trim+r*span/64;
            for(int c=0;c<48;c++) {
                int x=(int)((c+0.5)*w/48.0);
                size_t off=4*((size_t)y*w+x);
                for(int channel=0;channel<3;channel++) {
                    int q=b[off+channel];
                    error+=distance_int(q-a[off+(size_t)4*w*d+channel]);
                    contrast+=distance_int(q-b[off+4*w+channel])>10;
                    n++;
                }
            }
            if(error>n*14 && r>=15) break;
        }
        double score=(double)error/n;
        if(d==0&&score<0.12) return 0;
        if(contrast<20 || score>10) continue;
        if(score<best) { second=best; best=score; winner=d; }
        else if(score<second) second=score;
    }
    return best<=4.0 && second-best>0.32 ? winner : -1;
}
