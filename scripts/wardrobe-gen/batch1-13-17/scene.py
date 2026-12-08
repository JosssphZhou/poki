"""Bear rig and fitting pose. All geometry is in Blender Z-up metres."""

import json
import math

import bpy
from catalog import MODEL
from mathutils import Matrix, Vector


def load_bear(source):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    clips = json.loads((MODEL / "PokiBear-clips.json").read_text())
    bpy.context.scene.render.fps = clips["fps"]
    bpy.ops.import_scene.gltf(filepath=str(source), bone_heuristic="BLENDER")
    rig = next(obj for obj in bpy.context.scene.objects if obj.type == "ARMATURE")
    rig.animation_data.use_nla = False
    return rig, clips


def turn(bone, rotation):
    pivot = Matrix.Translation(bone.head)
    bone.matrix = pivot @ rotation.to_4x4() @ pivot.inverted() @ bone.matrix
    bpy.context.view_layer.update()


def set_pose(rig, clips, pose):
    scene = bpy.context.scene
    anim = rig.animation_data
    anim.action = bpy.data.actions["PokiR13Timeline"]
    anim.action_slot = anim.action.slots[0]
    frame = clips["design_hello_frame"] if pose == "wave" else clips["clips"]["idle"][0]
    scene.frame_set(frame)
    # Detach the sampled action so subsequent dependency-graph updates retain the pose.
    sample = {b.name: b.matrix_basis.copy() for b in rig.pose.bones}
    anim.action = None
    for b in rig.pose.bones:
        b.matrix_basis = sample[b.name]
    bpy.context.view_layer.update()
    if pose != "wave":
        for side, sign in (("L", 1), ("R", -1)):
            upper, fore = (rig.pose.bones[n + side] for n in ("UpperArm_", "Forearm_"))
            direction = (fore.head - upper.head).normalized()
            turn(
                upper,
                direction.rotation_difference(Vector((0.62 * sign, -0.52, -0.58)).normalized()).to_matrix(),
            )
            direction = (fore.tail - fore.head).normalized()
            turn(
                fore,
                direction.rotation_difference(Vector((-0.18 * sign, -0.62, -0.76)).normalized()).to_matrix(),
            )
    if pose == "tilt":
        turn(rig.pose.bones["Head"], Matrix.Rotation(0.15, 3, "Y"))
    if pose == "bow":
        turn(rig.pose.bones["Body"], Matrix.Rotation(0.14, 3, "X"))
        turn(rig.pose.bones["Head"], Matrix.Rotation(0.17, 3, "X"))
