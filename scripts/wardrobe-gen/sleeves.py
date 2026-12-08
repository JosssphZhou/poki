"""Build a sleeve between the shoulder and a wrist plane measured on the bare paw."""

import math

import bmesh
from mathutils import Vector
from mathutils.bvhtree import BVHTree
import numpy as np
from pxr import UsdSkel

RING_COUNT = 33
RING_SIZE = 64


def sleeve_shell(arm, axis, paw_cut, thickness):
    wrist = max(v.co.dot(axis) for v in arm.verts) - paw_cut
    # Span the compressed armpit before adding fabric thickness.
    hull = bmesh.new()
    points = [hull.verts.new(v.co) for v in arm.verts]
    arm.free()
    bmesh.ops.convex_hull(hull, input=points)
    bmesh.ops.delete(hull, geom=[v for v in hull.verts if not v.link_faces], context="VERTS")
    hull.normal_update()
    for v in hull.verts:
        v.co += thickness * v.normal
    surface = BVHTree.FromBMesh(hull)
    start = min(v.co.dot(axis) for v in hull.verts)
    edges = [(e.verts[0].co.copy(), e.verts[1].co.copy()) for e in hull.edges]
    hull.free()

    # Evenly spaced rings give the skin enough cross sections to bend through the wave.
    u = axis.cross(Vector((1, 0, 0))).normalized()
    v = axis.cross(u)
    angles = [i * math.tau / RING_SIZE for i in range(RING_SIZE)]
    rays = [u * math.cos(a) + v * math.sin(a) for a in angles]
    shell = bmesh.new()
    rings = []
    for row in range(RING_COUNT):
        t = row / (RING_COUNT - 1)
        level = (start + 0.0005) * (1 - t) + wrist * t
        hits = []
        for p, q in edges:
            lo, hi = p.dot(axis), q.dot(axis)
            if min(lo, hi) <= level < max(lo, hi):
                hits.append(p.lerp(q, (level - lo) / (hi - lo)))
        center = sum(hits, Vector()) / len(hits)
        rings.append([shell.verts.new(surface.ray_cast(center, direction)[0]) for direction in rays])
    # Turn the cloth back into the opening so the rolled edge meets the fur
    # even when an oblique view looks through the space beneath the binding.
    rim = [vertex.co.copy() for vertex in rings[-1]]
    center = sum(rim, Vector()) / len(rim)
    rings.append([shell.verts.new(center.lerp(point, 0.71)) for point in rim])
    shell.faces.new(tuple(reversed(rings[0])))
    for lower, upper in zip(rings, rings[1:]):
        for i in range(len(rays)):
            shell.faces.new((lower[i - 1], lower[i], upper[i], upper[i - 1]))
    bmesh.ops.recalc_face_normals(shell, faces=shell.faces[:])
    return shell, rim


def sleeve_weights(points, sample):
    """Blend the projected bear weights around neighboring rings in the elbow crease."""
    samples = [sample(p) for p in points]
    joints = sorted({j for row in samples for j, w in row if w > 0})
    weights = np.zeros((len(points), len(joints)))
    for i, row in enumerate(samples):
        for j, w in row:
            if w:
                weights[i, joints.index(j)] += w
    grid = weights.reshape(-1, RING_SIZE, len(joints))
    for _ in range(12):
        previous = np.concatenate((grid[:1], grid[:-1]))
        following = np.concatenate((grid[1:], grid[-1:]))
        grid = (4 * grid + previous + following + np.roll(grid, 1, axis=1) + np.roll(grid, -1, axis=1)) / 8
    result = []
    for row in grid.reshape(len(points), len(joints)):
        active = sorted(zip(joints, row), key=lambda item: -item[1])[:4]
        total = sum(w for j, w in active)
        result.append([(j, w / total) for j, w in active] + [(0, 0.0)] * (4 - len(active)))
    return result


def bind_normals(points, faces):
    """Make smooth normals in the rest space of the exported skin."""
    vertices = np.asarray(points, dtype=np.float64)
    triangles = np.asarray(faces).reshape(-1, 3)
    a, b, c = (vertices[triangles[:, i]] for i in range(3))
    normals = np.cross(b - a, c - a)
    result = np.zeros_like(vertices)
    for indices in triangles.T:
        np.add.at(result, indices, normals)
    lengths = np.linalg.norm(result, axis=1, keepdims=True)
    return (result / np.maximum(lengths, 1e-12)).astype(np.float32)


