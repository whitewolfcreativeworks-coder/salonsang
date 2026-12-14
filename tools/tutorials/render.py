"""Renders Sang's tutorial videos from film.cjs output.
1080x1920 portrait, 30 fps: phone screenshots (zoomed where it helps), a pink ring on what to tap,
a Vietnamese caption card (English line underneath), and an English voice (Kokoro, af_heart).
usage: python3 render.py <tutdir> [video-id ...] [--frames-only]
"""
import json, os, sys, subprocess, wave, math, textwrap, shutil
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageFilter

T = sys.argv[1]
ONLY = [a for a in sys.argv[2:] if not a.startswith('--')]
FRAMES_ONLY = '--frames-only' in sys.argv
FONTS = os.path.join(T, '..', 'fonts')
VOICES = '/tmp/claude-0/voices'
W, H, FPS = 1080, 1920, 30
SR = 24000
PINK, PLUM, GOLD, INK2 = (214, 58, 120), (74, 28, 52), (184, 121, 42), (120, 96, 108)
F = lambda w, s: ImageFont.truetype(os.path.join(FONTS, f'BeVietnamPro-{w}.ttf'), s)
SCRIPT = lambda s: ImageFont.truetype(os.path.join(FONTS, 'GreatVibes.ttf'), s)
ICON = os.path.join(T, '..', '..', '..', '..', '..', 'home', 'claude', 'salonsang', 'images', 'favicon-192.png')
ICON = '/home/claude/salonsang/images/favicon-192.png'
ENC = ['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '24', '-pix_fmt', 'yuv420p', '-r', str(FPS)]
OUT = os.path.join(T, 'out'); WORK = os.path.join(T, 'work')
os.makedirs(OUT, exist_ok=True); os.makedirs(WORK, exist_ok=True)

# ------------------------------------------------------------------ drawing
def background():
    g = np.linspace(0, 1, H)[:, None]
    top, bot = np.array([255, 247, 249]), np.array([249, 221, 232])
    a = (top * (1 - g) + bot * g)[:, None, :].repeat(W, 1)
    return Image.fromarray(a.astype('uint8').reshape(H, W, 3))

def shadowed(base, img, xy, radius, blur=28, alpha=70):
    m = Image.new('L', img.size, 0); ImageDraw.Draw(m).rounded_rectangle((0, 0, img.size[0] - 1, img.size[1] - 1), radius, fill=255)
    sh = Image.new('L', (img.size[0] + blur * 4, img.size[1] + blur * 4), 0)
    sh.paste(m.point(lambda v: v * alpha // 255), (blur * 2, blur * 2 + 10)); sh = sh.filter(ImageFilter.GaussianBlur(blur))
    base.paste((120, 40, 80), (xy[0] - blur * 2, xy[1] - blur * 2), sh)
    base.paste(img, xy, m)

def wrap(draw, text, font, width):
    words, lines, cur = text.split(), [], ''
    for w_ in words:
        t = (cur + ' ' + w_).strip()
        if draw.textlength(t, font=font) <= width: cur = t
        else: lines.append(cur); cur = w_
    if cur: lines.append(cur)
    return lines

def title_bar(img, n, v):
    d = ImageDraw.Draw(img)
    box = (40, 44, W - 40, 168)
    card = Image.new('RGB', (box[2] - box[0], box[3] - box[1]), (255, 255, 255))
    shadowed(img, card, box[:2], 40, blur=16, alpha=40)
    d.ellipse((66, 66, 146, 146), fill=PINK)
    d.text((106, 106), str(n), font=F('Bold', 44), fill='white', anchor='mm')
    d.text((172, 104), v['vi'], font=F('Bold', 46), fill=PLUM, anchor='ls')
    d.text((172, 146), v['en'], font=F('Medium', 30), fill=INK2, anchor='ls')

def caption(img, vi, en):
    d = ImageDraw.Draw(img)
    x0, y1, cw = 40, H - 40, W - 80
    for size in (54, 50, 46, 42):
        fv = F('SemiBold', size); lines = wrap(d, vi, fv, cw - 80)
        if len(lines) <= 3: break
    fe = F('Medium', 31); elines = wrap(d, en, fe, cw - 80)
    lh = int(size * 1.32); h = 56 + len(lines) * lh + 18 + len(elines) * 42 + 44
    y0 = y1 - h
    shadowed(img, Image.new('RGB', (cw, h), (255, 255, 255)), (x0, y0), 36, blur=18, alpha=50)
    d.rounded_rectangle((x0, y0, x0 + 12, y1), 6, fill=PINK)
    y = y0 + 50
    for ln in lines: d.text((x0 + 48, y), ln, font=fv, fill=PLUM, anchor='lt'); y += lh
    y += 18
    for ln in elines: d.text((x0 + 48, y), ln, font=fe, fill=INK2, anchor='lt'); y += 42
    return y0

def phone(img, shot, focus, ring, tapchip, area):
    """Place the screenshot in area=(top,bottom). focus: CSS rect to zoom on, or None for the whole screen."""
    s = Image.open(shot).convert('RGB')            # 1170 x 2532 (390x844 CSS @3x)
    k = s.size[0] / 390
    top, bot = area; ah = bot - top
    if focus is None:
        sc = ah / s.size[1]; win = (0, 0, s.size[0], s.size[1])
    else:
        sc = (W - 80) / s.size[0]
        wh = ah / sc                                # source px visible
        cy = (focus['y'] + focus['height'] / 2) * k
        if focus['height'] * k > wh * 0.8: y0 = focus['y'] * k - wh * 0.08
        else: y0 = cy - wh / 2
        y0 = max(0, min(s.size[1] - wh, y0)); win = (0, int(y0), s.size[0], int(y0 + wh))
    if ring:
        d = ImageDraw.Draw(s, 'RGBA'); p = 7 * k
        r = (ring['x'] * k - p, ring['y'] * k - p, (ring['x'] + ring['width']) * k + p, (ring['y'] + ring['height']) * k + p)
        rad = min(26 * k, (r[3] - r[1]) / 2)
        glow = Image.new('L', s.size, 0); ImageDraw.Draw(glow).rounded_rectangle(r, rad, outline=255, width=int(10 * k))
        glow = glow.filter(ImageFilter.GaussianBlur(5 * k))
        s.paste((255, 120, 170), (0, 0), glow.point(lambda v: v * 160 // 255))
        d.rounded_rectangle(r, rad, outline=PINK + (255,), width=int(3.2 * k))
        if tapchip:
            fnt = F('Bold', int(15 * k)); txt = 'Bấm đây'
            tw = d.textlength(txt, font=fnt) + 26 * k; th = 30 * k
            if r[2] + tw + 14 * k < s.size[0]:          # room on the right: sit beside it
                cx = r[2] + 10 * k + tw / 2; cyy = (r[1] + r[3]) / 2 - th / 2
            else:
                cx = min(max((r[0] + r[2]) / 2, tw / 2 + 6 * k), s.size[0] - tw / 2 - 6 * k)
                cyy = r[1] - th - 6 * k if r[1] - th - 6 * k > win[1] + 4 * k else r[3] + 6 * k
            d.rounded_rectangle((cx - tw / 2, cyy, cx + tw / 2, cyy + th), th / 2, fill=PINK + (255,))
            d.text((cx, cyy + th / 2), txt, font=fnt, fill='white', anchor='mm')
    crop = s.crop(win)
    crop = crop.resize((int(crop.size[0] * sc), int(crop.size[1] * sc)), Image.LANCZOS)
    x = (W - crop.size[0]) // 2
    y = top + (ah - crop.size[1]) // 2
    shadowed(img, crop, (x, y), 44 if focus is None else 30)

def frame_step(v, n, st, fr, tapchip):
    img = background(); title_bar(img, n, v)
    cap_top = caption(img, st['vi'], st['say'])
    phone(img, os.path.join(T, 'shots', fr['img']), fr.get('focus') if fr.get('focus') else None, fr.get('ring'), tapchip, (200, cap_top - 28))
    return img

def card(lines_big, line_small, n=None, v=None, big=96):
    img = background(); d = ImageDraw.Draw(img)
    ic = Image.open(ICON).convert('RGB').resize((260, 260), Image.LANCZOS)
    shadowed(img, ic, ((W - 260) // 2, 470), 130, blur=24, alpha=60)
    d.text((W // 2, 360), 'Salon Sang', font=SCRIPT(110), fill=PINK, anchor='ms')
    y = 880
    for ln in lines_big:
        d.text((W // 2, y), ln, font=F('Bold', big), fill=PLUM, anchor='ma'); y += int(big * 1.25)
    d.text((W // 2, y + 20), line_small, font=F('Medium', 44), fill=INK2, anchor='ma')
    if n: d.text((W // 2, 1640), f'Hướng dẫn {n} / 6  ·  Tutorial {n} of 6', font=F('Medium', 34), fill=GOLD, anchor='ma')
    return img

# ------------------------------------------------------------------ sound
_k = None
def tts(text, path):
    global _k
    if os.path.exists(path): return read_wav(path)
    if _k is None:
        from kokoro_onnx import Kokoro
        _k = Kokoro(os.path.join(VOICES, 'kokoro.onnx'), os.path.join(VOICES, 'voices.npz'))
    s, sr = _k.create(text, voice='af_heart', speed=0.8, lang='en-us')
    s = np.asarray(s, dtype=np.float32); s = s / max(1e-6, np.abs(s).max()) * 0.85
    write_wav(path, s); return s

def read_wav(p):
    w = wave.open(p); a = np.frombuffer(w.readframes(w.getnframes()), dtype='<i2').astype(np.float32) / 32767; w.close(); return a
def write_wav(p, a):
    w = wave.open(p, 'wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
    w.writeframes((np.clip(a, -1, 1) * 32767).astype('<i2').tobytes()); w.close()

def chime(notes=(1318.5, 1568.0, 2093.0), gap=0.12, dur=1.6):
    t = np.arange(int(SR * (dur + gap * len(notes)))) / SR; out = np.zeros_like(t)
    for i, f in enumerate(notes):
        tt = t - i * gap; m = tt >= 0
        env = np.where(m, np.exp(-tt * 3.2) * np.minimum(1, tt * 400), 0)
        out += env * (np.sin(2 * np.pi * f * tt) * 0.6 + np.sin(2 * np.pi * f * 2 * tt) * 0.15 + np.sin(2 * np.pi * f * 3.01 * tt) * 0.05)
    return out / np.abs(out).max() * 0.28

def pop():
    t = np.arange(int(SR * 0.09)) / SR
    f = 900 * np.exp(-t * 30) + 380
    return np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-t * 55) * 0.35

# ------------------------------------------------------------------ video
def ff(args):
    r = subprocess.run(['ffmpeg', '-y', '-loglevel', 'error'] + args, capture_output=True, text=True)
    if r.returncode: raise SystemExit(r.stderr)

def still(png, dur, out, fade_in=0.0, fade_out=0.0):
    vf = f'format=yuv420p,loop=-1:1,trim=duration={dur:.3f}'
    if fade_in: vf += f',fade=t=in:st=0:d={fade_in}:color=0xfff7f9'
    if fade_out: vf += f',fade=t=out:st={dur - fade_out:.3f}:d={fade_out}:color=0xfff7f9'
    tmp = out[:-4] + '.part.mp4'
    ff(['-framerate', str(FPS), '-i', png, '-vf', vf] + ENC + [tmp]); os.replace(tmp, out)

def two(pa, pb, da, db, out, xf=0.3):
    tmp = out[:-4] + '.part.mp4'
    ff(['-framerate', str(FPS), '-i', pa, '-framerate', str(FPS), '-i', pb, '-filter_complex',
        f'[0:v]format=yuv420p,loop=-1:1,trim=duration={da + xf:.3f},setpts=PTS-STARTPTS[a];'
        f'[1:v]format=yuv420p,loop=-1:1,trim=duration={db:.3f},setpts=PTS-STARTPTS[b];'
        f'[a][b]xfade=transition=fade:duration={xf}:offset={da:.3f}[v]', '-map', '[v]'] + ENC + [tmp])
    os.replace(tmp, out)

def render(v, n):
    vid = v['id']; wd = os.path.join(WORK, vid); os.makedirs(wd, exist_ok=True)
    parts, audio = [], []
    def add_audio(a, dur):
        buf = np.zeros(int(round(dur * SR)), dtype=np.float32); buf[:min(len(a), len(buf))] += a[:len(buf)]; audio.append(buf)
    # intro card
    ip = os.path.join(wd, 'intro.png'); card([v['vi']], v['en'], n, v).save(ip)
    if not FRAMES_ONLY:
        still(ip, 2.6, os.path.join(wd, '00.mp4'), fade_in=0.4); parts.append('00.mp4')
    add_audio(chime(), 2.6)
    for i, st in enumerate(v['steps'], 1):
        voice = tts(st['say'], os.path.join(wd, f'say{i:02d}.wav'))
        # long enough for the voice AND to read the Vietnamese caption slowly (~2 words a second), then a breath
        dur = max(4.0, len(voice) / SR + 2.0, len(st['vi'].split()) / 2.0 + 2.0)
        if st.get('outro'):
            op = os.path.join(wd, f'{i:02d}.png')
            dd = ImageDraw.Draw(Image.new('RGB', (10, 10))); big = wrap(dd, st['vi'], F('Bold', 72), W - 160)
            if len(big) == 2 and len(big[1].split()) == 1 and '!' in big[0]: big = [big[0][:big[0].index('!') + 1], big[0][big[0].index('!') + 1:].strip() + ' ' + big[1]]
            card(big, st['say'], big=72).save(op)
            dur += 1.2
            if not FRAMES_ONLY: still(op, dur, os.path.join(wd, f'{i:02d}.mp4'), fade_out=0.8); parts.append(f'{i:02d}.mp4')
            a = np.zeros(int(dur * SR), np.float32); a[:len(voice)] += voice; c = chime((2093.0, 1568.0, 2637.0)); s0 = int((dur - 1.9) * SR); a[s0:s0 + len(c)] += c[:len(a) - s0]
            add_audio(a, dur); continue
        frs = st['frames']
        if len(frs) == 1:
            p = os.path.join(wd, f'{i:02d}.png'); frame_step(v, n, st, frs[0], False).save(p)
            if not FRAMES_ONLY: still(p, dur, os.path.join(wd, f'{i:02d}.mp4')); parts.append(f'{i:02d}.mp4')
            add_audio(voice, dur)
        else:
            pa, pb = os.path.join(wd, f'{i:02d}a.png'), os.path.join(wd, f'{i:02d}b.png')
            frame_step(v, n, st, frs[0], True).save(pa); frame_step(v, n, st, frs[1], False).save(pb)
            da = min(max(2.6, dur * 0.45), dur - 2.0); db = dur - da
            if not FRAMES_ONLY: two(pa, pb, da, db, os.path.join(wd, f'{i:02d}.mp4')); parts.append(f'{i:02d}.mp4')
            a = np.zeros(int(dur * SR), np.float32); a[:len(voice)] += voice; pp = pop(); s0 = int((da - 0.05) * SR); a[s0:s0 + len(pp)] += pp
            add_audio(a, dur)
    if FRAMES_ONLY: return
    with open(os.path.join(wd, 'list.txt'), 'w') as f: f.writelines(f"file '{p}'\n" for p in parts)
    aw = os.path.join(wd, 'audio.wav'); write_wav(aw, np.concatenate(audio))
    silent = os.path.join(wd, 'video.mp4')
    ff(['-f', 'concat', '-safe', '0', '-i', os.path.join(wd, 'list.txt'), '-c', 'copy', silent])
    out = os.path.join(OUT, f'{n}-{vid}.mp4'); tmp = out[:-4] + '.part.mp4'
    ff(['-i', silent, '-i', aw, '-map', '0:v', '-map', '1:a', '-c:v', 'copy', '-c:a', 'aac', '-b:a', '96k', '-shortest', '-movflags', '+faststart', tmp])
    os.replace(tmp, out)
    # poster for the portal's video list
    Image.open(ip).resize((360, 640), Image.LANCZOS).save(os.path.join(OUT, f'{n}-{vid}.jpg'), quality=82)
    print(out, round(sum(len(a) for a in audio) / SR, 1), 's', os.path.getsize(out) // 1024, 'KB')

M = json.load(open(os.path.join(T, 'manifest.json')))
for n, v in enumerate(M, 1):
    if ONLY and v['id'] not in ONLY: continue
    render(v, n)
