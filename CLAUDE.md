# HalfByteHero — notes for Claude

An Apple II full-screen lo-res (40×48) side-scrolling platformer written in
6502 assembly (ca65 / cc65), built on Windows. Levels are drawn as PNGs
and converted to assembly data.

Lore (used in README.md): the player is **Nibble**, a white pixel ("he"),
rescuing his friends who have fallen into an underground labyrinth;
falling off the bottom of a level goes deeper. A rescued friend takes a
shortcut to safety (boss1: runs off screen right, then the exit is
plugged); Nibble keeps going deeper, with more levels and bosses
planned, so the player must not follow the friend out.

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
  It includes `build\levelsPacked.asm`, so after a level change first
  rebuild that: `cl65 -I ..\src --asm-include-dir ..\build -t apple2
  ..\src\levels.asm -o levels.bin -C ..\src\levels.cfg`, then
  `python3 ..\scripts\packLevels.py levels.bin > levelsPacked.asm`
  (through `cmd /c`).
- Single system file: the disk gets only `HBH.SYSTEM` (and BASIC.SYSTEM).
  `template_prodos.dsk` holds only PRODOS (its old empty `DATA`
  directory was removed).
- Run conversions through `cmd /c` with `>`: PowerShell's `>` writes a BOM
  that breaks ca65.
- cl65's `-I` is for C only; assembler includes need `--asm-include-dir`.
- After changing `scripts\imageConvert.py`, reconvert every level (and the
  `--rect` frames) and check the untouched output is byte identical.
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

- **Display:** 60Hz double buffering. `gameLoop` per page: `gameTick`
  (`readInput`, `moveObjects`, `playerUpdate`, `checkObjects`,
  `checkRegions`, `updateTimers`, `processEvents`, `updateScrollOffset`),
  `drawScreen1/2`, `drawBulletWarnings`, `drawActors`, `drawSprites`, `drawPlayer`,
  `drawDeathSpot`, (`drawSpillFlash` in debug), `waitVBL`, flip.
- **Death freeze:** the default `EVT_PLAYER_DEATH` handler sets
  `deathTicks` = `DEATH_TICKS` (20, 1/3 s) instead of respawning. While
  it counts down, `gameTick` only runs `readInput` (Esc quits; Return is
  ignored, the player is already dead): objects, timers, events and the
  camera all freeze, so a death doesn't use up a ghost's time. The frozen
  level is drawn with a white pixel blinking where the player died
  (`drawDeathSpot`, `DEATH_BLINK` bit 2; tested by the author: blinking
  inside a crushing platform reads well); at 0 `respawnPlayer` and play
  resumes. (A 2-frame white screen flash was tried and removed: the
  author found it annoying.) `DEATH_KEY` (Return) respawns quietly at once as before.
  `startLevel` clears `deathTicks`.
- **background** (`$C00` bytes, page aligned, 128 columns wide, wrapping) is
  both the picture and the collision map. `drawScreen1/2` are unrolled
  copies (~10K cycles, ~57% of a frame).
- **Collision:** `isSolid` = color ≠ `levelBgColor` and ≠ `levelShadowColor`
  (the shadow color is a second, not solid background color; = the
  background color when a level has none). `playerIsSolid` also
  counts touches of `levelSpikeColor` as spike hits. White is solid too.
  Every collision test goes through `isSolid`.
- **Player:** always white, drawn with ORA via `plotWhite` (so it's
  invisible over white; white is only used for clouds out of reach).
  Screen column = `playerXHi − scrollOffset`; that is `PLAYER_SCREEN_X`
  (20) unless the level is locked. Not drawn if off screen.
  `playerMinX` (0 = none): `playerMoveX` treats moving left of that
  column as a wall (no level uses it now: blue_boss's limit was
  removed); `startLevel` clears it.
- **Scrolling:** `scrollOffset = playerXHi − 20`, or the fixed
  `levelScroll` column on a locked level (`followColumn`). Camera pans
  for handlers: `panCamera` (A = left column) slides one column every
  `CAMERA_TICKS`=2 the short way round, then holds (`CAMERA_HOLD`);
  `returnCamera` slides back to `followColumn` (recomputed each step)
  then follows again. Each posts `EVT_CAMERA_DONE` (X = `CAMERA_PAN` /
  `CAMERA_RETURN`) on arrival. `cameraMode` lives in
  `updateScrollOffset`; `startLevel` resets it. The player isn't drawn
  while off screen.
- **Jump:** 8.8 fixed-point table (35 ticks) from `scripts/genjump.py`.
  `playerInit` starts standing if solid below, else falling (no coyote time),
  so levels can start in mid-air.
- **Vsync:** IIe, IIc and IIgs (detected in `initMachine`). The II+ is
  deliberately not supported.
- **64K IIe or newer.** `main`: `checkMachine` (ProDOS `MACHID` bit 7 =
  0 → II/II+: "HALF BYTE HERO REQUIRES AN APPLE IIE OR NEWER." in
  uppercase, then "PRESS ANY KEY TO EXIT" (`pressKeyToExit`) and `quit`;
  printed with `inlinePrint` from `inline_print.asm`), `initMachine`,
  `detectJoystick`, `gameStart`. (Commit a7351ab had the levels in aux
  memory loaded from `DATA/LEVELS`, 128K only; replaced by packing them
  into the binary.)
- **Input:** joystick X read with "paddle taps" inside `drawScreen`.
  `detectJoystick` (PREAD = 255 → none) decides whether paddle input is used.
  Keyboard: arrows move (held while any key is down), Return = respawn,
  Esc = quit to ProDOS, Space = next level (debug build only). The author
  does NOT want joystick/keyboard mode keys.
- **Controls lock:** `lockInput` / `unlockInput` (`inputLocked` bit 7) for
  handlers, e.g. a boss intro. Locked: `readInput` reports `inputState` = 0
  and Return is ignored (Esc and Space still work); the player is drawn
  and physics and platforms still apply, but drips and bullets wait
  (`checkObjects` skips them: no movement, hits or sound) so a cutscene
  is quiet. A bullet frozen inside its warning time would show a steady
  (not flashing) warning pixel; no current cutscene has bullets. `unlockInput` sets
  `inputState` = `INPUT_JUMP` so a jump held through the lock needs a new
  press. `startLevel` unlocks. Drive animations with a timer re-armed on
  each `EVT_TIMER`; an `EVT_TICK` (posted only while locked) was discussed
  and deferred, maybe later.
- **Hooks** (direct calls, sounds only): `onJumpStart`, `onLanded`,
  `onHeadBump`. Everything else goes through events (below).
- **Player active:** `playerActive` bit 7. `killPlayer` (A = `DEATH_*`) and
  `fellOff` (leaves `playerYHi` = 48) clear it and post an event; while
  clear the player isn't updated, drawn, pushed or touching anything
  (`playerInSpan` and the touch checks test it), and a second death is
  ignored. `playerInit` (respawn, new level) sets it.
