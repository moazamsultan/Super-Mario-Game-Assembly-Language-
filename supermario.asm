; ============================================================================
;  MARIO PLAYER MODULE  -  EL2003 COAL Semester Project (Super Mario Engine)
;  Covers: Module 4 (sprites), Module 5 (frame buffer), Module 6 (camera),
;          Module 7 (keyboard INT 09h), Module 8 (timer INT 08h),
;          Module 9 (player movement and physics) + a tiny test floor.
;
;  Build :  nasm -f bin mario_player.asm -o MARIO.COM
;  Run   :  DOSBox  ->  MARIO.COM
;
;  CONTROLS (Appendix A.3)
;      Left / Right arrow ... walk            Left Shift ... run (hold)
;      Space ................ jump (hold = higher, tap = small hop)
;      P .................... pause / resume   Esc ........... exit to DOS
;      S .................... TEST KEY: toggle Small <-> Super Mario
;      H .................... TEST KEY: hurt (Super -> Small + 2 s blinking)
;
;  The S and H keys only exist so you can SEE both hero forms and the blink
;  effect before the enemy / mushroom modules are written.  Delete them later.
; ============================================================================

BITS 16
CPU 186                         ; 8086 + 186 extras (shift by immediate, push imm)
ORG 100h                        ; .COM program: code starts at offset 100h

; ----------------------------------------------------------------------------
;  CONSTANTS (Module 1: every magic number gets a name)
; ----------------------------------------------------------------------------
; --- display (Appendix A.1) -------------------------------------------------
SCREEN_W            EQU 320     ; Mode 13h width in pixels
SCREEN_H            EQU 200     ; Mode 13h height in pixels
PLAYFIELD_H         EQU 192     ; 12 tile rows x 16; bottom 8 pixels stay black
TILE_SIZE           EQU 16      ; tile and small sprite size in pixels
VIDEO_SEG           EQU 0A000h  ; VGA graphics memory segment
FB_PARAGRAPHS       EQU 0FA0h   ; 64000 bytes / 16 = 4000 paragraphs
FB_WORDS            EQU 32000   ; 64000 bytes / 2 (for REP STOSW / MOVSW)

START_LIVES         EQU 3     
CONTENT_COIN        EQU 0           ; block gives a coin  (question block)
CONTENT_MUSHROOM    EQU 1           ; block will give a mushroom (question block)

; --- level geometry (Section 5.3, Appendix A.4) -----------------------------
LEVEL_COLS          EQU 60                  ; level width in tiles
ENEMY_COUNT         EQU 3                   ; number of Goombas in this demo
QUESTION_COUNT      EQU 2                   ; question block counts
LEVEL_WIDTH_PX      EQU LEVEL_COLS*TILE_SIZE    ; 960 pixels
CAMERA_MAX          EQU LEVEL_WIDTH_PX-SCREEN_W ; 640 = last camera position
CAMERA_FOLLOW_X     EQU 160                 ; camera starts following here
MARIO_MAX_X         EQU LEVEL_WIDTH_PX-TILE_SIZE ; 944 = right end of level
GROUND_TOP          EQU 160                 ; y of ground row 10 = Mario's feet
START_X             EQU 32                  ; start position (worked example)
PIT_Y               EQU 192                 ; sprite top at/below this = pit

BRICK_COUNT         EQU 5

PIPE_COUNT          EQU 2
PIPE_WIDTH          EQU 32
PIPE_TOP_WIDTH      EQU 40
PIPE_TOP_HEIGHT     EQU 8

FLAG_X              EQU 928
FLAG_Y              EQU 48

; --- hero hit-box probes (hit-box is ~12 px wide, centred in the 16 px box) -
FOOT_PROBE_LEFT     EQU 2
FOOT_PROBE_RIGHT    EQU 13

; --- scan codes (Appendix A.3) ----------------------------------------------
SC_ESC              EQU 01h
SC_LEFT             EQU 4Bh
SC_RIGHT            EQU 4Dh
SC_SPACE            EQU 39h
SC_LSHIFT           EQU 2Ah
SC_P                EQU 19h
SC_S                EQU 1Fh     ; test key: toggle form
SC_H                EQU 23h     ; test key: hurt
SC_ENTER            EQU 1Ch
; --- physics, 8.8 fixed point, ~30 frames/s (Appendix A.5) ------------------
WALK_ACCEL          EQU 0020h   ;  0.125 px/frame^2  direction key held
FRICTION            EQU 0010h   ;  0.0625            no direction key
BRAKE_DECEL         EQU 0040h   ;  0.25   my choice: braking > friction
MAX_WALK_SPEED      EQU 0180h   ;  1.5 px/frame
MAX_RUN_SPEED       EQU 0280h   ;  2.5 px/frame
GRAVITY             EQU 0040h   ;  0.25 added to vel_y every frame
JUMP_START_SPEED    EQU 0FA80h  ; -5.5 (negative = upwards)
JUMP_CUTOFF_SPEED   EQU 0FE00h  ; -2.0 (Space released while rising)
MAX_FALL_SPEED      EQU 0400h   ;  4.0

; --- timing -----------------------------------------------------------------
PIT_DIVISOR         EQU 39773   ; 1193182 Hz / 39773 = 30.0 ticks per second
INVULN_FRAMES       EQU 60      ; 2 seconds at 30 fps
ANIM_FRAMES_SHIFT   EQU 2       ; swap run-pose every 2^2 = 4 frames

; --- sprite flags for DrawSprite -------------------------------------------
SPR_MIRROR          EQU 1       ; bit 0: draw flipped left<->right
SPR_HIDE            EQU 2       ; bit 1: draw nothing (blink effect)
SPR_TALL            EQU 4       ; bit 2: sprite is 16x32 instead of 16x16

; --- poses and facing -------------------------------------------------------
POSE_STAND          EQU 0
POSE_RUN            EQU 1
POSE_JUMP           EQU 2
FACING_RIGHT        EQU 0
FACING_LEFT         EQU 1

; --- palette indices (I load my own palette: see palette_table) -------------
C_BLACK             EQU 0       ; also "transparent" inside sprites
C_SKY               EQU 1
C_RED               EQU 2       ; cap and shirt
C_SKIN              EQU 3       ; face and hands
C_BLUE              EQU 4       ; dungarees
C_BROWN             EQU 5       ; hair, moustache, boots
C_YELLOW            EQU 6       ; dungaree buttons
C_GRASS             EQU 7
C_DIRT              EQU 8
C_WHITE             EQU 9
C_LGREEN            EQU 10

PALETTE_COUNT       EQU 11

; --- single-letter names used ONLY to draw the sprite bitmaps ---------------
_                   EQU C_BLACK     ; transparent pixel (never drawn)
r                   EQU C_RED
s                   EQU C_SKIN
b                   EQU C_BLUE
n                   EQU C_BROWN
y                   EQU C_YELLOW

; ============================================================================
;  PROGRAM ENTRY
; ============================================================================
start:
        cld                             ; string instructions count upwards
                                        ; (whole program assumes DF = 0)

        ; ---- Module 5: reserve the off-screen frame buffer ------------------
        ; A .COM owns the 64 KB segment at CS plus all free memory above it.
        ; The next 64 KB block (CS + 1000h) is therefore free for the buffer.
        mov     ax,cs
        add     ax,1000h                ; segment right after our own segment
        mov     [fb_seg],ax
        add     ax,FB_PARAGRAPHS        ; AX = first paragraph AFTER the buffer
        cmp     ax,[2]                  ; PSP word 2 = top of free memory
        jbe     .memory_ok              ; buffer fits below top of memory
        mov     dx,msg_no_memory        ; otherwise print an error and quit
        mov     ah,09h
        int     21h
        mov     ax,4C01h
        int     21h
.memory_ok:
        call    InstallKeyboard         ; Module 7: take over INT 09h
        call    InstallTimer            ; Module 8: take over INT 08h, 30 Hz
        call    SetVideoMode13          ; Module 2: Mode 13h + palette
        call    PlayerReset             ; hero at start position, camera 0
        call    EnemyInit                ; place the Goombas in the level
        call    QuestionBlockInit       

        mov word [time_left],200          ;game timer 200 start at the start
        mov byte [time_tick],0
        mov byte [level_complete],0

        mov     ax,[tick_count]         ; remember the current tick so the
        mov     [last_tick],ax          ; first frame waits for a NEW tick

; ============================================================================
;  MAIN GAME LOOP: one pass = one timer tick = one frame (30 fps)
; ============================================================================
main_loop:
.wait_for_tick:                         ; speed comes from the timer, not from
        hlt                             ; a delay loop: sleep until any
        mov     ax,[tick_count]         ; interrupt, then see whether the
        cmp     ax,[last_tick]          ; timer handler has counted a new tick
        je      .wait_for_tick
        mov     [last_tick],ax

        ; ---- Esc = leave the game (A.3) ------------------------------------
        cmp     byte [key_state+SC_ESC],0
        je     $+5
        jmp near exit_game

        ; ---- P = pause / resume (edge triggered: one toggle per press) ------
        push    word SC_P
        push    word p_latch
        call    KeyPressedOnce          ; AL = 1 only on the frame of the press
        test    al,al
        jz      .pause_checked
        xor     byte [paused],1         ; flip 0 <-> 1
.pause_checked:
        cmp     byte [paused],0
        jne     .skip_update            ; paused: world, clock and camera freeze

        ; ---- TEST KEY S: toggle Small / Super (feet stay fixed) -------------
        push    word SC_S
        push    word s_latch
        call    KeyPressedOnce
        test    al,al
        jz      .s_done
        xor     byte [form],1           ; 0 = Small, 1 = Super
        mov     al,[form]
        inc     al
        mov     [hp],al                 ; HP = 1 (Small) or 2 (Super)
.s_done:
        ; ---- TEST KEY H: hurt. Super shrinks to Small, 2 s invulnerable -----
        push    word SC_H
        push    word h_latch
        call    KeyPressedOnce
        test    al,al
        jz      .h_done
        call    PlayerHurt
        
        mov     byte [invuln_timer],INVULN_FRAMES
.h_done:
        ; ---- Module 9 + 6: update the hero, then the camera -----------------
        call    PlayerApplyGravity      ; vel_y += gravity (capped)
        call    PlayerHandleInput       ; keys -> vel_x, jump, variable jump
        call    PlayerMoveX             ; x += vel_x, level-end clamp

        call CheckFlag
        cmp byte [level_complete],1
        je .show_complete

        call    PipeSideCollision
        call    PlayerMoveY             ; y += vel_y, landing, pit
        ;;  pipe vertical collision call is from inside PlayerMoveY function above
        call    PipeVerticalCollision
        call    QuestionBlockUpdate 
        call    BrickBlockCollision
        call    CoinUpdate
        call    MushroomUpdate
        call    CameraUpdate            ; Section 5.3 camera rule + left wall
        call    PlayerUpdateTimers      ; invulnerability + run animation    (this is for fps )
        
        call UpdateLevelTime         ; this one is given play time
        call    EnemyUpdate             ; move enemies and test Mario collisions
       
        jmp     .skip_update

.show_complete:
        call LevelCompleteScreen
        call RestartGame

.skip_update:
        ; ---- Module 5: draw everything off-screen, then copy once -----------
        call    ClearFrame
        call    DrawGround
        call    DrawFlag
        call    PipeDraw
        call    BrickBlockDraw
        call    QuestionBlockDraw
        call    CoinDraw
        call    MushroomDraw
        call    EnemyDraw
        call    DrawPlayer
        call    DrawLives
        call    PresentFrame
        jmp     main_loop

; ----------------------------------------------------------------------------
;  Single exit path: undo everything we changed, then return to DOS
; ----------------------------------------------------------------------------
exit_game:
        call    RemoveTimer             ; original INT 08h + 18.2 Hz PIT rate
        call    RemoveKeyboard          ; original INT 09h
        mov     ax,0003h                ; back to 80x25 text mode
        int     10h
        mov     ax,4C00h                ; DOS: terminate, return code 0
        int     21h

; ============================================================================
;                       MODULE 7: KEYBOARD (INT 09h)
; ============================================================================

