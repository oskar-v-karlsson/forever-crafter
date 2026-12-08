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
-- settings) worth more there than at a vendor: the AH value after the cut and deposit (Pricing.SellValue) less the
-- levelUndercut setting; cap = units the AH value covers (one day of this realm's share).
-- → vendor, ah or nil, cap
function L.ResaleUnit(id)
  local sv = ns.Pricing.SellValue(id)
  local vendor = sv and sv.vendor or 0
  local s = ns.settings or {}
  local sales = ns.Sales.Get(id)
  local ah = sv and sv.ah and math.floor(sv.ah * (1 - (s.levelUndercut or 0.05)))
  if ah and ah > vendor and sales and sales.perDay and sales.rate
    and sales.perDay >= (s.levelMinSold or 50) and sales.rate >= (s.levelMinRate or 0.5) then
    return vendor, ah, math.floor(sales.perDay * ns.Shelves.Share())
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
    if not rk then
      table.insert(notes, string.format("%s (%s) is not in the data: the route stops at %d.",
        TIER_NAME[tier] or ("rank " .. tier), Util.LineName(line), at))
      return false
    end
    if not rk.cost then
      -- A quest rank (Cooking and First Aid Artisan): its cost is not in the data. Planned through at 0, flagged.
      local what = rk.how == "quest" and "Quest" or "Unknown source"
      table.insert(list, { tier = tier, cap = at, cost = 0, how = rk.how, unknown = true,
        text = what .. " (cost not in the data)" })
      table.insert(notes, string.format("%s (%s) comes from a %s whose cost is not in the data: counted as 0.",
        TIER_NAME[tier] or ("rank " .. tier), Util.LineName(line), rk.how == "quest" and "quest" or "source"))
      return true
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

-- Ignored recipes (Modules/Ignore.lua) of this profession that would give a skill point at s if you had not
-- ignored them (learnable by then, not grey; their reagents and learning not checked). → count
function L.IgnoredAt(line, s)
  local n = 0
  for _, e in ipairs(ns.Ignore.List()) do
    local r = PL.Recipe(e.spell)
    if r and r.skill and Util.ParentLine(r.skill) == line and r.trivHi and r.reagents and #r.reagents > 0
      and not PL.Cooldown(r) and L.MinSkill(e.spell, r) <= s and s < r.trivHi then
      n = n + 1
    end
  end
  return n
end

-- The solver's node for Q of an item (cached), or false.
local function solveQ(ctx, id, Q)
  local key = id * 1000000 + Q
  local node = ctx.nodes[key]
  if node == nil then
    node = ctx.solve(id, Q, 0, {}) or false
    ctx.nodes[key] = node
  end
  return node
end

L.UNLIMITED = 100000   -- a supply of this many units counts as unlimited (a vendor)

-- The most of an item the solver can source at once (AH depth, vendor, crafting), 0..L.UNLIMITED.
local function supplyCap(ctx, id)
  local cap = ctx.caps[id]
  if cap then return cap end
  local lo, hi = 0, 1
  while hi < L.UNLIMITED and solveQ(ctx, id, hi) do lo, hi = hi, hi * 2 end
  if hi >= L.UNLIMITED and solveQ(ctx, id, L.UNLIMITED) then
    lo = L.UNLIMITED
  else
    hi = math.min(hi, L.UNLIMITED)
    while hi - lo > 1 do
      local mid = math.floor((lo + hi) / 2)
      if solveQ(ctx, id, mid) then lo = mid else hi = mid end
    end
  end
  ctx.caps[id] = lo
  return lo
end

-- Total for Q of a reagent: the planner's solver (AH ladder, vendor, crafting with known recipes). Beyond what it
-- can source (not enough supply) the extra units are short: priced at one unit's cost (and penalised by the
-- callers, per short unit). → total, node, short, Q, short units; or nil (no source at all)
local function priceQty(ctx, id, Q)
  Q = math.max(1, math.ceil(Q - 1e-9))
  local key = id * 1000000 + Q
  local m = ctx.priced[key]
  if m == nil then
    local node = solveQ(ctx, id, Q)
    if node then
      m = { total = node.cost, node = node, short = false, sq = 0 }
    else
      local one = solveQ(ctx, id, 1)
      if one then
        local cap = supplyCap(ctx, id)
        local part = cap > 0 and solveQ(ctx, id, cap) or nil
        m = { total = (part and part.cost or 0) + (Q - cap) * one.cost, node = part or one, short = true, sq = Q - cap }
      else
        m = false
      end
    end
    ctx.priced[key] = m
  end
  if not m then return nil end
  return m.total, m.node, m.short, Q, m.sq
end

-- Tools -----------------------------------------------------------------------------------------------------------
-- A recipe's tools (DB2 SpellTotems): a TotemCategory (a Runed Copper Rod, a Blacksmith Hammer, an Arclight Spanner;
-- any item of that category or a better one, Data/Tools.lua) or a specific item (Flint and Tinder). A tool is needed
-- in the bags, not used up. The route tracks the tools it holds as a set of bits (one per category the route needs);
-- a category none of whose items can be bought or made on this route is assumed owned (a note).

local function has(st, b) return math.floor(st / b) % 2 == 1 end
local function union(a, b)
  local bit = 1
  while bit <= b do
    if has(b, bit) and not has(a, bit) then a = a + bit end
    bit = bit * 2
  end
  return a
end
local function subset(a, b) return union(b, a) == b end
L.ToolBits = { has = has, union = union, subset = subset }

-- The items that satisfy a requirement key: a TotemCategory id, or "i<itemID>" for a specific item.
function L.ToolProviders(key)
  if type(key) == "number" then
    local t = ns.Tools and ns.Tools[key]
    return t and t.providers or {}
  end
  return { tonumber(key:sub(2)) }
end

function L.ToolName(key)
  if type(key) == "number" then
    local t = ns.Tools and ns.Tools[key]
    return t and t.name or ("tool " .. key)
  end
  return Util.ItemName(tonumber(key:sub(2)))
end

local function toolKeys(r)
  local keys = {}
  for _, k in ipairs(r.tools or {}) do table.insert(keys, k) end
  for _, it in ipairs(r.totems or {}) do table.insert(keys, "i" .. it) end
  return keys
end
L.ToolKeys = toolKeys

-- One tool bought: the AH, a vendor (a static list's limited one too: one is enough; a merchant seen with limited
-- stock only if it had one) or crafting with a known recipe.
-- → cost, src, node; or nil
local function toolBuy(ctx, P)
  local m = ctx.toolBuy[P]
  if m == nil then
    m = false
    local total, node = priceQty(ctx, P, 1)
    if total then m = { cost = total, src = node and node.src or "ah", node = node } end
    local seen = ns.db and ns.db.vendorSeen[P]
    local v = ns.Vendor[P]
    local price = seen and (not seen.limited or ns.Pricing.VendorStock(seen) >= 1) and seen.unit or nil
    if not seen and v and not v.recipe and (v.price or 0) > 0 and not ns.Pricing.VendorBlock(v) then
      price = v.price / math.max(v.vstack or 1, 1)
    end
    if price and (not m or price < m.cost) then m = { cost = price, src = "vendor" } end
    ctx.toolBuy[P] = m
  end
  if not m then return nil end
  return m.cost, m.src, m.node
end

