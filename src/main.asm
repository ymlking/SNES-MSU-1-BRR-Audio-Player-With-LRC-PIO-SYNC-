exhirom
math pri on
math round off

incsrc "macros.asm"
incsrc "snes.asm"

; ==============================================================
; 1. 核心参数配置 (支持 32000Hz / 24000Hz / 16000Hz，默认 32000Hz)
; ==============================================================
if not(defined("SAMPLERATE"))
    !SAMPLERATE = 32000
endif

if !SAMPLERATE == 16000
    !SPC_DIVIDER = 168
    !BLOCK_SIZE = 189
    !CHUNK1 = 189
    !CHUNK2 = 0
    print "Mode detected: Standard (16kHz)"
elseif !SAMPLERATE == 24000
    !SPC_DIVIDER = 176
    !BLOCK_SIZE = 297
    !CHUNK1 = 189
    !CHUNK2 = 108
    print "Mode detected: Medium (24kHz)"
else
    !SAMPLERATE = 32000
    !SPC_DIVIDER = 168
    !BLOCK_SIZE = 378
    !CHUNK1 = 189
    !CHUNK2 = 189
    print "Mode detected: High (32kHz)"
endif

; 派生时间轴与字节率常量 (立体声 BRR 每 16 采样点 = 18 字节)
!BYTES_PER_BLOCK #= !BLOCK_SIZE*2
!BYTES_PER_SEC   #= (!SAMPLERATE/16)*18
!SKIP_10S_BYTES  #= round((!BYTES_PER_SEC*10)/!BYTES_PER_BLOCK, 0)*!BYTES_PER_BLOCK

; ==============================================================
; 初始化入口
; ==============================================================
org $c08000
base $808000
init:
    phk
    plb

    jsr init_ppu_blue_background

    %a8()
    lda #$00
    sta $2000
    sta $2001
    sta $2002
    sta $2003

    ; 终极冷启动洗地 (清理整个 $0000-$00FF)
    rep #$30
    lda #$0000
    ldx #$00FE
.clear_dp:
    sta $00, x
    dex
    dex
    bpl .clear_dp

    jsr spc_init_driver

    %a8()
    lda #$00
    sta $420c               ; 全程关闭 HDMA (改用主循环 3 字节闭环握手)

    lda #$0f
    sta $2100

    lda #$81
    sta $4200

; ==============================================================
; 外围状态机初始化与主循环
; 状态定义 ($40): 00=停止, 01=播放, 02=暂停, 03=切歌寻址(灌静音)
; ==============================================================
    %a16()
    stz $35
    stz $37
    stz $39
    stz $3D
    stz $3B

    %a8()
    stz $3F
    stz $41
    stz $42
    stz $4C                 ; 播放模式 0=顺序,1=列表循环,2=单曲,3=单曲循环,4=随机
    stz $4D                 ; 洗牌阵列指针
    lda #$FF : sta $4B      ; 强制首次刷新播放状态
    stz $4F                 ; NMI 重入互斥锁初始化
    stz $5F                 ; 长按计时器
    stz $5B                 ; 模式切换脏标记初始化

    stz $69                 ; 歌词 NMI 脏标记初始化
    stz $6A                 ; 视图模式 (0=UI, 1=歌词)

    ; 歌词双缓冲引擎状态
    %a16()
    lda.w #$0800 : sta $78  ; $78(16位): 隐藏图层的 VRAM 基址 (起步 B 区 $0800)
    %a8()
    lda #$04 : sta $7A      ; $7A(8位): 当前显示图层的 2108 寄存器值 (起步 A 区 $04)

    ; 乒乓缓冲器初始化
    stz $5E                 ; $5E: 乒乓旗帜 (0=A区, 1=B区)
    %a16()
    lda.w #$0180 : sta $5C  ; $5C: A区字模 Tile 起点编号
    lda.w #$1C00 : sta $60  ; $60: A区 VRAM 物理基地址
    %a8()

    lda #$01
    sta $40

    jsr switch_track

.main_loop:
    jsr service_audio_stream ; 主循环高频闭环喂音 (不阻塞)
    %a8()
    lda $7D                  ; 等待 NMI 置位新帧标志
    beq .main_loop
    stz $7D                  ; 消费本帧标志，执行每帧 1 次的控制与歌词逻辑

    jsr read_joypad

    %a8()
    lda $3F
    beq +
    stz $3F
    jsr auto_next_track
    jmp .main_loop
+

    ; 每一帧都在主循环里检查歌词时间轴
    lda $6A
    cmp #$01                ; 只有在歌词模式下才检查
    bne .skip_lyric_sync
    jsr check_lyric_sync

.skip_lyric_sync:

    %a16()
    lda $3B

    bit #$1000              ; Start 键：切换视图模式
    beq +
    jsr toggle_view_mode
    jmp .main_loop
+
    bit #$2000              ; Select 键：切换播放模式
    beq +
    jsr toggle_play_mode
    jmp .main_loop
