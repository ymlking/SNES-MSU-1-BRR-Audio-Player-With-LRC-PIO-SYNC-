spc_init_driver:
    %a8()
    jsr spc_wait_boot

    ldx #spc_driver_end-spc_driver      ; Get spc driver size in bytes
    ldy #$0400
    jsr spc_begin_upload   

-
    phx : tyx
    lda.l spc_driver+$4, x
    plx
    jsr spc_upload_byte
    dex
    bne -

    %a8()
    %i16()

    ldy #$0400
    jsr spc_execute
    rts

spc_wait_boot:
    lda #$AA
    -   cmp $2140
        bne -

    sta $2140

    lda #$BB
    -   cmp $2141
        bne -

    rts

spc_begin_upload:
    sty $2142

    ; Send command
    lda $2140
    clc
    adc #$22
    bne +
        inc
    +
    sta $2141
    sta $2140

    ; Wait for acknowledgement
    -   cmp $2140
        bne -

    ; Initialize index
    ldy.w #0

    rts

spc_upload_byte:
    sta $2141

    ; Signal that it's ready
    tya
    sta $2140
    iny

    ; Wait for acknowledgement
    -   cmp $2140
        bne -

    rts

spc_execute:
    sty $2142

    stz $2141

    lda $2140
    clc
    adc #$22
    sta $2140

    ; Wait for acknowledgement
    -   cmp $2140
        bne -

    ldy #$0000
    sty $2142
    sty $2140
    rts

spc_driver:
arch spc700-inline
!SAMPLEHDR = $0200
!SAMPLEBUF = $1000

!SAMPLEBUFSIZE #= !BLOCK_SIZE*6
!SAMPLEBUFLEFT = $1000
!SAMPLEBUFRIGHT = $8000
!SAMPLEBLOCKSIZE = !BLOCK_SIZE
!PITCH #= $1000*(!SAMPLERATE/32000)

!SAMPLEBUFEND_LEFT #= ($1000+!SAMPLEBUFSIZE)
!SAMPLEBUFEND_RIGHT #= ($8000+!SAMPLEBUFSIZE)
!SAMPLEBUF_KON_SAFE #= ($1000+(!BLOCK_SIZE*2))

!BUFPTR = $10
!BUFPTRRIGHT = $14

!SAMPLEBUFEND_LEFT_ZP = $32
!KON_SAFE_ZP = $34

!KEYON_WAIT = $40
!CHUNK_END = $42
!TRANSFER_PTR = $44
!USED_SLOTS = $46
!FREE_SLOTS = $47
!ENV_CHECK_CD = $4a
!TMP3 = $4c
!BUFTMP = $ea

; 16-bit moves
macro movwi(addr, val)
    mov a, #<val>&$ff
    mov <addr>, a
    mov a, #<val>>>8
    mov <addr>+1, a
endmacro

; DSP writes
macro movdsp(reg, val)
    mov $f2, #<reg>
    mov $f3, #(<val>&$ff)
endmacro

