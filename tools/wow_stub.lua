-- tools/wow_stub.lua: a small fake of the WoW: Forever client API, enough to load ForeverCrafter and drive it
-- offline (tools/check.py): skills, the trade-skill window, the AH replicate snapshot, merchants, mail invoices
-- and the frames of the results window. It is not a model of real client behaviour (see "Verify in game").

STUB = {
  shown = {},       -- every text passed to SetText
  prints = {},
  timers = {},
  frames = {},
  now = 1800000000, -- time()
  meta = {},        -- ForeverCrafter's TOC metadata (C_AddOns.GetAddOnMetadata)
  skills = {},      -- skill line → { rank, max } (C_SkillInfo.GetSkillLineInfoByID)
  known = {},       -- spell ID → true (C_SpellBook.IsSpellKnown)
  -- trade-skill window: { line, rank, max, recipes = { [spell] = { learned, difficulty, schematic, source,
  --   cast } }, showUnlearned = bool }; nil = closed
  ts = nil,
  auctions = {},    -- { {itemID, stack, buyout}, ... } (C_AuctionHouse replicate list)
  replicateCalls = 0,
  deposits = {},    -- itemID → deposit
  merchant = nil,   -- { npc, items = { {id, price, stack, available, extendedCost, currencyID}, ... } }
  invoices = {},    -- { {kind, bid, consignment}, ... }
  items = {},       -- itemID → { name, quality, sell, class, bind } (C_Item.GetItemInfo; nil = not cached)
  zone = "Durotar", -- GetRealZoneText
  afk = false,      -- UnitIsAFK("player")
  badEvents = {},   -- event → true: RegisterEvent throws, like the client does for unknown events
  faction = "Alliance",
  regionName = "EU", -- GetCurrentRegionName()
  region = 3,       -- GetCurrentRegion()
  -- faction ID → FactionData { reaction, currentStanding, currentReactionThreshold, nextReactionThreshold }
  -- (C_Reputation.GetFactionDataByID; nil = not met)
  factions = {},
  currency = {},    -- currency ID → quantity (C_CurrencyInfo.GetCurrencyInfo)
  questsDone = {},  -- quest ID → true (C_QuestLog.IsQuestFlaggedCompleted)
  bags = {},        -- item ID → count (C_Item.GetItemCount)
  bank = {},        -- item ID → count in the bank and reagent bank (C_Item.GetItemCount with includeBank)
  guild = nil,      -- GetGuildInfo("player") name; nil = no guild
  -- guild bank tabs: { { name, viewable, withdrawals, remaining, slots = { [slot] = { id, n } } }, ... }
  guildTabs = {},
  guildQueries = {}, -- tabs passed to QueryGuildBankTab
  -- AH searches (the sniper): commodity[itemID] = { {unitPrice, quantity, numOwnerItems}, ... };
  -- itemResults[itemID] = { {auctionID, buyoutAmount, quantity, containsOwnerItem}, ... }; the harness fires
  -- COMMODITY_/ITEM_SEARCH_RESULTS_UPDATED itself after a SendSearchQuery
  commodity = {},
  itemResults = {},
  searches = {},    -- itemKeys passed to SendSearchQuery
  browses = {},     -- queries passed to SendBrowseQuery (browse = its results, see below)
  purchases = {},   -- { {call, ...args}, ... } Start/Confirm/CancelCommoditiesPurchase, PlaceBid
  throttled = false, -- C_AuctionHouse.IsThrottledMessageSystemReady() == false
  money = 1000000000,
  cooldowns = {},   -- spell ID → time() it is ready (C_TradeSkillUI.GetRecipeCooldown, C_Spell.GetSpellCooldown)
  class = "WARRIOR", -- UnitClass("player") class file
  target = nil,     -- { guid, dead, tapDenied, secret } (UnitGUID / UnitIsDead / UnitIsTapDenied "target")
  -- the open loot window: { {link, sources = {guid1, qty1, ...}}, ... } (GetNumLootItems, GetLootSlotLink,
  -- GetLootSourceInfo); noSourceInfo = true: GetLootSourceInfo is missing
  loot = {},
  noSourceInfo = false,
  areas = {},       -- AreaTable ID → name (C_Map.GetAreaInfo)
}

