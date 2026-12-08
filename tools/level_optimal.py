#!/usr/bin/env python3
"""The exact optimum of the Level tab's model, for a saved snapshot: a mixed-integer programme (HiGHS) over the same
numbers the planner uses (ns.Level.Model: candidates, chance per skill point incl. Working Overtime, learning costs,
training, tools, AH price steps, vendor prices, the crafts the reagent solver may use, resale caps). The planner's
DP + local search is a heuristic; this reports how far its route is from the optimum under that model. Offline only,
never used in game.

  python3 tools/level_optimal.py                         the graded test snapshot (synthetic prices)
  python3 tools/level_optimal.py --saved FILE [...]      the snapshots in real SavedVariables
  options: --prof alchemy,...  --from 1 --to 300 --wo 0 --time-limit 120

The programme, per skill point s from `from` to `to` - 1 (exact per point: no bracketing):
  x[r,s] >= 0      expected crafts of recipe r at s;  sum_r chance(r,s) x[r,s] = 1  (one point, in expectation)
  y[r] binary      r learned (x[r,s] <= y[r] / chance(r,s));  t[k] binary  rank k trained (needed at s >= its cap)
  h[P,s] binary    tool P held at s (non-decreasing; bought once, or one craft of its maker, not a skill point);
                   x[r,s] <= (1/chance) sum of h over the providers of each tool r needs
  stock[i,s]       own outputs carried to s: a reagent comes from the stock (made at earlier points) or is bought
  buying           per item a pool: AH price steps (each bounded by its quantity; the rest of the listed quantity at
                   the last kept step, as Pricing.AHBuy), vendor (up to vendorCap: a
                   merchant's limited stock), crafts the reagent solver allows, and a
                   "short" option at the planner's one-unit cost + its SHORT_PENALTY
  resale           what is left at the end: up to the AH cap at the AH value, the rest at the vendor price
  minimise         learning + training + tools + purchases - resale (the planner's net)

It allows everything the planner's route evaluation does and more (a mix of sources per reagent, fractional
quantities, no chain-depth limit, own stock used or not, several recipes at one point), so its optimum is a lower
bound on the planner's cost for any route under this model. "Ours" is the planner's route (x fixed to it) priced by
the same programme; the gap is ours - optimum."""
import argparse
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check  # noqa: E402
import level_baseline as lb  # noqa: E402

try:
    import highspy
except ImportError:   # make check skips the optimality check without it
    highspy = None

INF = float("inf")


def to_py(v):
    """A Lua table as a list (keys 1..n) or a dict; other values unchanged."""
    if type(v).__name__ != "_LuaTable":   # (lupa.lua51: lupa.lua_type of the default module does not know it)
        return v
    d = {k: to_py(v[k]) for k in list(v)}   # not v.items(): a Lua field named items shadows it
    if d and all(isinstance(k, int) for k in d) and sorted(d) == list(range(1, len(d) + 1)):
        return [d[k] for k in range(1, len(d) + 1)]
    return d if d else []


def export(lua, ns, line, frm=1, to=300, wo=0):
    """The planner's route and its model. → model, route {skill: spell}, planner totals"""
    res = ns.Level.Solve(lua.table_from({"line": line, "from": frm, "to": to, "wo": wo}))
    if res.totals is None:
        return None, None, res
    model = to_py(ns.Level.Model(lua.table_from({"line": line, "from": frm, "to": res.to, "wo": wo})))
    return model, lb.route_at(res), res


def as_map(v):
    """A to_py value keyed by integers (a Lua table with keys 1..n came back as a list)."""
    if isinstance(v, list):
        return {k + 1: x for k, x in enumerate(v)}
    return {int(k): x for k, x in (v or {}).items()}