org $0400
spc_init:
    %movwi(!SAMPLEHDR, $1000)
    %movwi(!SAMPLEHDR+2, $1000)
    %movwi(!SAMPLEHDR+4, $8000)
    %movwi(!SAMPLEHDR+6, $8000)
    %movwi(!SAMPLEBUFEND_LEFT_ZP, !SAMPLEBUFEND_LEFT)
    %movwi(!KON_SAFE_ZP, !SAMPLEBUF_KON_SAFE)
    %movwi(!BUFPTR, !SAMPLEBUF)
    %movwi(!BUFPTRRIGHT, !SAMPLEBUFRIGHT)

    ; Disable timers
    mov $f0, #$0a
    mov $f1, #$00

    %movdsp($6c, $20) ; FLG - Unmute and disable echo
    %movdsp($4c, $00) ; Clear KON
    %movdsp($5c, $ff) ; Key-off all voices
    %movdsp($5c, $00) ; Release KOFF
    %movdsp($4d, $00) ; Clear EON
    %movdsp($3d, $00) ; Clear noise enable
    %movdsp($7d, $00) ; Echo buffer size to $00 (4 bytes)
    %movdsp($6d, $03) ; Echo buffer to $0300
    %movdsp($5d, $02) ; DIR - Set sample table to $0200
    %movdsp($2c, $00) ; EVOLL
    %movdsp($3c, $00) ; EVOLR
    %movdsp($2d, $00) ; PMON
    %movdsp($0d, $00) ; EFB
    %movdsp($0c, $7f) ; MVOLL
    %movdsp($1c, $7f) ; MVOLR

    %movdsp($00, $7f) ; VxVOLL - Left channel 0
    %movdsp($01, $00)
    %movdsp($02, !PITCH)
    %movdsp($03, !PITCH>>8)
    %movdsp($05, $00) ; Direct GAIN mode
    %movdsp($06, $00)
    %movdsp($07, $7f)
    %movdsp($04, $00) ; Sample 0

    %movdsp($10, $00) ; VxVOLL - Right channel 1
    %movdsp($11, $7f) ; VxVOLR
    %movdsp($12, !PITCH)
    %movdsp($13, !PITCH>>8)
    %movdsp($15, $00) ; Direct GAIN mode
    %movdsp($16, $00)
    %movdsp($17, $7f)
    %movdsp($14, $01) ; Sample 1

    mov $fa, #!SPC_DIVIDER
    mov $f1, #$00                ; 等 KON 瞬间同步启动 Timer 0

    mov a, $fd                   ; 清零 Timer 0 计数
    mov !KEYON_WAIT, #$02        ; 预缓冲 2 块后起播
    mov !USED_SLOTS, #$00
    mov !FREE_SLOTS, #$04
    mov !ENV_CHECK_CD, #$00

    mov $f4, #$00                ; 初始非 $FF
    mov $f5, #$04                ; Free_Slots = 4
    mov $f6, #$80                ; bit7=1 Ready
    mov $f7, #$04

.mainloop:
    ; --- 1. 起播后根据 Timer 0 释放已播完槽位 ---
    cmp !KEYON_WAIT, #$00
    bne .calc_slots

    mov a, $fd
    beq .check_env_guard
    mov !BUFTMP, a
    mov a, !USED_SLOTS
    setc
    sbc a, !BUFTMP
    bcs +
    mov a, #$00
+   mov !USED_SLOTS, a

.check_env_guard:
    ; 仅当写指针处于槽位 2 时才允许重 KON，杜绝追尾
    movw ya, $10
    cmpw ya, !KON_SAFE_ZP
    bne .calc_slots

    mov a, !ENV_CHECK_CD
    beq .do_env_check
    dec !ENV_CHECK_CD
    bra .calc_slots

.do_env_check:
    mov $f2, #$08                ; V0ENVX
    mov a, $f3
    bne .check_v1_guard
    %movdsp($4c, $01)
    mov y, #$10
-   dbnz y, -
    %movdsp($4c, $00)
    mov !ENV_CHECK_CD, #$40

.check_v1_guard:
    mov $f2, #$18                ; V1ENVX
    mov a, $f3
    bne .calc_slots
    %movdsp($4c, $02)
    mov y, #$10
-   dbnz y, -
    %movdsp($4c, $00)
    mov !ENV_CHECK_CD, #$40

    ; --- 2. 计算空槽并更新状态端口 ---
.calc_slots:
    mov a, #$04
    setc
    sbc a, !USED_SLOTS
    bcs +
    mov a, #$00
+   mov !FREE_SLOTS, a
    mov $f5, a                   ; $2141 = Free_Slots (供 UI OSD 与歌词同步读取)
    mov $f7, a

    cmp !FREE_SLOTS, #$00
    bne .ready_to_receive

    ; 4 槽全满：拉低 bit7 暂停接收
    mov a, #$00
    cmp !KEYON_WAIT, #$00
    bne +
    or a, #$01