-- Frames ------------------------------------------------------------------------------------------
local Obj = {}
local methods = {}
Obj.__index = function(_, k)
  local m = methods[k]
  if m then return m end
  -- Unknown CamelCase names are client methods: accept and ignore. Lower-case names are addon fields: nil.
  if type(k) == "string" and k:match("^[A-Z]") then return function() end end
  return nil
end

local function new(kind, name, parent)
  local o = setmetatable({
    __kind = kind, __name = name, __parent = parent, __scripts = {}, __events = {}, __shown = true,
    __text = "", __w = 100, __h = 20, __checked = false, __enabled = true,
  }, Obj)
  table.insert(STUB.frames, o)
  return o
end
STUB.new = new

function methods:SetScript(n, f) self.__scripts[n] = f end
function methods:GetScript(n) return self.__scripts[n] end
function methods:HookScript(n, f)
  local old = self.__scripts[n]
  self.__scripts[n] = function(...) if old then old(...) end f(...) end
end
function methods:RegisterEvent(e)
  if STUB.badEvents[e] then error("Attempt to register unknown event \"" .. e .. "\"") end
  self.__events[e] = true
end
function methods:UnregisterEvent(e) self.__events[e] = nil end
function methods:Show() self.__shown = true; if self.__scripts.OnShow then self.__scripts.OnShow(self) end end
function methods:Hide() self.__shown = false; if self.__scripts.OnHide then self.__scripts.OnHide(self) end end
function methods:SetShown(v) if v then self:Show() else self:Hide() end end
function methods:IsShown() return self.__shown end
function methods:IsVisible() return self.__shown end
function methods:SetText(t)
  self.__text = t
  if t ~= nil then table.insert(STUB.shown, tostring(t)) end
