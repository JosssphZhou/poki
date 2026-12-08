"""Run with blender -b --python-exit-code 1 -P generate.py -- <master.glb>."""

import collections
import pathlib
import sys
import tempfile

import bpy
from mathutils import Matrix, Vector
from mathutils.bvhtree import BVHTree
from mathutils.geometry import barycentric_transform
from pxr import Gf, Sdf, Usd, UsdGeom, UsdShade, UsdSkel, UsdUtils

sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
sys.path.append(str(pathlib.Path(__file__).resolve().parent.parent))
from sleeves import add_sleeve_shapes, bind_normals, sleeve_targets, sleeve_weights
from bear import MODEL, SETS, load_bear, pose
from outfits import build


def skin_surface(source, joint_names, dg):
    posed = source.evaluated_get(dg)
    mesh = posed.to_mesh()
    mesh.calc_loop_triangles()
    triangles = [tuple(t.vertices) for t in mesh.loop_triangles]
    points = [posed.matrix_world @ v.co for v in mesh.vertices]
    indices = {
        g.index: joint_names.index(g.name)
        for g in source.vertex_groups
        if g.name in joint_names
    }
    weights = [
        {
            indices[g.group]: g.weight
            for g in v.groups
            if g.group in indices and g.weight > 0
        }
        for v in mesh.vertices
    ]
    posed.to_mesh_clear()
    return (
        BVHTree.FromPolygons(points, triangles, all_triangles=True),
        points,
        triangles,
        weights,
    )


BASIS = [Vector((1, 0, 0)), Vector((0, 1, 0)), Vector((0, 0, 1))]


def influence(point, surface):
    tree, points, triangles, weights = surface
    closest, normal, face, _ = tree.find_nearest(point)
    indices = triangles[face]
    factors = barycentric_transform(closest, *(points[i] for i in indices), *BASIS)
    values = collections.defaultdict(float)
    for index, factor in zip(indices, factors):
        for joint, weight in weights[index].items():
            values[joint] += max(0.0, factor) * weight
    active = sorted(values.items(), key=lambda pair: pair[1], reverse=True)[:4]
    total = sum(value for _, value in active)
    assert total > 0
    active += [(active[0][0], 0.0)] * (4 - len(active))
    return [j for j, _ in active], [w / total for _, w in active], normal


def make_material(stage, source):
    material = UsdShade.Material.Define(stage, "/Outfit/Materials/" + source.name)
    shader = UsdShade.Shader.Define(stage, material.GetPath().AppendChild("Surface"))
    shader.CreateIdAttr("UsdPreviewSurface")
    rgba = source.diffuse_color
    shader.CreateInput("diffuseColor", Sdf.ValueTypeNames.Color3f).Set(
        Gf.Vec3f(*rgba[:3])
    )
    shader.CreateInput("roughness", Sdf.ValueTypeNames.Float).Set(source.roughness)
    shader.CreateInput("metallic", Sdf.ValueTypeNames.Float).Set(source.metallic)
    shader.CreateInput("opacity", Sdf.ValueTypeNames.Float).Set(rgba[3])
    material.CreateSurfaceOutput().ConnectToSource(shader.ConnectableAPI(), "surface")
    return material


