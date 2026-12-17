#include <stdlib.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>
#include <assert.h>
#include "Pixels.h"
static double ms(void) {struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t);return 1000.*t.tv_sec+t.tv_nsec/1e6;}
int main(void) {
 const int w=1920,h=1080,n=12;
 uint8_t *a=malloc((size_t)4*w*h*2);
 assert(a);
 for(int m=0;m<5;m++) {
   double t=ms();
   for(int i=0;i<n;i++) assert(ss_fill_palette(a,w,h,0,0,w,h,m,12,222+i,0,0));
   printf("Mode %d mean %.2f ms at 1920 x 1080 (%d passes)\n",m,(ms()-t)/n,n);
 }
 uint32_t state=973903;
 for(int x=0;x<w*h*8;x++){state=state*1664525+1013904223;a[x]=state>>24;}
 double t=ms();
 for(int i=0;i<n;i++) assert(ss_shift(a,a+(330+i)*4*w,w,h)==330+i);
 printf("Matching mean %.2f ms at 1920 x 1080 (%d pairs, synthetic RGBA)\n",(ms()-t)/n,n);
 free(a);
}
