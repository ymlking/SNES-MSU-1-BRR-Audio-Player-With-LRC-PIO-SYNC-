; ==============================================================
; 等待 1 帧 NMI，期间持续闭环喂音，防止切歌/寻址等待期饿死缓冲
; ==============================================================
wait_frame_and_feed:
    php
    %a8()
    stz $7D
.loop:
    jsr service_audio_stream
    lda $7D
    beq .loop
    plp
    rts

service_audio_stream:
    php
    rep #$30
    pha : phx : phy : phd : phb
    phk : plb

    %a8()
    ; --- 1. 双读一致防抖检查 SPC 就绪标志 ($2142 bit7 == 1) ---
    lda $2142
    cmp $2142
    beq +
    jmp .done
+   bit #$80                ; 重新检测 A 的 bit7 (cmp 会清掉 N 标志)
    bne +
    jmp .done
+
    ; --- 2. 发起块传输起始握手 ($2140 = $FF <-> SPC $F4 = $FF) ---
    lda #$ff
    sta $2140
-   cmp $2140
    bne -

    ; --- 3. 按播放状态分流：仅 $40==$01 读 MSU-1，其余全灌静音 ---
    lda $40
    cmp #$01
    beq .stream_msu
    jmp .stream_silence

.stream_msu:
    %ai8()
    ldx #!CHUNK1
    jsr send_chunk_msu      ; 左声道第 1 段
if !CHUNK2 > 0
    ldx #!CHUNK2
    jsr send_chunk_msu      ; 左声道第 2 段
endif
    ldx #!CHUNK1
    jsr send_chunk_msu      ; 右声道第 1 段
if !CHUNK2 > 0
    ldx #!CHUNK2
    jsr send_chunk_msu      ; 右声道第 2 段
endif

	; --- 4. 互斥锁检查 (快进/快退计算期间暂停扣减账本) ---
    %a8()
    lda $4A
    beq +
    jmp .done
+
    %ai16()
    ; 物理时间轴正向累加 (供动态歌词同步)
    lda $62 : clc : adc.w #!BYTES_PER_BLOCK : sta $62
    lda $64 : adc.w #0 : sta $64

    ; 剩余字节倒扣
    lda $37 : sec : sbc.w #!BYTES_PER_BLOCK : sta $37
    lda $39 : sbc.w #0 : sta $39
    bcc .track_finished     ; 借位 (< 0)：已播完
    ora $37                 ; 32 位判零 (== 0)：刚好播完最后一整块
    bne .skip_update_3f

.track_finished:
    stz $37                 ; 清零残余负数，保持账本干净
    stz $39
    %a8()
    lda #$01
    sta $3F                 ; 通知主循环本曲已播完
    lda #$03
    sta $40                 ; 立即切为静音流，防止本帧 NMI 前多读下一曲

.skip_update_3f:
    %ai16()
    lda $33
    clc
    adc.w #!BYTES_PER_BLOCK
    cmp.w #!BYTES_PER_SEC
    bcc .time_not_full

    sbc.w #!BYTES_PER_SEC
    sta $33

    %a8()
    lda $31
    inc
    cmp #60
    bcc .update_sec

    stz $31
    lda $32
    inc
    sta $32
    bra .done

.update_sec:
    sta $31
    bra .done

.time_not_full:
    sta $33
    bra .done

.stream_silence:
    %ai8()
    ldx #!CHUNK1
    jsr send_chunk_silence
if !CHUNK2 > 0
    ldx #!CHUNK2
    jsr send_chunk_silence
endif
    ldx #!CHUNK1
    jsr send_chunk_silence
if !CHUNK2 > 0
    ldx #!CHUNK2
    jsr send_chunk_silence
endif

.done:
    rep #$30
    plb : pld : ply : plx : pla
    plp
    rts

; --------------------------------------------------------------
; 3 字节打包发送子程序 (MSU-1 数据口 $2001 直发)
; 入口: %ai8(), X = 本段字节数 (3 的倍数, <= 252)
; --------------------------------------------------------------
send_chunk_msu:
    ldy #$00