-- The route's tool bits: ctx.keyBit[key], ctx.provBits[item], c.need / c.gives per candidate, ctx.start (owned).
local function setupTools(ctx)
  ctx.keyBit, ctx.provBits, ctx.toolBuy, ctx.makers, ctx.owned, ctx.assumed = {}, {}, {}, {}, {}, {}
  for i, c in ipairs(ctx.cands) do
    if c.out then
      ctx.makers[c.out] = ctx.makers[c.out] or {}
      table.insert(ctx.makers[c.out], i)
    end
  end
  local keys, seen = {}, {}
  for _, c in ipairs(ctx.cands) do
    for _, k in ipairs(toolKeys(c.r)) do
      if not seen[k] then
        seen[k] = true
        table.insert(keys, k)
      end
    end
  end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local bit = 1
  for _, k in ipairs(keys) do
    local ok = false
    for _, P in ipairs(L.ToolProviders(k)) do
      if ctx.makers[P] or toolBuy(ctx, P) then ok = true end
    end
    if ok then
      ctx.keyBit[k] = bit
      bit = bit * 2
    else
      table.insert(ctx.assumed, k)
    end
  end
  for k, b in pairs(ctx.keyBit) do
    for _, P in ipairs(L.ToolProviders(k)) do ctx.provBits[P] = union(ctx.provBits[P] or 0, b) end
  end
  ctx.start = 0
  for P, b in pairs(ctx.provBits) do
    local ok, n = ns.Call("C_Item.GetItemCount", P, true)
    if ok and type(n) == "number" and n > 0 then
      ctx.owned[P] = true
      ctx.start = union(ctx.start, b)
    end
  end
  for _, c in ipairs(ctx.cands) do
    c.need, c.gives = 0, c.out and ctx.provBits[c.out] or 0
    for _, k in ipairs(toolKeys(c.r)) do
      if ctx.keyBit[k] then c.need = union(c.need, ctx.keyBit[k]) end
    end
  end
end

-- The cheapest way to get provider P at skill s holding tools st: bought, or one craft of a route recipe that makes
-- it (its reagents; its learning unless paid). → cost, candidate index (nil: bought)
local function obtainCost(ctx, P, s, st, paid)
  local best = toolBuy(ctx, P)
  local by
  for _, i in ipairs(ctx.makers[P] or {}) do
    local c = ctx.cands[i]
    if c.mats and c.net and s >= c.min and subset(c.need, st) then
      local v = c.mats + ((paid and paid[c.spell]) and 0 or c.acq)
      if not best or v <= best then best, by = v, i end   -- a tie: made with the route's recipe
    end
  end
  return best, by
end

-- Each candidate's net per craft. prev = the last pass's route (nil on the first). ctx.marginal: a reagent the
-- route's recipes at lower skill already use is priced above their share of the AH ladder (the marginal units), so
-- two recipes sharing a thin reagent cannot both count its cheap listings; else at the quantity the route buys
-- (every user pays the average). Outputs: the units later route steps use as a reagent (own stock) are worth what
-- buying them would cost (or their resale, if more); the rest at their resale on the route's leftover quantity.
-- Sets c.mats, c.resale, c.net, c.short; c.net = nil when a reagent has no source.
local function priceCandidates(ctx, prev, yield)
  local first, left = {}, prev and prev.left or {}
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
      local solo = rg[2] * c.solo
      if ctx.capSolo then solo = math.min(solo, math.max(supplyCap(ctx, id), rg[2])) end
      local need = math.max(rg[2] * (prev and prev.crafts[i] or 0), solo)
      if prev and not ctx.marginal then need = math.max(prev.Qbuy[id] or 0, solo) end
      local total, _, sh, q, sq = priceQty(ctx, id, prior + need)
      if not total then
        ok = false
        break
      end
      local unit, frac = total / q, sq / q   -- frac: the share of the units that are short
      if prior > 0 then
        local before, _, _, q0, sq0 = priceQty(ctx, id, prior)
        if before then
          unit, frac = (total - before) / math.max(q - q0, 1), (sq - sq0) / math.max(q - q0, 1)
        end
      end
      mats = mats + rg[2] * (unit + frac * L.SHORT_PENALTY)
      if sh then short = true end
    end
    local resale = 0
    if c.out and c.avgOut > 0 then
      local made = c.avgOut * math.max(prev and prev.crafts[i] or 0, c.solo)
      local later = 0
      if prev then
        for j, n in pairs(prev.crafts) do
          if j ~= i and first[j] and first[j] > start then
            for _, rj in ipairs(ctx.cands[j].r.reagents) do
              if rj[1] == c.out then later = later + rj[2] * n end
            end
          end
        end
      end
      local used = math.min(made, later)
      local rq = math.max(left[c.out] or 0, made - used)
      local rUnit = rq > 0 and L.Resale(c.out, rq) / rq or L.ResaleUnit(c.out)
      local uUnit = rUnit
      if used > 0 then
        local total, _, sh, q = priceQty(ctx, c.out, used)
        if total and not sh then uUnit = math.max(rUnit, total / q) end
      end
      resale = (used * uUnit + (made - used) * rUnit) / made * c.avgOut
    end
    c.mats, c.resale, c.short = mats, resale, short
    c.net = ok and (mats - resale) or nil
    if yield and i % L.YIELD_EVERY == 0 then yield() end
  end
end

-- One DP over the skill points from..to and the tools held. paid[spell] = learning already paid. At each point the
-- tools the next recipes need can be got first (bought, or made once by a route recipe: no skill point counted);
-- a recipe that makes a tool adds it. → steps[s] = candidate index for the point s -> s+1, or nil and the first
-- unreachable skill
local function dp(ctx, from, to, paid, yield)
  local cands, bonus = ctx.cands, ctx.bonus
  local best = { [from] = { [ctx.start] = 0 } }
  local bestI, newAt, via = {}, {}, {}
  local provs = {}
  for P in pairs(ctx.provBits) do table.insert(provs, P) end
  table.sort(provs)
  local g = {}
  for s = from, to - 1 do
    local here = best[s]
    if not here or next(here) == nil then return nil, s - 1 end
    -- Tool obtains at s (only more bits: a few rounds reach every combination).
    via[s] = {}
    if #provs > 0 then
      for _ = 1, 8 do
        local changed = false
        local states = {}
        for st in pairs(here) do table.insert(states, st) end
        table.sort(states)
        for _, st in ipairs(states) do
          for _, P in ipairs(provs) do
            local b = ctx.provBits[P]
            if not subset(b, st) then
              local cost = obtainCost(ctx, P, s, st, paid)
              if cost then
                local st2, v = union(st, b), here[st] + cost
                if not here[st2] or v < here[st2] - 1e-9 then
                  here[st2], via[s][st2], changed = v, st, true
                end
              end
            end
          end
        end
        if not changed then break end
      end
    end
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
    local ng, nAt = {}, {}
    for st, base in pairs(here) do
      for i, c in ipairs(cands) do
        if c.net and (not allow or allow[c.spell]) and subset(c.need, st) then
          local p = L.Chance(c.r, s, bonus, c.min)
          if p > 0 then
            local step = c.net / p
            local st2 = union(st, c.gives)
            local v, pre = base + (paid[c.spell] and 0 or c.acq) + step, st
            if st2 == st then
              local cont = g[st] and g[st][i]
              if cont and cont + step <= v then v, pre = cont + step, false end
            end
            ng[st2] = ng[st2] or {}
            nAt[st2] = nAt[st2] or {}
            local old = ng[st2][i]
            if not old or v < old then ng[st2][i], nAt[st2][i] = v, pre end
          end
        end
      end
    end
    local nb, nI = {}, {}
    for st2, row in pairs(ng) do
      for i, v in pairs(row) do
        if not nb[st2] or v < nb[st2] or (v == nb[st2] and i < nI[st2]) then nb[st2], nI[st2] = v, i end
      end
    end
    g, newAt[s], best[s + 1], bestI[s + 1] = ng, nAt, nb, nI
    if yield and (s - from) % L.YIELD_EVERY == L.YIELD_EVERY - 1 then yield() end
  end
  local st, top
  for k, v in pairs(best[to] or {}) do
    if not top or v < top or (v == top and k < st) then st, top = k, v end
  end
  if not st then return nil, to - 1 end
  -- Back from the target: the recipe that reached (s+1, st); it continued (same recipe and tools at s) unless it
  -- started anew from the tools pre (then the obtains at s lead back to the state reached at s).
  local steps = {}
  local i = bestI[to][st]
  for s = to - 1, from, -1 do
    steps[s] = i
    local pre = newAt[s][st][i]
    if pre ~= false then
      st = pre
      while via[s][st] do st = via[s][st] end
      if s > from then i = bestI[s][st] end
    end
  end
  return steps