; ----------------------------------------------------------------------------
;  KeyboardISR  -  hardware interrupt handler for IRQ1 (keyboard)
;  Purpose : keep key_state[scancode] = 1 while a key is held, 0 when released,
;            so several keys (Right + Shift + Space) work at the same time.
;  Input   : keyboard controller port 60h (one scan code byte per interrupt)
;  Output  : key_state table, last_dir
;  Changes : nothing (AX, BX, DS saved and restored; ends with IRET)
;  Notes   : bit 7 of a scan code = 1 means "key released" (code OR 80h).
;            Arrow keys send an extra E0h byte first; we ignore that byte and
;            use the code that follows.
; ----------------------------------------------------------------------------
KeyboardISR:
        push    ax
        push    bx
        push    ds
        push    cs                      ; an interrupt can arrive while DS is
        pop     ds                      ; anything: make DS = our segment

        in      al,60h                  ; read the scan code from the keyboard
        cmp     al,0E0h                 ; E0h = "extended key follows"
        je      .got_prefix
        cmp     al,0E1h                 ; E1h = Pause key sequence
        je      .got_prefix

        mov     ah,[ext_pending]        ; AH = 1 if the previous byte was E0h
        mov     byte [ext_pending],0    ; the prefix only covers ONE byte
        mov     bl,al
        and     bl,7Fh                  ; BL = scan code without the release bit
        xor     bh,bh                   ; BX = table index (0..127)

        test    ah,ah                   ; after E0h, codes 2Ah / 36h are the
        jz      .real_key               ; "fake shift" some keyboards send
        cmp     bl,2Ah                  ; around arrow keys. They must not
        je      .send_eoi               ; count as the real Left Shift (run)!
        cmp     bl,36h
        je      .send_eoi
.real_key:
        test    al,80h                  ; bit 7 set -> key was released
        jnz     .key_released

        mov     byte [key_state+bx],1   ; key pressed: mark as held
        cmp     bl,SC_LEFT              ; remember which arrow was pressed LAST
        jne     .check_right            ; (needed when both arrows are held)
        mov     byte [last_dir],FACING_LEFT
        jmp     .send_eoi
.check_right:
        cmp     bl,SC_RIGHT
        jne     .send_eoi
        mov     byte [last_dir],FACING_RIGHT
        jmp     .send_eoi

.key_released:
        mov     byte [key_state+bx],0   ; key released: mark as not held
        jmp     .send_eoi

.got_prefix:
        mov     byte [ext_pending],1    ; next byte belongs to an extended key

.send_eoi:
        mov     al,20h                  ; End-Of-Interrupt to the 8259 PIC so
        out     20h,al                  ; that further interrupts are allowed
        pop     ds
        pop     bx
        pop     ax
        iret                            ; return to the interrupted program

; ----------------------------------------------------------------------------
;  InstallKeyboard  -  save the old INT 09h vector, install KeyboardISR
;  Input   : none          Output : old_kb_off / old_kb_seg
;  Changes : none (all registers preserved)
; ----------------------------------------------------------------------------
InstallKeyboard:
        push    ax
        push    bx
        push    dx
        push    es
        mov     ax,3509h                ; DOS 35h: get vector 09h -> ES:BX
        int     21h
        mov     [old_kb_off],bx
        mov     [old_kb_seg],es
        mov     dx,KeyboardISR          ; DS:DX = our handler
        mov     ax,2509h                ; DOS 25h: set vector 09h
        int     21h
        pop     es
        pop     dx
        pop     bx
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  RemoveKeyboard  -  put the original INT 09h vector back
;  Input   : old_kb_off / old_kb_seg      Output : none
;  Changes : none (all registers preserved)
; ----------------------------------------------------------------------------
RemoveKeyboard:
        push    ax
        push    dx
        push    ds
        mov     dx,[old_kb_off]         ; read DX first: DS is about to change
        mov     ds,[old_kb_seg]
        mov     ax,2509h
        int     21h                     ; DOS 25h: vector 09h = DS:DX
        pop     ds
        pop     dx
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  KeyPressedOnce(scancode, latch_address)   (parameters on the stack)
;  Purpose : edge detection. Returns 1 only on the FIRST frame a key is down,
;            so holding P does not toggle pause 30 times a second.
;  Input   : [bp+6] = scan code, [bp+4] = address of a 1-byte latch variable
;  Output  : AL = 1 (just pressed) or 0
;  Changes : AL only (BX and SI are saved), callee pops its 4 parameter bytes
; ----------------------------------------------------------------------------
KeyPressedOnce:
        push    bp
        mov     bp,sp
        push    bx
        push    si
        mov     bx,[bp+6]               ; BX = scan code
        mov     si,[bp+4]               ; SI = address of the latch byte
        xor     al,al                   ; default answer: "not newly pressed"
        cmp     byte [key_state+bx],0
        je      .not_held
        cmp     byte [si],0             ; held: was it already counted?
        jne     .done                   ; yes -> still 0
        mov     byte [si],1             ; first frame held: set latch
        mov     al,1                    ; and report the new press
        jmp     .done
.not_held:
        mov     byte [si],0             ; released: re-arm the latch
.done:
        pop     si
        pop     bx
        pop     bp
        ret     4

; ============================================================================
;                       MODULE 8: TIMER (INT 08h) AND GAME CLOCK
; ============================================================================

; ----------------------------------------------------------------------------
;  TimerISR  -  hardware interrupt handler for IRQ0 (system timer, 30 Hz)
;  Purpose : count game ticks. The BIOS/DOS clock expects 18.2 Hz, so the old
;            handler is chained only when an accumulator overflows; on average
;            it then runs 18.2 times per second and the DOS time stays right.
;  Input   : none          Output : tick_count (+1), bios_acc
;  Changes : nothing
; ----------------------------------------------------------------------------
TimerISR:
        push    ax
        push    ds
        push    cs
        pop     ds
        inc     word [tick_count]       ; one more game frame is allowed
        mov     ax,[bios_acc]
        add     ax,PIT_DIVISOR          ; each tick = PIT_DIVISOR/65536 of a
        mov     [bios_acc],ax           ; BIOS tick. Carry = a whole BIOS tick
        jnc     .only_eoi               ; passed -> must run the old handler
        pop     ds
        pop     ax
        jmp     far [cs:old_timer]      ; chain: the old handler sends EOI and
                                        ; executes the IRET for us
.only_eoi:
        mov     al,20h                  ; End-Of-Interrupt to the PIC
        out     20h,al
        pop     ds
        pop     ax
        iret

; ----------------------------------------------------------------------------
;  InstallTimer  -  save old INT 08h, install TimerISR, speed the PIT to 30 Hz
;  Input / Output / Changes : none / old_timer / none (registers preserved)
; ----------------------------------------------------------------------------
InstallTimer:
        push    ax
        push    bx
        push    dx
        push    es
        mov     ax,3508h                ; get vector 08h -> ES:BX
        int     21h
        mov     [old_timer],bx          ; offset first, then segment: the
        mov     [old_timer+2],es        ; layout `jmp far [mem]` expects
        mov     dx,TimerISR
        mov     ax,2508h                ; set vector 08h = DS:DX
        int     21h
        cli                             ; PIT programming must not be split
        mov     al,36h                  ; channel 0, low+high byte, mode 3
        out     43h,al
        mov     ax,PIT_DIVISOR
        out     40h,al                  ; low byte of the divisor
        mov     al,ah
        out     40h,al                  ; high byte of the divisor
        sti
        pop     es
        pop     dx
        pop     bx
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  RemoveTimer  -  restore the original INT 08h handler and the 18.2 Hz rate
;  Input / Output / Changes : old_timer / none / none (registers preserved)
; ----------------------------------------------------------------------------
RemoveTimer:
        push    ax
        push    dx
        push    ds
        mov     dx,[old_timer]
        mov     ds,[old_timer+2]
        mov     ax,2508h
        int     21h                     ; vector 08h = original handler
        pop     ds
        cli
        mov     al,36h
        out     43h,al
        xor     al,al                   ; divisor 0 means 65536 -> 18.2 Hz
        out     40h,al
        out     40h,al
        sti
        pop     dx
        pop     ax
        ret

; ============================================================================
;                       MODULE 2 / 5: VIDEO AND FRAME BUFFER
; ============================================================================

; ----------------------------------------------------------------------------
;  SetVideoMode13  -  switch to VGA 320x200x256 and load the game palette
;  Input / Output / Changes : none / none / none (registers preserved)
; ----------------------------------------------------------------------------
SetVideoMode13:
        push    ax
        push    bx
        push    cx
        push    dx
        push    es
        mov     ax,0013h                ; BIOS: set video mode 13h
        int     10h
        push    cs
        pop     es                      ; ES:DX must point at the palette table
        mov     ax,1012h                ; BIOS: set a block of DAC registers
        xor     bx,bx                   ; first colour index = 0
        mov     cx,PALETTE_COUNT        ; number of colours
        mov     dx,palette_table        ; ES:DX = R,G,B triplets (6 bit each)
        int     10h
        pop     es
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  ClearFrame  -  fill the off-screen buffer: sky (192 rows) + black (8 rows)
;  Uses REP STOSW (block fill), never a pixel loop.
;  Input / Output / Changes : none / frame buffer / none (registers preserved)
; ----------------------------------------------------------------------------
ClearFrame:
        push    ax
        push    cx
        push    di
        push    es
        mov     es,[fb_seg]
        xor     di,di
        mov     ax,(C_SKY<<8)|C_SKY     ; two sky pixels per word
        mov     cx,(PLAYFIELD_H*SCREEN_W)/2
        rep     stosw
        xor     ax,ax                   ; black strip under the playfield
        mov     cx,((SCREEN_H-PLAYFIELD_H)*SCREEN_W)/2
        rep     stosw
        pop     es
        pop     di
        pop     cx
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  PresentFrame  -  copy the whole frame buffer to video memory in one block
;  Uses REP MOVSW. Called once per timer tick, so there is no flicker.
;  Input / Output / Changes : frame buffer / screen / none (registers kept)
; ----------------------------------------------------------------------------
PresentFrame:
        push    ax
        push    cx
        push    si
        push    di
        push    ds
        push    es
        mov     ax,[fb_seg]             ; read the variable BEFORE changing DS
        mov     ds,ax                   ; source      DS:SI = frame buffer
        mov     ax,VIDEO_SEG
        mov     es,ax                   ; destination ES:DI = video memory
        xor     si,si
        xor     di,di
        mov     cx,FB_WORDS
        rep     movsw
        pop     es
        pop     ds
        pop     di
        pop     si
        pop     cx
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  FillRect(x, y, w, h, colour)   (parameters pushed in this order)
;  Purpose : solid rectangle into the frame buffer, clipped to the screen
;            (x may be negative: needed for the half-visible scrolling tile)
;  Input   : [bp+12]=x  [bp+10]=y  [bp+8]=w  [bp+6]=h  [bp+4]=colour (signed)
;  Output  : frame buffer           Changes : none (callee pops 10 bytes)
; ----------------------------------------------------------------------------
FillRect:
        push    bp
        mov     bp,sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    es
        mov     ax,[bp+12]              ; AX = x
        mov     bx,[bp+10]              ; BX = y
        mov     cx,[bp+8]               ; CX = width
        mov     dx,[bp+6]               ; DX = height

        test    ax,ax                   ; --- clip against the left edge
        jns     .left_ok
        add     cx,ax                   ; x < 0: lose |x| columns of width
        xor     ax,ax                   ; and start drawing at column 0
.left_ok:
        mov     si,ax                   ; --- clip against the right edge
        add     si,cx
        cmp     si,SCREEN_W
        jle     .right_ok
        mov     cx,SCREEN_W
        sub     cx,ax                   ; width = 320 - x
.right_ok:
        test    cx,cx
        jle     .done                   ; nothing visible

        test    bx,bx                   ; --- clip against the top edge
        jns     .top_ok
        add     dx,bx
        xor     bx,bx
.top_ok:
        mov     si,bx                   ; --- clip against the bottom edge
        add     si,dx
        cmp     si,SCREEN_H
        jle     .bottom_ok
        mov     dx,SCREEN_H
        sub     dx,bx
.bottom_ok:
        test    dx,dx
        jle     .done

        mov     di,bx                   ; offset = y*320 + x, done with shifts:
        shl     di,8                    ;   y*256
        shl     bx,6                    ; + y*64
        add     di,bx
        add     di,ax                   ; + x
        mov     al,[bp+4]               ; AL = fill colour
        mov     es,[fb_seg]
.row_loop:                              ; one pass = one row of the rectangle
        push    di
        push    cx
        rep     stosb                   ; CX pixels of colour AL
        pop     cx
        pop     di
        add     di,SCREEN_W             ; next row
        dec     dx
        jnz     .row_loop
.done:
        pop     es
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
        ret     10

