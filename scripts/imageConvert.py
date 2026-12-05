import sys
import os.path
import argparse
from PIL import Image

#-----------------------------------------------------------------------------
# Convert a PNG to Apple II low-res data (asm source on stdout)
#
#   imageConvert.py --level --id N input.png output.png
#       Level: 128 x 48, every pixel must be an exact Apple II color or one
#       of the marker colors below. Writes the level data that game.asm
#       includes (levelBgColor, levelSpikeColor, levelId, levelShadowColor, the obj* tables
#       and background). N (0..255) is the level's unique id, which picks
#       its event handler in game.asm (levelHandlerLo/Hi).
#       output.png is the converted image (markers replaced) for checking.
#
#   imageConvert.py --rect X Y W H --label name input.png
#       Art rectangle for copyRect (e.g. a title animation frame drawn as
#       a copy of the level): the W x H pixels at (X, Y). Y and H must be
#       even (copyRect copies whole bytes) and every pixel in it must be an
#       exact Apple II color (no markers). Writes the constants NAME_X,
#       NAME_Y, NAME_WIDTH, NAME_HEIGHT (name in upper case with _ between
#       words, e.g. titleHole1 -> TITLE_HOLE1_X) and the label name: H/2
#       rows of W bytes, each byte = 2 pixel rows (low nibble = top), the
#       same layout as the background.
#-----------------------------------------------------------------------------

APPLE2_PALETTE = [
    (0,   0,   0  ),    # 0 black
    (153, 3,   95 ),    # 1 red(ish)
    (66,  4,   225),    # 2 dark blue
    (202, 19,  254),    # 3 purple
    (0,   115, 16 ),    # 4 dark green
    (127, 127, 127),    # 5 gray 1
    (36,  151, 244),    # 6 medium blue
    (170, 162, 255),    # 7 light blue
    (79,  81,  1  ),    # 8 brown
    (240, 92,  0  ),    # 9 orange
    (128, 128, 128),    # A gray 2 (1 off gray 1 so levels can tell them apart)
    (255, 133, 225),    # B pink
    (18,  202, 7  ),    # C light green
    (206, 212, 19 ),    # D yellow
    (81,  245, 149),    # E aqua
    (255, 255, 255),    # F white
]

#-----------------------------------------------------------------------------
# Level marker colors (chosen to look distinct from the 16 Apple II colors)
#
#   MARK        one color for several markers, told apart by the shape of
#               each 4-connected group (groups must not touch each other):
#     1 pixel   spike color (at most one lone pixel that isn't a switch
#               end, see below): the pixel to its left is the spike color.
#               The marker becomes a spike too, so put it at the end of a
#               row of spikes. None = no spikes: levelSpikeColor = $FF,
#               which matches no color (noted on stderr)
#     2 x 2     background color (exactly one): the pixel to the left of
#               its top left is the background color. Becomes background
#     1w x 2h   checkpoint: the bottom 2 pixels of a 1 pixel wide column in
#               its color (at least 3 high), standing on solid ground. The
#               bottom pixel is where the player respawns
#     2w x 1h   crumbling ledge: the 2 pixels at one end of a 1 pixel high
#               row in its color (at least 3 wide). The color is taken from
#               the pixel beyond the marker. If both sides of the marker are
#               colored (e.g. a ledge from wall to wall), the side that is
#               1 pixel high is the ledge
#     switch    two 1 pixel markers with one pixel of the switch color
#               between them, in a row (horizontal switch) or a column
#               (vertical switch). Becomes 3 solid pixels of that color.
#               Pressing it posts EVT_SWITCH (what it does is up to the
#               level's event handler). Not white, the background or the
#               spike color. A lone pixel 2 away from two others is an
#               error (can't tell which pair is the switch)
#     3x3 L    lock the screen (no scrolling): the left column and bottom
#               row of a 3x3. Its middle column is the screen's center
#               column (20), so wall in the 40 columns around it. Becomes
#               background. At most one
#     3x3 ring  shadow color (at most one): the 8 pixels around a pixel of
#               the shadow color. Shadow pixels aren't solid (a second
#               background color, e.g. a ghost ledge or a wall to walk
#               through). Becomes the shadow color. Not the background or
#               spike color, and no object may be that color. Without a
#               ring levelShadowColor = the background color
#   MARK_PATH   moving platform path (MARK_PATH2 works the same, so paths
#   MARK_PATH2  can touch if they alternate colors): fill the pixels the
#               platform sweeps that it doesn't start on. The shape sets the
#               direction:
#                 horizontal: a single row on the platform's row, beside it
#                             (platforms must be at least 2 wide)
#                 bullet:     a single pixel at one end of a horizontal
#                             path; it fires toward the other end. Use the
#                             spike color to kill, any other color pushes
#                 vertical:   a rectangle exactly as wide as the platform,
#                             directly above and/or below it (platforms
#                             must be at least 2 wide)
#                 drip:       a 1 wide vertical path with the drip pixel
#                             at the top. Use the spike color for poison
#                             (kills), any other color is harmless.
#                             Drips (and vertical platforms starting at
#                             the top) can sit side by side if their path
#                             colors alternate
#                 geyser:     a 1 wide vertical path with the geyser
#                             pixel at the bottom (it may be part of a
#                             wider row of its color, e.g. a lava pool's
#                             surface). It shoots up as a column to the
#                             top of the path and falls back. Spike color
#                             kills; any other color lifts the player (so
#                             the row above the path must be open)
#
# Player start: the level must have exactly one lone white (COLOR_WHITE)
# pixel, i.e. with no white among its 8 neighbors. It becomes background.
# White pixels touching other white pixels are ordinary level pixels
# (e.g. highlights). With nothing solid under the start the player starts
# falling (e.g. dropping in at the top of a level); it just can't be
# standing on a spike.
#
# A platform is a strip of one color, 1 pixel high, touching its path.
# Each connected blob of same colored path pixels belongs to one platform
# (a platform in the middle of its path has a blob on each side), so
# different platforms' paths must not touch unless they are different path
# colors. If a blob could belong to more than one
# strip (e.g. a path that ends against a wall), the platform is the strip
# with path on both sides, or else the only strip that is 1 pixel high.
#
# All other markers and platforms become the background color in the data
# (platforms are drawn by initObjects).
# Platforms start moving away from the end they're at: right/down
# (objDir = 1), unless they start at the right/bottom end ($FF).
#-----------------------------------------------------------------------------

