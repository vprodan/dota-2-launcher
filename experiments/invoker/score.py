#!/usr/bin/env python3
"""Coverage of a derived Invoker set against capture answer keys, by the exact Metal-state key (experiments only).

  src/bin/fozsynth derive <export> <table> <dir> --quality 0 --dump-text - 2>/dev/null \
    | experiments/invoker/score.py <bindings.tsv> <capture.foz>...      (WHY=1: why the last key's misses miss)

Key: vs and ps SPIR-V, depth test/write/compare, vertex attributes and bindings, colour formats, depth format, blend per target, topology
class (strip and list give the same Metal pipeline). bindings.tsv is the shader lister's (VCS_MODE=shaders,
VCS_MODULES=none): it names each SPIR-V's family. Needs src/bin/fozmodules and experiments/bin/fozjoin (`make experiments`).
"""
# (key and scoring below)
import sys, json, subprocess, collections
def key(p, modsha):
    m = {s["stage"]: modsha(s["module"]) for s in p["stages"]}
    if 1 not in m: return None
    vi = p.get("vertexInputState") or {}
    pn = next((x for x in (p.get("pNext") or []) if x.get("sType") == 1000044002), {})
    bl = tuple((a["blendEnable"], a["srcColorBlendFactor"], a["dstColorBlendFactor"], a["colorBlendOp"], a["srcAlphaBlendFactor"], a["dstAlphaBlendFactor"], a["alphaBlendOp"], a["colorWriteMask"]) if a["blendEnable"] else (0, a["colorWriteMask"]) for a in (p.get("colorBlendState") or {}).get("attachments", []))
    ds = p.get("depthStencilState") or {}
    dst = (ds.get("depthTestEnable", 0), ds.get("depthWriteEnable", 0), ds.get("depthCompareOp", 3) if ds.get("depthTestEnable") else 0)
    return (m[1], m.get(16), dst, tuple(sorted((a["location"], a["binding"], a["format"], a["offset"]) for a in vi.get("attributes", []))),
            tuple(sorted((b["binding"], b["stride"], b["inputRate"]) for b in vi.get("bindings", []))),
            tuple(pn.get("colorAttachmentFormats", [])), pn.get("depthAttachmentFormat", 0), bl, {0: 0, 1: 1, 2: 1}.get(p["inputAssemblyState"]["topology"], 3))
fam = {}
for line in open(sys.argv[1]):  # bindings.tsv: sha -> family
    r = line.split("\t")
    if len(r) > 3: fam.setdefault(r[3], r[0].split("/")[-1].split("_vulkan")[0])
D = set()
for line in sys.stdin:
    h, _, js = line.partition("\t")
    if not js.startswith("{"): continue
    k = key(json.loads(js), lambda s: s[1:])
    if k: D.add(k)
print("derived keys", len(D))
for c in sys.argv[2:]:
    mods = {}
    for line in subprocess.run(["src/bin/fozmodules", c], capture_output=True, text=True).stdout.splitlines():
        p = line.split("\t")
        if len(p) >= 3 and not line.startswith("#"): mods[p[2]] = p[0]
    ks = set()
    for line in subprocess.run(["experiments/bin/fozjoin", "dump", c, "6"], capture_output=True, text=True).stdout.splitlines():
        h, _, js = line.partition("\t")
        k = key(json.loads(js)["graphicsPipelines"][h], mods.get)
        if k: ks.add(k)
    miss = collections.Counter(fam.get(k[1], "?") for k in ks if k not in D)
    print(f"{c.split('/')[-2][:40]:40} {sum(k in D for k in ks)}/{len(ks)} missed: {dict(miss.most_common(8))}")
if len(sys.argv) > 2 and __import__("os").environ.get("WHY"):
    byvp = collections.defaultdict(list)
    for k in D: byvp[(k[0], k[1])].append(k)
    names = ["vs", "ps", "depthstate", "attrs", "binds", "fmts", "depth", "blend", "topo"]
    why = collections.Counter(); ex = {}
    c = sys.argv[-1]
    mods = {}
    for line in subprocess.run(["src/bin/fozmodules", c], capture_output=True, text=True).stdout.splitlines():
        p = line.split("\t")
        if len(p) >= 3 and not line.startswith("#"): mods[p[2]] = p[0]
    for line in subprocess.run(["experiments/bin/fozjoin", "dump", c, "6"], capture_output=True, text=True).stdout.splitlines():
        h, _, js = line.partition("\t")
        k = key(json.loads(js)["graphicsPipelines"][h], mods.get)
        if not k or k in D: continue
        f = fam.get(k[1], "?"); cands = byvp.get((k[0], k[1]), [])
        if not cands: why[(f, "no vs+ps pair")] += 1; continue
        best = min(cands, key=lambda d: sum(a != b for a, b in zip(d, k)))
        diff = tuple(names[i] for i in range(9) if best[i] != k[i])
        why[(f, diff)] += 1; ex.setdefault((f, diff), (k, best))
    for (f, d), n in why.most_common(20): print(n, f, d)
    for (f, d), (k, b) in list(ex.items())[:6]:
        print("EX", f, d); [print("   want", names[i], k[i], "| got", b[i]) for i in range(2, 9) if k[i] != b[i]]