def export_piece(key, parts, source_skel, deforms, surfaces, work):
    stage = Usd.Stage.CreateNew(str(work / f"{key}.usdc"))
    UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.z)
    UsdGeom.SetStageMetersPerUnit(stage, 1)
    stage.SetDefaultPrim(UsdGeom.Xform.Define(stage, "/Outfit").GetPrim())
    root = UsdSkel.Root.Define(stage, "/Outfit/Rig")
    skel = UsdSkel.Skeleton.Define(stage, "/Outfit/Rig/PokiBearRig")
    joints = source_skel.GetJointsAttr().Get()
    skel.CreateJointsAttr().Set(joints)
    skel.CreateBindTransformsAttr().Set(source_skel.GetBindTransformsAttr().Get())
    skel.CreateRestTransformsAttr().Set(source_skel.GetRestTransformsAttr().Get())
    dg = bpy.context.evaluated_depsgraph_get()
    zero = Matrix([[0.0] * 4 for _ in range(4)])
    groups = {}
    for obj, surface in parts:
        is_sleeve = obj.name.startswith("Arm.") and " sleeve" in obj.name
        if obj.get("follow_skin_normal") and len(obj.data.polygons) > 2200:
            decimate = obj.modifiers.new("Mobile silhouette", "DECIMATE")
            decimate.ratio = 2200 / len(obj.data.polygons)
            bpy.context.view_layer.update()
        if surface == "Torso":
            # The posed palms sit close to the belly. Fit every overlapping layer
            # to the same underlying surface, preserving their depth ordering.
            for vertex in obj.data.vertices:
                nearest = surfaces[surface][0].find_nearest(vertex.co)[0]
                vertex.co = nearest.lerp(vertex.co, 0.22)
            obj.data.update()
        evaluated = obj.evaluated_get(dg)
        mesh = evaluated.to_mesh()
        if not mesh.polygons:
            evaluated.to_mesh_clear()
            continue
        mesh.calc_loop_triangles()
        mat = obj.data.materials[0]
        points, offsets, faces, indices, weights = groups.setdefault(
            mat, ([], {}, [], [], [])
        )
        start = len(points)
        targets = sleeve_targets(mesh, surface, offsets)
        skin_fit = mesh.attributes.get("skin_fit")
        fitting_points = [skin_fit.data[v.index].vector if skin_fit else evaluated.matrix_world @ v.co
                          for v in mesh.vertices]
        smoothed = None
        if is_sleeve:
            def sample(point):
                ids, weights, _ = influence(point, surfaces[surface])
                return list(zip(ids, weights))
            smoothed = sleeve_weights(fitting_points, sample)
        for vert in mesh.vertices:
            point = evaluated.matrix_world @ vert.co
            if smoothed is not None:
                js, ws = zip(*smoothed[vert.index])
            else:
                js, ws, _ = influence(fitting_points[vert.index], surfaces[surface])
            transform = sum((deforms[j] * w for j, w in zip(js, ws) if w), zero).inverted()
            rest = transform @ point
            for layer, displacements in targets:
                displacements[start + vert.index] = transform @ layer.data[vert.index].vector - rest
            points.append(Gf.Vec3f(*rest))
            indices.extend(js)
            weights.extend(ws)
        for tri in mesh.loop_triangles:
            faces.extend(start + i for i in tri.vertices)
        evaluated.to_mesh_clear()
    for mat, (points, offsets, faces, indices, weights) in groups.items():
        mesh = UsdGeom.Mesh.Define(stage, root.GetPath().AppendChild(mat.name))
        mesh.CreatePointsAttr().Set(points)
        mesh.CreateNormalsAttr().Set(bind_normals(points, faces))
        add_sleeve_shapes(stage, mesh, points, offsets, faces)
        mesh.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
        mesh.CreateFaceVertexCountsAttr().Set([3] * (len(faces) // 3))
        mesh.CreateFaceVertexIndicesAttr().Set(faces)
        mesh.CreateSubdivisionSchemeAttr().Set(UsdGeom.Tokens.none)
        mesh.CreateDoubleSidedAttr().Set(True)
        mesh.CreateExtentAttr().Set(UsdGeom.PointBased.ComputeExtent(points))
        binding = UsdSkel.BindingAPI.Apply(mesh.GetPrim())
        binding.CreateSkeletonRel().SetTargets([skel.GetPath()])
        binding.CreateGeomBindTransformAttr().Set(Gf.Matrix4d(1))
        binding.CreateJointIndicesPrimvar(False, 4).Set(indices)
        binding.CreateJointWeightsPrimvar(False, 4).Set(weights)
        UsdShade.MaterialBindingAPI.Apply(mesh.GetPrim()).Bind(
            make_material(stage, mat)
        )
    stage.GetRootLayer().Save()
    asset = MODEL / "Outfits" / f"BearOutfit-{key}.usdz"
    assert UsdUtils.CreateNewUsdzPackage(
        Sdf.AssetPath(stage.GetRootLayer().realPath), str(asset)
    )
    print(asset.name, asset.stat().st_size, flush=True)


def main(glb):
    rig = load_bear(glb)
    pose(rig, "idle")
    stage = Usd.Stage.Open(str(MODEL / "PokiBear.usdz"))
    skeleton = next(
        UsdSkel.Skeleton(p) for p in stage.Traverse() if p.IsA(UsdSkel.Skeleton)
    )
    names = [j.split("/")[-1] for j in skeleton.GetJointsAttr().Get()]
    deforms = [
        rig.pose.bones[n].matrix @ rig.data.bones[n].matrix_local.inverted()
        for n in names
    ]
    dg = bpy.context.evaluated_depsgraph_get()
    surfaces = {
        n: skin_surface(bpy.data.objects[n], names, dg)
        for n in ("Torso", "Arm.L", "Arm.R")
    }
    pieces = build(rig)
    with tempfile.TemporaryDirectory() as directory:
        for _, _, coat, _, _ in SETS:
            export_piece(coat, pieces[coat], skeleton, deforms, surfaces, pathlib.Path(directory))


if __name__ == "__main__":
    main(pathlib.Path(sys.argv[sys.argv.index("--") + 1]))
