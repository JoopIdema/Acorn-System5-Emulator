; ============================================================================
;  CHESS for the Acorn System 5   (6502 @ 1 MHz, teletext VDU, IMADOS)
; ============================================================================
;
;  Build   :  beebasm -i CHESS.asm -do CHESS.ssd -v      (or just: beebasm -i CHESS.asm)
;  Load    :  &2C00   Exec: &2C00      Run with  *RUN CHESS
;  Needs   :  RAM &2C00-&9400 (code &2C00-&5A00, data &6000-&9400), IMADOS (clock at &0292)
;
;  Features: full chess rules (castling, en passant, promotion, check, mate,
;            stalemate, 50-move rule, threefold repetition, insufficient material)
;            alpha-beta search with iterative deepening, quiescence search,
;            null-move pruning, killer moves, mop-up evaluation in endgames,
;            small opening book, 6 levels (time limited), hint, undo,
;            English / Dutch, colour teletext board, SID sound effects.
;
;  Keys    :  type a move as  e2e4  (promotion: e7e8q, letters q r b n or d t l p) + RETURN
;             N new game   U or Z undo (takes back a move pair)   ? hint
;             L level 1-6  T language   S sound   Q quit
;             While the computer thinks, any key makes it play its best move so far.
;
;  Memory use (all outside the IMADOS workspace &2000-&27FF):
;    &2C00-&5A00  program, tables, messages, book
;    &6000-&60FF  board (0x88), piece lists          &6100-&617F slot index per square
;    &6200-&71FF  evaluation tables                  &7200-&752F per-ply search arrays
;    &7600-&8E7F  move lists                         &8F00-&93FF game history
;    zero page    &00-&8F (IMADOS uses &A0-&FF)
;
; ---------------------------------------------------------------- hardware
; Teletext (SAA5050): control codes are stored as $80+code in screen memory.
; If your hardware wants the control codes as $00-$1F instead, set TT = 0.
TT         = $80

SCREEN     = &0400              ; 40 x 24 teletext screen RAM
CRTC_ADDR  = &0800              ; 6845 address / status register
CRTC_DATA  = &0801              ; 6845 data register
KEYREG     = &0E21              ; keyboard: bit7=1 -> no key, bit6-0 = ASCII
SID        = &0C60              ; SID (6581) base address, 1 MHz clock
TIMECLOCK  = &0292              ; IMADOS 100 Hz clock (centiseconds, little endian)
OSWRCH     = &FFF4

; teletext colours (alpha codes) and background codes
C_RED      = TT + 1
C_GREEN    = TT + 2
C_YELLOW   = TT + 3
C_BLUE     = TT + 4
C_MAGENTA  = TT + 5
C_CYAN     = TT + 6
C_WHITE    = TT + 7
T_DBLH     = TT + 13            ; double height
T_NORMH    = TT + 12            ; normal height
T_FLASH    = TT + 8
T_STEADY   = TT + 9
T_BGBLACK  = TT + 28            ; black background (set-at)
T_BGNEW    = TT + 29            ; new background = current foreground colour (set-at)

; board colours: first byte = alpha colour that selects the background, second = bg code
; light square, dark square, highlighted (last move) square
BG_LIGHT0  = C_BLUE
BG_LIGHT1  = T_BGNEW
BG_DARK0   = C_WHITE
BG_DARK1   = T_BGBLACK
BG_HI0     = C_RED
BG_HI1     = T_BGNEW
WPIECE     = C_WHITE            ; colour of white pieces
BPIECE     = C_YELLOW           ; colour of black pieces

; ---------------------------------------------------------------- engine limits
MAXPLY     = 24
MAXMOVES   = 80
INF_LO     = &00                ; +32000
INF_HI     = &7D
MATE_LO    = &30                ; 30000 = &7530
MATE_HI    = &75

; ---------------------------------------------------------------- RAM (data, not in the saved image)
BOARD      = &6000              ; 0x88 board, 128 bytes (a1=$00 ... h8=$77)
PLIST      = &6080              ; piece lists: 16 slots white, 16 slots black; square or $FF (captured)
SLOTAT     = &6100              ; slot index of the piece on each square (128 bytes)
VALLO      = &6200              ; piece-square value tables (16 pieces x 128), low bytes
VALHI      = &6A00              ; ... high bytes
; per-ply arrays, 32 bytes each
s_from     = &7200
s_to       = &7220
s_piece    = &7240
s_cap      = &7260
s_castle   = &7280
s_ep       = &72A0
s_hm       = &72C0
s_evlo     = &72E0
s_evhi     = &7300
s_flag     = &7320
s_cslot    = &7340
p_alo      = &7360
p_ahi      = &7380
p_blo      = &73A0
p_bhi      = &73C0
p_dep      = &73E0
p_cnt      = &7400
p_idx      = &7420
p_leg      = &7440
p_chk      = &7460
kf         = &7480              ; killer move (from)
kt         = &74A0              ; killer move (to)
p_nul      = &74C0              ; 1 = the move leading to this ply was a null move
p_stlo     = &74E0              ; stand-pat score (quiescence)
p_sthi     = &7500
p_qd       = &7540              ; quiescence depth
p_stg      = &7520              ; move generation stage (0 = captures, 1 = quiet moves added)
MLBASE     = &7600              ; move lists: MAXPLY+2 plies * 3*MAXMOVES bytes
HIST_F     = &8F00              ; game history (256 plies)
HIST_T     = &9000
HIST_P     = &9100
HIST_HL    = &9200              ; position hashes (index = number of plies played)
HIST_HH    = &9300

; ---------------------------------------------------------------- zero page
t0         = &00
t1         = &01
t2         = &02
t3         = &03
t4         = &04
t5         = &05
t6         = &06
t7         = &07
side       = &08                ; side to move: 0 = white, 8 = black
xside      = &09                ; the other side
ply        = &0A
ep_sq      = &0B                ; en-passant target square or $FF
castle     = &0C                ; 1=WK 2=WQ 4=BK 8=BQ
hmclock    = &0D                ; half-move clock (50-move rule)
eval_lo    = &0E                ; incremental evaluation, white minus black
eval_hi    = &0F
ksq        = &10                ; ksq+0 = white king square, ksq+8 = black king square
qmode      = &11
abort      = &12
mcount     = &13
gpiece     = &14
gtype      = &15
gsq        = &16
gdelta     = &17
sq_from    = &19
sq_to      = &1A
mvf        = &1B
mvt        = &1C
mpiece     = &1D
mcap       = &1E
promo      = &1F                ; promotion piece type used by make (default queen = 5)
pdelta     = &20
pstart     = &21
plast      = &22
asq        = &23
acol       = &24
gdirs      = &25
gslide     = &26
gdy        = &27
vp         = &28                ; 2 bytes
vq         = &2A                ; 2 bytes
pf         = &2C                ; 2 bytes  move-list pointers (from)
pt         = &2E                ;                              (to)
ps         = &30                ;                              (score)
nodes0     = &32
nodes1     = &33
nodes2     = &34
rs_lo      = &35                ; search result
rs_hi      = &36
tlim_lo    = &37                ; time limit (centiseconds)
tlim_hi    = &38
tst_lo     = &39                ; time at start of thinking
tst_hi     = &3A
maxdepth   = &3B
rbest_f    = &3C                ; best root move in the current iteration
rbest_t    = &3D
best_f     = &3E                ; best root move of the last completed iteration
best_t     = &3F
bsc_lo     = &40                ; score of the last completed iteration
bsc_hi     = &41
iddepth    = &42
sc_lo      = &43
sc_hi      = &44
ca_lo      = &45                ; 16 bit compare operands
ca_hi      = &46
cb_lo      = &47
cb_hi      = &48
u0         = &49
u1         = &4A
u2         = &4B
endgame    = &4C                ; 1 = use the endgame king table
pp         = &4D                ; 2 bytes: pointer into PST
bv_p       = &4F
bv_r       = &50
bv_f       = &51
wv_lo      = &52
wv_hi      = &53
sc_best_d  = &54
mslot      = &55
cslot      = &56
gslot      = &57
gend       = &58
kfk        = &59
ktk        = &5A
rcsq       = &5B
rcmvv      = &5C
h_lo       = &5D                ; position hash
h_hi       = &5E
; UI zero page
scr        = &60                ; 2 bytes: screen pointer
sp         = &62                ; 2 bytes: string pointer
human      = &64                ; 0 = human plays white, 8 = black
lang       = &65                ; 0 = English, 1 = Dutch
level      = &66                ; 1..5
sound      = &67                ; 1 = on
hist_n     = &68                ; number of plies played
last_f     = &69                ; last move (for highlighting) or $FF
last_t     = &6A
inbuf      = &6B                ; 6 bytes
inlen      = &71
saved_sp   = &72
gameover   = &73
u3         = &74
u4         = &75
u5         = &76
col_tmp    = &77
row_tmp    = &78
lsec_lo    = &79                ; seconds counter for the thinking display
lsec_hi    = &7A
tsec       = &7B
pcol       = &7C                ; column where typed input starts
rp_n       = &7D
rp_i       = &7E
tmpk       = &7F
bp         = &80                ; 2 bytes: opening book pointer

; ============================================================================
;  Message numbers and opening book size (generated)
; ============================================================================
M_TITLE = 0
M_LVLABEL = 1
M_S_LANG = 2
M_S_LEVEL = 3
M_S_SIDE = 4
M_S_SOUND = 5
M_V_LANG = 6
M_V_WHITE = 7
M_V_BLACK = 8
M_V_ON = 9
M_V_OFF = 10
M_S_START = 11
M_S_QUIT = 12
M_S_HELP1 = 13
M_S_HELP2 = 14
M_WTM = 15
M_BTM = 16
M_CHECK = 17
M_YOURMV = 18
M_THINK = 19
M_IPLAY = 20
M_LAST = 21
M_ILLEGAL = 22
M_MATEU = 23
M_MATEI = 24
M_STALE = 25
M_R50 = 26
M_RMAT = 27
M_RREP = 28
M_RLIM = 29
M_OVER = 30
M_NEWQ = 31
M_QUITQ = 32
M_LVLQ = 33
M_HINT = 34
M_NOUNDO = 35
M_HELPA = 36
M_HELPB = 37
M_STOPK = 38
M_DEPTH = 39
M_SECS = 40
NMSG = 41
NBOOK = 20

GUARD &6000
ORG &2C00

; ============================================================================
;  USER INTERFACE
; ============================================================================

.start
    TSX : STX saved_sp
    CLD
    LDA #1 : STA lang                         ; default: Dutch
    LDA #3 : STA level
    LDA #1 : STA sound
    LDA #0 : STA human
    JSR sid_init
    LDA #12 : JSR OSWRCH                      ; clear screen, set up the CRTC
    JSR cursor_off
    JSR snd_start
.main_menu
    JSR setup_screen                          ; A = 0 : start, 1 : quit
    BNE quit
    JSR new_game
.game_loop
    JSR draw_all
    JSR check_end
    BEQ gl_play
    JMP game_end
.gl_play
    LDA side : CMP human : BNE gl_engine
    JSR human_turn                            ; A = 0 : continue, 1 : new game, 2 : quit
    CMP #1 : BNE gl_h1
    JMP main_menu
.gl_h1
    CMP #2 : BEQ quit
    JMP game_loop
.gl_engine
    JSR engine_turn
    JMP game_loop

.quit
    JSR cursor_on
    LDA #&05 : STA SID+24                     ; volume as set by IMADOS
    LDA #12 : JSR OSWRCH
    LDX saved_sp : TXS
    RTS

; ---------------------------------------------------------------- game over
.game_end
    STA t0                                    ; end code
    LDA #20 : JSR clr_row
    LDA #20 : LDY #0 : JSR scr_pos
    LDA t0
    CMP #1 : BNE ge_n1
    LDA side : CMP human : BEQ ge_mi
    LDA #M_MATEU : JMP ge_pr
.ge_mi
    LDA #M_MATEI : JMP ge_pr
.ge_n1
    CMP #2 : BNE ge_n2
    LDA #M_STALE : JMP ge_pr
.ge_n2
    CMP #3 : BNE ge_n3
    LDA #M_R50 : JMP ge_pr
.ge_n3
    CMP #4 : BNE ge_n4
    LDA #M_RMAT : JMP ge_pr
.ge_n4
    CMP #5 : BNE ge_n5
    LDA #M_RREP : JMP ge_pr
.ge_n5
    LDA #M_RLIM
.ge_pr
    JSR print_msg
    JSR snd_end
    LDA #21 : JSR clr_row
    LDA #21 : LDY #0 : JSR scr_pos
    LDA #M_OVER : JSR print_msg
.ge_key
    JSR getkey
    AND #&DF
    CMP #'N' : BNE ge_k2
    JMP main_menu
.ge_k2
    CMP #'Q' : BNE ge_key
    JMP quit

; ---------------------------------------------------------------- low level screen routines
.scr_pos                                      ; A = row, Y = column
    TAX
    LDA rowlo,X : STA scr
    LDA rowhi,X : STA scr+1
    TYA : CLC : ADC scr : STA scr
    BCC sp_nc
    INC scr+1
.sp_nc
    RTS

.putc                                         ; A = character -> at scr
    LDY #0 : STA (scr),Y
    INC scr : BNE putc_x
    INC scr+1
.putc_x
    RTS

.puts                                         ; zero terminated string at sp -> scr
    LDY #0
.puts1
    LDA (sp),Y : BEQ puts2
    STA (scr),Y
    INY : BNE puts1
.puts2
    TYA : CLC : ADC scr : STA scr
    BCC puts3
    INC scr+1
.puts3
    RTS

.clr_row                                      ; A = row : fill with spaces, leave scr at the start
    TAX
    LDA rowlo,X : STA scr
    LDA rowhi,X : STA scr+1
    LDY #39 : LDA #&20
.clr1
    STA (scr),Y
    DEY : BPL clr1
    RTS

.clear_screen
    LDA #0 : STA t0
.cs_row
    LDA t0 : JSR clr_row
    INC t0 : LDA t0 : CMP #24 : BNE cs_row
    RTS

.msg                                          ; A = message id -> sp
    LDX lang : BEQ msg1
    CLC : ADC #NMSG
.msg1
    TAX
    LDA msg_lo,X : STA sp
    LDA msg_hi,X : STA sp+1
    RTS

.print_msg                                    ; A = message id, printed at scr
    JSR msg
    JMP puts

.put_dec                                      ; A = 0..255 printed without leading zeros
    LDX #0
.pd_h
    CMP #100 : BCC pd_t0
    SBC #100 : INX : BNE pd_h
.pd_t0
    STX u3                                    ; hundreds
    LDX #0
.pd_t
    CMP #10 : BCC pd_u
    SBC #10 : INX : BNE pd_t
.pd_u
    STA u5                                    ; units
    STX u4                                    ; tens
    LDA u3 : BEQ pd_notn
    ORA #'0' : JSR putc
    LDA u4 : ORA #'0' : JSR putc
    JMP pd_unit
.pd_notn
    LDA u4 : BEQ pd_unit
    ORA #'0' : JSR putc
.pd_unit
    LDA u5 : ORA #'0' : JMP putc

.put_sq                                       ; A = square (0x88) -> e.g. "e2"
    PHA
    AND #7 : CLC : ADC #'a' : JSR putc
    PLA
    LSR A : LSR A : LSR A : LSR A
    CLC : ADC #'1'
    JMP putc

.put_move                                     ; A = from, Y = to
    STY u5
    JSR put_sq
    LDA u5
    JMP put_sq

.cursor_off
    LDA #10 : STA CRTC_ADDR
    LDA #&32 : STA CRTC_DATA
    RTS
.cursor_on
    LDA #10 : STA CRTC_ADDR
    LDA #&72 : STA CRTC_DATA
    RTS
.place_cursor                                 ; A = row, Y = column
    JSR scr_pos
    LDA #14 : STA CRTC_ADDR
    LDA scr+1 : STA CRTC_DATA
    LDA #15 : STA CRTC_ADDR
    LDA scr : STA CRTC_DATA
    RTS

; ---------------------------------------------------------------- keyboard
.wait_release
    BIT KEYREG
    BPL wait_release
    RTS
.getkey
    JSR wait_release
.gk_wait
    LDA KEYREG : BMI gk_wait
    AND #&7F
    RTS

; ---------------------------------------------------------------- sound (SID)
.sid_init
    LDA #0 : LDX #24