- **Lives:** infinite (author's choice): a death always respawns, no
  lives counter or game over.
- **random:** 8-bit Galois LFSR (poly `$1D`, seed `$A5`); same sequence
  every run.

## Events

- `postEvent` (A = `EVT_*`, X, Y = parameters) into an 8-slot ring buffer
  (`eventId/X/Y`, `eventHead/Tail`, holds 7; full = dropped; the debug build `BRK`s instead, with A/X/Y =
  the dropped event). `processEvents` runs once per tick before
  drawing and calls `jmp (eventHandler)` with A/X/Y until the queue is
  empty (handlers may post more; same tick).
- Each level's header `levelId` (from `--id N` in `build.bat`) indexes
  `levelHandlerLo/Hi` (next to `levelNext`); missing ids get
  `defaultEventHandler`. `startLevel` empties the queue, stops the timers,
  unlocks the controls, sets `eventHandler` and posts `EVT_LEVEL_START`, so
  handlers can call it.
- Level handlers handle what they want and `jmp defaultEventHandler` for
  the rest (A/X/Y unchanged). Examples: `boss1Events` (switch →
  `swapColorRect` + `SND_SWITCH`), `titleEvents` (title tune),
  `ghostEvents` (ghosts, blue_2 and blue_3).

| Event | X | Y | Default |
| --- | --- | --- | --- |
| `EVT_LEVEL_START` 0 | levelId | | nothing |
| `EVT_LEVEL_END` 1 | | | `advanceLevel` (level sound, next level, wraps to 0); Space cheat posts it |
| `EVT_FALL_OFF` 2 | column | | posts `EVT_LEVEL_END` |
| `EVT_PLAYER_DEATH` 3 | `DEATH_SPIKE/CRUSH/DRIP/BULLET/KEY/BOULDER` | | death sound, freeze (`deathTicks`), then `respawnPlayer`; KEY = Return: quietly, at once |
| `EVT_CHECKPOINT` 4 | object | | checkpoint sound |
| `EVT_SWITCH` 5 | object | `SWITCH_TOP/BELOW/SIDE` | `pressSwitch` (flash + click; otherwise acts as background) |
| `EVT_TIMER` 6 | timer | | `TUNE_TIMER` (0): `tuneTimer` (next note); others nothing |
| `EVT_SOUND_END` 7 | `SND_*` | | nothing (not posted when a sound is replaced) |
| `EVT_TUNE_END` 8 | `TUNE_*` | | nothing (posted after the last note + gap) |
| `EVT_REGION` 9 | region slot | | nothing (player entered it; once until they leave) |
| `EVT_CAMERA_DONE` 10 | `CAMERA_PAN` / `CAMERA_RETURN` | | nothing (pan arrived / back on the player) |
| `EVT_RESPAWN` 11 | | | nothing (posted by `respawnPlayer`: after the death freeze, or Return) |

- Timers: `startTimer` (X = 0..4, `TIMER_COUNT` = 5, A/Y = 16-bit ticks, 0 stops),
  `updateTimers` posts `EVT_TIMER` at 0.
- Helpers for handlers: `respawnPlayer`, `startLevel`,
  `advanceLevel`, `playSound`, `playNote`, `playTune` (A = `TUNE_*`),
  `lockInput` / `unlockInput`, `startTimer` (use timers 1–4 alongside
  tunes), `setRegion` / `clearRegion`, `copyRect`, `copyArea`,
  `shiftAreaDown`, `swapColorRect`, actors, sprites, `playBubble`,
  `panCamera` / `returnCamera`.
- **swapColorRect** (A = from color, X = to color, rectangle `swapX/Y`,
  `swapW` columns × `swapH` pixel rows, any row/height, columns wrap,
  rows within 0–47, W/H ≥ 1): recolors matching background pixels,
  objects untouched (keep moving objects out). ~45 cycles/pixel. Returns
  carry set if the player is active and now inside a solid pixel. Meant
  for a ghost ledge: a switch swaps the shadow color to a solid color
  unused elsewhere in the level, a timer swaps it back (`ghostEvents`).
- **Friends** (generic, used by title and boss): `addFriend` (X = column,
  Y = standing row, A = color; returns X = index) uses actors
  0..friendCount-1. A handler calls `updateFriends` every `FRIEND_TICKS`
  on its own timer; it returns A = friends not gone (Z = none left, stop
  the timer). States `FRIEND_HOP` (random rest/height, `SND_HOP` on
  takeoff via `hopChirp`; `friendStopHops` bit 7 → stand once landed),
  `STAND`, `FALL` (gone below row 47), `CHEER` (`cheerProfile` from
  `friendHopPos` = 0: 3 quick hops, bit 7 = chirp, $FF → `RUN`), `RUN`
  (a column right per step, gone off screen), `GONE`. `startLevel` clears
  `friendCount` and `friendStopHops`.
- **Actors:** `actorX/Y/Color` (8, `ACTOR_HIDDEN` = $FF) drawn over the
  screen by `drawActors` with `plotColor` (screen only: not solid, never
  change the level). Handlers move them. `startLevel` hides them.
- **Regions:** `setRegion` (X = slot 0–1, Y = `REGION_*` rectangle from
  `regionDefLeft/Right/Top/Bottom`, inclusive, no wrap). `checkRegions`
  posts `EVT_REGION` on entry, re-arms on leaving; skipped while the
  player is inactive. `startLevel` clears them.
- **copyRect** (X = `RECT_*`): copies art (`rectSrcLo/Hi`, `rectX/Y`,
  `rectWidth`, `rectHeight` in pixel rows) onto the background; rectY and
  height must be even (byte copy). Source = `imageConvert.py --rect`
  output (see Art rectangles). Uses `screenPtr` as the source (free
  outside drawing). Permanent until the level restarts. Fast path when
  the rectangle doesn't wrap past column 127 (~16 cycles/byte; 364
  bytes ≈ 6K cycles), else ~48 cycles/byte.
- **copyArea** (`areaSrcX/Y`, `areaDstX/Y`, `areaW`, `areaH` even):
  background → background (art parked off screen on a locked level), no
  wrap, ~16 cycles/byte. (A keep-the-bottom-row option was removed once
  the boss art was made byte aligned.)
- **shiftAreaDown** (`areaDstX/Y`, `areaW`, `areaH` even, ≥ 2): moves
  that background rectangle down a byte row (bottom-up copy): the bottom
  2 rows are lost, the top 2 become `levelBgColor`. ~16 cycles/byte
  (blue_boss sink: 25×36 ≈ 7K cycles a step).