+
    bit #$0080              ; A 键：播放/暂停
    beq +
    jsr toggle_play_pause
    jmp .main_loop
+
    bit #$0040              ; X 键：开关 DSP 水位与重传计数显示
    beq +
    jsr toggle_debug_osd
    jmp .main_loop
+
    bit #$8000              ; B 键：停止
    beq +
    jsr stop_playback
    jmp .main_loop
+
    bit #$0100              ; 右键：下一首
    beq +
    jsr next_track
    jmp .main_loop
+
    bit #$0200              ; 左键：上一首
    beq +
    jsr prev_track
    jmp .main_loop
+
    bit #$0400              ; 方向下：下 10 首
    beq +
    jsr next_10_track
    jmp .main_loop
+
    bit #$0800              ; 方向上：上 10 首
    beq +
    jsr prev_10_track
    jmp .main_loop
+

    ; =========================================================
    ; 长按物理快进/快退连发引擎
    ; =========================================================
    lda $3D                 ; 获取实时长按(电平)状态

    bit #$0010              ; 检查 R 键是否被按住
    bne .hold_r
    bit #$0020              ; 检查 L 键是否被按住
    bne .hold_l

    ; 如果 R 和 L 都没被按住，预置计时器为 26 (按下后 4 帧即首次触发)
    %a8()
    lda #26 : sta $5F
    jmp .main_loop

.hold_r:
    %a8()
    lda $5F : inc a : sta $5F
    cmp #30
    bcc +

    stz $5F
    jsr ff_10_sec
+
    jmp .main_loop

.hold_l:
    %a8()
    lda $5F : inc a : sta $5F
    cmp #30
    bcc +

    stz $5F
    jsr rw_10_sec
+
    jmp .main_loop

; ==============================================================
; PPU 初始化 (双图层 + 独立调色板)
; ==============================================================
init_ppu_blue_background:
    php
    %ai8()

    lda #$8f
    sta $2100

    stz $2133
    stz $2106
    stz $212c
    stz $212d
    stz $212e
    stz $212f
    stz $2130
    stz $2131
    stz $2101

-   lda $4212
    bpl -

    stz $2105
    stz $2107               ; BG1 Tilemap 锁定在 $0000
    lda #$04
    sta $2108               ; BG2 Tilemap 初始锁定在 $0400 (A 区)
    stz $2109
    stz $210a

    lda #$41                ; BG2 字模基址 $4000，BG1 字模基址 $1000
    sta $210b
    stz $210c

    stz $210d : stz $210d
    stz $210e : stz $210e
    stz $210f : stz $210f
    stz $2110 : stz $2110

    lda #$80
    sta $2115

    stz $2121
    lda #$63
    sta $2122
    lda #$7e
    sta $2122

    lda #$01
    sta $2121               ; BG1 Palette 0
    lda #$ff : sta $2122 : lda #$7f : sta $2122

    lda #$05
    sta $2121               ; BG1 Palette 1
    lda #$E0 : sta $2122 : lda #$03 : sta $2122

    lda #$21 : sta $2121    ; BG2 Palette 0
    lda #$ff : sta $2122 : lda #$7f : sta $2122

    lda #$25 : sta $2121    ; BG2 Palette 1
    lda #$ff : sta $2122 : lda #$03 : sta $2122

    ; 清平全盘 64KB VRAM
    stz $2116
    stz $2117

    %i16()
    ldx.w #$8000
-   stz $2118
    stz $2119
    dex
    bne -

    %a8()
    lda #$00
    sta $2116
    lda #$10
    sta $2117

    lda #$80
    sta $2115
    jsl load_static_font

    ; 预填充 A/B 歌词区为空格
    %a16()
    lda.w #$2000 : sta $00F0
    lda.w #$0400 : sta $2116
    %a8()
    lda #$09 : sta $4330 : lda #$18 : sta $4331
    %a16() : lda.w #$00F0 : sta $4332 : %a8() : lda #$00 : sta $4334
    %a16() : lda.w #2048 : sta $4335 : %a8() : lda #$08 : sta $420B

    lda #$00
    sta $2107
    jsr write_letter

-   lda $4212
    bmi -

    lda #$01                ; 开机仅点亮 BG1 UI
    sta $212c

    stz $212d
    stz $2130
    stz $2131

    plp
    rts

; ==============================================================
; 模块包含区 (顺序请勿打乱)
; ==============================================================
incsrc "show_string.asm"
incsrc "ui.asm"
incsrc "controls.asm"
incsrc "player_core.asm"

; ==============================================================
; 核心系统与 SPC 驱动 (留在 Bank $C0 保护区)
; ==============================================================
incsrc "spc.asm"

; ==============================================================
; 海量数据下放区：切入 Bank $C1
; ==============================================================
org $C10000
incsrc "playlist.asm"
incsrc "ui_data.asm"
