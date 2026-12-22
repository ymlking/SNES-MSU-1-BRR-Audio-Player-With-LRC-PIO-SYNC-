#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# 编译命令: pyinstaller --noconsole --onefile --name "SNES MSU-1 BRR 标清动态歌词数字专辑压制台(PIO-SYNC版)" "SNES MSU-1 BRR 标清动态歌词数字专辑压制台(PIO-SYNC版).py"

import os
import sys
import subprocess
import threading
import re
from pathlib import Path
import tkinter as tk
from tkinter import ttk, filedialog, messagebox, scrolledtext

try:
    from PIL import Image, ImageFont, ImageDraw
except ImportError:
    messagebox.showerror("缺少依赖", "请先在命令行运行: pip install Pillow")
    sys.exit(1)

# =========================================================
# 环境路径与工具绑定
# =========================================================
if getattr(sys, 'frozen', False):
    BASE_DIR = os.path.dirname(sys.executable)
else:
    BASE_DIR = os.path.dirname(os.path.abspath(__file__))

PROJECT_NAME = "music_album"
OUTPUT_DIR = os.path.join(BASE_DIR, "SFC_Album")
SRC_DIR = os.path.join(BASE_DIR, "src")
TEMP_DIR = SRC_DIR 
TOOL_DIR = os.path.join(BASE_DIR, "toolchain")

# 确保目录存在
for d in [OUTPUT_DIR, SRC_DIR, TOOL_DIR]:
    if not os.path.exists(d): 
        os.makedirs(d)

def get_tool_path(tool_name):
    exe_path = os.path.join(TOOL_DIR, f"{tool_name}.exe")
    return exe_path if os.path.exists(exe_path) else tool_name

FFMPEG_EXE = get_tool_path("ffmpeg")
ASAR_EXE = get_tool_path("asar")
BRR_ENCODER_EXE = get_tool_path("brr_encoder")

MAIN_ASM = os.path.join(SRC_DIR, "main.asm")
PLAYLIST_ASM = os.path.join(SRC_DIR, "playlist.asm")
UI_DATA_ASM = os.path.join(SRC_DIR, "ui_data.asm")

# =========================================================
# 核心图形辅助函数 & 歌词解析引擎
# =========================================================
def get_text_width(text):
    return sum(16 if ord(c) > 127 else 8 for c in text)

class LyricStreamCompiler:
    def __init__(self, font_main):
        # 🚀🚀🚀 [终极扩容] 容量暴增至 254 个字！同屏再多字也绝对踩不到尾巴！
        self.MAX_SLOTS = 254            
        self.vram_buffer = [None] * self.MAX_SLOTS  
        
        self.current_slot = 0            # 环形指针依然从 0 算起
        
        # 👇【修改这里】将 VRAM 物理基址从 0x2020 改为 0x4020
        # 往后平移 32 个 Word，把 VRAM $4000~$401F 永远留给代表空格的 Tile 0
        self.VRAM_BASE_WORD = 0x4020     
        
        self.TILE_ID_BASE = 0x0004       
        
        self.font_main = font_main       
        self.unique_glyphs = {}

    def extract_glyph(self, char):
        if char in self.unique_glyphs: return
        img = Image.new('1', (16, 16), 0)
        draw = ImageDraw.Draw(img)
        draw.text((0, 0), font=self.font_main, text=char, fill=1)
        pixels = img.load()
        tile_data = bytearray()
        offsets = [(0,0), (8,0), (0,8), (8,8)]
        for ox, oy in offsets:
            for y in range(8):
                p0 = 0
                for x in range(8):
                    if pixels[ox + x, oy + y]: p0 |= (1 << (7 - x))
                tile_data.extend([p0, 0x00])
        self.unique_glyphs[char] = tile_data

    # 🚀 升级版：动态多行渲染数据打包引擎 (精准物理体积计算版)
    def compile_lyric_line(self, lines_data, brr_bytes):
        # 🚀 [修复 1] 依然清空本行记录，保证单数据包自给自足
        self.vram_buffer = [None] * self.MAX_SLOTS  
                
        dma_tasks = []
        lines_tiles = [] 
        
        # --- 🚀 新增：精准记录当前歌词包的绝对物理体积 ---
        byte_size = 0
        
        for vram_start, lyric_text, is_highlight in lines_data:
            top_tiles, bot_tiles = [], []
            base_attr = 0x2400 if is_highlight else 0x2000
            
            for char in lyric_text:
                if char == ' ': 
                    top_tiles.append(f"${base_attr:04X}") 
                    bot_tiles.append(f"${base_attr:04X}")
                    continue
                    
                is_ascii = ord(char) < 128
                
                if char in self.vram_buffer:
                    slot_id = self.vram_buffer.index(char) 
                else:
                    slot_id = self.current_slot            
                    self.vram_buffer[slot_id] = char
                    self.extract_glyph(char)
                    vram_target = self.VRAM_BASE_WORD + (slot_id * 32)
                    rom_source = f"lyric_glyph_{ord(char):04X}"
                    dma_tasks.append(f"    dw ${vram_target:04X} \n    dl {rom_source}")
                    self.current_slot = (self.current_slot + 1) % self.MAX_SLOTS

                base_tile = self.TILE_ID_BASE + (slot_id * 4)
                
                top_tiles.append(f"${base_attr + base_tile:04X}")
                bot_tiles.append(f"${base_attr + base_tile + 2:04X}")
                if not is_ascii:
                    top_tiles.append(f"${base_attr + base_tile + 1:04X}")
                    bot_tiles.append(f"${base_attr + base_tile + 3:04X}")
            
            lines_tiles.append({
                "vram_top": vram_start,
                "vram_bot": vram_start + 0x0020,
                "top": top_tiles,
                "bot": bot_tiles
            })

        # --- 🚀 数学计算体积 (杜绝基于文本数逗号) ---
        byte_size += 4                          # 时间轴 (dd)
        byte_size += 1                          # 对齐位 (db)
        byte_size += 1                          # DMA 任务数 (db)
        byte_size += len(dma_tasks) * 5         # 每个 DMA 任务 5 字节 (dw=2 + dl=3)
        byte_size += 1                          # 行数 (db)
        byte_size += 1                          # 单行宽 (db)
        
        for line in lines_tiles:
            byte_size += 2                      # VRAM Top 坐标 (dw)
            byte_size += len(line['top']) * 2   # Top 属性字 (每字 dw)
            byte_size += 2                      # VRAM Bot 坐标 (dw)
            byte_size += len(line['bot']) * 2   # Bot 属性字 (每字 dw)

        # 生成汇编文本 (保持不变)
        asm = f"; --- 动态多行渲染包 ---\n"
        asm += f"    dd ${brr_bytes:08X}   ; 时间轴\n"
        asm += f"    db $00                ; 预留对齐位\n"
        asm += f"    db ${len(dma_tasks):02X} ; DMA 字模数\n"
        for task in dma_tasks: asm += task + "\n"
        
        asm += f"    db ${len(lines_tiles):02X} ; 物理渲染行数\n"
        asm += f"    db $1C                ; 单行宽\n"
        
        for line in lines_tiles:
            asm += f"    dw ${line['vram_top']:04X} \n"
            asm += f"    dw " + ", ".join(line['top']) + "\n"
            asm += f"    dw ${line['vram_bot']:04X} \n"
            asm += f"    dw " + ", ".join(line['bot']) + "\n"
            
        asm += "\n"
        
        # 🚀 同时返回生成的代码和精准计算出的物理字节数
        return asm, byte_size

