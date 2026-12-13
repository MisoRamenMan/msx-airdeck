; ===========================================================================
;  AIRDECK.BIN  -  ESERAMair 連携 SCC プレイヤー (80年代コンポ風画面)
;
;  PC が ESERAMair の RAM ディスクに置いた AIRDECK.REQ を 2 秒ごとに読み、
;  指定された曲 (.SCM) をサウンドカートリッジの RAM に読み込んで演奏する。
;  SCC カートが無いときは、メモリマッパー (SD Mapper など) の 8 セグメントの前半 8KB ずつに読み込み、
;  FM と PSG だけ演奏する (SCC の書き込みは飛ばす)。
;  演奏は VSYNC 割り込み (H.TIMI) で行い、画面は SCREEN 2 のタイルで描く。
;
;  起動 (Disk BASIC):
;     CLEAR 200,&HA000 : BLOAD"AIRDECK.BIN" : POKE &HC003,2 : DEFUSR=&HC000 : A=USR(0)
;  &HC003 = SCC カートのスロット (1 / 2 / &HFF = 自動検出)。拡張スロットは非対応。
;  ESC で BASIC に戻る。
;
;  メモリ配置:
;    A000h-BFFFh  画面・ファイル処理など、メインループからだけ使うコードとデータ
;                 (カートをページ2に出している間は見えなくなるので、ここのコードは
;                  ページ2を切り替えるルーチンの「中」に居てはいけない)
;    C000h-       割り込み演奏・カート切り替え・SCC ライブラリ・変数・スタック
;
;  AIRDECK.REQ の書式 (1 行):  AIRDECK <番号> PLAY <ファイル名>   /   AIRDECK <番号> STOP
;
;  .SCM 形式 (PC の変換ツールが VGM から作る):
;    +0  "SCM2"   +4 ファイルサイズ(16bit)  +6 ループ位置(ファイル先頭から, FFFFh=なし)
;    +8  フラグ (bit0=PSG, bit1=SCC)        +9 フレームレート  +10 チェックサム(データ部の 8bit 和)
;    +12 曲の長さ(フレーム)  +14 ループ開始フレーム
;    SCM2: +16 曲名 48 文字  +64 ゲーム名 32 文字  +96 データ
;    (旧形式 SCM1: +16 曲名 32 文字  +48 データ。こちらも読める)
;  データ: 00-8F rr dd = SCC レジスタ rr(9800h+rr) に dd
;          90-9D dd    = PSG レジスタ (n-90h) に dd
;          E0-FD       = (n-DFh) フレーム待ち    FE nn = nn フレーム待ち
;          FF          = 曲の終わり (ループ位置へ / なければ停止)
; ===========================================================================
        include "msx.inc"

BDOS        equ 0F37Dh      ; Disk BASIC からの BDOS 呼び出し口
DISKVE      equ 0F323h      ; ディスクエラー処理ルーチンへのポインタのポインタ
F_OPEN      equ 0Fh
F_CLOSE     equ 10h
F_SETDTA    equ 1Ah
F_RDBLK     equ 27h
F_CREATE    equ 16h
F_WRBLK     equ 26h
H_TIMI      equ 0FD9Fh

CGTABL      equ 0004h       ; BIOS フォントへのポインタ
CALSLT      equ 001Ch
HOKVLD      equ 0FB20h      ; bit0 = 拡張 BIOS (EXTBIO) がある
EXTBIO      equ 0FFCAh
ARG         equ 0F847h      ; UNAPI の名前を置く場所
MSXVER      equ 002Dh       ; 0=MSX1 1=MSX2 2=MSX2+ 3=turboR
DISSCR      equ 0041h
ENASCR      equ 0044h
CHGCLR      equ 0062h
INITXT      equ 006Ch
INIT32      equ 006Fh
INIGRP      equ 0072h
DSPFNK      equ 00CFh
CNSDFG      equ 0F3DEh
FORCLR      equ 0F3E9h
BAKCLR      equ 0F3EAh
BDRCLR      equ 0F3EBh
SCRMOD      equ 0FCAFh

VDP_D       equ 98h
VDP_C       equ 99h
VDP_P       equ 9Ah
NAMTBL      equ 1800h
COLTBL      equ 2000h

POLL_FRAMES equ 120         ; AIRDECK.REQ を見る間隔 (60Hz で 2 秒)
HDR_SIZE    equ 48          ; ヘッダの最小サイズ (SCM1)。SCM2 は 96
CHUNK       equ 512
REQMAX      equ 63

; ---- タイル番号 ----
T_BLACK     equ 0
T_SILVER    equ 1
T_BEVTOP    equ 2
T_BEVBOT    equ 3
T_CHROME    equ 4
T_SIDE_L    equ 5
T_FTL       equ 6           ; 枠: TL T TR L R BL B BR
T_FT        equ 7
T_FTR       equ 8
T_FL        equ 9
T_FR        equ 10
T_FBL       equ 11
T_FB        equ 12
T_FBR       equ 13
T_LEDR0     equ 14
T_LEDR1     equ 15
T_LEDG1     equ 16
T_LEDG0     equ 17
T_LEDA1     equ 18
T_LEDA0     equ 19
T_NOTE      equ 20
T_PLAY      equ 21
T_STOP      equ 22
SCCE_NONE   equ 1           ; scc_err: SCC カートが無い
SCCE_NORAM  equ 2           ; scc_err: SCC はあるが RAM が無い
T_SIDE_R    equ 23
DECOR_N     equ 24
                            ; 32-127  : 表示管の文字 (ASCII そのまま)
T_PANEL     equ 96          ; 128-191 : パネル文字 (ASCII 32-95 + 96)
T_BIG       equ 192         ; 192-213 : 大きい数字 (0-9, ':' の上半分/下半分)
T_METER     equ 216         ; 216-239 : レベルメーター

; ---- 画面上の位置 (行, 列) ----
ROW_STATUS  equ 4
ROW_BIG     equ 5
ROW_TITLE   equ 8
ROW_GAME    equ 9
ROW_METER   equ 13          ; 13-19 の 7 行 (14 セグメント)
ROW_LED     equ 22
ROW_CART    equ 23
COL_LED_PLAY equ 2
COL_LED_LOAD equ 9
COL_LED_DISK equ 16

        org     0A000h - 7
        output  "build/AIRDECK.BIN"
        db      0FEh
        dw      0A000h
        dw      prog_end - 1
        dw      entry

; ###########################################################################
;  A000h-  メインループ側
; ###########################################################################
start:
        ld      (save_sp),sp
        ld      sp,stack_top
        xor     a
        ld      (hook_on),a
        ld      (ram_mode),a
        ld      (playing),a
        ld      (gfx_on),a
        ld      (st_mode),a
        ld      (st_fail),a
        ld      hl,(DISKVE)
        ld      (old_diskve),hl
        ld      hl,diskve_ptr
        ld      (DISKVE),hl

        ld      hl,msg_title
        call    puts

        ; SCC カートは無くても起動する。有無は画面のカート欄と、PLAY のときの表示で知らせる
        xor     a
        ld      (scc_ok),a
        ld      (ram_base),a
        ld      a,SCCE_NONE
        ld      (scc_err),a
        ld      a,(cfg_slot)
        cp      0FFh
        jr      z,.auto
        call    fix_slot_id
        bit     7,a             ; 拡張スロット = SCC カートではない (SD Mapper など)。
        jr      nz,.noscc       ;  ほかのカートに書き込まないよう、調べずに「なし」とする
        call    scc_use_slot
        jr      .chk
.auto:  call    scc_detect
.chk:   jr      c,.noscc
        ld      a,(scc_slot)
        bit     7,a
        jr      nz,.noscc
        ld      a,(scc_type)
        ld      b,0
        bit     2,a
        jr      nz,.base
        ld      b,8
        bit     3,a
        jr      nz,.base
        ld      a,SCCE_NORAM    ; SCC はあるが RAM が無い (曲を読み込めない)
        ld      (scc_err),a
        jr      .noscc
.base:  ld      a,1
        ld      (scc_ok),a
        ld      a,b
        ld      (ram_base),a
        ld      a,(scc_slot)    ; 割り込み中にページ1/2へ出す基本スロットのビット
        and     3
        add     a,a
        add     a,a
        ld      c,a
        add     a,a
        add     a,a
        add     a,c
        ld      (irq_pp),a
.noscc:
        ld      a,(scc_ok)      ; 曲を読み込める SCC カートが無ければ、メモリマッパーに読み込む (FM・PSG だけ鳴らす)
        or      a
        call    z,ram_setup
        call    fm_detect       ; MSX-MUSIC を探す
        xor     a
        ld      (song_ended),a
        ld      (lastlen),a
        ld      (retry),a
        ld      (sh_trig),a
        ld      (sh_en),a
        ld      hl,sh_ftrig     ; FM のメーター用の控えを初期化
        ld      b,2 + 9 + 9
.fz:    ld      (hl),a
        inc     hl
        djnz    .fz
        ld      hl,meter_st
        ld      b,8 * 5
.clr:   ld      (hl),a
        inc     hl
        djnz    .clr
        inc     a
        ld      (poll_cnt),a    ; 起動直後にすぐ AIRDECK.REQ を見る
        ld      (boot_poll),a   ; ただし最初に読んだ依頼は実行しない (前回の依頼なので)
        ld      (desk_boot),a   ; AIRDESK.REQ (ランチャーの依頼) も同じ
        xor     a
        ld      (desk_hold),a
        ld      (desk_quit),a
        ld      (desk_last),a
        inc     a
        ld      hl,meter_st + 3 ; 「前回の点灯数」を FFh にして、最初に消灯状態のバーを描かせる
        ld      de,5
        ld      b,8
.lst:   ld      (hl),0FFh
        add     hl,de
        djnz    .lst

        call    ip_get          ; ESERAMair の IP アドレス (待っている間、曲名の行に出す)
        call    gfx_init
        call    draw_static
        ld      a,2             ; 最初は SCC + PSG の並び
        call    set_meter_layout
        ld      hl,st_wait
        ld      a,T_NOTE
        call    set_status
        call    clear_song_info
        call    ENASCR
        call    hook_install
        ld      a,(JIFFY)
        ld      (last_jiffy),a

main_loop:
        ei
        halt
        ld      a,(last_jiffy)
        ld      c,a
        ld      a,(JIFFY)
        ld      (last_jiffy),a
        sub     c
        jr      z,main_loop
        ld      (elapsed),a
        call    meter_update
        call    time_update
        call    marquee_tick
        ld      a,(st_mode)
        or      a
        call    nz,stream_fill
        ld      a,(st_fail)
        or      a
        jr      z,.nf
        xor     a               ; 読み足しに失敗し続けた: 止める
        ld      (st_fail),a
        ld      (st_mode),a
        call    halt_song
        call    led_play_off
        ld      hl,st_e_read
        ld      a,T_STOP
        call    set_status
.nf:    ld      a,(song_ended)
        or      a
        jr      z,.ne
        xor     a
        ld      (song_ended),a
        ld      (st_mode),a
        ld      hl,st_end
        ld      a,T_STOP
        call    set_status
        call    led_play_off
.ne:    call    check_esc
        jp      z,quit
        ld      a,(elapsed)
        ld      b,a
        ld      a,(poll_cnt)
        sub     b
        jr      z,.poll
        jr      c,.poll
        ld      (poll_cnt),a
        jr      main_loop
.poll:  ld      a,POLL_FRAMES
        ld      (poll_cnt),a
        call    poll
        ld      a,(desk_quit)   ; PC (AirDesk) から終わらせる依頼があった
        or      a
        jp      nz,quit
        jp      main_loop

quit:
        call    halt_song
        call    hook_remove
        call    gfx_exit
        ld      hl,msg_bye
        call    puts
        call    KILBUF
exit:
        call    hook_remove
        call    gfx_exit
        call    ram_free        ; メモリマッパーのセグメントを返す
        ld      hl,(old_diskve)
        ld      (DISKVE),hl
        ei
        ld      sp,(save_sp)
        ret

hook_install:
        di
        ld      hl,H_TIMI
        ld      de,old_hook
        ld      bc,5
        ldir
        ld      a,0C3h          ; jp irq_handler
        ld      (H_TIMI),a
        ld      hl,irq_handler
        ld      (H_TIMI + 1),hl
        ld      a,1
        ld      (hook_on),a
        ei
        ret

hook_remove:
        ld      a,(hook_on)
        or      a
        ret     z
        di
        ld      hl,old_hook
        ld      de,H_TIMI
        ld      bc,5
        ldir
        xor     a
        ld      (hook_on),a
        ei
        ret

; ESC キー -> Z
check_esc:
        di
        in      a,(0AAh)
        ld      b,a
        and     0F0h
        or      7
        out     (0AAh),a
        in      a,(0A9h)
        ld      c,a
        ld      a,b
        out     (0AAh),a
        ei
        bit     2,c
        ret

; ---------------------------------------------------------------------------
; AIRDECK.REQ の確認
; ---------------------------------------------------------------------------
poll:
        call    poll_deck
        jp      desk_poll

poll_deck:
        ld      a,T_LEDG1
        call    led_disk
        call    read_req
        push    af
        ld      a,T_LEDG0
        call    led_disk
        ld      a,(boot_poll)   ; 起動直後の 1 回目?
        ld      b,a
        xor     a
        ld      (boot_poll),a
        pop     af
        ret     c
        inc     b               ; B = boot_poll (0 か 1) を判定
        dec     b
        jp      nz,save_last    ; 前回の依頼は「処理済み」として覚えるだけ (勝手に鳴らさない)
        ld      a,(lastlen)
        ld      b,a
        ld      a,(reqlen)
        cp      b
        jr      nz,.new
        ld      hl,reqbuf
        ld      de,lastreq
