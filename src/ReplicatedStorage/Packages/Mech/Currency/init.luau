--!nonstrict
-- Mech/Currency: server-side wallet. Per-player balances per named currency,
-- atomic spend/gain, ledger Signal, replicated to client via leaderstats
-- mirror (or you can hook your own).
--
-- Currency.declare("Cash",  { initial = 0,  display = "Cash"  })
-- Currency.declare("Gems",  { initial = 0,  display = "Gems"  })
-- Currency.balance(player, "Cash")
-- Currency.add(player, "Cash", 100, "drill_pickup")
-- Currency.spend(player, "Cash", 50, "shop:item42")  -> true | false
-- Currency.Changed:Connect(function(player, name, new, old, tag) end)

local Players = game:GetService("Players")

local Signal = require(script.Parent.Parent.Signal)

local Currency = {}
Currency.Changed = Signal.new()

local declared = {}            -- [name] = { initial, display, leaderstat }
local balances = {}            -- [player] = { [name] = number }

local function ensureRow(player)
	if not balances[player] then balances[player] = {} end
end

function Currency.declare(name: string, opts)
	opts = opts or {}
	declared[name] = {
		initial = opts.initial or 0,
		display = opts.display or name,
		leaderstat = opts.leaderstat ~= false,
	}
end

local function leaderstatsOf(player: Player): Folder?
	local f = player:FindFirstChild("leaderstats")
	if not f then
		f = Instance.new("Folder"); f.Name = "leaderstats"; f.Parent = player
	end
	return f
end

local function ensureLeaderstat(player: Player, name: string, value: number)
	local f = leaderstatsOf(player)
	local v = f:FindFirstChild(name)
	if not v then
		v = Instance.new("IntValue"); v.Name = name; v.Parent = f
	end
	v.Value = value
end

local function applyDelta(player: Player, name: string, delta: number, tag: string?)
	local d = declared[name] or error("[Currency] not declared: " .. name)
	ensureRow(player)
	local old = balances[player][name] or d.initial
	local new = old + delta
	if new < 0 then return false, old end
	balances[player][name] = new
	if d.leaderstat then ensureLeaderstat(player, d.display, new) end
	Currency.Changed:Fire(player, name, new, old, tag or "")
	return true, new
end

function Currency.balance(player: Player, name: string): number
	ensureRow(player)
	return balances[player][name] or (declared[name] and declared[name].initial) or 0
end

function Currency.set(player: Player, name: string, value: number, tag: string?)
	local old = Currency.balance(player, name)
	return applyDelta(player, name, value - old, tag)
end

function Currency.add(player: Player, name: string, amount: number, tag: string?)
	return applyDelta(player, name, math.max(0, amount), tag)
end

function Currency.spend(player: Player, name: string, amount: number, tag: string?): boolean
	local ok = applyDelta(player, name, -math.max(0, amount), tag)
	return ok
end

function Currency.snapshot(player: Player): { [string]: number }
	ensureRow(player)
	local out = {}
	for k, v in pairs(balances[player]) do out[k] = v end
	for k, d in pairs(declared) do if out[k] == nil then out[k] = d.initial end end
	return out
end

-- Auto-init declared currencies on PlayerAdded (write to leaderstats).
Players.PlayerAdded:Connect(function(player)
	ensureRow(player)
	for name, d in pairs(declared) do
		balances[player][name] = balances[player][name] or d.initial
		if d.leaderstat then ensureLeaderstat(player, d.display, balances[player][name]) end
	end
end)
Players.PlayerRemoving:Connect(function(p) balances[p] = nil end)

return Currency
