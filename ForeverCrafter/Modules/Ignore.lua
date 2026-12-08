-- Modules/Ignore.lua: recipes you chose never to use (a quest chain you cannot do, a recipe you will not buy).
-- Account-wide, ForeverCrafterDB.ignored = { [recipe spell ID] = true }; nothing is added automatically. The
-- planners (Crafts, What-if, chains, Level, Sniper, Cooldowns) treat an ignored recipe as not there.
local _, ns = ...
local Util = ns.Util

local I = {}
ns.Ignore = I

local function store()
  if not ns.db then return nil end
  ns.db.ignored = ns.db.ignored or {}
  return ns.db.ignored
end

function I.Is(spell)
  local t = ns.db and ns.db.ignored
  return t ~= nil and spell ~= nil and t[spell] == true
end

local function recipe(spell)
  return (ns.Planner and ns.Planner.Recipe(spell)) or ns.Recipes[spell]
end

function I.Name(spell)
  local r = recipe(spell)
  return r and r.name or ("spell " .. tostring(spell))
end

function I.LineOf(spell)
  local r = recipe(spell)
  return r and r.skill and Util.ParentLine(r.skill) or nil
end

-- on = true / false. Fires IGNORE_CHANGED (the window works its lists out again). → true if it changed
function I.Set(spell, on)
  local t = store()
  spell = tonumber(spell)
  if not t or not spell then return false end
  on = on and true or nil
  if t[spell] == on then return false end
  t[spell] = on
  ns.Fire("IGNORE_CHANGED", spell, on == true)
  return true
end

-- → the new state
function I.Toggle(spell)
  I.Set(spell, not I.Is(spell))
  return I.Is(spell)
end

function I.Count()
  local n = 0
  for _, v in pairs(ns.db and ns.db.ignored or {}) do
    if v == true then n = n + 1 end
  end
  return n
end

-- The ignored recipes, by profession then name. → { { spell, name, line }, ... }
function I.List()
  local out = {}
  for spell, v in pairs(ns.db and ns.db.ignored or {}) do
    if v == true then table.insert(out, { spell = spell, name = I.Name(spell), line = I.LineOf(spell) }) end
  end
  local function prof(e) return e.line and Util.LineName(e.line) or "~" end
  table.sort(out, function(a, b)
    if prof(a) ~= prof(b) then return prof(a) < prof(b) end
    if a.name ~= b.name then return a.name < b.name end
    return a.spell < b.spell
  end)
  return out
end

-- A key that changes whenever the list does (the Level route's cache key).
function I.Sig()
  local ids = {}
  for spell, v in pairs(ns.db and ns.db.ignored or {}) do
    if v == true then table.insert(ids, spell) end
  end
  table.sort(ids)
  return table.concat(ids, ",")
end

-- Recipes matching a spell ID or a name (case-insensitive: the exact name, else every name containing it).
-- → sorted spell list
function I.Find(text)
  text = (text or ""):match("^%s*(.-)%s*$")
  if text == "" then return {} end
  local all, seen = {}, {}
  for spell in pairs(ns.Recipes) do
    seen[spell] = true
    table.insert(all, spell)
  end
  for spell in pairs(ns.char and ns.char.schematics or {}) do
    if not seen[spell] then
      seen[spell] = true
      table.insert(all, spell)
    end
  end
  for spell in pairs(ns.db and ns.db.ignored or {}) do
    if not seen[spell] then
      seen[spell] = true
      table.insert(all, spell)
    end
  end
  local id = tonumber(text)
  if id then
    for _, spell in ipairs(all) do
      if spell == id then return { id } end
    end
    return {}
  end
  local want = text:lower()
  local exact, part = {}, {}
  for _, spell in ipairs(all) do
    local r = recipe(spell)
    local name = r and r.name and r.name:lower()
    if name == want then
      table.insert(exact, spell)
    elseif name and name:find(want, 1, true) then
      table.insert(part, spell)
    end
  end
  local list = #exact > 0 and exact or part
  table.sort(list)
  return list
end

local function label(spell)
  local line = I.LineOf(spell)
  return string.format("%s (%s, spell %d)", I.Name(spell), line and Util.LineName(line) or "?", spell)
end
I.Label = label

-- Toggles a recipe and says what changed (the slash command, the window's menu).
function I.ToggleAndSay(spell)
  local on = I.Toggle(spell)
  if on then
    ns.Print("ignoring " .. label(spell) .. ": the planners will not use it. /crafter ignored lists them.")
  else
    ns.Print("no longer ignoring " .. label(spell))
  end
  return on
end

-- /crafter ignore <recipe name or spell ID>
ns.Command("ignore", function(rest)
  rest = (rest or ""):match("^%s*(.-)%s*$")
  if rest == "" then
    ns.Print("usage: /crafter ignore <recipe name or spell ID> - toggles it; /crafter ignored lists them")
    return
  end
  local list = I.Find(rest)
  if #list == 0 then
    ns.Print("no recipe matches " .. rest)
  elseif #list > 1 then
    ns.Print(string.format("%d recipes match %s - use the full name or the spell ID:", #list, rest))
    for i = 1, math.min(#list, 15) do ns.Print("  " .. label(list[i])) end
    if #list > 15 then ns.Print(string.format("  ... and %d more", #list - 15)) end
  else
    I.ToggleAndSay(list[1])
  end
end)

-- /crafter ignored
ns.Command("ignored", function()
  local list = I.List()
  if #list == 0 then
    ns.Print("no ignored recipes (right-click a recipe in the Crafts or Level list, or /crafter ignore <name>)")
    return
  end
  ns.Print(string.format("%d ignored recipe%s:", #list, #list == 1 and "" or "s"))
  for _, e in ipairs(list) do ns.Print("  " .. label(e.spell)) end
end)
