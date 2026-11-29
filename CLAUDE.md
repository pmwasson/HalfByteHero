# HalfByteHero — notes for Claude

An Apple II full-screen lo-res (40×48) side-scrolling platformer written in
6502 assembly (ca65 / cc65), built on Windows. Levels are drawn as PNGs
and converted to assembly data.

Lore (used in README.md): the player is **Nibble**, a white pixel ("he"),
rescuing his friends who have fallen into an underground labyrinth;
falling off the bottom of a level goes deeper.

## Working with the author

- The author is an experienced Apple II 6502 programmer. They build with
  `src\build.bat` and test in AppleWin themselves; Claude can build but
  can't play the game, so report changes as "builds, untested in emulator".
- When asked "how would we…", "describe…" or "don't change anything, but…",
  explain the approach (costs, catches, a recommendation) and wait for
  approval before writing code.
- Keep changes scoped to what was asked. Mention side issues instead of
  fixing them unasked.

## Building

- `src\build.bat` (run from `src`) converts the images, assembles, builds
  `disk\hbh.dsk` and launches AppleWin.
- To just check that it assembles, from `build\`:
  `cmd /c "cl65 -I ..\src --asm-include-dir ..\build -t apple2 -u __EXEHDR__ ..\src\game.asm apple2.lib -o hbh.apple2 -C ..\src\start2000.cfg"`
- Run conversions through `cmd /c` with `>`: PowerShell's `>` writes a BOM
  that breaks ca65.
- cl65's `-I` is for C only; assembler includes need `--asm-include-dir`.
- After changing `scripts\imageConvert.py`, reconvert every level and check
  the untouched levels' `.asm` output is byte identical.
- Assemble after every edit.

## Coding conventions (src/game.asm)

- `.proc` names are camelCase (`playerUpdate`, `drawScreen1`, `moveHPlat`).
- Game state lives in normal memory, never zero page, named like
  `playerXHi` / `playerYLo`. Zero page is only the pointers in
  `src/defines.asm` (`screenPtr0/1`, `mapPtr0/1`, `tempZP`, `temp2ZP`).
- Hardware addresses go in `src/defines.asm` (includes `apple2.inc`).
- Name colors by pixel (top/bottom), not nibble (low/high).
- Object data is one table per field (`objX`, `objY`, …).
- Inside a `.proc`, test global assembly constants as `.if ::DEBUG`
  (plain `DEBUG` gives "Constant expression expected").
- Don't hand edit generated files (`build\*.asm`, the jump table from
  `scripts/genjump.py`).

## Engine design

- **Display:** 60Hz double buffering. `gameLoop` per page: `readInput`,
  `moveObjects`, `playerUpdate`, `checkObjects`, `updateScrollOffset`,
  `drawScreen1/2`, `drawBulletWarnings`, `drawPlayer`, (`drawSpillFlash`
  in debug), `waitVBL`, flip.
- **background** (`$C00` bytes, page aligned, 128 columns wide, wrapping) is
  both the picture and the collision map. `drawScreen1/2` are unrolled
  copies (~10K cycles, ~57% of a frame).
- **Collision:** `isSolid` = color ≠ `levelBgColor`. `playerIsSolid` also
  counts touches of `levelSpikeColor` as spike hits. White is solid too.
- **Player:** always white, drawn with ORA via `plotWhite` (so it's
  invisible over white; white is only used for clouds out of reach).
  Screen column = `playerXHi − scrollOffset`; that is `PLAYER_SCREEN_X`
  (20) unless the level is locked. Not drawn if off screen.
- **Scrolling:** `scrollOffset = playerXHi − 20`, or the fixed
  `levelScroll` column on a locked level.
- **Jump:** 8.8 fixed-point table (35 ticks) from `scripts/genjump.py`.
  `playerInit` starts standing if solid below, else falling (no coyote time),
  so levels can start in mid-air.
- **Vsync:** IIe, IIc and IIgs (detected in `initMachine`). The II+ is
  deliberately not supported.
- **Input:** joystick X read with "paddle taps" inside `drawScreen`.
  `detectJoystick` (PREAD = 255 → none) decides whether paddle input is used.
  Keyboard: arrows move (held while any key is down), Return = respawn,
  Esc = quit to ProDOS, Space = next level (debug build only). The author
  does NOT want joystick/keyboard mode keys.
- **Hooks:** `onJumpStart`, `onLanded`, `onHeadBump`, `advanceLevel`
  (falling off the bottom; wraps to level 0), `onSpikeDeath`,
  `onCrushDeath`, `respawnPlayer`, `checkpointReached`.
- **random:** 8-bit Galois LFSR (poly `$1D`, seed `$A5`); same sequence
  every run.

## Levels

- Each level is `$D00` bytes: `.align 256`, `levelData:` header page,
  `.align 256`, `background:`, `levelDataEnd:` (asserted).
- Header: `levelBgColor`, `levelSpikeColor`, `levelStartX/Y`, `levelScroll`
  (`$FF` = scroll), `objCount`, then 8 tables (`objType`, `objX`, `objY`,
  `objWidth`, `objColor`, `objMin`, `objMax`, `objDir`) of
  `OBJ_TABLE_SIZE = 30` entries each = 246 bytes. 30 rather than 31 leaves
  10 bytes for new header state; add new bytes after `levelScroll`.
- The active level is `level0.asm` included unscoped (global labels).
  Stored levels are included inside `.proc levelNData`, listed in
  `levelPage` (gives `LEVEL_COUNT`). `startLevel(A)` → `copyLevel` →
  `initObjects` → player start → `playerInit`.
- Order: level0 (title page), level1–level4, level5 = `boss1.png`.
  The boss level's dark green spike color is intentional.
- **Add a level:** PNG in `images\`, a line in `build.bat`, a
  `.proc levelNData` include and a `levelPage` entry in `game.asm`.
- **Memory:** the binary loads at `$2000`, ~26.9K, ending near `$8906`.
  ~13.8K free below ProDOS (`$BF00`), about 4 more levels. If it runs out:
  load levels from disk (one file, `SET_MARK` to level × `$D00`), and/or RLE
  compress (~800 bytes/level estimated).

## Level PNG format (scripts/imageConvert.py --level)

128×48 indexed PNG, 19-entry palette: 0–15 the lo-res colors in Apple
order, 16 MARK chartreuse (128,255,0), 17 PATH cyan (0,255,255),
18 PATH2 rose (255,0,128).

**Player start:** exactly one lone white pixel (no white among its 8
neighbors). White blobs are ordinary pixels. Not directly on a spike.

**MARK groups** (4-connected, must not touch), told apart by shape:

| Shape | Meaning |
| --- | --- |
| 1 pixel | spike color = pixel to its left; becomes a spike (exactly one) |
| 2×2 | background color = pixel left of its top left (exactly one) |
| 1w×2h | checkpoint: bottom 2 pixels of a column ≥3 tall on solid ground |
| 2w×1h | crumbling ledge: 2 end pixels of a 1-high row ≥3 wide |
| 3×3 ring | switch: center pixel is the switch color |
| 3×3 L (left column + bottom row) | lock the screen; L's middle column = screen column 20 (at most one; start must be on that screen) |

**Paths** (PATH and PATH2 behave the same; alternate them so paths can
touch). Fill the pixels the object sweeps but doesn't start on:

- Horizontal: one row beside the platform. Platforms must be ≥2 wide.
- Bullet: a single pixel at one end of a horizontal path; fires toward
  the other end.
- Vertical: a rectangle the platform's width above/below it.
- Drip: 1-wide vertical path with the drip pixel at the top.
- Ambiguity rules: a strip with path on both sides wins, else the only
  strip 1 pixel high. A same-colored pixel above/below with its own path
  beside it doesn't count as thickness (stacked bullets). A strip ABOVE a
  vertical path is split where the other path color is below it, so
  drips/vertical platforms can sit side by side. Ledge markers use the
  same 1-pixel-high rule.
- More than 30 objects is an error.

Picture mode (no `--level`, e.g. `title.png`) keeps the old palette where
gray 2 = gray 1; don't change it.

## Objects

Types: `OBJ_NONE=0`, `HPLAT=1`, `VPLAT=2`, `CHECKPOINT=3`, `LEDGE=4`,
`DRIP=5`, `BULLET=6`, `SWITCH=7`. `moveObjects` moves all platforms
together every `PLAT_TICKS=12` ticks; `checkObjects` dispatches the rest.

- **Platforms:** carry riders (`checkRider`), push the player, crush if no
  room. Horizontal moves erase 1 pixel and draw 1; vertical moves erase and
  redraw a row (`drawObjRow`).
- **Checkpoint:** solid column; touching it sets the respawn point, removes
  it, calls `checkpointReached`.
- **Crumbling ledge:** stepping on it starts a timer: white `LEDGE_FLASH=4`,
  own color `LEDGE_SOLID=36`, white `LEDGE_WARN=20`, gone, then reappears
  (silently, on purpose) when the player isn't in its span.
- **Drip:** solid pixel in the background. Waits `DRIP_WAIT=60`, falls a row
  every `DRIP_FALL=2`. Spike color kills; other colors are harmless and
  splash on the player. Start timers staggered by `(objX*4) & $3F`.
- **Bullet:** invisible until the timer hits `BULLET_WAIT=120`, then moves a
  column every `BULLET_STEP=3` ticks; afterwards waits a random
  `random & $3F`. For the last `BULLET_WARN=30` ticks before firing, a white
  pixel flashes at the start (screen overlay, not solid). Spike color kills,
  other colors push (crush if blocked).
- **Switch:** solid 3×3 block. Touching it removes that color everywhere
  (all background pages, ~5 frame pause, accepted) and every object of
  that color, and makes the switch center the respawn point (the change
  can't be undone).

## Sound

One sound at a time. `soundStep` runs in `waitVBL`'s wait loops (delay
`soundPitch×5` cycles, toggle speaker); `soundTick` once per frame applies
the slide. `playSound` replaces, `playSoundIfIdle` only plays if silent or
the same sound. Keep pitch ≤ ~200 so VBL latency stays low.

```
;   jump land ride crack crumble death checkpoint bump level drip pew switch
soundPitchTable: 40,120,180,30,60,100,80,150,180,35,20,200
soundSlideTable: <-2,8,0,6,10,6,<-4,10,<-8,<-6,8,<-5
soundTicksTable: 10,4,2,4,12,16,16,3,20,3,6,36
```

- "Progress" sounds rise, "bad" sounds fall. Checkpoint and level should
  stay similar (both rising, checkpoint shorter).
- The author likes the current sounds (especially the drip); keep them
  unless asked.
- Ride only ticks when platforms actually move. Drip/objectSound play only
  if the object is on screen; pew plays if any part of the path is.

## Debug build

`DEBUG = 1` near the top of `game.asm`; set it to 0 for release. It
enables:

- the Space next-level cheat,
- `checkFrameTime` (start of `waitVBL`): detects a frame that didn't fit
  (IIe/IIgs already in vertical blank, or the IIc VBL flag already set),
  counts `missedFrames` (stops at 255) and flashes a white pixel at screen
  (0,0) for 8 frames. Switch presses and level starts are expected spills.

## Open items

- **level2 misses the frame rate** on platform move frames: 11 platforms
  all move on the same tick, and `drawObjRow` calls `setPixel` per pixel
  (~95 cycles each, ~6K cycles total). Proposed fix (not yet approved):
  a faster `drawObjRow` that computes the row pointer, nibble and shifted
  color once per row (~20 cycles/pixel). Fallback: stagger platforms across
  ticks (desyncs platforms meant to move together).
- `respawnPlayer` has a TODO to lose a life.
- Not done / offered: seed `random` from the first input; migrate
  `images/test.png` (not in the build).
- Declined by the author: per-platform speeds; joystick/keyboard mode keys.