MARK       = (128, 255, 0  )    # chartreuse (palette index 16)
MARK_PATH  = (0,   255, 255)    # cyan       (palette index 17)
MARK_PATH2 = (255, 0,   128)    # rose       (palette index 18)

MARKERS = {MARK: 'mark', MARK_PATH: 'path', MARK_PATH2: 'path2'}
PATH_MARKERS = ('path', 'path2')

COLOR_WHITE = 0xF                # a lone white pixel marks the player start

LEVEL_W, LEVEL_H = 128, 48
OBJ_TABLE_SIZE = 30                     # entries in each obj* table (fixed):
                                        # 8 header bytes + 8 tables x 30 = 248,
                                        # leaving 8 of the 256 byte header page
                                        # free for new level state
LEVEL_DATA_SIZE = 0x100 + LEVEL_W * LEVEL_H // 2    # header page + background


class LevelError(Exception):
    pass


def palette_image():
    p_img = Image.new('P', (1, 1))
    flat = [c for rgb in APPLE2_PALETTE for c in rgb]
    p_img.putpalette(flat * 16)
    return p_img


#-----------------------------------------------------------------------------
# Art rectangle conversion (--rect)
#-----------------------------------------------------------------------------

def const_name(label):
    """camelCase label -> UPPER_SNAKE constant prefix (titleHole1 -> TITLE_HOLE1)"""
    out = ""
    for i, c in enumerate(label):
        if c.isupper() and i > 0 and not label[i - 1].isupper():
            out += "_"
        out += c.upper()
    return out


