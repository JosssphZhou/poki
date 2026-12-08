#!/usr/bin/env python3
"""Check still outfit previews on a booted iPhone 17 Pro simulator with Debug Poki installed.

Requires AXe, Pillow, and the Poki simulator helper (built from native/simulator.m).
Use a dedicated simulator. The flow changes its wardrobe and leaves the astronaut equipped.
"""

import argparse
import json
from pathlib import Path
import select
import subprocess
from time import monotonic, sleep

from PIL import Image, ImageChops


BUNDLE = "nz.zheha.poki"
WIDTH, HEIGHT = 402, 874


def until(reason, read, matches=bool):
    deadline = monotonic() + 8
    while monotonic() < deadline:
        value = read()
        if matches(value):
            return value
        sleep(0.1)
    raise AssertionError(reason)


def simctl(device, command, *args, check=True):
    options = ["--terminate-running-process"] if command == "launch" else []
    subprocess.run(["xcrun", "simctl", command, *options, device, *args],
                   check=check, stdout=subprocess.DEVNULL, stderr=None if check else subprocess.DEVNULL, timeout=90)


def screenshot(device, path):
    subprocess.run(["axe", "screenshot", "--udid", device, "--output", str(path)],
                   check=True, stdout=subprocess.DEVNULL, timeout=20)


def pixels(image, box):
    data = iter(image.crop(box).tobytes())
    return zip(data, data, data)


def read_input_reply(session):
    if not select.select([session.stdout], [], [], 20)[0]:
        raise AssertionError("Simulator input did not answer")
    line = session.stdout.readline()
    if not line:
        raise AssertionError("Simulator input closed")
    return json.loads(line)


