--!nonstrict
-- Char/Ragdoll: swap Motor6Ds for BallSocketConstraints to ragdoll a character
-- on death/knockdown. Original joints are stashed inside the character (not
-- destroyed) so :disable can clone them back into place for a clean restore.
--
-- A shared death-watcher is attached per-humanoid via toggleOnDeath; the
-- module owns no global state between characters, just per-humanoid signal
-- connections that auto-clean when the humanoid is destroyed.
--
-- local Ragdoll = require(Packages.Char.Ragdoll)
-- Ragdoll.enable(character)
-- Ragdoll.disable(character)
-- Ragdoll.toggleOnDeath(humanoid)
-- Ragdoll.impulse(character, Vector3.new(0, 50, 80), 1500)

local Signal = require(script.Parent.Parent.Parent.Signal)
local Maid   = require(script.Parent.Parent.Parent.Maid)

local Ragdoll = {}

local STASH_NAME = "_StashedJoints"

local function findStash(character: Model): Folder?
	return character:FindFirstChild(STASH_NAME)
end

local function ensureAttachment(part: BasePart, cf: CFrame, name: string): Attachment
	local a = Instance.new("Attachment")
	a.Name = name
	a.CFrame = cf
	a.Parent = part
	return a
end

function Ragdoll.enable(character: Model)
	if not character or findStash(character) then return end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local stash = Instance.new("Folder")
	stash.Name = STASH_NAME
	stash.Parent = character

	for _, descendant in ipairs(character:GetDescendants()) do
		if descendant:IsA("Motor6D") and descendant.Part0 and descendant.Part1 then
			local part0, part1 = descendant.Part0, descendant.Part1
			local a0 = ensureAttachment(part0, descendant.C0, descendant.Name .. "_RagdollA0")
			local a1 = ensureAttachment(part1, descendant.C1, descendant.Name .. "_RagdollA1")

			local socket = Instance.new("BallSocketConstraint")
			socket.Name = descendant.Name .. "_Socket"
			socket.Attachment0 = a0
			socket.Attachment1 = a1
			socket.LimitsEnabled = true
			socket.TwistLimitsEnabled = true
			socket.UpperAngle = 45
			socket.TwistLowerAngle = -45
			socket.TwistUpperAngle = 45
			socket.Parent = part0

			descendant.Parent = stash
		end
	end

	if humanoid then
		humanoid:ChangeState(Enum.HumanoidStateType.Physics)
		humanoid.PlatformStand = true
		humanoid.AutoRotate = false
	end
end

function Ragdoll.disable(character: Model)
	if not character then return end
	local stash = findStash(character)
	if not stash then return end

	for _, descendant in ipairs(character:GetDescendants()) do
		if descendant:IsA("BallSocketConstraint") and descendant.Name:match("_Socket$") then
			descendant:Destroy()
		elseif descendant:IsA("Attachment") and (descendant.Name:match("_RagdollA0$") or descendant.Name:match("_RagdollA1$")) then
			descendant:Destroy()
		end
	end

	for _, joint in ipairs(stash:GetChildren()) do
		if joint:IsA("Motor6D") and joint.Part0 then
			joint.Parent = joint.Part0
		end
	end
	stash:Destroy()

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.PlatformStand = false
		humanoid.AutoRotate = true
		humanoid:ChangeState(Enum.HumanoidStateType.GettingUp)
	end
end

local watchers: { [Humanoid]: any } = {}

function Ragdoll.toggleOnDeath(humanoid: Humanoid)
	if not humanoid or watchers[humanoid] then return end
	local maid = Maid.new()
	watchers[humanoid] = maid

	maid:Give(humanoid.Died:Connect(function()
		local character = humanoid.Parent
		if character then Ragdoll.enable(character) end
	end))
	maid:Give(humanoid.AncestryChanged:Connect(function(_, parent)
		if parent == nil then
			watchers[humanoid] = nil
			maid:Destroy()
		end
	end))

	return {
		Destroy = function()
			watchers[humanoid] = nil
			maid:Destroy()
		end,
	}
end

function Ragdoll.impulse(character: Model, direction: Vector3, magnitude: number)
	if not character then return end
	local root = character:FindFirstChild("HumanoidRootPart") or character:FindFirstChild("Torso") or character:FindFirstChild("UpperTorso")
	if not root or not root:IsA("BasePart") then return end
	local unit = direction.Magnitude > 0 and direction.Unit or Vector3.yAxis
	root:ApplyImpulse(unit * (magnitude or 0) * root.AssemblyMass)
end

Ragdoll.Ragdolled = Signal.new()

return Ragdoll
