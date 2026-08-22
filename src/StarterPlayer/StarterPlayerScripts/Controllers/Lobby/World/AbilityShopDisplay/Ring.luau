--!strict
--@title: AbilityShopDisplay.Ring
--[[@description:
	The GroupRing floor circle and the stand's restock clock.

	The ring is always lit and brightens while the LOCAL player stands in it, so the shop reads as a
	place you are in rather than a prop you walk past. Stepping in opens the stock shelf; stepping out
	closes it. Purely local -- another player in the ring must not light up yours.

	The clock is read straight off os.time with no remote and no attribute to wait on: StockShopService
	picks the shelf the same way (StockShopConfig.cycleAt is a pure function of the instant), so the
	sign and the shelf cannot disagree, and it is right the first time somebody walks past.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local StockShopConfig = require(ReplicatedStorage.Config.StockShopConfig)
local MenuManager = require(Shared:WaitForChild("MenuManager"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))

local Ring = {}

local SHOP_MENU = "StockShop" -- the panel StockShopController registers with MenuManager
local GLOW_GAIN = 1.8 -- beam brightness multiplier at full glow
local GLOW_WHITEN = 0.5 -- how far the neon colour lerps to white at full glow
local GLOW_HEIGHT = 12 -- studs above/below the ring that still count as standing in it
local GLOW_RATE = 6 -- exponential approach per second, so entering fades rather than snaps
-- Nobody watches nine minutes of a ten-minute countdown; the end is the part that has to be felt.
local URGENT_SECONDS = 10

local player = Players.LocalPlayer

-- Cached, but re-validated against the LIVE character every call: FindFirstChild per frame is a lookup
-- nobody was paying for on purpose, while a CharacterAdded listener here would be a side effect at
-- REQUIRE time (this module is a pure helper, and the match place requires it with no ring to bind) --
-- and its WaitForChild could resolve after a respawn and write a dead character's root back over the
-- live one. Comparing Parent is one property read and cannot go stale.
local cachedRoot: BasePart? = nil

local function currentRoot(): BasePart?
	local character = player.Character
	if not character then
		return nil
	end
	local held = cachedRoot
	if held and held.Parent == character then
		return held
	end
	cachedRoot = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	return cachedRoot
end

-- Returns a release: the glow writes to authored properties, so handing the ring back means restoring
-- them. Without it a part let go mid-glow keeps its brightened colour as its "authored" value, and the
-- next bind captures that as a baseline and brightens again from there.
local function bind(ring: BasePart): () -> ()
	local baseColor = ring.Color
	local beams: { { beam: Beam, brightness: number } } = {}
	for _, inst in ring:GetDescendants() do
		if inst:IsA("Beam") then
			table.insert(beams, { beam = inst, brightness = inst.Brightness })
		end
	end
	local radius = tonumber(ring:GetAttribute("GlowRadius")) or math.max(ring.Size.X, ring.Size.Z) / 2
	local glow, applied, wasInside = 0, -1, false

	local connection = RunService.Heartbeat:Connect(function(dt: number)
		local root = currentRoot()
		local inside = false
		if root then
			local delta = root.Position - ring.Position
			inside = math.abs(delta.Y) <= GLOW_HEIGHT and Vector2.new(delta.X, delta.Z).Magnitude <= radius
		end
		-- The shelf opens on the crisp crossing, not the eased glow, so the panel can't flicker with it.
		-- Only the leaving edge closes it: pressing X while still stood in the ring must stay closed
		-- rather than be reopened on the next frame.
		if inside ~= wasInside then
			wasInside = inside
			if inside then
				MenuManager.open(SHOP_MENU)
			elseif MenuManager.isOpen(SHOP_MENU) then
				MenuManager.close(SHOP_MENU)
			end
		end

		local target = if inside then 1 else 0
		glow += (target - glow) * math.min(1, dt * GLOW_RATE)
		if math.abs(glow - target) < 0.01 then
			glow = target
		end
		if math.abs(glow - applied) < 0.005 then
			return
		end
		applied = glow
		ring.Color = baseColor:Lerp(Color3.new(1, 1, 1), GLOW_WHITEN * glow)
		for _, entry in beams do
			entry.beam.Brightness = entry.brightness * (1 + (GLOW_GAIN - 1) * glow)
		end
	end)

	return function()
		connection:Disconnect()
		ring.Color = baseColor
		for _, entry in beams do
			entry.beam.Brightness = entry.brightness
		end
	end
end

-- Only one ring is live at a time, and it comes back as a NEW instance after every streaming cycle, so
-- the previous glow loop is dropped rather than left driving a part that no longer exists.
local release: (() -> ())? = nil
local bound: BasePart? = nil

function Ring.adopt(ring: BasePart)
	if ring == bound then
		return
	end
	if release then
		release()
	end
	bound = ring
	release = bind(ring)
end

-- Held weakly would be wrong (nothing else in Lua references the label), but held strongly forever is
-- also wrong: a sign that streamed out must not keep the clock ticking into a dead instance. So it is
-- re-resolved whenever its Parent has gone.
local clockLabel: TextLabel? = nil
local shop: Instance? = nil
local lastLeft: number? = nil

function Ring.setShop(inst: Instance)
	shop = inst
end

function Ring.setClockLabel(label: TextLabel)
	clockLabel = label
end

local function findLabel(name: string): TextLabel?
	local held = clockLabel
	if held and held.Parent then
		return held
	end
	clockLabel = nil
	local root = shop
	if not root then
		return nil
	end
	-- Only reached after streaming took the sign away; init's `consider` hands the new one over
	-- directly, so this walk is the fallback rather than the every-second path. Scoped to the stand,
	-- never the whole Workspace.
	for _, inst in root:GetDescendants() do
		if inst:IsA("TextLabel") and inst.Name == name then
			clockLabel = inst
			break
		end
	end
	return clockLabel
end

function Ring.paintClock(labelName: string)
	local label = findLabel(labelName)
	if not label then
		return
	end
	local now = os.time()
	local _, endsAt = StockShopConfig.cycleAt(now)
	local left = math.max(0, endsAt - now)
	-- The roll is instant (both sides derive it), so "Restocking" only shows if a client's clock has run
	-- past the boundary the server is still on.
	label.Text = if left <= 0
		then "~ Restocking… ~"
		else ("~ Restock in %02d:%02d ~"):format(math.floor(left / 60), left % 60)
	if left ~= lastLeft and left <= URGENT_SECONDS then
		UIAnim.punch(label, 1.1)
	end
	lastLeft = left
end

return Ring
