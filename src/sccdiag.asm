; ===========================================================================
;  SCCDIAG.BIN - SCC 検出の診断表示
;  CLEAR 200,&HC000 : BLOAD"SCCDIAG.BIN",R
;
;  基本スロット 1 (ESERAMair) と、使用中の RAM スロットは調べない。
;  各スロット 1 行:  スロット 種別 T1 T2 T2' T3 R0 R8
;    種別: bit0=SCC bit1=SCC-I bit2=RAM blk0-7 bit3=RAM blk8-15
;    各項目 "oorr": oo=元の値 rr=反転値を書いた直後の読み値 (rr=oo の反転なら書けた)
;    T1 =SCCを隠した9800h  T2 =SCCを出した9800h  T2'=変形レジスタ0後の9800h
;    T3 =SCC+のB800h       R0/R8 =カートRAMブロック0/8   FFFF=未実施
; ===========================================================================
        include "msx.inc"
INITXT  equ 006Ch
LINL40  equ 0F3AEh

        org     0C000h - 7
        output  "build/SCCDIAG.BIN"
        db      0FEh
        dw      prog_start
        dw      prog_end - 1
        dw      prog_start

prog_start:
        ld      (save_sp),sp
        ld      sp,stack_top
        ld      a,40
        ld      (LINL40),a
        call    INITXT
        ld      hl,msg_title
        call    puts

        ld      hl,msg_exp
        call    puts
        ld      hl,EXPTBL
        ld      b,4
.e:     ld      a,(hl)
        call    prhex
        ld      a,' '
        call    CHPUT
        inc     hl
        djnz    .e
        call    crlf

        di
        call    scc_save_slots
        ei
        ld      hl,msg_cur
        call    puts
        ld      a,(orig_p1)
        call    prslot_pad
        ld      a,(orig_p2)
        call    prslot_pad
        ld      a,(orig_p3)
        call    prslot_pad
        call    crlf
        call    crlf
        ld      hl,msg_legend
        call    puts

        xor     a
        ld      (det_prim),a
.ploop: ld      a,(det_prim)
        ld      e,a
        ld      d,0
        ld      hl,EXPTBL
        add     hl,de
        ld      a,(hl)
        and     80h
        or      e
        ld      (det_id),a
.sloop: call    diag_one
        ld      a,(det_id)
        bit     7,a
        jr      z,.nextp
        add     a,4
        bit     4,a
        jr      nz,.nextp
        ld      (det_id),a
        jr      .sloop
.nextp: ld      a,(det_prim)
        inc     a
        ld      (det_prim),a
        cp      4
        jr      c,.ploop

        ld      hl,msg_done
        call    puts
        ei
        ld      sp,(save_sp)
        ret

diag_one:
        ld      a,(det_id)
        call    prslot_pad
        ld      a,(det_id)
        and     3
        cp      1
        ld      hl,msg_skip_ese
        jr      z,.skip
        ld      a,(det_id)
        ld      hl,orig_p2
        cp      (hl)
        ld      hl,msg_skip_ram
        jr      z,.skip
        ld      a,(det_id)
        ld      hl,orig_p3
        cp      (hl)
        ld      hl,msg_skip_ram
        jr      z,.skip
        di
        ld      a,(det_id)
        call    probe_slot
        ei
        call    prhex
        ld      a,' '
        call    CHPUT
        ld      hl,dbg_buf
        ld      b,6
.l:     ld      a,(hl)
        call    prhex
        inc     hl
        ld      a,(hl)
        call    prhex
        inc     hl
        ld      a,' '
        call    CHPUT
        djnz    .l
        jp      crlf
.skip:  call    puts
        jp      crlf

; スロット番号を 4 桁幅で表示 ("2   " / "3-1 ")
prslot_pad:
        push    af
        call    print_slot
        pop     af
        ld      b,1
        bit     7,a
        jr      nz,.p
        ld      b,3
.p:     ld      a,' '
        call    CHPUT
        djnz    .p
        ret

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

prhex:  push    af
        rrca
        rrca
        rrca
        rrca
        call    .nib
        pop     af
.nib:   and     0Fh
        add     a,'0'
        cp      '9' + 1
        jr      c,.o
        add     a,7
.o:     jp      CHPUT

puts:   ld      a,(hl)
        or      a
        ret     z
        call    CHPUT
        inc     hl
        jr      puts

crlf:   ld      hl,msg_crlf
        jr      puts

msg_title:      db "SCC DIAG", 13, 10, 0
msg_exp:        db "EXPTBL ", 0
msg_cur:        db "PAGE1-3 ", 0
msg_legend:     db "SL  TY T1   T2   T2'  T3   R0   R8", 13, 10, 0
msg_skip_ese:   db "skip (ESERAMair)", 0
msg_skip_ram:   db "skip (RAM)", 0
msg_done:       db "done", 13, 10, 0
msg_crlf:       db 13, 10, 0

        include "scc.asm"

save_sp:        dw 0
                db 0
prog_end:
        outend

stack_area:     ds 256
stack_top:
        assert  stack_top < 0D800h
