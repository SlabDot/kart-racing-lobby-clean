--!nonstrict
-- Mech/Interact: server-side ProximityPrompt orchestrator. Tag a part with a
-- registered kind; a prompt is attached and triggers route to the handler.
-- Avoids littering scripts across the workspace.
--
-- Interact.register("Shop.Open", {
--   actionText = "Open", hold = 0,
--   onTrigger = function(player, prompt) ... end,
-- })
-- Interact.attach(part, "Shop.Open")   -- or tag part with attribute "Interact"="Shop.Open"

local CollectionService = game:GetService("CollectionService")

local Interact = {}
local handlers = {}

local TAG = "Interact"  -- parts tagged with this will be auto-attached via attribute

local function attachPrompt(part: BasePart, kind: string)
	local def = handlers[kind]
	if not def then warn("[Interact] no handler for " .. kind); return end
	local existing = part:FindFirstChildOfClass("ProximityPrompt")
	if existing then existing:Destroy() end
	local p = Instance.new("ProximityPrompt")
	p.ActionText = def.actionText or "Use"
	p.ObjectText = def.objectText or ""
	p.HoldDuration = def.hold or 0
	p.MaxActivationDistance = def.distance or 8
	p.KeyboardKeyCode = def.key or Enum.KeyCode.E
	p.RequiresLineOfSight = def.lineOfSight ~= false
	p.Style = def.style or Enum.ProximityPromptStyle.Custom
	p.Parent = part
	p.Triggered:Connect(function(player) def.onTrigger(player, p, part) end)
end

function Interact.register(kind: string, def)
	handlers[kind] = def
end

function Interact.attach(part: BasePart, kind: string)
	attachPrompt(part, kind)
end

function Interact.start()
	for _, inst in ipairs(CollectionService:GetTagged(TAG)) do
		local kind = inst:GetAttribute("Interact")
		if kind and inst:IsA("BasePart") then attachPrompt(inst, kind) end
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(function(inst)
		local kind = inst:GetAttribute("Interact")
		if kind and inst:IsA("BasePart") then attachPrompt(inst, kind) end
	end)
end

return Interact
