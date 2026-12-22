; ==============================================================
; 8x16 绘制双位数
; ==============================================================
write_digit_pair_8x16:
    php
    %a8()
    %i16()
    
    sta $54                 
    txa
    sta $55                 
    
    sty $2116               
    lda $55 : clc : adc #16 : asl a : sta $2118 : stz $2119 
    lda $54 : clc : adc #16 : asl a : sta $2118 : stz $2119 
    
    %a16()
    tya : clc : adc #$0020 : tay
    %a8()
    sty $2116               
    lda $55 : clc : adc #16 : asl a : inc a : sta $2118 : stz $2119 
    lda $54 : clc : adc #16 : asl a : inc a : sta $2118 : stz $2119 
    
    plp : rts

; ==============================================================
; 8x16 绘制单字符
; ==============================================================
write_char_8x16:
    php 
    %a8()
    %i16()
    pha                     
    
    sty $2116               
    sec : sbc #32 : asl a : sta $2118 : stz $2119
    
    %a16()
    tya : clc : adc #$0020 : tay
    %a8()
    sty $2116               
    pla : sec : sbc #32 : asl a : inc a : sta $2118 : stz $2119
    plp : rts

; ==============================================================
; 画总时长 
; ==============================================================
draw_total_time:
    php 
	%a8() : %i16()                  
    lda #$80 : sta $2115

    lda #$2F : ldy #$0152 : jsr write_char_8x16   
    
    ldx $35
    lda.l TRACK_MINS, x : jsr hex_to_dec
    ldy #$0154 : jsr write_digit_pair_8x16        
    
    lda #$3A : ldy #$0156 : jsr write_char_8x16   
    
    ldx $35
    lda.l TRACK_SECS, x : jsr hex_to_dec
    ldy #$0157 : jsr write_digit_pair_8x16        
    plp : rts
    
; ==============================================================
; 画曲目号 (动态适应 99 或 254)
; ==============================================================
draw_track_number:
    php 
    %a8()
    %i16()
    lda #$80 : sta $2115

    lda.l TOTAL_TRACKS
    cmp #100
    bcs .draw_triple

.draw_pair:
    ; --- 总数 < 100 走老路线 (双位数) ---
    lda $35 : inc : jsr hex_to_dec
    ldy.w #$018C : jsr write_digit_pair_8x16        

    lda #$2F : ldy.w #$018F : jsr write_char_8x16   
    
    lda.l TOTAL_TRACKS : jsr hex_to_dec
    ldy.w #$0191 : jsr write_digit_pair_8x16        
    plp : rts

.draw_triple:
    ; --- 总数 >= 100 走新路线 (三位数) ---
    lda $35 : inc : jsr hex_to_dec_3digits
    ldy.w #$018C : jsr write_digit_triple_8x16   ; 🚀 起点向右移到 018C，把完整的冒号让出来

    lda #$2F : ldy.w #$0190 : jsr write_char_8x16   ; 🚀 斜杠向右移到 0190

    lda.l TOTAL_TRACKS : jsr hex_to_dec_3digits
    ldy.w #$0192 : jsr write_digit_triple_8x16   ; 🚀 总数向右移到 0192
    plp : rts

; ==============================================================
; 🚀 新增算法：十六进制转百、十、个 (最大支持254，输出至 $57, $55, $54)
; ==============================================================
hex_to_dec_3digits:
    php
    %a8()
    %i16()
    ldx.w #0    
    ldy.w #0    
.check_100:
    cmp #100
    bcc .check_10
    sbc #100
    inx
    bra .check_100
.check_10:
    cmp #10
    bcc .done
    sbc #10
    iny
    bra .check_10
.done:
    sta $54     ; 个位
    tya
    sta $55     ; 十位
    txa
    sta $57     ; 百位
    plp
    rts

; ==============================================================
; 🚀 新增绘图器：8x16 绘制三位数 (配合 254 扩容)
; ==============================================================
write_digit_triple_8x16:
    php
    %a8()
    %i16()
    
    sty $2116               
    lda $57 : clc : adc #16 : asl a : sta $2118 : stz $2119 
    lda $55 : clc : adc #16 : asl a : sta $2118 : stz $2119 
    lda $54 : clc : adc #16 : asl a : sta $2118 : stz $2119 
    
    %a16()
    tya : clc : adc #$0020 : tay
    %a8()
    sty $2116               
    lda $57 : clc : adc #16 : asl a : inc a : sta $2118 : stz $2119 
    lda $55 : clc : adc #16 : asl a : inc a : sta $2118 : stz $2119 
    lda $54 : clc : adc #16 : asl a : inc a : sta $2118 : stz $2119 
    
    plp : rts

; ==============================================================
; 画播放模式 (动态中文版)
; ==============================================================
draw_play_mode:
    php 
    %a16()                  
    %i16()
    
    lda $4C : and.w #$0007 : asl a : tax  
    lda.l Mode_Ptrs, x : tay
    
    %a8()                   
    ldx.w #$02D6 : jsr print_string_mixed
    
    plp : rts

; ==============================================================
; 动态绘制当前 艺术家 (独立渲染帧 1)
; ==============================================================
draw_track_artist:
    php
	; 🚀 拦截逻辑：如果是歌词模式，直接退出！
    %a8()
    lda $6A : cmp #$01 : beq .exit_draw_artist
	
    %ai16()                 ; 🚀 必须强制开启全 16 位模式！防止 A 寄存器高位残留垃圾
    lda $35 : and.w #$00FF : asl a : tax
    lda.l Track_Artist_Ptrs, x : tay
    
    %a8()                   
    ldx.w #$00CC : jsr print_string_mixed 

.exit_draw_artist:	
    plp : rts

; ==============================================================
; 动态绘制当前 曲名 (独立渲染帧 2)
; ==============================================================
draw_track_title:
    php
	%a8()
    lda $6A : cmp #$01 : beq .exit_draw_title

    %ai16()                 ; 🚀 同上，强制全 16 位保护！
    lda $35 : and.w #$00FF : asl a : tax
    lda.l Track_Name_Ptrs, x : tay
    
    %a8()                   
    ldx.w #$010C : jsr print_string_mixed  

.exit_draw_title:
    plp : rts
	
; ==============================================================
; 画播放状态 (动态捕获版)
; ==============================================================
draw_play_state:
    php 
    %a16()                  
    %i16()
    
    lda $40 : and.w #$00FF : asl a : tax  
    lda.l State_Ptrs, x : tay
    
    %a8()                   
    ldx.w #$01CC : jsr print_string_mixed  ; 🚀 01C2 + 5个中文字宽 = 01CC (完美衔接)
    
    plp : rts
	
; ==============================================================
; 实时刷新 DSP 水位 (4 - $2141)，已移除冗余的 ERR 计数器渲染
; ==============================================================
draw_debug_osd:
    php
    %a8()
    lda $7C
    bne +
    plp : rts
+
    %i16()
    lda #$80 : sta $2115

    ; 计算已用槽位 = 4 - Free_Slots ($2141)，钳位在 0..4
    lda #$04
    sec
    sbc $2141
    bcs +
    lda #$00
+   cmp #$05
    bcc +
    lda #$04
+   clc
    adc #$30                    ; 转为 ASCII '0'..'4'
    ldy.w #$0259
    jsr write_char_8x16

    plp : rts