-- Modules/UI.lua: the results window. Filters on top, a sortable list of crafts on the left and the selected
-- craft's chain, shopping list and how to learn it on the right. Two modes: "My character" (this character's
-- recipes and skill) and "What-if" (every profession at a skill cap, chains across professions). A Reputation tab
-- (Modules/Reputation.lua) lists the ways to gain Durotar Supply and Logistics reputation and today's plan.
local _, ns = ...
local UI = {}
ns.UI = UI
local Util = ns.Util

local BACKDROP = {
  bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
  edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
  tile = true, tileSize = 16, edgeSize = 16,
  insets = { left = 4, right = 4, top = 4, bottom = 4 },
}
local ROWS, ROW_H = 18, 20
local COLORS = {
  orange = "ffff8040", yellow = "ffffff00", green = "ff40c040", grey = "ff808080", unknown = "ffffffff",
}
local TIME_HINT = "Casts only: buying the reagents, travel and the time between casts are not included."
local FAST_HINT = " * = a faster path than the Profit column's earns more per hour (e.g. buy an intermediate instead "
  .. "of crafting it); the details show it."
local AH_HOUR_HINT = "AH profit per hour of crafting (the whole chain), on the path with the most gold per hour. — = no "
  .. "AH price (none listed, or fewer than Min AH listings) or no crafting time." .. FAST_HINT
local VENDOR_HOUR_HINT = "Vendor profit per hour of crafting (the whole chain), on the path with the most gold per hour. "
  .. "— = a vendor will not buy it or no crafting time; ~ = estimated vendor price." .. FAST_HINT
local FAST_MARK = "|cff66e0ff*|r"
local TIME_COL_HINT = "Crafting time of the chain. * = the faster path's time (its vendor sale with Vendor shuffles on or "
  .. "on a vendor shuffle row, else its AH sale), the path its g/h uses. " .. TIME_HINT
local BATCH_HINT = "Cheap batch: how many crafts you can make before the reagents' AH price steps cut a craft's own "
  .. "profit below 75% of the first craft's. Profit and g/h are the batch average. Buy the batch, craft it, let the AH "
  .. "restock, repeat. 50+ = the batch may be bigger (the snapshot's price steps or the search end there). With Vendor "
  .. "shuffles on: the vendor batch."
local BATCH_PROFIT_HINT = "Profit of the whole cheap batch: every craft of the Batch column, sold at the price shown. "
  .. "With Vendor shuffles on: the vendor batch sold to a vendor. — = not profitable; ~ = estimated vendor price."
local SNIPE_COL = { key = "snipe", label = "S", title = "Snipe", width = 20, hint = "Tick to watch this craft's AH "
  .. "reagents in the Sniper tab (batch quantities, at prices that keep most of the g/h shown)." }
local COLUMNS = {
  char = {
    SNIPE_COL,
    { key = "name", label = "Recipe", width = 142 },
    { key = "profit", label = "Profit", width = 88 },
    { key = "vprofit", label = "Vend. profit", width = 84 },
    { key = "pct", label = "%", width = 44 },
    { key = "where", label = "Sell", width = 46 },
    { key = "listings", label = "Listed", width = 46 },
    { key = "sold", label = "Sold/d", width = 46 },
    { key = "batch", label = "Batch", width = 40, hint = BATCH_HINT },
    { key = "bprofit", label = "Batch profit", width = 84, hint = BATCH_PROFIT_HINT },
    { key = "time", label = "Time", width = 48, hint = TIME_COL_HINT },
    { key = "ahgh", label = "AH g/h", width = 52, hint = AH_HOUR_HINT },
    { key = "vgh", label = "Vend g/h", width = 56, hint = VENDOR_HOUR_HINT },
  },
  whatIf = {
    SNIPE_COL,
    { key = "name", label = "Recipe", width = 120 },
    { key = "profit", label = "Profit", width = 76 },
    { key = "vprofit", label = "Vend. profit", width = 76 },
    { key = "pct", label = "%", width = 38 },
    { key = "profs", label = "Profs", width = 70 },
    { key = "conf", label = "Conf", width = 48 },
    { key = "where", label = "Sell", width = 36 },
    { key = "sold", label = "Sold/d", width = 44 },
    { key = "batch", label = "Batch", width = 40, hint = BATCH_HINT },
    { key = "bprofit", label = "Batch profit", width = 76, hint = BATCH_PROFIT_HINT },
    { key = "time", label = "Time", width = 46, hint = TIME_COL_HINT },
    { key = "ahgh", label = "AH g/h", width = 50, hint = AH_HOUR_HINT },
    { key = "vgh", label = "Vend g/h", width = 56, hint = VENDOR_HOUR_HINT },
  },
}
COLUMNS.rep = ns.Reputation.COLUMNS
COLUMNS.snipe = ns.Sniper.COLUMNS
COLUMNS.cd = ns.Cooldowns.COLUMNS
COLUMNS.shelves = ns.Shelves.COLUMNS
COLUMNS.farm, COLUMNS.farmBest = ns.Farm.SESSION_COLUMNS, ns.Farm.BEST_COLUMNS
COLUMNS.farmGuide = ns.FarmGuide.COLUMNS
COLUMNS.level = ns.Level.COLUMNS
local MAX_COLUMNS = 14
local LIST_W = 804
local FRAME_W = LIST_W + 400
local PL = ns.Planner

local function repMode()
  return ns.settings.tab == "rep"
end

local function snipeMode()
  return ns.settings.tab == "snipe"
end

local function cdMode()
  return ns.settings.tab == "cd"
end

local function shelfMode()
  return ns.settings.tab == "shelves"
end

local function farmMode()
  return ns.settings.tab == "farm"
end

local function levelMode()
  return ns.settings.tab == "level"
end

-- The Empty shelves or Farm tab (its Farms view: the built-in farms): a module with List, CellText, SortValue,
-- OptionLines, DetailText, StatusText, FOOTER.
local function listPanel()
  if shelfMode() then return ns.Shelves end
  if farmMode() then return ns.Farm.GuideView() and ns.FarmGuide or ns.Farm end
  if levelMode() then return ns.Level end
end

-- A tab other than the craft list (Reputation, Sniper, Cooldowns, Empty shelves, Farm, Level).
local function panelMode()
  return repMode() or snipeMode() or cdMode() or listPanel() ~= nil
end

local function whatIf()
  return not panelMode() and ns.settings.mode == "whatIf"
end

-- The Sniper page puts its ticked crafts above a shorter reagent list.
local CRAFT_ROWS = 5
local SNIPE_ROWS = ROWS - CRAFT_ROWS - 2
local LIST_TOP, SNIPE_LIST_TOP = -86, -86 - (CRAFT_ROWS + 2) * ROW_H - 6
-- Centre lines of the two header rows (row 1: title, tabs, Scan AH; row 2: the active tab's controls).
local ROW1_Y, ROW2_Y = -19, -47

local function visibleRows()
  return snipeMode() and SNIPE_ROWS or ROWS
end

UI.COLUMNS, UI.ROW_W, UI.CRAFT_ROWS, UI.SNIPE_ROWS = COLUMNS, LIST_W - 8, CRAFT_ROWS, SNIPE_ROWS
UI.craftOffset = 0

local function columns()
  if repMode() then return COLUMNS.rep end
  if snipeMode() then return COLUMNS.snipe end
  if cdMode() then return COLUMNS.cd end
  if shelfMode() then return COLUMNS.shelves end
  if farmMode() then return ns.Farm.GuideView() and ns.FarmGuide.COLUMNS or ns.Farm.Columns() end
  if levelMode() then return COLUMNS.level end
  return COLUMNS[whatIf() and "whatIf" or "char"]
end

-- The list's sort: the Reputation tab keeps its own.
local function sortSetting()
  local s = ns.settings
  if repMode() then return s.repSort or "rper", s.repSortDesc == true end
  if snipeMode() then return s.snipeSort or "under", s.snipeSortDesc ~= false end
  if cdMode() then return s.cdSort or "cready", s.cdSortDesc == true end
  if shelfMode() then return s.shelfSort or "sscore", s.shelfSortDesc ~= false end
  if levelMode() then return s.levelSort or "lrange", s.levelSortDesc == true end
  if farmMode() then
    if ns.Farm.BestView() then return s.farmBestSort or "fgph", s.farmBestSortDesc ~= false end
    if ns.Farm.GuideView() then return s.farmGuideSort or "ggph", s.farmGuideSortDesc ~= false end
    return s.farmSort or "fvalue", s.farmSortDesc ~= false
  end
  return s.sort or "profit", s.sortDesc ~= false
end

local function setSort(key, desc)
  if repMode() then
    ns.settings.repSort, ns.settings.repSortDesc = key, desc
  elseif snipeMode() then
    ns.settings.snipeSort, ns.settings.snipeSortDesc = key, desc
  elseif cdMode() then
    ns.settings.cdSort, ns.settings.cdSortDesc = key, desc
  elseif shelfMode() then
    ns.settings.shelfSort, ns.settings.shelfSortDesc = key, desc
  elseif levelMode() then
    ns.settings.levelSort, ns.settings.levelSortDesc = key, desc
  elseif farmMode() and ns.Farm.BestView() then
    ns.settings.farmBestSort, ns.settings.farmBestSortDesc = key, desc
  elseif farmMode() and ns.Farm.GuideView() then
    ns.settings.farmGuideSort, ns.settings.farmGuideSortDesc = key, desc
  elseif farmMode() then
    ns.settings.farmSort, ns.settings.farmSortDesc = key, desc
  else
    ns.settings.sort, ns.settings.sortDesc = key, desc
  end
end

local frame, rows, detail
local refreshCrafts
UI.results, UI.view, UI.stats = {}, {}, {}
UI.offset = 0
UI.selected = nil

local function text(parent, size, r, g, b)
  local fs = parent:CreateFontString(nil, "OVERLAY", size == "small" and "GameFontHighlightSmall" or "GameFontHighlight")
  fs:SetJustifyH("LEFT")
  fs:SetJustifyV("TOP")
  if r then fs:SetTextColor(r, g, b) end
  return fs
end

function UI.ShowHint(owner, lines)
  if not GameTooltip then return end
  GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
  for i, l in ipairs(lines) do
    if i == 1 then GameTooltip:SetText(l) else GameTooltip:AddLine(l, 1, 1, 1, true) end
  end
  GameTooltip:Show()
end

function UI.HideHint()
  if GameTooltip then GameTooltip:Hide() end
end

-- Filtering and sorting -----------------------------------------------------------------------------------------

-- The "Min sold/day" filter: a result sold on the AH whose output sells less than the minimum per day in the region
-- (TSM), or has no TSM data, is hidden. Vendor sales are never hidden. → true if the result stays
function UI.SalesOK(r, min)
  if not min or min <= 0 or r.where ~= "ah" then return true end
  return r.sales ~= nil and r.sales.perDay >= min
end

-- "Min+BS": the professions a what-if chain needs, in the order the chain uses them.
function UI.ProfsText(r)
  local out = {}
  for _, p in ipairs(r.profs or {}) do table.insert(out, PL.ShortName(p.line)) end
  return table.concat(out, "+")
end

-- Row hint for a craft with a random output count (here or in a step of its chain), else nil.
function UI.RandomHint(r)
  if r.outMin then
    return string.format("Makes %d-%d per craft at random; profit uses the average. Worst case %s, best case %s.",
      r.outMin, r.outMax, Util.Money(r.worst), Util.Money(r.best))
  elseif r.var then
    return "A step of the chain makes a random count; its cost uses the average."
  end
end

-- Vendor shuffle: a craft that makes a profit when its output is sold to a vendor (whatever the AH pays).
function UI.IsShuffle(r)
  return r.vendorProfit ~= nil and r.vendorProfit > 0
end

-- Row hint for a vendor shuffle, else nil.
function UI.ShuffleHint(r)
  if not UI.IsShuffle(r) then return nil end
  return string.format("Sells to a vendor for %s profit%s; no AH needed.", Util.Money(r.vendorProfit),
    r.vendorEst and " (vendor price ~ estimate)" or "")
end

-- The chain time the Time column shows: the best-g/h path's when it differs (its vendor sale with Vendor shuffles on
-- or on a vendor shuffle row, else its AH sale), else the most-gold path's. → seconds or nil, unknown, fast
function UI.Time(r)
  local fast
  if ns.settings.vendorShuffles or UI.IsShuffle(r) then fast = r.fastVendor else fast = r.fastAH end
  if fast then return fast.time, false, fast end
  return r.time, r.timeUnknown, nil
end

-- The cheap batch the view uses: the vendor batch with Vendor shuffles on, else the batch for the best sale.
-- → crafts, capped (a lower bound), vendor  or nil (not profitable)
function UI.Batch(r)
  if ns.settings.vendorShuffles then return r.vendorBatch, r.vendorBatchCapped, true end
  return r.batch, r.batchCapped, false
end

-- Total profit of the cheap batch the view uses. → copper, estimate (vendor price ~)  or nil (not profitable)
function UI.BatchProfit(r)
  if ns.settings.vendorShuffles then
    if not r.vendorBatch then return nil end
    return r.vendorBatchProfit, r.vendorEst or false
  end
  if not r.batch then return nil end
  return r.batchProfit, (r.where == "vendor" and r.vendorEst) or false
end

-- "23", "50+" (may be bigger), "—".
function UI.BatchText(r)
  local k, capped = UI.Batch(r)
  if not k then return "—" end
  return k .. (capped and "+" or "")
end

-- The Min batch filter. → true if the result stays
function UI.BatchOK(r, min)
  if not min or min <= 1 then return true end
  return (UI.Batch(r) or 0) >= min
end

-- "5.1 s", "1 min 15 s", "2 h 3 min"; compact: "5.1s", "1m15s", "2h03m".
function UI.TimeText(sec, compact)
  if sec < 60 then
    local v = sec == math.floor(sec) and string.format("%d", sec) or string.format("%.1f", sec)
    return v .. (compact and "s" or " s")
  end
  local t = math.floor(sec + 0.5)
  local h, m, sc = math.floor(t / 3600), math.floor(t % 3600 / 60), t % 60
  if compact then
    if h > 0 then return string.format("%dh%02dm", h, m) end
    return sc > 0 and string.format("%dm%02ds", m, sc) or (m .. "m")
  end
  if h > 0 then return m > 0 and string.format("%d h %d min", h, m) or (h .. " h") end
  return sc > 0 and string.format("%d min %d s", m, sc) or (m .. " min")
end

