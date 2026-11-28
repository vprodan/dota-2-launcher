#!/usr/bin/env python3
"""The tier table (src/invoker-tier.txt): learn it from Steam's Linux pipeline list, or convert an older scratch table.

Maintainers only; users never run this (the table ships in the app). docs/MAINTAINING.md, "Relearning the tier table",
has the whole route. Nothing here reads the game or starts it. The list and everything made from it except the table
stay private (.local/results/, git-ignored): the table holds shader family names, static value names and dynamic flag names,
nothing else.

  tier-table.py pairs <out-pairs.txt>        < `experiments/bin/fozjoin dump <steam_pipeline_cache.foz> 6`
      the list's shader pairs (vertex, pixel Fossilize module hash; "-" for none), with the links of pipeline
      libraries resolved through their parts
  tier-table.py learn --list <pairs.txt> --level <dump prefix> <module-hashes.txt> [--level ...] [--build N] [--date D]
      [--keep-own <old table>] > src/invoker-tier.txt
      one --level per shader quality level (0 and 1): `fozsynth derive ... --spv <dir> --tier-dump <prefix>
      --module-hashes <file>` writes both inputs; rows seen at any level are pooled
  tier-table.py convert <scratch-table.txt> [--build N] [--date D] [--keep-own <old table>] > src/invoker-tier.txt
      the research session's scratch syntax ("a" / "b" rows with .vcs file names, 2026-11-26) in the shipped format

Row rule (what the app matches, src/invoker-rules.h): a derived shader pair whose two modules' Fossilize hashes are a
pair of the list gives one `static` row (the static configuration of both stages) and one `flags` row (the dynamic
flags of both stages, under the vertex shader's family). A module that several configurations share is described by
the smallest of them as (file name, static text, flag text), as the scratch tool did; the app accepts a pipeline when
any configuration matches, which keeps at least this tier. --keep-own carries the rows of an earlier table that were
learned from the project's own Mac answer keys (marked by a "# own answer keys:" line before each).
"""
import re
import sys

FORMAT = "# dota-2-launcher tier tables 1"


def shader(filename):
    """hero_vulkan_50_vs.vcs -> ("hero", "vs"); None for a file that is not a vertex or pixel shader."""
    m = re.match(r"^(.*?)(?:_vulkan_\d+)?_(vs|ps)\.vcs$", filename)
    if not m:
        return None
    family = filename[: filename.rfind("_vulkan_")] if "_vulkan_" in filename else m.group(1)
    return family, m.group(2)


def canon(tokens, statics):
    """Sorted tokens, zeros dropped (absent = 0), "=1" dropped for statics; "-" for none (as invoker-rules.h)."""
    out = []
    for t in tokens:
        t = t.strip()
        if not t or t == "-":
            continue
        k, _, v = t.partition("=")
        v = v or "1"
        if v == "0":
            continue
        out.append(k if statics and v == "1" else (k + "=" + v))
    out = sorted(set(out))
    return ",".join(out) if out else "-"


def static_row(vfile, vstat, pfile, pstat):
    v, p = shader(vfile), shader(pfile)
    if not v or not p:
        return None
    return "static\t%s %s\t%s\t%s %s\t%s" % (v[0], v[1], canon(vstat.split(","), True), p[0], p[1], canon(pstat.split(","), True))


def flags_row(family, vdyn, pdyn):
    return "flags\t%s\t%s\t%s" % (family, canon(vdyn.split(","), False), canon(pdyn.split(","), False))


OWN = "# own answer keys:"


def own_rows(path):
    """Rows of an earlier table marked as learned from our own answer keys (a "# own answer keys: why" line right
    before the row): {row: comment}. The list cannot hold them (for example a Mac-only static such as S_MOLTEN_VK)."""
    out, note = {}, None
    for l in open(path):
        l = l.rstrip("\n")
        if l.startswith(OWN):
            note = l
        elif note and l and not l.startswith("#"):
            out[l] = note
            note = None
    return out


def write(static, flags, source, build, date, levels, own=None):
    own = own or {}
    for r in own:
        (static if r.startswith("static\t") else flags).add(r)
    out = sys.stdout
    out.write(FORMAT + "\n")
    out.write("# learned from: list <manifest id> (Steam's Linux pipeline list for Dota, %s), against the derived sets of Dota "
              "build %s at shader quality %s, pooled\n" % (date, build, levels))
    out.write("# rows: static %d, flags %d\n" % (len(static), len(flags)))
    out.write("# static <tab> <vertex family> vs <tab> <statics> <tab> <pixel family> ps <tab> <statics>\n")
    out.write("# flags <tab> <vertex family> <tab> <vertex flags> <tab> <pixel flags>\n")
    out.write("# \"-\" is none; a value that is absent is 0; statics without \"=n\" are 1. %s. Regenerate with "
              "experiments/invoker/tier-table.py (docs/MAINTAINING.md).\n" % source)
    if own:
        out.write("# rows after a \"%s\" line are not from the list but from the project's Mac answer keys (%d)\n" % (OWN, len(own)))
    for r in sorted(static) + sorted(flags):
        if r in own:
            out.write(own[r] + "\n")
        out.write(r + "\n")