- **Sprites:** `spriteX/Y/SrcX/SrcY/W/H` (`SPRITE_COUNT` = 2,
  `SPRITE_HIDDEN` = $FF in `spriteY`), drawn by `drawSprites` after the
  actors: the W×H art at (SrcX, SrcY) in `background` (source row and
  height even), or in art of its own if `spriteArtHi` ≠ 0
  (`spriteArtLo/Hi`, `spriteArtStride` bytes per byte row: `--rect`
  output; `startLevel` sets `spriteArtHi` = 0), any destination row (odd
  rows shift the nibbles: `spriteOddTop/Bottom`), `levelBgColor` pixels
  transparent. Screen only (not solid; handlers check touches). Cut at
  every edge (left clipping added for the yellow boss's boulder); only
  `spriteY` = $FF is hidden, so a sprite may start above the screen at
  an even negative row ($F8..$FE; an odd one would draw wrong). ~45 cycles/byte
  (4×4: ~600 cycles, ~1000 on an odd row). `startLevel` hides them.
  Verified in the emulator (odd row, transparency).
- **Title scene** (`titleEvents`, timers 1 friends / 2 script, region
  slot 0, camera pan): tune; 4 friend actors hop randomly via `random`:
  each rests
  `HOP_WAIT_MIN` + (`random` & `HOP_WAIT_RANDOM`) steps (8–70 ticks),
  then hops 1/2/2/3 rows (`hopStart` by `random & 3`, `hopProfile`
  entries end with 0), `SND_HOP` on takeoff if on screen
  (`playSoundIfIdle`). The LFSR always starts the same, so the pattern
  repeats each boot; `REGION_TITLE` → lock,
  pan, 2 s of hopping, friends land, 3 earth frames (`copyRect` + a long sad note each: G5 Eb5
  C5 falling C minor, `titleFramePitch/Note/Delay` 124,158,189 /
  28,28,44 / 32,32,52 ticks), friends fall one
  by one left to right (note each), unlock when all gone; the player
  jumps in (fall off → level 1). All positions/colors/timing/art are in
  the `title*` and `regionDef*` tables; hole frame rectangles are in
  `build.bat`. New art (author's): `level0.png` (closed) and
  `level0_hole1..3.png` exported from Aseprite layers (the `.ase` stays
  out of the build by request: use the PNGs). Frames = smallest
  rectangle of change from the previous frame: (75,26) 21×22, then
  (73,20) 26×28 twice (frame 2 adds flying gray debris, frame 3 clears
  it). Friends on row 31 at 83/86/88/91 (mound top row 32, columns
  79–92); region (72,31)–(75,34) (moved there so the hopping friends
  are visible on the way). The scene pans the camera to
  `TITLE_CAMERA_X`=66 (shows 66–105) while the friends keep hopping; on
  `EVT_CAMERA_DONE` it waits `TITLE_FIRST_DELAY`=120 ticks (2 s, author's
  request) of hopping, then the first earth frame sets `titleStopHops`
  (friends stand once they land). On unlock it pans back
  (`returnCamera`).

- **Friend colors per world** (`FRIEND_*_WORLD`, used by the title, warp
  and boss tables; need not match the world): green = aqua $E, blue =
  orange $9, purple = pink $B, yellow = light blue $7 (was yellow: the yellow boss's
  checkpoint and sparkles are yellow). Title/warp order
  left to right: green, blue, purple, yellow world.
- **Warp scene** (`warpEvents`, timer 1): only the first time level_warp
  starts in a game (`warpVisited` bit 7), the 4 friends (title colors and
  order) appear on `WARP_FRIEND_Y`=35 at columns 5/15/25/35 above the
  4-wide holes (3–6, 13–16, 23–26, 33–36), stand `WARP_FALL_DELAY`=30
  ticks (1/2 s), then fall (`FRIEND_FALL`, gone below row 47).
  `EVT_FALL_OFF` (`warpFallOff`) picks the next level by column:
  0–9 green_1, 10–19 blue_1, 20–29 purple_1, 30+ yellow_1 (`warpLevel`,
  `WARP_HOLE_WIDTH`=10), with `SND_LEVEL`. The `LEVEL_*` constants
  (`LEVEL_GREEN_1`, …) are the `.enum` in `levelDefs.asm`.
- **levelNext** (with `levelHandlerLo/Hi` just before the page-aligned
  `lineOffset` table, so they fill its padding; one entry per level, asserted):
  the level `advanceLevel` goes to (falling off by default, the Space
  cheat). green_1 → green_2 → green_3 → green_boss; blue_1 → blue_2 → blue_3 →
  blue_boss; purple_1 → purple_2; yellow_1 → yellow_boss; bosses → warp;
  purple_2 → warp for now (no boss yet, so its hole stays open: only
  bosses set `bossesDefeated`; the yellow boss doesn't set it yet either).
- **Ghosts** (`ghostEvents`, the handler of level_blue_2 and
  level_blue_3): timed color swaps, one row per switch in the shared
  `ghost*` tables (`ghostLevel` = levelId, `ghostSwitchX` = the switch's
  objX, `ghostSeconds`, `ghostFrom/To`, `ghostRectX/Y/W/H`). A level's rows must be
  together, at most `GHOST_MAX` = 4 (`TIMER_COUNT` − 1, one timer each; the debug build
  `BRK`s at `EVT_LEVEL_START` if not). `EVT_LEVEL_START`
  finds them (`ghostFirst`, `ghostLevelCount`; 0 = none); the level's
  ghost k uses timer `GHOST_TIMER`+k with its own `ghostStepsLeft`, so
  they can run at once (`ghostIndex` = the row being handled). Medium blue
  ($6) = a solid ghost (author's art: the doors match the solid ledge);
  it's only in the door rectangle, and a level's rectangles don't overlap,
  so sharing it is safe. Moving a switch or a ghost in the art means
  updating its row by hand (blue_2's upper switch moved once and stopped
  working). blue_2: ledge = upper switch (22,20), the 3 pink (shadow)
  platforms (row 11, columns 20–60) → medium blue (solid); doors = lower
  switch (71,38), the 6 medium blue doors (columns 15–59, rows 32–40) →
  pink (open). blue_3: 4 ghosts, see Levels. blue_boss: 1, timer only
  (`ghostFrom` = `ghostTo`: `ghostSwap` swaps nothing, the debug art
  check skips it; the clunk and clinks still play), the switch's
  cooldown (gray while it runs; author removed the ledge once switches
  showed active/inactive). Pink
  is the only possible "open" color: swapping to the background couldn't
  be undone. A swap that leaves the player inside something solid (a
  door closing on them) pushes them one column right (`ghostPushOut`;
  right of every door is open; author's choice: right, not left, so the
  last door can't skip to the exit), else one row down (author's
  choice: blue_boss's ledge turns solid while the player is in it,
  bumping the switch above), or `DEATH_CRUSH` if both are solid. The door swap is
  405 pixels, ~18K cycles: may drop a frame. Each switch (if its
  `ghostStepsLeft` = 0) swaps with `swapColorRect` + `SND_CLUNK`,
  for its `ghostSeconds` (blue_2: 8 s, tested: author says 8 is right; 3 too short, 10 too easy; blue_3's bridge 10 s, the author's choice for its round trip): `SND_CLINK` every second
  (e.g. 1–7 s of 8), plus 2 quick clinks in the last second (`GHOST_QUICK_STEPS`=3
  steps of `GHOST_QUICK_TICKS`=20: 7⅓, 7⅔ s of 8), swapped back + clunk at
  the end, then re-armed; presses meanwhile are ignored. `ghostStepsLeft`
  counts timer steps (seconds + `GHOST_QUICK_STEPS` − 1). `EVT_LEVEL_START` re-arms.
- **Beaten worlds:** `bossesDefeated` (`DEFEATED_GREEN/BLUE/PURPLE/YELLOW`
  = $01/$02/$04/$08, hole order, `warpHoleBit`); set only when a boss's
  outro is over (author's choice: the friend has run off, the controls
  come back: `bossFriendStep` green, `blueFriendStep` blue), so the Space
  cheat never counts. Each warp start fills every beaten hole: `copyArea` of its 10
  columns from +`WARP_FILL_SRC`=64, rows `WARP_FILL_Y`=38–47, and adds its
  friend hopping (`FRIEND_HOP`, title style) at `warpFriendX`, row
  `WARP_HOP_Y`=37. `gameStart` clears it. `warpFriendX/Color` tables.
- **gameStart** (called by `main`): resets whole-game state (so far
  `warpVisited`, `bossesDefeated`) and starts level 0. Call it to restart the game.

## Levels

- Each level is `$D00` bytes: `.align 256`, `levelData:` header page,
  `.align 256`, `background:`, `levelDataEnd:` (asserted).
- Header: `levelBgColor`, `levelSpikeColor`, `levelStartX/Y`, `levelScroll`
  (`$FF` = scroll), `levelId`, `levelShadowColor`, `objCount`, then 8
  tables (`objType`, `objX`, `objY`, `objWidth`, `objColor`, `objMin`,
  `objMax`, `objDir`) of `OBJ_TABLE_SIZE = 30` entries each = 248 bytes.
  8 bytes left for new header state; add new bytes after
  `levelShadowColor` (the active level's labels follow automatically).
- The active level lives at `ACTIVE_LEVEL` = `$1000`–`$1CFF` (free RAM
  between lo-res page 2 and the binary), not in the binary: game.asm
  includes `level0.asm` in the `ACTIVE` segment (`start2000.cfg`: memory
  area at `$1000` with `file = ""`), so its global labels (`levelBgColor`,
  `objX`, `background`, …) get real addresses but no bytes are written.
  ca65's `.org` isn't per segment, so the code saves `codeOrg = *` and
  restores `.org codeOrg` after the include. Garbage until `gameStart` →
  `startLevel(0)` copies level 0 in.
- **Stored levels** are RLE packed inside the binary. `src/levels.asm`
  (each level inside its `.proc levelNData`, back to back in level
  order, `LEVEL_SIZE` = `$D00` each; a `Level` macro line per level
  asserts size and position) links with `src/levels.cfg` into the raw
  `build\levels.bin`; `scripts/packLevels.py` packs each level into
  `build\levelsPacked.asm` (`levelPackLo/Hi` + `levelPackN:` streams, an
  assert on `LEVEL_COUNT`; it unpacks every stream again to check, and
  prints each level's packed size and the total on stderr), which
  game.asm includes before the level tables. `src/levelDefs.asm`
  (included by levels.asm and game.asm) has `OBJ_*`, `LEVEL_SIZE/PAGES`
  and the `LEVEL_*` enum + `LEVEL_COUNT`.
- **RLE format:** per level, tokens with a control byte C: `$00–$7F` =
  literal, the next C+1 bytes; `$80–$FF` = run, the next byte repeated
  (C & `$7F`) + 2 times (2–129). No end marker: a stream unpacks to
  exactly `LEVEL_SIZE` bytes. Encoder (greedy): runs ≥3 always, a run of
  2 only when no literal is in progress. Row-major RLE (the background's
  layout) packs the 9 current levels from 29,952 to 8,317 bytes (924
  average, purple_1 the biggest at 1,208, yellow_1 the smallest at 626);
  column-major was much worse. Busy art (vertical edges, speckles) packs
  worse; the author said changing art for packing is a last resort.
- `startLevel(A)` → `copyLevel` (unpacks the stream into `$1000` until
  `levelDataEnd`, using `mapPtr` source / `screenPtr` destination;
  ~18 cycles/literal byte, ~13/run byte; 57–68K cycles = 3.3–4 frames
  per level, checked by running the assembled code in a small 6502
  emulator against levels.bin) → reset queue/timers, pick handler →
  `initObjects` → player start → `playerInit` → post
  `EVT_LEVEL_START`.
- Order (= ids 0–13): 0 `level0` (title page), 1 `level_warp` (pick a
  world), 2 `level_blue_1`, 3 `level_purple_1`, 4 `level_green_1`,
  5 `level_green_2`, 6 `level_yellow_1`, 7 `level_green_boss`,
  8 `level_blue_2`, 9 `level_blue_3`, 10 `level_blue_boss`,
  11 `level_purple_2` (the author's, in progress), 12
  `level_yellow_boss`, 13 `level_green_3` (the author's geyser test, in
  progress) (appended; play order comes from `levelNext`). Procs are
  `level0Data`, `levelWarpData`, `levelBlue1Data`, … Worlds: each has a
  friend whose color matches the world, 2–4 levels + a boss (planned).
  The boss level's dark green spike color is intentional.
- **level_blue_3** (the author's design; tested and liked; replaced
  Claude's generated placeholder). Start (55,2).
  Four ghosts (all 8 s), switches matched by objX:
  top left switch (13,6) → top middle pink ledge (columns
  62–68, row 12); top right switch (116,6) → the medium blue
  horizontal door (62–68, row 18) turns pink (open); lower middle switch (52,37) → the 2
  bottom pink ledges (rectangle 38,37 33×1: 38–48, 58–70); lower
  left switch (32,37) → the medium blue door (column 73, rows
  31–42, gray caps at rows 30 and 43) turns pink (open). Ledges turn
  medium blue (solid). Medium blue is the ghost swap color: the doors
  are drawn in it (closed = solid), ledges turn it; it's in no other
  pixel, and the rectangles don't overlap. The shadow ring
  (pink center) is at 116–118, rows 31–33, with 2 more pink pixels above
  it (117, rows 29–30): open decoration, outside every ghost rectangle.
  Pink must be the shadow color, or the ghosts do nothing useful. Right
  of the door is open on all its rows (push-out is safe). 6 crumbling
  ledges on row 12 (12, 28, 44, 81, 98, 115). Checkpoints (22,11) (so dying can't skip the wait for the ghost bridge), (65,29),
  (75,11), (78,37) and (109,11); the last is there so hitting the top
  right switch and dying can't respawn the player back in the middle.
  Switches never set the respawn point here (author's choice: a
  crumbling ledge is under the top right switch); only `bossSwitch`
  does that.
- **level_blue_boss** (id 10, `blueBossEvents`; the author's art and
  design; builds, emulator-tested script, untested in AppleWin). Locked
  screen 0–39; start (24,3). Art (all byte aligned): bricks rows 32–33
  (columns 3–25), 3 pillars rows 34–41 at columns 3–8, 12–17, 20–25
  (undamaged, slightly, more), magenta lava below, row 42 the way out
  (stays), the cage (medium blue, columns 31–37, rows 35–39, on a dark
  blue floor, row 40; friend at (34,39); its way out medium blue along
  row 39 to the right wall pixel (39,39)), a dark blue floor block above
  it (columns 29–39, rows 31–33: Nibble lands there when the crumbling
  ledges are gone; author's change, replacing a lava → wall swap in
  the outro), the exit plug (medium blue, column 1, rows 42–47), a
  staircase of 5 light gray crumbling ledges (rows 27…11) up to the
  switch (35–37, row 6, in a dark blue box, nothing under it; no
  shadow color). Off screen: arm-up frame (rock in hand) columns 41–63 and
  straight-arms frame 79–101, rows 8–31, both drawn at columns 1–23
  (they're 38 apart, so offsets +40 and +78: the bodies line up); rows
  6–7 and 32–33 of the copies are blank, so a 26-row copy erases above
  or below him (`blueBossDraw`: A = source column, X = source row, Y =
  destination row). Boulder 4×4 at (41,38) (same as the rock in the
  arm-up frame at screen (1,16)); explosion 72–77 × 34–41; blank
  64–69 × 34–41 (erases a pillar).
  Script (`bluePhase`, timer 2): locked, wait until Nibble lands
  (`FLAG_GROUND`), `BLUE_DROP_DELAY` 30, the boss drops in (top at rows
  2, 4, 6, 8, `BLUE_DROP_TICKS` 3), thunk (`SND_BUMP`) that bumps
  Nibble from 24 to 25 (`bluePushPlayer`, introducing what his hops do;
  author's request), `BLUE_SONG_DELAY` 30, `TUNE_BOSS`; its
  `EVT_TUNE_END` unlocks (like green). Fight:
  idle `BLUE_IDLE_MIN` 40 + (`random` & $3F) ticks (`BLUE_THROW_IDLE_MIN`
  80 + that after a throw; author's request), then 1 in 2 a hop
  (`BLUE_HOP_CHANCE` 1; was 1 in 4)
  (`SND_JUMP`, 2 rows up for `BLUE_HOP_TICKS` 10, down with a thunk;
  `bluePushPlayer`: Nibble standing on row 31 at column ≤ 25 is pushed a
  column right if open, so from 25 into the lava), else a throw (arm-up
  frame for `BLUE_ARM_TICKS` 60, then the straight frame + a boulder,
  `SND_PEW`). Nibble may climb on him (author's request; the old
  `BLUE_LEFT_LIMIT` 22 was removed): after every frame `blueBossDraw`
  checks whether it was drawn over Nibble and lifts him 1 or 2 rows (he
  rides a hop up, falls when it lands), else `DEATH_CRUSH` (under a
  foot landing from a hop: author's choice).
  Boulders (`throwBoulder`, `moveBoulders`, `boulderTouch`; timer 4,
  every tick): start at (1,16), a column right every `BOULDER_STEP` 3
  ticks, rows by an 8.8 slope = (player row − 18) × 256 / (player
  column − 3) (a small divide; |slope| < 1), aimed so the boulder's
  middle crosses the player; kept on rows 0–44; smashed (`SND_CRACK`)
  after column 35 (the wall is 39). Touching a non-transparent pixel of
  the art kills (`DEATH_BOULDER`). Simulated: an idle Nibble on the
  bricks gets hit.
  Switch: a timer-only row in the `ghost*` tables (cooldown 8 s, the
  switch gray meanwhile); `blueBossEvents` passes everything it doesn't
  handle to `ghostEvents`. `blueSwitch`: during the fight, with the
  ghost armed and no pillar exploding, the press goes to `ghostEvents`
  first, then `bluePillarHit`: each pillar left takes the next one's art
  (right to left), the explosion goes on the rightmost
  (`SND_CRUMBLE`), `BLUE_EXPLODE_TICKS` 20 later the blank (`blueTick`).
  Last pillar (author worried about dying in the outro): lock, stop the
  script, stop the switch's cooldown timer and remove the crumbling
  ledges (a quiet outro: their cracks, crumbles and the clinks were
  noise; author's request), hide the boulders (Nibble falling down the crumbling ledges
  lands on the floor block), the friend stands. After the blank: sink (18 steps of
  `shiftAreaDown` on columns 1–25, rows 6–41, `playBubble`, 6 ticks
  each; rows 6–7 in case he's mid hop), medium blue
  gone (`blueSwap` tables: the cage, columns 31–39 × rows 35–39, incl.
  the way out along row 39 → black; exit → black),
  `SND_SWITCH`, 60 ticks, `TUNE_TITLE`, its end + 60, the friend cheers
  and runs off through (39,39), which is then plugged dark blue,
  `DEFEATED_BLUE`, unlock. Falling off at column 1 ends the level.
  Emulator-tested with this art: Nibble ends the outro safe at (36,30). Friend steps run from timer 4 (a counter),
  so timers are 0 tune, 1 ghost, 2 script, 4 every tick (3 free; fewer
  events per tick). Emulator test: intro, fight (hops, throws, deaths),
  3 presses (one during the cooldown ignored), outro to the end; rows
  42–47 unchanged except the exit, no medium blue left, the sink area
  empty.
- **level_yellow_boss** (id 12, `yellowBossEvents`; the boulder run, the
  author's idea; builds, run in a 6502 emulator, untested in AppleWin).
  Art: Claude's spiral slope, then the author's bumps, specks, cage,
  checkpoint and the friend's way out: one corridor down a row every 8
  columns on average, twice round the 128 columns (lap 2 under lap 1),
  gray rock with yellow sparkles (author's choice: the world's color as
  detail, like green's brown walls; was yellow rock with orange specks),
  black background, start (13,1), checkpoint at
  column 0 (row 28: the start of lap 2, halfway). Distance = column (+128
  on lap 2: row ≥ 17 + column/8); formula floor = `YB_TOP` 13 +
  distance/8. The boulder: sprite 0 with its own art (`yellowBoulder`,
  from `images\yellow_boss_sprite.png`: 8 frames of 8×8 side by side,
  black transparent; frame = ((distance − `YB_DROP_X`)/2) & 7, so frame
  0, upright, is at column 2; the author's PNG had another emulator's
  palette, swapped for the project's, indices unchanged), row from the
  distance (bottom on the formula floor under distance+2; drawn over
  bumps), `YB_SPEED` $29 (Nibble's `MAX_VX` $2B), random hops
  (`ybHopRows`, up to 3 rows, `SND_BUMP` landing; none from `YB_NO_HOP`
  232). Touching its art = `DEATH_BOULDER` (`ybTouch`), and so does its
  left edge passing Nibble's distance (`ybPassed`; author's request: a
  dip or a hop let it by and he could walk the rest; the final hole is
  past where it stops). Intro (level start, and a respawn at the start):
  locked while Nibble falls; once he lands the boulder drops in at
  column 2 from 8 rows above its resting row (2 rows every 3 ticks,
  from above the screen), thunk; the first time `TUNE_BOSS` plays and
  the controls stay locked until it ends, then they come back and it
  rolls (`ybWait` = `YB_WAIT_TUNE`; author's request); a respawn at the
  start: controls back at once, it rolls after `YB_WAIT` 60. A checkpoint respawn
  (`EVT_RESPAWN`) puts it `YB_GAP` 16 columns behind him, rolling after
  `YB_WAIT`. Timers: 0 tune, 1 every tick (`ybTick`: boulder, friend
  steps), 2 outro (`ybPhase`: FALL, DROP, RUN, SPIN, SMASHED, SONG, CHEER,
  RUNOFF, DONE).
  End: the yellow world's friend (light blue) hops in the cage (medium blue $6, like the other bosses; columns
  120–126, rows 36–41, standing row 40); the cage's left wall stops
  Nibble over the 1-wide hole at column 119 (rows 43–44), which drops
  into a tunnel (row 45) leading left and off the bottom at columns
  107–109. `REGION_YELLOW_HOLE` (119, 43–45) locks the controls, once
  (the handler clears the region: after the outro Nibble may climb out
  and drop back in, which used to lock him for good); at
  `YB_CAGE_HIT` 242 the boulder smashes into it (`SND_CRACK`), the cage
  → background (`swapColorRect`), the friend stands on row 41; the
  boulder spins in place (`ybSpinStep`: 16 frames, 4 ticks each, a
  `playBubble` each; author's request), blinks 4 times (6 ticks each
  way) and is gone, 60 ticks,
  `TUNE_TITLE`, its end + 60, cheer, run off (row 41 past column 127 into
  the author's passage, columns 0–15, and its shaft at 15),
  `DEFEATED_YELLOW`, (0,41) plugged gray (`YB_ROCK_COLOR`) (the player must not follow
  the friend), unlock; Nibble walks the tunnel and falls off → warp.
  Emulator run: intro (locked fall, drop rows −8…4 then 5, frame 0,
  tune, roll at its end), idle death, start respawn (intro, no tune),
  checkpoint respawn (boulder at 112 for Nibble at 128), passing kills,
  the ending through to the warp with the yellow bit set and the plug.
- **Purple boss plan** (discussed, not built; purple = the moving
  platform world): a skull whose jaws slowly close as he bites; Nibble
  crosses the mouth over the teeth before they close (author's idea).
  Moving platforms only outside the skull (author's choice): platforms
  draw along their paths and don't know about boss art, so none may be
  in the jaws' reach. Engine fit: jaw steps = `copyArea` from an off
  screen copy (2 rows a step: whole bytes; 1 would need a second,
  shifted copy), reopening = the same backwards; new: after a jaw step,
  Nibble inside a solid pixel = `DEATH_CRUSH`. The teeth are plain solid
  rock, not deadly to touch (author: hard enough without; only being
  crushed kills). Proposed, not decided: 3 rounds alternating sides (a
  switch at each end, faster each time), upper jaw only or both, the
  pink friend caged in an eye socket.
  Alternative the author may also draw, to compare: the Crusher, a giant
  purple stone face/piston at the top of a locked screen that flashes,
  slams down a set distance and slowly rises; Nibble rides platforms
  between safe pockets to switches that jam it (reach shrinks / a pocket
  opens), 3 presses. Same engine pieces: `copyArea` frames in byte steps,
  the crush check after a step, a ghost row as the switch cooldown, the
  blue boss's script/outro pattern; its reach must also stay clear of
  every platform path.
- **Color conventions** (author's, all worlds except yellow): moving
  platforms light blue, checkpoints yellow, crumbling ledges orange,
  switches aqua (gray when inactive, set by code), drips = the spike color (poison). Spike colors: blue and
  purple magenta ($1; the author didn't like pink in purple, so the two
  worlds share it), green dark green. Background black
  with dark blue / brown / purple walls. Ghost (shadow) pink / solid
  medium blue in level_blue_2.
- **Add a level:** PNG in `images\`, a line in `build.bat` with a new
  unique `--id`; in `levels.asm` a `.proc levelNData` include and a
  `Level` line; a `LEVEL_*` entry at the same position in the
  `levelDefs.asm` enum; a `levelNext` entry and a `levelHandlerLo/Hi`
  entry for its id in `game.asm`.
- **Memory:** the binary loads at `$2000`, 20586 bytes incl. the `$3A`
  byte header (20,528 on disk), code + packed levels ending at `$702F`
  (asserted below `$BF00`): ~10.1K code/data + 10.2K levels (11). Code and
  levels share the ~20K left below `$BF00` (~22 more average levels; each
  1K of code costs about one level). If it runs out: aux memory (as in
  commit a7351ab) or LZ packing.

## Level PNG format (scripts/imageConvert.py --level)

Drawn in Aseprite. 128×48 indexed PNG, 19-entry palette: 0–15 the lo-res colors in Apple
order, 16 MARK chartreuse (128,255,0), 17 PATH cyan (0,255,255),
18 PATH2 rose (255,0,128).

**Player start:** exactly one lone white pixel (no white among its 8
neighbors). White blobs are ordinary pixels. Not directly on a spike.

**MARK groups** (4-connected, must not touch), told apart by shape:

| Shape | Meaning |
| --- | --- |
| 1 pixel | spike color = pixel to its left; becomes a spike (at most one that isn't a switch end; none = no spikes, `levelSpikeColor` = `$FF`, which matches no color, so the engine needs no check; the converter notes it on stderr. Title and warp have none) |
| two 1 pixel markers, 2 apart in a row or column | switch: the pixel between is the switch color (not white, background or spike); becomes 3 solid pixels. A lone pixel 2 from two others is an error |
| 2×2 | background color = pixel left of its top left (exactly one) |
| 1w×2h | checkpoint: bottom 2 pixels of a column ≥3 tall on solid ground |
| 2w×1h | crumbling ledge: 2 end pixels of a 1-high row ≥3 wide |
| 3×3 L (left column + bottom row) | lock the screen; L's middle column = screen column 20 (at most one; start must be on that screen) |
| 3×3 ring (8 pixels around the middle) | shadow color = the middle pixel (at most one; not background or spike; no object or switch may be that color); the ring becomes the shadow color |

**Paths** (PATH and PATH2 behave the same; alternate them so paths can
touch). Fill the pixels the object sweeps but doesn't start on:

- Horizontal: one row beside the platform. Platforms must be ≥2 wide.
- Bullet: a single pixel at one end of a horizontal path; fires toward
  the other end.
- Vertical: a rectangle the platform's width above/below it.
- Drip: 1-wide vertical path with the drip pixel at the top.
- Geyser: 1-wide vertical path with the geyser pixel at the bottom (it
  may be part of a wider row of its color, e.g. a lava pool's surface:
  then just the pixel under the path). A pixel mid-path is an error. A
  geyser that isn't the spike color needs the pixel above its path open
  (converter error otherwise).
- Ambiguity rules: a strip with path on both sides wins, else the only
  strip 1 pixel high. A same-colored pixel above/below with its own path
  beside it doesn't count as thickness (stacked bullets). A strip ABOVE a
  vertical path is split where the other path color is below it, so
  drips/vertical platforms can sit side by side. Ledge markers use the
  same 1-pixel-high rule.
- More than 30 objects is an error.

## Level design hints (player reach)

Simulated from the jump table, 8.8 positions and the tick order (X, jump,
Y), over every subpixel start:

- **Speed:** `MAX_VX` = $2B = 0.168 columns/tick ≈ 10 columns/s (the
  source comment's "5 cells/sec" is stale); ~8 ticks to reach it from a
  standstill (about half a column lost).
- **Jump:** 38 ticks in the air on level ground (0.63 s), ~6.4 columns.
- **Gap, same height, full speed:** 5 columns always; 6 with a jump at
  the edge, or any coyote jump 0–4 ticks after walking off (the first
  6 ticks of the fall stay in the same row); 7 only on the last coyote
  tick with a lucky subpixel. Design: ≤5 easy, 6 hard (full speed and
  timing), 7+ needs a platform.
- **Height:** a held jump peaks 5 rows up and hangs there 14 ticks
  (~2.3 columns at full speed); rising: 1 row 2 ticks, 2 rows 2, 3 rows 3,
  4 rows 4. So a ledge top up to 5 rows above the floor is reachable
  (comfortably, thanks to the hang); 6+ needs a platform or lift. The
  ledge's side blocks until the player is above its top, and its
  underside is a head bump: jump from just before the wall. A tap
  (released at once) reaches only 2 rows.

## Art rectangles (scripts/imageConvert.py --rect)

`--rect X Y W H --label name input.png` (stdout) grabs a W×H rectangle
for `copyRect`: exact Apple colors only (markers are an error), Y and H
even. Emits `NAME_X/_Y/_WIDTH/_HEIGHT` (label → UPPER_SNAKE, e.g.
`titleHole1` → `TITLE_HOLE1_X`) and `name:` with H/2 rows of W bytes
(byte = 2 rows, low nibble top). The coordinates live only in
`build.bat`; game.asm's `rect*` tables use the constants. Title frames:
`images\level0_hole1..3.png` = full copies of level0 with the hole
opening, each rectangle = what changed since the previous frame (no
auto-detection, by request). The old picture mode was removed (author
deleted `title.png`).

## Objects

Types: `OBJ_NONE=0`, `HPLAT=1`, `VPLAT=2`, `CHECKPOINT=3`, `LEDGE=4`,
`DRIP=5`, `BULLET=6`, `SWITCH=7`, `GEYSER=8`. Each platform moves once every
`PLAT_TICKS=12` ticks, on the tick given by `objPhase` = starting row mod
12 (a 30-byte table in game memory, set by `initObjects`), so the drawing
is spread over frames and platforms starting in the same row stay in
step. `checkObjects` dispatches the rest. Staggering plus the fast
`drawObjRow` (~36 cycles/pixel) fixed level2's (now level_purple_1) dropped frames (11
platforms; tested).

- **Platforms:** carry riders (`checkRider`), push the player, crush if no
  room. Horizontal moves erase 1 pixel and draw 1; vertical moves erase and
  redraw a row (`drawObjRow`).
- **Checkpoint:** solid column; touching it sets the respawn point, removes
  it, posts `EVT_CHECKPOINT`.
- **Crumbling ledge:** stepping on it starts a timer: white `LEDGE_FLASH=4`,
  own color `LEDGE_SOLID=36`, white `LEDGE_WARN=20`, gone, then reappears
  (silently, on purpose) when the player isn't in its span.
- **Drip:** solid pixel in the background. Waits `DRIP_WAIT=60`, falls a row
  every `DRIP_FALL=2`. Spike color kills; other colors are harmless and
  splash on the player. Start timers staggered by `(objX*4) & $3F`.
- **Geyser** (author's idea; builds, run in a 6502 emulator on a test
  level, untested in AppleWin): a column of its color shooting up from
  its bottom pixel (`objMax`) to the top of its path (`objMin`) and
  falling back like a thrown ball: shared table `geyserFall[t]` = rows
  fallen from rest after t ticks at gravity `GEYSER_G` 12/256 rows/tick²
  (built by `.repeat`; Nibble falls at 9.5/256, so the column drops away
  from under a rider at the peak: one landing, no repeated land sounds);
  `geyserInit` stores T (ticks to rise its height H, first t with
  geyserFall ≥ H) in `objPhase`; flight tick k = 0..2T puts the top at
  `objMin` + geyserFall[|k−T|] (fast at the bottom, hanging at the top;
  a 20-row path is ~58 ticks in the air). Waits `GEYSER_WAIT` (=
  `DRIP_WAIT`, 60) between shots, staggered like drips (`staggerTimer`),
  a bubble (`SND_BUBBLE`, random pitch) on launch if on screen and idle,
  skipped while the controls are locked. Drawn incrementally (only the
  rows the top moves through; the bottom pixel is never erased, so a
  pool stays whole). Spike color: kills like spikes, and rising into the
  player kills (`DEATH_SPIKE`). Other colors: an elevator: rising into
  the player lifts them a row per row (`geyserHit`; `DEATH_CRUSH` if
  that row is solid). Emulator test: 20-row elevator rides to the row
  above its path and lands once; rock added above crushes; a lava one
  kills.
- **Bullet:** invisible until the timer hits `BULLET_WAIT=120`, then moves a
  column every `BULLET_STEP=3` ticks; afterwards waits a random
  `random & $3F`. For the last `BULLET_WARN=30` ticks before firing, a white
  pixel flashes at the start (screen overlay, not solid). Spike color kills,
  other colors push (crush if blocked).
- **Switch:** 3 solid background pixels, horizontal (`objWidth` 3) or
  vertical (`objWidth` 1); `objMax` = height, `objMin` = pressed latch.
  `checkSwitch` presses it when the player stands on it (incl. landing,
  walking onto it), head bumps it (`bumpHead`) or walks/jumps into its side
  (`bumpSideX/Y` from `playerMoveX`); just being beside/under it doesn't
  count (author's choice). Posts `EVT_SWITCH` once; the latch clears when
  none of the player's 4 neighbors is part of it. **Press feedback:**
  `pressSwitch` (X = object) paints the switch white in the background
  (`paintSwitch`; white is solid like the switch and presses go by
  position) for `SWITCH_FLASH`=8 ticks, timed in `objDir` (unused by
  switches before) and counted down in `checkSwitch`, which repaints
  `objColor` (so the converter's switch color is now used), and plays
  `SND_CLICK` (pitch 60, 2 ticks). The default handler calls it for every
  `EVT_SWITCH`; level handlers call it only for presses they act on:
  `ghostEvents` when a ghost starts (not while it runs, so no flash = not
  armed; switches that aren't ghost switches go to the default),
  `bossSwitch` for the lit switch. Their own sound (clunk, switch)
  replaces the click on the same tick. What it does is up to
  the level handler, e.g. `swapColorRect` (the old whole-level
  `clearColor` was removed: a rectangle is much faster).
  **Inactive = gray** (author's request, everywhere): `switchOff` /
  `switchOn` (X = switch) → `setSwitchColor` (sets `objColor`, paints
  now unless it's flashing, then `checkSwitch` paints it when the flash
  ends). Off = `SWITCH_OFF_COLOR` gray ($5); on = the switch's own
  color from the level (`objOnColor`, a game-memory table filled from
  `objColor` by `initObjects`; author's request, so switches can be
  color coded). `ghostEvents`: off while the ghost runs, on when it
  re-arms (`ghostObj` = each
  row's switch object, stored at the press). Green boss: the switch to
  press on, the other off, both gray once beaten. Blue boss: gray
  during the cooldown and for good after the last pillar (presses then
  ignored; its timer-1 hook re-grays it when the ghost re-arms). Plain
  switches (default handler) stay on. Don't use gray as a level's
  background or shadow color if it has switches (yellow_1's background
  is gray $5, no switches yet): a gray switch would be open, not solid.
  Emulator-tested: blue_2, blue_3 (gray after the flash, back on 481
  ticks later; with switches recolored light green/yellow they come
  back in their own colors), the blue boss, the green boss.

## Sound

One sound at a time. `soundStep` runs in `waitVBL`'s wait loops (delay
`soundPitch×5` cycles, toggle speaker); `soundTick` once per frame applies
the slide. `playSound` replaces, `playSoundIfIdle` only plays if silent or
the same sound. Keep pitch ≤ ~200 so VBL latency stays low.

```
;   jump land ride crack crumble death checkpoint bump level drip pew switch hop bubble clunk clink click
soundPitchTable: 40,120,180,30,60,100,80,150,180,35,20,200,50,150,170,30,60
soundSlideTable: <-2,8,0,6,10,6,<-4,10,<-8,<-6,8,<-5,<-6,<-12,5,0,0
soundTicksTable: 10,4,2,4,12,16,16,3,20,3,6,36,5,4,6,3,2
```

- "Progress" sounds rise, "bad" sounds fall. Checkpoint and level should
  stay similar (both rising, checkpoint shorter).
- The author likes the current sounds (especially the drip); keep them
  unless asked.
- Ride only ticks when platforms actually move. Drip/objectSound play only
  if the object is on screen; pew plays if any part of the path is.
- `playNote` (A = pitch, X = ticks, no slide, `soundId` = `SND_NOTE` $FF)
  plays a plain tone. pitch ≈ (1020484 / (2 × Hz) − 30) / 5; pitch ≤ ~200
  means the lowest note is ~B4.
- **Tunes:** `playTune` (A = `TUNE_*` = index of the first note in the
  shared `tunePitch` / `tuneTicks` tables; each tune ends with a 0 length).
  One tune at a time, on `TUNE_TIMER` = timer 0: each note plays for its
  length, the next starts after length + `TUNE_GAP`=4.
  `defaultEventHandler` advances it (`tuneTimer`), so level handlers just
  pass `EVT_TIMER` on; `EVT_TUNE_END` (X = `TUNE_*`) at the end
  (`tunePlaying` guards against a stray timer 0). A sound effect cuts a
  note but the tune keeps time; `startLevel` stops it. Add a tune: append
  notes + a 0 to both tables, `TUNE_X` = index of its first note.
- Tunes so far: `TUNE_TITLE` = 0, `TUNE_BOSS` = 5 (index of first note).
- **Title tune:** `TUNE_TITLE` = C5 E5 G5 C6 (189,149,124,92 /
  8,8,8,24), played by `titleEvents` (level 0's handler) every time level
  0 starts. Controls stay live on purpose (the author likes moving to it).
- **Boss intro** (`boss1Events` / `bossRise`, timer 1): lock; after
  `BOSS_RISE_DELAY`=60 the slime boss rises out of the ooze in
  `BOSS_BYTE_ROWS`=10 steps of `BOSS_RISE_TICKS`=6: step k copies the top
  k byte rows of the copy of him at columns 70–96 (64 to the right, off
  the locked screen; level_green_boss.png has him blank at 6–32 × 16–35) to the
  bottom of his area with `copyArea`. The author redrew him to rows
  16–35 (whole bytes) with the ooze top at row 36, so no nibble work is
  needed. Each step plays `SND_BUBBLE` with `soundPitch` set to
  `BUBBLE_PITCH`=120 + (`random` & `BUBBLE_RANDOM`=$3F). When risen:
  `playTune(TUNE_BOSS)` = G5 F#5 F5 C#5 (124,132,140,178 / 12,12,12,40:
  chromatic creep down then a tritone drop); the controls unlock on its
  `EVT_TUNE_END`, not when he's up. `BOSS_SONG_DELAY`=90 ticks (1.5 s)
  between the last rise step and the tune (author's request: only the
  rising should be heard). Caged friend (aqua, `BOSS_FRIEND_X/Y` = 36,30,
  removed from level_green_boss.png and made friend 0): stands during the intro,
  hops (timer 2) after the unlock; cage interior rows 27–30 fits the
  3-row hop. Two switches, pressed in turn (author's design, so the
  player crosses under the drips 4 times): `bossSwitchOrder` = objX 36
  (right), 1 (left, in the start area), 36, then the exit on the left.
  `bossPresses` counts; `bossLightSwitches` paints the one to press
  on and the other off (`switchOn` / `switchOff`, all off once beaten). The gray one, or any press while
  his face flashes or in the outro, does nothing (no flash). Each press:
  `pressSwitch`, respawn = the player's position (dying can't skip a
  ride), the next switch lit, and he's hurt: he sinks 2 rows
  (`bossLower`, one step of the sink, drawn from the hurt copy:
  `bossSrcX` = hurt from the first hit on; author's request), then
  `BOSS_PHASE_HURT`, `bossHurtStep` swaps his face (`bossFace`: the
  rectangle columns 11–27, rows 20–27 where the copies differ, 2 rows
  lower per byte row sunk) between the hurt
  (squinting) copy at 98–124 (`BOSS_HURT_SRC_X`, author's art; rows
  14–15 above it blank too) and the normal one, with a bubble.
  `BOSS_HURT_FLASH` = 0 (author's choice for now): hurt held 60 ticks
  (`BOSS_HURT_SWAPS` 1), then normal; 1 (tested, liked, kept as an
  option): flashes, 7 swaps × 8 ticks (~1 s, ending normal). The last press ends hurt and starts the outro, controls
  locked throughout: `swapColorRect` medium blue → background in two
  rectangles that hold all of the level's medium blue, each as small as
  possible: the cage (`BOSS_CAGE_*`: columns 34–39, rows 26–30) and the
  player's way out on the far left (`BOSS_EXIT_*`: columns 1–3, rows
  12–47), ~6K cycles together, `lockInput`,
  `removeObjects(OBJ_DRIP)` (drips gone for good: easy way back;
  author's choice), `SND_SWITCH`, friend stands. `bossPhase` (`BOSS_PHASE_INTRO /
  SINK / SONG / CHEER / HURT`) drives timer 1 (`bossStep`): after the
  hurt flash `bossSink` (`bossLower` steps) = the rise in reverse from
  the hurt copy (`bossSrcX`, so he sinks squinting) with the same
  bubbles, going on from where the hits left him (7 byte rows) (each step copies the rows left plus the
  blank rows 14–15 above the copy to erase; those must stay blank);
  `BOSS_OUTRO_DELAY`=60; `TUNE_TITLE` (the happy tune; its
  `EVT_TUNE_END` → CHEER phase, while `TUNE_BOSS`'s end = intro unlock);
  60 more; the friend cheers and runs off; when he's gone
  `bossFriendStep` plugs his exit (39,30) with brown (`setPixel`;
  the switch had opened the right wall there, and columns 40–63 are
  empty, so the player could leave off screen and fall off → title) and
  unlocks. The cage bars and wall gaps are medium blue (was light blue,
  so the platform could be light blue like every level's). `bossShow` =
  the shared copy (`bossSrcX`) + bubble. Emulator-tested: unlit presses
  ignored, colors swap, each hit drawn hurt 2 rows lower and back to
  the normal face a second later, the last press sinks him hurt (each
  step = the top of the hurt copy), beaten and unlocked at the end.
- **removeObjects** (A = `OBJ_*`): erases every row object of that type
  from the background and sets it to `OBJ_NONE` (not checkpoints).
  Verified by a pixel
  simulation: the last frame = the copy pasted in place, nothing else
  changes.

## Debug build

`DEBUG = 1` near the top of `game.asm`; set it to 0 for release. It
enables:

- the Space next-level cheat,
- `checkFrameTime` (start of `waitVBL`): detects a frame that didn't fit
  (IIe/IIgs already in vertical blank, or the IIc VBL flag already set),
  counts `missedFrames` (stops at 255) and flashes a white pixel at screen
  (0,0) for 8 frames. Level starts are expected spills.
- a full event queue `BRK`s in `postEvent` (A/X/Y = the event that didn't
  fit; release drops it). Replaced the `droppedEvents` counter, which
  nobody read.
- `ghostEvents` table checks at `EVT_LEVEL_START` of a ghost level: `BRK`
  if the level has more than `GHOST_MAX` rows (Y = the row after them) or
  its rows aren't together (Y = the stray row); either would otherwise be
  ignored silently. Then `ghostCheckRows` checks each of the level's rows
  against the art: `BRK` with Y = the row and A = 1 if no switch has
  objX = `ghostSwitchX` (a moved switch), A = 2 if its rectangle has no
  `ghostFrom` pixel (a moved or recolored ghost).

## Open items

- level_yellow_1 (ex level4, the bullet test level) will be redesigned by the author. Its
  scrolling looks choppier (no dropped frames). Likely cause: long
  horizontal floors give no motion cue and the 1-pixel vertical walls jump
  their whole width each step; maybe NTSC edge fringing on gray/light
  blue. Untested ideas: AppleWin RGB vs TV mode, a black background copy;
  art fix = thicker or irregular walls, background detail.
- Green boss hurt face: `BOSS_HURT_FLASH` (hold vs flash) is temporary;
  once the author decides, remove the other option and the flag.
- Yellow boss frames run ~87% busy (the 8×8 own-art boulder costs ~3,800
  cycles on an odd row), so its sounds are gated shorter each frame and
  sound lower/rougher than the other bosses (67–70%). Author's call: keep
  it (no dropped frames; a rough boulder run fits). If it ever drops
  frames: an odd-row shifted copy of the art plus a per-byte mask table
  (~800 cycles).
- Not done / offered: seed `random` from the first input; migrate
  `images/test.png` (not in the build).
- Declined by the author: per-platform speeds; joystick/keyboard mode keys.