.loop:
    lda $2001
    sta $2141
    lda $2001
    sta $2142
    lda $2001
    sta $2143
    sty $2140
.wait_ack:
    cpy $2140
    bne .wait_ack
    iny : iny : iny
    dex : dex : dex
    bne .loop
    rts

; --------------------------------------------------------------
; 3 字节打包发送子程序 (静音 $00 直发)
; 入口: %ai8(), X = 本段字节数 (3 的倍数, <= 252)
; --------------------------------------------------------------
send_chunk_silence:
    ldy #$00
    stz $2141
    stz $2142
    stz $2143
.loop:
    sty $2140
.wait_ack:
    cpy $2140
    bne .wait_ack
    iny : iny : iny
    dex : dex : dex
    bne .loop
    rts

; ==============================================================
; NMI 中断 (双图层双缓冲版 + $4F 重入硬锁，不再碰音频端口)
; ==============================================================
stream_nmi:
    rep #$30                ; 统一切换为 16 位模式再保存 A，保证与出口对称
    pha
    %a8()
    lda $4F                 ; 检查 NMI 重入互斥锁 (确定为 8 位读取)
    beq .nmi_enter
    rep #$30                ; 发生重入：恢复 16 位 A 并直接退出，不读 $4210
    pla
    rti

.nmi_enter:
    inc $4F                 ; 上锁 ($4F = 1)
    rep #$30
    phx : phy : phd : phb
    phk : plb
    %a8()
    inc $6E                 ; 全局白噪音发生器
    lda $4210               ; 确认首次进入后再读取并清除 PPU NMI 标志
    lda #$01
    sta $7D                 ; 通知主循环新帧到达

    ; 检查 BG1 局部清场请求 (切换到歌词模式时擦除 UI)
    lda $6C
    beq .check_lyric_update
    stz $6C

    %a16()
    lda.w #$2000 : sta $00F0
    lda.w #$00C0 : sta $2116
    %a8()
    lda #$09 : sta $4330 : lda #$18 : sta $4331
    %a16() : lda.w #$00F0 : sta $4332 : %a8() : lda #$00 : sta $4334
    %a16() : lda.w #640 : sta $4335 : %a8() : lda #$08 : sta $420B
    jmp .do_timer_only

.check_lyric_update:
    lda $6A
    cmp #$01
    bne .do_ui_pipeline

    lda $69
    bne +
    jmp .do_timer_only
+
    jsr nmi_parse_lyrics
    jmp .do_timer_only

.do_ui_pipeline:
    lda $4E
    bne +
    jmp .do_timer_only
+
    ; UI 5 帧渲染流水线
    cmp #$05 : beq .do_frame_1
    cmp #$04 : beq .do_frame_2
    cmp #$03 : beq .do_frame_3
    cmp #$02 : beq .do_frame_4
    cmp #$01 : beq .do_frame_5
    jmp .do_timer_only

.do_frame_1:
    jsr do_dynamic_font_dma
    lda #$04 : sta $4E
    jmp .do_timer_only

.do_frame_2:
    jsr draw_track_artist
    jsr draw_track_title
    lda #$03 : sta $4E
    jmp .do_timer_only

.do_frame_3:
    jsr draw_total_time
    jsr draw_track_number
    lda #$02 : sta $4E
    jmp .do_timer_only

.do_frame_4:
    jsr draw_play_mode
    jsr draw_play_state
    lda #$01 : sta $4E
    jmp .do_timer_only

.do_frame_5:
    lda #$00 : sta $4E
    jmp .do_timer_only

.do_timer_only:
    jsr draw_timer
    jsr draw_debug_osd
    lda $5B
    beq +
    stz $5B
    jsr draw_play_mode
+
    rep #$30
    plb : pld : ply : plx
    %a8()
    stz $4F                 ; 解锁 ($4F = 0)
    rep #$30
    pla
    rti

