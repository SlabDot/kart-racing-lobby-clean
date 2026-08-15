--!nonstrict
--@title: PreviewBlackout
--[[@description:
	Paints garage ability VFX flat black while the gear is unowned — the same silhouette a locked kart
	and a locked showpiece wear, extended to what a preview SPAWNS (particles, beams, trails, neon
	parts, props). Driven off instance-added signals, so it catches spawns for the whole clip.
	Nothing is restored: every instance it touches is a throwaway preview spawn.
]]

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

local BLACK = Color3.new(0, 0, 0)
local BLACK_SEQ = ColorSequence.new(BLACK)
-- Abilities tween their own colours (Disco cycling its palette, a beam fading out), which paints the
-- look back in. Re-applying on a slow tick is cheaper than reaching into every ability's tweens.
local REPAINT_PERIOD = 0.1

local PreviewBlackout = {}

local painted: { Instance } = {}
local conns: { RBXScriptConnection } = {}
local repaintAt = 0

local function paint(d: Instance, shade: Color3?)
	local flat = shade or BLACK
	local seq = if shade then ColorSequence.new(shade) else BLACK_SEQ
	if d:IsA("BasePart") then
		d.Color = flat
	elseif d:IsA("ParticleEmitter") then
		d.Color = seq
		d.LightEmission = 0
		d.LightInfluence = 0
	elseif d:IsA("Beam") or d:IsA("Trail") then
		d.Color = seq
		d.LightEmission = 0
	elseif d:IsA("Decal") or d:IsA("Texture") then
		d.Color3 = flat
	elseif d:IsA("Light") then
		d.Enabled = false -- no such thing as a black light; it would relight what we just blacked out
	elseif d:IsA("SurfaceAppearance") then
		d:Destroy() -- its maps outrank the part's black Color, and these are clones
	end
end

-- `shade` lifts the fill off pure black for art that IS black (a black hole reads as nothing against
-- a blacked-out rig). Still one flat colour, so no detail leaks.
function PreviewBlackout.paintTree(inst: Instance, shade: Color3?)
	paint(inst, shade)
	for _, d in inst:GetDescendants() do
		paint(d, shade)
	end
end

local function absorb(inst: Instance)
	paint(inst)
	table.insert(painted, inst)
	for _, d in inst:GetDescendants() do
		paint(d)
		table.insert(painted, d)
	end
end

-- `roots` are the folders a preview spawns world VFX into; `tag` is the preview spawn tag, which is
-- what catches the props parented onto the kart itself. Only instances that arrive AFTER this call
-- are touched — sweeping the roots would blacken whatever else already shares them and never put it
-- back. Callers start this once the previous preview has been torn down, so the roots are ours.
function PreviewBlackout.start(roots: { Instance }, tag: string)
	PreviewBlackout.stop()
	for _, root in roots do
		table.insert(conns, root.DescendantAdded:Connect(absorb))
	end
	table.insert(conns, CollectionService:GetInstanceAddedSignal(tag):Connect(absorb))
	table.insert(conns, RunService.Heartbeat:Connect(function()
		local now = os.clock()
		if now < repaintAt then
			return
		end
		repaintAt = now + REPAINT_PERIOD
		for i = #painted, 1, -1 do
			local inst = painted[i]
			if inst.Parent then
				paint(inst)
			else
				table.remove(painted, i)
			end
		end
	end))
end

function PreviewBlackout.stop()
	for _, c in conns do
		if c.Connected then
			c:Disconnect()
		end
	end
	table.clear(conns)
	table.clear(painted)
end

return PreviewBlackout
