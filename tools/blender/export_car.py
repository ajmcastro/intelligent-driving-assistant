"""Convert a purchased car model into the USDZ that Scene3D loads.

Run with Blender (not uv):

    /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup --disable-autoexec \
        -P tools/blender/export_car.py -- cx5|cx60|kodiaq --out App/IDA/CarModels [--preview out.png]

What it does:
  1. Loads the source file of the car (see CARS) without running scripts embedded in it.
  2. Drops cameras, lights and hidden objects, applies modifiers.
  3. Gives every mesh a *role* (paint, glass, tyre, ...) from its material or object name,
     joins all meshes of one role into one object named after the role, and decimates heavy roles.
  4. Puts the car on the ground (z = 0), centred, nose towards Blender +Y, in metres.
  5. Exports `car-<id>.usdz`. The export rotates to y-up, so the nose ends up at -z, as in Scene3D.

The app replaces each role's material with its own (paint colour, glass, ...), so the source
materials and textures are not exported. The models are licensed per user: the USDZ files are
git-ignored.
"""

import math
import re
import sys
from pathlib import Path

import bpy
from mathutils import Matrix, Vector

ROOT = Path(__file__).resolve().parents[2]
MODELS = ROOT / "models" / "cars"

# Viewport colours, only used for the preview render.
ROLE_COLOURS = {
    "paint": (0.6, 0.05, 0.05),
    "trim": (0.03, 0.03, 0.035),
    "gloss_black": (0.01, 0.01, 0.012),
    "chrome": (0.8, 0.8, 0.82),
    "glass": (0.1, 0.25, 0.35),
    "lens": (0.7, 0.85, 0.95),
    "head_light": (1.0, 1.0, 0.8),
    "tail_light": (1.0, 0.0, 0.0),
    "tyre": (0.02, 0.02, 0.02),
    "rim": (0.5, 0.5, 0.55),
    "brake": (0.3, 0.3, 0.3),
    "plate": (0.9, 0.9, 0.9),
    "interior": (0.05, 0.04, 0.035),
    "opening": (0.0, 0.0, 0.0),
}

# Per car: source file, unit scale to metres, which source axis the nose points along, rules
# mapping names to roles, and a triangle budget. A rule is (kind, regex, role), kind "obj" (object
# name), "mat" (material name) or "obj+mat" ("objregex::matregex"), case-insensitive; the first
# match wins. Objects are split by
# material first, so every piece has one material.
CARS = {
    "cx5": {
        "source": MODELS / "cx5" / "Scene.blend",
        "scale": 1.0,
        "front": "-Y",
        "rules": [
            ("mat", r"^car paint", "paint"),
            ("mat", r"^glassblack", "glass"),
            ("mat", r"^glassred|^back_red_light|^metallicred", "tail_light"),
            ("mat", r"^glass_headlight", "lens"),
            ("mat", r"^front_white_light", "head_light"),
            ("mat", r"^tire", "tyre"),
            ("mat", r"^brakedisc", "brake"),
            ("mat", r"^numberplate", "plate"),
            ("mat", r"^mirror|^metallicwhite", "chrome"),
            ("mat", r"^metallicblack02_pl", "trim"),
            ("mat", r"^metallicblack02|^black", "gloss_black"),
        ],
        "budget": 600_000,
    },
    "cx60": {
        # The FBX has real materials; the OBJ only has placeholder colours.
        "source": MODELS / "cx60" / "export" / "FBX hi poly.fbx",
        "scale": 1.0,
        "front": "-X",
        "rules": [
            ("obj", r"tire", "tyre"),
            ("mat", r"blue_paint", "paint"),
            ("obj+mat", r"headlights|logo::^glass", "lens"),  # clear covers, not tinted windows
            ("mat", r"^glass black|^glass(\.\d+)?$", "glass"),
            ("mat", r"^glasslights", "lens"),
            ("mat", r"^light$", "head_light"),
            ("mat", r"^glass_red|^red_catafot|^red$", "tail_light"),
            ("mat", r"^chrome|^mirror|silver_paint|^skyactiv_logo", "chrome"),
            ("obj", r"\brim\b", "rim"),  # after chrome: the rims are black with a chrome face
            ("mat", r"^grey gloss", "plate"),
            ("mat", r"^metaldark", "brake"),
            ("mat", r"^plate", "plate"),
            ("mat", r"^black_shiny|^black_gloss", "gloss_black"),
            ("obj", r"^interior", "interior"),
        ],
        "budget": 700_000,
    },
    "kodiaq": {
        # Same vendor and material names as the CX-5; the nose points to +X.
        "source": MODELS / "kodiaq" / "Scene.blend",
        "scale": 1.0,
        "front": "+X",
        "no_subdivision": True,  # every part has a level-2 subdivision: 5.7 M triangles
        # Black panels behind open grilles, in source coordinates: (x, y from, y to, z from, z to).
        "backings": [(2.40, -0.64, 0.64, 0.35, 0.58)],
        "rules": [
            # Rear lights and the bar across the tailgate, with their covers: red from behind.
            ("obj", r"^object434$", "tail_light"),
            ("obj+mat", r"^plane\.061$::^glassblack", "tail_light"),
            ("mat", r"^glassblack\.001", "tail_light"),
            ("obj+mat", r"^plane\.(021|067)$::^glassblack", "lens"),  # headlight covers, not windows
            # Lower grille: matte, over a black panel (`backings`); glossy, and with the empty car
            # showing through its holes, it read as silver.
            ("obj", r"^ida_backing", "opening"),
            ("obj", r"^object515(\.\d+)?$", "trim"),
            ("mat", r"^blue #", "lens"),
            ("mat", r"^car paint", "paint"),
            ("mat", r"^glassblack", "glass"),
            ("mat", r"^red_light|^metallicred", "tail_light"),
            ("mat", r"^front_white_light", "head_light"),
            ("mat", r"^tire", "tyre"),
            ("mat", r"^brakedisc", "brake"),
            ("mat", r"^numberplate", "plate"),
            ("mat", r"^mirror|^metallicwhite", "chrome"),
            ("obj", r"^interior$", "interior"),
            ("mat", r"^metallicblack02_pl", "trim"),
            ("mat", r"^metallicblack02|^black", "gloss_black"),
        ],
        "budget": 500_000,
    },
}