class Programme:
    """Columns and rows of a sparse MILP, handed to HiGHS in one go."""

    def __init__(self):
        self.lo, self.hi, self.cost, self.binary, self.names = [], [], [], [], []
        self.rows = []

    def var(self, name, lo=0.0, hi=INF, cost=0.0, binary=False):
        self.lo.append(lo)
        self.hi.append(hi)
        self.cost.append(cost)
        self.binary.append(binary)
        self.names.append(name)
        return len(self.lo) - 1

    def row(self, terms, lo=-INF, hi=INF):
        merged = {}
        for j, a in terms:
            merged[j] = merged.get(j, 0.0) + a
        self.rows.append((lo, hi, [(j, a) for j, a in merged.items() if a != 0]))

    def solve(self, time_limit):
        lp = highspy.HighsLp()
        lp.num_col_, lp.num_row_ = len(self.lo), len(self.rows)
        lp.col_cost_, lp.col_lower_, lp.col_upper_ = self.cost, self.lo, self.hi
        lp.row_lower_ = [r[0] for r in self.rows]
        lp.row_upper_ = [r[1] for r in self.rows]
        start, index, value = [0], [], []
        for _, _, terms in self.rows:
            for j, a in terms:
                index.append(j)
                value.append(a)
            start.append(len(index))
        lp.a_matrix_.format_ = highspy.MatrixFormat.kRowwise
        lp.a_matrix_.start_, lp.a_matrix_.index_, lp.a_matrix_.value_ = start, index, value
        lp.a_matrix_.num_col_, lp.a_matrix_.num_row_ = lp.num_col_, lp.num_row_
        if any(self.binary):
            lp.integrality_ = [highspy.HighsVarType.kInteger if b else highspy.HighsVarType.kContinuous
                               for b in self.binary]
        h = highspy.Highs()
        h.setOptionValue("output_flag", False)
        h.setOptionValue("time_limit", float(time_limit))
        h.setOptionValue("mip_rel_gap", 1e-6)
        h.passModel(lp)
        began = time.time()
        h.run()
        took = time.time() - began
        status = h.modelStatusToString(h.getModelStatus())
        info = h.getInfo()
        sol = h.getSolution()
        x = list(sol.col_value) if sol.value_valid else None
        bound = info.mip_dual_bound if any(self.binary) else info.objective_function_value
        gap = info.mip_gap if any(self.binary) else 0.0
        return {"status": status, "x": x, "obj": info.objective_function_value if x else None, "bound": bound,
                "gap": gap, "time": took, "proven": status == "Optimal"}


