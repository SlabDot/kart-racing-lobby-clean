--!strict
-- Admin "size [x]": on the AdminSize broadcast, scales any kart + its rider to an
-- arbitrary multiplier (scale 1 = back to normal). Reuses the shared Scale util so it
-- coordinates cleanly with the Giant/Mini abilities (shared ORIG/TOKEN attrs).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Scale = Import("Scripts/Abilities/Util/Scale")
local Karts = Import("Scripts/Abilities/Util/Karts")

local TRANSITION = 0.3
local AdminSizeFX = {}
local started = false

local function resize(model: Model?, scale: number)
	if not model or not model.PrimaryPart then return end
	local orig = Scale.captureOriginal(model, Scale.ORIG_ATTR)
	Scale.nextToken(model, Scale.TOKEN_ATTR)
	task.spawn(Scale.tween, model, model:GetScale(), orig * scale, TRANSITION)
end

function AdminSizeFX.start()
	if started then return end
	started = true
	task.spawn(function()
		local events = ReplicatedStorage:WaitForChild("Events")
		local remote = events:WaitForChild("AdminSize")
		remote.OnClientEvent:Connect(function(ownerId: number, scale: number)
			if type(ownerId) ~= "number" or type(scale) ~= "number" then return end
			scale = math.clamp(scale, 0.15, 6)
			resize(Karts.findByOwner(ownerId), scale)
			resize(Karts.getRiderCharacter(ownerId), scale)
		end)
	end)
end

return AdminSizeFX