.cmp:   ld      a,(de)
        cp      (hl)
        jr      nz,.new
        inc     hl
        inc     de
        djnz    .cmp
        ret
.new:   jp      handle_req

; AIRDECK.REQ を reqbuf へ -> CY=読めない
read_req:
        ld      hl,fn_req
        call    make_fcb
        ld      de,fcb
        ld      c,F_OPEN
        call    BDOS
        or      a
        scf
        ret     nz
        call    fcb_setup
        ld      de,reqbuf
        ld      c,F_SETDTA
        call    BDOS
        ld      de,fcb
        ld      hl,REQMAX
        ld      c,F_RDBLK
        call    BDOS
        ld      (rd_n),hl
        call    fcb_close
        ld      hl,(rd_n)
        ld      a,l
        or      a
        scf
        ret     z
        ld      (reqlen),a
        ld      e,a
        ld      d,0
        ld      hl,reqbuf
        add     hl,de
        ld      (hl),0
        or      a
        ret

; ---------------------------------------------------------------------------
; AIRDESK.REQ (ランチャー AirDesk の依頼) の確認
;   "AIRDESK <番号> QUIT"     -> AIRDESK.STS に "AIRDESK <番号> OK" と書いて終わる (desk_quit)
;   "AIRDESK <番号> HOLD <秒>" -> "HOLD" と答え、その間 AIRDESK.REQ を読まない
;   ほか (RUN など)           -> "BUSY" (アプリが動いていると PC に伝える)
;   起動したときに残っていた依頼と、同じ番号の依頼は無視する
; ---------------------------------------------------------------------------
desk_poll:
        ld      a,(desk_hold)
        or      a
        jr      z,.rd
        dec     a
        ld      (desk_hold),a
        ret
.rd:    call    read_dreq
        ld      hl,desk_boot
        ld      a,(hl)
        ld      (desk_first),a
        ld      (hl),0
        ret     c               ; ファイルがない・読めない
        ld      hl,dreqbuf
        ld      de,str_dmagic
        call    match
        ret     nz
        ld      de,desk_seq     ; 番号を desk_seq へ (8 文字まで)
        ld      b,8
.s:     ld      a,(hl)
        cp      '!'
        jr      c,.se
        ld      (de),a
        inc     hl
        inc     de
        djnz    .s
.se:    xor     a
        ld      (de),a
        push    hl
        ld      hl,desk_seq     ; 前回と同じ番号なら処理済み
        ld      de,desk_last
.c:     ld      a,(de)
        cp      (hl)
        jr      nz,.new
        inc     hl
        inc     de
        or      a
        jr      nz,.c
        pop     hl
        ret
.new:   ld      hl,desk_seq
        ld      de,desk_last
        ld      bc,9
        ldir
        pop     hl
        ld      a,(desk_first)  ; 起動したときに残っていた依頼
        or      a
        ret     nz
        call    skip_sp
        ld      de,str_quit
        call    match
        jr      z,.quit
        ld      de,str_hold
        call    match
        jr      z,.hold
        ld      hl,str_busy
        jr      desk_answer
.quit:  ld      a,1
        ld      (desk_quit),a
        ld      hl,str_ok
        jr      desk_answer
.hold:  call    skip_sp
        ld      de,0            ; 秒数 (10 進)
.d:     ld      a,(hl)
        sub     '0'
        jr      c,.de
        cp      10
        jr      nc,.de
        push    hl
        ld      h,d
        ld      l,e
        add     hl,hl
        add     hl,hl
        add     hl,de
        add     hl,hl           ; x10
        ld      e,a
        ld      d,0
        add     hl,de
        ex      de,hl
        pop     hl
        inc     hl
        jr      .d
.de:    srl     d               ; 2 秒ごとに見るので、回数 = 秒 / 2 + 1 (255 まで)
        rr      e
        inc     de
        ld      a,d
        or      a
        ld      a,e
        jr      z,.h
        ld      a,255
.h:     ld      (desk_hold),a
        ld      hl,str_hold

; HL = 返事 -> AIRDESK.STS に "AIRDESK <番号> <返事>" CR LF
desk_answer:
        push    hl
        ld      hl,str_dmagic
        ld      de,dstsbuf
        call    strcpy
        ld      hl,desk_seq
        call    strcpy
        ld      a,' '
        ld      (de),a
        inc     de
        pop     hl
        call    strcpy
        ex      de,hl
        ld      (hl),13
        inc     hl
        ld      (hl),10
        inc     hl
        ld      de,dstsbuf
        or      a
        sbc     hl,de
        ld      (rd_n),hl       ; 長さ
        ld      hl,fn_dsts
        call    make_fcb
        ld      a,1             ; AIRDESK.* はいつも A: (ESERAMair)。SD カードのフォルダから動いても PC の依頼を読めるように
        ld      (fcb),a
        ld      de,fcb
        ld      c,F_CREATE
        call    BDOS
        or      a
        ret     nz
        call    fcb_setup
        ld      de,dstsbuf
        ld      c,F_SETDTA
        call    BDOS
        ld      de,fcb
        ld      hl,(rd_n)
        ld      c,F_WRBLK
        call    BDOS
        jp      fcb_close

; AIRDESK.REQ を dreqbuf へ -> CY=読めない
read_dreq:
        ld      hl,fn_dreq
        call    make_fcb
        ld      a,1             ; AIRDESK.* はいつも A: (ESERAMair)。SD カードのフォルダから動いても PC の依頼を読めるように
        ld      (fcb),a
        ld      de,fcb
        ld      c,F_OPEN
        call    BDOS
        or      a
        scf
        ret     nz
        call    fcb_setup
        ld      de,dreqbuf
        ld      c,F_SETDTA
        call    BDOS
        ld      de,fcb
        ld      hl,REQMAX
        ld      c,F_RDBLK
        call    BDOS
        ld      (rd_n),hl
        call    fcb_close
        ld      hl,(rd_n)
        ld      a,l
        or      a
        scf
        ret     z
        ld      e,a
        ld      d,0
        ld      hl,dreqbuf
        add     hl,de
        ld      (hl),0
        or      a
        ret

handle_req:
        ld      hl,reqbuf
        ld      de,str_magic
        call    match
        jr      nz,.bad
        call    skip_word
        call    skip_sp
        ld      de,str_play
        call    match
        jr      z,.play
        ld      de,str_stop
        call    match
        jr      z,.stop
.bad:   ld      hl,st_badreq
        ld      a,T_STOP
        call    set_status
        jp      save_last
.stop:  xor     a
        ld      (st_mode),a
        call    halt_song
        call    led_play_off
        ld      hl,st_stopped
        ld      a,T_STOP
        call    set_status
        jp      save_last
.play:  call    skip_sp
        ld      de,fnbuf
        ld      b,12
.f:     ld      a,(hl)
        cp      '!'
        jr      c,.fe
        ld      (de),a
        inc     hl
        inc     de
        djnz    .f
.fe:    xor     a
        ld      (de),a
        ld      a,(scc_ok)      ; 曲はカートの RAM に読み込むので、カートが無ければ演奏できない
        or      a
        jr      nz,.hascart
        ld      hl,st_e_noscc
        ld      a,(scc_err)
        cp      SCCE_NORAM
        jr      nz,.nc
        ld      hl,st_e_noram
.nc:    ld      a,T_STOP
        call    set_status
        jp      save_last
.hascart:
        xor     a
        ld      (st_mode),a
        call    halt_song
        call    led_play_off
        ld      a,T_LEDA1
        call    led_load
        ld      hl,st_loading
        ld      a,T_NOTE
        call    set_status
        call    load_song
        push    af
        ld      a,T_LEDA0
        call    led_load
        pop     af
        jr      c,.lerr
        ld      a,(ram_base)
        ld      (cur_block),a
        ld      hl,(hdr_size)   ; データはヘッダの直後から
        ld      de,4000h
        add     hl,de
        ld      (sptr),hl
        ld      hl,0
        ld      (play_count),hl
        ld      hl,0FFFFh
        ld      (last_secs),hl
        xor     a
        ld      (wait_cnt),a
        ld      (retry),a
        ld      (song_ended),a
        ld      (loop_cnt),a
        call    silence_cart    ; 前の曲の音を消してから
        ld      a,1
        ld      (playing),a     ; ここから割り込みで演奏
        call    show_song_info
        ld      a,(hdr_flags)   ; メーターを曲の音源に合わせる
        call    set_meter_layout
        ld      a,T_LEDR1
        call    led_play
        ld      hl,st_playing
        ld      a,(st_mode)
        or      a
        jr      z,.ps
        ld      hl,st_streaming
.ps:    ld      a,T_PLAY
        call    set_status
        jr      save_last
.lerr:  push    af
        ld      hl,st_e_read
        cp      1
        jr      z,.m
        ld      hl,st_e_nofile
        cp      2
        jr      z,.m
        ld      hl,st_e_big
        cp      4
        jr      z,.m
        ld      hl,st_e_format
.m:     ld      a,T_STOP
        call    set_status
        pop     af
        cp      1
        jr      nz,save_last    ; 読み直しても無駄なエラー
        ld      a,(retry)       ; 転送途中だった可能性 -> 次回もう一度
        inc     a
        ld      (retry),a
        cp      3
        ret     c
        xor     a
        ld      (retry),a
save_last:
        ld      a,(reqlen)
        ld      (lastlen),a
        ld      c,a
        ld      b,0
        ld      hl,reqbuf
        ld      de,lastreq
        ldir
        ret

; ---------------------------------------------------------------------------
; load_song : fnbuf のファイルをカート RAM に読み込む
;   CY=1 失敗 A=1 読み込み/チェックサム異常, 2 ファイルなし, 3 形式不正, 4 大きすぎる
; ---------------------------------------------------------------------------
load_song:
        xor     a
        ld      (st_mode),a
        ld      hl,fnbuf
        call    make_fcb
        ld      hl,fcb          ; 読み足し用に、開く前の FCB を控えておく
        ld      de,sfcb0
        ld      bc,37
        ldir
        ld      de,fcb
        ld      c,F_OPEN
        call    BDOS
        or      a
        jr      z,.opened
        ld      a,2
        scf
        ret
.opened:
        call    fcb_setup
        ld      a,(fcb+13h)     ; 16MB 以上は不可
        or      a
        jp      nz,.big
        ld      a,(fcb+12h)     ; 64KB 以上は読み足しながら演奏
        or      a
        jp      nz,.stream
        ld      (st_size+2),a
        ld      hl,(fcb+10h)
        ld      (st_size),hl
        ld      (ld_size),hl
        ld      (ld_left),hl
        ld      de,HDR_SIZE
        or      a
        sbc     hl,de
        jp      c,.badfmt
        ld      de,iobuf
        ld      c,F_SETDTA
        call    BDOS
        ld      a,(ram_base)
        ld      (ld_block),a
        ld      hl,4000h
        ld      (ld_dst),hl
        ld      hl,0
        ld      (ld_pos),hl
        xor     a
        ld      (ld_sum),a
.rd:    ld      hl,(ld_left)
        ld      a,h
        or      l
        jr      z,.eof
        ld      a,h
        cp      CHUNK >> 8
        jr      c,.part
        ld      hl,CHUNK
.part:  ld      (ld_n),hl
        ld      de,fcb
        ld      c,F_RDBLK
        call    BDOS
        ld      de,(ld_n)
        or      a
        sbc     hl,de
        jr      nz,.rderr
        ld      hl,(ld_pos)
        ld      a,h
        or      l
        jr      nz,.nohdr
        call    parse_header
        jr      nz,.badfmt
.nohdr: call    sum_chunk
        call    copy_chunk
        ld      hl,(ld_left)
        ld      de,(ld_n)
        or      a
        sbc     hl,de
        ld      (ld_left),hl
        ld      hl,(ld_pos)
        add     hl,de
        ld      (ld_pos),hl
        jr      .rd
.eof:   call    fcb_close
        ld      a,(hdr_sum)
        ld      b,a
        ld      a,(ld_sum)
        cp      b
        jr      nz,.sumerr
        or      a
        ret
.rderr: call    fcb_close
.sumerr:
        ld      a,1
        scf
        ret
.badfmt:
        call    fcb_close
        ld      a,3
        scf
        ret
.big:   call    fcb_close
        ld      a,4
        scf
        ret
.stream:
        cp      10h             ; 1MB 以上は不可
        jr      nc,.big
        ld      (st_size+2),a
        ld      hl,(fcb+10h)
        ld      (st_size),hl
        call    fcb_close
        jp      stream_start

; 先頭チャンクのヘッダを確認 -> Z=OK
parse_header:
        ld      hl,iobuf
        ld      de,str_scm
        call    match
        ret     nz
        ld      a,(hl)          ; "SCM1" = ヘッダ 48 バイト / "SCM2" = 96 バイト
        ld      bc,48
        cp      '1'
        jr      z,.v
        ld      bc,96
        cp      '2'
        ret     nz
.v:     ld      (hdr_size),bc
        ld      a,(st_size+2)   ; ファイルはヘッダより大きいこと
        or      a
        jr      nz,.sz
        ld      hl,(st_size)
        or      a
        sbc     hl,bc
        jr      nc,.sz
        or      1
        ret
.sz:    ld      hl,(iobuf+4)    ; サイズの一致 (下位 16bit + 上位は +11 の下位 4bit)
        ld      de,(st_size)
        or      a
        sbc     hl,de
        ret     nz
        ld      a,(hdr_size)
        cp      48
        ld      a,0
        jr      z,.s1
        ld      a,(iobuf+11)
        and     0Fh
