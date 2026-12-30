#!/usr/bin/env python3
"""peel-eye: finds the things on a frozen screen and cuts them out. Peel.qml starts it and talks to it.

One JSON array per line. In:
    look IMAGE X Y OUTPUT OVER AWAY PAPER   a new picture of that screen: what is on it, the nearest to X Y first.
                        OVER is what I have on it myself, [[STEM, px, py, gx, gy, turn, size] or [x, y, w, h], ...].
                        AWAY: windows that are a sticker now, so not in their place. PAPER: the wallpaper, if awww
                        does not know it yet
    rest                nobody is looking any more
    at X Y GLANCE       which thing is under the pointer? (asks the model if none is known, but not for a glance)
    size +1|-1          a bigger or smaller thing at the same point (the wheel)
    take ID STEM POSES  cut a thing out: STEM.png with alpha, and STEM.ppm for the shader. POSES: the stickers
                        there are now, as in touch: what is under them stays under them until it rolls up
    near ID STEM POSES  the same with a second look from close by: slower, much finer edge
    gone ID NAME        it has been taken: nothing can be picked from its hole. NAME: it was moving in a terminal, so it leaves the terminal
    back NAME           it has been put away: that picture goes back to its terminal
    hold | free         the hand is full: no need to look for more | it is free again
    touch N POSES       which of these stickers is the first one stuck on? Each is [STEM, px, py, gx, gy, turn, size]
    save ID CARD        into the album: this sticker and everything that is stuck on it (see PeelCards.js). What was
                        on it gets a page of its own as well, unless it had one
    forget ID           out of the album
    pin STEM DEST       a copy of that cut on the disk: it is stuck somewhere, and has to be there tomorrow
    tidy [STEM, ...]    delete every cut but these; and, the first time, what nobody has any more on the disk
Out, one JSON object per line, {"ev": ...}: up, thing, plate (the picture without what was on it), paper (the
wallpaper for whoever pulls the whole screen off), at, cut, touch, hide, saved, unsaved, pinned, done, error.

What is easy to know is not guessed: the windows come from Hyprland, the characters of the wallpaper from what
wallfx has already cut out, and a picture on an even background (a terminal, a page) from its colours. For the
rest there is MobileSAM; without its models (`peel install` brings them) only the rest is missing.

Each thing carries a small picture that a shader reads as numbers: R how far each pixel is from
the outline (inside > .5), G where along the outline its nearest point is (two pens leave from the
top and meet at the far end), B whether its edge can be seen there (0: a window in front of it)."""
import base64, fcntl, hashlib, json, math, os, random, shutil, signal, socket, struct, subprocess, sys, termios, threading, time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import cv2
import numpy as np

def xdg(name, default):
    return Path(os.environ.get(name) or Path.home() / default)


RUN = Path(os.environ.get("XDG_RUNTIME_DIR", "/tmp")) / ("peel-test" if os.environ.get("PEEL_ONLY") else "peel")      # in memory: the picture, the cuts
NOTES = RUN.parent / "pokefetch"                       # pts-N: the animation that is being shown in that terminal
DATA = xdg("XDG_DATA_HOME", ".local/share") / "peel"   # models/, album/ and the venv. The same ones as in PeelState.qml
ALBUM = DATA / "album"
STATE = xdg("XDG_STATE_HOME", ".local/state") / "peel" # what was left stuck about
KEEP = xdg("XDG_CACHE_HOME", ".cache") / "peel"
WALLS = Path.home() / "Pictures/wallpapers"
LW, LH, WORKERS = 256, 144, 2                       # the model answers in a 256x144 picture
RANGE, MARGIN = 28.0, 36                            # px of distance kept in R, and of air round each thing
cv2.setNumThreads(2)


def session(name, threads, openvino=False):
    import onnxruntime as ort                                 # slow to load, and the first outlines do not need it
    o = ort.SessionOptions()
    o.intra_op_num_threads, o.log_severity_level = threads, 3
    if openvino:                                              # twice as fast as the plain CPU one, and half the memory
        o.add_free_dimension_override_by_name("image_height", 576); o.add_free_dimension_override_by_name("image_width", 1024)
        try:
            return ort.InferenceSession(str(DATA / "models" / name), o, providers=[("OpenVINOExecutionProvider", {"device_type": "CPU", "cache_dir": str(KEEP / "ov")})])
        except Exception:
            pass
    return ort.InferenceSession(str(DATA / "models" / name), o, providers=["CPUExecutionProvider"])


def say(**k):
    with OUT:
        sys.stdout.write(json.dumps(k) + "\n"); sys.stdout.flush()


OUT = threading.Lock()


def guided(guide, p, r, eps):
    """Guided filter: the mask borrows its edge from the picture."""
    box = lambda a: cv2.blur(a, (2 * r + 1, 2 * r + 1), borderType=cv2.BORDER_REFLECT)
    m, mp = box(guide), box(p)
    cov = np.stack([box(guide[..., i] * p) - m[..., i] * mp for i in range(3)], -1)
    s = np.empty(p.shape + (3, 3), np.float32)
    for i in range(3):
        for j in range(i, 3):
            s[..., i, j] = s[..., j, i] = box(guide[..., i] * guide[..., j]) - m[..., i] * m[..., j]
    s += eps * np.eye(3, dtype=np.float32)
    a = np.linalg.solve(s, cov[..., None])[..., 0].astype(np.float32)
    b = mp - (a * m).sum(-1)
    return np.clip((box(a) * guide).sum(-1) + box(b), 0, 1)


def worth(q, n):
    """Neither the icon on the button nor the whole window: what a person calls a thing is about 1 % of the screen."""
    return q - .13 * abs(np.log10(n / (LW * LH) / .010))


def crumbs(sd, w, h):
    """Where the white edges of two sides of a thing nearly meet, they meet: no crumb of what is behind is left between them. sd in px, w h the size of the thing."""
    rim = max(2.2, min(6, math.sqrt(max(1, w * h)) * .03))                      # Look.rim
    n, lab, st, _ = cv2.connectedComponentsWithStats((sd < -rim).astype(np.uint8), connectivity=4)
    small = [j for j in range(1, n) if st[j, 4] < 60]
    return np.where(np.isin(lab, small), np.float32(1 - rim), sd) if small else sd


def rounded(X, Y, W, H, r, x, y):
    """Px inside (+) or outside (-) of a rounded rectangle, at the points x, y."""
    dx, dy = np.abs(x - X - W / 2) - (W / 2 - r), np.abs(y - Y - H / 2) - (H / 2 - r)
    return r - np.hypot(np.maximum(dx, 0), np.maximum(dy, 0)) - np.minimum(np.maximum(dx, dy), 0)


def ask_hyprland(what):
    try:                                                      # straight to its socket: a millisecond, and hyprctl takes ten
        with socket.socket(socket.AF_UNIX) as c:
            c.settimeout(1); c.connect(f"{os.environ['XDG_RUNTIME_DIR']}/hypr/{os.environ['HYPRLAND_INSTANCE_SIGNATURE']}/.socket.sock")
            c.sendall(b"j/" + what.encode()); a = b""
            while d := c.recv(1 << 16):
                a += d
        return json.loads(a.decode(errors="replace"))         # (a title may be anything)
    except (OSError, ValueError, KeyError):
        pass
    try:
        return json.loads(subprocess.run(["hyprctl", "-j"] + what.split(), capture_output=True, timeout=2).stdout.decode(errors="replace"))
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return None


