// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include "TV101OpenH264.h"
#include <stdbool.h>
// Read-only diagnostic for Annex B 8-bit progressive 4:2:0 I/P pictures.
// First slice's initial luma QP only. Unsupported or incomplete -> -1.
// No compressed or decoded data persists, no status reaches the decoder.
typedef struct {
    bool sps,pps,cabac,delta,weighted,redundant;
    unsigned sid,pid,frameBits,pocBits,refs;
    int base;
} TV139Quality;
typedef struct { unsigned char b[192]; unsigned at,n; bool bad; } TV139Bits;
static inline unsigned tv139Bits(TV139Bits *r,unsigned k) {
    if (r->bad || k>24 || r->at+k>r->n*8) {r->bad=true;return 0;}
    unsigned v=0;
    while (k--) { unsigned i=r->at++; v=v*2+((r->b[i/8]>>(7-i%8))&1u); }
    return v;
}
static inline unsigned tv139UE(TV139Bits *r) {
    unsigned z=0;
    while (!tv139Bits(r,1)) if (r->bad || ++z>20) {r->bad=true;return 0;}
    return (1u<<z)-1+tv139Bits(r,z);
}
static inline int tv139SE(TV139Bits *r) {
    unsigned n=tv139UE(r);
    return n&1 ? (int)((n+1)/2) : -(int)(n/2);
}
static inline int tv139Unit(TV139Quality *q,const uint8_t *nal,size_t len) {
    if (!nal || !len || (nal[0]&128)) return -1;
    const unsigned type=nal[0]&31;
    if (type==7) memset(q,0,sizeof(*q));
    if (type==8) q->pps=false;
    if (type!=7 && type!=8 && type!=1 && type!=5) return -1;
    TV139Bits r={0};
    unsigned zeros=0;
    for(size_t i=1;i<len && r.n<sizeof(r.b);i++){
        if (zeros==2 && nal[i]==3) {
            if (i+1>=len || nal[i+1]>3) return -1;
            zeros=0; continue;
        }
        zeros=nal[i]?0:zeros+1;
        r.b[r.n++]=nal[i];
    }
    if (type==7) {
        unsigned profile=tv139Bits(&r,8);
        tv139Bits(&r,16);
        q->sid=tv139UE(&r);
        if (profile==100) {
            if (tv139UE(&r)!=1 || tv139UE(&r) || tv139UE(&r) || tv139Bits(&r,2)) return -1;
        } else if (profile!=66 && profile!=77) return -1;
        q->frameBits=4+tv139UE(&r);
        unsigned poc=tv139UE(&r);
        if (poc==0) q->pocBits=4+tv139UE(&r);
        else if (poc!=2) return -1;
        tv139UE(&r);tv139Bits(&r,1);tv139UE(&r);tv139UE(&r);
        if (!tv139Bits(&r,1) || r.bad || q->sid>31 || q->frameBits>16 || q->pocBits>16) return -1;
        q->sps=true;
        return -1;
    }
    if (!q->sps) return -1;
    if (type==8) {
        q->pid=tv139UE(&r);
        if (tv139UE(&r)!=q->sid || q->pid>255) return -1;
        q->cabac=tv139Bits(&r,1);
        q->delta=tv139Bits(&r,1);
        if (tv139UE(&r)) return -1;
        q->refs=tv139UE(&r)+1; tv139UE(&r);
        if (q->refs>32) return -1;
        q->weighted=tv139Bits(&r,1); tv139Bits(&r,2);
        q->base=26+tv139SE(&r);
        tv139SE(&r);tv139SE(&r);tv139Bits(&r,2);
        q->redundant=tv139Bits(&r,1);
        q->pps=!r.bad && q->base>=0 && q->base<=51;
        return -1;
    }
    if (!q->pps || tv139UE(&r)!=0) return -1;
    unsigned slice=tv139UE(&r);
    if (slice>9 || tv139UE(&r)!=q->pid) return -1;
    bool intra=slice%5==2;
    if (!intra && (slice%5 || type==5)) return -1;
    tv139Bits(&r,q->frameBits);
    if (type==5) tv139UE(&r);
    if (q->pocBits) {
        tv139Bits(&r,q->pocBits);
        if (q->delta) tv139SE(&r);
    }
    if (q->redundant) tv139UE(&r);
    if (!intra) {
        const unsigned refs=tv139Bits(&r,1) ? 1+tv139UE(&r) : q->refs;
        if (refs>32) return -1;
        if (tv139Bits(&r,1)) {
            unsigned i=0;
            for (;i<32;++i) {
                unsigned id=tv139UE(&r);
                if (id==3) break;
                if (id>3 || r.bad) return -1;
                tv139UE(&r);
            }
            if (i==32) return -1;
        }
        if (q->weighted) {
            if (tv139UE(&r)>7 || tv139UE(&r)>7) return -1;
            for (unsigned i=0;i<refs;++i) {
                if (tv139Bits(&r,1)) { tv139SE(&r);tv139SE(&r); }
                if (tv139Bits(&r,1)) for(unsigned c=0;c<4;++c) tv139SE(&r);
                if (r.bad) return -1;
            }
        }
    }
    if ((nal[0]>>5)&3) {
        if (type==5) tv139Bits(&r,2);
        else if (tv139Bits(&r,1)) {
            unsigned i=0;
            for (;i<32;++i) {
                unsigned op=tv139UE(&r);
                if (!op) break;
                if (op>6 || r.bad) return -1;
                if (op!=5) tv139UE(&r);
                if (op==3) tv139UE(&r);
            }
            if (i==32) return -1;
        }
    }
    if (q->cabac && !intra && tv139UE(&r)>2) return -1;
    const int qp=q->base+tv139SE(&r);
    return r.bad || qp<0 || qp>51 ? -1 : qp;
}
// Feed on decoder configuration, and on the short measurement burst only.
static inline int tv139ReadQP(TV139Quality *q,const uint8_t *data,size_t n) {
    if (!data || !n || n>TV101_MAX_AU) return -1;
    size_t at=0,len=0;
    if (n>4096) n=4096;
    const uint8_t *nal=NULL;
    for (unsigned i=0;i<12 && tv101ReadNAL(data,n,&at,&nal,&len)==1;++i) {
        const unsigned t=nal[0]&31;
        int qp=tv139Unit(q,nal,len);
        if (t==1 || t==5) return qp;
        if (t!=6 && t!=7 && t!=8 && t!=9 && t!=12) return -1;
    }
    return -1;
}
