"""Compares copies made by CalibrationTests with their original: VMAF, and every measure that was considered for the app.

Usage: measure.py <original> <copy>...   One line of JSON for each copy.
"""
import json, os, subprocess as sp, sys
import numpy as np

def probe(p, what):
    return sp.run(['ffprobe','-v','error','-select_streams','v','-show_entries',what,'-of','csv=p=0',p],capture_output=True,text=True).stdout.split()
def vmaf(copy, ref, w, h, model, log):
    r=sp.run(['ffmpeg','-v','error','-nostdin','-y','-i',copy,'-i',ref,'-lavfi',f"[0:v]scale={w}:{h}:flags=bicubic,settb=1/1000,setpts=N[a];[1:v]scale={w}:{h}:flags=bicubic,settb=1/1000,setpts=N[b];[a][b]libvmaf=model='{model}':n_threads=4:n_subsample=6:log_fmt=json:log_path={log}",'-f','null','-'],capture_output=True,text=True)
    if r.returncode: raise Exception(r.stderr[-400:])
    return [round(x['metrics']['vmaf'],2) for x in json.load(open(log))['frames']]
def frames(p,w,h,every):
    q=sp.Popen(['ffmpeg','-v','error','-nostdin','-i',p,'-vf',f"select='not(mod(n,{every}))',scale={w}:{h}:flags=bilinear,format=gray",'-fps_mode','passthrough','-f','rawvideo','-'],stdout=sp.PIPE)
    while True:
        b=q.stdout.read(w*h)
        if len(b)<w*h: break
        yield np.frombuffer(b,np.uint8).reshape(h,w).astype(np.float32)
    q.wait()
def down(x,k):
    if k==1: return x
    h,w=x.shape; h//=k; w//=k; return x[:h*k,:w*k].reshape(h,k,w,k).mean((1,3))
def blocks(x):
    h,w=x.shape; s=x[:h//4*4,:w//4*4].reshape(h//4,4,w//4,4).sum((1,3)); return s[:-1,:-1]+s[1:,:-1]+s[:-1,1:]+s[1:,1:]
def feats(a,b):
    out={}
    for name,t in (('1080',1080),('540',540),('270',270)):
        k=max(1,round(min(a.shape)/t)); x,y=down(a,k),down(b,k); n=64
        sx,sy=blocks(x)/n,blocks(y)/n; vx=np.maximum(0,blocks(x*x)/n-sx*sx); vy=np.maximum(0,blocks(y*y)/n-sy*sy); c=blocks(x*y)/n-sx*sy
        ss=(2*sx*sy+6.5025)*(2*c+58.5225)/((sx*sx+sy*sy+6.5025)*(vx+vy+58.5225))
        cs=(2*c+58.5225)/(vx+vy+58.5225)
        g=np.maximum(0,c/(vx+1e-3)); g=np.where(vx<1e-2,0,g); sv=np.maximum(1e-3,vy-g*c)
        vif=np.log2(1+g*g*vx/(sv+2)).sum()/max(1e-6,np.log2(1+vx/2).sum())
        out['ssim'+name]=float(ss.mean()); out['low'+name]=float(np.percentile(ss,5)); out['cs'+name]=float(cs.mean()); out['vif'+name]=float(vif)
        out['det'+name]=float(np.minimum(vy,vx).sum()/max(1e-6,vx.sum())); out['psnr'+name]=float(10*np.log10(65025/max(1e-3,((x-y)**2).mean())))
    return out

orig=sys.argv[1]; w,h=map(int,probe(orig,'stream=width,height')[0].split(',')[:2]); big=min(w,h)>1500
ref=list(frames(orig,w,h,6))
for copy in sys.argv[2:]:
    log=copy+'.json'; fs=[feats(a,b) for a,b in zip(ref,frames(copy,w,h,6))]
    kinds=probe(copy,'frame=pkt_size,pict_type')
    print(json.dumps(dict(
        copy=os.path.basename(copy), size=os.path.getsize(copy)/os.path.getsize(orig),
        vmaf=vmaf(copy,orig,w,h,'version='+('vmaf_4k_v0.6.1' if big else 'vmaf_v0.6.1'),log),
        phone=vmaf(copy,orig,*((w//2,h//2) if big else (w,h)),r'version=vmaf_v0.6.1\\:enable_transform=true',log),
        frames=kinds[:40], f={k:[round(x[k],5) for x in fs] for k in fs[0]})),flush=True)
