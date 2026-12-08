-- Core/Init.lua: namespace, safe event bus, saved variables and the /crafter command.
local ADDON, ns = ...
ns.ADDON = ADDON
ns.VERSION = "0.1.0"
do
  local getMeta = C_AddOns and C_AddOns.GetAddOnMetadata
  if getMeta then
    local ok, v = pcall(getMeta, ADDON, "Version")
    if ok and type(v) == "string" and v ~= "" then ns.VERSION = v end
  end
end

ns.missingEvents = {}
ns.errors = {}   -- real failures (a handler or API call raised an error)
ns.log = {}      -- debug log

function ns.Print(msg)
  if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage("|cff33ccffForeverCrafter|r: " .. tostring(msg)) end
end

local function keep(list, msg)
  table.insert(list, date("%H:%M:%S") .. " " .. tostring(msg))
  if #list > 50 then table.remove(list, 1) end
end

function ns.Debug(msg)
  keep(ns.log, msg)
  if ForeverCrafterDB and ForeverCrafterDB.settings and ForeverCrafterDB.settings.debug then ns.Print(msg) end
end

function ns.Error(msg)
  keep(ns.errors, msg)
  ns.Debug("error: " .. tostring(msg))
end

-- Resolve a global or dotted API name at runtime ("C_AuctionHouse.ReplicateItems"). → function or nil
function ns.API(path)
  local obj = _G
  for part in string.gmatch(path, "[^%.]+") do
    if type(obj) ~= "table" then return nil end
    obj = obj[part]
  end
  if type(obj) == "function" then return obj end
  return nil
end

-- pcall an API by name. → ok, results...
function ns.Call(path, ...)
  local fn = ns.API(path)
  if not fn then return false, "missing " .. path end
  return pcall(fn, ...)
end

-- Event bus. RegisterEvent throws on events the client does not know, so every registration is protected.
local eventFrame = CreateFrame("Frame")
local handlers = {}
function ns.On(event, fn)
  if not handlers[event] then
    handlers[event] = {}
    local ok, err = pcall(eventFrame.RegisterEvent, eventFrame, event)
    if not ok then
      ns.missingEvents[event] = tostring(err)
      ns.Debug("cannot register " .. event .. ": " .. tostring(err))
    end
  end
  table.insert(handlers[event], fn)
end
eventFrame:SetScript("OnEvent", function(_, event, ...)
  local list = handlers[event]
  if not list then return end
  for _, fn in ipairs(list) do
    local ok, err = pcall(fn, ...)
    if not ok then ns.Error(event .. ": " .. tostring(err)) end
  end
end)

-- Internal messages between modules ("SCAN_DONE", "DATA_CHANGED", ...).
local listeners = {}
function ns.Listen(msg, fn)
  listeners[msg] = listeners[msg] or {}
  table.insert(listeners[msg], fn)
end
function ns.Fire(msg, ...)
  for _, fn in ipairs(listeners[msg] or {}) do
    local ok, err = pcall(fn, ...)
    if not ok then ns.Error(msg .. ": " .. tostring(err)) end
  end
end

