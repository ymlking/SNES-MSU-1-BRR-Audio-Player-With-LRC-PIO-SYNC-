; ==============================================================
; 外围控制逻辑 (按键响应)
; ==============================================================
read_joypad:
    php
    %a8()
-   lda $4212               
    and #$01
    bne -

    %a16()
    lda $3D                 
    eor #$FFFF              
    and $4218               
    sta $3B                 
    lda $4218               
    sta $3D                 
    plp
    rts

; ==============================================================
; A键：播放 / 暂停切换 (修复状态栏不刷新 Bug 版)
; ==============================================================
toggle_play_pause:
    php
    sei                     
    %a8()
    lda $40
    cmp #$01                
    beq .do_pause
    lda #$01
    sta $40
    bra .end
.do_pause:
    lda #$02
    sta $40                 
.end:
    ; 🚀 修复核心：状态改完了，必须喊流水线起来干活！
    lda #$05 : sta $4E      ; 挂起旗帜，唤醒 NMI 流水线重绘 UI 
    cli
    plp
    rts

stop_playback:
    php
    %a8()
    lda #$00
    sta $42                 
    jsr switch_track        
    plp
    rts

; ==============================================================
; 自然播完切歌路由器 (修复漏存 Bug 版)
; ==============================================================
auto_next_track:
    php : %a8()
    lda $4C
    cmp #$04 : beq .mode_rd
    cmp #$03 : beq .mode_sr
    cmp #$02 : beq .mode_sp
    cmp #$01 : beq .mode_lr
    
.mode_lp: ; 模式 0 (顺序播放)：到底撞墙停止
    lda $35 : inc : cmp.l TOTAL_TRACKS : bcs .lp_end
    sta $35                     ; 🚀 致命修复：必须把下一首的序号存进物理账本！
    bra .apply_next
.lp_end:
    stz $35 : lda #$00 : sta $42 : bra .apply_jump

.mode_lr: ; 模式 1 (列表循环)：到底卷回开头
    lda $35 : inc : cmp.l TOTAL_TRACKS : bcc .lr_save
    lda #$00                    ; 如果越界，手里拿上 0
.lr_save:
    sta $35                     ; 🚀 致命修复：无论是下一首还是 0，都必须存进账本！
    bra .apply_next

.mode_sp: ; 模式 2 (单曲播放)：播完当前就停
    lda #$00 : sta $42 : bra .apply_jump

.mode_sr: ; 模式 3 (单曲循环)：播完原地复活
    lda #$01 : sta $42 : bra .apply_jump

.mode_rd: ; 模式 4 (随机播放)：找发牌员抽新卡 (内部自带 sta $35)
    jsr get_next_shuffle_track : bra .apply_next

.apply_next:
    lda #$01 : sta $42
.apply_jump:
    jsr switch_track : plp : rts

; ==============================================================
; R键：快进 10 秒 (纯字节基准 + 原子互斥版)
; ==============================================================
ff_10_sec:
    php
    sei
    %a8()
    lda $40 : cmp #$01 : beq +
    cli : plp : rts                     
+
    lda #$03 : sta $40            
    lda #$01 : sta $4A          ; 上锁，禁止 NMI 扣减账本

    rep #$30                    
    lda $37 : sec : sbc.w #(!SKIP_10S_BYTES&$FFFF) : sta $50
    lda $39 : sbc.w #(!SKIP_10S_BYTES>>16) : sta $52     
    cli

.ff_check_loop:
    rep #$30                    
    lda $52 : bmi .ff_debt_exists
    jmp .ff_done                
.ff_debt_exists:
    sec : lda.w #0 : sbc $50 : sta $44
    lda.w #0 : sbc $52 : sta $46

    %a8()
    lda $4C
    cmp #$04 : beq .ff_mode_rd
    cmp #$03 : beq .ff_mode_sr
    cmp #$02 : beq .ff_mode_sp
    cmp #$01 : beq .ff_mode_lr

