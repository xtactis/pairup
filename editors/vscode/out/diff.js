"use strict";
// Line diffs: the typer's minimal edit ops and unified diffs for change reports.
// Offsets are JS string (UTF-16) offsets, which is what VS Code positions use.
Object.defineProperty(exports, "__esModule", { value: true });
exports.diffOps = diffOps;
exports.applyOps = applyOps;
exports.unified = unified;
function lines(s) {
    const out = s.split('\n');
    return out;
}
/** Line-level hunks turning a into b (common prefix/suffix trimmed, LCS in between). */
function hunks(a, b) {
    let p = 0;
    while (p < a.length && p < b.length && a[p] === b[p])
        p++;
    let s = 0;
    while (s < a.length - p && s < b.length - p && a[a.length - 1 - s] === b[b.length - 1 - s])
        s++;
    const A = a.slice(p, a.length - s), B = b.slice(p, b.length - s);
    if (A.length === 0 && B.length === 0)
        return [];
    if (A.length === 0 || B.length === 0 || A.length * B.length > 4_000_000) {
        return [{ a: p, na: A.length, b: p, nb: B.length }];
    }
    // LCS table, then walk it into hunks
    const n = A.length, m = B.length;
    const T = new Uint32Array((n + 1) * (m + 1));
    for (let i = n - 1; i >= 0; i--) {
        for (let j = m - 1; j >= 0; j--) {
            T[i * (m + 1) + j] = A[i] === B[j] ? T[(i + 1) * (m + 1) + j + 1] + 1
                : Math.max(T[(i + 1) * (m + 1) + j], T[i * (m + 1) + j + 1]);
        }
    }
    const out = [];
    let i = 0, j = 0, cur = null;
    const flush = () => { if (cur) {
        out.push(cur);
        cur = null;
    } };
    while (i < n || j < m) {
        if (i < n && j < m && A[i] === B[j]) {
            flush();
            i++;
            j++;
            continue;
        }
        if (!cur)
            cur = { a: p + i, na: 0, b: p + j, nb: 0 };
        if (j < m && (i === n || T[i * (m + 1) + j + 1] >= T[(i + 1) * (m + 1) + j])) {
            cur.nb++;
            j++;
        }
        else {
            cur.na++;
            i++;
        }
    }
    flush();
    return out;
}
function lineStarts(s) {
    const t = [0];
    for (let i = 0; i < s.length; i++)
        if (s.charCodeAt(i) === 10)
            t.push(i + 1);
    return t;
}
const isLow = (c) => c >= 0xdc00 && c <= 0xdfff; // second half of a surrogate pair
/** Minimal ops turning `old` into `new`, ascending, offsets into `old`. */
function diffOps(oldS, newS) {
    if (oldS === newS)
        return [];
    const oe = oldS + '\n', ne = newS + '\n';
    const lo = lineStarts(oe), ln = lineStarts(ne);
    const ops = [];
    for (const h of hunks(lines(oldS), lines(newS))) {
        const a0 = lo[h.a], a1 = lo[h.a + h.na], b0 = ln[h.b], b1 = ln[h.b + h.nb];
        const del = oe.slice(a0, a1), ins = ne.slice(b0, b1);
        let p = 0;
        const maxp = Math.min(del.length, ins.length);
        while (p < maxp && del.charCodeAt(p) === ins.charCodeAt(p))
            p++;
        while (p > 0 && (isLow(del.charCodeAt(p)) || isLow(ins.charCodeAt(p))))
            p--;
        let s = 0;
        const maxs = Math.min(del.length, ins.length) - p;
        while (s < maxs && del.charCodeAt(del.length - 1 - s) === ins.charCodeAt(ins.length - 1 - s))
            s++;
        while (s > 0 && (isLow(del.charCodeAt(del.length - s)) || isLow(ins.charCodeAt(ins.length - s))))
            s--;
        const op = { off: a0 + p, del: del.slice(p, del.length - s), ins: ins.slice(p, ins.length - s) };
        // an op reaching the synthetic trailing "\n" is rotated one char left
        if (op.off + op.del.length > oldS.length && op.off > 0) {
            op.off -= 1;
            if (op.del.length)
                op.del = '\n' + op.del.slice(0, -1);
            if (op.ins.length)
                op.ins = '\n' + op.ins.slice(0, -1);
        }
        if (op.del.length || op.ins.length)
            ops.push(op);
    }
    return ops;
}
function applyOps(text, ops) {
    let shift = 0;
    for (const op of ops) {
        const o = op.off + shift;
        text = text.slice(0, o) + op.ins + text.slice(o + op.del.length);
        shift += op.ins.length - op.del.length;
    }
    return text;
}
/** A unified diff (no file headers), 3 lines of context. */
function unified(oldS, newS, ctx = 3) {
    const a = lines(oldS), b = lines(newS);
    const hs = hunks(a, b);
    if (hs.length === 0)
        return '';
    // group hunks whose context overlaps
    const groups = [];
    for (const h of hs) {
        const g = groups[groups.length - 1];
        if (g && h.a - (g[g.length - 1].a + g[g.length - 1].na) <= 2 * ctx)
            g.push(h);
        else
            groups.push([h]);
    }
    const out = [];
    for (const g of groups) {
        const first = g[0], last = g[g.length - 1];
        const as = Math.max(0, first.a - ctx), ae = Math.min(a.length, last.a + last.na + ctx);
        const bs = Math.max(0, first.b - ctx), be = Math.min(b.length, last.b + last.nb + ctx);
        out.push(`@@ -${as + 1},${ae - as} +${bs + 1},${be - bs} @@`);
        let ai = as;
        for (const h of g) {
            for (; ai < h.a; ai++)
                out.push(' ' + a[ai]);
            for (let k = 0; k < h.na; k++)
                out.push('-' + a[h.a + k]);
            for (let k = 0; k < h.nb; k++)
                out.push('+' + b[h.b + k]);
            ai = h.a + h.na;
        }
        for (; ai < ae; ai++)
            out.push(' ' + a[ai]);
    }
    return out.join('\n') + '\n';
}
