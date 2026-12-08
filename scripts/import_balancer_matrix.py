"""Import exact-count balancers, preserving each source blueprint's topology."""

import argparse
import base64
import copy
import hashlib
import math
import json
from pathlib import Path
import re
import zlib

ROOT = Path(__file__).resolve().parents[1]
D = {0: (0, -1), 4: (1, 0), 8: (0, 1), 12: (-1, 0)}


def read_book(path):
    raw = path.read_text().strip()
    return json.loads(raw if raw.startswith("{") else zlib.decompress(base64.b64decode(raw[1:], validate=True)))


def walk(value):
    if "blueprint" in value:
        yield value["blueprint"]
    elif "blueprint_book" in value:
        for child in value["blueprint_book"].get("blueprints", []):
            yield from walk(child)


def inspect(b,strict=False):
 n,m=map(int,re.match(r'(\d+)[_-](\d+)',b['label']).groups());entities=[];cells={}
 for raw in b['entities']:
  name=raw['name'];kind='splitter' if name.endswith('splitter') else 'underground' if name.endswith('underground-belt') else 'belt' if name.endswith('transport-belt') else None
  if not kind:continue
  direction=raw.get('direction',0)*(2 if b['version']>>48<2 else 1)
  e={'kind':kind,'x':raw['position']['x']-.5,'y':raw['position']['y']-.5,'direction':direction,'type':raw.get('type'),'input_priority':raw.get('input_priority'),'output_priority':raw.get('output_priority'),'filter':raw.get('filter')}
  entities.append(e)
  offsets=[(0,0)] if kind!='splitter' else [(-.5,0),(.5,0)] if direction in (0,8) else [(0,-.5),(0,.5)]
  for dx,dy in offsets:cells[(e['x']+dx,e['y']+dy)]=e
 def accepts(e,d):return e and (e['direction']==d if e['kind']=='splitter' or e['type']=='input' else e['direction']!=(d+8)%16)
 def incoming(x,y,e):
  for d,(dx,dy) in D.items():
   prior=cells.get((x-dx,y-dy))
   if prior and prior['direction']==d and prior['type']!='input' and accepts(e,d):return True
  return False
 ins=[];outs=[]
 for (x,y),e in cells.items():
  if e['direction']!=8:continue
  if e['kind']=='splitter':
   if not accepts(cells.get((x,y+1)),8):outs.append((x,y+1))
   if not cells.get((x,y-1)):ins.append((x,y-1))
  else:
   if e['type']!='input' and not accepts(cells.get((x,y+1)),8):outs.append((x,y+1))
   if e['type']!='output' and not incoming(x,y,e):ins.append((x,y-1))
 first=min((y for x,y in ins),default=0);last=max((y for x,y in outs),default=0)
 ips=sorted(set((x,y) for x,y in ins if y==first));ops=sorted(set((x,y) for x,y in outs if y==last))
 reach=0
 for e in entities:
  if e['type']=='input':
   dx,dy=D[e['direction']]
   for dist in range(1,21):
    other=cells.get((e['x']+dx*dist,e['y']+dy*dist))
    if other and other['type']=='output' and other['direction']==e['direction']:
     reach=max(reach,dist);break
   else:return None,'unpaired tunnel'
 if len(ips)<n or (strict and len(ips)!=n) or len(ops)!=m:return None,f'ports {len(ips)}->{len(ops)}, expected {n}->{m}'
 shift=ops[0][0];sy=first+1
 normalized=[]
 for e in entities:normalized.append(dict(e,x=e['x']-shift,y=e['y']-sy))
 descriptor={'label':b['label'],'n':n,'m':m,'reach':reach,'specs':normalized,'inputs':[{'x':x-shift,'y':y-sy} for x,y in ips[:n]],'outputs':[{'x':x-shift,'y':y-sy} for x,y in ops]}
 return descriptor,None