.ff_mode_lp:
    lda $35 : inc : cmp.l TOTAL_TRACKS : bcs .ff_album_end
    sta $35 : bra .ff_apply_debt
.ff_mode_lr:
    lda $35 : inc : cmp.l TOTAL_TRACKS : bcc +
    lda #$00
+   sta $35 : bra .ff_apply_debt
.ff_mode_sp:
    jmp .ff_stop_current
.ff_mode_sr:
    bra .ff_apply_debt
.ff_mode_rd:
    jsr get_next_shuffle_track
    bra .ff_apply_debt

.ff_apply_debt:
    rep #$30                    
    lda $35 : and.w #$00FF : asl : asl : tax
    lda.l TRACK_BYTES+0, x : sec : sbc $44 : sta $50
    lda.l TRACK_BYTES+2, x : sbc $46 : sta $52
    jmp .ff_check_loop

.ff_done:
    sei
    rep #$30                    
    lda $50 : sta $37
    lda $52 : sta $39
    %a8()
    lda #$00 : sta $4A          
    lda #$01 : sta $42
    cli
    jsr apply_seek              ; 由字节数统一反算时间、寻址与歌词
    plp : rts

.ff_album_end:  
    %a8()
    lda #$00 : sta $4A          
    stz $35 : stz $31 : stz $32
    lda #$00 : sta $42 : jsr switch_track
    plp : rts

.ff_stop_current: 
    %a8()
    lda #$00 : sta $4A          
    stz $31 : stz $32
    lda #$00 : sta $42 : jsr switch_track
    plp : rts

; ==============================================================
; L键：快退 10 秒 (纯字节基准 + 原子互斥版)
; ==============================================================
rw_10_sec:
    php
    sei
    %a8()
    lda $40 : cmp #$01 : beq +
    cli : plp : rts                     
+
    lda #$03 : sta $40            
    lda #$01 : sta $4A          

    rep #$30                    
    lda $37 : clc : adc.w #(!SKIP_10S_BYTES&$FFFF) : sta $50
    lda $39 : adc.w #(!SKIP_10S_BYTES>>16) : sta $52     
    cli

.rw_check_loop:
    rep #$30                    
    lda $35 : and.w #$00FF : asl : asl : tax
    lda $52 : cmp.l TRACK_BYTES+2, x : bcs .rw_check_low
    jmp .rw_done                
.rw_check_low:
    bne .rw_overflow
    lda $50 : cmp.l TRACK_BYTES+0, x : bcs .rw_overflow
    jmp .rw_done                

.rw_overflow:
    lda $50 : sec : sbc.l TRACK_BYTES+0, x : sta $50
    lda $52 : sbc.l TRACK_BYTES+2, x : sta $52

    %a8()
    lda $4C
    cmp #$04 : beq .rw_mode_rd
    cmp #$03 : beq .rw_mode_sr
    cmp #$02 : beq .rw_mode_sp
    cmp #$01 : beq .rw_mode_lr
    
.rw_mode_lp:
    lda $35 : beq .do_hit_left
    dec : sta $35 : bra .rw_apply_debt
.do_hit_left:
    jmp .rw_hit_wall_left
.rw_mode_lr:
    lda $35 : bne +
    lda.l TOTAL_TRACKS
+   dec : sta $35 : bra .rw_apply_debt
.rw_mode_sp:
    jmp .rw_hit_wall_left
.rw_mode_sr:
    bra .rw_apply_debt
.rw_mode_rd:
    jsr get_next_shuffle_track
    bra .rw_apply_debt

.rw_apply_debt:
    jmp .rw_check_loop

.rw_done:
    sei
    rep #$30                    
    lda $50 : sta $37
    lda $52 : sta $39
    %a8()
    lda #$00 : sta $4A          
    lda #$01 : sta $42
    cli
    jsr apply_seek
    plp : rts

.rw_hit_wall_left: 
    %a8()
    lda #$00 : sta $4A          
    stz $31 : stz $32
    lda #$01 : sta $42 : jsr switch_track
    plp : rts
	