def build(m, route=None):
    """The programme for model m; route {skill: spell} fixes x to the planner's route. → Programme, handles"""
    P = Programme()
    frm, to = m["from"], m["to"]
    S = range(frm, to)
    cands = m["cands"]
    items = as_map(m["items"])
    tools = m["tools"] or []
    owned = set(m.get("owned") or [])
    tool_buy = as_map(m["toolBuy"])
    providers = sorted({p for t in tools for p in (t.get("providers") or [])})
    prov_of = {t["key"]: list(t.get("providers") or []) for t in tools}

    # Crafts, learning, coverage
    x, y, chance = {}, {}, {}
    for ci, c in enumerate(cands):
        ch = as_map(c["chance"])
        chance[ci] = ch
        if (c.get("acq") or 0) > 0:
            y[ci] = P.var(f"y{c['spell']}", 0, 1, c["acq"], True)
        for s, p in ch.items():
            hi = 1 / p
            lo = 0.0
            if route is not None:
                if route.get(s) == c["spell"]:
                    lo = hi
                else:
                    hi = 0.0
            x[ci, s] = P.var(f"x{c['spell']}@{s}", lo, hi)
            if ci in y:
                P.row([(x[ci, s], 1.0), (y[ci], -1 / p)], hi=0)
    if route is not None:
        for s in S:
            if not any((ci, s) in x and route.get(s) == c["spell"] for ci, c in enumerate(cands)):
                raise ValueError(f"the route's recipe at {s} ({route.get(s)}) gives no point there")
    for s in S:
        P.row([(x[ci, s], chance[ci][s]) for ci in range(len(cands)) if (ci, s) in x], lo=1, hi=1)
    t = {}
    for k, tr in enumerate(m["training"] or []):
        t[k] = P.var(f"t{tr['tier']}", 0, 1, tr["cost"], True)
        for s in range(max(frm, tr["cap"]), to):
            P.row([(x[ci, s], chance[ci][s]) for ci in range(len(cands)) if (ci, s) in x] + [(t[k], -1)], hi=0)

    # Tools held: h[P,s] non-decreasing; got at s by a purchase or a unit from the stock (made earlier, or by one
    # extra craft e of its maker at s).
    makers_of = {}
    for ci, c in enumerate(cands):
        if c.get("out") and (c.get("avgOut") or 0) > 0:
            makers_of.setdefault(c.get("out"), []).append(ci)
    h, buyT, drawT, e = {}, {}, {}, {}
    for p in providers:
        for s in S:
            if p in owned:
                h[p, s] = P.var(f"h{p}@{s}", 1, 1)
                continue
            h[p, s] = P.var(f"h{p}@{s}", 0, 1, binary=True)
            buyT[p, s] = P.var(f"buy{p}@{s}", 0, 1 if p in tool_buy else 0, tool_buy.get(p, 0.0))
            got = [(buyT[p, s], -1.0)]
            if p in makers_of:
                drawT[p, s] = P.var(f"draw{p}@{s}", 0, 1)
                got.append((drawT[p, s], -1.0))
            prev = [(h[p, s - 1], -1.0)] if s > frm else []
            P.row([(h[p, s], 1.0)] + got + prev, lo=0, hi=0)
    for p in providers:
        if p in owned:
            continue
        for ci in makers_of.get(p, []):
            c = cands[ci]
            for s in S:
                if s < c["min"]:
                    continue
                e[ci, s] = P.var(f"e{c['spell']}@{s}", 0, 1)
                prev = [(h[p, s - 1], 1.0)] if s > frm else []
                P.row([(e[ci, s], 1.0), (h[p, s], -1.0)] + prev, hi=0)
                if ci in y:
                    P.row([(e[ci, s], 1.0), (y[ci], -1.0)], hi=0)
                for key in c.get("need") or []:
                    P.row([(e[ci, s], 1.0)] + [(h[q, s], -1.0) for q in prov_of.get(key, [])], hi=0)
    for (ci, s), j in x.items():
        for key in cands[ci].get("need") or []:
            P.row([(j, 1.0)] + [(h[q, s], -1 / chance[ci][s]) for q in prov_of.get(key, [])], hi=0)

    # Item flows
    uses = {}      # item → [(column, qty a unit of the column uses, skill)]
    for (ci, s), j in list(x.items()) + list(e.items()):
        for rid, n in cands[ci]["reagents"]:
            uses.setdefault(rid, []).append((j, n, s))
    made_x = {}    # item → [(column, avgOut, skill)]
    for (ci, s), j in x.items():
        c = cands[ci]
        if c.get("out") and (c.get("avgOut") or 0) > 0:
            made_x.setdefault(c.get("out"), []).append((j, c.get("avgOut"), s))
    made_e = {}
    for (ci, s), j in e.items():
        made_e.setdefault(cands[ci].get("out"), []).append((j, cands[ci].get("avgOut"), s))
    own_items = sorted({i for i in set(made_x) | set(made_e) if i in uses or i in providers}
                       | {p for p, _ in drawT})
    own_terms = {}  # item → terms subtracted from its purchases (own stock and released tools)
    left = {}       # item → terms of the units left at the end
    for i in own_items:
        K = {s: P.var(f"stock{i}@{s}") for s in range(frm, to + 1)}
        use_at = {}
        for j, n, s in uses.get(i, []):
            use_at.setdefault(s, []).append((j, n))
        mx = {}
        for j, a, s in made_x.get(i, []):
            mx.setdefault(s, []).append((j, a))
        me = {}
        for j, a, s in made_e.get(i, []):
            me.setdefault(s, []).append((j, a))
        o, rel = {}, {}
        own_terms[i] = []
        for s in S:
            if s in use_at:
                o[s] = P.var(f"own{i}@{s}")
                terms = [(o[s], 1.0)] + [(j, -n) for j, n in use_at[s]]
                if i in providers and i not in owned:
                    rel[s] = P.var(f"rel{i}@{s}", 0, 1)
                    P.row([(rel[s], 1.0), (h[i, s], -1.0)], hi=0)
                    terms.append((rel[s], 1.0))
                    own_terms[i].append(rel[s])
                P.row(terms, hi=0)
                own_terms[i].append(o[s])
            took = ([(o[s], 1.0)] if s in o else []) + ([(drawT[i, s], 1.0)] if (i, s) in drawT else [])
            if took:
                P.row(took + [(K[s], -1.0)], hi=0)
        if rel:
            P.row([(j, 1.0) for j in rel.values()], hi=1)
        for s in range(frm, to + 1):
            terms = [(K[s], 1.0)] + [(j, -a) for j, a in me.get(s, [])]
            if s > frm:
                terms.append((K[s - 1], -1.0))
                if s - 1 in o:
                    terms.append((o[s - 1], 1.0))
                if (i, s - 1) in drawT:
                    terms.append((drawT[i, s - 1], 1.0))
                terms += [(j, -a) for j, a in mx.get(s - 1, [])]
            P.row(terms, lo=0, hi=0)
        left[i] = [(K[to], 1.0)]
    for i, lst in made_x.items():
        if i not in left:
            left[i] = [(j, a) for j, a, _ in lst]

    # Resale of what is left
    sold = {}
    for i, terms in left.items():
        rs = (items.get(i) or {}).get("resale") or {}
        vend = rs.get("vendor") or 0
        sv = P.var(f"sellV{i}", cost=-vend)
        cols = [(sv, -1.0)]
        if rs.get("ah"):
            sa = P.var(f"sellAH{i}", 0, rs.get("cap") or 0, -rs["ah"])
            cols.append((sa, -1.0))
            sold[i] = (sa, sv)
        else:
            sold[i] = (None, sv)
        P.row(terms + cols, lo=0, hi=0)

    # Purchases: one pool per item
    chain_uses, chain_made, cc = {}, {}, {}
    for i, it in items.items():
        for cr in it.get("crafts") or []:
            sp = cr["spell"]
            if sp not in cc:
                cc[sp] = P.var(f"chain{sp}")
                for rid, n in cr["reagents"]:
                    chain_uses.setdefault(rid, []).append((cc[sp], n))
            chain_made.setdefault(i, []).append((cc[sp], cr.get("avgOut")))
    short = {}
    for i, it in items.items():
        terms = []
        ah = it.get("ah")
        if ah:
            kept = 0
            last = None
            for k, (unit, q) in enumerate(ah.get("steps") or []):
                terms.append((P.var(f"ah{i}#{k}", 0, q, unit), 1.0))
                kept += q
                last = unit
            if last is not None and (ah.get("qty") or 0) > kept:
                terms.append((P.var(f"ahTail{i}", 0, (ah.get("qty") or 0) - kept, last), 1.0))
        if it.get("vendor"):
            cap = it.get("vendorCap")   # a merchant with limited stock: what it had (no restock); None = unlimited
            if cap is None or cap > 0:
                terms.append((P.var(f"vendor{i}", 0, INF if cap is None else cap, it["vendor"]), 1.0))
        if it.get("one") is not None:
            short[i] = P.var(f"short{i}", cost=it["one"] + m["penalty"])
            terms.append((short[i], 1.0))
        terms += [(j, a) for j, a in chain_made.get(i, [])]
        terms += [(j, -n) for j, n in chain_uses.get(i, [])]
        terms += [(j, -n) for j, n, _ in uses.get(i, [])]
        terms += [(j, 1.0) for j in own_terms.get(i, [])]
        P.row(terms, lo=0)
    for i in uses:
        if i not in items:
            raise ValueError(f"reagent {i} is not in the model's items")
    return P, {"x": x, "y": y, "t": t, "h": h, "buyT": buyT, "e": e, "short": short, "sold": sold}