def convert_rect(infile, x0, y0, w, h, label):
    im = Image.open(infile).convert('RGB')
    iw, ih = im.size
    if w < 1 or h < 2:
        raise LevelError(f"rectangle {w} x {h} is too small (at least 1 wide, 2 high)")
    if y0 % 2 or h % 2:
        raise LevelError(f"rectangle Y ({y0}) and height ({h}) must be even "
                         f"(copyRect copies whole bytes of 2 rows)")
    if x0 < 0 or y0 < 0 or x0 + w > iw or y0 + h > ih:
        raise LevelError(f"rectangle ({x0},{y0}) {w} x {h} doesn't fit in the "
                         f"{iw} x {ih} image")
    lookup = {rgb: i for i, rgb in enumerate(APPLE2_PALETTE)}
    pix = {}
    for y in range(y0, y0 + h):
        for x in range(x0, x0 + w):
            rgb = im.getpixel((x, y))
            if rgb not in lookup:
                what = "a marker" if rgb in MARKERS else "not an Apple II color"
                raise LevelError(f"pixel ({x},{y}) color {rgb} is {what}")
            pix[x, y] = lookup[rgb]

    name = const_name(label)
    print("; " + "-" * 76)
    print(f"; Art rectangle generated by imageConvert.py --rect from {os.path.basename(infile)}")
    print("; Don't edit, edit the PNG")
    print(";")
    print(f"; ({x0},{y0}) {w} x {h} pixels for copyRect: {h // 2} rows of {w} bytes,")
    print("; each byte = 2 pixel rows (low nibble = top), like the background")
    print("; " + "-" * 76)
    print()
    print(f"{name}_X = {x0}")
    print(f"{name}_Y = {y0}")
    print(f"{name}_WIDTH = {w}")
    print(f"{name}_HEIGHT = {h}")
    print()
    print(f"{label}:")
    for y in range(y0, y0 + h, 2):
        row = [pix[x, y] | (pix[x, y + 1] << 4) for x in range(x0, x0 + w)]
        print("    .byte   " + ",".join(f"${b:02X}" for b in row) + f"    ; rows {y}, {y + 1}")


#-----------------------------------------------------------------------------
# Level conversion
#-----------------------------------------------------------------------------

def read_level(infile):
    """Return pix[y][x]: 0..15 for Apple colors, or a marker name"""
    im = Image.open(infile).convert('RGB')
    if im.size != (LEVEL_W, LEVEL_H):
        raise LevelError(f"level must be {LEVEL_W}x{LEVEL_H}, got {im.size[0]}x{im.size[1]}")
    lookup = {rgb: i for i, rgb in enumerate(APPLE2_PALETTE)}
    lookup.update(MARKERS)
    pix = []
    for y in range(LEVEL_H):
        row = []
        for x in range(LEVEL_W):
            rgb = im.getpixel((x, y))
            if rgb not in lookup:
                raise LevelError(f"pixel ({x},{y}) color {rgb} is not an Apple II or marker color")
            row.append(lookup[rgb])
        pix.append(row)
    return pix


def find_start(pix):
    """Position of the single lone white pixel (no white among its 8 neighbors)"""
    def white(x, y):
        return 0 <= x < LEVEL_W and 0 <= y < LEVEL_H and pix[y][x] == COLOR_WHITE
    lone = [(x, y) for y in range(LEVEL_H) for x in range(LEVEL_W)
            if white(x, y) and not any(white(x + dx, y + dy)
                                       for dx in (-1, 0, 1) for dy in (-1, 0, 1) if dx or dy)]
    if len(lone) != 1:
        raise LevelError(f"need exactly one lone white pixel (player start), found "
                         f"{len(lone)}: {lone}")
    return lone[0]


def path_blobs(pix):
    """4-connected groups of same colored path pixels: (marker, set of (x, y))"""
    return [(m, blob) for m in PATH_MARKERS for blob in marker_blobs(pix, m)]


def marker_blobs(pix, marker):
    """4-connected groups of `marker` pixels, each a set of (x, y)"""
    seen = set()
    blobs = []
    for y in range(LEVEL_H):
        for x in range(LEVEL_W):
            if pix[y][x] != marker or (x, y) in seen:
                continue
            blob = set()
            todo = [(x, y)]
            seen.add((x, y))
            while todo:
                cx, cy = todo.pop()
                blob.add((cx, cy))
                for nx, ny in ((cx - 1, cy), (cx + 1, cy), (cx, cy - 1), (cx, cy + 1)):
                    if (0 <= nx < LEVEL_W and 0 <= ny < LEVEL_H and (nx, ny) not in seen
                            and pix[ny][nx] == marker):
                        seen.add((nx, ny))
                        todo.append((nx, ny))
            blobs.append(blob)
    return blobs


