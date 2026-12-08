"""Five two-piece costumes. Each mesh carries its paint channel and weight-transfer surface."""

import itertools
import math

import bmesh
import bpy
from geometry import (
    R,
    ellipsoid_bm,
    garment_tools,
    lathe_bm,
    loop_tube,
    object_for,
    torus_bm,
    tube_bm,
)
from mathutils import Vector


def paint(name, hex_color):
    m = bpy.data.materials.new(name)
    srgb = [int(hex_color[i : i + 2], 16) / 255 for i in (0, 2, 4)]
    rgb = [(v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4) for v in srgb]
    m.diffuse_color = (*rgb, 1)
    shader = m.node_tree.nodes.get("Principled BSDF")
    shader.inputs["Base Color"].default_value = (*rgb, 1)
    shader.inputs["Roughness"].default_value = 0.85
    shader.inputs["Specular IOR Level"].default_value = 0.10
    return m


class Costume:
    def __init__(self, spec):
        num, _, self.hat, self.coat, base, trim = spec
        self.primary = paint(f"Primary_Fabric{num}", base)
        self.accent = paint(f"Accent_Trim{num}", trim)
        self.parts = {self.hat: [], self.coat: []}
        self.shell, self.front, self.ring, self.panel = garment_tools()

    def body(self, name, mesh, material):
        obj = object_for(self.coat + "_" + name, mesh, material)
        self.parts[self.coat].append((obj, "Torso"))

    def garment(self, **options):
        objs = self.shell(self.coat, self.primary, **options)
        for obj in objs:
            surface = "Arm." + obj.name[-1] if "_Sleeve_" in obj.name or "_Cuff_" in obj.name else "Torso"
            self.parts[self.coat].append((obj, surface))

    def band(self, name, height, radius, material, offset=0.032):
        self.body(name, loop_tube(self.ring(height, offset), radius, flat=0.8), material)

    def spot(self, x, z, offset=0.048):
        return self.front(x * 0.48 - 0.012, z, offset)[0]

    def lapel(self, name, path, width, mat):
        points = [Vector((x * 0.56, z)) for x, z in path]
        for _ in range(3):
            points = [points[0]] + [
                a.lerp(b, t) for a, b in itertools.pairwise(points) for t in (0.25, 0.75)
            ] + [points[-1]]
        path = points
        rings = []
        for i, (x, z) in enumerate(path):
            prev = Vector(path[max(0, i - 1)])
            after = Vector(path[min(len(path) - 1, i + 1)])
            dx, dz = (after - prev).normalized()
            half = width * (0.60 + 0.40 * math.sin(math.pi * i / (len(path) - 1)))
            row = []
            for j in range(20):
                t = 2 * math.pi * j / 20
                point = self.spot(x + dz * half * math.cos(t), z - dx * half * math.cos(t), 0.054)
                point.y -= 0.011 * math.sin(t)
                row.append(point)
            rings.append(row)
        self.body(name, ring_surface(rings, cap=True), mat)

    def seam(self, name, path, radius, mat, offset=0.052):
        self.body(name, tube_bm([self.spot(x, z, offset) for x, z in path], radius), mat)

    def button(self, name, x, z, radius, mat, offset=0.053):
        self.body(name, ellipsoid_bm(self.spot(x, z, offset), (radius, radius * 0.49, radius)), mat)


def oval(profile, center, squash, mod=None):
    mesh = lathe_bm(profile, (0, 0, 0), segs=72, mod=mod)
    for v in mesh.verts:
        v.co.y *= squash
        v.co += Vector(center)
    return mesh


def astronaut(c):
    p, a = c.primary, c.accent
    c.garment(d_body=0.036, d_arm=0.030, cuff_mat=a, hem_r=0.014)
    c.band("Collar", 0.592, 0.017, a)
    for z in (0.276, 0.312):
        c.band("Bellows", z, 0.012, p, 0.045)
    for side in (-1, 1):
        c.button("Epaulet", side * 0.064, 0.532, 0.016, a)
    center = c.spot(0, 0.312, 0.056)
    c.body("Console", ellipsoid_bm(center, (0.056, 0.020, 0.046)), a)
    c.body("Gauge", ellipsoid_bm(center + Vector((-0.010, -0.020, 0.005)), (0.025, 0.009, 0.024)), p)
    for z in (-0.019, 0.013):
        c.body("Switch", ellipsoid_bm(center + Vector((0.031, -0.019, z)), (0.011, 0.009, 0.010)), p)


