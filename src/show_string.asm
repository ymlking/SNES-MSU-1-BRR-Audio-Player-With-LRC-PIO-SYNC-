; ==============================================================
; 三轨智能混合长短腿渲染器 (🚀 24位长指针跨 Bank 降维打击版)
; ==============================================================
print_string_mixed:
    php
    
    ; 🚀 [神仙操作] 将目标地址组合成 24 位指针丢进零页 $00-$02
    %a16()                  
    tya
    sta $00                 ; 纸条低16位：把 Y 寄存器里的字符串偏移量存入 $00 
    %a8()
    lda #$C1
    sta $02                 ; 纸条高8位：写死目标 Bank 号 $C1 存入 $02
    
    %i16()
    lda #$80 : sta $2115    ; 写 PPU 寄存器 (此时 DBR 没变，写入绝对安全！)
    
    ; --- 第一遍: 渲染上半身 ---
    stx $2116               
    ldy.w #$0000            ; 🚀 指针配置完毕，此时 Y 寄存器化身为游标，从 0 开始
.loop_top:
    %a16()                  
    lda [$00], y            ; 🚀 核心魔法：根据纸条上的 24 位坐标越界抓取字符 ID！
    beq .end_top            
    cmp.w #$0080            
    bcs .full_top           
.half_top:
    sec : sbc.w #32         
    asl a                   
    sta $2118               
    iny : iny               
    bra .loop_top
.full_top:
    cmp.w #$00B0                
    bcs .is_dyn_top
.is_stat_top:               
    sec : sbc.w #$0080      
    asl a : asl a
    clc : adc.w #$00C0        
    bra .draw_top
.is_dyn_top:                
    sec : sbc.w #$00B0
    asl a : asl a
    clc : adc $5C           
.draw_top:
    sta $2118               
    inc a                   
    sta $2118               
    iny : iny               
    bra .loop_top
.end_top:

    ; --- 第二遍: 渲染下半身 ---
    %a16()                  
    txa : clc : adc.w #$0020  
    tax
    stx $2116               
    ldy.w #$0000            ; 🚀 游标再次清零，重新从头读一次渲染下半部分
.loop_bot:
    %a16()                  
    lda [$00], y            ; 🚀 继续越界抓取
    beq .end_bot
    cmp.w #$0080
    bcs .full_bot
.half_bot:
    sec : sbc.w #32
    asl a : inc a           
    sta $2118
    iny : iny               
    bra .loop_bot
.full_bot:
    cmp.w #$00B0                
    bcs .is_dyn_bot
.is_stat_bot:               
    sec : sbc.w #$0080
    asl a : asl a
    clc : adc.w #$00C2        
    bra .draw_bot
.is_dyn_bot:                
    sec : sbc.w #$00B0
    asl a : asl a
    clc : adc $5C           
    clc : adc.w #$0002      
.draw_bot:
    sta $2118               
    inc a
    sta $2118               
    iny : iny               
    bra .loop_bot
.end_bot:
    plp
    rts

; ==============================================================
; 初始化静态全中文 UI (完美居中排版版)
; ==============================================================
write_letter:
    php
    %a8() : %i16()                  
    
    ldx.w #$0042 : ldy.w #str_title  : jsr print_string_mixed
    ldx.w #$0081 : ldy.w #str_div    : jsr print_string_mixed
    ldx.w #$00C2 : ldy.w #str_artist : jsr print_string_mixed
    ldx.w #$0102 : ldy.w #str_name   : jsr print_string_mixed
    ldx.w #$0142 : ldy.w #str_dur    : jsr print_string_mixed
    ldx.w #$0182 : ldy.w #str_track  : jsr print_string_mixed
    ldx.w #$01C2 : ldy.w #str_state  : jsr print_string_mixed
    ldx.w #$0282 : ldy.w #str_ctrl1  : jsr print_string_mixed
    ldx.w #$02C2 : ldy.w #str_ctrl2  : jsr print_string_mixed
    ldx.w #$0304 : ldy.w #str_ctrl3  : jsr print_string_mixed
    
    plp : rts

; ==============================================================
; 动态字库 DMA 热更新 (精准打入 VRAM $1C00)
; ==============================================================
do_dynamic_font_dma:
    php
    %a8()
    lda #$80 : sta $2115
    
    %a16()
    lda $60 : sta $2116     
    %a8()

    lda #$01 : sta $4320    ; 🚀 改为 Channel 2 控制
    lda #$18 : sta $4321    ; 🚀 改为 Channel 2 目标 ($2118)

    rep #$30
    lda $35 : and.w #$00FF : sta $58
    asl a : clc : adc $58 : tax     
    
    %a8()
    lda.l Track_Font_Ptrs, x   : sta $4322  ; 🚀 Channel 2 源低位
    lda.l Track_Font_Ptrs+1, x : sta $4323  ; 🚀 Channel 2 源高位
    lda.l Track_Font_Ptrs+2, x : sta $4324  ; 🚀 Channel 2 源 Bank

    rep #$30
    lda $35 : and.w #$00FF : asl a : tax
    lda.l Track_Font_Sizes, x 
    beq .no_dma             
    sta $4325               ; 🚀 Channel 2 尺寸
    
    %a8()
    lda #$04 : sta $420B    ; 🚀 触发 Channel 2 (二进制 00000100)
.no_dma:
    plp : rts

hex_to_dec:
    ldx.w #$0000              
-   cmp #10
    bcc +               
    sbc #10             
    inx                 
    bra -
+   rts

draw_timer:
    php 
    ; 🚀 拦截逻辑：如果是歌词模式，直接退出！
    %a8()
    lda $6A : cmp #$01 : beq .exit_draw_timer
    
    %a8() : %i16()                  
    lda #$80 : sta $2115
    lda $32 : jsr hex_to_dec
    ldy.w #$014C : jsr write_digit_pair_8x16
    lda #$3A : ldy.w #$014E : jsr write_char_8x16
    lda $31 : jsr hex_to_dec
    ldy.w #$014F : jsr write_digit_pair_8x16

.exit_draw_timer:
    plp : rts
	
; ==============================================================
; 🚀 [完美修复版] Start 键：切换 UI / 歌词模式 (补回左侧静态文字)
; ==============================================================
toggle_view_mode:
    php
    %a8()
    lda $6A : eor #$01 : sta $6A  
    
    cmp #$01
    beq .into_lyric_mode
    
.into_ui_mode:
    lda #$01 : sta $212c          ; 1. 隐藏 BG2 歌词玻璃，只显示 BG1 控制台
    
    ; 🚀 2. 抓住下一个 VBlank 开头，瞬间把擦掉的左侧前缀补回来！
    wai                           
    %a8() : %i16()
    ldx.w #$00C2 : ldy.w #str_artist : jsr print_string_mixed
    ldx.w #$0102 : ldy.w #str_name   : jsr print_string_mixed
    ldx.w #$0142 : ldy.w #str_dur    : jsr print_string_mixed
    ldx.w #$0182 : ldy.w #str_track  : jsr print_string_mixed
    ldx.w #$01C2 : ldy.w #str_state  : jsr print_string_mixed
    
    %a8()
    lda #$05 : sta $4E            ; 3. 唤醒 NMI 流水线，重绘右侧的动态数据
    plp : rts

.into_lyric_mode:
    lda #$01 : sta $6C            ; 委托 NMI 瞬间擦除 BG1 中间的数据
    wai                           ; 必须等一帧，让 NMI 把黑板擦干净
    lda #$03 : sta $212c          ; 激活双层叠加显示
    jsr silent_catchup_lyrics     ; 歌词时间轴静默追赶
    plp : rts