.s1:    ld      b,a
        ld      a,(st_size+2)
        cp      b
        ret     nz
        ld      hl,(iobuf+6)    ; ループ位置 (下位 16bit = FFFFh ならループなし)
        ld      (loop_off),hl
        ld      (st_loop),hl
        ld      a,h
        and     l
        inc     a
        ld      (st_hasloop),a
        ld      a,(hdr_size)
        cp      48
        ld      a,0
        jr      z,.l1
        ld      a,(iobuf+11)
        rrca
        rrca
        rrca
        rrca
        and     0Fh
.l1:    ld      (st_loop+2),a
        ld      a,(iobuf+8)
        ld      (hdr_flags),a
        ld      a,(iobuf+10)
        ld      (hdr_sum),a
        ld      hl,(iobuf+12)
        ld      (song_frames),hl
        xor     a
        ld      (game),a
        ld      hl,iobuf+16     ; 曲名 (SCM1: 32 文字 / SCM2: 48 文字)
        ld      de,title
        ld      a,(hdr_size)
        cp      48
        ld      bc,32
        jr      z,.t1
        ld      bc,48
.t1:    ldir
        xor     a
        ld      (de),a
        ld      a,(hdr_size)
        cp      48
        jr      z,.ok
        ld      hl,iobuf+64     ; ゲーム名 (SCM2: 32 文字)
        ld      de,game
        ld      bc,32
        ldir
        xor     a
        ld      (de),a
.ok:    xor     a               ; Z = OK
        ret

; ファイル位置 48 以降のバイトを ld_sum に加算
sum_chunk:
        ld      hl,iobuf
        ld      bc,(ld_n)
        ld      de,(ld_pos)
        ld      a,d
        or      e
        jr      nz,.go
        ld      de,(hdr_size)   ; 先頭チャンクはヘッダを飛ばす
        add     hl,de
        ld      a,c
        sub     e
        ld      c,a
        ld      a,b
        sbc     a,d
        ld      b,a
.go:    ld      a,b
        or      c
        ret     z
        ld      a,(ld_sum)
.l:     add     a,(hl)
        inc     hl
        dec     bc
        ld      d,a
        ld      a,b
        or      c
        ld      a,d
        jr      nz,.l
        ld      (ld_sum),a
        ret

; ---------------------------------------------------------------------------
; 読み足し方式 (64KB を超える曲)
;  カートの RAM 8 ブロック (64KB) をリングバッファにし、演奏で使い終わった分に
;  続きを 512 バイトずつ読み足す。ファイルの終わりまで読んだら、ループ位置から
;  読み直して後ろに続ける (演奏側は FFh を飛ばしてそのまま読み進む)。
;  PC の書き込みとぶつかったときに備えて、毎回ファイルを開き直し、同じ場所を
;  2 回読んで一致を確かめる。
; ---------------------------------------------------------------------------
STREAM_START equ 4000h      ; 演奏を始める前にためておく量 (16KB)
STREAM_FULL  equ 0FA00h     ; これ以上たまっていたら読まない (空き 1.5KB 未満)

; 先頭を読んでヘッダを確認し、16KB ためてから戻る (load_song と同じ戻り値)
stream_start:
        xor     a
        ld      (st_eof),a
        ld      (st_fail),a
        ld      (st_err),a
        ld      (st_pos+2),a
        ld      hl,0
        ld      (st_pos),hl
        ld      a,(ram_base)
        ld      (ld_block),a
        ld      hl,4000h
        ld      (ld_dst),hl
        ld      hl,CHUNK
        ld      (ld_n),hl
        call    stream_read
        jr      c,.rderr
        call    parse_header
        jr      nz,.badfmt
        call    copy_chunk
        ld      hl,CHUNK
        ld      (st_pos),hl
        ld      a,(ram_base)    ; 演奏位置 (まだ演奏はしていない) = データの先頭
        ld      (cur_block),a
        ld      hl,(hdr_size)
        ld      de,4000h
        add     hl,de
        ld      (sptr),hl
        ld      a,1
        ld      (st_mode),a
.fill:  call    stream_fill
        ld      a,(st_fail)
        or      a
        jr      nz,.rderr
        ld      a,(st_eof)
        or      a
        jr      nz,.ok
        call    ring_used
        ld      de,STREAM_START
        or      a
        sbc     hl,de
        jr      c,.fill
.ok:    or      a
        ret
.rderr: xor     a
        ld      (st_mode),a
        ld      (st_fail),a
        ld      a,1
        scf
        ret
.badfmt:
        xor     a
        ld      (st_mode),a
        ld      a,3
        scf
        ret

; 空きがあれば 512 バイト (ブロックの終わり・ファイルの終わりまで) 読み足す
stream_fill:
        ld      a,(st_eof)
        or      a
        ret     nz
        call    ring_used
        ld      de,STREAM_FULL
        or      a
        sbc     hl,de
        ret     nc
        ld      hl,(st_pos)     ; ファイルの終わり?
        ld      de,(st_size)
        or      a
        sbc     hl,de
        jr      nz,.notend
        ld      a,(st_pos+2)
        ld      b,a
        ld      a,(st_size+2)
        cp      b
        jr      nz,.notend
        ld      a,(st_hasloop)
        or      a
        jr      nz,.loop
        ld      a,1             ; ループなし: もう読むものはない
        ld      (st_eof),a
        ret
.loop:  ld      hl,(st_loop)    ; ループ位置から読み直す
        ld      (st_pos),hl
        ld      a,(st_loop+2)
        ld      (st_pos+2),a
.notend:
        ld      hl,6000h        ; 読む量 = min(512, ブロックの残り, ファイルの残り)
        ld      de,(ld_dst)
        or      a
        sbc     hl,de
        ld      de,CHUNK
        call    min_hl_de
        push    hl
        ld      hl,(st_size)
        ld      de,(st_pos)
        or      a
        sbc     hl,de
        ex      de,hl           ; DE = 残りの下位 16bit
        ld      a,(st_pos+2)
        ld      c,a
        ld      a,(st_size+2)
        sbc     a,c             ; A = 残りの上位
        pop     hl
        or      a
        jr      nz,.nok
        call    min_hl_de
.nok:   ld      (ld_n),hl
        ld      a,T_LEDG1
        call    led_disk
        call    stream_read
        push    af
        ld      a,T_LEDG0
        call    led_disk
        pop     af
        jr      c,.err
        xor     a
        ld      (st_err),a
        call    copy_chunk
        ld      hl,(st_pos)
        ld      de,(ld_n)
        add     hl,de
        ld      (st_pos),hl
        ret     nc
        ld      hl,st_pos + 2
        inc     (hl)
        ret
.err:   ld      hl,st_err       ; 5 回続けて失敗したらあきらめる
        inc     (hl)
        ld      a,(hl)
        cp      5
        ret     c
        ld      a,1
        ld      (st_fail),a
        ld      (st_eof),a
        ret

; HL = min(HL, DE)
min_hl_de:
        or      a
        sbc     hl,de
        add     hl,de
        ret     c
        ex      de,hl
        ret

; HL = たまっている量 (書き込み位置 - 演奏位置, 64KB で折り返し)
ring_used:
        di
        ld      a,(cur_block)
        ld      hl,(sptr)
        ei
        call    ring_ofs
        push    hl
        ld      a,(ld_block)
        ld      hl,(ld_dst)
        call    ring_ofs
        pop     de
        or      a
        sbc     hl,de
        ret

; A=ブロック HL=4000h-6000h -> HL = リング内の位置
ring_ofs:
        ld      b,a
        ld      a,(ram_base)
        ld      c,a
        ld      a,b
        sub     c
        and     7
        rlca
        rlca
        rlca
        rlca
        rlca
        ld      de,-4000h
        add     hl,de
        add     a,h
        ld      h,a
        ret

; st_pos から ld_n バイトを iobuf へ。2 回読んで一致しなければ読み直す (3 回まで)
stream_read:
        ld      b,3
.try:   push    bc
        ld      de,iobuf
        call    sread_once
        jr      c,.f
        ld      de,iobuf2
        call    sread_once
        jr      c,.f
        ld      hl,iobuf
        ld      de,iobuf2
        ld      bc,(ld_n)
.cmp:   ld      a,(de)
        cp      (hl)
        jr      nz,.f
        inc     hl
        inc     de
        dec     bc
        ld      a,b
        or      c
        jr      nz,.cmp
        pop     bc
        or      a
        ret
.f:     pop     bc
        djnz    .try
        scf
        ret

; ファイルを開き直して st_pos から ld_n バイトを (DE) へ -> CY=失敗
sread_once:
        push    de
        ld      hl,sfcb0
        ld      de,sfcb
        ld      bc,37
        ldir
        ld      de,sfcb
        ld      c,F_OPEN
        call    BDOS
        pop     de
        or      a
        scf
        ret     nz
        ld      hl,1
        ld      (sfcb + 0Eh),hl
        ld      hl,(st_pos)
        ld      (sfcb + 21h),hl
        ld      a,(st_pos+2)
        ld      (sfcb + 23h),a
        xor     a
        ld      (sfcb + 24h),a
        ld      c,F_SETDTA
        call    BDOS
        ld      de,sfcb
        ld      hl,(ld_n)
        ld      c,F_RDBLK
        call    BDOS
        ld      (rd_n),hl
        ld      de,sfcb
        ld      c,F_CLOSE
        call    BDOS
        ld      hl,(rd_n)
        ld      de,(ld_n)
        or      a
        sbc     hl,de
        ret     z
        scf
        ret

; ---------------------------------------------------------------------------
; FCB
; ---------------------------------------------------------------------------
;  ファイルを開く前と閉じたあとに dos_flush する (ESERAMair のディスクは PC からも書き換わるため)
make_fcb:
        call    dos_flush
        push    hl
        ld      hl,fcb
        ld      (hl),0
        inc     hl
        ld      b,11
        ld      a,' '
.c:     ld      (hl),a
        inc     hl
        djnz    .c
        ld      b,37 - 12
        xor     a
.z:     ld      (hl),a
        inc     hl
        djnz    .z
        pop     hl
        ld      de,fcb + 1
        ld      b,8
.n:     ld      a,(hl)
        or      a
        ret     z
        cp      '.'
        jr      z,.ext
        call    upcase
        ld      (de),a
        inc     de
        inc     hl
        djnz    .n
.skip:  ld      a,(hl)
        or      a
        ret     z
        inc     hl
        cp      '.'
        jr      nz,.skip
        jr      .ext2
.ext:   inc     hl
.ext2:  ld      de,fcb + 9
        ld      b,3
.e:     ld      a,(hl)
        or      a
        ret     z
        call    upcase
        ld      (de),a
        inc     de
        inc     hl
        djnz    .e
        ret

fcb_setup:
        ld      hl,1
        ld      (fcb + 0Eh),hl  ; レコード長 1
        ld      hl,0
        ld      (fcb + 21h),hl  ; ランダムレコード 0
        ld      (fcb + 23h),hl
        ret

fcb_close:
        ld      de,fcb
        ld      c,F_CLOSE
        call    BDOS
        jp      dos_flush

; MSX-DOS2 で動いているとき (SD Mapper などでメモリが増えると Nextor は DOS2 になる) は、DOS2 が覚えている
;  FAT・フォルダ・中身を書き出してから捨てる (_FLUSH B=FFh すべてのドライブ, D=FFh 捨てる)。DOS1 では何もしない。
;  ESERAMair のディスクは PC からも書き換わるので、古い覚えのまま書くと PC が書いたファイルを壊すことがある
;  (2026-12-13 に ERA Launcher で AUTOEXEC.BAS が読めなくなった。ERA Launcher の airdeskq.inc の aq_flush と同じ)
;  A BC DE を壊す
dos_flush:
        ld      a,(dosver)
        or      a
        jr      nz,.k
        ld      b,0             ; DOS1 では B が変わらない
        ld      c,6Fh           ; _DOSVER
        call    BDOS
        ld      a,b
        cp      2
        ld      a,1
        jr      c,.s
        inc     a
.s:     ld      (dosver),a
.k:     cp      2
        ret     nz
        push    hl
        ld      b,0FFh
        ld      d,0FFh
        ld      c,5Fh           ; _FLUSH
        call    BDOS
        pop     hl
        ret
dosver: db      0               ; 0 = まだ調べていない、1 = DOS1、2 = DOS2

upcase: cp      'a'
        ret     c
        cp      'z' + 1
        ret     nc
        sub     20h
        ret

; DE の文字列が HL の先頭と一致 -> Z, HL は一致部分の後ろへ。不一致は NZ, HL そのまま
match:  push    hl
.l:     ld      a,(de)
        or      a
        jr      z,.ok
        cp      (hl)
        jr      nz,.ng
        inc     hl
        inc     de
        jr      .l
.ok:    inc     sp
        inc     sp
        ret
.ng:    pop     hl
        ld      a,1
        or      a
        ret

skip_word:
        ld      a,(hl)
        cp      '!'
        ret     c
        inc     hl
        jr      skip_word

skip_sp:
        ld      a,(hl)
        cp      ' '
        ret     nz
        inc     hl
        jr      skip_sp

; テキスト画面用 (グラフィック画面に切り替える前と後)
puts:   ld      a,(hl)
        or      a
        ret     z
        call    CHPUT
        inc     hl
        jr      puts