end

-- Runs of one recipe over consecutive points (split at `cut` skills, the rank caps, when given):
-- { i, from, to, crafts }
local function runsOf(ctx, from, to, steps, cut)
  local runs, cur = {}, nil
  for s = from, to - 1 do
    local i = steps[s]
    local c = ctx.cands[i]
    if not cur or cur.i ~= i or (cut and cut[s] and s ~= from) then
      cur = { i = i, from = s, to = s, crafts = 0 }
      table.insert(runs, cur)
    end
    cur.to = s + 1
    cur.crafts = cur.crafts + 1 / L.Chance(c.r, s, ctx.bonus, c.min)
  end
  return runs
end

-- The route walked in order with its own stock: a reagent comes first from what earlier steps made (no cost), the
-- rest is bought; outputs go to the stock and what is left at the end is sold. A tool a step needs and does not
-- hold is taken from the stock, else bought or made once (a tool step). → w, or nil (a tool cannot be got)
local function walk(ctx, runs)
  local stock, held = {}, {}
  for P in pairs(ctx.owned) do held[P] = true end
  local w = { segs = {}, Qbuy = {}, Qin = {}, Qout = {}, paid = {}, order = {}, toolBuys = {} }
  local state = ctx.start
  local function recompute()
    state = 0
    for P in pairs(held) do state = union(state, ctx.provBits[P] or 0) end
  end
  local function inStock(id)
    local n = 0
    for _, lot in ipairs(stock[id] or {}) do n = n + lot.q end
    return n
  end
  local function take(id, q)
    local got, lots = 0, stock[id]
    while lots and lots[1] and got < q - 1e-9 do
      local lot = lots[1]
      local t = math.min(lot.q, q - got)
      lot.q, got = lot.q - t, got + t
      if lot.q <= 1e-9 then table.remove(lots, 1) end
    end
    return got
  end
  local function learn(seg, c)
    if not w.paid[c.spell] then
      w.paid[c.spell] = true
      table.insert(w.order, seg.i)
      seg.acqCost, seg.first = c.acq, true
    else
      seg.acqCost = 0
    end
  end
  local function craft(seg, c, n, toHeld)
    seg.own, seg.buy, seg.gross = {}, {}, {}
    for _, rg in ipairs(c.r.reagents) do
      local id, q = rg[1], rg[2] * n
      w.Qin[id] = (w.Qin[id] or 0) + q
      seg.gross[id] = (seg.gross[id] or 0) + q
      local own = take(id, q)
      if own < q - 1e-9 and held[id] and not ctx.owned[id] then
        -- a tool the route got (a Runed Copper Rod) used up as a reagent (in the Runed Silver Rod)
        held[id] = nil
        own = own + math.min(1, q - own)
        recompute()
      end
      seg.own[id] = (seg.own[id] or 0) + own
      if q - own > 1e-9 then
        seg.buy[id] = (seg.buy[id] or 0) + q - own
        w.Qbuy[id] = (w.Qbuy[id] or 0) + q - own
      end
    end
    if c.out and c.avgOut > 0 then
      local q = c.avgOut * n
      if toHeld then
        held[c.out] = true
        recompute()
        q = q - 1
      end
      if q > 1e-9 then
        w.Qout[c.out] = (w.Qout[c.out] or 0) + q
        stock[c.out] = stock[c.out] or {}
        table.insert(stock[c.out], { seg = seg, q = q })
      end
    end
  end
  local provs = {}
  for P in pairs(ctx.provBits) do table.insert(provs, P) end
  table.sort(provs)
  for _, run in ipairs(runs) do
    local c = ctx.cands[run.i]
    local tools = {}
    -- (repeated: a tool's maker may itself need another of the step's tools)
    for _ = 1, 4 do
      if subset(c.need, state) then break end
      local bit = 1
      while bit <= c.need do
        if has(c.need, bit) and not has(state, bit) then
          -- from the stock (made by an earlier step), else the cheapest provider bought or made once
          local got
          for _, P in ipairs(provs) do
            if not got and has(ctx.provBits[P], bit) and inStock(P) >= 1 - 1e-6 then
              take(P, 1)
              held[P], got = true, P
              table.insert(tools, { id = P, how = "made earlier" })
            end
          end
          local bestCost, bestP, bestBy
          if not got then
            for _, P in ipairs(provs) do
              if has(ctx.provBits[P], bit) then
                local cost, by = obtainCost(ctx, P, run.from, state, w.paid)
                if cost and (not bestCost or cost < bestCost) then bestCost, bestP, bestBy = cost, P, by end
              end
            end
          end
          if bestP then
            local seg = { tool = true, toolItem = bestP, from = run.from, to = run.from, crafts = 0, acqCost = 0,
              own = {}, buy = {}, gross = {} }
            if bestBy then
              local tc = ctx.cands[bestBy]
              seg.i, seg.crafts = bestBy, 1
              learn(seg, tc)
              craft(seg, tc, 1, true)
            else
              local cost, src, node = toolBuy(ctx, bestP)
              seg.toolCost, seg.toolSrc, seg.toolNode = cost, src, node
              w.toolBuys[bestP] = (w.toolBuys[bestP] or 0) + 1
              held[bestP] = true
            end
            table.insert(w.segs, seg)
            table.insert(tools, { id = bestP, how = bestBy and "made" or "bought" })
          end
          recompute()
        end
        bit = bit * 2
      end
    end
    if not subset(c.need, state) then return nil end
    if c.need > 0 then
      -- the other tools this step uses that the route already holds
      for _, P in ipairs(provs) do
        local listed = false
        for _, t in ipairs(tools) do listed = listed or t.id == P end
        if held[P] and not listed then
          local useful, bit = false, 1
          while bit <= c.need do
            if has(c.need, bit) and has(ctx.provBits[P], bit) then useful = true end
            bit = bit * 2
          end
          if useful then table.insert(tools, { id = P, how = ctx.owned[P] and "in your bags" or "held" }) end
        end
      end
    end
    local seg = { i = run.i, from = run.from, to = run.to, crafts = run.crafts, tools = tools }
    learn(seg, c)
    craft(seg, c, run.crafts, false)
    table.insert(w.segs, seg)
  end
  w.left = {}
  for id, lots in pairs(stock) do
    local n = 0
    for _, lot in ipairs(lots) do n = n + lot.q end
    if n > 1e-9 then w.left[id] = n end
  end
  w.stock = stock
  return w
end

-- Prices a walked route: what it buys on the ladder (at the total quantity), tools bought, the leftover outputs sold.
-- Each segment gets its mats (own stock at 0) and its share of the resale (its units left at the end).
local function price(ctx, w)
  local unit, src, short, shortQty = {}, {}, {}, 0
  local mats, resale, toolCost = 0, 0, 0
  for id, q in pairs(w.Qin) do
    local qb = w.Qbuy[id] or 0
    local total, node, sh, qq, sq = priceQty(ctx, id, qb > 1e-9 and qb or q)
    if not total then
      if qb > 1e-9 then return nil end
    else
      unit[id], src[id] = total / qq, node
      if qb > 1e-9 then
        mats = mats + unit[id] * qb
        if sh then
          short[id] = math.min(sq, qb)
          shortQty = shortQty + short[id]
        end
      end
    end
  end
  local resaleOf = {}
  for id, q in pairs(w.left) do
    local total, nAH, nV = L.Resale(id, q)
    resaleOf[id] = { total = total, q = q, ah = nAH, vendor = nV }
    resale = resale + total
  end
  for _, seg in ipairs(w.segs) do
    seg.mats, seg.resale = seg.toolCost or 0, 0
    toolCost = toolCost + (seg.toolCost or 0)
    for id, q in pairs(seg.buy or {}) do seg.mats = seg.mats + q * (unit[id] or 0) end
  end
  for id, lots in pairs(w.stock) do
    local ro = resaleOf[id]
    for _, lot in ipairs(lots) do
      lot.seg.left = (lot.seg.left or 0) + lot.q
      if ro and ro.q > 0 then lot.seg.resale = lot.seg.resale + ro.total * lot.q / ro.q end
    end
  end
  w.unit, w.src, w.short, w.shortQty, w.resaleOf = unit, src, short, shortQty, resaleOf
  w.mats, w.resale, w.toolCost = mats + toolCost, resale, toolCost
  return w
