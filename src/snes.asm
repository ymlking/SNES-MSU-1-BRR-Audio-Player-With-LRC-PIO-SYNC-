org $c0ffc0
    ;   0              f01234
    db "BRR AUDIO PLAYER 1029"
    db $35, $00, $0D, $00, $00, $01, $00, $B1, $BC, $4E, $43

org $c0ffe4
	dw brk
	dw brk
	dw brk
	dw nmi
	dw reset
	dw irq
	
org $c0fff4
	dw brk
	dw brk
	dw brk
	dw nmi
	dw reset
	dw irq

org $00ffc0
    ;   0              f01234
    db "BRR AUDIO PLAYER 1029"
    db $35, $00, $0D, $00, $00, $01, $00, $B1, $BC, $4E, $43

org $00ffe4
	dw brk
	dw brk
	dw brk
	dw nmi
	dw reset
	dw irq
	
org $00fff4
	dw brk
	dw brk
	dw brk
	dw nmi
	dw reset
	dw irq

org $00f000
brk:
    jml brk

nmi:
    jml stream_nmi

irq:
    rti

reset:
    ; Set up a consistent SNES state
    sei
    clc
    xce
    %ai16()
    ldx #$1fff
    txs
    pea $0000 : plb : plb

    ; 不再设置直接页为PPU寄存器区域
    ; 直接使用默认零页
    %ai16()
    lda #$0000
    tcd

    %a8()

    lda #$01
    sta $420d   ; enable FastROM

    ; Disable NMI and H-DMA (稍后在main.asm中会重新启用)
    lda #$00
    sta $4200
    sta $420c

    ; 移除强制空白设置（因为不涉及PPU）
    ; 不再设置$2100寄存器

    ; 移除PPU寄存器初始化循环

    ; 恢复零页（如果需要）
    %ai16()
    lda #$0000
    tcd

    jml init