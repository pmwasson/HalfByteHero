;-----------------------------------------------------------------------------
; Paul Wasson - 2026
;-----------------------------------------------------------------------------

.include "defines.asm"
.include "macros.asm"
.include "levelDefs.asm"

; Debug build: 1 = include the frame time check (checkFrameTime) and the
; Space next-level cheat, 0 for the release build
DEBUG               = 1

.segment "CODE"
.org    $2000

;-----------------------------------------------------------------------------
; main
;
; Check for a IIe or newer, turn on full screen low-res and start the
; game loop
;-----------------------------------------------------------------------------

.proc   main

    jsr     checkMachine        ; doesn't return unless a IIe or newer
    jsr     initMachine
    jsr     detectJoystick

    jsr     gameStart

    ; Fill page 2 first so the first frame shown isn't garbage
    jsr     updateScrollOffset
    jsr     drawScreen2

    ; Full screen low-res, showing page 2 while page 1 is drawn
    sta     LORES
    sta     MIXCLR
    sta     HISCR
    sta     TXTCLR

    lda     #$00                ; draw page 1 first
    sta     screenPage
    jmp     gameLoop

.endproc

;-----------------------------------------------------------------------------
; gameStart
;
; Reset the state that lasts for a whole game (not per level), then start
; level 0 (the title page). Called once at boot; call it again to restart
; the game (not an option yet)
;-----------------------------------------------------------------------------

.proc   gameStart

    lda     #0
    sta     warpVisited         ; warp: friends fall in the first time
    sta     bossesDefeated      ; warp: no holes filled in
    lda     #LEVEL_TITLE        ; level 0 is the title page
    jmp     startLevel          ; tail call

.endproc

;-----------------------------------------------------------------------------
; gameLoop
;
; Draw a full frame on the hidden page, wait for vsync, then show it
; and switch to drawing the other page. Loops forever.
;
; Order per page: input, move objects, player update, object touches,
; regions, timers, events, scroll to the player, background, overlays
; (bullet warnings, actors), then draw the player on top. Events are
; handled before drawing, so a death, respawn or new level is never drawn
; half done.
;-----------------------------------------------------------------------------

.proc   gameLoop

loop:
    ; Draw page 1 (page 2 is showing)
    jsr     gameTick
    jsr     drawScreen1
    jsr     drawBulletWarnings
    jsr     drawActors
    jsr     drawSprites
    jsr     drawPlayer
    jsr     drawDeathSpot
.if ::DEBUG
    jsr     drawSpillFlash
.endif
    jsr     waitVBL
    sta     LOWSCR              ; show page 1
    lda     #$04                ; draw page 2 next
    sta     screenPage

    ; Draw page 2 (page 1 is showing)
    jsr     gameTick
    jsr     drawScreen2
    jsr     drawBulletWarnings
    jsr     drawActors
    jsr     drawSprites
    jsr     drawPlayer
    jsr     drawDeathSpot
.if ::DEBUG
    jsr     drawSpillFlash
.endif
    jsr     waitVBL
    sta     HISCR               ; show page 2
    lda     #$00                ; draw page 1 next
    sta     screenPage

    jmp     loop

.endproc

;-----------------------------------------------------------------------------
; gameTick
;
; One tick of game state, before drawing. Returns Y = scrollOffset for
; drawScreen1/2.
;
; After a death (deathTicks set by the default EVT_PLAYER_DEATH handler)
; the game freezes for DEATH_TICKS ticks (1/3 s), drawing the frozen level
; with the player blinking where they died (drawDeathSpot), then
; respawnPlayer and play goes on. Nothing moves meanwhile (objects, timers, events, camera),
; so a death doesn't use up a ghost's time; readInput still runs so Esc
; quits (Return is ignored: the player is already dead)
;-----------------------------------------------------------------------------

DEATH_TICKS         = 20        ; freeze after a death (1/3 s)
DEATH_BLINK         = 4         ; bit of deathTicks: player pixel shown

.proc   gameTick

    lda     deathTicks
    beq     play
    dec     deathTicks
    beq     respawn
    jsr     readInput           ; frozen
    ldy     scrollOffset
    rts
respawn:
    jsr     respawnPlayer
play:
    jsr     readInput
    jsr     moveObjects
    jsr     playerUpdate
    jsr     checkObjects
    jsr     checkRegions
    jsr     updateTimers
    jsr     processEvents
    jmp     updateScrollOffset  ; tail call: Y = scrollOffset

.endproc

;-----------------------------------------------------------------------------
; drawDeathSpot
;
; While frozen after a death (deathTicks), blink a white pixel where the
; player died (playerXHi / playerYHi are left there until respawnPlayer)
;-----------------------------------------------------------------------------

.proc   drawDeathSpot

    lda     deathTicks
    and     #DEATH_BLINK
    beq     done
    ldx     playerYHi
    cpx     #PLAYFIELD_HEIGHT
    bcs     done                ; (not on the playfield)
    lda     playerXHi
    jmp     plotWhite           ; tail call
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; updateScrollOffset
;
; Scroll so the player (playerXHi) is at screen column PLAYER_SCREEN_X,
; or use the fixed left column levelScroll on a locked level
; (followColumn), unless an event handler is moving the camera
; (panCamera / returnCamera): then step one column every CAMERA_TICKS
; toward the target, the short way around the level.
;   CAMERA_PAN     toward cameraTarget, then CAMERA_HOLD there
;   CAMERA_RETURN  toward followColumn (worked out each step, the player
;                  may be moving), then CAMERA_FOLLOW again
; Arriving posts EVT_CAMERA_DONE (X = CAMERA_PAN or CAMERA_RETURN).
; Sets scrollOffset and returns it in Y for drawScreen1/2
;-----------------------------------------------------------------------------

.proc   updateScrollOffset

    lda     cameraMode
    bne     camera
    jsr     followColumn        ; CAMERA_FOLLOW
    sta     scrollOffset
    tay
    rts

camera:
    cmp     #CAMERA_HOLD
    beq     done
    dec     cameraTimer
    bne     done
    lda     #CAMERA_TICKS
    sta     cameraTimer
    lda     cameraMode
    cmp     #CAMERA_RETURN
    bne     haveTarget
    jsr     followColumn
    sta     cameraTarget
haveTarget:
    lda     cameraTarget        ; columns to go to the right (wrapping)
    sec
    sbc     scrollOffset
    and     #LEVEL_WIDTH-1
    beq     arrived
    cmp     #LEVEL_WIDTH/2      ; carry set: shorter to go left
    lda     scrollOffset        ; (keeps carry)
    bcs     left
    adc     #1                  ; (carry clear)
    bcc     store               ; always
left:
    sbc     #1                  ; (carry set)
store:
    and     #LEVEL_WIDTH-1
    sta     scrollOffset
done:
    ldy     scrollOffset
    rts

arrived:
    ldx     cameraMode          ; X = CAMERA_PAN / CAMERA_RETURN
    lda     #CAMERA_HOLD
    cpx     #CAMERA_PAN
    beq     :+
    lda     #CAMERA_FOLLOW      ; back on the player
:
    sta     cameraMode
    lda     #EVT_CAMERA_DONE
    jsr     postEvent
    ldy     scrollOffset
    rts

.endproc

;-----------------------------------------------------------------------------
; followColumn
;
; A = the left column the camera normally shows: levelScroll on a locked
; level, else playerXHi - PLAYER_SCREEN_X (wrapping)
;-----------------------------------------------------------------------------

.proc   followColumn

    lda     levelScroll         ; locked level ($FF = scroll)?
    cmp     #$FF
    bne     done
    lda     playerXHi
    sec
    sbc     #PLAYER_SCREEN_X
    and     #LEVEL_WIDTH-1      ; wrap around the level
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; panCamera / returnCamera
;
; For event handlers (e.g. a cutscene): panCamera slides the camera to
; show left column A, one column every CAMERA_TICKS, and holds it there;
; returnCamera slides it back to the player and follows him again. Each
; posts EVT_CAMERA_DONE when it arrives. The player isn't drawn while
; he's off screen. startLevel puts the camera back on the player.
;-----------------------------------------------------------------------------

.proc   panCamera
    sta     cameraTarget
    lda     #CAMERA_PAN
    bne     startCamera         ; always
.endproc

.proc   returnCamera
    lda     #CAMERA_RETURN
    ; fall through
.endproc

.proc   startCamera
    sta     cameraMode
    lda     #CAMERA_TICKS
    sta     cameraTimer
    rts
.endproc

;-----------------------------------------------------------------------------
; initMachine
;
; Detect IIe / IIc / IIgs (sets machineType) and set up for waitVBL
;   IIgs: slow to 1MHz (paddle taps are cycle counted) and turn on
;         text page 2 shadowing (needed for low-res page 2)
;   IIc:  enable the VBL interrupt so RDVBLBAR latches it. CPU
;         interrupts are masked so it is never actually taken.
;-----------------------------------------------------------------------------

.proc   initMachine

    ; ID routine clears carry on a IIgs, is an RTS on 8-bit machines
    sec
    jsr     IDROUTINE
    bcs     notGS

    lda     #MACHINE_IIGS
    sta     machineType

    lda     CYAREG
    and     #%01111111          ; bit 7 = 0 for 1MHz
    sta     CYAREG

    lda     SHADOW
    and     #%11011111          ; bit 5 = 0 to shadow text page 2
    sta     SHADOW
    rts

notGS:
    lda     ROMID_FBC0
    bne     done                ; IIe (machineType defaults to MACHINE_IIE)

    lda     #MACHINE_IIC
    sta     machineType

    sei                         ; latch the VBL interrupt, never take it
    sta     IOUDISOFF           ; enable access to IOU
    sta     ENVBL               ; enable VBL interrupt
    sta     IOUDISON            ; disable access to IOU
    bit     PTRIG               ; clear any pending VBL flag

done:
    rts

.endproc

;-----------------------------------------------------------------------------
; waitVBL
;
; Wait for the start of vertical blank
;   IIe:  RDVBLBAR bit 7 is 0 during vertical blank
;   IIgs: RDVBLBAR bit 7 is 1 during vertical blank (inverted)
;   IIc:  RDVBLBAR bit 7 is set by the VBL interrupt and cleared by
;         reading PTRIG ($C070), which drawScreen1/2 do every frame
;         when they start the paddle timer
; Plays the current sound while waiting (soundStep), then advances it
; one tick (soundTick)
;-----------------------------------------------------------------------------

.proc   waitVBL

.if ::DEBUG
    jsr     checkFrameTime
.endif
    lda     machineType
    beq     iie
    cmp     #MACHINE_IIGS
    beq     iigs

iic:
    jsr     soundStep
    lda     RDVBLBAR
    bpl     iic                 ; wait for VBL interrupt flag
    jmp     soundTick           ; tail call

iie:
    lda     RDVBLBAR
    bpl     iie                 ; in blank, wait for it to end
iieBlank:
    jsr     soundStep
    lda     RDVBLBAR
    bmi     iieBlank            ; drawing, wait for blank to start
    jmp     soundTick           ; tail call

iigs:
    lda     RDVBLBAR
    bmi     iigs                ; in blank, wait for it to end
iigsBlank:
    jsr     soundStep
    lda     RDVBLBAR
    bpl     iigsBlank           ; drawing, wait for blank to start
    jmp     soundTick           ; tail call

.endproc

.if DEBUG
;-----------------------------------------------------------------------------
; checkFrameTime (debug build only)
;
; Called at the start of waitVBL: detect a frame whose work didn't fit
; in one frame (we missed a VBL, so the game ran at 30Hz for a frame).
;   IIe/IIgs: a frame starts at the start of vertical blank, and the
;             screen copy alone is longer than the blank (~57% of a
;             frame vs ~27%), so being in blank now means it is the NEXT
;             frame's blank. (A spill past the next blank, ~1.27 frames,
;             isn't caught.)
;   IIc:      the VBL flag is cleared by drawScreen (GCRESET), so it
;             being set now means a VBL went by during the work.
; On a spill: count it in missedFrames (watch it in the debugger) and
; flash a pixel in the top left corner (drawSpillFlash) for
; SPILL_FLASH frames. Switch presses and level starts are expected
; spills. Changes A
;-----------------------------------------------------------------------------

SPILL_FLASH         = 8

.proc   checkFrameTime

    lda     machineType
    beq     iie
    cmp     #MACHINE_IIGS
    beq     iigs

    lda     RDVBLBAR            ; IIc: VBL flag set?
    bmi     spill
    rts

iie:
    lda     RDVBLBAR            ; IIe: bit 7 = 0 in blank
    bpl     spill
    rts

iigs:
    lda     RDVBLBAR            ; IIgs: bit 7 = 1 in blank
    bmi     spill
    rts

spill:
    inc     missedFrames
    bne     :+
    dec     missedFrames        ; stop at 255
:
    lda     #SPILL_FLASH
    sta     spillFlash
    rts

.endproc

;-----------------------------------------------------------------------------
; drawSpillFlash (debug build only)
;
; While spillFlash is counting down, draw a white pixel at the top left
; of the screen (screen column 0, row 0). Changes A, X, Y
;-----------------------------------------------------------------------------

.proc   drawSpillFlash

    lda     spillFlash
    beq     done
    dec     spillFlash
    lda     scrollOffset        ; buffer column at screen column 0
    ldx     #0
    jmp     plotWhite           ; tail call
done:
    rts

.endproc

missedFrames:   .byte   0       ; frames that didn't fit (stops at 255)
spillFlash:     .byte   0       ; frames left to flash the spill pixel
.endif

;-----------------------------------------------------------------------------
; Sound
;
; One sound plays at a time, in the spare time at the end of each frame:
; waitVBL calls soundStep in its wait loop (delay half a period, toggle
; the speaker) so sound never costs a frame. The tone is gated at 60Hz,
; which gives it a buzzy 8 bit sound.
;
; Each sound is a start pitch, a slide added to the pitch every tick and
; a length in ticks (soundPitchTable / soundSlideTable / soundTicksTable).
; playSound replaces whatever is playing; playSoundIfIdle only starts if
; nothing else is playing (for sounds restarted every tick, like riding).
;
; Pitch is a delay count: half period = ~5 * pitch + 30 cycles. Keep it
; <= ~200 so waitVBL notices vertical blank quickly enough.
;-----------------------------------------------------------------------------

SND_JUMP            = 0         ; sound numbers (rows in the sound tables)
SND_LAND            = 1
SND_RIDE            = 2
SND_CRACK           = 3
SND_CRUMBLE         = 4
SND_DEATH           = 5
SND_CHECKPOINT      = 6
SND_BUMP            = 7
SND_LEVEL           = 8
SND_DRIP            = 9
SND_PEW             = 10
SND_SWITCH          = 11
SND_HOP             = 12
SND_BUBBLE          = 13
SND_CLUNK           = 14
SND_CLINK           = 15
SND_CLICK           = 16
SND_NOTE           = $FF       ; soundId while a playNote note plays (no table row)

;-----------------------------------------------------------------------------
; playSound
;
; Start sound A, replacing the current one
; Clobbers A and X
;-----------------------------------------------------------------------------

.proc   playSound

    sta     soundId
    tax
    lda     soundPitchTable,x
    sta     soundPitch
    lda     soundSlideTable,x
    sta     soundSlide
    lda     soundTicksTable,x
    sta     soundTicks
    rts

.endproc

;-----------------------------------------------------------------------------
; playNote
;
; Start a plain tone (no slide), replacing the current sound:
; A = pitch (delay count, see above), X = length in ticks.
; soundId becomes SND_NOTE (its EVT_SOUND_END has X = SND_NOTE)
; Clobbers A
;-----------------------------------------------------------------------------

.proc   playNote

    sta     soundPitch
    stx     soundTicks
    lda     #0
    sta     soundSlide
    lda     #SND_NOTE
    sta     soundId
    rts

.endproc

;-----------------------------------------------------------------------------
; playSoundIfIdle
;
; Start (or restart) sound A only if nothing is playing or sound A is
; already playing
; Clobbers A and X
;-----------------------------------------------------------------------------

.proc   playSoundIfIdle

    ldx     soundTicks
    beq     playSound           ; nothing playing
    cmp     soundId
    beq     playSound           ; restart the same sound
    rts

.endproc

;-----------------------------------------------------------------------------
; soundStep
;
; If a sound is playing, wait half a period then toggle the speaker
; Called repeatedly from the waitVBL loops
; Clobbers A and X
;-----------------------------------------------------------------------------

.proc   soundStep

    lda     soundTicks
    beq     done                ; silent
    ldx     soundPitch
delay:
    dex                         ; 5 cycles per count
    bne     delay
    sta     SPEAKER             ; toggle
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; soundTick
;
; Once per frame: slide the current sound's pitch and count it down.
; When it runs out, post EVT_SOUND_END (X = its SND_*). A sound replaced
; by playSound doesn't post one. Clobbers A, X
;-----------------------------------------------------------------------------

.proc   soundTick

    lda     soundTicks
    beq     done
    lda     soundPitch
    clc
    adc     soundSlide
    sta     soundPitch
    dec     soundTicks
    bne     done
    ldx     soundId
    lda     #EVT_SOUND_END
    jmp     postEvent           ; tail call
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; readInput
;
; Copy inputState to inputPrev, then read the new held state
;   Jump        = button 0 (or open-apple)
;   Left/right  = left/right arrow keys (keyDir, see readKeys), plus the
;                 joystick X axis sampled during the last drawScreen if a
;                 joystick was found (detectJoystick)
; While the controls are locked (lockInput) the input is still read but
; inputState is 0, so the player stands still (physics still run)
;-----------------------------------------------------------------------------

.proc   readInput

    lda     inputState
    sta     inputPrev
    lda     #0
    sta     inputState

    lda     BUTTON0
    bpl     keys
    lda     #INPUT_JUMP
    sta     inputState

keys:
    jsr     readKeys            ; shortcuts and keyDir
    lda     inputState
    ora     keyDir
    sta     inputState

    bit     joystickFound
    bpl     locked              ; no joystick: ignore the paddle
    ldx     paddleTaps          ; 0 = left, 1 = middle, 2 = right
    lda     inputState
    ora     paddleInput,x
    sta     inputState
locked:
    bit     inputLocked
    bpl     done
    lda     #0                  ; controls locked: nothing held
    sta     inputState
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; lockInput / unlockInput
;
; For event handlers (e.g. a boss intro): lock the controls so the player
; can't move or jump (readInput reports nothing held, Return is ignored;
; Esc and the debug Space cheat still work). The player is still drawn
; and still falls, lands, rides platforms and can be pushed or killed.
; unlockInput makes a jump button held through the lock count as already
; down, so the player has to press it again to jump. startLevel unlocks.
;-----------------------------------------------------------------------------

.proc   lockInput
    lda     #$80
    sta     inputLocked
    rts
.endproc

.proc   unlockInput
    lda     #0
    sta     inputLocked
    lda     #INPUT_JUMP         ; becomes inputPrev at the next readInput,
    sta     inputState          ; so a held button isn't a new press
    rts
.endproc

;-----------------------------------------------------------------------------
; readKeys
;
; Keyboard (called from readInput)
;   Left/right arrows  set keyDir. The keyboard only reports the last key
;                      pressed, so keyDir is kept while any key is still
;                      held (KBDSTRB bit 7) and cleared when all are up.
;   Return  respawn at the last start (level start or checkpoint), in case
;           the player gets stuck: a death with cause DEATH_KEY. Ignored
;           while the controls are locked
;   Esc     quit to ProDOS
;   Space   skip to the next level: posts EVT_LEVEL_END (cheat, debug
;           build only)
;-----------------------------------------------------------------------------

.proc   readKeys

    lda     KBD
    bmi     newKey
    bit     KBDSTRB             ; N = any key still held
    bmi     done                ; keep moving
    lda     #0                  ; all keys up: stop
    sta     keyDir
done:
    rts

newKey:
    bit     KBDSTRB             ; clear the strobe
    cmp     #KEY_LEFT
    bne     notLeft
    lda     #INPUT_LEFT
    sta     keyDir
    rts
notLeft:
    cmp     #KEY_RIGHT
    bne     notRight
    lda     #INPUT_RIGHT
    sta     keyDir
    rts
notRight:
    cmp     #KEY_RETURN
    bne     notReturn
    bit     inputLocked
    bmi     done                ; controls locked
    lda     #DEATH_KEY
    jmp     killPlayer          ; tail call
notReturn:
    cmp     #KEY_ESC
    bne     notEsc
    jmp     quit                ; never returns
notEsc:
.if ::DEBUG
    cmp     #KEY_SPACE          ; cheat: next level (debug build only)
    bne     done
    lda     #EVT_LEVEL_END
    jmp     postEvent           ; tail call
.else
    rts
.endif

.endproc

;-----------------------------------------------------------------------------
; detectJoystick
;
; Call once at startup (after initMachine, so a IIgs is at 1MHz)
; With no joystick plugged in, the paddle 0 timer never ends early and
; reads 255, which the paddle taps would see as "right". So 255 means no
; joystick: clear joystickFound and use the keyboard only.
; (A joystick held fully right at startup also reads 255.)
;-----------------------------------------------------------------------------

.proc   detectJoystick

    ldx     #0                  ; paddle 0 (joystick X)
    jsr     PREAD               ; Y = 0..255
    lda     #$80
    cpy     #255
    bne     found
    lda     #0
found:
    sta     joystickFound
    rts

.endproc

;-----------------------------------------------------------------------------
; paddleTap
;
; Called from drawScreen1/2 at pass PADDLE_TAP_1 and PADDLE_TAP_2 (in X)
; Counts how many taps the paddle 0 timer is still running, then sets
; tapCompare to the next tap (or 40 to finish the loop)
; Preserves X and Y, clobbers A
;
; The paddle timer runs about 11 cycles per paddle unit (0..255), so
; tap 1 at ~1/3 (paddle 85, ~935 cycles) and tap 2 at ~2/3 (paddle 170,
; ~1870 cycles). Each drawScreen pass is 235 cycles:
;   tap 1 = 935 / 235 = 4 passes, tap 2 = 1870 / 235 = 8 passes
;-----------------------------------------------------------------------------

.proc   paddleTap

    lda     GC0                 ; bit 7 set while timer still running
    bpl     timerDone
    inc     paddleTaps
timerDone:

    lda     #40                 ; after tap 2, finish the loop
    cpx     #PADDLE_TAP_1
    bne     setCompare
    lda     #PADDLE_TAP_2       ; after tap 1, go to tap 2
setCompare:
    sta     tapCompare
    rts

.endproc

;-----------------------------------------------------------------------------
; drawScreen1 - Copy low res graphic buffer onto screen1
;               with an offset of Y into the buffer.
;               Y range 0..127, wraps at the end of the buffer
;               Also samples paddle 0 into paddleTaps (see paddleTap)
;
; This can be used to simulate horizontal scrolling
;-----------------------------------------------------------------------------

.proc   drawScreen1

    ; Pass in offset in Y, range 0 .. 127
    ldx     #0

    ; Start paddle timer, sampled at passes PADDLE_TAP_1 and PADDLE_TAP_2
    stx     paddleTaps
    lda     #PADDLE_TAP_1
    sta     tapCompare
    bit     GCRESET             ; read (also clears IIc VBL flag)

loop:
    lda     background+$000,y
    sta     $0400,x
    lda     background+$080,y
    sta     $0480,x
    lda     background+$100,y
    sta     $0500,x
    lda     background+$180,y
    sta     $0580,x
    lda     background+$200,y
    sta     $0600,x
    lda     background+$280,y
    sta     $0680,x
    lda     background+$300,y
    sta     $0700,x
    lda     background+$380,y
    sta     $0780,x
    lda     background+$400,y
    sta     $0428,x
    lda     background+$480,y
    sta     $04A8,x
    lda     background+$500,y
    sta     $0528,x
    lda     background+$580,y
    sta     $05A8,x
    lda     background+$600,y
    sta     $0628,x
    lda     background+$680,y
    sta     $06A8,x
    lda     background+$700,y
    sta     $0728,x
    lda     background+$780,y
    sta     $07A8,x
    lda     background+$800,y
    sta     $0450,x
    lda     background+$880,y
    sta     $04D0,x
    lda     background+$900,y
    sta     $0550,x
    lda     background+$980,y
    sta     $05D0,x
    lda     background+$A00,y
    sta     $0650,x
    lda     background+$A80,y
    sta     $06D0,x
    lda     background+$B00,y
    sta     $0750,x
    lda     background+$B80,y
    sta     $07D0,x

    iny
    tya
    and     #LEVEL_WIDTH-1      ; wrap around the level
    tay
    inx
    cpx     tapCompare          ; next tap, or 40 when done
    beq     tap
    jmp     loop

tap:
    cpx     #40
    beq     done
    jsr     paddleTap
    jmp     loop

done:
    rts
.endproc

;-----------------------------------------------------------------------------
; drawScreen2 - Copy low res graphic buffer onto screen2
;               with an offset of Y into the buffer.
;               Y range 0..127, wraps at the end of the buffer
;               Also samples paddle 0 into paddleTaps (see paddleTap)
;
; Same as drawScreen1, but for page 2 (double buffering)
;-----------------------------------------------------------------------------

.proc   drawScreen2

    ; Pass in offset in Y, range 0 .. 127
    ldx     #0

    ; Start paddle timer, sampled at passes PADDLE_TAP_1 and PADDLE_TAP_2
    stx     paddleTaps
    lda     #PADDLE_TAP_1
    sta     tapCompare
    bit     GCRESET             ; read (also clears IIc VBL flag)

loop:
    lda     background+$000,y
    sta     $0800,x
    lda     background+$080,y
    sta     $0880,x
    lda     background+$100,y
    sta     $0900,x
    lda     background+$180,y
    sta     $0980,x
    lda     background+$200,y
    sta     $0A00,x
    lda     background+$280,y
    sta     $0A80,x
    lda     background+$300,y
    sta     $0B00,x
    lda     background+$380,y
    sta     $0B80,x
    lda     background+$400,y
    sta     $0828,x
    lda     background+$480,y
    sta     $08A8,x
    lda     background+$500,y
    sta     $0928,x
    lda     background+$580,y
    sta     $09A8,x
    lda     background+$600,y
    sta     $0A28,x
    lda     background+$680,y
    sta     $0AA8,x
    lda     background+$700,y
    sta     $0B28,x
    lda     background+$780,y
    sta     $0BA8,x
    lda     background+$800,y
    sta     $0850,x
    lda     background+$880,y
    sta     $08D0,x
    lda     background+$900,y
    sta     $0950,x
    lda     background+$980,y
    sta     $09D0,x
    lda     background+$A00,y
    sta     $0A50,x
    lda     background+$A80,y
    sta     $0AD0,x
    lda     background+$B00,y
    sta     $0B50,x
    lda     background+$B80,y
    sta     $0BD0,x

    iny
    tya
    and     #LEVEL_WIDTH-1      ; wrap around the level
    tay
    inx
    cpx     tapCompare          ; next tap, or 40 when done
    beq     tap
    jmp     loop

tap:
    cpx     #40
    beq     done
    jsr     paddleTap
    jmp     loop

done:
    rts
.endproc


;-----------------------------------------------------------------------------
; drawBulletWarnings
;
; Flash a white pixel at the start (objMin) of each bullet that fires
; within BULLET_WARN ticks (timer objDir in BULLET_WAIT-BULLET_WARN ..
; BULLET_WAIT-1), on for 4 ticks, off for 4. Drawn on the screen only,
; so it isn't solid. Uses objIndex
;-----------------------------------------------------------------------------

.proc   drawBulletWarnings

    ldx     #0
loop:
    cpx     objCount
    bcs     done
    lda     objType,x
    cmp     #OBJ_BULLET
    bne     next
    lda     objDir,x
    cmp     #BULLET_WAIT - BULLET_WARN
    bcc     next                ; still waiting
    cmp     #BULLET_WAIT
    bcs     next                ; fired
    and     #4
    beq     next                ; flash off
    stx     objIndex
    lda     objY,x
    pha
    lda     objMin,x
    tay
    pla
    tax
    tya
    jsr     plotWhite
    ldx     objIndex
next:
    inx
    bne     loop
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; drawPlayer
;
; Draw a single pixel at playerXHi, playerYHi
; in COLOR_PLAYER (Y even = top pixel, Y odd = bottom pixel)
; The screen column is PLAYER_SCREEN_X unless the level is locked
; Not drawn while the player is dead or has fallen off (playerActive)
;
; plotWhite: the same for any pixel: A = buffer column, X = row (0..47).
; Not drawn if the column is off screen
; Can draw to either page based on screenPage value ($00 or $04)
; Uses screenPtr0/1 for indexing to screen, tempZP. Changes A, X, Y
;-----------------------------------------------------------------------------

.proc   drawPlayer

    bit     playerActive
    bmi     draw
    rts
draw:
    lda     playerXHi
    ldx     playerYHi
    ; fall through

.endproc

.proc   plotWhite

    sec                         ; screen column
    sbc     scrollOffset
    and     #LEVEL_WIDTH-1
    cmp     #40
    bcs     done                ; off screen: don't draw
    tay
    stx     tempZP              ; row

    ; Set screenPtr to start of text row (row/2) on the selected page
    txa
    lsr
    tax
    lda     lineOffset,x
    sta     screenPtr0
    lda     linePage,x
    clc
    adc     screenPage
    sta     screenPtr1

    lda     tempZP
    and     #1
    bne     odd

    ; Even Y = top pixel of the cell = low nibble
    ; (white is all 1 bits, so ORA alone sets it and keeps the other pixel)
    lda     (screenPtr0),y
    ora     #COLOR_PLAYER
    sta     (screenPtr0),y
    rts

odd:
    ; Odd Y = bottom pixel of the cell = high nibble
    lda     (screenPtr0),y
    ora     #COLOR_PLAYER << 4
    sta     (screenPtr0),y
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; plotColor
;
; Like plotWhite but in any color: draw a pixel in color plotColorValue
; (0..15) at buffer column A, row X (0..47) on the page being drawn
; (screen only, not the background). Not drawn if the column is off
; screen. Uses screenPtr0/1, tempZP. Changes A, X, Y
;-----------------------------------------------------------------------------

.proc   plotColor

    sec                         ; screen column
    sbc     scrollOffset
    and     #LEVEL_WIDTH-1
    cmp     #40
    bcs     done                ; off screen: don't draw
    tay
    stx     tempZP              ; row

    txa                         ; screenPtr = text row (row/2) on the page
    lsr
    tax
    lda     lineOffset,x
    sta     screenPtr0
    lda     linePage,x
    clc
    adc     screenPage
    sta     screenPtr1

    lda     tempZP
    and     #1
    bne     odd

    lda     (screenPtr0),y      ; even row: top pixel = low nibble
    and     #$F0
    ora     plotColorValue
    sta     (screenPtr0),y
    rts