-- Profit per hour for the list: whole gold, silver or copper ("123g", "45s"); "—" when nil.
function UI.PerHourText(v, est)
  if not v then return "—" end
  local a = math.abs(v)
  local t
  if a >= 10000 then
    t = math.floor(a / 10000) .. "g"
  elseif a >= 100 then
    t = math.floor(a / 100) .. "s"
  else
    t = math.floor(a) .. "c"
  end
  t = (v < 0 and "-" or "") .. t .. (est and " ~" or "")
  return v > 0 and t or ("|cff808080" .. t .. "|r")
end

-- "Cooldown 47 h (shared: Transmute - Alchemy): one craft per cooldown, so the batch is 1 and there is no g/h ..."
function UI.CooldownLine(r)
  if not r.cd then return nil end
  local cat = r.cdCat and ns.CooldownCategories[r.cdCat]
  return string.format("|cffffd100Cooldown %s%s:|r one craft per cooldown, so the batch is 1 and there is no g/h; "
    .. "the profit is per cooldown. See the Cooldowns tab for when it is ready.", UI.TimeText(r.cd),
    cat and (" (shared: " .. cat.name .. ")") or "")
end

-- "Crafting time 1 min 15 s (5 casts)  |  AH 12g 30s/h  |  vendor 3g/h"
function UI.TimeLine(r)
  if not r.time then return nil end
  local t
  if r.timeUnknown then
    t = string.format("Crafting time |cffff8040at least %s|r (%d casts; a recipe has no cast time)",
      UI.TimeText(r.time), r.casts)
  elseif r.time == 0 then
    t = string.format("Crafting time: instant (%d cast%s)", r.casts, r.casts == 1 and "" or "s")
  else
    t = string.format("Crafting time %s (%d cast%s)", UI.TimeText(r.time), r.casts, r.casts == 1 and "" or "s")
  end
  local function hour(v, est)
    if not v then return "—" end
    return Util.Money(math.floor(v + 0.5)) .. "/h" .. (est and " ~" or "")
  end
  return string.format("%s  |  AH %s  |  vendor %s%s", t, hour(r.ahPerHour), hour(r.vendorPerHour, r.vendorEst),
    (r.fastAH or r.fastVendor) and "  (this path; a faster one below)" or "")
end

