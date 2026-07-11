--@title: ScreenFade
--[[@description:
	One shared full-screen fade cover for hiding hard cuts — a camera teleport, a world swap, a
	stream-in — behind a quick fade to (near-)black. `fadeOut()` YIELDS until fully covered so the
	caller can do the jarring work while nothing is visible; `fadeIn()` reveals it. A single
	high-DisplayOrder overlay sits above every HUD. A token lets overlapping open/close hand off
	cleanly (the newer fade wins) instead of two callers fighting the same overlay.

	  local tk = ScreenFade.fadeOut()   -- fade to black, yields until covered
	  ...do the cut under black...
	  ScreenFade.fadeIn(nil, tk)        -- reveal (no-op if a newer fadeOut superseded us)
]]

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")

local ScreenFade = {}

local COLOR = Color3.fromRGB(8, 9, 13) -- matches ScreenManager's cover / the dark UI backdrops
local OUT_TIME = 0.14
local IN_TIME = 0.3

local overlay: Frame? = nil
local activeTween: Tween? = nil
local token = 0

local function ensure(): Frame?
	if overlay and overlay.Parent then
		return overlay
	end
	local pg = Players.LocalPlayer and Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return nil
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = "ScreenFade"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 6000 -- above every HUD (garage=8, modal transitions=5000)
	gui.Parent = pg
	local f = Instance.new("Frame")
	f.Size = UDim2.fromScale(1, 1)
	f.BackgroundColor3 = COLOR
	f.BackgroundTransparency = 1
	f.BorderSizePixel = 0
	f.Active = false -- never eat input; it's purely visual
	f.Parent = gui
	overlay = f
	return f
end

local function tweenTo(f: Frame, alpha: number, duration: number)
	if activeTween then
		activeTween:Cancel()
	end
	local t = TweenService:Create(f, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { BackgroundTransparency = alpha })
	activeTween = t
	t:Play()
end

-- Fade to black; YIELDS until fully covered. Returns a token to pass to fadeIn.
function ScreenFade.fadeOut(duration: number?): number
	token += 1
	local my = token
	local f = ensure()
	if not f then
		return my
	end
	local d = duration or OUT_TIME
	tweenTo(f, 0, d)
	task.wait(d)
	return my
end

-- Fade back to clear (async). If `myToken` is given and a newer fadeOut has since run, this no-ops
-- so the newer flow keeps control of the overlay.
function ScreenFade.fadeIn(duration: number?, myToken: number?)
	if myToken ~= nil and myToken ~= token then
		return
	end
	local f = ensure()
	if not f then
		return
	end
	tweenTo(f, 1, duration or IN_TIME)
end

return ScreenFade