; ----------------------------------------------------------------------------
;  GameOverScreen  -  black screen, red frame, results; waits for ENTER
;  Input   : score_value, coin_count, time_left
;  Output  : screen        Changes : none (registers preserved)
;  Notes   : Esc still quits the program while this screen is shown.
; ----------------------------------------------------------------------------
GameOverScreen:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    es

        mov     es,[fb_seg]             ; whole buffer black
        xor     di,di
        xor     ax,ax
        mov     cx,FB_WORDS
        rep     stosw

        push    word 40                 ; red frame, 2 px thick
        push    word 24
        push    word 240
        push    word 2
        push    word C_RED
        call    FillRect
        push    word 40
        push    word 174
        push    word 240
        push    word 2
        push    word C_RED
        call    FillRect
        push    word 40
        push    word 24
        push    word 2
        push    word 152
        push    word C_RED
        call    FillRect
        push    word 278
        push    word 24
        push    word 2
        push    word 152
        push    word C_RED
        call    FillRect
        call    PresentFrame            ; frame is on screen; text goes on top

        mov     dh,6                    ; "G A M E   O V E R"
        mov     dl,11
        mov     bl,C_RED
        mov     si,str_gameover
        call    ShowText

        mov     dh,10                   ; Final Score: 001250
        mov     dl,10
        mov     bl,C_WHITE
        mov     si,str_score
        call    ShowText
        mov     ax,[score_value]
        mov     cx,6                    ; 6 digits, zero padded
        call    PrintNumber

        mov     dh,13                   ; Coins: 12
        mov     dl,11
        mov     bl,C_YELLOW
        mov     si,str_coins
        call    ShowText
        mov     ax,[coin_count]
        mov     cx,2
        call    PrintNumber

        mov     dh,13                   ; Time: 000
        mov     dl,22
        mov     si,str_time
        call    ShowText
        mov     ax,[time_left]
        mov     cx,3
        call    PrintNumber

        mov     dh,17                   ; Press ENTER for the title
        mov     dl,7
        mov     bl,C_LGREEN
        mov     si,str_enter
        call    ShowText

.wait_enter:
        hlt
        cmp     byte [key_state+SC_ESC],0
        je      .no_esc
        jmp     exit_game               ; plain JMP has unlimited range
.no_esc:
        cmp     byte [key_state+SC_ENTER],0
        je      .wait_enter

.wait_release:                          ; wait until ENTER is let go, so the
        hlt                             ; same press is not seen again later
        cmp     byte [key_state+SC_ENTER],0
        jne     .wait_release

        pop     es
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret

; ---- text helpers (BIOS teletype in Mode 13h) -------------------------------
; ShowText: DH = row, DL = column, BL = colour, SI = zero-terminated string
ShowText:
        push    ax
        push    bx
        mov     ah,02h                  ; set cursor position
        xor     bh,bh                   ; page 0 (DH, DL already set)
        int     10h
        pop     bx                      ; BL = colour again
        pop     ax
        ; falls through into PrintString

; PrintString: SI = string, BL = colour
PrintString:
        push    ax
        push    si
.next:
        lodsb
        test    al,al
        jz      .done
        call    PrintChar
        jmp     .next
.done:
        pop     si
        pop     ax
        ret

; PrintChar: AL = character, BL = colour
PrintChar:
        push    ax
        push    bx
        mov     ah,0Eh
        xor     bh,bh
        int     10h
        pop     bx
        pop     ax
        ret

; PrintNumber: AX = value, CX = number of digits (zero padded), BL = colour
PrintNumber:
        push    ax
        push    cx
        push    dx
        push    si
        push    di
        mov     si,10
        mov     di,cx                   ; remember the digit count
.split:                                 ; push digits, least significant first
        xor     dx,dx
        div     si                      ; AX = AX/10, DX = remainder
        push    dx
        loop    .split
        mov     cx,di
.show:                                  ; pop them back: most significant first
        pop     ax
        add     al,'0'
        call    PrintChar
        loop    .show
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     ax
        ret
; ============================================================================
;                       MODULE 4: SPRITE DRAWING
; ============================================================================

; ----------------------------------------------------------------------------
;  DrawSprite(x, y, address, flags)   (parameters pushed in this order)
;  Purpose : draw a 16x16 (or 16x32 with SPR_TALL) bitmap into the frame
;            buffer. Colour 0 is transparent. Mirrors on request and clips on
;            all four screen edges, so a sprite half off-screen is safe.
;  Input   : [bp+10]=x (signed, screen)   [bp+8]=y (signed, screen)
;            [bp+6] =address of bitmap (one byte per pixel, 16 per row)
;            [bp+4] =flags (SPR_MIRROR, SPR_HIDE, SPR_TALL)
;  Output  : frame buffer           Changes : none (callee pops 8 bytes)
; ----------------------------------------------------------------------------
DrawSprite:
        push    bp
        mov     bp,sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    es

        test    word [bp+4],SPR_HIDE    ; blink effect: skip every 2nd frame
        jnz     .done
        mov     dl,TILE_SIZE            ; DL = rows still to draw (16)
        test    word [bp+4],SPR_TALL
        jz      .height_set
        mov     dl,TILE_SIZE*2          ; Super Mario: 32 rows
.height_set:
        mov     si,[bp+6]               ; SI walks through the bitmap
        mov     bx,[bp+8]               ; BX = screen y of the current row
        mov     es,[fb_seg]

.row_loop:                              ; ---- one pass = one bitmap row ------
        cmp     bx,0                    ; row above the screen?
        jl      .skip_row
        cmp     bx,SCREEN_H             ; row below the screen?
        jge     .skip_row
        mov     di,bx                   ; DI = y*320 (shifts: y*256 + y*64)
        shl     di,8
        mov     ax,bx
        shl     ax,6
        add     di,ax
        xor     dh,dh                   ; DH = column 0..15 of this row

.col_loop:                              ; ---- one pass = one pixel -----------
        lodsb                           ; AL = next bitmap byte, SI++
        test    al,al
        jz      .next_col               ; colour 0 = transparent
        mov     cl,dh
        xor     ch,ch                   ; CX = column
        test    word [bp+4],SPR_MIRROR
        jz      .no_mirror
        neg     cx
        add     cx,TILE_SIZE-1          ; mirrored: column = 15 - column
.no_mirror:
        add     cx,[bp+10]              ; CX = screen x of this pixel
        cmp     cx,0                    ; clip left
        jl      .next_col
        cmp     cx,SCREEN_W             ; clip right
        jge     .next_col
        push    di
        add     di,cx                   ; DI = y*320 + x
        mov     [es:di],al              ; plot the pixel
        pop     di
.next_col:
        inc     dh
        cmp     dh,TILE_SIZE
        jb      .col_loop
        jmp     .row_done

.skip_row:
        add     si,TILE_SIZE            ; invisible row: step over its 16 bytes
.row_done:
        inc     bx                      ; next screen row
        dec     dl
        jnz     .row_loop
.done:
        pop     es
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
        ret     8

; ============================================================================
;                       MODULE 9: PLAYER MOVEMENT AND PHYSICS
;  Positions are stored as  whole pixels (word) + fraction (byte)  because a
;  true 8.8 word cannot hold x up to 960 (960*256 > 65535).  Velocities are
;  real 8.8 signed words.  The update is:   frac += vel_low
;                                           whole += sign_extend(vel_high) + carry
; ============================================================================



; ----------------------------------------------------------------------------
;  PlayerReset  -  new game / new life: start position, Small Mario, camera 0
;  Input / Output / Changes : none / hero variables / none
; ----------------------------------------------------------------------------
PlayerReset:
        mov     word [x_int],START_X
        mov     byte [x_frac],0
        mov     word [y_int],GROUND_TOP     ; y is the FEET position
        mov     byte [y_frac],0
        mov     word [vel_x],0
        mov     word [vel_y],0
        mov     byte [on_ground],1
        mov     byte [form],0               ; always Small after a death
        mov     byte [hp],1
        mov     byte [invuln_timer],0
        mov     byte [stomp_chain],0
        mov     byte [facing],FACING_RIGHT
        mov     byte [last_dir],FACING_RIGHT
        mov     byte [anim_counter],0
        mov     byte [run_frame],0
        mov     word [camera_x],0           ; camera back to 0 (Section 5.3)
        ret
;--------------------------------------------------------------------------
; -----------PlayerHurt: invulnerable = ignore; Super = shrink; Small = die
;--------------------------------------------------------------------------
PlayerHurt:
        cmp     byte [invuln_timer],0
        jne     .done
        cmp     byte [form],0
        je      .dead
        mov     byte [form],0
        mov     byte [hp],1
        mov     byte [invuln_timer],INVULN_FRAMES
        ret
.dead:
        call    PlayerDie
.done:
        ret
;-----------------------------------------------------------------------------
; ----------------------------------------------------------------------------
;  PlayerDie  -  one life lost. Lives left: respawn. None left: Game Over.
;  Called by PlayerHurt (Small hit) and by the pit check.
; ----------------------------------------------------------------------------
;-----------------------------------------------------------------------------
PlayerDie:
        dec     byte [lives]
        jz      .no_lives_left
        call    DeathPause              ; short freeze so the death is visible
        call    RespawnLevel
        ret
.no_lives_left:
        call    GameOverScreen          ; shows the coins of the run that ended
        call    RestartGame
        ret

; RespawnLevel: same life count, level starts again (coins are kept)
RespawnLevel:
        call    PlayerReset
        call    EnemyInit
        call    QuestionBlockInit
        mov     word [time_left],200
        mov     byte [time_tick],0
        mov     byte [level_complete],0
        ret

; RestartGame: brand-new game after Game Over
RestartGame:
        mov     byte [lives],START_LIVES
        mov     word [coin_count],0
        mov     word [score_value],0
        call    RespawnLevel
        ret

; DeathPause: freeze for 30 ticks (1 second) using the timer, not a delay loop
DeathPause:
        push    ax
        push    cx
        mov     cx,30
        mov     ax,[tick_count]
.wait:
        hlt
        cmp     ax,[tick_count]
        je      .wait                   ; no new tick yet: sleep again
        mov     ax,[tick_count]
        loop    .wait
        pop     cx
        pop     ax
        ret
; ----------------------------------------------------------------------------
;  PlayerApplyGravity  -  vel_y += GRAVITY, limited to MAX_FALL_SPEED
;  Input / Output / Changes : vel_y / vel_y / none
; ----------------------------------------------------------------------------
PlayerApplyGravity:
        add     word [vel_y],GRAVITY
        cmp     word [vel_y],MAX_FALL_SPEED ; signed compare: still rising
        jle     .done                       ; (negative) is of course fine
        mov     word [vel_y],MAX_FALL_SPEED ; falling faster than the limit
.done:
        ret

; ----------------------------------------------------------------------------
;  PlayerHandleInput  -  turn the key table into velocity changes
;    Walk/Run : accelerate towards MAX_WALK or MAX_RUN (Shift)
;    Stop     : friction when no (or both) direction keys are held
;    Brake    : the opposite key slows faster than friction
;    Facing   : last arrow pressed (mirror the sprite)
;    Jump     : Space starts a jump ONLY on the ground, once per press
;    Variable : releasing Space while rising cuts the upward speed to -2.0
;  Input / Output / Changes : key_state / vel_x, vel_y, facing / none
; ----------------------------------------------------------------------------
PlayerHandleInput:
        push    ax
        push    dx

        ; ---- speed limit for this frame: walk, or run while Shift is held --
        mov     dx,MAX_WALK_SPEED
        cmp     byte [key_state+SC_LSHIFT],0
        je      .limit_chosen
        mov     dx,MAX_RUN_SPEED
.limit_chosen:                          ; DX = positive speed limit

        ; ---- which direction keys are down? ---------------------------------
        mov     al,[key_state+SC_LEFT]  ; AL = 1 if Left  held
        mov     ah,[key_state+SC_RIGHT] ; AH = 1 if Right held
        cmp     al,ah
        je      .none_or_both           ; equal -> neither or both
        test    ah,ah
        jnz     .pressing_right

        ; ---- Left only: mirror the maths by negating the speed -------------
        mov     byte [facing],FACING_LEFT
        mov     ax,[vel_x]
        neg     ax                      ; speed measured in "leftward" sense
        call    AccelerateAxis
        neg     ax                      ; back to a normal signed velocity
        mov     [vel_x],ax
        jmp     .horizontal_done

.pressing_right:
        mov     byte [facing],FACING_RIGHT
        mov     ax,[vel_x]
        call    AccelerateAxis
        mov     [vel_x],ax
        jmp     .horizontal_done