.sid_c
    STA SID,X
    DEX : BPL sid_c
    LDA #&00 : STA SID+2
    LDA #&08 : STA SID+3                      ; pulse width 50 %
    LDA #&00 : STA SID+5                      ; attack 0 decay 0
    LDA #&F0 : STA SID+6                      ; sustain 15 release 0
    LDA #&0A : STA SID+24                     ; volume
    RTS

.delay5                                       ; X * 5 ms (X >= 1)
.d5a
    LDA #5 : STA u3
.d5b
    LDY #200
.d5c
    DEY : BNE d5c
    DEC u3 : BNE d5b
    DEX : BNE d5a
    RTS

.tone                                         ; A = pitch (frequency high byte), X = duration in 5 ms units
    LDY sound : BEQ tone_x
    STA SID+1
    LDA #0 : STA SID+0
    LDA #&41 : STA SID+4
    JSR delay5
    LDA #&40 : STA SID+4
.tone_x
    RTS
.snd_move
    LDA #&50 : LDX #6 : JMP tone
.snd_engine
    LDA #&32 : LDX #8 : JMP tone
.snd_bad
    LDA #&0C : LDX #30 : JMP tone
.snd_check
    LDA #&44 : LDX #8 : JSR tone
    LDA #&5A : LDX #14 : JMP tone
.snd_end
    LDA #&5A : LDX #16 : JSR tone
    LDA #&48 : LDX #16 : JSR tone
    LDA #&36 : LDX #16 : JSR tone
    LDA #&24 : LDX #40 : JMP tone
.snd_start
    LDA #&24 : LDX #12 : JSR tone
    LDA #&36 : LDX #12 : JSR tone
    LDA #&48 : LDX #12 : JSR tone
    LDA #&6C : LDX #30 : JMP tone

; ---------------------------------------------------------------- setup screen
.setup_screen
    JSR clear_screen
.ss_draw
    LDA #1 : STA t0
.ss_title
    LDA t0 : LDY #0 : JSR scr_pos
    LDA #T_DBLH : JSR putc
    LDA #M_TITLE : JSR print_msg
    INC t0 : LDA t0 : CMP #3 : BNE ss_title
    LDA #5 : JSR clr_row
    LDA #5 : LDY #2 : JSR scr_pos
    LDA #M_S_LANG : JSR print_msg
    LDA #M_V_LANG : JSR print_msg
    LDA #7 : JSR clr_row
    LDA #7 : LDY #2 : JSR scr_pos
    LDA #M_S_LEVEL : JSR print_msg
    LDA #C_GREEN : JSR putc
    LDA level : ORA #'0' : JSR putc
    LDA #9 : JSR clr_row
    LDA #9 : LDY #2 : JSR scr_pos
    LDA #M_S_SIDE : JSR print_msg
    LDA human : BNE ss_blk
    LDA #M_V_WHITE : JMP ss_sd
.ss_blk
    LDA #M_V_BLACK
.ss_sd
    JSR print_msg
    LDA #11 : JSR clr_row
    LDA #11 : LDY #2 : JSR scr_pos
    LDA #M_S_SOUND : JSR print_msg
    LDA sound : BEQ ss_off
    LDA #M_V_ON : JMP ss_sn
.ss_off
    LDA #M_V_OFF
.ss_sn
    JSR print_msg
    ; blank out the remainder of value fields (language switch changes lengths)
    LDA #14 : JSR clr_row
    LDA #14 : LDY #2 : JSR scr_pos
    LDA #M_S_START : JSR print_msg
    LDA #16 : JSR clr_row
    LDA #16 : LDY #2 : JSR scr_pos
    LDA #M_S_QUIT : JSR print_msg
    LDA #19 : JSR clr_row
    LDA #19 : LDY #2 : JSR scr_pos
    LDA #M_S_HELP1 : JSR print_msg
    LDA #20 : JSR clr_row
    LDA #20 : LDY #2 : JSR scr_pos
    LDA #M_S_HELP2 : JSR print_msg
    LDA #23 : JSR clr_row
    LDA #23 : LDY #2 : JSR scr_pos
    LDA #C_MAGENTA : JSR putc
    LDA #<ss_credit : STA sp : LDA #>ss_credit : STA sp+1 : JSR puts
.ss_key
    JSR getkey
    CMP #'1' : BEQ ss_lang
    CMP #'2' : BEQ ss_level
    CMP #'3' : BEQ ss_side
    CMP #'4' : BEQ ss_sound
    CMP #&0D : BEQ ss_go
    CMP #' ' : BEQ ss_go
    AND #&DF
    CMP #'Q' : BEQ ss_quit
    JMP ss_key
.ss_lang
    LDA lang : EOR #1 : STA lang
    JMP ss_draw
.ss_level
    INC level : LDA level : CMP #7 : BCC ss_lv1
    LDA #1 : STA level
.ss_lv1
    JMP ss_draw
.ss_side
    LDA human : EOR #8 : STA human
    JMP ss_draw
.ss_sound
    LDA sound : EOR #1 : STA sound
    JSR snd_move
    JMP ss_draw
.ss_go
    LDA #0
    RTS
.ss_quit
    LDA #1
    RTS
.ss_credit
    EQUS "IMADOS 6502 chess - 1 MHz - SID sound" : EQUB 0

; ---------------------------------------------------------------- new game
.new_game_board
    LDX #127 : LDA #0
.ngb0
    STA BOARD,X
    DEX : BPL ngb0
    LDX #7
.ngb1
    LDA backrank,X : STA BOARD,X
    ORA #8 : STA BOARD+&70,X
    LDA #1 : STA BOARD+&10,X
    LDA #9 : STA BOARD+&60,X
    DEX : BPL ngb1
    LDA #0 : STA side : STA hmclock : STA ply : STA endgame
    LDA #8 : STA xside
    LDA #&0F : STA castle
    LDA #&FF : STA ep_sq
    LDA #5 : STA promo
    JMP set_phase
.backrank
    EQUB 4,2,3,5,6,3,2,4

.new_game
    JSR new_game_board
    LDA #0 : STA hist_n
    LDA #&FF : STA last_f : STA last_t
    JSR poshash
    LDA h_lo : STA HIST_HL
    LDA h_hi : STA HIST_HH
    RTS

; ---------------------------------------------------------------- drawing the game screen
.draw_all
    LDA #0 : JSR clr_row
    LDA #0 : LDY #0 : JSR scr_pos
    LDA #M_TITLE : JSR print_msg
    LDA #0 : LDY #28 : JSR scr_pos
    LDA #M_LVLABEL : JSR print_msg
    LDA #C_YELLOW : JSR putc
    LDA level : ORA #'0' : JSR putc
    JSR draw_board
    JSR draw_files
    JSR draw_status
    LDA #22 : JSR clr_row
    LDA #22 : LDY #0 : JSR scr_pos
    LDA #M_HELPA : JSR print_msg
    LDA #23 : JSR clr_row
    LDA #23 : LDY #0 : JSR scr_pos
    LDA #M_HELPB : JSR print_msg
    RTS

.draw_board
    LDA #0 : STA row_tmp                      ; display row pair 0..7
.db_row
    ; rank for this row
    LDA human : BNE db_rb
    LDA #7 : SEC : SBC row_tmp : JMP db_rs
.db_rb
    LDA row_tmp
.db_rs
    STA t6                                    ; rank 0..7
    LDA row_tmp : ASL A : CLC : ADC #1        ; screen row 1 + 2*pair
    LDY #0 : JSR scr_pos
    LDA scr : STA sp : LDA scr+1 : STA sp+1   ; remember start of row
    LDA #T_DBLH : JSR putc
    LDA t6 : CLC : ADC #'1' : JSR putc
    LDA #0 : STA t5                           ; display column 0..7
.db_sq
    LDA human : BNE db_fb
    LDA t5 : JMP db_fs
.db_fb
    LDA #7 : SEC : SBC t5
.db_fs
    STA t4                                    ; file 0..7
    LDA t6 : ASL A : ASL A : ASL A : ASL A : ORA t4 : STA t3     ; square
    ; background: Y = 0 dark, 2 light, 4 highlighted
    LDA t6 : CLC : ADC t4 : AND #1 : ASL A : TAY
    LDA t3 : CMP last_f : BEQ db_hi
    CMP last_t : BNE db_bg
.db_hi
    LDY #4
.db_bg
    LDA bgtab+1,Y : STA t0
    LDA bgtab,Y : JSR putc
    LDA t0 : JSR putc
    LDX t3 : LDA BOARD,X
    BEQ db_empty
    STA t2
    AND #8 : BNE db_bp
    LDA #WPIECE : JMP db_pc
.db_bp
    LDA #BPIECE
.db_pc
    JSR putc
    LDA t2 : AND #7 : TAX
    LDA pchar,X : JSR putc
    JMP db_next
.db_empty
    LDA #WPIECE : JSR putc
    LDA #&20 : JSR putc
.db_next
    INC t5 : LDA t5 : CMP #8 : BNE db_sq
    LDA #C_WHITE : JSR putc
    LDA #T_BGBLACK : JSR putc
    LDA #&20 : JSR putc : JSR putc : JSR putc : JSR putc
    ; second screen row of the double height pair = copy of the first
    LDA sp : CLC : ADC #40 : STA scr
    LDA sp+1 : ADC #0 : STA scr+1
    LDY #39
.db_cp
    LDA (sp),Y : STA (scr),Y
    DEY : BPL db_cp
    INC row_tmp : LDA row_tmp : CMP #8 : BEQ db_done
    JMP db_row
.db_done
    RTS

.bgtab
    EQUB BG_DARK0,BG_DARK1,BG_LIGHT0,BG_LIGHT1,BG_HI0,BG_HI1

.draw_files
    LDA #17 : JSR clr_row
    LDA #0 : STA t0
.df_loop
    LDA t0 : ASL A : ASL A : CLC : ADC #5 : TAY
    LDA #17 : JSR scr_pos
    LDA human : BNE df_b
    LDA t0 : JMP df_c
.df_b
    LDA #7 : SEC : SBC t0
.df_c
    CLC : ADC #'a' : JSR putc
    INC t0 : LDA t0 : CMP #8 : BNE df_loop
    RTS

.draw_status
    LDA #18 : JSR clr_row
    LDA #19 : JSR clr_row
    LDA #18 : LDY #0 : JSR scr_pos
    LDA side : BNE ds_b
    LDA #M_WTM : JMP ds_p
.ds_b
    LDA #M_BTM
.ds_p
    JSR print_msg
    JSR in_check
    BEQ ds_nochk
    LDA #18 : LDY #26 : JSR scr_pos
    LDA #M_CHECK : JSR print_msg
.ds_nochk
    LDA hist_n : BEQ ds_done
    LDA #19 : LDY #0 : JSR scr_pos
    LDA side : EOR #8 : CMP human : BEQ ds_you
    LDA #M_IPLAY : JMP ds_lm
.ds_you
    LDA #M_LAST
.ds_lm
    JSR print_msg
    LDA #C_WHITE : JSR putc
    LDA last_f : LDY last_t : JSR put_move
.ds_done
    RTS

; ---------------------------------------------------------------- end of game / draw detection
;  returns A = 0 : game goes on, 1 mate, 2 stalemate, 3 50 move rule, 4 material, 5 repetition, 6 move limit
.check_end
    LDA #0 : STA ply
    JSR in_check
    STA p_chk
    JSR has_legal
    BNE ce_legal
    JSR in_check
    BEQ ce_stale
    LDA #1 : RTS
.ce_stale
    LDA #2 : RTS
.ce_legal
    LDA hmclock : CMP #100 : BCC ce_n50
    LDA #3 : RTS
.ce_n50
    JSR no_material
    BEQ ce_nomat
    LDA #4 : RTS
.ce_nomat
    JSR rep_count
    CMP #2 : BCC ce_norep
    LDA #5 : RTS
.ce_norep
    LDA hist_n : CMP #248 : BCC ce_ok
    LDA #6 : RTS
.ce_ok
    LDA #0
    RTS

.has_legal                                    ; A = 1 if the side to move has a legal move
    LDA #0 : STA ply
    JSR gen
    JSR set_ptrs
    LDA #0 : STA t7
.hl_loop
    LDA t7 : CMP mcount : BCS hl_none
    TAY
    LDA (pf),Y : STA mvf
    LDA (pt),Y : STA mvt
    INC t7
    JSR make
    JSR legal_check
    STA t6
    JSR unmake
    LDA t6 : BNE hl_loop
    LDA #1 : RTS
.hl_none
    LDA #0
    RTS

.no_material                                  ; A = 1 : neither side can mate (K vs K, K+minor vs K)
    LDA #0 : STA t5                            ; number of minor pieces
    LDX #31
.nm_loop
    LDY PLIST,X : CPY #&FF : BEQ nm_next
    LDA BOARD,Y : AND #7
    CMP #6 : BEQ nm_next
    CMP #2 : BEQ nm_minor
    CMP #3 : BEQ nm_minor
    LDA #0 : RTS                               ; pawn, rook or queen on the board
.nm_minor
    INC t5
.nm_next
    DEX : BPL nm_loop
    LDA t5 : CMP #2 : BCS nm_no
    LDA #1 : RTS
.nm_no
    LDA #0
    RTS

.rep_count                                    ; number of earlier occurrences of the current position
    LDA #0 : STA t5
    LDX hist_n
    LDA HIST_HL,X : STA h_lo
    LDA HIST_HH,X : STA h_hi
    TXA : SEC : SBC hmclock
    BCS rpc_lim
    LDA #0
.rpc_lim
    STA t3
    LDA hist_n : SEC : SBC #2 : BCC rpc_done
    TAY
.rpc_loop
    CPY t3 : BCC rpc_done
    LDA HIST_HL,Y : CMP h_lo : BNE rpc_next
    LDA HIST_HH,Y : CMP h_hi : BNE rpc_next
    INC t5
.rpc_next
    DEY : DEY
    CPY #&FE : BCC rpc_loop
.rpc_done
    LDA t5
    RTS

; ---------------------------------------------------------------- applying moves
.commit_move                                  ; the move mvf -> mvt has just been made
    LDX hist_n
    LDA mvf : STA HIST_F,X : STA last_f
    LDA mvt : STA HIST_T,X : STA last_t
    LDA promo : STA HIST_P,X
    INC hist_n
    LDA #5 : STA promo
    JSR poshash
    LDX hist_n
    LDA h_lo : STA HIST_HL,X
    LDA h_hi : STA HIST_HH,X
    RTS

.try_move                                     ; mvf, mvt, promo set.  A = 1 : legal and made, A = 0 : not allowed
    LDA #0 : STA ply
    JSR in_check
    STA p_chk
    JSR gen
    JSR set_ptrs
    LDY #0
.tm_find
    CPY mcount : BCS tm_no
    LDA (pf),Y : CMP mvf : BNE tm_next
    LDA (pt),Y : CMP mvt : BEQ tm_found
.tm_next
    INY : BNE tm_find
.tm_no
    LDA #0 : RTS
.tm_found
    JSR make
    JSR legal_check
    BEQ tm_ok
    JSR unmake
    LDA #0 : RTS
.tm_ok
    LDA #1 : RTS

; ---------------------------------------------------------------- the engine moves
.run_think                                    ; sets the level, shows progress, searches
    LDX level
    LDA lv_depth,X : STA maxdepth
    LDA lv_tlo,X : STA tlim_lo
    LDA lv_thi,X : STA tlim_hi
    LDA TIMECLOCK : STA lsec_lo
    LDA TIMECLOCK+1 : STA lsec_hi
    LDA #0 : STA tsec
    LDA #19 : JSR clr_row
    LDA #19 : LDY #0 : JSR scr_pos
    LDA #M_THINK : JSR print_msg
    LDA #20 : JSR clr_row
    LDA #20 : LDY #0 : JSR scr_pos
    LDA #M_STOPK : JSR print_msg
    LDA #21 : JSR clr_row
    JSR cursor_off
    JSR wait_release
    JMP think

.engine_turn
    JSR book_move
    BCC et_think
    LDA #5 : STA promo
    LDA #0 : STA ply
    JSR make
    JSR commit_move
    JSR snd_engine
    RTS
.et_think
    JSR run_think
    LDA #20 : JSR clr_row
    LDA best_f : CMP #&FF : BNE et_go
    RTS                                       ; no move (cannot happen: the game would be over)
.et_go
    STA mvf
    LDA best_t : STA mvt
    LDA #5 : STA promo
    LDA #0 : STA ply
    JSR make
    JSR commit_move
    JSR snd_engine
    RTS

