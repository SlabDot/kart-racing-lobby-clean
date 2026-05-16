--[[
	EnemyTeleport — fade + scale tween for enemy units appearing on the
	player's podium at combat start and leaving at combat end.

	Purely visual. Combat math does NOT wait on the tween; it runs in a
	task.spawn so callers don't block.

	Public API:
	  EnemyTeleport.In(model)   -- starts invisible, fades+grows over 0.35s
	  EnemyTeleport.Out(model)  -- fades+shrinks over 0.3s, then destroys
--]]

local TweenService = game:GetService("TweenService")

local EnemyTeleport = {}

local IN_DURATION  = 0.35
local OUT_DURATION = 0.3
local START_SCALE  = 0.7      -- model body starts at 70% of resting size
local END_SCALE    = 1.0

-- Tween a numeric attribute on a part. We tween Size.X/Y/Z via a manual
-- per-frame stepper because TweenService can't lerp Vector3 sizes on
-- anchored parts cleanly when the part's CFrame is being driven elsewhere.
local function tweenSize(part, fromSize, toSize, duration)
	local startT = os.clock()
	local conn
	conn = game:GetService("RunService").Heartbeat:Connect(function()
		if not part.Parent then conn:Disconnect(); return end
		local t = math.min(1, (os.clock() - startT) / duration)
		part.Size = fromSize:Lerp(toSize, t)
		if t >= 1 then conn:Disconnect() end
	end)
end

local function tweenTransparency(model, target, duration)
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") then
			TweenService:Create(d, TweenInfo.new(duration, Enum.EasingStyle.Quad), {
				Transparency = target,
			}):Play()
		end
	end
end

-- Start the model invisible + scaled-down, then animate to full size/opacity.
-- Caller has already parented the model into the world.
function EnemyTeleport.In(model)
	if not model or not model.Parent then return end
	local body = model.PrimaryPart
	if not body then return end

	-- Snapshot the resting size; capture early before any tween distorts it.
	local restSize = body.Size

	-- Apply the start state instantly.
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") then d.Transparency = 1 end
	end
	body.Size = restSize * START_SCALE

	-- Tween fade in + size up in parallel.
	task.spawn(function()
		tweenTransparency(model, 0, IN_DURATION)
		tweenSize(body, restSize * START_SCALE, restSize * END_SCALE, IN_DURATION)
	end)
end

-- Fade + shrink then destroy. Use this for enemy cleanup at combat end so
-- there's no hard pop.
function EnemyTeleport.Out(model)
	if not model or not model.Parent then return end
	local body = model.PrimaryPart
	task.spawn(function()
		tweenTransparency(model, 1, OUT_DURATION)
		if body then
			tweenSize(body, body.Size, body.Size * START_SCALE, OUT_DURATION)
		end
		task.wait(OUT_DURATION + 0.05)
		if model.Parent then model:Destroy() end
	end)
end

return EnemyTeleport