; =========================================================
; NMI 歌词智能限流流水线 (双缓冲防越界版)
; 状态机 $69: 0=空闲, 1=解析包头, 3=字库限流续传, 2=排版渲染
; =========================================================
nmi_parse_lyrics:
    lda $69
    cmp #$01
    beq .state_1_init_parse

    cmp #$03
    bne +
    jmp .state_3_dma_resume
+
    cmp #$02
    bne .exit_parse
    jmp .state_2_tilemap

.exit_parse:
    rts

; ---------------------------------------------------------
; 状态 1：解析包头 & 瞬间擦除后台
; ---------------------------------------------------------
.state_1_init_parse:
    %a16()
.parse_loop:
    lda [$66]               ; 读时间轴低 16 位
    cmp.w #$FFFF            ; 结束符？
    bne .check_link
    %a8()
    stz $69                 ; 正常结束 (EOF)
    rts
.check_link:
    cmp.w #$FFFE            ; 跨页接力棒？
    bne .normal_parse

    ldy.w #$0004
    lda [$66], y
    tax
    iny : iny
    %a8()
    lda [$66], y
    sta $68
    %a16()
    txa : sta $66
    bra .parse_loop

.normal_parse:
    %a8()
    lda #$80 : sta $2115

    ; 借用 DMA3 瞬间擦除隐藏的图层 (1KB)
    %a16()
    lda.w #$2000 : sta $00F0
    lda $78 : sta $2116
    %a8()
    lda #$09 : sta $4330 : lda #$18 : sta $4331
    %a16() : lda.w #$00F0 : sta $4332 : %a8() : lda #$00 : sta $4334
    %a16() : lda.w #1024 : sta $4335 : %a8() : lda #$08 : sta $420B

    %a16() : lda $66 : clc : adc.w #$0004 : sta $66 : %a8()
    lda [$66]
    %a16() : lda $66 : inc a : sta $66 : %a8()
    lda [$66]
    sta $70
    %a16() : lda $66 : inc a : sta $66 : %a8()
    lda $70 : beq .no_dma_needed
    lda #$03 : sta $69
    rts                     ; 拆帧：本帧清屏结束，下一帧再搬字模，杜绝 P60 VBlank 越界

; ---------------------------------------------------------
; 状态 3：字库限流续传 (每次最多传 20 个字)
; ---------------------------------------------------------
.state_3_dma_resume:
    %a16()
    ldx.w #$0014
    %a8()
    lda #$80 : sta $2115

.dma_loop:
    %a16()
    lda [$66]

    phx
    ldx $78
    cpx.w #$0800
    bne +
    clc : adc.w #$2000
+
    plx

    sta $2116

    lda $66 : inc a : inc a : sta $66
    %a8()

    lda #$01 : sta $4320
    lda #$18 : sta $4321
    lda [$66] : sta $4322
    ldy.w #$01 : lda [$66], y : sta $4323
    ldy.w #$02 : lda [$66], y : sta $4324

    %a16()
    lda.w #64 : sta $4325
    lda $66 : clc : adc.w #$0003 : sta $66
    %a8()

    lda #$04 : sta $420B

    dec $70
    beq .dma_finished

    dex
    bne .dma_loop

    rts

.dma_finished:
    lda #$02 : sta $69
    rts

.no_dma_needed:
    lda #$02 : sta $69
    rts

; ---------------------------------------------------------
; 状态 2：排版渲染
; ---------------------------------------------------------
.state_2_tilemap:
    %a8()
    lda #$80 : sta $2115

    %a16()
    lda.w #$2000 : sta $00F0

    lda $78
    clc : adc.w #$0100
    sta $2116

    %a8()
    lda #$09 : sta $4330
    lda #$18 : sta $4331
    %a16()
    lda.w #$00F0 : sta $4332
    %a8()
    lda #$00 : sta $4334
    %a16()
    lda.w #512 : sta $4335
    %a8()
    lda #$08 : sta $420B

    lda [$66]
    bne +
    jmp .advance_end
