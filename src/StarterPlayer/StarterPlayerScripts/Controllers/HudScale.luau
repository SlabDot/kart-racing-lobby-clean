--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: HudScale
--[[@description:
	Resolution-independent HUD sizing. attach(frame) parents a UIScale and drives its
	Scale from the live viewport, so a HUD authored at a desktop reference (≈1280×800)
	shrinks proportionally on small / mobile screens instead of eating the whole display.

	Scale = clamp( min(vpX/refW, vpY/refH), min, max ). Re-evaluates on viewport resize
	and camera swap. Not a controller (no Init/Start) — a plain helper other HUD drivers
	require and call once on attach.

		local HudScale = require(... .HudScale)
		HudScale.attach(myFrame)                 -- defaults: ref 1280×800, clamp [0.65, 1]
		HudScale.attach(myFrame, { min = 0.7 })  -- override
]]

local Workspace = game:GetService("Workspace")

local HudScale = {}

export type Opts = { refW: number?, refH: number?, min: number?, max: number? }

-- Attach (or reuse) a UIScale on `target` and keep it sized to the viewport.
function HudScale.attach(target: GuiObject, opts: Opts?): UIScale
	local o = opts or {}
	local refW = o.refW or 1280
	local refH = o.refH or 800
	local minS = o.min or 0.65
	local maxS = o.max or 1.0

	local scale = target:FindFirstChildOfClass("UIScale") or Instance.new("UIScale")
	scale.Parent = target

	local function update()
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local vp = cam.ViewportSize
		if vp.X < 1 or vp.Y < 1 then return end -- viewport not ready yet
		scale.Scale = math.clamp(math.min(vp.X / refW, vp.Y / refH), minS, maxS)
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

	return scale
end

return HudScale