def find_platforms(pix, bg):
    """
    Match each path blob to the platform strip it belongs to.
    Returns a list of object dicts (OBJ_HPLAT / OBJ_VPLAT).
    """

    def is_color(x, y):
        return 0 <= x < LEVEL_W and 0 <= y < LEVEL_H and isinstance(pix[y][x], int) and pix[y][x] != bg

    def is_path(x, y, marker):
        return 0 <= x < LEVEL_W and 0 <= y < LEVEL_H and pix[y][x] == marker

    def strip_at(x, y):
        """The run of one color along row y through (x, y): (y, x0, x1, color)"""
        color = pix[y][x]
        x0, x1 = x, x
        while x0 > 0 and pix[y][x0 - 1] == color:
            x0 -= 1
        while x1 < LEVEL_W - 1 and pix[y][x1 + 1] == color:
            x1 += 1
        return (y, x0, x1, color)

    def thick_strip(strip):
        """True if any pixel of the strip has its color directly above or below
        (a pixel with path beside it doesn't count: it is another platform,
        e.g. stacked bullets)"""
        y, x0, x1, color = strip

        def beside_path(cx, cy):
            return any(0 <= nx < LEVEL_W and pix[cy][nx] in PATH_MARKERS for nx in (cx - 1, cx + 1))

        return any(0 <= cy < LEVEL_H and pix[cy][cx] == color and not beside_path(cx, cy)
                   for cx in range(x0, x1 + 1) for cy in (y - 1, y + 1))

    platforms = {}  # (orient, strip) -> [pathMin, pathMax]

    for marker, blob in path_blobs(pix):
        xs = [p[0] for p in blob]
        ys = [p[1] for p in blob]
        bx0, bx1, by0, by1 = min(xs), max(xs), min(ys), max(ys)
        where = f"path at ({bx0},{by0})..({bx1},{by1})"
        if len(blob) != (bx1 - bx0 + 1) * (by1 - by0 + 1):
            raise LevelError(f"{where} must be a single row or a rectangle")

        # (orient, strip, enclosed): strips this blob could belong to
        cands = []
        if by0 == by1:
            # Horizontal: a strip at either end of the row
            for x, step in ((bx0 - 1, -1), (bx1 + 1, 1)):
                if is_color(x, by0):
                    strip = strip_at(x, by0)
                    far = strip[1] - 1 if step < 0 else strip[2] + 1
                    cands.append(('H', strip, is_path(far, by0, marker)))
        # Vertical: a strip exactly as wide as the blob, above or below
        for y, step in ((by0 - 1, -1), (by1 + 1, 1)):
            if is_color(bx0, y):
                strip = strip_at(bx0, y)
                if step < 0 and (strip[1], strip[2]) != (bx0, bx1):
                    # Side by side platforms above alternating path colors
                    # (e.g. a row of drips): split the strip where the
                    # other path color is directly below it
                    other = 'path2' if marker == 'path' else 'path'
                    split = lambda x: x < strip[1] or x > strip[2] or pix[y + 1][x] == other
                    if split(bx0 - 1) and split(bx1 + 1):
                        strip = (y, bx0, bx1, strip[3])
                if strip[1] == bx0 and strip[2] == bx1:
                    enclosed = all(is_path(x, y + step, marker) for x in range(bx0, bx1 + 1))
                    cands.append(('V', strip, enclosed))

        if not cands and bx0 == bx1 and is_color(bx0, by1 + 1):
            # A 1 wide path on a wider row of one color (a geyser in a
            # pool): just the pixel under the path
            cands.append(('V', (by1 + 1, bx0, bx0, pix[by1 + 1][bx0]), False))
        if not cands:
            raise LevelError(f"{where} has no platform touching it (horizontal paths go beside "
                             f"the platform, vertical paths above/below it at the same width)")
        if len(cands) > 1:
            # Prefer a strip with path on both sides, else the only strip
            # that is 1 pixel high (the others are walls, ground, ...)
            enclosed = [c for c in cands if c[2]]
            thin = [c for c in cands if not thick_strip(c[1])]
            if len(enclosed) == 1:
                cands = enclosed
            elif len(thin) == 1:
                cands = thin
            else:
                strips = ", ".join(f"({s[1]}..{s[2]},{s[0]})={s[3]}" for _, s, _ in cands)
                raise LevelError(f"{where} touches more than one strip that could be its "
                                 f"platform: {strips} (put path on both sides of the "
                                 f"platform, or leave a background gap)")
        orient, strip, _ = cands[0]

        lo, hi = (bx0, bx1) if orient == 'H' else (by0, by1)
        lo = min(lo, strip[1] if orient == 'H' else strip[0])
        hi = max(hi, strip[2] if orient == 'H' else strip[0])
        other = ('V' if orient == 'H' else 'H', strip)
        if other in platforms:
            raise LevelError(f"platform at ({strip[1]},{strip[0]}) has both horizontal and "
                             f"vertical path touching it")
        span = platforms.setdefault((orient, strip), [lo, hi])
        span[0] = min(span[0], lo)
        span[1] = max(span[1], hi)

    objects = []
    for (orient, (y, x0, x1, color)), (lo, hi) in platforms.items():
        width = x1 - x0 + 1
        if orient == 'H' and width == 1:
            # 1 wide horizontal: a bullet, which starts at one end of its
            # path and moves to the other (objMin = start, objMax = end)
            if x0 == lo:
                start, end = lo, hi
            elif x0 == hi:
                start, end = hi, lo
            else:
                raise LevelError(f"bullet at ({x0},{y}) must be at one end of its path "
                                 f"(horizontal platforms must be at least 2 wide)")
            objects.append(dict(type='OBJ_BULLET', x=x0, y=y, width=1, color=color,
                                min=start, max=end, dir=0))
        elif orient == 'H':
            objMax = hi - width + 1
            objects.append(dict(type='OBJ_HPLAT', x=x0, y=y, width=width, color=color,
                                min=lo, max=objMax, dir=0xFF if x0 == objMax else 1))
        elif width == 1:
            # 1 wide vertical path: a drip (starts at the top) or a geyser
            # (starts at the bottom)
            if y == lo:
                objects.append(dict(type='OBJ_DRIP', x=x0, y=y, width=1, color=color,
                                    min=lo, max=hi, dir=0))
            elif y == hi:
                objects.append(dict(type='OBJ_GEYSER', x=x0, y=y, width=1, color=color,
                                    min=lo, max=hi, dir=0))
            else:
                raise LevelError(f"1 wide vertical path object at ({x0},{y}) must be at the "
                                 f"top (drip) or bottom (geyser) of its path (vertical "
                                 f"platforms must be at least 2 wide)")
        else:
            objects.append(dict(type='OBJ_VPLAT', x=x0, y=y, width=width, color=color,
                                min=lo, max=hi, dir=0xFF if y == hi else 1))
    return objects