-- What a best-g/h path does differently: "buy Iron Bar on the AH instead of crafting it (Smelt Iron)", at most 3.
function UI.PathChangeText(gold, fast)
  local function recipe(node)
    local r = PL.Recipe(node.spell)
    return r and r.name or tostring(node.spell)
  end
  local parts = {}
  local changes = PL.PathChanges(gold, fast)
  for i, c in ipairs(changes) do
    if i > 3 then
      table.insert(parts, string.format("%d more", #changes - 3))
      break
    end
    local item, f, g = Util.ItemName(c.id), c.fast, c.gold
    local now = f.src == "ah" and ("buy " .. item .. " on the AH") or f.src == "vendor"
      and ("buy " .. item .. " from a vendor") or f.src == "split" and ("buy " .. item .. " from a vendor and the AH")
      or ("craft " .. item .. " with " .. recipe(f))
    local was = g.src == "ah" and "buying it on the AH" or g.src == "vendor" and "buying it from a vendor"
      or g.src == "split" and "buying it from a vendor and the AH" or ("crafting it (" .. recipe(g) .. ")")
    table.insert(parts, now .. " instead of " .. was)
  end
  return table.concat(parts, "; ")
end

-- The best-g/h paths that differ from the most-gold path: { { label, fast, gold g/h, est }, ... }. The AH and vendor
-- paths share one entry when they take the same chain.
function UI.FastPaths(r)
  local out = {}
  local a, v = r.fastAH, r.fastVendor
  if a and v and PL.PathSig(a.tree) == PL.PathSig(v.tree) then
    table.insert(out, { label = "AH and vendor", fast = a, gold = r.ahPerHour, vfast = v })
    return out
  end
  if a then table.insert(out, { label = "AH", fast = a, gold = r.ahPerHour }) end
  if v then table.insert(out, { label = "vendor", fast = v, gold = r.vendorPerHour, est = r.vendorEst }) end
  return out
end

-- "Fastest path (AH): buy ... instead of ... -> profit 1g per craft, time 25 s, 144g/h (+60g/h vs the most-gold path)"
local function fastLine(r, e)
  local f = e.fast
  local function hour(v, est) return Util.Money(math.floor(v + 0.5)) .. "/h" .. (est and " ~" or "") end
  local s = string.format("|cff66e0ffFastest path (%s):|r %s -> profit %s per craft (batch %d%s), time %s, %s (+%s vs "
    .. "the most-gold path)", e.label, UI.PathChangeText(r.tree, f.tree), Util.Money(f.profit), f.batch,
    f.batchCapped and "+" or "", UI.TimeText(f.time), hour(f.perHour, e.est), hour(f.perHour - e.gold))
  if e.vfast then
    s = s .. string.format("; vendor %s (+%s)", hour(e.vfast.perHour, r.vendorEst),
      hour(e.vfast.perHour - r.vendorPerHour))
  end
  return s
end

local function sortValue(r, key)
  if key == "name" then return r.name end
  if key == "profs" then return (r.primaries or 0) * 1000 + #(r.profs or {}) end
  if key == "conf" then return r.conf or 0 end
  if key == "pct" then return r.pct or -math.huge end
  if key == "vprofit" then return r.vendorProfit or -math.huge end
  if key == "time" then
    local t, unknown = UI.Time(r)
    return (unknown or not t) and math.huge or t
  end
  if key == "ahgh" then return PL.AHPerHour(r) or -math.huge end
  if key == "vgh" then return PL.VendorPerHour(r) or -math.huge end
  if key == "where" then return r.where end
  if key == "listings" then return r.sell.listings or 0 end
  if key == "sold" then return r.sales and r.sales.perDay or -1 end
  if key == "batch" then return UI.Batch(r) or -1 end
  if key == "bprofit" then return UI.BatchProfit(r) or -math.huge end
  if key == "snipe" then return ns.Sniper.IsTicked(r.spell) and 1 or 0 end
  return r.profit
end

-- A row that breaks a cell, the sort or the details must not stop the rest of the window from drawing: the error
-- is logged once (/crafter debug lists it) and the bad part shows a marker instead.
local reported = {}
local function reportOnce(err)
  err = tostring(err)
  if reported[err] then return end
  reported[err] = true
  ns.Error(err)
end

local function safeText(f, ...)
  local ok, v = pcall(f, ...)
  if ok then return v ~= nil and tostring(v) or "" end
  reportOnce(v)
  return "|cffff4040?|r"
end

-- The Reputation and Sniper tabs: no filters, their own sort.
local function applyPanel(mod)
  local view = {}
  for _, o in ipairs(UI.results) do table.insert(view, o) end
  local key, desc = sortSetting()
  local ok, err = pcall(table.sort, view, function(a, b)
    local x, y = mod.SortValue(a, key), mod.SortValue(b, key)
    if x ~= y then
      if desc then return x > y end
      return x < y
    end
    return (a.spell or 0) < (b.spell or 0)
  end)
  if not ok then
    reportOnce(err)
    view = {}
    for _, o in ipairs(UI.results) do table.insert(view, o) end
  end
  UI.view, UI.salesHidden, UI.batchHidden = view, 0, 0
  local maxOffset = math.max(#view - visibleRows(), 0)
  if UI.offset > maxOffset then UI.offset = maxOffset end
end

function UI.ApplyFilter()
  if repMode() then return applyPanel(ns.Reputation) end
  if snipeMode() then return applyPanel(ns.Sniper) end
  if cdMode() then return applyPanel(ns.Cooldowns) end
  if listPanel() then return applyPanel(listPanel()) end
  local s = ns.settings
  local view = {}
  local wi = whatIf()
  local salesHidden, batchHidden = 0, 0
  for _, r in ipairs(UI.results) do
    local ok
    if wi then
      ok = r.whatIf and true or false
      if ok and s.profession ~= 0 then
        ok = false
        for _, p in ipairs(r.profs) do
          if p.line == s.profession then ok = true end
        end
      end
    else
      ok = not r.whatIf and ((r.known and s.showKnown) or (r.learnable and s.showLearnable))
      if ok and s.profession ~= 0 and r.line ~= s.profession then ok = false end
    end
    if s.vendorShuffles then
      -- The output goes to a vendor: Min profit applies to the vendor profit; AH sales and listings do not matter.
      if ok and not (UI.IsShuffle(r) and r.vendorProfit >= math.max(s.minProfit or 0, 1)) then ok = false end
    else
      if ok and r.profit < math.max(s.minProfit or 0, 1) then ok = false end
      if ok and not UI.SalesOK(r, s.minSoldPerDay) then
        ok = false
        salesHidden = salesHidden + 1
      end
    end
    if ok and not UI.BatchOK(r, s.minBatch) then
      ok = false
      batchHidden = batchHidden + 1
    end
    if ok then table.insert(view, r) end
  end
  local key, desc = s.sort or "profit", s.sortDesc ~= false
  table.sort(view, function(a, b)
    local x, y = sortValue(a, key), sortValue(b, key)
    if x ~= y then
      if desc then return x > y end
      return x < y
    end
    return a.spell < b.spell
  end)
  UI.view, UI.salesHidden, UI.batchHidden = view, salesHidden, batchHidden
  local maxOffset = math.max(#view - visibleRows(), 0)
  if UI.offset > maxOffset then UI.offset = maxOffset end
end

local function apply(results, stats)
  UI.results, UI.stats = results, stats
  if not panelMode() then ns.Sniper.Update(results, ns.settings.mode == "whatIf" and "whatIf" or "char") end
  if UI.selected then
    local still
    for _, r in ipairs(results) do
      if r.spell == UI.selected.spell then still = r end
    end
    UI.selected = still
  end
  UI.ApplyFilter()
end

-- What-if runs are spread over frames (Planner.RunAsync); the list keeps the last results until the new ones are in.
function UI.Recompute()
  local lp = listPanel()
  if lp then
    PL.CancelAsync()
    UI.calculating = nil
    local ok, rows = pcall(lp.List)
    if not ok then
      ns.Error(ns.settings.tab .. ": " .. tostring(rows))
      rows = {}
    end
    apply(rows, {})
    return
  end
  if cdMode() then
    PL.CancelAsync()
    UI.calculating = nil
    local ok, rows = pcall(ns.Cooldowns.List)
    if not ok then
      ns.Error("cooldowns: " .. tostring(rows))
      rows = {}
    end
    apply(rows, {})
    return
  end
  if snipeMode() then
    PL.CancelAsync()
    UI.calculating = nil
    apply(ns.Sniper.List(), {})
    return
  end
  if repMode() then
    PL.CancelAsync()
    UI.calculating = nil
    local ok, options, plan, standing = pcall(ns.Reputation.Run)
    if not ok then
      ns.Error("reputation: " .. tostring(options))
      options, plan = {}, { steps = {}, shopping = {}, inPlan = {}, gained = 0, cash = 0, message = "error" }
    end
    UI.repPlan, UI.repStanding = plan, standing
    apply(options, {})
    return
  end
  if whatIf() then
    UI.calculating = "0 / " .. PL.WhatIfSets(PL.WhatIfOptions())
    PL.RunAsync({ whatIf = ns.settings.whatIf }, function(i, n)
      UI.calculating = i .. " / " .. n
      if frame and frame:IsShown() then frame.status:SetText(UI.StatusText()) end
    end, function(results, stats)
      UI.calculating = nil
      apply(results, stats)
      UI.Refresh()
    end)
    return
  end
  PL.CancelAsync()
  UI.calculating = nil
  local ok, results, stats = pcall(PL.Run)
  if not ok then
    ns.Error("planner: " .. tostring(results))
    results, stats = {}, {}
  end
  apply(results, stats)
end

-- After a what-if setting changed.
function UI.SettingsChanged()
  if UI.IsShown() then
    UI.Recompute()
    UI.Refresh()
  end
end

-- Detail pane ---------------------------------------------------------------------------------------------------

local SRC_TEXT = { ah = "AH", vendor = "vendor", craft = "craft", split = "vendor + AH" }

local function countText(n)
  return n == math.floor(n) and tostring(n) or string.format("%.1f", n)
end

-- " - makes 1-5 each (avg 3)[, worst case 3 crafts]" for a craft with a random output count.
local function rangeNote(node, depth)
  if not node.outMin then return "" end
  local s = string.format(", |cffc080ffmakes %d-%d each (avg %s)", node.outMin, node.outMax,
    countText((node.outMin + node.outMax) / 2))
  local worst = math.ceil(node.qty / node.outMin)
  if depth > 0 and worst > node.crafts then
    s = s .. string.format(", worst case %d crafts", worst)
  end
  return s .. "|r"
end

local function nodeLines(node, depth, out)
  local pad = string.rep("    ", depth)
  local qty = countText(node.qty)
  if node.src == "craft" then
    local r = ns.Planner.Recipe(node.spell)
    local cast = ns.Planner.CastMs(node.spell, r)
    table.insert(out, string.format("%s|cffffd100Craft|r %s x%s  (%d craft%s of %s%s, %s)  %s", pad,
      Util.ItemText(node.id), qty, node.crafts, node.crafts == 1 and "" or "s", r and r.name or "?",
      rangeNote(node, depth), cast and UI.TimeText(cast * node.crafts / 1000) or "time unknown",
      Util.Money(node.cost)))
    for _, c in ipairs(node.children) do nodeLines(c, depth + 1, out) end
  elseif node.src == "split" then
    table.insert(out, string.format("%sBuy %s x%s from the vendor (limited stock) and the AH  %s", pad,
      Util.ItemText(node.id), qty, Util.Money(node.cost)))
    for _, c in ipairs(node.children) do nodeLines(c, depth + 1, out) end
  else
    local note = node.est and " ~" or ""
    if node.limited then note = note .. ns.Pricing.LimitedText(node.id) end
    table.insert(out, string.format("%sBuy %s x%s from %s%s  %s", pad, Util.ItemText(node.id), qty, SRC_TEXT[node.src],
      note, Util.Money(node.cost)))
  end
end

-- "  46 x Iron Bar - AH up to 1s 20c each  55s"
function UI.ShoppingLines(tree)
  local out = {}
  for _, e in ipairs(ns.Planner.ShoppingList(tree)) do
    local up = ""
    if e.src == "ah" and e.top and e.qty > 1 and e.top * e.qty ~= e.cost then
      up = " up to " .. Util.Money(e.top) .. " each"
    end
    table.insert(out, string.format("  %s x %s - %s%s%s%s  %s", countText(e.qty), Util.ItemText(e.id), SRC_TEXT[e.src],
      up, e.src == "vendor" and (Util.VendorNPC(e.id) .. ns.Pricing.LimitedText(e.id)) or "", e.est and " ~" or "",
      Util.Money(e.cost)))
  end
  return out
end

-- The highest AH unit price paid per reagent of a batch, most expensive first: "Iron Bar up to 1s 20c, Coal up to 50c".
local function upToText(tree)
  local parts = {}
  for _, e in ipairs(ns.Planner.ShoppingList(tree)) do
    if e.src == "ah" and e.top then
      table.insert(parts, Util.ItemName(e.id) .. " up to " .. Util.Money(e.top))
      if #parts == 3 then break end
    end
  end
  return #parts > 0 and (" (" .. table.concat(parts, ", ") .. ")") or ""
end

-- Detail lines for the cheap batch: its size, the AH prices it reaches, average and first-craft profit.
function UI.BatchLines(r)
  local out = {}
  local function line(label, k, capped, avg, first, total, tree)
    local why = ""
    if capped then
      why = k >= PL.BATCH_CAP and string.format(" (the search stops at %d)", PL.BATCH_CAP)
        or " (the snapshot's price steps end here; may be more)"
    end
    table.insert(out, string.format("|cffffd100%s:|r %s%d craft%s%s%s  |  avg profit %s (first craft %s)  |  batch "
      .. "profit %s", label, capped and "at least " or "", k, k == 1 and "" or "s", why, upToText(tree),
      Util.Money(avg), Util.Money(first), Util.Money(total)))
  end
  if r.batch then
    line("Cheap batch", r.batch, r.batchCapped, r.profit, r.profit1, r.batchProfit, r.batchTree)
  end
  if r.vendorBatch and (r.where ~= "vendor") then
    line("Vendor batch", r.vendorBatch, r.vendorBatchCapped, r.vendorProfit, r.vendorProfit1, r.vendorBatchProfit,
      r.vendorBatchTree)
  end
  if #out > 0 then
    table.insert(out, "|cff808080  Buy the batch, craft it, let the AH restock, repeat. Beyond the batch a craft earns "
      .. "less than 75% of the first one's profit. Profit, AH g/h and vendor g/h above are batch averages.|r")
  end
  return out
end

local function confText(level)
  return "|c" .. PL.CONF_COLOR[level] .. PL.CONF[level] .. "|r"
end
UI.ConfText = confText

local function whatIfHeader(r, out)
  local opts = PL.WhatIfOptions()
  local need = {}
  for _, p in ipairs(r.profs) do
    table.insert(need, Util.LineName(p.line) .. " " .. p.rank .. (p.secondary and " (secondary)" or ""))
  end
  table.insert(out, string.format("|cff66ccffWhat-if|r: needs %s; %d primary profession%s", table.concat(need, ", "),
    r.primaries, r.primaries == 1 and "" or "s"))
  local by = ""
  if r.conf > 1 and #r.steps > 1 then
    local st = ns.Recipes[r.confSpell] or PL.Recipe(r.confSpell)
    by = " (set by " .. (st and st.name or tostring(r.confSpell)) .. ")"
  end
  table.insert(out, "Confidence: " .. confText(r.conf) .. by .. string.format("  |  cap %d%s", opts.cap,
    next(opts.overrides) and " with overrides" or ""))
end

local function whatIfSteps(r, out)
  table.insert(out, "")
  table.insert(out, "|cffffd100Recipes in the chain:|r")
  for _, st in ipairs(r.steps) do
    local learn = st.known and "known on this character" or ("learn: " .. st.acquire.text)
    table.insert(out, string.format("  %s %s: %s - %s - %s", PL.ShortName(st.line), st.learn or "?",
      st.name or tostring(st.spell), confText(st.conf), learn))
  end
  local unlearned = 0
  for _, st in ipairs(r.steps) do
    if not st.known then unlearned = unlearned + 1 end
  end
  if unlearned == 0 then
    table.insert(out, "Nothing to learn: this character knows every recipe in the chain.")
    return
  end
  local line = string.format("Learning %d recipe%s costs %s", unlearned, unlearned == 1 and "" or "s",
    Util.Money(r.learnCost))
  if r.learnUnknown > 0 then
    line = line .. string.format(" plus %d with no known price", r.learnUnknown)
  end
  if r.payback then
    line = line .. string.format("; pays back after %d craft%s", r.payback, r.payback == 1 and "" or "s")
  end
  table.insert(out, line .. ". Profit does not include it (or the cost of learning the professions).")
end

function UI.DetailText(r)
  if snipeMode() then return ns.Sniper.DetailText(r) end
  if cdMode() then return ns.Cooldowns.DetailText(r) end
  if listPanel() then return listPanel().DetailText(r) end
  if repMode() then
    return ns.Reputation.DetailText(r, UI.repPlan or { steps = {}, shopping = {}, inPlan = {}, gained = 0, cash = 0 },
      UI.repStanding)
  end
  if not r then
    if whatIf() then
      return "Select a craft on the left.\n\nWhat-if: a character with every profession at the skill cap (and any "
        .. "overrides). Any recipe the cap allows, from any profession, can be a step in a chain, as long as the "
        .. "chain needs no more primary professions than the limit (Cooking and First Aid do not count). "
        .. "Confidence says how sure it is that a recipe can be learned; a chain has its least sure recipe's level."
    end
    return "Select a craft on the left.\n\nProfit = what the result sells for (AH lowest buyout - 1c after the AH "
      .. "cut and deposit, or a vendor) minus the cheapest way to get the reagents (AH, vendor, or crafting them "
      .. "with a recipe you know)."
  end
  local out = {}
  local col = COLORS[r.color] or COLORS.unknown
  table.insert(out, string.format("|c%s%s|r  (%s)", col, r.name, Util.LineName(r.line)))
  if r.whatIf then
    whatIfHeader(r, out)
  elseif r.known then
    table.insert(out, "Known recipe" .. (r.runtime and " (read from your profession window)" or ""))
  else
    table.insert(out, "|cff66ccffNot learned yet|r - your skill allows it. Learn: " .. r.acquire.text)
    if r.payback then
      table.insert(out, string.format("Learning pays back after %d craft%s.", r.payback, r.payback == 1 and "" or "s"))
    end
  end
  table.insert(out, "")
  local s = r.sell
  if r.outMin then
    table.insert(out, string.format("Makes %d-%d (avg %s) x %s", r.outMin, r.outMax, countText(r.n),
      Util.ItemText(r.out)))
  else
    local n = r.n == math.floor(r.n) and tostring(r.n) or string.format("%.1f (average)", r.n)
    table.insert(out, string.format("Makes %s x %s", n, Util.ItemText(r.out)))
  end
  if ns.Planner.CountUnknown(ns.Planner.Recipe(r.spell)) then
    table.insert(out, "  ~ the game data gives no count for this craft; 1 is assumed. Open the profession window to "
      .. "read the real count.")
  end
  local cut, cutLabel = ns.Pricing.Cut()
  if s.ah then
    table.insert(out, string.format("AH: lowest %s, %d listing%s (%d items) -> %s each after %.1f%% cut (%s)%s",
      Util.Money(s.min), s.listings, s.listings == 1 and "" or "s", s.qty, Util.Money(s.ah), cut * 100, cutLabel,
      s.deposit and (" and " .. Util.Money(s.deposit) .. " deposit") or ", deposit unknown"))
  elseif s.listings then
    table.insert(out, string.format("AH: %d listing%s - below your minimum, not counted", s.listings,
      s.listings == 1 and "" or "s"))
  else
    table.insert(out, "AH: none in the snapshot")
  end
  table.insert(out, "Vendor: " .. (s.vendor and (Util.Money(s.vendor) .. (s.vendorEst and " ~" or ""))
    or "cannot be sold"))
  table.insert(out, string.format("Sell to the %s: %s  |  Cost %s  |  |cff40ff40Profit %s|r%s",
    r.where == "ah" and "AH" or "vendor", Util.Money(r.value), Util.Money(r.cost), Util.Money(r.profit),
    r.pct and string.format(" (%d%%)", math.floor(r.pct * 100 + 0.5)) or ""))
  if r.outMin then
    table.insert(out, string.format("|cffc080ffRandom count:|r worst case (%d) profit %s, best case (%d) profit %s per "
      .. "craft; the profit above uses the average.", r.outMin, Util.Money(r.worst), r.outMax, Util.Money(r.best)))
  elseif r.var then
    table.insert(out, "|cffc080ffRandom count:|r a step of the chain makes a random count; its cost uses the average "
      .. "(see the chain).")
  end
  if UI.IsShuffle(r) and r.where == "ah" then
    table.insert(out, string.format("|cff40ff40Vendor shuffle:|r sell to a vendor instead for %s%s -> profit %s%s; "
      .. "no AH needed.", Util.Money(math.floor(s.vendor * r.n)), r.vendorEst and " ~" or "", Util.Money(r.vendorProfit),
      r.vendorWorst and string.format(" (worst case (%d) %s)", r.outMin, Util.Money(r.vendorWorst)) or ""))
  end
  for _, l in ipairs(UI.BatchLines(r)) do table.insert(out, l) end
  local cdl = UI.CooldownLine(r)
  if cdl then table.insert(out, cdl) end
  local tl = UI.TimeLine(r)
  if tl then
    table.insert(out, tl)
    table.insert(out, "|cff808080  " .. TIME_HINT .. "|r")
  end
  local fasts = UI.FastPaths(r)
  for _, e in ipairs(fasts) do table.insert(out, fastLine(r, e)) end
  table.insert(out, ns.Sales.DetailText(r.sales))
  if s.thin and r.where == "ah" then
    table.insert(out, "|cffff8040Thin market:|r few listings, the price may not hold.")
  end
  table.insert(out, "")
  local steps = ns.Planner.Steps(r.tree)
  table.insert(out, steps > 1 and string.format("|cffffd100Chain (%d crafts):|r", steps) or "|cffffd100Craft:|r")
  nodeLines(r.tree, 0, out)
  if r.whatIf then whatIfSteps(r, out) end
  table.insert(out, "")
  table.insert(out, "|cffffd100Shopping list (first craft):|r")
  for _, l in ipairs(UI.ShoppingLines(r.tree)) do table.insert(out, l) end
  local k, _, vendor = UI.Batch(r)
  local bt = vendor and r.vendorBatchTree or r.batchTree
  if k and k > 1 and bt then
    table.insert(out, "")
    table.insert(out, string.format("|cffffd100%s shopping list (%d crafts):|r", vendor and "Vendor batch" or "Batch", k))
    for _, l in ipairs(UI.ShoppingLines(bt)) do table.insert(out, l) end
  end
  for _, e in ipairs(fasts) do
    local f = e.fast
    table.insert(out, "")
    local steps = PL.Steps(f.tree)
    table.insert(out, string.format("|cff66e0ffFastest path (%s), %d craft%s, %s:|r", e.label, steps,
      steps == 1 and "" or "s", UI.TimeText(f.time)))
    nodeLines(f.tree, 0, out)
    table.insert(out, "|cff66e0ffIts shopping list (first craft):|r")
    for _, l in ipairs(UI.ShoppingLines(f.tree)) do table.insert(out, l) end
    if f.batch > 1 then
      table.insert(out, string.format("|cff66e0ffIts batch shopping list (%d crafts):|r", f.batch))
      for _, l in ipairs(UI.ShoppingLines(f.batchTree)) do table.insert(out, l) end
    end
  end
  if #fasts > 0 then
    table.insert(out, "|cff808080  The fastest path earns the most gold per hour of crafting: buying a step can cost "
      .. "more but save its cast time. AH g/h and Vend g/h in the list use it (marked *); Profit uses the path above.|r")
  end
  if r.est then
    table.insert(out, "")
    table.insert(out, "~ = estimate. A reagent bought from a vendor: its price from game data until you open a merchant "
      .. "that sells it (the addon then records the exact price). A reagent bought on the AH: more than the snapshot's "
      .. ns.Scanner.LADDER_STEPS .. " cheapest price steps (rescan). The crafted item's sell-to-vendor price: from game "
      .. "data until the client has loaded the item; that happens by itself, a vendor visit does not change it.")
  end
  local lim = ns.Sniper.IsTicked(r.spell) and ns.Sniper.Limit(r.spell)
  if lim then
    table.insert(out, "")
    table.insert(out, string.format("|cffffd100Sniping for this craft|r (%s sale, keep %d%% g/h, %s; Sniper tab):",
      lim.kind == "vendor" and "vendor" or "AH", math.floor(lim.floor * 100 + 0.5), ns.Sniper.TargetText(lim)))
    ns.Sniper.LimitLines(lim, out)
  end
  return table.concat(out, "\n")
end

-- Window --------------------------------------------------------------------------------------------------------

local function professionLabel()
  local line = ns.settings.profession
  if line == 0 then return "All professions" end
  if whatIf() then
    return Util.LineName(line) .. " (cap " .. PL.CapFor(PL.WhatIfOptions(), line) .. ")"
  end
  local rank = ns.Professions.Rank(line)
  return Util.LineName(line) .. (rank and (" " .. rank) or "")
end

local function cycleProfession()
  local lines = { 0 }
  for _, line in ipairs(ns.Professions.Lines()) do
    if whatIf() or ns.Professions.Rank(line) then table.insert(lines, line) end
  end
  local cur = ns.settings.profession
  local nextLine = lines[1]
  for i, line in ipairs(lines) do
    if line == cur then nextLine = lines[i % #lines + 1] end
  end
  ns.settings.profession = nextLine
  UI.ApplyFilter()
  UI.Refresh()
end

local function maxPrimariesText(n)
  return n == 0 and "any" or tostring(n)
end

function UI.StatusText()
  if snipeMode() then return ns.Sniper.StatusText(#UI.view, UI.view) end
  if cdMode() then return ns.Cooldowns.StatusText(#UI.view) end
  if listPanel() then return listPanel().StatusText(#UI.view) end
  if repMode() then
    return ns.Reputation.StatusText(UI.repPlan or { inPlan = {} }, UI.repStanding, #UI.view)
  end
  local _, t = ns.Scanner.Prices()
  local parts = {}
  if whatIf() then
    if UI.calculating then table.insert(parts, "|cffffd100Calculating... " .. UI.calculating .. "|r") end
    local o = PL.WhatIfOptions()
    local n = 0
    for _ in pairs(o.overrides) do n = n + 1 end
    table.insert(parts, string.format("What-if: cap %d%s, max %s primary professions, confidence down to %s", o.cap,
      n > 0 and string.format(" (%d override%s)", n, n == 1 and "" or "s") or "", maxPrimariesText(o.maxPrimaries),
      PL.CONF[o.minConf]))
  end
  if ns.Scanner.state == "waiting" then
    table.insert(parts, "|cffffd100Waiting for the auction house...|r")
  elseif ns.Scanner.state == "reading" then
    table.insert(parts, "|cffffd100Reading listings " .. (UI.progress or "") .. "|r")
  else
    table.insert(parts, "Snapshot: " .. Util.Age(t))
  end
  local cut, label = ns.Pricing.Cut()
  table.insert(parts, string.format("AH cut %.1f%% (%s)", cut * 100, label))
  local st = UI.stats
  if ns.settings.vendorShuffles then
    table.insert(parts, string.format("|cff40ff40%d vendor shuffles|r of %d recipes", #UI.view, st.evaluated or 0))
  else
    table.insert(parts, string.format("%d profitable of %d recipes", #UI.view, st.evaluated or 0))
  end
  if (st.noPrice or 0) > 0 then table.insert(parts, st.noPrice .. " with an unpriced reagent") end
  if (UI.salesHidden or 0) > 0 then
    table.insert(parts, string.format("%d hidden: under %s sold/day", UI.salesHidden,
      ns.Sales.Format(ns.settings.minSoldPerDay)))
  end
  if (UI.batchHidden or 0) > 0 then
    table.insert(parts, string.format("%d hidden: %scheap batch under %d", UI.batchHidden,
      ns.settings.vendorShuffles and "vendor " or "", ns.settings.minBatch))
  end
  table.insert(parts, ns.Sales.StatusText())
  if ns.Ignore.Count() > 0 then table.insert(parts, ns.Ignore.Count() .. " ignored") end
  if not t then table.insert(parts, "|cffff8040open the AH and press Scan|r") end
  return table.concat(parts, "  |  ")
end
local statusText = UI.StatusText

-- Header controls are placed by layoutRow (a row) or formRow (a popup); c.lead is the leftmost part of a
-- control and c.tail the rightmost (an edit box: its label, then the box; a check box: the box, then its label).
local function editBox(parent, width, label, get, set)
  local l = text(parent, "small")
  l:SetText(label)
  local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
  e:SetSize(width, 20)
  e:SetPoint("LEFT", l, "RIGHT", 8, 0)
  e:SetAutoFocus(false)
  e:SetScript("OnShow", function(self) self:SetText(get()) end)
  local function commit(self)
    set(self:GetText())
    self:SetText(get())
    self:ClearFocus()
    UI.ApplyFilter()
    UI.Refresh()
  end
  e:SetScript("OnEnterPressed", commit)
  e:SetScript("OnEditFocusLost", function(self) self:SetText(get()) end)
  e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  e:SetText(get())
  e.label, e.lead, e.tail = l, l, e
  return e
end

local function checkBox(parent, label, key, onClick)
  local c = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
  c:SetSize(24, 24)
  local l = text(c, "small")
  l:SetPoint("LEFT", c, "RIGHT", 2, 0)
  l:SetText(label)
  c.label, c.lead, c.tail = l, c, l
  c:SetChecked(ns.settings[key])
  c:SetScript("OnClick", function(self)
    ns.settings[key] = self:GetChecked() and true or false
    if onClick then onClick(ns.settings[key]) end
    UI.ApplyFilter()
    UI.Refresh()
  end)
  return c
end

local function button(parent, width, label, onClick)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(width, 22)
  b:SetText(label)
  b:SetScript("OnClick", onClick)
  return b
end

local function hint(owner, lines)
  owner:SetScript("OnEnter", function(self) UI.ShowHint(self, type(lines) == "function" and lines() or lines) end)
  owner:SetScript("OnLeave", UI.HideHint)
end

local ROW_GAP = 10
-- One header row, left to right from x, centred on the line y: each control anchored to the right end of the one
-- before, so a longer label pushes the rest along instead of overlapping it.
local function layoutRow(parent, controls, x, y)
  local prev
  for _, c in ipairs(controls) do
    local lead = c.lead or c
    lead:ClearAllPoints()
    if prev then
      lead:SetPoint("LEFT", prev, "RIGHT", ROW_GAP + (c.gapBefore or 0), 0)
    else
      lead:SetPoint("LEFT", parent, "TOPLEFT", x, y)
    end
    prev = c.tail or c
  end
end

-- Row i of a popup form: the edit boxes in one column, a check box or button at the left.
local function formRow(f, c, i)
  local y = -36 - (i - 1) * 26
  if c.label and c.tail == c then
    c.label:ClearAllPoints()
    c.label:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y - 4)
    c:ClearAllPoints()
    c:SetPoint("TOPLEFT", f, "TOPLEFT", f.boxX or 150, y)
  else
    c:ClearAllPoints()
    c:SetPoint("TOPLEFT", f, "TOPLEFT", 10, y + 2)
  end
end

-- A popup below the button that opens it, with a title and a Close button (like Overrides...).
local function popup(name, owner, title, sub, w, h)
  local f = CreateFrame("Frame", name, frame, "BackdropTemplate")
  f:SetSize(w, h)
  f:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -4)
  f:SetFrameStrata("FULLSCREEN_DIALOG")
  if f.SetBackdrop then
    f:SetBackdrop(BACKDROP)
    f:SetBackdropColor(0.04, 0.06, 0.1, 0.98)
    f:SetBackdropBorderColor(0.4, 0.6, 0.9, 1)
  end
  f:EnableMouse(true)
  local t = text(f, nil, 1, 0.82, 0)
  t:SetPoint("TOPLEFT", 12, -10)
  t:SetText(title)
  f.title = t
  if sub then
    local s = text(f, "small", 0.7, 0.7, 0.7)
    s:SetPoint("TOPLEFT", 12, -26)
    s:SetText(sub)
  end
  f.close = button(f, 70, "Close", function() f:Hide() end)
  f.close:SetPoint("BOTTOMRIGHT", -12, 10)
  f:Hide()
  return f
end

local function togglePopup(f)
  f:SetShown(not f:IsShown())
end

-- mode: "char" | "whatIf" | "rep" (the Reputation tab) | "snipe" (the Sniper tab) | "cd" (the Cooldowns tab) |
-- "shelves" (Empty shelves) | "farm" (the Farm tab) | "level" (the Level tab); the crafting mode is kept for when you go back
local TABS = { rep = true, snipe = true, cd = true, shelves = true, farm = true, level = true }
-- The tab strip, in order: settings.tab key, label (fixed), hint.
local TAB_STRIP = {
  { "craft", "Crafts", { "Crafts", "Profitable crafts and chains from the AH snapshot: My character (your recipes and "
    .. "skill) or What-if (every profession at a skill cap). Also: /crafter" } },
  { "level", "Level", { "Level", "The cheapest way to level a profession in net gold: reagents (AH price steps, "
    .. "vendors, your own crafts), recipes and training, minus what the crafts sell for (vendor, or the AH only "
    .. "for items that sell a lot). Also: /crafter level <profession> [to]" } },
  { "snipe", "Sniper", { "Sniper", "Watch the AH for the reagents of the crafts you ticked (S column) and buy the "
    .. "listings at or under a max price that keeps most of the craft's g/h. One click per purchase. Also: /crafter snipe" } },
  { "shelves", "Shelves", { "Empty shelves", "Items that sell steadily in your region (TradeSkillMaster) but that "
    .. "this realm has (almost) none of on the AH: list them and set the price, with no one to undercut. Also: "
    .. "/crafter shelves" } },
  { "farm", "Farm", { "Farm", "Start a farm session: counts what you loot and the money you loot and measures "
    .. "your real gold per hour, per zone. Also: /crafter farm start|stop|pause" } },
  { "rep", "Reputation", function()
    return { "Reputation", "The cheapest ways to gain reputation with " .. select(2, ns.Reputation.Faction())
      .. " from AH and vendor prices: Craftsman's Writs and, from Friendly, notarised Waylaid Crates. Also: /crafter rep" }
  end },
  { "cd", "Cooldowns", { "Cooldowns", "Recipes with a cooldown (Mooncloth, the transmutes) for all your characters: "
    .. "profit per craft at today's AH and when each is ready, plus what an alt could learn. Also: /crafter cd" } },
}
UI.TAB_STRIP = TAB_STRIP

-- The settings.tab key of the tab shown ("craft" for the craft list in either mode).
function UI.ActiveTab()
  return TABS[ns.settings.tab] and ns.settings.tab or "craft"
end

-- A tab strip click: Crafts goes back to the crafting mode you had (My character or What-if).
function UI.ShowTab(key)
  if key == UI.ActiveTab() then return end
  UI.SetMode(key == "craft" and (ns.settings.mode == "whatIf" and "whatIf" or "char") or key)
end

function UI.SetMode(mode)
  if TABS[mode] then
    ns.settings.tab = mode
  else
    ns.settings.tab = "craft"
    ns.settings.mode = mode == "whatIf" and "whatIf" or "char"
  end
  UI.selected, UI.offset = nil, 0
  if UI.overrides and not whatIf() then UI.overrides:Hide() end
  if panelMode() then
    UI.results, UI.stats = {}, {}
    UI.Recompute()
    UI.Refresh()
    return
  end
  local line = ns.settings.profession
  if not whatIf() and line ~= 0 and not ns.Professions.Rank(line) then ns.settings.profession = 0 end
  if not whatIf() and UI.overrides then UI.overrides:Hide() end
  local sortable = false
  for _, col in ipairs(columns()) do
    if col.key == ns.settings.sort then sortable = true end
  end
  if not sortable then ns.settings.sort, ns.settings.sortDesc = "profit", true end
  UI.results, UI.stats = {}, {}
  UI.ApplyFilter()
  UI.Recompute()
  UI.Refresh()
end

-- Popup with a skill cap box per profession; blank = the global skill cap.
local function buildOverrides()
  local primary, secondary = PL.ProfessionLines()
  local lines = {}
  for _, l in ipairs(primary) do table.insert(lines, l) end
  for _, l in ipairs(secondary) do table.insert(lines, l) end
  local f = popup("ForeverCrafterOverrides", frame.wi.overrides, "Skill cap per profession",
    "Blank = the Skill cap box", 230, 84 + #lines * 26)
  f.boxX = 170
  f.boxes = {}
  for i, line in ipairs(lines) do
    local e = editBox(f, 40, Util.LineName(line) .. (PL.IsSecondary(line) and " (secondary)" or ""), function()
      local v = ns.settings.whatIf.overrides[line]
      return v and tostring(v) or ""
    end, function(v)
      local n = tonumber(v)
      if v == "" or not n then
        ns.settings.whatIf.overrides[line] = nil
      elseif n >= 1 then
        ns.settings.whatIf.overrides[line] = math.floor(n)
      end
      UI.SettingsChanged()
    end)
    formRow(f, e, i)
    e.line = line
    f.boxes[line] = e
  end
  local clear = button(f, 90, "Clear all", function()
    local o = ns.settings.whatIf.overrides
    for k in pairs(o) do o[k] = nil end
    for _, e in pairs(f.boxes) do e:SetText("") end
    UI.SettingsChanged()
  end)
  clear:SetPoint("BOTTOMLEFT", 12, 10)
  return f
end

-- Sniper page: the ticked crafts, each with a Target box -------------------------------------------------------

-- Re-list the reagents after a sniper change (a Target, a tick).
function UI.RelistSnipe()
  if not frame or not snipeMode() then return end
  UI.results = ns.Sniper.List()
  UI.ApplyFilter()
end

-- The reagent selected on the Sniper tab (what Buy, Scroll to buy and the key binding buy first), or nil.
function UI.SnipeSelected()
  return frame ~= nil and frame:IsShown() and snipeMode() and UI.selected or nil
end

local function targetBox(row)
  local e = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
  e:SetSize(48, 18)
  e:SetAutoFocus(false)
  e:SetMaxLetters(4)
  local function current(self)
    self:SetText(row.lim and ns.Sniper.CraftCellText(row.lim, "target") or "")
  end
  e:SetScript("OnEnterPressed", function(self)
    local lim = row.lim
    if lim then
      local t = (self:GetText() or ""):gsub("%s", "")
      if not ns.Sniper.SetTarget(lim.spell, t) then
        if lim.cd then
          ns.Print(lim.name .. " has a cooldown: one craft per cooldown, so its target is 1")
        else
          ns.Print("Target must be a whole number from 1 to " .. ns.Sniper.MAX_TARGET .. ", or blank for the batch")
        end
      end
    end
    self:ClearFocus()
    current(self)
    UI.RelistSnipe()
    UI.Refresh()
  end)
  e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  e:SetScript("OnEditFocusLost", current)
  e:SetScript("OnEnter", function(self)
    UI.ShowHint(self, { "Target", ns.Sniper.CRAFT_COLUMNS[4].hint })
  end)
  e:SetScript("OnLeave", UI.HideHint)
  return e
end

local function buildCrafts()
  local c = CreateFrame("Frame", nil, frame)
  c:SetPoint("TOPLEFT", 10, LIST_TOP)
  c:SetSize(LIST_W, (CRAFT_ROWS + 2) * ROW_H + 4)
  c:EnableMouseWheel(true)
  c:SetScript("OnMouseWheel", function(_, delta)
    local n = #ns.Sniper.Crafts()
    UI.craftOffset = math.max(0, math.min(UI.craftOffset - delta, math.max(n - CRAFT_ROWS, 0)))
    UI.Refresh()
  end)
  c.headers, c.rows = {}, {}
  local x = 0
  for _, col in ipairs(ns.Sniper.CRAFT_COLUMNS) do
    local h = CreateFrame("Button", nil, c)
    h:SetSize(col.width, ROW_H)
    h:SetPoint("TOPLEFT", x + 4, 0)
    h.text = text(h, "small", 1, 0.82, 0)
    h.text:SetPoint("LEFT", 2, 0)
    h.text:SetText(col.label)
    h.col, h.x = col, x
    if col.hint then
      h:SetScript("OnEnter", function(self) UI.ShowHint(self, { col.label, col.hint }) end)
      h:SetScript("OnLeave", UI.HideHint)
    end
    table.insert(c.headers, h)
    x = x + col.width
  end
  for i = 1, CRAFT_ROWS do
    local row = CreateFrame("Button", nil, c)
    row:SetSize(LIST_W - 8, ROW_H)
    row:SetPoint("TOPLEFT", 4, -i * ROW_H)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
    row.cells = {}
    for k, h in ipairs(c.headers) do
      if h.col.key == "target" then
        row.target = targetBox(row)
        row.target:SetPoint("LEFT", h.x + 6, 0)
      else
        local fs = text(row, "small")
        fs:SetPoint("LEFT", h.x + 2, 0)
        fs:SetWidth(h.col.width - 4)
        fs:SetJustifyV("MIDDLE")
        if fs.SetWordWrap then fs:SetWordWrap(false) end
        row.cells[k] = fs
      end
    end
    row:SetScript("OnEnter", function(self)
      if not self.lim then return end
      local lines = { self.lim.name or "?" }
      ns.Sniper.LimitLines(self.lim, lines)
      UI.ShowHint(self, lines)
    end)
    row:SetScript("OnLeave", UI.HideHint)
    table.insert(c.rows, row)
  end
  c.total = text(c, "small", 1, 0.82, 0)
  c.total:SetPoint("TOPLEFT", 8, -(CRAFT_ROWS + 1) * ROW_H - 4)
  c.total:SetWidth(LIST_W - 16)
  c.empty = text(c, "small", 0.6, 0.6, 0.6)
  c.empty:SetPoint("TOPLEFT", 8, -ROW_H - 4)
  c.empty:SetText("No ticked crafts: tick S on a craft in the Crafts list to snipe its AH reagents.")
  c:Hide()
  frame.crafts = c
end

refreshCrafts = function()
  local c = frame.crafts
  local crafts = ns.Sniper.Crafts()
  UI.craftOffset = math.max(0, math.min(UI.craftOffset, math.max(#crafts - CRAFT_ROWS, 0)))
  c.empty:SetShown(#crafts == 0)
  c.total:SetText(#crafts > 0 and ns.Sniper.TotalText() or "")
  for i, row in ipairs(c.rows) do
    local lim = crafts[UI.craftOffset + i]
    row.lim = lim
    if lim then
      for k, h in ipairs(c.headers) do
        if row.cells[k] then row.cells[k]:SetText(ns.Sniper.CraftCellText(lim, h.col.key)) end
      end
      if not row.target:HasFocus() then row.target:SetText(ns.Sniper.CraftCellText(lim, "target")) end
      row:Show()
    else
      row:Hide()
    end
  end
end

local function layoutColumns()
  local mode = panelMode() and ns.settings.tab or ns.settings.mode
  if farmMode() then mode = mode .. ":" .. (ns.settings.farmView or "session") end
  if frame.layoutMode == mode then return end
  frame.layoutMode = mode
  local sm = snipeMode()
  frame.list:ClearAllPoints()
  frame.list:SetPoint("TOPLEFT", 10, sm and SNIPE_LIST_TOP or LIST_TOP)
  frame.list:SetHeight((visibleRows() + 1) * ROW_H + 4)
  frame.crafts:SetShown(sm)
  local cols = columns()
  local x = 0
  for _, row in ipairs(rows) do row.snipe:Hide() end
  for i, h in ipairs(frame.headers) do
    local col = cols[i]
    h.col = col
    h:ClearAllPoints()
    if col then
      h:SetWidth(col.width)
      h:SetPoint("TOPLEFT", x + 4, 0)
      h:Show()
      for _, row in ipairs(rows) do
        local fs = row.cells[i]
        fs:ClearAllPoints()
        fs:SetPoint("LEFT", x + 2, 0)
        fs:SetWidth(col.width - 4)
        fs:Show()
        if col.key == "snipe" then
          row.snipe:ClearAllPoints()
          row.snipe:SetPoint("LEFT", x, 0)
        end
      end
      x = x + col.width
    else
      h:Hide()
      for _, row in ipairs(rows) do row.cells[i]:Hide() end
    end
  end
end

local function cellText(r, key)
  if repMode() then return ns.Reputation.CellText(r, key, UI.repPlan) end
  if snipeMode() then return ns.Sniper.CellText(r, key) end
  if cdMode() then return ns.Cooldowns.CellText(r, key) end
  if listPanel() then return listPanel().CellText(r, key) end
  if key == "snipe" then return "" end
  if key == "name" then
    local col = COLORS[r.color] or COLORS.unknown
    local name = "|c" .. col .. r.name .. "|r"
    if not r.known then name = "|cff66ccff[L]|r " .. name end
    if r.outMin then
      name = string.format("|cffc080ff[%d-%d]|r ", r.outMin, r.outMax) .. name
    elseif r.var then
      name = "|cffc080ff[rnd]|r " .. name
    end
    if UI.IsShuffle(r) then name = "|cff40ff40[V]|r " .. name end
    if r.cd then name = "|cffffd100[cd]|r " .. name end
    if ns.Planner.Steps(r.tree) > 1 then name = name .. " |cffaaaaaa+chain|r" end
    local lim = ns.Sniper.IsTicked(r.spell) and ns.Sniper.Limit(r.spell)
    if lim and lim.noRoom then name = "|cffff8040no room|r " .. name end
    return name
  elseif key == "profit" then
    return Util.Money(r.profit)
  elseif key == "vprofit" then
    if not r.vendorProfit then return "—" end
    local m = Util.Money(r.vendorProfit) .. (r.vendorEst and " ~" or "")
    return r.vendorProfit > 0 and m or ("|cff808080" .. m .. "|r")
  elseif key == "pct" then
    return r.pct and (math.floor(r.pct * 100 + 0.5) .. "%") or "-"
  elseif key == "where" then
    return r.where == "ah" and (r.sell.thin and "|cffff8040AH|r" or "AH") or "vendor"
  elseif key == "listings" then
    return r.sell.listings and tostring(r.sell.listings) or "-"
  elseif key == "sold" then
    return ns.Sales.Format(r.sales and r.sales.perDay)
  elseif key == "batch" then
    return UI.BatchText(r)
  elseif key == "bprofit" then
    local v, est = UI.BatchProfit(r)
    if not v then return "—" end
    return Util.Money(v) .. (est and " ~" or "")
  elseif key == "time" then
    local t, unknown, fast = UI.Time(r)
    if not t then return "—" end
    if unknown then return "|cffff8040>" .. UI.TimeText(t, true) .. "|r" end
    return UI.TimeText(t, true) .. (fast and FAST_MARK or "")
  elseif (key == "ahgh" or key == "vgh") and r.cd then
    return "|cff808080cd|r"
  elseif key == "ahgh" then
    local v, fast = PL.AHPerHour(r)
    return UI.PerHourText(v) .. (fast and FAST_MARK or "")
  elseif key == "vgh" then
    local v, fast = PL.VendorPerHour(r)
    return UI.PerHourText(v, v and r.vendorEst) .. (fast and FAST_MARK or "")
  elseif key == "profs" then
    return UI.ProfsText(r)
  elseif key == "conf" then
    if not r.conf then return "-" end
    return "|c" .. PL.CONF_COLOR[r.conf] .. PL.CONF_SHORT[r.conf] .. "|r"
  end
  return ""
end
UI.CellText = cellText
UI.SortValue = function(r, key)
  if repMode() then return ns.Reputation.SortValue(r, key) end
  if snipeMode() then return ns.Sniper.SortValue(r, key) end
  if cdMode() then return ns.Cooldowns.SortValue(r, key) end
  if listPanel() then return listPanel().SortValue(r, key) end
  return sortValue(r, key)
end

-- The recipe of a list row you can ignore: a Crafts row, or a recipe step of the Level route (not training or a
-- bought tool). → spell ID or nil
function UI.RecipeSpell(r)
  if not r then return nil end
  if levelMode() then
    if r.train or r.bought then return nil end
    return r.rspell
  end
  if not panelMode() then return r.spell end
  return nil
end

local IGNORED_ROWS = 10
local IGNORED_ROW_H = 24

-- The Ignored recipes popup's rows: name (profession) and an Unignore button each.
function UI.RefreshIgnored()
  local f = frame and frame.ignPop
  if not f then return end
  local list = ns.Ignore.List()
  f.offset = math.max(0, math.min(f.offset or 0, #list - IGNORED_ROWS))
  f.title:SetText(string.format("Ignored recipes (%d)", #list))
  f.empty:SetShown(#list == 0)
  for i, row in ipairs(f.rows) do
    local e = list[f.offset + i]
    row.spell = e and e.spell
    if e then
      row.name:SetText(string.format("%s |cff999999(%s)|r", e.name, e.line and Util.LineName(e.line) or "?"))
      row.name:Show()
      row.unignore:Show()
    else
      row.name:Hide()
      row.unignore:Hide()
    end
  end
end

-- Opens (or closes) the Ignored recipes popup beside the popup holding the button that was clicked.
function UI.OpenIgnored(owner)
  local f = frame.ignPop
  if f:IsShown() and f.owner == owner then
    f:Hide()
    return
  end
  f.owner = owner
  f:ClearAllPoints()
  f:SetPoint("TOPLEFT", owner:GetParent(), "TOPRIGHT", 4, 0)
  f.offset = 0
  UI.RefreshIgnored()
  f:Show()
end

-- Right-click on a list row: a small menu to ignore (or unignore) its recipe.
function UI.RowMenu(row)
  local spell = UI.RecipeSpell(row.result)
  local m = frame.rowMenu
  if not spell then
    m:Hide()
    return
  end
  local name = ns.Ignore.Name(spell)
  local label = (ns.Ignore.Is(spell) and "Unignore " or "Ignore ") .. name
  m.spell, m.tab = spell, UI.ActiveTab()
  m.title:SetText(name)
  m.toggle:SetText(label)
  local w = math.max(150, 7 * #label + 30)
  m.toggle:SetWidth(w)
  m:SetWidth(w + 24)
  m:ClearAllPoints()
  m:SetPoint("TOPLEFT", row, "BOTTOMLEFT", 40, 0)
  m:Show()
end

-- The ignore list's UI: the row menu, the detail pane's button and the Ignored recipes popup.
local function buildIgnoreUI(child)
  local m = popup("ForeverCrafterRowMenu", frame, "", nil, 200, 36 + 26 + 40)
  m.toggle = button(m, 150, "Ignore", function()
    if m.spell then ns.Ignore.ToggleAndSay(m.spell) end
    m:Hide()
  end)
  m.toggle:SetPoint("TOPLEFT", 12, -34)
  hint(m.toggle, { "Ignore a recipe", "Never recommend it: Crafts, What-if, chains, the Level route and the Sniper "
    .. "work without it. Account-wide; undo it in Filters... or Settings... > Ignored." })
  frame.rowMenu = m

  local b = button(child, 150, "Ignore this recipe", function(self)
    if self.spell then ns.Ignore.ToggleAndSay(self.spell) end
  end)
  b:SetPoint("TOPLEFT", 0, 0)
  b:Hide()
  hint(b, { "Ignore this recipe", "Cannot or will not learn it (a quest chain, a rare drop)? Ignored recipes are "
    .. "never recommended and the route is worked out without it.", "Undo it in Settings... or Filters... > Ignored." })
  frame.ignBtn = b

  local f = popup("ForeverCrafterIgnored", frame, "Ignored recipes", "Never recommended anywhere; account-wide",
    340, 46 + IGNORED_ROWS * IGNORED_ROW_H + 40)
  f.rows = {}
  for i = 1, IGNORED_ROWS do
    local y = -46 - (i - 1) * IGNORED_ROW_H
    local row = {}
    row.name = text(f, "small")
    row.name:SetPoint("TOPLEFT", 12, y - 5)
    row.name:SetWidth(230)
    row.name:SetJustifyH("LEFT")
    if row.name.SetWordWrap then row.name:SetWordWrap(false) end
    row.unignore = button(f, 76, "Unignore", function()
      if row.spell then ns.Ignore.ToggleAndSay(row.spell) end
    end)
    row.unignore:SetPoint("TOPLEFT", 252, y)
    f.rows[i] = row
  end
  f.empty = text(f, "small", 0.7, 0.7, 0.7)
  f.empty:SetPoint("TOPLEFT", 12, -50)
  f.empty:SetWidth(316)
  f.empty:SetText("No ignored recipes. Right-click a recipe in the Crafts or Level list, or /crafter ignore <name>.")
  f:EnableMouseWheel(true)
  f:SetScript("OnMouseWheel", function(_, delta)
    f.offset = (f.offset or 0) - delta
    UI.RefreshIgnored()
  end)
  frame.ignPop = f
end

local IGNORED_HINT = { "Ignored recipes", "The recipes you ignore (right-click a recipe in the Crafts or Level "
  .. "list, or /crafter ignore <name>): never recommended in Crafts, What-if, chains, Level or the Sniper.",
  "Account-wide. Unignore them here." }

local function build()
  frame = CreateFrame("Frame", "ForeverCrafterFrame", UIParent, "BackdropTemplate")
  frame:SetSize(FRAME_W, 520)
  frame:SetPoint("CENTER")
  frame:SetFrameStrata("DIALOG")
  frame:SetToplevel(true)
  if frame.SetBackdrop then
    frame:SetBackdrop(BACKDROP)
    frame:SetBackdropColor(0.04, 0.06, 0.1, 0.95)
    frame:SetBackdropBorderColor(0.4, 0.6, 0.9, 1)
  end
  frame:EnableMouse(true)
  frame:SetMovable(true)
  frame:SetClampedToScreen(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  if UISpecialFrames then table.insert(UISpecialFrames, "ForeverCrafterFrame") end
  -- Header: row 1 = the title, the tab strip (or the game's tabs under the frame), Scan AH and Close at the top
  -- right; row 2 = the active tab's controls, laid out by layoutRow in Refresh (see headerRow); then the status line.
  frame.title = text(frame, nil, 1, 0.82, 0)
  frame.title:SetText("ForeverCrafter " .. ns.VERSION)
  frame.title:SetPoint("LEFT", frame, "TOPLEFT", 14, ROW1_Y)
  local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -2, -2)
  frame.close = close
  frame.scan = button(frame, 80, "Scan AH", function() ns.Scanner.Start() end)
  frame.scan:SetPoint("RIGHT", frame, "TOPRIGHT", -36, ROW1_Y)
  hint(frame.scan, { "Scan AH", "Take a snapshot of the whole auction house (open the AH first). The game allows "
    .. "one every few minutes. Also: /crafter scan" })

  -- Tab strip, fixed labels; the active tab is highlighted in Refresh. The game's tab buttons under the frame
  -- when the client has them, else one row of buttons right of the title.
  frame.tabs, frame.tabList = {}, {}
  frame.tabTemplate = PanelTemplates_SetTab ~= nil and PanelTemplates_SetNumTabs ~= nil
  for i, t in ipairs(TAB_STRIP) do
    local key, b = t[1], nil
    if frame.tabTemplate then
      b = CreateFrame("Button", "ForeverCrafterFrameTab" .. i, frame, "PanelTabButtonTemplate")
      b:SetID(i)
      b:SetText(t[2])
      if i == 1 then b:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", 12, 2) end
    else
      b = button(frame, 60, t[2])
      b:SetWidth(math.max(56, (b:GetTextWidth() or 0) + 24))
    end
    b.key = key
    b:SetScript("OnClick", function() UI.ShowTab(key) end)
    hint(b, t[3])
    frame.tabs[key] = b
    frame.tabList[i] = b
  end
  if frame.tabTemplate then
    PanelTemplates_SetNumTabs(frame, #TAB_STRIP)
  else
    frame.tabList[1].gapBefore = 20
    local strip = { frame.title }
    for _, b in ipairs(frame.tabList) do table.insert(strip, b) end
    layoutRow(frame, strip, 14, ROW1_Y)
  end

  -- Crafts tab: profession, mode, Known / Learnable (My character) or the What-if controls, Filters...
  frame.prof = button(frame, 160, "", cycleProfession)
  hint(frame.prof, { "Profession", "Click to show the next profession (All = every profession)." })
  frame.mode = button(frame, 130, "", function() UI.SetMode(whatIf() and "char" or "whatIf") end)
  hint(frame.mode, { "My character / What-if", "My character: this character's recipes and skill.",
    "What-if: every profession at a skill cap, with chains across professions." })
  frame.known = checkBox(frame, "Known", "showKnown")
  hint(frame.known, { "Known", "Show the recipes this character knows." })
  frame.learn = checkBox(frame, "Learnable", "showLearnable")
  hint(frame.learn, { "Learnable", "Show the recipes your skill allows but you have not learned yet (from a trainer, "
    .. "a vendor or the AH)." })
  local wi = {}
  wi.cap = editBox(frame, 36, "Skill cap", function()
    return tostring(ns.settings.whatIf.cap or PL.DEFAULT_CAP)
  end, function(v)
    local n = tonumber(v)
    if n and n >= 1 then
      ns.settings.whatIf.cap = math.floor(n)
      UI.SettingsChanged()
    end
  end)
  hint(wi.cap, { "Skill cap", "The skill every profession has in What-if (Overrides... for single professions)." })
  wi.overrides = button(frame, 90, "Overrides...", function()
    UI.overrides = UI.overrides or buildOverrides()
    togglePopup(UI.overrides)
  end)
  hint(wi.overrides, { "Skill cap per profession", "Overrides the Skill cap box for single professions.",
    "Also: /crafter cap <profession> <n|clear>" })
  wi.conf = button(frame, 120, "", function()
    local w = ns.settings.whatIf
    w.minConf = (w.minConf or 4) % #PL.CONF + 1
    UI.SettingsChanged()
  end)
  hint(wi.conf, function()
    local lines = { "Minimum confidence", "How sure it must be that each recipe in a chain can be learned:" }
    for i, label in ipairs(PL.CONF) do
      table.insert(lines, (i == PL.WhatIfOptions().minConf and "> " or "  ") .. i .. " " .. label)
    end
    return lines
  end)
  wi.max = button(frame, 130, "", function()
    local w = ns.settings.whatIf
    local cycle = { [1] = 2, [2] = 3, [3] = 0, [0] = 1 }
    w.maxPrimaries = cycle[w.maxPrimaries or 2] or 2
    UI.SettingsChanged()
  end)
  hint(wi.max, { "Max primary professions", "The most primary professions a chain may need (1, 2, 3 or any).",
    "Cooking and First Aid are secondary and do not count." })
  frame.wi = wi

  -- Filters... popup: the thresholds you rarely change.
  frame.filters = button(frame, 80, "Filters...", function() togglePopup(UI.filtersPop) end)
  hint(frame.filters, function()
    local s = ns.settings
    return { "Filters", "Min profit " .. Util.Money(s.minProfit or 0) .. ", Min AH listings " .. (s.minListings or 1)
      .. ", Min sold/day " .. frame.minSold:GetText() .. ", Min batch " .. (s.minBatch or 1)
      .. ", Vendor shuffles " .. (s.vendorShuffles and "on" or "off") }
  end)
  local fp = popup("ForeverCrafterFilters", frame.filters, "Filters", nil, 240, 36 + 6 * 26 + 44)
  fp.boxX = 150
  frame.minProfit = editBox(fp, 54, "Min profit (g)", function()
    return tostring((ns.settings.minProfit or 0) / 10000)
  end, function(v)
    local c = Util.ParseMoney(v)
    if c and c >= 0 then ns.settings.minProfit = c end
  end)
  hint(frame.minProfit, { "Min profit (g)", "Hide crafts that earn less than this a craft (the vendor profit with "
    .. "Vendor shuffles on)." })
  frame.minListings = editBox(fp, 32, "Min AH listings", function()
    return tostring(ns.settings.minListings or 1)
  end, function(v)
    local n = tonumber(v)
    if n and n >= 1 then
      ns.settings.minListings = math.floor(n)
      UI.Recompute()
    end
  end)
  hint(frame.minListings, { "Min AH listings", "An item needs at least this many AH listings for its AH price to "
    .. "count as a sale price: prices from thinner markets are ignored." })
  frame.minSold = editBox(fp, 36, "Min sold/day", function()
    local n = ns.settings.minSoldPerDay or 0
    return n == math.floor(n) and string.format("%d", n) or tostring(n)
  end, function(v)
    local n = tonumber(v)
    if n and n >= 0 then ns.settings.minSoldPerDay = n end
  end)
  hint(frame.minSold, { "Min sold/day", "Hide crafts sold on the AH whose item sells fewer than this many per day "
    .. "in your region (TradeSkillMaster), or that TSM has no data for. 0 = off.",
    "Vendor sales are never hidden. Profit is not changed." })
  frame.minBatch = editBox(fp, 32, "Min batch", function()
    return tostring(ns.settings.minBatch or 1)
  end, function(v)
    local n = tonumber(v)
    if n and n >= 1 then ns.settings.minBatch = math.floor(n) end
  end)
  hint(frame.minBatch, { "Min batch", "Hide crafts whose cheap batch is smaller: the crafts you can make from the "
    .. "cheap AH listings before a craft earns less than 75% of the first one's profit. 1 = off.",
    "Buy the batch, craft it, let the AH restock, repeat. With Vendor shuffles on it uses the vendor batch." })
  -- Show only crafts that profit at a vendor.
  frame.shuffles = checkBox(fp, "Vendor shuffles", "vendorShuffles", function(on)
    if on and ns.settings.sort == "profit" then
      ns.settings.sort, ns.settings.sortDesc = "vprofit", true
    elseif not on and ns.settings.sort == "vprofit" then
      ns.settings.sort, ns.settings.sortDesc = "profit", true
    end
  end)
  hint(frame.shuffles, { "Vendor shuffles", "Show only crafts that make a profit when the item is sold to a vendor "
    .. "(the reagents may come from the AH, a vendor or other crafts), even when the AH pays more.",
    "Min profit then applies to the vendor profit; Min sold/day and Min AH listings do not apply." })
  fp.ignored = button(fp, 110, "Ignored...", function(self) UI.OpenIgnored(self) end)
  hint(fp.ignored, IGNORED_HINT)
  for i, c in ipairs({ frame.minProfit, frame.minListings, frame.minSold, frame.minBatch, frame.shuffles,
    fp.ignored }) do
    formRow(fp, c, i)
  end
  UI.filtersPop = fp

  -- Sniper tab.
  local sn = {}
  sn.floor = editBox(frame, 32, "Keep g/h %", function()
    return tostring(math.floor(ns.Sniper.Floor() * 100 + 0.5))
  end, function(v)
    local n = tonumber(v)
    if n and n >= 0 and n <= 99 then
      ns.Sniper.SetFloor(n / 100)
      UI.Recompute()
    end
  end)
  hint(sn.floor, { "Keep g/h %", "A deal must keep a ticked craft at this share of its g/h (Vend g/h for a vendor "
    .. "sale, AH g/h otherwise). For an AH sale, of the g/h it would earn if the sale price fell 10%.",
    "The room left is spread as one markup over the craft's AH reagents. Lower = higher max prices." })
  sn.start = button(frame, 70, "Start", function()
    if ns.Sniper.running then ns.Sniper.Stop() else ns.Sniper.Start() end
  end)
  hint(sn.start, { "Start / Stop", "Search the watched reagents one at a time (the AH must be open). Stops when the AH "
    .. "closes or every need is met." })
  sn.buy = button(frame, 250, "Buy", function()
    local _, w = ns.Sniper.BuyTarget(UI.selected)
    ns.Sniper.Buy(w)
  end)
  hint(sn.buy, { "Buy", "Buys the selected reagent's deal, or the deal furthest under its max. One purchase per click "
    .. "(the game requires it). A commodity's price is checked again before it is confirmed; above the max it is "
    .. "cancelled." })
  sn.clear = button(frame, 80, "Untick all", function()
    ns.Sniper.Clear()
    UI.Recompute()
    UI.Refresh()
  end)
  hint(sn.clear, { "Untick all", "Stop watching every ticked craft (the S column)." })
  sn.forget = button(frame, 110, "Forget bought", function()
    ns.Sniper.ForgetBought()
    UI.Recompute()
    UI.Refresh()
  end)
  hint(sn.forget, { "Forget bought", "What you bought counts as owned until it arrives in your bags from the mail. "
    .. "Forget it, e.g. if you sold or used it. Also forgets which reagents were met, so they are searched again." })
  -- Scroll to buy: each mouse-wheel step over it is one Buy (a hardware event), only when a buy is ready.
  sn.wheel = button(frame, 200, "Scroll to buy", function()
    ns.Sniper.QuickBuy(UI.SnipeSelected())
  end)
  sn.wheel:EnableMouseWheel(true)
  sn.wheel:SetScript("OnMouseWheel", function()
    ns.Sniper.QuickBuy(UI.SnipeSelected())
  end)
  hint(sn.wheel, { "Scroll to buy", "Turn the mouse wheel over this button: each wheel step does what the Buy button "
    .. "does, but only when a deal (or a Confirm) is ready, one purchase at a time. Nothing happens while a purchase "
    .. "is in flight.", "Or bind Sniper: buy in Options > Keybindings > AddOns (e.g. to the mouse wheel)." })
  frame.sn = sn

  -- Reputation tab.
  frame.repGoal = editBox(frame, 54, "Rep goal", function()
    local g = ns.settings.repGoal or 0
    return g > 0 and tostring(g) or ""
  end, function(v)
    local n = tonumber(v)
    if v == "" or (n and n >= 0) then
      ns.settings.repGoal = n and math.floor(n) or 0
      UI.Recompute()
    end
  end)
  hint(frame.repGoal, { "Rep goal", "Reputation points today's plan works toward. Blank = up to the next standing." })
  frame.repSources = button(frame, 150, "", function()
    ns.settings.repSources = ns.Reputation.CratesOnly() and "all" or "crates"
    UI.Recompute()
    UI.Refresh()
  end)
  hint(frame.repSources, { "Sources", "Writs + crates: today's plan takes the cheapest of Craftsman's Writs and "
    .. "notarised crates.", "Crates only: notarised crates (filled crates for Merchant's Favor) only, never writs. "
    .. "Crates need Friendly.", "Or /crafter rep crates, /crafter rep all." })
  frame.repOwned = checkBox(frame, "Owned", "repOwned", function() UI.Recompute() end)
  hint(frame.repOwned, { "Use owned", "Today's plan uses the crates, receipts, sealed crates, writs and fill items in "
    .. "your bags and bank first (free), and buys only the rest. The plan lists what it takes and from where; the "
    .. "Sniper never buys it.", "The bank counts once you have opened it this session or before." })
  frame.repValue = button(frame, 110, "", function()
    ns.settings.repOwnValue = ns.Reputation.OwnValueMode() and "free" or "ah"
    UI.Recompute()
    UI.Refresh()
  end)
  hint(frame.repValue, { "Owned value", "AH price (default): each owned item costs the plan what it would net if you "
    .. "sold it (cheapest AH listing less the cut and deposit, or its vendor price if higher; 0 if it cannot be "
    .. "sold). Using it then competes fairly with buying: the plan uses it only when that is cheaper, and lists the "
    .. "ones worth selling under Sell instead. Spend counts only the gold you pay.",
    "Free: owned items cost nothing and are always used first." })
  frame.repGuild = checkBox(frame, "Guild bank", "repGuild", function() UI.Recompute() end)
  hint(frame.repGuild, function()
    local snap = ns.Owned.GuildSnapshot()
    return { "Use guild bank", "Also use what your guild bank holds (off by default: its items are shared). The addon "
      .. "reads it when you open the guild bank; each tab's withdrawals left today cap what counts (one stack per "
      .. "withdrawal; approximate).", snap and ("Last seen " .. Util.Age(snap.time) .. ".")
      or "Not seen yet: open your guild bank once." }
  end)
  frame.repSniper = button(frame, 120, "Send to Sniper", function()
    ns.Print(ns.Reputation.SniperMessage(ns.Reputation.SendToSniper(UI.repPlan)))
    UI.Refresh()
  end)
  hint(frame.repSniper, function()
    local R = ns.Reputation
    local ah, vendor, cost = R.SniperLists(UI.repPlan)
    local lines = { "Send to Sniper", string.format("Put today's plan's AH items (%d, %s) in the Sniper tab as one row, "
      .. "each up to the highest price step the plan was priced at. Vendor items (%d) are not sniped.", #ah,
      Util.Money(cost), #vendor) }
    if R.InSniper() then
      table.insert(lines, R.SniperOutdated() and "The row is outdated (a new snapshot or goal): click to replace it."
        or "Click again to take it out.")
    end
    return lines
  end)

  -- Shelves tab.
  local sh = {}
  sh.max = editBox(frame, 32, "Max listed", function()
    return tostring(ns.settings.shelfMaxListed or 5)
  end, function(v)
    local n = tonumber(v)
    if n and n >= 0 and n <= 999 then
      ns.settings.shelfMaxListed = math.floor(n)
      UI.Recompute()
    end
  end)
  hint(sh.max, { "Max listed", "Show items this realm has at most this many of on the AH (last snapshot). 0 = only "
    .. "empty shelves." })
  sh.min = editBox(frame, 50, "Min value (g)", function()
    return tostring((ns.settings.shelfMinValue or 0) / 10000)
  end, function(v)
    local c = Util.ParseMoney(v)
    if c and c >= 0 then
      ns.settings.shelfMinValue = c
      UI.Recompute()
    end
  end)
  hint(sh.min, { "Min value", "Hide items worth less than this each (TSM realm market value, else region average)." })
  sh.gear = checkBox(frame, "BoE gear", "shelfGear", function() UI.Recompute() end)
  hint(sh.gear, { "BoE gear", "Also show weapons and armour. Off by default: their stats are random, so one value "
    .. "fits them badly." })
  sh.realms = editBox(frame, 32, "Realm share 1 /", function()
    return tostring(ns.settings.shelfRealms or 15)
  end, function(v)
    local n = tonumber(v)
    if n and n >= 1 and n <= 1000 then
      ns.settings.shelfRealms = math.floor(n)
      UI.Recompute()
    end
  end)
  hint(sh.realms, { "Realm share", "The share of the region's sales this realm sees: 1 / this number. TSM's region "
    .. "data has no listing counts to estimate it from, so set it yourself (15 = about one of fifteen equal realms).",
    "Expected sales a day, Supply and Score use it." })
  frame.sh = sh

  -- Farm tab.
  local fm = {}
  fm.start = button(frame, 70, "Start", function()
    if ns.Farm.Current() then ns.Farm.Stop() else ns.Farm.Start() end
    UI.Recompute()
    UI.Refresh()
  end)
  hint(fm.start, { "Start / Stop", "Start counts your loot, looted money and time; Stop saves the session (the last "
    .. ns.Farm.KEEP .. " per character) with today's item values." })
  fm.pause = button(frame, 70, "Pause", function()
    if not ns.Farm.Pause("you") then ns.Farm.Resume() end
    UI.Recompute()
    UI.Refresh()
  end)
  hint(fm.pause, { "Pause / Resume", "Stops the clock (it also stops by itself while you are AFK or logged out); "
    .. "loot is not counted while paused." })
  fm.view = button(frame, 110, "", function()
    ns.settings.farmView = ns.Farm.BestView() and "session" or "best"
    UI.selected, UI.offset = nil, 0
    UI.Recompute()
    UI.Refresh()
  end)
  hint(fm.view, { "This session / Best farms", "This session: the items of the running (or last) session.",
    "Best farms: your saved sessions by zone, best gold per hour first." })
  fm.guide = button(frame, 110, "Farms", function()
    ns.settings.farmView = ns.Farm.GuideView() and "session" or "farms"
    UI.selected, UI.offset = nil, 0
    UI.Recompute()
    UI.Refresh()
  end)
  hint(fm.guide, { "Farms", "Built-in farms: Wowhead Forever loot tables x today's prices = gold per kill or node, "
    .. "x kills or nodes per hour (learned from your Farm sessions in the zone, else assumed)." })
  frame.fm = fm
  -- Nodes/h (Farms view): your own rate for the selected node farm.
  frame.fmRate = editBox(frame, 40, "Nodes/h", function()
    return ns.FarmGuide.RateBoxText(UI.selected)
  end, function(v)
    if ns.FarmGuide.SetRate(UI.selected, v) then UI.Recompute() end
  end)
  hint(frame.fmRate, { "Nodes/h", "Your own nodes per hour for the selected herb or ore farm (it beats the learned "
    .. "and the assumed rate). Blank = not set. 1 to 9999." })

  -- Level tab: profession, From, To, Recalculate, Settings..., Send to Sniper.
  local lv = {}
  local function levelSet()
    UI.selected, UI.offset = nil, 0
    UI.Recompute()
  end
  lv.prof = button(frame, 140, "", function()
    local lines, cur = ns.Level.Lines(), ns.settings.levelLine or ns.Level.DefaultLine()
    local nxt = lines[1]
    for i, line in ipairs(lines) do
      if line == cur then nxt = lines[i % #lines + 1] end
    end
    ns.settings.levelLine, ns.settings.levelFrom = nxt, nil
    levelSet()
    UI.Refresh()
  end)
  hint(lv.prof, { "Profession", "Click for the next crafting profession (also ones you have not learned: the route "
    .. "then starts with the Apprentice training)." })
  lv.from = editBox(frame, 36, "From", function()
    return ns.settings.levelFrom and tostring(ns.settings.levelFrom) or ""
  end, function(v)
    local n = tonumber(v)
    if v == "" then
      ns.settings.levelFrom = nil
    elseif n and n >= 1 and n < ns.Level.MAX_SKILL then
      ns.settings.levelFrom = math.floor(n)
    end
    levelSet()
  end)
  hint(lv.from, { "From", "The skill to start at. Blank = your skill now (1 for a profession you do not have)." })
  lv.to = editBox(frame, 36, "To", function()
    return tostring(ns.settings.levelTo or ns.Level.MAX_SKILL)
  end, function(v)
    local n = tonumber(v)
    if n and n >= 2 and n <= ns.Level.MAX_SKILL then
      ns.settings.levelTo = math.floor(n)
      levelSet()
    end
  end)
  hint(lv.to, { "To", "The skill to reach (up to " .. ns.Level.MAX_SKILL .. ")." })
  lv.recalc = button(frame, 90, "Recalculate", function()
    UI.selected, UI.offset = nil, 0
    ns.Level.Recalculate()
    UI.Recompute()
    UI.Refresh()
  end)
  hint(lv.recalc, { "Recalculate", "Work the route out again (it also does when a setting or the snapshot changes)." })
  lv.settings = button(frame, 80, "Settings...", function() togglePopup(frame.lvPop) end)
  hint(lv.settings, function()
    local rank, src = ns.Level.PerkRank()
    return { "Level settings", string.format("Working Overtime rank %d (%s), Min sold/d %s, Min sale %s%%.", rank, src,
      tostring(ns.settings.levelMinSold or 50), tostring(math.floor((ns.settings.levelMinRate or 0.5) * 100 + 0.5))) }
  end)
  lv.sniper = button(frame, 120, "Send to Sniper", function()
    local r = ns.Level.SendToSniper()
    if r == nil then
      ns.Print("no route with AH reagents to snipe")
    elseif r then
      ns.Print("the route's AH reagents are in the Sniper tab")
    else
      ns.Print("the route is no longer in the Sniper tab")
    end
    UI.Refresh()
  end)
  hint(lv.sniper, { "Send to Sniper", "Put every AH reagent of the route (the full quantity) in the Sniper tab, "
    .. "each up to the highest price step the route was priced at. Click again to take it out." })
  frame.lv = lv
  -- Settings... popup: Working Overtime and the strict resale rule.
  local lp = popup("ForeverCrafterLevelSettings", lv.settings, "Level settings", nil, 220, 36 + 4 * 26 + 44)
  lp.boxX = 130
  lp.wo = editBox(lp, 24, "Overtime", function()
    return ns.settings.levelWO and tostring(ns.settings.levelWO) or ""
  end, function(v)
    local n = tonumber(v)
    if v == "" then
      ns.settings.levelWO = nil
    elseif n and n >= 0 and n <= 5 then
      ns.settings.levelWO = math.floor(n)
    end
    levelSet()
  end)
  hint(lp.wo, function()
    local rank, src = ns.Level.PerkRank()
    return { "Working Overtime", "Your rank (0-5) of the Working Overtime perk: +4% chance of a skill point per "
      .. "rank. Blank = read it from the game.", string.format("Now: rank %d (%s).", rank, src) }
  end)
  lp.minSold = editBox(lp, 36, "Min sold/d", function()
    return tostring(ns.settings.levelMinSold or 50)
  end, function(v)
    local n = tonumber(v)
    if n and n >= 0 then
      ns.settings.levelMinSold = n
      levelSet()
    end
  end)
  hint(lp.minSold, { "Min sold/d", "A crafted item counts at its AH value only if it sells at least this many a day "
    .. "in your region (TradeSkillMaster) - and then only one day of this realm's share; the rest counts at the "
    .. "vendor price." })
  lp.minRate = editBox(lp, 32, "Min sale %", function()
    return tostring(math.floor((ns.settings.levelMinRate or 0.5) * 100 + 0.5))
  end, function(v)
    local n = tonumber(v)
    if n and n >= 0 and n <= 100 then
      ns.settings.levelMinRate = n / 100
      levelSet()
    end
  end)
  hint(lp.minRate, { "Min sale %", "...and only if at least this share of its auctions sell (TSM region sale rate)." })
  lp.ignored = button(lp, 110, "Ignored...", function(self) UI.OpenIgnored(self) end)
  hint(lp.ignored, IGNORED_HINT)
  for i, c in ipairs({ lp.wo, lp.minSold, lp.minRate, lp.ignored }) do formRow(lp, c, i) end
  frame.lvPop = lp

  -- Every row-2 control, for Refresh to hide the ones of the other tabs.
  frame.header = { frame.prof, frame.mode, frame.known, frame.learn, wi.cap, wi.overrides, wi.conf, wi.max,
    frame.filters, sn.floor, sn.start, sn.buy, sn.clear, sn.forget, sn.wheel, frame.repGoal, frame.repSources, frame.repSniper,
    frame.repOwned, frame.repValue, frame.repGuild, sh.max,
    sh.min, sh.gear, sh.realms, fm.start, fm.pause, fm.view, fm.guide, frame.fmRate, lv.prof, lv.from, lv.to, lv.recalc,
    lv.settings, lv.sniper }

  frame.status = text(frame, "small", 0.8, 0.8, 0.8)
  frame.status:SetPoint("TOPLEFT", 14, -66)
  frame.status:SetWidth(FRAME_W - 30)

  -- List.
  local list = CreateFrame("Frame", nil, frame)
  list:SetPoint("TOPLEFT", 10, LIST_TOP)
  list:SetSize(LIST_W, (ROWS + 1) * ROW_H + 4)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta)
    UI.offset = math.max(0, math.min(UI.offset - delta * 3, math.max(#UI.view - visibleRows(), 0)))
    UI.Refresh()
  end)
  frame.list = list
  buildCrafts()
  frame.headers = {}
  for _ = 1, MAX_COLUMNS do
    local h = CreateFrame("Button", nil, list)
    h:SetSize(50, ROW_H)
    h.text = text(h, "small", 1, 0.82, 0)
    h.text:SetPoint("LEFT", 2, 0)
    h:SetScript("OnClick", function(self)
      local key = self.col.key
      local cur, desc = sortSetting()
      if cur == key then
        setSort(key, not desc)
      elseif repMode() then
        setSort(key, key == "rtier" or key == "rrep")
      elseif snipeMode() then
        setSort(key, key ~= "name" and key ~= "cheap" and key ~= "davg" and key ~= "max" and key ~= "seen")
      elseif cdMode() then
        setSort(key, key == "cprofit" or key == "ccd")
      elseif shelfMode() then
        setSort(key, key ~= "sname" and key ~= "slisted" and key ~= "smin" and key ~= "ssupply")
      elseif farmMode() then
        setSort(key, key ~= "fitem" and key ~= "fhow" and key ~= "fzone" and key ~= "fchars" and key ~= "gname"
          and key ~= "gzone" and key ~= "gtop")
      elseif levelMode() then
        setSort(key, key ~= "lrange" and key ~= "lrecipe")
      else
        setSort(key, key ~= "name" and key ~= "profs" and key ~= "conf" and key ~= "time")
      end
      UI.ApplyFilter()
      UI.Refresh()
    end)
    h:SetScript("OnEnter", function(self)
      if self.col and self.col.hint then UI.ShowHint(self, { self.col.title or self.col.label, self.col.hint }) end
    end)
    h:SetScript("OnLeave", UI.HideHint)
    table.insert(frame.headers, h)
  end
  rows = {}
  for i = 1, ROWS do
    local row = CreateFrame("Button", nil, list)
    row:SetSize(LIST_W - 8, ROW_H)
    row:SetPoint("TOPLEFT", 4, -i * ROW_H)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
    row.sel = row:CreateTexture(nil, "BACKGROUND")
    row.sel:SetAllPoints()
    row.sel:SetColorTexture(0.3, 0.5, 0.9, 0.25)
    row.snipe = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    row.snipe:SetSize(20, 20)
    row.snipe:SetPoint("LEFT", 0, 0)
    row.snipe:SetScript("OnClick", function(self)
      local r = row.result
      if r then ns.Sniper.Toggle(r) end
      self:SetChecked(r ~= nil and ns.Sniper.IsTicked(r.spell))
      UI.Refresh()
    end)
    row.snipe:SetScript("OnEnter", function(self) UI.ShowHint(self, { SNIPE_COL.title, SNIPE_COL.hint }) end)
    row.snipe:SetScript("OnLeave", UI.HideHint)
    row.snipe:Hide()
    row.cells = {}
    for _ = 1, MAX_COLUMNS do
      local fs = text(row, "small")
      fs:SetJustifyV("MIDDLE")
      if fs.SetWordWrap then fs:SetWordWrap(false) end
      table.insert(row.cells, fs)
    end
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetScript("OnClick", function(self, mouse)
      if mouse == "RightButton" then
        UI.RowMenu(self)
        return
      end
      UI.selected = self.result
      UI.Refresh()
    end)
    row:SetScript("OnEnter", function(self)
      local r = self.result
      if not r then return end
      if panelMode() then
        local lines = {}
        if repMode() then
          ns.Reputation.OptionLines(r, lines)
        elseif cdMode() then
          ns.Cooldowns.OptionLines(r, lines)
        elseif listPanel() then
          listPanel().OptionLines(r, lines)
        else
          ns.Sniper.OptionLines(r, lines)
        end
        UI.ShowHint(self, lines)
        return
      end
      local lines = { r.name, Util.LineName(r.line) .. (r.known and "" or " - not learned yet"),
        "Cost " .. Util.Money(r.cost) .. ", sells for " .. Util.Money(r.value) }
      if r.whatIf then
        table.insert(lines, "Needs " .. UI.ProfsText(r) .. "; confidence " .. PL.CONF[r.conf])
      end
      local var = UI.RandomHint(r)
      if var then table.insert(lines, var) end
      local shuffle = UI.ShuffleHint(r)
      if shuffle then table.insert(lines, shuffle) end
      local k, capped, vendor = UI.Batch(r)
      if k then
        table.insert(lines, string.format("%s %s%d craft%s at %s average profit (first craft %s)",
          vendor and "Vendor batch" or "Cheap batch", capped and "at least " or "", k, k == 1 and "" or "s",
          Util.Money(vendor and r.vendorProfit or r.profit), Util.Money(vendor and r.vendorProfit1 or r.profit1)))
      end
      local cdl = UI.CooldownLine(r)
      if cdl then table.insert(lines, cdl) end
      local tl = UI.TimeLine(r)
      if tl then
        table.insert(lines, tl)
        table.insert(lines, TIME_HINT)
      end
      UI.ShowHint(self, lines)
    end)
    row:SetScript("OnLeave", UI.HideHint)
    rows[i] = row
  end
  frame.rows = rows
  frame.footer = text(frame, "small", 0.7, 0.7, 0.7)
  frame.footer:SetPoint("BOTTOMLEFT", 14, 12)

  -- Detail pane.
  local scroll = CreateFrame("ScrollFrame", "ForeverCrafterDetailScroll", frame, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", LIST_W + 20, -90)
  scroll:SetPoint("BOTTOMRIGHT", -32, 30)
  local child = CreateFrame("Frame", nil, scroll)
  child:SetSize(340, 10)
  scroll:SetScrollChild(child)
  detail = text(child, "small")
  detail:SetPoint("TOPLEFT", 0, 0)
  detail:SetWidth(340)
  if detail.SetSpacing then detail:SetSpacing(2) end
  frame.detail, frame.detailChild = detail, child
  buildIgnoreUI(child)

  frame:SetScript("OnShow", function()
    UI.Recompute()
    UI.Refresh()
  end)
end

-- The details, or the error that stopped them (never the previous row's text).
function UI.SafeDetailText(r)
  local ok, v = pcall(UI.DetailText, r)
  if ok then return v or "" end
  reportOnce(v)
  return "|cffff4040Could not show the details: " .. tostring(v) .. "|r"
end

-- The active tab's row-2 controls, left to right (only the ones shown now).
local function headerRow()
  local tab = UI.ActiveTab()
  local wi, sn, sh, fm, lv = frame.wi, frame.sn, frame.sh, frame.fm, frame.lv
  if tab == "level" then return { lv.prof, lv.from, lv.to, lv.recalc, lv.settings, lv.sniper } end
  if tab == "snipe" then return { sn.floor, sn.start, sn.buy, sn.clear, sn.forget, sn.wheel } end
  if tab == "rep" then
    return { frame.repGoal, frame.repSources, frame.repOwned, frame.repValue, frame.repGuild, frame.repSniper }
  end
  if tab == "cd" then return {} end
  if tab == "shelves" then return { sh.max, sh.min, sh.gear, sh.realms } end
  if tab == "farm" then
    local row = { fm.start, fm.pause, fm.view, fm.guide }
    if ns.Farm.GuideView() then table.insert(row, frame.fmRate) end
    return row
  end
  if whatIf() then return { frame.prof, frame.mode, wi.cap, wi.overrides, wi.conf, wi.max, frame.filters } end
  return { frame.prof, frame.mode, frame.known, frame.learn, frame.filters }
end
UI.HeaderRow = headerRow

-- Tab strip highlight, then show the active tab's controls (hide the rest) and lay them out on row 2.
local function refreshHeader()
  local tab = UI.ActiveTab()
  for i, b in ipairs(frame.tabList) do
    if frame.tabTemplate then
      if b.key == tab then PanelTemplates_SetTab(frame, i) end
    elseif b.key == tab then
      b:LockHighlight()
    else
      b:UnlockHighlight()
    end
  end
  local row, on = headerRow(), {}
  for _, c in ipairs(row) do on[c] = true end
  for _, c in ipairs(frame.header) do
    local show = on[c] == true
    if c:IsShown() ~= show then c:SetShown(show) end
    if c.label then c.label:SetShown(show) end
  end
  layoutRow(frame, row, 14, ROW2_Y)
  if tab ~= "craft" and UI.filtersPop:IsShown() then UI.filtersPop:Hide() end
  if tab ~= "level" and frame.lvPop:IsShown() then frame.lvPop:Hide() end
  if tab ~= "craft" and tab ~= "level" then
    if frame.ignPop:IsShown() then frame.ignPop:Hide() end
  end
  if frame.rowMenu:IsShown() and frame.rowMenu.tab ~= tab then frame.rowMenu:Hide() end
  local label = string.format("Ignored (%d)...", ns.Ignore.Count())
  UI.filtersPop.ignored:SetText(label)
  frame.lvPop.ignored:SetText(label)
end

-- The detail pane: the selected row's text, under an "Ignore this recipe" button for a recipe row.
local function showDetail()
  local spell = UI.RecipeSpell(UI.selected)
  local b = frame.ignBtn
  b.spell = spell
  b:SetShown(spell ~= nil)
  detail:ClearAllPoints()
  detail:SetPoint("TOPLEFT", 0, spell and -28 or 0)
  detail:SetText(UI.SafeDetailText(UI.selected))
  frame.detailChild:SetHeight(math.max(detail:GetStringHeight() + 10 + (spell and 28 or 0), 10))
end

function UI.Refresh()
  if not frame or not frame:IsShown() then return end
  local wi, rm, sm = whatIf(), repMode(), snipeMode()
  local cm = cdMode()
  local lp = listPanel()
  local pm = panelMode()
  layoutColumns()
  refreshHeader()
  frame.mode:SetText(wi and "Mode: What-if" or "Mode: My character")
  if levelMode() then
    frame.lv.prof:SetText("Prof: " .. Util.LineName(ns.settings.levelLine or ns.Level.DefaultLine()))
    frame.lv.sniper:SetText(ns.Level.InSniper() and "Sniper: remove" or "Send to Sniper")
    frame.lv.sniper:SetEnabled(ns.Level.result ~= nil and ns.Level.result.ahShop ~= nil)
    for _, e in ipairs({ frame.lv.from, frame.lv.to, frame.lvPop.wo, frame.lvPop.minSold, frame.lvPop.minRate }) do
      if not e:HasFocus() then e:GetScript("OnShow")(e) end
    end
  end
  if repMode() then
    local R = ns.Reputation
    frame.repSources:SetText("Use: " .. R.SourcesText())
    frame.repOwned:SetChecked(ns.settings.repOwned ~= false)
    frame.repValue:SetText(R.OwnValueMode() and "Value: AH price" or "Value: free")
    frame.repGuild:SetChecked(ns.settings.repGuild and true or false)
    frame.repSniper:SetText(not R.InSniper() and "Send to Sniper" or R.SniperOutdated() and "Sniper: update"
      or "Sniper: remove")
    frame.repSniper:SetEnabled(R.CanSnipe(UI.repPlan))
  end
  frame.sh.gear:SetChecked(ns.settings.shelfGear)
  local guide = farmMode() and ns.Farm.GuideView()
  if guide and not frame.fmRate:HasFocus() then frame.fmRate:SetText(ns.FarmGuide.RateBoxText(UI.selected)) end
  if farmMode() then
    local cur = ns.Farm.Current()
    frame.fm.start:SetText(cur and "Stop" or "Start")
    frame.fm.pause:SetText(cur and not cur.since and "Resume" or "Pause")
    frame.fm.pause:SetEnabled(cur ~= nil)
    frame.fm.view:SetText(ns.Farm.BestView() and "This session" or "Best farms")
    frame.fm.guide:SetText(ns.Farm.GuideView() and "This session" or "Farms")
    if ns.Farm.Running() then ns.Farm.Tick() end
  end
  if sm then
    frame.sn.start:SetText(ns.Sniper.running and "Stop" or "Start")
    frame.sn.start:SetEnabled(ns.Sniper.running or ns.Scanner.ahOpen)
    local label, target = ns.Sniper.BuyTarget(UI.selected)
    frame.sn.buy:SetText(label)
    frame.sn.buy:SetEnabled(ns.Scanner.ahOpen and (target ~= nil or (ns.Sniper.pending ~= nil
      and ns.Sniper.pending.stage == "click")))
    frame.sn.wheel:SetText(ns.Sniper.WheelLabel(target ~= nil))
    refreshCrafts()
  end
  if wi then
    local o = PL.WhatIfOptions()
    frame.wi.conf:SetText("Min conf: " .. PL.CONF_SHORT[o.minConf])
    frame.wi.max:SetText("Max primaries: " .. maxPrimariesText(o.maxPrimaries))
  elseif UI.overrides then
    UI.overrides:Hide()
  end
  frame.prof:SetText(professionLabel())
  frame.known:SetChecked(ns.settings.showKnown)
  frame.learn:SetChecked(ns.settings.showLearnable)
  frame.shuffles:SetChecked(ns.settings.vendorShuffles)
  frame.scan:SetEnabled(ns.Scanner.ahOpen and ns.Scanner.state == "idle")
  frame.status:SetText(statusText())
  for _, h in ipairs(frame.headers) do
    if h.col then
      local mark = ""
      local key, desc = sortSetting()
      if key == h.col.key then mark = desc and " v" or " ^" end
      h.text:SetText(h.col.label .. mark)
    end
  end
  local shown = visibleRows()
  for i, row in ipairs(rows) do
    local r = i <= shown and UI.view[UI.offset + i] or nil
    row.result = r
    if r then
      for c, h in ipairs(frame.headers) do
        if h.col then row.cells[c]:SetText(safeText(cellText, r, h.col.key)) end
        if h.col and h.col.key == "snipe" then
          row.snipe:SetChecked(ns.Sniper.IsTicked(r.spell))
          row.snipe:Show()
        end
      end
      row.sel:SetShown(UI.selected ~= nil and UI.selected.spell == r.spell)
      row:Show()
    else
      row.snipe:Hide()
      row:Hide()
    end
  end
  local n = #UI.view
  if pm then
    frame.footer:SetText(string.format("%d-%d of %d   (%s)", math.min(UI.offset + 1, n),
      math.min(UI.offset + visibleRows(), n),
      n, rm and ns.Reputation.FOOTER or cm and ns.Cooldowns.FOOTER or lp and lp.FOOTER or ns.Sniper.FOOTER))
    showDetail()
    return
  end
  frame.footer:SetText(n > 0 and string.format("%d-%d of %d   (scroll with the mouse wheel; [L] = not learned yet; "
    .. "[1-5] = random count; [V] = vendor shuffle; 50+ = batch may be bigger; Batch profit = the whole batch; "
    .. "* = g/h and time of a faster path; [cd] = cooldown: 1 per cooldown, no g/h; S = snipe)",
    UI.offset + 1, math.min(UI.offset + ROWS, n), n)
    or (ns.settings.vendorShuffles and "no vendor shuffles with these filters" or "nothing profitable with these filters"))
  showDetail()
end

-- Only the status line (the Farm tab's clock).
function UI.RefreshStatus()
  if frame and frame:IsShown() then frame.status:SetText(statusText()) end
end

function UI.Show()
  if not frame then build() end
  frame:Show()
end

function UI.Toggle()
  if frame and frame:IsShown() then
    frame:Hide()
  else
    UI.Show()
  end
end

function UI.IsShown()
  return frame ~= nil and frame:IsShown()
end

local pending = false
ns.Listen("DATA_CHANGED", function()
  if not UI.IsShown() or pending then return end
  pending = true
  C_Timer.After(0.2, function()
    pending = false
    UI.Recompute()
    UI.Refresh()
  end)
end)
-- A recipe was ignored or unignored: work the lists (and the Level route) out again.
ns.Listen("IGNORE_CHANGED", function()
  if not frame then return end
  local spell = UI.RecipeSpell(UI.selected)
  if levelMode() or (spell and ns.Ignore.Is(spell)) then UI.selected = nil end
  if frame.ignPop:IsShown() then UI.RefreshIgnored() end
  if UI.IsShown() then
    UI.Recompute()
    UI.Refresh()
  end
end)
-- Bags, bank or the guild bank changed: today's plan uses what you own, so work it out again (Reputation tab only).
local ownedPending = false
ns.Listen("OWNED_CHANGED", function()
  if not UI.IsShown() or ownedPending or not repMode() then return end
  ownedPending = true
  C_Timer.After(0.5, function()
    ownedPending = false
    if not UI.IsShown() or not repMode() then return end
    UI.Recompute()
    UI.Refresh()
  end)
end)
local snipePending = false
ns.Listen("SNIPE_CHANGED", function()
  if not UI.IsShown() or snipePending then return end
  snipePending = true
  C_Timer.After(0.1, function()
    snipePending = false
    UI.RelistSnipe()
    UI.Refresh()
  end)
end)
ns.Listen("SCAN_PROGRESS", function(i, total)
  UI.progress = string.format("%d / %d", math.min(i, total), total)
  if frame and frame:IsShown() then frame.status:SetText(statusText()) end
end)

ns.Command("show", UI.Toggle)

-- /crafter cap: print the what-if caps; cap <n>: the global cap; cap <profession> <n|clear>: one profession.
local function findLine(name)
  name = name:lower()
  local primary, secondary = PL.ProfessionLines()
  local lines = {}
  for _, l in ipairs(primary) do table.insert(lines, l) end
  for _, l in ipairs(secondary) do table.insert(lines, l) end
  for _, l in ipairs(lines) do
    if PL.ShortName(l):lower() == name then return l end
  end
  local found
  for _, l in ipairs(lines) do
    if Util.LineName(l):lower():sub(1, #name) == name then
      if found then return nil, "ambiguous" end
      found = l
    end
  end
  return found
end

ns.Command("cap", function(rest)
  local w = ns.settings.whatIf
  rest = (rest or ""):lower():match("^%s*(.-)%s*$")
  if rest == "" then
    local parts = {}
    for line, n in pairs(w.overrides) do table.insert(parts, Util.LineName(line) .. " " .. n) end
    table.sort(parts)
    ns.Print(string.format("what-if skill cap %d%s", w.cap or PL.DEFAULT_CAP,
      #parts > 0 and ("; overrides: " .. table.concat(parts, ", ")) or ""))
    return
  end
  local n = tonumber(rest)
  if n then
    if n < 1 then
      ns.Print("give a skill rank, e.g. /crafter cap 150")
      return
    end
    w.cap = math.floor(n)
    ns.Print("what-if skill cap set to " .. w.cap)
    UI.SettingsChanged()
    return
  end
  local name, value = rest:match("^(.-)%s+(%S+)$")
  if not name then
    ns.Print("usage: /crafter cap [<profession>] <n|clear>")
    return
  end
  local line, err = findLine(name)
  if not line then
    ns.Print(err == "ambiguous" and ("more than one profession starts with \"" .. name .. "\"")
      or ("no profession \"" .. name .. "\""))
    return
  end
  if value == "clear" then
    w.overrides[line] = nil
    ns.Print(Util.LineName(line) .. " uses the what-if skill cap (" .. (w.cap or PL.DEFAULT_CAP) .. ")")
  else
    local v = tonumber(value)
    if not v or v < 1 then
      ns.Print("usage: /crafter cap <profession> <n|clear>")
      return
    end
    w.overrides[line] = math.floor(v)
    ns.Print(Util.LineName(line) .. " what-if cap set to " .. w.overrides[line])
  end
  if UI.overrides then
    for _, e in pairs(UI.overrides.boxes) do e:SetText(w.overrides[e.line] and tostring(w.overrides[e.line]) or "") end
  end
  UI.SettingsChanged()
end)
