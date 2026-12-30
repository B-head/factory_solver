"""Efficient (Pareto) vertex plans of a problem, and which of them the marker sweep reached.

usage: python3 -I tests/research/marker_variety_pareto.py <sweep.json> <out.json>

<sweep.json> is a file written by tests/research/probe_marker_variety.lua. Needs numpy, scipy
(HiGHS) and pycddlib 3 (`cdd.gmp`; on Debian `apt-get install libcdd-dev libgmp-dev` first).
Record: docs/research/marker-variety.md.

The feasible set is the plain build of the shipped LP (every import and surplus hatch open) with
the targets met exactly.  Its vertices are enumerated exactly (cdd, rationals).  A vertex is
"useful" under a set of axes when no feasible plan is at most as large on every axis and smaller
on one (LP test, HiGHS).
"""
import json, sys, time, itertools
from fractions import Fraction
import numpy as np
from scipy.optimize import linprog
import cdd.gmp as cdd

DEN = 10 ** 7
MATCH_TOL = 2e-3


def frac(v):
    return Fraction(v).limit_denominator(DEN)


class LP:
    def __init__(self, rec):
        prim = rec["lp"]["primals"]
        self.mbase = rec.get("mbase", {})
        self.keys = sorted(k for k, v in prim.items() if v["kind"] not in ("elastic", "headroom"))
        self.kind = {k: prim[k]["kind"] for k in self.keys}
        self.mat = {k: prim[k].get("mat") for k in self.keys}
        self.rows = sorted(rec["lp"]["duals"])
        ri = {r: i for i, r in enumerate(self.rows)}
        self.col = {k: j for j, k in enumerate(self.keys)}
        n, m = len(self.keys), len(self.rows)
        self.A = [[Fraction(0)] * n for _ in range(m)]
        for k in self.keys:
            for r, c in prim[k]["t"].items():
                self.A[ri[r]][self.col[k]] = frac(c)
        self.b = [frac(rec["lp"]["duals"][r]) for r in self.rows]
        self.Af = np.array([[float(v) for v in row] for row in self.A])
        self.bf = np.array([float(v) for v in self.b])
        self.n, self.m = n, m
        self.recipes = [j for j, k in enumerate(self.keys) if self.kind[k] == "recipe"]
        self.bridges = [j for j, k in enumerate(self.keys) if self.kind[k] == "bridge"]

    def base(self, k):
        return self.mbase.get(self.mat[k], self.mat[k])

    def axes(self, variant):
        """Objective rows (n-vectors), each a sum of non-negative variables."""
        rows, names = [], []

        def group(kind, per_material, name):
            cols = [j for j, k in enumerate(self.keys) if self.kind[k] == kind]
            if per_material:
                by = {}
                for j in cols:
                    by.setdefault(self.base(self.keys[j]), []).append(j)
                for b in sorted(by):
                    v = np.zeros(self.n); v[by[b]] = 1; rows.append(v); names.append(name + ":" + b)
            elif cols:
                v = np.zeros(self.n); v[cols] = 1; rows.append(v); names.append(name)

        fine = variant in ("fine", "mid")
        if variant in ("fine", "c4"):
            group("initial_source", fine, "raw")
        group("shortage_source", fine, "import")
        group("surplus_sink", fine, "surplus")
        v = np.zeros(self.n); v[self.recipes] = 1
        if variant == "mid":
            # machines and raw input on the solver's own exchange rate: a machine is 2^-6, a raw slot unit 2^-10
            v = v * 2.0 ** -6
            for j, k in enumerate(self.keys):
                if self.kind[k] == "initial_source":
                    v[j] = 2.0 ** -10
            rows.append(v); names.append("effort")
        else:
            rows.append(v); names.append("machines")
        return np.array(rows), names

    def vertices(self, limit_seconds=None):
        """Exact vertices of {A x = b, x >= 0} as lists of Fractions (full variable space)."""
        n, m = self.n, self.m
        nz_rows = [[i for i in range(m) if self.A[i][j] != 0] for j in range(n)]
        elim = {}  # row -> column solved from it
        for i in range(m):
            singles = [j for j in range(n) if nz_rows[j] == [i]]
            if singles:
                pref = {"final_sink": 0, "initial_source": 1, "surplus_sink": 2, "shortage_source": 3, "slack": 4}
                singles.sort(key=lambda j: (pref.get(self.kind[self.keys[j]], 9), j))
                elim[i] = singles[0]
        gone = set(elim.values())
        keep = [j for j in range(n) if j not in gone]
        pos = {j: p for p, j in enumerate(keep)}
        rows, lin = [], set()
        for i in range(m):
            if i in elim:
                e = elim[i]
                a = self.A[i][e]
                # x_e = (b_i - sum a_ij x_j) / a_ie >= 0
                row = [self.b[i] / a] + [-self.A[i][j] / a for j in keep]
                if all(v >= 0 for v in row):
                    continue  # implied by x >= 0
                rows.append(row)
            else:
                lin.add(len(rows))
                rows.append([self.b[i]] + [-self.A[i][j] for j in keep])
        for p in range(len(keep)):
            row = [Fraction(0)] * (len(keep) + 1); row[p + 1] = Fraction(1); rows.append(row)
        mat = cdd.matrix_from_array(rows, rep_type=cdd.RepType.INEQUALITY, lin_set=lin)
        poly = cdd.polyhedron_from_matrix(mat)
        gens = cdd.copy_generators(poly)
        verts, nrays = [], 0
        for idx, g in enumerate(gens.array):
            if idx in gens.lin_set or g[0] == 0:
                nrays += 1
                continue
            x = [Fraction(0)] * n
            for p, j in enumerate(keep):
                x[j] = g[p + 1] / g[0]
            for i, e in elim.items():
                x[e] = (self.b[i] - sum(self.A[i][j] * x[j] for j in keep if self.A[i][j] != 0)) / self.A[i][e]
            assert all(v >= 0 for v in x)
            verts.append(x)
        return verts, nrays, len(keep)

    def kind_of(self, x):
        run = tuple(sorted(self.keys[j] for j in self.recipes if x[j] > 0))
        imp = tuple(sorted({self.base(self.keys[j]) for j, k in enumerate(self.keys) if self.kind[k] == "shortage_source" and x[j] > 0}))
        sur = tuple(sorted({self.base(self.keys[j]) for j, k in enumerate(self.keys) if self.kind[k] == "surplus_sink" and x[j] > 0}))
        return (run, imp, sur)

    def efficient(self, C, scale, xf):
        """Is the feasible point xf efficient for the axes C?  Returns the largest total gain (scaled)."""
        na = C.shape[0]
        c = np.concatenate([np.zeros(self.n), -1.0 / scale])
        Aeq = np.block([[self.Af, np.zeros((self.m, na))], [C, np.eye(na)]])
        beq = np.concatenate([self.bf, C @ xf])
        res = linprog(c, A_eq=Aeq, b_eq=beq, bounds=(0, None), method="highs")
        if res.status != 0:
            return None
        return -res.fun

    def project(self, plan_x):
        """Complete a plan given by its recipe machines to a point of the polyhedron (least imbalance),
        or None when no point has those recipe rates within tolerance."""
        lo, hi = np.zeros(self.n), np.full(self.n, np.inf)
        top = max([plan_x.get(self.keys[j], 0.0) for j in self.recipes] + [1e-12])
        for j in self.recipes:
            v = max(plan_x.get(self.keys[j], 0.0), 0.0)
            slack = MATCH_TOL * max(v, 1e-6 * top)
            lo[j], hi[j] = max(v - slack, 0), v + slack
        c = np.zeros(self.n)
        for j, k in enumerate(self.keys):
            if self.kind[k] in ("shortage_source", "surplus_sink"):
                c[j] = 1
            elif self.kind[k] == "initial_source":
                c[j] = 1e-3
            elif self.kind[k] == "bridge":
                c[j] = 1e-6
        res = linprog(c, A_eq=self.Af, b_eq=self.bf, bounds=list(zip(lo, hi)), method="highs")
        return res.x if res.status == 0 else None