def pair_switches(singles):
    """
    Split the lone (1 pixel) MARK pixels into switches and the rest.
    A switch is two lone pixels 2 apart in a row or column (the switch
    color between them). Returns (switches, rest): switches as
    (x, y, width, height) of the 3 pixels, rest = the unpaired pixels
    """
    lone = set(singles)

    def partners(x, y):
        return [p for p in ((x - 2, y), (x + 2, y), (x, y - 2), (x, y + 2)) if p in lone]

    switches, rest = [], []
    for x, y in singles:
        found = partners(x, y)
        if len(found) > 1:
            raise LevelError(f"lone marker at ({x},{y}) is 2 pixels from more than one other "
                             f"lone marker {found}: can't tell which pair is a switch (a "
                             f"switch is 2 lone markers with its color between them; move "
                             f"the spike color marker away from switches)")
        if not found:
            rest.append((x, y))
            continue
        px, py = found[0]
        if len(partners(px, py)) != 1:
            raise LevelError(f"switch marker at ({px},{py}) is 2 pixels from more than one "
                             f"other lone marker {partners(px, py)}")
        if (px, py) < (x, y):
            continue                        # pair already added from its first end
        if py == y:
            switches.append((x, y, 3, 1))   # horizontal
        else:
            switches.append((x, y, 1, 3))   # vertical
    return switches, rest


