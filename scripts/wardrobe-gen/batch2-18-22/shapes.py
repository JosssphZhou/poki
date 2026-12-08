"""Rounded mesh primitives from the original wardrobe tooling."""

import math

import bmesh
from mathutils import Euler, Vector

Z_AXIS = Vector((0, 0, 1))


def R(rx=0.0, ry=0.0, rz=0.0):
    return Euler(
        (math.radians(rx), math.radians(ry), math.radians(rz)), "XYZ"
    ).to_matrix()


def smooth_loop(pts, passes=3):
    pts = [Vector(p) for p in pts]
    n = len(pts)
    for _ in range(passes):
        pts = [
            (pts[(i - 1) % n] + pts[i] * 2.0 + pts[(i + 1) % n]) * 0.25
            for i in range(n)
        ]
    return pts


def ellipsoid_bm(center, radii, rot=None, u=28, v=16):
    tmp = bmesh.new()
    bmesh.ops.create_uvsphere(tmp, u_segments=u, v_segments=v, radius=1.0)
    rx, ry, rz = radii
    c = Vector(center)
    for vt in tmp.verts:
        p = Vector((vt.co.x * rx, vt.co.y * ry, vt.co.z * rz))
        if rot is not None:
            p = rot @ p
        vt.co = c + p
    return tmp


def tube_bm(pts, r, segs=14, flat=1.0, up=None, cap=True):
    tmp = bmesh.new()
    n = len(pts)
    rings = []
    prev_n1 = None
    for i in range(n):
        c = Vector(pts[i])
        if i == 0:
            tg = (Vector(pts[1]) - c).normalized()
        elif i == n - 1:
            tg = (c - Vector(pts[-2])).normalized()
        else:
            tg = (Vector(pts[i + 1]) - Vector(pts[i - 1])).normalized()
        if up is not None:
            uvec = Vector(up).normalized()
            n1 = tg.cross(uvec)
            if n1.length < 1e-5:
                n1 = tg.orthogonal()
            n1.normalize()
        elif prev_n1 is not None:
            n1 = prev_n1 - tg * prev_n1.dot(tg)
            if n1.length < 1e-5:
                n1 = tg.orthogonal()
            n1.normalize()
        else:
            n1 = tg.orthogonal().normalized()
        prev_n1 = n1
        n2 = n1.cross(tg).normalized()
        t = i / max(n - 1, 1)
        rr = r(t) if callable(r) else r
        rings.append(
            [
                tmp.verts.new(
                    c
                    + (
                        math.cos(2.0 * math.pi * s / segs) * n1
                        + math.sin(2.0 * math.pi * s / segs) * n2 * flat
                    )
                    * rr
                )
                for s in range(segs)
            ]
        )
    for i in range(n - 1):
        a, b = rings[i], rings[i + 1]
        for s in range(segs):
            tmp.faces.new((a[s], b[s], b[(s + 1) % segs], a[(s + 1) % segs]))
    if cap and len(rings) >= 2:
        c0 = tmp.verts.new(Vector(pts[0]))
        c1 = tmp.verts.new(Vector(pts[-1]))
        for s in range(segs):
            tmp.faces.new((c0, rings[0][(s + 1) % segs], rings[0][s]))
            tmp.faces.new((c1, rings[-1][s], rings[-1][(s + 1) % segs]))
    bmesh.ops.recalc_face_normals(tmp, faces=tmp.faces)
    return tmp


def loop_tube(pts, r, segs=14, flat=1.0, up=Z_AXIS):
    tmp = bmesh.new()
    n = len(pts)
    rings = []
    for i in range(n):
        c = Vector(pts[i])
        tg = (Vector(pts[(i + 1) % n]) - Vector(pts[(i - 1) % n])).normalized()
        n1 = tg.cross(up)
        if n1.length < 1e-5:
            n1 = tg.orthogonal()
        n1.normalize()
        n2 = n1.cross(tg).normalized()
        rr = r(i / n) if callable(r) else r
        rings.append(
            [
                tmp.verts.new(
                    c
                    + (
                        math.cos(2.0 * math.pi * s / segs) * n1
                        + math.sin(2.0 * math.pi * s / segs) * n2 * flat
                    )
                    * rr
                )
                for s in range(segs)
            ]
        )
    for i in range(n):
        a, b = rings[i], rings[(i + 1) % n]
        for s in range(segs):
            tmp.faces.new((a[s], b[s], b[(s + 1) % segs], a[(s + 1) % segs]))
    bmesh.ops.recalc_face_normals(tmp, faces=tmp.faces)
    return tmp


def rounded_box_bm(center, half_xyz, bevel_r=0.012, rot=None):
    tmp = bmesh.new()
    hx, hy, hz = half_xyz
    bmesh.ops.create_cube(tmp, size=2.0)
    for vt in tmp.verts:
        vt.co.x *= hx
        vt.co.y *= hy
        vt.co.z *= hz
    bmesh.ops.bevel(
        tmp,
        geom=tmp.edges[:],
        offset=min(bevel_r, hx * 0.6, hy * 0.6, hz * 0.6),
        segments=3,
        affect="EDGES",
        clamp_overlap=True,
    )
    c = Vector(center)
    for vt in tmp.verts:
        p = rot @ vt.co if rot is not None else vt.co
        vt.co = c + p
    return tmp
