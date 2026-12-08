"""Rounded primitives and fitted garment shell adapted from the original Poki wardrobe."""

import math

import bmesh
import bpy
from mathutils import Euler, Vector
from mathutils.bvhtree import BVHTree
from sleeves import fitted_sleeve

Z_AXIS = Vector((0, 0, 1))


def R(rx=0.0, ry=0.0, rz=0.0):
    return Euler((math.radians(rx), math.radians(ry), math.radians(rz)), "XYZ").to_matrix()


def smooth_loop(pts, passes=3):
    pts = [Vector(p) for p in pts]
    n = len(pts)
    for _ in range(passes):
        pts = [(pts[(i - 1) % n] + pts[i] * 2.0 + pts[(i + 1) % n]) * 0.25 for i in range(n)]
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


def torus_bm(center, R_maj, r_min, rot=None, segs_u=48, segs_v=14):
    tmp = bmesh.new()
    c = Vector(center)
    rings = []
    for iu in range(segs_u):
        u = 2.0 * math.pi * iu / segs_u
        cu, su = math.cos(u), math.sin(u)
        ring = []
        for iv in range(segs_v):
            v = 2.0 * math.pi * iv / segs_v
            rr = R_maj + r_min * math.cos(v)
            p = Vector((rr * cu, rr * su, r_min * math.sin(v)))
            if rot is not None:
                p = rot @ p
            ring.append(tmp.verts.new(c + p))
        rings.append(ring)
    for iu in range(segs_u):
        a, b = rings[iu], rings[(iu + 1) % segs_u]
        for iv in range(segs_v):
            tmp.faces.new((a[iv], b[iv], b[(iv + 1) % segs_v], a[(iv + 1) % segs_v]))
    bmesh.ops.recalc_face_normals(tmp, faces=tmp.faces)
    return tmp


def lathe_bm(profile, center, rot=None, segs=48, mod=None):
    tmp = bmesh.new()
    c = Vector(center)
    rings = []
    for idx, (r0, h0) in enumerate(profile):
        if r0 <= 1e-6:
            p = Vector((0.0, 0.0, h0))
            if rot is not None:
                p = rot @ p
            rings.append([tmp.verts.new(c + p)])
        else:
            ring = []
            for iu in range(segs):
                u = 2.0 * math.pi * iu / segs
                rr, hh = mod(u, r0, h0, idx) if mod else (r0, h0)
                p = Vector((rr * math.cos(u), rr * math.sin(u), hh))
                if rot is not None:
                    p = rot @ p
                ring.append(tmp.verts.new(c + p))
            rings.append(ring)
    for i in range(len(rings) - 1):
        a, b = rings[i], rings[i + 1]
        if len(a) == 1 and len(b) > 1:
            for s in range(segs):
                tmp.faces.new((a[0], b[(s + 1) % segs], b[s]))
        elif len(a) > 1 and len(b) == 1:
            for s in range(segs):
                tmp.faces.new((a[s], a[(s + 1) % segs], b[0]))
        elif len(a) > 1 and len(b) > 1:
            for s in range(segs):
                tmp.faces.new((a[s], a[(s + 1) % segs], b[(s + 1) % segs], b[s]))
    bmesh.ops.recalc_face_normals(tmp, faces=tmp.faces)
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


def object_for(name, bm, material):
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    for face in mesh.polygons:
        face.use_smooth = True
    obj = bpy.data.objects.new(name, mesh)
    mesh.materials.append(material)
    bpy.context.collection.objects.link(obj)
    return obj


