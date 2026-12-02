#!/usr/bin/env python3
"""Compares the Level tab's route with the pinned wow-professions.com/forever guides (baseline only, never used at
runtime): per guide bracket, the recipes that differ, and the net cost of both routes priced by the same model
(ns.Level.Solve with opts.fixed = the guide's recipes per skill point).

  python3 tools/level_baseline.py                       the graded test snapshot (synthetic prices)
  python3 tools/level_baseline.py --saved FILE [...]    the snapshots in real SavedVariables (WTF/.../ForeverCrafter.lua)

Each character starts at skill 1 with Apprentice trained, Working Overtime 0; both routes go to 300 (the Cooking and
First Aid Artisan quests are passed at 0, flagged in the notes). Both are priced the same way: earlier outputs feed
later steps first, only what is left is resold, and tools (enchanting rods, Blacksmith Hammer, ...) are made or
bought once. Skill points no guide recipe covers in our model are explained (grey, learn level, recipe source)."""
import argparse
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check  # noqa: E402

GUIDES = os.path.join(check.ROOT, "research", "wow-professions", "guides_2026-11-21.json")
LINES = {"alchemy": 171, "blacksmithing": 164, "cooking": 185, "enchanting": 333, "engineering": 202,
         "first-aid": 129, "leatherworking": 165, "tailoring": 197}


def strip(t):
    return re.sub(r"\|c\w{8}|\|r", "", t)


def runtime(saved=None, realm=None):
    """A logged-in fake client with every guide profession at 1 (Apprentice), priced from the graded test snapshot,
    or from the realm snapshot `realm` in the SavedVariables text `saved`. → lua, ns, label"""
    lua, ns, stub = check.new_runtime(saved=saved)
    check.login(lua, stub, skills={x: 1 for x in LINES.values()})
    for x in LINES.values():
        stub.skills[x] = lua.table_from({"rank": 1, "max": 75})
    ns.Professions.ReadSkills()
    if saved is None:
        check.set_auctions(lua, stub, check.deep_listings(ns, "graded"))
        check.scan(lua, stub)
        return lua, ns, "graded test snapshot (synthetic prices)"
    ns.db.realms[ns.RealmKey()] = ns.db.realms[realm]
    return lua, ns, f"{realm} snapshot"


def realms_in(text):
    lua, ns, _ = check.new_runtime(saved=text)
    return [k for k, v in ns.db.realms.items() if v.items]


def route_at(res):
    """{skill: spell} for the route's craft rows."""
    out = {}
    for i in range(1, len(res.rows) + 1):
        row = res.rows[i]
        if not row.train and not row.bought and not row.tool:
            for s in range(row["from"], row.to):
                out[s] = row.rspell
    return out


def tools_of(res):
    """The route's tool rows: "Runed Copper Rod (made @5)", "Blacksmith Hammer (bought)"."""
    out = []
    for i in range(1, len(res.rows) + 1):
        row = res.rows[i]
        if row.bought:
            out.append(f"{row.name.removeprefix('Get ')} (bought)")
        elif row.tool:
            out.append(f"{row.name} (made @{row['from']})")
    return out


def why(ns, spell, s, line):
    """Why guide recipe `spell` gives no skill point at `s` in our model."""
    r = ns.Recipes[spell]
    if r is None:
        return "not a recipe in the data"
    if r.trivHi is not None and s >= r.trivHi:
        return f"grey from {r.trivHi}"
    acq = ns.Level.Acquire(spell, r, line)
    if (acq[0] if isinstance(acq, tuple) else acq) is None:
        how = "a drop/reputation recipe, not on the AH" if (len(r["how"] or {}) or len(r["items"] or {})) else "no trainer or recipe item in the data"
        return f"not learnable on the route ({how})"
    if ns.Level.MinSkill(spell, r) > s:
        return f"learnable at {ns.Level.MinSkill(spell, r)}"
    return "no reagent source"


def explain(ns, line, steps, misses):
    """Per span of missed points: the guide recipes there and why each is unusable."""
    out = []
    for span in spans(misses).split(", "):
        lo = int(span.split("-")[0])
        alts = {st["id"]: st["name"] for st in steps if st["frm"] <= lo < st["to"]}
        reasons = "; ".join(f"{n}: {why(ns, i, lo, line)}" for i, n in alts.items()) or "no guide step"
        out.append(f"    {span}: {reasons}")
    return out


def money(ns, c):
    return strip(ns.Util.Money(int(round(c)))) if c >= 0 else "-" + strip(ns.Util.Money(int(round(-c))))