def run(m, route=None, time_limit=120):
    P, hd = build(m, route)
    r = P.solve(time_limit)
    r["cols"], r["rows"] = len(P.lo), len(P.rows)
    r["names"], r["costs"] = P.names, P.cost
    r["binaries"] = sum(P.binary)
    if r["x"] is None:
        return r
    v = r["x"]
    r["shortQty"] = sum(v[j] for j in hd["short"].values())
    r["real"] = r["obj"] - m["penalty"] * r["shortQty"]
    r["boundReal"] = r["bound"] - m["penalty"] * r["shortQty"] if r["bound"] is not None else None
    per = {}
    for (ci, s), j in hd["x"].items():
        if v[j] > 1e-7:
            per.setdefault(s, []).append((m["cands"][ci]["spell"], v[j]))
    r["at"] = per
    r["crafts"] = sum(v[j] for j in hd["x"].values())
    # Cost by item and kind: learning, training, tools, buying (AH, vendor, short), resale.
    by = {}
    for j, name in enumerate(P.names):
        if P.cost[j] and abs(v[j]) > 1e-9:
            kind = name.rstrip("0123456789@#-").rstrip("0123456789")
            key = name.split("@")[0].split("#")[0]
            by[key] = by.get(key, 0.0) + P.cost[j] * v[j]
    r["by"] = by
    r["toolsGot"] = sorted({p for (p, s), j in hd["buyT"].items() if v[j] > 0.5})
    r["toolsMade"] = sorted({m["cands"][ci].get("out") for (ci, s), j in hd["e"].items() if v[j] > 0.5})
    return r


