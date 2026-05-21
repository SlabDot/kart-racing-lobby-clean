--!nonstrict
-- Mech/Zone: lightweight region enter/exit detector. Per-zone Heartbeat poll
-- of all Players' HumanoidRootParts against the zone's BasePart(s) bounding
-- volume. Fires `entered`/`exited` Signals with the Player.
--
-- Not as feature-complete as ZonePlus; trades flexibility for ~100 lines and
-- zero dependencies. Use ZonePlus/QuickZone if you need complex parts or
-- non-player tracking.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Signal = require(script.Parent.Parent.Signal)
local Maid   = require(script.Parent.Parent.Maid)

local Zone = {}
Zone.__index = Zone

local function inPart(part: BasePart, pos: Vector3): boolean
	local lp = part.CFrame:PointToObjectSpace(pos)
	local hs = part.Size * 0.5
	return math.abs(lp.X) <= hs.X and math.abs(lp.Y) <= hs.Y and math.abs(lp.Z) <= hs.Z
end

function Zone.new(parts: { BasePart } | BasePart, opts)
	opts = opts or {}
	local list = typeof(parts) == "Instance" and { parts } or parts
	local self = setmetatable({
		_parts = list,
		_inside = {},      -- [player] = true
		_maid = Maid.new(),
		entered = Signal.new(),
		exited  = Signal.new(),
		_pollHz = opts.pollHz or 10,
	}, Zone)

	local accum = 0
	local interval = 1 / self._pollHz
	self._maid:Give(RunService.Heartbeat:Connect(function(dt)
		accum += dt
		if accum < interval then return end
		accum = 0
		self:_step()
	end))
	self._maid:Give(Players.PlayerRemoving:Connect(function(p)
		if self._inside[p] then self._inside[p] = nil; self.exited:Fire(p) end
	end))
	return self
end

function Zone:_step()
	for _, player in ipairs(Players:GetPlayers()) do
		local char = player.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		local pos = root and root.Position
		local inside = false
		if pos then
			for _, part in ipairs(self._parts) do
				if part.Parent and inPart(part, pos) then inside = true; break end
			end
		end
		local was = self._inside[player]
		if inside and not was then
			self._inside[player] = true; self.entered:Fire(player)
		elseif not inside and was then
			self._inside[player] = nil; self.exited:Fire(player)
		end
	end
end

function Zone:contains(player: Player) return self._inside[player] == true end
function Zone:players()
	local out = {}
	for p in pairs(self._inside) do table.insert(out, p) end
	return out
end
function Zone:Destroy() self._maid:Destroy() end

return Zone
