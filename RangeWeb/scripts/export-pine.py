"""Exports the range's pine for the native 3D courses: pine.usdz, its textures, and a
flat picture of the tree used far away. Needs macOS (usdzip, sips) and ImageMagick.

    python3 scripts/export-pine.py      (from RangeWeb)
"""
import json, os, struct, subprocess, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "..", "1 Putt", "Resources")
blob = open(os.path.join(HERE, "..", "src", "assets", "pine.glb"), "rb").read()
json_length = struct.unpack("<I", blob[12:16])[0]
gltf = json.loads(blob[20:20 + json_length])
base = 20 + json_length + 8


def accessor(index):
    a = gltf["accessors"][index]
    view = gltf["bufferViews"][a["bufferView"]]
    n = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}[a["type"]]
    f = {5126: "f", 5123: "H", 5125: "I"}[a["componentType"]]
    stride = view.get("byteStride", struct.calcsize(f) * n)
    start = base + view.get("byteOffset", 0) + a.get("byteOffset", 0)
    return [struct.unpack_from("<" + f * n, blob, start + i * stride) for i in range(a["count"])]


work = tempfile.mkdtemp()
parts = {}
for primitive, name in zip(gltf["meshes"][0]["primitives"], ["bark", "needles"]):
    at = primitive["attributes"]
    parts[name] = dict(
        points=accessor(at["POSITION"]), normals=accessor(at["NORMAL"]),
        uvs=accessor(at["TEXCOORD_0"]), indices=[i[0] for i in accessor(primitive["indices"])],
    )

textures = {}
for name, image, file in [("bark", 1, "PineBark.png"), ("needles", 2, "PineNeedles.png")]:
    view = gltf["bufferViews"][gltf["images"][image]["bufferView"]]
    raw = blob[base + view.get("byteOffset", 0):][:view["byteLength"]]
    source = os.path.join(work, file)
    open(source, "wb").write(raw)
    subprocess.check_call(["magick", source, "-resize", "512x512", "-strip", os.path.join(OUT, file)])
    pixels = subprocess.check_output(["magick", source, "-resize", "256x256", "-depth", "8", "rgba:-"])
    textures[name] = pixels

# --- Geometry -------------------------------------------------------------
fmt = lambda rows: ", ".join("(" + ", ".join("%.5g" % v for v in row) + ")" for row in rows)
usda = '#usda 1.0\n(\n    defaultPrim = "Pine"\n    metersPerUnit = 1\n    upAxis = "Y"\n)\n\ndef Xform "Pine"\n{\n'
for name, part in parts.items():
    usda += f'    def Mesh "{name}"\n    {{\n        uniform bool doubleSided = {int(name == "needles")}\n'
    usda += f'        int[] faceVertexCounts = [{", ".join(["3"] * (len(part["indices"]) // 3))}]\n'
    usda += f'        int[] faceVertexIndices = [{", ".join(map(str, part["indices"]))}]\n'
    usda += f'        point3f[] points = [{fmt(part["points"])}]\n'
    usda += f'        normal3f[] normals = [{fmt(part["normals"])}] (interpolation = "vertex")\n'
    usda += f'        texCoord2f[] primvars:st = [{fmt([(u, 1 - v) for u, v in part["uvs"]])}] (interpolation = "vertex")\n'
    usda += '        uniform token subdivisionScheme = "none"\n    }\n'
usda += "}\n"
layer = os.path.join(work, "pine.usda")
open(layer, "w").write(usda)
subprocess.check_call(["usdcat", layer, "-o", os.path.join(work, "pine.usdc")])
target = os.path.join(OUT, "Pine.usdz")
if os.path.exists(target):
    os.remove(target)
subprocess.check_call(["usdzip", target, "pine.usdc"], cwd=work)

# --- Far-away picture: a front view, 6.4 units wide and 7.5 tall ---------------
WIDTH, HEIGHT, LEFT, BOTTOM, SPAN_X, SPAN_Y = 436, 512, -3.2, -0.25, 6.4, 7.5
depth = [-1e9] * (WIDTH * HEIGHT)
card = bytearray(WIDTH * HEIGHT * 4)
# Needle color everywhere under zero alpha, so filtered edges don't turn black.
for i in range(WIDTH * HEIGHT):
    card[4 * i:4 * i + 3] = bytes((51, 88, 0))
for name, part in parts.items():
    P, N, T, I, tex = part["points"], part["normals"], part["uvs"], part["indices"], textures[name]
    screen = [((x - LEFT) / SPAN_X * WIDTH, (1 - (y - BOTTOM) / SPAN_Y) * HEIGHT, z) for x, y, z in P]
    for t in range(0, len(I), 3):
        a, b, c = I[t:t + 3]
        (ax, ay, az), (bx, by, bz), (cx, cy, cz) = screen[a], screen[b], screen[c]
        area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
        if abs(area) < 1e-9:
            continue
        for y in range(max(0, int(min(ay, by, cy))), min(HEIGHT - 1, int(max(ay, by, cy)) + 1) + 1):
            for x in range(max(0, int(min(ax, bx, cx))), min(WIDTH - 1, int(max(ax, bx, cx)) + 1) + 1):
                px, py = x + 0.5, y + 0.5
                u = ((bx - px) * (cy - py) - (cx - px) * (by - py)) / area
                v = ((cx - px) * (ay - py) - (ax - px) * (cy - py)) / area
                w = 1 - u - v
                if u < 0 or v < 0 or w < 0:
                    continue
                z = u * az + v * bz + w * cz
                at = y * WIDTH + x
                if z <= depth[at]:
                    continue
                s = u * T[a][0] + v * T[b][0] + w * T[c][0]
                r = u * T[a][1] + v * T[b][1] + w * T[c][1]
                texel = 4 * (min(255, int(r % 1 * 256)) * 256 + min(255, int(s % 1 * 256)))
                if tex[texel + 3] < 128:
                    continue
                depth[at] = z
                ny = abs(u * N[a][1] + v * N[b][1] + w * N[c][1])
                # Branches nearer the viewer and facing the sky are lighter.
                shade = min(1.15, 0.62 + 0.25 * ny + 0.09 * (z + 2.5) / 2)
                for k in range(3):
                    card[4 * at + k] = min(255, int(tex[texel + k] * shade))
                card[4 * at + 3] = 255
subprocess.run(
    ["magick", "-size", f"{WIDTH}x{HEIGHT}", "-depth", "8", "rgba:-", "-strip", os.path.join(OUT, "PineCard.png")],
    input=bytes(card), check=True,
)

# RealityKit reads opacity from a gray image of its own.
for name in ("PineNeedles", "PineCard"):
    subprocess.run(
        ["magick", os.path.join(OUT, name + ".png"), "-alpha", "extract", "-colorspace", "Gray", "-strip", os.path.join(OUT, name + "Mask.png")],
        check=True,
    )