.none_or_both:
        test    al,al                   ; AL = 0 -> no key at all
        jz      .friction
        mov     al,[last_dir]           ; both held: face the arrow that was
        mov     [facing],al             ; pressed last, but do not accelerate
.friction:
        call    ApplyFriction
.horizontal_done:

        ; ---- Jump: new Space press, and only when standing on the ground ----
        push    word SC_SPACE
        push    word jump_latch
        call    KeyPressedOnce          ; called EVERY frame so the latch is
        test    al,al                   ; re-armed even while in the air
        jz      .no_new_press
        cmp     byte [on_ground],0
        je      .no_new_press           ; in the air: no double jump
        mov     word [vel_y],JUMP_START_SPEED
        mov     byte [on_ground],0
        jmp     .jump_done

.no_new_press:                          ; ---- variable jump height -----------
        cmp     byte [key_state+SC_SPACE],0
        jne     .jump_done              ; Space still held: keep full jump
        cmp     byte [on_ground],0
        jne     .jump_done              ; standing: nothing to cut
        cmp     word [vel_y],JUMP_CUTOFF_SPEED
        jge     .jump_done              ; already slower than the cut-off
        mov     word [vel_y],JUMP_CUTOFF_SPEED  ; rising too fast: cut to -2.0
.jump_done:
        pop     dx
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  AccelerateAxis  -  one frame of "a direction key is held"
;  Input   : AX = signed speed measured IN the pressed direction
;                 (positive = already moving that way, negative = against it)
;            DX = positive speed limit
;  Output  : AX = new speed in that direction
;  Changes : AX only
; ----------------------------------------------------------------------------
AccelerateAxis:
        test    ax,ax
        jns     .not_against
        add     ax,BRAKE_DECEL          ; moving AGAINST the key: brake hard
        ret
.not_against:
        cmp     ax,dx
        jl      .below_limit
        je      .done                   ; exactly at the limit: hold it
        sub     ax,FRICTION             ; ABOVE the limit (Shift was released):
        cmp     ax,dx                   ; ease down, but never below the limit
        jge     .done
        mov     ax,dx
        ret
.below_limit:
        add     ax,WALK_ACCEL           ; normal acceleration
        cmp     ax,dx
        jle     .done
        mov     ax,dx                   ; do not overshoot the limit
.done:
        ret

; ----------------------------------------------------------------------------
;  ApplyFriction  -  slide vel_x towards 0 by FRICTION per frame, never past 0
;  Input / Output / Changes : vel_x / vel_x / none
; ----------------------------------------------------------------------------
ApplyFriction:
        push    ax
        mov     ax,[vel_x]
        test    ax,ax
        jz      .done                   ; already stopped
        js      .moving_left
        sub     ax,FRICTION             ; moving right: reduce
        jns     .store                  ; still >= 0
        xor     ax,ax                   ; crossed zero: stop exactly
        jmp     .store
.moving_left:
        add     ax,FRICTION             ; moving left: reduce magnitude
        js      .store                  ; still < 0
        xor     ax,ax
.store:
        mov     [vel_x],ax
.done:
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  PlayerMoveX  -  x += vel_x (8.8) and keep Mario inside the level
;  Input / Output / Changes : vel_x / x_int, x_frac, vel_x / none
; ----------------------------------------------------------------------------
PlayerMoveX:
        push    ax
        mov     ax,[vel_x]
        add     [x_frac],al             ; fraction byte first: sets carry
        mov     al,ah
        cbw                             ; AX = sign-extended whole-pixel part
        adc     [x_int],ax              ; whole pixels + carry from fraction

        cmp     word [x_int],MARIO_MAX_X
        jle     .check_left             ; not past the right end
        mov     word [x_int],MARIO_MAX_X
        mov     byte [x_frac],0
        mov     word [vel_x],0
        jmp     .done

.check_left:
        cmp     word [x_int],0
        jge     .done                   ; 0 or more: fine
        mov     word [x_int],0
        mov     byte [x_frac],0
        mov     word [vel_x],0
.done:
        pop     ax
        ret
; ----------------------------------------------------------------------------
;  PlayerMoveY  -  y += vel_y, land on the ground, detect the pit
;  y is the position of the FEET. Landing is only allowed when Mario is falling
;  (vel_y >= 0) AND his feet were not already below the floor line before this
;  move; that stops him being "caught" by the floor from inside a pit.
;  Input / Output / Changes : vel_y / y_int, y_frac, vel_y, on_ground / none
; ----------------------------------------------------------------------------
PlayerMoveY:
        push    ax
        push    bx
        push    cx
        mov     ax,[y_int]
        mov     [player_prev_y],ax      ; remember feet before vertical movement
        mov     ax,[vel_y]
        mov     [player_prev_vy],ax     ; remember falling/rising direction
        mov     cx,[y_int]              ; CX = feet BEFORE the move
        mov     bx,[vel_y]
        add     [y_frac],bl
        mov     al,bh
        cbw
        adc     [y_int],ax
        mov     byte [on_ground],0      ; assume airborne until proven standing

        ;;-----------pipe collision 
        call    PipeVerticalCollision

        cmp     word [vel_y],0
        jl      .check_pit              ; rising: cannot land
        cmp     cx,GROUND_TOP
        jg      .check_pit              ; was already under the floor line
        cmp     word [y_int],GROUND_TOP
        jl      .check_pit              ; has not reached the floor yet
        call    FeetOnGround            ; CF = 1 when solid ground is below
        jnc     .check_pit              ; over a pit: keep falling
        mov     word [y_int],GROUND_TOP ; snap feet exactly onto the floor
        mov     byte [y_frac],0
        mov     word [vel_y],0
        mov     byte [on_ground],1

.check_pit:                             ; pit = top of sprite at/below y 192
        mov     ax,[y_int]
        sub     ax,TILE_SIZE            ; top = feet - 16 (Small)
        cmp     byte [form],0
        je      .have_top
        sub     ax,TILE_SIZE            ; top = feet - 32 (Super)
.have_top:
        cmp     ax,PIT_Y
        jl      .done
        call    PlayerDie
.done:
        pop     cx
        pop     bx
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  FeetOnGround  -  is there floor under the left or right foot?
;  Looks up the demo ground row; in the full game this becomes GetTile (Mod 3).
;  Input   : x_int            Output : CF = 1 ground below, CF = 0 pit
;  Changes : flags only
; ----------------------------------------------------------------------------
FeetOnGround:
        push    ax
        push    bx
        push    si
        xor     si,si                   ; SI = probe number 0 (left) / 1 (right)
.probe_loop:
        mov     al,[foot_probe_offsets+si]  ; based-indexed table lookup
        xor     ah,ah
        add     ax,[x_int]              ; world x of this foot
        shr     ax,4                    ; /16 -> tile column
        cmp     ax,LEVEL_COLS
        jae     .next_probe             ; outside the level: no ground
        mov     bx,ax
        cmp     byte [demo_ground_row+bx],0
        jne     .found                  ; solid tile under this foot
.next_probe:
        inc     si
        cmp     si,2
        jb      .probe_loop
        clc                             ; both feet over a pit
        jmp     .out
.found:
        stc
.out:
        pop     si                      ; POP does not touch the carry flag
        pop     bx
        pop     ax
        ret

;--------------------------------------------
;------------ level time 

UpdateLevelTime:
        inc     byte [time_tick]
        cmp     byte [time_tick],30
        jb      .done
        mov     byte [time_tick],0
        dec     word [time_left]
        jnz     .done
        call    PlayerDie               ; time is up: lose a life
.done:
        ret
;------------------------------------------------------------
;--------------------- Level Complete Screen ----------------
;------------------------------------------------------------

LevelCompleteScreen:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push es

    ; Calculate time bonus = time_left * 50
    mov ax,[time_left]
    mov bx,50
    mul bx
    mov [time_bonus],ax

    ; Add time bonus to score
    add word [score_value],ax

    ; Clear screen with dark background
    mov es,[fb_seg]
    xor di,di
    mov ax,0101h
    mov cx,FB_WORDS
    rep stosw

    ; Outer yellow frame
    push word 20
    push word 20
    push word 280
    push word 3
    push word C_YELLOW
    call FillRect

    push word 20
    push word 177
    push word 280
    push word 3
    push word C_YELLOW
    call FillRect

    push word 20
    push word 20
    push word 3
    push word 160
    push word C_YELLOW
    call FillRect

    push word 297
    push word 20
    push word 3
    push word 160
    push word C_YELLOW
    call FillRect

    call PresentFrame

    ; Heading
    mov dh,3
    mov dl,12
    mov bl,C_YELLOW
    mov si,str_level_complete
    call ShowText

    ; SCORE
    mov dh,8
    mov dl,7
    mov bl,C_WHITE
    mov si,str_score_label
    call ShowText

    mov ax,[score_value]
    mov cx,6
    call PrintNumber

    ; COINS
    mov dh,10
    mov dl,7
    mov bl,C_WHITE
    mov si,str_coins_label
    call ShowText

    mov ax,[coin_count]
    mov cx,2
    call PrintNumber

    ; TIME LEFT
    mov dh,12
    mov dl,7
    mov bl,C_WHITE
    mov si,str_time_left
    call ShowText

    mov ax,[time_left]
    mov cx,3
    call PrintNumber

    ; x 50 =
    mov dh,12
    mov dl,22
    mov bl,C_WHITE
    mov si,str_time_multiplier
    call ShowText

    mov ax,[time_bonus]
    mov cx,5
    call PrintNumber

    ; TIME BONUS
    mov dh,14
    mov dl,7
    mov bl,C_WHITE
    mov si,str_time_bonus
    call ShowText

    mov ax,[time_bonus]
    mov cx,5
    call PrintNumber

    ; FINAL SCORE
    mov dh,16
    mov dl,7
    mov bl,C_WHITE
    mov si,str_final_score
    call ShowText

    mov ax,[score_value]
    mov cx,6
    call PrintNumber

    ; ENTER message
    mov dh,19
    mov dl,10
    mov bl,C_LGREEN
    mov si,str_continue
    call ShowText

.wait_enter:
    hlt
    cmp byte [key_state+SC_ESC],0
    je .check_enter
    jmp exit_game

.check_enter:
    cmp byte [key_state+SC_ENTER],0
    je .wait_enter

.wait_release:
    hlt
    cmp byte [key_state+SC_ENTER],0
    jne .wait_release

    pop es
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; ----------------------------------------------------------------------------
;  CameraUpdate  -  Section 5.3 camera rule, once per frame after Mario moves
;    1. screen_x = world_x - camera_x
;    2. if screen_x > 160: new_camera = world_x - 160
;    3. limit new_camera to 640
;    4. camera never decreases
;    5. left wall: world_x < camera_x -> world_x = camera_x, speed = 0
;  Input / Output / Changes : x_int, camera_x / camera_x, x_int, vel_x / none
; ----------------------------------------------------------------------------
CameraUpdate:
        push    ax
        mov     ax,[x_int]
        sub     ax,CAMERA_FOLLOW_X      ; desired camera = world_x - 160
        jns     .not_negative
        xor     ax,ax                   ; never before the start of the level
.not_negative:
        cmp     ax,CAMERA_MAX
        jle     .store
        mov     ax,CAMERA_MAX           ; never past the end of the level
.store:
        mov     [camera_x],ax
        pop     ax
        ret
; ----------------------------------------------------------------------------
;  PlayerUpdateTimers  -  invulnerability countdown and run-animation counter
;  Input / Output / Changes : invuln_timer, on_ground, vel_x /
;                             invuln_timer, anim_counter, run_frame / none
; ----------------------------------------------------------------------------
PlayerUpdateTimers:
        push    ax
        cmp     byte [invuln_timer],0
        je      .anim
        dec     byte [invuln_timer]     ; one frame less of invulnerability
.anim:
        cmp     byte [on_ground],0
        je      .reset_anim             ; in the air: jump pose, no stepping
        cmp     word [vel_x],0
        je      .reset_anim             ; standing still
        inc     byte [anim_counter]
        mov     al,[anim_counter]
        shr     al,ANIM_FRAMES_SHIFT    ; slow the counter down (/4)
        and     al,1                    ; toggles 0,1,0,1 ...
        mov     [run_frame],al
        jmp     .done
.reset_anim:
        mov     byte [anim_counter],0
        mov     byte [run_frame],0