def detective(c):
    p, a = c.primary, c.accent
    c.garment(d_body=0.031, d_arm=0.032, flare_below=0.42, flare_amt=0.038, hem_r=0.012, cuff_mat=a)
    # A separate bell-shaped storm cape follows the expanded upper torso.
    rings = [
        c.ring(z, off)
        for z, off in ((0.410, 0.069), (0.424, 0.077), (0.473, 0.060), (0.533, 0.046), (0.564, 0.033))
    ]
    # Cut the same portion of each circular section so the border follows
    # both shoulders without crossing the bear's wrists.
    indices = [i for i, point in enumerate(rings[0]) if point.y > -0.04]
    indices.sort(key=lambda i: (i + len(rings[0]) // 4) % len(rings[0]))
    back = [[row[i] for i in indices] for row in rings]
    bm = bmesh.new()
    strips = [[bm.verts.new(point) for point in row] for row in back]
    for lo, hi in itertools.pairwise(strips):
        for i in range(1, len(lo)):
            bm.faces.new((lo[i-1], lo[i], hi[i], hi[i-1]))
    c.body("StormCape", bm, p)
    c.body("Welt", tube_bm(back[0], 0.010), a)
    for s in (-1, 1):
        c.body(
            "Bow", ellipsoid_bm(c.spot(s * 0.041, 0.531, 0.077), (0.050, 0.019, 0.030), R(0, s * 15, 0)), a
        )
    c.button("Knot", 0, 0.530, 0.025, a, 0.083)
    pos = c.spot(0.07, 0.366, 0.073)
    c.body("Loupe", torus_bm(pos, 0.036, 0.010, R(90, 0, 0)), a)
    c.body("Handle", tube_bm([pos + Vector((0.023, 0, -0.024)), pos + Vector((0.056, 0, -0.063))], 0.011), a)


def ring_surface(rings, cap=False):

    bm = bmesh.new()
    lines = [[bm.verts.new(p) for p in row] for row in rings]
    for lo, hi in itertools.pairwise(lines):
        for i in range(len(lo)):
            j = (i + 1) % len(lo)
            bm.faces.new((lo[i], lo[j], hi[j], hi[i]))
    if cap:
        bm.faces.new(tuple(reversed(lines[0])))
        bm.faces.new(lines[-1])
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    return bm


def pirate(c):
    a = c.accent
    c.garment(d_body=0.033, d_arm=0.030, cuff_mat=a, hem_r=0.016)
    c.band("Sash", 0.280, 0.016, a, 0.043)
    for s in (-1, 1):
        c.lapel(
            "Lapel",
            [
                (s * 0.094, 0.555),
                (s * 0.090, 0.524),
                (s * 0.088, 0.498),
                (s * 0.079, 0.469),
                (s * 0.052, 0.437),
                (s * 0.029, 0.415),
            ],
            0.016,
            a,
        )
        for z in (0.340, 0.369, 0.398):
            c.button("BrassButton", s * 0.036, z, 0.010, a, 0.064)


def samurai(c):
    p, a = c.primary, c.accent
    c.garment(d_body=0.033, d_arm=0.032, hem_r=0.014)
    for s in (-1, 1):
        side = "L" if s == 1 else "R"
        for j in range(2):
            pad = ellipsoid_bm(
                (-0.011 + s * (0.237 + 0.012 * j), -0.067, 0.523 - 0.037 * j),
                (0.086, 0.109, 0.028),
                R(0, s * 24, 0),
            )
            obj = object_for("ShoulderGuard" + side, pad, p if j == 0 else a)
            c.parts[c.coat].append((obj, "Arm." + side))
    c.lapel("UnderCollar", [(-0.126, 0.551), (-0.082, 0.499), (-0.010, 0.455), (0.090, 0.397)], 0.022, a)
    c.lapel("OverCollar", [(0.132, 0.554), (0.072, 0.495), (-0.026, 0.438), (-0.113, 0.358)], 0.031, a)
    c.band("Obi", 0.293, 0.023, p, 0.047)
    pos = c.spot(0, 0.379, 0.085)
    for s in (-1, 1):
        c.body("Cord", torus_bm(pos + Vector((s * 0.027, 0, 0)), 0.023, 0.010, R(85, s * 17, 0)), a)
    c.body("Knot", ellipsoid_bm(pos, (0.019, 0.017, 0.022)), a)


def barista(c):
    p, a = c.primary, c.accent
    c.garment(d_body=0.028, d_arm=0.028, sleeve_mat=a, cuff_mat=a, paw_cut=0.103, hem_r=0.012)
    c.body("Bib", c.panel(0.052, 0.246, 0.477, off=0.043, taper_top=0.72), p)
    for s in (-1, 1):
        c.seam("Strap", [(s * 0.047, 0.470), (s * 0.056, 0.509), (s * 0.076, 0.551)], 0.012, p)
        c.button("Rivet", s * 0.047, 0.470, 0.008, a, 0.068)
    c.band("CrewNeck", 0.578, 0.014, a)
    pos = c.spot(-0.004, 0.324, 0.068)
    c.body(
        "Cup",
        oval(
            [(0, -0.030), (0.025, -0.029), (0.041, -0.010), (0.044, 0.022), (0.040, 0.028), (0, 0.028)],
            pos,
            0.56,
        ),
        a,
    )
    c.body("Handle", torus_bm(pos + Vector((0.042, 0, 0.004)), 0.016, 0.007, R(90, 0, 0)), a)
    c.body("Saucer", ellipsoid_bm(pos + Vector((0, -0.003, -0.035)), (0.054, 0.027, 0.008)), a)


DESIGNS = (astronaut, detective, pirate, samurai, barista)
