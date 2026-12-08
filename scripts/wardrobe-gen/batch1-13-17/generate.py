"""blender -b --python-exit-code 1 -P generate.py -- /path/to/PokiBear_r15.glb

Write the five garment packages in bind pose.
"""

import collections
import sys
import tempfile
from pathlib import Path

import bpy
from mathutils import Matrix, Vector
from mathutils.bvhtree import BVHTree
from mathutils.geometry import barycentric_transform
from pxr import Gf, Sdf, Usd, UsdGeom, UsdShade, UsdSkel, UsdUtils

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.append(str(Path(__file__).resolve().parent.parent))
from sleeves import add_sleeve_shapes, bind_normals, sleeve_targets, sleeve_weights
from catalog import MODEL, OUTFITS, SETS
from designs import DESIGNS, Costume
from scene import load_bear, set_pose


def skin_surface(obj, deps, names):
    posed = obj.evaluated_get(deps)
    mesh = posed.to_mesh()
    mesh.calc_loop_triangles()
    triangles = [tuple(t.vertices) for t in mesh.loop_triangles]
    points = [posed.matrix_world @ v.co for v in mesh.vertices]
    indices = {g.index: names.index(g.name) for g in obj.vertex_groups if g.name in names}
    weights = [
        {indices[g.group]: g.weight for g in v.groups if g.group in indices and g.weight > 0}
        for v in mesh.vertices
    ]
    posed.to_mesh_clear()
    return BVHTree.FromPolygons(points, triangles, all_triangles=True), points, triangles, weights


BASIS = [Vector((1, 0, 0)), Vector((0, 1, 0)), Vector((0, 0, 1))]
ZERO = Matrix([[0.0] * 4 for _ in range(4)])


def influence(point, surface):
    tree, coords, triangles, weights = surface
    closest, _, face, _ = tree.find_nearest(point)
    indices = triangles[face]
    factors = barycentric_transform(closest, *(coords[i] for i in indices), *BASIS)
    values = collections.defaultdict(float)
    for index, factor in zip(indices, factors):
        for joint, weight in weights[index].items():
            values[joint] += max(0.0, factor) * weight
    active = sorted(values.items(), key=lambda pair: -pair[1])[:4]
    total = sum(weight for _, weight in active)
    if total <= 0:
        raise ValueError(f"No skin influence at {point}")
    return [(j, w / total) for j, w in active] + [(0, 0.0)] * (4 - len(active))


