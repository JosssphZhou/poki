"""Garment palette and fitting pose."""

import json
import math
from pathlib import Path

import bpy
from mathutils import Matrix, Vector

ROOT = Path(__file__).resolve().parents[3]
BEAR = ROOT / "native/ios-app/Poki/Bear"
MODEL = BEAR / "Model"
SETS = [
    (18, "snorkel_mask", "wetsuit", "35A7B8", "FFCB57"),
    (19, "fire_helmet", "rescue_coat", "E5564C", "FFD45E"),
    (20, "straw_hat", "overalls", "78B388", "F7D168"),
    (21, "vr_visor", "tech_bomber", "7D8CA3", "56D8F5"),
    (22, "top_hat", "tuxedo", "343B4E", "F2C96B"),
]


def linear(hex_color):
    rgb = [int(hex_color[i : i + 2], 16) / 255 for i in (0, 2, 4)]
    return tuple(
        v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in rgb
    )


def load_bear(glb):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.fps = 30
    bpy.ops.import_scene.gltf(filepath=str(glb))
    return next(o for o in scene.objects if o.type == "ARMATURE")


def turn(bone, rotation):
    bone.matrix = Matrix.LocRotScale(
        bone.head, rotation @ bone.matrix.to_quaternion(), bone.matrix.to_scale()
    )
    bpy.context.view_layer.update()


def pose(rig, kind):
    clips = json.loads((MODEL / "PokiBear-clips.json").read_text())
    action = bpy.data.actions["PokiR13Timeline"]
    rig.animation_data.action = action
    rig.animation_data.action_slot = action.slots[0]
    frame = clips["design_hello_frame"] if kind == "wave" else clips["clips"]["idle"][0]
    bpy.context.scene.frame_set(frame)
    rig.animation_data.action = None
    if kind != "wave":
        for side, sign in (("L", 1), ("R", -1)):
            upper = rig.pose.bones["UpperArm_" + side]
            fore = rig.pose.bones["Forearm_" + side]
            upper_direction = Vector((0.62 * sign, -0.52, -0.58)).normalized()
            turn(
                upper,
                (fore.head - upper.head)
                .normalized()
                .rotation_difference(upper_direction),
            )
            fore_direction = Vector((-0.18 * sign, -0.62, -0.76)).normalized()
            turn(
                fore,
                (fore.tail - fore.head)
                .normalized()
                .rotation_difference(fore_direction),
            )
    if kind in ("tilt", "bow"):
        if kind == "bow":
            turn(
                rig.pose.bones["Body"],
                Matrix.Rotation(math.radians(8), 3, "X").to_quaternion(),
            )
        axis, angle = ("Y", 8.5) if kind == "tilt" else ("X", 9.5)
        turn(
            rig.pose.bones["Head"],
            Matrix.Rotation(math.radians(angle), 3, axis).to_quaternion(),
        )