def garment_tools():
    dg = bpy.context.evaluated_depsgraph_get()
    torso_bvh = BVHTree.FromObject(bpy.data.objects["Torso"], dg)
    NC = Vector((-0.012, 0.0, 0.58))
    ZN = 0.578
    forearms = {s: Vector((-0.18 * sign, -0.62, -0.76)).normalized() for s, sign in (("L", 1), ("R", -1))}

    def torso_front(x, z, off=0.036):
        """Place the detail a constant depth in front of the curved body."""
        h = torso_bvh.ray_cast(Vector((x, -3.0, z)), Vector((0, 1, 0)))
        if h[0] is not None:
            nrm = h[1].normalized()
            if nrm.y > 0:
                nrm = -nrm
            return h[0] + Vector((0, -off, 0)), nrm
        return Vector((x, -0.22 - off, z)), Vector((0, -1, 0))

    def torso_ring(z, off=0.032, n=72):
        pts = []
        for i in range(n):
            u = 2.0 * math.pi * i / n
            d = Vector((math.cos(u), math.sin(u), 0.0))
            h = torso_bvh.ray_cast(Vector((NC.x, NC.y, z)) + d * 2.5, -d)
            dist = (2.5 - h[3]) if h[0] is not None else 0.22
            pts.append(Vector((NC.x, NC.y, z)) + d * (dist + off))
        return smooth_loop(pts, 4)

    def body_bm(name):
        oe = bpy.data.objects[name].evaluated_get(dg)
        me = oe.to_mesh()
        b = bmesh.new()
        b.from_mesh(me)
        b.transform(oe.matrix_world)
        oe.to_mesh_clear()
        bmesh.ops.remove_doubles(b, verts=b.verts[:], dist=1e-5)
        b.normal_update()
        return b

    def puff(b, d, flare_below=None, flare_amt=0.0):
        for vt in b.verts:
            extra = 0.0
            if flare_below is not None and vt.co.z < flare_below:
                t = min(1.0, (flare_below - vt.co.z) / max(flare_below - 0.18, 0.05))
                extra = flare_amt * (t**1.3)
            vt.co += vt.normal * (d + extra)

    def chop(b, co, no):
        bmesh.ops.bisect_plane(
            b,
            geom=b.verts[:] + b.edges[:] + b.faces[:],
            dist=1e-5,
            plane_co=Vector(co),
            plane_no=Vector(no),
            clear_outer=True,
        )

    def rim_loop(b, co, no, n=72):
        no_n, co_v = Vector(no).normalized(), Vector(co)
        vs = {
            vt
            for e in b.edges
            if len(e.link_faces) == 1
            for vt in e.verts
            if abs((vt.co - co_v).dot(no_n)) < 2e-3
        }
        if not vs:
            return []
        c = sum((vt.co for vt in vs), Vector()) / len(vs)
        a = no_n.orthogonal().normalized()
        bb = no_n.cross(a)
        pts = sorted((vt.co.copy() for vt in vs), key=lambda p: math.atan2((p - c).dot(bb), (p - c).dot(a)))
        return smooth_loop(pts[:: max(1, len(pts) // n)], 2)

    def build_garment_shell(
        tag,
        body_mat,
        sleeve_mat=None,
        hem_mat=None,
        cuff_mat=None,
        d_body=0.026,
        d_arm=0.030,
        neck_z=None,
        hem_z=0.225,
        paw_cut=0.060,
        hem_r=0.026,
        cuff_r=0.017,
        flare_below=None,
        flare_amt=0.0,
    ):
        """Creates fitted torso shell + hem + two posed sleeves with smooth cuffs."""
        sleeve_mat = sleeve_mat or body_mat
        hem_mat = hem_mat or body_mat
        cuff_mat = cuff_mat or sleeve_mat
        nz = (ZN + 0.026) if neck_z is None else neck_z
        objs = []

        t = body_bm("Torso")
        puff(t, d_body, flare_below=flare_below, flare_amt=flare_amt)
        chop(t, (0.0, 0.0, nz), (0.0, 0.0, 1.0))
        chop(t, (0.0, 0.0, hem_z), (0.0, 0.0, -1.0))
        hl = rim_loop(t, (0.0, 0.0, hem_z), (0.0, 0.0, 1.0))
        objs.append(object_for(f"{tag}_Torso", t, body_mat))
        if hl and hem_r > 0:
            objs.append(object_for(f"{tag}_Hem", loop_tube(hl, hem_r, segs=12, flat=1.08), hem_mat))

        for nm in ("L", "R"):
            a = body_bm("Arm." + nm)
            ax = forearms[nm]
            a, cuff = fitted_sleeve(a, ax, paw_cut, d_arm, cuff_r, loop_tube)
            objs.append(object_for(f"{tag}_Sleeve_{nm}", a, sleeve_mat))
            objs.append(object_for(f"{tag}_Cuff_{nm}", cuff, cuff_mat))
        return objs

    def chest_panel_bm(x_half, z_bot, z_top, off=0.036, nu=18, nv=14, taper_top=1.0):
        """Thin rounded sculpted fabric panel hugging front torso surface (for apron bibs, tunics, V-fronts)."""
        bm = bmesh.new()
        grid_f, grid_b = [], []
        thick = 0.012
        for iv in range(nv + 1):
            tv = iv / nv
            z = z_bot + (z_top - z_bot) * tv
            xh = x_half * (1.0 + (taper_top - 1.0) * tv)
            row_f, row_b = [], []
            for iu in range(nu + 1):
                tu = iu / nu
                x = -xh + 2.0 * xh * tu
                p, nrm = torso_front(x + NC.x, z, off)
                # Slightly round corners in z/x
                edge_k = min(tu, 1.0 - tu, tv, 1.0 - tv)
                t_edge = min(1.0, edge_k / 0.14)
                pf = p + nrm * (thick * (0.35 + 0.65 * math.sin(t_edge * math.pi * 0.5)))
                pb = p - nrm * 0.008
                row_f.append(bm.verts.new(pf))
                row_b.append(bm.verts.new(pb))
            grid_f.append(row_f)
            grid_b.append(row_b)
        for iv in range(nv):
            for iu in range(nu):
                bm.faces.new((grid_f[iv][iu], grid_f[iv][iu + 1], grid_f[iv + 1][iu + 1], grid_f[iv + 1][iu]))
                bm.faces.new((grid_b[iv][iu + 1], grid_b[iv][iu], grid_b[iv + 1][iu], grid_b[iv + 1][iu + 1]))
        # Stitch perimeter edges
        for iu in range(nu):
            bm.faces.new((grid_b[0][iu], grid_b[0][iu + 1], grid_f[0][iu + 1], grid_f[0][iu]))
            bm.faces.new((grid_f[nv][iu], grid_f[nv][iu + 1], grid_b[nv][iu + 1], grid_b[nv][iu]))
        for iv in range(nv):
            bm.faces.new((grid_f[iv][0], grid_b[iv][0], grid_b[iv + 1][0], grid_f[iv + 1][0]))
            bm.faces.new((grid_b[iv][nu], grid_f[iv][nu], grid_f[iv + 1][nu], grid_b[iv + 1][nu]))
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
        return bm

    return build_garment_shell, torso_front, torso_ring, chest_panel_bm