; ==============================================================
; 方向右：下一首 (完美状态继承版)
; ==============================================================
next_track:
    php
    %a8()
    
    ; --- 1. 计算目标曲目 ---
    lda $4C
    cmp #$04 : bne .not_random
    jsr get_next_shuffle_track  ; RD模式：抽牌，结果自动进入 $35
    bra .apply_state
.not_random:
    lda $35                     ; 普通模式：+1
    inc                     
    cmp.l TOTAL_TRACKS      
    bcc +
    lda #$00                
+   sta $35

.apply_state:
    ; --- 2. 状态检查与继承 ---
    lda $40
    cmp #$01                    ; 原来在播放吗？
    beq .is_playing
    lda #$00 : sta $42          ; 原来没放，切过去也不放
    bra .do_switch
.is_playing:
    lda #$01 : sta $42          ; 原来在放，切过去继续放
.do_switch:
    jsr switch_track
    plp
    rts

; ==============================================================
; 方向左：上一首 (完美状态继承版)
; ==============================================================
prev_track:
    php
    %a8()
    
    ; --- 1. 计算目标曲目 ---
    lda $4C
    cmp #$04 : bne .not_random
    jsr get_next_shuffle_track  ; RD模式也算作“换牌”
    bra .apply_state
.not_random:
    lda $35                     ; 普通模式：-1
    bne +
    lda.l TOTAL_TRACKS      
+   dec                     
    sta $35

.apply_state:
    ; --- 2. 状态检查与继承 ---
    lda $40 : cmp #$01 : beq .is_playing
    lda #$00 : sta $42 : bra .do_switch
.is_playing:
    lda #$01 : sta $42
.do_switch:
    jsr switch_track
    plp
    rts

; ==============================================================
; 方向下：下 10 首 (完美无溢出修正版)
; ==============================================================
next_10_track:
    php
    %a8()
    
    lda $4C
    cmp #$04 : bne .not_random
    jsr get_next_shuffle_track  ; 随机模式不用算，直接抽一张
    bra .apply_state

.not_random:
    ldx.w #10                   ; 循环 10 次单步推进
.loop:
    lda $35 : inc a
    cmp.l TOTAL_TRACKS : bcc +
    lda #$00                    ; 越界直接归零
+   sta $35
    dex : bne .loop

.apply_state:
    lda $40 : cmp #$01 : beq .is_playing
    lda #$00 : sta $42 : bra .do_switch
.is_playing:
    lda #$01 : sta $42
.do_switch:
    jsr switch_track
    plp
    rts

; ==============================================================
; 方向上：上 10 首 (完美无溢出修正版)
; ==============================================================
prev_10_track:
    php
    %a8()
    
    lda $4C
    cmp #$04 : bne .not_random
    jsr get_next_shuffle_track  ; 随机模式抽卡
    bra .apply_state

.not_random:
    ldx.w #10                   ; 循环 10 次单步后退
.loop:
    lda $35 : bne +
    lda.l TOTAL_TRACKS          ; 如果是首曲，借位到末尾
+   dec a
    sta $35
    dex : bne .loop

.apply_state:
    lda $40 : cmp #$01 : beq .is_playing
    lda #$00 : sta $42 : bra .do_switch
.is_playing:
    lda #$01 : sta $42
.do_switch:
    jsr switch_track
    plp
    rts
	
; ==============================================================
; 【核心引擎】PPU 硬件高熵随机数发生器 (打破宿命循环版)
; ==============================================================
get_random_entropy:
    php : %ai8()
    phx : phy
    lda $2137 
    lda $213c : tax : lda $213c
    
    ; 🚀 [记忆演化锁] 让新的扫描线数据与旧种子发生化学反应，不再直接抹杀历史
    lda $213d 
    eor $56             ; 第一步：与上一次的随机数残留进行异或混合
    clc : adc #$13      ; 第二步：加上一个奇数常量质数 (防 0 死锁)，完成变异
    eor $6E             ; 🚀 [新增] 第三步：叠加上 NMI 提供的全天候白噪音
    sta $56             ; 第四步：将变异后的新物种存回 $56
    
    lda $213d           ; 恢复原本给后续运算使用的 V-Counter
    txa : eor $56 : eor $33          
    ply : plx : plp : rts

