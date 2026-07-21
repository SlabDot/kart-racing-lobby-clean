--!strict
--@title: Abilities.Util.Scale
--[[
	Helpers for "shrink / grow the kart" abilities (Mini Mode is the canonical user).
	captureOriginal persists the model's true original scale on an attribute so a
	re-activation mid-shrink doesn't read the shrunk value as full size. nextToken /
	tokenStillCurrent let a newer activation cleanly supersede an in-flight one. Plus a
	smooth ScaleTo tween.
]]

local RunService = game:GetService("RunService")

local Scale = {}

-- Shared keys so every scale ability reads the SAME true original and shares ONE
-- supersession token. With per-ability keys, casting GiantMode while MiniMode was
-- mid-transform captured the shrunk scale as "original" and stuck the kart at the
-- wrong size, poisoning later casts.
Scale.ORIG_ATTR = "Kart_OrigScale"
Scale.TOKEN_ATTR = "Kart_ScaleToken"

-- The model's true original scale, persisted on `attr` the first time. Later calls
-- return the stored value, never the currently-scaled one.
function Scale.captureOriginal(model: Model, attr: string): number
	local stored = model:GetAttribute(attr)
	if typeof(stored) == "number" then return stored end
	local current = model:GetScale()
	model:SetAttribute(attr, current)
	return current
end

-- Bump the activation token on `attr` and return it. Restore tasks compare via
-- `tokenStillCurrent` before running.
function Scale.nextToken(model: Model, attr: string): number
	local current = model:GetAttribute(attr)
	local t = (typeof(current) == "number" and current or 0) + 1
	model:SetAttribute(attr, t)
	return t
end

function Scale.tokenStillCurrent(model: Model, attr: string, token: number): boolean
	return model:GetAttribute(attr) == token
end

-- Lerp Model:ScaleTo from `from` to `to` over `duration`. Yields. Bails if the model loses its
-- PrimaryPart (despawn / respawn) mid-tween, or if the shared token moves — a reset (or a newer
-- cast) landing mid-transform must not be overwritten by the final ScaleTo of the tween it
-- superseded, which is how a player ended up permanently giant with a poisoned "original" scale.
function Scale.tween(model: Model, from: number, to: number, duration: number)
	if not model.PrimaryPart then return end
	local token = model:GetAttribute(Scale.TOKEN_ATTR)
	local function superseded(): boolean
		return model:GetAttribute(Scale.TOKEN_ATTR) ~= token
	end
	local startT = os.clock()
	while true do
		if not model.Parent or not model.PrimaryPart or superseded() then return end
		local t = (os.clock() - startT) / duration
		if t >= 1 then break end
		model:ScaleTo(from + (to - from) * t)
		RunService.Heartbeat:Wait()
	end
	if model.Parent and model.PrimaryPart and not superseded() then
		model:ScaleTo(to)
	end
end

return Scale