; ---------------------------------------------------------------------------
; MSX-MUSIC を探す
;  内蔵 (MSX2+ など): 4018h に "APRLOPLL"。I/O ポート 7Ch/7Dh はそのまま使える
;  FM-PAC カートリッジ: 401Ch に "PAC2OPLL"。7FF6h の bit0 を立てると I/O が有効になる
; ---------------------------------------------------------------------------
; ---------------------------------------------------------------------------
; SCC カートが無いとき: メモリマッパーのセグメントを 8 つ借りて、曲を読み込む場所にする
;  (MSX-DOS2 / Nextor のマッパー支援ルーチン。DOS1 やマッパーが小さいときは借りられず、演奏できないまま)
;  ブロック n = セグメント map_segs[n] の 4000h-5FFFh (カートの 8KB ブロックと同じ扱い)
; ---------------------------------------------------------------------------
ram_setup:
        ld      a,(HOKVLD)
        rrca
        ret     nc
        xor     a
        ld      h,a
        ld      l,a
        ld      de,0402h        ; マッパー支援ルーチンの表
        call    EXTBIO          ; -> B = 主マッパーのスロット、HL = 表 (無ければ 0 のまま)
        ld      a,h
        or      l
        ret     z
        ld      (map_tbl),hl
        ld      a,b
        ld      (map_slot),a
        call    scc_save_slots  ; orig_p1 (BASIC ROM) を控える
        ld      hl,map_segs
        ld      b,8
.a:     push    bc
        push    hl
        xor     a               ; ユーザー用
        ld      b,a             ; 主マッパーから
        ld      hl,(map_tbl)    ; ALL_SEG
        call    .jp
        pop     hl
        pop     bc
        jr      c,.fail
        ld      (hl),a
        inc     hl
        djnz    .a
        ld      hl,(map_tbl)    ; GET_P1: いまのページ1 のセグメント (戻すときに使う)
        ld      de,21h
        add     hl,de
        call    .jp
        ld      (map_p1),a
        ld      a,1
        ld      (ram_mode),a
        ld      (scc_ok),a
        xor     a
        ld      (ram_base),a
        ret
.fail:  ld      a,8             ; 借りられた分だけ返す
        sub     b
        jr      ram_free_n
.jp:    jp      (hl)

; 借りたセグメントを返す
ram_free:
        ld      a,(ram_mode)
        or      a
        ret     z
        xor     a
        ld      (ram_mode),a
        ld      a,8
; A = 返す数 (map_segs の先頭から)
ram_free_n:
        or      a
        ret     z
        ld      b,a
        ld      hl,map_segs
.f:     push    bc
        push    hl
        ld      a,(map_slot)
        ld      b,a
        ld      a,(hl)
        ld      hl,(map_tbl)    ; FRE_SEG
        inc     hl
        inc     hl
        inc     hl
        call    ram_setup.jp
        pop     hl
        pop     bc
        inc     hl
        djnz    .f
        ret

fm_detect:
        xor     a
        ld      (fm_ok),a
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
.sloop: ld      hl,4018h
        ld      de,str_aprl
        call    slot_cmp8
        jr      z,.found
        ld      hl,401Ch
        ld      de,str_pac2
        call    slot_cmp8
        jr      nz,.next
        ld      a,(det_id)      ; FM-PAC: I/O を有効にする
        ld      hl,7FF6h
        call    RDSLT
        or      1
        ld      e,a
        ld      a,(det_id)
        ld      hl,7FF6h
        call    WRSLT
.found: ld      a,1
        ld      (fm_ok),a
        ei
        ret
.next:  ld      a,(det_id)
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
        ei
        ret

; スロット det_id の HL から 8 バイトが DE の文字列と同じか -> Z
slot_cmp8:
        ld      b,8
.l:     push    bc
        push    de
        push    hl
        ld      a,(det_id)
        call    RDSLT
        pop     hl
        pop     de
        pop     bc
        ld      c,a
        ld      a,(de)
        cp      c
        ret     nz
        inc     hl
        inc     de
        djnz    .l
        xor     a
        ret

; 拡張されている基本スロットが番号だけで指定されたら -0 を補う
fix_slot_id:
        bit     7,a
        ret     nz
        and     3
        ld      c,a
        ld      e,a
        ld      d,0
        ld      hl,EXPTBL
        add     hl,de
        ld      a,(hl)
        and     80h
        or      c
        ret

; ###########################################################################
;  画面
; ###########################################################################
gfx_init:
        ld      a,(SCRMOD)
        ld      (sv_scrmod),a
        ld      hl,(FORCLR)
        ld      (sv_forbak),hl
        ld      a,(BDRCLR)
        ld      (sv_bdr),a
        ld      a,15
        ld      (FORCLR),a
        ld      a,1
        ld      (BAKCLR),a
        ld      (BDRCLR),a
        call    CHGCLR
        call    INIGRP
        call    DISSCR
        di
        xor     a               ; R#14 = 0 (VRAM 上位アドレス)
        out     (VDP_C),a
        ld      a,80h + 14
        out     (VDP_C),a
        ei
        ld      a,(MSXVER)
        or      a
        jr      z,.nopal
        ld      hl,pal_compo
        call    set_palette
.nopal: call    gen_tiles
        ld      a,1
        ld      (gfx_on),a
        ret

gfx_exit:
        ld      a,(gfx_on)
        or      a
        ret     z
        xor     a
        ld      (gfx_on),a
        ld      a,(MSXVER)
        or      a
        jr      z,.nopal
        ld      hl,pal_default
        call    set_palette
.nopal: ld      hl,(sv_forbak)
        ld      (FORCLR),hl
        ld      a,(sv_bdr)
        ld      (BDRCLR),a
        call    CHGCLR
        ld      a,(sv_scrmod)
        or      a
        jr      nz,.s1
        call    INITXT
        jr      .s2
.s1:    call    INIT32
.s2:    ld      a,(CNSDFG)
        or      a
        call    nz,DSPFNK
        ret

; HL = 32 バイト (16 色 x (0RRR0BBB, 00000GGG))
set_palette:
        di
        xor     a
        out     (VDP_C),a
        ld      a,80h + 16
        out     (VDP_C),a
        ld      bc,(32 << 8) | VDP_P
        otir
        ei
        ret

; HL = VRAM アドレスに書き込み開始 (DI のまま返る)
vwrite: di
        ld      a,l
        out     (VDP_C),a
        ld      a,h
        and     3Fh
        or      40h
        out     (VDP_C),a
        ret

; D=行 E=列 -> HL = 名前テーブルのアドレス
name_addr:
        ld      l,d
        ld      h,0
        add     hl,hl
        add     hl,hl
        add     hl,hl
        add     hl,hl
        add     hl,hl
        ld      a,l
        or      e
        ld      l,a
        ld      a,h
        add     a,NAMTBL >> 8
        ld      h,a
        ret

; D,E 位置から B 個、タイル A を並べる
fill_tiles:
        push    af
        call    name_addr
        call    vwrite
        pop     af
.l:     out     (VDP_D),a
        djnz    .l
        ei
        ret

put_tile:
        ld      b,1
        jr      fill_tiles

; HL=文字列 D,E=位置 B=幅 (足りない分は空白)
print_vfd:
        ld      c,0
        jr      print_at
print_panel:
        ld      c,1
print_at:
        push    hl
        call    name_addr
        call    vwrite
        pop     hl
.l:     ld      a,(hl)
        or      a
        jr      z,.pad
        inc     hl
        call    map_char
        out     (VDP_D),a
        djnz    .l
        ei
        ret
.pad:   ld      a,' '
        call    map_char
.p2:    out     (VDP_D),a
        djnz    .p2
        ei
        ret

; A=文字 C=0:表示管 1:パネル -> A=タイル
map_char:
        cp      20h
        jr      c,.q
        cp      80h
        jr      nc,.q
        inc     c
        dec     c
        ret     z
        cp      'a'
        jr      c,.u
        cp      'z' + 1
        jr      nc,.u
        sub     20h
.u:     cp      60h
        jr      nc,.q
        add     a,T_PANEL
        ret
.q:     ld      a,'?'
        inc     c
        dec     c
        ret     z
        ld      a,'?' + T_PANEL
        ret

; ---- タイル生成 (全 256 枚を 3 バンクへ) ----
gen_tiles:
        xor     a
.loop:  ld      (gt_t),a
        call    make_tile
        ld      a,(gt_t)
        call    write_tile
        ld      a,(gt_t)
        inc     a
        jr      nz,.loop
        ret

; A=タイル番号、tbuf の 8 バイト (形) + 8 バイト (色) を 3 バンクに書く
write_tile:
        ld      l,a
        ld      h,0
        add     hl,hl
        add     hl,hl
        add     hl,hl
        ld      b,3
.bank:  push    bc
        push    hl
        call    vwrite
        ld      de,tbuf
        call    out8
        pop     hl
        push    hl
        ld      bc,COLTBL
        add     hl,bc
        call    vwrite
        ld      de,tbuf + 8
        call    out8
        pop     hl
        ld      bc,800h
        add     hl,bc
        pop     bc
        djnz    .bank
        ei
        ret
out8:   ld      b,8
.l:     ld      a,(de)
        out     (VDP_D),a
        inc     de
        djnz    .l
        ret

; A=タイル番号 -> tbuf
make_tile:
        ld      c,a
        ld      hl,tbuf         ; 既定は黒
        ld      b,8
.z:     ld      (hl),0
        inc     hl
        djnz    .z
        ld      a,11h
        call    fill_color
        ld      a,c
        cp      DECOR_N
        jr      nc,.n1
        ld      l,a             ; 飾りタイル: decor_data から 16 バイト
        ld      h,0
        add     hl,hl
        add     hl,hl
        add     hl,hl
        add     hl,hl
        ld      de,decor_data
        add     hl,de
        ld      de,tbuf
        ld      bc,16
        ldir
        ret
.n1:    cp      32
        ret     c
        cp      128
        jr      nc,.n2
        ld      de,tbuf         ; 表示管の文字: シアン、背景は濃紺のガラス
        call    copy_glyph
        ld      a,23h
        jp      fill_color
.n2:    cp      192
        jr      nc,.n3
        sub     T_PANEL         ; パネル文字: 黒いボディにシルバー
        ld      de,tbuf
        call    copy_glyph
        ld      hl,body_colors
        ld      de,tbuf + 8
        ld      bc,8
        ldir
        ret
.n3:    cp      214
        jr      nc,.n4
        sub     T_BIG           ; 大きい数字
        ld      b,a
        srl     a
        cp      10
        jr      c,.dig
        ld      a,':' - '0'
.dig:   add     a,'0'
        ld      de,gbuf
        push    bc
        call    copy_glyph
        pop     bc
        ld      hl,gbuf
        bit     0,b
        jr      z,.top
        ld      hl,gbuf + 4
.top:   ld      de,tbuf
        ld      b,4
.dbl:   ld      a,(hl)
        ld      (de),a
        inc     de
        ld      (de),a
        inc     de
        inc     hl
        djnz    .dbl
        ld      a,43h           ; 大きい数字はアンバー
        jp      fill_color
.n4:    cp      T_METER
        ret     c
        cp      T_METER + 24
        ret     nc
        sub     T_METER
        jp      meter_tile

fill_color:
        ld      hl,tbuf + 8
        ld      b,8
.l:     ld      (hl),a
        inc     hl
        djnz    .l
        ret

; A=文字 DE=転送先 8 バイト (BIOS フォントから)
; ESERAMair の IP アドレスを TCP/IP UNAPI (ESERAMair の Nextor ドライバ、FW v1.4 から) で調べて
;  ipline に "ESERAMAIR 192.168.1.9" の形で入れる。UNAPI がない・ROM でない・エラー・0.0.0.0 なら
;  "ESERAMAIR ESERAM.LOCAL" (ERA Launcher の ip_get と同じ調べ方)
ip_get:
        ld      hl,str_ipname
        ld      de,ipline
        ld      bc,23
        ldir
        ld      a,(HOKVLD)
        rrca
        ret     nc
        call    .name
        xor     a
        ld      b,a
        ld      de,2222h
        call    EXTBIO          ; -> B = 見つかった数
        ld      a,b
        or      a
        ret     z
        call    .name           ; ARG がこわされていてもいいように置き直す
        ld      a,1
        ld      de,2222h
        call    EXTBIO          ; -> A = スロット、B = セグメント (FFh = ROM)、HL = 入口
        ld      (ipent),hl
        ld      c,a
        ld      a,h
        cp      0C0h
        jr      nc,.p3          ; ページ 3 なら直接呼ぶ
        ld      a,b
        inc     a
        ret     nz              ; マッパーの RAM にあるものは呼ばない
        push    hl
        pop     ix
        ld      h,c
        ld      l,0
        push    hl
        pop     iy
        ld      a,2             ; TCPIP_GET_IPINFO
        ld      b,1             ; 自分の IP アドレス
        call    CALSLT
        ei
        jr      .got
.p3:    ld      a,2
        ld      b,1
        call    .jp
.got:   or      a
        ret     nz              ; エラー
        ld      (ipraw),hl      ; L.H.E.D の順
        ld      (ipraw + 2),de
        ld      a,h
        or      l
        or      d
        or      e
        ret     z               ; まだ決まっていない (0.0.0.0)
        ld      hl,ipraw
        ld      de,ipline + 10  ; "ESERAMAIR " のあと
        ld      b,4
.o:     ld      a,(hl)
        push    hl
        ld      c,0             ; 0 を書くのは、上の桁を書いたあとだけ
        ld      h,100
        call    .dig
        ld      h,10
        call    .dig
        add     a,'0'
        ld      (de),a
        inc     de
        ld      a,'.'
        ld      (de),a
        inc     de
        pop     hl
        inc     hl
        djnz    .o
        dec     de
        xor     a
        ld      (de),a          ; 最後の "." を消す
        ret
; A を H で割った商を 1 桁書く (上の桁がなく 0 なら書かない) -> A = 余り
.dig:   ld      l,'0'
.d:     cp      h
        jr      c,.w
        sub     h
        inc     l
        jr      .d
.w:     push    af
        ld      a,l
        cp      '0'
        jr      nz,.put
        ld      a,c
        or      a
        jr      z,.skip
        ld      a,l
.put:   ld      (de),a
        inc     de
        ld      c,1
.skip:  pop     af
        ret