; ==============================================================
; 获取一个 0 到 A 之间的完美随机数
; ==============================================================
get_rand_mod:
    php
    %a8()
    inc a
    sta $49                 ; 使用 $49 安全保存除数

    jsr get_random_entropy
    sta $4204
    jsr get_random_entropy
    sta $4205

    lda $49
    sta $4206               ; 写入除数瞬间触发运算

    nop : nop : nop : nop
    nop : nop : nop : nop
    
    lda $4216               ; 取余数
    plp
    rts

; ==============================================================
; Fisher-Yates WRAM 洗牌算法 ($7E0100)
; ==============================================================
init_shuffle_array:
    php
    rep #$30
    lda.l TOTAL_TRACKS
    and #$00FF
    tax
    dex
    %a8()
.fill_loop:
    txa
    sta.l $7e0100, x
    dex
    bpl .fill_loop
    plp
    rts

do_fisher_yates:
    php
    rep #$30
    lda.l TOTAL_TRACKS
    and #$00FF
    dec a
    tax
.shuffle_loop:
    cpx #$0000
    beq .done

    %a8()
    txa
    jsr get_rand_mod

    rep #$30
    and #$00FF
    tay

    %a8()
    lda.l $7e0100, x
    sta $48                 ; 使用 $48 充当安全的交换手

    phx : tyx
    lda.l $7e0100, x
    plx

    sta.l $7e0100, x

    phx : tyx
    lda $48
    sta.l $7e0100, x
    plx

    rep #$30
    dex
    bra .shuffle_loop
.done:
    plp
    rts

; ==============================================================
; 🚀 魔术洗牌法：洗牌并将当前歌曲藏在牌堆底 (单曲防爆版)
; ==============================================================
reshuffle_and_hide_current:
    php
    jsr init_shuffle_array
    
    %ai8()
    lda.l TOTAL_TRACKS
    cmp #$02
    bcc .single_track_safe  ; 🚨 [单曲防爆锁] 如果总数 < 2 (只有 1 首歌)，直接避险跳出

    jsr do_fisher_yates

    ; 🚀 逆向思维寻找法：避开 CPU 不支持 cpx.l 的硬件缺陷
    lda.l TOTAL_TRACKS      
    tax                     
    dex                     
    
    lda $35                 
.find_loop:
    cmp.l $7e0100, x        
    beq .found              
    dex                     
    bpl .find_loop          

    bra .done_search        

.found:
    lda.l $7e0100           
    pha                     
    lda.l $7e0100, x        
    sta.l $7e0100           
    pla                     
    sta.l $7e0100, x        

.done_search:
    lda #$01
    sta $4D                 ; 🚀 正常情况：魔术藏牌后，发牌员直接从第 1 张牌开始发
    plp
    rts

.single_track_safe:
    ; 🚨 避险操作：不洗牌不藏牌，发牌指针永远指向 0，防止阵列越界
    stz $4D
    plp
    rts

; ==============================================================
; 抽取下一张随机牌
; ==============================================================
get_next_shuffle_track:
    php 
    %a8()
    lda $4D : cmp.l TOTAL_TRACKS : bcc .fetch
    
    jsr reshuffle_and_hide_current  ; 🚀 牌抽干了，触发魔术洗牌无限续杯！
    
.fetch:
    rep #$30
    lda $4D
    and #$00FF
    tax

    %a8()
    lda.l $7e0100, x
    sta $35
    inc $4D
    plp 
    rts

; ==============================================================
; 模式切换触发器 (Select 键) - 修复 VRAM 冲突版
; ==============================================================
toggle_play_mode:
    php
    %a8()
    lda $4C : inc : cmp #$05
    bcc .save
    lda #$00