.done:
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  DrawPlayer  -  choose the sprite (form + pose + facing) and draw Mario
;    sprite_table index = form*3 + pose    (based-indexed addressing)
;    Screen position:  x = world_x - camera_x,  top y = feet_y - height
;  Input / Output / Changes : hero variables / frame buffer / none
; ----------------------------------------------------------------------------
DrawPlayer:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si

        ; ---- pose: jump in the air, run frame while walking, else stand -----
        mov     bx,POSE_JUMP
        cmp     byte [on_ground],0
        je      .pose_chosen
        mov     bx,POSE_STAND
        cmp     byte [run_frame],0
        je      .pose_chosen
        mov     bx,POSE_RUN
.pose_chosen:                           ; BX = pose 0..2

        ; ---- form selects the group of three sprites and the height ---------
        xor     dx,dx                   ; DX = sprite flags (build below)
        mov     cx,TILE_SIZE            ; CX = sprite height
        mov     al,[form]
        xor     ah,ah                   ; AX = form (0 or 1)
        mov     si,ax
        shl     si,1
        add     si,ax                   ; SI = form * 3
        cmp     byte [form],0
        je      .height_set
        mov     cx,TILE_SIZE*2          ; Super Mario is 32 px tall
        or      dx,SPR_TALL
.height_set:
        add     si,bx                   ; SI = form*3 + pose
        shl     si,1                    ; word table: 2 bytes per entry
        mov     si,[sprite_table+si]    ; SI = address of the chosen bitmap

        cmp     byte [facing],FACING_LEFT
        jne     .no_mirror
        or      dx,SPR_MIRROR           ; art faces right: mirror for left
.no_mirror:
        cmp     byte [invuln_timer],0   ; blink while invulnerable:
        je      .flags_done
        test    byte [invuln_timer],4   ; hidden for 4 frames, shown for 4
        jz      .flags_done
        or      dx,SPR_HIDE
.flags_done:
        mov     ax,[x_int]
        sub     ax,[camera_x]           ; screen x = world x - camera x
        mov     bx,[y_int]
        sub     bx,cx                   ; top y = feet y - height
        push    ax                      ; DrawSprite(x, y, address, flags)
        push    bx
        push    si
        push    dx
        call    DrawSprite

        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret

; ----------------------------------------------------------------------------
;  DrawGround  -  scrolling test floor from demo_ground_row (rows 10 and 11)
;  Draws the 20 visible columns + 1 partial one (Section 5.3 "What to draw"):
;     first column = camera_x / 16,   first x = -(camera_x mod 16)
;  Input / Output / Changes : camera_x / frame buffer / none
; ----------------------------------------------------------------------------
DrawGround:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        mov     si,[camera_x]
        shr     si,4                    ; SI = first visible tile column
        mov     bx,[camera_x]
        and     bx,15                   ; BX = pixel offset inside that tile
        xor     cx,cx                   ; CX = screen column 0..20
.column_loop:
        mov     di,si
        add     di,cx                   ; DI = world tile column
        cmp     di,LEVEL_COLS
        jae     .next_column            ; past the end of the level
        cmp     byte [demo_ground_row+di],0
        je      .next_column            ; pit: nothing to draw
        mov     ax,cx
        shl     ax,4                    ; column * 16
        sub     ax,bx                   ; minus the scroll offset
        mov     dx,ax                   ; DX = screen x of this tile
        push    dx                      ; grass strip (top 4 rows)
        push    word GROUND_TOP
        push    word TILE_SIZE
        push    word 4
        push    word C_GRASS
        call    FillRect
        push    dx                      ; dirt (remaining 28 rows)
        push    word GROUND_TOP+4
        push    word TILE_SIZE
        push    word 28
        push    word C_DIRT
        call    FillRect
.next_column:
        inc     cx
        cmp     cx,21
        jb      .column_loop
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret

; ============================================================================
;                         ENEMY MODULE: GOOMBAS
; ============================================================================
; Each Goomba is 16x16 pixels and walks between a left and right patrol limit.
; Mario defeats it by landing on its head while falling. Touching its side
; hurts Mario: Super Mario shrinks; Small Mario is reset to the start.
;
; World coordinates are used here, just like x_int. EnemyDraw subtracts the
; camera position before calling DrawSprite.

EnemyInit:
        mov     word [enemy_x],240
        mov     word [enemy_x+2],480
        mov     word [enemy_x+4],720
        mov     word [enemy_left],210
        mov     word [enemy_left+2],450
        mov     word [enemy_left+4],690
        mov     word [enemy_right],290
        mov     word [enemy_right+2],510
        mov     word [enemy_right+4],750
        mov     byte [enemy_dir],1
        mov     byte [enemy_dir+1],1
        mov     byte [enemy_dir+2],1
        mov     byte [enemy_active],1
        mov     byte [enemy_active+1],1
        mov     byte [enemy_active+2],1
        mov     byte [enemy_anim],0
        mov     byte [enemy_anim+1],0
        mov     byte [enemy_anim+2],0
        ret

; ----------------------------------------------------------------------------
; EnemyUpdate - move each active Goomba and check contact with Mario
; Runs once per game frame. A Goomba moves one pixel every two frames.
; ----------------------------------------------------------------------------
EnemyUpdate:
        push    ax
        push    bx
        push    dx
        push    si
        xor     si,si                   ; word-array offset: 0, 2, 4
        xor     bx,bx                   ; byte-array index: 0, 1, 2
.loop:
        cmp     byte [enemy_active+bx],0
        jne      $+5
        jmp near .next_enemy

        ; ---- slow the enemy down: move once every two frames ---------------
        inc     byte [enemy_anim+bx]
        cmp     byte [enemy_anim+bx],2
        jb      .check_collision
        mov     byte [enemy_anim+bx],0
        cmp     byte [enemy_dir+bx],0
        je      .move_left

        ; Direction 1 = right
        inc     word [enemy_x+si]
        mov     ax,[enemy_x+si]
        cmp     ax,[enemy_right+si]
        jb      .check_collision
        mov     byte [enemy_dir+bx],0
        jmp     .check_collision

.move_left:
        dec     word [enemy_x+si]
        mov     ax,[enemy_x+si]
        cmp     ax,[enemy_left+si]
        ja      .check_collision
        mov     byte [enemy_dir+bx],1

.check_collision:
        ; Horizontal overlap: Mario's 16-pixel box vs Goomba's 16-pixel box.
        mov     ax,[x_int]
        add     ax,14
        cmp     ax,[enemy_x+si]
        jle     .next_enemy            ; Mario is completely to the left
        mov     ax,[enemy_x+si]
        add     ax,14
        cmp     [x_int],ax
        jge     .next_enemy            ; Mario is completely to the right

        ; Vertical overlap. Goomba occupies y=144..159 (feet at 160).
        mov     ax,[y_int]
        cmp     ax,GROUND_TOP-TILE_SIZE
        jle     .next_enemy            ; Mario's feet are above its head
        mov     ax,[y_int]
        cmp     byte [form],0
        je      .small_height
        sub     ax,TILE_SIZE*2         ; Super Mario is 32 pixels tall
        jmp     .height_ready
.small_height:
        sub     ax,TILE_SIZE           ; Small Mario is 16 pixels tall
.height_ready:
        cmp     ax,GROUND_TOP
        jge     .next_enemy            ; Mario's head is below the Goomba

        ; ---- stomp test ----------------------------------------------------
        ; Save the player's previous feet Y and vertical speed in PlayerMoveY.
        ; This still works when the floor routine sets vel_y to zero on landing.
        cmp     word [player_prev_vy],0
        jle     .side_contact
        cmp     word [player_prev_y],GROUND_TOP-TILE_SIZE
        jg      .side_contact
        cmp     word [y_int],GROUND_TOP-TILE_SIZE
        jl      .side_contact

        ; Mario landed on top: remove this Goomba and bounce Mario upward.
        mov     byte [enemy_active+bx],0
        mov     word [vel_y],JUMP_START_SPEED
        mov     byte [on_ground],0
        inc     byte [stomp_chain]
        jmp     .next_enemy

.side_contact:
        call    PlayerHurt

.next_enemy:
        add     si,2
        inc     bx
        cmp     bx,ENEMY_COUNT
        jb      .loop

        pop     si
        pop     dx
        pop     bx
        pop     ax
        ret

; ----------------------------------------------------------------------------
; EnemyDraw - draw every active Goomba at its camera-adjusted screen position
; ----------------------------------------------------------------------------
EnemyDraw:
        push    ax
        push    bx
        push    si
        xor     si,si
        xor     bx,bx
.loop:
        cmp     byte [enemy_active+bx],0
        je      .next_enemy
        mov     ax,[enemy_x+si]
        sub     ax,[camera_x]           ; screen x = world x - camera x
        push    ax
        push    word GROUND_TOP-TILE_SIZE
        push    word spr_goomba
        push    word 0                  ; no mirroring / hiding / tall flag
        call    DrawSprite
.next_enemy:
        add     si,2
        inc     bx
        cmp     bx,ENEMY_COUNT
        jb      .loop
        pop     si
        pop     bx
        pop     ax
        ret

;-----------------------------------------------------------------------------
;   Question Block initialization
;-----------------------------------------------------------------------------
QuestionBlockInit:
    mov word [question_x],200
    mov word [question_x+2],350

    mov word [question_y],96
    mov word [question_y+2],96

    mov byte [question_used],0
    mov byte [question_used+1],0
    
    mov byte [question_content],CONTENT_COIN
    mov byte [question_content+1],CONTENT_MUSHROOM
    
    mov byte [mushroom_active],0
    
    mov byte [coin_active],0
    mov byte [coin_timer],0

    ret

;-----------------------------------------------------------------------------
;   Question Block Update
;-----------------------------------------------------------------------------
QuestionBlockUpdate:
    push ax
    push bx
    push cx
    push dx
    push si

    xor si,si
    xor bx,bx

.loop:
    cmp byte [question_used+bx],1
    jne $+5
    jmp near .next

    ; Check whether Mario is moving upward
    cmp word [player_prev_vy],0
    jl $+5
    jmp near .next

    ; Check horizontal overlap
    mov ax,[x_int]
    add ax,14
    cmp ax,[question_x+si]
    jge $+5
    jmp near .next

    mov ax,[question_x+si]
    add ax,15
    cmp [x_int],ax
    jle $+5
    jmp near .next

    ; Find Mario's height
    mov dx,TILE_SIZE
    cmp byte [form],0
    je .height_ready
    mov dx,TILE_SIZE*2

.height_ready:
    ; Find the bottom of the block
    mov ax,[question_y+si]
    add ax,TILE_SIZE
    mov cx,ax

    ; Previous head position must be at or below block bottom
    mov ax,[player_prev_y]
    sub ax,dx
    cmp ax,cx
    jl .next

    ; Current head must have reached or crossed block bottom
    mov ax,[y_int]
    sub ax,dx
    cmp ax,cx
    jg .next

    ; Collision detected: stop Mario at the block
    mov ax,cx
    add ax,dx
    mov [y_int],ax
    mov byte [y_frac],0
    mov word [vel_y],0

    ; Mark this block as used
    mov byte [question_used+bx],1

    ;-------- Give the content of this block---------

    cmp byte [question_content+bx],CONTENT_COIN
    jne .check_mushroom

    ; Increase coin count
    inc word [coin_count]

    ; Increase score
    add word [score_value],200

    ; Spawn coin above the Question Block
    mov ax,[question_x+si]
    mov [coin_x],ax

    mov ax,[question_y+si]
    sub ax,TILE_SIZE
    mov [coin_y],ax

    mov byte [coin_active],1
    mov byte [coin_timer],20

    jmp .next

.check_mushroom:
    cmp byte [question_content+bx],CONTENT_MUSHROOM
    jne .next

    ; Do not spawn another mushroom if one already exists
    cmp byte [mushroom_active],1
    je .next

    ; Spawn mushroom at the position of this Question Block
    mov ax,[question_x+si]
    mov [mushroom_x],ax

    mov ax,[question_y+si]
    sub ax,TILE_SIZE
    mov [mushroom_y],ax

    mov byte [mushroom_active],1
    mov byte [mushroom_falling],1
    mov byte [mushroom_dir],1

.next:
    add si,2
    inc bx
    cmp bx,QUESTION_COUNT
    jb .loop

    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
;-----------------------------------------------------------------------------
;   Question Block draw
;-----------------------------------------------------------------------------
QuestionBlockDraw:
    push ax
    push bx
    push dx
    push si

    xor si,si
    xor bx,bx

.loop:
    mov ax,[question_x+si]
    sub ax,[camera_x]

    push ax
    push word [question_y+si]

    cmp byte [question_used+bx],0
    jne .used

    push word spr_question
    jmp .draw

