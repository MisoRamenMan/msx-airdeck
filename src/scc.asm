; ===========================================================================
;  SCC / SCC-I (Konami Sound Cartridge) driver core
;
;  対応: スナッチャー付属サウンドカートリッジ (SCC-I + RAM 64KB, ブロック 0-7)
;        SDスナッチャー付属サウンドカートリッジ (SCC-I + RAM 64KB, ブロック 8-15)
;        128KB 改造品 / 通常の SCC 搭載ゲームカートリッジ
;
;  音源は「SCC 互換モード」で使う。SCC-I も通常 SCC も同じレジスタ配置
;  (9800h-) になるため、どちらのカートでもコードを分けずに鳴らせる。
;
;  !! 制約 !!
;  - このファイルのコード・変数・スタックはページ3 (C000h-) に置くこと。
;    検出中はページ1/2を、再生中はページ2をカートリッジに切り替える。
;  - 再生中 (scc_select ~ scc_release の間) はページ2の RAM が見えない。
; ===========================================================================

; ---- SCC 互換モードのレジスタ (ページ2をカートに切り替えた状態で) ----
SCC_BANK2   equ 9000h   ; 3Fh を書くと 9800h- に SCC レジスタが出る
SCC_WAVE    equ 9800h   ; 32byte x 4 (ch4/ch5 は波形共有)
SCC_FREQ    equ 9880h   ; ch1..5: 下位8bit, 上位4bit
SCC_VOL     equ 988Ah   ; ch1..5: 0-15
SCC_ENABLE  equ 988Fh   ; bit0-4: ch1..5 ON
SCC_DEFORM  equ 98E0h   ; 変形レジスタ (通常 SCC)。bit6/7 が立つと波形が書けない
SCC_DEFORM_I equ 98C0h  ; 変形レジスタ (SCC-I の互換モード)
; ---- SCC-I 固有 ----
SCCI_MODE   equ 0BFFEh  ; モードレジスタ (BFFEh/BFFFh)
                        ;  bit0: バンク0 (4000h-) RAM 書き込み許可
                        ;  bit1: バンク1 (6000h-) RAM 書き込み許可
                        ;  bit2: バンク2 (8000h-) RAM 書き込み許可 (bit5 も必要)
                        ;  bit4: 全バンク RAM
                        ;  bit5: 1=SCC+ モード (レジスタ B800h-), 0=SCC 互換
SCCI_BANK0  equ 5000h
SCCI_BANK3  equ 0B000h  ; SCC+ モード時 bit7=1 で B800h- にレジスタ
SCCP_WAVE   equ 0B800h
SCCP_DEFORM equ 0B8C0h

; ---- scc_type のビット ----
SCCT_SCC    equ 01h     ; SCC 音源あり (互換モードで鳴る)
SCCT_SCCI   equ 02h     ; SCC-I (サウンドカートリッジ系)
SCCT_RAMLO  equ 04h     ; RAM ブロック 0-7 あり  = スナッチャー型
SCCT_RAMHI  equ 08h     ; RAM ブロック 8-15 あり = SDスナッチャー型

; ---------------------------------------------------------------------------
; scc_detect : 全スロットを走査して SCC を探す
;   out: CY=1 見つからない
;        CY=0 A=(scc_slot)=スロットID, (scc_type)=種別ビット
;   SCC-I (サウンドカート) を通常 SCC より優先する。
;   現在ページ2/3にある RAM スロットは触らない。
; ---------------------------------------------------------------------------
scc_detect:
        di
        call    scc_save_slots
        xor     a
        ld      (scc_type),a
        ld      (scc_slot),a
        ld      (det_prim),a
.ploop:
        ld      a,(det_prim)
        ld      e,a
        ld      d,0
        ld      hl,EXPTBL
        add     hl,de
        ld      a,(hl)
        and     80h
        or      e
        ld      (det_id),a
.sloop:
        call    try_slot
        ld      a,(det_id)
        bit     7,a
        jr      z,.nextp
        add     a,4             ; 次の拡張スロット
        bit     4,a
        jr      nz,.nextp
        ld      (det_id),a
        jr      .sloop
.nextp:
        ld      a,(det_prim)
        inc     a
        ld      (det_prim),a
        cp      4
        jr      c,.ploop

        ei
        ld      a,(scc_type)
        or      a
        scf
        ret     z
        ld      a,(scc_slot)
        or      a               ; CY=0
        ret

; ---------------------------------------------------------------------------
; scc_use_slot : A=スロットID のカートだけを調べて使う (他のスロットには触らない)
;   out: scc_detect と同じ
; ---------------------------------------------------------------------------
scc_use_slot:
        di
        push    af
        call    scc_save_slots
        pop     af
        ld      (det_id),a
        call    probe_slot
        ei
        ld      (scc_type),a
        or      a
        scf
        ret     z
        ld      a,(det_id)
        ld      (scc_slot),a
        or      a
        ret