end

-- The real cost of a route: walked with its own stock, priced as a whole. → evaluation, or nil (a tool it needs
-- cannot be got, or a reagent has no source)
local function evaluate(ctx, from, to, steps)
  local runs = runsOf(ctx, from, to, steps)
  local w = walk(ctx, runs)
  if not w or not price(ctx, w) then return nil end
  local crafts = {}
  for _, run in ipairs(runs) do crafts[run.i] = (crafts[run.i] or 0) + run.crafts end
  local acq = 0
  for _, i in ipairs(w.order) do acq = acq + ctx.cands[i].acq end
  local real = w.mats + acq - w.resale
  return { steps = steps, crafts = crafts, Qin = w.Qin, Qbuy = w.Qbuy, Qout = w.Qout, left = w.left, unit = w.unit,
    src = w.src, short = w.short, resaleOf = w.resaleOf, mats = w.mats, resale = w.resale, acq = acq, real = real,
    score = real + w.shortQty * L.SHORT_PENALTY, order = w.order, walk = w }
end

local function signature(from, to, steps)
  local parts = {}
  for s = from, to - 1 do parts[#parts + 1] = steps[s] end
  return table.concat(parts, ",")
end

L.STARTS = 2         -- fixed-point routes the local search starts from
L.MAX_SPAN = 10      -- breakpoints a window may span
L.MOVE_EVALS = 30   -- routes priced exactly per local-search round (the windows with the best estimated saving)

-- The grid points around a quantity (exact up to 20, then ~15% apart), so the estimates reuse cached prices.
local GRID = { 20 }
while GRID[#GRID] < L.UNLIMITED do GRID[#GRID + 1] = math.ceil(GRID[#GRID] * 1.15) end
local function gridAround(Q)
  if Q <= 20 then
    local q = math.max(1, math.ceil(Q - 1e-9))
    return q, q
  end
  local lo, hi = 1, #GRID
  while hi - lo > 1 do
    local mid = math.floor((lo + hi) / 2)
    if GRID[mid] < Q then lo = mid else hi = mid end
  end
  return GRID[lo], GRID[hi]
end

-- Estimated total for Q of a reagent (short units penalised): the cached prices at the grid points around Q,
-- interpolated. → copper, or nil (no source)
local function estQty(ctx, id, Q)
  if Q <= 1e-9 then return 0 end
  local lo, hi = gridAround(Q)
  local t1, _, _, q1, s1 = priceQty(ctx, id, lo)
  if not t1 then return nil end
  local v1 = t1 + s1 * L.SHORT_PENALTY
  if hi == lo then return v1 * Q / q1 end
  local t2, _, _, q2, s2 = priceQty(ctx, id, hi)
  local v2 = t2 + s2 * L.SHORT_PENALTY
  return v1 + (Q - q1) * (v2 - v1) / (q2 - q1)
end

L.STEP_EDGES = 4   -- AH price-step boundaries per reagent used as window edges

-- The cumulative quantities at which an item's AH price steps end (the first L.STEP_EDGES), cached per run.
local function stepEnds(ctx, id)
  ctx.stepEnds = ctx.stepEnds or {}
  local t = ctx.stepEnds[id]
  if t then return t end
  t = {}
  local p = ns.Scanner.Price(id)
  if p then
    local flat = p.steps
    if not flat then
      flat = {}
      for _, st in ipairs(p.ladder or {}) do flat[#flat + 1], flat[#flat + 2] = st[1], st[2] end
    end
    local Q = 0
    for j = 2, math.min(#flat, 2 * L.STEP_EDGES), 2 do
      Q = Q + flat[j]
      t[#t + 1] = Q
    end
  end
  ctx.stepEnds[id] = t
  return t
end

-- Local search on a priced route. The DP prices a recipe for all of its orange and yellow points, so one with a thin
-- reagent looks dear even where the route needs only a few crafts of it. A move gives one recipe a window of points:
-- any two breakpoints (the route's run edges, the points where its use of a reagent reaches the end of an AH price
-- step, the rank caps, the recipe's own learn, yellow, green and grey points), across runs. Every window is estimated (the recipe's reagents at its crafts there against what the route
-- spends on those points at its unit prices); the best few are priced exactly as whole routes, and the cheapest
-- route that beats the current one is kept; then again. → the best evaluation
local function improve(ctx, e, yield)
  local from, to, bonus, cands = ctx.from, ctx.to, ctx.bonus, ctx.cands
  local sums = {}   -- [j] = { n = prefix expected crafts, bad = prefix unusable points }
  local function prefix(j)
    local t = sums[j]
    if t then return t end
    local c = cands[j]
    t = { n = { [from] = 0 }, bad = { [from] = 0 } }
    for pt = from, to - 1 do
      local allow = ctx.fixed and ctx.fixed[pt]
      local p = L.Chance(c.r, pt, bonus, c.min)
      local ok = p > 0 and not (allow and not allow[c.spell])
      t.n[pt + 1] = t.n[pt] + (ok and 1 / p or 0)
      t.bad[pt + 1] = t.bad[pt] + (ok and 0 or 1)
    end
    sums[j] = t
    return t
  end
  -- A recipe's n crafts over the points a..b: its reagents on top of what the route buys without those points, its
  -- outputs on top of what it sells without them. use/made: the route's prefix sums per item.
  local use, made
  local function without(sums, id, a, b)
    local t = sums[id]
    return t and (t[b] - t[a]) or 0
  end
  local function estimate(c, n, a, b)
    local v = 0
    for _, rg in ipairs(c.r.reagents) do
      local id = rg[1]
      local B = math.max(0, (e.Qbuy[id] or 0) - without(use, id, a, b))
      local after, before = estQty(ctx, id, B + rg[2] * n), estQty(ctx, id, B)
      if not after or not before then return nil end
      v = v + after - before
    end
    if c.out and c.avgOut > 0 then
      local L0 = math.max(0, (e.left[c.out] or 0) - without(made, c.out, a, b))
      v = v - (L.Resale(c.out, L0 + c.avgOut * n) - L.Resale(c.out, L0))
    end
    return v
  end
  local caps = {}
  for _, cap in ipairs(L.CAPS) do caps[#caps + 1] = cap end
  local tries = 0
  for _ = 1, L.MAX_MOVES do
    -- The route's cost so far (each run's net per craft as priced, short units penalised), and its run edges.
    local cur, edges, per = { [from] = 0 }, { from, to }, {}
    for _, seg in ipairs(e.walk.segs) do
      if not seg.tool and seg.crafts > 0 then
        local v = seg.mats - seg.resale
        for id, q in pairs(seg.buy) do
          local sq = e.short[id]
          if sq then v = v + q * sq / e.Qbuy[id] * L.SHORT_PENALTY end
        end
        for pt = seg.from, seg.to - 1 do per[pt] = v / seg.crafts end
      end
    end
    use, made = {}, {}
    local function add(sums, id, pt, q)
      local t = sums[id]
      if not t then
        t = {}
        for x = from, to do t[x] = 0 end
        sums[id] = t
      end
      for x = pt + 1, to do t[x] = t[x] + q end
    end
    for pt = from, to - 1 do
      local i = e.steps[pt]
      local ci = cands[i]
      if pt > from and e.steps[pt - 1] ~= i then edges[#edges + 1] = pt end
      local k = 1 / L.Chance(ci.r, pt, bonus, ci.min)
      cur[pt + 1] = cur[pt] + (per[pt] or 0) * k
      for _, rg in ipairs(ci.r.reagents) do add(use, rg[1], pt, rg[2] * k) end
      if ci.out and ci.avgOut > 0 then add(made, ci.out, pt, ci.avgOut * k) end
    end
    for id, t in pairs(use) do
      for _, Q in ipairs(stepEnds(ctx, id)) do
        for pt = from, to - 1 do
          if t[pt] < Q and t[pt + 1] >= Q then
            edges[#edges + 1] = pt + 1
            break
          end
        end
      end
    end
    -- What the route saves at the margin without the points a..b (its bill less their reagents, less the resale of
    -- their outputs), per window; the run averages above miss a recipe's dear last units.
    local freed = {}
    local function release(a, b)
      local key = a * 10000 + b
      local v = freed[key]
      if v then return v end
      v = 0
      for id, t in pairs(use) do
        local w = t[b] - t[a]
        if w > 1e-9 then
          local Q = e.Qbuy[id] or 0
          local x, y = estQty(ctx, id, Q), estQty(ctx, id, math.max(0, Q - w))
          if x and y then v = v + x - y end
        end
      end
      for id, t in pairs(made) do
        local w = t[b] - t[a]
        local l = e.left[id] or 0
        if w > 1e-9 and l > 1e-9 then v = v - (L.Resale(id, l) - L.Resale(id, math.max(0, l - w))) end
      end
      freed[key] = v
      return v
    end
    local moves = {}
    for j, c in ipairs(cands) do
      local lo, hi = math.max(from, c.min), math.min(to, c.r.trivHi)
      if c.net and lo < hi then
        local t = prefix(j)
        local yellowEnd = c.r.trivLo and math.floor((c.r.trivLo + c.r.trivHi) / 2)
        local set, pts = {}, {}
        for _, list in ipairs({ edges, caps, { lo, hi, c.r.trivLo or lo, yellowEnd or lo } }) do
          for _, x in ipairs(list) do
            if x >= lo and x <= hi and not set[x] then
              set[x] = true
              pts[#pts + 1] = x
            end
          end
        end
        table.sort(pts)
        local mine = { [from] = 0 }
        for pt = from, to - 1 do mine[pt + 1] = mine[pt] + (e.steps[pt] == j and 1 or 0) end
        for ia = 1, #pts - 1 do
          local a = pts[ia]
          for ib = ia + 1, math.min(#pts, ia + L.MAX_SPAN) do
            local b = pts[ib]
            if t.bad[b] - t.bad[a] > 0 then break end
            if mine[b] - mine[a] < b - a then
              local n = t.n[b] - t.n[a]
              local est = estimate(c, n, a, b)
              est = est and est + (e.crafts[j] and 0 or c.acq)
              local saving = est and math.max(cur[b] - cur[a], release(a, b)) - est
              if saving and saving > 0 then moves[#moves + 1] = { j = j, a = a, b = b, saving = saving } end
            end
          end
        end
      end
      if yield and j % L.YIELD_EVERY == 0 then yield() end
    end
    table.sort(moves, function(x, y) return x.saving > y.saving end)
    local better
    for k = 1, math.min(#moves, L.MOVE_EVALS) do
      local mv = moves[k]
      local steps = {}
      for pt = from, to - 1 do steps[pt] = (pt >= mv.a and pt < mv.b) and mv.j or e.steps[pt] end
      local e2 = evaluate(ctx, from, to, steps)
      tries = tries + 1
      if e2 and e2.score < (better or e).score - 0.5 then better = e2 end
      if yield and tries % 5 == 0 then yield() end
    end
    if not better then break end
    better.pass, better.moved = e.pass, (e.moved or 0) + 1
    e = better
  end
  return e
end

L.LAGRANGE_PASSES = 20

-- Shadow prices for thin reagents (Lagrangian relaxation of the supply caps). Each candidate is priced at the
-- route's quantities (reagents at their ladder price there, up to the supply; outputs at their resale there, or what
-- buying them would cost where the route buys them), plus lam[id] per unit of each reagent the AH, vendors and
-- crafting cannot cover in full. lam rises while the route needs more than the supply and decays while it does not,
-- so the DP moves a thin reagent to the recipes that gain most from it (a single move cannot: the other users must
-- give it up at the same time). Every route is priced exactly; → the cheapest evaluation
local function lagrange(ctx, best, yield)
  local from, to = ctx.from, ctx.to
  local lam, q, left = {}, {}, {}
  for id, n in pairs(best.Qbuy) do q[id] = n end
  for id, n in pairs(best.left) do left[id] = n end
  local function unitAt(id, Q)
    local cap = supplyCap(ctx, id)
    local total, _, _, qq = priceQty(ctx, id, math.max(1, math.min(Q, cap)))
    if not total then return nil end
    return total / qq, cap
  end
  local e = best
  for k = 1, L.LAGRANGE_PASSES do
    for i, c in ipairs(ctx.cands) do
      local mats, ok = 0, true
      for _, rg in ipairs(c.r.reagents) do
        local u, cap = unitAt(rg[1], q[rg[1]] or rg[2])
        if not u then
          ok = false
          break
        end
        mats = mats + rg[2] * (u + (lam[rg[1]] or 0) + (cap < 1 and L.SHORT_PENALTY or 0))
      end
      local resale = 0
      if c.out and c.avgOut > 0 then
        local n = left[c.out] or 0
        local unit = n > 0 and L.Resale(c.out, n) / n or L.ResaleUnit(c.out)
        if (q[c.out] or 0) > 0 then
          local u = unitAt(c.out, q[c.out])
          if u then unit = math.max(unit, u + (lam[c.out] or 0)) end
        end
        resale = unit * c.avgOut
      end
      c.mats, c.resale, c.short = mats, resale, false
      c.net = ok and (mats - resale) or nil
      if yield and i % L.YIELD_EVERY == 0 then yield() end
    end
    local steps = dp(ctx, from, to, {}, yield)
    e = steps and evaluate(ctx, from, to, steps)
    if not e then break end
    if e.score < best.score - 0.5 then
      e.pass = best.pass
      best = e
    end
    local step = 2 / (k + 1)
    local seen = {}
    for id, n in pairs(e.Qbuy) do
      seen[id] = true
      local cap = supplyCap(ctx, id)
      if cap < L.UNLIMITED and cap >= 1 then
        local u = unitAt(id, cap) or 0
        if n > cap + 1e-6 then
          local l = lam[id] or 0
          lam[id] = math.max(l * 1.6, l + step * math.max(u, 1) * math.min(4, (n - cap) / cap * 4 + 0.5))
        elseif lam[id] then
          lam[id] = lam[id] * (1 - step / 2)
        end
      end
    end
    for id, v in pairs(lam) do
      if not seen[id] then lam[id] = v * (1 - step / 2) end
    end
    local wgt = 1 / (k + 1)
    for _, side in ipairs({ { q, e.Qbuy }, { left, e.left } }) do
      local avg, now = side[1], side[2]
      for id, n in pairs(avg) do avg[id] = n * (1 - wgt) end
      for id, n in pairs(now) do avg[id] = (avg[id] or 0) + n * wgt end
    end
  end
  return best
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

-- The solver's context for one profession from..to: the candidates, the reagent pricing and the tools.
local function newCtx(line, from, to, wo)
  local ctx = { bonus = L.PerkBonus(wo), priced = {}, nodes = {}, caps = {}, from = from, to = to,
    solve = PL.NewSolver(PL.KnownUsable, PL.ProducersOf(PL.AllSpells())), cands = candidates(line) }
  for _, c in ipairs(ctx.cands) do c.solo = soloCrafts(c, from, to, ctx.bonus) end
  setupTools(ctx)
  return ctx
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

  local ctx = newCtx(line, from, to, wo)
  res.candidates = #ctx.cands
  ctx.fixed, ctx.fixedMiss = opts.fixed, {}
  local bestEval
  res.passes = 0
  -- Four fixed points: average or marginal reagent prices, and a recipe's own quantity priced in full or only up to
  -- the supply (a thin reagent priced for crafts the route never makes rules out a recipe it needs a little of).
  -- None always wins, and the local search goes furthest from different starts: the best L.STARTS distinct routes
  -- they find are improved, the cheapest kept.
  local starts = {}
  for _, mode in ipairs({ { false, false }, { true, false }, { false, true }, { true, true } }) do
    ctx.marginal, ctx.capSolo = mode[1], mode[2]
    local prev, lastSig, modeBest
    for pass = 1, L.MAX_PASSES do
      priceCandidates(ctx, prev, yield)
      local steps, gap = dp(ctx, from, to, {}, yield)
      if not steps then
        res.gap = gap
        break
      end
      local e = evaluate(ctx, from, to, steps)
      if not e then break end
      -- Recipes the route uses twice in separate runs paid twice in the DP: solve again with them paid for.
      local paid = {}
      for _, i in ipairs(e.order) do paid[ctx.cands[i].spell] = true end
      local steps2 = dp(ctx, from, to, paid, yield)
      local e2 = steps2 and evaluate(ctx, from, to, steps2)
      if e2 and e2.score < e.score then e = e2 end
      e.pass = pass
      if not modeBest or e.score < modeBest.score then modeBest = e end
      local sig = signature(from, to, e.steps)
      res.passes = res.passes + 1
      if sig == lastSig then break end
      lastSig, prev = sig, e
    end
    if res.gap then break end
    if modeBest then starts[#starts + 1] = modeBest end
  end
  if not res.gap then
    table.sort(starts, function(a, b) return a.score < b.score end)
    local seen, n = {}, 0
    for _, e in ipairs(starts) do
      local sig = signature(from, to, e.steps)
      if not seen[sig] and n < L.STARTS then
        seen[sig], n = true, n + 1
        e = improve(ctx, e, yield)
        if not bestEval or e.score < bestEval.score then bestEval = e end
      end
    end
  end
  if not res.gap and not bestEval then
    table.insert(res.notes, "No route: a tool the recipes need cannot be bought or made.")
    return res
  end
  if res.gap then
    local note = string.format("No usable recipe gives a skill point at %d (none learnable on this route, or their "
      .. "reagents have no source): the route stops there.", res.gap)
    local n = L.IgnoredAt(line, res.gap)
    if n > 0 then
      note = note .. string.format(" (%d ignored recipe%s could fill this: Settings... > Ignored)", n,
        n == 1 and "" or "s")
    end
    if res.gap <= from then
      table.insert(res.notes, note)
      return res
    end
    local r2 = L.Solve({ line = line, from = from, to = res.gap, wo = wo, woSrc = woSrc }, yield)
    r2.woSrc = woSrc
    table.insert(r2.notes, note)
    return r2
  end
  local lag = lagrange(ctx, bestEval, yield)
  if lag ~= bestEval then bestEval = improve(ctx, lag, yield) end
  res.moves = bestEval.moved or 0
  L.BuildRows(res, ctx, bestEval)
  if opts.fixed then
    res.fixedMiss = {}
    for pt in pairs(ctx.fixedMiss) do table.insert(res.fixedMiss, pt) end
    table.sort(res.fixedMiss)
  end
  return res
end

-- Rows: the route walked in order (runs of one recipe split at the rank caps), the tools it gets where it gets
-- them, and the training rows where it is bought.
function L.BuildRows(res, ctx, e)
  local from, to = res.from, res.to
  local cut = {}
  for _, t in ipairs(res.training) do cut[t.cap] = true end
  local w = walk(ctx, runsOf(ctx, from, to, e.steps, cut))
  w = w and price(ctx, w) or e.walk
  local rows, pending = {}, {}
  for _, t in ipairs(res.training) do table.insert(pending, t) end
  table.sort(pending, function(a, b) return a.cap < b.cap end)
  local function flush(at)
    while pending[1] and pending[1].cap <= at do
      local t = table.remove(pending, 1)
      local cost = t.cost or 0
      table.insert(rows, { train = true, tier = t.tier, from = t.cap, to = t.cap, name = "Train "
        .. (TIER_NAME[t.tier] or t.tier), mats = 0, resale = 0, acqCost = cost, net = cost, acqText = t.text,
        crafts = 0, unknown = t.unknown })
    end
  end
  local assumed, assumedList = {}, {}
  for _, seg in ipairs(w.segs) do
    flush(seg.from)
    local row
    if not seg.i then
      row = { tool = true, bought = true, out = seg.toolItem, from = seg.from, to = seg.from, crafts = 0,
        name = "Get " .. Util.ItemName(seg.toolItem), mats = seg.mats, resale = 0, acqCost = 0, first = true,
        acqText = "Buy (" .. (L.SRC_NAME[seg.toolSrc] or "?") .. ")", toolSrc = seg.toolSrc, reagents = {} }
    else
      local c = ctx.cands[seg.i]
      row = { i = seg.i, rspell = c.spell, name = c.r.name, from = seg.from, to = seg.to, crafts = seg.crafts,
        color = PL.ColorAt(seg.from, c.r), acqText = c.acqText, acqHow = c.acqHow, acqItem = c.acqItem,
        acqCost = seg.acqCost, first = seg.first, out = c.out, tool = seg.tool, tools = seg.tools, mats = seg.mats,
        resale = seg.resale, reagents = {}, noOut = c.out == nil }
      for _, rg in ipairs(c.r.reagents) do
        local id = rg[1]
        local q, own, buy = rg[2] * seg.crafts, math.min(seg.own[id] or 0, rg[2] * seg.crafts), 0
        buy = math.max(0, q - own)
        local node = w.src[id]
        local short = buy > 1e-9 and w.short[id] or nil
        if short then row.short = true end
        table.insert(row.reagents, { id = id, qty = q, own = own > 1e-9 and own or nil, unit = w.unit[id] or 0,
          src = buy > 1e-9 and node and node.src or (buy <= 1e-9 and "own" or nil), spell = node and node.spell,
          short = short, est = node and node.est or nil })
      end
      if c.out then
        row.outQty = seg.tool and 1 or c.avgOut * seg.crafts
        row.left = seg.left or 0
        local ro = w.resaleOf[c.out]
        if ro then row.resaleAH, row.resaleVendor = ro.ah, ro.vendor end
      end
      for _, k in ipairs(toolKeys(c.r)) do
        if not ctx.keyBit[k] and not assumed[k] then
          assumed[k] = true
          table.insert(assumedList, L.ToolName(k))
        end
      end
    end
    row.mats, row.resale, row.acqCost, row.crafts = row.mats or 0, row.resale or 0, row.acqCost or 0, row.crafts or 0
    row.net = row.mats + row.acqCost - row.resale
    table.insert(rows, row)
  end
  flush(to - 1)
  local totals = { mats = 0, resale = 0, acq = 0, train = 0 }
  for idx, row in ipairs(rows) do
    row.idx, row.spell = idx, idx
    if row.train then
      totals.train = totals.train + row.acqCost
    else
      totals.mats, totals.resale, totals.acq = totals.mats + row.mats, totals.resale + row.resale,
        totals.acq + row.acqCost
    end
  end
  totals.upFront = totals.mats + totals.acq + totals.train
  totals.net = totals.upFront - totals.resale
  res.rows, res.totals, res.eval = rows, totals, e
  res.crafts = 0
  for _, row in ipairs(rows) do res.crafts = res.crafts + row.crafts end
  -- Shopping list: what the route buys (its own intermediates are not on it), as the solver buys it (AH leaves feed
  -- the Sniper), and the tools it buys.
  local shop, ahList = {}, {}
  local function leaves(node)
    for _, leaf in ipairs(PL.ShoppingList(node)) do
      if leaf.src == "ah" then table.insert(ahList, leaf) end
    end
  end
  for id, q in pairs(w.Qbuy) do
    local node = w.src[id]
    local e = { id = id, qty = math.ceil(q - 1e-9), cost = (w.unit[id] or 0) * q, src = node and node.src,
      short = w.short[id] or nil }
    table.insert(shop, e)
    if node then
      local _, full = priceQty(ctx, id, q)   -- short: what the AH, vendors and crafting can cover
      leaves(full or node)
      if full and full.src == "split" then
        e.split = { vendor = full.children[1].qty, ah = full.children[2].qty }
      end
    end
  end
  for _, seg in ipairs(w.segs) do
    if seg.toolCost then
      table.insert(shop, { id = seg.toolItem, qty = 1, cost = seg.toolCost, src = seg.toolSrc, tool = true })
      if seg.toolNode then leaves(seg.toolNode) end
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
  if #assumedList > 0 then
    table.sort(assumedList)
    table.insert(res.notes, "Tools assumed in your bags (none can be bought or made on this route): "
      .. table.concat(assumedList, ", ") .. ".")
  end
end

-- The model as plain tables (tools/level_optimal.py: the exact MILP check, offline only). The same numbers Solve
-- uses: the candidates with their chance per skill point, learning cost, reagents, output and tools; the training;
-- per tool its providers and one bought; per item its AH price steps, vendor unit price, the crafts the reagent
-- solver may use, the one-unit cost a short reagent is priced at, and its resale (vendor, AH value, AH cap).
-- opts: line, from, to, wo (as Solve). → model
function L.Model(opts)
  opts = opts or {}
  local line = opts.line or L.DefaultLine()
  local from = math.max(1, opts.from or ns.Professions.Rank(line) or 1)
  local wo = opts.wo
  if not wo then wo = L.PerkRank() end
  local training, to = L.Training(line, from, math.min(opts.to or L.MAX_SKILL, L.MAX_SKILL))
  local ctx = newCtx(line, from, to, wo)
  local m = { line = line, from = from, to = to, wo = wo, bonus = ctx.bonus, penalty = L.SHORT_PENALTY,
    training = {}, cands = {}, tools = {}, toolBuy = {}, owned = {}, items = {} }
  for _, t in ipairs(training) do
    table.insert(m.training, { tier = t.tier, cap = t.cap, cost = t.cost, unknown = t.unknown or false })
  end
  local queue, seen = {}, {}
  local function want(id)
    if id and not seen[id] then
      seen[id] = true
      table.insert(queue, id)
    end
  end
  for _, c in ipairs(ctx.cands) do
    local chance, reagents, need = {}, {}, {}
    for s = from, to - 1 do
      local p = L.Chance(c.r, s, ctx.bonus, c.min)
      if p > 0 then chance[s] = p end
    end
    for _, rg in ipairs(c.r.reagents) do
      table.insert(reagents, { rg[1], rg[2] })
      want(rg[1])
    end
    for _, k in ipairs(toolKeys(c.r)) do
      if ctx.keyBit[k] then table.insert(need, tostring(k)) end
    end
    want(c.out)
    table.insert(m.cands, { spell = c.spell, name = c.r.name, min = c.min, trivLo = c.r.trivLo, trivHi = c.r.trivHi,
      acq = c.acq, acqHow = c.acqHow, out = c.out, avgOut = c.avgOut, reagents = reagents, need = need,
      chance = chance })
  end
  local keys = {}
  for k in pairs(ctx.keyBit) do table.insert(keys, k) end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, k in ipairs(keys) do
    local provs = {}
    for _, P in ipairs(L.ToolProviders(k)) do
      if ctx.provBits[P] then
        table.insert(provs, P)
        want(P)
        local cost = toolBuy(ctx, P)
        if cost then m.toolBuy[P] = cost end
      end
    end
    table.insert(m.tools, { key = tostring(k), name = L.ToolName(k), providers = provs })
  end
  for P in pairs(ctx.owned) do table.insert(m.owned, P) end
  local producers = PL.ProducersOf(PL.AllSpells())
  local i = 1
  while queue[i] do
    local id = queue[i]
    i = i + 1
    local it = { crafts = {} }
    local p = ns.Scanner.Price(id)
    if p then
      local steps, flat = {}, p.steps
      if not flat then
        flat = {}
        for _, st in ipairs(p.ladder or {}) do flat[#flat + 1], flat[#flat + 2] = st[1], st[2] end
      end
      for j = 1, #flat, 2 do table.insert(steps, { flat[j], flat[j + 1] }) end
      it.ah = { qty = p.qty, steps = steps }
    end
    local unit, _, _, cap = ns.Pricing.VendorUnit(id)
    it.vendor, it.vendorCap = unit, cap
    for _, spell in ipairs(producers[id] or {}) do
      local r = PL.Recipe(spell)
      if PL.KnownUsable(spell, r) and not PL.Cooldown(r) then
        local reagents = {}
        for _, rg in ipairs(r.reagents) do
          table.insert(reagents, { rg[1], rg[2] })
          want(rg[1])
        end
        table.insert(it.crafts, { spell = spell, avgOut = PL.AvgOut(r), reagents = reagents })
      end
    end
    local one = ctx.solve(id, 1, 0, {})
    it.one = one and one.cost or nil
    local vendor, ah, cap = L.ResaleUnit(id)
    it.resale = { vendor = vendor, ah = ah, cap = cap }
    m.items[id] = it
  end
  return m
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
      wo, s.levelMinSold or 50, s.levelMinRate or 0.5, s.levelUndercut or 0.05, ns.Shelves.Share(), t or 0,
      ns.Ignore.Sig() }, ":") }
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

local LOG_COLORS = { "orange", "yellow", "green", "grey" }

-- stats[Working Overtime rank][colour] = { n, ups, p }; logs from before ranks were kept go to stats["?"].
local function log()
  ns.db.levelLog = ns.db.levelLog or { stats = {}, recent = {} }
  local stats = ns.db.levelLog.stats
  for _, color in ipairs(LOG_COLORS) do
    if stats[color] then
      stats["?"] = stats["?"] or {}
      stats["?"][color] = stats[color]
      stats[color] = nil
    end
  end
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
  local byRank = lg.stats[c.wo] or {}
  lg.stats[c.wo] = byRank
  local st = byRank[c.color] or { n = 0, ups = 0, p = 0 }
  byRank[c.color] = st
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

-- Learned vs model per Working Overtime rank and colour. → lines
function L.LogLines(out)
  local stats = ns.db and ns.db.levelLog and log().stats or {}
  local any = false
  local ranks = {}
  for k in pairs(stats) do
    if type(k) == "number" then table.insert(ranks, k) end
  end
  table.sort(ranks)
  if stats["?"] then table.insert(ranks, "?") end
  for _, wo in ipairs(ranks) do
    local head = false
    for _, color in ipairs(LOG_COLORS) do
      local st = stats[wo][color]
      if st and st.n > 0 then
        if not head then
          head = true
          table.insert(out, wo == "?" and "  Working Overtime rank not logged:"
            or string.format("  Working Overtime rank %d:", wo))
        end
        any = true
        table.insert(out, string.format("    %s%s|r: %d crafts, %d skill-ups (%d%%), model %d%%", COLOR_CODE[color],
          color, st.n, st.ups, math.floor(100 * st.ups / st.n + 0.5), math.floor(100 * st.p / st.n + 0.5)))
      end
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
  { key = "lmats", label = "Mats cost", width = 80, hint = "Reagents the step buys (what earlier steps made is "
    .. "used first, at no cost), priced on the route's total quantity (AH ladder, vendor or crafting); a tool row: "
    .. "the tool." },
  { key = "lresale", label = "Resale", width = 76, hint = "What the outputs later steps do not use sell for: the "
    .. "vendor price, or the AH (after cut, less the undercut) for liquid items up to one day of this realm's sales." },
  { key = "lnet", label = "Net", width = 80, hint = "Mats + learning - resale." },
  { key = "llearn", label = "Learn from", width = 200, hint = "Where the recipe (or rank) comes from and what it "
    .. "costs: known, trainer, an unlimited vendor or the AH." },
}

function L.SortValue(o, key)
  if key == "lrecipe" then return o.name or "" end
  if key == "lcrafts" then return o.crafts or 0 end
  if key == "lmats" then return o.mats or 0 end
  if key == "lresale" then return o.resale or 0 end
  if key == "lnet" then return o.net or 0 end
  if key == "llearn" then return o.acqCost or 0 end
  return o.idx or 0
end

local function craftsText(n)
  if n >= 10 then return tostring(math.floor(n + 0.5)) end
  return string.format("%.1f", n)
end

function L.CellText(o, key)
  if key == "lrange" then
    if o.train or (o.tool and (o.crafts or 0) <= 1) then return "@" .. (o.from or "?") end
    return (o.from or "?") .. "-" .. (o.to or "?")
  end
  if key == "lrecipe" then
    if o.train then return GREEN .. (o.name or "Train") .. (o.unknown and (ORANGE .. " ?|r") or "") .. "|r" end
    if o.bought then return GREY .. (o.name or "?") .. " (tool)|r" end
    return (COLOR_CODE[o.color] or "") .. (o.name or ("spell " .. tostring(o.rspell))) .. "|r" .. (o.tool and (GREY .. " (tool)|r")
      or "") .. (o.short and (ORANGE .. " !|r") or "")
  end
  if key == "lcrafts" then return (o.train or o.bought) and "" or craftsText(o.crafts or 0) end
  if key == "lmats" then return o.train and "" or Util.Money(o.mats or 0) end
  if key == "lresale" then
    if o.train then return "" end
    if o.noOut then return GREY .. "none|r" end
    if o.tool then return GREY .. "kept|r" end
    return Util.Money(o.resale or 0)
  end
  if key == "lnet" then
    local net = o.net or 0
    local m = Util.Money(net)
    return net < 0 and (GREEN .. m .. "|r") or m
  end
  if key == "llearn" then
    if o.train or o.first then return o.acqText or "" end
    return GREY .. (o.acqText or "") .. " (paid above)|r"
  end
  return ""
end

local SRC_NAME = { ah = "AH", vendor = "vendor", craft = "craft", own = "made earlier on the route",
  split = "vendor (limited stock) + AH" }
L.SRC_NAME = SRC_NAME

function L.OptionLines(o, out)
  if o.train then
    table.insert(out, o.name .. " at " .. o.from .. ": " .. (o.acqText or ""))
    if o.unknown then table.insert(out, ORANGE .. "Its cost is not in the data: counted as 0.|r") end
    return
  end
  if o.bought then
    table.insert(out, string.format("%s at %d: %s (%s), kept as a tool", o.name, o.from, Util.Money(o.mats),
      SRC_NAME[o.toolSrc] or "?"))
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
    local ign = ns.Ignore.Count()
    if ign > 0 then
      table.insert(out, string.format("Ignored recipes: %d, never used (Settings... > Ignored)", ign))
    end
    for _, n in ipairs(res.notes or {}) do table.insert(out, ORANGE .. n .. "|r") end
    if res.shop and #res.shop > 0 then
      table.insert(out, "")
      table.insert(out, "|cffffd100Shopping list (whole route)|r")
      for _, e in ipairs(res.shop) do
        local from = SRC_NAME[e.src] or "?"
        if e.split then
          from = string.format("vendor %d%s + AH %d", e.split.vendor, ns.Pricing.LimitedText(e.id), e.split.ah)
        elseif e.src == "vendor" then
          from = from .. ns.Pricing.LimitedText(e.id)
        end
        table.insert(out, string.format("  %d x %s: %s (%s)%s%s", e.qty, Util.ItemText(e.id), Util.Money(e.cost),
          from, e.tool and " tool" or "", e.short and (ORANGE .. " not enough supply|r") or ""))
      end
    end
    table.insert(out, "")
    table.insert(out, "|cffffd100Skill-up chance: logged crafts vs the model|r")
    L.LogLines(out)
    table.insert(out, "")
    table.insert(out, GREY .. "Chance model: orange 100%, yellow/green (grey - skill) / (grey - yellow), plus Working "
      .. "Overtime; unverified on Forever (the log above checks it). Outputs later steps use as reagents are taken "
      .. "from your own stock (bought only for the rest); only what is left is sold. Tools (rods, hammers, spanners) "
      .. "are bought or made once, where the route first needs them. Cooldown recipes are not used.|r")
    return table.concat(out, "\n")
  end
  L.OptionLines(o, out)
  if o.train or o.bought then return table.concat(out, "\n") end
  if o.tools and #o.tools > 0 then
    local t = {}
    for _, tl in ipairs(o.tools) do table.insert(t, Util.ItemText(tl.id) .. " (" .. tl.how .. ")") end
    table.insert(out, "Tools: " .. table.concat(t, ", "))
  end
  table.insert(out, "Learn: " .. (o.acqText or "?") .. (o.first and "" or " (paid at an earlier step)"))
  table.insert(out, GREY .. "Cannot or will not learn it? Ignore this recipe (the button above, or right-click the "
    .. "row) and the route is worked out without it.|r")
  table.insert(out, "")
  table.insert(out, "|cffffd100Reagents for this step|r")
  for _, rg in ipairs(o.reagents or {}) do
    local how = SRC_NAME[rg.src] or "?"
    if rg.src == "craft" and rg.spell and ns.Recipes[rg.spell] then how = "craft: " .. ns.Recipes[rg.spell].name end
    if rg.src == "own" then
      table.insert(out, string.format("  %s x %s: made earlier on the route", craftsText(rg.qty), Util.ItemText(rg.id)))
    else
      table.insert(out, string.format("  %s x %s: %s each (%s)%s%s%s", craftsText(rg.qty), Util.ItemText(rg.id),
        Util.Money(math.floor(rg.unit + 0.5)), how, rg.own and (", " .. craftsText(rg.own) .. " made earlier") or "",
        rg.est and " ~" or "", rg.short and (ORANGE .. " not enough supply|r") or ""))
    end
  end
  table.insert(out, "")
  if o.noOut then
    table.insert(out, "Output: none to sell (an enchant), resale 0.")
  elseif o.tool then
    table.insert(out, "Output: " .. Util.ItemText(o.out) .. ", kept as a tool.")
  elseif o.out then
    local used = o.outQty - (o.left or 0)
    table.insert(out, string.format("Output: ~%s x %s%s, resale %s", craftsText(o.outQty), Util.ItemText(o.out),
      used > 0.05 and (", ~" .. craftsText(used) .. " used by later steps") or "", Util.Money(o.resale)))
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
  local ign = ns.Ignore.Count()
  return string.format("%s %d-%d: up front %s, resale %s, net %s  |  WO %d (%s)%s  |  %s", Util.LineName(res.line),
    res.from, res.to, Util.Money(res.totals.upFront), Util.Money(res.totals.resale), Util.Money(res.totals.net),
    res.wo or 0, res.woSrc or "?", ign > 0 and string.format("  |  %d ignored", ign) or "", snap)
end

L.FOOTER = "Expected crafts from the skill-up model; own intermediates used first; resale: vendor, or the AH for liquid "
  .. "items (one day of realm sales)"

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