.ui_progress
    LDA #19 : LDY #16 : JSR scr_pos
    LDA #M_DEPTH : JSR print_msg
    LDA sc_best_d : JSR put_dec
    LDA #&20 : JSR putc
    LDA #C_WHITE : JSR putc
    LDA best_f : LDY best_t : JSR put_move
    RTS

.ui_tick                                      ; called every 64 nodes while thinking: elapsed seconds
    SEC
    LDA TIMECLOCK : SBC lsec_lo : STA u3
    LDA TIMECLOCK+1 : SBC lsec_hi : STA u4
    LDA u4 : BNE tk_inc
    LDA u3 : CMP #100 : BCC tk_done
.tk_inc
    CLC
    LDA lsec_lo : ADC #100 : STA lsec_lo
    LDA lsec_hi : ADC #0 : STA lsec_hi
    INC tsec
    LDA #19 : LDY #34 : JSR scr_pos
    LDA #C_MAGENTA : JSR putc
    LDA tsec : JSR put_dec
    LDA #'s' : JSR putc
    LDA #&20 : JSR putc
.tk_done
    RTS

; ---------------------------------------------------------------- tiny opening book (fixed lines of 16 plies)
;  C = 1 : mvf / mvt contain a book move for the current game
.bk_init
    LDA #<book_data : STA bp
    LDA #>book_data : STA bp+1
    LDA #NBOOK : STA t6
    RTS
.bk_adv
    LDA bp : CLC : ADC #32 : STA bp
    BCC bk_adv1
    INC bp+1
.bk_adv1
    DEC t6
    RTS
.bk_match                                     ; A = 1 : the game so far is a prefix of the line at bp and the line goes on
    LDY #0 : LDX #0
.bkm_l
    CPX hist_n : BCS bkm_end
    LDA (bp),Y : CMP HIST_F,X : BNE bkm_no
    INY
    LDA (bp),Y : CMP HIST_T,X : BNE bkm_no
    INY : INX
    BNE bkm_l
.bkm_end
    LDA (bp),Y : CMP #&FF : BEQ bkm_no
    LDA #1
    RTS
.bkm_no
    LDA #0
    RTS
.book_move
    LDA hist_n : CMP #15 : BCS bk_none
    LDA #0 : STA t5
    JSR bk_init
.bk_cnt
    JSR bk_match
    BEQ bk_c1
    INC t5
.bk_c1
    JSR bk_adv
    BNE bk_cnt
    LDA t5 : BEQ bk_none
    LDA TIMECLOCK                             ; pick one of the matching lines at random
.bk_mod
    CMP t5 : BCC bk_modd
    SBC t5 : BCS bk_mod
.bk_modd
    STA t4
    JSR bk_init
.bk_sel
    JSR bk_match
    BEQ bk_nxt
    LDA t4 : BEQ bk_found
    DEC t4
.bk_nxt
    JSR bk_adv
    BNE bk_sel
.bk_none
    CLC
    RTS
.bk_found
    LDA hist_n : ASL A : TAY
    LDA (bp),Y : STA mvf
    INY
    LDA (bp),Y : STA mvt
    SEC
    RTS

; ---------------------------------------------------------------- the human moves
.show_prompt
    LDA #21 : JSR clr_row
    LDA #21 : LDY #0 : JSR scr_pos
    LDA #M_YOURMV : JSR print_msg
    LDA scr : SEC : SBC rowlo+21 : STA pcol
    RTS

.human_turn
    LDA #20 : JSR clr_row
    JSR show_prompt
    LDA #0 : STA inlen
.ht_loop
    LDA pcol : CLC : ADC inlen : TAY
    LDA #21 : JSR place_cursor
    JSR cursor_on
    JSR getkey
    CMP #&0D : BNE ht_k1
    JMP ht_enter
.ht_k1
    CMP #&7F : BEQ ht_back
    CMP #&08 : BEQ ht_back
    CMP #&1B : BEQ ht_esc
    CMP #'a' : BCC ht_k2
    CMP #'z'+1 : BCS ht_k2
    AND #&DF
.ht_k2
    STA tmpk
    LDA inlen : BNE ht_inmove
    ; empty buffer: a file letter starts a move, other letters are commands
    LDA tmpk
    CMP #'A' : BCC ht_cmd
    CMP #'I' : BCS ht_cmd
    JMP ht_add
.ht_inmove
    LDA tmpk
    CMP #'0' : BCC ht_loop
    CMP #'Z'+1 : BCS ht_loop
    LDA inlen : CMP #5 : BCS ht_loop
.ht_add
    LDX inlen
    LDA tmpk : STA inbuf,X
    INC inlen
    LDA pcol : CLC : ADC inlen : SEC : SBC #1 : TAY
    LDA #21 : JSR scr_pos
    LDA tmpk : JSR putc
    JMP ht_loop
.ht_back
    LDA inlen : BEQ ht_loop
    DEC inlen
    LDA pcol : CLC : ADC inlen : TAY
    LDA #21 : JSR scr_pos
    LDA #&20 : JSR putc
    JMP ht_loop
.ht_esc
    LDA #0 : STA inlen
    JSR show_prompt
    JMP ht_loop

.ht_cmd
    LDA tmpk
    CMP #'N' : BNE ht_c1
    LDA #M_NEWQ : JSR confirm
    BCC ht_cancel
    LDA #1 : RTS
.ht_c1
    CMP #'Q' : BNE ht_c2
    LDA #M_QUITQ : JSR confirm
    BCC ht_cancel
    LDA #2 : RTS
.ht_c2
    CMP #'U' : BEQ ht_undo
    CMP #'Z' : BEQ ht_undo
    CMP #'T' : BNE ht_c3
    LDA lang : EOR #1 : STA lang
    LDA #0 : RTS
.ht_c3
    CMP #'S' : BNE ht_c4
    LDA sound : EOR #1 : STA sound
    JSR snd_move
    LDA #0 : RTS
.ht_c4
    CMP #'L' : BNE ht_c5
    JSR ask_level
    LDA #0 : RTS
.ht_c5
    CMP #'?' : BEQ ht_hint
    JMP ht_loop
.ht_hint
    JSR do_hint
    JMP ht_cancel
.ht_cancel
    JSR show_prompt
    LDA #0 : STA inlen
    JMP ht_loop

.ht_undo
    LDA hist_n : CMP #2 : BCS ht_undo2
    LDA #20 : JSR clr_row
    LDA #20 : LDY #0 : JSR scr_pos
    LDA #M_NOUNDO : JSR print_msg
    JSR snd_bad
    JMP ht_cancel
.ht_undo2
    SEC : SBC #2
    JSR replay_to
    LDA #0 : RTS

.ht_enter
    LDA inlen : CMP #4 : BCS ht_p1
    JMP ht_bad
.ht_p1
    LDA inbuf : SEC : SBC #'A' : CMP #8 : BCC ht_p2
    JMP ht_bad
.ht_p2
    STA t0
    LDA inbuf+1 : SEC : SBC #'1' : CMP #8 : BCC ht_p3
    JMP ht_bad
.ht_p3
    ASL A : ASL A : ASL A : ASL A : ORA t0 : STA mvf
    LDA inbuf+2 : SEC : SBC #'A' : CMP #8 : BCC ht_p4
    JMP ht_bad
.ht_p4
    STA t0
    LDA inbuf+3 : SEC : SBC #'1' : CMP #8 : BCC ht_p5
    JMP ht_bad
.ht_p5
    ASL A : ASL A : ASL A : ASL A : ORA t0 : STA mvt
    LDA #5 : STA promo
    LDA inlen : CMP #5 : BCC ht_p6
    LDA inbuf+4
    LDX #7
.ht_pl
    CMP promoletters,X : BEQ ht_pf
    DEX : BPL ht_pl
    JMP ht_bad
.ht_pf
    LDA promotypes,X : STA promo
.ht_p6
    JSR try_move
    BNE ht_good
.ht_bad
    LDA #20 : JSR clr_row
    LDA #20 : LDY #0 : JSR scr_pos
    LDA #M_ILLEGAL : JSR print_msg
    JSR snd_bad
    LDA #5 : STA promo
    JMP ht_cancel
.ht_good
    JSR commit_move
    JSR snd_move
    LDA #0
    RTS
.promoletters
    EQUS "QDRTBLNP"
.promotypes
    EQUB 5,5,4,4,3,3,2,2

.confirm                                      ; A = message id : C = 1 if the answer is yes
    PHA
    LDA #21 : JSR clr_row
    LDA #21 : LDY #0 : JSR scr_pos
    PLA
    JSR print_msg
    JSR cursor_off
.cf_key
    JSR getkey
    AND #&DF
    CMP #'Y' : BEQ cf_yes
    CMP #'J' : BEQ cf_yes
    CMP #'N' : BEQ cf_no
    CMP #&0D : BEQ cf_no
    JMP cf_key
.cf_yes
    SEC
    RTS
.cf_no
    CLC
    RTS

.ask_level
    LDA #21 : JSR clr_row
    LDA #21 : LDY #0 : JSR scr_pos
    LDA #M_LVLQ : JSR print_msg
    JSR cursor_off
.al_key
    JSR getkey
    SEC : SBC #'0'
    CMP #1 : BCC al_key
    CMP #7 : BCS al_key
    STA level
    RTS

.do_hint
    JSR run_think
    LDA #20 : JSR clr_row
    LDA best_f : CMP #&FF : BEQ dh_done
    LDA #20 : LDY #0 : JSR scr_pos
    LDA #M_HINT : JSR print_msg
    LDA #C_WHITE : JSR putc
    LDA best_f : LDY best_t : JSR put_move
.dh_done
    LDA #19 : JSR clr_row
    RTS

; ---------------------------------------------------------------- take back moves (replay the game from the start)
.replay_to                                    ; A = number of plies to keep
    STA rp_n
    JSR new_game_board
    LDA #0 : STA rp_i
.rp_loop
    LDA rp_i : CMP rp_n : BCS rp_done
    TAX
    LDA HIST_F,X : STA mvf
    LDA HIST_T,X : STA mvt
    LDA HIST_P,X : STA promo
    LDA #0 : STA ply
    JSR make
    INC rp_i
    JMP rp_loop
.rp_done
    LDA rp_n : STA hist_n
    LDA #5 : STA promo
    LDA #&FF : STA last_f : STA last_t
    LDA hist_n : BEQ rp_ret
    TAX : DEX
    LDA HIST_F,X : STA last_f
    LDA HIST_T,X : STA last_t
.rp_ret
    RTS

; ---------------------------------------------------------------- level table: index = level 1..6
.lv_depth
    EQUB 0,2,3,4,5,6,8
.lv_tlo
    EQUB 0,<2000,<3000,<6000,<12000,<24000,<60000
.lv_thi
    EQUB 0,>2000,>3000,>6000,>12000,>24000,>60000

; ============================================================================
;  ENGINE
; ============================================================================

; ---------------------------------------------------------------- set list pointers for current ply
.set_ptrs
    LDX ply
    LDA mlf_lo,X : STA pf
    LDA mlf_hi,X : STA pf+1
    LDA mlt_lo,X : STA pt
    LDA mlt_hi,X : STA pt+1
    LDA mls_lo,X : STA ps
    LDA mls_hi,X : STA ps+1
    RTS

; ---------------------------------------------------------------- 16 bit signed compare
;  (ca) - (cb): N flag set on return if ca < cb
.cmp16
    SEC
    LDA ca_lo : SBC cb_lo
    LDA ca_hi : SBC cb_hi
    BVC cmp16_x
    EOR #&80
.cmp16_x
    RTS

; ---------------------------------------------------------------- evaluation updates
;  A = piece, Y = square.  eval += / -= value[piece][square]
.ev_add
    TAX
    LDA vtab_lo,X : STA vp : STA vq
    LDA vtab_hi,X : STA vp+1 : CLC : ADC #8 : STA vq+1
    CLC
    LDA eval_lo : ADC (vp),Y : STA eval_lo
    LDA eval_hi : ADC (vq),Y : STA eval_hi
    RTS
.ev_sub
    TAX
    LDA vtab_lo,X : STA vp : STA vq
    LDA vtab_hi,X : STA vp+1 : CLC : ADC #8 : STA vq+1
    SEC
    LDA eval_lo : SBC (vp),Y : STA eval_lo
    LDA eval_hi : SBC (vq),Y : STA eval_hi
    RTS

; ---------------------------------------------------------------- static evaluation, relative to side to move -> rs
;  In endgames the side that is clearly ahead gets a bonus for driving the enemy king to the edge
;  and bringing its own king closer (mop-up).
.evaluate
    LDA eval_lo : STA rs_lo
    LDA eval_hi : STA rs_hi
    LDA endgame : BEQ ev_side
    JSR mopup
.ev_side
    LDA side : BNE evaluate_b
    RTS
.evaluate_b
    SEC
    LDA #0 : SBC rs_lo : STA rs_lo
    LDA #0 : SBC rs_hi : STA rs_hi
    RTS

.mopup
    LDA rs_hi : BEQ mu_done                    ; |eval| < 256 : nobody is clearly winning
    BMI mu_black
    LDX ksq+8                                  ; white is winning: defender = black king
    LDY ksq
    JSR mu_calc
    CLC : LDA rs_lo : ADC t0 : STA rs_lo
    LDA rs_hi : ADC #0 : STA rs_hi
    RTS
.mu_black
    CMP #&FF : BEQ mu_done                     ; -256..-1
    LDX ksq                                    ; black is winning: defender = white king
    LDY ksq+8
    JSR mu_calc
    SEC : LDA rs_lo : SBC t0 : STA rs_lo
    LDA rs_hi : SBC #0 : STA rs_hi
.mu_done
    RTS
; X = defending king square, Y = attacking king square -> t0 = bonus (0..124)
.mu_calc
    LDA CMD,X : STA t2
    ASL A : CLC : ADC t2 : ASL A : ASL A : STA t0   ; 12 per step away from the centre
    TYA : STX t1 : SEC : SBC t1 : CLC : ADC #&77 : TAX
    LDA MDIST,X : STA t2
    LDA #14 : SEC : SBC t2
    ASL A : ASL A                              ; 4 per step the kings are closer
    CLC : ADC t0 : STA t0
    RTS

; ---------------------------------------------------------------- is square asq attacked by colour acol ?
;  returns A = 0 (no) / 1 (yes), flags set accordingly.  Clobbers X,Y,t0-t4
.is_att
    ; ---- pawns
    LDA acol : BNE ia_pb
    LDA #&F1 : STA t0
    LDA #&EF : STA t1
    BNE ia_pc
.ia_pb
    LDA #&0F : STA t0
    LDA #&11 : STA t1
.ia_pc
    LDA acol : ORA #1 : STA t2            ; attacking pawn piece code
    LDA asq : CLC : ADC t0 : STA t3
    AND #&88 : BNE ia_p2
    LDX t3 : LDA BOARD,X : CMP t2 : BEQ ia_yes
.ia_p2
    LDA asq : CLC : ADC t1 : STA t3
    AND #&88 : BNE ia_kn
    LDX t3 : LDA BOARD,X : CMP t2 : BEQ ia_yes
    ; ---- knights
.ia_kn
    LDA acol : ORA #2 : STA t4
    LDY #8
.ia_knl
    CLC : LDA asq : ADC DELTAS,Y : STA t3
    AND #&88 : BNE ia_knn
    LDX t3 : LDA BOARD,X : CMP t4 : BEQ ia_yes
.ia_knn
    INY : CPY #16 : BNE ia_knl
    BEQ ia_sl
.ia_yes
    LDA #1
    RTS
    ; ---- sliders and king
.ia_sl
    LDY #0
.ia_ray
    LDA DELTAS,Y : STA t0
    LDA asq : STA t1
    LDA #1 : STA t3                       ; first-step flag
.ia_step
    CLC : LDA t1 : ADC t0 : STA t1
    AND #&88 : BNE ia_nextray
    LDX t1 : LDA BOARD,X
    BNE ia_hit
    LDA #0 : STA t3
    BEQ ia_step
.ia_hit
    STA t2
    AND #8 : CMP acol : BNE ia_nextray    ; enemy piece blocks the ray
    LDA t2 : AND #7
    CMP #5 : BEQ ia_yes                   ; queen
    CMP #6 : BEQ ia_king
    CMP #4 : BEQ ia_rook
    CMP #3 : BNE ia_nextray               ; pawn / knight block
    CPY #4 : BCS ia_yes                   ; bishop on a diagonal
    BCC ia_nextray
.ia_rook
    CPY #4 : BCC ia_yes
    BCS ia_nextray
.ia_king
    LDA t3 : BNE ia_yes