; 現在のページ1-3のスロットを記録 (scc_release 等で元に戻すため)
scc_save_slots:
        ld      b,1
        call    get_page_slot
        ld      (orig_p1),a
        ld      b,2
        call    get_page_slot
        ld      (orig_p2),a
        ld      b,3
        call    get_page_slot
        ld      (orig_p3),a
        ret

; ---- 1スロット試して、良ければ採用 ----
try_slot:
        ld      a,(det_id)
        ld      hl,orig_p2
        cp      (hl)
        ret     z
        ld      hl,orig_p3
        cp      (hl)
        ret     z
        call    probe_slot      ; -> A = type
        or      a
        ret     z
        ld      b,a
        ld      a,(scc_type)
        bit     1,a             ; 既に SCC-I を採用済みなら維持
        ret     nz
        or      a
        jr      z,.take
        bit     1,b             ; 既に通常SCCあり: 新しい方が SCC-I なら交換
        ret     z
.take:
        ld      a,b
        ld      (scc_type),a
        ld      a,(det_id)
        ld      (scc_slot),a
        ret

; ---------------------------------------------------------------------------
; probe_slot : A=スロットID を調べる -> A=種別ビット (0=SCCなし)
;   DI 状態で呼ぶこと。終了時ページ1/2は元に戻る。
; ---------------------------------------------------------------------------
probe_slot:
        ld      h,80h
        call    ENASLT          ; ページ2 -> 対象スロット
        di
        ; RAM だった場合に備えて、書き換える番地を保存
        ld      a,(SCCI_MODE)
        ld      (sv_mode),a
        ld      a,(SCC_BANK2)
        ld      (sv_bank2),a
        ld      a,(SCCI_BANK3)
        ld      (sv_bank3),a

        ld      hl,dbg_buf      ; 診断用の記録を FFh で初期化
        ld      b,12
.clr:   ld      (hl),0FFh
        inc     hl
        djnz    .clr

        ld      c,0             ; c = 結果
        xor     a
        ld      (SCCI_MODE),a   ; SCC 互換 / RAM 書き込み禁止
        ld      (SCC_BANK2),a   ; SCC レジスタを隠す
        ld      hl,SCC_WAVE
        call    test_writable
        ld      de,dbg_buf + 0
        call    save_dbg
        jp      z,.restore      ; SCC を出していないのに書ける = 普通の RAM

        ld      a,3Fh
        ld      (SCC_BANK2),a   ; SCC レジスタを出す
        ld      hl,SCC_WAVE
        call    test_writable
        ld      de,dbg_buf + 2
        call    save_dbg
        jr      z,.scc_ok
        ; 変形レジスタの回転モードだと波形に書けないので、0 にして再試行
        call    scc_clear_deform
        ld      hl,SCC_WAVE
        call    test_writable
        ld      de,dbg_buf + 4
        call    save_dbg
        jp      nz,.restore     ; 書けない = SCC なし
.scc_ok:
        ld      c,SCCT_SCC
        call    scc_clear_deform

        ; --- SCC-I か? (SCC+ モードで B800h が書けるか) ---
        ld      a,20h
        ld      (SCCI_MODE),a
        ld      a,80h
        ld      (SCCI_BANK3),a
        xor     a
        ld      (SCCP_DEFORM),a
        ld      hl,SCCP_WAVE
        call    test_writable
        ld      de,dbg_buf + 6
        call    save_dbg
        push    af
        xor     a
        ld      (SCCI_BANK3),a
        ld      (SCCI_MODE),a
        pop     af
        jr      nz,.done        ; 通常の SCC

        set     1,c             ; SCC-I
        ; --- RAM 配置 (スナッチャー型 / SDスナッチャー型) ---
        ld      a,(det_id)
        ld      h,40h
        push    bc
        call    ENASLT          ; ページ1 -> 対象スロット
        di
        pop     bc
        ld      b,0
        call    test_block
        ld      de,dbg_buf + 8
        call    save_dbg
        jr      nz,.nolo
        set     2,c
.nolo:
        ld      b,8
        call    test_block
        ld      de,dbg_buf + 10
        call    save_dbg
        jr      nz,.nohi
        set     3,c
.nohi:
        xor     a
        ld      (SCCI_MODE),a
        ld      (SCCI_BANK0),a
        push    bc
        ld      a,(orig_p1)
        ld      h,40h
        call    ENASLT
        di
        pop     bc
        jr      .done

.restore:                       ; SCC ではない: 書いた番地を元に戻す
        ld      a,(sv_bank3)
        ld      (SCCI_BANK3),a
        ld      a,(sv_bank2)
        ld      (SCC_BANK2),a
        ld      a,(sv_mode)
        ld      (SCCI_MODE),a
.done:
        push    bc
        ld      a,(orig_p2)
        ld      h,80h
        call    ENASLT
        di
        pop     bc
        ld      a,c
        ret