def args_value(argv, name, default):
    if name in argv:
        i = argv.index(name)
        v = argv[i + 1]
        del argv[i: i + 2]
        return v
    return default


def cmd_pairs(argv):
    # one dump line per graphics record: "<hash> <tab> <JSON>"; a pipeline-library link ("libraries":[...]) takes
    # its stages from its parts (records with the graphics-pipeline-library flag 1000320002)
    rx = re.compile(r'\{[^{}]*"module":"([0-9a-f]{16})"[^{}]*\}')
    rl = re.compile(r'"libraries":\[([^\]]*)\]')
    part, links, pairs = {}, [], set()
    for line in sys.stdin:
        h, v, p = line[:16], "-", "-"
        for m in rx.finditer(line):
            if '"stage":16' in m.group(0):
                p = m.group(1)
            else:
                v = m.group(1)
        m = rl.search(line)
        if m:
            links.append((v, p, m.group(1).replace('"', "").split(",")))
        else:
            pairs.add((v, p))
            if "1000320002" in line:
                part[h] = (v, p)
    for v, p, libs in links:
        for x in libs:
            r = part.get(x)
            if r:
                v = r[0] if r[0] != "-" else v
                p = r[1] if r[1] != "-" else p
        pairs.add((v, p))
    with open(argv[0], "w") as f:
        f.write("".join("%s %s\n" % x for x in sorted(pairs)))
    print("%d pairs, %d links, %d parts" % (len(pairs), len(links), len(part)), file=sys.stderr)


def cmd_learn(argv):
    build = args_value(argv, "--build", "?")
    date = args_value(argv, "--date", "?")
    listfile = args_value(argv, "--list", None)
    keep = args_value(argv, "--keep-own", None)
    levels = []
    while "--level" in argv:
        i = argv.index("--level")
        levels.append((argv[i + 1], argv[i + 2]))
        del argv[i: i + 3]
    if not listfile or not levels or argv:
        sys.exit("usage: tier-table.py learn --list <pairs.txt> --level <dump prefix> <module-hashes.txt> [--level ...]")
    listed = set(tuple(l.split()) for l in open(listfile) if l.strip())
    static, flags = set(), set()
    for prefix, hashes in levels:
        fh = dict(l.split() for l in open(hashes) if l.strip())
        smallest = {}
        for l in open(prefix + ".modules"):
            sha, fname, st, dyn = l.rstrip("\n").split("\t")
            # the scratch tool's order: file name, then the static and flag texts with a comma after every token
            key = (fname, "".join(t + "," for t in st.split(",") if t and t != "-"), "".join(t + "," for t in dyn.split(",") if t and t != "-"))
            if sha not in smallest or key < smallest[sha]:
                smallest[sha] = key
        for l in open(prefix + ".pairs"):
            v, p, _n = l.rstrip("\n").split("\t")
            if p == "-" or v not in smallest or p not in smallest:
                continue
            if (fh.get(v, "?"), fh.get(p, "?")) not in listed:
                continue
            mv, mp = smallest[v], smallest[p]
            r = static_row(mv[0], mv[1], mp[0], mp[1])
            if r:
                static.add(r)
                flags.add(flags_row(shader(mv[0])[0], mv[2], mp[2]))
    write(static, flags, "Learned by tier-table.py learn", build, date, " and ".join(str(i) for i in range(len(levels))),
          own_rows(keep) if keep else None)


def cmd_convert(argv):
    build = args_value(argv, "--build", "6988")
    date = args_value(argv, "--date", "2026-11-26")
    keep = args_value(argv, "--keep-own", None)
    static, flags = set(), set()
    for l in open(argv[0]):
        f = l.rstrip("\n").split("\t")
        if f[0] == "a" and len(f) == 5:
            r = static_row(f[1], f[2], f[3], f[4])
            if r:
                static.add(r)
        elif f[0] == "b" and len(f) == 4:
            flags.add(flags_row(f[1], f[2], f[3]))
    write(static, flags, "Converted from the research session's scratch table", build, date, "0 and 1", own_rows(keep) if keep else None)


if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] not in ("pairs", "learn", "convert"):
        sys.exit(__doc__)
    {"pairs": cmd_pairs, "learn": cmd_learn, "convert": cmd_convert}[sys.argv[1]](sys.argv[2:])
