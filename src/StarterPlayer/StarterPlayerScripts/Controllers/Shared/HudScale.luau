--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: HudScale
--[[@description:
	Resolution-independent HUD sizing. attach(frame) parents a UIScale driven from the live
	viewport so a HUD authored at ~1280×800 shrinks on small screens. Scale =
	clamp(min(vpX/refW, vpY/refH), min, max); re-evaluates on resize and camera swap. Plain
	helper (no Init/Start).

		HudScale.attach(myFrame)                 -- defaults: ref 1280×800, clamp [0.65, 1]
		HudScale.attach(myFrame, { min = 0.7 })  -- override
]]

local Workspace = game:GetService("Workspace")

local HudScale = {}

export type Opts = { refW: number?, refH: number?, min: number?, max: number?, group: string? }

-- Per-group multipliers from Settings: "hud" = gameplay control HUD (abilities/speed/top),
-- "menu" = everything else. Applied on top of each attached viewport fit. Default group is "menu".
local groupScale: { [string]: number } = { menu = 1, hud = 1 }
local updaters: { [() -> ()]: boolean } = {}

-- Attach (or reuse) a UIScale on `target` and keep it sized to the viewport.
function HudScale.attach(target: GuiObject, opts: Opts?): UIScale
	local o = opts or {}
	local refW = o.refW or 1280
	local refH = o.refH or 800
	local minS = o.min or 0.65
	local maxS = o.max or 1.0
	local group = o.group or "menu"

	-- Roblox honours only ONE UIScale per GuiObject, so this is the same instance UIAnim animates on
	-- a panel. The two compose instead of fighting: we own the BASE (viewport fit x user multiplier)
	-- and publish it as _hudBase; UIAnim owns _uiAnimMult and both write Scale = base * mult. Writing
	-- Scale straight from here would snap a panel mid-zoom back to full size.
	local scale = target:FindFirstChildOfClass("UIScale") or Instance.new("UIScale")
	scale.Parent = target

	local function update()
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local vp = cam.ViewportSize
		if vp.X < 1 or vp.Y < 1 then return end -- viewport not ready yet
		local base = math.clamp(math.min(vp.X / refW, vp.Y / refH), minS, maxS) * (groupScale[group] or 1)
		scale:SetAttribute("_hudBase", base)
		local mult = scale:GetAttribute("_uiAnimMult")
		scale.Scale = base * (if type(mult) == "number" then mult else 1)
	end

	local vpConn: RBXScriptConnection? = nil
	local function bindCamera()
		if vpConn then vpConn:Disconnect() end
		local cam = Workspace.CurrentCamera
		if cam then
			vpConn = cam:GetPropertyChangedSignal("ViewportSize"):Connect(update)
		end
		update()
	end
	bindCamera()
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCamera)

	updaters[update] = true
	target.Destroying:Connect(function()
		updaters[update] = nil
	end)

	return scale
end

-- Set a group's user multiplier ("hud" / "menu") and re-fit every attached UIScale.
function HudScale.setGroupScale(group: string, mult: number)
	groupScale[group] = math.clamp(mult, 0.5, 2)
	for update in updaters do
		update()
	end
end

return HudScale