+
    sta $71

    %a16() : lda $66 : inc a : sta $66 : %a8()

    lda [$66]
    sta $70

    %a16() : lda $66 : inc a : sta $66

.line_render_loop:
    %a16()
    ; ====== 第一发：画 Top ======
    lda [$66]
    clc : adc $78
    sta $2116

    lda $66 : clc : adc.w #$0002 : sta $66
    lda $66 : sta $4322
    %a8()
    lda $68 : sta $4324
    lda #$01 : sta $4320
    lda #$18 : sta $4321

    %a16()
    lda $70 : and.w #$00FF : asl a : sta $4325
    %a8()
    lda #$04 : sta $420B

    %a16()
    lda $70 : and.w #$00FF : asl a
    clc : adc $66 : sta $66

    ; ====== 第二发：画 Bot ======
    lda [$66]
    clc : adc $78
    sta $2116

    lda $66 : clc : adc.w #$0002 : sta $66
    lda $66 : sta $4322
    %a8()
    lda $68 : sta $4324
    %a16()
    lda $70 : and.w #$00FF : asl a : sta $4325
    %a8()
    lda #$04 : sta $420B

    %a16()
    lda $70 : and.w #$00FF : asl a
    clc : adc $66 : sta $66

    %a8()
    dec $71
    beq .advance_end
    jmp .line_render_loop

.advance_end:
    %a16()
    lda $78 : cmp.w #$0400
    beq .switch_to_B

.switch_to_A:
    lda.w #$0400 : sta $78
    %a8()
    lda #$61 : sta $210b
    lda #$08 : sta $7A
    bra .do_flip

.switch_to_B:
    lda.w #$0800 : sta $78
    %a8()
    lda #$41 : sta $210b
    lda #$04 : sta $7A

.do_flip:
    sta $2108
    stz $69
    rts

; ==============================================================
; 切歌核心调度 (主程序端 - 静音流无缝衔接，无需重置 SPC)
; ==============================================================
switch_track:
    php
    rep #$30

    %a8()
    lda #$03 : sta $40      ; 状态：切歌中 (主循环自动灌静音维持握手)

    %a16()
    lda $35 : and.w #$00FF : asl : asl : tax

    %a8()
    lda.l TRACK_OFFSETS+0, x : sta $2000
    lda.l TRACK_OFFSETS+1, x : sta $2001
    lda.l TRACK_OFFSETS+2, x : sta $2002
    lda.l TRACK_OFFSETS+3, x : sta $2003

    phx
    ldx.w #$00FF
-   dex : bne -
    plx

.wait_msu_ready:
    lda $2000 : and #$80 : bne .wait_msu_ready

    ; 动态字库双缓冲乒乓翻转
    lda $5E : eor #$01 : sta $5E
    beq .use_buffer_A

.use_buffer_B:
    sei
    %a16()
    lda.w #$01D0 : sta $5C
    lda.w #$1E80 : sta $60
    %a8()
    cli
    bra .ping_pong_done

.use_buffer_A:
    sei
    %a16()
    lda.w #$0180 : sta $5C
    lda.w #$1C00 : sta $60
    %a8()
    cli

.ping_pong_done:
    %a16()
    lda $35 : and.w #$00FF : asl : asl : tax

    lda.l TRACK_BYTES+0, x : sta $37
    lda.l TRACK_BYTES+2, x : sta $39
    stz $33
    stz $62 : stz $64       ; 清零已播放字节计步器

    ; 准备新曲目歌词指针
    sei
    lda $35 : and.w #$00FF : sta $58
    asl a : clc : adc $58 : tax

    lda.l Lyric_Stream_Ptrs, x : sta $66
    %a8()
    lda.l Lyric_Stream_Ptrs+2, x : sta $68
    cli

    lda #$01 : sta $69      ; 唤醒歌词引擎准备第一帧清场

    %a8()
    ; 强制灌入 2 帧静音，清空 S-DSP BRR 滤波器状态
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed

    lda $42 : sta $40       ; 恢复目标播放状态 ($01=播放, $00=停止)
    sta $4B
    lda #$05 : sta $4E      ; 唤醒 UI 5 帧流水线

    ; 等待 UI 流水线刷完期间持续喂音
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed

    %a8()
    stz $31 : stz $32 : stz $3F
    lda $35 : sta $5A

    plp
    rts

