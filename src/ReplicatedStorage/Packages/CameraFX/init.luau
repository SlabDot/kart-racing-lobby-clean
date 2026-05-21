--!nonstrict
-- CameraFX: camera-only effects. Shake, lerp-to, orbit, letterbox cinematic.
-- Stacking: each effect returns a handle; multiple effects compose by adding
-- their offset to the original CFrame.
--
-- CameraFX.shake({ magnitude = 0.5, duration = 0.4, frequency = 30 })
-- CameraFX.lerpTo(targetCFrame, 1.5):andThen(function() end)
-- CameraFX.letterbox(true)

local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Players = game:GetService("Players")

local Promise = require(script.Parent.Promise)
local UI      = require(script.Parent.UI.Core)

local CameraFX = {}

local activeShakes = {}
local applyConn

local function ensureRender()
	if applyConn then return end
	applyConn = RunService.RenderStepped:Connect(function(dt)
		local cam = workspace.CurrentCamera; if not cam then return end
		local totalOffset = Vector3.zero
		local now = os.clock()
		for i = #activeShakes, 1, -1 do
			local s = activeShakes[i]
			local left = s.endsAt - now
			if left <= 0 then table.remove(activeShakes, i)
			else
				local k = left / s.duration
				local mag = s.magnitude * k
				local r = s.rng
				totalOffset += Vector3.new(r:NextNumber(-1, 1), r:NextNumber(-1, 1), r:NextNumber(-1, 1)) * mag
			end
		end
		cam.CFrame = cam.CFrame * CFrame.new(totalOffset)
		if #activeShakes == 0 then applyConn:Disconnect(); applyConn = nil end
	end)
end

function CameraFX.shake(opts)
	ensureRender()
	table.insert(activeShakes, {
		magnitude = opts.magnitude or 0.5,
		duration  = opts.duration or 0.3,
		endsAt    = os.clock() + (opts.duration or 0.3),
		rng       = Random.new(),
	})
end

function CameraFX.lerpTo(targetCFrame: CFrame, duration: number?, style: string?)
	local cam = workspace.CurrentCamera
	cam.CameraType = Enum.CameraType.Scriptable
	local tween = TweenService:Create(cam, TweenInfo.new(duration or 1, Enum.EasingStyle[style or "Quint"], Enum.EasingDirection.Out), { CFrame = targetCFrame })
	return Promise.new(function(resolve)
		local c
		c = tween.Completed:Connect(function() c:Disconnect(); resolve() end)
		tween:Play()
	end)
end

function CameraFX.release()
	local cam = workspace.CurrentCamera
	cam.CameraType = Enum.CameraType.Custom
end

local letterboxState = { gui = nil }
function CameraFX.letterbox(on: boolean, height: number?)
	if not on then
		if letterboxState.gui then letterboxState.gui:Destroy(); letterboxState.gui = nil end
		return
	end
	local h = height or 80
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui")
	if not pg then return end
	local gui = UI.ScreenGui{ Name = "_Letterbox", IgnoreGuiInset = true, DisplayOrder = 9000 }
	UI.Frame{ Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = Color3.new(0,0,0), Position = UDim2.fromOffset(0,0) }.Parent = gui
	UI.Frame{ Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = Color3.new(0,0,0), AnchorPoint = Vector2.new(0,1), Position = UDim2.new(0,0,1,0) }.Parent = gui
	gui.Parent = pg
	letterboxState.gui = gui
end

return CameraFX