end
function methods:GetText() return self.__text end
function methods:SetWidth(w) self.__w, self.__wset = w, true end
function methods:SetHeight(h) self.__h = h end
function methods:SetSize(w, h) self.__w, self.__h, self.__wset = w, h, true end
-- Text width: about 6 px a character in the small font, 7 in the normal one (colour codes do not count).
function methods:GetStringWidth()
  local t = tostring(self.__text or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
  return #t * ((self.__template or ""):find("Small") and 6 or 7)
end
methods.GetTextWidth = methods.GetStringWidth
-- A font string with no width set is as wide as its text, as in the game.
function methods:GetWidth()
  if self.__kind == "FontString" and not self.__wset then return self:GetStringWidth() end
  return self.__w
end
function methods:GetHeight() return self.__h end
-- __points keeps the last call as given; __anchors keeps every anchor by point, normalised to
-- { point, relativeTo, relativePoint, x, y } (ClearAllPoints empties it).
function methods:SetPoint(point, rel, relPoint, x, y)
  self.__points = { point, rel, relPoint, x, y }
  if type(rel) == "number" then
    rel, relPoint, x, y = nil, nil, rel, relPoint
  elseif type(rel) == "string" then
    error("SetPoint: relative frame by name is not supported by the stub")
  end
  self.__anchors = self.__anchors or {}
  self.__anchors[point] = { point, rel or self.__parent, relPoint or point, x or 0, y or 0 }
end
function methods:ClearAllPoints() self.__anchors = {} end
function methods:LockHighlight() self.__locked = true end
function methods:UnlockHighlight() self.__locked = false end

-- The rectangle of a region from its anchors, relative to root's top left: left, top (up is +), width, height.
-- Each region must have exactly one anchor (the header layout uses one).
local FX = { LEFT = 0, TOPLEFT = 0, BOTTOMLEFT = 0, CENTER = 0.5, TOP = 0.5, BOTTOM = 0.5, RIGHT = 1, TOPRIGHT = 1,
  BOTTOMRIGHT = 1 }
local FY = { TOP = 0, TOPLEFT = 0, TOPRIGHT = 0, CENTER = 0.5, LEFT = 0.5, RIGHT = 0.5, BOTTOM = 1, BOTTOMLEFT = 1,
  BOTTOMRIGHT = 1 }
function STUB.rect(r, root)
  local w, h = r:GetWidth() or 0, r.__kind == "FontString" and 12 or r.__h or 0
  if r == root then return 0, 0, w, h end
  local a, n = nil, 0
  for _, v in pairs(r.__anchors or {}) do a, n = v, n + 1 end
  if n ~= 1 then error(string.format("%s: %d anchors", tostring(r.__text or r.__kind), n)) end
  local rl, rt, rw, rh = STUB.rect(a[2], root)
  local ax, ay = rl + FX[a[3]] * rw + a[4], rt - FY[a[3]] * rh + a[5]
  return ax - FX[a[1]] * w, ay + FY[a[1]] * h, w, h
end
function methods:GetStringHeight()
  local _, n = tostring(self.__text or ""):gsub("\n", "")
  return (n + 1) * 14
end
function methods:CreateFontString(name, _, template)
  local o = new("FontString", name, self)
  o.__template = template
  return o
end
function methods:CreateTexture(name) return new("Texture", name, self) end
function methods:GetName() return self.__name end
function methods:GetParent() return self.__parent end
function methods:GetCenter() return 50, 50 end
function methods:GetEffectiveScale() return 1 end
function methods:SetScrollChild(c) self.__child = c end
function methods:IsEnabled() return self.__enabled end
function methods:SetEnabled(v) self.__enabled = not not v end
function methods:GetChecked() return self.__checked end
function methods:SetFocus() self.__focus = true end
function methods:HasFocus() return self.__focus == true end
function methods:ClearFocus()
  if not self.__focus then return end
  self.__focus = false
  if self.__scripts.OnEditFocusLost then self.__scripts.OnEditFocusLost(self) end
end
function methods:SetChecked(v) self.__checked = not not v end
function methods:SetTexture(t) self.__texture = t end
function methods:Click(button)
  local f = self.__scripts.OnClick
  if f then f(self, button or "LeftButton", false) end
end

function CreateFrame(kind, name, parent, template)
  local o = new(kind, name, parent)
  o.__template = template
  if name then _G[name] = o end
  return o
end

UIParent = new("Frame", "UIParent")
Minimap = new("Frame", "Minimap")
GameTooltip = new("GameTooltip", "GameTooltip")
DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) table.insert(STUB.prints, tostring(m)) end }
SlashCmdList = {}
UISpecialFrames = {}

function STUB.fire(event, ...)
  for _, f in ipairs(STUB.frames) do
    if f.__events[event] and f.__scripts.OnEvent then f.__scripts.OnEvent(f, event, ...) end
  end
end

-- Lua helpers the client adds ---------------------------------------------------------------------
date = os.date
STUB.clock = 0   -- seconds the fake client has run; C_Timer delays advance it
time = function() return STUB.now + math.floor(STUB.clock) end
GetTime = function() return STUB.clock end
tinsert, tremove = table.insert, table.remove