def compare(lua, ns, prof, guide):
    line = LINES[prof]
    steps = guide["steps"]
    to = min(300, max(st["to"] for st in steps))   # Solve stops earlier where the rank data does
    fixed, brackets = {}, {}
    for st in steps:
        brackets.setdefault((st["frm"], st["to"]), []).append(st)
        for s in range(st["frm"], min(st["to"], to)):
            fixed.setdefault(s, {})[st["id"]] = True
    ours = ns.Level.Solve(lua.table_from({"line": line, "from": 1, "to": to, "wo": 0}))
    lfixed = lua.table_from({s: lua.table_from(v) for s, v in fixed.items()})
    theirs = ns.Level.Solve(lua.table_from({"line": line, "from": 1, "to": to, "wo": 0, "fixed": lfixed}))
    name = ns.Util.LineName(line)
    out = [f"{name} 1-{ours.to} ({guide['url']})"]
    if ours.totals is None or theirs.totals is None:
        notes = [ours.notes[i] for i in range(1, len(ours.notes) + 1)]
        return out + [f"  no route: {notes}"], None
    at = route_at(ours)
    differ = 0
    for (frm, hi), alts in sorted(brackets.items()):
        if frm >= ours.to:
            continue
        guide_ids = {st["id"] for st in alts}
        ids = []
        for s in range(frm, min(hi, ours.to)):
            if at.get(s) and at[s] not in ids:
                ids.append(at[s])
        if set(ids) <= guide_ids:
            continue
        differ += 1
        ours_txt = ", ".join(ns.Recipes[i].name if ns.Recipes[i] is not None else str(i) for i in ids)
        out.append(f"  {frm}-{hi}: guide {' / '.join(st['name'] for st in alts)} | ours {ours_txt}")
    misses = [theirs.fixedMiss[i] for i in range(1, len(theirs.fixedMiss) + 1)] if theirs.fixedMiss else []
    delta = theirs.totals.net - ours.totals.net
    out.append(f"  {differ} of {len(brackets)} brackets differ; net ours {money(ns, ours.totals.net)} "
               f"({ours.crafts:.0f} crafts), guide {money(ns, theirs.totals.net)} ({theirs.crafts:.0f} crafts), "
               f"the guide costs {money(ns, delta)} more")
    short = [theirs.rows[i].name for i in range(1, len(theirs.rows) + 1) if theirs.rows[i].short]
    if short:
        out.append(f"  the guide route needs more of some reagents than the AH, vendors and crafting supply (its net "
                   f"prices the missing units at the last listing; not buyable): {', '.join(dict.fromkeys(short))}")
    for label, res in (("ours", ours), ("guide", theirs)):
        t = tools_of(res)
        if t:
            out.append(f"  tools {label}: {', '.join(t)}")
    if misses:
        out.append(f"  {len(misses)} skill points where no guide recipe is usable in our model (priced with ours "
                   f"instead): {spans(misses)}")
        out += explain(ns, line, steps, misses)
    notes = [n for n in (theirs.notes[i] for i in range(1, len(theirs.notes) + 1)) if "Quest" in n or "Tools" in n]
    out += [f"  note: {strip(n)}" for n in dict.fromkeys(notes)]
    return out, delta


def spans(points):
    out, start, prev = [], None, None
    for p in points:
        if start is None:
            start = prev = p
        elif p == prev + 1:
            prev = p
        else:
            out.append(f"{start}-{prev}" if start != prev else str(start))
            start = prev = p
    if start is not None:
        out.append(f"{start}-{prev}" if start != prev else str(start))
    return ", ".join(out)


def report(lua, ns, label, guides):
    out = [f"== {label}"]
    for prof in sorted(guides):
        lines, _ = compare(lua, ns, prof, guides[prof])
        out += lines
    errors = list(ns.errors.values())
    if errors:
        out.append(f"errors: {errors[:3]}")
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--saved", nargs="*", default=[], help="SavedVariables ForeverCrafter.lua files")
    args = ap.parse_args()
    guides = json.load(open(GUIDES))
    out = []
    if not args.saved:
        lua, ns, label = runtime()
        out += report(lua, ns, label, guides)
    for path in args.saved:
        text = open(path, encoding="utf-8").read()
        for realm in realms_in(text):
            lua, ns, label = runtime(text, realm)
            out += report(lua, ns, f"{label} ({os.path.basename(path)})", guides)
    print("\n".join(out))


if __name__ == "__main__":
    main()