def fitted_sleeve(arm, axis, cut, thickness, cuff_radius, loop_tube):
    """Fit a closed resting cuff and a rolled-back opening for the waving arm."""
    side = 1 if axis.x < 0 else -1
    # The standing paws face forward and rest against the belly. An oblique
    # opening clears its inner edge without extending the outer edge past the paw.
    tucked_axis = Vector((side * 0.583, -0.955, -0.118)).normalized()
    # A flexed wrist takes up most of the difference between long and short hems.
    tucked, edge = sleeve_shell(arm.copy(), tucked_axis, 0.057 + 0.25 * cut, thickness)
    center = sum(edge, Vector()) / len(edge)
    lateral = Vector((side * 0.7585, 0.0163, 0.6514))
    adjustment = [0.018 * (lateral - (point - center).normalized()) for point in edge]
    for i, vertex in enumerate(tucked.verts):
        row = min(1.0, (i // RING_SIZE) / (RING_COUNT - 1))
        vertex.co += adjustment[i % RING_SIZE] * row ** 4
    tucked_cuff = loop_tube([p + d for p, d in zip(edge, adjustment)], cuff_radius, segs=12, up=tucked_axis)

    # In the relaxed catalog pose the cuff follows the forearm itself. In the
    # raised pose it rolls toward the elbow. Both have the same ring topology.
    relaxed, edge = sleeve_shell(arm.copy(), axis, cut, thickness)
    relaxed_cuff = loop_tube(edge, cuff_radius, segs=12, up=axis)
    # While the palm turns away from the belly the wrist rolls under the
    # binding. Leave room over the knuckles through this intermediate turn.
    turn_axis = Vector((side * 0.484, -0.684, -0.546)).normalized()
    turning, turn_edge = sleeve_shell(arm.copy(), turn_axis, 0.020, thickness)
    for i, vertex in enumerate(turning.verts):
        row = min(1.0, (i // RING_SIZE) / (RING_COUNT - 1))
        vertex.co += turn_axis * (0.032 * row ** 4)
    turning_cuff = loop_tube([p + turn_axis * 0.032 for p in turn_edge], cuff_radius, segs=12, up=turn_axis)
    raised_axis = Vector((-0.30 * side, -0.90, -0.32)).normalized()
    wrist = min(cut, 0.062)
    weight_shell, weight_lip = sleeve_shell(arm.copy(), raised_axis, wrist + 0.007, thickness)
    weight_cuff = loop_tube(weight_lip, cuff_radius, segs=12, up=raised_axis)
    raised_cut = wrist + 0.4 * (cut - wrist) + 0.007
    raised, lip = sleeve_shell(arm, raised_axis, raised_cut, thickness)
    raised_cuff = loop_tube(lip, cuff_radius, segs=12, up=raised_axis)
    for fitting in (tucked, turning, relaxed, raised):
        for i, (vertex, target) in enumerate(zip(fitting.verts, weight_shell.verts, strict=True)):
            row = (i // RING_SIZE) / (RING_COUNT - 1)
            t = min(1.0, max(0.0, (row - 0.40) / 0.45))
            vertex.co = target.co.lerp(vertex.co, t * t * (3 - 2 * t))
    # A short hem ends higher on the same arm. Preserve the elbow's skin
    # influences so shortening the shirt cannot fold the upper sleeve inside out.
    for name, shell, cuff in (("skin_fit", weight_shell, weight_cuff),
                              ("TuckedSleeve", tucked, tucked_cuff),
                              ("TurningSleeve", turning, turning_cuff),
                              ("WaveSleeve", raised, raised_cuff)):
        for base, fitted in ((relaxed, shell), (relaxed_cuff, cuff)):
            layer = base.verts.layers.float_vector.new(name)
            for vertex, target in zip(base.verts, fitted.verts, strict=True):
                vertex[layer] = target.co
            fitted.free()
    return relaxed, relaxed_cuff


def add_sleeve_shapes(stage, mesh, points, offsets, faces):
    if not offsets:
        return
    base = np.asarray(points, dtype=np.float32)
    normals = bind_normals(base, faces)
    names, targets = [], []
    for name, displacements in offsets.items():
        indices = list(displacements)
        delta = np.array(list(displacements.values()), dtype=np.float32)
        raised = base.copy()
        raised[indices] += delta
        shape = UsdSkel.BlendShape.Define(stage, mesh.GetPath().AppendChild(name))
        shape.CreatePointIndicesAttr().Set(indices)
        shape.CreateOffsetsAttr().Set(delta)
        shape.CreateNormalOffsetsAttr().Set((bind_normals(raised, faces) - normals)[indices])
        names.append(name)
        targets.append(shape.GetPath())
    binding = UsdSkel.BindingAPI.Apply(mesh.GetPrim())
    binding.CreateBlendShapesAttr().Set(names)
    binding.CreateBlendShapeTargetsRel().SetTargets(targets)


def sleeve_targets(mesh, surface, offsets):
    if not surface.startswith("Arm."):
        return []
    targets = []
    for name in ("TuckedSleeve", "TurningSleeve", "WaveSleeve"):
        if layer := mesh.attributes.get(name):
            targets.append((layer, offsets.setdefault(name + "_" + surface[-1], {})))
    return targets