.ia_nextray
    INY : CPY #8 : BNE ia_ray
    LDA #0
    RTS

; ---------------------------------------------------------------- add a move to the list (from=sq_from, to=gsq, A=score)
.add_move
    LDY mcount : CPY #MAXMOVES : BCS am_full
    STA (ps),Y
    LDA sq_from : STA (pf),Y
    LDA gsq : STA (pt),Y
    INC mcount
.am_full
    RTS

.add_quiet
    LDA #0 : JMP add_move

; ---------------------------------------------------------------- move generators
;  gen_caps  : captures, en passant and (queen) promotions   -> appended to the list of the current ply
;  gen_quiet : quiet moves and castling
;  gen       : both (list starts empty)
;  mcount is the number of moves in the list.
.gen
    LDA #0 : STA mcount
    JSR gen_caps
    JMP gen_quiet

.gen_init
    JSR set_ptrs
    LDX ply
    LDA kf,X : STA kfk
    LDA kt,X : STA ktk
    LDA side : BNE gi_blk
    LDA #16 : STA pdelta
    LDA #&10 : STA pstart
    LDA #&70 : STA plast
    BNE gi_go
.gi_blk
    LDA #&F0 : STA pdelta
    LDA #&60 : STA pstart
    LDA #&00 : STA plast
.gi_go
    LDA side : ASL A : STA gslot
    CLC : ADC #16 : STA gend
    RTS

; ---- captures
.gen_caps
    JSR gen_init
.gc_loop
    LDX gslot
    LDY PLIST,X
    CPY #&FF : BEQ gc_next
    STY sq_from
    LDA BOARD,Y : AND #7 : STA gtype
    CMP #1 : BNE gc_np
    JSR cap_pawn
    JMP gc_next
.gc_np
    JSR cap_piece
.gc_next
    INC gslot : LDA gslot : CMP gend : BCC gc_loop
    RTS

.cap_piece
    LDX gtype
    LDY tfirst,X
    LDA tcount,X : STA gdirs
    LDA tslide,X : STA gslide
.cp_dir
    LDA DELTAS,Y : STA gdelta
    STY gdy
    LDX sq_from
.cp_step
    TXA : CLC : ADC gdelta : TAX
    AND #&88 : BNE cp_end
    LDA BOARD,X : BNE cp_occ
    LDA gslide : BNE cp_step
    BEQ cp_end
.cp_occ
    AND #8 : CMP side : BEQ cp_end
    STX gsq
    LDA BOARD,X : AND #7 : TAX
    LDA mvv,X : SEC : SBC gtype
    JSR add_move
.cp_end
    LDY gdy : INY : DEC gdirs : BNE cp_dir
    RTS

.cap_pawn
    LDA pdelta : SEC : SBC #1 : STA gdelta : JSR gen_pcap
    LDA pdelta : CLC : ADC #1 : STA gdelta : JSR gen_pcap
    LDA sq_from : CLC : ADC pdelta : STA gsq
    AND #&88 : BNE cpw_done
    LDX gsq : LDA BOARD,X : BNE cpw_done
    LDA gsq : AND #&F0 : CMP plast : BNE cpw_done
    LDA #&A0 : JMP add_move                ; promotion (to queen)
.cpw_done
    RTS

.gen_pcap
    LDA sq_from : CLC : ADC gdelta : STA gsq
    AND #&88 : BNE gpc_done
    LDX gsq : LDA BOARD,X : BEQ gpc_ep
    AND #8 : CMP side : BEQ gpc_done
    LDA BOARD,X : AND #7 : TAX
    LDA mvv,X : SEC : SBC #1 : STA t0
    LDA gsq : AND #&F0 : CMP plast : BNE gpc_add
    LDA t0 : ORA #&80 : STA t0
.gpc_add
    LDA t0 : JMP add_move
.gpc_ep
    LDA ep_sq : CMP gsq : BNE gpc_done
    LDA mvv+1 : SEC : SBC #1 : JMP add_move
.gpc_done
    RTS

; ---- recaptures: all captures of the piece on square rcsq by the side to move
.gen_recap
    JSR gen_init
    LDA rcsq : STA gsq
    LDX gsq : LDA BOARD,X : AND #7 : TAX
    LDA mvv,X : STA rcmvv
    ; pawns
    LDA gsq : AND #&F0 : CMP plast : BNE gr_nopr
    LDA #&80 : BNE gr_pr
.gr_nopr
    LDA #0
.gr_pr
    STA t3                                    ; promotion bonus
    LDA side : ORA #1 : STA t4                ; own pawn code
    LDA gsq : SEC : SBC pdelta : STA t0       ; square "behind" the target
    CLC : ADC #1 : STA sq_from
    AND #&88 : BNE gr_p2
    LDX sq_from : LDA BOARD,X : CMP t4 : BNE gr_p2
    LDA rcmvv : SEC : SBC #1 : ORA t3 : JSR add_move
.gr_p2
    LDA t0 : SEC : SBC #1 : STA sq_from
    AND #&88 : BNE gr_kn
    LDX sq_from : LDA BOARD,X : CMP t4 : BNE gr_kn
    LDA rcmvv : SEC : SBC #1 : ORA t3 : JSR add_move
    ; knights
.gr_kn
    LDA side : ORA #2 : STA t4
    LDY #8
.gr_knl
    CLC : LDA gsq : ADC DELTAS,Y : STA sq_from
    AND #&88 : BNE gr_knn
    LDX sq_from : LDA BOARD,X : CMP t4 : BNE gr_knn
    STY gdy
    LDA rcmvv : SEC : SBC #2 : JSR add_move
    LDY gdy
.gr_knn
    INY : CPY #16 : BNE gr_knl
    ; sliders and king
    LDY #0
.gr_ray
    LDA DELTAS,Y : STA t0
    LDA gsq : STA t1
    LDA #1 : STA t3
.gr_step
    CLC : LDA t1 : ADC t0 : STA t1
    AND #&88 : BNE gr_next
    LDX t1 : LDA BOARD,X
    BNE gr_hit
    LDA #0 : STA t3
    BEQ gr_step
.gr_hit
    STA t2
    AND #8 : CMP side : BNE gr_next           ; enemy piece blocks
    LDA t2 : AND #7 : STA t5
    CMP #5 : BEQ gr_add
    CMP #6 : BEQ gr_king
    CMP #4 : BEQ gr_rook
    CMP #3 : BNE gr_next
    CPY #4 : BCS gr_add                       ; bishop on a diagonal
    BCC gr_next
.gr_rook
    CPY #4 : BCC gr_add
    BCS gr_next
.gr_king
    LDA t3 : BEQ gr_next
.gr_add
    LDA t1 : STA sq_from
    STY gdy
    LDA rcmvv : SEC : SBC t5 : JSR add_move
    LDY gdy
.gr_next
    INY : CPY #8 : BNE gr_ray
    RTS

; ---- quiet moves
.gen_quiet
    JSR gen_init
.gq_loop
    LDX gslot
    LDY PLIST,X
    CPY #&FF : BEQ gq_next
    STY sq_from
    LDA BOARD,Y : AND #7 : STA gtype
    CMP #1 : BNE gq_np
    JSR quiet_pawn
    JMP gq_next
.gq_np
    JSR quiet_piece
.gq_next
    INC gslot : LDA gslot : CMP gend : BCC gq_loop
    RTS

.quiet_piece
    LDX gtype
    LDY tfirst,X
    LDA tcount,X : STA gdirs
    LDA tslide,X : STA gslide
.qp_dir
    LDA DELTAS,Y : STA gdelta
    STY gdy
    LDX sq_from
.qp_step
    TXA : CLC : ADC gdelta : TAX
    AND #&88 : BNE qp_end
    LDA BOARD,X : BNE qp_end
    LDY mcount : CPY #MAXMOVES : BCS qp_end
    TXA : STA (pt),Y
    LDA sq_from : STA (pf),Y
    LDA #0 : STA (ps),Y
    INC mcount
    LDA gslide : BNE qp_step
.qp_end
    LDY gdy : INY : DEC gdirs : BNE qp_dir
    LDA gtype : CMP #6 : BNE qp_done
    JMP gen_castle
.qp_done
    RTS

.quiet_pawn
    LDA sq_from : CLC : ADC pdelta : STA gsq
    AND #&88 : BNE qpw_done
    LDX gsq : LDA BOARD,X : BNE qpw_done
    LDA gsq : AND #&F0 : CMP plast : BEQ qpw_done
    JSR add_quiet
    LDA sq_from : AND #&F0 : CMP pstart : BNE qpw_done
    LDA gsq : CLC : ADC pdelta : STA gsq
    LDX gsq : LDA BOARD,X : BNE qpw_done
    JMP add_quiet
.qpw_done
    RTS

; ---- castling.  Table: per side 2 entries of 8 bytes: mask, kfrom, s2, kto, e3
.gen_castle
    LDA side : ASL A : TAY                ; 0 (white) or 16 (black)
    LDA #2 : STA u0                       ; two entries
.gcs_loop
    LDA castle : AND castab,Y : BEQ gcs_next
    LDA sq_from : CMP castab+1,Y : BNE gcs_next
    LDX castab+2,Y : LDA BOARD,X : BNE gcs_next
    LDX castab+3,Y : LDA BOARD,X : BNE gcs_next
    LDX castab+4,Y : LDA BOARD,X : BNE gcs_next
    STY u1                                ; save table index
    LDA xside : STA acol
    LDA castab+1,Y : STA asq : JSR is_att : BNE gcs_nok
    LDY u1
    LDA castab+2,Y : STA asq : JSR is_att : BNE gcs_nok
    LDY u1
    LDA castab+3,Y : STA asq : JSR is_att : BNE gcs_nok
    LDY u1
    LDA castab+3,Y : STA gsq
    LDA #5 : JSR add_move
    LDY u1
.gcs_nok
    LDY u1
.gcs_next
    TYA : CLC : ADC #8 : TAY
    DEC u0 : BNE gcs_loop
    RTS

.castab
    EQUB 1,&04,&05,&06,&06,0,0,0          ; white O-O   : e1 f1 g1
    EQUB 2,&04,&03,&02,&01,0,0,0          ; white O-O-O : e1 d1 c1 (b1 must be empty)
    EQUB 4,&74,&75,&76,&76,0,0,0          ; black O-O
    EQUB 8,&74,&73,&72,&71,0,0,0          ; black O-O-O

; ---------------------------------------------------------------- make move (mvf -> mvt) at index ply
.make
    LDX ply
    LDA mvf : STA s_from,X
    LDA mvt : STA s_to,X
    LDY mvf : LDA BOARD,Y : STA mpiece : STA s_piece,X
    LDA SLOTAT,Y : STA mslot
    LDY mvt : LDA BOARD,Y : STA mcap : STA s_cap,X
    LDA castle : STA s_castle,X
    LDA ep_sq : STA s_ep,X
    LDA hmclock : STA s_hm,X
    LDA eval_lo : STA s_evlo,X
    LDA eval_hi : STA s_evhi,X
    LDA #0 : STA s_flag,X
    LDA #&FF : STA ep_sq
    INC hmclock
    LDA mcap : BEQ mk_nc1
    LDX SLOTAT,Y : LDA #&FF : STA PLIST,X   ; captured piece leaves its list
    TXA : LDX ply : STA s_cslot,X
.mk_nc1
    LDX mslot : LDA mvt : STA PLIST,X
    TXA : STA SLOTAT,Y                        ; Y = mvt
    LDA mpiece : STA BOARD,Y
    LDY mvf : LDA #0 : STA BOARD,Y
    LDA mpiece : LDY mvf : JSR ev_sub
    LDA mpiece : LDY mvt : JSR ev_add
    LDA mcap : BEQ mk_nocap
    LDY mvt : JSR ev_sub
    LDA #0 : STA hmclock
.mk_nocap
    LDY mvf : LDA castle : AND CMASK,Y
    LDY mvt : AND CMASK,Y : STA castle
    LDA mpiece : AND #7
    CMP #1 : BNE mk_nopawn
    JMP mk_pawn
.mk_nopawn
    CMP #6 : BNE mk_done
    JMP mk_king
.mk_done
    LDA side : EOR #8 : STA side
    LDA xside : EOR #8 : STA xside
    RTS

.mk_pawn
    LDA #0 : STA hmclock
    LDX ply
    LDA mvt : SEC : SBC mvf
    CMP #&20 : BEQ mk_dbl
    CMP #&E0 : BNE mk_pchk
.mk_dbl
    LDA mvt : CLC : ADC mvf : LSR A : STA ep_sq
    JMP mk_done
.mk_pchk
    LDA mvt : CMP s_ep,X : BNE mk_prom
    ; en passant capture
    LDA #1 : STA s_flag,X
    LDA mvf : AND #&F0 : STA t0
    LDA mvt : AND #&0F : ORA t0 : STA t0  ; square of the captured pawn
    TAY : LDA BOARD,Y : STA s_cap,X
    LDA #0 : STA BOARD,Y
    LDX SLOTAT,Y : LDA #&FF : STA PLIST,X
    TXA : LDX ply : STA s_cslot,X
    LDA s_cap,X : LDY t0 : JSR ev_sub
    JMP mk_done
.mk_prom
    LDA mpiece : AND #8 : BNE mk_pb
    LDA mvt : AND #&F0 : CMP #&70 : BNE mk_done
    BEQ mk_dopromo
.mk_pb
    LDA mvt : AND #&F0 : BNE mk_done
.mk_dopromo
    LDX ply : LDA #3 : STA s_flag,X
    LDA mpiece : AND #8 : ORA promo : STA t0
    LDY mvt : STA BOARD,Y
    LDA mpiece : LDY mvt : JSR ev_sub     ; remove the pawn value
    LDA t0 : LDY mvt : JSR ev_add         ; add the new piece
    JMP mk_done

.mk_king
    LDA mpiece : AND #8 : TAX
    LDA mvt : STA ksq,X
    LDX ply
    LDA mvt : SEC : SBC mvf
    CMP #2 : BEQ mk_ck
    CMP #&FE : BEQ mk_qs
    JMP mk_done
.mk_qs
    LDA #2 : STA s_flag,X                 ; queen side castling
    LDA mvf : SEC : SBC #4 : STA t0
    LDA mvf : SEC : SBC #1 : STA t1
    JMP mk_rook
.mk_ck
    LDA #2 : STA s_flag,X                 ; king side castling
    LDA mvf : CLC : ADC #3 : STA t0
    LDA mvf : CLC : ADC #1 : STA t1
.mk_rook
    LDA mpiece : AND #8 : ORA #4 : STA t2
    LDY t0 : LDX SLOTAT,Y                 ; rook slot
    LDA t1 : STA PLIST,X
    LDY t1 : TXA : STA SLOTAT,Y
    LDY t0 : LDA #0 : STA BOARD,Y
    LDY t1 : LDA t2 : STA BOARD,Y
    LDA t2 : LDY t0 : JSR ev_sub
    LDA t2 : LDY t1 : JSR ev_add
    JMP mk_done

; ---------------------------------------------------------------- unmake the move stored at index ply
.unmake
    LDX ply
    LDA side : EOR #8 : STA side
    LDA xside : EOR #8 : STA xside
    LDA s_castle,X : STA castle
    LDA s_ep,X : STA ep_sq
    LDA s_hm,X : STA hmclock
    LDA s_evlo,X : STA eval_lo
    LDA s_evhi,X : STA eval_hi
    ; moving piece back (piece list + board)
    LDY s_to,X : LDA SLOTAT,Y : STA mslot
    TAX : LDY ply : LDA s_from,Y : STA PLIST,X
    TAY : TXA : STA SLOTAT,Y
    LDX ply
    LDY s_from,X : LDA s_piece,X : STA BOARD,Y
    LDA s_flag,X
    CMP #1 : BEQ um_ep
    LDY s_to,X
    LDA s_cap,X : STA BOARD,Y
    BEQ um_nocap
    LDA s_cslot,X : TAX : TYA : STA PLIST,X ; captured piece comes back (Y = to)
    TXA : STA SLOTAT,Y
    LDX ply
.um_nocap
    LDA s_piece,X : AND #7 : CMP #6 : BNE um_done
    LDA s_piece,X : AND #8 : TAY
    LDA s_from,X : STA ksq,Y
    LDA s_flag,X : CMP #2 : BEQ um_castle
.um_done
    RTS