.name:  ld      hl,str_tcpip
        ld      de,ARG
        ld      bc,7
        ldir
        ret
.jp:    ld      hl,(ipent)
        jp      (hl)

copy_glyph:
        ld      l,a
        ld      h,0
        add     hl,hl
        add     hl,hl
        add     hl,hl
        push    de
        ld      de,(CGTABL)
        add     hl,de
        pop     de
        ld      bc,8
        ldir
        ret

; A = 0..23 : zone(0 緑/1 黄/2 赤) x8 + half(左/右) x4 + combo(bit1=上 bit0=下 点灯)
meter_tile:
        ld      c,a
        ld      a,7Fh
        bit     2,c
        jr      z,.l
        ld      a,0FEh
.l:     ld      hl,tbuf
        ld      (hl),a
        inc     hl
        ld      (hl),a
        inc     hl
        ld      (hl),a
        inc     hl
        ld      (hl),0
        inc     hl
        ld      (hl),a
        inc     hl
        ld      (hl),a
        inc     hl
        ld      (hl),a
        inc     hl
        ld      (hl),0
        ld      a,c
        rrca
        rrca
        rrca
        and     3
        add     a,6             ; 6=緑 7=黄 8=赤
        ld      e,a
        ld      a,9             ; 消灯セグメント (暗い紺)
        bit     1,c
        jr      z,.t
        ld      a,e
.t:     rlca
        rlca
        rlca
        rlca
        or      3
        ld      (tbuf + 8),a
        ld      (tbuf + 9),a
        ld      (tbuf + 10),a
        ld      a,9
        bit     0,c
        jr      z,.b
        ld      a,e
.b:     rlca
        rlca
        rlca
        rlca
        or      3
        ld      (tbuf + 12),a
        ld      (tbuf + 13),a
        ld      (tbuf + 14),a
        ld      a,33h
        ld      (tbuf + 11),a
        ld      (tbuf + 15),a
        ret

; ---- 固定部分の描画 ----
draw_static:
        ld      d,0
.r:     push    de
        ld      e,0
        ld      b,1
        ld      a,T_SIDE_L
        call    fill_tiles
        pop     de
        push    de
        ld      e,1
        ld      b,30
        ld      a,T_SILVER
        call    fill_tiles
        pop     de
        push    de
        ld      e,31
        ld      b,1
        ld      a,T_SIDE_R
        call    fill_tiles
        pop     de
        inc     d
        ld      a,d
        cp      24
        jr      c,.r

        ld      de,0001h
        ld      b,30
        ld      a,T_BEVTOP
        call    fill_tiles
        ld      de,0102h
        ld      hl,str_brand
        ld      b,28
        call    print_panel
        ld      de,0201h
        ld      b,30
        ld      a,T_CHROME
        call    fill_tiles
        ld      de,0301h        ; 表示管の窓 (行 3-10)
        ld      bc,0A1Eh
        call    draw_frame
        ld      de,0C01h        ; メーターの窓 (行 12-21)
        ld      bc,151Eh
        call    draw_frame

        ld      de,(ROW_LED << 8) | COL_LED_PLAY + 1
        ld      hl,str_play
        ld      b,4
        call    print_panel
        ld      de,(ROW_LED << 8) | COL_LED_LOAD + 1
        ld      hl,str_load
        ld      b,4
        call    print_panel
        ld      de,(ROW_LED << 8) | COL_LED_DISK + 1
        ld      hl,str_disk
        ld      b,4
        call    print_panel
        ld      de,(ROW_LED << 8) | 23
        ld      hl,str_esc
        ld      b,7
        call    print_panel
        call    led_play_off
        ld      a,T_LEDA0
        call    led_load
        ld      a,T_LEDG0
        call    led_disk
        ; カートの情報
        ld      de,cartbuf
        ld      a,(ram_mode)    ; カートなし、メモリマッパーで FM・PSG だけ
        or      a
        jr      z,.cx
        ld      hl,str_nocart
        call    strcpy
        ld      hl,str_rampsg
        ld      a,(fm_ok)
        or      a
        jr      z,.cr
        ld      hl,str_ramfm
.cr:    call    strcpy
        jr      .c2
.cx:    ld      a,(scc_ok)
        or      a
        jr      nz,.c0
        ld      hl,str_nocart   ; "NO SCC CART" / "SCC CART  NO RAM"
        ld      a,(scc_err)
        cp      SCCE_NORAM
        jr      nz,.c3
        ld      hl,str_cartnoram
.c3:    call    strcpy
        jr      .c4
.c0:    ld      hl,str_cart
        call    strcpy
        ld      hl,str_snatcher
        ld      a,(ram_base)
        or      a
        jr      z,.c1
        ld      hl,str_sdsnatcher
.c1:    call    strcpy
        ld      hl,str_slot
        call    strcpy
        ld      a,(scc_slot)
        and     3
        add     a,'0'
        ld      (de),a
        inc     de
        xor     a
        ld      (de),a
.c4:    ld      a,(fm_ok)       ; MSX-MUSIC があれば "FM" も表示
        or      a
        jr      z,.c2
        ld      hl,str_fm
        call    strcpy
.c2:
        ld      de,(ROW_CART << 8) | 2
        ld      hl,cartbuf
        ld      b,28
        jp      print_panel

; HL -> DE (0 終端をコピー, DE は終端の位置で止まる)
strcpy: ld      a,(hl)
        ld      (de),a
        or      a
        ret     z
        inc     hl
        inc     de
        jr      strcpy

; D=上の行 E=左の列 B=下の行 C=右の列
draw_frame:
        ld      (fr_tl),de
        ld      (fr_br),bc
        ld      a,T_FTL
        call    put_tile
        ld      de,(fr_tl)
        inc     e
        call    frame_width
        ld      a,T_FT
        call    fill_tiles
        ld      de,(fr_tl)
        ld      a,(fr_br)       ; 右の列
        ld      e,a
        ld      a,T_FTR
        call    put_tile
        ld      de,(fr_tl)
.mid:   inc     d
        ld      a,(fr_br + 1)   ; 下の行
        cp      d
        jr      z,.bot
        push    de
        ld      a,T_FL
        call    put_tile
        pop     de
        push    de
        inc     e
        call    frame_width
        ld      a,T_BLACK
        call    fill_tiles
        pop     de
        push    de
        ld      a,(fr_br)
        ld      e,a
        ld      a,T_FR
        call    put_tile
        pop     de
        jr      .mid
.bot:   push    de
        ld      a,T_FBL
        call    put_tile
        pop     de
        push    de
        inc     e
        call    frame_width
        ld      a,T_FB
        call    fill_tiles
        pop     de
        ld      a,(fr_br)
        ld      e,a
        ld      a,T_FBR
        jp      put_tile

; B = 右の列 - 左の列 - 1
frame_width:
        ld      a,(fr_tl)       ; 左の列
        ld      b,a
        ld      a,(fr_br)
        sub     b
        dec     a
        ld      b,a
        ret

; ---- ランプ ----
led_play_off:
        ld      a,T_LEDR0
led_play:
        ld      de,(ROW_LED << 8) | COL_LED_PLAY
        jp      put_tile
led_load:
        ld      de,(ROW_LED << 8) | COL_LED_LOAD
        jp      put_tile
led_disk:
        ld      de,(ROW_LED << 8) | COL_LED_DISK
        jp      put_tile

; HL=状態の文字列 A=アイコン
set_status:
        push    hl
        ld      de,(ROW_STATUS << 8) | 3
        call    put_tile
        pop     hl
        ld      de,(ROW_STATUS << 8) | 5
        ld      b,16
        jp      print_vfd

clear_song_info:
        ld      hl,0
        call    draw_big_secs
        xor     a
        call    draw_loops
        ld      de,((ROW_BIG + 1) << 8) | 9
        ld      hl,str_empty
        ld      b,8
        call    print_vfd
        xor     a
        ld      (mq_len),a
        ld      hl,str_empty
        ld      de,(ROW_TITLE << 8) | 2
        ld      b,28
        call    print_vfd
        ld      hl,ipline       ; 曲がないときは ESERAMair の IP (PC のアプリが eseram.local でつながらないときに使う)
        ld      de,(ROW_GAME << 8) | 2
        ld      b,28
        call    print_vfd
        ld      hl,str_empty
        ld      de,(ROW_STATUS << 8) | 25
        ld      b,4
        call    print_vfd
        ld      hl,str_source
        ld      de,(ROW_BIG << 8) | 20
        ld      b,8
        call    print_vfd
        ld      hl,str_empty
        ld      de,((ROW_BIG + 1) << 8) | 20
        ld      b,10
        jp      print_vfd

; 曲を読み込んだ後の表示
show_song_info:
        ld      hl,0
        call    draw_big_secs
        ld      a,(loop_cnt)
        call    draw_loops
        ; 全体の長さ "/ m:ss"
        ld      a,'/'
        ld      (sbuf),a
        ld      a,' '
        ld      (sbuf + 1),a
        ld      hl,(song_frames)
        ld      a,h
        or      l
        jr      nz,.len
        ld      hl,str_nolen
        ld      de,sbuf + 2
        call    strcpy
        jr      .lenp
.len:   ld      c,60
        call    div_hl_c
        ld      de,sbuf + 2
        call    fmt_time
.lenp:  ld      hl,sbuf
        ld      de,((ROW_BIG + 1) << 8) | 9
        ld      b,8
        call    print_vfd
        ; 曲名 (1 行。長いときは横に流れる) とゲーム名
        call    title_start
        ld      hl,game
        ld      de,(ROW_GAME << 8) | 2
        ld      b,28
        call    print_vfd
        ; 音源 ("SCC+FM+PSG" など)
        ld      de,sbuf
        xor     a
        ld      (de),a
        ld      a,(hdr_flags)
        ld      c,a
        bit     1,c
        ld      hl,str_src_scc
        call    nz,src_add
        bit     2,c
        ld      hl,str_src_fm
        call    nz,src_add
        bit     0,c
        ld      hl,str_src_psg
        call    nz,src_add
        ld      hl,sbuf
        ld      de,((ROW_BIG + 1) << 8) | 20
        ld      b,10
        call    print_vfd
        ; ループ
        ld      hl,str_empty
        ld      de,(loop_off)
        ld      a,d
        and     e
        inc     a
        jr      z,.lp
        ld      hl,str_loop
.lp:    ld      de,(ROW_STATUS << 8) | 25
        ld      b,4
        jp      print_vfd

; ---------------------------------------------------------------------------
; 曲名の表示: 28 文字を超えると、最初に 2 秒止まってから右から左へ流れる
; ---------------------------------------------------------------------------
MQ_W        equ 28
MQ_GAP      equ 4           ; 末尾と先頭の間の空白
MQ_PAUSE    equ 120         ; 先頭で止まるフレーム数
MQ_SPEED    equ 10          ; 1 文字進むフレーム数

title_start:
        ld      hl,title
        ld      c,0
.l:     ld      a,(hl)
        or      a
        jr      z,.e
        inc     hl
        inc     c
        jr      .l
.e:     ld      a,c
        ld      (mq_len),a
        xor     a
        ld      (mq_off),a
        ld      a,MQ_PAUSE
        ld      (mq_wait),a
        jr      title_draw

marquee_tick:
        ld      a,(mq_len)
        cp      MQ_W + 1
        ret     c               ; 28 文字以内なら流さない
        ld      a,(mq_wait)
        or      a
        jr      z,.go
        dec     a
        ld      (mq_wait),a
        ret
.go:    ld      a,MQ_SPEED
        ld      (mq_wait),a
        ld      a,(mq_len)
        add     a,MQ_GAP
        ld      b,a
        ld      a,(mq_off)
        inc     a
        cp      b
        jr      c,.s
        xor     a
.s:     ld      (mq_off),a
        or      a
        jr      nz,title_draw
        ld      a,MQ_PAUSE      ; 先頭に戻ったらまた止める
        ld      (mq_wait),a
title_draw:
        ld      a,(mq_len)      ; 一周の長さ (流さないときは折り返さない)
        cp      MQ_W + 1
        ld      a,0FFh
        jr      c,.cy
        ld      a,(mq_len)
        add     a,MQ_GAP
.cy:    ld      (mq_cyc),a
        ld      de,(ROW_TITLE << 8) | 2
        call    name_addr
        call    vwrite
        ld      a,(mq_off)
        ld      c,a
        ld      b,MQ_W
.l:     ld      a,c
        ld      hl,mq_len
        cp      (hl)            ; c >= 長さ なら空白
        ld      a,' '
        jr      nc,.sp
        ld      e,c
        ld      d,0
        ld      hl,title
        add     hl,de
        ld      a,(hl)
.sp:    push    bc
        ld      c,0
        call    map_char
        pop     bc
        out     (VDP_D),a
        inc     c
        ld      a,(mq_cyc)
        cp      c
        jr      nz,.n
        ld      c,0
.n:     djnz    .l
        ei
        ret

; 音源名を sbuf の後ろに足す (2 つ目からは "+" でつなぐ)。DE=今の終わり、C は保存
src_add:
        push    hl
        ld      hl,sbuf
        or      a
        sbc     hl,de
        pop     hl
        jr      z,.first
        ld      a,'+'
        ld      (de),a
        inc     de
.first: jp      strcpy

; A = ループした回数 -> 経過時間の横 (ROW_BIG, 9) に "1 LOOP" / "2 LOOPS"。0 なら消す
draw_loops:
        ld      (loop_last),a
        ld      de,sbuf
        or      a
        jr      z,.e
        push    af
        ld      c,0
        ld      h,100
        call    ip_get.dig
        ld      h,10
        call    ip_get.dig
        add     a,'0'
        ld      (de),a
        inc     de
        ld      hl,str_loopn
        call    strcpy
        pop     af
        cp      2
        jr      c,.p
        ld      a,'S'
        ld      (de),a
        inc     de
        xor     a