.used:
    push word spr_used

.draw:
    push word 0
    call DrawSprite

    add si,2
    inc bx
    cmp bx,QUESTION_COUNT
    jb .loop

    pop si
    pop dx
    pop bx
    pop ax
    ret

;------------------------------------------------
; MushroomUpdate
;------------------------------------------------

MushroomUpdate:
    push ax
    push bx
    push dx

    cmp byte [mushroom_active],0
    jne $+5
    jmp near .done

    ;--------------------------------
    ; First make mushroom fall
    ;--------------------------------

    cmp byte [mushroom_falling],0
    je .move_horizontal

    mov ax,[mushroom_y]
    add ax,2

    cmp ax,GROUND_TOP-TILE_SIZE
    jb .store_fall

    ; Mushroom has reached the ground
    mov ax,GROUND_TOP-TILE_SIZE
    mov byte [mushroom_falling],0

.store_fall:
    mov [mushroom_y],ax
    jmp .check_collision

    ;--------------------------------
    ; Move mushroom horizontally
    ;--------------------------------

.move_horizontal:

    cmp byte [mushroom_dir],1
    jne .move_left

    ; Move right
    inc word [mushroom_x]

    mov ax,[mushroom_x]
    cmp ax,MARIO_MAX_X
    jb .check_collision

    mov word [mushroom_x],MARIO_MAX_X
    mov byte [mushroom_dir],0
    jmp .check_collision

.move_left:

    cmp word [mushroom_x],0
    je .turn_right

    dec word [mushroom_x]
    jmp .check_collision

.turn_right:
    mov byte [mushroom_dir],1

    ;--------------------------------
    ; Check collision with Mario
    ;--------------------------------

.check_collision:

    ; Horizontal overlap
    mov ax,[x_int]
    add ax,14
    cmp ax,[mushroom_x]
    jl .done

    mov ax,[mushroom_x]
    add ax,15
    cmp [x_int],ax
    jg .done

    ; Find Mario's height
    mov dx,TILE_SIZE

    cmp byte [form],0
    je .height_ready

    mov dx,TILE_SIZE*2

.height_ready:

    ; Mario's head position
    mov ax,[y_int]
    sub ax,dx

    ; Mushroom's bottom position
    mov bx,[mushroom_y]
    add bx,TILE_SIZE

    ; Check vertical overlap
    cmp ax,bx
    jge .done

    mov bx,[mushroom_y]
    cmp [y_int],bx
    jle .done

    ;--------------------------------
    ; Mario collected the mushroom
    ;--------------------------------

    cmp byte [form],0
    jne .already_super

    ; Small Mario becomes Super Mario
    mov byte [form],1
    mov byte [hp],2
    jmp .remove_mushroom

.already_super:

    ; Already Super: give bonus score
    add word [score_value],1000

.remove_mushroom:

    mov byte [mushroom_active],0

.done:
    pop dx
    pop bx
    pop ax
    ret


;------------------------------------------------
; MushroomDraw
;------------------------------------------------

MushroomDraw:
    push ax

    cmp byte [mushroom_active],0
    je .done

    ; Convert world X into screen X
    mov ax,[mushroom_x]
    sub ax,[camera_x]

    push ax
    push word [mushroom_y]
    push word spr_mushroom
    push word 0
    call DrawSprite

.done:
    pop ax
    ret

;-----------------------------------------
; Coin Update
;-----------------------------------------

CoinUpdate:
    push ax

    cmp byte [coin_active],0
    je .done

    ; Move coin upward
    sub word [coin_y],2

    ; Reduce animation timer
    dec byte [coin_timer]

    ; Remove coin when timer reaches zero
    cmp byte [coin_timer],0
    jne .done

    mov byte [coin_active],0

.done:
    pop ax
    ret

;-----------------------------------------
; Coin Draw
;-----------------------------------------

CoinDraw:
    push ax

    cmp byte [coin_active],0
    je .done

    mov ax,[coin_x]
    sub ax,[camera_x]

    push ax
    push word [coin_y]
    push word spr_coin
    push word 0
    call DrawSprite

.done:
    pop ax
    ret

;---------------------------------------------------
;----------- Brick Block----------------------------
;---------------------------------------------------

BrickBlockCollision:
    push ax
    push bx
    push cx
    push dx
    push si

    xor si,si
    xor bx,bx

.loop:
    ; Check horizontal collision
    mov ax,[x_int]
    add ax,15
    cmp ax,[brick_x+si]
    jae $+5
    jmp near .next

    mov ax,[brick_x+si]
    add ax,16
    cmp [x_int],ax
    jae .next

    ; Find Mario's height
    mov dx,TILE_SIZE
    cmp byte [form],0
    je .height_ready
    mov dx,TILE_SIZE*2

.height_ready:

    ; =================================
    ; Landing on top of brick
    ; =================================

    cmp word [player_prev_vy],0
    jle .check_bottom

    mov ax,[player_prev_y]
    cmp ax,[brick_y+si]
    ja .check_bottom

    mov ax,[y_int]
    cmp ax,[brick_y+si]
    jb .check_bottom

    ; Stop Mario on top
    mov ax,[brick_y+si]
    mov [y_int],ax
    mov byte [y_frac],0
    mov word [vel_y],0
    mov byte [on_ground],1

    jmp .done

    ; =================================
    ; Hitting brick from underneath
    ; =================================

.check_bottom:
    cmp word [player_prev_vy],0
    jge .next

    ; Block bottom = brick Y + 16
    mov cx,[brick_y+si]
    add cx,16

    ; Previous head position
    mov ax,[player_prev_y]
    sub ax,dx
    cmp ax,cx
    jb .next

    ; Current head position
    mov ax,[y_int]
    sub ax,dx
    cmp ax,cx
    ja .next

    ; Stop Mario below the brick
    mov ax,cx
    add ax,dx
    mov [y_int],ax

    mov byte [y_frac],0
    mov word [vel_y],0

    jmp .done

.next:
    add si,2
    inc bx
    cmp bx,BRICK_COUNT
    jb .loop

.done:
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret
;----------------------------
;   Brick block draw
;---------------------------

BrickBlockDraw:
    push ax
    push bx
    push dx
    push si

    xor si,si
    xor bx,bx

.loop:
    ; Calculate screen X
    mov ax,[brick_x+si]
    sub ax,[camera_x]
    mov dx,ax

    ; Outer brown border
    push dx
    push word [brick_y+si]
    push word 16
    push word 16
    push word C_BROWN
    call FillRect



    ; Inner brick surface
    mov ax,dx
    inc ax
    push ax

    mov ax,[brick_y+si]
    inc ax
    push ax

    push word 14
    push word 14
    push word C_DIRT
    call FillRect

    ; Horizontal mortar line
    mov ax,dx
    inc ax
    push ax

    mov ax,[brick_y+si]
    add ax,8
    push ax

    push word 14
    push word 1
    push word C_BROWN
    call FillRect

    add si,2
    inc bx
    cmp bx,BRICK_COUNT
    jb .loop

    pop si
    pop dx
    pop bx
    pop ax
    ret

;--------------------------------------------------------------------
;--------------------------------------------------------------------
;------------------- Pipe Collision ---------------------------------

PipeSideCollision:
    push ax
    push bx
    push cx
    push dx
    push si

    ; Find Mario's height
    mov dx,TILE_SIZE
    cmp byte [form],0
    je .height_ready
    mov dx,TILE_SIZE*2

.height_ready:
    xor si,si
    xor bx,bx

.loop:
    ; Check vertical overlap

    mov ax,[y_int]
    cmp ax,[pipe_y+si]
    jbe .next

    mov cx,[pipe_y+si]
    add cx,[pipe_height+si]

    mov ax,[y_int]
    sub ax,dx
    cmp ax,cx
    jae .next

    ; Check horizontal overlap

    mov ax,[x_int]
    add ax,16
    cmp ax,[pipe_x+si]
    jbe .next

    mov ax,[pipe_x+si]
    add ax,PIPE_WIDTH
    cmp [x_int],ax
    jae .next

    ; Determine movement direction

    cmp word [vel_x],0
    jg .moving_right
    jl .moving_left
    jmp .next

.moving_right:
    mov ax,[pipe_x+si]
    sub ax,16
    mov [x_int],ax
    jmp .stop

.moving_left:
    mov ax,[pipe_x+si]
    add ax,PIPE_WIDTH
    mov [x_int],ax

.stop:
    mov byte [x_frac],0
    mov word [vel_x],0
    jmp .done

.next:
    add si,2
    inc bx
    cmp bx,PIPE_COUNT
    jb .loop

.done:
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

;--------------------------------------------
;    Vertical

PipeVerticalCollision:
    push ax
    push bx
    push cx
    push dx
    push si

    mov dx,TILE_SIZE
    cmp byte [form],0
    je .height_ready
    mov dx,TILE_SIZE*2

.height_ready:
    xor si,si
    xor bx,bx

.loop:
    ; Check horizontal overlap

    mov ax,[x_int]
    add ax,15
    cmp ax,[pipe_x+si]
    jb .next

    mov ax,[pipe_x+si]
    add ax,PIPE_WIDTH
    cmp [x_int],ax
    jae .next

    ; Calculate bottom of pipe

    mov cx,[pipe_y+si]
    add cx,[pipe_height+si]

    ; =================================
    ; Landing on top
    ; =================================

    cmp word [player_prev_vy],0
    jle .check_bottom

    mov ax,[player_prev_y]
    cmp ax,[pipe_y+si]
    ja .check_bottom

    mov ax,[y_int]
    cmp ax,[pipe_y+si]
    jb .check_bottom

    mov ax,[pipe_y+si]
    mov [y_int],ax

    mov byte [y_frac],0
    mov word [vel_y],0
    mov byte [on_ground],1

    jmp .done

    ; =================================
    ; Hitting underside
    ; =================================

.check_bottom:
    cmp word [player_prev_vy],0
    jge .next

    ; Previous head must be below pipe bottom

    mov ax,[player_prev_y]
    sub ax,dx
    cmp ax,cx
    jb .next

    ; Current head must reach pipe bottom

    mov ax,[y_int]
    sub ax,dx
    cmp ax,cx
    ja .next

    ; Stop Mario below the pipe

    mov ax,cx
    add ax,dx
    mov [y_int],ax

    mov byte [y_frac],0
    mov word [vel_y],0

    jmp .done

.next:
    add si,2
    inc bx
    cmp bx,PIPE_COUNT
    jb .loop

.done:
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

;-------------pipe Draw--------------

PipeDraw:
    push ax
    push bx
    push cx
    push dx
    push si

    xor si,si
    xor bx,bx

.loop:
    ; Screen X = world X - camera X

    mov ax,[pipe_x+si]
    sub ax,[camera_x]
    mov dx,ax

    ; Pipe body

    push dx

    mov ax,[pipe_y+si]
    add ax,PIPE_TOP_HEIGHT
    push ax

    push word PIPE_WIDTH

    mov ax,[pipe_height+si]
    sub ax,PIPE_TOP_HEIGHT
    push ax

    push word C_GRASS
    call FillRect

    ; Lighter vertical highlight

    mov ax,dx
    add ax,5
    push ax

    mov ax,[pipe_y+si]
    add ax,PIPE_TOP_HEIGHT
    push ax

    push word 5

    mov ax,[pipe_height+si]
    sub ax,PIPE_TOP_HEIGHT
    push ax

    push word C_LGREEN
    call FillRect

    ; Top rim

    mov ax,dx
    sub ax,4
    push ax

    push word [pipe_y+si]
    push word PIPE_TOP_WIDTH
    push word PIPE_TOP_HEIGHT
    push word C_LGREEN
    call FillRect

    add si,2
    inc bx
    cmp bx,PIPE_COUNT
    jb .loop

    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

;----------------------------------------------------------

;------------------ Flag Draw -----------------------------

;----------------------------------------------------------

DrawFlag:
    push ax
    push bx

    mov ax,[flag_x]
    sub ax,[camera_x]
    mov bx,ax

    ; Flag pole
    push bx
    push word FLAG_Y
    push word 3
    push word GROUND_TOP-FLAG_Y
    push word C_WHITE
    call FillRect

    ; Flag
    mov ax,bx
    add ax,3
    push ax
    push word 52
    push word 24
    push word 16
    push word C_RED
    call FillRect

    ; Flag bottom detail
    mov ax,bx
    add ax,3
    push ax
    push word 64
    push word 16
    push word 4
    push word C_YELLOW
    call FillRect

    pop bx
    pop ax
    ret

