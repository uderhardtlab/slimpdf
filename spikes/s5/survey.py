"""Spike S5, step 1: what is in the index of a real deck?
usage: survey.py <folder that holds Index/>"""
import collections, sys
from iwa2 import read_index, fields, get, first

recs = read_index(sys.argv[1])
print("records:", len(recs), "archives:", len({r.ident for r in recs}))
by_type = collections.Counter(r.type for r in recs)
print("types:", sorted(by_type.items()))
print("records with data refs:", sum(1 for r in recs if r.datarefs))
print("types that carry data refs:", sorted(collections.Counter(r.type for r in recs if r.datarefs).items()))
print("secondary messages (index>0):", sorted(collections.Counter(r.type for r in recs if r.index > 0).items()))

# The package's own list of data files (TSP.PackageMetadata, type 11006, field 4).
meta = [r for r in recs if r.file == "Metadata.iwa"]
print("Metadata.iwa types:", [(r.type, len(r.payload)) for r in meta])
for r in meta:
    fs = fields(r.payload)
    print("  top-level fields:", sorted(collections.Counter(n for n, _, _ in fs).items()))
    datas = get(fs, 4)
    print("  data infos:", len(datas))
    for d in datas[:6]:
        df = fields(d)
        print("   ", [(n, (v if not isinstance(v, bytes) else (v.hex() if n == 2 else v[:60]))) for n, _, v in df])
