--!nonstrict
-- Mech/Production: tycoon-style dropper / conveyor / collector primitives.
-- Server-side. Droppers task.delay clone templates onto a spawn part;
-- conveyors push standing parts via AssemblyLinearVelocity per Heartbeat;
-- collectors fire a callback on touch.
--
-- local Production = require(Packages.Mech.Production)
-- local dropper = Production.dropper({
--   spawnPart    = part,
--   itemValue    = 10,
--   interval     = 1.5,
--   template     = workspace.Templates.CoinBlock,
--   destroyAfter = 8,
-- })
-- dropper:setRate(2)
-- dropper:Destroy()
--
-- local conv = Production.conveyor(part, Vector3.new(0, 0, -30))
-- conv:Destroy()
--
-- local col = Production.collector(part, function(item) ... end)
-- col:Destroy()

local RunService = game:GetService("RunService")

local Maid = require(script.Parent.Parent.Maid)

local Production = {}

local function makeHandle(maid, extra)
	local h = { Destroy = function() maid:Destroy() end }
	if extra then for k, v in pairs(extra) do h[k] = v end end
	return h
end

function Production.dropper(cfg)
	assert(cfg.spawnPart, "Production.dropper: spawnPart required")
	assert(cfg.template,  "Production.dropper: template required")

	local maid = Maid.new()
	local interval = cfg.interval or 2
	local alive = true

	local function spawnOne()
		local inst = cfg.template:Clone()
		if inst:IsA("Model") then
			inst:PivotTo(cfg.spawnPart.CFrame)
		else
			inst.CFrame = cfg.spawnPart.CFrame
		end
		if cfg.itemValue ~= nil then inst:SetAttribute("Value", cfg.itemValue) end
		inst.Parent = cfg.parent or workspace
		if cfg.destroyAfter then
			task.delay(cfg.destroyAfter, function()
				if inst.Parent then inst:Destroy() end
			end)
		end
		return inst
	end

	maid:Give(task.spawn(function()
		while alive do
			task.wait(interval)
			if not alive then return end
			pcall(spawnOne)
		end
	end))
	maid:Give(function() alive = false end)

	return makeHandle(maid, {
		setRate = function(_, perSecond)
			interval = perSecond > 0 and (1 / perSecond) or math.huge
		end,
		spawnNow = function() return spawnOne() end,
	})
end

function Production.conveyor(part: BasePart, velocity: Vector3)
	local maid = Maid.new()
	maid:Give(RunService.Heartbeat:Connect(function()
		local touching = part:GetTouchingParts()
		for _, other in ipairs(touching) do
			if not other.Anchored and other:IsA("BasePart") then
				other.AssemblyLinearVelocity = velocity
			end
		end
	end))
	-- Touched connection keeps GetTouchingParts populated for non-CanCollide setups.
	maid:Give(part.Touched:Connect(function() end))
	return makeHandle(maid)
end

function Production.collector(part: BasePart, onCollect: (BasePart) -> ())
	local maid = Maid.new()
	maid:Give(part.Touched:Connect(function(other)
		if other:GetAttribute("Collected") then return end
		other:SetAttribute("Collected", true)
		local ok, err = pcall(onCollect, other)
		if not ok then warn("[Mech/Production] collector callback errored: " .. tostring(err)) end
		if other.Parent then other:Destroy() end
	end))
	return makeHandle(maid)
end

return Production