.e:     ld      (de),a
.p:     ld      hl,sbuf
        ld      de,(ROW_BIG << 8) | 9
        ld      b,8
        jp      print_vfd

; 経過時間の更新 (秒が変わったときだけ描く)
time_update:
        ld      a,(playing)
        or      a
        ret     z
        ld      a,(loop_cnt)    ; ループした回数が変わったら描く
        ld      hl,loop_last
        cp      (hl)
        call    nz,draw_loops
        di
        ld      hl,(play_count)
        ei
        ld      c,60
        call    div_hl_c
        ld      de,(last_secs)
        or      a
        sbc     hl,de
        add     hl,de
        ret     z
        ld      (last_secs),hl
        ; fall through

; HL = 秒 -> 大きな " m:ss" を (ROW_BIG, 3) に
draw_big_secs:
        ld      de,sbuf
        call    fmt_time
        ld      de,(ROW_BIG << 8) | 3
        call    name_addr
        call    vwrite
        ld      hl,sbuf
        ld      b,5
.t:     ld      a,(hl)
        call    big_tile
        out     (VDP_D),a
        inc     hl
        djnz    .t
        ei
        ld      de,((ROW_BIG + 1) << 8) | 3
        call    name_addr
        call    vwrite
        ld      hl,sbuf
        ld      b,5
.b:     ld      a,(hl)
        call    big_tile
        or      a
        jr      z,.bs
        inc     a
.bs:    out     (VDP_D),a
        inc     hl
        djnz    .b
        ei
        ret

; A=文字 -> 大きい数字の上半分タイル (空白は 0)
big_tile:
        cp      ' '
        jr      nz,.n
        xor     a
        ret
.n:     cp      ':'
        jr      nz,.d
        ld      a,10
        jr      .x
.d:     sub     '0'
.x:     add     a,a
        add     a,T_BIG
        ret

; HL = 秒 -> (DE) に " m:ss" / "mm:ss" + 0
fmt_time:
        push    de
        ld      c,60
        call    div_hl_c        ; HL=分 A=秒
        ld      b,a
        ld      a,l
        cp      100
        jr      c,.m
        ld      a,99
.m:     call    two_digits
        pop     hl
        ld      a,d
        cp      '0'
        jr      nz,.t
        ld      a,' '
.t:     ld      (hl),a
        inc     hl
        ld      (hl),e
        inc     hl
        ld      (hl),':'
        inc     hl
        ld      a,b
        call    two_digits
        ld      (hl),d
        inc     hl
        ld      (hl),e
        inc     hl
        ld      (hl),0
        ret

; A (0-99) -> D=十の位 E=一の位 (文字)
two_digits:
        ld      d,'0'
.l:     cp      10
        jr      c,.e
        sub     10
        inc     d
        jr      .l
.e:     add     a,'0'
        ld      e,a
        ret

; HL / C -> HL 商, A 余り
div_hl_c:
        xor     a
        ld      b,16
.l:     add     hl,hl
        rla
        jr      c,.s
        cp      c
        jr      c,.n
.s:     sub     c
        inc     l
.n:     djnz    .l
        ret

; ---------------------------------------------------------------------------
; レベルメーター
;  各チャンネルの音量 (SCC 5ch + PSG 3ch) を目標値に、発音の瞬間に少し跳ね上げ、
;  ゆっくり落とす。ピークは 40 フレーム保持してから落ちる。
;  meter_st: 1ch 5 バイト = 表示値(0-60), ピーク, 保持, 前回の点灯数, 前回のピーク
; ---------------------------------------------------------------------------
meter_update:
        di
        ld      a,(sh_trig)
        ld      (mu_trig),a
        ld      hl,(sh_ftrig)
        ld      (mu_ftrig),hl
        xor     a
        ld      (sh_trig),a
        ld      h,a
        ld      l,a
        ld      (sh_ftrig),hl
        ei
        ld      ix,meter_st
        ld      c,0
.ch:    push    bc
        ld      hl,mt_src       ; このバーに出す音源
        ld      e,c
        ld      d,0
        add     hl,de
        ld      a,(hl)
        cp      0FFh
        jp      z,.next         ; 使わないバー
        ld      (mu_src),a
        call    chan_level      ; A = 0-15
        add     a,a
        add     a,a
        ld      (mu_tgt),a      ; 目標 x4
        ld      b,a
        ld      a,(ix+0)
        sub     2
        jr      nc,.d1
        xor     a
.d1:    cp      b
        jr      nc,.d2
        ld      a,b
.d2:    ld      e,a
        ld      a,(mu_src)
        call    src_trig
        jr      z,.d3
        ld      a,(mu_tgt)      ; 発音: 目標 + 1 段だけ跳ね上げ
        add     a,4
        cp      61
        jr      c,.d4
        ld      a,60
.d4:    cp      e
        jr      c,.d3
        ld      e,a
.d3:    ld      (ix+0),e
        ld      l,e             ; 点灯数 = 表示値 x 15 / 64 (0-14)
        ld      h,0
        ld      d,h
        add     hl,hl
        add     hl,hl
        add     hl,hl
        add     hl,hl
        or      a
        sbc     hl,de
        add     hl,hl
        add     hl,hl
        ld      d,h
        ld      a,d             ; ピーク
        cp      (ix+1)
        jr      c,.below
        ld      (ix+1),a
        ld      (ix+2),40
        jr      .pk
.below: ld      a,(ix+2)
        or      a
        jr      z,.fall
        dec     (ix+2)
        jr      .pk
.fall:  ld      a,(mu_frame)
        and     3
        jr      nz,.pk
        dec     (ix+1)
.pk:    ld      a,d
        cp      (ix+3)
        jr      nz,.draw
        ld      a,(ix+1)
        cp      (ix+4)
        jr      z,.next
.draw:  ld      (ix+3),d
        ld      a,(ix+1)
        ld      (ix+4),a
        pop     bc
        push    bc
        ld      a,c
        call    draw_bar
.next:  pop     bc
        ld      de,5
        add     ix,de
        inc     c
        ld      a,c
        cp      MT_BARS
        jp      c,.ch
        ld      hl,mu_frame
        inc     (hl)
        ret

; A=音源 (0-4 SCC, 5-7 PSG, 8-16 FM) -> A=音量 0-15
chan_level:
        ld      b,a
        ld      a,(playing)
        or      a
        ret     z
        ld      a,b
        cp      8
        jr      nc,.fm
        cp      5
        jr      nc,.psg
        ld      e,a
        ld      d,0
        ld      hl,sh_vol
        add     hl,de
        ld      c,(hl)
        call    bit_mask
        ld      hl,sh_en
        and     (hl)
        ret     z
        ld      a,c
        and     0Fh
        ret
.psg:   sub     5
        ld      b,a
        ld      e,a
        ld      d,0
        ld      hl,sh_pvol
        add     hl,de
        ld      c,(hl)
        ld      a,b
        call    bit_mask
        ld      e,a
        ld      a,b
        add     a,3
        call    bit_mask
        or      e
        ld      e,a             ; トーン/ノイズの OFF ビット
        ld      a,(sh_mix)
        and     e
        cp      e
        jr      nz,.on
        xor     a               ; 両方 OFF なら鳴っていない
        ret
.on:    ld      a,c
        bit     4,a
        jr      z,.v
        ld      a,12            ; エンベロープ使用時はおおよその値
        ret
.v:     and     0Fh
        ret
.fm:    sub     8               ; FM: キーオン中なら 15 - 音量 (音量 0 が最大)
        ld      e,a
        ld      d,0
        ld      hl,sh_fkey
        add     hl,de
        ld      a,(hl)
        or      a
        ret     z
        ld      hl,sh_fvol
        add     hl,de
        ld      a,(hl)
        and     0Fh
        ld      b,a
        ld      a,15
        sub     b
        ret

; A=音源 -> NZ = 今回のフレームで発音した
src_trig:
        cp      8
        jr      nc,.fm
        call    bit_mask
        ld      hl,mu_trig
        and     (hl)
        ret
.fm:    sub     8
        cp      8
        jr      nc,.f9
        call    bit_mask
        ld      hl,mu_ftrig
        and     (hl)
        ret
.f9:    ld      a,(mu_ftrig + 1)
        and     1
        ret

; ---------------------------------------------------------------------------
; メーターの並び: 曲が使う音源に合わせて 9 本のバーの中身とラベルを決める
;   A = ヘッダのフラグ (bit1=SCC, bit2=FM)
;   SCC のみ: S1-S5 PA-PC   FM のみ: F1-F9   SCC+FM: S1-S5 F1-F4
; ---------------------------------------------------------------------------
MT_BARS     equ 9

set_meter_layout:
        ld      hl,mt_scc
        bit     2,a
        jr      z,.sel
        ld      hl,mt_fm
        bit     1,a
        jr      z,.sel
        ld      hl,mt_sccfm
.sel:   ld      de,mt_src
        ld      bc,MT_BARS
        ldir
        ld      hl,meter_st     ; 表示値を初期化 (前回の点灯数を FFh にして描き直させる)
        ld      b,MT_BARS
.ini:   ld      (hl),0
        inc     hl
        ld      (hl),0
        inc     hl
        ld      (hl),0
        inc     hl
        ld      (hl),0FFh
        inc     hl
        ld      (hl),0
        inc     hl
        djnz    .ini
        ld      hl,mlbl         ; ラベル "S1 S2 ..." を作る
        ld      de,mt_src
        ld      b,MT_BARS
.lb:    ld      a,(de)
        inc     de
        push    de
        push    bc
        call    src_label       ; -> D,E = 2 文字
        ld      (hl),d
        inc     hl
        ld      (hl),e
        inc     hl
        ld      (hl),' '
        inc     hl
        pop     bc
        pop     de
        djnz    .lb
        ld      (hl),0
        ld      hl,mlbl
        ld      de,((ROW_METER + 7) << 8) | 3
        ld      b,27
        call    print_vfd
        ld      c,0             ; 使わないバーは消しておく
.bl:    ld      hl,mt_src
        ld      e,c
        ld      d,0
        add     hl,de
        ld      a,(hl)
        cp      0FFh
        jr      nz,.bn
        push    bc
        ld      a,c
        call    bar_col
        ld      e,a
        ld      d,ROW_METER
.br:    push    de
        ld      b,2
        ld      a,T_BLACK
        call    fill_tiles
        pop     de
        inc     d
        ld      a,d
        cp      ROW_METER + 7
        jr      c,.br
        pop     bc
.bn:    inc     c
        ld      a,c
        cp      MT_BARS
        jr      c,.bl
        ret

; A=音源 -> D,E = ラベルの 2 文字
src_label:
        cp      0FFh
        jr      nz,.n
        ld      de,2020h
        ret
.n:     cp      5
        jr      nc,.p
        add     a,'1'
        ld      e,a
        ld      d,'S'
        ret
.p:     cp      8
        jr      nc,.f
        sub     5
        add     a,'A'
        ld      e,a
        ld      d,'P'
        ret
.f:     sub     8
        add     a,'1'
        ld      e,a
        ld      d,'F'
        ret

; A=バーの番号 -> A=列 (3 + 番号 x 3)
bar_col:
        ld      b,a
        add     a,a
        add     a,b
        add     a,3
        ret

mt_scc:         db 0, 1, 2, 3, 4, 5, 6, 7, 0FFh
mt_fm:          db 8, 9, 10, 11, 12, 13, 14, 15, 16
mt_sccfm:       db 0, 1, 2, 3, 4, 8, 9, 10, 11

; A=バーの番号 D=点灯数 (ix+1)=ピーク -> バーを描く
draw_bar:
        call    bar_col
        ld      e,a
        ld      a,d
        ld      (db_n),a
        ld      a,(ix+1)
        ld      (db_peak),a
        ld      d,ROW_METER
        ld      c,14            ; この行の上側のセグメント番号
.row:   push    de
        push    bc
        call    name_addr
        call    vwrite
        pop     bc
        ld      b,0
        ld      a,c
        call    seg_on
        jr      z,.t0
        set     1,b
.t0:    ld      a,c
        dec     a
        call    seg_on
        jr      z,.t1
        set     0,b
.t1:    pop     de
        push    de
        ld      a,d
        sub     ROW_METER       ; 0=赤 1-2=黄 3-6=緑
        jr      nz,.y
        ld      a,2 * 8
        jr      .z
.y:     cp      3
        ld      a,1 * 8
        jr      c,.z
        xor     a
.z:     add     a,T_METER
        add     a,b
        out     (VDP_D),a
        add     a,4
        out     (VDP_D),a
        ei
        pop     de
        inc     d
        dec     c
        dec     c
        ld      a,d
        cp      ROW_METER + 7
        jr      c,.row
        ret

; A=セグメント番号 (1-14) -> NZ=点灯
seg_on: ld      l,a
        ld      a,(db_n)
        cp      l
        jr      nc,.on
        ld      a,(db_peak)
        cp      l
        jr      z,.pk
        xor     a
        ret
.pk:    or      a
        ret
.on:    or      1
        ret

bit_mask:
        push    hl
        ld      hl,bit_tab
        add     a,l
        ld      l,a
        jr      nc,.n
        inc     h
.n:     ld      a,(hl)
        pop     hl
        ret

; ---------------------------------------------------------------------------
; データ
; ---------------------------------------------------------------------------
bit_tab:        db 1, 2, 4, 8, 16, 32, 64, 128
body_colors:    db 0DAh, 0DAh, 0DAh, 0DAh, 0DAh, 0DAh, 0DAh, 0DAh   ; パネル文字の色 (黒いボディにシルバー)