# =========================================================
# GUI 主程序
# =========================================================
class SFC_MSU_Builder(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("SNES MSU-1 BRR 标清动态歌词数字专辑压制台(PIO-SYNC版)")
        self.minsize(850, 600)
        self.config(bg="#F5F5F7") 
        self.style = ttk.Style()
        self.style.configure(".", font=("宋体", 10))
        self.style.configure("Title.TLabel", font=("Microsoft YaHei", 14, "bold"), foreground="#2c3e50")
        
        self.tracks = []
        self.MAX_TRACKS = 254  
        self.create_widgets()

    def validate_pixel_width(self, text):
        return get_text_width(text) <= 160

    def truncate_text(self, text):
        while get_text_width(text) > 160 and len(text) > 0:
            text = text[:-1]
        return text

    def get_selected_sample_rate(self):
        val = self.sample_rate_var.get()
        if val.startswith("16000"):
            return 16000
        elif val.startswith("24000"):
            return 24000
        return 32000

    def set_ui_state(self, state):
        self.btn_add.config(state=state)
        self.btn_remove.config(state=state)
        self.btn_up.config(state=state)
        self.btn_down.config(state=state)
        self.btn_clear.config(state=state)
        self.btn_save_edit.config(state=state)
        self.btn_update_lrc.config(state=state)  # 🚀 新增按钮状态控制
        self.offset_spinbox.config(state=state)  # 🚀 新增微调框状态控制
        self.chk_clean.config(state=state)
        if state == "normal":
            self.cmb_samplerate.config(state="readonly")
            self.compile_btn.config(state="normal", text="💿 压 制 SFC 虚 拟 专 辑 卡 带")
        else:
            self.cmb_samplerate.config(state="disabled")
            self.compile_btn.config(state="disabled", text="⚙ 压 制 中 ...")

    def create_widgets(self):
        main_frame = ttk.Frame(self)
        main_frame.pack(fill=tk.BOTH, expand=True, padx=20, pady=15)
        
        title_label = ttk.Label(main_frame, text="SNES MSU-1 BRR 标清动态歌词数字专辑压制台(PIO-SYNC版)", style="Title.TLabel")
        title_label.pack(pady=(0, 10))
        
        list_outer_frame = ttk.LabelFrame(main_frame, text=f"播放列表 (最多 {self.MAX_TRACKS} 首)", padding="10")
        list_outer_frame.pack(fill=tk.BOTH, expand=True, pady=(0, 10))
        
        left_list_frame = ttk.Frame(list_outer_frame)
        left_list_frame.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        
        scrollbar = ttk.Scrollbar(left_list_frame, orient=tk.VERTICAL)
        self.track_listbox = tk.Listbox(left_list_frame, height=10, font=("Consolas", 10), selectmode=tk.EXTENDED, exportselection=False, yscrollcommand=scrollbar.set)
        scrollbar.config(command=self.track_listbox.yview)
        scrollbar.pack(side=tk.RIGHT, fill=tk.Y)
        self.track_listbox.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        self.track_listbox.bind('<<ListboxSelect>>', self.on_track_select)
        
        btn_frame = ttk.Frame(list_outer_frame)
        btn_frame.pack(side=tk.LEFT, fill=tk.Y, padx=(10, 10))
        
        self.btn_add = ttk.Button(btn_frame, text="添加音频...", command=self.add_track)
        self.btn_add.pack(fill=tk.X, pady=2)
        self.btn_remove = ttk.Button(btn_frame, text="移除选中", command=self.remove_track)
        self.btn_remove.pack(fill=tk.X, pady=2)
        self.btn_up = ttk.Button(btn_frame, text="上移", command=lambda: self.move_track(-1))
        self.btn_up.pack(fill=tk.X, pady=2)
        self.btn_down = ttk.Button(btn_frame, text="下移", command=lambda: self.move_track(1))
        self.btn_down.pack(fill=tk.X, pady=2)
        self.btn_clear = ttk.Button(btn_frame, text="清空列表", command=self.clear_tracks)
        self.btn_clear.pack(fill=tk.X, pady=2)

        edit_frame = ttk.LabelFrame(list_outer_frame, text="曲目元数据编辑", padding="10")
        edit_frame.pack(side=tk.RIGHT, fill=tk.BOTH, expand=False, ipadx=10)
        
        vcmd = (self.register(self.validate_pixel_width), '%P')
        
        self.edit_orig_name_var = tk.StringVar(value="[未选择曲目]")
        ttk.Label(edit_frame, text="原始文件名:").pack(anchor=tk.W)
        ttk.Entry(edit_frame, textvariable=self.edit_orig_name_var, state="readonly", width=28).pack(fill=tk.X, pady=(0, 5))
        
        ttk.Label(edit_frame, text="艺术家 (最长 160px 动态排版):").pack(anchor=tk.W)
        self.edit_custom_artist_var = tk.StringVar()
        ttk.Entry(edit_frame, textvariable=self.edit_custom_artist_var, validate="key", validatecommand=vcmd, width=28).pack(fill=tk.X, pady=2)
        
        ttk.Label(edit_frame, text="歌曲名 (最长 160px 动态排版):").pack(anchor=tk.W, pady=(5,0))
        self.edit_custom_name_var = tk.StringVar()
        ttk.Entry(edit_frame, textvariable=self.edit_custom_name_var, validate="key", validatecommand=vcmd, width=28).pack(fill=tk.X, pady=2)

        # 🚀 新增 UI：歌词微调
        ttk.Label(edit_frame, text="歌词微调 (毫秒, ±2000):").pack(anchor=tk.W, pady=(5,0))
        self.edit_lrc_offset_var = tk.IntVar(value=0)
        self.offset_spinbox = ttk.Spinbox(edit_frame, from_=-2000, to=2000, increment=50, textvariable=self.edit_lrc_offset_var, width=26)
        self.offset_spinbox.pack(fill=tk.X, pady=2)

        btn_action_frame = ttk.Frame(edit_frame)
        btn_action_frame.pack(fill=tk.X, pady=(10, 0))
        
        self.btn_save_edit = ttk.Button(btn_action_frame, text="保存内存修改", command=self.save_track_edit)
        self.btn_save_edit.pack(side=tk.LEFT, fill=tk.X, expand=True, padx=(0, 2))
        
        self.btn_update_lrc = ttk.Button(btn_action_frame, text="更新LRC文件", command=self.update_lrc_file)
        self.btn_update_lrc.pack(side=tk.RIGHT, fill=tk.X, expand=True, padx=(2, 0))

        action_frame = ttk.Frame(main_frame)
        action_frame.pack(fill=tk.X, pady=(0, 5))

        options_row = ttk.Frame(action_frame)
        options_row.pack(fill=tk.X, pady=(0, 5))

        self.clean_temp_var = tk.BooleanVar(value=True)
        self.chk_clean = tk.Checkbutton(options_row, text="压制后清理缓存与中间文件", variable=self.clean_temp_var, bg="#F5F5F7")
        self.chk_clean.pack(side=tk.LEFT)

        # 🚀 新增 UI：音频采样率选择 (默认 32kHz)
        self.sample_rate_var = tk.StringVar(value="32000 Hz (高清默认)")
        self.cmb_samplerate = ttk.Combobox(
            options_row,
            textvariable=self.sample_rate_var,
            values=["32000 Hz (高清默认)", "24000 Hz (标准均衡)", "16000 Hz (高压缩长时)"],
            state="readonly",
            width=22
        )
        self.cmb_samplerate.pack(side=tk.RIGHT)
        ttk.Label(options_row, text="音频采样率:").pack(side=tk.RIGHT, padx=(0, 5))

        self.compile_btn = tk.Button(action_frame, text="💿 压 制 SFC 虚 拟 专 辑 卡 带", bg="#0078D7", fg="white", 
                                   font=("Microsoft YaHei", 12, "bold"), bd=0, cursor="hand2", command=self.start_build_thread)
        self.compile_btn.pack(fill=tk.X, ipady=8)
        
        log_frame = ttk.LabelFrame(main_frame, text="编译与运行日志", padding="5")
        log_frame.pack(fill=tk.BOTH, expand=True, pady=(5,0))
        self.log_box = scrolledtext.ScrolledText(log_frame, wrap=tk.WORD, font=("Consolas", 9), height=8, bg="#1E1E1E", fg="#00FF00", bd=0)
        self.log_box.pack(fill=tk.BOTH, expand=True)

    def log(self, text):
        def _update_ui():
            self.log_box.insert(tk.END, text + "\n")
            self.log_box.see(tk.END)
            self.update_idletasks()
        self.after(0, _update_ui)

    def refresh_listbox(self):
        self.track_listbox.delete(0, tk.END)
        for i, t in enumerate(self.tracks):
            artist = t['custom_artist']
            name = t['custom_name']
            offset = t.get('lrc_offset', 0)
            
            # 🚀 UI 更新：直观展示是否带歌词及微调状态
            if t.get('has_lrc', False):
                lrc_mark = f"[LRC {offset:+}ms]" if offset != 0 else "[LRC      ]"
            else:
                lrc_mark = "[---------]"
                
            self.track_listbox.insert(tk.END, f"{i+1:03d}. {lrc_mark} {artist} - {name}")

    def on_track_select(self, event):
        sel = self.track_listbox.curselection()
        if len(sel) == 1:
            idx = sel[0]
            t = self.tracks[idx]
            self.edit_orig_name_var.set(t['original_name'])
            self.edit_custom_artist_var.set(t['custom_artist'])
            self.edit_custom_name_var.set(t['custom_name'])
            self.edit_lrc_offset_var.set(t.get('lrc_offset', 0))
            self.track_listbox.see(idx) # 🚀 修复列表跳动

    def save_track_edit(self):
        sel = self.track_listbox.curselection()
        if len(sel) == 1:
            idx = sel[0]
            self.tracks[idx]['custom_name'] = self.edit_custom_name_var.get().strip()
            self.tracks[idx]['custom_artist'] = self.edit_custom_artist_var.get().strip()
            
            try:
                offset_val = int(self.edit_lrc_offset_var.get())
                offset_val = max(-2000, min(2000, offset_val))
                self.edit_lrc_offset_var.set(offset_val)
                self.tracks[idx]['lrc_offset'] = offset_val
            except ValueError:
                self.edit_lrc_offset_var.set(0)
                self.tracks[idx]['lrc_offset'] = 0
                
            self.refresh_listbox()
            self.track_listbox.selection_set(idx)
            self.track_listbox.see(idx) # 🚀 修复列表跳动

    # 🚀 新增：将内存微调物理固化到原文件的函数 (尊重原编码，全日志显示无弹窗)
    def update_lrc_file(self):
        sel = self.track_listbox.curselection()
        if len(sel) != 1:
            self.log("⚠️ 提示: 请先在列表中选中一首曲目。")
            return
            
        idx = sel[0]
        t = self.tracks[idx]
        
        if not t.get('has_lrc', False):
            self.log("⚠️ 警告: 该曲目没有关联的 LRC 歌词文件！")
            return
            
        self.save_track_edit()
        
        offset_ms = t.get('lrc_offset', 0)
        if offset_ms == 0:
            self.log("ℹ️ 提示: 微调值为 0，无需物理修改文件。")
            return
            
        lrc_path = t['lrc_path']
        bak_path = lrc_path + ".bak"
        enc = t.get('lrc_encoding', 'utf-8-sig') # 提取文件原始编码
        
        try:
            import shutil
            # 🚀 加上安全结界：如果备份文件不存在，才进行备份！
            if not os.path.exists(bak_path):
                shutil.copy2(lrc_path, bak_path)
                self.log(f"[*] 已备份原始歌词文件至: {os.path.basename(bak_path)}")
            else:
                self.log(f"[*] 检测到已有备份，跳过覆盖以保护原始数据。")
        except Exception as e:
            self.log(f"❌ 错误: 备份源文件失败，取消修改。\n{e}")
            return
            
        try:
            with open(lrc_path, 'r', encoding=enc, errors='ignore') as f:
                content = f.read()
        except Exception as e:
            self.log(f"❌ 错误: 读取源文件失败:\n{e}")
            return

        def replace_time_tag(match):
            mins = int(match.group(1))
            secs = int(match.group(2))
            msecs_str = match.group(3)
            msecs = int(msecs_str.ljust(3, '0')[:3]) if msecs_str else 0
            
            total_ms = mins * 60000 + secs * 1000 + msecs + offset_ms
            total_ms = max(0, total_ms) # 防爆音结界
            
            new_mins = total_ms // 60000
            new_secs = (total_ms % 60000) // 1000
            new_msecs = (total_ms % 1000) // 10 
            return f"[{new_mins:02d}:{new_secs:02d}.{new_msecs:02d}]"

        new_content = re.sub(r'\[(\d{2}):(\d{2})(?:\.(\d+))?\]', replace_time_tag, content)
        
        try:
            # 🚀 重点：原路用它自己的编码格式写回去！绝不擅自改成 utf-8
            with open(lrc_path, 'w', encoding=enc) as f:
                f.write(new_content)
        except Exception as e:
            self.log(f"❌ 错误: 回写歌词文件失败:\n{e}")
            return
            
        t['lrc_offset'] = 0
        self.edit_lrc_offset_var.set(0)
        self.refresh_listbox()
        self.track_listbox.selection_set(idx)
        self.track_listbox.see(idx) # 🚀 修复列表跳动
        
        self.log(f"[✔] 物理时间轴修正成功！({os.path.basename(lrc_path)})")
        self.log(f"    -> 已将所有时间标签平移了 {offset_ms:+} 毫秒。")
        self.log(f"    -> 原编码格式 [{enc}] 已保留。微调参数已自动归零。")

    def add_track(self):
        if len(self.tracks) >= self.MAX_TRACKS: return
        files = filedialog.askopenfilenames(title="选择音频文件", filetypes=[("所有音频", "*.mp3 *.wav *.flac *.m4a *.ape *.aac *.ogg")])
        for f in files:
            if len(self.tracks) < self.MAX_TRACKS:
                norm_f = os.path.normpath(f)
                orig_name = os.path.splitext(os.path.basename(norm_f))[0]
                if ' - ' in orig_name:
                    parts = orig_name.split(' - ', 1)
                    artist, name = parts[0].strip(), parts[1].strip()
                elif '-' in orig_name:
                    parts = orig_name.split('-', 1)
                    artist, name = parts[0].strip(), parts[1].strip()
                else:
                    artist, name = "未知艺术家", orig_name.strip()
                    
                # 🚀 新增：添加时自动探测歌词及编码类型
                base_path = os.path.splitext(norm_f)[0]
                lrc_path = ""
                has_lrc = False
                lrc_encoding = 'utf-8-sig' # 默认假设带 BOM 的 UTF-8
                
                for ext in [".lrc", ".LRC", ".Lrc"]:
                    test_path = base_path + ext
                    if os.path.exists(test_path):
                        lrc_path = test_path
                        has_lrc = True
                        try:
                            # 嗅探文件编码
                            with open(lrc_path, 'r', encoding='utf-8-sig') as test_f:
                                test_f.read()
                        except UnicodeDecodeError:
                            # 失败则降级认定为国标 ANSI/GBK
                            lrc_encoding = 'gb18030'
                        break
                        
                self.tracks.append({
                    'path': norm_f, 
                    'original_name': orig_name, 
                    'custom_name': self.truncate_text(name), 
                    'custom_artist': self.truncate_text(artist),
                    'lrc_path': lrc_path,
                    'has_lrc': has_lrc,
                    'lrc_encoding': lrc_encoding,
                    'lrc_offset': 0
                })
        self.refresh_listbox()
        if self.tracks: self.track_listbox.see(tk.END) # 添加时滚到底部

    def remove_track(self):
        sel = self.track_listbox.curselection()
        if sel:
            focus_idx = sel[0]
            for idx in sorted(sel, reverse=True):
                self.tracks.pop(idx)
            self.refresh_listbox()
            if self.tracks:
                if focus_idx >= len(self.tracks):
                    focus_idx = len(self.tracks) - 1
                self.track_listbox.selection_set(focus_idx)
                self.track_listbox.see(focus_idx)
                self.on_track_select(None)
            else:
                self.edit_orig_name_var.set("[未选择曲目]")
                self.edit_custom_artist_var.set("")
                self.edit_custom_name_var.set("")
                self.edit_lrc_offset_var.set(0)

    def move_track(self, direction):
        sel = self.track_listbox.curselection()
        if not sel: return
        indices = list(sel)
        new_sel = []
        if direction == -1:
            indices.sort()
            for idx in indices:
                if idx > 0 and (idx - 1) not in indices:
                    self.tracks[idx], self.tracks[idx - 1] = self.tracks[idx - 1], self.tracks[idx]
                    new_sel.append(idx - 1)
                else: new_sel.append(idx)
        elif direction == 1:
            indices.sort(reverse=True)
            for idx in indices:
                if idx < len(self.tracks) - 1 and (idx + 1) not in indices:
                    self.tracks[idx], self.tracks[idx + 1] = self.tracks[idx + 1], self.tracks[idx]
                    new_sel.append(idx + 1)
                else: new_sel.append(idx)
        self.refresh_listbox()
        for idx in new_sel: self.track_listbox.selection_set(idx)
        if new_sel: self.track_listbox.see(new_sel[0]) # 🚀 修复列表跳动

    def clear_tracks(self):
        self.tracks.clear()
        self.refresh_listbox()
        self.edit_orig_name_var.set("[未选择曲目]")
        self.edit_custom_artist_var.set("")
        self.edit_custom_name_var.set("")
        self.edit_lrc_offset_var.set(0)

    def start_build_thread(self):
        if not self.tracks: 
            messagebox.showwarning("提示", "请先添加曲目！")
            return
            
        # ==========================================
        # 🚀 新增：编译前预检超长歌词 (56半角/28汉字)
        # ==========================================
        has_overlong = False
        overlong_warning_msg = ""
        
        for t in self.tracks:
            if t.get('has_lrc', False):
                try:
                    enc = t.get('lrc_encoding', 'utf-8-sig')
                    with open(t['lrc_path'], 'r', encoding=enc, errors='ignore') as f:
                        for line in f:
                            match = re.match(r'^(\[\d+:\d+(?:\.\d+)?\])+(.*)$', line.strip())
                            if match:
                                text = match.group(2).strip()
                                # 计算文本宽度：汉字算2，英文算1
                                line_width = sum(2 if ord(c) > 127 else 1 for c in text)
                                if line_width > 56:
                                    has_overlong = True
                                    if not overlong_warning_msg:
                                        overlong_warning_msg = f"曲目: {t['custom_name']}\n超长歌词: {text}"
                                    break
                except Exception:
                    pass
            if has_overlong:
                break
                
        if has_overlong:
            if not messagebox.askokcancel(
                "发现超长歌词", 
                f"SFC 引擎限制单句最多双行显示 (56个半角或28个汉字宽度)。\n发现超长歌词，继续压制将被自动安全截断。\n\n示例：\n{overlong_warning_msg}\n\n是否确认截断并继续压制？\n(取消将停止编译，您可以修改 LRC 后重试)"
            ):
                return

        self.set_ui_state("disabled")
        self.log_box.delete(1.0, tk.END)
        threading.Thread(target=self.build_process, daemon=True).start()

    def run_cmd(self, cmd, cwd=None):
        cwd = cwd or BASE_DIR
        startupinfo = None
        if sys.platform == 'win32':
            startupinfo = subprocess.STARTUPINFO()
            startupinfo.dwFlags |= subprocess.STARTF_USESHOWWINDOW
            startupinfo.wShowWindow = subprocess.SW_HIDE
        result = subprocess.run(cmd, shell=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                cwd=cwd, startupinfo=startupinfo, universal_newlines=True, errors='ignore')
        return result.returncode == 0, result.stderr

    def build_process(self):
        try:
            # =========================================================
            # 🚀 [终极防呆修复]：在真正写入前，强制进行二次目录核实与重建
            # 即使软件运行途中文件夹被用户或杀毒软件删了，也能瞬间原地复活
            # =========================================================
            if not os.path.exists(OUTPUT_DIR):
                try:
                    os.makedirs(OUTPUT_DIR, exist_ok=True)
                    self.log(f"[*] 侦测到输出目录缺失，已为您实时重建: SFC_Album")
                except Exception as e:
                    # 如果走到这里，100% 是 Windows 权限问题或杀毒软件死锁拦截
                    raise Exception(f"创建输出文件夹被系统拒绝！请检查杀软拦截或更换目录。\n底层反馈: {e}")
            
            if not os.path.exists(TEMP_DIR):
                os.makedirs(TEMP_DIR, exist_ok=True)
            # =========================================================

            sample_rate = self.get_selected_sample_rate()
            bytes_per_sec = (sample_rate // 16) * 18

            output_msu = os.path.join(OUTPUT_DIR, f"{PROJECT_NAME}.msu")
            
            # 新增防护：如果存在旧的 msu 文件但被占用，os.remove 会崩溃，套个 try
            if os.path.exists(output_msu): 
                try:
                    os.remove(output_msu)
                except PermissionError:
                    raise Exception("旧的 music_album.msu 被占用！请先关闭正在播放的模拟器。")

            offsets = []
            bytes_list = []
            current_offset = 0

            self.log(f"\n[*] 阶段 1: 准备处理 {len(self.tracks)} 首音频 (采样率: {sample_rate}Hz) 并交织打包...")
            
            # 这里一旦执行，因为上面已经强制保证了文件夹存在，绝对不可能再报 Errno 2 了
            with open(output_msu, "wb") as f_out:
                for idx, t in enumerate(self.tracks):
                    self.log(f"  ▶ [{idx+1:03d}/{len(self.tracks):03d}] 提取与编码: {t['original_name']}")
                                       
                    temp_wav = os.path.join(TEMP_DIR, "temp.wav")
                    temp_chunk = os.path.join(TEMP_DIR, "temp_chunk.msu")
                    
                    for f in [temp_wav, temp_chunk]:
                        if os.path.exists(f): os.remove(f)

                    cmd_ffmpeg = (f'"{FFMPEG_EXE}" -i "{t["path"]}" -acodec pcm_s16le -dither_method none '
                                  f'-ar {sample_rate} -ac 2 -map_metadata -1 -write_bext 0 "{temp_wav}" -y')
                    succ, err = self.run_cmd(cmd_ffmpeg, cwd=TEMP_DIR)
                    if not succ: raise Exception(f"FFmpeg 提取失败:\n{err}")

                    block_size_map = {32000: 378, 24000: 297, 16000: 189}
                    block_size = block_size_map[sample_rate]
                    cmd_brr = f'"{BRR_ENCODER_EXE}" -w -b{block_size} -a0.9 "{temp_wav}" "{temp_chunk}"'
                    succ, err = self.run_cmd(cmd_brr, cwd=TEMP_DIR)
                    if not succ: raise Exception(f"BRR 编码失败:\n{err}")

                    # 3. 读取已使用“自制纯净版 brr_encoder”压制的无标记数据
                    with open(temp_chunk, "rb") as f: 
                        msu_data = bytearray(f.read())
                    
                    # 🚀 彻 底 删 除 了 尾部 64KB 盲扫逻辑
                    # 此时的 msu_data 已经是完美适配双缓冲流式引擎的纯净波形流！

                    track_bytes = len(msu_data)

                    if current_offset + track_bytes > 4284231057:
                        raise Exception(f"⚠️ MSU-1 物理容量超限！请删减部分超长曲目后重试。")

                    offsets.append(current_offset)
                    bytes_list.append(track_bytes)
                    f_out.write(msu_data)
                    current_offset += track_bytes
                    
                    real_seconds = track_bytes // bytes_per_sec
                    real_m = real_seconds // 60
                    real_s = real_seconds % 60
                    # 🚀 增加 99 分钟防呆拦截
                    if real_m > 99:
                           raise Exception(f"⚠️ 超长曲目拦截：【{t['original_name']}】时长为 {real_m} 分钟。\nUI 计时器最高仅支持 99:59，请使用音频编辑软件分割该曲目后重试！")
                    self.log(f"    ✓ BRR 交织完成. (字节数: {track_bytes})")
                    self.log(f"    📢 底层物理时长鉴定: {real_m}分 {real_s:02d}秒")

            self.log("\n[*] 阶段 2: 正在生成 playlist.asm (含预计算的时间轴)...")
            with open(PLAYLIST_ASM, "w", encoding="utf-8") as f:
                f.write("arch 65816\n")
                f.write(f"TOTAL_TRACKS: \n    db {len(self.tracks)}\n\n")
                f.write("TRACK_OFFSETS:\n")
                for offset in offsets: f.write(f"    dd {offset}\n")
                f.write("\nTRACK_BYTES:\n")
                for b in bytes_list: f.write(f"    dd {b}\n")
                f.write("\nTRACK_MINS:\n")
                for b in bytes_list: f.write(f"    db {b // bytes_per_sec // 60}\n")
                f.write("\nTRACK_SECS:\n")
                for b in bytes_list: f.write(f"    db {(b // bytes_per_sec) % 60}\n")

            self.log("\n[*] 阶段 3: 执行双轨字库光刻与动态排版映射...")
            self.generate_ui_data_asm(bytes_per_sec)

            self.log(f"\n[*] 阶段 4: 调用 Asar 编译 SFC 卡带 ({sample_rate}Hz 模式)...")
            cmd_asar = f'"{ASAR_EXE}" -DSAMPLERATE={sample_rate} "{MAIN_ASM}" "{os.path.join(OUTPUT_DIR, PROJECT_NAME + ".sfc")}"'
            succ, err = self.run_cmd(cmd_asar)
            if not succ: raise Exception(f"ASAR 编译报错:\n{err}")

            if self.clean_temp_var.get():
                self.log("\n[*] 正在执行深度清理（含临时二进制与 ASM 脚本）...")
                files_to_clean = [
                    os.path.join(TEMP_DIR, "temp.wav"),
                    os.path.join(TEMP_DIR, "temp_chunk.msu"),
                    PLAYLIST_ASM,  
                    UI_DATA_ASM    
                ]
                for f_path in files_to_clean:
                    try:
                        if os.path.exists(f_path): os.remove(f_path)
                    except Exception as e:
                        self.log(f"  ! 无法清理 {os.path.basename(f_path)}: {e}")

            self.log(f"\n🎉 完美压制收工！去模拟器按 Start 键看歌词吧！")

        except Exception as e:
            self.log(f"\n❌ 发生致命错误:\n{str(e)}")
        finally:
            self.after(0, lambda: self.set_ui_state("normal"))

    def generate_ui_data_asm(self, bytes_per_sec=36000):
        fonts_to_try = ['font.otf', 'font.ttc', 'font.ttf', 'simhei.ttf', 'msyh.ttc', 'simsun.ttc', 'arial.ttf']
        font_main = None
        for f in fonts_to_try:
            try:
                src_font = os.path.join(SRC_DIR, f)
                if os.path.exists(src_font): 
                    font_main = ImageFont.truetype(src_font, 16)
                    break
            except IOError: continue
            
        if font_main is None:
            raise Exception("未能找到字体文件！请确保 src 目录下存在 font.otf 或常见中文字体。")

        static_chr = bytearray()
        for ascii_code in range(32, 128):
            char = chr(ascii_code)
            if ascii_code == 127:
                for y in range(8): static_chr.extend([0x00, 0x00])
                for y in range(8, 16):
                    if y == 8: static_chr.extend([0xFF, 0x00]) 
                    else: static_chr.extend([0x00, 0x00])
                continue

            img = Image.new('1', (8, 16), 0)
            draw = ImageDraw.Draw(img)
            draw.text((0, 0), char, font=font_main, fill=1) 
            pixels = img.load()
            for y in range(8):
                p0 = 0
                for x in range(8):
                    if pixels[x, y]: p0 |= (1 << (7 - x))
                static_chr.extend([p0, 0x00])
            for y in range(8, 16):
                p0 = 0
                for x in range(8):
                    if pixels[x, y]: p0 |= (1 << (7 - x))
                static_chr.extend([p0, 0x00])

        static_texts = {
            "str_title": "SFC MSU-1 BRR 动态歌词播放器",
            "str_div": chr(127) * 30,  
            "str_artist": "艺术家  ：",
            "str_name": "曲目名称：",
            "str_dur": "播放时长：",
            "str_track": "曲目编号：",
            "str_state": "播放状态：",  
            "str_ctrl1": "[+]切歌 [A]播放/暂停 [B]停止",
            "str_ctrl2": "[L/R]快进/快退 [SEL] ", 
            "str_ctrl3": "[START]开启/关闭歌词显示",
            "str_mode_0": "顺序播放",
            "str_mode_1": "循环播放",
            "str_mode_2": "单曲播放",
            "str_mode_3": "单曲循环",
            "str_mode_4": "随机播放",
            "str_state_0": "待机",    
            "str_state_1": "播放",
            "str_state_2": "暂停",
            "str_state_3": "加载",    
            "str_state_4": "快进",
            "str_state_5": "快退"
        }

        static_cn_chars = []
        for text in static_texts.values():
            for c in text:
                if ord(c) > 127 and c not in static_cn_chars:
                    static_cn_chars.append(c)
        
        static_cn_map = {}
        current_id = 0x80
        
        def extract_tile(img_pixels, ox, oy):
            tile = bytearray()
            for y in range(8):
                p0 = 0
                for x in range(8):
                    if img_pixels[ox + x, oy + y]: p0 |= (1 << (7 - x))
                tile.extend([p0, 0x00])
            return tile

        for char in static_cn_chars:
            static_cn_map[char] = current_id
            current_id += 1
            img = Image.new('1', (16, 16), 0)
            draw = ImageDraw.Draw(img)
            draw.text((0, 0), char, font=font_main, fill=1)
            pixels = img.load()
            static_chr.extend(extract_tile(pixels, 0, 0))
            static_chr.extend(extract_tile(pixels, 8, 0))
            static_chr.extend(extract_tile(pixels, 0, 8))
            static_chr.extend(extract_tile(pixels, 8, 8))

        track_text_asm = []
        track_font_blocks = []
        ptr_track_names, ptr_track_artists, ptr_font_banks, ptr_font_sizes = [], [], [], []
        
        def truncate_and_pad(text, max_width):
            width, res = 0, ""  
            for c in text:
                w = 2 if ord(c) > 127 else 1
                if width + w > max_width: break
                width += w
                res += c
            padding_needed = max_width - width
            res += " " * padding_needed
            return res

        for idx, t in enumerate(self.tracks):
            track_name = truncate_and_pad(t['custom_name'], 20)
            artist_name = truncate_and_pad(t['custom_artist'], 20)
            
            unique_chars = []
            for char in (track_name + artist_name):
                if ord(char) > 127 and char not in unique_chars and char not in static_cn_map:
                    unique_chars.append(char)
            
            char_to_id = {}
            dynamic_chr = bytearray()
            current_id = 0xB0 
            
            for char in unique_chars:
                char_to_id[char] = current_id
                current_id += 1
                img = Image.new('1', (16, 16), 0)
                draw = ImageDraw.Draw(img)
                draw.text((0, 0), font=font_main, text=char, fill=1)
                pixels = img.load()
                dynamic_chr.extend(extract_tile(pixels, 0, 0))
                dynamic_chr.extend(extract_tile(pixels, 8, 0))
                dynamic_chr.extend(extract_tile(pixels, 0, 8))
                dynamic_chr.extend(extract_tile(pixels, 8, 8))
            
            def translate_text(text):
                res = []
                for c in text:
                    if ord(c) < 128: res.append(f"${ord(c):04X}")
                    elif c in static_cn_map: res.append(f"${static_cn_map[c]:04X}")
                    else: res.append(f"${char_to_id[c]:04X}")
                res.append("$0000") 
                return ", ".join(res)
            
            t_name_label = f"str_track_name_{idx}"
            t_artist_label = f"str_track_artist_{idx}"
            f_bank_label = f"dyn_font_bank_{idx}"
            
            ptr_track_names.append(t_name_label)
            ptr_track_artists.append(t_artist_label)
            ptr_font_banks.append(f_bank_label)
            ptr_font_sizes.append(str(len(dynamic_chr)))
            
            track_text_asm.append(f"{t_name_label}: dw {translate_text(track_name)}")
            track_text_asm.append(f"{t_artist_label}: dw {translate_text(artist_name)}")
            
            track_font_blocks.append((f_bank_label, dynamic_chr))

        with open(UI_DATA_ASM, "w", encoding="utf-8") as f:
            f.write("; ==============================================================\n")
            f.write("; 自动生成的 UI 排版与字库查表\n")
            f.write("; ==============================================================\n\n")
    
            f.write("load_static_font:\n    php\n    %a8()\n    %i16()\n")
            f.write("    lda #$80 : sta $2115\n    lda #$00 : sta $2116\n")
            f.write("    lda #$10 : sta $2117    ; 静态字库载入到 VRAM $1000\n")
    
            f.write("    lda #$01 : sta $4320\n    lda #$18 : sta $4321\n")
            f.write("    ldx #static_font_data\n    stx $4322\n")
            f.write("    lda.b #(static_font_data>>16)\n    sta $4324\n    %ai16()\n")
            f.write(f"    lda.w #{len(static_chr)}\n    sta $4325\n")
            f.write("    %a8()\n    lda #$04 : sta $420B\n    plp\n    rtl\n\n")
            
            f.write("static_font_data:\n")
            for i in range(0, len(static_chr), 16):
                chunk = static_chr[i:i+16]
                f.write("    db " + ", ".join([f"${b:02X}" for b in chunk]) + "\n")
            f.write("\n")
            
            def translate_static(text):
                res = []
                for c in text:
                    if ord(c) < 128: res.append(f"${ord(c):04X}") 
                    else: res.append(f"${static_cn_map[c]:04X}") 
                res.append("$0000") 
                return ", ".join(res)

            for label, text in static_texts.items():
                f.write(f"{label}: dw {translate_static(text)}\n") 
            f.write("\n")

            f.write("Mode_Ptrs:\n")
            for i in range(5):
                f.write(f"    dw str_mode_{i}\n")
            f.write("\n")
            
            f.write("State_Ptrs:\n")
            for i in range(6):
                f.write(f"    dw str_state_{i}\n")
            f.write("\n")
            
            f.write("Track_Name_Ptrs:\n    dw " + ", ".join(ptr_track_names) + "\n\n")
            f.write("Track_Artist_Ptrs:\n    dw " + ", ".join(ptr_track_artists) + "\n\n")
            f.write("Track_Font_Ptrs:\n    dl " + ", ".join(ptr_font_banks) + "\n\n")
            f.write("Track_Font_Sizes:\n    dw " + ", ".join(ptr_font_sizes) + "\n\n")
            
            for line in track_text_asm:
                f.write(line + "\n")

            f.write("\n; ==============================================================\n")
            f.write("; 🚀 动态巨型字库区 (智能跨 Bank 分页)\n")
            f.write("; ==============================================================\n")
            
            f.write("pushpc\n")

            # 🚀 [修复核心] 将动态字模的起始 Bank 从 0xC4 挪到 0xD8！
            # 🚀 [内存版图重组 1] UI 动态字库区: 从 C2 起步 (预留 C2~D0 共 15 个 Bank)
            current_bank = 0xC2
            current_bank_bytes = 0
            BANK_LIMIT = 60000
            
            f.write(f"\norg ${current_bank:02X}0000\n\n")
            
            for label, font_bytes in track_font_blocks:
                size = len(font_bytes)
                if current_bank_bytes + size > BANK_LIMIT:
                    current_bank += 1
                    current_bank_bytes = 0
                    f.write(f"\n; --- 💥 物理界限突破: 自动切页至 Bank ${current_bank:02X} ---\n")
                    f.write(f"org ${current_bank:02X}0000\n\n")
                
                f.write(f"{label}:\n")
                if size > 0:
                    for i in range(0, size, 16):
                        chunk = font_bytes[i:i+16]
                        f.write("    db " + ", ".join([f"${b:02X}" for b in chunk]) + "\n")
                else:
                    f.write("    db $00\n")
                current_bank_bytes += size

            f.write("\npullpc\n")

            # ==============================================================
            # 🚀🚀🚀 [终极合体] 追加动态流式歌词数据引擎 (滑动窗口多行版) 🚀🚀🚀
            # ==============================================================
            self.log("\n[*] 阶段 3.5: 正在扫描同名 .lrc 歌词并构建滑动窗口...")
            
            # 🚀 辅助函数：切分长句并居中对齐（锁定 28 半角宽度）
            def split_and_pad(text):
                if not text: return [" " * 28]
                parts = []
                parsed_text = ""
                current_w = 0
                for c in text:
                    w = 1 if ord(c) < 128 else 2
                    if current_w + w > 28:
                        parts.append(parsed_text)
                        parsed_text = c
                        current_w = w
                    else:
                        current_w += w
                        parsed_text += c
                if parsed_text:
                    parts.append(parsed_text)
                    
                padded_parts = []
                for p in parts:
                    w = sum(1 if ord(c) < 128 else 2 for c in p)
                    padding_needed = 28 - w
                    left_pad = padding_needed // 2
                    right_pad = padding_needed - left_pad
                    padded_parts.append((" " * left_pad) + p + (" " * right_pad))
                return padded_parts

            # 🚀 新增黑科技：Python 端精准 ASM 字节大小计算器
            def get_asm_size(asm_text):
                size = 0
                for line in asm_text.split('\n'):
                    line = line.strip().split(';')[0].strip()
                    if not line: continue
                    if line.startswith('db '): size += len(line.split(',')) * 1
                    elif line.startswith('dw '): size += len(line.split(',')) * 2
                    elif line.startswith('dl '): size += len(line.split(',')) * 3
                    elif line.startswith('dd '): size += len(line.split(',')) * 4
                return size

            lyric_compiler = LyricStreamCompiler(font_main)
            lyric_asm_blocks = []
            lyric_ptrs = []

            # 🚀🚀🚀 [防踩踏修复 1/3] 动态接力：歌词流数据紧贴 UI 字库之后！
            current_lyric_bank = current_bank + 1
            if current_lyric_bank > 0xFF:
                current_lyric_bank = 0x40  # 跨越 4MB 边界，进入 ExHiROM 里世界
            if current_lyric_bank == 0x7E:
                raise Exception("🚨 警告：专辑总数据量已触及 SFC 卡带 8MB 物理极限！请减少曲目。")
            
            start_lyric_bank = current_lyric_bank # 记住这块区域的起始 Bank，下面写入需要用
            current_lyric_bank_bytes = 0
            LYRIC_BANK_LIMIT = 60000

            for idx, t in enumerate(self.tracks):
                base_path = os.path.splitext(t['path'])[0]
                lrc_path = base_path + ".lrc"
                
                lyric_label = f"lyric_stream_{idx}"
                lyric_ptrs.append(lyric_label)
                
                asm_lines = [f"{lyric_label}:\n"] # 🚀 重点：加上 \n
                parsed_lines = [] # 🚀 提前初始化空列表
                
                if os.path.exists(lrc_path):
                    self.log(f"    -> 发现歌词: {os.path.basename(lrc_path)}")
                    try:
                        # 🚀 次世代防爆破解析引擎：智能编码与全局 Offset 探测
                        global_offset_ms = 0
                        lrc_content_str = ""
                        enc = t.get('lrc_encoding', 'utf-8-sig')
                        
                        try:
                            with open(lrc_path, 'r', encoding=enc) as lrc_file:
                                lrc_content_str = lrc_file.read()
                        except UnicodeDecodeError:
                            with open(lrc_path, 'r', encoding='gb18030', errors='ignore') as lrc_file:
                                lrc_content_str = lrc_file.read()

                        # 解析 LRC 全局 offset 标签
                        offset_match = re.search(r'\[offset:([+-]?\d+)\]', lrc_content_str)
                        if offset_match:
                            global_offset_ms = int(offset_match.group(1))

                        lrc_content = lrc_content_str.splitlines()

                        for line in lrc_content:
                            line = line.strip()
                            match = re.match(r'^(\[\d+:\d+(?:\.\d+)?\])+(.*)$', line)
                            if match:
                                time_tags = re.findall(r'\[(\d+):(\d+(?:\.\d+)?)\]', line)
                                text = match.group(2).strip()
                                if not text: continue
                                
                                # ========================================================
                                # 🚀 新增：动态寻找截断点并追加省略号 (最高 56 宽度)
                                # ========================================================
                                line_width = sum(2 if ord(c) > 127 else 1 for c in text)
                                if line_width > 56:
                                    current_width = 0
                                    cut_idx = 0
                                    ellipsis = "…"
                                    ellipsis_width = 2 if ord(ellipsis) > 127 else 1 
                                    target_max_width = 56 - ellipsis_width 
                                    
                                    for i, char in enumerate(text):
                                        char_w = 2 if ord(char) > 127 else 1
                                        if current_width + char_w > target_max_width:
                                            cut_idx = i
                                            break
                                        current_width += char_w
                                        
                                    text = text[:cut_idx] + ellipsis
                                # ========================================================
                                
                                for m, s in time_tags:
                                    total_msecs = int(m) * 60000 + int(float(s) * 1000)
                                    # 融合: 基础时间 + 全局Offset + UI面板微调Offset
                                    total_msecs += global_offset_ms + t.get('lrc_offset', 0)
                                    total_msecs = max(0, total_msecs) # 🚀 防爆音防负数结界
                                    
                                    brr_offset = int((total_msecs / 1000.0) * bytes_per_sec)
                                    parsed_lines.append({"time": brr_offset, "text": text})

                        if len(parsed_lines) > 0:
                            parsed_lines.sort(key=lambda x: x["time"])
                            
                            # 🚀 [修复 1] 换成纯空格。汇编引擎遇到纯空格会直接写透明属性，不渲染多余字模，也不会出问号
                            if parsed_lines[0]["time"] > 0:
                                parsed_lines.insert(0, {"time": 0, "text": " "})
                            else:
                                parsed_lines[0]["time"] = 0 

                            # 🚀 [修复 2] 彻底解决 max(0) 塌陷问题：
                            # 提前在这个阶段就计算出最终要写入 ROM 的 adjusted_time，并强制要求严格递增！
                            LYRIC_PRELOAD_OFFSET = int(bytes_per_sec / 30)
                            last_adj_time = -1
                            
                            for i in range(len(parsed_lines)):
                                # 1. 先进行预加载时间的扣除与托底计算
                                adj = max(0, parsed_lines[i]["time"] - LYRIC_PRELOAD_OFFSET)
                                
                                # 2. 如果托底后撞车了（比如多个 0 秒都变成了 0），强行往后推延 1 帧
                                if adj <= last_adj_time:
                                    adj = last_adj_time + LYRIC_PRELOAD_OFFSET
                                    
                                # 3. 将最终的绝对物理触发时间存入字典
                                parsed_lines[i]["adjusted_time"] = adj
                                last_adj_time = adj

                    except Exception as e:
                        self.log(f"    ! 解析歌词出错: {e}")
                
                # 🚀🚀🚀 [极简魔法] 默认歌词回退机制
                # 如果没有文件，或者文件解析失败/为空，强行塞入一条 0 秒触发的占位歌词
                if len(parsed_lines) == 0:
                    parsed_lines.append({"time": 0, "text": "暂 无 歌 词", "adjusted_time": 0})
                
                part_num = 1
                
                # 渲染流水线
                for i in range(len(parsed_lines)):
                    # 🚀 直接读取已经经过防撞洗稿的绝对物理时间！不再做任何减法！
                    adjusted_time = parsed_lines[i]["adjusted_time"]
                    
                    prev_text = parsed_lines[i-1]["text"] if i > 0 else ""
                    curr_text = parsed_lines[i]["text"]
                    next_text = parsed_lines[i+1]["text"] if i < len(parsed_lines)-1 else ""
                    
                    prev_parts = split_and_pad(prev_text)
                    curr_parts = split_and_pad(curr_text)
                    next_parts = split_and_pad(next_text)
                    
                    prev_show = prev_parts[-1] 
                    next_show = next_parts[0]  
                    
                    # 🚀🚀🚀 定轨渲染引擎 (UI 锚点替代版) 🚀🚀🚀
                    lines_data = []
                    
                    # 1. 顶部上一句 (雷打不动 $0102)
                    lines_data.append((0x0102, prev_show, False))      
                    
                    # 2. 当前句 (高亮)
                    if len(curr_parts) == 1:
                        # 单行状态：锚定 $0162 (原 $0142 坐标下移 8 像素)
                        lines_data.append((0x0162, curr_parts[0], True))
                    else:
                        # 多行状态：强行最多只取 2 行，锚定 $0142 和 $0182
                        lines_data.append((0x0142, curr_parts[0], True))
                        lines_data.append((0x0182, curr_parts[1], True))
                    
                    # 3. 底部下一句 (雷打不动 $01C2)
                    lines_data.append((0x01C2, next_show, False))    
                        
                    # 同步接收 ASM 文本和物理体积
                    asm_chunk, chunk_size = lyric_compiler.compile_lyric_line(lines_data, adjusted_time)
                    
                    # 🚀🚀🚀 [终极防御] 智能分页检查 (已用体积 + 本块体积 + EOF与接力预留15字节)
                    if current_lyric_bank_bytes + chunk_size + 15 > LYRIC_BANK_LIMIT:
                        next_label = f"{lyric_label}_part{part_num}"
                        part_num += 1
                        
                        # 1. 埋入魔法接力棒 (dd $FFFFFFFE + dl 新地址)
                        asm_lines.append("    dd $FFFFFFFE\n")
                        asm_lines.append(f"    dl {next_label}\n")
                        lyric_asm_blocks.append("".join(asm_lines))
                        
                        # 2. 物理跨页
                        current_lyric_bank += 1
                        if current_lyric_bank > 0xFF:
                            current_lyric_bank = 0x40
                        elif current_lyric_bank == 0x7E:
                            raise Exception("🚨 警告：已触及 SFC 卡带 8MB 绝对物理容量极限 (Bank $7E)！")
                        
                        current_lyric_bank_bytes = 0
                        
                        # 3. 在新页开辟接力点
                        asm_lines = [
                            f"\n; --- 💥 单曲跨页: 动态接力至 Bank ${current_lyric_bank:02X} ---\n",
                            f"org ${current_lyric_bank:02X}0000\n",
                            f"{next_label}:\n"
                        ]
                    
                    asm_lines.append(asm_chunk)
                    current_lyric_bank_bytes += chunk_size
                                        
                # 单曲彻底结束，埋入真正的 EOF
                asm_lines.append("    dd $FFFFFFFF\n")
                current_lyric_bank_bytes += 4
                
                lyric_asm_blocks.append("".join(asm_lines))
            f.write("; ==============================================================\n")
            f.write("; 🚀 由 Python 动态生成的流式歌词数据与指针表\n")
            f.write("; ==============================================================\n")
            
            f.write("Lyric_Stream_Ptrs:\n")
            for ptr in lyric_ptrs:
                f.write(f"    dl {ptr}\n")
            f.write("\n")
            
            f.write("pushpc\n")
            # 🚀🚀🚀 [防踩踏修复 2/3] 使用动态计算出的起始 Bank，告别硬编码！
            f.write(f"org ${start_lyric_bank:02X}0000\n\n") 
            
            for block in lyric_asm_blocks:
                f.write(block)
                f.write("\n")
                
            f.write("\npullpc\n")
            
            # 🚀 [内存版图重组 3] 歌词专属字模库区 (动态接力排版)
            f.write("\n; ==============================================================\n")
            f.write("; 🚀 动态提取的歌词专属字模库 (带物理越界保护)\n")
            f.write("; ==============================================================\n")
            f.write("pushpc\n")
            
            # 🚀🚀🚀 [防踩踏修复 3/3] 动态接力：字模库紧接歌词流数据之后！
            current_font_bank = current_lyric_bank + 1
            if current_font_bank > 0xFF:
                current_font_bank = 0x40
            if current_font_bank == 0x7E:
                raise Exception("🚨 警告：专辑总数据量已触及 SFC 卡带 8MB 物理极限！请减少曲目。")
                
            current_font_bytes = 0
            
            f.write(f"org ${current_font_bank:02X}0000\n\n")
            
            for char, tile_data in lyric_compiler.unique_glyphs.items():
                glyph_size = len(tile_data)
                
                if current_font_bytes + glyph_size > LYRIC_BANK_LIMIT:
                    current_font_bank += 1
                    # 🚀🚀🚀 ExHiROM 新大陆接驳口与终极防爆锁 🚀🚀🚀
                    if current_font_bank > 0xFF:
                        current_font_bank = 0x40
                    elif current_font_bank == 0x7E:
                        raise Exception("🚨 警告：字模数量过多，已触及 SFC 卡带 8MB 绝对物理容量极限！")
                        
                    current_font_bytes = 0
                    f.write(f"\n; --- 💥 物理界限突破: 自动切页至 Bank ${current_font_bank:02X} ---\n")
                    f.write(f"org ${current_font_bank:02X}0000\n\n")

                f.write(f"lyric_glyph_{ord(char):04X}:\n")
                for i in range(0, glyph_size, 16):
                    chunk = tile_data[i:i+16]
                    f.write("    db " + ", ".join([f"${b:02X}" for b in chunk]) + "\n")
                
                current_font_bytes += glyph_size
            
            f.write("\npullpc\n")

if __name__ == "__main__":
    app = SFC_MSU_Builder()
    app.mainloop()