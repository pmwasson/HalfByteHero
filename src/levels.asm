;-----------------------------------------------------------------------------
; Paul Wasson - 2026
;-----------------------------------------------------------------------------
; Raw level data (build\levels.bin, not on the disk)
;
; Every level, back to back in level number order (LEVEL_* in
; levelDefs.asm), LEVEL_SIZE bytes each. packLevels.py packs each one
; (RLE) into levelsPacked.asm, which game.asm includes; startLevel's
; copyLevel unpacks one into the active level.
;
; Add a level: its PNG and a line in build.bat (generates build\name.asm),
; a .proc below, a LEVEL_* entry in levelDefs.asm (same position) and a
; Level macro line at the end.
;-----------------------------------------------------------------------------

.include "levelDefs.asm"

.segment "CODE"

; Each level in its own scope so the labels don't clash
; (e.g. levelWarpData::levelData)

.proc level0Data                ; title
.include "level0.asm"
.endproc

.proc levelWarpData             ; pick a world
.include "level_warp.asm"
.endproc

.proc levelBlue1Data
.include "level_blue_1.asm"
.endproc

.proc levelPurple1Data
.include "level_purple_1.asm"
.endproc

.proc levelGreen1Data
.include "level_green_1.asm"
.endproc

.proc levelGreen2Data
.include "level_green_2.asm"
.endproc

.proc levelYellow1Data
.include "level_yellow_1.asm"
.endproc

.proc levelGreenBossData        ; boss level
.include "level_green_boss.asm"
.endproc

.proc levelBlue2Data            ; ghost ledge
.include "level_blue_2.asm"
.endproc

.proc levelBlue3Data            ; chained ghosts
.include "level_blue_3.asm"
.endproc

.proc levelBlueBossData         ; the cyclops (work in progress)
.include "level_blue_boss.asm"
.endproc

.proc levelPurple2Data
.include "level_purple_2.asm"
.endproc

.proc levelYellowBossData       ; the boulder run
.include "level_yellow_boss.asm"
.endproc

.proc levelGreen3Data
.include "level_green_3.asm"
.endproc

levelsEnd:

; Check each level's size and that it sits at its LEVEL_* number
.macro  Level scope, number
    .assert scope::levelDataEnd - scope::levelData = LEVEL_SIZE, error, .sprintf("%s: wrong size", .string(scope))
    .assert scope::levelData - level0Data::levelData = number * LEVEL_SIZE, error, .sprintf("%s: not at its LEVEL_* number", .string(scope))
.endmacro

    Level   level0Data,         LEVEL_TITLE
    Level   levelWarpData,      LEVEL_WARP
    Level   levelBlue1Data,     LEVEL_BLUE_1
    Level   levelPurple1Data,   LEVEL_PURPLE_1
    Level   levelGreen1Data,    LEVEL_GREEN_1
    Level   levelGreen2Data,    LEVEL_GREEN_2
    Level   levelYellow1Data,   LEVEL_YELLOW_1
    Level   levelGreenBossData, LEVEL_GREEN_BOSS
    Level   levelBlue2Data,     LEVEL_BLUE_2
    Level   levelBlue3Data,     LEVEL_BLUE_3
    Level   levelBlueBossData,  LEVEL_BLUE_BOSS
    Level   levelPurple2Data,   LEVEL_PURPLE_2
    Level   levelYellowBossData, LEVEL_YELLOW_BOSS
    Level   levelGreen3Data,    LEVEL_GREEN_3

.assert levelsEnd - level0Data::levelData = LEVEL_COUNT * LEVEL_SIZE, error, "a level is missing a Level line or LEVEL_* entry"