def convert_level(infile, outfile, level_id):
    pix = read_level(infile)

    # Sort the MARK groups by shape
    singles, bgs, checks, ledges, locks, rings = [], [], [], [], [], []
    for blob in marker_blobs(pix, 'mark'):
        xs = sorted({p[0] for p in blob})
        ys = sorted({p[1] for p in blob})
        w, h = len(xs), len(ys)
        x, y = xs[0], ys[0]
        if (w, h) == (3, 3) and set(blob) == {(x, y), (x, y + 1), (x, y + 2),
                                              (x + 1, y + 2), (x + 2, y + 2)}:
            locks.append((x, y))            # L: lock the screen (no scrolling)
            continue
        if (w, h) == (3, 3) and set(blob) == {(x + dx, y + dy) for dx in range(3)
                                              for dy in range(3) if (dx, dy) != (1, 1)}:
            rings.append((x, y))            # ring: shadow color in the middle
            continue
        if len(blob) != w * h:
            w = h = 0                       # not a rectangle
        shape = {(1, 1): singles, (2, 2): bgs, (1, 2): checks, (2, 1): ledges}.get((w, h))
        if shape is None:
            raise LevelError(f"marker at ({x},{y}) is not a known shape (1x1 spike color, "
                             f"2x2 background color, 1 wide x 2 high checkpoint, 2 wide x "
                             f"1 high ledge, 3x3 L lock, 3x3 ring shadow color, or a switch: "
                             f"2 lone markers with the switch color between them), or "
                             f"touches another marker")
        shape.append((x, y))
    switches, spikes = pair_switches(singles)
    if len(bgs) != 1:
        raise LevelError(f"need exactly one 2x2 (background color) marker, found {len(bgs)}: {bgs}")
    if len(spikes) > 1:
        raise LevelError(f"at most one 1 pixel (spike color, not part of a switch) marker, "
                         f"found {len(spikes)}: {spikes}")

    def color_left(x, y, what):
        if x == 0 or not isinstance(pix[y][x - 1], int):
            raise LevelError(f"{what} marker at ({x},{y}) needs an Apple II color to its left")
        return pix[y][x - 1]

    bgx, bgy = bgs[0]
    bg = color_left(bgx, bgy, "background")
    spike = None                # no marker: no spikes (levelSpikeColor = $FF)
    if spikes:
        spx, spy = spikes[0]
        spike = color_left(spx, spy, "spike")
        if spike == bg:
            raise LevelError("spike color is the same as the background color")
    else:
        print(f"{os.path.basename(infile)}: no spike marker, spikes off", file=sys.stderr)

    # Shadow color: the ring becomes the shadow color (before find_start,
    # since a white shadow center would look like the start)
    shadow = bg
    if len(rings) > 1:
        raise LevelError(f"only one 3x3 ring (shadow color) marker allowed, found "
                         f"{len(rings)}: {rings}")
    if rings:
        rx, ry = rings[0]
        shadow = pix[ry + 1][rx + 1]
        if not isinstance(shadow, int) or shadow in (bg, spike):
            raise LevelError(f"shadow color ring at ({rx},{ry}) needs an Apple II color in "
                             f"its center ({rx + 1},{ry + 1}) that isn't the background or "
                             f"the spike color")
        for dy in range(3):
            for dx in range(3):
                pix[ry + dy][rx + dx] = shadow

    # Switches: the 3 pixels become the switch color (checked before
    # find_start, since a white switch center would look like the start)
    objects = []    # dicts with the obj* fields
    for x, y, w, h in switches:
        mx, my = x + w // 2, y + h // 2     # center pixel
        color = pix[my][mx]
        if not isinstance(color, int) or color in (bg, spike, shadow, COLOR_WHITE):
            raise LevelError(f"switch at ({x},{y}) needs an Apple II color in its center "
                             f"({mx},{my}) that isn't the background, the spike color, "
                             f"the shadow color or white")
        for dy in range(h):
            for dx in range(w):
                pix[y + dy][x + dx] = color
        objects.append(dict(type='OBJ_SWITCH', x=x, y=y, width=w, color=color,
                            min=0, max=h, dir=0))

    startX, startY = find_start(pix)
    for dx, dy in ((0, 0), (1, 0), (0, 1), (1, 1)):
        pix[bgy + dy][bgx + dx] = bg
    if spike is not None:
        pix[spy][spx] = spike   # the marker is a spike too
    pix[startY][startX] = bg
    if startY + 1 < LEVEL_H and pix[startY + 1][startX] == spike:
        raise LevelError(f"player start ({startX},{startY}) is standing on a spike "
                         f"(the player would die on every respawn)")

    # Lock: the L's middle column is screen column 20 (PLAYER_SCREEN_X), so
    # the screen's left column is fixed at L x + 1 - 20. $FF = scroll
    scroll = 0xFF
    if len(locks) > 1:
        raise LevelError(f"only one L (lock) marker allowed, found {len(locks)}: {locks}")
    if locks:
        lx, ly = locks[0]
        scroll = (lx + 1 - 20) % LEVEL_W
        if (startX - scroll) % LEVEL_W >= 40:
            raise LevelError(f"player start ({startX},{startY}) is off the locked screen "
                             f"(columns {scroll}..{(scroll + 39) % LEVEL_W} for the L at "
                             f"({lx},{ly}))")
        for px, py in ((lx, ly), (lx, ly + 1), (lx, ly + 2), (lx + 1, ly + 2), (lx + 2, ly + 2)):
            pix[py][px] = bg

    # Checkpoints (cleared to background before looking for paths)
    for x, y in checks:
        y += 1                  # base = bottom marker pixel
        color = pix[y - 2][x] if y > 1 else None
        if not isinstance(color, int) or color == bg:
            raise LevelError(f"checkpoint at ({x},{y}) needs its column color above the marker")
        pix[y - 1][x] = color   # top marker pixel is part of the column
        below = pix[y + 1][x] if y + 1 < LEVEL_H else bg
        if below in (bg, spike) or not isinstance(below, int):
            raise LevelError(f"checkpoint at ({x},{y}) must stand on solid ground "
                             f"(not background, a spike or a marker)")
        top = y - 1
        while top > 0 and pix[top - 1][x] == color:
            top -= 1
        for row in range(top, y + 1):
            pix[row][x] = bg
        objects.append(dict(type='OBJ_CHECKPOINT', x=x, y=y, width=1, color=color,
                            min=top, max=y, dir=0))

    # Crumbling ledges (cleared to background before looking for paths)
    for mx, y in ledges:
        def color_at(cx):
            if 0 <= cx < LEVEL_W and isinstance(pix[y][cx], int) and pix[y][cx] != bg:
                return pix[y][cx]
            return None
        # The marker is mx..mx+1; the ledge continues beyond one end
        beyond = {-1: mx - 1, 1: mx + 2}
        sides = [step for step in (-1, 1) if color_at(beyond[step]) is not None]
        if len(sides) == 2:
            # Touching something on both ends (e.g. wall to wall): a ledge is
            # 1 pixel high, so rule out a side whose pixel has the same
            # color directly above or below it
            def thick(cx):
                c = pix[y][cx]
                return any(0 <= cy < LEVEL_H and pix[cy][cx] == c for cy in (y - 1, y + 1))
            sides = [step for step in sides if not thick(beyond[step])]
        if len(sides) != 1:
            neighbors = ", ".join(f"({cx},{y})={pix[y][cx]}" for cx in beyond.values()
                                  if 0 <= cx < LEVEL_W)
            raise LevelError(f"ledge marker at ({mx},{y}): can't tell which side is the ledge "
                             f"(neighbors {neighbors}). The ledge color must be on one side, "
                             f"and if both sides are colored the other side must be thicker "
                             f"than 1 pixel")
        step = sides[0]
        x = mx if step > 0 else mx + 1          # marker end away from the ledge
        color = color_at(beyond[step])
        end = beyond[step]
        while color_at(end + step) == color:
            end += step
        x0, x1 = min(x, end), max(x, end)
        for cx in range(x0, x1 + 1):
            pix[y][cx] = bg
        objects.append(dict(type='OBJ_LEDGE', x=x0, y=y, width=x1 - x0 + 1, color=color,
                            min=0, max=0, dir=0))

    # Moving platforms
    objects += find_platforms(pix, bg)

    objects.sort(key=lambda o: (o['x'], o['y']))

    # Objects are solid (or touched) by position, but isSolid treats the
    # shadow color as open, so none may be that color
    if shadow != bg:
        for o in objects:
            if o['color'] == shadow:
                raise LevelError(f"{o['type']} at ({o['x']},{o['y']}) is the shadow color "
                                 f"(${shadow:X}); objects can't be the shadow color")

    # A geyser that lifts the player (not the spike color) carries them to
    # the row above its path: that must be open, or they'd be crushed
    for o in objects:
        if o['type'] == 'OBJ_GEYSER' and o['color'] != spike:
            above = o['min'] - 1
            if above < 0 or not (pix[above][o['x']] in (bg, shadow)
                                 or pix[above][o['x']] in PATH_MARKERS):
                raise LevelError(f"geyser at ({o['x']},{o['y']}) lifts the player: the pixel "
                                 f"above the top of its path ({o['x']},{above}) must be open")

    # Platforms and paths become background in the data
    for y in range(LEVEL_H):
        for x in range(LEVEL_W):
            if pix[y][x] in PATH_MARKERS:
                pix[y][x] = bg
    for o in objects:
        if o['type'] == 'OBJ_SWITCH':
            continue                    # switches stay in the background
        for x in range(o['x'], o['x'] + o['width']):
            pix[o['y']][x] = bg

    # Converted image for checking
    out = Image.new('P', (LEVEL_W, LEVEL_H))
    out.putpalette(palette_image().getpalette())
    out.putdata([pix[y][x] for y in range(LEVEL_H) for x in range(LEVEL_W)])
    out.save(outfile)

    write_level_asm(infile, level_id, bg, spike, shadow, startX, startY, scroll, objects, pix)