.um_ep
    LDY s_to,X
    LDA #0 : STA BOARD,Y
    LDA s_from,X : AND #&F0 : STA t0
    LDA s_to,X : AND #&0F : ORA t0 : TAY
    LDA s_cap,X : STA BOARD,Y
    LDA s_cslot,X : TAX : TYA : STA PLIST,X
    TXA : STA SLOTAT,Y
    RTS
.um_castle
    LDA s_to,X : SEC : SBC s_from,X
    CMP #2 : BEQ um_ck
    LDA s_from,X : SEC : SBC #1 : STA t1  ; rook now here
    LDA s_from,X : SEC : SBC #4 : STA t0  ; rook home
    JMP um_rook
.um_ck
    LDA s_from,X : CLC : ADC #1 : STA t1
    LDA s_from,X : CLC : ADC #3 : STA t0
.um_rook
    LDA s_piece,X : AND #8 : ORA #4 : STA t2
    LDY t1 : LDX SLOTAT,Y                 ; rook slot
    LDA t0 : STA PLIST,X
    LDY t0 : TXA : STA SLOTAT,Y
    LDY t1 : LDA #0 : STA BOARD,Y
    LDY t0 : LDA t2 : STA BOARD,Y
    RTS

; ---------------------------------------------------------------- legality test after make (ply = index of the move)
;  returns A = 0 if the mover's king is safe, else 1
.legal_check
    LDX ply
    LDA p_chk,X : BNE lc_do
    LDA s_flag,X : CMP #1 : BEQ lc_do
    LDA s_piece,X : AND #7 : CMP #6 : BEQ lc_do
    LDA s_piece,X : AND #8 : TAY
    LDA ksq,Y : STA t0
    LDA s_from,X : SEC : SBC t0 : CLC : ADC #&77 : TAY
    LDA ALNTAB,Y : BNE lc_do
    LDA #0
    RTS
.lc_do
    LDA s_piece,X : AND #8 : TAY
    LDA ksq,Y : STA asq
    TYA : EOR #8 : STA acol
    JMP is_att

; ---------------------------------------------------------------- is the side to move in check ?  A = 0/1
.in_check
    LDX side : LDA ksq,X : STA asq
    LDA xside : STA acol
    JMP is_att

; ---------------------------------------------------------------- build the evaluation tables
;  value[piece][square] = material + piece-square bonus (white), negated/mirrored for black
.build_val
    LDA #1 : STA bv_p
.bv_piece
    ; pointer to piece-square table of this type
    LDA bv_p : SEC : SBC #1 : STA t0         ; table index 0..5
    LDA bv_p : CMP #6 : BNE bv_ptr
    LDA endgame : BEQ bv_ptr
    LDA #6 : STA t0                           ; endgame king table
.bv_ptr
    LDA t0 : AND #3 : LSR A : ROR A : ROR A   ; (index & 3) * 64
    STA pp
    LDA t0 : LSR A : LSR A : CLC : ADC #>PST : STA pp+1
    LDA #0 : STA bv_r
.bv_rank
    LDA #0 : STA bv_f
.bv_file
    JSR bv_cell
    INC bv_f : LDA bv_f : CMP #8 : BNE bv_file
    INC bv_r : LDA bv_r : CMP #8 : BNE bv_rank
    INC bv_p : LDA bv_p : CMP #7 : BNE bv_piece_j
    RTS
.bv_piece_j
    JMP bv_piece

.bv_cell
    ; ---- white: index = r*8+f
    LDA bv_r : ASL A : ASL A : ASL A : CLC : ADC bv_f : TAY
    LDA (pp),Y : STA t1                       ; signed bonus
    LDA #0 : LDX t1 : CPX #&80 : BCC bv_wpos
    LDA #&FF
.bv_wpos
    STA t2                                    ; sign extension
    LDX bv_p
    CLC : LDA mat_lo,X : ADC t1 : STA wv_lo
    LDA mat_hi,X : ADC t2 : STA wv_hi
    ; destination square = r*16+f
    LDA bv_r : ASL A : ASL A : ASL A : ASL A : CLC : ADC bv_f : STA t3
    LDX bv_p : LDA vtab_lo,X : STA vp : STA vq
    LDA vtab_hi,X : STA vp+1 : CLC : ADC #8 : STA vq+1
    LDY t3
    LDA wv_lo : STA (vp),Y
    LDA wv_hi : STA (vq),Y
    ; ---- black: index = (7-r)*8+f, value negated
    LDA #7 : SEC : SBC bv_r : ASL A : ASL A : ASL A : CLC : ADC bv_f : TAY
    LDA (pp),Y : STA t1
    LDA #0 : LDX t1 : CPX #&80 : BCC bv_bpos
    LDA #&FF
.bv_bpos
    STA t2
    LDX bv_p
    CLC : LDA mat_lo,X : ADC t1 : STA wv_lo
    LDA mat_hi,X : ADC t2 : STA wv_hi
    SEC : LDA #0 : SBC wv_lo : STA wv_lo
    LDA #0 : SBC wv_hi : STA wv_hi
    LDA bv_p : CLC : ADC #8 : TAX
    LDA vtab_lo,X : STA vp : STA vq
    LDA vtab_hi,X : STA vp+1 : CLC : ADC #8 : STA vq+1
    LDY t3
    LDA wv_lo : STA (vp),Y
    LDA wv_hi : STA (vq),Y
    RTS

; ---------------------------------------------------------------- full evaluation from the board; builds piece lists, finds the kings
.calc_eval
    LDA #0 : STA eval_lo : STA eval_hi
    LDX #31 : LDA #&FF
.ce_clr
    STA PLIST,X
    DEX : BPL ce_clr
    LDA #1 : STA t5                           ; next free slot, white
    LDA #17 : STA t6                          ; next free slot, black
    LDA #0 : STA sq_from
.ce_loop
    LDX sq_from
    LDA BOARD,X : BEQ ce_next
    STA t0
    AND #8 : STA t1                           ; colour
    LDA t0 : AND #7 : CMP #6 : BNE ce_oth
    LDY t1 : TXA : STA ksq,Y                  ; king: slot 0 / 16
    LDA t1 : ASL A : TAY                      ; slot = colour*2
    JMP ce_slot
.ce_oth
    LDA t1 : BNE ce_blk
    LDY t5 : INC t5 : JMP ce_slot
.ce_blk
    LDY t6 : INC t6
.ce_slot
    TXA : STA PLIST,Y
    TYA : STA SLOTAT,X
    LDA t0 : LDY sq_from : JSR ev_add
.ce_next
    INC sq_from
    LDA sq_from : AND #8 : BEQ ce_chk
    LDA sq_from : CLC : ADC #8 : STA sq_from
.ce_chk
    LDA sq_from : BPL ce_loop
    RTS

; ---------------------------------------------------------------- choose middle- or endgame king table, rebuild, re-evaluate
;  endgame when both sides together have less than (queens+rooks) material: counts non-pawn, non-king pieces
.set_phase
    LDA #0 : STA t5 : STA t6                  ; weight sum (t5) ; queens (t6)
    LDA #0 : STA sq_from
.sp_loop
    LDX sq_from
    LDA BOARD,X : BEQ sp_next
    AND #7 : TAX
    LDA phasew,X : CLC : ADC t5 : STA t5
.sp_next
    INC sq_from
    LDA sq_from : AND #8 : BEQ sp_chk
    LDA sq_from : CLC : ADC #8 : STA sq_from
.sp_chk
    LDA sq_from : BPL sp_loop
    LDA #0 : STA endgame
    LDA t5 : CMP #10 : BCS sp_done            ; weights: N,B=1  R=2  Q=4 ; endgame if total < 10
    LDA #1 : STA endgame
.sp_done
    JSR build_val
    JMP calc_eval
.phasew
    EQUB 0,0,1,1,2,4,0,0

; ---------------------------------------------------------------- node counting, time / key check
.count_node
    INC nodes0 : BNE cn_chk
    INC nodes1 : BNE cn_chk
    INC nodes2
.cn_chk
    LDA nodes0 : AND #&3F : BNE cn_ret
    JSR ui_tick
    LDA best_f : CMP #&FF : BEQ cn_ret        ; never stop before the first iteration is done
    LDA KEYREG : BPL cn_abort                 ; a key was pressed -> stop thinking
    SEC
    LDA TIMECLOCK : SBC tst_lo : STA t6
    LDA TIMECLOCK+1 : SBC tst_hi : STA t7
    SEC
    LDA t6 : SBC tlim_lo
    LDA t7 : SBC tlim_hi
    BCC cn_ret
.cn_abort
    LDA #1 : STA abort
.cn_ret
    RTS

; ---------------------------------------------------------------- pick the best remaining move (selection sort step)
;  uses p_idx[ply]; returns move in mvf / mvt
.pick_move
    JSR set_ptrs
    LDX ply
    LDA p_stg,X : CMP #1 : BEQ pm_same        ; quiet moves are all equal: take the next one
    LDY p_idx,X : STY t0
    LDA (ps),Y : STA t1
    LDA p_cnt,X : STA t2
.pm_loop
    INY : CPY t2 : BCS pm_done
    LDA (ps),Y : CMP t1 : BCC pm_loop : BEQ pm_loop
    STA t1 : STY t0
    JMP pm_loop
.pm_done
    LDX ply : LDY p_idx,X
    CPY t0 : BEQ pm_same
    LDY t0
    LDA (pf),Y : STA t3
    LDA (pt),Y : STA t4
    LDA (ps),Y : STA t5
    LDX ply : LDY p_idx,X
    LDA (pf),Y : STA u0
    LDA (pt),Y : STA u1
    LDA (ps),Y : STA u2
    LDA t3 : STA (pf),Y
    LDA t4 : STA (pt),Y
    LDA t5 : STA (ps),Y
    LDY t0
    LDA u0 : STA (pf),Y
    LDA u1 : STA (pt),Y
    LDA u2 : STA (ps),Y
.pm_same
    LDX ply : LDY p_idx,X
    LDA (pf),Y : STA mvf
    LDA (pt),Y : STA mvt
    RTS

; ---------------------------------------------------------------- search
;  Negamax alpha-beta, fail hard.  Arguments in p_alo/p_ahi/p_blo/p_bhi/p_dep [ply].  Result in rs.
.search
    JSR count_node
    LDA abort : BEQ s_ok
.s_zero
    LDA #0 : STA rs_lo : STA rs_hi
    RTS
.s_ok
    LDX ply : CPX #1 : BNE s_ok1
    JSR rep_check : BCC s_ok1
    JMP s_zero                                ; the move repeats an earlier position: draw
.s_ok1
    LDX ply : CPX #MAXPLY-2 : BCC s_ply_ok
    JMP evaluate
.s_ply_ok
    JSR in_check
    LDX ply : STA p_chk,X
    LDA p_chk,X : BEQ s_nochk
    LDA p_dep,X : CLC : ADC #1 : STA p_dep,X      ; check extension
.s_nochk
    ; ---- null move pruning
    JSR try_null
    BCC s_nonull
    RTS
.s_nonull
    LDA #0 : STA mcount
    JSR gen_caps
    LDX ply
    CPX #0 : BNE s_g1
    JSR gen_quiet                             ; at the root generate everything and order it
    LDX ply
    LDA #2 : STA p_stg,X
    LDA mcount : STA p_cnt,X
    LDA #0 : STA p_idx,X : STA p_leg,X
    JSR root_order
    JMP s_loop
.s_g1
    LDA mcount : STA p_cnt,X
    LDA #0 : STA p_idx,X : STA p_leg,X : STA p_stg,X
.s_loop
    LDX ply
    LDA p_idx,X : CMP p_cnt,X : BCC s_more
    LDA p_stg,X : BNE s_donej
    LDA #1 : STA p_stg,X                      ; captures exhausted: generate the quiet moves
    LDA p_cnt,X : STA mcount
    STA t7                                    ; start of the quiet block
    JSR gen_quiet
    JSR kill_front
    LDX ply
    LDA mcount : STA p_cnt,X
    JMP s_loop
.s_donej
    JMP s_done
.s_more
    JSR pick_move
    LDX ply : INC p_idx,X
    JSR make
    JSR legal_check
    BEQ s_legal
    JSR unmake
    JMP s_loop
.s_legal
    LDX ply : INC p_leg,X
    LDA p_dep,X : SEC : SBC #1 : STA p_dep+1,X
    SEC
    LDA #0 : SBC p_blo,X : STA p_alo+1,X
    LDA #0 : SBC p_bhi,X : STA p_ahi+1,X
    SEC
    LDA #0 : SBC p_alo,X : STA p_blo+1,X
    LDA #0 : SBC p_ahi,X : STA p_bhi+1,X
    LDA #0 : STA p_nul+1,X
    INC ply
    LDA p_dep+1,X : BEQ s_callq
    JSR search
    JMP s_ret
.s_callq
    LDA #0 : STA p_qd+1,X
    JSR qsearch
.s_ret
    DEC ply
    JSR unmake
    LDA abort : BEQ s_cont
    JMP s_zero
.s_cont
    LDX ply
    SEC
    LDA #0 : SBC rs_lo : STA sc_lo
    LDA #0 : SBC rs_hi : STA sc_hi
    LDA p_alo,X : STA ca_lo : LDA p_ahi,X : STA ca_hi
    LDA sc_lo : STA cb_lo : LDA sc_hi : STA cb_hi
    JSR cmp16
    BMI s_better
    JMP s_loop                                ; alpha >= score : no improvement
.s_better
    LDX ply
    LDA sc_lo : STA p_alo,X
    LDA sc_hi : STA p_ahi,X
    CPX #0 : BNE s_notroot
    LDA s_from,X : STA rbest_f
    LDA s_to,X : STA rbest_t
.s_notroot
    LDA sc_lo : STA ca_lo : LDA sc_hi : STA ca_hi
    LDA p_blo,X : STA cb_lo : LDA p_bhi,X : STA cb_hi
    JSR cmp16
    BPL s_cutoff
    JMP s_loop                                ; alpha < beta : go on
.s_cutoff
    ; beta cut-off: remember quiet killer move
    LDX ply
    LDA s_cap,X : BNE s_cut
    LDA s_flag,X : CMP #3 : BEQ s_cut
    LDA s_from,X : STA kf,X
    LDA s_to,X : STA kt,X
.s_cut
    LDA p_blo,X : STA rs_lo
    LDA p_bhi,X : STA rs_hi
    RTS
.s_done
    LDX ply
    LDA p_leg,X : BNE s_retalpha
    LDA p_chk,X : BNE s_mate
    JMP s_zero                                ; stalemate: draw score
.s_mate
    LDA #&D0 : CLC : ADC ply : STA rs_lo      ; checkmate: -(MATE - ply) = $8AD0 + ply
    LDA #&8A : ADC #0 : STA rs_hi
    RTS
.s_retalpha
    LDA p_alo,X : STA rs_lo
    LDA p_ahi,X : STA rs_hi
    RTS

; ---------------------------------------------------------------- null move pruning; returns C=1 if the node can be left (rs set)
.try_null
    LDX ply
    LDA p_chk,X : BNE tn_no0
    LDA endgame : BNE tn_no0
    CPX #0 : BEQ tn_no0
    LDA p_nul,X : BNE tn_no0
    LDA p_dep,X : CMP #3 : BCS tn_go
.tn_no0
    CLC
    RTS
.tn_go
    JSR evaluate
    LDX ply
    LDA rs_lo : STA ca_lo : LDA rs_hi : STA ca_hi
    LDA p_blo,X : STA cb_lo : LDA p_bhi,X : STA cb_hi
    JSR cmp16
    BPL tn_try                             ; static eval >= beta
    CLC
    RTS
.tn_try
    LDA ep_sq : STA s_ep,X
    LDA #&FF : STA ep_sq
    LDA side : EOR #8 : STA side
    LDA xside : EOR #8 : STA xside
    LDA p_dep,X : SEC : SBC #3 : STA p_dep+1,X
    SEC
    LDA #0 : SBC p_blo,X : STA p_alo+1,X
    LDA #0 : SBC p_bhi,X : STA p_ahi+1,X
    CLC
    LDA p_alo+1,X : ADC #1 : STA p_blo+1,X
    LDA p_ahi+1,X : ADC #0 : STA p_bhi+1,X
    LDA #1 : STA p_nul+1,X
    INC ply
    LDA p_dep+1,X : BEQ tn_q
    JSR search
    JMP tn_ret
.tn_q
    LDA #0 : STA p_qd+1,X
    JSR qsearch
.tn_ret
    DEC ply
    LDX ply
    LDA side : EOR #8 : STA side
    LDA xside : EOR #8 : STA xside
    LDA s_ep,X : STA ep_sq
    LDA abort : BEQ tn_ok
    SEC
    LDA #0 : STA rs_lo : STA rs_hi
    RTS
