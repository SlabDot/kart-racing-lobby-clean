--!nonstrict
-- UI/Scaler: tag any frame with `AutoScaledUI` (or pass instances manually) and
-- it stays at a fixed percent of the viewport. Reference size 1920x1080.

local CollectionService = game:GetService("CollectionService")

local Scaler = {}

local TAG = "AutoScaledUI"
local REF = Vector2.new(1920, 1080)

local function applyScale(inst: Instance, viewport: Vector2, opts)
	local scaleObj = inst:FindFirstChildOfClass("UIScale") or Instance.new("UIScale", inst)
	local s = math.min(viewport.X / REF.X, viewport.Y / REF.Y)
	if opts and opts.mobileBoost and viewport.Y < 800 then s *= 1.3 end
	scaleObj.Scale = math.clamp(s, 0.1, 4)
end

function Scaler.attach(inst: Instance, opts)
	opts = opts or { mobileBoost = true }
	local camera = workspace.CurrentCamera
	if not camera then return end
	applyScale(inst, camera.ViewportSize, opts)
	camera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
		if inst.Parent then applyScale(inst, camera.ViewportSize, opts) end
	end)
end

function Scaler.start(opts)
	opts = opts or { mobileBoost = true }
	for _, inst in ipairs(CollectionService:GetTagged(TAG)) do Scaler.attach(inst, opts) end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(function(inst) Scaler.attach(inst, opts) end)
end

return Scaler
