// PeelCards.js — a sticker and what is stuck on it, as numbers: where each part
// goes, and how much room it all takes.
//
// A card is { out, parts }: `out`, the size it had on the screen; and each part
// { stem, w, h, k, gx, gy, on, ox, oy, da, ds, … }: its picture and its size, the
// point it is held by, and which of the others it is on (-1: none), where on it,
// turned and scaled how much with respect to it. `k`: px of the picture per px of
// its own, i.e. the scale of the screen it came from.
.pragma library

function air(p) { return 36 / (p.k || 1) }       // that much is left round each cut
function range(p) { return 28 / (p.k || 1) }     // and that is as far as its map knows

// Where the point each part is held by is, from the middle of the first one; its turn, its size.
function poses(parts) {
    const r = []
    parts.forEach(p => {
        if (p.on < 0) {
            r.push({ x: p.gx - p.w / 2, y: p.gy - p.h / 2, a: 0, s: 1 })
            return
        }
        const b = r[p.on], q = parts[p.on]
        const c = Math.cos(b.a), s = Math.sin(b.a)
        const dx = (p.ox - q.gx) * b.s, dy = (p.oy - q.gy) * b.s
        r.push({ x: b.x + dx * c - dy * s, y: b.y + dx * s + dy * c, a: b.a + p.da, s: b.s * p.ds })
    })
    return r
}

// The middle of a part, seen the same way.
function middle(p, o) {
    const c = Math.cos(o.a) * o.s, s = Math.sin(o.a) * o.s
    const dx = p.w / 2 - p.gx, dy = p.h / 2 - p.gy
    return { x: o.x + dx * c - dy * s, y: o.y + dx * s + dy * c, a: o.a, s: o.s }
}

function box(parts) {
    let l = 1e9, t = 1e9, r = -1e9, b = -1e9
    poses(parts).forEach((o, i) => {
        const p = parts[i], a = air(p), c = Math.cos(o.a) * o.s, s = Math.sin(o.a) * o.s
        for (const X of [a, p.w - a]) for (const Y of [a, p.h - a]) {
            const x = o.x + (X - p.gx) * c - (Y - p.gy) * s
            const y = o.y + (X - p.gx) * s + (Y - p.gy) * c
            l = Math.min(l, x); r = Math.max(r, x); t = Math.min(t, y); b = Math.max(b, y)
        }
    })
    return { x: l, y: t, w: r - l, h: b - t }
}

// How much smaller it has to be to go in a room that big.
function fit(b, w, h) { return Math.min(w / b.w, h / b.h) }

// The card of a sticker that is on the screen. `all`: it, and then whatever is on it, from the bottom up.
function of(all) {
    return { out: all[0].zoom, parts: all.map(it => {
        const m = it.fine ? it.finer : it.modelData
        return {
            stem: it.stem, w: it.w, h: it.h, k: it.k, gx: it.gx, gy: it.gy,
            on: it.on ? all.indexOf(it.on) : -1, ox: it.ox, oy: it.oy,
            da: it.on ? it.ang - it.oa : 0, ds: it.on ? it.zoom * it.shrink / it.oz : 1,
            grid: m.grid, cls: it.cls, addr: it.modelData.addr || "", was: it.modelData.was || "", back: it.modelData.back || "",
            film: m.film || "", first: it.frame, cols: m.cols || 1, rows: m.rows || 1, gap: m.gap || 0
        }
    }) }
}

// Is there anything of a cut at that point of it (in its own px), or only the air round it?
// `grid`: 24 rows of 24 bits, from the eye.
function solid(grid, x, y, w, h) {
    if (x < 0 || y < 0 || x >= w || y >= h) return false
    return !grid || ((parseInt(grid[Math.floor(y / h * 24)], 16) >> (23 - Math.floor(x / w * 24))) & 1) === 1
}

// The same for the compositor, that only knows rectangles lying straight on the screen: n rows and then n columns of it
// once turned, each as long as it is there. What both have is little more than the cut, and all of it is in there.
// From its middle, in its own px: [[x, y, w, h], …].
function slabs(grid, w, h, turn, n) {
    const c = Math.cos(turn), s = Math.sin(turn), C = Math.abs(c), S = Math.abs(s)
    const W = w * C + h * S, H = w * S + h * C, u = W / 48, v = H / 48         // of all of it, and half of one of its cells
    const rows = Array.from({ length: n }, () => [1e9, -1e9]), cols = rows.map(q => q.slice())
    const reach = (list, at, by, all, lo, hi) => {
        const last = Math.min(n - 1, Math.floor(((at + by) / all + 0.5) * n - 1e-6))
        for (let k = Math.max(0, Math.floor(((at - by) / all + 0.5) * n + 1e-6)); k <= last; k++) {
            list[k][0] = Math.min(list[k][0], lo); list[k][1] = Math.max(list[k][1], hi)
        }
    }
    for (let j = 0; j < 24; j++) {
        const row = grid ? parseInt(grid[j], 16) : 0xffffff
        for (let i = 0; i < 24; i++) {
            if (!(row >> (23 - i) & 1)) continue
            const X = (i - 11.5) * w / 24, Y = (j - 11.5) * h / 24, x = X * c - Y * s, y = X * s + Y * c
            reach(rows, y, v, H, x - u, x + u)
            reach(cols, x, u, W, y - v, y + v)
        }
    }
    const none = q => q[1] < q[0]
    return rows.map((q, k) => none(q) ? [0, 0, 0, 0] : [q[0], (k / n - 0.5) * H, q[1] - q[0], H / n])
        .concat(cols.map((q, k) => none(q) ? [0, 0, 0, 0] : [(k / n - 0.5) * W, q[0], W / n, q[1] - q[0]]))
}