.save:
    sta $4C

    ; 🚨 删除了原有的 jsr draw_play_mode
    lda #$01 : sta $5B      ; 🚀 写入脏标记，通知 NMI 在下一帧安全重绘模式 UI

    lda $4C
    cmp #$04 : bne .end
    
    ; 切入模式 4 (真随机)：后台进行魔术洗牌
    jsr reshuffle_and_hide_current
.end:
    plp
    rts
	
; ==============================================================
; X键：切换传输模式、采样率与 DSP 缓冲水位显示 (PIO-SYNC 32KHZ BUF: 4/4)
; ==============================================================
toggle_debug_osd:
    php
    %a8()
    lda $7C
    eor #$01
    sta $7C
    bne +
    jmp .hide_osd
+
.show_osd:
    wai                         ; 等待 VBlank 安全写入 BG1 静态标签
    %a8() : %i16()
    lda #$80 : sta $2115

    ; --- 1. 写入 PIO-SYNC 标识 ($0245..$024D) ---
    lda #$50 : ldy.w #$0245 : jsr write_char_8x16   ; 'P'
    lda #$49 : ldy.w #$0246 : jsr write_char_8x16   ; 'I'
    lda #$4F : ldy.w #$0247 : jsr write_char_8x16   ; 'O'
    lda #$2D : ldy.w #$0248 : jsr write_char_8x16   ; '-'
    lda #$53 : ldy.w #$0249 : jsr write_char_8x16   ; 'S'
    lda #$59 : ldy.w #$024A : jsr write_char_8x16   ; 'Y'
    lda #$4E : ldy.w #$024B : jsr write_char_8x16   ; 'N'
    lda #$43 : ldy.w #$024C : jsr write_char_8x16   ; 'C'
    lda #$20 : ldy.w #$024D : jsr write_char_8x16   ; ' '

    ; --- 2. 根据编译期采样率写入 5 字符标签 ($024E..$0253) ---
if !SAMPLERATE == 16000
    lda #$31 : ldy.w #$024E : jsr write_char_8x16   ; '1'
    lda #$36 : ldy.w #$024F : jsr write_char_8x16   ; '6'
elseif !SAMPLERATE == 24000
    lda #$32 : ldy.w #$024E : jsr write_char_8x16   ; '2'
    lda #$34 : ldy.w #$024F : jsr write_char_8x16   ; '4'
else
    lda #$33 : ldy.w #$024E : jsr write_char_8x16   ; '3'
    lda #$32 : ldy.w #$024F : jsr write_char_8x16   ; '2'
endif
    lda #$4B : ldy.w #$0250 : jsr write_char_8x16   ; 'K'
    lda #$48 : ldy.w #$0251 : jsr write_char_8x16   ; 'H'
    lda #$5A : ldy.w #$0252 : jsr write_char_8x16   ; 'Z'
    lda #$20 : ldy.w #$0253 : jsr write_char_8x16   ; ' '

    ; --- 3. 写入 BUF 静态标签 ($0254..$025B，动态数字位于 $0259) ---
    lda #$42 : ldy.w #$0254 : jsr write_char_8x16   ; 'B'
    lda #$55 : ldy.w #$0255 : jsr write_char_8x16   ; 'U'
    lda #$46 : ldy.w #$0256 : jsr write_char_8x16   ; 'F'
    lda #$3A : ldy.w #$0257 : jsr write_char_8x16   ; ':'
    lda #$20 : ldy.w #$0258 : jsr write_char_8x16   ; ' '
    lda #$2F : ldy.w #$025A : jsr write_char_8x16   ; '/'
    lda #$34 : ldy.w #$025B : jsr write_char_8x16   ; '4'
    jsr draw_debug_osd          ; 立即刷新首帧水位数值
    plp : rts

.hide_osd:
    wai                         ; 等待 VBlank 擦除 $0245..$025B 共 23 字符
    %a8() : %i16()
    lda #$80 : sta $2115
    ldx.w #$0245
-   lda #$20                    ; ' '
    txy
    jsr write_char_8x16
    inx
    cpx.w #$025C
    bne -
    plp : rts