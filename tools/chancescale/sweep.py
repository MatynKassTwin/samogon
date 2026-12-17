import subprocess, re, sys, statistics, json
CL="C:/Users/matve/AppData/Local/Temp/claude/s/202407324452/scratchpad/chancelm"
base=["python","tools/chancescale/test_gpu.py","--chancelm",CL+"/src","--model",CL+"/tools/framegen/chancescale_game.npz","--dxc","C:/VulkanSDK/1.4.363.0/Bin/dxc.exe","--h","360","--w","640","--bench","100"]
def run(args, reps=3):
    ms=[];wall=[];per=[];diff=None;ok=None
    for _ in range(reps):
        r=subprocess.run(base+args,capture_output=True,text=True)
        o=r.stdout+r.stderr
        m=re.search(r"mean abs diff ([\d.]+)",o)
        if not m: return {"err":o[-400:]}
        diff=float(m.group(1)); ok="PASS" in o
        t=re.search(r"total ([\d.]+)",o); ms.append(float(t.group(1)))
        wall.append(float(re.search(r"per frame \(3 passes\): ([\d.]+)",o).group(1)))
        per.append([float(v) for v in re.findall(r"(?:CSBase|CSGrad|CSApply) ([\d.]+)",o)])
    med=[statistics.median(c) for c in zip(*per)]
    return {"gpu_ms":statistics.median(ms),"wall_ms":statistics.median(wall),"passes":med,"diff":diff,"pass":ok}
variants=json.loads(sys.argv[1])
for name,args in variants:
    print(name, run(args), flush=True)