class Eye:
    def __init__(s):
        s.awake, s.first, s.opening = threading.Event(), threading.Event(), False      # the models take a second to open: what needs none goes before
        s.gen, s.lock, s.emb, s.later = 0, threading.Lock(), None, None
        s.asking, s.pool = threading.Lock(), ThreadPoolExecutor(3)
        s.calm = threading.Event(); s.calm.set()              # cleared while somebody waits for an answer
        s.raw, s.mask = threading.Event(), None               # set once there is a picture; and where in it my own stickers are
        s.clean = threading.Event()                           # set once they are out of it
        s.free = threading.Event(); s.free.set()              # cleared while the hand is full: nothing to look for
        s.things, s.under, s.pick, s.spot, s.walls, s.drawing = [], [], -1, None, {}, threading.Lock()
        s.wins, s.flat, s.stages, s.who, s.films, s.on = [], [], {}, {}, {}, ("[]", None)
        s.W = s.H = s.began = 0                               # the size of the picture, and when it came
        s.kx = s.ky = 1                                       # px of it per cell of the small one: only the same on a 16:9 screen
        s.mouse = (0, 0)
        s.told, s.seen, s.halves = 0, set(), []               # the last screen whose windows are known; the windows that have been looked into, and what is half under a sticker
        s.blind, s.hanging, s.shown = False, "", []           # no models; the wallpaper awww has not got yet; the last ones there were
        s.blank, s.away = np.zeros((1, 1, LH, LW), np.float32), set()
        say(ev="up")

    def open(s):
        """The big model has a process of its own: it takes half a second to open, Python can do nothing else meanwhile, and that is just when the hand arrives."""
        try:
            s.enc = subprocess.Popen([sys.executable, __file__, "encode"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            stand_aside()                                     # and whatever threads the models start, with it
            s.first.wait(1)                                   # what needs no models goes before
            s.dec, s.fast = session("decoder.onnx", 1), session("decoder.onnx", 2)      # `dec` is shared by the workers: a run is thread safe
            if s.enc.stdout.read(1) != b"1":
                raise RuntimeError("no encoder")
        except Exception as e:
            s.blind = True
            print(f"without the models there are only windows, pictures and characters ({type(e).__name__}: {e})", file=sys.stderr, flush=True)
        s.awake.set()

    def encode(s, small):
        with s.asking:
            try:
                s.enc.stdin.write(small.tobytes()); s.enc.stdin.flush()
                a = s.enc.stdout.read(4 * 256 * 36 * 64)
            except OSError:
                a = b""
        if len(a) < 4 * 256 * 36 * 64:
            s.blind = True
            raise RuntimeError("the encoder is gone")
        return np.frombuffer(a, np.float32).reshape(1, 256, 36, 64)

    # --- asking the model -----------------------------------------------------------
    def ask(s, ses, x, y):
        iou, low = ses.run(None, {"image_embeddings": s.emb, "point_coords": np.array([[[x * 4 / s.kx, y * 4 / s.ky], [0, 0]]], np.float32),
                                  "point_labels": np.array([[1, -1]], np.float32), "mask_input": s.blank, "has_mask_input": np.zeros(1, np.float32)})
        return [(float(iou[0, i]), low[0, i]) for i in (1, 2, 3)]

    def good(s, q, m, loose=False):
        b = m > 0
        area = b.mean()
        if b[0].sum() + b[-1].sum() + b[:, 0].sum() + b[:, -1].sum() > 1.3 * np.sqrt(b.sum()):
            return None                                       # it runs along the edges of the screen: background, whatever the model says
        if loose:                                             # somebody is pointing at it: that is reason enough
            rim = (b[0].mean() + b[-1].mean() + b[:, 0].mean() + b[:, -1].mean()) / 4
            return b if q > .45 and .0003 < area < .45 and rim < .40 else None      # but not the empty background
        if q < .80 or not .0005 < area < .36:
            return None
        if (m > 1).sum() / max(1, (m > -1).sum()) < .84:
            return None
        sides = (b[0].mean() > .3) + (b[-1].mean() > .3) + (b[:, 0].mean() > .3) + (b[:, -1].mean() > .3)
        return None if sides >= 2 else b                     # that is a background, not a thing

    def keep(s, q, m, gen, loose=False):
        """Add a thing unless it is already there. Returns its id."""
        b = s.good(q, m, loose)
        if b is None:
            return None
        n = cv2.connectedComponentsWithStats(b.astype(np.uint8), connectivity=8)
        if n[0] > 2:                                          # crumbs away from the main piece are not part of it
            big = n[2][1:, 4].max()
            b = np.isin(n[1], [i for i in range(1, n[0]) if n[2][i, 4] > .12 * big])
            m = np.where(b, m, np.minimum(m, -1))
        with s.lock:
            if gen != s.gen:
                return None
            for i, t in enumerate(s.things):
                inter = (b & t["b"]).sum()
                if inter / (b.sum() + t["n"] - inter) > .70:
                    return i
            i = len(s.things)
            s.things.append(dict(b=b, m=m, n=int(b.sum()), q=q, wanted=loose))
        s.publish(i, gen)
        return i

    # --- what needs no guessing ------------------------------------------------------
    def windows(s, output):
        """The windows on that screen, to the pixel and from the bottom up: [(x, y, w, h, radius, address, id)]."""
        mon = next((m for m in ask_hyprland("monitors") or [] if m["name"] == output), None)
        if not mon:
            return []
        r = (ask_hyprland("getoption decoration:rounding") or {}).get("int", 0) * mon["scale"]
        special = (mon.get("specialWorkspace") or {}).get("name")      # by name: the special ones have no number
        on = {mon["activeWorkspace"]["name"], special} - {"", None}
        there = [c for c in ask_hyprland("clients") or [] if c["mapped"] and not c["hidden"] and c["monitor"] == mon["id"] and c["workspace"]["name"] in on]
        full = {c["workspace"]["name"] for c in there if c.get("fullscreen")}      # there the others are not to be seen, but for the ones that are allowed over it
        out = []
        for c in sorted(there, key=lambda c: (c["workspace"]["name"] == special, c["floating"])):
            if c["address"] in s.away or c["workspace"]["name"] in full and not (c.get("fullscreen") or c.get("pinned") or c.get("allowedOverFullscreen")):
                continue
            x, y = (c["at"][0] - mon["x"]) * mon["scale"], (c["at"][1] - mon["y"]) * mon["scale"]
            w, h = c["size"][0] * mon["scale"], c["size"][1] * mon["scale"]
            s.who[c["address"]] = c["pid"], c["class"], c["size"]
            out.append((*(int(round(v)) for v in (x, y, w, h)), 0 if c.get("fullscreen") else r, c["address"], c["stableId"]))
        return out

    def inside(s, wins, gen, hide=None, only=None):
        """What stands on the even background of each window: pictures, icons, a sprite in a terminal. No model needed.
        hide: what my own stickers cover, while what is under them is not known yet. only: the windows to look at, for what had not been seen."""
        flat, left, (mx, my) = {}, 24, s.mouse
        nearest = sorted(range(len(wins)), key=lambda k: (math.hypot(max(wins[k][0] - mx, 0, mx - wins[k][0] - wins[k][2]), max(wins[k][1] - my, 0, my - wins[k][1] - wins[k][3])), -k))      # the one under the pointer first
        films = {k: s.pool.submit(s.playing, wins[k]) for k in nearest if only is None or k in only}
        for k in nearest:
            x, y, w, h, r, addr, _ = wins[k]
            X, Y, X1, Y1 = max(0, x), max(0, y), min(s.W, x + w), min(s.H, y + h)
            if min(X1 - X, Y1 - Y) < 80:
                s.seen.add((gen, k))
                continue
            found = []
            im = s.im[Y:Y1, X:X1]
            small = cv2.resize(im, None, fx=.25, fy=.25, interpolation=cv2.INTER_AREA)
            bg = cv2.medianBlur(small, min(min(small.shape[:2]) // 2 * 2 - 1, 91) | 1)
            far = cv2.absdiff(im, cv2.resize(bg, (X1 - X, Y1 - Y), interpolation=cv2.INTER_LINEAR)).max(-1)
            fg = (far > 24).astype(np.uint8)
            for x2, y2, w2, h2, *_ in wins[k + 1:]:           # a window on top is not in this one
                fg[max(0, y2 - Y):max(0, y2 + h2 - Y), max(0, x2 - X):max(0, x2 + w2 - X)] = 0
            veil = None if hide is None else hide[Y:Y1, X:X1]
            if veil is not None and veil.any():
                fg[veil > 0] = 0
                veil = cv2.dilate(veil, np.ones((7, 7), np.uint8))
            else:
                veil = None
            fg = cv2.morphologyEx(fg, cv2.MORPH_CLOSE, np.ones((3, 3), np.uint8))
            flat[k] = X, Y, X1, Y1, fg, addr
            if only is not None and k not in only:
                continue
            n, lab, st, _ = cv2.connectedComponentsWithStats(fg, connectivity=8)
            alive, its = films[k].result(), ()
            if alive and not any(t.get("living") and t["living"][0] is alive[0] and t["living"][1:3] == alive[1:3] for t in s.things):
                f, x2, y2, i = alive                          # a picture that moves: how it is cut in that very frame is known
                on = (f["frames"][f["order"][i]][..., 3] > 127).astype(np.uint8)
                a, b, c, d = cv2.boundingRect(on)
                m = np.zeros((d + 2, c + 2), np.uint8); m[1:-1, 1:-1] = on[b:b + d, a:a + c]
                found.append((c * d, x2 + a - 1, y2 + b - 1, m, alive))
            if alive:                                         # whatever touches it is some of it, or what shines through the glass behind it
                f, x2, y2, i = alive
                on = f["frames"][f["order"][i]][max(0, Y - y2):, max(0, X - x2):, 3] > 127      # the air round it may be out of the window, on any side
                there = lab[max(0, y2 - Y):, max(0, x2 - X):][:on.shape[0], :on.shape[1]]
                its = set(np.unique(there[on[:there.shape[0], :there.shape[1]]]))
            for j in range(1, n):
                a, b, c, d, area = (int(v) for v in st[j])
                if j in its or min(c, d) < 30 or area < .28 * c * d or c * d > .12 * s.W * s.H or a < 4 or b < 4 or a + c > X1 - X - 4 or b + d > Y1 - Y - 4:
                    continue
                if veil is not None and veil[b:b + d, a:a + c][lab[b:b + d, a:a + c] == j].any():
                    s.halves.append((gen, X + a, Y + b, X + a + c, Y + b + d))      # some of it is under a sticker: in a moment
                    continue
                m = np.zeros((d + 2, c + 2), np.uint8); m[1:-1, 1:-1] = lab[b:b + d, a:a + c] == j
                cv2.drawContours(m, cv2.findContours(m, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)[0], -1, 1, -1)
                x2, y2 = X + a - 1, Y + b - 1
                if not s.sharp(m, far[max(0, b - 1):, max(0, a - 1):][:d + 2, :c + 2]):
                    continue                                  # it fades away: something behind the glass
                if s.backed(m, x2, y2) < .8:
                    continue                                  # the corner of a big block of colour: it was the idea of the background that changed there
                if only is not None and any(t.get("fine") and max(abs(p - q) for p, q in zip((x2, y2, *m.shape), (*t["fine"][:2], *t["fine"][2].shape))) < 12 for t in s.things):
                    continue                                  # that one was in full view
                found.append((c * d, x2, y2, m, None))
            for _, x2, y2, m, alive in sorted(found, key=lambda f: -f[0])[:left]:
                left -= 1
                full = np.zeros((s.H, s.W), np.float32)
                a, b = max(0, x2), max(0, y2)
                q = m[b - y2:, a - x2:][:s.H - b, :s.W - a]
                full[b:b + q.shape[0], a:a + q.shape[1]] = q
                f = cv2.resize(full, (LW, LH), interpolation=cv2.INTER_AREA)
                t = dict(b=f > .4, m=(f - .4) * 14, q=.93, wanted=False, fine=(x2, y2, m), living=alive)
                t["n"] = int(t["b"].sum())
                with s.lock:
                    if gen != s.gen or t["n"] < 6:
                        continue
                    s.things.append(t)
                    i = len(s.things) - 1
                s.publish(i, gen)
            if gen != s.gen:
                return
            if only is None:
                s.flat = [flat[j] for j in sorted(flat)]
                s.seen.add((gen, k))
                s.late(k)
        if gen == s.gen:
            s.flat = [flat[j] for j in sorted(flat)]

    def late(s, k=None):
        """Somebody is waiting for an answer, and by now there may be one. k: only if it is about that window."""
        p = s.later                                           # (once: whoever asks does it from another thread)
        if p and (k is None or s.over(*p) == k):
            s.at(*p)

    def over(s, x, y):
        """Which of the windows is on top there."""
        return next((k for k in range(len(s.wins) - 1, -1, -1) if s.wins[k][0] <= x < s.wins[k][0] + s.wins[k][2] and s.wins[k][1] <= y < s.wins[k][1] + s.wins[k][3]), None)

    def unknown(s, x, y):
        """Is it still to be seen what there is right there, inside a window? Then the window is not the answer yet."""
        k = s.over(x, y)
        return k is not None and ((s.gen, k) not in s.seen or any(g == s.gen and a <= x < c and b <= y < d for g, a, b, c, d in s.halves))

    @staticmethod
    def sharp(m, far):
        """Does it end somewhere? far: how different each pixel is from the background; m: which ones are different enough."""
        disc = lambda d: cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (d, d))
        m = cv2.copyMakeBorder(m, 4, 4, 4, 4, cv2.BORDER_CONSTANT); far = cv2.copyMakeBorder(far, 4, 4, 4, 4, cv2.BORDER_REPLICATE)
        inner, outer = cv2.erode(m, disc(5)) - cv2.erode(m, disc(9)), cv2.dilate(m, disc(9)) - cv2.dilate(m, disc(5))
        far = far[:m.shape[0], :m.shape[1]]
        return not inner.any() or not outer.any() or np.median(far[inner > 0]) - np.median(far[outer > 0]) > 12

    def backed(s, m, x, y, k=1):
        """How much of an outline there is something behind, 0 … 1: the picture is one thing on one side of it and
        another on the other. m has its corner at x y, and k px of the screen for each of its own. Without the letters,
        that a median takes away: with them, any line across a page would do."""
        X, Y = max(0, x - 12) // 2 * 2, max(0, y - 12) // 2 * 2
        pic = s.im[Y:y + m.shape[0] * k + 12, X:x + m.shape[1] * k + 12]
        pic = cv2.medianBlur(cv2.resize(pic, None, fx=.5, fy=.5, interpolation=cv2.INTER_AREA), 7).astype(np.int16)
        soft = cv2.GaussianBlur(cv2.copyMakeBorder(m.astype(np.float32), 9, 9, 9, 9, cv2.BORDER_CONSTANT), (0, 0), 2.2)
        cs = [c[::max(1, 6 // k), 0] for c in cv2.findContours(m, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)[0]]
        if not cs:
            return 0
        px, py = np.concatenate(cs).T
        n = np.stack([cv2.Sobel(soft, cv2.CV_32F, *d)[py + 9, px + 9] for d in ((1, 0), (0, 1))], 1)
        n *= 7 / np.maximum(1e-6, np.hypot(*n.T))[:, None]
        at = np.stack([(px + .5) * k + x, (py + .5) * k + y], 1)
        at, n = (v[((at > 8) & (at < (s.W - 8, s.H - 8))).all(1)] for v in (at, n))      # not where the screen ends
        look = lambda p: pic[np.clip(((p[:, 1] - Y) / 2).astype(int), 0, pic.shape[0] - 1), np.clip(((p[:, 0] - X) / 2).astype(int), 0, pic.shape[1] - 1)]
        return float((np.abs(look(at + n) - look(at - n)).max(1) > 12).mean()) if len(at) else 0

    def window(s, x, y):
        """The window whose plain background is at that point: whoever points there means the window itself."""
        x, y = int(x), int(y)
        for X, Y, X1, Y1, fg, addr in reversed(s.flat):       # the one on top first
            if X <= x < X1 and Y <= y < Y1:
                return None if fg[max(0, y - Y - 5):y - Y + 6, max(0, x - X - 5):x - X + 6].any() else addr
        return None

    def hung(s, output):
        """The file of the wallpaper on that screen."""
        if s.hanging:
            return s.hanging
        try:
            q = subprocess.run(["awww", "query"], capture_output=True, text=True, timeout=2).stdout
            return next(l for l in q.splitlines() if f" {output}:" in f" {l}").split("image: ", 1)[1].strip()      # (eDP-1 is not DP-1)
        except (OSError, StopIteration, IndexError, subprocess.TimeoutExpired):
            return ""

    def paper(s, output):
        """It, as it is drawn there, and the key wallfx knows it by."""
        path = s.hung(output)
        return s.wall(path, s.W, s.H) if path else None

    def another(s, output):
        """The one that is under it, for whoever pulls the whole screen off: any, but not one of the last ones."""
        now = os.path.realpath(s.hung(output) or "/")
        s.shown = [p for p in s.shown if p != now][-7:] + [now]
        every = [str(f) for f in WALLS.iterdir() if f.suffix.lower() in (".jpg", ".jpeg", ".png", ".webp") and f.is_file() and f.stat().st_size] if WALLS.is_dir() else []
        new = [p for p in every if os.path.realpath(p) not in s.shown[-max(1, len(every) // 2):]]
        return random.choice(new) if new else ""

    def wall(s, path, W, H):
        """A wallpaper as it is drawn on a screen of that size: dict(pic, lab: 1, 2, 3… inside each character, cuts)."""
        try:
            st = os.stat(path)
        except OSError:
            return None
        key = hashlib.sha1(f"{os.path.realpath(path)}|{st.st_size}|{int(st.st_mtime)}".encode()).hexdigest()[:16], W, H
        with s.drawing:
            if key not in s.walls:
                pic = cv2.imread(path)
                if pic is None:
                    return None
                pic = s.cover(pic, W, H)
                lab = s.silhouettes(key[0], pic, W, H)
                while len(s.walls) > 2:
                    s.walls.pop(next(iter(s.walls)))
                s.walls[key] = dict(key=key, pic=pic, lab=lab, cuts={i: s.whole(pic, lab == i) for i in range(1, 0 if lab is None else int(lab.max()) + 1)})
            return s.walls[key]

    def whole(s, pic, mask):
        """The cut of a character, all of it: the same every time, so it is made once. (x, y, w, h, distance, alpha, png)"""
        H, W = mask.shape
        ys, xs = np.nonzero(mask)
        if len(xs) < 60:
            return None
        x0, y0 = int(xs.min()) - MARGIN, int(ys.min()) - MARGIN
        w, h = int(xs.max()) + 1 + MARGIN - x0, int(ys.max()) + 1 + MARGIN - y0
        M = np.float32([[1, 0, x0], [0, 1, y0]])
        hard = cv2.warpAffine(mask.astype(np.uint8), M, (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP)
        din, dout = cv2.distanceTransform(hard, cv2.DIST_L2, 5), cv2.distanceTransform(1 - hard, cv2.DIST_L2, 5)
        sd = cv2.GaussianBlur(np.where(hard > 0, din - .5, .5 - dout).astype(np.float32), (0, 0), 1.0) - 1.3       # the last pixel of a drawing is half background
        alpha = np.clip(sd + 1.0, 0, 1)
        art = cv2.warpAffine(pic, M, (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP, borderMode=cv2.BORDER_REPLICATE)
        png = cv2.imencode(".png", np.dstack([art, (alpha * 255 + .5).astype(np.uint8)]), [cv2.IMWRITE_PNG_COMPRESSION, 0])[1].tobytes()
        return x0, y0, w, h, (np.clip(.5 + sd / (2 * RANGE), 0, 1) * 255 + .5).astype(np.uint8), (alpha * 255 + .5).astype(np.uint8), png

    def cover(s, pic, W, H, up=cv2.INTER_CUBIC):
        """awww's crop: cover the whole screen, centred."""
        k = max(W / pic.shape[1], H / pic.shape[0])
        w, h = round(pic.shape[1] * k), round(pic.shape[0] * k)
        x, y = (w - W) // 2, (h - H) // 2
        return cv2.resize(pic, (w, h), interpolation=cv2.INTER_AREA if k < 1 else up)[y:y + H, x:x + W]

    def silhouettes(s, key, pic, W, H):
        """The characters of a wallpaper that wallfx has already cut out: a picture with 1, 2, 3… inside each."""
        kept, cut = KEEP / f"characters-{key}-{W}x{H}.png", Path.home() / ".cache/wallfx/perfil" / f"{key}-mascara.png"
        if kept.exists():
            return cv2.imread(str(kept), cv2.IMREAD_GRAYSCALE)
        if not cut.exists():
            return None
        mask = cv2.GaussianBlur(s.cover(cv2.imread(str(cut), cv2.IMREAD_GRAYSCALE), W, H), (0, 0), 1.2) > 127
        # between locks of hair the cut-out keeps bits of background: what looks just like the
        # background next to it, near the edge, is background
        f, out = pic.astype(np.float32), cv2.erode((~mask).astype(np.uint8), np.ones((7, 7), np.uint8)).astype(np.float32)
        box = lambda a: cv2.blur(a, (121, 121))
        n = box(out) + 1e-4
        mean = box(f * out[..., None]) / n[..., None]
        off = np.square(f - mean).sum(-1)
        even = box(off * out) / n < 3 * 14 ** 2
        edge = cv2.distanceTransform(mask.astype(np.uint8), cv2.DIST_L2, 5) < 46
        like = cv2.morphologyEx(((off < 34 ** 2) & even & (n > .02) & mask & edge).astype(np.uint8), cv2.MORPH_OPEN, np.ones((3, 3), np.uint8)) > 0
        # …if the background is one plain colour, and the character is not full of it too (a black helmet on black):
        # otherwise colour says nothing, and this would eat whatever is in the shade
        bg = (f * out[..., None]).sum((0, 1)) / max(1, out.sum())
        its = np.square(f - bg).sum(-1) < 34 ** 2
        inner = cv2.distanceTransform(mask.astype(np.uint8), cv2.DIST_L2, 5) > 20
        if not out.any() or its[out > 0].mean() < .9 or inner.any() and its[inner].mean() > .08:
            like[:] = False
        # thin ones too, if they are that very colour: what the background is like comes from further away, and only from it
        plain = out * (np.square(f - bg).sum(-1) < 70 ** 2)
        far = lambda a: cv2.blur(a, (301, 301))
        q = far(plain) + 1e-4
        sure = (np.square(f - far(f * plain[..., None]) / q[..., None]).sum(-1) < 30 ** 2) & (q > .02) & mask & (cv2.distanceTransform(mask.astype(np.uint8), cv2.DIST_L2, 5) < 70) & like.any()
        k, bits, st, _ = cv2.connectedComponentsWithStats(sure.astype(np.uint8), connectivity=8)
        sure = np.isin(bits, [j for j in range(1, k) if st[j, 4] >= 7])
        mask = cv2.medianBlur((mask & ~like).astype(np.uint8), 3)
        k, bits, st, _ = cv2.connectedComponentsWithStats(1 - mask, connectivity=4)
        mask[np.isin(bits, [j for j in range(1, k) if st[j, 4] < 90])] = 1       # pinholes
        mask[sure] = 0
        # pieces close to each other are the same character; the ones far apart are not
        d = round(W * .012) | 1
        n, near, _, _ = cv2.connectedComponentsWithStats(cv2.dilate(mask, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (d, d))), connectivity=8)
        size = [(int(((near == j) & (mask > 0)).sum()), j) for j in range(1, n)]
        lab, top = np.zeros(mask.shape, np.uint8), max(size, default=(0, 0))[0]
        for i, (a, j) in enumerate(sorted(size, reverse=True)[:12], 1):
            if a > max(.02 * top, .002 * W * H):
                lab[(near == j) & (mask > 0)] = i
        n, bits, st, _ = cv2.connectedComponentsWithStats((lab > 0).astype(np.uint8), connectivity=8)
        lab[np.isin(bits, [j for j in range(1, n) if st[j, 4] < .0002 * W * H])] = 0      # crumbs
        KEEP.mkdir(parents=True, exist_ok=True)
        cv2.imwrite(str(kept), lab)
        return lab

    def shape(s, stem):
        """The map of a sticker; if it moves, of everywhere it goes. None if its files are gone: it is one sticker less, not the end of the look."""
        f = next((f for f in (stem + "-all.ppm", stem + "-map.png", stem + ".ppm") if os.path.exists(f)), None)
        return cv2.imread(f) if f else None

    def covered(s, poses):
        """What the stickers cover, 255 on them. Kept: it is asked again for each thing that is taken."""
        key = json.dumps(poses)
        if s.on[0] != key:
            mask = np.zeros((s.H, s.W), np.uint8)
            for f, px, py, gx, gy, turn, size in poses:
                m = s.shape(f)
                if m is not None:
                    c, n = math.cos(turn) * size, math.sin(turn) * size
                    M = np.float32([[c, -n, px - c * gx + n * gy], [n, c, py - n * gx - c * gy]])
                    # r: half the way to 28 px outside at 0. At 100 it is 6 px out: with its white edge
                    mask = np.maximum(mask, cv2.warpAffine(m[..., 2], M, (s.W, s.H), flags=cv2.INTER_LINEAR))
            s.on = key, (mask > 100).astype(np.uint8) * 255 if poses else None
        return s.on[1]

    def footprint(s, over):
        """Where the stickers are in the picture, with their edge and their shadow."""
        mask = np.zeros((s.H, s.W), np.uint8)
        for o in over:
            if isinstance(o[0], str):                         # a sticker: its map, where it is held, and its turn
                m = s.shape(o[0])
                if m is None:
                    continue
                px, py, gx, gy, c, n = *o[1:5], np.cos(o[5]) * o[6], np.sin(o[5]) * o[6]
                M = np.float32([[c, -n, px - c * gx + n * gy], [n, c, py - n * gx - c * gy]])
                spot = cv2.warpAffine((m[..., 2] > 64).astype(np.uint8), M, (s.W, s.H), flags=cv2.INTER_NEAREST)       # 14 px out: border and shadow
                r = max(1, round(7 * (1 - o[6])))             # which on a small one are not that small
                mask |= cv2.dilate(spot, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1)))
            else:
                x, y, w, h = (int(v) for v in o)
                mask[max(0, y):y + h, max(0, x):x + w] = 1
        return mask

    def beneath(s, path, output, over, mask, gen):
        """What is stuck on the screen came out in the picture as well: put back what is under it."""
        s.covered([o for o in over if isinstance(o[0], str)])
        wins = [c for c in s.windows(output) if mask[max(0, c[1]):c[1] + c[3], max(0, c[0]):c[0] + c[2]].any()]

        def alone(c):                                         # a window by itself, whatever it has on top
            try:
                p = subprocess.run(["grim", "-T", c[6], "-t", "png", "-l", "0", "-"], capture_output=True, timeout=2).stdout
                a = cv2.imdecode(np.frombuffer(p, np.uint8), cv2.IMREAD_UNCHANGED)
                a = a if a.shape[2] == 4 else np.dstack([a, np.full(a.shape[:2], 255, np.uint8)])
                return a if a.shape[:2] == (c[3], c[2]) else cv2.resize(a, (c[2], c[3]))
            except (OSError, AttributeError, cv2.error, subprocess.TimeoutExpired):
                return None
        with ThreadPoolExecutor(4) as ex:
            shots = list(ex.map(alone, wins))
        wall = s.paper(output)
        under = (wall["pic"] if wall else s.im).copy()
        for n, ((x, y, w, h, r, *_), a) in enumerate(zip(wins, shots)):
            X, Y, X1, Y1 = max(0, x), max(0, y), min(s.W, x + w), min(s.H, y + h)
            if a is None or X1 <= X or Y1 <= Y:
                continue
            seen = mask[Y:Y1, X:X1] == 0                      # as it really is on the screen
            for c in wins[n + 1:]:
                seen[max(0, c[1] - 8 - Y):max(0, c[1] + c[3] + 8 - Y), max(0, c[0] - 8 - X):max(0, c[0] + c[2] + 8 - X)] = False
            k = np.clip(rounded(x, y, w, h, r, np.arange(X, X1) + .5, np.arange(Y, Y1)[:, None] + .5) + .5, 0, 1)[..., None]
            b = s.glass(a[Y - y:Y1 - y, X - x:X1 - x], under[Y:Y1, X:X1], s.im[Y:Y1, X:X1], seen & (k[..., 0] >= 1))
            under[Y:Y1, X:X1] = (b * k + under[Y:Y1, X:X1] * (1 - k) + .5).astype(np.uint8)
        if gen != s.gen:                                      # there is a newer picture, and this is not for it
            return
        s.im[mask > 0] = under[mask > 0]
        f = Path(path).with_name(Path(path).stem + "-under.ppm")
        cv2.imwrite(str(f), s.im)
        say(ev="plate", path=str(f))

    @staticmethod
    def glass(a, back, real, seen):
        """A window by itself (with alpha), over what is behind it, blurred the way the compositor does it: how, is
        learnt from the part of it that can be seen, `real` where `seen`."""
        o = a[..., 3:].astype(np.float32) / 255
        flat = a[..., :3] * o
        at = np.flatnonzero(seen)[::max(1, int(seen.sum()) // 30000)]
        if len(at) > 1000:                                    # the compositor shows it paler, or darker, as a whole
            p, q = flat.reshape(-1, 3)[at], real.reshape(-1, 3)[at].astype(np.float32)
            d = p.std(0).argmax(); p, q = p[:, d], q[:, d]
            fit, c = np.ones(len(at), bool), (1, 0)
            for _ in range(5):
                c = np.polyfit(p[fit], q[fit], 1)
                fit = np.abs(q - np.polyval(c, p)) < 12
                if fit.sum() < 500:
                    break
            if fit.sum() >= 500 and p[fit].std() > 4 and .4 < c[0] < 1:
                flat, o = flat * c[0], o * c[0]
        if o.min() > .985:
            return flat
        H, W = seen.shape
        size = max(2, W // 8), max(2, H // 8)
        less = lambda q: cv2.resize(q, size, interpolation=cv2.INTER_AREA)
        n, small = less(seen.astype(np.float32)), less(back.astype(np.float32))
        behind = less((real - flat) * seen[..., None]) / np.maximum(n, .05)[..., None]       # what comes through, cell by cell
        thin = 1 - less(o[..., 0])
        ok, best = (n > .6) & (thin > .01), (1e9, cv2.GaussianBlur(small, (0, 0), 6) * thin[..., None])
        for blur in (3, 5, 8, 13) if ok.sum() > 40 else ():   # how much it is blurred depends on whose desktop it is: the one that explains it best
            out, bad = cv2.GaussianBlur(small, (0, 0), blur) * thin[..., None], 0
            for i in range(3):
                A, v = np.stack([out[..., i][ok], np.ones(ok.sum(), np.float32)], 1), behind[..., i][ok]
                fine = np.abs(v - np.median(v)) < 40          # something in it moved between one picture and the other
                for _ in range(3):
                    c = np.linalg.lstsq(np.vstack([A[fine], [[250, 0], [0, 4]]]), np.append(v[fine], [225, 8]), rcond=None)[0]      # (on glass with the same thing behind it all along, what blurs usually do)
                    fine = np.abs(v - A @ c) < 12
                    if fine.sum() < 30:
                        break
                bad += float(np.minimum(np.abs(v - A @ c), 6).mean())
                q = out[..., i] * c[0] + c[1]
                good = np.zeros_like(n); good[ok] = fine
                off = cv2.GaussianBlur((behind[..., i] - q) * good, (0, 0), 5) / (cv2.GaussianBlur(good, (0, 0), 5) + .02)
                out[..., i] = q + off
            best = min(best, (bad, out), key=lambda b: b[0])
        out = best[1]
        return np.clip(flat + cv2.resize(out, (W, H), interpolation=cv2.INTER_CUBIC), 0, 255)

    def stage(s, wins, wall, W, H):
        """What is known without looking, drawn: the windows, and the wallpaper's characters behind them. Kept, because
        most of the time it is the same as the last one."""
        key = W, H, wall and wall["key"], tuple(w[:6] for w in wins)
        with s.drawing:
            if key in s.stages:
                return s.stages[key]
            kx, ky, out, free = W / LW, H / LH, [], np.ones((H, W), bool)
            gy, gx = np.mgrid[0:LH, 0:LW].astype(np.float32)
            gx, gy = (gx + .5) * kx, (gy + .5) * ky
            for x, y, w, h, r, addr, _ in wins:
                m = np.clip(rounded(x, y, w, h, r, gx, gy) / min(kx, ky) * 3, -12, 12)
                out.append(dict(b=m > 0, m=m, rect=(x, y, w, h, r), addr=addr))
                free[max(0, y):max(0, y + h), max(0, x):max(0, x + w)] = False
            lab = wall["lab"] if wall else None
            tuck = cv2.dilate((~free).astype(np.uint8) * 255, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (13, 13)))      # the windows and their white edge
            for i in range(1, 0 if lab is None else int(lab.max()) + 1):
                f = cv2.resize(((lab == i) & free).astype(np.float32), (LW, LH), interpolation=cv2.INTER_AREA)
                if .0015 < f.mean() < .8:
                    out.append(dict(b=f > .5, m=(f - .5) * 16, rect=None, pic=wall["pic"], whole=i, lab=lab, body=wall["cuts"][i], free=free, tuck=tuck))
            for t in out:
                t.update(n=int(t["b"].sum()), q=.97, wanted=True)
                if t["n"] >= 12:
                    t["drawn"] = s.draw(t, W, H)
            while len(s.stages) > 5:
                s.stages.pop(next(iter(s.stages)))
            s.stages[key] = [t for t in out if t.get("drawn")]
            return s.stages[key]

    def known(s, output, gen):
        try:
            s.stand(output, gen)
        except Exception as e:
            say(ev="error", what=f"{type(e).__name__}: {e}", on="known")
        s.first.set()
        with s.lock:                                          # and whatever has gone wrong, nobody is left waiting for an answer
            if gen != s.gen:
                return
            s.told, s.halves, s.seen = gen, [], s.seen | {(gen, k) for k in range(len(s.wins))}
        s.late()

    def stand(s, output, gen):
        """What there is without having to look for it: the windows, the characters of the wallpaper, and what stands in each window."""
        s.wins = s.windows(output)
        mx, my = s.mouse
        near = lambda t: math.hypot(*(max(a - m, 0, m - a - n) for a, n, m in ((t["drawn"][0], t["drawn"][2], mx), (t["drawn"][1], t["drawn"][3], my))))
        for t in sorted(s.stage(s.wins, s.paper(output), s.W, s.H), key=near):       # the wave leaves from the pointer: so do they
            with s.lock:
                if gen != s.gen:
                    return
                s.things.append(dict(t))
                i = len(s.things) - 1
            s.publish(i, gen)
        with s.lock:
            if gen != s.gen:
                return
            s.told = gen
        s.late()
        s.raw.wait(1)
        over = s.mask
        s.inside(s.wins, gen, over)
        s.first.set()
        if over is not None and gen == s.gen:                 # and what was under a sticker, or half of it
            s.late()
            hid = {k for k, (x, y, w, h, *_) in enumerate(s.wins) if over[max(0, y):max(0, y + h), max(0, x):max(0, x + w)].any()}
            s.clean.wait(2)
            if hid:
                s.inside(s.wins, gen, only=hid)

    # --- looking --------------------------------------------------------------------
    def spots(s, small, x, y):
        """Where to ask, [x, y, how promising]: the middle of whatever stands out from what surrounds it,
        at several sizes, and a plain net for what is left."""
        g = cv2.resize(cv2.cvtColor(small, cv2.COLOR_RGB2LAB), (LW, LH), interpolation=cv2.INTER_AREA).astype(np.float32)
        out = []
        for r in (2.5, 4.5, 8, 14, 24):
            d = np.abs(cv2.GaussianBlur(g, (0, 0), r * .55) - cv2.GaussianBlur(g, (0, 0), r * 1.3)) @ np.float32([1, 1.4, 1.4])
            n = int(r * 1.5) | 1
            top = (d == cv2.dilate(d, np.ones((n, n), np.uint8))) & (d > max(5, np.percentile(d, 55)))
            for cy, cx in zip(*np.nonzero(top)):
                out.append((float(d[cy, cx]), (cx + .5) * s.kx, (cy + .5) * s.ky, r))
        reach = np.hypot(s.W, s.H)
        good = lambda p: .22 * min(1, p[0] / 60) + .05 * (p[3] > 6)
        rank = lambda p: np.hypot(p[1] - x, p[2] - y) / reach - good(p)
        got, seen = [], np.zeros((LH, LW), bool)
        for p in sorted(out, key=rank):
            c, r = int(p[1] / s.kx), int(p[2] / s.ky)
            if not seen[r, c]:                                # two spots in the same place are one question
                cv2.circle(m := seen.astype(np.uint8), (c, r), 4, 1, -1); seen = m.astype(bool)
                got.append((p[1], p[2], good(p)))
        return got, [((i + .5) * s.W / 21, (j + .5) * s.H / 12, -.35) for j in range(12) for i in range(21)]

    def look(s, path, x, y, output="", over=(), away=(), paper=""):
        s.away, s.mouse, s.hanging = set(away), (x, y), paper
        with s.lock:
            s.gen += 1
            gen, s.things, s.under, s.emb, s.flat, s.later, s.seen, s.halves = s.gen, [], [], None, [], None, set(), []
            s.told, s.began = 0 if output else gen, time.time()
        if not s.opening:                                     # not before there is something to look at: a page of the album needs none of it
            s.opening = True
            threading.Thread(target=s.open, daemon=True).start()
        threading.Timer(2.6, lambda: gen == s.gen and s.emb is None and s.late()).start()      # see at()
        s.free.set()
        for f in RUN.glob("thing-*"):
            f.unlink(missing_ok=True)
        s.clean.clear()
        s.raw.clear()
        s.im = cv2.imread(path)
        s.H, s.W = s.im.shape[:2]
        s.kx, s.ky = s.W / LW, s.H / LH
        free, over = threading.Thread(target=s.known, args=(output, gen), daemon=True), over if output else []
        if output:
            free.start()
        s.mask = s.footprint(over) if over else None
        s.slopes()
        s.raw.set()                                           # enough for whatever is in full view
        if over:
            s.beneath(path, output, over, s.mask, gen)
            if gen != s.gen:
                return
            s.slopes()
        s.clean.set()
        stand_aside()                                         # from here on it is guessing: that can wait for everybody else
        below = s.another(output) if output else ""
        if below and gen == s.gen:
            say(ev="paper", path=below)
        s.awake.wait()
        if gen == s.gen and not s.blind:
            s.search(x, y, output, gen, free)
        if gen == s.gen:
            if s.blind:                                       # there is nothing more to wait for
                s.late()
            say(ev="done", n=len(s.things))
        if below and gen == s.gen:                            # and its characters, in case it is the next one that is looked at
            free.join(2)
            s.stage(s.wins, s.wall(below, s.W, s.H), s.W, s.H)

    def search(s, x, y, output, gen, free):
        """Whatever the model finds, from the pointer out."""
        small = cv2.cvtColor(cv2.resize(s.im, (1024, 576), interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2RGB)
        try:
            emb = s.encode(small)
        except RuntimeError as e:                             # from now on, only what is known without it
            return print(e, file=sys.stderr, flush=True)
        with s.lock:
            if gen != s.gen:
                return
            s.emb = emb
        s.late()
        if output:
            free.join(2)                                       # its things come first, so nothing found twice replaces them
        first, net = s.spots(small, x, y)
        who = [t["b"] for t in s.things if "whole" in t]      # the parts of a character can wait: it comes off in one piece
        if who:
            who = np.any(who, 0)
            part = lambda p: bool(who[int(p[1] * LH / s.H), int(p[0] * LW / s.W)])
            first, net = [p for p in first if not part(p)], [p for p in net if not part(p)]
        todo, began, one, reach = first + net, time.time(), threading.Lock(), np.hypot(s.W, s.H)

        def nearest():                                        # to where the pointer is now, not to where it was when the screen froze
            with one:
                mx, my = s.mouse
                return todo.pop(min(range(len(todo)), key=lambda j: math.hypot(todo[j][0] - mx, todo[j][1] - my) / reach - todo[j][2])) if todo else None

        def work(n):
            while gen == s.gen:
                if time.time() - began > 1.2:                 # what matters is found by now: the rest without taking the machine from the hand
                    if n:
                        return
                    time.sleep(.03)
                s.free.wait(6)
                if gen != s.gen:
                    return
                p = nearest()
                if not p:
                    return
                px, py, filler = p[0], p[1], p[2] < 0
                c, r = int(px * LW / s.W), int(py * LH / s.H)
                with s.lock:                                  # inside something small already found: known
                    if any(t["b"][r, c] and t["n"] < (.30 if filler else .02) * LW * LH for t in s.things):
                        continue
                s.calm.wait(.5)
                for q, m in s.ask(s.dec, px, py):
                    s.keep(q, m, gen)
        w = [threading.Thread(target=work, args=(n,), daemon=True) for n in range(WORKERS)]
        [a.start() for a in w]; [a.join() for a in w]

    def slopes(s):
        g = cv2.cvtColor(s.im, cv2.COLOR_BGR2GRAY).astype(np.float32)
        gx, gy = np.zeros_like(g), np.zeros_like(g)
        gx[:, 1:], gy[1:] = np.abs(g[:, 1:] - g[:, :-1]), np.abs(g[1:] - g[:-1])
        s.gx, s.gy, s.gm = gx, gy, cv2.blur(np.maximum(gx, gy), (3, 3))

    def rest(s):
        with s.lock:
            s.gen += 1

    # --- drawing numbers ------------------------------------------------------------
    def region(s, t, scale, pad):
        """The thing's soft mask in its own box, in pixels of the screen divided by scale."""
        ys, xs = np.nonzero(t["b"])
        kx, ky = s.kx, s.ky
        x0, y0 = max(0, int(xs.min() * kx - pad)), max(0, int(ys.min() * ky - pad))
        x1, y1 = min(s.W, int((xs.max() + 1) * kx + pad)), min(s.H, int((ys.max() + 1) * ky + pad))
        w, h = max(2, round((x1 - x0) / scale)), max(2, round((y1 - y0) / scale))
        M = np.float32([[scale / kx, 0, (x0 + scale / 2) / kx - .5], [0, scale / ky, (y0 + scale / 2) / ky - .5]])
        m = cv2.warpAffine(t["m"], M, (w, h), flags=cv2.INTER_CUBIC | cv2.WARP_INVERSE_MAP, borderMode=cv2.BORDER_REPLICATE)
        g = cv2.resize(s.im[y0:y1, x0:x1], (w, h), interpolation=cv2.INTER_AREA).astype(np.float32) / 255
        soft = 1 / (1 + np.exp(-np.clip(m * 1.6, -30, 30)))
        a = guided(g, soft.astype(np.float32), max(2, round(7 / scale)), 2e-4)
        far = cv2.erode((m > 0).astype(np.uint8), np.ones((3, 3), np.uint8), iterations=max(1, round(9 / scale)))
        out = cv2.dilate((m > 0).astype(np.uint8), np.ones((3, 3), np.uint8), iterations=max(1, round(9 / scale)))
        a = np.where(far > 0, 1, np.where(out > 0, a, 0)).astype(np.float32)
        return x0, y0, x1 - x0, y1 - y0, a

    def snap(s, t):
        """Interfaces are made of rectangles, pills and circles. If the thing is nearly one, make it exactly one:
        each side moves to the strongest edge near it, and the corner takes the radius that best follows the picture."""
        x, y, w, h, a = s.region(t, 1 if t["n"] < .05 * LW * LH else 2, 0)
        k = w / a.shape[1]
        hard = a > .5
        ys, xs = np.nonzero(hard)
        if len(xs) < 60:
            return None
        cols, rows = hard.sum(0), hard.sum(1)                 # sides from where most of the shape ends, not from its last crumb
        cx, cy = np.nonzero(cols > .35 * cols.max())[0], np.nonzero(rows > .35 * rows.max())[0]
        x0, x1, y0, y1 = cx[0], cx[-1] + 1, cy[0], cy[-1] + 1
        W, H = x1 - x0, y1 - y0
        if min(W, H) * k < 14:
            return None
        fill = hard[y0:y1, x0:x1].mean()
        r = min(np.sqrt(max(0, 1 - fill) * W * H / .8584), min(W, H) / 2)
        p = rounded(0, 0, W, H, r, np.arange(W) + .5, np.arange(H)[:, None] + .5) > 0
        out = hard.sum() - hard[y0:y1, x0:x1].sum()
        if (p & hard[y0:y1, x0:x1]).sum() / ((p | hard[y0:y1, x0:x1]).sum() + out) < .925:
            return None
        X0, X1, Y0, Y1 = (int(round(v)) for v in (x + x0 * k, x + x1 * k, y + y0 * k, y + y1 * k))
        big = 12 if min(X1 - X0, Y1 - Y0) > 120 else 7

        def side(g, at, lo, hi, vertical):
            lo, hi = int(lo + .18 * (hi - lo)), int(hi - .18 * (hi - lo))
            n = g.shape[1] if vertical else g.shape[0]
            c = np.arange(max(1, at - big), min(n - 1, at + big + 1))
            if len(c) < 3 or hi - lo < 4:
                return at
            strip = g[lo:hi, c[0]:c[-1] + 1].T if vertical else g[c[0]:c[-1] + 1, lo:hi]
            e = np.minimum(strip, 40).mean(1) - .12 * np.abs(c - at)
            return int(c[e.argmax()]) if e.max() > 3 else at
        # edge k sits between pixels k-1 and k: s.gx[:, k] is the step across it
        X0, X1 = side(s.gx, X0, Y0, Y1, True), side(s.gx, X1, Y0, Y1, True)
        Y0, Y1 = side(s.gy, Y0, X0, X1, False), side(s.gy, Y1, X0, X1, False)
        w, h = X1 - X0, Y1 - Y0
        if min(w, h) < 12:
            return None
        r0, best = r * k, (-1e9, 0)
        far = min(min(w, h) / 2, 34)
        for r in sorted({0, 3, 5, 7, 9, 11, 13, 15, 18, 21, 25, 30, round(r0), min(w, h) / 2}):
            if r > min(w, h) / 2 + .01 or r > r0 + 4 or (30 < r < .85 * min(w, h) / 2 and min(w, h) > 150):
                continue                                      # a wobbly mask only ever looks rounder than the thing is
            f, v = np.linspace(0, np.pi / 2, max(2, int(r * .8))), np.linspace(r, max(far, r + 1), max(2, int(max(far - r, 0) * .5)))
            px = np.concatenate([r - r * np.cos(f), v, np.zeros(len(v))]); py = np.concatenate([r - r * np.sin(f), np.zeros(len(v)), v])
            e = []
            for sx, sy in ((0, 0), (1, 0), (0, 1), (1, 1)):
                qx, qy = (X1 - px if sx else X0 + px), (Y1 - py if sy else Y0 + py)
                e.append(np.minimum(s.gm[np.clip(np.round(qy), 0, s.H - 1).astype(int), np.clip(np.round(qx), 0, s.W - 1).astype(int)], 40).mean())
            best = max(best, (float(np.median(e)) - .03 * abs(r - r0) * min(1, 70 / min(w, h)), r))
        return X0, Y0, w, h, float(best[1])

    def plain(s, t):
        """On an even background (a terminal, a page, a toolbar) the thing is whatever is not background, and that
        is exact to the pixel. (x, y, mask), or None if what is around it is not even."""
        ys, xs = np.nonzero(t["b"])
        kx, ky = s.kx, s.ky
        pad = max(40, .7 * max((np.ptp(xs) + 1) * kx, (np.ptp(ys) + 1) * ky))
        x0, y0 = max(0, int(xs.min() * kx - pad)), max(0, int(ys.min() * ky - pad))
        x1, y1 = min(s.W, int((xs.max() + 1) * kx + pad)), min(s.H, int((ys.max() + 1) * ky + pad))
        im = s.im[y0:y1, x0:x1].astype(np.float32)
        M = np.float32([[1 / kx, 0, (x0 + .5) / kx - .5], [0, 1 / ky, (y0 + .5) / ky - .5]])
        rough = (cv2.warpAffine(t["m"], M, (x1 - x0, y1 - y0), flags=cv2.INTER_LINEAR | cv2.WARP_INVERSE_MAP, borderMode=cv2.BORDER_REPLICATE) > 0).astype(np.uint8)
        disc = lambda d: cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (d, d))
        ring = (cv2.dilate(rough, disc(35)) & ~cv2.dilate(rough, disc(11))) > 0
        gy, gx = np.nonzero(ring)
        if len(gx) < 200:
            return None
        A, px = np.stack([gx / 100, gy / 100, np.ones(len(gx))], 1).astype(np.float32), im[ring]
        ok = np.abs(px - np.median(px, 0)).max(-1) < 30       # a slope is fine: glass with something blurred behind it
        for _ in range(3):
            if ok.sum() < .6 * len(ok):
                return None
            c = np.linalg.lstsq(A[ok], px[ok], rcond=None)[0]
            ok = np.abs(px - A @ c).max(-1) < 11
        if ok.mean() < .72:
            return None
        Y, X = np.mgrid[0:y1 - y0, 0:x1 - x0].astype(np.float32) / 100
        fg = cv2.morphologyEx((np.abs(im - (X[..., None] * c[0] + Y[..., None] * c[1] + c[2])).max(-1) > 20).astype(np.uint8), cv2.MORPH_CLOSE, np.ones((3, 3), np.uint8))
        n, lab, st, _ = cv2.connectedComponentsWithStats(fg, connectivity=8)
        hit = np.bincount(lab[rough > 0], minlength=n)
        mine = [j for j in range(1, n) if hit[j] > .5 * st[j, 4] or hit[j] > .25 * rough.sum()]
        m = np.isin(lab, mine).astype(np.uint8)
        cv2.drawContours(m, cv2.findContours(m, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)[0], -1, 1, -1)
        if not .6 < m.sum() / max(1, rough.sum()) < 2.2 or m[0].any() or m[-1].any() or m[:, 0].any() or m[:, -1].any():
            return None
        return x0, y0, m

    def exact(s, t, x0, y0, w, h):
        """Distance to the outline of a snapped thing, in a w x h window whose corner is at x0 y0."""
        y, x = np.mgrid[y0:y0 + h, x0:x0 + w].astype(np.float32) + .5
        return rounded(*t["rect"], x, y)

    def publish(s, i, gen):
        t = s.things[i]
        if "rect" not in t:
            t["rect"] = s.snap(t)
            ys, xs = np.nonzero(t["b"])
            W, H = (np.ptp(xs) + 1) * s.W / LW, (np.ptp(ys) + 1) * s.H / LH
            if not t["rect"] and min(W, H) < 34 and max(W, H) > 2 * min(W, H) and not t.get("wanted"):
                t["twin"] = True                              # a line of text: true, but nobody wants it scribbled over
                return
            if any(o.get("gone") and (o["b"] & t["b"]).sum() > .8 * t["n"] for o in s.things[:i]):
                t["twin"] = True                              # inside a hole
                return
            given = "fine" in t
            if not t["rect"] and not given:
                t["fine"] = s.plain(t) if .0005 < t["n"] / (LW * LH) < .10 else None
                if t["fine"]:
                    x, y, m = t["fine"]
                    full = np.zeros((s.H, s.W), np.float32); full[y:y + m.shape[0], x:x + m.shape[1]] = m
                    f = cv2.resize(full, (LW, LH), interpolation=cv2.INTER_AREA)
                    with s.lock:
                        t.update(b=f > .4, m=(f - .4) * 14, n=int((f > .4).sum()))
                    if any(o is not t and "box" in o and "rect" in o and (o["b"] & t["b"]).sum() > .75 * (o["b"] | t["b"]).sum() for o in s.things[:i]):
                        t["twin"] = True                      # two ways of seeing the same one
                        return
            if t["rect"] and any(o.get("rect") and o is not t and max(abs(p - q) for p, q in zip(o["rect"][:4], t["rect"][:4])) < 5 for o in s.things[:i]):
                t["twin"] = True                              # it was the same button, seen twice
                return
        b = t["b"]
        rim = b[0].sum() + b[-1].sum() + b[:, 0].sum() + b[:, -1].sum()
        quiet = "whole" not in t and "addr" not in t and (rim > 3 or any("addr" not in o and "box" in o and o["n"] > 1.3 * t["n"] and (o["b"] & b).sum() > .7 * t["n"] for o in s.things[:i]))
        d = t.get("drawn") or s.draw(t, s.W, s.H)
        if not d:
            return
        x, y, w, h, img, long = d
        if gen != s.gen:
            return
        f = RUN / f"thing-{gen}-{i}.ppm"
        f.write_bytes(img)
        t["box"] = (x, y, w, h)
        within = "addr" not in t and "whole" not in t and any("addr" in o and (o["b"] & b).sum() > .9 * t["n"] for o in s.things)
        say(ev="thing", id=i, x=x, y=y, w=w, h=h, map=str(f), area=round(t["n"] / (LW * LH), 5), len=long, quiet=bool(quiet), within=bool(within))

    def draw(s, t, SW, SH):
        """The small picture of a thing, for a screen of SW x SH: (x, y, w, h, ppm, length of its outline)."""
        ys, xs = np.nonzero(t["b"])
        side = max(np.ptp(xs) * SW / LW, np.ptp(ys) * SH / LH)
        scale = 1 if side < 260 else 2
        if t["rect"]:
            X, Y, W, H, _ = t["rect"]
            scale = 1 if max(W, H) < 260 else 2
            x, y = max(0, X - MARGIN), max(0, Y - MARGIN)
            w, h = (min(SW, X + W + MARGIN) - x) // scale * scale, (min(SH, Y + H + MARGIN) - y) // scale * scale
            a = np.clip(cv2.resize(s.exact(t, x, y, w, h), (w // scale, h // scale), interpolation=cv2.INTER_AREA) / scale + .5, 0, 1)
            hard = (a > .5).astype(np.uint8)
        elif t.get("fine"):
            X, Y, m = t["fine"]
            ys, xs = np.nonzero(m)
            scale = 1 if max(np.ptp(xs), np.ptp(ys)) < 260 else 2
            x, y = max(0, X + int(xs.min()) - MARGIN), max(0, Y + int(ys.min()) - MARGIN)
            w, h = (min(SW, X + int(xs.max()) + 1 + MARGIN) - x) // scale * scale, (min(SH, Y + int(ys.max()) + 1 + MARGIN) - y) // scale * scale
            a = cv2.resize(cv2.warpAffine(m.astype(np.float32), np.float32([[1, 0, x - X], [0, 1, y - Y]]), (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP), (w // scale, h // scale), interpolation=cv2.INTER_AREA)
            hard = (a > .5).astype(np.uint8)
        elif "whole" in t:                                    # as much of it as the windows let see
            scale, seen = 2, (t["lab"] == t["whole"]) & t["free"]
            ys, xs = np.nonzero(seen)
            x, y = max(0, int(xs.min()) - MARGIN), max(0, int(ys.min()) - MARGIN)
            w, h = (min(SW, int(xs.max()) + MARGIN) - x) // 2 * 2, (min(SH, int(ys.max()) + MARGIN) - y) // 2 * 2
            a = cv2.resize(seen[y:y + h, x:x + w].astype(np.float32), (w // 2, h // 2), interpolation=cv2.INTER_AREA)
            hard = (a > .5).astype(np.uint8)
        else:
            x, y, w, h, a = s.region(t, scale, MARGIN)
            hard = cv2.medianBlur((a > .5).astype(np.uint8), 5 if scale == 1 else 3)
            if not t.get("wanted") and s.backed(hard, x, y, scale) < .6:
                return None                                   # a piece of sky: the model saw it, but it does not end anywhere
        n, bits, st, _ = cv2.connectedComponentsWithStats(1 - hard, connectivity=4)
        hard[np.isin(bits, [j for j in range(1, n) if st[j, 4] < 160 / scale ** 2])] = 1      # a hole this small is a speck, not an outline
        cs = [c[:, 0] for c in cv2.findContours(hard, cv2.RETR_LIST, cv2.CHAIN_APPROX_NONE)[0] if len(c) > 24 / scale]
        if not cs:
            return None
        rim, par = np.ones(hard.shape, np.uint8), np.zeros(hard.shape, np.float32)
        for c in cs:
            n = len(c)
            k = (np.arange(n) - c[:, 1].argmin()) % n
            rim[c[:, 1], c[:, 0]] = 0
            par[c[:, 1], c[:, 0]] = 1 - np.abs(2 * k / n - 1)
        d, lab = cv2.distanceTransformWithLabels(rim, cv2.DIST_L2, 5, labelType=cv2.DIST_LABEL_PIXEL)
        lut = np.zeros(lab.max() + 1, np.float32)
        lut[lab[rim == 0]] = par[rim == 0]
        sd = cv2.GaussianBlur(np.where(hard > 0, d + .5, .5 - d).astype(np.float32), (0, 0), 1.1) * scale
        if t["rect"]:
            sd = cv2.resize(s.exact(t, x, y, w, h), (w // scale, h // scale), interpolation=cv2.INTER_AREA)
        elif "whole" not in t and max(w, h) < 640:
            sd = crumbs(sd, w - 2 * MARGIN, h - 2 * MARGIN)
        clear = np.ones_like(a)                               # where a window is in front there is no edge to be seen
        if "whole" in t:
            clear = cv2.resize(t["free"][y:y + h, x:x + w].astype(np.float32), (w // 2, h // 2), interpolation=cv2.INTER_AREA)
        img = (np.dstack([np.clip(.5 + sd / (2 * RANGE), 0, 1), lut[lab], clear]) * 255 + .5).astype(np.uint8)
        return x, y, w, h, b"P6 %d %d 255\n" % (img.shape[1], img.shape[0]) + img.tobytes(), int(sum(map(len, cs)) * scale)

    # --- pointing and taking -----------------------------------------------------------
    def usable(s, r, c):
        """Things at that cell of the small picture that can still be taken. None if there is a hole there."""
        with s.lock:
            here = [i for i, t in enumerate(s.things) if t["b"][r, c] and "box" in t]
            if any(s.things[i].get("gone") for i in here):
                return None
            return here

    def at(s, x, y, glance=False):
        if not s.W:                                           # asked before there was a picture
            s.later = (x, y)
            return
        s.mouse, s.later = (x, y), None
        if s.told != s.gen:                                   # not even which windows there are
            s.under, s.pick, s.later = [], -1, (x, y)
            say(ev="at", id=-1, yet=True)
            return
        c, r = min(LW - 1, max(0, int(x * LW / s.W))), min(LH - 1, max(0, int(y * LH / s.H)))
        ids = s.usable(r, c)
        if ids is None:
            s.under, s.pick = [], -1
            say(ev="at", id=-2)
            return
        whole = any("whole" in s.things[i] for i in ids)      # a character comes off in one piece: nothing to ask
        s.spot = (x, y) if whole else None
        plain = None if whole else s.window(x, y)
        mine = next((i for i in ids if s.things[i].get("addr") == plain), None) if plain else None
        if mine is None and s.unknown(x, y):
            s.under, s.pick, s.later = [], -1, (x, y)
            say(ev="at", id=next((i for i in ids if s.things[i].get("addr")), -1), yet=True)
            return
        if mine is not None:
            s.under = sorted(ids, key=lambda i: s.things[i]["n"])
            s.pick = s.under.index(mine)
            say(ev="at", id=mine)
            return
        if glance or whole or s.blind:
            pass
        elif s.emb is None:                                   # still opening its eyes: what is known, and the rest as soon as it can see
            s.later = (x, y)
            if not ids and time.time() - s.began < 2.5:       # (with every core busy it may take a minute, and nobody waits that long)
                say(ev="at", id=-1, yet=True)                 # nothing that is known: there will be another answer
                return
        elif not any(s.things[i]["n"] < .05 * LW * LH for i in ids):
            s.calm.clear()
            try:
                found = s.ask(s.fast, x, y)
            finally:
                s.calm.set()
            for q, m in found:
                s.keep(q, m, s.gen)
            ids = s.usable(r, c) or []
            if not any(s.things[i]["n"] < .12 * LW * LH for i in ids):
                q, m = max(found, key=lambda f: worth(f[0], max(1, (f[1] > 0).sum())))
                s.keep(q, m, s.gen, True)
                ids = s.usable(r, c) or []
        ids.sort(key=lambda i: s.things[i]["n"])
        s.under = ids
        # the wallpaper's character goes before its own parts: the wheel gets down to them
        s.pick = max(range(len(ids)), key=lambda j: worth(s.things[ids[j]]["q"], s.things[ids[j]]["n"]) + .14 * ("whole" in s.things[ids[j]]), default=-1)
        say(ev="at", id=ids[s.pick] if ids else -1)

    def size(s, d):
        if d < 0 and s.spot and s.emb is not None:            # …until somebody wants a part of it
            for q, m in s.ask(s.fast, *s.spot):
                s.keep(q, m, s.gen)
            ids = s.usable(int(s.spot[1] * LH / s.H), int(s.spot[0] * LW / s.W)) or []
            on, s.spot = s.under[s.pick] if s.under else -1, None
            s.under = sorted(ids, key=lambda i: s.things[i]["n"])
            s.pick = s.under.index(on) if on in s.under else len(s.under) - 1
        if s.under:
            s.pick = min(len(s.under) - 1, max(0, s.pick + d))
            say(ev="at", id=s.under[s.pick])

    def touch(s, n, poses):
        """Which of the others is the first one stuck on: the one with most of it on top. -1: only the screen."""
        k, shapes, x0, y0, W, H = .25, [], 0, 0, 0, 0
        for f, px, py, gx, gy, turn, size in poses:
            m, c, q = s.shape(f), math.cos(turn) * size * k, math.sin(turn) * size * k
            M = np.float32([[c, -q, px * k - c * gx + q * gy], [q, c, py * k - q * gx - c * gy]])
            if not shapes:                                    # the one on top. Only what is under it matters
                if m is None:
                    break
                h, w = m.shape[:2]
                a = cv2.transform(np.float32([[[0, 0], [w, 0], [0, h], [w, h]]]), M)[0]
                (x0, y0), (W, H) = np.floor(a.min(0)), np.ceil(np.ptp(a, 0)).astype(int) + 2
            M[:, 2] -= x0, y0
            shapes.append(np.zeros((H, W), bool) if m is None else cv2.warpAffine(m[..., 0], M, (int(W), int(H)), flags=cv2.INTER_LINEAR) > 127)
        on = [float((shapes[0] & o).sum() / max(1, shapes[0].sum())) for o in shapes[1:]]      # from the top one down
        say(ev="touch", n=n, on=next(i for i, v in enumerate(on) if v > max(on) - .04) if max(on, default=0) > .05 else -1)

    # --- a picture in a terminal ------------------------------------------------------
    def term(s, win):
        """The terminal in that window: (tty, the process in it), if it is a kitty with only one."""
        pid = s.who.get(win[5], (0,))[0] if win else 0
        if not pid or os.path.basename(os.path.realpath(f"/proc/{pid}/exe")) != "kitty":
            return None
        kids = Path(f"/proc/{pid}/task/{pid}/children").read_text().split()
        ttys = {os.readlink(f"/proc/{k}/fd/0"): k for k in kids if os.path.exists(f"/proc/{k}/fd/0")}
        ttys = {t: k for t, k in ttys.items() if t.startswith("/dev/pts/")}
        return ttys.popitem() if len(ttys) == 1 else None     # tabs or splits: which one is it? Better leave it alone

    def around(s, t):
        """The window that thing is in."""
        x, y, w, h = t["box"]
        return next((c for c in reversed(s.wins) if c[0] <= x + w / 2 < c[0] + c[2] and c[1] <= y + h / 2 < c[1] + c[3]), None)

    # --- pictures that move: the fetch leaves written which one it put in which terminal -------------
    @staticmethod
    def cells(win, o):
        """Its grid, on the screen: where it begins and what a cell measures. It is in the middle of the window. o: its tty, open."""
        rows, cols, w, h = struct.unpack("4H", fcntl.ioctl(o, termios.TIOCGWINSZ, b"\0" * 8))
        return (win[0] + (win[2] - w) // 2, win[1] + (win[3] - h) // 2, w / cols, h / rows) if rows and cols and w and h else None

    def reel(s, path):
        """An animation: its different frames, in which order they go, and where the drawing is in each. Once per picture."""
        if path in s.films:
            return s.films[path]
        ok, a = cv2.imreadanimation(path)
        seen, frames, order = {}, [], []
        for f in a.frames if ok and len(a.frames) > 1 and a.frames[0].shape[2] == 4 else ():
            k = f.tobytes()
            if k not in seen:
                seen[k] = len(frames); frames.append(f)
            order.append(seen[k])
        f = dict(path=path, frames=frames, order=order, gap=float(np.mean(a.durations)), lock=threading.Lock(),
                 boxes=[cv2.boundingRect((f[..., 3] > 127).astype(np.uint8)) for f in frames]) if frames else None
        with s.lock:
            f = s.films.setdefault(path, f)                   # (two terminals with the same one, at the same time)
            while len(s.films) > 12:                          # there is a new one in every terminal that is opened
                s.films.pop(next(iter(s.films)))
        return f

    def develop(s, f):
        """Its frames cut like stickers, side by side in two files: that is how the shader wants them."""
        with f["lock"]:
            if "stem" in f:
                return f
            frames, boxes = f["frames"], [b for b in f["boxes"] if b[2]]      # (there may be an empty one)
            x, y = min(b[0] for b in boxes), min(b[1] for b in boxes)
            w, h = max(b[0] + b[2] for b in boxes) - x + 2 * MARGIN, max(b[1] + b[3] for b in boxes) - y + 2 * MARGIN
            cols = max(1, min(len(frames), round(math.sqrt(len(frames) * h / w)))); rows = -(-len(frames) // cols)
            pic, far = np.zeros((rows * h, cols * w, 4), np.uint8), np.zeros((rows * h, cols * w, 3), np.uint8)
            name = RUN / ("film-" + hashlib.sha1(f"{f['path']}|{len(frames)}|{hash(frames[0].tobytes())}".encode()).hexdigest()[:12])
            for j, p in enumerate(frames):
                X, Y = j % cols * w, j // cols * h
                c = np.zeros((h, w, 4), np.uint8); c[MARGIN:-MARGIN, MARGIN:-MARGIN] = p[y:y + h - 2 * MARGIN, x:x + w - 2 * MARGIN]
                on = (c[..., 3] > 127).astype(np.uint8)
                sd = np.where(on > 0, cv2.distanceTransform(on, cv2.DIST_L2, 5) - .5, .5 - cv2.distanceTransform(1 - on, cv2.DIST_L2, 5)).astype(np.float32)
                pic[Y:Y + h, X:X + w] = c
                far[Y:Y + h, X:X + w, 0] = np.clip(.5 + crumbs(cv2.GaussianBlur(sd, (0, 0), .9), w - 2 * MARGIN, h - 2 * MARGIN) / (2 * RANGE), 0, 1) * 255 + .5
                far[Y:Y + h, X:X + w, 2] = c[..., 3]
            cv2.imwrite(f"{name}.png", pic, [cv2.IMWRITE_PNG_COMPRESSION, 0])
            Path(f"{name}.ppm").write_bytes(b"P6 %d %d 255\n" % (cols * w, rows * h) + far.tobytes())
            cv2.imwrite(f"{name}-all.ppm", np.max([far[j // cols * h:, j % cols * w:][:h, :w] for j in range(len(frames))], axis=0)[..., ::-1])      # all of its poses in one
            f.update(x=x, y=y, w=w, h=h, cols=cols, rows=rows, grid=s.coarse(pic[:h, :w, 3]), stem=str(name))
            return f

    def playing(s, win):
        """The animation of that terminal: the film, where it is on the screen, and in which frame the screen stopped.
        None if there is none, or it is not to be seen: scrolled away, or with something on it."""
        try:
            e = s.term(win)
            note = NOTES / f"pts-{e[0].rsplit('/', 1)[1]}" if e else None
            f = s.reel(note.read_text().strip()) if note and note.exists() else None
            if not f:
                return None
            o = os.open(e[0], os.O_RDONLY | os.O_NONBLOCK | os.O_NOCTTY)
            try:
                return s.frozen(f, win, s.cells(win, o))
            finally:
                os.close(o)
        except Exception:                                     # a file that is not what it seemed
            return None

    @staticmethod
    def marks(f, k=4):
        """What to look for of each of its frames: all of it from far away, and then some of its points. Once per film."""
        if "marks" not in f:
            out = []
            for p, (a, b, w, h) in zip(f["frames"], f["boxes"]):
                c = cv2.copyMakeBorder(p, 0, -p.shape[0] % k, 0, -p.shape[1] % k, cv2.BORDER_CONSTANT)
                c = cv2.resize(c, None, fx=1 / k, fy=1 / k, interpolation=cv2.INTER_AREA)[b // k:-(-(b + h) // k), a // k:-(-(a + w) // k)]
                at, on, q = np.flatnonzero(p[..., 3] > 200), (c[..., 3] > 200).astype(np.float32), c[..., :3].sum(-1, dtype=np.float32)
                if min(w, h) < 2 * k or not at.size or not on.any():
                    out.append(None)                          # nothing drawn, or next to nothing
                    continue
                q = (q - (q * on).sum() / on.sum()) * on
                at = at[np.linspace(0, at.size - 1, 500).astype(int)]         # (not one in every so many: a drawing may have been made that much bigger)
                out.append((on, q, on.sum(), (q ** 2).sum(), a // k * k, b // k * k, *divmod(at, p.shape[1]), p[..., :3].reshape(-1, 3)[at].sum(-1)))
            f["marks"] = out
        return f["marks"]

    def frozen(s, f, win, cells=None):
        """In a window without the focus it may be darker, or let through some of what there is behind: so it is not the colours that
        have to be the same, but where it goes lighter and darker, and by how much of what it should. Each frame fits best in one
        place; the one that is there fits to the pixel."""
        X, Y, X1, Y1 = max(0, win[0]), max(0, win[1]), min(s.W, win[0] + win[2]), min(s.H, win[1] + win[3])
        if min(X1 - X, Y1 - Y) < 80:
            return None
        frames, k, edge, fits = f["frames"], 4, 8, []
        im = s.im[Y:Y1, X:min(X1, X + frames[0].shape[1] + 64)]         # the fetch puts it on the left
        grey = im.sum(-1, dtype=np.float32)
        small = cv2.resize(grey, None, fx=1 / k, fy=1 / k, interpolation=cv2.INTER_AREA)
        square, grey = small ** 2, cv2.copyMakeBorder(grey, *(4 * [edge]), cv2.BORDER_CONSTANT)
        wide, grey = grey.shape[1], grey.ravel()
        about = np.array([[v * wide + u] for v in range(-3, 4) for u in range(-3, 4)])

        def alike(up, light, square, n, size):                # 1: the same drawing. (Where all is flat there is no drawing.)
            r = up / np.sqrt(np.maximum(size * np.maximum(square - light ** 2 / n, 9 * n), 1))
            return np.where((up > .35 * size) & (up < 1.15 * size), r, 0)

        def points(p, c):                                     # some of a drawing, and what there is on the screen where they would be
            q = p.astype(np.float32) - p.mean()
            return alike(c @ q, c.sum(-1), (c ** 2).sum(-1), q.size, (q ** 2).sum())

        def whole(j, x, y):                                   # with all of its points, and in colour
            a, b, w, h = f["boxes"][j]
            if min(x + a, y + b) < 0 or x + a + w > im.shape[1] or y + b + h > im.shape[0]:
                return 0.0
            p, c = frames[j][b:b + h, a:a + w], im[y + b:y + b + h, x + a:x + a + w]
            on = p[..., 3] > 200
            return float(points(p[..., :3][on].ravel(), c[on].ravel().astype(np.float32)))
        for j, mark in enumerate(s.marks(f)):
            if not mark or mark[0].shape[0] > small.shape[0] or mark[0].shape[1] > small.shape[1]:
                continue
            on, q, n, size, a, b, ys, xs, p = mark            # more or less where, from far away; and then to the pixel
            x, y = cv2.minMaxLoc(alike(*(cv2.matchTemplate(i, m, cv2.TM_CCORR) for i, m in ((small, q), (small, on), (square, on))), n, size))[3]
            x, y = x * k - a, y * k - b
            r = points(p, grey[(y + ys + edge) * wide + x + xs + edge + about])
            i = int(r.argmax())
            fits.append((float(r[i]), j, x + i % 7 - 3, y + i // 7 - 3))
        fits = [(whole(*i[1:]), *i[1:]) for i in sorted(fits, reverse=True)[:6]]
        v = max((i[0] for i in fits), default=0)
        if v < .95:
            return None
        off = lambda i: abs((Y + i[3] - cells[1]) / cells[3] - round((Y + i[3] - cells[1]) / cells[3])) if cells else 0      # some only go up and
        _, j, x, y = min((i for i in fits if i[0] > v - .001), key=off)                    # down: then it is the one that starts where a line does
        return f, X + x, Y + y, f["order"].index(j)

    def tear(s, t, name):
        """It was moving in a kitty: take it out of there too, so it is not in two places. Only one of these: of anything else in
        a terminal nobody knows whether it is a picture, or a piece of one. It is written down, because the eye that puts it back
        may be another one."""
        win, (f, X, Y, _), (x, y, w, h) = s.around(t), t["living"], t["box"]
        e = s.term(win)
        if not e:
            return
        tty, kid = e
        env = dict(l.split("=", 1) for l in Path(f"/proc/{kid}/environ").read_text().split("\0") if "=" in l)
        o = os.open(tty, os.O_WRONLY | os.O_NONBLOCK | os.O_NOCTTY)
        try:
            g = s.cells(win, o)
            if not g:
                return
            os.write(o, b"\x1b_Ga=d,d=p,x=%d,y=%d\x1b\\" % (int((x + w / 2 - g[0]) // g[2]) + 1, int((y + h / 2 - g[1]) // g[3]) + 1))
        except BlockingIOError:                               # its output is stopped (Ctrl+S): it stays there
            return
        finally:
            os.close(o)
        px, py = max(0, X - g[0]), max(0, Y - g[1])
        a = dict(film=f["path"], tty=tty, sock=env.get("KITTY_LISTEN_ON"), col=int(px // g[2]) + 1, row=int(py // g[3]) + 1, X=int(px % g[2]), Y=int(py % g[3]))
        (RUN / f"torn-{name}.json").write_text(json.dumps(dict(a, text=s.reads(a))))

    def reads(s, a):
        """What that terminal says, in short: enough to know later whether it still says the same."""
        try:
            return hashlib.sha1(subprocess.run(["kitten", "@", "--to", a["sock"], "get-text"], capture_output=True, timeout=2, check=True).stdout).hexdigest() if a["sock"] else None
        except (OSError, subprocess.SubprocessError):
            return None

    def mend(s, name):
        """It has been put away: the picture goes back where it was, moving, if that terminal still says the same."""
        note = RUN / f"torn-{name}.json"
        if not note.exists():
            return
        a = json.loads(note.read_text())
        note.unlink()
        if not a["text"] or s.reads(a) != a["text"]:
            return
        v, n = s.reel(a["film"]), int.from_bytes(os.urandom(3), "big") + 1
        runs = [[v["order"][0], 0]]
        for k in v["order"]:
            if runs[-1][0] != k:
                runs.append([k, 0])
            runs[-1][1] += v["gap"]
        d = RUN / f"back-{name}"; d.mkdir(exist_ok=True)
        for k, p in enumerate(v["frames"]):
            cv2.imwrite(str(d / f"{k}.png"), p, [cv2.IMWRITE_PNG_COMPRESSION, 1])
        threading.Timer(8, shutil.rmtree, (d, True)).start()  # it is kitty who opens them
        f = lambda k: base64.b64encode(str(d / f"{k}.png").encode())
        q = b"\x1b7\x1b[%d;%dH\x1b_Ga=T,f=100,t=f,q=2,C=1,i=%d,X=%d,Y=%d;%s\x1b\\\x1b8" % (a["row"], a["col"], n, a["X"], a["Y"], f(runs[0][0]))
        q += b"".join(b"\x1b_Ga=f,f=100,t=f,q=2,i=%d,z=%d;%s\x1b\\" % (n, round(ms), f(k)) for k, ms in runs[1:])
        q += b"\x1b_Ga=a,q=2,i=%d,r=1,z=%d\x1b\\\x1b_Ga=a,q=2,i=%d,s=3,v=1\x1b\\" % (n, round(runs[0][1]), n)
        o, until = os.open(a["tty"], os.O_WRONLY | os.O_NONBLOCK | os.O_NOCTTY), time.time() + 2
        try:
            while q and time.time() < until:                  # (nobody waits for one that is stopped)
                try:
                    q = q[os.write(o, q):]
                except BlockingIOError:
                    time.sleep(.02)
        finally:
            os.close(o)

    # --- the album --------------------------------------------------------------------
    def album(s):
        pages = ALBUM / "album.json"
        try:
            return [c for c in json.loads(pages.read_text())["cards"] if all(os.path.exists(p["stem"] + ".png") for p in c["parts"])]
        except OSError:
            return []
        except (ValueError, KeyError, TypeError):             # the pictures are still there: it is set aside, and not written over
            pages.replace(ALBUM / "album.json.bad")
            return []

    def bind(s, cards):
        ALBUM.mkdir(parents=True, exist_ok=True)
        new = ALBUM / "album.json.new"
        with open(new, "w") as f:                             # on the disk before it takes the place of the other: a power cut leaves one of the two
            json.dump({"cards": cards}, f); f.flush(); os.fsync(f.fileno())
        new.replace(ALBUM / "album.json")

    def save(s, name, card):
        try:
            cards = s.page(name, card)
        except Exception:                                     # the disk is full, or a cut is not there any more: whoever has left it there has to know
            say(ev="unsaved", id=name)
            raise
        say(ev="saved", id=name, cards=cards)

    def page(s, name, card):
        """From memory to the disk. A film goes with all its frames; its poses in one too, that is what it sticks with."""
        old = s.album()
        have = {c["parts"][0].get("sum") for c in old if len(c["parts"]) == 1}
        (ALBUM / name).mkdir(parents=True, exist_ok=True)
        def one(i, p):
            dst = str(ALBUM / name / str(i))
            p["sum"] = s.copy(p["stem"], dst)
            p["stem"] = dst
            p["was"] = p.pop("addr", "") or p.get("was", "")  # it is not the sticker of that window any more, but it goes on showing it
            p.pop("back", None)
        with ThreadPoolExecutor(3) as ex:
            list(ex.map(one, range(len(card["parts"])), card["parts"]))
        sizes = []                                            # each on its own, as big as it was
        for p in card["parts"]:
            sizes.append((sizes[p["on"]] if p["on"] >= 0 else card["out"]) * p["ds"])
        cards = [dict(id=name, out=card["out"], parts=card["parts"])]
        for i, p in enumerate(card["parts"]):
            if p["on"] >= 0 and p["sum"] not in have:
                have.add(p["sum"])
                cards.append(dict(id=f"{name}-{i}", out=sizes[i], of=name, part=i, parts=[dict(p, on=-1, ox=0, oy=0, da=0, ds=1)]))
        with s.lock:
            s.bind(cards + s.album())
        return cards

    @staticmethod
    def copy(src, dst):
        """A cut, small and to stay. Returns the sum of its picture."""
        pic = cv2.imread(src + ".png", cv2.IMREAD_UNCHANGED)
        far = cv2.imread(src + ("-map.png" if os.path.exists(src + "-map.png") else ".ppm"))
        for f, a in ((dst + ".png", pic), (dst + "-map.png", far)):          # not with imwrite: that one says nothing when the disk is full
            Path(f).write_bytes(cv2.imencode(".png", a, [cv2.IMWRITE_PNG_COMPRESSION, 2])[1])
        if os.path.exists(src + "-all.ppm"):
            Path(dst + "-all.ppm").write_bytes(Path(src + "-all.ppm").read_bytes())
        return hashlib.sha1(pic.tobytes()).hexdigest()[:16]

    def pin(s, stem, dest):
        try:
            Path(dest).parent.mkdir(parents=True, exist_ok=True)
            s.copy(stem, dest)
        except Exception:
            say(ev="pinned", stem=stem, to="")
            raise
        say(ev="pinned", stem=stem, to=dest)

    @staticmethod
    def prune(stems=()):
        """The copies of what is not stuck anywhere any more, and the pages torn out of the album (of the last two days, none:
        somebody may be about to note them down); and what OpenVINO compiled for a version there is no more. STEMS: what the
        shell has, noted down or not. What is in the hand is on no list, and nor is what is on its way to the album."""
        for f in (KEEP / "ov").glob("*"):
            if f.is_file() and time.time() - f.stat().st_atime > 30 * 86400:
                f.unlink(missing_ok=True)
        used, held = "".join(f.read_text() for f in STATE.glob("stuck-*.json")) + "".join(f'"{p}"' for p in stems), {Path(p).name for p in stems}
        for f in (STATE / "cuts").glob("*"):
            name = f.name.split(".")[0].removesuffix("-map").removesuffix("-all")
            if name not in held and f"/cuts/{name}\"" not in used and time.time() - f.stat().st_mtime > 172800:
                f.unlink(missing_ok=True)
        try:
            used += json.dumps(list(json.loads((ALBUM / "album.json").read_text())["cards"]))
        except (OSError, ValueError, KeyError, TypeError):    # without it nobody knows which ones are good
            return
        for d in ALBUM.glob("*/") if not (ALBUM / "album.json.bad").exists() else ():
            if f"/album/{d.name}/" not in used and time.time() - d.stat().st_mtime > 172800:
                for f in (*d.glob("[0-9]*.png"), *d.glob("[0-9]*.ppm")):
                    f.unlink(missing_ok=True)
                if not any(d.iterdir()):
                    d.rmdir()

    def forget(s, name):
        with s.lock:                                          # (its files stay for now, others may be using them: see prune, that counts from today)
            cards = s.album()
            for d in {os.path.dirname(p["stem"]) for c in cards if c["id"] == name for p in c["parts"]}:
                if os.path.isdir(d):
                    os.utime(d)
            s.bind([c for c in cards if c["id"] != name])

    def leave(s, i, name=""):
        with s.lock:
            t = s.things[i]
            t["gone"] = True
            ids = [j for j, o in enumerate(s.things) if o is not t and "box" in o and (o["b"] & t["b"]).sum() > .8 * o["n"]]
            for j in ids:
                s.things[j].setdefault("buried", not s.things[j].get("gone"))
                s.things[j]["gone"] = True
        say(ev="hide", ids=ids)
        if name and t.get("living"):
            s.tear(t, name)

    def closer(s, i):
        """Look at the thing again from close by: the same question on a crop that fills the model's picture."""
        t = s.things[i]
        ys, xs = np.nonzero(t["b"])
        kx, ky = s.kx, s.ky
        w, h = (np.ptp(xs) + 1) * kx, (np.ptp(ys) + 1) * ky
        cw = max(w * 1.24, h * 1.24 * 16 / 9, 96)
        if cw > s.W * .8:
            return None
        ch = cw * 9 / 16
        x0 = min(max(0, (xs.min() * kx + w / 2) - cw / 2), s.W - cw)
        y0 = min(max(0, (ys.min() * ky + h / 2) - ch / 2), s.H - ch)
        z = 1024 / cw
        M = np.float32([[1 / z, 0, x0 + .5 / z - .5], [0, 1 / z, y0 + .5 / z - .5]])
        crop = cv2.warpAffine(s.im, M, (1024, 576), flags=cv2.INTER_CUBIC | cv2.WARP_INVERSE_MAP, borderMode=cv2.BORDER_REPLICATE)
        emb = s.encode(cv2.cvtColor(crop, cv2.COLOR_BGR2RGB))
        # what we already know goes in as a hint: a point in the middle of the thing, its box, and its rough mask
        old = cv2.warpAffine(t["m"], np.float32([[cw / LW / kx, 0, x0 / kx + cw / LW / kx / 2 - .5], [0, ch / LH / ky, y0 / ky + ch / LH / ky / 2 - .5]]), (LW, LH),
                             flags=cv2.INTER_LINEAR | cv2.WARP_INVERSE_MAP, borderMode=cv2.BORDER_REPLICATE)
        d = cv2.distanceTransform((old > 0).astype(np.uint8), cv2.DIST_L2, 5)
        py, px = np.unravel_index(d.argmax(), d.shape)
        oy, ox = np.nonzero(old > 0)
        pts = np.array([[[px * 4 + 2, py * 4 + 2], [ox.min() * 4, oy.min() * 4], [ox.max() * 4 + 4, oy.max() * 4 + 4]]], np.float32)
        q = {"image_embeddings": emb, "point_coords": pts, "point_labels": np.array([[1, 2, 3]], np.float32),
             "mask_input": np.clip(old, -12, 12)[None, None].astype(np.float32), "has_mask_input": np.ones(1, np.float32)}
        iou, low = s.fast.run(None, q)
        o = old > 0
        best, m = max(((float(((low[0, j] > 0) & o).sum() / max(1, ((low[0, j] > 0) | o).sum())), low[0, j]) for j in range(4)), key=lambda a: a[0])
        return (m, x0, y0, cw / LW) if best > .72 else None

    def coarse(s, alpha):
        """Where a cut is solid, in 24 rows of 24 bits: so the hand goes through the air round a sticker."""
        return ["%x" % int("".join("01"[int(v > 40)] for v in r), 2) for r in cv2.resize(alpha, (24, 24), interpolation=cv2.INTER_AREA)]

    def take(s, i, stem, poses, near=False):
        """Files for the sticker: STEM.png (picture and alpha) and STEM.ppm (the map the shader reads)."""
        if near:
            stand_aside()
        t, on = s.things[i], s.covered(poses)
        alive, z = None, None
        try:
            if near:
                alive = t.get("living")
                if not alive and not t["rect"] and "whole" not in t and not t.get("fine"):
                    z = s.closer(i)
        except Exception as e:                                # then it is the quick one
            print(f"closer: {type(e).__name__}: {e}", file=sys.stderr, flush=True)
        if alive:                                             # all its frames: it goes on moving off the screen
            f, X, Y, n = s.develop(alive[0]), *alive[1:]
            say(ev="cut", ask=stem, id=i, stem=f["stem"], x=X + f["x"] - MARGIN, y=Y + f["y"] - MARGIN, w=f["w"], h=f["h"], near=True, inside=[], addr="", grid=f["grid"],
                film=",".join(map(str, f["order"])), first=n, cols=f["cols"], rows=f["rows"], gap=f["gap"])
            return
        if t.get("body") and not any(o.get("gone") and not o.get("buried") and (o["b"] & t["b"]).sum() > .8 * o["n"] for o in s.things if o is not t and "box" in o):
            x0, y0, w, h, sd, alpha, png = t["body"]          # a character with nothing missing: it is cut already
            hid = cv2.warpAffine(t["tuck"], np.float32([[1, 0, x0], [0, 1, y0]]), (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP)
            if on is not None:
                hid = np.maximum(hid, cv2.warpAffine(on, np.float32([[1, 0, x0], [0, 1, y0]]), (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP))
            Path(stem + ".png").write_bytes(png)
            Path(stem + ".ppm").write_bytes(b"P6 %d %d 255\n" % (w, h) + cv2.merge([sd, cv2.GaussianBlur(hid, (0, 0), .7), alpha]).tobytes())
            say(ev="cut", ask=stem, id=i, stem=stem, x=x0, y=y0, w=w, h=h, near=near, inside=[j for j, o in enumerate(s.things) if o is not t and "box" in o and (o["b"] & t["b"]).sum() >= .8 * o["n"]],
                addr="", grid=s.coarse(alpha))
            return
        src = t.get("pic", s.im)
        if z:
            m, ox, oy, kx = z
            ky = kx                                           # that crop is 16:9, whatever the screen is
            ys, xs = np.nonzero(m > 0)
            x0, y0 = ox + xs.min() * kx - MARGIN, oy + ys.min() * ky - MARGIN
            x1, y1 = ox + (xs.max() + 1) * kx + MARGIN, oy + (ys.max() + 1) * ky + MARGIN
        else:
            m, ox, oy, kx, ky = t["m"], 0, 0, s.kx, s.ky
            if t["rect"]:
                x0, y0, w, h, _ = t["rect"]
                x1, y1 = x0 + w, y0 + h
            elif t.get("fine"):
                ys, xs = np.nonzero(t["fine"][2])
                x0, y0 = t["fine"][0] + xs.min(), t["fine"][1] + ys.min()
                x1, y1 = x0 + np.ptp(xs) + 1, y0 + np.ptp(ys) + 1
            else:
                ys, xs = np.nonzero(t["lab"] == t["whole"]) if "whole" in t else np.nonzero(t["b"])
                fx, fy = (1, 1) if "whole" in t else (kx, ky)
                x0, y0, x1, y1 = xs.min() * fx, ys.min() * fy, (xs.max() + 1) * fx, (ys.max() + 1) * fy
            x0, y0, x1, y1 = x0 - MARGIN, y0 - MARGIN, x1 + MARGIN, y1 + MARGIN
        x0, y0, x1, y1 = (int(round(v)) for v in (x0, y0, x1, y1))         # may stick out of the screen: the air has to be there
        w, h = x1 - x0, y1 - y0
        a = cv2.warpAffine(m, np.float32([[1 / kx, 0, (x0 - ox + .5) / kx - .5], [0, 1 / ky, (y0 - oy + .5) / ky - .5]]), (w, h),
                           flags=cv2.INTER_CUBIC | cv2.WARP_INVERSE_MAP, borderMode=cv2.BORDER_REPLICATE)
        hard = (cv2.GaussianBlur(a, (0, 0), max(.6, kx * .45), sigmaY=max(.6, ky * .45)) > 0).astype(np.uint8)
        yy, xx = np.mgrid[y0:y1, x0:x1]
        hard[(yy < 0) | (yy >= s.H) | (xx < 0) | (xx >= s.W)] = 0
        n, lab, st, _ = cv2.connectedComponentsWithStats(hard, connectivity=8)
        if n > 2:
            hard = np.isin(lab, [j for j in range(1, n) if st[j, 4] > .12 * st[1:, 4].max()]).astype(np.uint8)
        holes = cv2.connectedComponentsWithStats(1 - hard, connectivity=4)  # pinholes are the model's doubts, not the thing's
        for j in range(1, holes[0]):
            if holes[2][j, 4] < .004 * hard.sum() and "whole" not in t:
                hard[holes[1] == j] = 1
        if t["rect"]:
            hard = (s.exact(t, x0, y0, w, h) > 0).astype(np.uint8)
        elif t.get("fine"):
            hard = cv2.warpAffine(t["fine"][2], np.float32([[1, 0, x0 - t["fine"][0]], [0, 1, y0 - t["fine"][1]]]), (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP)
        elif "whole" in t:                                    # all of it, also what the windows were hiding
            hard = cv2.warpAffine((t["lab"] == t["whole"]).astype(np.uint8), np.float32([[1, 0, x0], [0, 1, y0]]), (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP)
        inside, missing = [], False
        for j, o in enumerate(s.things):
            if o is t or "box" not in o or (o["b"] & t["b"]).sum() < .8 * o["n"]:
                continue
            inside.append(j)
            if o.get("gone") and o["n"] < .9 * t["n"] and not o.get("buried"):        # it was taken before: it cannot come out twice
                m2 = cv2.warpAffine(o["m"], np.float32([[LW / s.W, 0, (x0 + .5) * LW / s.W - .5], [0, LH / s.H, (y0 + .5) * LH / s.H - .5]]), (w, h),
                                    flags=cv2.INTER_CUBIC | cv2.WARP_INVERSE_MAP, borderMode=cv2.BORDER_REPLICATE) if not o["rect"] else s.exact(o, x0, y0, w, h)
                hard[m2 > 0] = 0
                missing = True
        din, dout = cv2.distanceTransform(hard, cv2.DIST_L2, 5), cv2.distanceTransform(1 - hard, cv2.DIST_L2, 5)
        sd = cv2.GaussianBlur(np.where(hard > 0, din - .5, .5 - dout).astype(np.float32), (0, 0), 1.0)
        if t["rect"] and not missing:
            sd = s.exact(t, x0, y0, w, h)
        if "whole" in t:
            sd -= 1.3                                         # the last pixel of a drawing is half background
        pic = cv2.warpAffine(src, np.float32([[1, 0, x0], [0, 1, y0]]), (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP, borderMode=cv2.BORDER_REPLICATE)
        alpha = np.clip(sd + (.5 if t["rect"] else 1.0), 0, 1)
        cv2.imwrite(stem + ".png", np.dstack([pic, (alpha * 255 + .5).astype(np.uint8)]), [cv2.IMWRITE_PNG_COMPRESSION, 0])      # it lives in memory for a moment: speed, not size
        hid = np.zeros_like(sd)                               # behind a window: it stays there until it rolls up
        if "whole" in t:
            hid = cv2.GaussianBlur(cv2.warpAffine(t["tuck"].astype(np.float32) / 255, np.float32([[1, 0, x0], [0, 1, y0]]), (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP), (0, 0), .7)
        if on is not None:
            hid = np.maximum(hid, cv2.GaussianBlur(cv2.warpAffine(on, np.float32([[1, 0, x0], [0, 1, y0]]), (w, h), flags=cv2.INTER_NEAREST | cv2.WARP_INVERSE_MAP).astype(np.float32) / 255, (0, 0), .7))
        px = np.dstack([np.clip(.5 + sd / (2 * RANGE), 0, 1), hid, alpha])
        Path(stem + ".ppm").write_bytes(b"P6 %d %d 255\n" % (w, h) + (px * 255 + .5).astype(np.uint8).tobytes())
        say(ev="cut", ask=stem, id=i, stem=stem, x=x0, y=y0, w=w, h=h, near=near, inside=inside, addr=t.get("addr", ""), grid=s.coarse((alpha * 255).astype(np.uint8)),
            moves=bool(t.get("living")))                      # …and the one that comes in a moment will be a film


def stand_aside(last=False):
    """This thread and the ones it starts: half of the cores, whole ones, and after whoever else wants them: the rest is for what
    is being drawn. last: only what nobody at all wants. That is for the process of the big model: here, a thread that is put off
    with the interpreter in its hand puts off the one that answers as well."""
    try:
        cores = {}
        for c in os.sched_getaffinity(0):
            cores.setdefault(Path(f"/sys/devices/system/cpu/cpu{c}/topology/thread_siblings_list").read_text(), set()).add(c)
        mine = sorted(cores.values(), key=min)[len(cores) // 2:]
        os.sched_setaffinity(0, set().union(*mine))
    except OSError:
        pass
    if last:
        try:
            return os.sched_setscheduler(0, os.SCHED_IDLE, os.sched_param(0))
        except (OSError, AttributeError):
            pass
    os.nice(10)


def encode():
    """The process of the big model: a small picture in, what the decoder has to know about it out."""
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)             # it ends with whoever started it, and has nothing to say about it
    stand_aside(last=True)
    try:
        big = session("encoder.onnx", 3, True)
    except Exception as e:
        sys.exit(f"{type(e).__name__}: {e}")
    into, out, n = sys.stdin.buffer, sys.stdout.buffer, 1024 * 576 * 3
    out.write(b"1"); out.flush()
    while len(a := into.read(n)) == n:                        # until there is nobody on the other side
        a = np.frombuffer(a, np.uint8).reshape(576, 1024, 3).astype(np.float32)
        out.write(big.run(None, {"input_image": a})[0][:, :, :36].tobytes()); out.flush()


def main():
    RUN.mkdir(mode=0o700, exist_ok=True)
    eye, jobs, pruned = Eye(), [], []

    def tidy(stems):                                          # RUN is memory: keep only the cuts somebody still has
        used = {*(Path(f).name for f in stems), *(Path(f["stem"]).name for f in list(eye.films.values()) if f and "stem" in f)}      # (and the films it knows)
        for f in [*RUN.glob("st-*"), *RUN.glob("film-*")]:
            if f.stem.removesuffix("-all") not in used:
                f.unlink(missing_ok=True)
        if not pruned:
            pruned.append(True); go(eye.prune, stems)

    def leave(*_):                                            # nothing that is under way is worth finishing. The cuts stay: they may be on the screen, and that only the shell knows
        for f in [*RUN.glob("shot-*"), *RUN.glob("thing-*"), *RUN.glob("back-*")]:
            shutil.rmtree(f, True) if f.is_dir() else f.unlink(missing_ok=True)
        os._exit(0)
    signal.signal(signal.SIGTERM, leave)

    def safe(f, *a):                                          # a mistake must not take the eye down
        try:
            f(*a)
        except Exception as e:
            say(ev="error", what=f"{type(e).__name__}: {e}", on=f.__name__)

    def go(f, *a):                                            # what may take long has a thread of its own
        jobs[:] = [j for j in jobs if j.is_alive()]
        jobs.append(threading.Thread(target=safe, args=(f, *a), daemon=True)); jobs[-1].start()

    does = {
        "look": lambda *a: go(eye.look, *a), "rest": eye.rest, "at": eye.at, "size": eye.size,
        "take": eye.take, "near": lambda *a: go(eye.take, *a, True), "gone": eye.leave, "back": lambda n: go(eye.mend, n),
        "hold": eye.free.clear, "free": eye.free.set, "touch": eye.touch,
        "save": lambda *a: go(eye.save, *a), "forget": eye.forget, "pin": lambda *a: go(eye.pin, *a), "tidy": lambda *a: tidy(*a),
        "wait": lambda: [j.join() for j in jobs],             # for tests: finish what is under way
    }

    def hear(line):
        what, *a = json.loads(line)
        does[what](*a)
    for line in sys.stdin:
        if line.strip():
            safe(hear, line)
    leave()                                                   # the shell is gone


if __name__ == "__main__":
    encode() if sys.argv[1:] == ["encode"] else main()