def main_spell(cell):
    """The recipe with the most of the skill point (a point may mix recipes)."""
    return max(cell, key=lambda sv: sv[1])[0] if cell else None


def runs(at, frm, to):
    """[(from, to, spell)] for consecutive points with the same main recipe."""
    out = []
    for s in range(frm, to):
        sp = at.get(s)
        if out and out[-1][2] == sp:
            out[-1][1] = s + 1
        else:
            out.append([s, s + 1, sp])
    return out


def compare(lua, ns, prof, frm, to, wo, time_limit):
    line = lb.LINES[prof]
    name = ns.Util.LineName(line)
    began = time.time()
    m, route, res = export(lua, ns, line, frm, to, wo)
    if m is None:
        return [f"{name}: the planner found no route"], None
    exported = time.time() - began
    ours = run(m, route, time_limit)
    best = run(m, None, time_limit)
    out = [f"{name} {m['from']}-{m['to']} (Working Overtime {wo}): {len(m['cands'])} recipes, {len(m['items'])} "
           f"items, {best['cols']} columns ({best['binaries']} binary), {best['rows']} rows; export {exported:.1f} s"]
    planner = res.totals.net
    if ours["x"] is None or best["x"] is None:
        out.append(f"  no solution: ours {ours['status']}, optimum {best['status']}")
        return out, None
    # With short supply (units no source covers) the gold figures leave out the penalty: the gap is only like for
    # like when both routes are short the same number of units.
    same = abs(ours["shortQty"] - best["shortQty"]) < 0.5
    gap = ours["real"] - best["real"] if same else None
    pct = (100 * gap / abs(ours["real"]) if ours["real"] else 0.0) if same else None
    state = "optimal" if best["proven"] else f"bound only ({best['status']}, MIP gap {100 * best['gap']:.3f}%)"
    out.append(f"  planner {lb.money(ns, planner)} (its own pricing) | ours in the MILP {lb.money(ns, ours['real'])}"
               f" | optimum {lb.money(ns, best['real'])} [{state}, bound {lb.money(ns, best['boundReal'])}, "
               f"{best['time']:.1f} s] | gap " + (f"{lb.money(ns, gap)} ({pct:.2f}%)" if same else
                                                   "not comparable (different short supply)"))
    if ours["shortQty"] > 1e-6 or best["shortQty"] > 1e-6:
        out.append(f"  short supply (priced at the one-unit cost): ours {ours['shortQty']:.1f}, optimum "
                   f"{best['shortQty']:.1f} units")
    out.append(f"  crafts: ours {ours['crafts']:.0f}, optimum {best['crafts']:.0f}")
    at_best = {s: main_spell(c) for s, c in best["at"].items()}
    mixed = [s for s, c in best["at"].items() if len(c) > 1]
    rname = lambda sp: ns.Recipes[sp].name if sp and ns.Recipes[sp] is not None else str(sp)
    for a, b, sp in runs(at_best, m["from"], m["to"]):
        mine = sorted({route.get(s) for s in range(a, b)} - {sp})
        if mine:
            out.append(f"  {a}-{b}: optimum {rname(sp)} | ours {', '.join(rname(x) for x in mine)}")
    if mixed:
        out.append(f"  the optimum mixes recipes at {len(mixed)} points: {lb.spans(sorted(mixed))}")
    for label, r in (("ours", ours), ("optimum", best)):
        tl = [f"{rname_item(ns, p)} (bought)" for p in r["toolsGot"]] + [f"{rname_item(ns, p)} (made)" for p in
                                                                           r["toolsMade"]]
        if tl:
            out.append(f"  tools {label}: {', '.join(tl)}")
    return out, {"name": name, "planner": planner, "ours": ours["real"], "opt": best["real"], "gap": gap, "pct": pct,
                 "proven": best["proven"], "bound": best["boundReal"], "shortOurs": ours["shortQty"],
                 "shortOpt": best["shortQty"], "objOurs": ours["obj"], "objOpt": best["obj"]}