.tn_ok
    SEC
    LDA #0 : SBC rs_lo : STA sc_lo
    LDA #0 : SBC rs_hi : STA sc_hi
    LDA sc_lo : STA ca_lo : LDA sc_hi : STA ca_hi
    LDA p_blo,X : STA cb_lo : LDA p_bhi,X : STA cb_hi
    JSR cmp16
    BMI tn_no                                 ; score < beta : no cut
    LDA p_blo,X : STA rs_lo
    LDA p_bhi,X : STA rs_hi
    SEC
    RTS
.tn_no
    CLC
    RTS

; ---------------------------------------------------------------- quiescence search
.qsearch
    JSR count_node
    LDA abort : BEQ q_ok
    JMP s_zero
.q_ok
    JSR evaluate
    LDX ply : CPX #MAXPLY-1 : BCC q_go
    RTS
.q_go
    LDA rs_lo : STA ca_lo : LDA rs_hi : STA ca_hi
    LDA p_blo,X : STA cb_lo : LDA p_bhi,X : STA cb_hi
    JSR cmp16
    BMI q_nocut                               ; stand-pat < beta
    LDA p_blo,X : STA rs_lo                   ; stand-pat >= beta : return beta
    LDA p_bhi,X : STA rs_hi
    RTS
.q_nocut
    CLC                                       ; even winning a queen cannot reach alpha: leave at once
    LDA rs_lo : ADC #<1100 : STA ca_lo
    LDA rs_hi : ADC #>1100 : STA ca_hi
    LDA p_alo,X : STA cb_lo : LDA p_ahi,X : STA cb_hi
    JSR cmp16
    BPL q_nopr
    LDA p_alo,X : STA rs_lo
    LDA p_ahi,X : STA rs_hi
    RTS
.q_nopr
    LDA p_alo,X : STA ca_lo : LDA p_ahi,X : STA ca_hi
    LDA rs_lo : STA cb_lo : LDA rs_hi : STA cb_hi
    JSR cmp16
    BPL q_noraise                             ; alpha >= stand-pat
    LDA rs_lo : STA p_alo,X
    LDA rs_hi : STA p_ahi,X
.q_noraise
    LDA rs_lo : STA p_stlo,X
    LDA rs_hi : STA p_sthi,X
    LDA #0 : STA p_chk,X
    LDA #0 : STA mcount
    LDA p_qd,X : BNE q_recap
    JSR gen_caps
    JMP q_gen_done
.q_recap
    DEX
    LDA s_cap,X : BEQ q_gen_done              ; previous move was no capture: nothing to recapture
    LDA s_to,X : STA rcsq
    JSR gen_recap
.q_gen_done
    LDX ply
    LDA mcount : STA p_cnt,X
    LDA #0 : STA p_idx,X
.q_loop
    LDX ply
    LDA p_idx,X : CMP p_cnt,X : BCC q_more
    JMP q_done
.q_more
    JSR pick_move
    LDX ply : INC p_idx,X
    ; delta pruning: stand-pat + victim value + margin < alpha  -> skip (not for promotions / en passant)
    LDY mvt : LDA BOARD,Y : BEQ q_make
    AND #7 : STA t0                           ; victim type
    LDY mvf : LDA BOARD,Y : AND #7 : CMP #1 : BNE q_dodelta
    LDA mvt : AND #&F0 : BEQ q_make : CMP #&70 : BEQ q_make
.q_dodelta
    LDY t0
    CLC
    LDA p_stlo,X : ADC dval_lo,Y : STA ca_lo
    LDA p_sthi,X : ADC dval_hi,Y : STA ca_hi
    LDA p_alo,X : STA cb_lo : LDA p_ahi,X : STA cb_hi
    JSR cmp16
    BPL q_make
    JMP q_loop                                ; hopeless capture
.q_make
    JSR make
    JSR legal_check
    BEQ q_legal
    JSR unmake
    JMP q_loop
.q_legal
    LDX ply
    SEC
    LDA #0 : SBC p_blo,X : STA p_alo+1,X
    LDA #0 : SBC p_bhi,X : STA p_ahi+1,X
    SEC
    LDA #0 : SBC p_alo,X : STA p_blo+1,X
    LDA #0 : SBC p_ahi,X : STA p_bhi+1,X
    LDA p_qd,X : CLC : ADC #1 : STA p_qd+1,X
    INC ply
    JSR qsearch
    DEC ply
    JSR unmake
    LDA abort : BEQ q_cont
    JMP s_zero
.q_cont
    LDX ply
    SEC
    LDA #0 : SBC rs_lo : STA sc_lo
    LDA #0 : SBC rs_hi : STA sc_hi
    LDA p_alo,X : STA ca_lo : LDA p_ahi,X : STA ca_hi
    LDA sc_lo : STA cb_lo : LDA sc_hi : STA cb_hi
    JSR cmp16
    BMI q_better
    JMP q_loop
.q_better
    LDX ply
    LDA sc_lo : STA p_alo,X
    LDA sc_hi : STA p_ahi,X
    LDA sc_lo : STA ca_lo : LDA sc_hi : STA ca_hi
    LDA p_blo,X : STA cb_lo : LDA p_bhi,X : STA cb_hi
    JSR cmp16
    BPL q_cutoff
    JMP q_loop
.q_cutoff
    LDA p_blo,X : STA rs_lo
    LDA p_bhi,X : STA rs_hi
    RTS
.q_done
    LDX ply
    LDA p_alo,X : STA rs_lo
    LDA p_ahi,X : STA rs_hi
    RTS

; ---------------------------------------------------------------- put the killer move first in the quiet block (t7 = block start)
.kill_front
    LDX ply
    LDA kf,X : CMP #&FF : BEQ kfr_done
    STA kfk
    LDA kt,X : STA ktk
    JSR set_ptrs
    LDY t7
.kfr_loop
    CPY mcount : BCS kfr_done
    LDA (pf),Y : CMP kfk : BNE kfr_next
    LDA (pt),Y : CMP ktk : BEQ kfr_found
.kfr_next
    INY : BNE kfr_loop
.kfr_done
    RTS
.kfr_found
    CPY t7 : BEQ kfr_done
    LDA (pf),Y : STA t3 : LDA (pt),Y : STA t4
    LDX t7
    TYA : PHA
    TXA : TAY                                 ; Y = block start
    LDA (pf),Y : STA u0 : LDA (pt),Y : STA u1
    LDA t3 : STA (pf),Y : LDA t4 : STA (pt),Y
    PLA : TAY
    LDA u0 : STA (pf),Y : LDA u1 : STA (pt),Y
    RTS

; ---------------------------------------------------------------- position hash (16 bit), order independent
.poshash
    LDA castle : STA h_lo
    LDA ep_sq : EOR side : STA h_hi
    LDX #31
.ph_loop
    LDY PLIST,X : CPY #&FF : BEQ ph_next
    STX t2
    TYA : LSR A : AND #&38 : STA t0
    TYA : AND #7 : ORA t0 : ASL A : ASL A : STA t0
    LDA BOARD,Y : CLC : ADC t0 : TAY
    CLC
    LDA h_lo : ADC RT1,Y : STA h_lo
    LDA h_hi : ADC RT2,Y : STA h_hi
    LDX t2
.ph_next
    DEX : BPL ph_loop
    RTS

; ---------------------------------------------------------------- did the position (after the root move) occur before ?  C=1 : yes
.rep_check
    LDA hmclock : CMP #4 : BCC rc_no          ; fewer than 4 reversible plies: cannot repeat
    JSR poshash
    LDA hist_n : CLC : ADC #1 : SEC : SBC hmclock
    BCS rc_lim
    LDA #0
.rc_lim
    STA t3                                    ; lowest history index that can match
    LDA hist_n : SEC : SBC #1 : BCC rc_no
    TAY
.rc_loop
    CPY t3 : BCC rc_no
    LDA HIST_HL,Y : CMP h_lo : BNE rc_next
    LDA HIST_HH,Y : CMP h_hi : BEQ rc_yes
.rc_next
    DEY : DEY
    CPY #&FE : BCC rc_loop
.rc_no
    CLC
    RTS
.rc_yes
    SEC
    RTS

; ---------------------------------------------------------------- root move ordering: previous best first
.root_order
    LDA best_f : CMP #&FF : BEQ ro_done
    JSR set_ptrs
    LDY #0
.ro_loop
    CPY mcount : BCS ro_done
    LDA (pf),Y : CMP best_f : BNE ro_next
    LDA (pt),Y : CMP best_t : BNE ro_next
    LDA #&FF : STA (ps),Y
    RTS
.ro_next
    INY : BNE ro_loop
.ro_done
    RTS

; ---------------------------------------------------------------- iterative deepening driver
;  in : tlim, maxdepth set by caller.   out: best_f / best_t, bsc (score), or best_f = $FF if no move
.think
    JSR set_phase
    LDA #&FF : STA best_f : STA best_t
    LDX #31
.th_kl
    STA kf,X
    STA kt,X
    DEX : BPL th_kl
    LDA #0 : STA p_nul
    LDA #0 : STA abort : STA nodes0 : STA nodes1 : STA nodes2 : STA ply
    LDA TIMECLOCK : STA tst_lo
    LDA TIMECLOCK+1 : STA tst_hi
    LDA #1 : STA iddepth
.th_loop
    LDA #0 : STA ply
    LDA #INF_LO : STA p_blo : LDA #INF_HI : STA p_bhi
    LDA #0 : SEC : SBC #INF_LO : STA p_alo
    LDA #0 : SBC #INF_HI : STA p_ahi
    LDA iddepth : STA p_dep
    LDA #&FF : STA rbest_f
    JSR search
    LDA abort : BEQ th_cont
    LDA rbest_f : CMP #&FF : BEQ th_done      ; stopped: use the best move of the unfinished iteration if there is one
    STA best_f
    LDA rbest_t : STA best_t
    JMP th_done
.th_cont
    LDA rbest_f : CMP #&FF : BEQ th_done      ; no legal move at the root
    STA best_f
    LDA rbest_t : STA best_t
    LDA rs_lo : STA bsc_lo
    LDA rs_hi : STA bsc_hi
    LDA iddepth : STA sc_best_d
    JSR ui_progress
    JSR th_stop
    BNE th_done
    INC iddepth
    JMP th_loop
.th_done
    LDA #0 : STA ply : STA abort
    RTS

; returns A != 0 if no deeper iteration should be started
.th_stop
    ; mate found ?  |score| >= MATE-64
    LDA bsc_hi : BPL th_pos
    SEC : LDA #0 : SBC bsc_lo : STA t0 : LDA #0 : SBC bsc_hi : STA t1
    JMP th_mate
.th_pos
    LDA bsc_lo : STA t0 : LDA bsc_hi : STA t1
.th_mate
    LDA t1 : CMP #&74 : BCC th_nomate
    BNE th_yes
    LDA t0 : CMP #&F0 : BCS th_yes
.th_nomate
    LDA p_leg : CMP #1 : BEQ th_yes           ; only one legal move: play it
    LDA iddepth : CMP maxdepth : BCS th_yes
    ; elapsed * 3 >= limit ?  then do not start a deeper iteration
    SEC
    LDA TIMECLOCK : SBC tst_lo : STA t0
    LDA TIMECLOCK+1 : SBC tst_hi : STA t1
    LDA t0 : STA t2 : LDA t1 : STA t3
    ASL t0 : ROL t1
    CLC : LDA t0 : ADC t2 : STA t0 : LDA t1 : ADC t3 : STA t1
    SEC
    LDA t0 : SBC tlim_lo
    LDA t1 : SBC tlim_hi
    BCS th_yes
    LDA #0
    RTS
.th_yes
    LDA #1
    RTS

; ============================================================================
;  Constant tables (generated)
; ============================================================================
; move deltas: rook(0-3) bishop(4-7) knight(8-15); king/queen use 0-7
.DELTAS
    EQUB $10,$F0,$01,$FF,$0F,$F1,$11,$EF,$21,$1F,$12,$0E,$F2,$EE,$E1,$DF
; per piece type: first delta index
.tfirst
    EQUB $00,$00,$08,$04,$00,$00,$00,$00
; per piece type: number of directions
.tcount
    EQUB $00,$00,$08,$04,$04,$08,$08,$00
; per piece type: slider flag
.tslide
    EQUB $00,$00,$00,$01,$01,$01,$00,$00
; MVV-LVA: 71+8*victim
.mvv
    EQUB $00,$4F,$57,$5F,$67,$6F,$77,$00
; delta pruning: victim value + 200
.dval_lo
    EQUB $00,$2C,$08,$12,$BC,$4C,$50,$00
.dval_hi
    EQUB $00,$01,$02,$02,$02,$04,$14,$00
; piece letters by type
.pchar
    EQUB $20,$50,$4E,$42,$52,$51,$4B,$20
; castling-rights mask by square
.CMASK
    EQUB $FD,$FF,$FF,$FF,$FC,$FF,$FF,$FE,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
    EQUB $FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
    EQUB $FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
    EQUB $FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
    EQUB $FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
    EQUB $FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
    EQUB $FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
    EQUB $F7,$FF,$FF,$FF,$F3,$FF,$FF,$FB,$FF,$FF,$FF,$FF,$FF,$FF,$FF,$FF
; index = from-ksq+$77 ; 1 if on a common rank/file/diagonal
.ALNTAB
    EQUB $01,$00,$00,$00,$00,$00,$00,$01,$00,$00,$00,$00,$00,$00,$01,$00
    EQUB $00,$01,$00,$00,$00,$00,$00,$01,$00,$00,$00,$00,$00,$01,$00,$00
    EQUB $00,$00,$01,$00,$00,$00,$00,$01,$00,$00,$00,$00,$01,$00,$00,$00
    EQUB $00,$00,$00,$01,$00,$00,$00,$01,$00,$00,$00,$01,$00,$00,$00,$00
    EQUB $00,$00,$00,$00,$01,$00,$00,$01,$00,$00,$01,$00,$00,$00,$00,$00
    EQUB $00,$00,$00,$00,$00,$01,$00,$01,$00,$01,$00,$00,$00,$00,$00,$00
    EQUB $00,$00,$00,$00,$00,$00,$01,$01,$01,$00,$00,$00,$00,$00,$00,$00
    EQUB $01,$01,$01,$01,$01,$01,$01,$01,$01,$01,$01,$01,$01,$01,$01,$00
    EQUB $00,$00,$00,$00,$00,$00,$01,$01,$01,$00,$00,$00,$00,$00,$00,$00
    EQUB $00,$00,$00,$00,$00,$01,$00,$01,$00,$01,$00,$00,$00,$00,$00,$00
    EQUB $00,$00,$00,$00,$01,$00,$00,$01,$00,$00,$01,$00,$00,$00,$00,$00
    EQUB $00,$00,$00,$01,$00,$00,$00,$01,$00,$00,$00,$01,$00,$00,$00,$00
    EQUB $00,$00,$01,$00,$00,$00,$00,$01,$00,$00,$00,$00,$01,$00,$00,$00
    EQUB $00,$01,$00,$00,$00,$00,$00,$01,$00,$00,$00,$00,$00,$01,$00,$00
    EQUB $01,$00,$00,$00,$00,$00,$00,$01,$00,$00,$00,$00,$00,$00,$01
; distance from the board centre (mop-up evaluation)
.CMD
    EQUB $06,$05,$04,$03,$03,$04,$05,$06,$00,$00,$00,$00,$00,$00,$00,$00
    EQUB $05,$04,$03,$02,$02,$03,$04,$05,$00,$00,$00,$00,$00,$00,$00,$00
    EQUB $04,$03,$02,$01,$01,$02,$03,$04,$00,$00,$00,$00,$00,$00,$00,$00
    EQUB $03,$02,$01,$00,$00,$01,$02,$03,$00,$00,$00,$00,$00,$00,$00,$00
    EQUB $03,$02,$01,$00,$00,$01,$02,$03,$00,$00,$00,$00,$00,$00,$00,$00
    EQUB $04,$03,$02,$01,$01,$02,$03,$04,$00,$00,$00,$00,$00,$00,$00,$00
    EQUB $05,$04,$03,$02,$02,$03,$04,$05,$00,$00,$00,$00,$00,$00,$00,$00
    EQUB $06,$05,$04,$03,$03,$04,$05,$06,$00,$00,$00,$00,$00,$00,$00,$00