def write_level_asm(infile, level_id, bg, spike, shadow, startX, startY, scroll, objects, pix):
    count = len(objects)
    if count > OBJ_TABLE_SIZE:
        raise LevelError(f"{count} objects, the obj* tables only hold {OBJ_TABLE_SIZE}")
    print("; " + "-" * 76)
    print(f"; Level data generated by imageConvert.py --level from {os.path.basename(infile)}")
    print("; Don't edit, edit the PNG")
    print(";")
    print(f"; Every level has the same layout and size (${LEVEL_DATA_SIZE:X} bytes, page")
    print("; aligned), so a stored level can be copied over the active one.")
    print("; " + "-" * 76)
    print()
    print(".align  256")
    print("levelData:")
    print()
    print(f"levelBgColor:   .byte   ${bg:X}")
    if spike is None:
        print("levelSpikeColor:.byte   $FF         ; no spikes (matches no color)")
    else:
        print(f"levelSpikeColor:.byte   ${spike:X}")
    print(f"levelStartX:    .byte   {startX}")
    print(f"levelStartY:    .byte   {startY}")
    print(f"levelScroll:    .byte   ${scroll:02X}         ; $FF = scroll, else locked left column")
    print(f"levelId:        .byte   {level_id:<12}; unique id, picks the event handler")
    print(f"levelShadowColor:.byte  ${shadow:X}           ; not solid (= levelBgColor if none)")
    print()
    print(f"objCount:       .byte   {count}")
    print()
    print(f"; Each obj* table is padded to {OBJ_TABLE_SIZE} entries")

    def table(label, values):
        if values:
            cols = "".join(f"{v + ',':<16}" for v in values[:-1]) + values[-1]
            print(f"{label + ':':<16}.byte   {cols}")
        else:
            print(f"{label + ':'}")
        if count < OBJ_TABLE_SIZE:
            print(f"{'':<16}.res    {OBJ_TABLE_SIZE - count}")

    table("objType", [o['type'] for o in objects])
    table("objX", [str(o['x']) for o in objects])
    table("objY", [str(o['y']) for o in objects])
    table("objWidth", [str(o['width']) for o in objects])
    table("objColor", [f"${o['color']:X}" for o in objects])
    table("objMin", [str(o['min']) for o in objects])
    table("objMax", [str(o['max']) for o in objects])
    table("objDir", [f"${o['dir']:02X}" if o['dir'] == 0xFF else str(o['dir']) for o in objects])
    print()

    print(".align  256                     ; setMapPtr needs background page aligned")
    print("; 128 x 48 pixels, 24 text rows of $80 bytes")
    print("; Each byte = top pixel (low nibble) + bottom pixel (high nibble)")
    print("; Columns 127 and 0 line up so the level wraps")
    print("background:")
    for r in range(LEVEL_H // 2):
        print(f"    ; text row {r} (pixel rows {2 * r}, {2 * r + 1})")
        row = [pix[2 * r][x] | (pix[2 * r + 1][x] << 4) for x in range(LEVEL_W)]
        for i in range(0, LEVEL_W, 16):
            print("    .byte   " + ','.join(f"${b:02X}" for b in row[i:i + 16]))
    print()
    print("levelDataEnd:")
    print(f".assert levelDataEnd - levelData = ${LEVEL_DATA_SIZE:X}, error, \"level data size changed\"")


def main():
    parser = argparse.ArgumentParser(description="Convert a PNG to Apple II low-res asm data")
    parser.add_argument("--level", action="store_true", help="convert a 128x48 level with markers")
    parser.add_argument("--id", type=int, help="level's unique id 0..255 (required with --level)")
    parser.add_argument("--rect", type=int, nargs=4, metavar=("X", "Y", "W", "H"),
                        help="convert the W x H art rectangle at (X, Y) for copyRect")
    parser.add_argument("--label", help="label for --rect data (camelCase, e.g. titleHole1)")
    parser.add_argument("infile")
    parser.add_argument("outfile", nargs="?", help="converted PNG for checking (--level only)")
    args = parser.parse_args()

    try:
        if args.level and args.rect:
            parser.error("use either --level or --rect")
        elif args.level:
            if args.id is None or not 0 <= args.id <= 255:
                parser.error("--level needs --id N (0..255), the level's unique id")
            if not args.outfile:
                parser.error("--level needs an output PNG")
            convert_level(args.infile, args.outfile, args.id)
        elif args.rect:
            if not args.label or not args.label.isidentifier():
                parser.error("--rect needs --label name (an assembler label, e.g. titleHole1)")
            convert_rect(args.infile, *args.rect, args.label)
        else:
            parser.error("use --level or --rect")
    except LevelError as e:
        sys.exit(f"{args.infile}: {e}")


main()
