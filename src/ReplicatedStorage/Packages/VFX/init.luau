--!nonstrict
-- VFX: one-shot particle / screen-flash / hit-stop. Templates are registered
-- by the game (no hardcoded asset paths).
--
-- VFX.registerLibrary(ReplicatedStorage.Assets.Particles)
-- VFX.burst("Confetti", part, { count = 80 })
-- VFX.flash(Color3.new(1,0,0), 0.4)
-- VFX.hitStop(0.05)

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")

local UI = require(script.Parent.UI.Core)

local VFX = {}
local library = nil

function VFX.registerLibrary(folder: Folder) library = folder end

function VFX.burst(name: string, attachTo: BasePart, opts)
	if not library then warn("[VFX] no library registered"); return end
	local tmpl = library:FindFirstChild(name)
	if not tmpl then warn("[VFX] missing particle: " .. name); return end
	opts = opts or {}
	local clone = tmpl:Clone()
	clone.Parent = attachTo
	-- One-shot: emit a burst and clean up.
	local emitters = {}
	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("ParticleEmitter") then table.insert(emitters, d) end
	end
	if #emitters == 0 and clone:IsA("ParticleEmitter") then emitters = { clone } end
	for _, e in ipairs(emitters) do e:Emit(opts.count or 20) end
	local life = opts.duration or 2
	task.delay(life, function() clone:Destroy() end)
end

function VFX.flash(color: Color3, duration: number?)
	local lp = Players.LocalPlayer
	if not lp then return end
	local pg = lp:FindFirstChildOfClass("PlayerGui"); if not pg then return end
	local gui = UI.ScreenGui{ Name = "_VFXFlash", IgnoreGuiInset = true, DisplayOrder = 9999 }
	local f = UI.Frame{ Size = UDim2.fromScale(1, 1), BackgroundColor3 = color, BackgroundTransparency = 0 }
	f.Parent = gui
	gui.Parent = pg
	local d = duration or 0.4
	local TweenService = game:GetService("TweenService")
	local tw = TweenService:Create(f, TweenInfo.new(d), { BackgroundTransparency = 1 })
	tw.Completed:Connect(function() gui:Destroy() end)
	tw:Play()
end

function VFX.hitStop(seconds: number)
	-- Simulate hit-stop with a quick blur/desat. Cheap & no physics pause.
	local blur = Instance.new("BlurEffect")
	blur.Size = 0
	blur.Parent = Lighting
	local TweenService = game:GetService("TweenService")
	TweenService:Create(blur, TweenInfo.new(0.03), { Size = 12 }):Play()
	task.delay(seconds or 0.05, function()
		local out = TweenService:Create(blur, TweenInfo.new(0.1), { Size = 0 })
		out.Completed:Connect(function() blur:Destroy() end)
		out:Play()
	end)
end

return VFX
