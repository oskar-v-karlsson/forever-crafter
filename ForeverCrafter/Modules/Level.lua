-- Modules/Level.lua: the levelling planner (the Level tab). The cheapest route in NET gold (reagents + recipes +
-- training - resale) from a skill to a target, one skill point at a time.
-- Skill-up chance: orange 100%, yellow/green (grey - skill) / (grey - yellow), grey 0; Working Overtime adds its
-- percent (assumed additive), capped at 100%. A step at skill s with recipe r costs net(r) / p(r, s) (the expected
-- crafts). A dynamic programme over the skill points picks one recipe per point and pays each recipe's learning cost
-- once per run of points it covers (and a re-solve with the chosen recipes already paid for catches reuse).
-- Prices: the reagents' quantities are summed over the route and re-priced on the AH ladder (thin depth gets
-- dearer), resale is capped (AH only for liquid items, for one day of this realm's share), and the route is solved
-- again until it stops changing (at most MAX_PASSES).
local _, ns = ...
local L = {}
ns.Level = L
local Util, PL = ns.Util, ns.Planner

local GREY, ORANGE, GREEN = "|cff808080", "|cffff8040", "|cff40ff40"
local COLOR_CODE = { orange = "|cffff8040", yellow = "|cffffff00", green = "|cff40c040", grey = "|cff808080" }
local TIER_NAME = { "Apprentice", "Journeyman", "Expert", "Artisan" }

L.MAX_PASSES = 5
L.MAX_MOVES = 40             -- local-search moves after the fixed points (each a cheaper route)
L.SHORT_PENALTY = 10000000   -- copper per unit the AH, vendors and crafting cannot cover: alternatives win
L.MAX_SKILL = 300
L.CAPS = { 75, 150, 225 }
L.GATHERING = { [186] = true }   -- Mining: its skill comes from nodes (out of scope)
L.YIELD_EVERY = 25               -- skill points (or recipes) between coroutine yields

-- Skill-up chance -----------------------------------------------------------------------------------------------

-- The lowest skill a recipe can be crafted at. A recipe you know, or one the profession teaches when you learn it
-- (SkillLineAbility.AcquireMethod 1), works from skill 1: its pinned learn (Wowhead learnedat) is its orange end,
-- trivLo, not a requirement (the wow-professions.com guides make Light Leather, Bolt of Linen Cloth or Rough
-- Sharpening Stone from 1). Every other recipe needs learn.
function L.MinSkill(spell, r)
  if r.acquire == 1 or (spell and ns.Professions.IsKnown(spell)) then return 1 end
  return r.learn or 1
end

-- Chance of a skill point from one craft at this skill. bonus = Working Overtime (0.04 per rank); min = the lowest
-- skill it can be made at (L.MinSkill; default r.learn). → 0..1
function L.Chance(r, skill, bonus, min)
  if not r or not r.trivHi or skill >= r.trivHi then return 0 end
  min = min or r.learn
  if min and skill < min then return 0 end
  local lo = r.trivLo or min or 0
  local p = 1
  if skill >= lo and r.trivHi > lo then p = (r.trivHi - skill) / (r.trivHi - lo) end
  return math.min(1, p + (bonus or 0))
end

-- Working Overtime (Legacy perk) rank: the setting, else the game's trait tree (C_Traits), else 0.
-- → rank, "setting" | "detected" | "assumed"
function L.PerkRank()
  local wo = ns.WorkingOvertime
  local set = ns.settings and ns.settings.levelWO
  if set then return math.max(0, math.min(set, wo and wo.maxRank or 5)), "setting" end
  if wo then
    local ok, cfg = ns.Call("C_Traits.GetConfigIDBySystemID", wo.system)
    if ok and type(cfg) == "number" then
      local ok2, info = ns.Call("C_Traits.GetNodeInfo", cfg, wo.node)
      if ok2 and type(info) == "table" then
        local r = info.activeRank or info.currentRank or info.ranksPurchased
        if type(r) == "number" then return math.max(0, math.min(r, wo.maxRank)), "detected" end
      end
    end
  end
  return 0, "assumed"
end

function L.PerkBonus(rank)
  if not rank or rank <= 0 then return 0 end
  local wo = ns.WorkingOvertime
  return ((wo and wo.pct[rank]) or 4 * rank) / 100
end

-- Learning a recipe ---------------------------------------------------------------------------------------------

-- What learning it costs on this route: known, a trainer, an unlimited vendor or a recipe item on the AH (the
-- cheapest). Drop, reputation and limited-vendor recipes are out unless known or on the AH.
-- → cost, text, how ("known" | "auto" | "trainer" | "vendor" | "ah"), item; or nil
function L.Acquire(spell, r, line)
  if ns.Professions.IsKnown(spell, line) then return 0, "Known", "known" end
  local best, text, how, item
  local function offer(c, t, h, it)
    if c and (not best or c < best) then best, text, how, item = c, t, h, it end
  end
  for _, c in ipairs(r.how or {}) do
    if c == 6 then offer(r.cost or 0, "Trainer" .. ((r.cost or 0) > 0 and (" " .. Util.Money(r.cost)) or ""), "trainer") end
  end
  for _, it in ipairs(r.items or {}) do
    local seen = ns.db and ns.db.vendorSeen[it]
    local v = ns.Vendor[it]
    if seen and seen.unit and not seen.limited then
      offer(seen.unit, "Vendor " .. Util.Money(seen.unit) .. (seen.npc and (" (" .. seen.npc .. ")") or ""), "vendor", it)
    elseif v and not v.limited and (v.price or 0) > 0 and not ns.Pricing.VendorBlock(v) then
      offer(v.price, "Vendor " .. Util.Money(v.price) .. Util.VendorNPC(it), "vendor", it)
    end
    local p = ns.Scanner.Price(it)
    if p and p.min then offer(p.min, "AH " .. Util.Money(p.min), "ah", it) end
  end
  if not best and r.acquire == 1 then
    -- SkillLineAbility.AcquireMethod 1: taught with the profession (check the trainer if the window lacks it)
    offer(0, "With the profession", "auto")
  end
  return best, text, how, item
end

-- Resale --------------------------------------------------------------------------------------------------------

-- Per-unit resale of an output. ah only for liquid items (TSM region sold/day and sale rate at or over the
-- settings) worth more there than at a vendor; cap = units the AH value covers (one day of this realm's share).
-- → vendor, ah or nil, cap
function L.ResaleUnit(id)
  local sv = ns.Pricing.SellValue(id)
  local vendor = sv and sv.vendor or 0
  local s = ns.settings or {}
  local sales = ns.Sales.Get(id)
  if sv and sv.ah and sv.ah > vendor and sales and sales.perDay and sales.rate
    and sales.perDay >= (s.levelMinSold or 50) and sales.rate >= (s.levelMinRate or 0.5) then
    return vendor, sv.ah, math.floor(sales.perDay * ns.Shelves.Share())
  end
  return vendor, nil, 0
end

-- Resale of Q units: up to the cap at the AH value, the rest at the vendor. → total, units at AH, units at vendor
function L.Resale(id, Q)
  if not id or not Q or Q <= 0 then return 0, 0, 0 end
  local vendor, ah, cap = L.ResaleUnit(id)
  if not ah then return Q * vendor, 0, Q end
  local nAH = math.min(Q, cap)
  return nAH * ah + (Q - nAH) * vendor, nAH, Q - nAH
end

-- Professions and training --------------------------------------------------------------------------------------

-- Crafting professions the planner routes (not Mining: gathering is out of scope).
function L.Lines()
  local out = {}
  for _, line in ipairs(ns.Professions.Lines()) do
    if not L.GATHERING[line] then table.insert(out, line) end
  end
  return out
end

function L.DefaultLine()
  local lines = L.Lines()
  for _, line in ipairs(lines) do
    if ns.Professions.Rank(line) then return line end
  end
  return 171
end

-- The ranks to buy between from and to. → { {tier, cap, cost, how, item, text} }, the reachable target, notes
function L.Training(line, from, to)
  local ranks = ns.Ranks and ns.Ranks[line] or {}
  local sk = ns.char and ns.char.skills[line]
  local max = sk and sk.max or 0
  local list, notes = {}, {}
  local function buy(tier, at)
    local rk = ranks[tier]
    if not rk or not rk.cost then
      table.insert(notes, string.format("%s (%s) is %s with no cost in the data: the route stops at %d.",
        TIER_NAME[tier] or ("rank " .. tier), Util.LineName(line), rk and rk.how or "unknown", at))
      return false
    end
    local what = rk.how == "vendor" and ("Buy " .. (rk.item and Util.ItemName(rk.item) or "the book") .. " (vendor)")
      or "Trainer"
    table.insert(list, { tier = tier, cap = at, cost = rk.cost, how = rk.how, item = rk.item,
      text = what .. " " .. Util.Money(rk.cost) })
    if tier == 4 and not rk.learn then
      table.insert(notes, "Artisan has no skill requirement in the data: assumed 200.")
    end
    return true
  end
  if max <= 0 then
    if not buy(1, from) then return list, from, notes end
    max = 75
  end
  for t = 1, 3 do
    local cap = L.CAPS[t]
    if to > cap and max <= cap then
      if not buy(t + 1, cap) then return list, math.max(from, cap), notes end
      max = cap + 75
    end
  end
  return list, to, notes
end

-- The solver ----------------------------------------------------------------------------------------------------

-- The recipes the route may use: this profession, a skill-up range, reagents, no cooldown, learnable on the route.
local function candidates(line)
  local list = {}
  for _, spell in ipairs(PL.AllSpells()) do
    local r = PL.Recipe(spell)
    if r and r.skill and Util.ParentLine(r.skill) == line and r.trivHi and r.reagents and #r.reagents > 0
      and not PL.Cooldown(r) and not ns.Professions.IsHidden(spell, line) then
      local a, text, how, item = L.Acquire(spell, r, line)
      if a then
        table.insert(list, { spell = spell, r = r, acq = a, acqText = text, acqHow = how, acqItem = item,
          min = L.MinSkill(spell, r), out = r.out and r.out[1] or nil, avgOut = r.out and PL.AvgOut(r) or 0 })
      end
    end
  end
  table.sort(list, function(a, b) return a.spell < b.spell end)
  return list
end

-- Total for Q of a reagent: the planner's solver (AH ladder, vendor, crafting with known recipes).
-- → total, node, short (not enough supply: priced at one unit's cost), or nil (no source at all)
local function priceQty(ctx, id, Q)
  Q = math.max(1, math.ceil(Q - 1e-9))
  local key = id * 1000000 + Q
  local m = ctx.priced[key]
  if m == nil then
    local node = ctx.solve(id, Q, 0, {})
    if node then
      m = { total = node.cost, node = node, short = false }
    else
      local one = ctx.solve(id, 1, 0, {})
      m = one and { total = one.cost * Q, node = one, short = true } or false
    end
    ctx.priced[key] = m
  end
  if not m then return nil end
  return m.total, m.node, m.short, Q
end

-- Each candidate's net per craft. prev = the last pass's route (nil on the first). ctx.marginal: a reagent the
-- route's recipes at lower skill already use is priced above their share of the AH ladder (the marginal units), so
-- two recipes sharing a thin reagent cannot both count its cheap listings; else at the route's total quantity
-- (every user pays the average). Outputs: priced on the route's total (Qout).
-- Sets c.mats, c.resale, c.net, c.short; c.net = nil when a reagent has no source.
local function priceCandidates(ctx, prev, yield)
  local first, Qout = {}, prev and prev.Qout or {}
  if prev then
    for s = ctx.from, ctx.to - 1 do
      local i = prev.steps[s]
      if not first[i] then first[i] = s end
    end
  end
  for i, c in ipairs(ctx.cands) do
    local start = first[i] or math.max(ctx.from, c.min)
    local mats, short, ok = 0, false, true
    for _, rg in ipairs(c.r.reagents) do
      local id = rg[1]
      local prior = 0
      if prev and ctx.marginal then
        for j, n in pairs(prev.crafts) do
          if j ~= i and first[j] < start then
            for _, rj in ipairs(ctx.cands[j].r.reagents) do
              if rj[1] == id then prior = prior + rj[2] * n end
            end
          end
        end
      end
      local need = rg[2] * math.max(prev and prev.crafts[i] or 0, c.solo)
      if prev and not ctx.marginal then need = math.max(prev.Qin[id] or 0, rg[2] * c.solo) end
      local total, _, sh, q = priceQty(ctx, id, prior + need)
      if not total then
        ok = false
        break
      end
      local unit
      if prior > 0 then
        local before, _, _, q0 = priceQty(ctx, id, prior)
        unit = before and (total - before) / math.max(q - q0, 1) or total / q
      else
        unit = total / q
      end
      mats = mats + rg[2] * (unit + (sh and L.SHORT_PENALTY or 0))
      if sh then short = true end
    end
    local resale = 0
    if c.out then
      local q = math.max(Qout[c.out] or 0, c.avgOut * c.solo)
      resale = L.Resale(c.out, q) / q * c.avgOut
    end
    c.mats, c.resale, c.short = mats, resale, short
    c.net = ok and (mats - resale) or nil
    if yield and i % L.YIELD_EVERY == 0 then yield() end
  end
end

-- One DP over the skill points from..to. paid[spell] = learning already paid. → steps[s] = candidate index for the
-- point s -> s+1, or nil and the first unreachable skill
local function dp(ctx, from, to, paid, yield)
  local cands, bonus = ctx.cands, ctx.bonus
  local best, g, newAt = { [from] = 0 }, {}, {}
  local bestI = {}
  for s = from, to - 1 do
    local base = best[s]
    if not base then return nil, s - 1 end
    newAt[s] = {}
    local top, topI
    -- opts.fixed (the baseline tool): only these recipes at s, unless none of them can give the point there.
    local allow = ctx.fixed and ctx.fixed[s]
    if allow then
      local any = false
      for _, c in ipairs(cands) do
        if allow[c.spell] and c.net and L.Chance(c.r, s, bonus, c.min) > 0 then any = true end
      end
      if not any then
        allow = nil
        ctx.fixedMiss[s] = true
      end
    end
    for i, c in ipairs(cands) do
      if c.net and (not allow or allow[c.spell]) then
        local p = L.Chance(c.r, s, bonus, c.min)
        if p > 0 then
          local step = c.net / p
          local a = paid[c.spell] and 0 or c.acq
          local start = base + a
          local cont = g[i]
          local v
          if cont and cont <= start then
            v = cont + step
          else
            v = start + step
            newAt[s][i] = true
          end
          g[i] = v
          if not top or v < top then top, topI = v, i end
        else
          g[i] = nil
        end
      else
        g[i] = nil
      end
    end
    best[s + 1], bestI[s + 1] = top, topI
    if yield and (s - from) % L.YIELD_EVERY == L.YIELD_EVERY - 1 then yield() end
  end
  if not best[to] then return nil, to - 1 end
  -- Back from the target: the recipe that reached s+1; it continued (same recipe at s) unless it started anew.
  local steps = {}
  local i = bestI[to]
  for s = to - 1, from, -1 do
    steps[s] = i
    if newAt[s][i] then i = bestI[s] end
  end
  return steps
end

-- The real cost of a route: expected crafts per recipe, reagents and outputs summed and priced as a whole.
local function evaluate(ctx, from, to, steps)
  local crafts, Qin, Qout, order = {}, {}, {}, {}
  for s = from, to - 1 do
    local i = steps[s]
    local c = ctx.cands[i]
    local n = 1 / L.Chance(c.r, s, ctx.bonus, c.min)
    if not crafts[i] then
      crafts[i] = 0
      table.insert(order, i)
    end
    crafts[i] = crafts[i] + n
    for _, rg in ipairs(c.r.reagents) do Qin[rg[1]] = (Qin[rg[1]] or 0) + rg[2] * n end
    if c.out then Qout[c.out] = (Qout[c.out] or 0) + c.avgOut * n end
  end
  local mats, resale, acq, shortQty, short = 0, 0, 0, 0, {}
  local unit, src = {}, {}
  for id, q in pairs(Qin) do
    local total, node, sh, qq = priceQty(ctx, id, q)
    if not total then return nil end
    unit[id], src[id] = total / qq, node
    mats = mats + unit[id] * q
    if sh then
      short[id] = true
      shortQty = shortQty + q
    end
  end
  local resaleOf = {}
  for id, q in pairs(Qout) do
    local total, nAH, nV = L.Resale(id, q)
    resaleOf[id] = { total = total, q = q, ah = nAH, vendor = nV }
    resale = resale + total
  end
  for _, i in ipairs(order) do acq = acq + ctx.cands[i].acq end
  local real = mats + acq - resale
  return { steps = steps, crafts = crafts, Qin = Qin, Qout = Qout, unit = unit, src = src, short = short,
    resaleOf = resaleOf, mats = mats, resale = resale, acq = acq, real = real,
    score = real + shortQty * L.SHORT_PENALTY, order = order }
end

local function signature(from, to, steps)
  local parts = {}
  for s = from, to - 1 do parts[#parts + 1] = steps[s] end
  return table.concat(parts, ",")
end

-- Local search on a priced route. The DP prices a recipe for all of its orange and yellow points, so one with a thin
-- reagent looks dear even where the route needs only a few crafts of it. Here every run of one recipe is tried with
-- each other recipe over the points that one can give (a quick estimate at that quantity first, then the whole
-- route re-priced); any cheaper route is kept, and the search starts again. → the best evaluation
local function improve(ctx, e, yield)
  local from, to, bonus = ctx.from, ctx.to, ctx.bonus
  local tries = 0
  for _ = 1, L.MAX_MOVES do
    local runs, s = {}, from
    while s < to do
      local i, b = e.steps[s], s + 1
      while b < to and e.steps[b] == i do b = b + 1 end
      table.insert(runs, { i = i, a = s, b = b })
      s = b
    end
    local better
    for _, run in ipairs(runs) do
      for j, c in ipairs(ctx.cands) do
        local a, b = math.max(run.a, c.min), math.min(run.b, c.r.trivHi)
        if j ~= run.i and c.net and a < b then
          local ok, n, cur = true, 0, 0
          for pt = a, b - 1 do
            local allow = ctx.fixed and ctx.fixed[pt]
            local p = L.Chance(c.r, pt, bonus, c.min)
            if p <= 0 or (allow and not allow[c.spell]) then
              ok = false
              break
            end
            n = n + 1 / p
            local ci = ctx.cands[e.steps[pt]]
            cur = cur + 1 / L.Chance(ci.r, pt, bonus, ci.min)
          end
          if ok then
            -- Estimate: c's reagents at n crafts against the run's crafts at the route's unit prices.
            local est = e.crafts[j] and 0 or c.acq
            for _, rg in ipairs(c.r.reagents) do
              local total, _, sh = priceQty(ctx, rg[1], rg[2] * n)
              if not total then
                est = nil
                break
              end
              est = est + total + (sh and rg[2] * n * L.SHORT_PENALTY or 0)
            end
            local ci = ctx.cands[run.i]
            local now = 0
            for _, rg in ipairs(ci.r.reagents) do now = now + rg[2] * cur * (e.unit[rg[1]] or 0) end
            if est and est - c.resale * n < now - (ci.resale or 0) * cur then
              local steps = {}
              for pt = from, to - 1 do steps[pt] = (pt >= a and pt < b) and j or e.steps[pt] end
              local e2 = evaluate(ctx, from, to, steps)
              tries = tries + 1
              if e2 and e2.score < (better or e).score - 0.5 then better = e2 end
              if yield and tries % L.YIELD_EVERY == 0 then yield() end
            end
          end
        end
      end
    end
    if not better then break end
    better.pass, better.moved = e.pass, (e.moved or 0) + 1
    e = better
  end
  return e
end

-- Crafts a recipe would make on its own over its orange and yellow points in the route (at least 1): the quantity
-- its reagents and outputs are priced for before the route sums them.
local function soloCrafts(c, from, to, bonus)
  local lo = math.max(from, c.min)
  local yellowEnd = c.r.trivLo and c.r.trivHi and math.floor((c.r.trivLo + c.r.trivHi) / 2) or c.r.trivHi
  local hi = math.min(to, yellowEnd or to)
  local n = 0
  for s = lo, hi - 1 do
    local p = L.Chance(c.r, s, bonus, c.min)
    if p > 0 then n = n + 1 / p end
  end
  return math.max(1, n)
end

-- The whole plan. opts: line, from, to (defaults: the character's), wo (rank; default L.PerkRank()), fixed
-- ({[skill] = {[spell] = true}}: price a given route, tools/level_baseline.py).
-- yield: called now and then (the coroutine run). → result table
function L.Solve(opts, yield)
  opts = opts or {}
  local line = opts.line or L.DefaultLine()
  local rank = ns.Professions.Rank(line)
  local from = math.max(1, opts.from or rank or 1)
  local wo, woSrc = opts.wo, opts.woSrc or "setting"
  if not wo then wo, woSrc = L.PerkRank() end
  local res = { line = line, from = from, wo = wo, woSrc = woSrc, notes = {}, rows = {}, training = {} }
  local to = math.min(opts.to or L.MAX_SKILL, L.MAX_SKILL)
  if to <= from then
    res.to = to
    table.insert(res.notes, string.format("Already at %d: nothing to level.", from))
    return res
  end
  local training, reach, tnotes = L.Training(line, from, to)
  for _, n in ipairs(tnotes) do table.insert(res.notes, n) end
  to = reach
  res.to, res.training = to, training
  if to <= from then return res end

  local spells = PL.AllSpells()
  local ctx = { bonus = L.PerkBonus(wo), priced = {},
    solve = PL.NewSolver(PL.KnownUsable, PL.ProducersOf(spells)), cands = candidates(line) }
  for _, c in ipairs(ctx.cands) do c.solo = soloCrafts(c, from, to, ctx.bonus) end
  res.candidates = #ctx.cands

  ctx.from, ctx.to, ctx.fixed, ctx.fixedMiss = from, to, opts.fixed, {}
  local bestEval
  res.passes = 0
  -- Two fixed points (average and marginal reagent prices; neither always wins), the cheapest route found by either.
  for _, marginal in ipairs({ false, true }) do
    ctx.marginal = marginal
    local prev, lastSig
    for pass = 1, L.MAX_PASSES do
      priceCandidates(ctx, prev, yield)
      local steps, gap = dp(ctx, from, to, {}, yield)
      if not steps then
        res.gap = gap
        break
      end
      local e = evaluate(ctx, from, to, steps)
      -- Recipes the route uses twice in separate runs paid twice in the DP: solve again with them paid for.
      local paid = {}
      for _, i in ipairs(e.order) do paid[ctx.cands[i].spell] = true end
      local steps2 = dp(ctx, from, to, paid, yield)
      local e2 = steps2 and evaluate(ctx, from, to, steps2)
      if e2 and e2.score < e.score then e = e2 end
      e.pass = pass
      if not bestEval or e.score < bestEval.score then bestEval = e end
      local sig = signature(from, to, e.steps)
      res.passes = res.passes + 1
      if sig == lastSig then break end
      lastSig, prev = sig, e
    end
    if res.gap then break end
  end
  if res.gap then
    local note = string.format("No usable recipe gives a skill point at %d (none learnable on this route, or their "
      .. "reagents have no source): the route stops there.", res.gap)
    if res.gap <= from then
      table.insert(res.notes, note)
      return res
    end
    local r2 = L.Solve({ line = line, from = from, to = res.gap, wo = wo, woSrc = woSrc }, yield)
    r2.woSrc = woSrc
    table.insert(r2.notes, note)
    return r2
  end
  bestEval = improve(ctx, bestEval, yield)
  res.moves = bestEval.moved or 0
  L.BuildRows(res, ctx, bestEval)
  if opts.fixed then
    res.fixedMiss = {}
    for pt in pairs(ctx.fixedMiss) do table.insert(res.fixedMiss, pt) end
    table.sort(res.fixedMiss)
  end
  if line == 333 then
    table.insert(res.notes, "Enchants also need a rod as a tool (Runed Copper Rod and its upgrades): the route does "
      .. "not price it.")
  end
  return res
end

-- Rows: runs of the same recipe (split at the rank caps), with the training rows where it is bought.
function L.BuildRows(res, ctx, e)
  local from, to = res.from, res.to
  local rows = {}
  local trainAt = {}
  for _, t in ipairs(res.training) do trainAt[t.cap] = t end
  local paid = {}
  local seg
  local function close()
    if seg then table.insert(rows, seg) end
    seg = nil
  end
  local function trainRow(t)
    table.insert(rows, { train = true, tier = t.tier, from = t.cap, to = t.cap, name = "Train " .. (TIER_NAME[t.tier]
      or t.tier), mats = 0, resale = 0, net = t.cost, acqCost = t.cost, acqText = t.text, crafts = 0 })
  end
  if trainAt[from] then trainRow(trainAt[from]) end
  for s = from, to - 1 do
    if s ~= from and trainAt[s] then
      close()
      trainRow(trainAt[s])
    end
    local i = e.steps[s]
    local c = ctx.cands[i]
    if not seg or seg.i ~= i then
      close()
      seg = { i = i, rspell = c.spell, name = c.r.name, from = s, to = s, crafts = 0, color = PL.ColorAt(s, c.r),
        acqText = c.acqText, acqHow = c.acqHow, acqItem = c.acqItem, acqCost = 0, out = c.out }
      if not paid[c.spell] then
        paid[c.spell] = true
        seg.acqCost, seg.first = c.acq, true
      end
    end
    seg.to = s + 1
    seg.crafts = seg.crafts + 1 / L.Chance(c.r, s, ctx.bonus, c.min)
  end
  close()
  local totals = { mats = 0, resale = 0, acq = 0, train = 0 }
  for idx, row in ipairs(rows) do
    row.idx, row.spell = idx, idx
    if not row.train then
      local c = ctx.cands[row.i]
      row.reagents, row.mats = {}, 0
      for _, rg in ipairs(c.r.reagents) do
        local q = rg[2] * row.crafts
        local unit = e.unit[rg[1]]
        local node = e.src[rg[1]]
        row.mats = row.mats + unit * q
        if e.short[rg[1]] then row.short = true end
        table.insert(row.reagents, { id = rg[1], qty = q, unit = unit, src = node and node.src, spell = node and node.spell,
          short = e.short[rg[1]] or nil, est = node and node.est or nil })
      end
      row.resale, row.outQty = 0, c.avgOut * row.crafts
      if c.out then
        local ro = e.resaleOf[c.out]
        row.resale = ro.q > 0 and ro.total * row.outQty / ro.q or 0
        row.resaleAH, row.resaleVendor = ro.ah, ro.vendor
      end
      row.noOut = c.out == nil
      row.net = row.mats + row.acqCost - row.resale
      totals.mats, totals.resale, totals.acq = totals.mats + row.mats, totals.resale + row.resale,
        totals.acq + row.acqCost
    else
      totals.train = totals.train + row.acqCost
    end
  end
  totals.upFront = totals.mats + totals.acq + totals.train
  totals.net = totals.upFront - totals.resale
  res.rows, res.totals, res.eval = rows, totals, e
  res.crafts = 0
  for _, row in ipairs(rows) do res.crafts = res.crafts + row.crafts end
  -- Shopping list: every reagent's total, as the solver buys it (AH leaves feed the Sniper).
  local shop, ahList = {}, {}
  for id, q in pairs(e.Qin) do
    local node = e.src[id]
    table.insert(shop, { id = id, qty = math.ceil(q - 1e-9), cost = e.unit[id] * q, src = node and node.src,
      short = e.short[id] or nil })
    if node and not e.short[id] then
      local _, full = priceQty(ctx, id, q)
      for _, leaf in ipairs(PL.ShoppingList(full or node)) do
        if leaf.src == "ah" then table.insert(ahList, leaf) end
      end
    end
  end
  table.sort(shop, function(a, b) return a.cost > b.cost end)
  local merged, byId = {}, {}
  for _, leaf in ipairs(ahList) do
    local m = byId[leaf.id]
    if not m then
      m = { id = leaf.id, qty = 0, cost = 0 }
      byId[leaf.id] = m
      table.insert(merged, m)
    end
    m.qty, m.cost = m.qty + leaf.qty, m.cost + leaf.cost
    if leaf.top and (not m.top or leaf.top > m.top) then m.top = leaf.top end
  end
  res.shop, res.ahShop = shop, merged
  for _, row in ipairs(rows) do
    if row.short then
      table.insert(res.notes, "Not enough supply for a reagent of " .. row.name .. " (" .. row.from .. "-" .. row.to
        .. "): no other recipe covers those points.")
    end
  end
end

-- The async run and its cache -----------------------------------------------------------------------------------

local runToken = 0
L.result, L.running = nil, nil

local function params()
  local s = ns.settings
  local line = s.levelLine or L.DefaultLine()
  local _, t = ns.Scanner.Prices()
  local wo, woSrc = L.PerkRank()
  return { line = line, from = s.levelFrom, to = s.levelTo or L.MAX_SKILL, wo = wo, woSrc = woSrc,
    key = table.concat({ line, tostring(s.levelFrom or ns.Professions.Rank(line) or 1), s.levelTo or L.MAX_SKILL,
      wo, s.levelMinSold or 50, s.levelMinRate or 0.5, ns.Shelves.Share(), t or 0 }, ":") }
end

function L.Start(p, done)
  p = p or params()
  if ns.Sales.NewRun then ns.Sales.NewRun() end
  runToken = runToken + 1
  local token = runToken
  L.running = p.key
  local co = coroutine.create(function()
    return L.Solve(p, function() coroutine.yield() end)
  end)
  local function step()
    if token ~= runToken then return end
    local ok, res = coroutine.resume(co)
    if not ok then
      ns.Error("level: " .. tostring(res))
      L.running = nil
      L.result = { key = p.key, line = p.line, from = p.from or 1, to = p.to, notes = { "Error: " .. tostring(res) },
        rows = {}, training = {} }
      if done then done(L.result) end
      ns.Fire("DATA_CHANGED")
      return
    end
    if coroutine.status(co) == "dead" then
      res.key = p.key
      L.result, L.running = res, nil
      if done then done(res) end
      ns.Fire("DATA_CHANGED")
    else
      C_Timer.After(0, step)
    end
  end
  step()
end

function L.Cancel()
  runToken = runToken + 1
  L.running = nil
end

-- Forces a new run (the Recalculate button).
function L.Recalculate()
  L.result = nil
  L.Cancel()
  L.Start()
end

function L.List()
  local p = params()
  if L.result and L.result.key == p.key then return L.result.rows end
  if L.running ~= p.key then L.Start(p) end
  if L.result and L.result.key == p.key then return L.result.rows end
  return {}
end

-- Send to Sniper: the route's AH reagents as one Sniper row (again: take it off).
function L.SendToSniper()
  local res = L.result
  if not res or not res.ahShop then return nil end
  if ns.Sniper.ClearLevel(res.line) then return false end
  ns.Sniper.SetLevel(res.line, string.format("Level %s %d-%d", Util.LineName(res.line), res.from, res.to), res.ahShop)
  return true
end

function L.InSniper()
  local res = L.result
  local st = ns.char and ns.char.snipe
  return res and st and st.rows and st.rows[-res.line] ~= nil or false
end

-- Craft log: does the model match the game? -----------------------------------------------------------------------

local pendingCraft

local function log()
  ns.db.levelLog = ns.db.levelLog or { stats = {}, recent = {} }
  return ns.db.levelLog
end

function L.ResolveCraft()
  local c = pendingCraft
  if not c then return end
  pendingCraft = nil
  ns.Professions.ReadSkills()
  local after = ns.Professions.Rank(c.line)
  if not after then return end
  local up = after > c.before
  local lg = log()
  local st = lg.stats[c.color] or { n = 0, ups = 0, p = 0 }
  lg.stats[c.color] = st
  st.n, st.ups, st.p = st.n + 1, st.ups + (up and 1 or 0), st.p + c.p
  table.insert(lg.recent, { spell = c.spell, color = c.color, before = c.before, after = after, p = c.p, wo = c.wo,
    t = c.t })
  while #lg.recent > 200 do table.remove(lg.recent, 1) end
end

function L.OnCraft(spell)
  local r = PL.Recipe(spell)
  if not r or not r.skill or not r.trivHi then return end
  L.ResolveCraft()
  local line = Util.ParentLine(r.skill)
  local before = ns.Professions.Rank(line)
  local sk = ns.char.skills[line]
  if not before or (sk and sk.max and before >= sk.max) then return end   -- at the rank cap: no skill-up possible
  local wo = L.PerkRank()
  local c = { spell = spell, line = line, before = before, color = PL.ColorAt(before, r),
    p = L.Chance(r, before, L.PerkBonus(wo), 1), wo = wo, t = time() }
  pendingCraft = c
  C_Timer.After(2, function()
    if pendingCraft == c then L.ResolveCraft() end
  end)
end

ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spell)
  if unit == "player" and spell and ns.char then L.OnCraft(spell) end
end)

-- Learned vs model per colour. → lines
function L.LogLines(out)
  local stats = ns.db and ns.db.levelLog and ns.db.levelLog.stats or {}
  local any = false
  for _, color in ipairs({ "orange", "yellow", "green", "grey" }) do
    local st = stats[color]
    if st and st.n > 0 then
      any = true
      table.insert(out, string.format("  %s%s|r: %d crafts, %d skill-ups (%d%%), model %d%%", COLOR_CODE[color], color,
        st.n, st.ups, math.floor(100 * st.ups / st.n + 0.5), math.floor(100 * st.p / st.n + 0.5)))
    end
  end
  if not any then table.insert(out, "  " .. GREY .. "No crafts logged yet: craft something to compare.|r") end
  return out
end

-- Panel (the Level tab) -----------------------------------------------------------------------------------------

L.COLUMNS = {
  { key = "lrange", label = "Skill", width = 70, hint = "Skill points this step covers (a training row: the rank "
    .. "to buy at that skill)." },
  { key = "lrecipe", label = "Recipe", width = 214, hint = "The recipe, coloured by its skill-up colour at the "
    .. "step's first point. ! = not enough supply for a reagent." },
  { key = "lcrafts", label = "Crafts", width = 52, hint = "Expected crafts: the sum of 1 / skill-up chance over the "
    .. "step's points." },
  { key = "lmats", label = "Mats cost", width = 80, hint = "Reagents for the expected crafts, priced on the route's "
    .. "total quantity (AH ladder, vendor or crafting)." },
  { key = "lresale", label = "Resale", width = 76, hint = "What the outputs sell for: the vendor price, or the AH "
    .. "(after cut) for liquid items up to one day of this realm's sales." },
  { key = "lnet", label = "Net", width = 80, hint = "Mats + learning - resale." },
  { key = "llearn", label = "Learn from", width = 200, hint = "Where the recipe (or rank) comes from and what it "
    .. "costs: known, trainer, an unlimited vendor or the AH." },
}

function L.SortValue(o, key)
  if key == "lrecipe" then return o.name or "" end
  if key == "lcrafts" then return o.crafts end
  if key == "lmats" then return o.mats end
  if key == "lresale" then return o.resale end
  if key == "lnet" then return o.net end
  if key == "llearn" then return o.acqCost or 0 end
  return o.idx
end

local function craftsText(n)
  if n >= 10 then return tostring(math.floor(n + 0.5)) end
  return string.format("%.1f", n)
end

function L.CellText(o, key)
  if key == "lrange" then
    if o.train then return "@" .. o.from end
    return o.from .. "-" .. o.to
  end
  if key == "lrecipe" then
    if o.train then return GREEN .. o.name .. "|r" end
    return (COLOR_CODE[o.color] or "") .. (o.name or ("spell " .. o.rspell)) .. "|r" .. (o.short and (ORANGE .. " !|r") or "")
  end
  if key == "lcrafts" then return o.train and "" or craftsText(o.crafts) end
  if key == "lmats" then return o.train and "" or Util.Money(o.mats) end
  if key == "lresale" then
    if o.train then return "" end
    if o.noOut then return GREY .. "none|r" end
    return Util.Money(o.resale)
  end
  if key == "lnet" then
    local m = Util.Money(o.net)
    return o.net < 0 and (GREEN .. m .. "|r") or m
  end
  if key == "llearn" then
    if o.train or o.first then return o.acqText or "" end
    return GREY .. (o.acqText or "") .. " (paid above)|r"
  end
  return ""
end

local SRC_NAME = { ah = "AH", vendor = "vendor", craft = "craft" }

function L.OptionLines(o, out)
  if o.train then
    table.insert(out, o.name .. " at " .. o.from .. ": " .. (o.acqText or ""))
    return
  end
  table.insert(out, string.format("%s%s|r: skill %d-%d, ~%s crafts", COLOR_CODE[o.color] or "", o.name or "?", o.from,
    o.to, craftsText(o.crafts)))
  table.insert(out, string.format("Mats %s, resale %s, net %s", Util.Money(o.mats), Util.Money(o.resale),
    Util.Money(o.net)))
end

function L.DetailText(o)
  local out = {}
  local res = L.result
  if not o then
    if not res then
      table.insert(out, "Calculating the route...")
      return table.concat(out, "\n")
    end
    table.insert(out, string.format("|cffffd100%s %d -> %d|r", Util.LineName(res.line), res.from, res.to))
    if res.totals then
      local t = res.totals
      table.insert(out, string.format("Up front: %s (mats %s, recipes %s, training %s)", Util.Money(t.upFront),
        Util.Money(t.mats), Util.Money(t.acq), Util.Money(t.train)))
      table.insert(out, string.format("Expected resale: %s   Net: %s", Util.Money(t.resale), Util.Money(t.net)))
      table.insert(out, string.format("~%d crafts over %d steps; %d recipes considered; %d pricing passes, %d "
        .. "improvements", math.floor((res.crafts or 0) + 0.5), #res.rows, res.candidates or 0, res.passes or 0,
        res.moves or 0))
    end
    table.insert(out, string.format("Working Overtime: rank %d (+%d%%, %s)", res.wo or 0,
      math.floor(L.PerkBonus(res.wo) * 100 + 0.5), res.woSrc or "?"))
    for _, n in ipairs(res.notes or {}) do table.insert(out, ORANGE .. n .. "|r") end
    if res.shop and #res.shop > 0 then
      table.insert(out, "")
      table.insert(out, "|cffffd100Shopping list (whole route)|r")
      for _, e in ipairs(res.shop) do
        table.insert(out, string.format("  %d x %s: %s (%s)%s", e.qty, Util.ItemText(e.id), Util.Money(e.cost),
          SRC_NAME[e.src] or "?", e.short and (ORANGE .. " not enough supply|r") or ""))
      end
    end
    table.insert(out, "")
    table.insert(out, "|cffffd100Skill-up chance: logged crafts vs the model|r")
    L.LogLines(out)
    table.insert(out, "")
    table.insert(out, GREY .. "Chance model: orange 100%, yellow/green (grey - skill) / (grey - yellow), plus Working "
      .. "Overtime; unverified on Forever (the log above checks it). Intermediates you craft give no skill-up credit "
      .. "here. Cooldown recipes are not used.|r")
    return table.concat(out, "\n")
  end
  L.OptionLines(o, out)
  if o.train then return table.concat(out, "\n") end
  table.insert(out, "Learn: " .. (o.acqText or "?") .. (o.first and "" or " (paid at an earlier step)"))
  table.insert(out, "")
  table.insert(out, "|cffffd100Reagents for this step|r")
  for _, rg in ipairs(o.reagents or {}) do
    local how = SRC_NAME[rg.src] or "?"
    if rg.src == "craft" and rg.spell and ns.Recipes[rg.spell] then how = "craft: " .. ns.Recipes[rg.spell].name end
    table.insert(out, string.format("  %s x %s: %s each (%s)%s%s", craftsText(rg.qty), Util.ItemText(rg.id),
      Util.Money(math.floor(rg.unit + 0.5)), how, rg.est and " ~" or "", rg.short and (ORANGE .. " not enough supply|r") or ""))
  end
  table.insert(out, "")
  if o.noOut then
    table.insert(out, "Output: none to sell (an enchant), resale 0.")
  elseif o.out then
    table.insert(out, string.format("Output: ~%s x %s, resale %s", craftsText(o.outQty), Util.ItemText(o.out),
      Util.Money(o.resale)))
    local vendor, ah, cap = L.ResaleUnit(o.out)
    if ah then
      table.insert(out, string.format("  AH %s each for up to %d (one day of this realm's sales), the rest at the vendor "
        .. "(%s)", Util.Money(ah), cap, Util.Money(vendor)))
    else
      table.insert(out, string.format("  Vendor %s each (the AH counts only for items selling %d+/day at %d%%+)",
        Util.Money(vendor), ns.settings.levelMinSold or 50, math.floor((ns.settings.levelMinRate or 0.5) * 100 + 0.5)))
    end
  end
  return table.concat(out, "\n")
end

function L.StatusText(n)
  local _, t = ns.Scanner.Prices()
  local res = L.result
  local snap = "Snapshot: " .. Util.Age(t)
  if L.running and (not res or res.key ~= L.running) then
    return "Calculating the levelling route...  |  " .. snap
  end
  if not res then return snap end
  if not res.totals then
    return ORANGE .. (res.notes[1] or "No route") .. "|r  |  " .. snap
  end
  return string.format("%s %d-%d: up front %s, resale %s, net %s  |  WO %d (%s)  |  %s", Util.LineName(res.line),
    res.from, res.to, Util.Money(res.totals.upFront), Util.Money(res.totals.resale), Util.Money(res.totals.net),
    res.wo or 0, res.woSrc or "?", snap)
end

L.FOOTER = "Expected crafts from the skill-up model; resale: vendor, or the AH for liquid items (one day of realm sales)"

-- /crafter level <profession> [to]
ns.Command("level", function(rest)
  rest = rest or ""
  local name, to = rest:match("^%s*(%a[%a ]-)%s*(%d*)%s*$")
  if not name then to = rest:match("^%s*(%d+)%s*$") end
  if not name and not to and rest:match("%S") then
    ns.Print("usage: /crafter level [<profession> [to]]")
    return
  end
  if name and name ~= "" then
    local found
    for _, line in ipairs(L.Lines()) do
      if not found and Util.LineName(line):lower():sub(1, #name) == name:lower() then found = line end
    end
    if not found then
      ns.Print("unknown profession: " .. name)
      return
    end
    ns.settings.levelLine, ns.settings.levelFrom = found, nil
  end
  if to and to ~= "" then ns.settings.levelTo = math.max(2, math.min(tonumber(to), L.MAX_SKILL)) end
  ns.UI.Show()
  ns.UI.SetMode("level")
end)
