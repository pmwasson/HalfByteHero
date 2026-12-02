# HalfByteHero

A fast, smooth-scrolling platformer for the Apple II, written in 6502
assembly and played entirely in **lo-res graphics**: the whole screen is
40×48 chunky pixels, and you are one of them.

## The story

Meet **Nibble**, a single white pixel: half a byte of screen memory, hence
the name. One sunny day, while his colorful friends hop happily around,
the earth opens up beneath them and they tumble into a vast underground
labyrinth. Only Nibble is small enough and brave enough to go after them.

To rescue them he'll have to run and jump through hand-drawn caverns full
of spikes, moving platforms, crumbling ledges, poison drips and bullets,
dropping deeper and deeper into the labyrinth: fall off the bottom of the
screen to reach the next level. Some friends are held by monsters. Free
one and it takes a shortcut back to safety, while Nibble presses on
deeper to find the rest.

> HalfByteHero is a work in progress. Levels, features and controls may
> change.

## Features

- **Full-screen lo-res at 60 frames per second**, double buffered and synced
  to the vertical blank for smooth, tear-free scrolling.
- **Hand-drawn levels**, 128 columns wide and wrapping, drawn pixel by pixel
  as images.
- **Real physics for one pixel:** variable-height jumps (hold the button to
  jump higher), gravity and landing,
  with moving platforms that carry you, push you and can crush you.
- **Lots to dodge and use:**
  - **Spikes:** each level picks its own deadly color.
  - **Moving platforms:** horizontal and vertical.
  - **Crumbling ledges:** they flash, crack and fall away after you step on
    them.
  - **Drips:** water is harmless, poison kills.
  - **Bullets:** a flashing warning gives you half a second before each shot.
  - **Checkpoints:** touch one to set where you respawn.
  - **Switches:** press one by landing on it or bumping into it. What it
    does depends on the level: on the boss level it makes every pixel of
    one color vanish, breaking open a cage.
  - **A boss level** on a locked screen, where a slime monster rises out
    of the ooze, guarding a caged friend.
- **Little animated scenes:** the title page tells how Nibble's friends
  fell into the labyrinth, with the camera panning over to watch, and the
  boss level has an intro and an outro. The controls lock while a scene
  plays.
- **Sound and music** on the Apple's one-bit speaker: sound effects for
  jumps, landings, cracks, drips, shots, checkpoints, bubbling slime and
  more, plus short tunes, all played without slowing the game.
- **Joystick or keyboard:** the joystick is detected automatically, and the
  arrow keys always work.

## Levels

Six hand-drawn levels:

| Level | |
| --- | --- |
| 0 | Title screen. It's playable: walk right to find your friends, watch them fall, then jump into the hole after them to start |
| 1–4 | Main levels |
| 5 | Boss level: free your friend from the slime monster |

Falling off the bottom of a level takes you to the next one. Dying (spikes,
poison, bullets or being crushed) sends you back to the start of the level,
or to the last checkpoint you touched.

## System requirements

- **Apple IIe** (128K), **Apple IIc** or **Apple IIgs**: the levels are
  kept in auxiliary memory, so 128K is required
- One 5.25" floppy drive, or any ProDOS-compatible storage
- Joystick optional
- The Apple II and II+ are **not supported**: they have no way for the
  game to sync to the screen

## Controls

| Action | Joystick | Keyboard |
| --- | --- | --- |
| Move | Left / right | ← / → arrow keys |
| Jump (hold for higher) | Button 0 | Open-Apple key |
| Respawn (if you get stuck) | | Return |
| Quit to ProDOS | | Esc |

Moving, jumping and Return are ignored while a scene is playing.

## Download and play

The ready-to-run disk image is in this repository:
[`disk/hbh.dsk`](disk/hbh.dsk), a 140K ProDOS disk that boots straight into
the game.

### On an emulator

Any Apple IIe/IIc/IIgs emulator that runs ProDOS disks will work, for
example:

- **[AppleWin](https://github.com/AppleWin/AppleWin)** (Windows): choose an
  Apple //e (enhanced), insert `hbh.dsk` in drive 1 and reboot. The build
  script launches it this way:
  `Applewin -d1 hbh.dsk`
- **Others:** [MAME](https://www.mamedev.org/),
  [Virtual ][](https://www.virtualii.com/) (macOS) and online emulators
  such as [Apple2js](https://www.scullinsteel.com/apple2/).

### On real hardware

Get `hbh.dsk` onto your Apple II any of these ways, then boot it:

- **Floppy disk:** write the image to a real 5.25" disk with
  [ADTPro](https://adtpro.com/) over a serial or audio cable.
- **Floppy or hard disk emulators:** Floppy Emu, BMOW, CFFA3000,
  MicroDrive/Turbo and similar devices can boot `.dsk` images directly.
- **Existing ProDOS volume:** copy the `HBH.SYSTEM` file to it and run it
  from your program launcher or with `-HBH.SYSTEM` from BASIC.SYSTEM.

## Building from source

The game is built on Windows with these tools:

| Tool | Used for |
| --- | --- |
| [cc65](https://cc65.github.io/) (`ca65`, `cl65`) | assembling and linking |
| [Python 3](https://www.python.org/) with [Pillow](https://python-pillow.org/) | converting the PNG images to assembly |
| [AppleCommander](https://applecommander.github.io/) (`ac-windows`) | putting the game on the disk image |
| [AppleWin](https://github.com/AppleWin/AppleWin) (optional) | running it when the build finishes |

With all of them on your `PATH`:

```
cd src
build.bat
```

This converts the images in `images/` to `build/*.asm`, assembles
`src/game.asm`, writes the disk image to `disk/hbh.dsk` and starts
AppleWin.

## Making levels

Levels are 128×48 indexed PNG images in `images/`, drawn with the 16
Apple II lo-res colors plus three marker colors that tell the converter
where things go: the player start, checkpoints, ledges, switches, and the
paths of platforms, drips and bullets. The levels are drawn in
[Aseprite](https://www.aseprite.org/) with a 19-color palette: the 16
lo-res colors in Apple order, then the three markers.
`scripts/imageConvert.py --level` turns each image into level data, and
the comments at the top of that script describe every marker.

To add a level:

1. Draw the PNG in `images/`.
2. Add a conversion line for it to `src/build.bat`, with a new unique
   `--id N`.
3. In `src/levels.asm`, include it in a new `.proc levelNData` and add a
   `Level` line for it; add its `LEVEL_*` name at the same position in
   the list in `src/levelDefs.asm`.
4. In `src/game.asm`, add its `levelNext` entry (the level that follows
   it) and an entry for its id to `levelHandlerLo` and `levelHandlerHi`:
   `defaultEventHandler`, or the level's own event handler if it needs
   special behavior (switches, scenes, music).

### Scenes and animation

Each level can have its own event handler in `src/game.asm`. The game
posts events to it (level start, falling off, death, checkpoints,
switches, timers, the player entering a region, tunes and camera moves
finishing). Handlers build scenes from a small toolkit:

- timers
- tunes and single notes
- locking the controls
- panning the camera
- actors (colored pixels drawn over the level, like Nibble's friends)
- copying art onto the level

Animation frames can be drawn as full copies of a level image. Then
`scripts/imageConvert.py --rect X Y W H --label name` grabs just the
rectangle that changed, ready to copy into the level when the frame
plays. The title page's opening hole is made this way, from
`images/level0_hole1.png` to `level0_hole3.png`.

## Project layout

| Path | Contents |
| --- | --- |
| `src/` | game source (`game.asm`), hardware defines, build script, linker config |
| `images/` | level PNGs (level 0 is the title page) and the title animation frames |
| `scripts/` | image/level converter, jump table generator |
| `disk/` | the playable disk image and the blank ProDOS template |
| `build/` | generated files (not in git) |

## License

MIT. See [LICENSE](LICENSE).