; manhattan distance, index = a-b+$77
.MDIST
    EQUB $0E,$0D,$0C,$0B,$0A,$09,$08,$07,$08,$09,$0A,$0B,$0C,$0D,$0E,$00
    EQUB $0D,$0C,$0B,$0A,$09,$08,$07,$06,$07,$08,$09,$0A,$0B,$0C,$0D,$00
    EQUB $0C,$0B,$0A,$09,$08,$07,$06,$05,$06,$07,$08,$09,$0A,$0B,$0C,$00
    EQUB $0B,$0A,$09,$08,$07,$06,$05,$04,$05,$06,$07,$08,$09,$0A,$0B,$00
    EQUB $0A,$09,$08,$07,$06,$05,$04,$03,$04,$05,$06,$07,$08,$09,$0A,$00
    EQUB $09,$08,$07,$06,$05,$04,$03,$02,$03,$04,$05,$06,$07,$08,$09,$00
    EQUB $08,$07,$06,$05,$04,$03,$02,$01,$02,$03,$04,$05,$06,$07,$08,$00
    EQUB $07,$06,$05,$04,$03,$02,$01,$00,$01,$02,$03,$04,$05,$06,$07,$00
    EQUB $08,$07,$06,$05,$04,$03,$02,$01,$02,$03,$04,$05,$06,$07,$08,$00
    EQUB $09,$08,$07,$06,$05,$04,$03,$02,$03,$04,$05,$06,$07,$08,$09,$00
    EQUB $0A,$09,$08,$07,$06,$05,$04,$03,$04,$05,$06,$07,$08,$09,$0A,$00
    EQUB $0B,$0A,$09,$08,$07,$06,$05,$04,$05,$06,$07,$08,$09,$0A,$0B,$00
    EQUB $0C,$0B,$0A,$09,$08,$07,$06,$05,$06,$07,$08,$09,$0A,$0B,$0C,$00
    EQUB $0D,$0C,$0B,$0A,$09,$08,$07,$06,$07,$08,$09,$0A,$0B,$0C,$0D,$00
    EQUB $0E,$0D,$0C,$0B,$0A,$09,$08,$07,$08,$09,$0A,$0B,$0C,$0D,$0E
; random numbers for the position hash
.RT1
    EQUB $16,$05,$98,$03,$35,$19,$C4,$0B,$5A,$3E,$12,$87,$8E,$46,$87,$BD
    EQUB $AB,$71,$89,$B4,$A9,$07,$4F,$1F,$62,$5E,$BF,$A6,$AE,$AA,$DE,$1C
    EQUB $E9,$1C,$CA,$DC,$08,$03,$D1,$A9,$FC,$55,$16,$AE,$42,$10,$67,$44
    EQUB $A9,$2C,$6C,$80,$C7,$59,$2A,$CE,$25,$C6,$31,$AD,$90,$37,$F2,$11
    EQUB $50,$DA,$F7,$EF,$AA,$64,$F1,$34,$F9,$9D,$37,$9C,$1B,$65,$B0,$4C
    EQUB $AD,$DF,$D8,$6E,$66,$C1,$2A,$A0,$26,$F1,$75,$99,$6F,$71,$93,$0B
    EQUB $AD,$D7,$D0,$C9,$F4,$85,$D9,$11,$D0,$C2,$07,$94,$15,$54,$0C,$9E
    EQUB $B4,$C2,$EF,$42,$1B,$86,$8A,$71,$0D,$DC,$22,$7C,$89,$B6,$9F,$02
    EQUB $65,$23,$63,$2F,$2C,$14,$12,$C4,$15,$58,$78,$AD,$AE,$90,$62,$2D
    EQUB $32,$D9,$9A,$68,$FA,$02,$3D,$F9,$F3,$B0,$67,$37,$86,$C1,$36,$F9
    EQUB $77,$E4,$A9,$06,$D5,$67,$27,$AD,$2D,$B3,$FB,$0D,$F1,$46,$B6,$4A
    EQUB $2B,$32,$95,$E1,$6C,$3C,$AA,$E6,$ED,$0B,$BB,$B9,$15,$81,$BE,$0C
    EQUB $86,$E3,$0C,$F6,$C7,$DB,$68,$B5,$1B,$FD,$62,$C7,$F8,$7E,$11,$00
    EQUB $37,$BC,$48,$51,$63,$9B,$C0,$F4,$CE,$16,$59,$93,$33,$FC,$5F,$3A
    EQUB $87,$6B,$CE,$1E,$A0,$59,$24,$2F,$D2,$A5,$AA,$FC,$3D,$92,$C2,$FF
    EQUB $E4,$16,$5E,$52,$E2,$11,$A3,$BA,$A6,$93,$D2,$F3,$7D,$00,$3A,$5B
.RT2
    EQUB $5A,$3B,$38,$25,$9D,$B4,$39,$A3,$32,$E7,$EF,$40,$8D,$D6,$25,$40
    EQUB $3C,$D6,$A3,$CC,$7A,$00,$44,$6A,$41,$49,$4B,$E2,$22,$F9,$E5,$C5
    EQUB $32,$A7,$48,$A6,$39,$06,$5D,$D1,$EB,$0F,$67,$F1,$D5,$0C,$38,$FF
    EQUB $05,$DB,$D5,$13,$59,$1B,$AC,$DF,$B4,$9B,$F7,$D6,$D6,$22,$26,$F0
    EQUB $0A,$66,$75,$20,$7B,$D5,$6D,$ED,$56,$3E,$BA,$89,$AE,$0E,$64,$3B
    EQUB $42,$BF,$DE,$9B,$ED,$84,$EE,$EC,$FA,$B0,$20,$0F,$55,$45,$6E,$5C
    EQUB $01,$50,$B0,$39,$A5,$A6,$A5,$6B,$3B,$7C,$01,$DB,$79,$33,$44,$BF
    EQUB $4E,$E6,$C9,$FF,$4C,$F9,$1E,$8A,$35,$6D,$F7,$30,$86,$43,$79,$70
    EQUB $13,$BC,$79,$EE,$FB,$EC,$73,$0A,$69,$C6,$EC,$71,$86,$EE,$BF,$19
    EQUB $BE,$06,$9F,$C6,$B9,$0F,$E8,$6E,$81,$EB,$D8,$7D,$2F,$D0,$F6,$E3
    EQUB $0C,$CC,$E6,$FA,$36,$3C,$6C,$15,$37,$48,$89,$31,$A7,$03,$D3,$38
    EQUB $BC,$43,$FB,$D9,$0D,$36,$C5,$3C,$36,$14,$13,$64,$63,$87,$63,$E4
    EQUB $13,$C2,$0E,$28,$16,$07,$3C,$83,$AA,$B3,$2D,$7D,$25,$85,$F7,$81
    EQUB $10,$CF,$7A,$72,$29,$85,$91,$08,$30,$93,$F6,$10,$16,$A9,$C3,$85
    EQUB $CD,$72,$A6,$56,$65,$65,$AB,$9A,$A0,$A9,$33,$E2,$55,$E8,$89,$F1
    EQUB $DA,$EE,$56,$79,$ED,$08,$38,$1F,$5C,$3A,$4B,$1A,$B4,$F7,$16,$C9
; per-ply move list pointers (from / to / score arrays)
.mlf_lo
    EQUB $00,$F0,$E0,$D0,$C0,$B0,$A0,$90,$80,$70,$60,$50,$40,$30,$20,$10
    EQUB $00,$F0,$E0,$D0,$C0,$B0,$A0,$90,$80,$70
.mlf_hi
    EQUB $76,$76,$77,$78,$79,$7A,$7B,$7C,$7D,$7E,$7F,$80,$81,$82,$83,$84
    EQUB $85,$85,$86,$87,$88,$89,$8A,$8B,$8C,$8D
.mlt_lo
    EQUB $50,$40,$30,$20,$10,$00,$F0,$E0,$D0,$C0,$B0,$A0,$90,$80,$70,$60
    EQUB $50,$40,$30,$20,$10,$00,$F0,$E0,$D0,$C0
.mlt_hi
    EQUB $76,$77,$78,$79,$7A,$7B,$7B,$7C,$7D,$7E,$7F,$80,$81,$82,$83,$84
    EQUB $85,$86,$87,$88,$89,$8A,$8A,$8B,$8C,$8D
.mls_lo
    EQUB $A0,$90,$80,$70,$60,$50,$40,$30,$20,$10,$00,$F0,$E0,$D0,$C0,$B0
    EQUB $A0,$90,$80,$70,$60,$50,$40,$30,$20,$10
.mls_hi
    EQUB $76,$77,$78,$79,$7A,$7B,$7C,$7D,$7E,$7F,$80,$80,$81,$82,$83,$84
    EQUB $85,$86,$87,$88,$89,$8A,$8B,$8C,$8D,$8E
; piece-square tables (rank 1 first), 64 bytes each, page aligned
ALIGN 256
.PST
    EQUB $00,$00,$00,$00,$00,$00,$00,$00
    EQUB $05,$0A,$0A,$EC,$EC,$0A,$0A,$05
    EQUB $05,$FB,$F6,$00,$00,$F6,$FB,$05
    EQUB $00,$00,$00,$14,$14,$00,$00,$00
    EQUB $05,$05,$0A,$19,$19,$0A,$05,$05
    EQUB $0A,$0A,$14,$1E,$1E,$14,$0A,$0A
    EQUB $32,$32,$32,$32,$32,$32,$32,$32
    EQUB $00,$00,$00,$00,$00,$00,$00,$00
    EQUB $CE,$D8,$E2,$E2,$E2,$E2,$D8,$CE
    EQUB $D8,$EC,$00,$05,$05,$00,$EC,$D8
    EQUB $E2,$05,$0A,$0F,$0F,$0A,$05,$E2
    EQUB $E2,$00,$0F,$14,$14,$0F,$00,$E2
    EQUB $E2,$05,$0F,$14,$14,$0F,$05,$E2
    EQUB $E2,$00,$0A,$0F,$0F,$0A,$00,$E2
    EQUB $D8,$EC,$00,$00,$00,$00,$EC,$D8
    EQUB $CE,$D8,$E2,$E2,$E2,$E2,$D8,$CE
    EQUB $EC,$F6,$F6,$F6,$F6,$F6,$F6,$EC
    EQUB $F6,$05,$00,$00,$00,$00,$05,$F6
    EQUB $F6,$0A,$0A,$0A,$0A,$0A,$0A,$F6
    EQUB $F6,$00,$0A,$0A,$0A,$0A,$00,$F6
    EQUB $F6,$05,$05,$0A,$0A,$05,$05,$F6
    EQUB $F6,$00,$05,$0A,$0A,$05,$00,$F6
    EQUB $F6,$00,$00,$00,$00,$00,$00,$F6
    EQUB $EC,$F6,$F6,$F6,$F6,$F6,$F6,$EC
    EQUB $00,$00,$00,$05,$05,$00,$00,$00
    EQUB $FB,$00,$00,$00,$00,$00,$00,$FB
    EQUB $FB,$00,$00,$00,$00,$00,$00,$FB
    EQUB $FB,$00,$00,$00,$00,$00,$00,$FB
    EQUB $FB,$00,$00,$00,$00,$00,$00,$FB
    EQUB $FB,$00,$00,$00,$00,$00,$00,$FB
    EQUB $05,$0A,$0A,$0A,$0A,$0A,$0A,$05
    EQUB $00,$00,$00,$00,$00,$00,$00,$00
    EQUB $EC,$F6,$F6,$FB,$FB,$F6,$F6,$EC
    EQUB $F6,$00,$05,$00,$00,$00,$00,$F6
    EQUB $F6,$05,$05,$05,$05,$05,$00,$F6
    EQUB $00,$00,$05,$05,$05,$05,$00,$FB
    EQUB $FB,$00,$05,$05,$05,$05,$00,$FB
    EQUB $F6,$00,$05,$05,$05,$05,$00,$F6
    EQUB $F6,$00,$00,$00,$00,$00,$00,$F6
    EQUB $EC,$F6,$F6,$FB,$FB,$F6,$F6,$EC
    EQUB $14,$1E,$0A,$00,$00,$0A,$1E,$14
    EQUB $14,$14,$00,$00,$00,$00,$14,$14
    EQUB $F6,$EC,$EC,$EC,$EC,$EC,$EC,$F6
    EQUB $EC,$E2,$E2,$D8,$D8,$E2,$E2,$EC
    EQUB $E2,$D8,$D8,$CE,$CE,$D8,$D8,$E2
    EQUB $E2,$D8,$D8,$CE,$CE,$D8,$D8,$E2
    EQUB $E2,$D8,$D8,$CE,$CE,$D8,$D8,$E2
    EQUB $E2,$D8,$D8,$CE,$CE,$D8,$D8,$E2
    EQUB $CE,$E2,$E2,$E2,$E2,$E2,$E2,$CE
    EQUB $E2,$E2,$00,$00,$00,$00,$E2,$E2
    EQUB $E2,$F6,$14,$1E,$1E,$14,$F6,$E2
    EQUB $E2,$F6,$1E,$28,$28,$1E,$F6,$E2
    EQUB $E2,$F6,$1E,$28,$28,$1E,$F6,$E2
    EQUB $E2,$F6,$14,$1E,$1E,$14,$F6,$E2
    EQUB $E2,$EC,$F6,$00,$00,$F6,$EC,$E2
    EQUB $CE,$D8,$E2,$EC,$EC,$E2,$D8,$CE
.mat_lo
    EQUB $00,$64,$40,$4A,$F4,$84,$00,$00
.mat_hi
    EQUB $00,$00,$01,$01,$01,$03,$00,$00
.vtab_lo
    EQUB $00,$80,$00,$80,$00,$80,$00,$80,$00,$80,$00,$80,$00,$80,$00,$80
.vtab_hi
    EQUB $62,$62,$63,$63,$64,$64,$65,$65,$66,$66,$67,$67,$68,$68,$69,$69
.rowlo
    EQUB $00,$28,$50,$78,$A0,$C8,$F0,$18,$40,$68,$90,$B8,$E0,$08,$30,$58
    EQUB $80,$A8,$D0,$F8,$20,$48,$70,$98,$C0
.rowhi
    EQUB $04,$04,$04,$04,$04,$04,$04,$05,$05,$05,$05,$05,$05,$06,$06,$06
    EQUB $06,$06,$06,$06,$07,$07,$07,$07,$07

; ============================================================================
;  Messages, English and Dutch (generated)
; ============================================================================
.msg_title_en
    EQUB C_CYAN : EQUS "ACORN SYSTEM 5 CHESS" : EQUB 0
.msg_lvlabel_en
    EQUB C_YELLOW : EQUS "Level" : EQUB 0
.msg_s_lang_en
    EQUB C_WHITE : EQUS "1  Language/Taal  : " : EQUB 0
.msg_s_level_en
    EQUB C_WHITE : EQUS "2  Level          : " : EQUB 0
.msg_s_side_en
    EQUB C_WHITE : EQUS "3  You play       : " : EQUB 0
.msg_s_sound_en
    EQUB C_WHITE : EQUS "4  Sound          : " : EQUB 0
.msg_v_lang_en
    EQUB C_GREEN : EQUS "English" : EQUB 0
.msg_v_white_en
    EQUB C_GREEN : EQUS "White" : EQUB 0
.msg_v_black_en
    EQUB C_GREEN : EQUS "Black" : EQUB 0
.msg_v_on_en
    EQUB C_GREEN : EQUS "On" : EQUB 0
.msg_v_off_en
    EQUB C_GREEN : EQUS "Off" : EQUB 0
.msg_s_start_en
    EQUB C_YELLOW : EQUS "Press RETURN to start" : EQUB 0
.msg_s_quit_en
    EQUB C_CYAN : EQUS "Q = quit" : EQUB 0
.msg_s_help1_en
    EQUB C_CYAN : EQUS "Move: type e.g. e2e4 + RETURN" : EQUB 0
.msg_s_help2_en
    EQUB C_CYAN : EQUS "Promote: e7e8q  (q r b n)" : EQUB 0
.msg_wtm_en
    EQUB C_WHITE : EQUS "White to move" : EQUB 0
.msg_btm_en
    EQUB C_YELLOW : EQUS "Black to move" : EQUB 0
.msg_check_en
    EQUB C_RED : EQUS "Check!" : EQUB 0
.msg_yourmv_en
    EQUB C_GREEN : EQUS "Your move: " : EQUB 0
.msg_think_en
    EQUB C_MAGENTA : EQUS "Thinking... " : EQUB 0