; 色 (MSX2 以降)
;   1 黒  2 表示管の文字 (シアン)  3 表示窓のガラス (濃紺)  4 アンバー  5 ランプ消灯 (暗い赤)
;   6 メーター下 (青)  7 メーター中 (白っぽいシアン)  8 メーター上 (オレンジがかった赤)
;   9 メーター消灯  10 ボディ (ほぼ黒)  11 ボディの細線  12 枠のグレー  13 シルバー  14 赤ランプ  15 白
pal_compo:
        db 00h,0, 00h,0, 27h,6, 01h,0, 70h,4, 20h,0, 17h,4, 47h,7
        db 70h,2, 02h,1, 11h,1, 22h,2, 33h,3, 66h,6, 70h,0, 77h,7
pal_default:                    ; MSX2 の標準パレット
        db 00h,0, 00h,0, 11h,6, 33h,7, 17h,1, 27h,3, 51h,1, 27h,6
        db 71h,1, 73h,3, 61h,6, 64h,6, 11h,4, 65h,2, 55h,5, 77h,7

; 飾りタイル: 8 バイト (形) + 8 バイト (色 = 前景<<4 | 背景)
;   ボディは 4 ラインごとに少し明るい線 (ヘアライン風)。行 3 と 7 の背景が 11、他は 10。
decor_data:
        db 0, 0, 0, 0, 0, 0, 0, 0                                   ; 0 表示窓のガラス
        db 33h, 33h, 33h, 33h, 33h, 33h, 33h, 33h
        db 0, 0, 0, 0, 0, 0, 0, 0                                   ; 1 ボディ
        db 0DAh, 0DAh, 0DAh, 0DAh, 0DAh, 0DAh, 0DAh, 0DAh
        db 0FFh, 0FFh, 0, 0, 0, 0, 0, 0                             ; 2 上の縁 (ハイライト)
        db 0FAh, 0CAh, 0DAh, 0DAh, 0DAh, 0DAh, 0DAh, 0DAh
        db 0, 0, 0, 0, 0, 0, 0FFh, 0FFh                             ; 3 下の縁
        db 0DAh, 0DAh, 0DAh, 0DAh, 0DAh, 0DAh, 0CAh, 01Ah
        db 0, 0, 0, 0FFh, 0FFh, 0, 0, 0                             ; 4 区切りの溝
        db 0DAh, 0DAh, 0DAh, 0CAh, 01Ah, 0DAh, 0DAh, 0DAh
        db 01h, 01h, 01h, 01h, 01h, 01h, 01h, 01h                   ; 5 左側面 (内側にグレーの縁)
        db 0C1h, 0C1h, 0C1h, 0C1h, 0C1h, 0C1h, 0C1h, 0C1h
        db 0FFh, 0FFh, 0C0h, 0C0h, 0C0h, 0C0h, 0C0h, 0C0h           ; 6 枠 左上 (上は影、下は明るく = へこんだ窓)
        db 13h, 13h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h
        db 0FFh, 0FFh, 0, 0, 0, 0, 0, 0                             ; 7 枠 上
        db 13h, 13h, 33h, 33h, 33h, 33h, 33h, 33h
        db 0FFh, 0FFh, 03h, 03h, 03h, 03h, 03h, 03h                 ; 8 枠 右上
        db 13h, 13h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h
        db 0C0h, 0C0h, 0C0h, 0C0h, 0C0h, 0C0h, 0C0h, 0C0h           ; 9 枠 左
        db 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h
        db 03h, 03h, 03h, 03h, 03h, 03h, 03h, 03h                   ; 10 枠 右
        db 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h
        db 0C0h, 0C0h, 0C0h, 0C0h, 0C0h, 0C0h, 0FFh, 0FFh           ; 11 枠 左下
        db 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0C3h, 0D3h
        db 0, 0, 0, 0, 0, 0, 0FFh, 0FFh                             ; 12 枠 下
        db 33h, 33h, 33h, 33h, 33h, 33h, 0C3h, 0D3h
        db 03h, 03h, 03h, 03h, 03h, 03h, 0FFh, 0FFh                 ; 13 枠 右下
        db 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0B3h, 0C3h, 0D3h
        db 0, 3Ch, 7Eh, 7Eh, 7Eh, 7Eh, 3Ch, 0                       ; 14 赤ランプ 消
        db 05Ah, 05Ah, 05Ah, 05Ah, 05Ah, 05Ah, 05Ah, 05Ah
        db 0, 3Ch, 7Eh, 7Eh, 7Eh, 7Eh, 3Ch, 0                       ; 15 赤ランプ 点
        db 0EAh, 0EAh, 0EAh, 0EAh, 0EAh, 0EAh, 0EAh, 0EAh
        db 0, 3Ch, 7Eh, 7Eh, 7Eh, 7Eh, 3Ch, 0                       ; 16 青ランプ 点
        db 06Ah, 06Ah, 06Ah, 06Ah, 06Ah, 06Ah, 06Ah, 06Ah
        db 0, 3Ch, 7Eh, 7Eh, 7Eh, 7Eh, 3Ch, 0                       ; 17 青ランプ 消
        db 09Ah, 09Ah, 09Ah, 09Ah, 09Ah, 09Ah, 09Ah, 09Ah
        db 0, 3Ch, 7Eh, 7Eh, 7Eh, 7Eh, 3Ch, 0                       ; 18 アンバーランプ 点
        db 04Ah, 04Ah, 04Ah, 04Ah, 04Ah, 04Ah, 04Ah, 04Ah
        db 0, 3Ch, 7Eh, 7Eh, 7Eh, 7Eh, 3Ch, 0                       ; 19 アンバーランプ 消
        db 05Ah, 05Ah, 05Ah, 05Ah, 05Ah, 05Ah, 05Ah, 05Ah
        db 0Ch, 0Eh, 00Ah, 08h, 08h, 38h, 78h, 30h                   ; 20 音符
        db 23h, 23h, 23h, 23h, 23h, 23h, 23h, 23h
        db 40h, 60h, 70h, 78h, 70h, 60h, 40h, 0                     ; 21 再生
        db 23h, 23h, 23h, 23h, 23h, 23h, 23h, 23h
        db 0, 7Ch, 7Ch, 7Ch, 7Ch, 7Ch, 0, 0                         ; 22 停止
        db 23h, 23h, 23h, 23h, 23h, 23h, 23h, 23h
        db 80h, 80h, 80h, 80h, 80h, 80h, 80h, 80h                   ; 23 右側面
        db 0C1h, 0C1h, 0C1h, 0C1h, 0C1h, 0C1h, 0C1h, 0C1h
fn_req:         db "AIRDECK.REQ", 0
fn_dreq:        db "AIRDESK.REQ", 0
fn_dsts:        db "AIRDESK.STS", 0
str_dmagic:     db "AIRDESK ", 0
str_quit:       db "QUIT", 0
str_hold:       db "HOLD", 0
str_busy:       db "BUSY", 0
str_ok:         db "OK", 0
str_magic:      db "AIRDECK ", 0
str_play:       db "PLAY", 0
str_stop:       db "STOP", 0
str_scm:        db "SCM", 0

str_brand:      db "MSX AIRDECK AD-1  SCC FM PSG", 0

str_load:       db "LOAD", 0
str_disk:       db "DISK", 0
str_esc:        db "ESC:OFF", 0
str_cart:       db "CART ", 0
str_nocart:     db "NO SCC CART", 0
str_cartnoram:  db "SCC CART  NO RAM", 0
str_ramfm:      db "  FM PSG ONLY", 0
str_rampsg:     db "  PSG ONLY", 0
str_snatcher:   db "SNATCHER", 0
str_sdsnatcher: db "SD SNATCHER", 0
str_slot:       db "  SLOT ", 0
str_fm:         db "  FM", 0
str_aprl:       db "APRLOPLL"
str_pac2:       db "PAC2OPLL"
str_source:     db "SOURCE", 0
str_src_scc:    db "SCC", 0
str_src_psg:    db "PSG", 0
str_src_fm:     db "FM", 0
str_loop:       db "LOOP", 0
str_loopn:      db " LOOP", 0
str_nolen:      db "--:--", 0
str_empty:      db 0

st_wait:        db "WAITING FOR PC", 0
str_ipname:     db "ESERAMAIR ESERAM.LOCAL", 0
str_tcpip:      db "TCP/IP", 0
ipent:          dw 0
ipraw:          ds 4
ipline:         ds 28           ; "ESERAMAIR 255.255.255.255" 0
st_loading:     db "LOADING", 0
st_playing:     db "PLAYING", 0
st_streaming:   db "PLAYING (STREAM)", 0
st_stopped:     db "STOPPED", 0
st_end:         db "END", 0
st_badreq:      db "BAD REQUEST", 0
st_e_read:      db "READ ERROR", 0
st_e_nofile:    db "FILE NOT FOUND", 0
st_e_format:    db "BAD SCM FILE", 0
st_e_big:       db "TOO BIG", 0
st_e_noscc:     db "NO SCC CART", 0
st_e_noram:     db "NO RAM ON CART", 0

msg_title:      db "MSX AIRDECK for ESERAM Air", 13, 10, 0
msg_bye:        db "Bye.", 13, 10, 0

page2_end:
        assert  page2_end <= 0C000h
        ds      0C000h - $, 0

; ###########################################################################
;  C000h-  常駐部 (割り込み演奏・カート切り替え・SCC ライブラリ)
; ###########################################################################
entry:  jp      start
cfg_slot:
        db      0FFh            ; C003h

; ディスクエラーは「無視」で返す (読めなかった内容はチェックサム等で弾く)
disk_error:
        ld      c,0
        ret
diskve_ptr:
        dw      disk_error

; ---------------------------------------------------------------------------
; VSYNC 割り込みでの演奏
;  H.TIMI から呼ばれる。ページ1/2 を PPI (A8h) で一時的にカートの基本スロットに
;  切り替え、1 フレーム分書き込んで元に戻す。A (VDP ステータス) は保存して
;  元のフック (ディスク ROM のモーター制御など) へつなぐ。
; ---------------------------------------------------------------------------
irq_handler:
        push    af
        ld      a,(playing)
        or      a
        jr      z,.chain
        push    bc
        push    de
        push    hl
        ld      a,(ram_mode)
        or      a
        jr      nz,.ram
        in      a,(PPI_A)
        ld      (irq_a8),a
        and     0C3h            ; ページ0/3 はそのまま
        ld      b,a
        ld      a,(irq_pp)
        or      b
        out     (PPI_A),a
        xor     a
        ld      (SCCI_MODE),a
        ld      a,3Fh
        ld      (SCC_BANK2),a
        ld      a,(cur_block)
        ld      (SCCI_BANK0),a
        call    play_frame
        ld      a,(irq_a8)
        out     (PPI_A),a
.cnt:   ld      a,(playing)
        or      a
        jr      z,.np
        ld      hl,(play_count)
        inc     hl
        ld      (play_count),hl
.np:    pop     hl
        pop     de
        pop     bc
.chain: pop     af
        jp      old_hook
; メモリマッパー: ページ1 だけマッパーへ (拡張スロットなので ENASLT)。元のページ1 のスロットは
;  PPI と SLTTBL から作って、あとで ENASLT で戻す (ディスク ROM などが出ていてもよいように)
.ram:   ld      b,1
        call    get_page_slot
        ld      (irq_p1),a
        ld      a,(map_slot)
        ld      h,40h
        call    ENASLT
        ld      a,(cur_block)
        call    sel_block
        call    play_frame
        ld      a,(map_p1)
        out     (0FDh),a
        ld      a,(irq_p1)
        ld      h,40h
        call    ENASLT
        jr      .cnt

; A = ブロックを 4000h-5FFFh に出す (カート: バンクレジスタ、メモリマッパー: セグメント)。A は変えない
sel_block:
        push    af
        ld      a,(ram_mode)
        or      a
        jr      nz,.ram
        pop     af
        ld      (SCCI_BANK0),a
        ret
.ram:   pop     af
        push    af
        push    hl
        ld      hl,map_segs
        add     a,l
        ld      l,a
        jr      nc,.n
        inc     h
.n:     ld      a,(hl)
        out     (0FDh),a
        pop     hl
        pop     af
        ret

; ---------------------------------------------------------------------------
; 1 フレーム分の演奏 (ページ1/2 がカート、DI 状態)
;  書き込んだ値はメーター用に sh_* に控える
; ---------------------------------------------------------------------------
play_frame:
        ld      a,(wait_cnt)
        or      a
        jr      z,.run
        dec     a
        ld      (wait_cnt),a
        ret
.run:   ld      hl,(sptr)
.next:  call    getb
        cp      90h
        jr      c,.scc
        cp      9Eh
        jp      c,.psg
        cp      0A0h
        jr      c,.stop         ; 不正なデータ (9E/9F)
        cp      0E0h
        jp      c,.fm
        cp      0FEh
        jp      c,.wshort
        jp      z,.wlong
        ; FFh: 曲の終わり
        ld      a,(st_mode)     ; 読み足し方式: ループ部分は後ろに続けて読み込まれている
        or      a
        jr      z,.ffjump
        ld      a,(st_hasloop)
        or      a
        jr      z,.stop
        call    loop_inc
        jp      .next
.ffjump:        ld      de,(loop_off)
        ld      a,d
        and     e
        inc     a
        jr      z,.stop
        call    loop_inc
        ld      a,d             ; ブロック = 基準 + (位置 >> 13)
        rlca
        rlca
        rlca
        and     7
        ld      b,a
        ld      a,(ram_base)
        add     a,b
        ld      (cur_block),a
        call    sel_block
        ld      a,d
        and     1Fh
        or      40h
        ld      h,a
        ld      l,e
        jr      .next
.stop:  ld      (sptr),hl
        xor     a
        ld      (playing),a
        call    stop_sound
        ld      a,1
        ld      (song_ended),a
        ret