odd:
    lda     plotColorValue      ; odd row: bottom pixel = high nibble
    asl
    asl
    asl
    asl
    sta     tempZP
    lda     (screenPtr0),y
    and     #$0F
    ora     tempZP
    sta     (screenPtr0),y
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; isSolid
;
; Read the pixel at level column X, row Y in the background buffer
; Returns the pixel color (0..15) in A, carry set if it isn't
; levelBgColor or levelShadowColor (solid)
; Column wraps at LEVEL_WIDTH
; Rows >= PLAYFIELD_HEIGHT (including $FF) return levelBgColor / carry clear
; Preserves X and Y
; Uses mapPtr0/1 for indexing to background
;
; Reads the buffer, not the screen, so it doesn't depend on what has
; been drawn (and never sees the player's own pixel)
;-----------------------------------------------------------------------------

.proc   isSolid

    cpy     #PLAYFIELD_HEIGHT
    bcc     inRange
    lda     levelBgColor
    clc                         ; carry clear = open
    rts

inRange:
    sty     isSolidRow
    jsr     setMapPtr

    txa
    and     #LEVEL_WIDTH-1      ; wrap around the level
    tay
    lda     isSolidRow
    lsr                         ; carry = odd row
    lda     (mapPtr0),y
    bcs     odd

    ; Even Y = top pixel of the cell = low nibble
    and     #$0F
    jmp     test

odd:
    ; Odd Y = bottom pixel of the cell = high nibble
    lsr
    lsr
    lsr
    lsr

test:
    ldy     isSolidRow          ; restore Y
    cmp     levelBgColor
    beq     open
    cmp     levelShadowColor    ; = levelBgColor if the level has none
    beq     open
    sec                         ; carry set = solid
    rts
open:
    clc                         ; carry clear = open
    rts

.endproc

;-----------------------------------------------------------------------------
; setMapPtr
;
; Point mapPtr0/1 at the start of the text row holding pixel row Y
; in background
; Rows are $80 bytes and background is page aligned, so
; page = Y/4, offset = $80 if text row is odd
; Preserves X and Y, clobbers A
;-----------------------------------------------------------------------------

.proc   setMapPtr

    lda     #0
    sta     mapPtr0
    tya
    lsr
    lsr                         ; A = Y/4, carry = text row odd
    ror     mapPtr0             ; $80 if odd, carry now 0
    adc     #>background
    sta     mapPtr1
    rts

.endproc

;-----------------------------------------------------------------------------
; setPixel
;
; Set the pixel at level column X, row Y in the background buffer
; to color A (0..15)
; Column wraps at LEVEL_WIDTH
; Preserves X and Y
; Uses mapPtr0/1 for indexing to background
;-----------------------------------------------------------------------------

.proc   setPixel

    sta     pixelColor
    sty     pixelRow
    jsr     setMapPtr

    txa
    and     #LEVEL_WIDTH-1      ; wrap around the level
    tay
    lda     pixelRow
    lsr                         ; carry = odd row
    bcs     odd

    ; Even Y = top pixel of the cell = low nibble
    lda     (mapPtr0),y
    and     #$F0                ; keep bottom pixel
    ora     pixelColor
    sta     (mapPtr0),y
    ldy     pixelRow
    rts

odd:
    ; Odd Y = bottom pixel of the cell = high nibble
    lda     pixelColor
    asl
    asl
    asl
    asl
    sta     pixelColor
    lda     (mapPtr0),y
    and     #$0F                ; keep top pixel
    ora     pixelColor
    sta     (mapPtr0),y
    ldy     pixelRow
    rts

.endproc

;-----------------------------------------------------------------------------
; playerIsSolid
;
; isSolid for the player: same inputs and outputs, but also counts
; spike hits in playerHitSpike (checked at the end of playerUpdate)
;-----------------------------------------------------------------------------

.proc   playerIsSolid

    jsr     isSolid
    bcc     done                ; open
    cmp     levelSpikeColor
    bne     solid
    inc     playerHitSpike      ; doesn't change A or carry
solid:
    sec
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; Player movement and table driven jump
;
; Call playerInit once, then playerUpdate once per game tick (60 ticks/sec)
; after inputState / inputPrev have been updated.
;
; Position is 8.8 fixed point:
;   X = playerXHi (level column 0..127), playerXLo (subpixel)
;   Y = playerYHi (row 0..47),           playerYLo (subpixel, 0 when grounded)
;
; The screen scrolls so the player is always drawn at PLAYER_SCREEN_X;
; playerXHi is the player's column in the (wrapping) level.
;
; Velocity never exceeds 1 cell per tick so only the neighboring cell
; needs to be checked for collision.
;-----------------------------------------------------------------------------

MACHINE_IIE         = 0         ; machineType values
MACHINE_IIC         = 1
MACHINE_IIGS        = 2
PADDLE_TAP_1        = 4         ; drawScreen pass to sample paddle (~1/3)
PADDLE_TAP_2        = 8         ; drawScreen pass to sample paddle (~2/3)
PLAYER_SCREEN_X     = 20        ; middle of the screen

LEVEL_WIDTH         = 128       ; background buffer width (power of 2)
PLAYFIELD_HEIGHT    = 48        ; full screen low-res

COLOR_PLAYER        = $F        ; white (must be $F: drawPlayer only ORs it)

; objType values (OBJ_*) are in levelDefs.asm (the level files use them)

; Events (see postEvent / processEvents). The handler gets the id in A
; and the parameters in X and Y
EVT_LEVEL_START     = 0         ; X = levelId (posted by startLevel)
EVT_LEVEL_END       = 1         ; default: start the next level
EVT_FALL_OFF        = 2         ; X = player column. Fell off the bottom
                                ; (player inactive). Default: EVT_LEVEL_END
EVT_PLAYER_DEATH    = 3         ; X = DEATH_* (player inactive). Default:
                                ; death sound, freeze, respawn
                                ; (DEATH_KEY: quietly, at once)
EVT_CHECKPOINT      = 4         ; X = object. Respawn point already moved
                                ; and the checkpoint erased. Default: sound
EVT_SWITCH          = 5         ; X = object, Y = SWITCH_*. Default: pressSwitch
EVT_TIMER           = 6         ; X = timer that reached 0 (see startTimer)
EVT_SOUND_END       = 7         ; X = SND_* that finished playing
EVT_TUNE_END        = 8         ; X = TUNE_* that finished (see playTune)
EVT_REGION          = 9         ; X = region slot the player entered (setRegion)
EVT_CAMERA_DONE     = 10        ; X = CAMERA_PAN (arrived, holding) or
                                ; CAMERA_RETURN (back on the player)
EVT_RESPAWN         = 11        ; the player is back (respawnPlayer: after a
                                ; death, or Return). Default: nothing

CAMERA_FOLLOW       = 0         ; cameraMode: on the player (or levelScroll)
CAMERA_PAN          = 1         ; sliding to cameraTarget (panCamera)
CAMERA_HOLD         = 2         ; holding at cameraTarget
CAMERA_RETURN       = 3         ; sliding back to the player (returnCamera)
CAMERA_TICKS        = 2         ; ticks per column while sliding

DEATH_SPIKE         = 0         ; EVT_PLAYER_DEATH causes: touched the spike
                                ; color (spikes, poison drips and bullets
                                ; that are touched)
DEATH_CRUSH         = 1         ; pushed with no room (platform, bullet)
DEATH_DRIP          = 2         ; poison drip fell on the player
DEATH_BULLET        = 3         ; spike colored bullet moved into the player
DEATH_KEY           = 4         ; Return pressed (respawn, e.g. when stuck)
DEATH_BOULDER       = 5         ; a boulder sprite touched the player

SWITCH_TOP          = 0         ; EVT_SWITCH Y: stood, walked or landed on it
SWITCH_BELOW        = 1         ; head bump from below
SWITCH_SIDE         = 2         ; walked or jumped into its side

EVENT_QUEUE_SIZE    = 8         ; power of 2, holds EVENT_QUEUE_SIZE-1 events
TIMER_COUNT         = 5         ; level timers (startTimer): 0 tunes, 1..4 ghosts
TUNE_TIMER          = 0         ; timer used by playTune
TUNE_GAP            = 4         ; silent ticks between tune notes
ACTOR_COUNT         = 8         ; overlay pixels (drawActors)
ACTOR_HIDDEN        = $FF       ; actorColor of an unused actor
REGION_COUNT        = 2         ; region slots (setRegion)
.assert (EVENT_QUEUE_SIZE & (EVENT_QUEUE_SIZE - 1)) = 0, error, "EVENT_QUEUE_SIZE must be a power of 2"

BULLET_WAIT         = 120       ; timer value to fire at (see updateBullet)
BULLET_RANDOM       = $3F       ; after a shot the timer restarts at
                                ; random & BULLET_RANDOM: waits 57..120 ticks
BULLET_STEP         = 3         ; ticks per column while moving (20 per sec)
BULLET_WARN         = 30        ; flash the start this many ticks before firing
.assert BULLET_WARN < BULLET_WAIT - BULLET_RANDOM, error, "BULLET_WARN must fit after the shortest random wait"
.assert BULLET_RANDOM < BULLET_WAIT, error, "BULLET_RANDOM must be < BULLET_WAIT"
.assert BULLET_WAIT + BULLET_STEP < 256, error, "bullet timer must fit in 8 bits"

DRIP_WAIT           = 60        ; ticks at the top before falling
DRIP_FALL           = 2         ; ticks per row falling (power of 2)
DRIP_STAGGER        = $3F       ; starting timer = (objX * 4) & DRIP_STAGGER
.assert (DRIP_FALL & (DRIP_FALL - 1)) = 0, error, "DRIP_FALL must be a power of 2"

GEYSER_WAIT         = DRIP_WAIT ; ticks at the bottom between shots
GEYSER_G            = 12        ; gravity, rows/tick^2 * 256 (Nibble falls
                                ;   at $26/4 = 9.5: a geyser drops away
                                ;   from under a rider at its peak)
GEYSER_FALL_LEN     = 46        ; geyserFall entries: reaches 47 rows
.assert (GEYSER_G * (GEYSER_FALL_LEN - 1) * (GEYSER_FALL_LEN - 1)) / 512 >= PLAYFIELD_HEIGHT - 1, error, "geyserFall must reach the tallest path"
.assert GEYSER_WAIT + 2 * (GEYSER_FALL_LEN - 1) < 256, error, "geyser timer must fit in 8 bits"

LEDGE_FLASH         = 4         ; ticks white when first stepped on
LEDGE_SOLID         = 36        ; then ticks in its own color
LEDGE_WARN          = 20        ; then ticks white before it falls
LEDGE_T_COLOR       = 1 + LEDGE_FLASH           ; timer values (see updateLedge)
LEDGE_T_WARN        = LEDGE_T_COLOR + LEDGE_SOLID
LEDGE_T_GONE        = LEDGE_T_WARN + LEDGE_WARN ; 61: gone ~1 sec after stepping
                                                ; on, back after 256 - 61 ticks
.assert LEDGE_T_GONE < 256, error, "ledge timing doesn't fit the 8 bit timer"

PLAT_TICKS          = 12        ; ticks per move (5 cells/sec)

INPUT_LEFT          = %00000001 ; inputState bits (held, not presses)
INPUT_RIGHT         = %00000010
INPUT_JUMP          = %00000100

FLAG_GROUND         = %10000000 ; standing on something (test with BIT/BMI)
FLAG_RISING         = %01000000 ; early in jump, release can cut it

ACCEL               = $06       ; ~8 ticks to top speed (133ms)
DECEL               = $04       ; ~11 ticks to stop (183ms)
MAX_VX              = $2B       ; 0.17 cells/tick (5 cells/sec)

JUMP_LEN            = 35        ; entries in jumpVelLo/Hi
CUT_IDX             = 11        ; early release skips here (first VY >= -0.2)
FALL_IDX            = 19        ; first falling entry: walk-offs, head bumps
COYOTE_TICKS        = 6         ; grace period to jump after walking off ledge
BUFFER_TICKS        = 8         ; how early a press before landing counts
NOT_JUMPING         = $FF       ; playerJumpIdx value while grounded
TERMINAL_VY         = $0080     ; +0.5 rows/tick

;-----------------------------------------------------------------------------
; playerInit
;
; Place the player at column X, row Y, standing if (X, Y+1) is solid,
; otherwise falling from rest (top of a jump arc, no coyote time), e.g.
; dropping in at the top of a new level. Makes the player active again
;-----------------------------------------------------------------------------

.proc   playerInit

    stx     playerXHi
    sty     playerYHi
    lda     #$80
    sta     playerActive
    lda     #0
    sta     playerXLo
    sta     playerYLo
    sta     playerVX
    sta     playerVYLo
    sta     playerVYHi
    sta     playerCoyote
    sta     playerJumpBuffer

    iny                         ; anything to stand on?
    jsr     isSolid
    bcc     falling
    lda     #FLAG_GROUND
    sta     playerFlags
    lda     #NOT_JUMPING
    sta     playerJumpIdx
    rts

falling:
    lda     #0
    sta     playerFlags
    lda     #FALL_IDX
    sta     playerJumpIdx
    rts

.endproc

;-----------------------------------------------------------------------------
; playerUpdate
;
; Run one game tick (nothing while the player is inactive: dead or fallen
; off, waiting for the event handler to respawn them or change levels)
; Touching a spike (moving into, landing on, standing on or bumping into
; one) during the tick kills the player at the end (DEATH_SPIKE)
; Records this tick's bumps for checkSwitch: bumpSideX/Y (the cell walked
; into, bumpSideY = $FF if none) and bumpHead
;-----------------------------------------------------------------------------

.proc   playerUpdate

    lda     #$FF
    sta     bumpSideY
    lda     #0
    sta     bumpHead
    bit     playerActive
    bpl     clear

    jsr     playerUpdateVX
    jsr     playerMoveX
    jsr     playerCheckWalkOff
    jsr     playerHandleJump
    jsr     playerStepY

    ; Spike touched this tick (including being pushed by a platform)?
    lda     playerHitSpike
    beq     done
    lda     #0
    sta     playerHitSpike
    lda     #DEATH_SPIKE        ; (ignored if the player just fell off)
    jmp     killPlayer          ; tail call
clear:
    lda     #0
    sta     playerHitSpike
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; playerUpdateVX
;
; Accelerate toward the held direction, or slow down
; Both directions held counts as none
;-----------------------------------------------------------------------------

.proc   playerUpdateVX

    lda     inputState
    and     #INPUT_LEFT|INPUT_RIGHT
    cmp     #INPUT_RIGHT
    beq     right
    cmp     #INPUT_LEFT
    beq     left

    ; No direction: decelerate toward 0
    lda     playerVX
    beq     done
    bmi     decNeg
    sec
    sbc     #DECEL
    bpl     store               ; still >= 0
    lda     #0
    beq     store               ; always
decNeg:
    clc
    adc     #DECEL
    bmi     store               ; still < 0
    lda     #0
    beq     store               ; always

right:
    lda     playerVX
    bmi     rightTurn           ; moving left: turn around faster
    clc
    adc     #ACCEL
    cmp     #MAX_VX+1
    bcc     store
    lda     #MAX_VX
    bne     store               ; always
rightTurn:
    clc
    adc     #ACCEL+DECEL
    jmp     store

left:
    lda     playerVX
    beq     leftGo              ; from standstill
    bpl     leftTurn            ; moving right: turn around faster
leftGo:
    sec
    sbc     #ACCEL
    cmp     #<(-MAX_VX)         ; $AB: clamp at -MAX_VX
    bcs     store
    lda     #<(-MAX_VX)
    bne     store               ; always
leftTurn:
    sec
    sbc     #ACCEL+DECEL

store:
    sta     playerVX
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; playerMoveX
;
; Add playerVX to 8.8 X. When the column would change, check the new
; cell at the current row; if blocked, stop at the edge of the current
; column and record the cell in bumpSideX/Y. The column wraps around the
; level.
; Uses tempZP / temp2ZP for the new X
;-----------------------------------------------------------------------------

.proc   playerMoveX

    lda     playerVX
    beq     done
    clc
    adc     playerXLo
    sta     tempZP
    lda     playerVX            ; sign extend VX into high byte
    and     #$80                ; (LDA/AND/BEQ leave carry alone)
    beq     pos
    lda     #$FF
pos:
    adc     playerXHi
    and     #LEVEL_WIDTH-1      ; wrap around the level
    sta     temp2ZP
    cmp     playerXHi
    beq     commit              ; same column, nothing to check

    tax
    bit     playerVX
    bpl     notLimit            ; moving right
    cpx     playerMinX          ; left of the limit (a boss): like a wall
    bcc     blocked
notLimit:
    ldy     playerYHi
    jsr     playerIsSolid
    bcs     blocked

commit:
    lda     tempZP
    sta     playerXLo
    lda     temp2ZP
    sta     playerXHi
done:
    rts

blocked:
    lda     temp2ZP             ; the cell walked into (for checkSwitch)
    sta     bumpSideX
    lda     playerYHi
    sta     bumpSideY
    lda     playerVX
    bmi     hitLeft
    lda     #$FF                ; right edge of current column
    bne     setLo               ; always
hitLeft:
    lda     #$00                ; left edge of current column
setLo:
    sta     playerXLo
    lda     #0
    sta     playerVX
    rts

.endproc

;-----------------------------------------------------------------------------
; playerCheckWalkOff
;
; Grounded but nothing below: start falling from the top of the arc
; and open the coyote window
;-----------------------------------------------------------------------------

.proc   playerCheckWalkOff

    bit     playerFlags
    bpl     done                ; already airborne
    ldx     playerXHi
    ldy     playerYHi
    iny
    jsr     playerIsSolid
    bcs     done
    lda     playerFlags
    and     #<~FLAG_GROUND
    sta     playerFlags
    lda     #FALL_IDX
    sta     playerJumpIdx
    lda     #COYOTE_TICKS
    sta     playerCoyote
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; playerHandleJump
;
; Buffer a new press, start a jump if allowed, tick down the timers,
; and cut the jump on early release
;-----------------------------------------------------------------------------

.proc   playerHandleJump

    ; New press this tick? -> buffer it
    lda     inputState
    and     #INPUT_JUMP
    beq     noPress
    lda     inputPrev
    and     #INPUT_JUMP
    bne     noPress
    lda     #BUFFER_TICKS
    sta     playerJumpBuffer
noPress:

    ; Start a jump if buffered and (grounded or coyote)
    lda     playerJumpBuffer
    beq     timers
    bit     playerFlags
    bmi     start
    lda     playerCoyote
    beq     timers
start:
    lda     #0
    sta     playerJumpIdx
    sta     playerCoyote
    sta     playerJumpBuffer
    lda     playerFlags
    and     #<~FLAG_GROUND
    ora     #FLAG_RISING
    sta     playerFlags
    jsr     onJumpStart

timers:
    lda     playerJumpBuffer
    beq     coyote
    dec     playerJumpBuffer
coyote:
    lda     playerCoyote
    beq     cut
    dec     playerCoyote

    ; Variable height: released while rising -> skip to CUT_IDX
cut:
    lda     playerFlags
    and     #FLAG_RISING
    beq     done
    lda     playerJumpIdx
    cmp     #CUT_IDX
    bcs     endRise             ; past the cut point, nothing to cut
    lda     inputState
    and     #INPUT_JUMP
    bne     done                ; still held
    lda     #CUT_IDX
    sta     playerJumpIdx
endRise:
    lda     playerFlags
    and     #<~FLAG_RISING
    sta     playerFlags
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; playerStepY
;
; While airborne, add this tick's table velocity (or TERMINAL_VY past the end)
; to 8.8 Y. When the row would change, check the new cell:
; below -> land, above -> head bump (sets bumpHead). Leaving the bottom
; of the playfield calls fellOff
; Uses tempZP / temp2ZP for the new Y
;-----------------------------------------------------------------------------

.proc   playerStepY

    bit     playerFlags
    bmi     done                ; grounded
    ldx     playerJumpIdx
    cpx     #JUMP_LEN
    bcc     table
    lda     #<TERMINAL_VY       ; past the end: terminal velocity
    ldy     #>TERMINAL_VY
    jmp     haveVY
table:
    inc     playerJumpIdx
    lda     jumpVelLo,x
    ldy     jumpVelHi,x
haveVY:
    sta     playerVYLo
    sty     playerVYHi
    clc                         ; new Y = Y + VY
    adc     playerYLo
    sta     tempZP
    tya
    adc     playerYHi
    sta     temp2ZP
    cmp     playerYHi
    beq     commit              ; same row, nothing to check
    bit     playerVYHi          ; N = moving up (A still = new row)
    bmi     up

    ; Entering the row below
    tay
    ldx     playerXHi
    jsr     playerIsSolid
    bcs     land
    jsr     commit
    lda     playerYHi
    cmp     #PLAYFIELD_HEIGHT
    bcc     done
    jmp     fellOff             ; tail call (fell off the bottom)

    ; Entering the row above
up:
    cmp     #$FF                ; above row 0: top of screen is a ceiling
    beq     bump
    tay
    ldx     playerXHi
    jsr     playerIsSolid
    bcs     bump

commit:
    lda     tempZP
    sta     playerYLo
    lda     temp2ZP
    sta     playerYHi
done:
    rts

land:                           ; stay in this row, snap subpixel
    lda     #0
    sta     playerYLo
    sta     playerVYLo
    sta     playerVYHi
    lda     playerFlags
    ora     #FLAG_GROUND
    and     #<~FLAG_RISING
    sta     playerFlags
    lda     #NOT_JUMPING
    sta     playerJumpIdx
    jmp     onLanded            ; tail call

bump:                           ; stay in this row at its top edge
    lda     #0
    sta     playerYLo
    lda     #FALL_IDX           ; continue from the top of the arc
    sta     playerJumpIdx
    lda     playerFlags
    and     #<~FLAG_RISING
    sta     playerFlags
    lda     #1                  ; for checkSwitch (cell above the player)
    sta     bumpHead
    jmp     onHeadBump          ; tail call

.endproc

;-----------------------------------------------------------------------------
; Level objects
;
; objCount entries in the obj* tables (one table per field, 30 entries
; each in every level so levels can overlay). objType selects what the
; fields mean:
;
;   OBJ_HPLAT  horizontal moving platform
;       objX, objY      left edge column, row
;       objWidth        width in pixels
;       objColor        color (0..15)
;       objMin, objMax  left edge column path limits
;       objDir          1 = right, $FF = left
;
;   OBJ_VPLAT  vertical moving platform
;       objX, objY      left edge column, row
;       objWidth        width in pixels
;       objColor        color (0..15)
;       objMin, objMax  row path limits (top, bottom)
;       objDir          1 = down, $FF = up
;
;   OBJ_CHECKPOINT  1 pixel wide column standing on the ground
;       objX            column
;       objY            base row (where the player respawns)
;       objMin          top row
;       objColor        color (0..15)
;       Touching it (beside it or on top, see checkObjects) makes the
;       base the new respawn point, erases it and posts EVT_CHECKPOINT.
;       Its type is then set to OBJ_NONE.
;
;   OBJ_LEDGE  crumbling ledge (1 pixel high)
;       objX, objY      left edge column, row
;       objWidth        width in pixels
;       objColor        color (0..15)
;       objMin          timer, 0 = armed (see updateLedge)
;       Standing on it makes it flash white, return to its color, flash
;       white again and disappear, then reappear later.
;
;   OBJ_DRIP  1 pixel drip falling from the ceiling (see updateDrip)
;       objX            column
;       objY            current row
;       objMin, objMax  top and bottom rows of its path
;       objColor        color: levelSpikeColor kills, others are harmless
;       objDir          timer
;
;   OBJ_BULLET  1 pixel bullet along a horizontal path (see updateBullet)
;       objX            current column
;       objY            row
;       objMin          start column
;       objMax          end column (left of objMin if it moves left)
;       objColor        color: levelSpikeColor kills, others push
;       objDir          timer
;
;   OBJ_GEYSER  column shooting up from its bottom pixel (see updateGeyser)
;       objX            column
;       objY            current top row of the column
;       objMin, objMax  top and bottom rows of its path
;       objColor        color: levelSpikeColor kills, others lift the player
;       objDir          timer
;       objPhase        ticks from the bottom to the top (geyserInit)
;
;   OBJ_SWITCH  3 solid pixels, horizontal or vertical (in the level
;               data, so it is solid like any background)
;       objX, objY      top left
;       objWidth        3 (horizontal) or 1 (vertical)
;       objMax          height: 1 (horizontal) or 3 (vertical)
;       objColor        color (restored after a flash)
;       objMin          0, or 1 while pressed (see checkSwitch)
;       objDir          flash timer: ticks left white (pressSwitch)
;       Standing on it or bumping into it (head or side) posts
;       EVT_SWITCH; the level's event handler decides what it does
;       (e.g. swapColorRect). A press that counts calls pressSwitch
;       (flash + click; the default handler does it for every press)
;
; Objects are drawn into the background buffer, so isSolid and drawScreen
; see them with no extra work. Platforms are 1 pixel high strips. They move 1
; pixel every PLAT_TICKS ticks, turning around at each end of the path.
;
; Paths must only cross empty (levelBgColor) pixels, since moving erases
; to levelBgColor, and must not wrap past column 127.
;-----------------------------------------------------------------------------

;-----------------------------------------------------------------------------
; initObjects
;
; Draw every object (type not OBJ_NONE) at its starting position in
; objColor: checkpoints as a column, everything else as an objWidth strip
; Also sets each object's objPhase = starting row mod PLAT_TICKS: the
; tick a platform moves on (see moveObjects)
;-----------------------------------------------------------------------------

.proc   initObjects

    lda     #0
    sta     platTimer

    ldx     objCount
loop:
    dex
    bmi     done
    stx     objIndex
    lda     objY,x              ; phase = starting row mod PLAT_TICKS
    sec