-- Timers run when the harness calls STUB.runTimers(horizon): every timer due within `horizon` seconds (default
-- 10), earliest first, moving the clock forward. A longer delay (e.g. the scanner's 60 s timeout) stays pending.
C_Timer = {}
function C_Timer.After(delay, fn)
  table.insert(STUB.timers, { due = STUB.clock + (delay or 0), fn = fn })
end
function STUB.runTimers(horizon)
  local limit = STUB.clock + (horizon or 10)
  for _ = 1, 200000 do
    local best
    for i, t in ipairs(STUB.timers) do
      if t.due <= limit and (not best or t.due < STUB.timers[best].due) then best = i end
    end
    if not best then
      STUB.clock = limit
      return
    end
    local t = table.remove(STUB.timers, best)
    if t.due > STUB.clock then STUB.clock = t.due end
    t.fn()
  end
  error("timers did not settle")
end

-- Player ------------------------------------------------------------------------------------------
function UnitName(unit)
  if unit == "npc" then return STUB.merchant and STUB.merchant.npc or nil end
  return "Hana"
end
function GetRealmName() return "Test" end
function UnitFactionGroup() return STUB.faction end
function GetRealZoneText() return STUB.zone end
function UnitIsAFK() return STUB.afk == true end
function UnitClass(unit)
  if unit ~= "player" then return nil end
  return STUB.class:sub(1, 1) .. STUB.class:sub(2):lower(), STUB.class, 1
end
-- A GUID the stub marks secret is a table, which only issecretvalue can tell apart.
function issecretvalue(v) return type(v) == "table" and v.secret == true end
function UnitGUID(unit)
  local t = unit == "target" and STUB.target
  if not t then return nil end
  if t.secret then return { secret = true } end
  return t.guid
end
function UnitIsDead(unit) return unit == "target" and STUB.target ~= nil and STUB.target.dead == true end
function UnitIsTapDenied(unit) return unit == "target" and STUB.target ~= nil and STUB.target.tapDenied == true end
function GetNumLootItems() return #STUB.loot end
function GetLootSlotLink(slot) return STUB.loot[slot] and STUB.loot[slot].link end
function GetLootSourceInfo(slot)
  if STUB.noSourceInfo then error("attempt to call a nil value") end
  local e = STUB.loot[slot]
  if not e or not e.sources then return nil end
  return unpack(e.sources)
end
C_Map = {}
function C_Map.GetAreaInfo(id) return STUB.areas[id] end
function GetCursorPosition() return 0, 0 end
function GetBuildInfo() return "1.60.1", "70888", "Nov 4 2026", 16001 end
function GetCurrentRegionName() return STUB.regionName end
function GetCurrentRegion() return STUB.region end

C_AddOns = {}
function C_AddOns.GetAddOnMetadata(_, field) return STUB.meta[field] end

C_SpellBook = {}
function C_SpellBook.IsSpellKnown(id) return STUB.known[id] == true end

C_SkillInfo = {}
function C_SkillInfo.GetSkillLineInfoByID(id)
  local s = STUB.skills[id]
  if not s then return nil end
  return { skillID = id, name = "skill " .. id, isHeader = false, rank = s.rank, maxRank = s.max }
end

-- Trade-skill window ------------------------------------------------------------------------------
C_TradeSkillUI = {}
local function tsList()
  local ts, ids = STUB.ts, {}
  if not ts then return ids end
  for id, r in pairs(ts.recipes) do
    if r.learned or ts.showUnlearned then table.insert(ids, id) end
  end
  table.sort(ids)
  return ids
end
function C_TradeSkillUI.GetAllRecipeIDs() return tsList() end
function C_TradeSkillUI.GetFilteredRecipeIDs() return tsList() end
function C_TradeSkillUI.GetRecipeInfo(id)
  local r = STUB.ts and STUB.ts.recipes[id]
  if not r then return nil end
  return { recipeID = id, learned = r.learned, relativeDifficulty = r.difficulty }
end
function C_TradeSkillUI.GetRecipeSchematic(id)
  local r = STUB.ts and STUB.ts.recipes[id]
  local s = r and r.schematic
  if not s then return nil end
  local slots = {}
  for _, rg in ipairs(s.reagents) do
    table.insert(slots, { reagents = { { itemID = rg[1] } }, quantityRequired = rg[2], reagentType = 1,
      required = true })
  end
  return { recipeID = id, name = s.name, outputItemID = s.out[1], quantityMin = s.out[2], quantityMax = s.out[3],
    reagentSlotSchematics = slots }
end
-- C_Spell.GetSpellInfo: only for recipes of the open window that set `cast` (castTime in ms); else nil.
C_Spell = {}
function C_Spell.GetSpellInfo(id)
  local r = STUB.ts and STUB.ts.recipes[id]
  if not r or not r.cast then return nil end
  return { spellID = id, name = "spell " .. id, castTime = r.cast, minRange = 0, maxRange = 0, iconID = 0,
    originalIconID = 0 }
end
-- → seconds left or nil (ready), isDayCooldown, charges, maxCharges (Blizzard_Professions.lua uses it)
function C_TradeSkillUI.GetRecipeCooldown(id)
  local left = (STUB.cooldowns[id] or 0) - time()
  if left <= 0 then return nil, false, 0, 0 end
  return left, left > 3600, 0, 0
end
function C_Spell.GetSpellCooldown(id)
  local left = (STUB.cooldowns[id] or 0) - time()
  if left <= 0 then
    return { startTime = 0, duration = 0, isEnabled = true, isActive = false, modRate = 1, isOnGCD = false }
  end
  return { startTime = GetTime(), duration = left, isEnabled = true, isActive = true, modRate = 1, isOnGCD = false }
end
function C_TradeSkillUI.GetRecipeSourceText(id)
  local r = STUB.ts and STUB.ts.recipes[id]
  return r and r.source or nil
end
function C_TradeSkillUI.GetShowUnlearned() return STUB.ts and STUB.ts.showUnlearned or false end
function C_TradeSkillUI.SetShowUnlearned(v)
  STUB.ts.showUnlearned = v
  STUB.fire("TRADE_SKILL_LIST_UPDATE")
end
function C_TradeSkillUI.GetBaseProfessionInfo()
  local ts = STUB.ts
  if not ts then return nil end
  return { professionID = ts.line, skillLevel = ts.rank, maxSkillLevel = ts.max, parentProfessionID = nil }
end
function C_TradeSkillUI.IsTradeSkillLinked() return false end
function C_TradeSkillUI.IsNPCCrafting() return false end

-- Auction house -----------------------------------------------------------------------------------
C_AuctionHouse = {}
function C_AuctionHouse.ReplicateItems() STUB.replicateCalls = STUB.replicateCalls + 1 end
function C_AuctionHouse.GetNumReplicateItems() return #STUB.auctions end
-- 0-based like the Retail client (assumption); the addon reads 0..n and skips empty slots.
function C_AuctionHouse.GetReplicateItemInfo(index)
  local a = STUB.auctions[index + 1]
  if not a then return nil end
  return "item " .. a[1], 134400, a[2], 1, true, 1, "", 0, 0, a[3], 0, nil, nil, "Seller", "Seller-Test", 0, a[1], true
end
function C_AuctionHouse.GetReplicateItemLink(index)
  local a = STUB.auctions[index + 1]
  return a and ("|Hitem:" .. a[1] .. "::::|h[x]|h") or nil
end
function C_AuctionHouse.CalculateCommodityDeposit(id) return STUB.deposits[id] end
function C_AuctionHouse.MakeItemKey(id) return { itemID = id, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } end
function C_AuctionHouse.IsThrottledMessageSystemReady() return not STUB.throttled end
function C_AuctionHouse.SendSearchQuery(key, sorts, separateOwnerItems)
  table.insert(STUB.searches, { key = key, sorts = sorts, separate = separateOwnerItems })
end
function C_AuctionHouse.GetNumCommoditySearchResults(id) return #(STUB.commodity[id] or {}) end
function C_AuctionHouse.GetCommoditySearchResultInfo(id, i)
  local c = (STUB.commodity[id] or {})[i]
  if not c then return nil end
  return { itemID = id, quantity = c[2], unitPrice = c[1], auctionID = 0, numOwnerItems = c[3] or 0,
           containsOwnerItem = (c[3] or 0) > 0, containsAccountItem = false, totalNumberOfOwners = 1 }
end
-- STUB.itemResults[itemID] (plain key) or [itemID .. ":" .. suffix] (a random-suffix key) =
-- { {auctionID, buyout, qty, ownerItem, linkName}, ... }
local function itemRows(key)
  local suffix = key.itemSuffix or 0
  return STUB.itemResults[suffix ~= 0 and (key.itemID .. ":" .. suffix) or key.itemID] or {}
end
function C_AuctionHouse.GetNumItemSearchResults(key) return #itemRows(key) end
function C_AuctionHouse.GetItemSearchResultInfo(key, i)
  local r = itemRows(key)[i]
  if not r then return nil end
  return { itemKey = key, auctionID = r[1], buyoutAmount = r[2], quantity = r[3], containsOwnerItem = r[4] or false,
           itemLink = "|Hitem:" .. key.itemID .. "::::::" .. (key.itemSuffix or 0) .. "|h" .. (r[5] and ("[" .. r[5] .. "]") or "") .. "|h",
           timeLeft = 2 }
end
-- Browse (by name): STUB.browse = { {itemKey = {...}, totalQuantity, minPrice}, ... }; STUB.browses records queries;
-- STUB.browseFull = false makes HasFullBrowseResults say more pages exist.
function C_AuctionHouse.SendBrowseQuery(query) table.insert(STUB.browses, query) end
function C_AuctionHouse.GetBrowseResults() return STUB.browse or {} end
function C_AuctionHouse.HasFullBrowseResults() return STUB.browseFull ~= false end
function C_AuctionHouse.RequestMoreBrowseResults() STUB.moreBrowses = (STUB.moreBrowses or 0) + 1 end
local function purchase(name)
  return function(...) table.insert(STUB.purchases, { name, ... }) end
end
C_AuctionHouse.StartCommoditiesPurchase = purchase("Start")
C_AuctionHouse.ConfirmCommoditiesPurchase = purchase("Confirm")
C_AuctionHouse.CancelCommoditiesPurchase = purchase("Cancel")
C_AuctionHouse.PlaceBid = purchase("PlaceBid")
function C_AuctionHouse.GetQuoteDurationRemaining() return STUB.quoteLeft or 30 end
Enum = Enum or {}
Enum.AuctionHouseSortOrder = { Price = 0, Name = 1, Level = 2, Bid = 3, Buyout = 4, TimeRemaining = 5 }
function GetMoney() return STUB.money end

-- Merchant and mail -------------------------------------------------------------------------------
-- STUB.merchant.items = { {id, price, stack, available (-1 unlimited), extendedCost, currencyID}, ... }
STUB.merchantCalls = {}
local function merchantItem(name, i)
  STUB.merchantCalls[name] = (STUB.merchantCalls[name] or 0) + 1
  return STUB.merchant and STUB.merchant.items[i]
end
function GetMerchantNumItems() return STUB.merchant and #STUB.merchant.items or 0 end
function GetMerchantItemID(i)
  local m = merchantItem("GetMerchantItemID", i)
  if m and not m[6] then return m[1] end
end
function GetMerchantItemLink(i)
  local m = merchantItem("GetMerchantItemLink", i)
  if m and not m[6] then return "|cffffffff|Hitem:" .. m[1] .. "::::::::1:::::::|h[item " .. m[1] .. "]|h|r" end
end
-- Forever (Mainline MerchantFrame): C_MerchantFrame.GetItemInfo → MerchantItemInfo
C_MerchantFrame = {}
function C_MerchantFrame.GetItemInfo(i)
  local m = merchantItem("C_MerchantFrame.GetItemInfo", i)
  if not m then return nil end
  return { name = "item " .. m[1], texture = 134400, price = m[2], stackCount = m[3], numAvailable = m[4] or -1,
           isPurchasable = true, isUsable = true, hasExtendedCost = m[5] or false, currencyID = m[6],
           isQuestStartItem = false }
end
-- Classic frames: the legacy global
function GetMerchantItemInfo(i)
  local m = merchantItem("GetMerchantItemInfo", i)
  if not m then return nil end
  return "item " .. m[1], 134400, m[2], m[3], m[4] or -1, true, true, m[5] or false, m[6]
end
function GetInboxNumItems() return #STUB.invoices end
function GetInboxInvoiceInfo(i)
  local v = STUB.invoices[i]
  if not v then return nil end
  return v[1], "Item", "Buyer", v[2], v[2], 0, v[3], 0, 0, 0, 1
end

-- Items -------------------------------------------------------------------------------------------
C_Item = {}
function C_Item.GetItemInfo(id)
  local d = STUB.items[id]
  if not d then return nil end
  return d.name, "|Hitem:" .. id .. "|h", d.quality or 1, 1, 1, "Trade Goods", "", 20, "", 134400, d.sell or 0,
    d.class or 7, 5, d.bind or 0
end
function C_Item.RequestLoadItemDataByID() end
function C_Item.GetItemCount(id, includeBank)
  return (STUB.bags[id] or 0) + (includeBank and STUB.bank[id] or 0)
end

Enum.PlayerInteractionType = { GuildBanker = 10 }
function GetGuildInfo(unit) if unit == "player" and STUB.guild then return STUB.guild, "Member", 1 end end
function GetNumGuildBankTabs() return #STUB.guildTabs end
function GetGuildBankTabInfo(tab)
  local t = STUB.guildTabs[tab]
  if not t then return nil end
  return t.name, 0, t.viewable ~= false, true, t.withdrawals or -1, t.remaining or -1, false
end
function GetGuildBankItemLink(tab, slot)
  local t = STUB.guildTabs[tab]
  local e = t and t.slots[slot]
  return e and ("|cffffffff|Hitem:" .. e[1] .. "::::::::|h[item]|h|r") or nil
end
function GetGuildBankItemInfo(tab, slot)
  local t = STUB.guildTabs[tab]
  local e = t and t.slots[slot]
  if not e then return nil, 0, false, false, nil end
  return 134400, e[2], false, false, 1
end
function QueryGuildBankTab(tab) table.insert(STUB.guildQueries, tab) end

-- Reputation, currency, quests --------------------------------------------------------------------
FACTION_STANDING_LABEL4, FACTION_STANDING_LABEL5, FACTION_STANDING_LABEL6 = "Neutral", "Friendly", "Honored"
C_Reputation = {}
function C_Reputation.GetFactionDataByID(id)
  local f = STUB.factions[id]
  if not f then return nil end
  return { factionID = id, name = "faction " .. id, reaction = f.reaction, currentStanding = f.currentStanding,
           currentReactionThreshold = f.currentReactionThreshold, nextReactionThreshold = f.nextReactionThreshold }
end
C_CurrencyInfo = {}
function C_CurrencyInfo.GetCurrencyInfo(id)
  local q = STUB.currency[id]
  if q == nil then return nil end
  return { name = "currency " .. id, quantity = q }
end
C_QuestLog = {}
function C_QuestLog.IsQuestFlaggedCompleted(id) return STUB.questsDone[id] == true end

-- SavedVariables ----------------------------------------------------------------------------------
-- The text the client writes for a saved global at logout: `name = { ["key"] = value, [1] = value, ... }`.
local function ser(v, indent)
  if type(v) == "string" then return string.format("%q", v) end
  if type(v) ~= "table" then return tostring(v) end
  local keys = {}
  for k in pairs(v) do table.insert(keys, k) end
  table.sort(keys, function(a, b)
    if type(a) == type(b) then return a < b end
    return type(a) == "number"
  end)
  local out = { "{" }
  for _, k in ipairs(keys) do
    local key = type(k) == "string" and string.format("[%q]", k) or "[" .. tostring(k) .. "]"
    table.insert(out, indent .. "\t" .. key .. " = " .. ser(v[k], indent .. "\t") .. ",")
  end
  table.insert(out, indent .. "}")
  return table.concat(out, "\n")
end
function STUB.savedVariables(name)
  return "\n" .. name .. " = " .. ser(_G[name], "") .. "\n"
end