def normalize(source, direction):
    blueprint = copy.deepcopy(source)
    turn = (8 - direction) % 16
    underground_names = set()
    for entity in blueprint["entities"]:
        supported = {"entity_number", "name", "position", "direction", "type", "input_priority", "output_priority", "filter"}
        if set(entity) - supported:
            raise ValueError(f"{source['label']}: unsupported entity fields {set(entity) - supported}")
        if entity["name"].endswith("underground-belt"):
            underground_names.add(entity["name"])
        x, y = entity["position"]["x"], entity["position"]["y"]
        for _ in range(turn // 4):
            x, y = -y, x
        entity["position"] = {"x": x, "y": y}
        entity["direction"] = (entity.get("direction", 0) * (2 if blueprint["version"] >> 48 < 2 else 1) + turn) % 16
    if len(underground_names) > 1:
        raise ValueError(f"{source['label']}: mixed-tier underground pairing cannot be substituted")
    blueprint["version"] = 2 << 48
    layout, error = inspect(blueprint, strict=True)
    if error:
        raise ValueError(f"{source['label']}: {error}")
    if len(layout["specs"]) != len(source["entities"]):
        raise ValueError(f"{source['label']}: unsupported non-belt entities")
    return layout


BOOK = ROOT / "tests/fixtures/balancers/raynquist_fall_2025.txt"
BOOK_SHA256 = "94fb28793e1821aa63ceaa9daec0d3cfe8e2e54df162629b34ab89c0dfaee109"


def footprint(layout):
    specs = layout["specs"]
    return ((max(math.ceil(p["x"]) for p in specs) - min(math.floor(p["x"]) for p in specs) + 1)
            * (max(math.ceil(p["y"]) for p in specs) - min(math.floor(p["y"]) for p in specs) + 1))


def load_matrix(book):
    matrix = {}
    for source in walk(book):
        label = source["label"]
        match = re.match(r"^(\d+)-(\d+)\b", label)
        if not match or max(map(int, match.groups())) > 32:
            continue
        if any(kind in label for kind in ("corner", " split balancer", " merge balancer")):
            continue  # These variants have ports on different edges.
        layout = normalize(source, 0)
        if [p["x"] for p in layout["outputs"]] != list(range(layout["m"])):
            raise ValueError(f"{label}: expected adjacent straight output ports")
        terminals = {(p["x"], p["y"]) for p in layout["specs"] if p["kind"] == "belt" and p["direction"] == 8}
        if not all((p["x"], p["y"] - 1) in terminals for p in layout["outputs"]):
            raise ValueError(f"{label}: missing an output belt")
        layout.update(source="raynquist-fall-2025", tu=" TU " in label, area=footprint(layout))
        matrix.setdefault((layout["n"], layout["m"]), []).append(layout)
    for variants in matrix.values():
        variants.sort(key=lambda v: (v["area"], not v["tu"], len(v["specs"]), v["label"]))
    # Raynquist omits the two connections that use a single vanilla splitter.
    for n, m in ((1, 2), (2, 1)):
        matrix[n, m] = [dict(label=f"{n}-{m} single splitter", n=n, m=m, reach=0, area=2,
                             tu=True, source="single-splitter",
                             specs=[dict(kind="splitter", x=.5, y=0, direction=8)],
                             inputs=[dict(x=x, y=-1) for x in range(n)],
                             outputs=[dict(x=x, y=1) for x in range(m)])]
    return matrix


def encode_layout(layout):
    def number(value):
        return str(int(value)) if value == int(value) else str(value)
    def text(value):
        if isinstance(value, dict):
            return "{" + ",".join(key + "=" + text(val) for key, val in sorted(value.items())) + "}"
        return "nil" if value is None else json.dumps(value, ensure_ascii=True)
    def ports(name):
        return "{" + ",".join("{" + number(p["x"]) + "," + number(p["y"]) + "}" for p in layout[name]) + "}"
    entities = []
    for e in layout["specs"]:
        values = [text(e["kind"]), number(e["x"]), number(e["y"]), str(e["direction"]), text(e.get("type")),
                  text(e.get("input_priority")), text(e.get("output_priority")), text(e.get("filter"))]
        while values[-1] == "nil":
            values.pop()
        entities.append("{" + ",".join(values) + "}")
    tu = ",tu=true" if layout.get("tu") else ""
    return ("{label=" + text(layout["label"]) + tu + ",n=" + str(layout["n"]) + ",m=" + str(layout["m"]) +
            ",area=" + str(layout["area"]) + ",reach=" + str(layout["reach"]) + ",source=" + text(layout["source"]) +
            ",lane=" + str("lane" in layout["label"]).lower() + ",\n" +
            "\t\t\tinputs=" + ports("inputs") + ",outputs=" + ports("outputs") + ",\n" +
            "\t\t\tentities={" + ",".join(entities) + "}},")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--book", type=Path, default=BOOK)
    parser.add_argument("--output", type=Path, default=ROOT / "mpp/balancer_matrix.lua")
    args = parser.parse_args()
    if hashlib.sha256(args.book.read_bytes()).hexdigest() != BOOK_SHA256:
        parser.error("Expected the pinned Raynquist Fall 2025 blueprint book")
    matrix = load_matrix(read_book(args.book))
    lines = ["-- Generated by scripts/import_balancer_matrix.py; see balancer_blueprints.md.", "return {"]
    for n in sorted({n for n, _ in matrix}):
        lines.append(f"\t[{n}]={{")
        for m in sorted(m for row, m in matrix if row == n):
            lines.append(f"\t\t[{m}]={{")
            lines.extend("\t\t\t" + encode_layout(v) for v in matrix[n, m])
            lines.append("\t\t},")
        lines.append("\t},")
    lines.append("}")
    args.output.write_text("\n".join(lines) + "\n")
    print(f"Imported {len(matrix)} exact matrix cells ({sum(map(len, matrix.values()))} variants) into {args.output}")


if __name__ == "__main__":
    main()