mod:
    sbc     #PLAT_TICKS
    bcs     mod
    adc     #PLAT_TICKS
    sta     objPhase,x
    lda     objColor,x          ; (a switch's own color: switchOn)
    sta     objOnColor,x
    lda     objType,x
    beq     next                ; OBJ_NONE: empty slot
    cmp     #OBJ_CHECKPOINT
    beq     column
    cmp     #OBJ_BULLET
    bne     notBullet
    jsr     staggerTimer        ; starts invisible: not drawn
    jmp     next
notBullet:
    cmp     #OBJ_GEYSER
    bne     notGeyser
    jsr     geyserInit
    jmp     row
notGeyser:
    cmp     #OBJ_DRIP
    bne     row
    jsr     staggerTimer
row:
    lda     objColor,x
    jsr     drawObjRow
    jmp     next
column:
    lda     objColor,x
    jsr     drawObjColumn
next:
    ldx     objIndex
    jmp     loop
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; staggerTimer
;
; Start object X's timer (objDir) at (objX * 4) & DRIP_STAGGER, so drips
; and bullets don't all go at once. Preserves X
;-----------------------------------------------------------------------------

.proc   staggerTimer

    lda     objX,x
    asl
    asl
    and     #DRIP_STAGGER
    sta     objDir,x
    rts

.endproc

;-----------------------------------------------------------------------------
; moveObjects
;
; Call once per tick, before playerUpdate
; platTimer cycles PLAT_TICKS-1 .. 0; each tick only the platforms whose
; objPhase equals it move, so every platform moves once per PLAT_TICKS
; but the drawing is spread over the ticks. Platforms that start in the
; same row share a phase and stay in step
;-----------------------------------------------------------------------------

.proc   moveObjects

    dec     platTimer
    bpl     :+
    lda     #PLAT_TICKS-1
    sta     platTimer
:
    ldx     objCount
loop:
    dex
    bmi     done
    lda     objPhase,x
    cmp     platTimer
    bne     loop                ; not this platform's tick
    stx     objIndex
    lda     objType,x
    cmp     #OBJ_HPLAT
    bne     notHPlat
    jsr     moveHPlat
    jmp     next
notHPlat:
    cmp     #OBJ_VPLAT
    bne     next
    jsr     moveVPlat
next:
    ldx     objIndex
    jmp     loop
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; moveHPlat
;
; Move platform X (= objIndex) one column, carrying a rider and pushing
; the player if the leading edge moves into them (crushed if no room)
;-----------------------------------------------------------------------------

.proc   moveHPlat

    ; Turn around at the ends of the path
    lda     objX,x
    ldy     objDir,x
    bmi     checkLeft
    cmp     objMax,x
    bcc     rider
    lda     #$FF                ; at right end, go left
    sta     objDir,x
    jmp     rider
checkLeft:
    cmp     objMin,x
    beq     turnRight
    bcs     rider
turnRight:
    lda     #1                  ; at left end, go right
    sta     objDir,x

rider:
    jsr     checkRider

    ; Find the leading (new) and trailing (old) columns and move
    lda     objDir,x
    bmi     moveLeft

    lda     objX,x              ; moving right
    sta     platTrail           ; old left edge
    clc
    adc     objWidth,x
    and     #LEVEL_WIDTH-1
    sta     platLead            ; one past old right edge
    lda     objX,x
    clc
    adc     #1
    sta     objX,x
    jmp     push

moveLeft:
    lda     objX,x
    sec
    sbc     #1
    and     #LEVEL_WIDTH-1
    sta     objX,x
    sta     platLead            ; one before old left edge
    clc
    adc     objWidth,x
    and     #LEVEL_WIDTH-1
    sta     platTrail           ; old right edge

    ; Push the player if the leading edge moves into their cell
push:
    bit     playerActive
    bpl     draw                ; dead / fell off: nothing to push
    lda     objY,x
    cmp     playerYHi
    bne     draw
    lda     platLead
    cmp     playerXHi
    bne     draw
    lda     objDir,x
    jsr     movePlayerX
    bcc     draw
    lda     #DEATH_CRUSH        ; no room to push
    jsr     killPlayer

    ; Erase the trailing pixel, draw the leading pixel
draw:
    ldx     objIndex
    lda     objColor,x
    sta     platColor
    ldy     objY,x
    ldx     platTrail
    lda     levelBgColor
    jsr     setPixel
    ldx     platLead
    lda     platColor
    jsr     setPixel

    ; Carry the rider
    lda     platRider
    beq     done
    ldx     objIndex
    lda     objDir,x
    jmp     movePlayerX         ; tail call (blocked = scraped off)
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; moveVPlat
;
; Move platform X (= objIndex) one row
;   Up:   anything in the new row (a rider, or an airborne player the
;         platform rises into) is pushed up first, crushed if no room.
;         A pushed airborne player lands on it as they fall.
;   Down: a player in the new row (under it) is pushed down first,
;         crushed if no room. The platform is redrawn before the rider
;         follows, so the rider stays grounded.
;-----------------------------------------------------------------------------

.proc   moveVPlat

    ; Turn around at the ends of the path
    lda     objY,x
    ldy     objDir,x
    bmi     checkTop
    cmp     objMax,x
    bcc     move
    lda     #$FF                ; at bottom, go up
    sta     objDir,x
    jmp     move
checkTop:
    cmp     objMin,x
    beq     turnDown
    bcs     move
turnDown:
    lda     #1                  ; at top, go down
    sta     objDir,x

move:
    lda     objDir,x
    bmi     moveUp

    ; Moving down
    jsr     checkRider          ; before the platform moves
    lda     objY,x
    clc
    adc     #1
    jsr     playerInSpan        ; player under the new row?
    bcc     downDraw
    lda     #1
    jsr     movePlayerY
    bcc     downDraw
    lda     #DEATH_CRUSH        ; no room to push
    jsr     killPlayer
downDraw:
    ldx     objIndex
    lda     levelBgColor
    jsr     drawObjRow          ; erase old row
    inc     objY,x
    lda     objColor,x
    jsr     drawObjRow          ; draw new row
    lda     platRider
    beq     done
    lda     #1
    jmp     movePlayerY         ; tail call

    ; Moving up
moveUp:
    lda     objY,x
    sec
    sbc     #1
    jsr     playerInSpan        ; player in the new row?
    bcc     upDraw
    lda     #$FF
    jsr     movePlayerY
    bcc     upDraw
    lda     #DEATH_CRUSH        ; no room to push
    jsr     killPlayer
upDraw:
    ldx     objIndex
    lda     levelBgColor
    jsr     drawObjRow          ; erase old row
    dec     objY,x
    lda     objColor,x
    jsr     drawObjRow          ; draw new row
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; checkRider
;
; Set platRider non-zero if the player is grounded on top of object X
; Preserves X
;-----------------------------------------------------------------------------

.proc   checkRider

    lda     #0
    sta     platRider
    bit     playerFlags
    bpl     done                ; airborne
    ldy     objY,x
    dey
    tya                         ; row above the platform
    jsr     playerInSpan
    bcc     done
    inc     platRider
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; playerInSpan
;
; Carry set if the player is in row A and within the width of object X
; (never while the player is inactive: dead or fallen off)
; Preserves X
;-----------------------------------------------------------------------------

.proc   playerInSpan

    bit     playerActive
    bpl     outside
    cmp     playerYHi
    bne     outside
    lda     playerXHi
    sec
    sbc     objX,x              ; column within the object
    and     #LEVEL_WIDTH-1
    cmp     objWidth,x          ; carry clear if inside
    bcs     outside
    sec
    rts
outside:
    clc
    rts

.endproc

;-----------------------------------------------------------------------------
; drawObjRow
;
; Draw object X's row (objWidth pixels at objX, objY) in color A
; Faster than setPixel per pixel: the row pointer, the nibble mask and
; the shifted color are worked out once for the row, so each pixel is
; just a load, mask and store (~36 cycles vs ~95)
; Returns with X = objIndex, Y = objY
;-----------------------------------------------------------------------------

.proc   drawObjRow

    sta     platColor           ; top pixel (even row): low nibble
    lda     objWidth,x
    sta     platPixels
    ldy     objY,x
    jsr     setMapPtr           ; mapPtr = text row holding row Y
    tya
    lsr                         ; carry = odd row
    lda     #$F0                ; even: keep the bottom pixel
    bcc     even
    lda     platColor           ; odd: bottom pixel = high nibble
    asl
    asl
    asl
    asl
    sta     platColor
    lda     #$0F                ; keep the top pixel
even:
    sta     platMask

    lda     objX,x
    tax                         ; X = column
loop:
    txa
    and     #LEVEL_WIDTH-1      ; wrap around the level
    tay
    lda     (mapPtr0),y
    and     platMask
    ora     platColor
    sta     (mapPtr0),y
    inx
    dec     platPixels
    bne     loop

    ldx     objIndex
    ldy     objY,x
    rts

.endproc

;-----------------------------------------------------------------------------
; drawObjColumn
;
; Draw object X's column (objX, rows objMin..objY) in color A
; Returns with X = objIndex
;-----------------------------------------------------------------------------

.proc   drawObjColumn

    sta     platColor
    ldy     objMin,x
    lda     objX,x
    tax
loop:
    lda     platColor
    jsr     setPixel
    tya
    ldx     objIndex
    cmp     objY,x
    beq     done                ; base drawn
    iny
    lda     objX,x
    tax
    jmp     loop
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; checkObjects
;
; Call once per tick, after playerUpdate: touches and timers for the
; objects that react to the player (checkpoints, crumbling ledges, drips,
; bullets, switches, and the ride sound each time a moving platform
; carrying the player moves). While the controls are locked (a
; cutscene), drips and bullets wait: they don't move, hit or make sound
;-----------------------------------------------------------------------------

.proc   checkObjects

    ldx     objCount
loop:
    dex
    bmi     done
    stx     objIndex
    lda     objType,x
    cmp     #OBJ_CHECKPOINT
    bne     notCheckpoint
    jsr     touchCheckpoint
    jmp     next
notCheckpoint:
    cmp     #OBJ_LEDGE
    bne     notLedge
    jsr     updateLedge
    jmp     next
notLedge:
    cmp     #OBJ_DRIP
    bne     notDrip
    bit     inputLocked         ; controls locked (a cutscene): wait
    bmi     next
    jsr     updateDrip
    jmp     next
notDrip:
    cmp     #OBJ_GEYSER
    bne     notGeyser
    bit     inputLocked         ; controls locked (a cutscene): wait
    bmi     next
    jsr     updateGeyser
    jmp     next
notGeyser:
    cmp     #OBJ_BULLET
    bne     notBullet
    bit     inputLocked         ; controls locked (a cutscene): wait
    bmi     next
    jsr     updateBullet
    jmp     next
notBullet:
    cmp     #OBJ_SWITCH
    bne     notSwitch
    jsr     checkSwitch
    jmp     next
notSwitch:
    cmp     #OBJ_HPLAT
    beq     platform
    cmp     #OBJ_VPLAT
    bne     next
platform:
    lda     objPhase,x          ; moveObjects just moved this platform?
    cmp     platTimer
    bne     next
    jsr     checkRider          ; riding: tick in time with the moves
    lda     platRider
    beq     next
    lda     #SND_RIDE
    jsr     playSoundIfIdle
next:
    ldx     objIndex
    jmp     loop
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; updateDrip
;
; Drip X (= objIndex). objDir is its timer, counting up every tick: it
; waits at the top (objMin) until DRIP_WAIT, then falls 1 row every
; DRIP_FALL ticks to the bottom of its path (objMax), then starts over.
; The drip is a solid pixel in the background, so a spike colored drip
; kills through playerIsSolid like any spike. The one case that needs
; checking here is the drip falling into the player: a spike colored
; drip kills, any other color splashes (back to the top).
;-----------------------------------------------------------------------------

.proc   updateDrip

    inc     objDir,x
    lda     objDir,x
    cmp     #DRIP_WAIT
    bcc     done                ; waiting at the top
    and     #DRIP_FALL-1
    bne     done                ; fall every DRIP_FALL ticks

    lda     objY,x
    cmp     objMax,x
    bcs     restart             ; at the bottom of the path
    bit     playerActive        ; (keeps A and carry)
    bpl     fall                ; dead / fell off: nothing to hit
    clc                         ; falling into the player?
    adc     #1
    cmp     playerYHi
    bne     fall
    lda     objX,x
    cmp     playerXHi
    bne     fall
    lda     objColor,x
    cmp     levelSpikeColor
    bne     restart             ; harmless: splash
    lda     #DEATH_DRIP
    jmp     killPlayer          ; tail call

fall:
    lda     levelBgColor
    jsr     drawObjRow          ; erase
    inc     objY,x
    lda     objColor,x
    jmp     drawObjRow          ; tail call
done:
    rts

restart:
    lda     objX,x              ; don't reappear on top of the player
    cmp     playerXHi
    bne     top
    lda     objMin,x
    cmp     playerYHi
    beq     done                ; try again next fall tick
top:
    jsr     dripSound
    lda     levelBgColor
    jsr     drawObjRow          ; erase
    lda     objMin,x
    sta     objY,x
    lda     #0
    sta     objDir,x
    lda     objColor,x
    jmp     drawObjRow          ; tail call

.endproc

;-----------------------------------------------------------------------------
; geyserInit / updateGeyser
;
; Geyser X (= objIndex): a column of its color from its bottom pixel
; (objMax) up to objY. objDir is its timer, counting up every tick: it
; waits GEYSER_WAIT (just the bottom pixel), then shoots up and falls
; back like a thrown ball: geyserFall[t] is how far something dropped
; from rest falls in t ticks (gravity GEYSER_G), and the path's height H
; is reached after T = objPhase ticks (the first t with geyserFall[t] >=
; H, geyserInit), so at tick k of the flight (0..2T) the top is at row
; objMin + geyserFall[|k - T|] (no lower than objMax): fast at the
; bottom, hanging at the top. Then the timer starts over. A bubble on
; launch if on screen. The column is solid background: a spike colored
; one kills like spikes. Rising into the player (geyserHit): spike color
; kills, any other color lifts them a row (crushed if that's solid).
;-----------------------------------------------------------------------------

.proc   geyserInit
    jsr     staggerTimer
    lda     objMax,x            ; H
    sec
    sbc     objMin,x
    sta     geyserTemp
    ldy     #0
find:
    lda     geyserFall,y
    cmp     geyserTemp
    bcs     found
    iny
    bne     find
found:
    tya
    sta     objPhase,x          ; T
    rts
.endproc

.proc   updateGeyser

    inc     objDir,x
    lda     objDir,x
    sec
    sbc     #GEYSER_WAIT
    bcc     done                ; waiting at the bottom
    sta     geyserTemp          ; k
    bne     flying
    lda     #SND_BUBBLE         ; launch: a bubble if on screen
    jsr     objectSound
    lda     soundId
    cmp     #SND_BUBBLE
    bne     flying
    jsr     random              ; (playBubble's random pitch)
    and     #BUBBLE_RANDOM
    clc
    adc     #BUBBLE_PITCH
    sta     soundPitch
    ldx     objIndex
flying:
    lda     objPhase,x          ; past 2T: start over
    asl
    cmp     geyserTemp
    bcs     :+
    lda     #0
    sta     objDir,x
    rts
:
    lda     geyserTemp          ; |k - T|
    sec
    sbc     objPhase,x
    bcs     :+
    eor     #$FF
    adc     #1
:
    tay
    lda     geyserFall,y        ; top = objMin + fallen, at most objMax
    clc
    adc     objMin,x
    cmp     objMax,x
    bcc     :+
    lda     objMax,x
:
    sta     geyserTop
    cmp     objY,x
    beq     done
    bcc     rise

fall:                           ; erase from the old top down
    lda     levelBgColor
    jsr     drawObjRow          ; (returns X = objIndex)
    inc     objY,x
    lda     objY,x
    cmp     geyserTop
    bne     fall
done:
    rts

rise:                           ; draw up to the new top
    dec     objY,x
    jsr     geyserHit
    lda     objColor,x
    jsr     drawObjRow
    lda     objY,x
    cmp     geyserTop
    bne     rise
    rts

.endproc

; The rising geyser X's new top pixel (objY) is where the player is: a
; spike colored one kills, any other color lifts them a row (crushed if
; that row is solid). Returns X = objIndex
.proc   geyserHit
    bit     playerActive
    bpl     done
    lda     objX,x
    cmp     playerXHi
    bne     done
    lda     objY,x
    cmp     playerYHi
    bne     done
    lda     objColor,x
    cmp     levelSpikeColor
    bne     lift
    lda     #DEATH_SPIKE
    jmp     kill
lift:
    ldx     playerXHi
    ldy     playerYHi
    dey
    jsr     isSolid             ; (keeps X and Y)
    bcs     crush
    sty     playerYHi
    bcc     done                ; (always)
crush:
    lda     #DEATH_CRUSH
kill:
    jsr     killPlayer
done:
    ldx     objIndex
    rts
.endproc

; Rows something dropped from rest has fallen after t ticks (gravity
; GEYSER_G rows/tick^2 * 256)
geyserFall:
.repeat GEYSER_FALL_LEN, t
    .byte   (GEYSER_G * t * t) / 512
.endrepeat

;-----------------------------------------------------------------------------
; updateBullet
;
; Bullet X (= objIndex). objDir is its timer, counting up every tick:
;   below BULLET_WAIT   invisible, waiting
;   reaches BULLET_WAIT appears at objMin (start)
;   BULLET_WAIT ..      moving: the timer cycles through BULLET_STEP
;                       values, moving 1 column toward objMax (end) each
;                       time it wraps back to BULLET_WAIT
; At the end it disappears and the timer restarts at a random value
; (random & BULLET_RANDOM), so shots aren't evenly spaced.
; While visible it is a solid pixel, so a spike colored bullet kills
; through playerIsSolid. Moving into the player: a spike colored bullet
; kills, any other color pushes them (crushed if there is no room).
;-----------------------------------------------------------------------------

.proc   updateBullet

    inc     objDir,x
    lda     objDir,x
    cmp     #BULLET_WAIT
    bcc     done                ; waiting (invisible)
    bne     moving
    lda     objMin,x            ; fire: appear at the start
    sta     objX,x
    jsr     pewSound
    jsr     hitPlayer
    lda     objColor,x
    jmp     drawObjRow          ; tail call

moving:
    cmp     #BULLET_WAIT + BULLET_STEP
    bcc     done                ; not time to move yet
    lda     #BULLET_WAIT        ; restart the step count
    sta     objDir,x
    lda     objX,x
    cmp     objMax,x
    beq     finished
    jsr     bulletStep          ; A = +1 or -1
    clc
    adc     objX,x
    pha
    lda     levelBgColor
    jsr     drawObjRow          ; erase
    pla
    sta     objX,x
    jsr     hitPlayer
    lda     objColor,x
    jmp     drawObjRow          ; tail call

finished:
    lda     levelBgColor
    jsr     drawObjRow          ; erase
    jsr     random              ; wait again, for a random time
    and     #BULLET_RANDOM
    sta     objDir,x
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; pewSound
;
; Play SND_PEW for bullet X (= objIndex) if any part of its path is on
; screen (a long path can start off screen) and nothing more important is
; playing. The path is lo..hi = the lower and higher of objMin/objMax; it
; is on screen if lo is on screen, or the screen's left column is in the
; path. Uses tempZP (lo) and temp2ZP (hi - lo). Returns with X = objIndex
;-----------------------------------------------------------------------------

.proc   pewSound

    lda     objMin,x            ; lo, hi - lo
    ldy     objMax,x
    cmp     objMax,x
    bcc     ordered             ; objMin < objMax
    tay                         ; swap so A = lo, Y = hi
    lda     objMax,x
ordered:
    sta     tempZP
    tya
    sec
    sbc     tempZP
    sta     temp2ZP

    lda     tempZP              ; lo on screen?
    sec
    sbc     scrollOffset
    and     #LEVEL_WIDTH-1
    cmp     #40
    bcc     play
    lda     scrollOffset        ; screen's left column inside the path?
    sec
    sbc     tempZP
    and     #LEVEL_WIDTH-1
    cmp     temp2ZP
    beq     play
    bcs     done                ; > hi - lo: off screen
play:
    lda     #SND_PEW
    jsr     playSoundIfIdle
done:
    ldx     objIndex
    rts

.endproc

;-----------------------------------------------------------------------------
; random
;
; Return a pseudo random byte in A (8 bit Galois LFSR, period 255)
; Preserves X and Y
;-----------------------------------------------------------------------------

.proc   random

    lda     randomSeed
    asl
    bcc     store
    eor     #$1D
store:
    sta     randomSeed
    rts

.endproc

;-----------------------------------------------------------------------------
; bulletStep
;
; A = direction of bullet X: 1 if objMax >= objMin (right), else $FF
; Preserves X
;-----------------------------------------------------------------------------

.proc   bulletStep

    lda     objMax,x
    cmp     objMin,x
    lda     #1
    bcs     done
    lda     #$FF
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; hitPlayer
;
; Bullet X (= objIndex) is about to be drawn at objX, objY. If the player
; is there, kill them (spike color) or push them along (crushed if
; blocked). Returns with X = objIndex
;-----------------------------------------------------------------------------

.proc   hitPlayer

    bit     playerActive
    bpl     done                ; dead / fell off: nothing to hit
    lda     objX,x
    cmp     playerXHi
    bne     done
    lda     objY,x
    cmp     playerYHi
    bne     done
    lda     objColor,x
    cmp     levelSpikeColor
    bne     push
    lda     #DEATH_BULLET
    jsr     killPlayer
    jmp     done
push:
    jsr     bulletStep
    jsr     movePlayerX
    bcc     done
    lda     #DEATH_CRUSH        ; no room to push
    jsr     killPlayer
done:
    ldx     objIndex
    rts

.endproc

;-----------------------------------------------------------------------------
; dripSound / objectSound
;
; Play sound A (dripSound: SND_DRIP) for object X (= objIndex) if it is on
; screen and nothing more important is playing. Returns with X = objIndex
;-----------------------------------------------------------------------------

.proc   dripSound
    lda     #SND_DRIP
    ; fall through
.endproc

.proc   objectSound

    pha
    lda     objX,x
    sec
    sbc     scrollOffset        ; screen column
    and     #LEVEL_WIDTH-1
    cmp     #40
    pla
    bcs     done                ; off screen
    jsr     playSoundIfIdle
done:
    ldx     objIndex
    rts

.endproc

;-----------------------------------------------------------------------------
; checkSwitch
;
; Switch X (= objIndex) is pressed when, this tick, the player:
;   stands on it (grounded with it below: walking or landing on it too)
;   bumps their head on it (bumpHead, cell above the player)
;   walks or jumps into its side (bumpSideX/Y, the cell walked into)
; Just standing beside or under it doesn't count.
; A press posts EVT_SWITCH (X = object, Y = SWITCH_*) and sets objMin.
; While objMin is set, further presses are ignored, so standing on it or
; pushing against it presses it once. objMin is cleared once the player
; isn't touching it (none of the 4 cells beside the player is part of
; it), so stepping off and back on presses it again.
;-----------------------------------------------------------------------------

.proc   checkSwitch

    lda     objDir,x            ; flashing?
    beq     :+
    dec     objDir,x
    bne     :+
    lda     objColor,x          ; flash over: its own color again
    jsr     paintSwitch         ; (preserves X)
:
    bit     playerActive
    bpl     done                ; dead / fell off

    bit     playerFlags         ; standing on it?
    bpl     notTop
    lda     playerXHi
    ldy     playerYHi
    iny
    jsr     cellInObject
    lda     #SWITCH_TOP
    bcs     press
notTop:
    lda     bumpHead            ; head bump into it?
    beq     notBelow
    lda     playerXHi
    ldy     playerYHi
    dey
    jsr     cellInObject
    lda     #SWITCH_BELOW
    bcs     press
notBelow:
    ldy     bumpSideY           ; walked into it?
    cpy     #$FF
    beq     notPressed
    lda     bumpSideX
    jsr     cellInObject
    lda     #SWITCH_SIDE
    bcs     press

notPressed:
    lda     objMin,x
    beq     done                ; not pressed
    lda     playerXHi           ; still touching it? (cells beside the player)
    ldy     playerYHi
    iny
    jsr     cellInObject        ; below
    bcs     done
    lda     playerXHi
    dey
    dey
    jsr     cellInObject        ; above
    bcs     done
    iny
    lda     playerXHi
    clc
    adc     #1
    jsr     cellInObject        ; right
    bcs     done
    lda     playerXHi
    sec
    sbc     #1
    jsr     cellInObject        ; left
    bcs     done
    lda     #0                  ; let go: can be pressed again
    sta     objMin,x
done:
    rts

press:
    ldy     objMin,x
    bne     done                ; still pressed from before
    inc     objMin,x
    tay                         ; Y = SWITCH_*
    lda     #EVT_SWITCH
    jmp     postEvent           ; tail call (X = object)

.endproc

;-----------------------------------------------------------------------------
; pressSwitch
;
; Feedback for a switch press that counts (X = the switch object): the
; switch turns white for SWITCH_FLASH ticks (in the background: white is
; solid like the switch, and presses go by position, not color; the
; countdown is in checkSwitch, which repaints objColor) and SND_CLICK
; plays. defaultEventHandler calls it for every EVT_SWITCH; a level
; handler calls it for the presses it acts on (not ones it ignores, e.g.
; a ghost that is still running), before its own sound (which replaces
; the click)
;
; paintSwitch: paint switch X's pixels color A. Preserves X
; switchOff / switchOn (X = switch): handlers show a switch that does
; nothing right now (a ghost running, not the one to press, a beaten
; boss) gray (SWITCH_OFF_COLOR), and an active one in its own color from
; the level (objOnColor, so switches can be color coded). The color goes
; in objColor: painted now, or when its press flash ends. Preserves X
;-----------------------------------------------------------------------------

SWITCH_FLASH        = 8         ; ticks a pressed switch shows white
SWITCH_OFF_COLOR    = $5        ; gray: inactive (not for a level whose
                                ;   background or shadow color is gray)

.proc   pressSwitch
    lda     #SWITCH_FLASH
    sta     objDir,x
    lda     #COLOR_PLAYER       ; white
    jsr     paintSwitch
    lda     #SND_CLICK
    jmp     playSound           ; tail call
.endproc

.proc   switchOff
    lda     #SWITCH_OFF_COLOR
    bne     setSwitchColor      ; always
.endproc

.proc   switchOn
    lda     objOnColor,x        ; its color in the level
    ; fall through
.endproc

.proc   setSwitchColor
    sta     objColor,x
    ldy     objDir,x
    bne     done                ; flashing: checkSwitch paints it after
    jmp     paintSwitch         ; tail call
done:
    rts
.endproc

.proc   paintSwitch
    sta     switchPaint
    stx     switchIndex
    lda     objMax,x            ; height
    sta     switchRows
    ldy     objY,x
row:
    ldx     switchIndex
    lda     objWidth,x
    sta     switchCols
    lda     objX,x
    tax
col:
    lda     switchPaint
    jsr     setPixel            ; (preserves X, Y)
    inx
    dec     switchCols
    bne     col
    iny
    dec     switchRows
    bne     row
    ldx     switchIndex
    rts
.endproc

;-----------------------------------------------------------------------------
; cellInObject
;
; Carry set if level column A, row Y is inside object X's rectangle:
; objWidth columns from objX (wrapping) by objMax rows from objY
; (objMax is the height for switches). Preserves X and Y
;-----------------------------------------------------------------------------

.proc   cellInObject

    sec
    sbc     objX,x
    and     #LEVEL_WIDTH-1
    cmp     objWidth,x
    bcs     outside
    tya
    sec
    sbc     objY,x
    cmp     objMax,x
    bcs     outside
    sec
    rts
outside:
    clc
    rts

.endproc

;-----------------------------------------------------------------------------
; removeObjects
;
; For event handlers: remove every object of type A (OBJ_*): its row is
; erased from the background (drawObjRow in levelBgColor) and its type
; becomes OBJ_NONE. For row objects (drips, platforms, ledges, bullets),
; not checkpoints (columns). Uses objIndex. Clobbers A, X, Y
;-----------------------------------------------------------------------------

.proc   removeObjects

    sta     removeType
    ldx     objCount
loop:
    dex
    bmi     done
    lda     objType,x
    cmp     removeType
    bne     loop
    stx     objIndex
    lda     levelBgColor        ; erase (returns X = objIndex)
    jsr     drawObjRow
    lda     #OBJ_NONE
    sta     objType,x
    jmp     loop
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; touchCheckpoint
;
; Checkpoint X (= objIndex) is touched when the player is in the column
; beside it (or its own column) from 1 row above its top down to its
; base. The column is solid, so walking into it or landing on it counts.
;-----------------------------------------------------------------------------

.proc   touchCheckpoint

    bit     playerActive
    bpl     done                ; dead / fell off
    lda     playerXHi           ; within 1 column of objX?
    sec
    sbc     objX,x
    clc
    adc     #1                  ; -1..1 -> 0..2
    and     #LEVEL_WIDTH-1
    cmp     #3
    bcs     done
    ldy     playerYHi           ; playerYHi + 1 >= objMin?
    iny
    tya
    cmp     objMin,x
    bcc     done
    lda     objY,x              ; playerYHi <= objY?
    cmp     playerYHi
    bcc     done
    jmp     reachCheckpoint     ; tail call
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; updateLedge
;
; Crumbling ledge X (= objIndex). objMin is its timer, 0 = armed.
; Standing on it starts the timer (1), then it counts up every tick:
;   1                   white (first flash)
;   LEDGE_T_COLOR       own color
;   LEDGE_T_WARN        white (about to fall)
;   LEDGE_T_GONE        erased (background)
;   wraps to 0          drawn again and re-armed, unless the player is in
;                       its row and span: then it waits at $FF
;-----------------------------------------------------------------------------

.proc   updateLedge

    lda     objMin,x
    bne     running
    jsr     checkRider          ; armed: is the player standing on it?
    lda     platRider
    beq     done
    lda     #1                  ; start the timer
    sta     objMin,x
    jmp     white

running:
    clc
    adc     #1
    beq     reappear            ; wrapped
    sta     objMin,x
    cmp     #LEDGE_T_COLOR
    beq     ownColor
    cmp     #LEDGE_T_WARN
    beq     white
    cmp     #LEDGE_T_GONE
    beq     gone
done:
    rts

ownColor:
    lda     objColor,x
    jmp     drawObjRow          ; tail call
white:
    lda     #SND_CRACK
    jsr     playSound
    ldx     objIndex
    lda     #COLOR_PLAYER
    jmp     drawObjRow          ; tail call
gone:
    lda     #SND_CRUMBLE
    jsr     playSound
    ldx     objIndex
    lda     levelBgColor
    jmp     drawObjRow          ; tail call

reappear:
    lda     objY,x              ; don't reappear on top of the player
    jsr     playerInSpan
    bcs     done                ; timer stays $FF, try again next tick
    lda     #0                  ; armed
    sta     objMin,x
    lda     objColor,x
    jmp     drawObjRow          ; tail call

.endproc

;-----------------------------------------------------------------------------
; reachCheckpoint
;
; Make checkpoint X (= objIndex) the respawn point, erase it and remove it,
; then post EVT_CHECKPOINT (X = object; its fields are still valid)
;-----------------------------------------------------------------------------

.proc   reachCheckpoint

    lda     objX,x
    sta     playerStartX
    lda     objY,x
    sta     playerStartY
    lda     levelBgColor
    jsr     drawObjColumn       ; erase
    lda     #OBJ_NONE
    sta     objType,x
    lda     #EVT_CHECKPOINT
    jmp     postEvent           ; tail call (X = object)

.endproc

;-----------------------------------------------------------------------------
; movePlayerX
;
; Move the player one column in direction A (1 or $FF) if the cell is
; open. Returns carry set if blocked. Spikes count (playerIsSolid).
;-----------------------------------------------------------------------------

.proc   movePlayerX

    clc
    adc     playerXHi
    and     #LEVEL_WIDTH-1
    tax
    ldy     playerYHi
    jsr     playerIsSolid
    bcs     blocked
    stx     playerXHi
blocked:
    rts

.endproc

;-----------------------------------------------------------------------------
; movePlayerY
;
; Move the player one row in direction A (1 = down, $FF = up) if the
; cell is open. Returns carry set if blocked. Spikes count, and the top
; and bottom of the playfield count as blocked.
;-----------------------------------------------------------------------------

.proc   movePlayerY

    clc
    adc     playerYHi
    cmp     #PLAYFIELD_HEIGHT   ; off the top ($FF) or bottom?
    bcs     blocked             ; (carry set)
    tay
    ldx     playerXHi
    jsr     playerIsSolid
    bcs     blocked
    sty     playerYHi
blocked:
    rts

.endproc

;-----------------------------------------------------------------------------
; Levels
;
; The game runs on the active level (levelData..levelDataEnd: the level
; colors, start, obj* tables and background). Stored levels have the same
; layout and size, so starting a level copies a stored one over it. This
; also undoes anything the last level changed (moved platforms, erased
; checkpoints).
;
; Level 0 is the title page, the game levels start at 1. Falling off the
; bottom of the screen ends the level (EVT_FALL_OFF, then by default
; EVT_LEVEL_END), which advances to the next level (advanceLevel).
;
; Each level has a unique levelId (header byte, from imageConvert.py
; --id) that picks its event handler from levelHandlerLo/Hi.
;-----------------------------------------------------------------------------

;-----------------------------------------------------------------------------
; startLevel
;
; Make stored level A the active level: empty the event queue, stop the
; timers (and any tune), camera back on the player, turn off the
; regions, hide the actors, unlock the controls, select the level's
; event handler, draw its objects, put
; the player at its start and post EVT_LEVEL_START (X = levelId).
; Safe to call from an event handler (the old level's events are dropped)
;-----------------------------------------------------------------------------

.proc   startLevel

    sta     currentLevel
    jsr     copyLevel

    lda     #0                  ; empty the queue, stop the timers
    sta     eventHead
    sta     eventTail
    ldx     #TIMER_COUNT-1
timers:
    sta     timerLo,x
    sta     timerHi,x
    dex
    bpl     timers
    sta     tunePlaying         ; (A = 0) the tune timer is stopped too
    sta     deathTicks          ; not frozen after a death
    sta     cameraMode          ; CAMERA_FOLLOW
    sta     friendCount         ; no friends
    sta     friendStopHops
    sta     playerMinX          ; no left limit
    ldx     #REGION_COUNT-1     ; regions off
regions:
    sta     regionOn,x
    dex
    bpl     regions
    lda     #ACTOR_HIDDEN       ; actors hidden
    ldx     #ACTOR_COUNT-1
actors:
    sta     actorColor,x
    dex
    bpl     actors
    ldx     #SPRITE_COUNT-1     ; sprites hidden, art in the background
sprites:
    lda     #SPRITE_HIDDEN
    sta     spriteY,x
    lda     #0
    sta     spriteArtHi,x
    dex
    bpl     sprites
    jsr     unlockInput

    ldx     levelId             ; event handler (default if no entry)
    lda     #<defaultEventHandler
    ldy     #>defaultEventHandler
    cpx     #LEVEL_ID_COUNT
    bcs     setHandler
    lda     levelHandlerLo,x
    ldy     levelHandlerHi,x
setHandler:
    sta     eventHandler
    sty     eventHandler+1

    jsr     initObjects
    ldx     levelStartX         ; respawn here until a checkpoint is reached
    stx     playerStartX
    ldy     levelStartY
    sty     playerStartY
    jsr     playerInit
    ldx     levelId
    lda     #EVT_LEVEL_START
    jmp     postEvent           ; tail call

.endproc

;-----------------------------------------------------------------------------
; copyLevel
;
; Unpack stored level A (0..LEVEL_COUNT-1) over the active level, from its
; RLE stream (levelPackLo/Hi, levelsPacked.asm from packLevels.py).
; Tokens: control byte C
;   $00-$7F  literal: the next C+1 bytes copied as is
;   $80-$FF  run: the next byte repeated (C & $7F) + 2 times
; until the active level is full (levelDataEnd, page aligned: no end
; marker). ~18 cycles per literal byte, ~13 per run byte, ~40 per token
; Uses mapPtr0/1 (source) and screenPtr0/1 (destination)
;-----------------------------------------------------------------------------

.assert <levelDataEnd = 0, error, "copyLevel stops at a page boundary"

.proc   copyLevel

    tax
    lda     levelPackLo,x
    sta     mapPtr0
    lda     levelPackHi,x
    sta     mapPtr1
    lda     #<levelData
    sta     screenPtr0
    lda     #>levelData
    sta     screenPtr1

token:
    ldy     #0
    lda     (mapPtr0),y         ; control byte
    bmi     run

    tax                         ; literal: C+1 bytes
    inc     mapPtr0             ; skip the control byte
    bne     literal
    inc     mapPtr1
literal:
    lda     (mapPtr0),y
    sta     (screenPtr0),y
    iny
    dex
    bpl     literal             ; C <= $7F, so X goes C..0
    tya                         ; source += C+1
    clc
    adc     mapPtr0
    sta     mapPtr0
    bcc     advance
    inc     mapPtr1
    bcs     advance             ; always

run:
    and     #$7F                ; X = count - 2
    tax
    iny
    lda     (mapPtr0),y         ; the byte to repeat
    ldy     #0
runLoop:
    sta     (screenPtr0),y      ; X+1 times...
    iny
    dex
    bpl     runLoop
    sta     (screenPtr0),y      ; ...plus 1 = count
    iny
    lda     mapPtr0             ; source += 2
    clc
    adc     #2
    sta     mapPtr0
    bcc     advance
    inc     mapPtr1

advance:
    tya                         ; destination += Y bytes written
    clc
    adc     screenPtr0
    sta     screenPtr0
    bcc     :+
    inc     screenPtr1
:
    lda     screenPtr1
    cmp     #>levelDataEnd
    bcc     token               ; not full yet
    rts

.endproc

;-----------------------------------------------------------------------------
; Player hooks (sounds for frequent player actions; not events)
;
; May clobber A, X and Y
; onLanded and onHeadBump are tail called from playerStepY
;-----------------------------------------------------------------------------

.proc   onJumpStart
    lda     #SND_JUMP
    jmp     playSound           ; tail call
.endproc

.proc   onLanded
    lda     #SND_LAND
    jmp     playSound           ; tail call
.endproc

.proc   onHeadBump
    lda     #SND_BUMP
    jmp     playSound           ; tail call
.endproc

;-----------------------------------------------------------------------------
; killPlayer / fellOff
;
; killPlayer: the player dies, cause A (DEATH_*). fellOff: the player
; fell off the bottom of the playfield (playerYHi = PLAYFIELD_HEIGHT).
; Either makes the player inactive (not moved, drawn or touching
; anything) and posts EVT_PLAYER_DEATH (X = cause) or EVT_FALL_OFF
; (X = column). The event handler brings the player back (respawnPlayer,
; startLevel). killPlayer does nothing if the player is already inactive,
; so two deaths in one tick post one event. Clobbers A, X
;-----------------------------------------------------------------------------

.proc   killPlayer
    bit     playerActive
    bpl     done                ; already dead / fell off
    tax                         ; X = cause
    lda     #0
    sta     playerActive
    lda     #EVT_PLAYER_DEATH
    jmp     postEvent           ; tail call
done:
    rts
.endproc

.proc   fellOff
    lda     #0
    sta     playerActive
    ldx     playerXHi
    lda     #EVT_FALL_OFF
    jmp     postEvent           ; tail call
.endproc

;-----------------------------------------------------------------------------
; advanceLevel
;
; Start the next level (levelNext of the current one) with the level
; sound. The default for EVT_LEVEL_END
;-----------------------------------------------------------------------------

.proc   advanceLevel
    lda     #SND_LEVEL
    jsr     playSound
    ldx     currentLevel
    lda     levelNext,x
    jmp     startLevel          ; tail call
.endproc

;-----------------------------------------------------------------------------
; respawnPlayer
;
; Back to the level start or the last checkpoint reached, active again,
; and posts EVT_RESPAWN. What EVT_PLAYER_DEATH leads to by default (after
; gameTick's death freeze)
;-----------------------------------------------------------------------------

.proc   respawnPlayer
    ldx     playerStartX
    ldy     playerStartY
    jsr     playerInit
    lda     #EVT_RESPAWN
    jmp     postEvent           ; tail call
.endproc

;-----------------------------------------------------------------------------
; Events
;
; Game code posts events (postEvent) into a small queue; processEvents
; (once per tick, before drawing) passes each one to the active level's
; event handler (eventHandler, picked by levelId in startLevel):
;   A = event (EVT_*), X and Y = parameters (see the EVT_* constants)
; A level handler handles the events it cares about and jumps to
; defaultEventHandler for the rest (with A, X, Y unchanged). A level with
; no special behavior uses defaultEventHandler itself.
; Handlers may post events (handled in the same tick) and call startLevel.
; Handlers may clobber A, X and Y.
;-----------------------------------------------------------------------------

;-----------------------------------------------------------------------------
; postEvent
;
; Add event A with parameters X, Y to the queue. If the queue is full
; (EVENT_QUEUE_SIZE-1 events waiting) the event is dropped; the debug
; build BRKs instead, with A, X, Y = the dropped event (a full queue
; almost always means a handler is looping or posting too much).
; Clobbers A, X, preserves Y
;-----------------------------------------------------------------------------

.proc   postEvent

    stx     eventTempX
    ldx     eventHead           ; the slot at eventHead is always free
    sta     eventId,x
    lda     eventTempX
    sta     eventX,x
    tya
    sta     eventY,x
    inx
    txa
    and     #EVENT_QUEUE_SIZE-1
    cmp     eventTail
    beq     full                ; would catch up with the tail
    sta     eventHead
    rts
full:
.if ::DEBUG
    ldx     eventHead           ; A, X, Y = the event that didn't fit
    lda     eventId,x
    ldx     eventTempX
    brk
.endif
    rts

.endproc

;-----------------------------------------------------------------------------
; processEvents
;
; Call once per tick: pass every queued event (oldest first, including
; any posted by the handlers) to the level's event handler
;-----------------------------------------------------------------------------

.proc   processEvents

loop:
    ldx     eventTail
    cpx     eventHead
    beq     done                ; empty
    lda     eventX,x
    sta     eventTempX
    ldy     eventY,x
    lda     eventId,x
    pha
    inx                         ; remove it before the handler runs
    txa
    and     #EVENT_QUEUE_SIZE-1
    sta     eventTail
    ldx     eventTempX
    pla
    jsr     callHandler
    jmp     loop
done:
    rts

callHandler:
    jmp     (eventHandler)

.endproc

;-----------------------------------------------------------------------------
; defaultEventHandler
;
; The default behavior for every event (A = event, X, Y = parameters):
;   EVT_FALL_OFF        post EVT_LEVEL_END (falling goes deeper)
;   EVT_LEVEL_END       start the next level (advanceLevel)
;   EVT_PLAYER_DEATH    death sound, freeze (deathTicks), then
;                       respawnPlayer (DEATH_KEY: quietly, at once)
;   EVT_CHECKPOINT      checkpoint sound
;   EVT_SWITCH          pressSwitch: the switch flashes white, a click
;                       (otherwise it acts like plain background)
;   EVT_TIMER           TUNE_TIMER: next note of the tune (tuneTimer)
;   anything else       nothing
;-----------------------------------------------------------------------------

.proc   defaultEventHandler

    cmp     #EVT_FALL_OFF
    bne     notFallOff
    lda     #EVT_LEVEL_END
    jmp     postEvent           ; tail call
notFallOff:
    cmp     #EVT_LEVEL_END
    bne     notLevelEnd
    jmp     advanceLevel        ; tail call
notLevelEnd:
    cmp     #EVT_PLAYER_DEATH
    bne     notDeath
    cpx     #DEATH_KEY
    beq     respawn             ; Return pressed: quietly, at once
    lda     #DEATH_TICKS        ; freeze, then gameTick
    sta     deathTicks          ;   respawns the player
    lda     #SND_DEATH
    jmp     playSound           ; tail call
respawn:
    jmp     respawnPlayer       ; tail call
notDeath:
    cmp     #EVT_CHECKPOINT
    bne     notCheckpoint
    lda     #SND_CHECKPOINT
    jmp     playSound           ; tail call
notCheckpoint:
    cmp     #EVT_SWITCH
    bne     notSwitch
    jmp     pressSwitch         ; tail call: flash + click
notSwitch:
    cmp     #EVT_TIMER
    bne     done
    cpx     #TUNE_TIMER
    bne     done
    jmp     tuneTimer           ; tail call
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; Tunes
;
; playTune: play tune A (TUNE_*: its first note in tunePitch/tuneTicks),
; replacing any tune playing. Each note plays for its length (playNote),
; then TUNE_TIMER adds TUNE_GAP silent ticks before the next note. When
; the last note's time is up, EVT_TUNE_END is posted (X = TUNE_*).
; tuneTimer plays the next note: defaultEventHandler calls it for
; EVT_TIMER with X = TUNE_TIMER, so a level handler only has to pass that
; event on. While a tune plays, TUNE_TIMER is in use: level timers should
; start at 1. A sound effect cuts a note short but the tune keeps time.
; startLevel stops any tune (it stops the timers and clears tunePlaying)
;-----------------------------------------------------------------------------

.proc   playTune
    sta     tuneId
    sta     tuneStep
    lda     #$80
    sta     tunePlaying
    ; fall through
.endproc

.proc   tuneTimer

    bit     tunePlaying
    bpl     done                ; TUNE_TIMER used for something else
    ldy     tuneStep
    lda     tuneTicks,y
    beq     ended               ; 0 length: end of the tune
    inc     tuneStep
    tax                         ; note length
    clc
    adc     #TUNE_GAP
    pha
    lda     tunePitch,y
    jsr     playNote
    pla
    ldx     #TUNE_TIMER         ; time to the next note
    ldy     #0
    jmp     startTimer          ; tail call
ended:
    lda     #0
    sta     tunePlaying
    ldx     tuneId
    lda     #EVT_TUNE_END
    jmp     postEvent           ; tail call
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; Actors
;
; Up to ACTOR_COUNT single pixels that event handlers place and move
; (actorX = level column, actorY = row, actorColor = 0..15 or
; ACTOR_HIDDEN). drawActors draws them over the screen every frame after
; the background, so they aren't solid and don't change the level.
; Rows >= PLAYFIELD_HEIGHT aren't drawn. startLevel hides them all.
;-----------------------------------------------------------------------------

.proc   drawActors

    ldx     #ACTOR_COUNT-1
loop:
    lda     actorColor,x
    bmi     next                ; hidden
    sta     plotColorValue
    lda     actorY,x
    cmp     #PLAYFIELD_HEIGHT
    bcs     next                ; below the playfield
    stx     actorIndex
    ldy     actorX,x
    tax                         ; X = row
    tya                         ; A = column
    jsr     plotColor
    ldx     actorIndex
next:
    dex
    bpl     loop
    rts

.endproc

;-----------------------------------------------------------------------------
; drawSprites
;
; Screen overlays bigger than a pixel (e.g. boulders): sprite i is the
; spriteW x spriteH art at (spriteSrcX, spriteSrcY) in the background
; (off screen on a locked level; source row and height even), or, if
; spriteArtHi is not 0, in art of its own at spriteArtLo/Hi (byte rows of
; spriteArtStride bytes, like copyRect art; startLevel sets spriteArtHi
; to 0), drawn with its top left at level column spriteX, row spriteY
; (any row: odd rows shift the nibbles). levelBgColor pixels are
; transparent. Not solid, never change the level (handlers check
; touches). spriteY = SPRITE_HIDDEN: not drawn. Columns past either
; screen edge and rows past the bottom are cut off, and so are rows
; above the top: spriteY may be negative ($F8..$FE), but only even, so
; it never equals SPRITE_HIDDEN. Handlers move them; startLevel hides
; them.
; ~45 cycles a byte (a 4x4 boulder ~600 cycles, ~1000 on an odd row).
; Uses screenPtr0/1 and mapPtr0/1
;-----------------------------------------------------------------------------

SPRITE_COUNT        = 2
SPRITE_HIDDEN       = $FF       ; spriteY of a sprite not drawn

.proc   drawSprites

    ldx     #SPRITE_COUNT-1
loop:
    lda     spriteY,x
    cmp     #SPRITE_HIDDEN
    beq     next                ; hidden
    stx     spriteIndex
    jsr     drawSprite
    ldx     spriteIndex
next:
    dex
    bpl     loop
    rts

.endproc

; Draw sprite X (on the screen page being drawn)
.proc   drawSprite

    lda     spriteX,x           ; screen column
    sec
    sbc     scrollOffset
    and     #LEVEL_WIDTH-1
    cmp     #40
    bcc     onScreen
    eor     #$FF                ; left edge off screen: columns cut off on
    adc     #LEVEL_WIDTH        ;   the left = 128 - column (carry set)
    cmp     spriteW,x
    bcc     :+
    rts                         ; all of it off screen
:
    sta     spriteClip
    lda     spriteW,x
    sec
    sbc     spriteClip
    sta     spriteCols
    lda     #0
    sta     spriteCol
    beq     common              ; (always)
onScreen:
    sta     spriteCol
    lda     #0
    sta     spriteClip
    lda     #40                 ; columns: spriteW, cut at the right edge
    sec
    sbc     spriteCol
    cmp     spriteW,x
    bcc     :+
    lda     spriteW,x
:
    sta     spriteCols
common:
    lda     spriteY,x
    sta     spriteRow
    lda     spriteSrcX,x
    clc
    adc     spriteClip
    sta     spriteSrcCol
    lda     spriteSrcY,x
    sta     spriteSrcRow
    lda     spriteH,x
    lsr
    sta     spriteRows          ; source byte rows
    lda     spriteArtHi,x       ; art of its own?
    sta     spriteArtPage
    beq     transparent         ; no: in the background
    lda     spriteArtStride,x
    sta     spriteStride
    lda     spriteArtLo,x       ; mapPtr = art + column + byte row * stride
    clc
    adc     spriteSrcCol
    sta     mapPtr0
    lda     spriteArtHi,x
    adc     #0
    sta     mapPtr1
    lda     spriteSrcRow
    lsr
    tay
    beq     transparent
rowSkip:
    lda     mapPtr0
    clc
    adc     spriteStride
    sta     mapPtr0
    bcc     :+
    inc     mapPtr1
:
    dey
    bne     rowSkip
transparent:
    lda     levelBgColor        ; transparent as the top / bottom nibble
    sta     spriteBgTop
    asl
    asl
    asl
    asl
    sta     spriteBgBottom

rowLoop:
    lda     spriteArtPage
    bne     haveRow             ; own art: mapPtr already on the row
    ldy     spriteSrcRow        ; source byte row -> mapPtr
    jsr     setMapPtr
    lda     mapPtr0
    clc
    adc     spriteSrcCol
    sta     mapPtr0
haveRow:
    lda     spriteRow
    lsr                         ; A = text row, carry = odd row
    bcs     odd
    jsr     spriteLine          ; even: one screen byte per source byte
    bcs     nextRow
    jsr     spriteEven
    jmp     nextRow
odd:                            ; odd: the top pixels go to the bottom of
    jsr     spriteLine          ;   this text row...
    bcs     :+
    jsr     spriteOddTop
:
    lda     spriteRow           ; ...the bottom pixels to the top of the next
    lsr
    clc
    adc     #1
    jsr     spriteLine
    bcs     nextRow
    jsr     spriteOddBottom
nextRow:
    lda     spriteArtPage
    beq     :+
    lda     mapPtr0             ; own art: next byte row
    clc
    adc     spriteStride
    sta     mapPtr0
    bcc     :+
    inc     mapPtr1
:
    inc     spriteSrcRow        ; next byte row = 2 pixel rows
    inc     spriteSrcRow
    inc     spriteRow
    inc     spriteRow
    dec     spriteRows
    bne     rowLoop
    rts

.endproc

; drawSprite rows: source bytes at mapPtr, screen bytes at screenPtr,
; spriteCols of them. Even row: both nibbles in place
.proc   spriteEven
    ldy     spriteCols
    dey
loop:
    lda     (mapPtr0),y
    sta     spriteByte
    and     #$0F                ; top pixel
    cmp     spriteBgTop
    beq     bottom
    sta     spriteNibble
    lda     (screenPtr0),y
    and     #$F0
    ora     spriteNibble
    sta     (screenPtr0),y
bottom:
    lda     spriteByte          ; bottom pixel
    and     #$F0
    cmp     spriteBgBottom
    beq     next
    sta     spriteNibble
    lda     (screenPtr0),y
    and     #$0F
    ora     spriteNibble
    sta     (screenPtr0),y
next:
    dey
    bpl     loop
    rts
.endproc

; Odd row, first text row: the source's top pixels as bottom pixels
.proc   spriteOddTop
    ldy     spriteCols
    dey
loop:
    lda     (mapPtr0),y
    and     #$0F
    cmp     spriteBgTop
    beq     next
    asl
    asl
    asl
    asl
    sta     spriteNibble
    lda     (screenPtr0),y
    and     #$0F
    ora     spriteNibble
    sta     (screenPtr0),y
next:
    dey
    bpl     loop
    rts
.endproc

; Odd row, next text row: the source's bottom pixels as top pixels
.proc   spriteOddBottom
    ldy     spriteCols
    dey
loop:
    lda     (mapPtr0),y
    and     #$F0
    cmp     spriteBgBottom
    beq     next
    lsr
    lsr
    lsr
    lsr
    sta     spriteNibble
    lda     (screenPtr0),y
    and     #$F0
    ora     spriteNibble
    sta     (screenPtr0),y
next:
    dey
    bpl     loop
    rts
.endproc

; screenPtr = text row A on the page being drawn, at column spriteCol.
; Carry set (nothing set) if the row is below the screen. Clobbers X
.proc   spriteLine
    cmp     #24
    bcs     done
    tax
    lda     lineOffset,x        ; (offset + column < $100: no carry)
    clc
    adc     spriteCol
    sta     screenPtr0
    lda     linePage,x
    clc
    adc     screenPage
    sta     screenPtr1
    clc
done:
    rts
.endproc

;-----------------------------------------------------------------------------
; Regions
;
; setRegion: watch region slot X (0..REGION_COUNT-1) using the rectangle
; Y (REGION_*: regionDefLeft/Right/Top/Bottom, inclusive, no wrapping past
; column 127). checkRegions (every tick) posts EVT_REGION (X = slot) when
; the player enters it, once until they leave. clearRegion: stop watching
; slot X. startLevel clears them all. Nothing is checked while the player
; is inactive.
;-----------------------------------------------------------------------------

.proc   setRegion
    lda     regionDefLeft,y
    sta     regionLeft,x
    lda     regionDefRight,y
    sta     regionRight,x
    lda     regionDefTop,y
    sta     regionTop,x
    lda     regionDefBottom,y
    sta     regionBottom,x
    lda     #0
    sta     regionInside,x
    lda     #1
    sta     regionOn,x
    rts
.endproc

.proc   clearRegion
    lda     #0
    sta     regionOn,x
    rts
.endproc

.proc   checkRegions

    bit     playerActive
    bpl     done                ; dead / fell off
    ldx     #REGION_COUNT-1
loop:
    lda     regionOn,x
    beq     next
    lda     playerXHi           ; left <= x <= right?
    cmp     regionLeft,x
    bcc     outside
    lda     regionRight,x
    cmp     playerXHi
    bcc     outside
    lda     playerYHi           ; top <= y <= bottom?
    cmp     regionTop,x
    bcc     outside
    lda     regionBottom,x
    cmp     playerYHi
    bcc     outside
    lda     regionInside,x
    bne     next                ; already inside
    inc     regionInside,x
    stx     regionIndex
    lda     #EVT_REGION
    jsr     postEvent           ; X = slot
    ldx     regionIndex
    jmp     next
outside:
    lda     #0
    sta     regionInside,x
next:
    dex
    bpl     loop
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; copyRect
;
; Copy art rectangle X (RECT_*) onto the background: rectWidth bytes per
; text row from rectSrc (imageConvert.py --rect data: one byte = 2 rows,
; low nibble on top) to column rectX (wrapping), starting at
; pixel row rectY for rectHeight pixel rows. rectY and rectHeight must be
; even (whole bytes), rectWidth <= 128. The change is permanent until the
; level restarts, and it is solid like any background.
; ~16 cycles a byte when the rectangle doesn't wrap past column 127
; (e.g. 364 bytes ~6K cycles), ~48 a byte when it does.
; Uses screenPtr0/1 (source; free outside drawing) and mapPtr0/1
; Clobbers A, X, Y
;-----------------------------------------------------------------------------

.proc   copyRect

    lda     rectSrcLo,x
    sta     screenPtr0
    lda     rectSrcHi,x
    sta     screenPtr1
    lda     rectX,x
    sta     rectCol
    lda     rectWidth,x
    sta     rectW
    lda     rectHeight,x
    lsr                         ; text rows
    sta     rectRows
    lda     rectY,x
    sta     rectRow

rowLoop:
    ldy     rectRow
    jsr     setMapPtr           ; mapPtr = text row holding rectRow
    lda     rectCol             ; does the row wrap past column 127?
    clc
    adc     rectW
    cmp     #LEVEL_WIDTH+1
    bcs     slowRow

    ; Fast: no wrap, so source and destination share the index
    ; (~16 cycles a byte). mapPtr0 is $00 or $80, + column <= $FF
    lda     mapPtr0
    clc
    adc     rectCol
    sta     mapPtr0
    ldy     rectW
    dey
fastLoop:
    lda     (screenPtr0),y
    sta     (mapPtr0),y
    dey
    bpl     fastLoop            ; (rectW <= 128)
    jmp     nextRow

    ; Slow: wraps, so the destination column is masked per byte
slowRow:
    lda     #0
    sta     rectI
byteLoop:
    ldy     rectI
    lda     (screenPtr0),y
    tax
    tya
    clc
    adc     rectCol
    and     #LEVEL_WIDTH-1
    tay
    txa
    sta     (mapPtr0),y
    inc     rectI
    lda     rectI
    cmp     rectW
    bcc     byteLoop

nextRow:
    lda     screenPtr0          ; next source row
    clc
    adc     rectW
    sta     screenPtr0
    bcc     :+
    inc     screenPtr1
:
    inc     rectRow             ; next text row = 2 pixel rows
    inc     rectRow
    dec     rectRows
    bne     rowLoop
    rts

.endproc

;-----------------------------------------------------------------------------
; copyArea
;
; Copy part of the background onto another part of it (e.g. art kept off
; screen on a locked level): areaW columns from (areaSrcX, areaSrcY) to
; (areaDstX, areaDstY), areaH pixel rows. Rows and height even (whole
; bytes); neither area may wrap past column 127. ~16 cycles a byte.
; Uses screenPtr0/1 (source; free outside drawing) and mapPtr0/1
; Clobbers A, Y, areaSrcY, areaDstY
;-----------------------------------------------------------------------------

.proc   copyArea

    lda     areaH
    lsr                         ; byte rows
    sta     rectRows
rowLoop:
    ldy     areaSrcY            ; source row pointer -> screenPtr
    jsr     setMapPtr
    lda     mapPtr0             ; $00 or $80, + column <= $FF
    clc
    adc     areaSrcX
    sta     screenPtr0
    lda     mapPtr1
    sta     screenPtr1
    ldy     areaDstY            ; destination row pointer -> mapPtr
    jsr     setMapPtr
    lda     mapPtr0
    clc
    adc     areaDstX
    sta     mapPtr0

    ldy     areaW
    dey
byteLoop:
    lda     (screenPtr0),y
    sta     (mapPtr0),y
    dey
    bpl     byteLoop

    inc     areaSrcY            ; next byte row = 2 pixel rows
    inc     areaSrcY
    inc     areaDstY
    inc     areaDstY
    dec     rectRows
    bne     rowLoop
    rts

.endproc

;-----------------------------------------------------------------------------
; shiftAreaDown
;
; Move the background rectangle areaW columns x areaH pixel rows at
; (areaDstX, areaDstY) down 2 rows (a byte row): its bottom 2 rows are
; lost, its top 2 become levelBgColor (e.g. a boss sinking into lava).
; Row and height even (whole bytes), areaH >= 2, no wrap past column 127.
; ~16 cycles a byte. Uses screenPtr0/1 (source) and mapPtr0/1
; Clobbers A, Y
;-----------------------------------------------------------------------------

.proc   shiftAreaDown

    lda     areaH
    lsr
    sta     rectRows
    dec     rectRows            ; byte rows to move down
    lda     areaDstY            ; start at the bottom byte row
    clc
    adc     areaH
    sec
    sbc     #2
    sta     shiftRow
    lda     rectRows
    beq     clear
rowLoop:
    lda     shiftRow            ; source: the byte row above -> screenPtr
    sec
    sbc     #2
    tay
    jsr     setMapPtr
    lda     mapPtr0
    clc
    adc     areaDstX
    sta     screenPtr0
    lda     mapPtr1
    sta     screenPtr1
    ldy     shiftRow            ; destination -> mapPtr
    jsr     setMapPtr
    lda     mapPtr0
    clc
    adc     areaDstX
    sta     mapPtr0

    ldy     areaW
    dey
byteLoop:
    lda     (screenPtr0),y
    sta     (mapPtr0),y
    dey
    bpl     byteLoop

    dec     shiftRow            ; up a byte row
    dec     shiftRow
    dec     rectRows
    bne     rowLoop

clear:                          ; top byte row (shiftRow = areaDstY now)
    ldy     shiftRow
    jsr     setMapPtr
    lda     mapPtr0
    clc
    adc     areaDstX
    sta     mapPtr0
    lda     levelBgColor        ; both pixels the background color
    asl
    asl
    asl
    asl
    ora     levelBgColor
    ldy     areaW
    dey
fill:
    sta     (mapPtr0),y
    dey
    bpl     fill
    rts

.endproc

;-----------------------------------------------------------------------------
; swapColorRect
;
; For event handlers (e.g. a ghost ledge: a switch turns the shadow color
; into a solid color for a while, then back): every pixel of color A in
; the rectangle swapW columns x swapH pixel rows at (swapX, swapY) becomes
; color X. Any row and height (works on pixels, not bytes); columns wrap
; at LEVEL_WIDTH; rows must stay within the playfield (0..47), and
; swapW, swapH >= 1. Objects aren't changed, so keep moving objects out
; of the rectangle. ~45 cycles a pixel (a 10 x 1 ledge ~500 cycles).
; Returns carry set if the player is active and now inside a solid pixel
; (e.g. shadow turned solid on them), so the handler can deal with it.
; Uses mapPtr0/1. Clobbers A, X, Y
;-----------------------------------------------------------------------------

.proc   swapColorRect

    sta     swapFromTop         ; colors as top (low nibble) pixel...
    stx     swapToTop
    asl
    asl
    asl
    asl
    sta     swapFromBottom      ; ...and as bottom (high nibble) pixel
    txa
    asl
    asl
    asl
    asl
    sta     swapToBottom

    lda     swapY
    sta     swapRow
    lda     swapH
    sta     swapRows
rowLoop:
    ldy     swapRow
    jsr     setMapPtr
    ldx     swapX
    lda     swapW
    sta     swapCols
    lda     swapRow
    lsr                         ; carry = odd row = bottom pixel
    bcs     bottomLoop

topLoop:
    txa
    and     #LEVEL_WIDTH-1      ; wrap around the level
    tay
    lda     (mapPtr0),y
    and     #$0F
    cmp     swapFromTop
    bne     topNext
    lda     (mapPtr0),y
    and     #$F0                ; keep bottom pixel
    ora     swapToTop
    sta     (mapPtr0),y
topNext:
    inx
    dec     swapCols
    bne     topLoop
    beq     nextRow             ; always

bottomLoop:
    txa
    and     #LEVEL_WIDTH-1
    tay
    lda     (mapPtr0),y
    and     #$F0
    cmp     swapFromBottom
    bne     bottomNext
    lda     (mapPtr0),y
    and     #$0F                ; keep top pixel
    ora     swapToBottom
    sta     (mapPtr0),y
bottomNext:
    inx
    dec     swapCols
    bne     bottomLoop

nextRow:
    inc     swapRow
    dec     swapRows
    bne     rowLoop

    clc                         ; player inside something solid now?
    bit     playerActive
    bpl     done                ; inactive: no
    ldx     playerXHi
    ldy     playerYHi
    jmp     isSolid             ; tail call: carry = solid
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; Friends
;
; Nibble's friends are actors 0..friendCount-1 with a state (FRIEND_*).
; addFriend (X = column, Y = standing row, A = color) adds one, hopping;
; it returns X = its index. A handler calls updateFriends every
; FRIEND_TICKS (on its own timer); it returns A = friends not gone (Z set
; when none are left, so the timer can stop). States:
;   FRIEND_HOP    rest a random time, hop a random height (hopProfile),
;                 SND_HOP on takeoff if on screen. Once friendStopHops
;                 bit 7 is set they stand as soon as they're on the ground
;   FRIEND_STAND  stay put
;   FRIEND_FALL   drop a row a step; hidden (gone) below the playfield
;   FRIEND_CHEER  hop cheerProfile from friendHopPos = 0 (3 quick hops),
;                 then FRIEND_RUN
;   FRIEND_RUN    a column right a step; hidden (gone) once off screen
;   FRIEND_GONE   hidden, done
; startLevel clears them (friendCount = 0, friendStopHops = 0).
;-----------------------------------------------------------------------------

FRIEND_TICKS        = 2         ; ticks per friend step
HOP_WAIT_MIN        = 4         ; friend steps resting between hops: MIN +
HOP_WAIT_RANDOM     = $1F       ;   (random & RANDOM), 8..70 ticks
.assert HOP_WAIT_MIN >= 1, error, "HOP_WAIT_MIN must be at least 1"

; Each world's friend color (the same friend on the title, warp and boss;
; need not match the world)
FRIEND_GREEN_WORLD  = $E        ; aqua
FRIEND_BLUE_WORLD   = $9        ; orange
FRIEND_PURPLE_WORLD = $B        ; pink
FRIEND_YELLOW_WORLD = $7        ; light blue

FRIEND_HOP          = 0         ; friendState values
FRIEND_STAND        = 1
FRIEND_FALL         = 2
FRIEND_GONE         = 3
FRIEND_CHEER        = 4
FRIEND_RUN          = 5

.proc   addFriend
    pha
    txa
    ldx     friendCount
    sta     actorX,x
    tya
    sta     actorY,x
    sta     friendBaseY,x
    pla
    sta     actorColor,x
    lda     #FRIEND_HOP
    sta     friendState,x
    jsr     restFriend
    inc     friendCount
    rts
.endproc

.proc   updateFriends

    lda     #0
    sta     friendActive
    ldx     friendCount
    beq     done                ; none
    dex
loop:
    lda     friendState,x
    cmp     #FRIEND_GONE
    beq     next
    inc     friendActive
    cmp     #FRIEND_HOP
    bne     :+
    jsr     hopFriend
    jmp     next
:
    cmp     #FRIEND_FALL
    bne     :+
    jsr     fallFriend
    jmp     next
:
    cmp     #FRIEND_CHEER
    bne     :+
    jsr     cheerFriend
    jmp     next
:
    cmp     #FRIEND_RUN
    bne     next                ; standing
    jsr     runFriend
next:
    dex
    bpl     loop
done:
    lda     friendActive
    rts

.endproc

; FRIEND_HOP friend X: count down its rest, then start a hop of random
; height, or follow its hop until it lands and rests again. Preserves X
.proc   hopFriend

    lda     friendHopPos,x
    bmi     resting
    tay                         ; in a hop
    lda     hopProfile,y
    bne     inAir
    lda     friendBaseY,x       ; landed (0): rest again
    sta     actorY,x
    jsr     restFriend
    bit     friendStopHops
    bpl     done
stand:
    lda     #FRIEND_STAND       ; told to stop: stay put
    sta     friendState,x
    rts
inAir:
    eor     #$FF                ; actorY = standing row - height
    sec
    adc     friendBaseY,x
    sta     actorY,x
    inc     friendHopPos,x
    rts
resting:
    bit     friendStopHops
    bmi     stand               ; resting: stop now
    dec     friendHopWait,x
    bne     done
    jsr     random              ; rested: hop, random height
    and     #3
    tay
    lda     hopStart,y
    sta     friendHopPos,x
    jmp     hopChirp            ; tail call
done:
    rts

.endproc

; FRIEND_CHEER friend X: next cheerProfile entry (bit 7 = chirp, $FF =
; done: start running). Preserves X
.proc   cheerFriend

    ldy     friendHopPos,x
    lda     cheerProfile,y
    cmp     #$FF
    bne     hop
    lda     #FRIEND_RUN         ; cheered: run off
    sta     friendState,x
    lda     friendBaseY,x
    sta     actorY,x
    rts
hop:
    inc     friendHopPos,x
    sta     friendTemp
    and     #$7F                ; height
    eor     #$FF                ; actorY = standing row - height
    sec
    adc     friendBaseY,x
    sta     actorY,x
    bit     friendTemp
    bpl     done
    jmp     hopChirp            ; tail call
done:
    rts

.endproc

; FRIEND_RUN friend X: a column to the right; once off screen it is
; hidden and gone. Preserves X
.proc   runFriend
    inc     actorX,x
    lda     actorX,x
    sec
    sbc     scrollOffset
    and     #LEVEL_WIDTH-1
    cmp     #40
    bcc     done                ; still on screen
    lda     #ACTOR_HIDDEN
    sta     actorColor,x
    lda     #FRIEND_GONE
    sta     friendState,x
done:
    rts
.endproc

; FRIEND_FALL friend X drops a row; below the playfield it is hidden and
; gone. Preserves X
.proc   fallFriend
    inc     actorY,x
    lda     actorY,x
    cmp     #PLAYFIELD_HEIGHT
    bcc     done
    lda     #ACTOR_HIDDEN       ; fell out of sight
    sta     actorColor,x
    lda     #FRIEND_GONE
    sta     friendState,x
done:
    rts
.endproc

; Friend X rests (not hopping) for HOP_WAIT_MIN + (random &
; HOP_WAIT_RANDOM) friend steps. Preserves X
.proc   restFriend
    lda     #$FF                ; not in a hop
    sta     friendHopPos,x
    jsr     random
    and     #HOP_WAIT_RANDOM
    clc
    adc     #HOP_WAIT_MIN
    sta     friendHopWait,x
    rts
.endproc

; SND_HOP for friend X if it is on screen (only if nothing else is
; playing, so it never cuts off a tune). Preserves X
.proc   hopChirp
    lda     actorX,x
    sec
    sbc     scrollOffset
    and     #LEVEL_WIDTH-1
    cmp     #40
    bcs     done
    stx     friendIndex
    lda     #SND_HOP
    jsr     playSoundIfIdle
    ldx     friendIndex
done:
    rts
.endproc

;-----------------------------------------------------------------------------
; titleEvents
;
; Event handler for level 0 (title page). Each time it starts (at boot
; and after the last level):
;   - play TUNE_TITLE (the controls stay live)
;   - Nibble's friends (addFriend) hop in place just off the first screen
;     (TITLE_FRIEND_TIMER, every FRIEND_TICKS)
;   - when the player enters REGION_TITLE: lock the controls, the friends
;     land, the camera pans to the hole (TITLE_CAMERA_X), then
;     (TITLE_SCRIPT_TIMER) the earth opens in TITLE_FRAMES art frames
;     (copyRect, a note each), then the friends fall in one by one, left
;     to right (a note each). When the last one is gone the controls
;     unlock and the camera pans back to the player, who can jump in
;     after them (falling off the bottom goes to level 1 as usual).
; Positions, colors, art and timing are in the title* tables.
;-----------------------------------------------------------------------------

TITLE_FRIEND_TIMER  = 1         ; timers (0 is the tune)
TITLE_SCRIPT_TIMER  = 2
TITLE_REGION        = 0         ; region slot
TITLE_CAMERA_X     = 66        ; left column the camera pans to: shows
                                ; 66..105, the hole (73..98) in the middle
TITLE_FIRST_DELAY   = 120       ; ticks (2 sec) of hopping from the pan
                                ; arriving to the first frame
TITLE_DROP_TICKS    = 12        ; ticks between friends falling in
TITLE_NOTE_TICKS    = 10        ; length of each falling friend's note
                                ; (earth frame notes: titleFrameNote)

.proc   titleEvents

    cmp     #EVT_LEVEL_START
    bne     notStart
    jmp     titleInit           ; tail call
notStart:
    cmp     #EVT_TIMER
    bne     notTimer
    cpx     #TITLE_FRIEND_TIMER
    bne     :+
    jmp     titleFriendStep     ; tail call
:
    cpx     #TITLE_SCRIPT_TIMER
    bne     default             ; (timer 0: the tune, A = EVT_TIMER)
    jmp     titleScriptStep     ; tail call
notTimer:
    cmp     #EVT_CAMERA_DONE
    bne     notCamera
    jmp     titleCameraDone     ; tail call
notCamera:
    cmp     #EVT_REGION
    bne     default
    cpx     #TITLE_REGION
    bne     default
    jmp     titleStartScene     ; tail call
default:
    jmp     defaultEventHandler ; tail call

.endproc

; Level start: tune, friends hopping, watch the region
.proc   titleInit

    lda     #TUNE_TITLE
    jsr     playTune
    lda     #0
    sta     titleIndex
loop:
    ldy     titleIndex          ; friend titleIndex: hopping
    lda     titleFriendColor,y
    pha
    ldx     titleFriendX,y
    lda     titleFriendY,y
    tay
    pla
    jsr     addFriend
    inc     titleIndex
    lda     titleIndex
    cmp     #TITLE_FRIENDS
    bcc     loop
    ldx     #TITLE_REGION
    ldy     #REGION_TITLE
    jsr     setRegion
    lda     #FRIEND_TICKS
    ldx     #TITLE_FRIEND_TIMER
    ldy     #0
    jmp     startTimer          ; tail call

.endproc

; TITLE_FRIEND_TIMER: move the friends. When the last one has fallen in,
; unlock the controls and pan back to the player (the timer stops)
.proc   titleFriendStep

    jsr     updateFriends
    beq     allGone
    lda     #FRIEND_TICKS
    ldx     #TITLE_FRIEND_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
allGone:
    jsr     unlockInput         ; the player's turn
    jmp     returnCamera        ; and back to him (tail call)

.endproc

; REGION_TITLE entered: lock the controls and pan to the hole (once per
; level start). The friends keep hopping
.proc   titleStartScene

    jsr     lockInput
    ldx     #TITLE_REGION
    jsr     clearRegion
    lda     #TITLE_CAMERA_X     ; show the hole; the scene starts when the
    jmp     panCamera           ; camera gets there (tail call)

.endproc

; EVT_CAMERA_DONE: the pan reached the hole: start the scene steps after
; TITLE_FIRST_DELAY of watching the friends hop
.proc   titleCameraDone

    cpx     #CAMERA_PAN
    bne     done                ; (back on the player: nothing to do)
    lda     #0
    sta     titleStep
    lda     #TITLE_FIRST_DELAY
    ldx     #TITLE_SCRIPT_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
done:
    rts

.endproc

; TITLE_SCRIPT_TIMER: steps 0..TITLE_FRAMES-1 draw the earth frames, then
; one step per friend starts it falling (left to right)
.proc   titleScriptStep

    ldx     titleStep
    inc     titleStep
    cpx     #TITLE_FRAMES
    bcs     drop
    lda     #$80                ; the earth moves: the friends stop hopping
    sta     friendStopHops      ; (once they land)
    stx     titleIndex          ; earth frame
    lda     titleFrameRect,x
    tax
    jsr     copyRect
    ldy     titleIndex
    ldx     titleFrameNote,y
    lda     titleFramePitch,y
    jsr     playNote
    ldy     titleIndex
    lda     titleFrameDelay,y
    bne     restart             ; always (delays are > 0)

drop:
    txa                         ; friend = step - TITLE_FRAMES
    sec
    sbc     #TITLE_FRAMES
    cmp     #TITLE_FRIENDS
    bcs     done                ; all dropped: scene over
    tax
    lda     #FRIEND_FALL
    sta     friendState,x
    lda     titleDropPitch,x
    ldx     #TITLE_NOTE_TICKS
    jsr     playNote
    lda     #TITLE_DROP_TICKS
restart:
    ldx     #TITLE_SCRIPT_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; boss1Events
;
; Event handler for boss1:
;   - intro: the controls lock; after BOSS_RISE_DELAY the slime boss rises
;     out of the ooze, BOSS_BYTE_ROWS steps of BOSS_RISE_TICKS, each
;     showing 2 more of his rows (copyArea from the copy of him kept
;     BOSS_SRC_X - BOSS_X columns to the right, off the locked screen),
;     standing on the ooze at BOSS_FLOOR, with a bubble each step. After
;     BOSS_SONG_DELAY, TUNE_BOSS plays, and the controls unlock when it
;     ends. (The drips wait while the controls are locked.)
;   - a friend is caged at BOSS_FRIEND_X/Y: he stands still during the
;     intro, then hops (BOSS_FRIEND_TIMER) once the controls unlock
;   - two switches, pressed in turn (bossSwitchOrder: right, left, right),
;     so the player crosses under the drips 4 times (the last one to the
;     exit). The switch to press is aqua, the other gray
;     (bossLightSwitches); the gray one does nothing (no flash). Each
;     press makes where the player is the respawn point (no dying to get
;     across: he has to ride the platform) and hurts the boss: he sinks
;     2 rows (bossLower; the final sink goes on from there) and his face
;     shows the hurt (squinting) copy for a second, or with
;     BOSS_HURT_FLASH flashes between it and the normal one (bossFace,
;     BOSS_HURT_SWAPS of BOSS_HURT_TICKS, ~1 s), with a bubble.
;   - the last press opens the cage and the way out (medium blue ->
;     background). Outro (controls locked throughout, the drips removed
;     for good so the way back is easy): the friend lands; after the
;     flash (ending hurt) the boss sinks back into the ooze (the rise in
;     reverse, from the hurt copy, bubbling); BOSS_OUTRO_DELAY;
;     TUNE_TITLE (happy); BOSS_OUTRO_DELAY; the friend hops 3 times and
;     runs off to the right; then the controls unlock
; bossPhase says what BOSS_TIMER does next; the end of TUNE_BOSS (intro)
; unlocks, the end of TUNE_TITLE (outro) leads to the cheer.
;-----------------------------------------------------------------------------

BOSS_PHASE_INTRO    = 0         ; bossPhase: rising, intro tune
BOSS_PHASE_SINK     = 1         ; switch pressed: sinking
BOSS_PHASE_SONG     = 2         ; sunk: pause, then the title tune
BOSS_PHASE_CHEER    = 3         ; tune over: pause, the friend cheers, runs
BOSS_PHASE_HURT     = 4         ; a switch pressed: his face flashing

BOSS_TIMER          = 1         ; timer for the boss steps (0 is the tune)
BOSS_FRIEND_TIMER   = 2         ; friend steps
BOSS_FRIEND_X       = 36        ; the caged friend (aqua), standing row
BOSS_FRIEND_Y       = 30
BOSS_FRIEND_COLOR   = FRIEND_GREEN_WORLD
BOSS_FRIEND         = 0         ; his friend index
BOSS_OUTRO_DELAY    = 60        ; ticks (1 sec) sunk -> tune, tune -> cheer
BOSS_PLUG_X         = 39        ; medium blue pixel in the right wall the
BOSS_PLUG_Y         = 30        ; switch removes (the friend's way out),
BOSS_PLUG_COLOR     = 8         ; plugged with brown once he's gone
BOSS_CAGE_COLOR     = 6         ; medium blue: cleared by the switch in two
BOSS_CAGE_X         = 34        ;   rectangles (all of it in the level):
BOSS_CAGE_Y         = 26        ;   the cage and its wall gap, columns
BOSS_CAGE_W         = 6         ;   34..39, rows 26..30
BOSS_CAGE_H         = 5
BOSS_EXIT_X         = 1         ;   and the player's way out on the left,
BOSS_EXIT_Y         = 12        ;   columns 1..3, rows 12..47
BOSS_EXIT_W         = 3
BOSS_EXIT_H         = 36
BOSS_X              = 6         ; boss area: left column (on screen)
BOSS_SRC_X          = BOSS_X + 64   ; the copy of him (off screen)
BOSS_HURT_SRC_X     = BOSS_X + 92   ; the hurt (squinting) copy, 98..124
BOSS_FACE_X         = 11        ; where the copies differ (bossFace):
BOSS_FACE_Y         = 20        ;   columns 11..27, rows 20..27 (whole
BOSS_FACE_W         = 17        ;   bytes) on screen
BOSS_FACE_H         = 8
BOSS_HURT_FLASH     = 0         ; 1: his face flashes hurt/normal on a
                                ;   press; 0: it stays hurt for a second
.if BOSS_HURT_FLASH
BOSS_HURT_SWAPS     = 7         ; face changes per press (odd: ends hurt)
BOSS_HURT_TICKS     = 8         ;   ticks apart (~1 s in all)
.else
BOSS_HURT_SWAPS     = 1         ; hurt only...
BOSS_HURT_TICKS     = 60        ;   for 1 s
.endif
.assert BOSS_HURT_SWAPS & 1, error, "BOSS_HURT_SWAPS must be odd (the last press sinks him hurt)"
BOSS_PRESSES        = 3         ; switch presses to beat him
BOSS_WIDTH          = 27        ; columns 6..32
.assert BOSS_HURT_SRC_X + BOSS_WIDTH <= LEVEL_WIDTH, error, "hurt copy past column 127"
BOSS_TOP            = 16        ; top row of the boss (rows BOSS_TOP-2 and
                                ; -1 of the copy must be blank: sinking
                                ; copies them in to erase)
BOSS_BYTE_ROWS      = 10        ; rows 16..35
BOSS_FLOOR          = BOSS_TOP + BOSS_BYTE_ROWS * 2     ; ooze top row: 36
BOSS_RISE_DELAY     = 60        ; ticks from the level start to rising
BOSS_RISE_TICKS     = 6         ; ticks per step (2 rows), 1 sec in all
BOSS_SONG_DELAY     = 90        ; ticks (1.5 sec) from risen to TUNE_BOSS
BUBBLE_PITCH        = 120       ; each step's bubble starts at pitch
BUBBLE_RANDOM       = $3F       ;   BUBBLE_PITCH + (random & RANDOM)
.assert BUBBLE_PITCH + BUBBLE_RANDOM <= 200, error, "bubble pitch too low (VBL latency)"

.proc   boss1Events

    cmp     #EVT_LEVEL_START
    bne     notStart
    jsr     lockInput
    lda     #0
    sta     bossRiseStep
    sta     bossPhase           ; BOSS_PHASE_INTRO
    sta     bossPresses
    lda     #BOSS_SRC_X         ; rise (and sink) from the normal copy
    sta     bossSrcX
    jsr     bossLightSwitches   ; the first switch aqua, the other gray
    ldx     #BOSS_FRIEND_X      ; the caged friend, standing still for now
    ldy     #BOSS_FRIEND_Y
    lda     #BOSS_FRIEND_COLOR
    jsr     addFriend
    lda     #FRIEND_STAND
    sta     friendState,x
    lda     #BOSS_RISE_DELAY
    ldx     #BOSS_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
notStart:
    cmp     #EVT_TIMER
    bne     notTimer
    cpx     #BOSS_TIMER
    bne     :+
    jmp     bossStep            ; tail call
:
    cpx     #BOSS_FRIEND_TIMER
    bne     default             ; (timer 0: tunes, A = EVT_TIMER)
    jmp     bossFriendStep      ; tail call
notTimer:
    cmp     #EVT_TUNE_END
    bne     notTuneEnd
    cpx     #TUNE_TITLE
    beq     outroTune           ; (the happy tune only plays in the outro)
    cpx     #TUNE_BOSS
    bne     default
    jsr     unlockInput         ; intro over: the friend starts hopping
    ldx     #BOSS_FRIEND
    lda     #FRIEND_HOP
    sta     friendState,x
    jmp     bossFriendStep      ; tail call (starts the timer)
outroTune:
    lda     #BOSS_PHASE_CHEER   ; outro tune over: pause, then cheer
    sta     bossPhase
    lda     #BOSS_OUTRO_DELAY
    ldx     #BOSS_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
notTuneEnd:
    cmp     #EVT_SWITCH
    bne     default
    jmp     bossSwitch          ; tail call
default:
    jmp     defaultEventHandler ; tail call

.endproc

; BOSS_FRIEND_TIMER: move the friend until he is gone (ran off: plug the
; hole in the right wall he left by, so the player can't follow him off
; screen, and the outro is over: the green world is beaten, unlock the
; controls)
.proc   bossFriendStep
    jsr     updateFriends
    beq     gone
    lda     #FRIEND_TICKS
    ldx     #BOSS_FRIEND_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
gone:
    lda     bossesDefeated      ; beaten: the warp's green hole fills in
    ora     #DEFEATED_GREEN
    sta     bossesDefeated
    ldx     #BOSS_PLUG_X
    ldy     #BOSS_PLUG_Y
    lda     #BOSS_PLUG_COLOR
    jsr     setPixel
    jmp     unlockInput         ; tail call
.endproc

; BOSS_TIMER: the next step of the current bossPhase
.proc   bossStep
    lda     bossPhase
    bne     :+
    jmp     bossRise            ; intro (tail call)
:
    cmp     #BOSS_PHASE_SINK
    bne     :+
    jmp     bossSink            ; tail call
:
    cmp     #BOSS_PHASE_HURT
    bne     :+
    jmp     bossHurtStep        ; tail call
:
    cmp     #BOSS_PHASE_SONG
    bne     cheer
    lda     #TUNE_TITLE         ; sunk and waited: the happy title tune
    jmp     playTune            ; tail call
cheer:
    ldx     #BOSS_FRIEND        ; tune over and waited: cheer, run off
    lda     #FRIEND_CHEER
    sta     friendState,x
    lda     #0
    sta     friendHopPos,x
    rts
.endproc

; EVT_SWITCH (X = switch): only the lit switch (bossSwitchOrder) counts,
; and only between the intro and the outro (not while his face flashes).
; It flashes, makes where the player is the respawn point, lights the
; next switch and hurts him (bossHurtStep). The last press also locks the
; controls for the outro, opens the cage and the way out (medium blue ->
; background in the two rectangles), removes the drips, the friend lands;
; he sinks once the hurt flash is over
.proc   bossSwitch
    lda     bossPhase
    cmp     #BOSS_PHASE_INTRO
    beq     :+
    rts                         ; flashing or outro: ignored
:
    lda     objX,x
    ldy     bossPresses
    cmp     bossSwitchOrder,y
    beq     :+
    rts                         ; not the lit switch (no flash)
:
    jsr     pressSwitch         ; flash (the bubble below replaces the click)
    lda     playerXHi           ; respawn here from now on
    sta     playerStartX
    lda     playerYHi
    sta     playerStartY
    inc     bossPresses
    jsr     bossLightSwitches
    lda     #BOSS_PHASE_HURT    ; ouch: hurt from now on (his face goes
    sta     bossPhase           ;   back to normal with bossFace), 2 rows
    lda     #BOSS_HURT_SWAPS    ;   lower, bubbling
    sta     bossHurtSteps
    lda     #BOSS_HURT_SRC_X
    sta     bossSrcX
    jsr     bossLower
    lda     bossPresses
    cmp     #BOSS_PRESSES
    bcc     timer

    lda     #BOSS_CAGE_X        ; the last press: outro
    sta     swapX
    lda     #BOSS_CAGE_Y
    sta     swapY
    lda     #BOSS_CAGE_W
    sta     swapW
    lda     #BOSS_CAGE_H
    sta     swapH
    lda     #BOSS_CAGE_COLOR
    ldx     levelBgColor
    jsr     swapColorRect       ; (to background: can't trap the player)
    lda     #BOSS_EXIT_X        ; the way out on the left
    sta     swapX
    lda     #BOSS_EXIT_Y
    sta     swapY
    lda     #BOSS_EXIT_W
    sta     swapW
    lda     #BOSS_EXIT_H
    sta     swapH
    lda     #BOSS_CAGE_COLOR
    ldx     levelBgColor
    jsr     swapColorRect
    jsr     lockInput
    lda     #OBJ_DRIP           ; no more drips: an easy way back
    jsr     removeObjects
    lda     #SND_SWITCH         ; (replaces the bubble)
    jsr     playSound
    ldx     #BOSS_FRIEND        ; the friend stops and lands
    lda     #FRIEND_STAND
    sta     friendState,x
    lda     friendBaseY,x
    sta     actorY,x
timer:
    lda     #BOSS_HURT_TICKS
    ldx     #BOSS_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
.endproc

; The switch (objX) each press needs: right, left, right
bossSwitchOrder:    .byte   36, 1, 36
.assert * - bossSwitchOrder = BOSS_PRESSES, error, "bossSwitchOrder length"

; Color the switches: the one to press next aqua, the other(s) gray (all
; gray once beaten)
.proc   bossLightSwitches
    ldx     objCount
    beq     done
    dex
loop:
    lda     objType,x
    cmp     #OBJ_SWITCH
    bne     next
    ldy     bossPresses
    cpy     #BOSS_PRESSES
    bcs     off                 ; beaten
    lda     objX,x
    cmp     bossSwitchOrder,y
    bne     off
    jsr     switchOn            ; (preserves X)
    jmp     next
off:
    jsr     switchOff
next:
    dex
    bpl     loop
done:
    rts
.endproc

; BOSS_PHASE_HURT: the next face change; after the last one (hurt) back
; to normal, or after the last press: sink
.proc   bossHurtStep
    dec     bossHurtSteps
    beq     over
    lda     bossHurtSteps       ; odd: hurt, even: normal
    lsr
    lda     #BOSS_SRC_X
    bcc     :+
    lda     #BOSS_HURT_SRC_X
:
    jsr     bossFace
    lda     #BOSS_HURT_TICKS
    bne     timer               ; always
over:
    lda     bossPresses
    cmp     #BOSS_PRESSES
    bcs     sink
    lda     #BOSS_PHASE_INTRO   ; back to normal, the next switch is lit
    sta     bossPhase
    lda     #BOSS_SRC_X
    jmp     bossFace            ; tail call
sink:
    lda     #BOSS_PHASE_SINK    ; beaten: sink (still hurt)
    sta     bossPhase
    lda     #BOSS_RISE_TICKS
timer:
    ldx     #BOSS_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
.endproc

; Show the face of the copy at column A (BOSS_SRC_X or BOSS_HURT_SRC_X),
; where he is now (2 rows lower for each byte row he has sunk)
.proc   bossFace
    clc
    adc     #BOSS_FACE_X - BOSS_X
    sta     areaSrcX
    lda     #BOSS_FACE_X
    sta     areaDstX
    lda     #BOSS_FACE_Y
    sta     areaSrcY
    lda     #BOSS_BYTE_ROWS     ; + 2 x byte rows sunk
    sec
    sbc     bossRiseStep
    asl
    clc
    adc     #BOSS_FACE_Y
    sta     areaDstY
    lda     #BOSS_FACE_W
    sta     areaW
    lda     #BOSS_FACE_H
    sta     areaH
    jmp     copyArea            ; tail call
.endproc

; Copy areaH rows of the boss copy from row A to the bottom of his area
; (just above the ooze) and bubble. Used by bossRise and bossSink
.proc   bossShow
    sta     areaSrcY
    lda     #BOSS_FLOOR         ; bottom aligned on the ooze
    sec
    sbc     areaH
    sta     areaDstY
    lda     bossSrcX            ; normal or hurt copy
    sta     areaSrcX
    lda     #BOSS_X
    sta     areaDstX
    lda     #BOSS_WIDTH
    sta     areaW
    jsr     copyArea
    jmp     playBubble          ; tail call
.endproc

; A bubble (SND_BUBBLE at a random pitch): sinking or rising bosses
.proc   playBubble
    lda     #SND_BUBBLE
    jsr     playSound
    jsr     random
    and     #BUBBLE_RANDOM
    clc
    adc     #BUBBLE_PITCH
    sta     soundPitch
    rts
.endproc

; BOSS_TIMER after the last press: sink one step (bossLower). When he's
; gone: BOSS_OUTRO_DELAY, then the title tune (BOSS_PHASE_SONG)
.proc   bossSink
    jsr     bossLower
    lda     #BOSS_RISE_TICKS
    ldy     bossRiseStep
    bne     timer
    lda     #BOSS_PHASE_SONG    ; gone: pause, then the tune again
    sta     bossPhase
    lda     #BOSS_OUTRO_DELAY
timer:
    ldx     #BOSS_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
.endproc

; Lower him a byte row (2 rows) into the ooze, bubbling: bossRiseStep
; byte rows of the copy (bossSrcX) left, plus the blank row above it to
; erase the row he left. Each press, and each step of the final sink
.proc   bossLower
    dec     bossRiseStep
    lda     bossRiseStep        ; rows left + the blank one
    clc
    adc     #1
    asl
    sta     areaH
    lda     #BOSS_TOP-2         ; from the blank row above his head
    jmp     bossShow            ; tail call
.endproc

; BOSS_TIMER: rise one more step: the top bossRiseStep byte rows of the
; boss go at the bottom of his area, just above the ooze, with a bubble.
; After the last step, wait BOSS_SONG_DELAY, then play TUNE_BOSS (the
; controls unlock when it ends)
.proc   bossRise

    lda     bossRiseStep
    cmp     #BOSS_BYTE_ROWS
    bcc     rise
    lda     #TUNE_BOSS          ; risen and waited: scary tune
    jmp     playTune            ; tail call

rise:
    inc     bossRiseStep
    lda     bossRiseStep        ; height = 2 rows per step
    asl
    sta     areaH
    lda     #BOSS_TOP           ; from the top of his head
    jsr     bossShow

    lda     #BOSS_RISE_TICKS    ; next step
    ldy     bossRiseStep
    cpy     #BOSS_BYTE_ROWS
    bcc     timer
    lda     #BOSS_SONG_DELAY    ; risen: pause before the tune
timer:
    ldx     #BOSS_TIMER
    ldy     #0
    jmp     startTimer          ; tail call

.endproc

;-----------------------------------------------------------------------------
; blueBossEvents
;
; Event handler for level_blue_boss: the cyclops on the bricks over the
; lava, held up by 3 pillars (columns 3..8, 12..17, 20..25, rows 34..41).
; Off screen art (locked screen 0..39): his arm-up frame (holding a rock)
; at columns 41..63 and his straight-arms frame at 79..101, rows 8..31
; (both copied to columns 1..23; rows 6..7 and 32..33 of the copies are
; blank, so a copy 2 rows taller erases above or below him), the boulder
; at (41,38) 4x4, the explosion at 72..77 rows 34..41, blank at 64..69.
;   Intro (controls locked): Nibble falls from the start onto the bricks;
;     once he has landed and BLUE_DROP_DELAY, the boss drops in from row
;     2 (2 rows a step) onto the bricks with a thunk that bumps Nibble a
;     column right (like his hops later); BLUE_SONG_DELAY, TUNE_BOSS; its
;     end unlocks. His friend hops in the cage all along.
;   Fight: Nibble may climb on the boss (blueBossDraw lifts him with a
;     hop, and crushes him under a landing foot). The boss
;     waits a random time, then either throws (arm up with the rock for
;     BLUE_ARM_TICKS, then the rock flies as a boulder sprite aimed at
;     Nibble: throwBoulder) or hops 2 rows up and back down with a thunk
;     that pushes Nibble a column right if he's on the bricks (maybe off
;     them, into the lava).
;   The switch has a ghost row (its cooldown: a pink ledge under it turns
;     solid for 8 s); a press while it's armed blows up a pillar: the
;     ones left take the next one's (more damaged) art, the explosion
;     goes on the rightmost, BLUE_EXPLODE_TICKS later it's gone.
;   Outro, after the last pillar (controls locked, no boulders; Nibble,
;     falling down the crumbling ledges, lands on the floor above the
;     cage): the bricks and the boss sink a byte
;     row a step, bubbling, above row 42 (shiftAreaDown); then the medium
;     blue goes (the cage opens, the way out at column 1 opens), the title tune, the friend cheers and runs off
;     through the cage's right wall, which is plugged; the blue world is
;     beaten (DEFEATED_BLUE); unlock. Falling off (column 1) ends the level.
; Timers: 0 tune, 1 the switch's ghost, 2 the script (bluePhase),
; 4 every tick (friend steps, the explosion, boulders: blueTick).
;-----------------------------------------------------------------------------

BLUE_SCRIPT_TIMER   = 2
BLUE_TICK_TIMER     = 4
BLUE_PHASE_WAIT     = 0         ; bluePhase: intro, Nibble falling
BLUE_PHASE_DROP     = 1         ;   the boss dropping in
BLUE_PHASE_LANDED   = 2         ;   landed: pause, then TUNE_BOSS (its end
                                ;     unlocks)
BLUE_PHASE_IDLE     = 3         ;   fight: waiting to act
BLUE_PHASE_THROW    = 4         ;   fight: arm up, about to throw
BLUE_PHASE_HOP      = 5         ;   fight: up, about to land
BLUE_PHASE_OUTRO    = 6         ;   last pillar exploding
BLUE_PHASE_SINK     = 7         ;   sinking
BLUE_PHASE_SONG     = 8         ;   sunk: pause, then the title tune
BLUE_PHASE_CHEER    = 9         ;   tune over: pause, friend cheers, runs
BLUE_PHASE_DONE     = 10        ;   friend gone, controls back

BLUE_FRIEND         = 0         ; friend index
BLUE_FRIEND_X       = 34        ; in the cage, standing row
BLUE_FRIEND_Y       = 39
BLUE_FRIEND_COLOR   = FRIEND_BLUE_WORLD
BLUE_PLUG_X         = 39        ; the cage's right wall pixel he runs out
BLUE_PLUG_Y         = 39        ;   through (medium blue), plugged once
BLUE_WALL_COLOR     = $2        ;   he's gone (dark blue)

BLUE_BOSS_X         = 1         ; frames: columns 1..23 on screen
BLUE_BOSS_W         = 23
BLUE_ARM_SRC_X      = 41        ; arm up, rock in hand
BLUE_STRAIGHT_SRC_X = 79        ; straight arms
BLUE_BOSS_TOP       = 8         ; his top row standing (and in the copies)
BLUE_BOSS_H         = 26        ; 24 rows + 2 blank ones (erase)
BLUE_BRICK_ROW      = 31        ; standing on the bricks...
BLUE_BRICK_RIGHT    = 25        ;   up to this column: pushed by a hop

BLUE_DROP_DELAY     = 30        ; ticks from Nibble landing to the drop
BLUE_DROP_TICKS     = 3         ; ticks per drop step
BLUE_DROP_STEPS     = 4
BLUE_SONG_DELAY     = 30        ; ticks from the thunk to TUNE_BOSS
BLUE_IDLE_MIN       = 40        ; ticks between actions: MIN +
BLUE_IDLE_RANDOM    = $3F       ;   (random & RANDOM)
BLUE_THROW_IDLE_MIN = 80        ; after a throw: MIN + (random & BLUE_IDLE_RANDOM)
BLUE_HOP_CHANCE     = 1         ; hops if (random & CHANCE) = 0 (1 in 2)
BLUE_ARM_TICKS      = 60        ; holding the rock up (1 s)
BLUE_HOP_TICKS      = 10        ; up in a hop

BLUE_PILLAR_Y       = 34        ; pillars: rows 34..41 (8), 6 columns
BLUE_PILLAR_W       = 6
BLUE_PILLAR_H       = 8
BLUE_EXPLODE_SRC_X  = 72        ; explosion art, pillar sized
BLUE_BLANK_SRC_X    = 64        ; blank, pillar sized (erases one)
BLUE_EXPLODE_TICKS  = 20

BLUE_SINK_X         = 1         ; sinking: columns 1..25 (bricks 3..25),
BLUE_SINK_W         = 25        ;   rows 6..41 (6: he may be mid hop);
BLUE_SINK_Y         = 6         ;   row 42 stays
BLUE_SINK_H         = 36
BLUE_SINK_STEPS     = BLUE_SINK_H / 2   ; until all of it is gone
BLUE_SINK_TICKS     = 6
BLUE_OUTRO_DELAY    = 60        ; ticks sunk -> tune, tune -> cheer


.proc   blueBossEvents

    cmp     #EVT_LEVEL_START
    bne     notStart
    jmp     blueStart           ; tail call
notStart:
    cmp     #EVT_TIMER
    bne     notTimer
    cpx     #BLUE_SCRIPT_TIMER
    bne     :+
    jmp     blueScriptStep      ; tail call
:
    cpx     #BLUE_TICK_TIMER
    bne     :+
    jmp     blueTick            ; tail call
:
    cpx     #GHOST_TIMER
    bne     ghosts              ; (0 tune: A = EVT_TIMER)
    jsr     ghostEvents         ; the switch's cooldown
    lda     bluePhase           ; beaten: the switch stays gray (ghostEvents
    cmp     #BLUE_PHASE_OUTRO   ;   turns it on when it re-arms)
    bcc     :+
    ldy     ghostFirst
    ldx     ghostObj,y
    jmp     switchOff           ; tail call
:
    rts
notTimer:
    cmp     #EVT_SWITCH
    bne     notSwitch
    jmp     blueSwitch          ; tail call
notSwitch:
    cmp     #EVT_TUNE_END
    bne     notTuneEnd
    cpx     #TUNE_BOSS
    bne     :+
    jsr     unlockInput         ; intro song over: fight
    jmp     blueIdle            ; tail call
:
    cpx     #TUNE_TITLE
    bne     ghosts
    lda     #BLUE_PHASE_CHEER   ; outro tune over: pause, then cheer
    sta     bluePhase
    lda     #BLUE_OUTRO_DELAY
    jmp     blueScriptTimer     ; tail call
notTuneEnd:
ghosts:
    jmp     ghostEvents         ; tail call (the switch's ghost; the rest
                                ;   goes on to the default)
.endproc

; EVT_LEVEL_START: lock, the friend hops, wait for Nibble to land, start
; the switch's ghost
.proc   blueStart
    jsr     lockInput
    lda     #3
    sta     bluePillars
    lda     #0
    sta     bluePillarTicks
    sta     bluePhase           ; BLUE_PHASE_WAIT
    lda     #FRIEND_TICKS
    sta     blueFriendWait
    ldx     #BLUE_FRIEND_X      ; the caged friend, hopping
    ldy     #BLUE_FRIEND_Y
    lda     #BLUE_FRIEND_COLOR
    jsr     addFriend
    lda     #1                  ; every tick
    ldx     #BLUE_TICK_TIMER
    ldy     #0
    jsr     startTimer
    lda     #1
    jsr     blueScriptTimer     ; wait for the landing
    lda     #EVT_LEVEL_START
    ldx     levelId
    jmp     ghostEvents         ; tail call
.endproc

; Start the script timer: A ticks
.proc   blueScriptTimer
    ldx     #BLUE_SCRIPT_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
.endproc

; Draw a boss frame: source column A, BLUE_BOSS_H rows from source row X
; to row Y (columns 1..23)
.proc   blueBossDraw
    sta     areaSrcX
    stx     areaSrcY
    sty     areaDstY
    lda     #BLUE_BOSS_X
    sta     areaDstX
    lda     #BLUE_BOSS_W
    sta     areaW
    lda     #BLUE_BOSS_H
    sta     areaH
    jsr     copyArea
    ; Nibble may stand on him: if the new frame is drawn over him, lift
    ; him 1 or 2 rows (he rides a hop up, falls when it lands), else he's
    ; crushed (under a foot landing from a hop, or a lowering arm). The
    ; art's top is row 6, so a lift never leaves the screen
    bit     playerActive
    bpl     done
    ldx     playerXHi
    ldy     playerYHi
    jsr     isSolid             ; (keeps X and Y)
    bcc     done                ; not in the way
    dey
    jsr     isSolid
    bcc     lift
    dey
    jsr     isSolid
    bcs     crush
lift:
    sty     playerYHi
done:
    rts
crush:
    lda     #DEATH_CRUSH
    jmp     killPlayer          ; tail call
.endproc

; The boss standing, straight arms (erasing the 2 rows above him)
.proc   blueStand
    lda     #BLUE_STRAIGHT_SRC_X
    ldx     #BLUE_BOSS_TOP-2
    ldy     #BLUE_BOSS_TOP-2
    jmp     blueBossDraw        ; tail call
.endproc

; Back to BLUE_PHASE_IDLE for a random time (blueThrowIdle: longer, after
; a throw)
.proc   blueIdle
    lda     #BLUE_IDLE_MIN
    bne     blueIdleFrom        ; (always)
.endproc

.proc   blueThrowIdle
    lda     #BLUE_THROW_IDLE_MIN
    ; fall through
.endproc

.proc   blueIdleFrom
    sta     blueIdleMin
    lda     #BLUE_PHASE_IDLE
    sta     bluePhase
    jsr     random
    and     #BLUE_IDLE_RANDOM
    clc
    adc     blueIdleMin
    jmp     blueScriptTimer     ; tail call
.endproc

; Drop steps: source row, destination row of the frame (his top at 2, 4,
; 6, 8; the first copy starts at his top, the others erase above him)
blueDropSrc:    .byte   8, 6, 6, 6
blueDropDst:    .byte   2, 2, 4, 6
.assert * - blueDropDst = BLUE_DROP_STEPS, error, "blueDropDst length"

; BLUE_SCRIPT_TIMER: the next step of bluePhase
.proc   blueScriptStep

    lda     bluePhase
    bne     notWait
    bit     playerFlags         ; intro: Nibble landed yet?
    bmi     landed
    lda     #1
    jmp     blueScriptTimer     ; tail call: look again next tick
landed:
    lda     #BLUE_PHASE_DROP
    sta     bluePhase
    lda     #0
    sta     blueStep
    lda     #BLUE_DROP_DELAY
    jmp     blueScriptTimer     ; tail call

notWait:
    cmp     #BLUE_PHASE_DROP
    bne     notDrop
    ldx     blueStep
    lda     blueDropDst,x
    tay
    lda     blueDropSrc,x
    tax
    lda     #BLUE_STRAIGHT_SRC_X
    jsr     blueBossDraw
    inc     blueStep
    lda     blueStep
    cmp     #BLUE_DROP_STEPS
    bcs     dropped
    lda     #BLUE_DROP_TICKS
    jmp     blueScriptTimer     ; tail call
dropped:
    lda     #SND_BUMP           ; thunk: Nibble bumped a column right
    jsr     playSound           ;   (what his hops do later)
    jsr     bluePushPlayer
    lda     #BLUE_PHASE_LANDED
    sta     bluePhase
    lda     #BLUE_SONG_DELAY
    jmp     blueScriptTimer     ; tail call

notDrop:
    cmp     #BLUE_PHASE_LANDED
    bne     notDropped
    lda     #TUNE_BOSS          ; his song (unlocks when it ends)
    jmp     playTune            ; tail call

notDropped:
    cmp     #BLUE_PHASE_IDLE
    bne     notIdle
    jsr     random
    and     #BLUE_HOP_CHANCE
    bne     throw
    lda     #SND_JUMP           ; hop: 2 rows up (erasing the 2 below)
    jsr     playSound
    lda     #BLUE_STRAIGHT_SRC_X
    ldx     #BLUE_BOSS_TOP
    ldy     #BLUE_BOSS_TOP-2
    jsr     blueBossDraw
    lda     #BLUE_PHASE_HOP
    sta     bluePhase
    lda     #BLUE_HOP_TICKS
    jmp     blueScriptTimer     ; tail call
throw:
    lda     #BLUE_ARM_SRC_X     ; arm up with the rock
    ldx     #BLUE_BOSS_TOP-2
    ldy     #BLUE_BOSS_TOP-2
    jsr     blueBossDraw
    lda     #BLUE_PHASE_THROW
    sta     bluePhase
    lda     #BLUE_ARM_TICKS
    jmp     blueScriptTimer     ; tail call

notIdle:
    cmp     #BLUE_PHASE_THROW
    bne     notThrow
    jsr     blueStand           ; the rock leaves his hand...
    jsr     throwBoulder        ; ...as a boulder
    lda     #SND_PEW
    jsr     playSound
    jmp     blueThrowIdle       ; tail call

notThrow:
    cmp     #BLUE_PHASE_HOP
    bne     notHop
    jsr     blueStand           ; landed: thunk, push
    lda     #SND_BUMP
    jsr     playSound
    jsr     bluePushPlayer
    jmp     blueIdle            ; tail call

notHop:
    cmp     #BLUE_PHASE_SINK
    bne     notSink
    jmp     blueSinkStep        ; tail call

notSink:
    cmp     #BLUE_PHASE_SONG
    bne     notSong
    lda     #TUNE_TITLE         ; sunk and waited: the happy title tune
    jmp     playTune            ; tail call

notSong:
    cmp     #BLUE_PHASE_CHEER
    bne     done
    ldx     #BLUE_FRIEND        ; tune over and waited: cheer, run off
    lda     #FRIEND_CHEER
    sta     friendState,x
    lda     #0
    sta     friendHopPos,x
done:
    rts

.endproc

; The boss landed from a hop: Nibble standing on the bricks is pushed a
; column right (if that's open; maybe off the bricks)
.proc   bluePushPlayer
    bit     playerActive
    bpl     done
    bit     playerFlags
    bpl     done                ; in the air
    lda     playerYHi
    cmp     #BLUE_BRICK_ROW
    bne     done
    ldx     playerXHi
    cpx     #BLUE_BRICK_RIGHT+1
    bcs     done
    inx
    tay
    jsr     isSolid
    bcs     done
    stx     playerXHi
done:
    rts
.endproc

; BLUE_TICK_TIMER, every tick: friend steps, the exploding pillar, boulders
.proc   blueTick
    lda     #1
    ldx     #BLUE_TICK_TIMER
    ldy     #0
    jsr     startTimer
    dec     blueFriendWait
    bne     pillar
    lda     #FRIEND_TICKS
    sta     blueFriendWait
    jsr     blueFriendStep
pillar:
    lda     bluePillarTicks
    beq     boulders
    dec     bluePillarTicks
    bne     boulders
    lda     #BLUE_BLANK_SRC_X   ; exploded: gone
    ldx     bluePillars
    jsr     bluePillarCopy
    lda     bluePillars
    bne     boulders
    lda     #BLUE_PHASE_SINK    ; the last one: sink
    sta     bluePhase
    lda     #BLUE_SINK_STEPS
    sta     blueStep
    lda     #BLUE_SINK_TICKS
    jsr     blueScriptTimer
boulders:
    jmp     moveBoulders        ; tail call
.endproc

; A friend step; once he has run off in the outro, the blue world is
; beaten: plug his way out and give the controls back
.proc   blueFriendStep
    jsr     updateFriends
    bne     done
    lda     bluePhase
    cmp     #BLUE_PHASE_CHEER
    bne     done
    lda     #BLUE_PHASE_DONE
    sta     bluePhase
    lda     bossesDefeated      ; beaten: the warp's blue hole fills in
    ora     #DEFEATED_BLUE
    sta     bossesDefeated
    ldx     #BLUE_PLUG_X
    ldy     #BLUE_PLUG_Y
    lda     #BLUE_WALL_COLOR
    jsr     setPixel
    jmp     unlockInput         ; tail call
done:
    rts
.endproc

; EVT_SWITCH (X = switch): during the fight, if its ghost is armed (not
; cooling down) and no pillar is exploding, blow up a pillar. The press
; goes on to ghostEvents first (starting the cooldown, or ignored), so the
; explosion's sound wins
.proc   blueSwitch
    stx     blueSwitchObj
    lda     #0
    sta     blueHit
    lda     bluePhase
    cmp     #BLUE_PHASE_OUTRO
    bcc     :+
    rts                         ; beaten: the switch does nothing (gray)
:
    cmp     #BLUE_PHASE_IDLE
    bcc     pass
    cmp     #BLUE_PHASE_HOP+1
    bcs     pass                ; not fighting
    lda     bluePillarTicks
    bne     pass                ; one is exploding
    ldy     ghostFirst
    lda     ghostStepsLeft,y
    bne     pass                ; cooling down
    dec     blueHit             ; ($FF) armed: a hit
pass:
    lda     #EVT_SWITCH
    ldx     blueSwitchObj
    jsr     ghostEvents
    bit     blueHit
    bmi     bluePillarHit       ; tail call
    rts
.endproc

; Blow up a pillar: the ones left take the next one's (more damaged)
; art, the rightmost one left shows the explosion (blueTick erases it).
; The last one starts the outro: controls locked, script stopped,
; boulders gone, the friend stands, the switch's cooldown stopped, the
; crumbling ledges removed
.proc   bluePillarHit
    dec     bluePillars
    ldx     #0
damage:
    cpx     bluePillars
    bcs     explode
    stx     bluePillarIndex
    lda     bluePillarX+1,x
    jsr     bluePillarCopy
    ldx     bluePillarIndex
    inx
    bne     damage              ; always
explode:
    lda     #BLUE_EXPLODE_SRC_X
    jsr     bluePillarCopy      ; (X = bluePillars)
    lda     #SND_CRUMBLE
    jsr     playSound
    lda     #BLUE_EXPLODE_TICKS
    sta     bluePillarTicks
    lda     bluePillars
    bne     done
    jsr     lockInput           ; the last one: outro
    lda     #0
    tay
    ldx     #BLUE_SCRIPT_TIMER
    jsr     startTimer
    lda     #SPRITE_HIDDEN
    ldx     #SPRITE_COUNT-1
:
    sta     spriteY,x
    dex
    bpl     :-
    ldx     #BLUE_FRIEND
    lda     #FRIEND_STAND
    sta     friendState,x
    lda     friendBaseY,x
    sta     actorY,x
    lda     #BLUE_PHASE_OUTRO
    sta     bluePhase
    lda     #0                  ; a quiet outro: the switch's cooldown
    tay                         ;   stops (no clinks; it stays gray)
    ldx     #GHOST_TIMER
    jsr     startTimer
    lda     #OBJ_LEDGE          ; and the crumbling ledges go (Nibble
    jmp     removeObjects       ;   falls to the floor block); tail call
done:
    rts
.endproc

bluePillarX:    .byte   3, 12, 20       ; left columns, left to right

; Copy the pillar sized art at column A (rows 34..41) onto pillar X
.proc   bluePillarCopy
    sta     areaSrcX
    lda     bluePillarX,x
    sta     areaDstX
    lda     #BLUE_PILLAR_Y
    sta     areaSrcY
    sta     areaDstY
    lda     #BLUE_PILLAR_W
    sta     areaW
    lda     #BLUE_PILLAR_H
    sta     areaH
    jmp     copyArea            ; tail call
.endproc

; BLUE_PHASE_SINK: the bricks and the boss down a byte row, bubbling;
; once gone, the medium blue goes (cage, way out) and the outro goes on
.proc   blueSinkStep
    lda     #BLUE_SINK_X
    sta     areaDstX
    lda     #BLUE_SINK_Y
    sta     areaDstY
    lda     #BLUE_SINK_W
    sta     areaW
    lda     #BLUE_SINK_H
    sta     areaH
    jsr     shiftAreaDown
    jsr     playBubble
    dec     blueStep
    beq     sunk
    lda     #BLUE_SINK_TICKS
    jmp     blueScriptTimer     ; tail call
sunk:
    ldx     #0                  ; all the medium blue
:
    stx     blueSwapIndex
    jsr     blueSwap
    ldx     blueSwapIndex
    inx
    cpx     #BLUE_SWAP_COUNT
    bcc     :-
    lda     #SND_SWITCH
    jsr     playSound
    lda     #BLUE_PHASE_SONG
    sta     bluePhase
    lda     #BLUE_OUTRO_DELAY
    jmp     blueScriptTimer     ; tail call
.endproc

; swapColorRect row X of the blueSwap tables
.proc   blueSwap
    lda     blueSwapX,x
    sta     swapX
    lda     blueSwapY,x
    sta     swapY
    lda     blueSwapW,x
    sta     swapW
    lda     blueSwapH,x
    sta     swapH
    lda     blueSwapFrom,x
    pha
    lda     blueSwapTo,x
    tax
    pla
    jmp     swapColorRect       ; tail call
.endproc

;                       cage    way out
blueSwapX:      .byte   31,     1       ; cage (31..39, rows 35..39, incl. the
blueSwapY:      .byte   35,     42      ;   friend's way out along row 39 to
blueSwapW:      .byte   9,      1       ;   39,39) -> black (its floor is dark
blueSwapH:      .byte   5,      6       ;   blue); way out (column 1, rows
blueSwapFrom:   .byte   $6,     $6      ;   42..47) -> black
blueSwapTo:     .byte   $0,     $0
BLUE_SWAP_COUNT = * - blueSwapTo
.assert BLUE_SWAP_COUNT = blueSwapTo - blueSwapFrom, error, "blueSwap tables differ in length"

;-----------------------------------------------------------------------------
; Boulders
;
; Sprites thrown by the blue boss: from the rock in his raised hand
; (BOULDER_START_X/Y) to the right, a column every BOULDER_STEP ticks, the
; rows following the line to the player at the throw (8.8 slope), kept on
; screen; smashed at BOULDER_END_X (just left of the right wall). Touching
; one (a non background pixel of its art) kills the player.
;-----------------------------------------------------------------------------

BOULDER_SRC_X       = 41        ; art (off screen), 4x4
BOULDER_SRC_Y       = 38
BOULDER_W           = 4
BOULDER_H           = 4
BOULDER_START_X     = 1         ; = the rock in the arm-up frame
BOULDER_START_Y     = 16
BOULDER_END_X       = 35        ; last column (35..38; the wall is 39)
BOULDER_STEP        = 3         ; ticks per column
BOULDER_MAX_Y       = PLAYFIELD_HEIGHT - BOULDER_H

; Throw a boulder (if a sprite is free) at the player: its middle (the
; boulder's top left + 2, 2) heads for the player's pixel
.proc   throwBoulder
    ldx     #SPRITE_COUNT-1
find:
    lda     spriteY,x
    cmp     #PLAYFIELD_HEIGHT
    bcs     free
    dex
    bpl     find
    rts                         ; none free
free:
    lda     #BOULDER_START_X
    sta     spriteX,x
    lda     #BOULDER_START_Y
    sta     spriteY,x
    lda     #BOULDER_SRC_X
    sta     spriteSrcX,x
    lda     #BOULDER_SRC_Y
    sta     spriteSrcY,x
    lda     #BOULDER_W
    sta     spriteW,x
    lda     #BOULDER_H
    sta     spriteH,x
    lda     #$80                ; half a row
    sta     boulderYLo,x
    lda     #BOULDER_STEP
    sta     boulderWait,x

    lda     playerXHi           ; columns to go (>= 4)
    sec
    sbc     #BOULDER_START_X+2
    cmp     #4
    bcs     :+
    lda     #4
:
    sta     boulderDX
    lda     playerYHi           ; rows to go (signed)
    sec
    sbc     #BOULDER_START_Y+2
    sta     boulderDY
    bpl     :+
    eor     #$FF
    clc
    adc     #1
:
    cmp     boulderDX           ; |slope| < 1 (always, from his hand)
    bcc     :+
    lda     boulderDX
    sbc     #1
:
    sta     divRemainder        ; slope = |rows| * 256 / columns
    lda     #0
    sta     divQuotient
    ldy     #8
divLoop:
    asl     divQuotient
    rol     divRemainder
    lda     divRemainder
    bcs     divSub              ; 9 bits: more than the divisor
    cmp     boulderDX
    bcc     divNext
divSub:
    sbc     boulderDX           ; (carry set)
    sta     divRemainder
    inc     divQuotient
divNext:
    dey
    bne     divLoop

    lda     divQuotient         ; signed 8.8: up is negative
    ldy     #0
    bit     boulderDY
    bpl     store
    eor     #$FF
    clc
    adc     #1
    beq     store               ; (0 stays 0)
    ldy     #$FF
store:
    sta     boulderVYLo,x
    tya
    sta     boulderVYHi,x
    rts
.endproc

; Every tick: move the boulders, smash them at the end, check touches
.proc   moveBoulders
    ldx     #SPRITE_COUNT-1
loop:
    lda     spriteY,x
    cmp     #PLAYFIELD_HEIGHT
    bcs     next                ; not flying
    dec     boulderWait,x
    bne     touch
    lda     #BOULDER_STEP
    sta     boulderWait,x
    lda     spriteX,x
    cmp     #BOULDER_END_X
    bcs     smash
    inc     spriteX,x           ; a column right...
    lda     boulderYLo,x        ; ...and along the slope
    clc
    adc     boulderVYLo,x
    sta     boulderYLo,x
    lda     spriteY,x
    adc     boulderVYHi,x
    bpl     :+
    lda     #0                  ; kept on screen
:
    cmp     #BOULDER_MAX_Y+1
    bcc     :+
    lda     #BOULDER_MAX_Y
:
    sta     spriteY,x
touch:
    jsr     boulderTouch
next:
    dex
    bpl     loop
    rts
smash:
    lda     #SPRITE_HIDDEN
    sta     spriteY,x
    stx     boulderIndex
    lda     #SND_CRACK
    jsr     playSound
    ldx     boulderIndex
    jmp     next
.endproc

; Kill the player if boulder X's art covers their pixel. Preserves X
.proc   boulderTouch
    bit     playerActive
    bpl     done
    lda     playerXHi
    sec
    sbc     spriteX,x
    cmp     spriteW,x
    bcs     done                ; not in its columns
    clc
    adc     spriteSrcX,x
    sta     boulderCol
    lda     playerYHi
    sec
    sbc     spriteY,x
    cmp     spriteH,x
    bcs     done                ; not in its rows
    clc
    adc     spriteSrcY,x
    tay
    stx     boulderIndex
    ldx     boulderCol
    jsr     isSolid             ; that pixel of the art: not transparent?
    ldx     boulderIndex
    bcc     done
    lda     #DEATH_BOULDER
    jsr     killPlayer
    ldx     boulderIndex
done:
    rts
.endproc

;-----------------------------------------------------------------------------
; yellowBossEvents
;
; Event handler for level_yellow_boss: the boulder run. The level is a
; spiral: one corridor going down a row every 8 columns, twice round the
; 128 columns (lap 2 under lap 1). Distance along it = column, + 128 on
; lap 2 (0..255); the floor is row YB_TOP + distance / 8.
; A boulder (sprite YB_SPRITE, art yellowBoulder: 8 frames of 8x8, black
; transparent, frame = distance / 2) rolls after Nibble a bit slower than
; his top speed. Its row comes from its distance, not the ground (so it
; rolls over holes), and now and then it hops. Touching its art kills
; (DEATH_BOULDER), and so does its rolling past him (over a dip, or with
; a hop), so he can't let it by and walk the rest; the hole at the end is
; past where it stops. No hops from YB_NO_HOP on.
; Intro (the level start, and a respawn at the start): the controls lock
; until Nibble lands, then the boulder drops in 2 rows a step at
; YB_DROP_X (frame 0, upright), thunk; the first time TUNE_BOSS plays,
; and when it ends the controls come back and the boulder rolls; later
; the controls come back at once and it rolls after YB_WAIT. A respawn at a
; checkpoint puts it YB_GAP columns behind Nibble, rolling after
; YB_WAIT.
; The end: the yellow friend hops in the cage (light blue, YB_CAGE_*),
; whose left wall stops Nibble over a 1-wide hole (column 119). Falling
; in (REGION_YELLOW_HOLE) locks the controls; the boulder rolls over him
; and at YB_CAGE_HIT smashes into the cage: the cage goes (swapColorRect
; to the background), the friend stands on the floor, the boulder spins
; in place with bubbles (YB_SPIN_STEPS), blinks (YB_BLINK_STEPS) and is
; gone, YB_OUTRO_DELAY,
; the title tune, YB_OUTRO_DELAY, the friend cheers and runs off, then
; the yellow world is beaten (DEFEATED_YELLOW), the friend's way out is
; plugged (YB_PLUG_*: the player must not follow) and the controls come
; back: the tunnel under the hole leads off the bottom (to the warp).
; Timers: 0 tune, 1 every tick (ybTick: boulder, friend steps), 2 the
; outro (ybPhase)
;-----------------------------------------------------------------------------

YB_TIMER            = 1
YB_SCRIPT_TIMER     = 2
YB_SPRITE           = 0
YB_SIZE             = 8         ; 8x8 frames
YB_TOP              = 13        ; floor row at distance 0
YB_SPEED            = $29       ; columns per tick, 8.8 (Nibble: MAX_VX)
YB_GAP              = 16        ; Nibble's distance - the boulder's at the
                                ;   start and on a respawn
YB_WAIT             = 60        ; ticks before it rolls (start, respawn)
YB_CAGE_HIT         = 242       ; smashes into the cage here (right edge
                                ;   on column 121)
YB_NO_HOP           = 232       ; no new hops from here on (it must not
                                ;   be up in the air over the hole)
YB_CAGE_X           = 120       ; the cage: columns 120..126, rows 36..41
YB_CAGE_Y           = 36
YB_CAGE_W           = 7
YB_CAGE_H           = 6
YB_CAGE_COLOR       = $6        ;   medium blue (nowhere else in the level)
YB_FRIEND           = 0         ; friend index
YB_FRIEND_X         = 123       ; in the cage, standing row
YB_FRIEND_Y         = 40
YB_FREE_Y           = 41        ; standing row once the cage floor is gone
YB_OUTRO_DELAY      = 60        ; ticks smash -> tune, tune -> cheer
YB_PLUG_X           = 0         ; the friend's way out (past column 127),
YB_PLUG_Y           = 41        ;   plugged once he's gone
YB_ROCK_COLOR       = $5        ;   gray (the rock)
YB_DROP_X           = 2         ; intro: where the boulder drops in (frame 0)
YB_DROP_RISE        = YB_SIZE   ;   rows above its resting row it starts
YB_DROP_TICKS       = 3         ;   ticks per 2-row drop step
YB_WAIT_TUNE        = $FF       ; ybWait: roll when TUNE_BOSS ends
YB_PHASE_FALL       = 0         ; ybPhase: intro, Nibble falling (locked)
YB_PHASE_DROP       = 1         ;   the boulder dropping in
YB_PHASE_RUN        = 2         ;   the run
YB_PHASE_SPIN       = 3         ;   cage smashed, the boulder spins, blinks
YB_PHASE_SMASHED    = 4         ;   boulder gone, pause
YB_PHASE_SONG       = 5         ;   the title tune
YB_PHASE_CHEER      = 6         ;   tune over, pause
YB_PHASE_RUNOFF     = 7         ;   the friend cheering, running off
YB_PHASE_DONE       = 8
YB_SPIN_STEPS       = 16        ; spinning in place: frames (2 turns),
YB_SPIN_TICKS       = 4         ;   ticks each, a bubble each
YB_BLINK_STEPS      = 8         ; then hidden / shown in turn (4 blinks,
YB_BLINK_TICKS      = 6         ;   ending hidden), ticks each
YB_HOP_MIN          = 60        ; ticks between hops: MIN +
YB_HOP_RANDOM       = $7F       ;   (random & RANDOM)
YB_HOP_TICKS        = 3         ; ticks per hop step

.assert YELLOW_BOULDER_WIDTH = 64, error, "ybTouch multiplies by 64; ybSpinStep wraps the frames"
.assert YB_SPEED < MAX_VX, error, "the boulder must be slower than Nibble"
.assert (YB_DROP_RISE & 1) = 0, error, "drop rows above the screen must be even"

.proc   yellowBossEvents
    cmp     #EVT_LEVEL_START
    beq     start
    cmp     #EVT_RESPAWN
    bne     :+
    jmp     place
:
    cmp     #EVT_REGION
    beq     hole
    cmp     #EVT_TUNE_END
    beq     tuneEnd
    cmp     #EVT_TIMER
    bne     notTimer
    cpx     #YB_TIMER
    bne     :+
    jmp     ybTick              ; tail call
:
    cpx     #YB_SCRIPT_TIMER
    bne     notTimer
    jmp     ybOutroStep         ; tail call
notTimer:
    jmp     defaultEventHandler ; tail call
hole:                           ; fell in the hole: once only (after
    ldx     #0                  ;   the outro Nibble may climb out and
    jsr     clearRegion         ;   drop back in to leave)
    jmp     lockInput           ; tail call
tuneEnd:
    cpx     #TUNE_BOSS
    bne     notBoss
    lda     ybWait
    cmp     #YB_WAIT_TUNE
    bne     tuneDone
    lda     #0                  ; intro tune over: roll, controls back
    sta     ybWait
    jmp     unlockInput         ; tail call
tuneDone:
    rts
notBoss:
    lda     ybPhase
    cmp     #YB_PHASE_SONG
    bne     default
    lda     #YB_PHASE_CHEER     ; outro tune over: pause, then cheer
    sta     ybPhase
    bne     outroTimer          ; (always)
start:
    lda     #0
    sta     ybMusicDone
    lda     #FRIEND_TICKS
    sta     ybFriendWait
    ldx     #YB_FRIEND_X        ; the caged friend, hopping
    ldy     #YB_FRIEND_Y
    lda     #FRIEND_YELLOW_WORLD
    jsr     addFriend
    ldx     #0
    ldy     #REGION_YELLOW_HOLE
    jsr     setRegion
    lda     #1                  ; every tick
    ldx     #YB_TIMER
    ldy     #0
    jsr     startTimer
    ldx     #YB_SPRITE
    lda     #<yellowBoulder
    sta     spriteArtLo,x
    lda     #>yellowBoulder
    sta     spriteArtHi,x
    lda     #YELLOW_BOULDER_WIDTH
    sta     spriteArtStride,x
    lda     #YB_SIZE
    sta     spriteW,x
    sta     spriteH,x
    lda     #0
    sta     spriteSrcY,x
    jmp     ybIntro             ; tail call
place:
    lda     ybPhase
    cmp     #YB_PHASE_SPIN
    bcs     done                ; (the outro: no more boulder)
    lda     playerStartX        ; respawned at the start: the intro again
    cmp     levelStartX
    bne     :+
    lda     playerStartY
    cmp     levelStartY
    bne     :+
    jmp     ybIntro             ; tail call
:
    jmp     ybPlace             ; tail call (at a checkpoint)
default:
    jmp     defaultEventHandler ; tail call
outroTimer:
    lda     #YB_OUTRO_DELAY
    ldx     #YB_SCRIPT_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
done:
    rts
.endproc

; YB_SCRIPT_TIMER: the next outro step
.proc   ybOutroStep
    lda     ybPhase
    cmp     #YB_PHASE_SMASHED
    bne     :+
    lda     #YB_PHASE_SONG      ; paused: the happy title tune
    sta     ybPhase
    lda     #TUNE_TITLE
    jmp     playTune            ; tail call
:
    cmp     #YB_PHASE_CHEER
    bne     done
    lda     #YB_PHASE_RUNOFF    ; paused: cheer, run off
    sta     ybPhase
    ldx     #YB_FRIEND
    lda     #FRIEND_CHEER
    sta     friendState,x
    lda     #0
    sta     friendHopPos,x
done:
    rts
.endproc

; The boulder smashes into the cage: the cage gone, the friend stands on
; the floor, the boulder spins in place (ybSpinStep)
.proc   ybSmash
    lda     spriteY+YB_SPRITE   ; its row, for the blinks
    sta     ybSpinRow
    lda     #0
    sta     ybSpinCount
    lda     #YB_SPIN_TICKS
    sta     ybSpinTicks
    lda     #SND_CRACK
    jsr     playSound
    jsr     lockInput           ; (already locked, in the hole)
    lda     #YB_CAGE_X
    sta     swapX
    lda     #YB_CAGE_Y
    sta     swapY
    lda     #YB_CAGE_W
    sta     swapW
    lda     #YB_CAGE_H
    sta     swapH
    lda     #YB_CAGE_COLOR
    ldx     levelBgColor
    jsr     swapColorRect
    ldx     #YB_FRIEND
    lda     #FRIEND_STAND
    sta     friendState,x
    lda     #YB_FREE_Y
    sta     actorY,x
    sta     friendBaseY,x
    lda     #YB_PHASE_SPIN
    sta     ybPhase
    rts
.endproc

; Every tick while YB_PHASE_SPIN: the next frame with a bubble
; (YB_SPIN_STEPS), then blinks (YB_BLINK_STEPS, ending hidden); then
; gone: pause, then the outro tune
.proc   ybSpinStep
    dec     ybSpinTicks
    bne     done
    inc     ybSpinCount
    lda     ybSpinCount
    cmp     #YB_SPIN_STEPS+1
    bcs     blink
    lda     #YB_SPIN_TICKS
    sta     ybSpinTicks
    lda     spriteSrcX+YB_SPRITE ; next frame (rolling right)
    clc
    adc     #YB_SIZE
    and     #YELLOW_BOULDER_WIDTH-1
    sta     spriteSrcX+YB_SPRITE
    jmp     playBubble          ; tail call
blink:
    cmp     #YB_SPIN_STEPS+YB_BLINK_STEPS+1
    bcs     gone
    ldx     #YB_BLINK_TICKS
    stx     ybSpinTicks
    sec
    sbc     #YB_SPIN_STEPS      ; 1, 2, ...: odd hidden, even shown
    lsr
    lda     #SPRITE_HIDDEN
    bcs     :+
    lda     ybSpinRow
:
    sta     spriteY+YB_SPRITE
done:
    rts
gone:
    lda     #SPRITE_HIDDEN
    sta     spriteY+YB_SPRITE
    lda     #YB_PHASE_SMASHED
    sta     ybPhase
    lda     #YB_OUTRO_DELAY
    ldx     #YB_SCRIPT_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
.endproc

; A friend step (every FRIEND_TICKS ticks): once the friend has run off,
; the yellow world is beaten and the controls come back
.proc   ybFriendStep
    dec     ybFriendWait
    bne     done
    lda     #FRIEND_TICKS
    sta     ybFriendWait
    jsr     updateFriends
    bne     done
    lda     ybPhase
    cmp     #YB_PHASE_RUNOFF
    bne     done
    lda     #YB_PHASE_DONE
    sta     ybPhase
    lda     bossesDefeated      ; beaten: the warp's yellow hole fills in
    ora     #DEFEATED_YELLOW
    sta     bossesDefeated
    ldx     #YB_PLUG_X          ; his way out plugged
    ldy     #YB_PLUG_Y
    lda     #YB_ROCK_COLOR
    jsr     setPixel
    jmp     unlockInput         ; tail call
done:
    rts
.endproc

; Intro: lock until Nibble lands (ybTick), the boulder hidden
.proc   ybIntro
    jsr     lockInput
    lda     #YB_PHASE_FALL
    sta     ybPhase
    lda     #SPRITE_HIDDEN
    sta     spriteY+YB_SPRITE
    rts
.endproc

; Nibble landed: the boulder appears YB_DROP_RISE rows above its resting
; place at YB_DROP_X
.proc   ybDropStart
    lda     #YB_DROP_X
    sta     ybDistHi
    lda     #0
    sta     ybDistTop
    sta     ybDistLo
    sta     ybHop
    sta     ybHopStep
    sta     ybDropRow
    lda     #YB_HOP_MIN
    sta     ybHopWait
    jsr     ybPosition          ; column, frame, resting row
    lda     spriteY+YB_SPRITE
    clc
    adc     #YB_DROP_RISE
    sta     ybDropEnd           ; (rows counted from YB_DROP_RISE above 0)
    lda     #<-YB_DROP_RISE
    sta     spriteY+YB_SPRITE
    lda     #YB_DROP_TICKS
    sta     ybDropTicks
    lda     #YB_PHASE_DROP
    sta     ybPhase
    rts
.endproc

; A drop step: 2 rows down; landed: thunk, the run. The first time
; TUNE_BOSS plays and the controls stay locked until it ends, when the
; boulder rolls; later the controls come back at once and it rolls after
; YB_WAIT
.proc   ybDropStep
    dec     ybDropTicks
    bne     done
    lda     #YB_DROP_TICKS
    sta     ybDropTicks
    lda     ybDropRow
    clc
    adc     #2
    sta     ybDropRow
    cmp     ybDropEnd
    bcs     landed
    sec
    sbc     #YB_DROP_RISE
    sta     spriteY+YB_SPRITE
done:
    rts
landed:
    jsr     ybPosition          ; resting row
    lda     #SND_BUMP
    jsr     playSound
    lda     #YB_PHASE_RUN
    sta     ybPhase
    bit     ybMusicDone
    bmi     again
    lda     #$80
    sta     ybMusicDone
    lda     #YB_WAIT_TUNE
    sta     ybWait
    lda     #TUNE_BOSS
    jmp     playTune            ; tail call
again:
    lda     #YB_WAIT
    sta     ybWait
    jmp     unlockInput         ; tail call
.endproc

; The boulder YB_GAP columns behind Nibble, waiting YB_WAIT ticks
.proc   ybPlace
    lda     #YB_PHASE_RUN
    sta     ybPhase
    jsr     ybPlayerDist
    sec
    sbc     #YB_GAP
    sta     ybDistHi
    lda     #0
    sbc     #0                  ; $FF if behind distance 0
    sta     ybDistTop
    lda     #0
    sta     ybDistLo
    sta     ybHopStep
    sta     ybHop
    lda     #YB_WAIT
    sta     ybWait
    lda     #YB_HOP_MIN
    sta     ybHopWait
    jmp     ybPosition          ; tail call
.endproc

; A = Nibble's distance: his column, + 128 if he's on lap 2 (below the
; first lap's floor: row >= YB_TOP + 4 + column / 8)
.proc   ybPlayerDist
    lda     playerXHi
    lsr
    lsr
    lsr
    clc
    adc     #YB_TOP+4
    sta     ybTemp
    lda     playerYHi
    cmp     ybTemp
    lda     playerXHi
    bcc     done                ; lap 1
    ora     #$80
done:
    rts
.endproc

; Sprite from the distance: column, frame, row (its bottom row on the
; floor under its bottom left pixel, distance + 2, so it never sinks into
; the step it's leaving), minus the hop
.proc   ybPosition
    ldx     #YB_SPRITE
    lda     ybDistHi
    and     #LEVEL_WIDTH-1
    sta     spriteX,x
    lda     ybDistHi            ; frame ((distance - YB_DROP_X) / 2) & 7,
    sec                         ;   8 columns each (upright at YB_DROP_X)
    sbc     #YB_DROP_X
    and     #$0E
    asl
    asl
    sta     spriteSrcX,x
    lda     ybDistHi            ; (distance + 2) / 8, signed
    clc
    adc     #2
    sta     ybTemp
    lda     ybDistTop
    adc     #0
    ldy     #3
shift:
    cmp     #$80
    ror
    ror     ybTemp
    dey
    bne     shift
    lda     ybTemp
    clc
    adc     #YB_TOP-YB_SIZE
    sec
    sbc     ybHop
    sta     spriteY,x
    rts
.endproc

; YB_TIMER, every tick: friend steps; the boulder waits, rolls, hops,
; smashes into the cage; touches
.proc   ybTick
    lda     #1
    ldx     #YB_TIMER
    ldy     #0
    jsr     startTimer
    jsr     ybFriendStep
    lda     ybPhase
    cmp     #YB_PHASE_RUN
    beq     run
    cmp     #YB_PHASE_DROP
    bne     :+
    jmp     ybDropStep          ; tail call
:
    cmp     #YB_PHASE_SPIN
    bne     :+
    jmp     ybSpinStep          ; tail call
:
    cmp     #YB_PHASE_FALL
    bne     notFall
    bit     playerFlags
    bpl     notFall             ; still falling
    jmp     ybDropStart         ; tail call (landed)
notFall:
    rts
run:
    lda     ybWait
    beq     roll
    cmp     #YB_WAIT_TUNE
    beq     :+                  ; until the intro tune ends
    dec     ybWait
:
    jmp     ybTouch             ; tail call
roll:
    lda     ybDistLo
    clc
    adc     #YB_SPEED
    sta     ybDistLo
    lda     ybDistHi
    adc     #0
    sta     ybDistHi
    lda     ybDistTop
    adc     #0
    sta     ybDistTop
    bmi     hop                 ; still behind distance 0
    bne     smash               ; (past 255)
    lda     ybDistHi
    cmp     #YB_CAGE_HIT
    bcs     smash
hop:
    lda     ybHopStep
    bne     hopping
    dec     ybHopWait
    bne     position
    lda     ybDistTop           ; near the end: no new hops
    bne     :+
    lda     ybDistHi
    cmp     #YB_NO_HOP
    bcc     :+
    inc     ybHopWait           ; (try again next tick)
    bne     position
:
    lda     #1                  ; take off
    sta     ybHopStep
    bne     step                ; (always)
hopping:
    dec     ybHopTicks
    bne     position
    inc     ybHopStep
step:
    lda     #YB_HOP_TICKS
    sta     ybHopTicks
    ldy     ybHopStep
    lda     ybHopRows-1,y
    sta     ybHop
    bne     position
    lda     #0                  ; landed: thunk, wait for the next hop
    sta     ybHopStep
    jsr     random
    and     #YB_HOP_RANDOM
    clc
    adc     #YB_HOP_MIN
    sta     ybHopWait
    lda     #SND_BUMP
    jsr     playSound
position:
    jsr     ybPosition
    jsr     ybPassed
    jmp     ybTouch             ; tail call
smash:
    jmp     ybSmash             ; tail call
.endproc

; The boulder rolled past Nibble without touching him (its left edge
; beyond his distance): he dies anyway
.proc   ybPassed
    bit     playerActive
    bpl     done
    lda     ybDistTop
    bne     done                ; behind distance 0
    jsr     ybPlayerDist
    cmp     ybDistHi
    bcs     done                ; not past him
    lda     #DEATH_BOULDER
    jmp     killPlayer          ; tail call
done:
    rts
.endproc

; Rows up for each hop step (YB_HOP_TICKS each); 0 = landed
ybHopRows:      .byte   1, 2, 2, 3, 3, 3, 3, 2, 2, 1, 0

; Kill Nibble if a pixel of the boulder's art (not transparent) covers his
.proc   ybTouch
    bit     playerActive
    bpl     done
    ldx     #YB_SPRITE
    lda     playerXHi
    sec
    sbc     spriteX,x
    and     #LEVEL_WIDTH-1
    cmp     #YB_SIZE
    bcs     done                ; not in its columns
    sta     ybTemp
    lda     playerYHi
    sec
    sbc     spriteY,x
    cmp     #YB_SIZE
    bcs     done                ; not in its rows
    lsr                         ; byte row, carry = bottom pixel
    tay
    lda     #0
    ror
    sta     ybOdd
    tya                         ; art byte: row * 64 + frame + column
    asl
    asl
    asl
    asl
    asl
    asl
    clc
    adc     spriteSrcX,x
    adc     ybTemp
    tay
    lda     yellowBoulder,y
    bit     ybOdd
    bpl     :+
    lsr
    lsr
    lsr
    lsr
:
    and     #$0F
    cmp     levelBgColor
    beq     done
    lda     #DEATH_BOULDER
    jmp     killPlayer          ; tail call
done:
    rts
.endproc

;-----------------------------------------------------------------------------
; warpEvents
;
; Event handler for level_warp (pick a world). The first time it starts in
; a game (warpVisited bit 7 clear; gameStart clears it), Nibble's friends
; appear on row WARP_FRIEND_Y above the 4 holes and fall straight down
; them (FRIEND_FALL, WARP_FRIEND_TIMER), gone once below the playfield.
; Later visits show no friends. Positions/colors: warpFriend* tables
;-----------------------------------------------------------------------------

WARP_FRIEND_TIMER   = 1         ; timer (0 is the tune)
WARP_FALL_DELAY     = 30        ; ticks (1/2 sec) shown on row WARP_FRIEND_Y
                                ; before they fall

.proc   warpEvents

    cmp     #EVT_LEVEL_START
    bne     notStart
    jmp     warpInit            ; tail call
notStart:
    cmp     #EVT_FALL_OFF
    bne     notFall
    jmp     warpFallOff         ; tail call
notFall:
    cmp     #EVT_TIMER
    bne     default
    cpx     #WARP_FRIEND_TIMER
    bne     default
    jmp     warpFriendStep      ; tail call
default:
    jmp     defaultEventHandler ; tail call

.endproc

; EVT_FALL_OFF (X = column): the hole picks the world. Columns 0-9, 10-19,
; 20-29 and 30+ go to warpLevel entries 0..3 (level sound, like
; advanceLevel)
.proc   warpFallOff

    txa
    ldy     #0
loop:
    cmp     #WARP_HOLE_WIDTH
    bcc     found
    sbc     #WARP_HOLE_WIDTH    ; (carry set)
    iny
    cpy     #WARP_HOLES-1
    bcc     loop                ; the last entry takes the rest
found:
    lda     warpLevel,y
    sta     warpIndex
    lda     #SND_LEVEL
    jsr     playSound
    lda     warpIndex
    jmp     startLevel          ; tail call

.endproc

; Level start: fill in the holes of the beaten worlds (copy columns +64,
; rows WARP_FILL_Y..47) with their friend hopping on top; on the first
; visit, the friends start falling
.proc   warpInit

    ldy     #0
filledLoop:
    sty     warpIndex
    lda     warpHoleBit,y
    and     bossesDefeated
    beq     nextHole            ; not beaten: still open
    tya                         ; left column = hole * WARP_HOLE_WIDTH
    asl
    asl
    adc     warpIndex           ; * 5 (carry clear: small)
    asl                         ; * 10
    .assert WARP_HOLE_WIDTH = 10, error, "warpInit multiplies by 10"
    sta     areaDstX
    adc     #WARP_FILL_SRC      ; (carry clear)
    sta     areaSrcX
    lda     #WARP_FILL_Y
    sta     areaSrcY
    sta     areaDstY
    lda     #WARP_HOLE_WIDTH
    sta     areaW
    lda     #PLAYFIELD_HEIGHT-WARP_FILL_Y
    sta     areaH
    jsr     copyArea
    ldy     warpIndex           ; its friend, hopping on top
    lda     warpFriendColor,y
    ldx     warpFriendX,y
    ldy     #WARP_HOP_Y
    jsr     addFriend
    ldy     warpIndex
nextHole:
    iny
    cpy     #WARP_HOLES
    bcc     filledLoop

    bit     warpVisited
    bmi     startFriends        ; seen them fall already
    lda     #$80
    sta     warpVisited
    ldy     #0
loop:
    sty     warpIndex
    lda     warpFriendColor,y
    ldx     warpFriendX,y
    ldy     #WARP_FRIEND_Y
    jsr     addFriend           ; X = its index
    lda     #FRIEND_STAND       ; still until the delay is up
    sta     friendState,x
    ldy     warpIndex
    iny
    cpy     #WARP_FRIENDS
    bcc     loop
startFriends:
    lda     friendCount
    beq     done                ; no friends here
    lda     #WARP_FALL_DELAY
    ldx     #WARP_FRIEND_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
done:
    rts

.endproc

; WARP_FRIEND_TIMER: the first time (delay up) standing friends start to
; fall; move the friends until they've all fallen out of sight (then the
; timer stops)
.proc   warpFriendStep

    ldx     friendCount
    beq     update
    dex
loop:
    lda     friendState,x
    cmp     #FRIEND_STAND
    bne     next
    lda     #FRIEND_FALL
    sta     friendState,x
next:
    dex
    bpl     loop
update:
    jsr     updateFriends
    beq     done                ; all gone
    lda     #FRIEND_TICKS
    ldx     #WARP_FRIEND_TIMER
    ldy     #0
    jmp     startTimer          ; tail call
done:
    rts

.endproc

;-----------------------------------------------------------------------------
; ghostEvents
;
; Event handler for the levels with "ghosts" (level_blue_2, level_blue_3):
; timed color swaps, each started by its own switch and run on its own
; timer, so a level's ghosts can run at once. Pressing a switch swaps
; ghostFrom to ghostTo in its rectangle (with a clunk) for ghostSeconds
; seconds, clinking each second, with 2 extra quick clinks in the last
; second (every GHOST_QUICK_TICKS), then swaps back with a clunk. Presses
; during that are ignored; the switch re-arms once it has swapped back.
;
; The ghost* tables have a row per ghost for every level that uses them
; (ghostLevel = its levelId). A level's rows must be next to each other,
; at most GHOST_MAX of them (one timer each; the debug build checks both
; and BRKs at EVT_LEVEL_START). EVT_LEVEL_START finds them
; (ghostFirst, ghostLevelCount); the level's ghost k (row ghostFirst + k)
; uses timer GHOST_TIMER + k.
;   blue_2 ledge   upper switch: the 3 pink (shadow) platforms turn
;                  medium blue (solid)
;   blue_2 doors   lower switch: the 6 medium blue doors turn pink (open)
;   blue_3: pink ledges turn medium blue (solid),
;   medium blue doors turn pink (open):
;     top        top left switch: the top middle ledge (row 12)
;     middle     top right switch: the horizontal door (row 18) opens
;     bottom     lower middle switch: the 2 bottom ledges (row 37)
;     door       lower left switch: the medium blue door (column 73,
;                rows 32..42) turns pink (open)
; A door closing on the player pushes them right (ghostPushOut), so the
; column right of every door must be open. A level's rectangles don't
; overlap, so each swap only sees its own pixels; the solid color must be
; unused elsewhere in the rectangle.
;-----------------------------------------------------------------------------

GHOST_TIMER         = 1         ; a level's ghost k uses timer GHOST_TIMER + k (0 = tune)
GHOST_MAX           = TIMER_COUNT - GHOST_TIMER ; ghosts per level
GHOST_STEP_TICKS    = 60        ; 1 second per step...
GHOST_QUICK_STEPS   = 3         ; ...but the last second is 3 quick steps
GHOST_QUICK_TICKS   = 20        ;   of 20 ticks (2 extra clinks in it)
.assert GHOST_QUICK_STEPS * GHOST_QUICK_TICKS = GHOST_STEP_TICKS, error, "quick steps must fill the last second"

;                       blue_2          blue_3
;                       ledge   doors   top     middle  bottom  door
ghostLevel:     .byte   8,      8,      9,      9,      9,      9,      10      ; levelId (build.bat --id)
ghostSwitchX:   .byte   22,     71,     13,     116,    52,     32,     35      ; objX of the switch that starts it
ghostSeconds:   .byte   8,      8,      8,      8,      8,      8,      8       ; time swapped (2..)
ghostFrom:      .byte   $B,     $6,     $B,     $6,     $B,     $6,     0       ; color while armed
ghostTo:        .byte   $6,     $B,     $6,     $B,     $6,     $B,     0       ; color while running
                                                                                ; (from = to: timer only, no swap)
;   pink $B = open (the shadow color), medium blue $6 = solid (a solid
;   ledge, or a closed door)
ghostRectX:     .byte   20,     15,     62,     62,     38,     73,     0       ; blue_2 ledge: columns 20..60, row 11
ghostRectY:     .byte   11,     32,     12,     18,     37,     31,     0       ; blue_2 doors: columns 15..59, rows 32..40
ghostRectW:     .byte   41,     45,     7,      7,      33,     1,      1       ; blue_3: ledges 62..68 rows 12, 18;
ghostRectH:     .byte   1,      9,      1,      1,      1,      12,     1       ;   38..70 row 37; door column 73, rows 31..42
                                                                                ; blue_boss: timer only, the switch's
                                                                                ;   cooldown (gray while it runs)
GHOST_COUNT = * - ghostRectH
.assert ghostRectH - ghostRectW = GHOST_COUNT, error, "ghost tables differ in length"
.assert ghostRectX - ghostTo = GHOST_COUNT, error, "ghost tables differ in length"
.assert ghostFrom - ghostSeconds = GHOST_COUNT, error, "ghost tables differ in length"
.assert ghostSeconds - ghostSwitchX = GHOST_COUNT, error, "ghost tables differ in length"
.assert ghostSwitchX - ghostLevel = GHOST_COUNT, error, "ghost tables differ in length"

.proc   ghostEvents

    cmp     #EVT_LEVEL_START
    bne     notStart
    lda     #0                  ; all armed (the level copy is fresh)
    sta     ghostLevelCount
    ldy     #GHOST_COUNT-1
:
    sta     ghostStepsLeft,y
    dey
    bpl     :-
    txa                         ; X = levelId: find its first row...
    ldy     #0
findFirst:
    cmp     ghostLevel,y
    beq     first
    iny
    cpy     #GHOST_COUNT
    bcc     findFirst
    rts                         ; none: no ghosts in this level
first:
    sty     ghostFirst
countRows:                      ; ...and count its rows
    inc     ghostLevelCount
    iny
    cpy     #GHOST_COUNT
    bcs     counted             ; last row
    cmp     ghostLevel,y
    beq     countRows
counted:
.if ::DEBUG
    ; Check the tables: BRK if this level has more than GHOST_MAX rows
    ; (Y = the row after them) or more rows after another level's (split
    ; rows, Y = the stray row). Either would be ignored silently
    ldx     ghostLevelCount
    cpx     #GHOST_MAX+1
    bcs     badTables           ; too many: more than its timers
split:
    cpy     #GHOST_COUNT
    bcs     tablesOk
    cmp     ghostLevel,y
    beq     badTables           ; the level's rows aren't together
    iny
    bne     split
badTables:
    brk
tablesOk:
    jmp     ghostCheckRows      ; tail call: each row matches the art
.else
    rts
.endif

notStart:
    cmp     #EVT_SWITCH
    bne     notSwitch
    stx     ghostSwitchObj
    lda     objX,x              ; which switch?
    ldy     ghostFirst
    ldx     ghostLevelCount
    beq     plainSwitch         ; no ghosts in this level
find:
    cmp     ghostSwitchX,y
    beq     found
    iny
    dex
    bne     find
plainSwitch:                    ; not a ghost switch: the default
    lda     #EVT_SWITCH
    ldx     ghostSwitchObj
    jmp     defaultEventHandler ; tail call
found:
    lda     ghostStepsLeft,y
    bne     done                ; already running: ignore the press
    sty     ghostIndex          ;   (no flash: shows it isn't armed)
    ldx     ghostSwitchObj      ; flash + click (the clunk replaces it),
    txa                         ;   then off (gray) while it runs
    sta     ghostObj,y
    jsr     pressSwitch
    ldx     ghostSwitchObj
    jsr     switchOff
    ldy     ghostIndex
    lda     ghostSeconds,y      ; timer steps: a second each, the last
    clc                         ;   one in quick steps
    adc     #GHOST_QUICK_STEPS-1
    sta     ghostStepsLeft,y
    lda     ghostFrom,y         ; armed -> running color
    ldx     ghostTo,y
    jmp     ghostSwap           ; tail call

notSwitch:
    cmp     #EVT_TIMER
    bne     default
    cpx     #GHOST_TIMER
    bcc     default             ; (timer 0: tunes, A = EVT_TIMER)
    txa
    sec
    sbc     #GHOST_TIMER        ; A = the level's ghost number
    cmp     ghostLevelCount
    bcs     notMine             ; not one of this level's ghost timers
    clc
    adc     ghostFirst
    tax                         ; X = its row
    stx     ghostIndex
    dec     ghostStepsLeft,x
    beq     back
    lda     #SND_CLINK          ; another step gone
    jsr     playSound
    jmp     ghostTimer          ; tail call
back:
    ldy     ghostIndex          ; running -> armed color, re-armed: the
    ldx     ghostObj,y          ;   switch on again
    jsr     switchOn
    ldy     ghostIndex
    lda     ghostTo,y
    ldx     ghostFrom,y
    jmp     ghostSwap           ; tail call
notMine:
    lda     #EVT_TIMER          ; (X is still the timer)
default:
    jmp     defaultEventHandler ; tail call
done:
    rts

.endproc

.if ::DEBUG
;-----------------------------------------------------------------------------
; ghostCheckRows (debug build, from ghostEvents' EVT_LEVEL_START)
;
; Check each of the level's ghost rows against the level's art, which
; is easy to change without updating the row (a moved switch or ghost
; just silently does nothing). BRK with Y = the row and:
;   A = 1   no switch object has objX = ghostSwitchX
;   A = 2   no ghostFrom pixel in the row's rectangle
;-----------------------------------------------------------------------------

.proc   ghostCheckRows

    lda     ghostLevelCount
    beq     done                ; no ghosts in this level
    sta     ghostCheckLeft
    lda     ghostFirst
    sta     ghostCheckRow
rowLoop:
    ldy     ghostCheckRow

    ldx     #0                  ; its switch?
findSwitch:
    cpx     objCount
    bcs     noSwitch
    lda     objType,x
    cmp     #OBJ_SWITCH
    bne     nextObject
    lda     objX,x
    cmp     ghostSwitchX,y
    beq     haveSwitch
nextObject:
    inx
    bne     findSwitch
noSwitch:
    lda     #1                  ; A = 1: switch missing (Y = row)
    brk

haveSwitch:                     ; a pixel to swap in its rectangle?
    lda     ghostFrom,y
    cmp     ghostTo,y
    beq     rowOk               ; timer only: no art to check
    lda     ghostRectY,y
    sta     ghostCheckY
    lda     ghostRectH,y
    sta     ghostCheckH
pixelRow:
    ldy     ghostCheckRow
    lda     ghostRectX,y
    sta     ghostCheckX
    lda     ghostRectW,y
    sta     ghostCheckW
pixel:
    ldx     ghostCheckX
    ldy     ghostCheckY
    jsr     isSolid             ; A = its color
    ldy     ghostCheckRow
    cmp     ghostFrom,y
    beq     rowOk
    inc     ghostCheckX
    dec     ghostCheckW
    bne     pixel
    inc     ghostCheckY
    dec     ghostCheckH
    bne     pixelRow
    lda     #2                  ; A = 2: nothing to swap (Y = row)
    brk

rowOk:
    inc     ghostCheckRow
    dec     ghostCheckLeft
    bne     rowLoop
done:
    rts

.endproc

ghostCheckRow:  .byte   0       ; ghostCheckRows: row being checked
ghostCheckLeft: .byte   0       ;   rows left
ghostCheckX:    .byte   0       ;   pixel being read
ghostCheckY:    .byte   0
ghostCheckW:    .byte   0       ;   columns left in the pixel row
ghostCheckH:    .byte   0       ;   pixel rows left
.endif

; Swap color A to color X in ghost ghostIndex's rectangle with a clunk
; (pushing the player out if it closed on them; no swap for a timer-only
; row, ghostFrom = ghostTo), then, if steps are left, start the next step
.proc   ghostSwap
    pha
    ldy     ghostIndex
    lda     ghostFrom,y         ; timer only (from = to): nothing to swap
    cmp     ghostTo,y
    beq     noSwap
    lda     ghostRectX,y
    sta     swapX
    lda     ghostRectY,y
    sta     swapY
    lda     ghostRectW,y
    sta     swapW
    lda     ghostRectH,y
    sta     swapH
    pla
    jsr     swapColorRect
    bcc     sound               ; player not inside something solid
    jsr     ghostPushOut        ; e.g. a door closed on them
    jmp     sound
noSwap:
    pla
sound:
    lda     #SND_CLUNK
    jsr     playSound
    ldx     ghostIndex
    lda     ghostStepsLeft,x
    beq     done                ; swapped back: nothing more to time
    jmp     ghostTimer          ; tail call
done:
    rts
.endproc

; The player is inside something a ghost swap made solid (a door closed on
; them): push them one column right (the ghost levels keep it open right of
; every door; right, not left, so blue_2's last door can't be used to skip
; to the exit), or else one row down (a ledge under a switch turning solid
; as they bump it: blue_boss). Crushed if both are solid
.proc   ghostPushOut
    ldx     playerXHi
    inx
    ldy     playerYHi
    jsr     isSolid             ; (wraps the column, keeps X and Y)
    bcc     right
    dex                         ; the player's column, a row down
    iny
    jsr     isSolid
    bcs     crush
    sty     playerYHi
    rts
right:
    txa
    and     #LEVEL_WIDTH-1
    sta     playerXHi
    rts
crush:
    lda     #DEATH_CRUSH
    jmp     killPlayer          ; tail call
.endproc

; Start ghost ghostIndex's timer (GHOST_TIMER + its number in the level)
; for its next step (quick in the last second)
.proc   ghostTimer
    ldx     ghostIndex
    lda     #GHOST_STEP_TICKS
    ldy     ghostStepsLeft,x
    cpy     #GHOST_QUICK_STEPS+1
    bcs     :+                  ; not the last second yet
    lda     #GHOST_QUICK_TICKS
:
    pha
    txa
    sec
    sbc     ghostFirst          ; the level's ghost number
    clc
    adc     #GHOST_TIMER
    tax                         ; X = its timer
    pla
    ldy     #0
    jmp     startTimer          ; tail call
.endproc

;-----------------------------------------------------------------------------
; Timers
;
; TIMER_COUNT level timers counting down once per tick (60 per second).
; startTimer: start timer X (0..TIMER_COUNT-1) at A (low), Y (high) ticks;
; 0 stops it. When a timer reaches 0 it posts EVT_TIMER (X = timer).
; startLevel stops them all.
;-----------------------------------------------------------------------------

.proc   startTimer
    sta     timerLo,x
    tya
    sta     timerHi,x
    rts
.endproc

.proc   updateTimers

    ldx     #TIMER_COUNT-1
loop:
    lda     timerLo,x
    bne     count
    lda     timerHi,x
    beq     next                ; stopped
    dec     timerHi,x
count:
    dec     timerLo,x
    bne     next
    lda     timerHi,x
    bne     next
    stx     timerIndex          ; reached 0
    lda     #EVT_TIMER
    jsr     postEvent           ; X = timer
    ldx     timerIndex
next:
    dex
    bpl     loop
    rts

.endproc

;-----------------------------------------------------------------------------
; checkMachine
;
; Needs an Apple IIe or newer for vsync (ProDOS MACHID bit 7 = 0 on a II
; or II+). Otherwise: a message, then quit on a key press (doesn't return)
;-----------------------------------------------------------------------------

.proc   checkMachine

    lda     MACHID
    bpl     tooOld              ; II or II+
    rts

tooOld:
    jsr     textScreen
    jsr     inlinePrint         ; uppercase: a II or II+ has no lowercase
    .byte   "HALF BYTE HERO REQUIRES AN APPLE IIE",13
    .byte   "OR NEWER.",13,13,0
    jmp     pressKeyToExit

.endproc

;-----------------------------------------------------------------------------
; textScreen
;
; 40 column text page 1, cleared (for the startup error messages)
;-----------------------------------------------------------------------------

.proc   textScreen

    sta     TXTSET
    sta     LOWSCR
    jmp     HOME                ; tail call

.endproc

;-----------------------------------------------------------------------------
; pressKeyToExit
;
; Print "PRESS ANY KEY TO EXIT", wait for a key and quit to ProDOS
; (doesn't return)
;-----------------------------------------------------------------------------

.proc   pressKeyToExit

    jsr     inlinePrint
    .byte   "PRESS ANY KEY TO EXIT",0
    bit     KBDSTRB             ; ignore a key pressed earlier
    jsr     RDKEY
    jmp     quit

.endproc

.include "inline_print.asm"

;-----------------------------------------------------------------------------
; Quit
;
;   Exit to ProDos
;-----------------------------------------------------------------------------
.proc quit

    sta         LOWSCR          ; page 1
    sta         TXTSET          ; text mode

    jsr         MLI
    .byte       CMD_QUIT
    .word       quit_params
    brk                         ; QUIT doesn't return; stop here if it fails

quit_params:
    .byte       4               ; 4 parameters
    .byte       0               ; 0 is the only quit type
    .word       0               ; Reserved pointer for future use (what future?)
    .byte       0               ; Reserved byte for future use (what future?)
    .word       0               ; Reserved pointer for future use (what future?)

.endproc

;-----------------------------------------------------------------------------
; Global Data
;-----------------------------------------------------------------------------

machineType:    .byte   MACHINE_IIE     ; set by initMachine
screenPage:     .byte   $00     ; Either $00 or $04 to add to line page
scrollOffset:   .byte   0       ; buffer column at left edge, 0..127
cameraMode:     .byte   CAMERA_FOLLOW   ; CAMERA_* (updateScrollOffset)
cameraTarget:   .byte   0       ; left column to slide to
cameraTimer:    .byte   0       ; ticks to the next column

inputState:     .byte   0       ; INPUT_* bits held this tick
inputPrev:      .byte   0       ; INPUT_* bits held last tick

paddleTaps:     .byte   1       ; taps paddle 0 was still running (0..2)
tapCompare:     .byte   0       ; drawScreen pass for next paddle tap
paddleInput:    .byte   INPUT_LEFT, 0, INPUT_RIGHT  ; indexed by paddleTaps
joystickFound:  .byte   $80     ; bit 7 set if a joystick (set by detectJoystick)
keyDir:         .byte   0       ; INPUT_LEFT / INPUT_RIGHT from the arrow keys
inputLocked:    .byte   0       ; bit 7 set while the controls are locked

playerXHi:      .byte   20      ; level column 0..127 (drives scrolling)
playerXLo:      .byte   0       ; subpixel (1/256 cell)
playerYHi:      .byte   20      ; row 0..47
playerYLo:      .byte   0       ; subpixel (1/256 row), 0 when grounded
playerVX:       .byte   0       ; signed, 1/256 cell per tick (-$55..$55)
playerVYLo:     .byte   0       ; last Y velocity applied, signed 8.8
playerVYHi:     .byte   0       ;   (informational, 0 when grounded)
playerFlags:    .byte   FLAG_GROUND     ; FLAG_GROUND | FLAG_RISING
playerJumpIdx:  .byte   NOT_JUMPING     ; next jumpVel entry
playerCoyote:   .byte   0       ; ticks left to jump after walking off ledge
playerJumpBuffer:   .byte   0   ; ticks left on a buffered jump press
playerHitSpike: .byte   0       ; non-zero if a spike was touched this tick
playerStartX:   .byte   0       ; respawn column (level start or checkpoint)
playerStartY:   .byte   0       ; respawn row
playerActive:   .byte   $80     ; bit 7 set while alive and on the playfield
playerMinX:     .byte   0       ; leftmost column the player may walk into
                                ;   (0 = none; a boss; startLevel clears it)
deathTicks:     .byte   0       ; ticks left frozen after a death (gameTick), 0 = playing
bumpSideX:      .byte   0       ; cell walked into this tick (checkSwitch)
bumpSideY:      .byte   $FF     ;   row, $FF = none
bumpHead:       .byte   0       ; non-zero if the head bumped this tick

currentLevel:   .byte   0       ; stored level that is active (0 = title)
warpVisited:    .byte   0       ; bit 7 set once level_warp has started this game (gameStart clears)
bossesDefeated: .byte   0       ; DEFEATED_* bits: worlds whose boss is beaten (gameStart clears)
randomSeed:     .byte   $A5     ; random state (never 0)

; Event queue (postEvent / processEvents): eventTail = oldest event,
; eventHead = next free slot, empty when equal
eventHead:      .byte   0
eventTail:      .byte   0
eventId:        .res    EVENT_QUEUE_SIZE    ; EVT_*
eventX:         .res    EVENT_QUEUE_SIZE    ; parameters
eventY:         .res    EVENT_QUEUE_SIZE
eventTempX:     .byte   0
eventHandler:   .word   defaultEventHandler ; active level's handler (startLevel)
.assert <eventHandler <> $FF, error, "eventHandler must not end a page (JMP indirect bug)"
.if DEBUG
.endif

timerLo:        .res    TIMER_COUNT ; ticks left, 0 = stopped (startTimer)
timerHi:        .res    TIMER_COUNT
timerIndex:     .byte   0       ; timer being updated


soundId:        .byte   0       ; SND_* playing (valid while soundTicks > 0)
soundTicks:     .byte   0       ; ticks left, 0 = silent
soundPitch:     .byte   0       ; delay count (half period ~5 * n + 30 cycles)
soundSlide:     .byte   0       ; added to soundPitch every tick (signed)

; Sound tables, indexed by SND_*
;                       jump    land    ride    crack   crumble death   checkpoint  bump    level   drip    pew     switch  hop     bubble  clunk   clink   click
soundPitchTable:.byte   40,     120,    180,    30,     60,     100,    80,         150,    180,    35,     20,     200,    50,     150,    170,    30,     60
soundSlideTable:.byte   <-2,    8,      0,      6,      10,     6,      <-4,        10,     <-8,    <-6,    8,      <-5,    <-6,    <-12,   5,      0,      0
soundTicksTable:.byte   10,     4,      2,      4,      12,     16,     16,         3,      20,     3,      6,      36,     5,      4,      6,      3,      2
; jump: ~2.2KHz rising, land: ~800Hz falling thud, ride: ~520Hz tick each
; platform move, crack: ~2.8KHz short (ledge stepped on / about to fall),
; crumble: ~1.5KHz falling to ~550Hz (ledge gone), death: ~940Hz falling
; to ~520Hz (spikes, crushed), checkpoint: ~1.2KHz rising to ~3.6KHz,
; bump: ~640Hz short dull thunk (head hits ceiling), level: ~520Hz
; rising to ~2.9KHz (fell into the next level), drip: ~2.5KHz quick
; rising plip (drip on screen reaches the bottom or splashes), pew: ~3.8KHz
; falling to ~1.7KHz (bullet on screen fires), switch: ~480Hz rising to
; ~2.7KHz over 0.6 sec (switch pressed, longest and lowest of the rising
; "good" sounds), hop: ~1.8KHz rising to ~3.2KHz, a quick chirp (title
; friends hopping, shorter than jump), bubble: a low quick rising blub
; (bossRise starts each at a random pitch 120..183, ~810..540Hz, rising
; about a third in 4 ticks), clunk: ~580Hz falling to ~510Hz, short and
; low (ghost ledge turns solid / back), clink: ~2.8KHz very short (ghost
; ledge, each second while solid), click: ~1.5KHz, 2 ticks (a switch
; press that counts: pressSwitch)
SOUND_COUNT = * - soundTicksTable
.assert soundTicksTable - soundSlideTable = SOUND_COUNT, error, "sound tables differ in length"
.assert soundSlideTable - soundPitchTable = SOUND_COUNT, error, "sound tables differ in length"

; Tunes (playTune): every tune's notes, one table per field. A tune is a
; run of notes ending with a 0 length; TUNE_* is the index of its first
; note. Keep the two tables in step.
; pitch = (1020484 / (2 * Hz) - 30) / 5, e.g. C5 523Hz = 189,
; E5 659Hz = 149, G5 784Hz = 124, C6 1047Hz = 92 (within ~10 cents);
; pitch <= ~200, so the lowest note is ~B4
;                       title: C5 E5 G5 C6, a rising arpeggio (title page)
;                       |                               boss: G5 F#5 F5, creeping down,
;                       |                               |       then a tritone drop to C#5
tunePitch:      .byte   189,149,124,92,0,               124,132,140,178,0
tuneTicks:      .byte   8,8,8,24,0,                     12,12,12,40,0
tuneEnd:
TUNE_TITLE      = 0             ; index of each tune's first note
TUNE_BOSS       = 5
.assert tuneEnd - tuneTicks = tuneTicks - tunePitch, error, "tune tables differ in length"
.assert tuneEnd - tuneTicks <= 256, error, "tune tables must fit in 256 bytes"
tuneId:         .byte   0       ; TUNE_* playing
tuneStep:       .byte   0       ; next note (index into tunePitch/tuneTicks)
tunePlaying:    .byte   0       ; bit 7 set while a tune plays

; Actors (drawActors)
actorX:         .res    ACTOR_COUNT     ; level column
actorY:         .res    ACTOR_COUNT     ; row
actorColor:     .res    ACTOR_COUNT, ACTOR_HIDDEN   ; 0..15, ACTOR_HIDDEN
actorIndex:     .byte   0
plotColorValue: .byte   0       ; plotColor's color (0..15)

; Region slots (setRegion / checkRegions)
regionOn:       .res    REGION_COUNT    ; non-zero = watched
regionLeft:     .res    REGION_COUNT
regionRight:    .res    REGION_COUNT
regionTop:      .res    REGION_COUNT
regionBottom:   .res    REGION_COUNT
regionInside:   .res    REGION_COUNT    ; player inside (posted already)
regionIndex:    .byte   0

; Region rectangles for setRegion, indexed by REGION_* (inclusive)
REGION_TITLE    = 0             ; title: stop before the hole
REGION_YELLOW_HOLE = 1          ; yellow boss: in the hole before the cage
;                       title   yellow hole
regionDefLeft:  .byte   72,     119
regionDefRight: .byte   75,     119
regionDefTop:   .byte   31,     43
regionDefBottom:.byte   34,     45

; Art rectangles for copyRect, indexed by RECT_* (rectY and rectHeight in
; pixel rows, both even). The data and its position come from
; imageConvert.py --rect (coordinates in build.bat)
RECT_TITLE_HOLE1 = 0
RECT_TITLE_HOLE2 = 1
RECT_TITLE_HOLE3 = 2
;                       hole1               hole2               hole3
rectSrcLo:      .lobytes titleHole1,        titleHole2,         titleHole3
rectSrcHi:      .hibytes titleHole1,        titleHole2,         titleHole3
rectX:          .byte   TITLE_HOLE1_X,      TITLE_HOLE2_X,      TITLE_HOLE3_X
rectY:          .byte   TITLE_HOLE1_Y,      TITLE_HOLE2_Y,      TITLE_HOLE3_Y
rectWidth:      .byte   TITLE_HOLE1_WIDTH,  TITLE_HOLE2_WIDTH,  TITLE_HOLE3_WIDTH
rectHeight:     .byte   TITLE_HOLE1_HEIGHT, TITLE_HOLE2_HEIGHT, TITLE_HOLE3_HEIGHT
rectEnd:
.assert rectEnd - rectHeight = rectWidth - rectY, error, "rect tables differ in length"
areaSrcX:       .byte   0       ; copyArea parameters
areaSrcY:       .byte   0
areaDstX:       .byte   0
areaDstY:       .byte   0
areaW:          .byte   0
areaH:          .byte   0       ; pixel rows (even)
swapX:          .byte   0       ; swapColorRect parameters
swapY:          .byte   0
swapW:          .byte   0       ; columns (>= 1)
swapH:          .byte   0       ; pixel rows (>= 1, any)
swapFromTop:    .byte   0       ; swapColorRect working values
swapToTop:      .byte   0
swapFromBottom: .byte   0
swapToBottom:   .byte   0
swapRow:        .byte   0
swapRows:       .byte   0
swapCols:       .byte   0
ghostStepsLeft: .res    GHOST_COUNT ; ghostEvents: per ghost row, timer steps left, 0 = armed
ghostIndex:     .byte   0       ; ghostEvents: ghost row being handled
ghostFirst:     .byte   0       ; ghostEvents: the level's first ghost row
ghostLevelCount:.byte   0       ; ghostEvents: the level's number of ghosts (0 = none)
ghostSwitchObj: .byte   0       ; ghostEvents: the switch object pressed
ghostObj:       .res    GHOST_COUNT ; ghostEvents: per ghost row, its switch object
switchPaint:    .byte   0       ; paintSwitch: color
switchIndex:    .byte   0       ; paintSwitch: object
switchRows:     .byte   0       ; paintSwitch: rows left
switchCols:     .byte   0       ; paintSwitch: columns left in the row
bossRiseStep:   .byte   0       ; boss1: byte rows of him showing
bossPhase:      .byte   0       ; boss1: BOSS_PHASE_*
bossPresses:    .byte   0       ; boss1: switch presses so far
bossHurtSteps:  .byte   0       ; boss1: face changes left
bossSrcX:       .byte   0       ; boss1: the copy he rises/sinks from
ybDistLo:       .byte   0       ; yellowBossEvents: the boulder's distance
ybDistHi:       .byte   0       ;   (left column, lap 2 = +128; 8.8 with a
ybDistTop:      .byte   0       ;   sign byte: it can start behind 0)
ybWait:         .byte   0       ;   ticks before it rolls
ybHopWait:      .byte   0       ;   ticks to the next hop
ybHopStep:      .byte   0       ;   hopping: ybHopRows entry + 1, 0 = not
ybHopTicks:     .byte   0       ;   ticks to the next hop step
ybHop:          .byte   0       ;   rows up
ybTemp:         .byte   0
ybOdd:          .byte   0
ybPhase:        .byte   0       ;   YB_PHASE_*
ybMusicDone:    .byte   0       ;   bit 7: the intro tune has played
ybDropRow:      .byte   0       ;   drop: rows down from YB_DROP_RISE above 0
ybDropEnd:      .byte   0       ;     the resting row, counted the same way
ybDropTicks:    .byte   0
ybSpinCount:    .byte   0       ;   spin / blink steps done
ybSpinTicks:    .byte   0       ;   ticks to the next one
ybSpinRow:      .byte   0       ;   the boulder's row (shown when blinking)
ybFriendWait:   .byte   0       ;   ticks to the next friend step
bluePhase:      .byte   0       ; blueBossEvents: BLUE_PHASE_*
bluePillars:    .byte   0       ;   pillars left
bluePillarTicks:.byte   0       ;   ticks the explosion still shows (0 = none)
blueStep:       .byte   0       ;   drop step / sink steps left
blueFriendWait: .byte   0       ;   ticks to the next friend step
blueSwitchObj:  .byte   0       ;   the switch pressed
blueHit:        .byte   0       ;   bit 7: the press blows up a pillar
bluePillarIndex:.byte   0
blueSwapIndex:  .byte   0
spriteX:        .res    SPRITE_COUNT    ; drawSprites: level column (left)
spriteY:        .res    SPRITE_COUNT    ;   row (top), SPRITE_HIDDEN = not drawn
spriteSrcX:     .res    SPRITE_COUNT    ;   art in the background (top left,
spriteSrcY:     .res    SPRITE_COUNT    ;     row even)
spriteW:        .res    SPRITE_COUNT    ;   columns
spriteH:        .res    SPRITE_COUNT    ;   rows (even)
spriteArtLo:    .res    SPRITE_COUNT    ;   own art (spriteArtHi = 0: in the
spriteArtHi:    .res    SPRITE_COUNT    ;     background)
spriteArtStride:.res    SPRITE_COUNT    ;   own art: bytes per byte row
spriteIndex:    .byte   0       ; drawSprite working values
spriteClip:     .byte   0       ;   columns cut off on the left
spriteArtPage:  .byte   0       ;   spriteArtHi (0 = background)
spriteStride:   .byte   0
spriteCol:      .byte   0
spriteCols:     .byte   0
spriteRow:      .byte   0
spriteRows:     .byte   0
spriteSrcCol:   .byte   0
spriteSrcRow:   .byte   0
spriteBgTop:    .byte   0
spriteBgBottom: .byte   0
spriteByte:     .byte   0
spriteNibble:   .byte   0
boulderYLo:     .res    SPRITE_COUNT    ; boulders: row fraction (spriteY = row)
boulderVYLo:    .res    SPRITE_COUNT    ;   rows per column, signed 8.8
boulderVYHi:    .res    SPRITE_COUNT
boulderWait:    .res    SPRITE_COUNT    ;   ticks to the next column
boulderDX:      .byte   0       ; throwBoulder: columns to the player
boulderDY:      .byte   0       ;   rows to the player (signed)
divRemainder:   .byte   0
divQuotient:    .byte   0
boulderIndex:   .byte   0       ; moveBoulders, boulderTouch
boulderCol:     .byte   0
shiftRow:       .byte   0       ; shiftAreaDown: destination row
removeType:     .byte   0       ; removeObjects: OBJ_* to remove
rectCol:        .byte   0       ; copyRect working values
rectW:          .byte   0
rectRows:       .byte   0
rectRow:        .byte   0
rectI:          .byte   0

; Title scene (titleEvents): the friends stand on the mound (top row 32,
; columns 79..92) where the earth opens (level0_hole1..3.png)
TITLE_FRIENDS   = 4
;                       aqua    orange  pink    yellow
titleFriendX:   .byte   83,     86,     88,     91
titleFriendY:   .byte   31,     31,     31,     31      ; standing row
titleFriendColor:.byte  FRIEND_GREEN_WORLD, FRIEND_BLUE_WORLD, FRIEND_PURPLE_WORLD, FRIEND_YELLOW_WORLD
.assert TITLE_FRIENDS <= ACTOR_COUNT, error, "too many title friends for the actors"

; Warp scene (warpEvents): a friend above each hole (holes are 4 wide at
; columns 3-6, 13-16, 23-26, 33-36), each world's friend over its hole
WARP_FRIENDS    = 4
WARP_FRIEND_Y   = 35            ; starting row
;                       green   blue    purple  yellow  (world)
warpFriendX:    .byte   5,      15,     25,     35
warpFriendColor:.byte   FRIEND_GREEN_WORLD, FRIEND_BLUE_WORLD, FRIEND_PURPLE_WORLD, FRIEND_YELLOW_WORLD
.assert WARP_FRIENDS <= ACTOR_COUNT, error, "too many warp friends for the actors"
warpIndex:      .byte   0       ; warpInit loop, warpFallOff level
; Level each hole leads to: falling off in columns 0-9, 10-19, 20-29, 30+
WARP_HOLE_WIDTH = 10            ; columns per hole
warpLevel:      .byte   LEVEL_GREEN_1, LEVEL_BLUE_1, LEVEL_PURPLE_1, LEVEL_YELLOW_1
WARP_HOLES      = * - warpLevel
; Beaten worlds (bossesDefeated): bit per hole, in warpLevel order. A
; boss sets its bit; warpInit fills that hole in with the art at columns
; +WARP_FILL_SRC, rows WARP_FILL_Y..47, and its friend hops on top
DEFEATED_GREEN  = $01
DEFEATED_BLUE   = $02
DEFEATED_PURPLE = $04
DEFEATED_YELLOW = $08
warpHoleBit:    .byte   DEFEATED_GREEN, DEFEATED_BLUE, DEFEATED_PURPLE, DEFEATED_YELLOW
.assert * - warpHoleBit = WARP_HOLES, error, "warpHoleBit needs an entry per hole"
WARP_FILL_SRC   = 64            ; filled-in art: columns hole + 64
WARP_FILL_Y     = 38            ; first row copied (even)
WARP_HOP_Y      = 37            ; standing row of a rescued friend
; Hops: rows above the standing row, one entry per friend step, each
; ending with 0 (landed). hopStart is picked by random & 3, so 2 rows
; high is twice as likely as 1 or 3
hopProfile:
HOP_1 = * - hopProfile
                .byte   1,1,1,0
HOP_2 = * - hopProfile
                .byte   1,2,2,2,1,0
HOP_3 = * - hopProfile
                .byte   1,2,3,3,3,2,1,0
hopStart:       .byte   HOP_1,  HOP_2,  HOP_2,  HOP_3
; Cheer: 3 quick hops (bit 7 = chirp on takeoff), $FF = done
cheerProfile:   .byte   $81,2,2,1,0, $81,2,2,1,0, $81,2,2,1,0, $FF

; Friends (addFriend / updateFriends): actors 0..friendCount-1
friendCount:    .byte   0
friendBaseY:    .res    ACTOR_COUNT     ; standing row
friendState:    .res    ACTOR_COUNT     ; FRIEND_*
friendHopPos:   .res    ACTOR_COUNT     ; hopProfile / cheerProfile index,
                                        ; $FF = resting
friendHopWait:  .res    ACTOR_COUNT     ; friend steps left to rest
friendStopHops: .byte   0       ; bit 7: hopping friends stand once landed
friendActive:   .byte   0       ; updateFriends: friends not gone
friendIndex:    .byte   0
friendTemp:     .byte   0
; Earth frames: the rect for each and its note (E5 D5 C5, falling)
TITLE_FRAMES    = 3
titleFrameRect: .byte   RECT_TITLE_HOLE1, RECT_TITLE_HOLE2, RECT_TITLE_HOLE3
; G5 Eb5 C5: a falling C minor arpeggio (sad, against the title tune's
; rising C major), long notes with the last one held. titleFrameDelay is
; the ticks from each frame to the next step (keep it > the note so it
; isn't cut off, and > 0)
;                       G5      Eb5     C5
titleFramePitch:.byte   124,    158,    189
titleFrameNote: .byte   28,     28,     44      ; note length in ticks
titleFrameDelay:.byte   32,     32,     52      ; ticks to the next step
; A note as each friend falls in (C6 A5 F5 D5, falling)
titleDropPitch: .byte   92,     110,    140,    168
titleStep:      .byte   0       ; next scene step
titleIndex:     .byte   0

; Earth frames: the part of each images\level0_holeN.png that changed
; from the frame before (generated, see build.bat)
.include "titleHole1.asm"
.include "titleHole2.asm"
.include "titleHole3.asm"

; Yellow boss boulder: 8 frames of 8x8 side by side (generated, see build.bat)
.include "yellowBoulder.asm"

isSolidRow:     .byte   0       ; isSolid saves Y here
pixelColor:     .byte   0       ; setPixel color (shifted for odd rows)
pixelRow:       .byte   0       ; setPixel saves Y here

platTimer:      .byte   0       ; platform tick, PLAT_TICKS-1 .. 0 (moveObjects)

; Per object state kept outside the level data (set by initObjects)
OBJ_TABLE_SIZE  = 30            ; entries per obj* table (see imageConvert.py)
.assert objX - objType = OBJ_TABLE_SIZE, error, "OBJ_TABLE_SIZE doesn't match the level data"
objPhase:       .res    OBJ_TABLE_SIZE  ; tick the platform moves on
objOnColor:     .res    OBJ_TABLE_SIZE  ; its color in the level (switchOn)
objIndex:       .byte   0       ; object being processed
platPixels:     .byte   0       ; pixels left to draw (drawObjRow)
platColor:      .byte   0       ; color being drawn (drawObjRow)
geyserTemp:     .byte   0       ; updateGeyser / geyserInit working values
geyserTop:      .byte   0
blueIdleMin:    .byte   0       ; blueIdleFrom: shortest idle
platMask:       .byte   0       ; nibble to keep (drawObjRow)
platLead:       .byte   0       ; column being drawn (moveHPlat)
platTrail:      .byte   0       ; column being erased (moveHPlat)
platRider:      .byte   0       ; non-zero if the player rides this one

; Jump table B (60 ticks/sec): Y velocity per tick, signed 8.8 (rows/tick)
; Same arc as the 30Hz table: per tick velocity halved, gravity quartered.
; Generated from: v0 = -0.5, rise gravity $001A/4 while VY < 0,
; fall gravity $0026/4 while VY >= 0, clamped at +0.5.
; Per tick: VY += g, clamp, Y += VY. Simulated exactly, then each entry
; rounded to 8.8.
; Full jump = 35 ticks, peaks 5 rows up, lands on the start row.
; Regenerate from new constants to re-tune; don't hand edit.

;                   tick: 0   1   2   3   4   5   6   7   8   9  10  11
jumpVelLo:      .byte   $86,$8D,$94,$9A,$A0,$A7,$AE,$B4,$BA,$C1,$C8,$CE
;                   tick: 12 13  14  15  16  17  18  19  20  21  22  23
                .byte   $D4,$DB,$E2,$E8,$EE,$F5,$FC,$02,$0C,$15,$1E,$28
;                   tick: 24 25  26  27  28  29  30  31  32  33  34
                .byte   $32,$3B,$44,$4E,$58,$61,$6A,$74,$7E,$80,$80
jumpVelHi:      .byte   $FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
                .byte   $FF,$FF,$FF,$FF,$FF,$FF,$FF,$00,$00,$00,$00,$00
                .byte   $00,$00,$00,$00,$00,$00,$00,$00,$00,$00,$00
jumpVelEnd:

.assert jumpVelHi - jumpVelLo = JUMP_LEN, error, "jumpVelLo length != JUMP_LEN"
.assert jumpVelEnd - jumpVelHi = JUMP_LEN, error, "jumpVelHi length != JUMP_LEN"


;-----------------------------------------------------------------------------
; Packed levels (levelsPacked.asm from packLevels.py: levelPackLo/Hi and the
; RLE streams copyLevel unpacks)
;-----------------------------------------------------------------------------

.include "levelsPacked.asm"


; Level tables (not aligned: kept before the aligned lookup tables, in
; what would otherwise be padding)

; Level that follows each level (advanceLevel: EVT_LEVEL_END, the default
; for falling off, and the Space cheat), indexed by level number. The warp
; level's holes pick their own (warpLevel); its entry is for the cheat
levelNext:
    .byte   LEVEL_WARP          ; title
    .byte   LEVEL_BLUE_1        ; warp
    .byte   LEVEL_BLUE_2        ; blue_1
    .byte   LEVEL_PURPLE_2      ; purple_1
    .byte   LEVEL_GREEN_2       ; green_1
    .byte   LEVEL_GREEN_3       ; green_2
    .byte   LEVEL_YELLOW_BOSS   ; yellow_1
    .byte   LEVEL_WARP          ; green_boss (bosses: back to the warp)
    .byte   LEVEL_BLUE_3        ; blue_2
    .byte   LEVEL_BLUE_BOSS     ; blue_3
    .byte   LEVEL_WARP          ; blue_boss
    .byte   LEVEL_WARP          ; purple_2 (no boss yet: hole stays open)
    .byte   LEVEL_WARP          ; yellow_boss
    .byte   LEVEL_GREEN_BOSS    ; green_3
.assert * - levelNext = LEVEL_COUNT, error, "levelNext needs an entry per level"

; Event handler of each level, indexed by levelId (the --id given to
; imageConvert.py in build.bat). Ids without an entry get
; defaultEventHandler. Keep the two tables in step
;                       id: 0 level0 (title)    1 level_warp            2 level_blue_1          3 level_purple_1        4 level_green_1         5 level_green_2         6 level_yellow_1        7 level_green_boss      8 level_blue_2          9 level_blue_3          10 level_blue_boss       11 level_purple_2        12 level_yellow_boss     13 level_green_3
levelHandlerLo: .lobytes    titleEvents,            warpEvents,             defaultEventHandler,    defaultEventHandler,    defaultEventHandler,    defaultEventHandler,    defaultEventHandler,    boss1Events,            ghostEvents,            ghostEvents,            blueBossEvents,         defaultEventHandler,    yellowBossEvents,       defaultEventHandler
levelHandlerHi: .hibytes    titleEvents,            warpEvents,             defaultEventHandler,    defaultEventHandler,    defaultEventHandler,    defaultEventHandler,    defaultEventHandler,    boss1Events,            ghostEvents,            ghostEvents,            blueBossEvents,         defaultEventHandler,    yellowBossEvents,       defaultEventHandler
levelHandlerEnd:
LEVEL_ID_COUNT = levelHandlerHi - levelHandlerLo
.assert levelHandlerEnd - levelHandlerHi = LEVEL_ID_COUNT, error, "levelHandlerLo/Hi differ in length"


;-----------------------------------------------------------------------------
; Lookup Tables
;-----------------------------------------------------------------------------
.align 256

lineOffset:
    .byte   <$0400      ; 0
    .byte   <$0480      ; 1
    .byte   <$0500      ; 2
    .byte   <$0580      ; 3
    .byte   <$0600      ; 4
    .byte   <$0680      ; 5
    .byte   <$0700      ; 6
    .byte   <$0780      ; 7
    .byte   <$0428      ; 8
    .byte   <$04A8      ; 9
    .byte   <$0528      ; 10
    .byte   <$05A8      ; 11
    .byte   <$0628      ; 12
    .byte   <$06A8      ; 13
    .byte   <$0728      ; 14
    .byte   <$07A8      ; 15
    .byte   <$0450      ; 16
    .byte   <$04D0      ; 17
    .byte   <$0550      ; 18
    .byte   <$05D0      ; 19
    .byte   <$0650      ; 20
    .byte   <$06D0      ; 21
    .byte   <$0750      ; 22
    .byte   <$07D0      ; 23

linePage:
    .byte   >$0400      ; 0
    .byte   >$0480      ; 1
    .byte   >$0500      ; 2
    .byte   >$0580      ; 3
    .byte   >$0600      ; 4
    .byte   >$0680      ; 5
    .byte   >$0700      ; 6
    .byte   >$0780      ; 7
    .byte   >$0428      ; 8
    .byte   >$04A8      ; 9
    .byte   >$0528      ; 10
    .byte   >$05A8      ; 11
    .byte   >$0628      ; 12
    .byte   >$06A8      ; 13
    .byte   >$0728      ; 14
    .byte   >$07A8      ; 15
    .byte   >$0450      ; 16
    .byte   >$04D0      ; 17
    .byte   >$0550      ; 18
    .byte   >$05D0      ; 19
    .byte   >$0650      ; 20
    .byte   >$06D0      ; 21
    .byte   >$0750      ; 22
    .byte   >$07D0      ; 23

;-----------------------------------------------------------------------------
; Level Data
;-----------------------------------------------------------------------------

; Active level: global labels (levelBgColor, objX, background, ...) used by
; the game, in free RAM at ACTIVE_LEVEL (between lo-res page 2 and the
; binary at $2000), not in the binary: level0.asm is assembled into the
; ACTIVE segment (start2000.cfg: a memory area with no file), so its
; labels get their addresses there but its bytes aren't written, and the
; labels follow any header change. Garbage until gameStart's startLevel
; unpacks level 0 into it. The stored levels are the RLE streams in
; levelsPacked.asm (packLevels.py, from levels.asm).
ACTIVE_LEVEL    = $1000

codeOrg = *                     ; .org isn't per segment: restored below
.pushseg
.segment "ACTIVE"
.org    ACTIVE_LEVEL
.include "level0.asm"
.popseg
.org    codeOrg
.assert codeOrg <= $BF00, error, "the binary (code + packed levels) runs into ProDOS at $BF00"

.assert levelData = ACTIVE_LEVEL, error, "active level not at ACTIVE_LEVEL"
.assert levelDataEnd - levelData = LEVEL_SIZE, error, "level size doesn't match LEVEL_SIZE"
.assert ACTIVE_LEVEL + LEVEL_SIZE <= $2000, error, "active level overlaps the binary"