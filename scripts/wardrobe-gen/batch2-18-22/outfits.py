"""Five fitted sets sculpted in the relaxed pose, in Blender world coordinates."""

import math
from itertools import pairwise

import bmesh
import bpy
from bear import SETS, linear
from mathutils import Vector
from mathutils.bvhtree import BVHTree
from sleeves import fitted_sleeve
from shapes import (
    R,
    ellipsoid_bm,
    loop_tube,
    rounded_box_bm,
    smooth_loop,
    tube_bm,
)


def build(rig):
    dg = bpy.context.evaluated_depsgraph_get()
    items = {}
    parts = []
    forearms = {
        s: (
            rig.pose.bones["Forearm_" + s].tail - rig.pose.bones["Forearm_" + s].head
        ).normalized()
        for s in ("L", "R")
    }

    def add(label, bm, material, surface=None):
        mesh = bpy.data.meshes.new(label)
        bm.to_mesh(mesh)
        bm.free()
        obj = bpy.data.objects.new(label, mesh)
        bpy.context.scene.collection.objects.link(obj)
        mesh.materials.append(material)
        for face in mesh.polygons:
            face.use_smooth = True
        parts.append((obj, surface))
        return obj

    def body_bm(name):
        source = bpy.data.objects[name].evaluated_get(dg)
        mesh = source.to_mesh()
        bm = bmesh.new()
        bm.from_mesh(mesh)
        bm.transform(source.matrix_world)
        source.to_mesh_clear()
        bmesh.ops.remove_doubles(bm, verts=bm.verts[:], dist=1e-5)
        bm.normal_update()
        return bm

    def body_tree(name):
        bm = body_bm(name)
        tree = BVHTree.FromBMesh(bm)
        bm.free()
        return tree

    torso = body_tree("Torso")

    def front(tree, x, z, clearance):
        hit, _, _, _ = tree.ray_cast(Vector((x, -3, z)), Vector((0, 1, 0)))
        if hit is None:
            raise ValueError(f"No front surface at {(x, z)}")
        return Vector((x, hit.y - clearance, z))

    def chest(x, z, off=0.047):
        return front(torso, x * 0.48 - 0.012, z, off)

    def strip(name, coords, mat, width=0.015, off=0.05):
        points = []
        for (x, z), (x2, z2) in pairwise(coords):
            for k in range(7):
                t = k / 7
                points.append(chest(x + (x2 - x) * t, z + (z2 - z) * t, off))
        points.append(chest(*coords[-1], off))
        add(name, tube_bm(points, width, segs=12), mat, "Torso")

    def ellipse(name, pos, radii, mat, rot=None, source=None):
        add(name, ellipsoid_bm(pos, radii, rot=rot), mat, source)

    def loop(z, off):
        points = []
        for i in range(80):
            a = i * math.tau / 80
            d = Vector((math.cos(a), math.sin(a), 0))
            c = Vector((-0.012, 0.02, z))
            hit = torso.ray_cast(c + d * 2, -d)[0]
            points.append(hit + off * d)
        return smooth_loop(points, 2)

    def chest_patch(name, outline, mat, off=0.049):
        if name in ("Overall bib", "Satin notch lapel", "Dress shirt"):
            outline = [(x * 0.66, z) for x, z in outline]
        # Sample each edge before projecting it onto the curved chest.
        outline = [(x + (xx - x) * t / 8, z + (zz - z) * t / 8)
                   for (x, z), (xx, zz) in pairwise(outline + outline[:1])
                   for t in range(8)]
        # Concentric contour rings round the edge and follow the belly's curvature.
        cx = sum(x for x, _ in outline) / len(outline)
        cz = sum(z for _, z in outline) / len(outline)
        bm = bmesh.new()
        rings = []
        for scale, depth in (
            (0.94, -0.009),
            (1, 0),
            (0.97, 0.006),
            (0.76, 0.009),
            (0.48, 0.010),
            (0.19, 0.010),
        ):
            rings.append(
                [
                    bm.verts.new(
                        chest(cx + (x - cx) * scale, cz + (z - cz) * scale, off + depth)
                    )
                    for x, z in outline
                ]
            )
        for a, b in pairwise(rings):
            for i in range(len(a)):
                bm.faces.new((a[i - 1], a[i], b[i], b[i - 1]))
        bm.faces.new(rings[-1])
        bm.faces.new(list(reversed(rings[0])))
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
        add(name, bm, mat, "Torso")

    def shell(sleeve, cuff, primary, hem, bottom, paw_cut):
        for name in ("Torso", "Arm.L", "Arm.R"):
            bm = body_bm(name)
            if name.startswith("Arm."):
                axis = forearms[name[-1]]
                sleeve_mesh, trim = fitted_sleeve(bm, axis, paw_cut, 0.030, 0.014, loop_tube)
                add(name + " sleeve", sleeve_mesh, sleeve, name)
                add(name + " cuff", trim, cuff, name)
                continue
            axis = Vector((0, 0, -1))
            cut = -bottom
            for v in bm.verts:
                v.co += v.normal * 0.032
            for level, normal in [(cut, axis), (0.611, Vector((0, 0, 1)))]:
                bmesh.ops.bisect_plane(
                    bm, geom=bm.verts[:] + bm.edges[:] + bm.faces[:], dist=1e-5,
                    plane_co=normal * level, plane_no=normal, clear_outer=True,
                )
            verts = {v for e in bm.edges if e.is_boundary for v in e.verts if abs(v.co.dot(axis) - cut) < 0.002}
            center = sum((v.co for v in verts), Vector()) / len(verts)
            u = axis.orthogonal().normalized()
            w = axis.cross(u)
            edge = sorted((v.co.copy() for v in verts), key=lambda p: math.atan2((p - center).dot(w), (p - center).dot(u)))
            edge = smooth_loop(edge[::max(1, len(edge) // 64)], 2)
            if number == 20:
                lower = bm.copy()
                for half, direction in ((lower, 1), (bm, -1)):
                    bmesh.ops.bisect_plane(
                        half,
                        geom=half.verts[:] + half.edges[:] + half.faces[:],
                        dist=1e-5,
                        plane_co=(0, 0, 0.335),
                        plane_no=(0, 0, direction),
                        clear_outer=True,
                    )
                add("Workwear trousers", lower, p, name)["follow_skin_normal"] = True
            add(name + " shell", bm, primary, name)[
                "follow_skin_normal"
            ] = True
            add(
                name + " edge",
                loop_tube(edge, 0.012, segs=10, up=axis),
                hem,
                name,
            )

    def material(name, color, opacity=1, *, roughness=None, metallic=0):
        mat = bpy.data.materials.new(name)
        mat.diffuse_color = (*linear(color), opacity)
        mat.roughness = (
            (0.72 if opacity == 1 else 0.36) if roughness is None else roughness
        )
        mat.metallic = metallic
        return mat

    for number, head_id, clothes_id, color, accent in SETS:
        parts = []
        p = material(f"Primary_{number}_Fabric", color)
        a = material(f"Accent_{number}_Trim", accent)
        cream = material(f"Fixed_{number}_Ivory", "F9EFDB")
        ink = material(f"Fixed_{number}_Graphite", "353D4D")
        sleeve = cream if number == 20 else p
        shell(
            sleeve,
            a if number in (18, 19, 21) else p,
            cream if number == 20 else p,
            p,
            0.196 if number == 22 else 0.215,
            0.058,
        )
        if number == 18:
            add("Dry seal", loop_tube(loop(0.597, 0.033), 0.010), a, "Torso")
            for sign in (-1, 1):
                strip(
                    "Raglan seam",
                    [(sign * 0.110, 0.525), (sign * 0.070, 0.43), (sign * 0.110, 0.275)],
                    ink,
                    0.011,
                )
            strip("Suit zipper", [(0, 0.529), (0, 0.276)], ink, 0.009)
            for i in range(-2, 3):
                ellipse(
                    "Scallop rib",
                    chest(0.018 + i * 0.012, 0.333 - abs(i) * 0.003, 0.059),
                    (0.011, 0.013, 0.031),
                    a,
                    R(0, i * 16, 0),
                    "Torso",
                )
        elif number == 19:
            for z in (0.264, 0.300):
                add(
                    "Reflective piping",
                    loop_tube(loop(z, 0.035), 0.013, flat=1.12),
                    a,
                    "Torso",
                )
            for sign in (-1, 1):
                chest_patch(
                    "Turned storm collar",
                    [
                        (0, 0.568),
                        (sign * 0.118, 0.565),
                        (sign * 0.080, 0.495),
                        (sign * 0.040, 0.502),
                    ],
                    p,
                    0.067,
                )
            for z in (0.395, 0.456):
                add(
                    "Soft toggle",
                    rounded_box_bm(chest(0, z, 0.067), (0.043, 0.010, 0.013), 0.008),
                    ink,
                    "Torso",
                )
                ellipse(
                    "Toggle end",
                    chest(0.028, z, 0.079),
                    (0.011, 0.007, 0.012),
                    a,
                    source="Torso",
                )
        elif number == 20:
            add("Overall waistband", loop_tube(loop(0.335, 0.037), 0.014), p, "Torso")
            # Full lower workwear shell over the undershirt.
            for sign in (-1, 1):
                strip(
                    "Shoulder strap",
                    [
                        (sign * 0.047, 0.437),
                        (sign * 0.065, 0.511),
                        (sign * 0.088, 0.572),
                    ],
                    p,
                    0.012,
                )
            chest_patch(
                "Overall bib",
                [
                    (-0.184, 0.345),
                    (-0.121, 0.379),
                    (-0.11, 0.489),
                    (-0.097, 0.503),
                    (0.097, 0.503),
                    (0.11, 0.489),
                    (0.121, 0.379),
                    (0.184, 0.345),
                ],
                p,
            )
            for x in (-0.055, 0.055):
                ellipse(
                    "Brass button",
                    chest(x, 0.481, 0.073),
                    (0.014, 0.009, 0.014),
                    a,
                    source="Torso",
                )
            chest_patch(
                "Patch pocket",
                [
                    (-0.071, 0.416),
                    (0.071, 0.416),
                    (0.066, 0.363),
                    (0, 0.344),
                    (-0.066, 0.363),
                ],
                p,
                0.067,
            )
            strip("Pocket seam", [(-0.065, 0.412), (0.065, 0.412)], a, 0.005, 0.079)
            strip("Flower stem", [(0.014, 0.420), (0.029, 0.447)], p, 0.007, 0.080)
            for i in range(5):
                ang = i * math.tau / 5
                ellipse(
                    "Buttercup petal",
                    chest(
                        0.030 + 0.016 * math.sin(ang),
                        0.453 + 0.015 * math.cos(ang),
                        0.085,
                    ),
                    (0.014, 0.008, 0.013),
                    a,
                    source="Torso",
                )
            ellipse(
                "Flower center",
                chest(0.030, 0.453, 0.095),
                (0.010, 0.006, 0.010),
                cream,
                source="Torso",
            )
        elif number == 21:
            add("Stand collar", loop_tube(loop(0.576, 0.034), 0.013), ink, "Torso")
            strip(
                "Offset bonded zipper",
                [(-0.043, 0.231), (-0.043, 0.416), (-0.092, 0.541)],
                ink,
                0.010,
            )
            for z, end in ((0.318, 0.155), (0.279, 0.133)):
                ends = [(0.046, z - 0.005), (end, z + 0.004)]
                strip("Chest energy capsule", ends, a, 0.010, 0.065)
                for x, h in ends:
                    cap = ellipsoid_bm(
                        chest(x, h, 0.065), (0.010, 0.010, 0.010), u=16, v=8
                    )
                    add("Capsule end", cap, a, "Torso")
            for sign in (-1, 1):
                strip(
                    "Collar light",
                    [
                        (sign * 0.034, 0.573),
                        (sign * 0.085, 0.575),
                        (sign * 0.138, 0.577),
                    ],
                    a,
                    0.013,
                    0.071,
                )
            for sign in (-1, 1):
                strip(
                    "Welt pocket",
                    [(sign * 0.185, 0.245), (sign * 0.235, 0.278)],
                    ink,
                    0.008,
                )
        else:
            chest_patch(
                "Dress shirt",
                [
                    (-0.108, 0.564),
                    (0.108, 0.564),
                    (0.081, 0.43),
                    (0, 0.32),
                    (-0.081, 0.43),
                ],
                cream,
            )
            for sign in (-1, 1):
                chest_patch(
                    "Satin notch lapel",
                    [
                        (sign * 0.11, 0.568),
                        (sign * 0.17, 0.527),
                        (sign * 0.128, 0.488),
                        (sign * 0.157, 0.477),
                        (sign * 0.023, 0.337),
                    ],
                    ink,
                    0.065,
                )
                ellipse(
                    "Bow wing",
                    chest(sign * 0.034, 0.515, 0.088),
                    (0.031, 0.014, 0.023),
                    a,
                    R(0, -sign * 19, 0),
                    "Torso",
                )
            ellipse(
                "Bow knot",
                chest(0, 0.515, 0.100),
                (0.023, 0.020, 0.025),
                a,
                source="Torso",
            )
            for z in (0.452, 0.402):
                ellipse(
                    "Shirt stud",
                    chest(0, z, 0.069),
                    (0.008, 0.007, 0.009),
                    ink,
                    source="Torso",
                )
            for sign in (-1, 1):
                ellipse(
                    "Coat tail",
                    (sign * 0.083, 0.280, 0.252),
                    (0.120, 0.047, 0.108),
                    p,
                    R(-18, sign * 13, 0),
                    "Torso",
                )
        items[clothes_id] = parts
    return items