; ==============================================================
; 根据已播放字节 ($62:$64) 精确反算 UI 时间 ($32分, $31秒, $33余数字节)
; ==============================================================
sync_timer_from_played_bytes:
    php
    rep #$30
    lda $64
    sta $52                 ; 余数 Rem
    lda $62
    sta $50                 ; 被除数低位 / 商 Quo
    ldx.w #$0010

.div_sec_loop:
    asl $50
    rol $52
    bcs .div_sub
    lda $52
    cmp.w #!BYTES_PER_SEC
    bcc .div_next
.div_sub:
    lda $52
    sec
    sbc.w #!BYTES_PER_SEC
    sta $52
    inc $50
.div_next:
    dex
    bne .div_sec_loop

    lda $52
    sta $33

    lda $50
    ldx.w #$0000
    sec
.div_min_loop:
    sbc.w #60
    bcc .div_min_done
    inx
    bra .div_min_loop
.div_min_done:
    adc.w #60
    %a8()
    sta $31
    txa
    sta $32
    plp
    rts

; ==============================================================
; MSU-1 绝对地址热寻址 (原子同步音频、时间与歌词)
; ==============================================================
apply_seek:
    php
    sei                     ; 1. 关中断原子计算已播字节、MSU寻址与UI时间
    rep #$30
    lda $35 : and.w #$00FF : asl : asl : tax

    lda.l TRACK_BYTES+0, x : sec : sbc $37 : sta $62
    lda.l TRACK_BYTES+2, x : sbc $39 : sta $64

    clc
    lda.l TRACK_OFFSETS+0, x : adc $62 : sta $44
    lda.l TRACK_OFFSETS+2, x : adc $64 : sta $46

    jsr sync_timer_from_played_bytes

    %a8()
    lda $44 : sta $2000 : lda $45 : sta $2001
    lda $46 : sta $2002 : lda $47 : sta $2003
    cli

    phx : ldx.w #$00FF
-   dex : bne - : plx

.wait_msu_seek:
    lda $2000 : and #$80 : bne .wait_msu_seek

    lda $35 : cmp $5A
    bne .continue_seek_ping_pong
    jmp .seek_ping_pong_done

.continue_seek_ping_pong:
    %a8()
    lda $5E : eor #$01 : sta $5E
    beq .seek_buffer_A

.seek_buffer_B:
    sei
    %a16() : lda.w #$01D0 : sta $5C : lda.w #$1E80 : sta $60 : %a8()
    cli
    bra .seek_ping_pong_done

.seek_buffer_A:
    sei
    %a16() : lda.w #$0180 : sta $5C : lda.w #$1C00 : sta $60 : %a8()
    cli

.seek_ping_pong_done:
    ; 2. 趁 $40 仍为 $03（$62:$64 冻结），先完成歌词追赶
    %a8()
    stz $69
    jsr silent_catchup_lyrics

    ; 3. 强制灌入 2 帧静音清空滤波器，再恢复播放并刷新 UI
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed

    lda $42 : sta $40
    sta $4B
    lda #$05 : sta $4E

    jsr wait_frame_and_feed
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed
    jsr wait_frame_and_feed

    lda $35 : sta $5A

.seek_end:
    plp
    rts

; =========================================================
; 歌词时间轴哨兵碰撞检测 (扣除 SPC 缓冲未播积压字节)
; =========================================================
check_lyric_sync:
    php
    %a8()
    lda $69
    bne .end

    ; 计算 SPC 缓冲区积压字节 = (4 - $2141) * !BYTES_PER_BLOCK
    lda #$04
    sec
    sbc $2141
    bcs +
    lda #$00
+   cmp #$05
    bcc +
    lda #$04