# Least share of triangles a role keeps: reflections show every wobble in paint and glass, and
# wheels are seen up close.
MIN_RATIO = {"paint": 0.5, "glass": 0.4, "tyre": 0.3, "rim": 0.3}


def load(path: Path) -> None:
    if path.suffix == ".blend":
        bpy.ops.wm.open_mainfile(filepath=str(path), load_ui=False, use_scripts=False)
        return
    bpy.ops.wm.read_factory_settings(use_empty=True)
    if path.suffix.lower() == ".fbx":
        bpy.ops.import_scene.fbx(filepath=str(path))
    else:
        # OBJ files are y-up; Blender's default import turns them z-up. "front" handles the rest.
        bpy.ops.wm.obj_import(filepath=str(path))


def role_for(obj, car) -> str:
    mat = obj.material_slots[0].material.name if obj.material_slots and obj.material_slots[0].material else ""
    for kind, pattern, role in car["rules"]:
        if kind == "obj+mat":
            obj_re, mat_re = pattern.split("::")
            hit = re.search(obj_re, obj.name, re.I) and re.search(mat_re, mat, re.I)
        else:
            hit = re.search(pattern, obj.name if kind == "obj" else mat, re.I)
        if hit:
            return role
    return "trim"


def role_material(role: str):
    mat = bpy.data.materials.get(f"ida_{role}") or bpy.data.materials.new(f"ida_{role}")
    mat.diffuse_color = (*ROLE_COLOURS[role], 1.0)
    return mat


def prepare(car) -> dict[str, bpy.types.Object]:
    scene = bpy.context.scene
    # Detach everything first: a parent may be an empty that carries part of the transform (the
    # Kodiaq's wheels hang off empties scaled by 1/1000), and it is removed below.
    for obj in scene.objects:
        if obj.parent:
            world = obj.matrix_world.copy()
            obj.parent = None
            obj.matrix_world = world
    if car.get("no_subdivision"):
        # The base mesh is already detailed: subdividing it again only multiplies triangles.
        for obj in scene.objects:
            for mod in [m for m in obj.modifiers if m.type == "SUBSURF"]:
                obj.modifiers.remove(mod)
    for obj in list(scene.objects):
        if obj.type != "MESH" or obj.hide_render or obj.hide_get():
            bpy.data.objects.remove(obj, do_unlink=True)
    for i, (x, y0, y1, z0, z1) in enumerate(car.get("backings", [])):
        # The model is hollow: through a grille's holes one would see the ground under the car.
        mesh = bpy.data.meshes.new(f"ida_backing_{i}")
        mesh.from_pydata([(x, y0, z0), (x, y1, z0), (x, y1, z1), (x, y0, z1)], [], [(0, 1, 2, 3)])
        scene.collection.objects.link(bpy.data.objects.new(f"ida_backing_{i}", mesh))
    meshes = list(scene.objects)

    bpy.ops.object.select_all(action="DESELECT")
    for obj in meshes:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = meshes[0]
    bpy.ops.object.make_single_user(object=True, obdata=True)
    bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
    bpy.ops.object.convert(target="MESH")  # applies modifiers
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.separate(type="MATERIAL")
    bpy.ops.object.mode_set(mode="OBJECT")

    groups: dict[str, list] = {}
    for obj in scene.objects:
        if obj.type == "MESH":
            groups.setdefault(role_for(obj, car), []).append(obj)

    joined = {}
    for role, objs in groups.items():
        mat = role_material(role)
        for obj in objs:
            obj.data.materials.clear()
            obj.data.materials.append(mat)
            for poly in obj.data.polygons:
                poly.material_index = 0
        bpy.ops.object.select_all(action="DESELECT")
        for obj in objs:
            obj.select_set(True)
        bpy.context.view_layer.objects.active = objs[0]
        if len(objs) > 1:
            bpy.ops.object.join()
        obj = bpy.context.view_layer.objects.active
        obj.name = role
        obj.data.name = role
        joined[role] = obj
    for obj in [o for o in bpy.data.objects if o.users == 0]:
        bpy.data.objects.remove(obj)
    return joined