def export_piece(key, parts, source, rig, surfaces, directory):
    stage = Usd.Stage.CreateNew(str(directory / (key + ".usdc")))
    UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.z)
    UsdGeom.SetStageMetersPerUnit(stage, 1)
    stage.SetDefaultPrim(UsdGeom.Xform.Define(stage, "/Outfit").GetPrim())
    root = UsdSkel.Root.Define(stage, "/Outfit/Rig")
    skeleton = UsdSkel.Skeleton.Define(stage, "/Outfit/Rig/PokiBearRig")
    joints = source.GetJointsAttr().Get()
    names = [str(j).split("/")[-1] for j in joints]
    skeleton.CreateJointsAttr().Set(joints)
    skeleton.CreateBindTransformsAttr().Set(source.GetBindTransformsAttr().Get())
    skeleton.CreateRestTransformsAttr().Set(source.GetRestTransformsAttr().Get())
    # The GLB importer can reorient each bone; its pose/rest quotient cancels that basis change.
    deforms = [rig.pose.bones[n].matrix @ rig.data.bones[n].matrix_local.inverted() for n in names]
    groups = {}
    for obj, surface in parts:
        if obj.name.endswith("_Torso") and len(obj.data.polygons) > 3600:
            decimate = obj.modifiers.new("Keep silhouette", "DECIMATE")
            decimate.ratio = 3600 / len(obj.data.polygons)
        deps = bpy.context.evaluated_depsgraph_get()
        if surface == "Torso":
            # The posed palms sit close to the belly. Fit every overlapping layer
            # to the same underlying surface, preserving their depth ordering.
            for vertex in obj.data.vertices:
                nearest = surfaces[surface][0].find_nearest(vertex.co)[0]
                vertex.co = nearest.lerp(vertex.co, 0.22)
            obj.data.update()
        evaluated = obj.evaluated_get(deps)
        mesh = evaluated.to_mesh()
        mesh.calc_loop_triangles()
        color = obj.data.materials[0]
        points, offsets, faces, indices, weights = groups.setdefault(color, ([], {}, [], [], []))
        start = len(points)
        targets = sleeve_targets(mesh, surface, offsets)
        skin_fit = mesh.attributes.get("skin_fit")
        fitting_points = [skin_fit.data[v.index].vector if skin_fit else evaluated.matrix_world @ v.co
                          for v in mesh.vertices]
        smoothed = None
        if "_Sleeve_" in obj.name:
            smoothed = sleeve_weights(fitting_points,
                                      lambda p: influence(p, surfaces[surface]))
        for v in mesh.vertices:
            point = evaluated.matrix_world @ v.co
            pairs = smoothed[v.index] if smoothed is not None else influence(fitting_points[v.index], surfaces[surface])
            transform = sum((deforms[j] * w for j, w in pairs if w), ZERO).inverted()
            rest = transform @ point
            for layer, displacements in targets:
                displacements[start + v.index] = transform @ layer.data[v.index].vector - rest
            points.append(Gf.Vec3f(*rest))
            indices.extend(j for j, w in pairs)
            weights.extend(w for j, w in pairs)
        faces.extend(start + i for tri in mesh.loop_triangles for i in tri.vertices)
        evaluated.to_mesh_clear()
    for color, (points, offsets, faces, indices, weights) in groups.items():
        mesh = UsdGeom.Mesh.Define(stage, root.GetPath().AppendChild(color.name))
        mesh.CreatePointsAttr().Set(points)
        mesh.CreateNormalsAttr().Set(bind_normals(points, faces))
        add_sleeve_shapes(stage, mesh, points, offsets, faces)
        mesh.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
        mesh.CreateFaceVertexCountsAttr().Set([3] * (len(faces) // 3))
        mesh.CreateFaceVertexIndicesAttr().Set(faces)
        mesh.CreateSubdivisionSchemeAttr().Set(UsdGeom.Tokens.none)
        mesh.CreateDoubleSidedAttr().Set(True)
        mesh.CreateExtentAttr().Set(UsdGeom.PointBased.ComputeExtent(points))
        bind = UsdSkel.BindingAPI.Apply(mesh.GetPrim())
        bind.CreateSkeletonRel().SetTargets([skeleton.GetPath()])
        bind.CreateGeomBindTransformAttr().Set(Gf.Matrix4d(1))
        bind.CreateJointIndicesPrimvar(False, 4).Set(indices)
        bind.CreateJointWeightsPrimvar(False, 4).Set(weights)
        mat = UsdShade.Material.Define(stage, "/Outfit/Materials/" + color.name)
        shader = UsdShade.Shader.Define(stage, mat.GetPath().AppendChild("Surface"))
        shader.CreateIdAttr("UsdPreviewSurface")
        shader.CreateInput("diffuseColor", Sdf.ValueTypeNames.Color3f).Set(Gf.Vec3f(*color.diffuse_color[:3]))
        shader.CreateInput("roughness", Sdf.ValueTypeNames.Float).Set(0.85)
        mat.CreateSurfaceOutput().ConnectToSource(shader.ConnectableAPI(), "surface")
        UsdShade.MaterialBindingAPI.Apply(mesh.GetPrim()).Bind(mat)
    stage.GetRootLayer().Save()
    dest = OUTFITS / f"BearOutfit-{key}.usdz"
    if not UsdUtils.CreateNewUsdzPackage(Sdf.AssetPath(stage.GetRootLayer().realPath), str(dest)):
        raise OSError(dest)
    print("Exported", dest.name, dest.stat().st_size, flush=True)


def main():
    argv = sys.argv[sys.argv.index("--") + 1 :]
    rig, clips = load_bear(Path(argv[0]))
    set_pose(rig, clips, "idle")
    reference = Usd.Stage.Open(str(MODEL / "PokiBear.usdz"))
    source = next(UsdSkel.Skeleton(p) for p in reference.Traverse() if p.IsA(UsdSkel.Skeleton))
    names = [str(j).split("/")[-1] for j in source.GetJointsAttr().Get()]
    deps = bpy.context.evaluated_depsgraph_get()
    surfaces = {n: skin_surface(bpy.data.objects[n], deps, names) for n in ("Torso", "Arm.L", "Arm.R")}
    with tempfile.TemporaryDirectory() as directory:
        for spec, build_garment in zip(SETS, DESIGNS, strict=True):
            costume = Costume(spec)
            build_garment(costume)
            export_piece(costume.coat, costume.parts[costume.coat], source, rig, surfaces, Path(directory))


if __name__ == "__main__":
    main()
