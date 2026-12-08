-- Modules/Owned.lua: what you already own of an item, for the Reputation plan (Modules/Reputation.lua): bags, the
-- bank (with the reagent bank; the game keeps its count once you have visited it) and the guild bank (a snapshot
-- taken whenever you open it, per realm and guild).
local _, ns = ...
local O = {}
ns.Owned = O

O.GUILD_SLOTS = 98          -- MAX_GUILDBANK_SLOTS_PER_TAB (Blizzard_GuildBankUI)
O.GUILD_BANKER = 10         -- Enum.PlayerInteractionType.GuildBanker
O.version = 0               -- bumped when bags, bank or the guild bank change (Reputation.PlanKey)

local function bump()
  O.version = O.version + 1
  ns.Fire("OWNED_CHANGED")
end

local function count(id, bank)
  local ok, n
  if bank then
    ok, n = ns.Call("C_Item.GetItemCount", id, true, false, true)
  else
    ok, n = ns.Call("C_Item.GetItemCount", id)
  end
  return ok and type(n) == "number" and n or 0
end

-- Guild bank -------------------------------------------------------------------------------------------------------

-- → "Realm-Guild" of the character's guild, or nil (no guild)
function O.GuildKey()
  local ok, name = ns.Call("GetGuildInfo", "player")
  if not ok or type(name) ~= "string" or name == "" then return nil end
  local realm = GetRealmName and GetRealmName() or "?"
  return realm .. "-" .. name, name
end

-- The current guild's snapshot: { time, name, tabs = { [tab] = { name, withdraw, remaining, items = { [id] =
-- { stack, ... } } } } } or nil
function O.GuildSnapshot()
  local key = O.GuildKey()
  return key and ns.db.guildBank[key] or nil
end

local function itemID(link)
  return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
end

-- Reads every tab you can view (a tab that has not loaded yet reads empty; GUILDBANKBAGSLOTS_CHANGED reads it again).
function O.ReadGuildBank()
  local key, name = O.GuildKey()
  if not key then return end
  local ok, n = ns.Call("GetNumGuildBankTabs")
  if not ok or type(n) ~= "number" then return end
  local snap = { time = time(), name = name, tabs = {} }
  for tab = 1, n do
    local okInfo, tname, _, viewable, _, numWithdrawals, remaining = ns.Call("GetGuildBankTabInfo", tab)
    if okInfo and viewable then
      local t = { name = tname, withdraw = numWithdrawals ~= 0, remaining = remaining, items = {} }
      for slot = 1, O.GUILD_SLOTS do
        local okL, link = ns.Call("GetGuildBankItemLink", tab, slot)
        local id = okL and itemID(link)
        if id then
          local _, _, stack = ns.Call("GetGuildBankItemInfo", tab, slot)
          if type(stack) == "number" and stack > 0 then
            t.items[id] = t.items[id] or {}
            table.insert(t.items[id], stack)
          end
        end
      end
      snap.tabs[tab] = t
    end
  end
  ns.db.guildBank[key] = snap
  bump()
end

local guildOpen = false

local function queryTabs()
  local ok, n = ns.Call("GetNumGuildBankTabs")
  if not ok or type(n) ~= "number" then return end
  for tab = 1, n do
    local okInfo, _, _, viewable = ns.Call("GetGuildBankTabInfo", tab)
    if okInfo and viewable then ns.Call("QueryGuildBankTab", tab) end
  end
end

-- How many of an item the snapshot lets you take: per tab the biggest stacks, at most the withdrawals left today
-- (a number below 0 or none = no limit; one withdrawal = one stack). → n, limited (a tab's limit cut it)
local function guildCount(snap, id)
  local total, limited = 0, false
  for _, t in pairs(snap.tabs) do
    local stacks = t.withdraw and t.items[id]
    if stacks then
      local s = {}
      for i, v in ipairs(stacks) do s[i] = v end
      table.sort(s, function(a, b) return a > b end)
      local cap = type(t.remaining) == "number" and t.remaining >= 0 and t.remaining or #s
      if cap < #s then limited = true end
      for i = 1, math.min(cap, #s) do total = total + s[i] end
    end
  end
  return total, limited
end

-- Stock --------------------------------------------------------------------------------------------------------------

-- What you own of each item, by where it is (bags, bank, guild bank, in that order), as the Use owned and Use guild
-- bank settings allow. → { [id] = { { where = "bags"|"bank"|"guild", n, t = snapshot time, capped }, ... } }
function O.Stock(ids)
  local out = {}
  local own = ns.settings.repOwned ~= false
  local snap = ns.settings.repGuild and O.GuildSnapshot() or nil
  if not own and not snap then return out end
  for id in pairs(ids) do
    local list = {}
    if own then
      local bags = count(id)
      local bank = math.max(0, count(id, true) - bags)
      if bags > 0 then table.insert(list, { where = "bags", n = bags }) end
      if bank > 0 then table.insert(list, { where = "bank", n = bank }) end
    end
    if snap then
      local n, limited = guildCount(snap, id)
      if n > 0 then table.insert(list, { where = "guild", n = n, t = snap.time, capped = limited or nil }) end
    end
    if #list > 0 then out[id] = list end
  end
  return out
end

-- "bags", "bank", "guild bank (seen 2 h ago)"
function O.WhereText(p)
  if p.where == "guild" then
    return "guild bank (seen " .. ns.Util.Age(p.t) .. (p.capped and ", withdrawal limit" or "") .. ")"
  end
  return p.where
end

ns.On("BAG_UPDATE_DELAYED", bump)
ns.On("PLAYERBANKSLOTS_CHANGED", bump)
ns.On("BANKFRAME_OPENED", bump)
ns.On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(kind)
  if kind ~= O.GUILD_BANKER then return end
  guildOpen = true
  queryTabs()
  O.ReadGuildBank()
end)
ns.On("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(kind)
  if kind == O.GUILD_BANKER then guildOpen = false end
end)
ns.On("GUILDBANKBAGSLOTS_CHANGED", function()
  if guildOpen then O.ReadGuildBank() end
end)