def orient(objs: dict, car) -> None:
    """Metres, nose to +Y, centred in x/y, wheels on z = 0."""
    turn = {"+Y": 0, "-Y": math.pi, "+X": math.pi / 2, "-X": -math.pi / 2}[car["front"]]
    m = Matrix.Rotation(turn, 4, "Z") @ Matrix.Scale(car["scale"], 4)
    for obj in objs.values():
        obj.matrix_world = m @ obj.matrix_world
    bpy.ops.object.select_all(action="SELECT")
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)

    lo, hi = Vector((1e9,) * 3), Vector((-1e9,) * 3)
    for obj in objs.values():
        for v in obj.data.vertices:
            lo = Vector(map(min, lo, v.co))
            hi = Vector(map(max, hi, v.co))
    shift = Vector((-(lo.x + hi.x) / 2, -(lo.y + hi.y) / 2, -lo.z))
    for obj in objs.values():
        obj.data.transform(Matrix.Translation(shift))
    size = hi - lo
    print(f"SIZE length={size.y:.3f} width={size.x:.3f} height={size.z:.3f}")


def triangles(obj) -> int:
    obj.data.calc_loop_triangles()
    return len(obj.data.loop_triangles)


def decimate(objs: dict, car) -> None:
    """Scale heavy roles down so the whole car fits the triangle budget."""
    counts = {role: triangles(obj) for role, obj in objs.items()}
    total = sum(counts.values())
    heavy = {r: n for r, n in counts.items() if n > 20_000}
    light = total - sum(heavy.values())
    if total > car["budget"] and heavy:
        ratio = max(0.08, (car["budget"] - light) / sum(heavy.values()))
        for role in heavy:
            obj = objs[role]
            mod = obj.modifiers.new("decimate", "DECIMATE")
            mod.ratio = max(ratio, MIN_RATIO.get(role, 0.0))
            mod.use_collapse_triangulate = True
            bpy.context.view_layer.objects.active = obj
            bpy.ops.object.modifier_apply(modifier=mod.name)
        print(f"DECIMATE ratio={ratio:.2f} on {sorted(heavy)}")
    total = 0
    for role, obj in sorted(objs.items()):
        n = triangles(obj)
        total += n
        print(f"ROLE {role:12s} tris={n}")
    print(f"TOTAL tris={total} (source {sum(counts.values())})")


def preview(path: Path) -> None:
    scene = bpy.context.scene
    scene.render.engine = "BLENDER_WORKBENCH"
    scene.display.shading.light = "STUDIO"
    scene.display.shading.color_type = "MATERIAL"
    scene.render.resolution_x, scene.render.resolution_y = 1600, 1000
    scene.render.film_transparent = False
    for name, loc in {"front": (-4.5, 6.5, 2.2), "rear": (4.5, -6.5, 2.2)}.items():
        cam = bpy.data.objects.new(name, bpy.data.cameras.new(name))
        scene.collection.objects.link(cam)
        cam.location = loc
        direction = Vector((0, 0, 0.7)) - cam.location
        cam.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
        cam.data.lens = 40
        scene.camera = cam
        scene.render.filepath = str(path.with_name(f"{path.stem}-{name}{path.suffix}"))
        bpy.ops.render.render(write_still=True)
        bpy.data.objects.remove(cam)


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else []
    car_id = argv[0]
    out = Path(argv[argv.index("--out") + 1]) if "--out" in argv else None
    shot = Path(argv[argv.index("--preview") + 1]) if "--preview" in argv else None
    car = CARS[car_id]

    load(car["source"])
    objs = prepare(car)
    orient(objs, car)
    decimate(objs, car)
    for obj in objs.values():
        bpy.context.view_layer.objects.active = obj
        obj.select_set(True)
        bpy.ops.object.shade_auto_smooth(angle=math.radians(40))
    if shot:
        preview(shot)
    if out:
        out.mkdir(parents=True, exist_ok=True)
        target = out / f"car-{car_id}.usdz"
        bpy.ops.wm.usd_export(
            filepath=str(target),
            export_materials=True,
            generate_preview_surface=True,
            export_uvmaps=False,
            export_mesh_colors=False,
            export_custom_properties=False,
            export_lights=False,
            export_cameras=False,
            convert_orientation=True,
            export_global_forward_selection="NEGATIVE_Z",
            export_global_up_selection="Y",
            triangulate_meshes=True,
            root_prim_path="/car",
        )
        print(f"WROTE {target} {target.stat().st_size / 1e6:.1f} MB")


main()