+   mov $f6, a
    jmp .mainloop

.ready_to_receive:
    ; 有空槽：置位 bit7 通知 CPU 可发新块
    mov a, #$80
    cmp !KEYON_WAIT, #$00
    bne +
    or a, #$01
+   mov $f6, a

    ; 非阻塞检测 CPU 起始握手命令 ($FF)，未到则返回主循环保持 Timer 0 实时更新
    mov a, $f4
    cmp a, #$ff
    beq +
    jmp .mainloop
+
    ; --- 3. 收到 $FF：立刻拉低 Ready 并回显 $FF，进入全闭环接收 ---
    mov $f6, #$00
    mov $f4, #$ff

    ; 接收左声道
    movw ya, $10
    movw !TRANSFER_PTR, ya
    mov !CHUNK_END, #!CHUNK1
    call recv_chunk
if !CHUNK2 > 0
    mov !CHUNK_END, #!CHUNK2
    call recv_chunk
endif
    movw ya, !TRANSFER_PTR
    movw $10, ya

    ; 接收右声道
    movw ya, $14
    movw !TRANSFER_PTR, ya
    mov !CHUNK_END, #!CHUNK1
    call recv_chunk
if !CHUNK2 > 0
    mov !CHUNK_END, #!CHUNK2
    call recv_chunk
endif
    movw ya, !TRANSFER_PTR
    movw $14, ya

    ; --- 4. 环形回绕与首次起播 ---
    movw ya, $10
    cmpw ya, !SAMPLEBUFEND_LEFT_ZP
    bne .not_end

    mov a, (!SAMPLEBUFEND_LEFT-9)
    or a, #$03
    mov (!SAMPLEBUFEND_LEFT-9), a

    mov a, (!SAMPLEBUFEND_RIGHT-9)
    or a, #$03
    mov (!SAMPLEBUFEND_RIGHT-9), a

    %movwi($10, $1000)
    %movwi($14, $8000)

.not_end:
    mov a, !USED_SLOTS
    cmp a, #$04
    bcs +
    inc !USED_SLOTS
+
    cmp !KEYON_WAIT, #$00
    beq .done_keyon
    dec !KEYON_WAIT
    bne .done_keyon
    %movdsp($4c, $03)
    mov $f1, #$01
    mov a, $fd

.done_keyon:
    jmp .mainloop

; ==============================================================
; 3 字节打包流水线接收子程序 (59 SPC 周期 / 3B ≈ 52 KB/s)
; 入口: !TRANSFER_PTR = 目标 ARAM 地址, !CHUNK_END = 字节数 (3 的倍数, <= 252)
; ==============================================================
recv_chunk:
    mov y, #$00
.wait_pkt:
    cmp y, $f4                   ; 3 cyc: 等待 CPU 写入 $2140 = Y
    bne .wait_pkt                ; 2/4 cyc

    mov a, $f5                   ; 3 cyc: 读字节 0
    mov x, $f6                   ; 3 cyc: 读字节 1
    mov !TMP3, $f7               ; 5 cyc: 读字节 2
    mov $f4, y                   ; 4 cyc: 立即回 ACK，CPU 并行取下一包

    mov (!TRANSFER_PTR)+y, a     ; 7 cyc: 写字节 0
    inc y                        ; 2 cyc
    mov a, x                     ; 2 cyc
    mov (!TRANSFER_PTR)+y, a     ; 7 cyc: 写字节 1
    inc y                        ; 2 cyc
    mov a, !TMP3                 ; 3 cyc
    mov (!TRANSFER_PTR)+y, a     ; 7 cyc: 写字节 2
    inc y                        ; 2 cyc

    cmp y, !CHUNK_END            ; 3 cyc
    bne .wait_pkt                ; 4 cyc

    mov a, !CHUNK_END
    mov y, #$00
    addw ya, !TRANSFER_PTR
    movw !TRANSFER_PTR, ya
    ret

arch 65816
spc_driver_end: