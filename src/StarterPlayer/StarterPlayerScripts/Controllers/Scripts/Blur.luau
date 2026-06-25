--@title: Blur
--[[@description: Shared fullscreen background blur for modal UIs. Tweens a single BlurEffect
	named "CustomBlur" in Lighting (authored in Studio; created on demand if absent) between 0 and
	a requested size. Reference-counted so overlapping callers (open one panel over another) don't
	fight: the blur stays up until every show() has a matching hide(). ]]

local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")

local Blur = {}

local EFFECT_NAME = "CustomBlur"
local DEFAULT_SIZE = 18
local DEFAULT_TIME = 0.25

local refs = 0
local tween: Tween? = nil

local function effect(): BlurEffect
	local existing = Lighting:FindFirstChild(EFFECT_NAME)
	if existing and existing:IsA("BlurEffect") then
		return existing
	end
	local b = Instance.new("BlurEffect")
	b.Name = EFFECT_NAME
	b.Size = 0
	b.Parent = Lighting
	return b
end

local function tweenTo(size: number, duration: number)
	local b = effect()
	if tween then
		tween:Cancel()
	end
	b.Enabled = true
	tween = TweenService:Create(b, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Size = size })
	tween:Play()
end

function Blur.show(size: number?, duration: number?)
	refs += 1
	if refs == 1 then
		tweenTo(size or DEFAULT_SIZE, duration or DEFAULT_TIME)
	end
end

function Blur.hide(duration: number?)
	if refs == 0 then
		return
	end
	refs -= 1
	if refs == 0 then
		tweenTo(0, duration or DEFAULT_TIME)
	end
end

return Blur