;------------------------
;   check flag
 
; CheckFlag: Mario touching the pole (or past it) completes the level
CheckFlag:
        cmp     word [x_int],FLAG_X-14  ; hit-box is ~14 px wide
        jb      .done
        mov     byte [level_complete],1
.done:
        ret

; ----------------------------------------------------------------------------
;  DrawLives  -  one small icon (red cap over skin face) per life, top left
;  Input / Output / Changes : lives / frame buffer / none
; ----------------------------------------------------------------------------
DrawLives:
    push ax
    push bx
    push cx

    xor cx,cx
    mov cl,[lives]

    mov bx,5

    or cx,cx
    jnz .draw
    jmp .done

.draw:
    push bx
    push 5
    push spr_heart
    push 0
    call DrawSprite

    add bx,19

    dec cx
    jz .done
    jmp near .draw

.done:
    pop cx
    pop bx
    pop ax
    ret


; ============================================================================
;                                   DATA
; ============================================================================
msg_no_memory   db  'Not enough free memory for the frame buffer.',13,10,'$'

; ---- system / interrupt data -------------------------------------------------
fb_seg          dw  0                   ; segment of the off-screen frame buffer
old_kb_off      dw  0                   ; saved INT 09h vector
old_kb_seg      dw  0
old_timer       dd  0                   ; saved INT 08h vector (offset, segment)
tick_count      dw  0                   ; +1 per timer tick (30 per second)
last_tick       dw  0                   ; value seen by the previous frame
bios_acc        dw  0                   ; accumulator for chaining the old IRQ0
ext_pending     db  0                   ; 1 = previous scan byte was E0h/E1h
paused          db  0

; ---- keyboard: 1 = held, indexed by scan code (Module 7) ------------------
key_state       times 128 db 0
p_latch         db  0                   ; edge-detect latches (KeyPressedOnce)
s_latch         db  0
h_latch         db  0
jump_latch      db  0

; ---- hero data (Module 9): kept together as the spec asks -------------------
x_int           dw  0                   ; world x, whole pixels (sprite left)
x_frac          db  0                   ; world x, fraction (1/256 pixel)
y_int           dw  0                   ; world y of the FEET, whole pixels
y_frac          db  0
player_prev_y   dw  0                   ; feet Y before the latest vertical move
player_prev_vy  dw  0                   ; vertical speed before the latest move
vel_x           dw  0                   ; 8.8 signed
vel_y           dw  0                   ; 8.8 signed (negative = up)
on_ground       db  1
form            db  0                   ; 0 = Small, 1 = Super
hp              db  1                   ; health 1 or 2
invuln_timer    db  0                   ; frames of invulnerability left
stomp_chain     db  0                   ; used later by the enemy module
facing          db  FACING_RIGHT
last_dir        db  FACING_RIGHT        ; arrow pressed last (set by the ISR)
anim_counter    db  0
run_frame       db  0
camera_x        dw  0

lives           db  START_LIVES

; ---- Goomba state: word arrays use offsets 0,2,4; byte arrays use 0,1,2 -
enemy_x         dw  0,0,0               ; left edge in world pixels
enemy_left      dw  0,0,0               ; left patrol limit
enemy_right     dw  0,0,0               ; right patrol limit
enemy_dir       db  0,0,0               ; 1 = right, 0 = left
enemy_active    db  0,0,0               ; 1 = alive, 0 = defeated
enemy_anim      db  0,0,0               ; frame counter for slower movement

;-------------- Coin data
coin_x       dw 0
coin_y       dw 0
coin_active  db 0
coin_timer   db 0

;----------------- Question Block data
question_x      dw 0,0
question_y      dw 0,0
question_used   db 0,0
question_content db 0,0             ; what each block holds

;-------------Bricks can be used as floating bridges
brick_x dw 400,416,432,448,464
brick_y dw 96,96,96,96,96

;------------- Mushroom data

mushroom_x       dw 0
mushroom_y       dw 0
mushroom_active  db 0
mushroom_falling db 0
mushroom_dir     db 1

;--------------Score, Coin and time
score_value     dw  0
coin_count      dw  0
time_left       dw  0

;--------------Pipe data
pipe_x      dw 300,520
pipe_y      dw 112,96
pipe_height dw 48,64

;------------------------Flag data
flag_x          dw FLAG_X
level_complete  db 0
time_tick       db 0
time_bonus      dw 0


;-------------------------------
;  level Complete Data
;-------------------------------

str_level_complete db 'LEVEL COMPLETE!',0
str_score_label    db 'SCORE',0
str_coins_label    db 'COINS       x ',0
str_time_left      db 'TIME LEFT',0
str_time_multiplier db 'x 50 = ',0
str_time_bonus     db 'TIME BONUS  + ',0
str_final_score    db 'FINAL SCORE',0
str_continue       db 'Press ENTER to continue',0

;------------------------------
;    GAme over Screen Data

str_gameover    db  'G A M E   O V E R',0
str_score       db  'Final Score: ',0
str_coins       db  'Coins: ',0
str_time        db  'Time: ',0
str_enter       db  'Press ENTER for the title',0

; ---- test level: one byte per tile column, 1 = ground, 0 = pit -------------
foot_probe_offsets db FOOT_PROBE_LEFT, FOOT_PROBE_RIGHT
demo_ground_row:
        db  1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1     ; cols  0-19
        db  1,1,0,0,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1     ; cols 20-39, pit at 22-23
        db  1,1,1,1,1,1,1,1,1,0,0,0,1,1,1,1,1,1,1,1     ; cols 40-59, pit at 49-51

; ---- palette: R,G,B with 6 bits per channel (= 8-bit value / 4) -----------
palette_table:
        db   0, 0, 0            ; 0 black / transparent
        db  23,37,63            ; 1 sky     (92,148,252)
        db  54,10, 0            ; 2 red     (216, 40,  0)
        db  63,47,37            ; 3 skin    (252,188,148)
        db   0,22,62            ; 4 blue    (  0, 88,248)
        db  34,19, 0            ; 5 brown   (136, 76,  0)
        db  63,54,17            ; 6 yellow  (252,216, 68)
        db   0,42, 0            ; 7 grass
        db  50,19, 3            ; 8 dirt
        db  63,63,63            ; 9  white
        db  38,58,38            ; 10 light green

; ---- 16x16 Goomba bitmap: brown body, skin-coloured face/teeth ------------
spr_goomba:
        db 0,0,0,0,0,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,0,0,0,0,0,0
        db 0,0,0,0,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,0,0,0,0,0
        db 0,0,0,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,0,0,0,0
        db 0,0,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,0,0,0
        db 0,C_BROWN,C_BROWN,C_BROWN,C_SKIN,C_SKIN,C_BROWN,C_BROWN,C_BROWN,C_SKIN,C_SKIN,C_BROWN,C_BROWN,C_BROWN,0,0
        db C_BROWN,C_BROWN,C_BROWN,C_SKIN,C_SKIN,C_SKIN,C_BROWN,C_BROWN,C_BROWN,C_SKIN,C_SKIN,C_SKIN,C_BROWN,C_BROWN,C_BROWN,0
        db C_BROWN,C_BROWN,C_SKIN,C_SKIN,C_BROWN,C_SKIN,C_BROWN,C_BROWN,C_BROWN,C_SKIN,C_BROWN,C_SKIN,C_SKIN,C_BROWN,C_BROWN,0
        db C_BROWN,C_BROWN,C_SKIN,C_SKIN,C_BROWN,C_SKIN,C_BROWN,C_BROWN,C_BROWN,C_SKIN,C_BROWN,C_SKIN,C_SKIN,C_BROWN,C_BROWN,0
        db 0,C_BROWN,C_BROWN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_BROWN,C_BROWN,0,0
        db 0,0,C_BROWN,C_BROWN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_BROWN,C_BROWN,0,0,0
        db 0,0,0,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,0,0,0,0
        db 0,0,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,0,0,0
        db 0,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,0,0
        db C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,C_BROWN,0
        db C_BROWN,C_BROWN,C_BROWN,C_BROWN,0,0,0,0,0,0,0,0,C_BROWN,C_BROWN,C_BROWN,C_BROWN
        db C_BROWN,C_BROWN,C_BROWN,0,0,0,0,0,0,0,0,0,0,C_BROWN,C_BROWN,C_BROWN

;-----------------------------------------
;           Heart
;-----------------------------------------
spr_heart:
    db 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    db 0,0,0,0,2,2,2,0,0,2,2,2,0,0,0,0
    db 0,0,0,2,2,2,2,2,2,2,2,2,2,0,0,0
    db 0,0,2,2,2,2,2,2,2,2,2,2,2,2,0,0
    db 0,2,2,2,2,2,2,2,2,2,2,2,2,2,2,0
    db 0,2,2,2,2,2,2,2,2,2,2,2,2,2,2,0
    db 0,2,2,2,2,2,2,2,2,2,2,2,2,2,2,0
    db 0,0,2,2,2,2,2,2,2,2,2,2,2,2,0,0
    db 0,0,0,2,2,2,2,2,2,2,2,2,2,0,0,0
    db 0,0,0,0,2,2,2,2,2,2,2,2,0,0,0,0
    db 0,0,0,0,0,2,2,2,2,2,2,0,0,0,0,0
    db 0,0,0,0,0,0,2,2,2,2,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,2,2,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0


;--------------------------------
; 16x16 Mushroom sprite
;--------------------------------

spr_mushroom:

    db 0,0,0,0,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,0,0,0,0
    db 0,0,0,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,0,0,0
    db 0,0,C_RED,C_RED,C_WHITE,C_WHITE,C_RED,C_RED,C_RED,C_RED,C_WHITE,C_WHITE,C_RED,C_RED,0,0
    db 0,C_RED,C_RED,C_RED,C_WHITE,C_WHITE,C_RED,C_RED,C_RED,C_RED,C_WHITE,C_WHITE,C_RED,C_RED,C_RED,0
    db 0,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,0
    db C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED
    db C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED
    db 0,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,C_RED,0
    db 0,0,0,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,0,0,0
    db 0,0,0,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,0,0,0
    db 0,0,0,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,0,0,0
    db 0,0,0,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,0,0,0
    db 0,0,0,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,0,0,0
    db 0,0,0,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,0,0,0
    db 0,0,0,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,0,0,0
    db 0,0,0,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,C_SKIN,0,0,0


;-----------------------------------------
; Coin Sprite - 16x16
;-----------------------------------------

spr_coin:
    db 0,0,0,0,0,0,C_YELLOW,C_YELLOW,0,0,0,0,0,0,0,0
    db 0,0,0,0,0,C_YELLOW,C_WHITE,C_WHITE,C_YELLOW,0,0,0,0,0,0,0
    db 0,0,0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0,0,0
    db 0,0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0,0
    db 0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0
    db 0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0
    db 0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0
    db 0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0
    db 0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0
    db 0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0
    db 0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0
    db 0,0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0,0
    db 0,0,0,0,C_YELLOW,C_WHITE,C_YELLOW,C_YELLOW,C_WHITE,C_YELLOW,0,0,0,0,0,0
    db 0,0,0,0,0,C_YELLOW,C_WHITE,C_WHITE,C_YELLOW,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,C_YELLOW,C_YELLOW,0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0

;-------- Question Block

spr_question:
    db 5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    db 5,6,6,6,6,6,6,6,6,6,6,6,6,6,6,5
    db 5,6,6,6,6,6,6,6,6,6,6,6,6,6,6,5
    db 5,6,6,6,6,5,5,5,5,5,6,6,6,6,6,5
    db 5,6,6,6,5,5,6,6,6,6,5,6,6,6,6,5
    db 5,6,6,6,6,6,6,6,6,5,6,6,6,6,6,5
    db 5,6,6,6,6,6,6,6,5,6,6,6,6,6,6,5
    db 5,6,6,6,6,6,6,5,6,6,6,6,6,6,6,5
    db 5,6,6,6,6,6,5,6,6,6,6,6,6,6,6,5
    db 5,6,6,6,6,6,5,6,6,6,6,6,6,6,6,5
    db 5,6,6,6,6,6,5,6,6,6,6,6,6,6,6,5
    db 5,6,6,6,6,6,6,6,6,6,6,6,6,6,6,5
    db 5,6,6,6,6,6,5,5,6,6,6,6,6,6,6,5
    db 5,6,6,6,6,6,5,5,6,6,6,6,6,6,6,5
    db 5,6,6,6,6,6,6,6,6,6,6,6,6,6,6,5
    db 5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5