def main(path, out_path):
    rec = json.load(open(path))
    out = {"id": rec.get("id"), "corpus": rec.get("corpus"), "path": rec.get("path")}
    if rec.get("error"):
        out["error"] = rec["error"]
        json.dump(out, open(out_path, "w")); return
    t0 = time.time()
    lp = LP(rec)
    verts, nrays, dim = lp.vertices()
    out.update(n_vertices=len(verts), n_rays=nrays, dim=dim, n_recipes=len(lp.recipes), seconds_vertices=time.time() - t0,
               purchase_slots=rec["purchase_slots"], surplus_slots=rec["surplus_slots"])
    vf = np.array([[float(v) for v in x] for x in verts]) if verts else np.zeros((0, lp.n))
    kinds, kind_index = [], {}
    vkind = []
    for x in verts:
        k = lp.kind_of(x)
        if k not in kind_index:
            kind_index[k] = len(kinds); kinds.append(k)
        vkind.append(kind_index[k])
    variants = ("fine", "mid", "c4", "c3")
    eff = {v: [False] * len(kinds) for v in variants}
    vert_eff = {v: [] for v in variants}
    axes_n = {}
    for variant in variants:
        C, names = lp.axes(variant)
        axes_n[variant] = len(names)
        vals = vf @ C.T if len(verts) else np.zeros((0, len(names)))
        scale = np.maximum(vals.max(axis=0) if len(verts) else 1.0, 1e-9)
        for i in range(len(verts)):
            gain = lp.efficient(C, scale, vf[i])
            ok = gain is not None and gain <= 1e-7
            vert_eff[variant].append(ok)
            if ok:
                eff[variant][vkind[i]] = True
    out["axes"] = axes_n
    # the plans of the sweep
    np_, ns = len(rec["purchase_slots"]), len(rec["surplus_slots"])
    plans = rec["plans"]
    first_mask, n_masks = {}, {}
    for mask, pi in enumerate(rec["combos"]):
        n_masks[pi] = n_masks.get(pi, 0) + 1
        bits = bin(mask).count("1")
        if pi not in first_mask or bits < first_mask[pi][0]:
            first_mask[pi] = (bits, mask)
    reached = {}  # kind index or ("x", n) -> info
    plan_out = []
    scale_all = {}
    for variant in variants:
        C, _ = lp.axes(variant)
        vals = vf @ C.T if len(verts) else np.zeros((0, C.shape[0]))
        scale_all[variant] = (C, np.maximum(vals.max(axis=0) if len(verts) else 1.0, 1e-9))
    for pi, plan in enumerate(plans, 1):
        info = {"state": plan["state"], "combos": n_masks.get(pi, 0), "min_marks": first_mask[pi][0], "min_mask": first_mask[pi][1]}
        if plan["state"] != "finished":
            info["class"] = "no_plan"; plan_out.append(info); continue
        xf = lp.project(plan["x"])
        if xf is None:
            info["class"] = "target_missed"; plan_out.append(info); continue
        # nearest vertex on the recipe machines
        best, best_d = None, None
        top = max(xf[lp.recipes].max(), 1e-12)
        for i in range(len(verts)):
            d = np.abs(vf[i][lp.recipes] - xf[lp.recipes]).max() / top
            if d <= 2 * MATCH_TOL:
                d2 = d + 1e-3 * np.abs(vf[i] - xf).sum() / (np.abs(xf).sum() + 1e-12)
                if best is None or d2 < best_d:
                    best, best_d = i, d2
        info["machines"] = float(xf[lp.recipes].sum())
        if best is None:
            info["class"] = "not_a_vertex"
            info["efficient"] = {}
            for variant in variants:
                C, scale = scale_all[variant]
                gain = lp.efficient(C, scale, xf)
                info["efficient"][variant] = bool(gain is not None and gain <= 1e-4)
            # which vertices is it a mix of?  (kinds whose running recipes are all running here)
            run = {lp.keys[j] for j in lp.recipes if xf[j] > 1e-6 * top}
            info["running"] = sorted(run)
        else:
            info["class"] = "vertex"
            info["kind"] = vkind[best]
            info["distance"] = float(best_d)
            info["efficient"] = {v: bool(eff[v][vkind[best]]) for v in variants}
        plan_out.append(info)
    out["plans"] = plan_out
    out["kinds"] = [{"run": list(k[0]), "import": list(k[1]), "surplus": list(k[2]),
                     "efficient": {v: bool(eff[v][i]) for v in variants}} for i, k in enumerate(kinds)]
    # one vertex per kind for later reading: machines and totals
    C4, n4 = lp.axes("c4")
    rep = {}
    for i in range(len(verts)):
        k = vkind[i]
        t = vf[i] @ C4.T
        if k not in rep or t[-1] < rep[k]["machines"]:
            rep[k] = {"machines": float(t[-1]), "totals": dict(zip(n4, map(float, t))), "x": {lp.keys[j]: float(vf[i][j]) for j in range(lp.n) if vf[i][j] > 0}}
    for i, k in enumerate(out["kinds"]):
        k.update(rep[i])
    out["seconds"] = time.time() - t0
    json.dump(out, open(out_path, "w"))
    reached_kinds = {p["kind"] for p in plan_out if p["class"] == "vertex"}
    print(out["id"], "vertices", len(verts), "kinds", len(kinds),
          {v: sum(eff[v]) for v in variants}, "reached", len(reached_kinds),
          {v: len([k for k in reached_kinds if eff[v][k]]) for v in variants},
          "other", [p["class"] for p in plan_out if p["class"] != "vertex"], "%.1fs" % out["seconds"])


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