-- Saved variables.
local DEFAULTS = {
  settings = {
    minimap = true,
    minimapAngle = 225,
    debug = false,
    -- cut = AH cut as a fraction set with /crafter cut (overrides the one read from sale invoices)
    showKnown = true,
    showLearnable = true,
    profession = 0,        -- skill line ID, 0 = all
    minProfit = 0,         -- copper
    minListings = 1,       -- the result must have at least this many AH listings to count as AH-sellable
    -- Hide results sold on the AH whose output sells fewer than this many per day in the region (TSM); 0 = off.
    -- Vendor sales are never hidden; an output with no TSM data counts as below.
    minSoldPerDay = 1,
    -- Show only vendor shuffles: crafts that make a profit when the output is sold to a vendor. Min profit then
    -- applies to the vendor profit; Min sold/day and Min AH listings do not apply.
    vendorShuffles = false,
    -- Hide crafts whose cheap batch (crafts at >= 75% of the first craft's profit, from the AH price steps) is smaller;
    -- with Vendor shuffles on it applies to the vendor batch.
    minBatch = 5,
    sort = "profit",
    sortDesc = true,
    mode = "char",         -- results window: "char" (this character) or "whatIf"
    tab = "craft",         -- results window tab: "craft" (the mode above) or "rep" (Reputation)
    -- What-if mode: every profession at a skill cap. overrides = { [skill line] = cap }; minConf = the least sure
    -- confidence level a recipe may have (1 Confirmed .. 5 Unknown); maxPrimaries = 0 for any number.
    whatIf = { cap = 150, overrides = {}, minConf = 4, maxPrimaries = 2 },
    -- Reputation tab: plan this many reputation points (0 = up to the next standing), which turn-ins the plan may
    -- use ("all" = writs and crates, "crates" = notarised crates only), whether it uses what you own first (bags and
    -- bank; the guild bank only with repGuild, as its items are shared), what an owned item costs the plan
    -- ("ah" = what it would net on the AH or from a vendor, "free" = nothing) and the tab's sort
    repGoal = 0,
    repSources = "all",
    repOwned = true,
    repGuild = false,
    repOwnValue = "ah",
    repSort = "rper",
    repSortDesc = false,
    -- Sniper: a deal must keep a ticked craft at this share of its g/h (AH sales: the g/h after a 10% price drop)
    snipeFloor = 0.9,
    snipeSort = "under",
    snipeSortDesc = true,
    -- Cooldowns tab: its sort, and the "N cooldowns ready" chat line at login
    cdSort = "cready",
    cdSortDesc = false,
    cdLogin = true,
    -- Empty shelves tab: items listed at most shelfMaxListed times on the realm, worth at least shelfMinValue
    -- (copper); shelfGear = also show BoE weapons and armour; the realm sells 1 / shelfRealms of the region's sales
    shelfMaxListed = 5,
    shelfMinValue = 1500,
    shelfGear = false,
    shelfRealms = 15,
    shelfSort = "sscore",
    shelfSortDesc = true,
    -- Farm tab: farmView = "session" (this session's loot), "best" (Best farms) or "farms" (the built-in farms,
    -- Modules/FarmGuide.lua); the sorts of each; farmRates = { [farm key] = nodes per hour you set }
    farmView = "session",
    farmSort = "fvalue",
    farmSortDesc = true,
    farmBestSort = "fgph",
    farmBestSortDesc = true,
    farmGuideSort = "ggph",
    farmGuideSortDesc = true,
    farmRates = {},
    -- Level tab (Modules/Level.lua): levelLine = the profession (nil: the first you have), levelFrom (nil: your
    -- skill), levelTo; levelWO = Working Overtime rank 0-5 (nil: read from the game); AH resale counts only for
    -- items selling levelMinSold+ a day in the region at a sale rate of levelMinRate+, at the AH value (after the
    -- cut) less levelUndercut (a fraction: what undercutting the other sellers costs)
    levelTo = 300,
    levelMinSold = 50,
    levelMinRate = 0.5,
    levelUndercut = 0.05,
    levelSort = "lrange",
    levelSortDesc = false,
  },
  -- realm key → { time, items = { [itemID] = { min, qty, n, steps = {unit1, qty1, ...} } } (recipe items),
  --   others = { [itemID] = { min, qty } } (every other item listed), listings, total }
  realms = {},
  vendorSeen = {},  -- itemID → { unit, stack, limited, available, time, npc } from MERCHANT_SHOW (authoritative)
  deposit = {},     -- itemID → deposit for one item, 12 h (C_AuctionHouse.CalculateCommodityDeposit)
  -- cutSeen = { pct, n, time } from sale invoices (GetInboxInvoiceInfo)
  chars = {},       -- "Name-Realm" → per-character state
  -- Durotar Supply and Logistics / Azeroth Commerce Authority amounts seen in game (account-wide; they replace the
  -- unverified ones in Data/Reputation.lua): quest = { [writ quest] = rep }, favor / sealedRep = { [sealed crate] = n },
  -- crateRep = rep for a notarised crate
  rep = { learned = { quest = {}, favor = {}, sealedRep = {} } },
  -- Recipes you ignore (account-wide; only you add them): spell ID → true. Never recommended anywhere.
  -- Modules/Ignore.lua
  ignored = {},
  -- Guild bank snapshots (Modules/Owned.lua), taken when you open it: "Realm-Guild" → { time, name, tabs = { [tab] =
  -- { name, withdraw, remaining, items = { [itemID] = { stack, ... } } } } }
  guildBank = {},
}
local CHAR_DEFAULTS = {
  skills = {},      -- skill line → { rank, max, time }
  known = {},       -- recipe spell ID → true (trade-skill window or NEW_RECIPE_LEARNED)
  listed = {},      -- skill line → { time, complete, ids = { [spellID] = true } } from the trade-skill window
  schematics = {},  -- spell ID → { skill, name, out = {id, min, max}, reagents = {{id, n}} } from GetRecipeSchematic
  difficulty = {},  -- spell ID → TradeskillRelativeDifficulty (0 optimal .. 3 trivial)
  casts = {},       -- spell ID → cast time in ms (C_Spell.GetSpellInfo castTime, read at the profession window)
  sourceText = {},  -- spell ID → C_TradeSkillUI.GetRecipeSourceText of an unlearned recipe (the game's "how to learn")
  -- Sniper: rows = { [spell] = limits of a ticked craft (Modules/Sniper.lua RowLimit) }; bought = { [itemID] =
  -- { n = bought and not yet in the bags (AH purchases go to the mail), bagsAt = bag count when last checked } }
  snipe = { rows = {}, bought = {}, targets = {} },
  -- Profession cooldowns: spell ID → when it is ready again (time(); 0 = ready when read). Modules/Cooldowns.lua
  cooldowns = {},
  -- Farm sessions (Modules/Farm.lua): current = the running or paused one; sessions = the last 20 finished
  farm = { sessions = {} },
  -- Built-in farms learned from your sessions (Modules/FarmGuide.lua): farms = { [farm key] = { n = kills or
  -- nodes, secs, money, mix = { [page] = n } } }
  farmGuide = { farms = {} },
  -- gather = gathering skills (Herbalism 182, Mining 186, Skinning 393) → rank, set by Professions.ReadSkills
}

local function fill(dst, src)
  for k, v in pairs(src) do
    if dst[k] == nil then
      if type(v) == "table" then
        dst[k] = {}
        fill(dst[k], v)
      else
        dst[k] = v
      end
    elseif type(v) == "table" and type(dst[k]) == "table" then
      fill(dst[k], v)
    end
  end
end

function ns.CharKey()
  local name = UnitName and UnitName("player") or "?"
  local realm = GetRealmName and GetRealmName() or "?"
  return tostring(name) .. "-" .. tostring(realm)
end

-- Auction prices are kept per realm and faction (the AH a character sees).
function ns.RealmKey()
  local realm = GetRealmName and GetRealmName() or "?"
  local faction = UnitFactionGroup and UnitFactionGroup("player") or "?"
  return tostring(realm) .. "-" .. tostring(faction)
end

ns.On("ADDON_LOADED", function(name)
  if name ~= ADDON then return end
  ForeverCrafterDB = ForeverCrafterDB or {}
  fill(ForeverCrafterDB, DEFAULTS)
  ns.db = ForeverCrafterDB
  ns.settings = ns.db.settings
end)

ns.loginCallbacks = {}
function ns.OnLogin(fn)
  table.insert(ns.loginCallbacks, fn)
end

ns.On("PLAYER_LOGIN", function()
  local key = ns.CharKey()
  ns.db.chars[key] = ns.db.chars[key] or {}
  fill(ns.db.chars[key], CHAR_DEFAULTS)
  ns.char = ns.db.chars[key]
  ns.ready = true
  for _, fn in ipairs(ns.loginCallbacks) do
    local ok, err = pcall(fn)
    if not ok then ns.Error("login: " .. tostring(err)) end
  end
end)

-- /crafter
local commands = {}
function ns.Command(name, fn)
  commands[name] = fn
end

local function help()
  ns.Print("/crafter              - results window")
  ns.Print("/crafter scan         - full AH snapshot (AH window open)")
  ns.Print("/crafter cut <pct>    - set the AH cut in percent (blank: back to the measured/assumed one)")
  ns.Print("/crafter cap [<profession>] <n|clear> - what-if skill cap, for all or one profession")
  ns.Print("/crafter minimap      - show or hide the minimap button")
  ns.Print("/crafter rep          - reputation planner (Durotar Supply and Logistics / Azeroth Commerce Authority)")
  ns.Print("/crafter rep forget   - clear the reputation and favor amounts learned in game")
  ns.Print("/crafter rep snipe    - send today's plan's AH items to the Sniper (again: take them out)")
  ns.Print("/crafter snipe [start|stop|clear|forget] - reagent sniper: tab, search loop, untick all, forget purchases")
  ns.Print("/crafter cd [login]   - profession cooldowns of all your characters; login: the chat line at login on/off")
  ns.Print("/crafter shelves      - empty shelves: items that sell in the region but are (almost) not listed here")
  ns.Print("/crafter farm [start|stop|pause] - farm session: measures what you loot and your real gold per hour")
  ns.Print("/crafter level [<profession> [to]] - levelling planner: the cheapest route in net gold")
  ns.Print("/crafter ignore <recipe name|spell ID> - ignore a recipe (or unignore it): never recommended anywhere")
  ns.Print("/crafter ignored      - list the recipes you ignore")
  ns.Print("/crafter status       - professions, snapshot age, AH cut")
  ns.Print("/crafter reset        - forget prices, merchant data and this character's recipe data")
  ns.Print("/crafter dump         - save the open profession's recipes and item data for the addon's data files")
  ns.Print("/crafter debug        - toggle debug output")
end

SLASH_FOREVERCRAFTER1 = "/crafter"
SLASH_FOREVERCRAFTER2 = "/forevercrafter"
SlashCmdList.FOREVERCRAFTER = function(msg)
  msg = (msg or ""):match("^%s*(.-)%s*$")
  local cmd, rest = msg:match("^(%S*)%s*(.-)$")
  cmd = (cmd or ""):lower()
  if not ns.ready then return end
  local fn = commands[cmd == "" and "show" or cmd]
  if fn then
    local ok, err = pcall(fn, rest)
    if not ok then
      ns.Error("/crafter " .. cmd .. ": " .. tostring(err))
      ns.Print("error: " .. tostring(err))
    end
  else
    help()
  end
end
ns.Command("help", help)
ns.Command("debug", function()
  ns.settings.debug = not ns.settings.debug
  ns.Print("debug " .. (ns.settings.debug and "on" or "off"))
  for event in pairs(ns.missingEvents) do ns.Print("event not in this client: " .. event) end
  for _, e in ipairs(ns.errors) do ns.Print(e) end
end)
ns.Command("reset", function()
  ns.db.realms = {}
  ns.db.vendorSeen = {}
  ns.db.deposit = {}
  ns.db.cutSeen = nil
  ns.db.chars[ns.CharKey()] = {}
  fill(ns.db.chars[ns.CharKey()], CHAR_DEFAULTS)
  ns.char = ns.db.chars[ns.CharKey()]
  ns.Print("prices, merchant data and this character's recipe data cleared")
  ns.Fire("RESET")
  ns.Fire("DATA_CHANGED")
end)