def exercise(device, helper, output, strain, appearance, session):
    def screen_elements():
        raw = subprocess.check_output([helper], input=json.dumps({"id": device, "op": "ax"}),
                                      text=True, timeout=15)
        screen = json.loads(raw)
        return screen["elements"] if screen.get("bundle_id") == BUNDLE else []

    def find(key, elements, *, on_page=False):
        for e in elements:
            if key not in (e.get("identifier"), e.get("label")) or e["width"] <= 1:
                continue
            x, y = e["x"] + e["width"] / 2, e["y"] + e["height"] / 2
            if on_page:
                tabs = next((item for item in elements if item.get("identifier") == "wardrobe.pieces"), None)
                if tabs:
                    top = tabs["y"] + tabs["height"]
                    page = next((item for item in elements if item["depth"] == 1 and item["y"] >= top
                                 and item["height"] > 100 and item["width"] > WIDTH * 0.8), None)
                    top = page["y"] if page else top
                    bottom = page["y"] + page["height"] - 16 if page else HEIGHT - 34
                    if e["y"] < top or e["y"] + e["height"] > bottom:
                        continue
            if 0 < x < WIDTH and 0 < y < HEIGHT - 12:
                return e
        return None

    def control(key):
        return until(f"Missing {key}", lambda: find(key, screen_elements()))

    def gesture(points):
        events = []
        for phase, x, y, delay in points:
            events.append({"messageType": "IndigoDigitizerEvent", "delay_ms": delay,
                           "payload": {"pointOne": {"x": x / WIDTH, "y": y / HEIGHT},
                                       "eventType": phase, "edge": 0, "target": 0}})
        session.stdin.write(json.dumps({"events": events}) + "\n")
        session.stdin.flush()
        assert read_input_reply(session)["sent"], "Simulator did not accept the gesture"

    def touch(x, y):
        gesture([(0, x, y, 0), (2, x, y, 55)])

    def swipe(down):
        start, end = (HEIGHT - 90, HEIGHT - 300) if down else (HEIGHT - 300, HEIGHT - 90)
        points = [(0, 190, start, 0)]
        points.extend((1, 190, start + (end - start) * step / 16, 18) for step in range(1, 17))
        gesture([*points, (2, 190, end, 0)])
        sleep(0.3)

    def reveal(key):
        # Lazy rows enter the accessibility tree as the user scrolls.
        for down in (True, False):
            for _ in range(5):
                e = find(key, screen_elements(), on_page=True)
                if e:
                    return e
                swipe(down)
        raise AssertionError(f"Cannot scroll to {key}")

    def tap(key):
        e = reveal(key)
        touch(e["x"] + e["width"] / 2, e["y"] + e["height"] / 2)

    def selected(key):
        until(f"{key} was not selected", screen_elements,
              lambda elements: any(e.get("identifier") == key and e["selected"] for e in elements))

    def tap_button(identifier):
        button = control(identifier)
        touch(button["x"] + button["width"] / 2, button["y"] + button["height"] / 2)

    def preview(name):
        path = output / f"{name}.png"
        screenshot(device, path)
        with Image.open(path) as image:
            return image.convert("RGB").resize((WIDTH, HEIGHT), Image.Resampling.BOX)

    simctl(device, "ui", "appearance", appearance)
    simctl(device, "launch", BUNDLE, "-pokiChat", "working", "-uiLanguage", "en",
           "-AppleLanguages", "(en)", "-pokiStrain", strain)
    tap_button("chat.header.avatar")
    control("wardrobe.pieces")
    navigation = control("Customize Poki")
    portrait_top = round(navigation["y"] + navigation["height"] + 8)

    def toolbar(remove_all):
        # The simulator helper can expose the navigation bar without its two buttons.
        key = "wardrobe.removeAll" if remove_all else "wardrobe.close"
        button = find(key, screen_elements())
        if button:
            touch(button["x"] + button["width"] / 2, button["y"] + button["height"] / 2)
        else:
            bar = control("Customize Poki")
            touch(bar["x"] + bar["width"] * (0.82 if remove_all else 0.09), bar["y"] + bar["height"] / 2)

    def gold(image):
        return sum(r > 120 and r > 1.08 * g and g > 1.24 * b
                   for r, g, b in pixels(image, (140, portrait_top, 262, portrait_top + 78)))

    def cape(image):
        return sum(r > 85 and r > 1.35 * g and r > 1.30 * b
                   for r, g, b in pixels(image, (141, portrait_top + 111, 261, portrait_top + 176)))

    def cardigan(image):
        return sum(b > 1.3 * r and b > 1.1 * g and r < 95
                   for r, g, b in pixels(image, (141, portrait_top + 136, 261, portrait_top + 176)))

    def tab(category):
        # UIKit exposes the segmented control as one accessibility element.
        picker = control("wardrobe.pieces")
        index = ("headwear", "clothes", "set").index(category)
        touch(picker["x"] + picker["width"] * (index + 0.5) / 3, picker["y"] + picker["height"] / 2)
        until(f"Missing {category} grid", screen_elements,
              lambda elements: any((e.get("identifier") or "").startswith(f"wardrobe.{category}.")
                                   and 0 < e["x"] < WIDTH for e in elements))

    tab("set")
    expected_tiles = {f"wardrobe.set.{number}" for number in range(23)}
    seen = set()
    for page in range(6):
        elements = screen_elements()
        seen.update(key for key in expected_tiles if find(key, elements, on_page=True))
        preview(f"grid-{page}")
        if seen == expected_tiles:
            break
        swipe(True)
    assert seen == expected_tiles, f"Missing visible outfit tiles: {sorted(expected_tiles - seen)}"

    tap("wardrobe.set.0")
    selected("wardrobe.set.0")
    bare_set = preview("set-bare")
    tap("wardrobe.set.7")
    selected("wardrobe.set.7")
    assert control("wardrobe.equipped.headwear")["label"] == "Remove Crown"
    assert control("wardrobe.equipped.clothes")["label"] == "Remove Royal Cape"
    until("Little King is selected but its crown or cape is missing from the preview",
          lambda: preview("set-king"),
          lambda image: gold(image) > gold(bare_set) + 50 and cape(image) > cape(bare_set) + 50)
    tap("wardrobe.set.0")
    selected("wardrobe.set.0")
    until("The preview still wears Little King after selecting No Outfit", lambda: preview("set-removed"),
          lambda image: gold(image) <= gold(bare_set) + 10 and cape(image) <= cape(bare_set) + 10)
    tab("headwear")
    selected("wardrobe.headwear.0")
    bare = preview("bare")
    tap("wardrobe.headwear.7")
    selected("wardrobe.headwear.7")
    crown = until("Crown is selected but missing from the preview", lambda: preview("crown"),
                  lambda image: gold(image) > gold(bare) + 50)
    tab("clothes")
    tap("wardrobe.clothes.4")
    selected("wardrobe.clothes.4")
    until("Mixed preview does not show both the crown and the cardigan", lambda: preview("mixed"),
          lambda image: gold(image) > gold(bare) + 50 and cardigan(image) > cardigan(crown) + 50)
    toolbar(remove_all=True)
    selected("wardrobe.clothes.0")
    until("The preview still shows an outfit after Remove All", lambda: preview("removed"),
          lambda image: gold(image) <= gold(bare) + 10 and cardigan(image) <= cardigan(crown) + 10)
    head = (132, portrait_top, 270, portrait_top + 87)
    body = (139, portrait_top + 119, 263, portrait_top + 176)

    def difference(image, reference, box):
        delta = ImageChops.difference(image.crop(box), reference.crop(box))
        return sum(max(rgb) > 26 for rgb in pixels(delta, (0, 0, delta.width, delta.height)))

    def wear(category, number):
        tab(category)
        key = f"wardrobe.{category}.{number}"
        tap(key)
        selected(key)

    def changed(name, previous, box, minimum):
        return until(f"{name}: preview did not change", lambda: preview(name),
                     lambda frame: difference(frame, previous, box) >= minimum)

    for number in (13, 16, 18, 20, 21):
        wear("set", number)
        # A previous run can have stopped with custom colors still saved.
        if number in (16, 20):
            tab("headwear" if number == 16 else "clothes")
            reveal("Main Color")
            if any(e.get("label") == "Reset Colors" for e in screen_elements()):
                tap("Reset Colors")
                until("Original colors were not restored", screen_elements,
                      lambda items: not any(e.get("label") == "Reset Colors" for e in items))
            tab("set")
        dressed = until(f"Outfit {number} did not render both pieces", lambda: preview(f"set-{number}"),
                        lambda frame: difference(frame, bare_set, head) > 55
                        and difference(frame, bare_set, body) > 75)
        tap_button("wardrobe.equipped.headwear")
        until(f"Outfit {number}: removing headwear also changed clothes",
              lambda: preview(f"clothes-only-{number}"),
              lambda frame: difference(frame, dressed, head) > 55 and difference(frame, dressed, body) < 55)
        wear("set", 0)
        until(f"Outfit {number} was not removed", lambda: preview(f"bare-after-{number}"),
              lambda frame: difference(frame, bare_set, head) < 35 and difference(frame, bare_set, body) < 35)

    wear("headwear", 7)
    wear("clothes", 20)
    legacy_mix = until("Old crown missing from new overalls", lambda: preview("old-new-mix"),
                       lambda frame: gold(frame) > gold(bare) + 50 and difference(frame, bare, body) > 75)
    wear("headwear", 16)
    mixed = until("Cross-batch mix did not replace just the headwear", lambda: preview("cross-batch"),
                  lambda frame: difference(frame, legacy_mix, head) > 55 and difference(frame, legacy_mix, body) < 55)

    def pick_color(label, target, name):
        picker = reveal(label)
        # The color well at the trailing edge opens the picker; the row label does not.
        touch(picker["x"] + picker["width"] - picker["height"] / 2, picker["y"] + picker["height"] / 2)
        control("PopoverDismissRegion")
        # UIKit hosts the palette out of process. Identify the twelve flat swatches
        # across each grid row, independently of the simulator's system language.
        previous_grid = None

        def stationary_swatch():
            nonlocal previous_grid
            frame = preview(f"{name}-picker")
            candidates = []
            rows = {}
            centers = [round(WIDTH * (0.06 + (i + 0.5) * 0.88 / 12)) for i in range(12)]
            for y in range(HEIGHT // 3, HEIGHT - 30, 6):
                colors = [frame.getpixel((x, y)) for x in centers]
                if len(set(colors)) < 9 or not all(
                    frame.getpixel((x + 4, y + 3)) == rgb and frame.getpixel((x - 4, y - 3)) == rgb
                    for x, rgb in zip(centers, colors)
                ):
                    continue
                rows.setdefault(tuple(colors), y)
                for x, rgb in zip(centers, colors):
                    candidates.append((sum((a - b) ** 2 for a, b in zip(rgb, target)), x, y))
            # Part of the grid is visible while the sheet is still sliding up.
            ready = len(rows) >= 9 and rows == previous_grid
            previous_grid = rows
            return min(candidates) if ready else None

        _, x, y = until("Native color grid did not settle", stationary_swatch)
        touch(x, y)
        touch(WIDTH / 2, portrait_top + 45)
        control("wardrobe.pieces")

    for slot, box, other in (("headwear", head, body), ("clothes", body, head)):
        tab(slot)
        last = mixed
        for label, target in (("Main Color", (238, 0, 220)), ("Accent Color", (0, 255, 32))):
            name = f"{slot}-{label.split()[0].lower()}"
            pick_color(label, target, name)
            last = until(f"{name} did not recolor just its piece", lambda: preview(name),
                         lambda frame: difference(frame, last, box) >= 8 and difference(frame, mixed, other) < 55)
        tap("Reset Colors")
        until(f"{slot} did not return to original tints", lambda: preview(f"{slot}-reset"),
              lambda frame: difference(frame, mixed, box) < 9)
    toolbar(remove_all=True)
    selected("wardrobe.clothes.0")
    until("Remove All left part of the mixed outfit", lambda: preview("mixed-removed"),
          lambda frame: difference(frame, bare, head) < 35 and difference(frame, bare, body) < 35)
    wear("set", 13)
    changed("astronaut-equipped", bare, body, 75)
    toolbar(remove_all=False)
    control("chat.header.avatar")
    print(f"PASS ({appearance}, {strain}): 23 tiles, presets, mixed pieces, both color channels, reset and removal.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", help="dedicated, booted simulator UDID")
    parser.add_argument("helper", type=Path, help="path to the Poki simulator executable")
    parser.add_argument("output", type=Path, help="directory for screenshots")
    parser.add_argument("--strain", choices=("lowPower", "hot"), default="lowPower")
    parser.add_argument("--appearance", choices=("light", "dark"), default="light")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    try:
        with subprocess.Popen([args.helper.resolve(), "--hid-session", args.device], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True) as session:
            assert read_input_reply(session)["ready"], "Simulator input did not initialize"
            exercise(args.device, args.helper.resolve(), args.output, args.strain, args.appearance, session)
    except (AssertionError, subprocess.SubprocessError):
        screenshot(args.device, args.output / "failure.png")
        tree = subprocess.run([args.helper.resolve()], input=json.dumps({"id": args.device, "op": "ax"}),
                              text=True, capture_output=True, timeout=15)
        if tree.returncode == 0:
            (args.output / "failure-elements.json").write_text(tree.stdout)
        raise
    finally:
        simctl(args.device, "terminate", BUNDLE, check=False)