spr_used:
    db 5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,8,8,8,8,8,8,8,8,8,8,8,8,8,8,5
    db 5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5

; ---- sprite lookup: index = form*3 + pose -----------------------------------
sprite_table:
        dw  spr_small_stand, spr_small_run, spr_small_jump
        dw  spr_super_stand, spr_super_run, spr_super_jump

; ----------------------------------------------------------------------------
;  Bitmaps copied pixel by pixel from Figure 14 of the project manual.
;  Legend:  _ transparent   r red   s skin   b blue   n brown   y yellow
;  Small Mario = 16 rows of 16 pixels.  Super Mario = 16x32: the manual draws
;  him as the same art with every row doubled, so every row below is written twice.
; ----------------------------------------------------------------------------
spr_small_stand:
        db  _,_,_,_,r,r,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,r,r,r,r,r,r,r,r,r,_,_,_,_
        db  _,_,_,n,n,n,s,s,n,s,_,_,_,_,_,_
        db  _,_,n,s,n,s,s,s,n,s,s,s,_,_,_,_
        db  _,_,n,s,n,n,s,s,s,n,s,s,s,_,_,_
        db  _,_,n,n,s,s,s,s,n,n,n,n,_,_,_,_
        db  _,_,_,_,s,s,s,s,s,s,s,_,_,_,_,_
        db  _,_,_,r,r,b,r,r,r,_,_,_,_,_,_,_
        db  _,_,r,r,r,b,r,r,b,r,r,r,_,_,_,_
        db  _,r,r,r,r,b,b,b,b,r,r,r,r,_,_,_
        db  _,s,s,r,b,y,b,b,y,b,r,s,s,_,_,_
        db  _,s,s,s,b,b,b,b,b,b,s,s,s,_,_,_
        db  _,_,s,b,b,b,b,b,b,b,b,s,_,_,_,_
        db  _,_,_,b,b,b,_,_,b,b,b,_,_,_,_,_
        db  _,_,n,n,n,_,_,_,_,n,n,n,_,_,_,_
        db  _,n,n,n,n,_,_,_,_,n,n,n,n,_,_,_
spr_small_run:
        db  _,_,_,_,r,r,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,r,r,r,r,r,r,r,r,r,_,_,_,_
        db  _,_,_,n,n,n,s,s,n,s,_,_,_,_,_,_
        db  _,_,n,s,n,s,s,s,n,s,s,s,_,_,_,_
        db  _,_,n,s,n,n,s,s,s,n,s,s,s,_,_,_
        db  _,_,n,n,s,s,s,s,n,n,n,n,_,_,_,_
        db  _,_,_,_,s,s,s,s,s,s,s,_,_,_,_,_
        db  _,_,_,r,r,b,r,r,r,_,_,_,_,_,_,_
        db  _,_,r,r,r,b,r,r,b,r,r,r,_,_,_,_
        db  _,r,r,r,r,b,b,b,b,r,r,r,r,_,_,_
        db  _,s,s,r,b,y,b,b,y,b,r,s,s,_,_,_
        db  _,s,s,s,b,b,b,b,b,b,s,s,s,_,_,_
        db  _,_,s,b,b,b,b,b,b,b,b,s,_,_,_,_
        db  _,_,b,b,b,b,_,_,b,b,b,_,_,_,_,_
        db  _,n,n,n,n,_,_,_,_,b,b,b,_,_,_,_
        db  _,n,n,n,_,_,_,_,_,n,n,n,n,_,_,_
spr_small_jump:
        db  _,_,_,_,r,r,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,r,r,r,r,r,r,r,r,r,_,_,_,_
        db  _,_,_,n,n,n,s,s,n,s,_,_,_,_,_,_
        db  _,_,n,s,n,s,s,s,n,s,s,s,_,_,_,_
        db  _,_,n,s,n,n,s,s,s,n,s,s,s,_,_,_
        db  _,_,n,n,s,s,s,s,n,n,n,n,_,_,_,_
        db  _,_,_,_,s,s,s,s,s,s,s,_,_,_,_,_
        db  _,_,_,r,r,b,r,r,r,_,_,_,_,_,_,_
        db  _,_,r,r,r,b,r,r,b,r,r,r,_,_,_,_
        db  _,r,r,r,r,b,b,b,b,r,r,r,r,_,_,_
        db  _,s,s,r,b,y,b,b,y,b,r,s,s,_,_,_
        db  _,s,s,s,b,b,b,b,b,b,s,s,s,_,_,_
        db  _,_,s,b,b,b,b,b,b,b,b,s,_,_,_,_
        db  _,_,b,b,b,_,_,_,_,b,b,b,_,_,_,_
        db  _,n,n,n,n,_,_,_,_,_,b,b,n,n,_,_
        db  _,n,n,n,_,_,_,_,_,_,n,n,n,n,_,_

spr_super_stand:
        db  _,_,_,_,r,r,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,_,r,r,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,r,r,r,r,r,r,r,r,r,_,_,_,_
        db  _,_,_,r,r,r,r,r,r,r,r,r,_,_,_,_
        db  _,_,_,n,n,n,s,s,n,s,_,_,_,_,_,_
        db  _,_,_,n,n,n,s,s,n,s,_,_,_,_,_,_
        db  _,_,n,s,n,s,s,s,n,s,s,s,_,_,_,_
        db  _,_,n,s,n,s,s,s,n,s,s,s,_,_,_,_
        db  _,_,n,s,n,n,s,s,s,n,s,s,s,_,_,_
        db  _,_,n,s,n,n,s,s,s,n,s,s,s,_,_,_
        db  _,_,n,n,s,s,s,s,n,n,n,n,_,_,_,_
        db  _,_,n,n,s,s,s,s,n,n,n,n,_,_,_,_
        db  _,_,_,_,s,s,s,s,s,s,s,_,_,_,_,_
        db  _,_,_,_,s,s,s,s,s,s,s,_,_,_,_,_
        db  _,_,_,r,r,b,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,r,r,b,r,r,r,_,_,_,_,_,_,_
        db  _,_,r,r,r,b,r,r,b,r,r,r,_,_,_,_
        db  _,_,r,r,r,b,r,r,b,r,r,r,_,_,_,_
        db  _,r,r,r,r,b,b,b,b,r,r,r,r,_,_,_
        db  _,r,r,r,r,b,b,b,b,r,r,r,r,_,_,_
        db  _,s,s,r,b,y,b,b,y,b,r,s,s,_,_,_
        db  _,s,s,r,b,y,b,b,y,b,r,s,s,_,_,_
        db  _,s,s,s,b,b,b,b,b,b,s,s,s,_,_,_
        db  _,s,s,s,b,b,b,b,b,b,s,s,s,_,_,_
        db  _,_,s,b,b,b,b,b,b,b,b,s,_,_,_,_
        db  _,_,s,b,b,b,b,b,b,b,b,s,_,_,_,_
        db  _,_,_,b,b,b,_,_,b,b,b,_,_,_,_,_
        db  _,_,_,b,b,b,_,_,b,b,b,_,_,_,_,_
        db  _,_,n,n,n,_,_,_,_,n,n,n,_,_,_,_
        db  _,_,n,n,n,_,_,_,_,n,n,n,_,_,_,_
        db  _,n,n,n,n,_,_,_,_,n,n,n,n,_,_,_
        db  _,n,n,n,n,_,_,_,_,n,n,n,n,_,_,_
spr_super_run:
        db  _,_,_,_,r,r,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,_,r,r,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,r,r,r,r,r,r,r,r,r,_,_,_,_
        db  _,_,_,r,r,r,r,r,r,r,r,r,_,_,_,_
        db  _,_,_,n,n,n,s,s,n,s,_,_,_,_,_,_
        db  _,_,_,n,n,n,s,s,n,s,_,_,_,_,_,_
        db  _,_,n,s,n,s,s,s,n,s,s,s,_,_,_,_
        db  _,_,n,s,n,s,s,s,n,s,s,s,_,_,_,_
        db  _,_,n,s,n,n,s,s,s,n,s,s,s,_,_,_
        db  _,_,n,s,n,n,s,s,s,n,s,s,s,_,_,_
        db  _,_,n,n,s,s,s,s,n,n,n,n,_,_,_,_
        db  _,_,n,n,s,s,s,s,n,n,n,n,_,_,_,_
        db  _,_,_,_,s,s,s,s,s,s,s,_,_,_,_,_
        db  _,_,_,_,s,s,s,s,s,s,s,_,_,_,_,_
        db  _,_,_,r,r,b,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,r,r,b,r,r,r,_,_,_,_,_,_,_
        db  _,_,r,r,r,b,r,r,b,r,r,r,_,_,_,_
        db  _,_,r,r,r,b,r,r,b,r,r,r,_,_,_,_
        db  _,r,r,r,r,b,b,b,b,r,r,r,r,_,_,_
        db  _,r,r,r,r,b,b,b,b,r,r,r,r,_,_,_
        db  _,s,s,r,b,y,b,b,y,b,r,s,s,_,_,_
        db  _,s,s,r,b,y,b,b,y,b,r,s,s,_,_,_
        db  _,s,s,s,b,b,b,b,b,b,s,s,s,_,_,_
        db  _,s,s,s,b,b,b,b,b,b,s,s,s,_,_,_
        db  _,_,s,b,b,b,b,b,b,b,b,s,_,_,_,_
        db  _,_,s,b,b,b,b,b,b,b,b,s,_,_,_,_
        db  _,_,b,b,b,b,_,_,b,b,b,_,_,_,_,_
        db  _,_,b,b,b,b,_,_,b,b,b,_,_,_,_,_
        db  _,n,n,n,n,_,_,_,_,b,b,b,_,_,_,_
        db  _,n,n,n,n,_,_,_,_,b,b,b,_,_,_,_
        db  _,n,n,n,_,_,_,_,_,n,n,n,n,_,_,_
        db  _,n,n,n,_,_,_,_,_,n,n,n,n,_,_,_
spr_super_jump:
        db  _,_,_,_,r,r,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,_,r,r,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,r,r,r,r,r,r,r,r,r,_,_,_,_
        db  _,_,_,r,r,r,r,r,r,r,r,r,_,_,_,_
        db  _,_,_,n,n,n,s,s,n,s,_,_,_,_,_,_
        db  _,_,_,n,n,n,s,s,n,s,_,_,_,_,_,_
        db  _,_,n,s,n,s,s,s,n,s,s,s,_,_,_,_
        db  _,_,n,s,n,s,s,s,n,s,s,s,_,_,_,_
        db  _,_,n,s,n,n,s,s,s,n,s,s,s,_,_,_
        db  _,_,n,s,n,n,s,s,s,n,s,s,s,_,_,_
        db  _,_,n,n,s,s,s,s,n,n,n,n,_,_,_,_
        db  _,_,n,n,s,s,s,s,n,n,n,n,_,_,_,_
        db  _,_,_,_,s,s,s,s,s,s,s,_,_,_,_,_
        db  _,_,_,_,s,s,s,s,s,s,s,_,_,_,_,_
        db  _,_,_,r,r,b,r,r,r,_,_,_,_,_,_,_
        db  _,_,_,r,r,b,r,r,r,_,_,_,_,_,_,_
        db  _,_,r,r,r,b,r,r,b,r,r,r,_,_,_,_
        db  _,_,r,r,r,b,r,r,b,r,r,r,_,_,_,_
        db  _,r,r,r,r,b,b,b,b,r,r,r,r,_,_,_
        db  _,r,r,r,r,b,b,b,b,r,r,r,r,_,_,_
        db  _,s,s,r,b,y,b,b,y,b,r,s,s,_,_,_
        db  _,s,s,r,b,y,b,b,y,b,r,s,s,_,_,_
        db  _,s,s,s,b,b,b,b,b,b,s,s,s,_,_,_
        db  _,s,s,s,b,b,b,b,b,b,s,s,s,_,_,_
        db  _,_,s,b,b,b,b,b,b,b,b,s,_,_,_,_
        db  _,_,s,b,b,b,b,b,b,b,b,s,_,_,_,_
        db  _,_,b,b,b,_,_,_,_,b,b,b,_,_,_,_
        db  _,_,b,b,b,_,_,_,_,b,b,b,_,_,_,_
        db  _,n,n,n,n,_,_,_,_,_,b,b,n,n,_,_
        db  _,n,n,n,n,_,_,_,_,_,b,b,n,n,_,_
        db  _,n,n,n,_,_,_,_,_,_,n,n,n,n,_,_
        db  _,n,n,n,_,_,_,_,_,_,n,n,n,n,_,_