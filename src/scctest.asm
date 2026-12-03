; ===========================================================================
;  SCCTEST.BIN  -  SCC カートリッジ検出 & テスト演奏
;  Disk BASIC から  CLEAR 200,&HC000 : BLOAD"SCCTEST.BIN",R  で起動
;  アセンブラ: sjasmplus
; ===========================================================================
        include "msx.inc"

        org     0C000h - 7
        output  "build/SCCTEST.BIN"
        db      0FEh            ; BLOAD ヘッダ
        dw      prog_start
        dw      prog_end - 1
        dw      main

prog_start:
main:
        ld      (save_sp),sp
        ld      sp,stack_top    ; BASIC のスタックはページ2なので自前で持つ

        ld      hl,msg_title
        call    puts
        call    scc_detect
        jr      nc,.found
        ld      hl,msg_notfound
        call    puts
        jp      exit

.found:
        ld      hl,msg_slot
        call    puts
        ld      a,(scc_slot)
        call    print_slot
        call    crlf
        call    print_type
        ld      hl,msg_play
        call    puts

        call    scc_select
        ; 波形設定
        xor     a
        ld      hl,wave_square
        call    scc_set_wave
        ld      a,1
        ld      hl,wave_sine
        call    scc_set_wave
        ld      a,2
        ld      hl,wave_saw
        call    scc_set_wave
        ; シーケンサ初期化
        ld      ix,ch_work
        ld      hl,song_ch1
        ld      c,0
        call    seq_init
        ld      ix,ch_work+8
        ld      hl,song_ch2
        ld      c,1
        call    seq_init
        ld      ix,ch_work+16
        ld      hl,song_ch3
        ld      c,2
        call    seq_init
        ld      a,07h           ; ch1-3 ON
        ld      (SCC_ENABLE),a

.loop:
        ei
        halt                    ; VSYNC 待ち
        ld      ix,ch_work
        call    seq_tick
        ld      ix,ch_work+8
        call    seq_tick
        ld      ix,ch_work+16
        call    seq_tick
        call    CHSNS
        jr      z,.loop

        call    scc_release
        call    KILBUF
exit:
        ei
        ld      sp,(save_sp)
        ret

; ---------------------------------------------------------------------------
; シーケンサ
;  データ: note,length(フレーム) の繰り返し
;    note = 0..59 (C2..B6), 0FFh = 休符, 0FEh = 先頭へループ
;  ワーク (8byte): +0/1 ptr, +2/3 先頭, +4 残りフレーム, +5 音量,
;                  +6 ch番号, +7 エンベロープカウンタ
; ---------------------------------------------------------------------------
seq_init:
        ld      (ix+0),l
        ld      (ix+1),h
        ld      (ix+2),l
        ld      (ix+3),h
        ld      (ix+4),1
        ld      (ix+5),0
        ld      (ix+6),c
        ld      (ix+7),0
        ret

seq_tick:
        dec     (ix+4)
        jr      nz,.env
        ld      l,(ix+0)
        ld      h,(ix+1)
        ld      a,(hl)
        cp      0FEh
        jr      nz,.noloop
        ld      l,(ix+2)
        ld      h,(ix+3)
        ld      a,(hl)
.noloop:
        inc     hl
        ld      b,(hl)
        inc     hl
        ld      (ix+0),l
        ld      (ix+1),h
        ld      (ix+4),b
        cp      0FFh
        jr      z,.rest
        add     a,a
        ld      e,a
        ld      d,0
        ld      hl,note_table
        add     hl,de
        ld      e,(hl)
        inc     hl
        ld      d,(hl)
        ld      a,(ix+6)
        add     a,a
        add     a,SCC_FREQ & 0FFh
        ld      l,a
        ld      h,SCC_FREQ >> 8
        ld      (hl),e
        inc     hl
        ld      (hl),d
        ld      (ix+5),15
        ld      (ix+7),0
        jr      .setvol
.rest:
        ld      (ix+5),0
        jr      .setvol
.env:                           ; 6フレームごとに音量 -1 (9 まで)
        ld      a,(ix+5)
        cp      10
        ret     c
        inc     (ix+7)
        ld      a,(ix+7)
        cp      6
        ret     c
        ld      (ix+7),0
        dec     (ix+5)
.setvol:
        ld      a,(ix+6)
        add     a,SCC_VOL & 0FFh
        ld      l,a
        ld      h,SCC_VOL >> 8
        ld      a,(ix+5)
        ld      (hl),a
        ret

; ---------------------------------------------------------------------------
; 表示
; ---------------------------------------------------------------------------
puts:   ld      a,(hl)
        or      a
        ret     z
        call    CHPUT
        inc     hl
        jr      puts

crlf:   ld      hl,msg_crlf
        jr      puts

; A=スロットID -> "1" や "3-2" を表示
print_slot:
        push    af
        and     3
        add     a,'0'
        call    CHPUT
        pop     af
        bit     7,a
        ret     z
        push    af
        ld      a,'-'
        call    CHPUT
        pop     af
        rrca
        rrca
        and     3
        add     a,'0'
        jp      CHPUT