.scc:   ld      e,a
        call    getb
        ld      b,a
        ld      a,(ram_mode)    ; カートが無いときは SCC を飛ばす (ページ2 は RAM のまま)
        or      a
        jp      nz,.next
        ld      a,b
        ld      d,SCC_WAVE >> 8
        ld      (de),a
        ld      b,a
        ld      a,e
        sub     80h
        jr      c,.next         ; 波形
        cp      0Ah
        jr      c,.sfreq
        sub     0Ah
        cp      5
        jr      c,.svol
        ld      a,b             ; 8Fh: チャンネル ON/OFF
        ld      (sh_en),a
        jp      .next
.svol:  push    hl
        ld      hl,sh_vol
        add     a,l
        ld      l,a
        jr      nc,.sv1
        inc     h
.sv1:   ld      (hl),b
        pop     hl
        jp      .next
.sfreq: srl     a               ; 周波数の書き込み = 発音
        call    set_trig
        jp      .next
.psg:   sub     90h
        ld      c,a
        call    getb
        ld      b,a
        ld      a,c
        cp      7
        jr      nz,.p1
        ld      a,b
        and     3Fh             ; R#7: bit7=1(ポートB出力) bit6=0(ポートA入力) を保証
        or      80h
        ld      b,a
        ld      (sh_mix),a
        jr      .p2
.p1:    cp      6
        jr      c,.ptone
        cp      8
        jr      c,.p2
        cp      11
        jr      nc,.p2
        push    hl              ; R#8-10 音量
        sub     8
        ld      hl,sh_pvol
        add     a,l
        ld      l,a
        jr      nc,.pv1
        inc     h
.pv1:   ld      (hl),b
        pop     hl
        jr      .p2
.ptone: srl     a               ; R#0-5 = PSG のトーン周期 = 発音
        add     a,5
        call    set_trig
.p2:    ld      a,c
        out     (0A0h),a
        ld      a,b
        out     (0A1h),a
        jp      .next
.fm:    jp      play_fm
.wshort:
        sub     0E0h
        jr      .setw
.wlong: call    getb
        dec     a
.setw:  ld      (wait_cnt),a
        ld      (sptr),hl
        ret

; ループした回数を数える (255 で止める)。A を壊す
loop_inc:
        ld      a,(loop_cnt)
        inc     a
        ret     z
        ld      (loop_cnt),a
        ret

; A=チャンネル (0-7) の発音フラグを立てる
set_trig:
        push    hl
        ld      hl,trig_tab
        add     a,l
        ld      l,a
        jr      nc,.n
        inc     h
.n:     ld      a,(sh_trig)
        or      (hl)
        ld      (sh_trig),a
        pop     hl
        ret
trig_tab:       db 1, 2, 4, 8, 16, 32, 64, 128

; ---- FM 音源 (MSX-MUSIC, YM2413): A0-DF rr dd = レジスタ (n-A0h) に dd ----
;  YM2413 はアドレスの後 12 クロック、データの後 84 クロック以上空ける必要がある
FM_ADDR     equ 7Ch
FM_DATA     equ 7Dh

play_fm:                        ; play_frame から jp で来る (A=オペコード)
        sub     0A0h
        ld      c,a             ; レジスタ
        call    getb
        ld      b,a             ; 値
        ld      a,c
        out     (FM_ADDR),a
        push    af              ; 12 クロック以上待つ
        pop     af
        ld      a,b
        out     (FM_DATA),a
        ld      a,c             ; メーター用の控え
        cp      20h
        jr      c,.wt
        cp      29h
        jr      c,.key
        cp      30h
        jr      c,.wt
        cp      39h
        jr      nc,.wt
        sub     30h             ; R#30-38: 楽器と音量
        push    hl
        ld      hl,sh_fvol
        add     a,l
        ld      l,a
        jr      nc,.v1
        inc     h
.v1:    ld      (hl),b
        pop     hl
        jr      .wt
.key:   sub     20h             ; R#20-28: キーオン (bit4) の立ち上がり = 発音
        push    hl
        ld      hl,sh_fkey
        add     a,l
        ld      l,a
        jr      nc,.k1
        inc     h
.k1:    ld      a,b
        and     10h
        ld      b,(hl)
        ld      (hl),a
        pop     hl
        jr      z,.wt           ; キーオフ
        inc     b
        dec     b
        jr      nz,.wt          ; 前からキーオン
        ld      a,c
        sub     20h
        call    set_ftrig
.wt:    ld      b,6             ; 次の書き込みまで 84 クロック以上
.w:     djnz    .w
        jp      play_frame.next

; A = FM チャンネル (0-8) の発音フラグを立てる
set_ftrig:
        cp      8
        jr      nc,.hi
        push    hl
        ld      hl,trig_tab
        add     a,l
        ld      l,a
        jr      nc,.n
        inc     h
.n:     ld      a,(sh_ftrig)
        or      (hl)
        ld      (sh_ftrig),a
        pop     hl
        ret
.hi:    ld      a,(sh_ftrig + 1)
        or      1
        ld      (sh_ftrig + 1),a
        ret

; FM 音源の消音: 全チャンネル キーオフ・リズム OFF・音量最小 (DI 状態で呼ぶ)
fm_mute:
        ld      c,20h
.k:     ld      a,c
        ld      b,0
        call    fm_write
        inc     c
        ld      a,c
        cp      29h
        jr      c,.k
        ld      a,0Eh
        ld      b,0
        call    fm_write
        ld      c,30h
.v:     ld      a,c
        ld      b,0Fh
        call    fm_write
        inc     c
        ld      a,c
        cp      39h
        jr      c,.v
        xor     a
        ld      hl,sh_fkey
        ld      b,9
.c:     ld      (hl),a
        inc     hl
        djnz    .c
        ret

; A=レジスタ B=値
fm_write:
        out     (FM_ADDR),a
        push    af
        pop     af
        ld      a,b
        out     (FM_DATA),a
        ld      b,6
.w:     djnz    .w
        ret

; HL から 1 バイト読む。6000h に達したら次のブロックへ。
getb:   ld      a,h
        cp      60h
        jr      c,.ok
        ld      a,(cur_block)
        inc     a
        push    bc              ; 8 ブロック (64KB) で先頭に戻る (読み足し方式のリングバッファ)
        ld      b,a
        ld      a,(ram_base)
        add     a,8
        cp      b
        ld      a,b
        jr      nz,.nw
        ld      a,(ram_base)
.nw:    pop     bc
        ld      (cur_block),a
        call    sel_block
        ld      hl,4000h
.ok:    ld      a,(hl)
        inc     hl
        ret

; SCC と PSG を消音 (ページ2がカート、DI 状態で呼ぶ)
stop_sound:
        ld      a,(ram_mode)
        or      a
        call    z,scc_mute
        ld      a,7
        out     (0A0h),a
        ld      a,0BFh
        out     (0A1h),a
        ld      (sh_mix),a
        ld      c,8
.l:     ld      a,c
        out     (0A0h),a
        xor     a
        out     (0A1h),a
        inc     c
        ld      a,c
        cp      11
        jr      c,.l
        xor     a
        ld      (sh_en),a
        jp      fm_mute

; ページ1/2 をカートへ (DI のまま返る)
map_cart:
        di
        ld      a,(ram_mode)
        or      a
        jr      z,.cart
        ld      a,(map_slot)    ; メモリマッパー: ページ1 だけ
        ld      h,40h
        call    ENASLT
        di
        ld      a,(cur_block)
        jp      sel_block
.cart:  ld      a,(scc_slot)
        ld      h,40h
        call    ENASLT
        ld      a,(scc_slot)
        ld      h,80h
        call    ENASLT
        di
        xor     a
        ld      (SCCI_MODE),a
        ld      a,3Fh
        ld      (SCC_BANK2),a
        ld      a,(cur_block)
        ld      (SCCI_BANK0),a
        ret

; ページ1/2 を元 (BASIC ROM / RAM) に戻す
unmap_cart:
        di
        ld      a,(ram_mode)
        or      a
        jr      z,.cart
        ld      a,(map_p1)
        out     (0FDh),a
        ld      a,(orig_p1)
        ld      h,40h
        call    ENASLT
        ei
        ret
.cart:  ld      a,(orig_p1)
        ld      h,40h
        call    ENASLT
        ld      a,(orig_p2)
        ld      h,80h
        call    ENASLT
        ei
        ret

; 演奏を止めて消音
halt_song:
        ld      a,(playing)
        or      a
        ret     z
        xor     a
        ld      (playing),a
silence_cart:
        call    map_cart
        call    stop_sound
        jp      unmap_cart

; iobuf の ld_n バイトをカート RAM の (ld_block, ld_dst) へ
copy_chunk:
        call    map_cart
        ld      a,(ram_mode)
        or      a
        ld      a,(ld_block)
        jr      z,.cart
        call    sel_block       ; メモリマッパー: そのまま書ける
        jr      .copy
.cart:  xor     a
        ld      (SCCI_MODE),a
        ld      a,(ld_block)
        ld      (SCCI_BANK0),a
        ld      a,01h           ; バンク0 (4000h-5FFFh) を RAM 書き込み可に
        ld      (SCCI_MODE),a
.copy:  ld      hl,iobuf
        ld      de,(ld_dst)
        ld      bc,(ld_n)
        ldir
        ld      a,(ram_mode)
        or      a
        jr      nz,.nm
        ld      (SCCI_MODE),a   ; A = 0
.nm:    ld      (ld_dst),de
        call    unmap_cart
        ld      hl,(ld_dst)
        ld      a,h
        cp      60h
        ret     c
        ld      hl,4000h
        ld      (ld_dst),hl
        ld      a,(ld_block)
        inc     a
        ld      b,a             ; 8 ブロックで先頭に戻る
        ld      a,(ram_base)
        add     a,8
        cp      b
        ld      a,b
        jr      nz,.nw
        ld      a,(ram_base)
.nw:    ld      (ld_block),a
        ret

        include "scc.asm"

old_diskve:     dw 0
save_sp:        dw 0
                db 0            ; BLOAD 終端番地の解釈違い対策の詰め物
prog_end:
        outend

; ---- ここから下はファイルに含まれない作業領域 (ページ3) ----
playing:        ds 1
song_ended:     ds 1
loop_cnt:       ds 1            ; 曲の終わりからループの位置へ戻った回数
loop_last:      ds 1            ; 画面に出している回数
irq_pp:         ds 1
irq_a8:         ds 1
hook_on:        ds 1
old_hook:       ds 5
gfx_on:         ds 1
ram_base:       ds 1
scc_ok:         ds 1            ; 1 = 曲を読み込める (SCC カートの RAM か、メモリマッパー)
ram_mode:       ds 1            ; 1 = カートが無く、メモリマッパーに読み込む (FM・PSG だけ)
map_tbl:        ds 2            ; マッパー支援ルーチンの表
map_slot:       ds 1            ; 借りたセグメントのスロット
map_segs:       ds 8            ; ブロック 0-7 のセグメント
map_p1:         ds 1            ; 普段のページ1 のセグメント
irq_p1:         ds 1            ; 割り込みのときの元のページ1 のスロット
scc_err:        ds 1            ; SCCE_NONE / SCCE_NORAM
cur_block:      ds 1
wait_cnt:       ds 1
sptr:           ds 2
loop_off:       ds 2
play_count:     ds 2
song_frames:    ds 2
last_secs:      ds 2
hdr_sum:        ds 1
hdr_flags:      ds 1
sh_vol:         ds 5
sh_en:          ds 1
sh_pvol:        ds 3
sh_mix:         ds 1
sh_trig:        ds 1
sh_ftrig:       ds 2
sh_fkey:        ds 9
sh_fvol:        ds 9
fm_ok:          ds 1
mu_trig:        ds 1
mu_frame:       ds 1
mu_tgt:         ds 1
meter_st:       ds MT_BARS * 5
mt_src:         ds MT_BARS
mlbl:           ds MT_BARS * 3 + 1
mu_src:         ds 1
mu_ftrig:       ds 2
db_n:           ds 1
db_peak:        ds 1
retry:          ds 1
poll_cnt:       ds 1
last_jiffy:     ds 1
elapsed:        ds 1
rd_n:           ds 2
reqlen:         ds 1
lastlen:        ds 1
ld_size:        ds 2
ld_left:        ds 2
ld_pos:         ds 2
ld_n:           ds 2
ld_dst:         ds 2
ld_block:       ds 1
ld_sum:         ds 1
sv_scrmod:      ds 1
sv_forbak:      ds 2
sv_bdr:         ds 1
gt_t:           ds 1
fr_tl:          ds 2
fr_br:          ds 2
tbuf:           ds 16
gbuf:           ds 8
sbuf:           ds 16
cartbuf:        ds 40
fnbuf:          ds 13
title:          ds 49
game:           ds 33
mq_len:         ds 1
mq_off:         ds 1
mq_wait:        ds 1
mq_cyc:         ds 1
hdr_size:       ds 2
boot_poll:      ds 1
desk_boot:      ds 1
desk_first:     ds 1
desk_hold:      ds 1
desk_quit:      ds 1
desk_seq:       ds 9
desk_last:      ds 9
dreqbuf:        ds REQMAX + 1
dstsbuf:        ds 32
st_mode:        ds 1
st_eof:         ds 1
st_fail:        ds 1
st_err:         ds 1
st_hasloop:     ds 1
st_pos:         ds 3
st_size:        ds 3
st_loop:        ds 3
sfcb0:          ds 37
sfcb:           ds 37
iobuf2:         ds CHUNK
fcb:            ds 37
reqbuf:         ds REQMAX + 1
lastreq:        ds REQMAX + 1
iobuf:          ds CHUNK
stack_area:     ds 256
stack_top:

        assert  stack_top < 0D800h