; B=ブロック番号 -> Z=そのブロックに書き込める RAM がある
; (ページ1が SCC-I に切り替わっていること)
test_block:
        xor     a
        ld      (SCCI_MODE),a   ; バンクレジスタ有効
        ld      a,b
        ld      (SCCI_BANK0),a  ; 4000h-5FFFh = ブロック B
        ld      a,01h
        ld      (SCCI_MODE),a   ; バンク0 RAM 書き込み許可
        ld      hl,4000h
        call    test_writable
        push    af
        xor     a
        ld      (SCCI_MODE),a
        pop     af
        ret

; HL の番地が読み書きできるか -> Z=できる。内容は保存される。
;   診断用に (tw_orig)=元の値, (tw_read)=反転値を書いた直後の読み値 を残す
test_writable:
        ld      b,(hl)
        ld      a,b
        ld      (tw_orig),a
        cpl
        ld      (hl),a
        ld      a,(hl)
        ld      (tw_read),a
        xor     b
        inc     a               ; 読み値 = 反転値 なら 0
        jr      nz,.ng
        ld      a,b
        xor     55h
        ld      (hl),a
        cp      (hl)
.ng:
        ld      (hl),b          ; フラグは変わらない
        ret

; tw_orig / tw_read を (DE) に 2 バイト記録。フラグと BC は保存。
save_dbg:
        push    af
        ld      a,(tw_orig)
        ld      (de),a
        inc     de
        ld      a,(tw_read)
        ld      (de),a
        pop     af
        ret

; SCC 互換モードの変形レジスタを 0 に (SCC: 98E0h, SCC-I: 98C0h)
scc_clear_deform:
        xor     a
        ld      (SCC_DEFORM_I),a
        ld      (SCC_DEFORM),a
        ret

; ---------------------------------------------------------------------------
; get_page_slot : B=ページ(0-3) の現在のスロットID -> A
; ---------------------------------------------------------------------------
get_page_slot:
        ld      c,b
        in      a,(PPI_A)
        inc     b
        jr      .s2
.s1:    rrca
        rrca
.s2:    djnz    .s1
        and     3
        ld      d,a             ; 基本スロット
        ld      e,a
        push    de
        ld      d,0
        ld      hl,EXPTBL
        add     hl,de
        pop     de
        ld      a,(hl)
        and     80h
        jr      z,.notexp
        or      d
        ld      d,a
        inc     hl
        inc     hl
        inc     hl
        inc     hl              ; SLTTBL の該当バイト
        ld      a,(hl)
        ld      b,c
        inc     b
        jr      .t2
.t1:    rrca
        rrca
.t2:    djnz    .t1
        and     3
        rlca
        rlca
        or      d
        ret
.notexp:
        ld      a,d
        ret

; ---------------------------------------------------------------------------
; scc_select : ページ2をカートに切り替え、SCC 互換モードにして全ch消音
;   以後 SCC_xxx に直接書き込んでよい。割り込みは DI のまま返る。
; scc_release: 消音してページ2を元の RAM に戻す
; ---------------------------------------------------------------------------
scc_select:
        ld      a,(scc_slot)
        ld      h,80h
        call    ENASLT
        di
        xor     a
        ld      (SCCI_MODE),a
        ld      a,3Fh
        ld      (SCC_BANK2),a
        ; fall through
scc_mute:
        call    scc_clear_deform
        xor     a
        ld      (SCC_ENABLE),a
        ld      hl,SCC_VOL
        ld      b,5
.v:     ld      (hl),a
        inc     hl
        djnz    .v
        ret

scc_release:
        di
        call    scc_mute
        ld      a,(orig_p2)
        ld      h,80h
        call    ENASLT
        ei
        ret

; scc_set_wave : A=ch(0-3), HL=32byte の波形データ
scc_set_wave:
        rrca
        rrca
        rrca                    ; A*32 (A<8)
        ld      e,a
        ld      d,0
        push    hl
        ld      hl,SCC_WAVE
        add     hl,de
        ex      de,hl
        pop     hl
        ld      bc,32
        ldir
        ret

; ---- 変数 (ページ3) ----
scc_slot:   db 0
scc_type:   db 0
orig_p1:    db 0
orig_p2:    db 0
orig_p3:    db 0
det_prim:   db 0
det_id:     db 0
sv_mode:    db 0
sv_bank2:   db 0
sv_bank3:   db 0
tw_orig:    db 0
tw_read:    db 0
; 直近の probe_slot の記録 (元の値, 反転値を書いた後の読み値) x 6
;  +0 SCC を隠した状態の 9800h   +2 SCC を出した 9800h   +4 変形レジスタ 0 後の 9800h
;  +6 SCC+ モードの B800h        +8 RAM ブロック 0        +10 RAM ブロック 8
dbg_buf:    ds 12, 0FFh