print_type:
        ld      a,(scc_type)
        bit     1,a
        jr      nz,.scci
        ld      hl,msg_t_scc
        jr      puts
.scci:  and     SCCT_RAMLO|SCCT_RAMHI
        ld      hl,msg_t_noram
        jr      z,puts
        ld      hl,msg_t_snatcher
        cp      SCCT_RAMLO
        jr      z,puts
        ld      hl,msg_t_sdsnatcher
        cp      SCCT_RAMHI
        jr      z,puts
        ld      hl,msg_t_128k
        jr      puts

msg_title:      db 12, "SCC CARTRIDGE TEST", 13, 10, 13, 10, 0
msg_notfound:   db "SCC not found.", 13, 10, 0
msg_slot:       db "Slot : ", 0
msg_t_scc:      db "Type : SCC (game cartridge)", 13, 10, 0
msg_t_noram:    db "Type : SCC-I (no RAM)", 13, 10, 0
msg_t_snatcher: db "Type : SCC-I + RAM blk 0-7", 13, 10
                db "       (SNATCHER cartridge)", 13, 10, 0
msg_t_sdsnatcher:
                db "Type : SCC-I + RAM blk 8-15", 13, 10
                db "       (SD SNATCHER cartridge)", 13, 10, 0
msg_t_128k:     db "Type : SCC-I + RAM 128KB", 13, 10, 0
msg_play:       db 13, 10, "Playing... press any key.", 13, 10, 0
msg_crlf:       db 13, 10, 0

; ---------------------------------------------------------------------------
; データ
; ---------------------------------------------------------------------------
        include "scc.asm"

; SCC 周期 = 3579545 / (32 * f) - 1
note_table:
        dw 06ADh,064Dh,05F3h,059Dh,054Ch,0500h,04B8h,0474h,0434h,03F8h,03BFh,0389h   ; o2
        dw 0356h,0326h,02F9h,02CEh,02A6h,0280h,025Ch,023Ah,021Ah,01FBh,01DFh,01C4h   ; o3
        dw 01ABh,0193h,017Ch,0167h,0152h,013Fh,012Dh,011Ch,010Ch,00FDh,00EFh,00E1h   ; o4
        dw 00D5h,00C9h,00BDh,00B3h,00A9h,009Fh,0096h,008Eh,0086h,007Eh,0077h,0070h   ; o5
        dw 006Ah,0064h,005Eh,0059h,0054h,004Fh,004Bh,0046h,0042h,003Fh,003Bh,0038h   ; o6

wave_square:
        db  80, 80, 80, 80, 80, 80, 80, 80, 80, 80, 80, 80, 80, 80, 80, 80
        db -80,-80,-80,-80,-80,-80,-80,-80,-80,-80,-80,-80,-80,-80,-80,-80
wave_sine:
        db 0,20,38,56,71,83,92,98,100,98,92,83,71,56,38,20
        db 0,-20,-38,-56,-71,-83,-92,-98,-100,-98,-92,-83,-71,-56,-38,-20
wave_saw:
.v = -96
        dup 32
        db .v
.v = .v + 6
        edup

; 音名 (C2=0)
C3 equ 12
D3 equ 14
E3 equ 16
F3 equ 17
G3 equ 19
A3 equ 21
B3 equ 23
C4 equ 24
D4 equ 26
E4 equ 28
F4 equ 29
G4 equ 31
A4 equ 33
B4 equ 35
C5 equ 36
D5 equ 38
E5 equ 40
F5 equ 41
G5 equ 43
A5 equ 45
B5 equ 47
C6 equ 48
D6 equ 50
REST equ 0FFh
LOOP equ 0FEh
L8 equ 12
L4 equ 24
L2 equ 48
L2D equ 72
L1 equ 96

song_ch1:       ; メロディ (矩形波)
        db E5,L4, G5,L4, C6,L2
        db B5,L4, A5,L4, G5,L2
        db F5,L4, A5,L4, D6,L4, C6,L8, B5,L8
        db C6,L2D, REST,L4
        db E5,L8, F5,L8, G5,L4, E5,L4, C5,L4
        db D5,L4, F5,L4, A5,L2
        db G5,L4, F5,L8, E5,L8, D5,L4, G4,L4
        db C5,L2D, REST,L4
        db LOOP
song_ch2:       ; ハーモニー (サイン波)
        db G4,L1
        db B4,L1
        db A4,L2, B4,L2
        db G4,L1
        db G4,L1
        db A4,L1
        db B4,L2, F4,L2
        db E4,L2D, REST,L4
        db LOOP
song_ch3:       ; ベース (ノコギリ波)
        db C3,L2, G3,L2
        db G3,L2, D3,L2
        db F3,L2, G3,L2
        db C3,L2, G3,L2
        db C3,L2, E3,L2
        db D3,L2, F3,L2
        db G3,L2, B3,L2
        db C3,L2D, REST,L4
        db LOOP

ch_work:        ds 8*3
save_sp:        dw 0
                db 0            ; BLOAD 終端番地の解釈違い対策の詰め物
prog_end:

stack_top       equ prog_end + 256

        assert  stack_top < 0D800h