.msg_iplay_en
    EQUB C_MAGENTA : EQUS "I play: " : EQUB 0
.msg_last_en
    EQUB C_CYAN : EQUS "You played: " : EQUB 0
.msg_illegal_en
    EQUB C_RED : EQUS "Illegal move" : EQUB 0
.msg_mateu_en
    EQUB C_GREEN : EQUS "Checkmate - you win!" : EQUB 0
.msg_matei_en
    EQUB C_RED : EQUS "Checkmate - I win!" : EQUB 0
.msg_stale_en
    EQUB C_YELLOW : EQUS "Stalemate - draw" : EQUB 0
.msg_r50_en
    EQUB C_YELLOW : EQUS "Draw: 50-move rule" : EQUB 0
.msg_rmat_en
    EQUB C_YELLOW : EQUS "Draw: not enough material" : EQUB 0
.msg_rrep_en
    EQUB C_YELLOW : EQUS "Draw: repetition" : EQUB 0
.msg_rlim_en
    EQUB C_YELLOW : EQUS "Draw: move limit" : EQUB 0
.msg_over_en
    EQUB C_CYAN : EQUS "N = new game   Q = quit" : EQUB 0
.msg_newq_en
    EQUB C_YELLOW : EQUS "New game? (Y/N)" : EQUB 0
.msg_quitq_en
    EQUB C_YELLOW : EQUS "Quit? (Y/N)" : EQUB 0
.msg_lvlq_en
    EQUB C_YELLOW : EQUS "Level 1-6 ?" : EQUB 0
.msg_hint_en
    EQUB C_GREEN : EQUS "Hint: " : EQUB 0
.msg_noundo_en
    EQUB C_RED : EQUS "Nothing to undo" : EQUB 0
.msg_helpa_en
    EQUB C_CYAN : EQUS "N new  U undo  ? hint  L level" : EQUB 0
.msg_helpb_en
    EQUB C_CYAN : EQUS "T lang  S sound  Q quit" : EQUB 0
.msg_stopk_en
    EQUB C_GREEN : EQUS "Press any key to move now" : EQUB 0
.msg_depth_en
    EQUB C_MAGENTA : EQUS "depth " : EQUB 0
.msg_secs_en
    EQUB C_MAGENTA : EQUS " s" : EQUB 0
.msg_title_nl
    EQUB C_CYAN : EQUS "ACORN SYSTEM 5 SCHAAK" : EQUB 0
.msg_lvlabel_nl
    EQUB C_YELLOW : EQUS "Niveau" : EQUB 0
.msg_s_lang_nl
    EQUB C_WHITE : EQUS "1  Language/Taal  : " : EQUB 0
.msg_s_level_nl
    EQUB C_WHITE : EQUS "2  Niveau         : " : EQUB 0
.msg_s_side_nl
    EQUB C_WHITE : EQUS "3  Jij speelt     : " : EQUB 0
.msg_s_sound_nl
    EQUB C_WHITE : EQUS "4  Geluid         : " : EQUB 0
.msg_v_lang_nl
    EQUB C_GREEN : EQUS "Nederlands" : EQUB 0
.msg_v_white_nl
    EQUB C_GREEN : EQUS "Wit" : EQUB 0
.msg_v_black_nl
    EQUB C_GREEN : EQUS "Zwart" : EQUB 0
.msg_v_on_nl
    EQUB C_GREEN : EQUS "Aan" : EQUB 0
.msg_v_off_nl
    EQUB C_GREEN : EQUS "Uit" : EQUB 0
.msg_s_start_nl
    EQUB C_YELLOW : EQUS "Druk op RETURN om te starten" : EQUB 0
.msg_s_quit_nl
    EQUB C_CYAN : EQUS "Q = stoppen" : EQUB 0
.msg_s_help1_nl
    EQUB C_CYAN : EQUS "Zet: typ bv. e2e4 + RETURN" : EQUB 0
.msg_s_help2_nl
    EQUB C_CYAN : EQUS "Promotie: e7e8d (d t l p)" : EQUB 0
.msg_wtm_nl
    EQUB C_WHITE : EQUS "Wit is aan zet" : EQUB 0
.msg_btm_nl
    EQUB C_YELLOW : EQUS "Zwart is aan zet" : EQUB 0
.msg_check_nl
    EQUB C_RED : EQUS "Schaak!" : EQUB 0
.msg_yourmv_nl
    EQUB C_GREEN : EQUS "Jouw zet: " : EQUB 0
.msg_think_nl
    EQUB C_MAGENTA : EQUS "Ik denk na... " : EQUB 0
.msg_iplay_nl
    EQUB C_MAGENTA : EQUS "Ik speel: " : EQUB 0
.msg_last_nl
    EQUB C_CYAN : EQUS "Jij speelde: " : EQUB 0
.msg_illegal_nl
    EQUB C_RED : EQUS "Ongeldige zet" : EQUB 0
.msg_mateu_nl
    EQUB C_GREEN : EQUS "Schaakmat - jij wint!" : EQUB 0
.msg_matei_nl
    EQUB C_RED : EQUS "Schaakmat - ik win!" : EQUB 0
.msg_stale_nl
    EQUB C_YELLOW : EQUS "Pat - remise" : EQUB 0
.msg_r50_nl
    EQUB C_YELLOW : EQUS "Remise: 50-zettenregel" : EQUB 0
.msg_rmat_nl
    EQUB C_YELLOW : EQUS "Remise: te weinig materiaal" : EQUB 0
.msg_rrep_nl
    EQUB C_YELLOW : EQUS "Remise: herhaling" : EQUB 0
.msg_rlim_nl
    EQUB C_YELLOW : EQUS "Remise: zettenlimiet" : EQUB 0
.msg_over_nl
    EQUB C_CYAN : EQUS "N = nieuw spel   Q = stoppen" : EQUB 0
.msg_newq_nl
    EQUB C_YELLOW : EQUS "Nieuw spel? (J/N)" : EQUB 0
.msg_quitq_nl
    EQUB C_YELLOW : EQUS "Stoppen? (J/N)" : EQUB 0
.msg_lvlq_nl
    EQUB C_YELLOW : EQUS "Niveau 1-6 ?" : EQUB 0
.msg_hint_nl
    EQUB C_GREEN : EQUS "Tip: " : EQUB 0
.msg_noundo_nl
    EQUB C_RED : EQUS "Niets terug te nemen" : EQUB 0
.msg_helpa_nl
    EQUB C_CYAN : EQUS "N nieuw  Z terug  ? tip  L niveau" : EQUB 0
.msg_helpb_nl
    EQUB C_CYAN : EQUS "T taal  S geluid  Q stoppen" : EQUB 0
.msg_stopk_nl
    EQUB C_GREEN : EQUS "Druk op een toets om nu te zetten" : EQUB 0
.msg_depth_nl
    EQUB C_MAGENTA : EQUS "diepte " : EQUB 0
.msg_secs_nl
    EQUB C_MAGENTA : EQUS " s" : EQUB 0
.msg_lo
    EQUB <msg_title_en,<msg_lvlabel_en,<msg_s_lang_en,<msg_s_level_en,<msg_s_side_en,<msg_s_sound_en,<msg_v_lang_en,<msg_v_white_en,<msg_v_black_en,<msg_v_on_en,<msg_v_off_en,<msg_s_start_en,<msg_s_quit_en,<msg_s_help1_en,<msg_s_help2_en,<msg_wtm_en,<msg_btm_en,<msg_check_en,<msg_yourmv_en,<msg_think_en,<msg_iplay_en,<msg_last_en,<msg_illegal_en,<msg_mateu_en,<msg_matei_en,<msg_stale_en,<msg_r50_en,<msg_rmat_en,<msg_rrep_en,<msg_rlim_en,<msg_over_en,<msg_newq_en,<msg_quitq_en,<msg_lvlq_en,<msg_hint_en,<msg_noundo_en,<msg_helpa_en,<msg_helpb_en,<msg_stopk_en,<msg_depth_en,<msg_secs_en
    EQUB <msg_title_nl,<msg_lvlabel_nl,<msg_s_lang_nl,<msg_s_level_nl,<msg_s_side_nl,<msg_s_sound_nl,<msg_v_lang_nl,<msg_v_white_nl,<msg_v_black_nl,<msg_v_on_nl,<msg_v_off_nl,<msg_s_start_nl,<msg_s_quit_nl,<msg_s_help1_nl,<msg_s_help2_nl,<msg_wtm_nl,<msg_btm_nl,<msg_check_nl,<msg_yourmv_nl,<msg_think_nl,<msg_iplay_nl,<msg_last_nl,<msg_illegal_nl,<msg_mateu_nl,<msg_matei_nl,<msg_stale_nl,<msg_r50_nl,<msg_rmat_nl,<msg_rrep_nl,<msg_rlim_nl,<msg_over_nl,<msg_newq_nl,<msg_quitq_nl,<msg_lvlq_nl,<msg_hint_nl,<msg_noundo_nl,<msg_helpa_nl,<msg_helpb_nl,<msg_stopk_nl,<msg_depth_nl,<msg_secs_nl
.msg_hi
    EQUB >msg_title_en,>msg_lvlabel_en,>msg_s_lang_en,>msg_s_level_en,>msg_s_side_en,>msg_s_sound_en,>msg_v_lang_en,>msg_v_white_en,>msg_v_black_en,>msg_v_on_en,>msg_v_off_en,>msg_s_start_en,>msg_s_quit_en,>msg_s_help1_en,>msg_s_help2_en,>msg_wtm_en,>msg_btm_en,>msg_check_en,>msg_yourmv_en,>msg_think_en,>msg_iplay_en,>msg_last_en,>msg_illegal_en,>msg_mateu_en,>msg_matei_en,>msg_stale_en,>msg_r50_en,>msg_rmat_en,>msg_rrep_en,>msg_rlim_en,>msg_over_en,>msg_newq_en,>msg_quitq_en,>msg_lvlq_en,>msg_hint_en,>msg_noundo_en,>msg_helpa_en,>msg_helpb_en,>msg_stopk_en,>msg_depth_en,>msg_secs_en
    EQUB >msg_title_nl,>msg_lvlabel_nl,>msg_s_lang_nl,>msg_s_level_nl,>msg_s_side_nl,>msg_s_sound_nl,>msg_v_lang_nl,>msg_v_white_nl,>msg_v_black_nl,>msg_v_on_nl,>msg_v_off_nl,>msg_s_start_nl,>msg_s_quit_nl,>msg_s_help1_nl,>msg_s_help2_nl,>msg_wtm_nl,>msg_btm_nl,>msg_check_nl,>msg_yourmv_nl,>msg_think_nl,>msg_iplay_nl,>msg_last_nl,>msg_illegal_nl,>msg_mateu_nl,>msg_matei_nl,>msg_stale_nl,>msg_r50_nl,>msg_rmat_nl,>msg_rrep_nl,>msg_rlim_nl,>msg_over_nl,>msg_newq_nl,>msg_quitq_nl,>msg_lvlq_nl,>msg_hint_nl,>msg_noundo_nl,>msg_helpa_nl,>msg_helpb_nl,>msg_stopk_nl,>msg_depth_nl,>msg_secs_nl

; ============================================================================
;  Opening book: 20 lines of 16 plies, from/to squares in 0x88 format, $FF = end
; ============================================================================
.book_data
    EQUB $14,$34,$64,$44,$06,$25,$71,$52,$05,$41,$60,$50,$41,$30,$76,$55
    EQUB $04,$06,$75,$64,$05,$04,$61,$41,$30,$21,$63,$53,$12,$22,$74,$76
    EQUB $14,$34,$64,$44,$06,$25,$71,$52,$05,$32,$75,$42,$12,$22,$76,$55
    EQUB $13,$23,$63,$53,$04,$06,$74,$76,$05,$04,$60,$50,$32,$21,$42,$60
    EQUB $14,$34,$64,$44,$06,$25,$71,$52,$13,$33,$44,$33,$25,$33,$76,$55
    EQUB $01,$22,$75,$31,$33,$52,$61,$52,$05,$23,$63,$43,$34,$43,$52,$43
    EQUB $14,$34,$64,$44,$06,$25,$76,$55,$25,$44,$63,$53,$44,$25,$55,$34
    EQUB $13,$33,$53,$43,$05,$23,$71,$52,$04,$06,$75,$64,$12,$32,$52,$31
    EQUB $14,$34,$62,$42,$06,$25,$63,$53,$13,$33,$42,$33,$25,$33,$76,$55
    EQUB $01,$22,$60,$50,$02,$24,$64,$44,$33,$21,$72,$54,$15,$25,$75,$64
    EQUB $14,$34,$62,$42,$06,$25,$71,$52,$13,$33,$42,$33,$25,$33,$66,$56
    EQUB $01,$22,$75,$66,$02,$24,$76,$55,$05,$32,$74,$76,$32,$21,$63,$53
    EQUB $14,$34,$64,$54,$13,$33,$63,$43,$01,$22,$76,$55,$02,$46,$75,$64
    EQUB $34,$44,$55,$63,$46,$64,$73,$64,$15,$35,$74,$76,$06,$25,$62,$42
    EQUB $14,$34,$62,$52,$13,$33,$63,$43,$01,$22,$43,$34,$22,$34,$72,$45
    EQUB $34,$26,$45,$56,$17,$37,$67,$57,$06,$25,$71,$63,$37,$47,$56,$67
    EQUB $13,$33,$63,$43,$12,$32,$64,$54,$01,$22,$76,$55,$02,$46,$75,$64
    EQUB $14,$24,$74,$76,$06,$25,$67,$57,$46,$37,$61,$51,$32,$43,$54,$43
    EQUB $13,$33,$63,$43,$12,$32,$62,$52,$06,$25,$76,$55,$01,$22,$43,$32
    EQUB $10,$30,$72,$45,$14,$24,$64,$54,$05,$32,$75,$31,$04,$06,$71,$63
    EQUB $13,$33,$76,$55,$12,$32,$64,$54,$01,$22,$75,$31,$14,$24,$74,$76
    EQUB $05,$23,$63,$43,$06,$25,$62,$42,$04,$06,$71,$52,$10,$20,$31,$22
    EQUB $13,$33,$76,$55,$12,$32,$66,$56,$01,$22,$75,$66,$14,$34,$63,$53
    EQUB $06,$25,$74,$76,$05,$14,$64,$44,$04,$06,$71,$52,$33,$43,$52,$64
    EQUB $06,$25,$63,$43,$16,$26,$76,$55,$05,$16,$64,$54,$04,$06,$75,$64
    EQUB $13,$23,$74,$76,$01,$13,$62,$42,$14,$34,$71,$52,$05,$04,$61,$41
    EQUB $12,$32,$64,$44,$01,$22,$76,$55,$06,$25,$71,$52,$16,$26,$63,$43
    EQUB $32,$43,$55,$43,$05,$16,$43,$51,$04,$06,$75,$64,$13,$23,$74,$76
    EQUB $14,$34,$64,$44,$06,$25,$71,$52,$05,$41,$76,$55,$04,$06,$55,$34
    EQUB $13,$33,$34,$53,$41,$52,$63,$52,$33,$44,$53,$45,$03,$73,$74,$73
    EQUB $13,$33,$63,$43,$06,$25,$76,$55,$02,$35,$64,$54,$14,$24,$75,$53
    EQUB $35,$26,$74,$76,$01,$13,$62,$42,$12,$22,$71,$52,$05,$23,$61,$51
    EQUB $14,$34,$63,$43,$34,$43,$73,$43,$01,$22,$43,$40,$13,$33,$76,$55
    EQUB $06,$25,$62,$52,$05,$32,$72,$45,$02,$13,$64,$54,$22,$43,$40,$73
    EQUB $14,$34,$63,$53,$13,$33,$76,$55,$01,$22,$66,$56,$15,$35,$75,$66
    EQUB $06,$25,$74,$76,$05,$23,$71,$50,$04,$06,$62,$42,$33,$43,$72,$36
    EQUB $14,$34,$64,$44,$06,$25,$71,$52,$05,$41,$60,$50,$41,$30,$76,$55
    EQUB $04,$06,$55,$34,$13,$33,$61,$41,$30,$21,$63,$43,$33,$44,$72,$54
    EQUB $14,$34,$64,$44,$01,$22,$76,$55,$15,$35,$63,$43,$35,$44,$55,$34
    EQUB $06,$25,$75,$64,$13,$33,$74,$76,$05,$23,$65,$45,$44,$55,$64,$55

.end
PRINT "CHESS code ends at", ~P%
SAVE "CHESS", start, end, start