def rname_item(ns, i):
    return lb.strip(ns.Util.ItemName(i))


def report(lua, ns, label, profs, frm, to, wo, time_limit):
    out, table = [f"== {label}"], []
    for prof in profs:
        lines, row = compare(lua, ns, prof, frm, to, wo, time_limit)
        out += lines
        if row:
            table.append(row)
    out.append(f"  {'profession':16} {'planner':>12} {'ours (MILP)':>12} {'optimum':>12} {'gap':>10} {'gap %':>7} "
               f"{'short ours/opt':>15}")
    for r in table:
        gap = lb.money(ns, r["gap"]) if r["gap"] is not None else "n/c"
        pct = f"{r['pct']:>6.2f}%" if r["pct"] is not None else "    n/c"
        short = f"{r['shortOurs']:.0f}/{r['shortOpt']:.0f}" if r["shortOurs"] + r["shortOpt"] > 1e-6 else ""
        out.append(f"  {r['name']:16} {lb.money(ns, r['planner']):>12} {lb.money(ns, r['ours']):>12} "
                   f"{lb.money(ns, r['opt']):>12}{'' if r['proven'] else '*'} {gap:>10} {pct:>7} {short:>15}")
    if any(not r["proven"] for r in table):
        out.append("  * bound only: not proven within the time limit")
    if any(r["gap"] is None for r in table):
        out.append("  n/c: the routes are short different numbers of units (no source covers them), so their gold "
                   "is not comparable; the optimum is still the cheapest with the shortage penalised")
    errors = list(ns.errors.values())
    if errors:
        out.append(f"errors: {errors[:3]}")
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--saved", nargs="*", default=[], help="SavedVariables ForeverCrafter.lua files")
    ap.add_argument("--prof", default=",".join(lb.LINES), help="professions (comma separated)")
    ap.add_argument("--from", dest="frm", type=int, default=1)
    ap.add_argument("--to", type=int, default=300)
    ap.add_argument("--wo", type=int, default=0, help="Working Overtime rank")
    ap.add_argument("--time-limit", type=float, default=120, help="seconds per MILP")
    args = ap.parse_args()
    if highspy is None:
        sys.exit("highspy is not installed: pip install -r tools/requirements.txt")
    profs = [p for p in args.prof.split(",") if p]
    out = []
    if not args.saved:
        lua, ns, label = lb.runtime()
        out += report(lua, ns, label, profs, args.frm, args.to, args.wo, args.time_limit)
    for path in args.saved:
        text = open(path, encoding="utf-8").read()
        for realm in lb.realms_in(text):
            lua, ns, label = lb.runtime(text, realm)
            out += report(lua, ns, f"{label} ({os.path.basename(path)})", profs, args.frm, args.to, args.wo,
                          args.time_limit)
    print("\n".join(out))


if __name__ == "__main__":
    main()