+
    %ai16()
    and.w #$00FF
    tax
    lda.w #$0000
    cpx.w #$0000
    beq .got_queue_bytes
-   clc
    adc.w #!BYTES_PER_BLOCK
    dex
    bne -
.got_queue_bytes:
    sta $44

    ; 原子计算当前真实播出字节位置 $50:$52 = $62:$64 - 积压字节
    sei
    lda $62
    sec
    sbc $44
    sta $50
    lda $64
    sbc.w #$0000
    sta $52
    cli
    bcs .sync_loop
    stz $50
    stz $52

.sync_loop:
    ldy.w #$0000
    lda [$66], y
    cmp.w #$FFFF
    beq .end

    cmp.w #$FFFE
    bne .do_sync_compare

    ldy.w #$0004
    lda [$66], y
    tax
    iny : iny
    %a8()
    lda [$66], y
    sta $68
    %ai16()
    txa : sta $66
    bra .sync_loop

.do_sync_compare:
    ldy.w #$0002
    lda $52
    cmp [$66], y
    bcc .end
    bne .trigger

    lda $50
    cmp [$66]
    bcc .end

.trigger:
    %a8()
    lda #$01 : sta $69
.end:
    plp : rts

; =========================================================
; 快进/快退后的歌词静默追赶
; =========================================================
silent_catchup_lyrics:
    php
    %a16()
    lda $35 : and.w #$00FF : sta $58
    asl a : clc : adc $58 : tax
    lda.l Lyric_Stream_Ptrs, x : sta $66
    %a8()
    lda.l Lyric_Stream_Ptrs+2, x : sta $68

    %a16()
    lda $66 : sta $72
    stz $74

    %a8()
    lda $68 : sta $48

.loop:
    %a16()
    ldy.w #$0000 : lda [$66], y
    cmp.w #$FFFF : bne .check_link_catchup
    jmp .done_eof

.check_link_catchup:
    cmp.w #$FFFE : bne .do_catchup_compare

    ldy.w #$0004
    lda [$66], y
    tax
    iny : iny
    sei
    %a8()
    lda [$66], y
    sta $68
    %a16()
    txa : sta $66
    cli
    jmp .loop

.do_catchup_compare:
    ldy.w #$0002
    lda $64 : cmp [$66], y : bcc .jump_future : bne .is_past
    lda $62 : cmp [$66] : bcc .jump_future
    bra .is_past

.jump_future:
    jmp .future_found

.is_past:
    %a16()
    lda $66 : sta $72
    lda.w #$0001 : sta $74

    %a8()
    lda $68 : sta $48

.skip_packet:
    %a16()
    lda $66 : clc : adc.w #$0005 : sta $66

    %a8()
    lda [$66] : sta $58
    %a16()
    lda $66 : inc a : sta $66

    lda $58 : and.w #$00FF
    beq +
    sta $52 : asl : asl : clc : adc $52 : clc : adc $66 : sta $66
+
    %a8()
    lda [$66] : sta $58
    %a16() : lda $66 : inc a : sta $66

    lda $58 : and.w #$00FF
    beq .done_skip_lines
    sta $76

    %a8()
    lda [$66] : sta $58
    %a16() : lda $66 : inc a : sta $66

    lda $58 : and.w #$00FF
    asl : asl : clc : adc.w #$0004 : sta $58

.skip_lines_loop:
    lda $66 : clc : adc $58 : sta $66
    dec $76
    bne .skip_lines_loop

.done_skip_lines:
    jmp .loop

.future_found:
    %a8()
    lda $74
    beq .no_past_lyric

    %a16()
    lda $72 : sta $66

    %a8()
    lda $48 : sta $68

    lda #$01 : sta $69
    plp : rts

.no_past_lyric:
    %a8()
    stz $69
    plp : rts

.done_eof:
    %a8()
    lda $74
    beq .no_past_lyric

    %a16()
    lda $72 : sta $66

    %a8()
    lda $48 : sta $68

    lda #$01 : sta $69
    plp : rts