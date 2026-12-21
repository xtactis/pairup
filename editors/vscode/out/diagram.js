"use strict";
// Box-and-arrow diagrams for tour mode, drawn as text (a port of lua/pairup/diagram.lua).
// Layout: cycle breaking, longest-path ranks, dummy nodes for long edges, barycenter
// ordering, then box drawing; back edges go up a column on the right.
Object.defineProperty(exports, "__esModule", { value: true });
exports.render = render;
const U = 1, D = 2, L = 4, R = 8;
const GLYPH = {
    0: ' ', 1: '│', 2: '│', 3: '│', 4: '─', 8: '─', 12: '─',
    5: '╯', 9: '╰', 6: '╮', 10: '╭', 7: '┤', 11: '├', 13: '┴', 14: '┬', 15: '┼',
};
const GAP = 4, MAXW = 26;
const chars = (s) => Array.from(s);
const len = (s) => Array.from(s).length;
function wrap(text, width) {
    const out = [];
    for (const para of text.split('\n')) {
        let cur = '';
        for (const word of para.split(/\s+/).filter(Boolean)) {
            if (cur === '')
                cur = word;
            else if (len(cur) + 1 + len(word) <= width)
                cur += ' ' + word;
            else {
                out.push(cur);
                cur = word;
            }
        }
        out.push(cur);
    }
    return out;
}
function render(spec) {
    const nodes = [], byid = new Map();
    for (const n of spec.nodes || []) {
        if (!n || n.id === undefined || byid.has(String(n.id)))
            continue;
        const node = { id: String(n.id), label: String(n.label ?? n.id), detail: n.detail, out: [], inn: [] };
        nodes.push(node);
        byid.set(node.id, node);
    }
    if (nodes.length === 0)
        return 'the diagram has no nodes';
    const edges = [];
    for (const e of spec.edges || []) {
        const a = byid.get(String(e.from)), b = byid.get(String(e.to));
        if (!a || !b)
            return `edge ${e.from} -> ${e.to} refers to an unknown node`;
        edges.push({ from: a, to: b, label: e.label });
    }
    // 1. break cycles
    const state = new Map();
    const dfs = (n) => {
        state.set(n, 'open');
        for (const e of edges) {
            if (e.from !== n)
                continue;
            if (e.to === n || state.get(e.to) === 'open')
                e.back = true;
            else if (!state.has(e.to))
                dfs(e.to);
        }
        state.set(n, 'done');
    };
    for (const n of nodes)
        if (!state.has(n))
            dfs(n);
    // 2. ranks: longest path
    for (const n of nodes)
        n.rank = 0;
    for (let k = 0; k < nodes.length; k++) {
        let changed = false;
        for (const e of edges)
            if (!e.back && e.to.rank < e.from.rank + 1) {
                e.to.rank = e.from.rank + 1;
                changed = true;
            }
        if (!changed)
            break;
    }
    let nranks = 0;
    for (const n of nodes)
        nranks = Math.max(nranks, n.rank + 1);
    // 3. boxes
    for (const n of nodes) {
        n.text = wrap(n.label, MAXW);
        if (n.detail) {
            n.dimFrom = n.text.length + 1;
            n.text.push(...wrap(n.detail, MAXW));
        }
        n.w = Math.max(...n.text.map(len)) + 4;
        n.h = n.text.length + 2;
    }
    // 4. dummy nodes for long edges
    const ranks = [];
    for (let r = 0; r < nranks; r++)
        ranks[r] = [];
    for (const n of nodes)
        ranks[n.rank].push(n);
    const segs = [];
    for (const e of edges) {
        if (e.back)
            continue;
        const chain = [];
        e.chain = chain;
        let prev = e.from;
        for (let r = e.from.rank + 1; r <= e.to.rank - 1; r++) {
            const d = { dummy: true, rank: r, w: 1, h: 0, out: [], inn: [], text: [] };
            ranks[r].push(d);
            chain.push({ from: prev, to: d });
            segs.push(chain[chain.length - 1]);
            prev = d;
        }
        chain.push({ from: prev, to: e.to, label: e.label });
        segs.push(chain[chain.length - 1]);
    }
    for (const s of segs) {
        s.from.out.push(s.to);
        s.to.inn.push(s.from);
    }
    // 5. barycenter ordering
    const index = (r) => ranks[r].forEach((n, i) => { n.pos = i + 1; });
    for (let r = 0; r < nranks; r++)
        index(r);
    const bary = (n, nb) => nb.length === 0 ? n.pos : nb.reduce((s, m) => s + m.pos, 0) / nb.length;
    const sortRank = (r) => ranks[r].sort((a, b) => a.key !== b.key ? a.key - b.key : a.pos - b.pos);
    for (let k = 0; k < 6; k++) {
        for (let r = 1; r < nranks; r++) {
            for (const n of ranks[r])
                n.key = bary(n, n.inn);
            sortRank(r);
            index(r);
        }
        for (let r = nranks - 2; r >= 0; r--) {
            for (const n of ranks[r])
                n.key = bary(n, n.out);
            sortRank(r);
            index(r);
        }
    }
    // 6. x positions
    const cx = (n) => n.x + Math.floor(n.w / 2);
    for (let r = 0; r < nranks; r++) {
        let x = 0;
        for (const n of ranks[r]) {
            n.x = x;
            x += n.w + GAP;
        }
    }
    const place = (r, nbrOf) => {
        let prevEnd = null;
        for (const n of ranks[r]) {
            const nb = nbrOf(n);
            let want = n.x;
            if (nb.length)
                want = Math.floor(nb.reduce((s, m) => s + cx(m), 0) / nb.length + 0.5) - Math.floor(n.w / 2);
            if (prevEnd !== null)
                want = Math.max(want, prevEnd + GAP);
            n.x = want;
            prevEnd = n.x + n.w;
        }
    };
    for (let k = 0; k < 8; k++) {
        for (let r = 1; r < nranks; r++)
            place(r, (n) => n.inn);
        for (let r = nranks - 2; r >= 0; r--)
            place(r, (n) => n.out);
    }
    let minx = Infinity, width = 0;
    for (const rk of ranks)
        for (const n of rk)
            minx = Math.min(minx, n.x);
    for (const rk of ranks)
        for (const n of rk) {
            n.x -= minx;
            width = Math.max(width, n.x + n.w);
        }
    // 7. channels between ranks
    const back = edges.filter((e) => e.back);
    const chan = {};
    for (let k = -1; k < nranks; k++)
        chan[k] = { buses: new Map(), n: 0, top: 0, bus0: 0, arrow: 0 };
    const bus = (k, key) => {
        const c = chan[k];
        if (!c.buses.has(key)) {
            c.n++;
            c.buses.set(key, c.n);
        }
        return c.buses.get(key);
    };
    for (const s of segs)
        if (cx(s.from) !== cx(s.to))
            s.bus = bus(s.from.rank, s.from);
    back.forEach((e, i) => {
        e.col = width + 1 + 2 * i;
        e.busOut = bus(e.from.rank, 'out' + i);
        e.busIn = bus(e.to.rank - 1, 'in' + i);
    });
    if (back.length)
        width += 2 * back.length;
    let row = 0;
    const band = [], rankH = [];
    for (let k = -1; k < nranks; k++) {
        if (k >= 0) {
            band[k] = row;
            rankH[k] = Math.max(0, ...ranks[k].map((n) => n.h));
            row += rankH[k];
        }
        const c = chan[k];
        let stem = k >= 0 ? 1 : 0, arrow = k < nranks - 1 ? 1 : 0;
        if (k === -1 && c.n === 0)
            arrow = 0;
        if (k === nranks - 1 && c.n === 0)
            stem = 0;
        c.top = row;
        c.bus0 = row + stem - 1;
        c.arrow = row + stem + c.n;
        row += stem + c.n + arrow;
    }
    const height = row;
    // 8. draw
    const cells = [], mask = [], fixed = [];
    for (let r = 0; r < height; r++) {
        cells[r] = new Array(width).fill(' ');
        mask[r] = new Array(width).fill(0);
        fixed[r] = new Array(width).fill(false);
    }
    const put = (r, c, ch) => { if (cells[r] && c >= 0 && c < width) {
        cells[r][c] = ch;
        fixed[r][c] = true;
    } };
    const bits = (r, c, b) => { if (mask[r] && c >= 0 && c < width)
        mask[r][c] |= b; };
    const vline = (c, r1, r2) => {
        if (r1 > r2)
            [r1, r2] = [r2, r1];
        for (let r = r1; r <= r2; r++)
            bits(r, c, (r > r1 ? U : 0) | (r < r2 ? D : 0));
        if (r1 === r2)
            bits(r1, c, U | D);
    };
    const hline = (r, c1, c2) => {
        if (c1 > c2)
            [c1, c2] = [c2, c1];
        for (let c = c1; c <= c2; c++)
            bits(r, c, (c > c1 ? L : 0) | (c < c2 ? R : 0));
    };
    const boxes = {};
    for (const n of nodes) {
        const top = band[n.rank], left = n.x;
        n.top = top;
        n.bottom = top + n.h - 1;
        boxes[n.id] = { r: top, c: left, w: n.w, h: n.h, dimFrom: n.dimFrom, lines: n.text };
        put(top, left, '╭');
        put(top, left + n.w - 1, '╮');
        put(n.bottom, left, '╰');
        put(n.bottom, left + n.w - 1, '╯');
        for (let c = left + 1; c <= left + n.w - 2; c++) {
            put(top, c, '─');
            put(n.bottom, c, '─');
        }
        n.text.forEach((l, i) => {
            const r = top + i + 1;
            put(r, left, '│');
            put(r, left + n.w - 1, '│');
            for (let c = left + 1; c <= left + n.w - 2; c++)
                put(r, c, ' ');
            chars(l).forEach((ch, j) => put(r, left + 2 + j, ch));
        });
    }
    for (let k = 0; k < nranks; k++)
        for (const n of ranks[k])
            if (n.dummy)
                vline(n.x, band[k], band[k] + rankH[k] - 1);
    const labels = [];
    const exitRow = (n) => n.dummy ? band[n.rank] + rankH[n.rank] - 1 : n.bottom;
    for (const s of segs) {
        const c = chan[s.from.rank];
        const x1 = cx(s.from), x2 = cx(s.to);
        if (!s.from.dummy)
            put(s.from.bottom, x1, '┬');
        const r0 = exitRow(s.from) + (s.from.dummy ? 0 : 1);
        const target = s.to.dummy ? band[s.to.rank] : c.arrow;
        if (s.bus) {
            const br = c.bus0 + s.bus;
            vline(x1, r0, br);
            hline(br, x1, x2);
            vline(x2, br, target);
        }
        else
            vline(x1, r0, target);
        if (!s.to.dummy) {
            put(c.arrow, x2, '▼');
            if (s.label)
                labels.push({ r: c.arrow, x: x2, text: s.label });
        }
    }
    for (const e of back) {
        const co = chan[e.from.rank], ci = chan[e.to.rank - 1];
        let x1 = cx(e.from), x2 = cx(e.to);
        if (x1 + 1 < e.from.x + e.from.w - 1)
            x1++;
        if (e.to.inn.length > 0 && x2 + 1 < e.to.x + e.to.w - 1)
            x2++;
        put(e.from.bottom, x1, '┬');
        const bo = co.bus0 + e.busOut, bi = ci.bus0 + e.busIn;
        vline(x1, e.from.bottom + 1, bo);
        hline(bo, x1, e.col);
        vline(e.col, bi, bo);
        hline(bi, x2, e.col);
        vline(x2, bi, ci.arrow);
        put(ci.arrow, x2, '▼');
        if (e.label)
            labels.push({ r: ci.arrow, x: x2, text: e.label });
    }
    for (let r = 0; r < height; r++)
        for (let c = 0; c < width; c++) {
            if (!fixed[r][c] && mask[r][c] !== 0)
                cells[r][c] = GLYPH[mask[r][c]];
        }
    // an edge label goes right of its arrow, else left of it, else as much as fits on the right
    const free = (r, c1, n) => {
        for (let c = c1; c < c1 + n; c++)
            if (c < 0 || c >= width || cells[r][c] !== ' ')
                return false;
        return true;
    };
    for (const l of labels) {
        const cs = chars(l.text);
        let c = free(l.r, l.x + 2, cs.length) ? l.x + 2 : free(l.r, l.x - 1 - cs.length, cs.length) ? l.x - 1 - cs.length : l.x + 2;
        for (const ch of cs) {
            if (c >= width || cells[l.r][c] !== ' ')
                break;
            cells[l.r][c++] = ch;
        }
    }
    // the same routes as polylines, for drawing (VS Code renders them as SVG)
    const geo = [];
    const m = (x, y) => [x + 0.5, y + 0.5];
    for (const e of edges) {
        if (e.back)
            continue;
        const pts = [m(cx(e.from), e.from.bottom)];
        for (const s of e.chain) {
            const c = chan[s.from.rank];
            if (s.bus) {
                const br = c.bus0 + s.bus;
                pts.push(m(cx(s.from), br), m(cx(s.to), br));
            }
            pts.push(s.to.dummy ? m(cx(s.to), band[s.to.rank] + rankH[s.to.rank] - 1) : m(cx(s.to), s.to.top));
        }
        geo.push({ from: e.from.id, to: e.to.id, pts, label: e.label, back: false });
    }
    for (const e of back) {
        const co = chan[e.from.rank], ci = chan[e.to.rank - 1];
        let x1 = cx(e.from), x2 = cx(e.to);
        if (x1 + 1 < e.from.x + e.from.w - 1)
            x1++;
        if (e.to.inn.length > 0 && x2 + 1 < e.to.x + e.to.w - 1)
            x2++;
        const bo = co.bus0 + e.busOut, bi = ci.bus0 + e.busIn;
        geo.push({
            from: e.from.id, to: e.to.id, label: e.label, back: true,
            pts: [m(x1, e.from.bottom), m(x1, bo), m(e.col, bo), m(e.col, bi), m(x2, bi), m(x2, e.to.top)],
        });
    }
    return { cells, boxes, edges: geo, width, height };
}
