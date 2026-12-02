;-----------------------------------------------------------------------------
; Paul Wasson - 2026
;-----------------------------------------------------------------------------
; Level definitions shared by game.asm and levels.asm
;-----------------------------------------------------------------------------

; Object types (objType values, used by the generated level files)
OBJ_NONE            = 0         ; empty slot
OBJ_HPLAT           = 1         ; horizontal moving platform
OBJ_VPLAT           = 2         ; vertical moving platform
OBJ_CHECKPOINT      = 3         ; checkpoint column (new respawn point)
OBJ_LEDGE           = 4         ; crumbling ledge
OBJ_DRIP            = 5         ; drip falling from the ceiling
OBJ_BULLET          = 6         ; bullet fired along a horizontal path
OBJ_SWITCH          = 7         ; 3 pixel switch: posts EVT_SWITCH when pressed

; Every level is the same size, page aligned (asserted in levels.asm and
; game.asm)
LEVEL_SIZE          = $D00
LEVEL_PAGES         = LEVEL_SIZE / 256

; Level numbers (startLevel, levelNext, warpLevel): the order of the
; levels in levels.asm (asserted there), so the order in DATA/LEVELS
.enum
    LEVEL_TITLE                 ; 0 level0 (title page)
    LEVEL_WARP                  ; 1 pick a world
    LEVEL_BLUE_1                ; 2
    LEVEL_PURPLE_1              ; 3
    LEVEL_GREEN_1               ; 4
    LEVEL_GREEN_2               ; 5
    LEVEL_YELLOW_1              ; 6
    LEVEL_GREEN_BOSS            ; 7
    LEVEL_BLUE_2                ; 8
    LEVEL_COUNT
.endenum

; Stored levels live in aux memory, back to back from AUX_LEVELS
; (loadLevels copies them there from DATA/LEVELS at boot)
AUX_LEVELS          = $0800
.assert AUX_LEVELS + LEVEL_COUNT * LEVEL_SIZE <= $C000, error, "levels don't fit in aux memory"
