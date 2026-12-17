from pathlib import Path
s=Path('dav1d-1.5.4/src/lf_apply_tmpl.c').read_text()
s=s.replace('void bytefn(dav1d_loopfilter_sbrow_cols)', '''
extern int av1_filter_possible(void *cookie, const Dav1dPicture *p);
extern int av1_filter_metal(void *cookie,const Dav1dPicture *p, const void *mask,int maskstep,
        const void *level,int levelstep, const void *lut,int sby,int h4,const void *uv);
static int metal_y(const Dav1dFrameContext *f) {
    return BITDEPTH==16 && f->seq_hdr->sb128 && f->cur.p.bpc==10 &&
        f->cur.p.layout==DAV1D_PIXEL_LAYOUT_I420 &&
        !f->frame_hdr->super_res.enabled && f->cur.p.w%128==0 &&
        av1_filter_possible(f->c->allocator.cookie,&f->cur);
}

void bytefn(dav1d_loopfilter_sbrow_cols)''')
s=s.replace('    for (uv_off = 0, have_left = 0, x = 0;', '    if(metal_y(f))return;\n    for (uv_off = 0, have_left = 0, x = 0;')
s=s.replace('    for (ptr = p[0], have_left = 0, x = 0;', '    if(!metal_y(f)) for (ptr = p[0], have_left = 0, x = 0;')
s=s.replace('    for (ptr = p[0], x = 0;', '''    if(metal_y(f)){
        // Dispatch both passes in row order. Preserve scalar path if no GPU work has run.
        const uint8_t (*uv)[4]=(f->frame_hdr->loopfilter.level_u || f->frame_hdr->loopfilter.level_v) ?
            f->lf.level+f->b4_stride*sby*16 : NULL;
        if(!av1_filter_metal(f->c->allocator.cookie,&f->cur,lflvl,sizeof(Av1Filter),
                level_ptr,(int)f->b4_stride,&f->lf.lim_lut,sby,endy4,uv)) {
            for(x=0;x<f->sb128w;x++){
                if(uv)filter_plane_cols_uv(f,x>0,uv+16*x,f->b4_stride,lflvl[x].filter_uv[0],
                    p[1]+64*x,p[2]+64*x,f->cur.stride[1],16,0,uv_endy4,1);
                filter_plane_cols_y(f,x>0,level_ptr+32*x,f->b4_stride,lflvl[x].filter_y[0],
                    p[0]+128*x,f->cur.stride[0],32,0,endy4);
            }
        }else return;
    }
    for (ptr = p[0], x = 0;''')
Path('dav1d-1.5.4/src/lf_apply_tmpl.c').write_text(s)
