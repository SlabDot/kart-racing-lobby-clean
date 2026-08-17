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

-- Materials that render the WORLD instead of the part's own colour — a mirror, a glass shell, the
-- ForceField shimmer. A black part wearing one of these still comes back bright.
local WORLD_MATERIAL = {
	[Enum.Material.Glass] = true,
	[Enum.Material.ForceField] = true,
}

local PreviewBlackout = {}

local painted: { Instance } = {}
local conns: { RBXScriptConnection } = {}
-- Trees a CALLER owns (the resting showpiece), kept out of `painted` so stop() can't strip their
-- silhouette while they are still on the podium. Each drops itself once its root is destroyed.
local holds: { { root: Instance, list: { Instance }, conn: RBXScriptConnection } } = {}
local ticker: RBXScriptConnection? = nil
local repaintAt = 0

local function paint(d: Instance)
	local flat, seq = BLACK, BLACK_SEQ
	if d:IsA("BasePart") then
		d.Color = flat
		d.Reflectance = 0
		if WORLD_MATERIAL[d.Material] then
			d.Material = Enum.Material.SmoothPlastic
		end
	elseif d:IsA("ParticleEmitter") then
		d.Color = seq
		d.LightEmission = 0
		d.LightInfluence = 0
	elseif d:IsA("Beam") or d:IsA("Trail") then
		d.Color = seq
		d.LightEmission = 0
	elseif d:IsA("Fire") then
		d.Color, d.SecondaryColor = flat, flat
	elseif d:IsA("Smoke") then
		d.Color = flat -- ships white-grey, and nothing else here would touch it
	elseif d:IsA("Sparkles") then
		d.SparkleColor = flat
	elseif d:IsA("Explosion") then
		d.Visible = false -- engine art with no colour to flatten
	elseif d:IsA("Highlight") then
		d.FillColor, d.OutlineColor = flat, flat
	elseif d:IsA("SelectionBox") then
		d:Destroy()
	elseif d:IsA("Decal") or d:IsA("Texture") then
		d.Color3 = flat
	elseif d:IsA("Light") then
		d.Enabled = false -- no such thing as a black light; it would relight what we just blacked out
	elseif d:IsA("SurfaceAppearance") then
		d:Destroy() -- its maps outrank the part's black Color, and these are clones
	elseif d:IsA("UIGradient") then
		d.Color = seq
	elseif d:IsA("GuiObject") then
		d.BackgroundColor3 = flat
		if d:IsA("ImageLabel") or d:IsA("ImageButton") then
			d.ImageColor3 = flat
		end
		if d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox") then
			d.TextColor3, d.TextStrokeColor3 = flat, flat
		end
	end
end

-- Flat black, with no lighter-tone opt-out: art that disappears into it has disappeared, which is
-- what a lock is for. The silhouette is carried by the Highlight the caller adds, not by the fill.
function PreviewBlackout.paintTree(inst: Instance)
	paint(inst)
	for _, d in inst:GetDescendants() do
		paint(d)
	end
end

local function repaint()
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
	for i = #holds, 1, -1 do
		local h = holds[i]
		if not h.root.Parent then
			h.conn:Disconnect()
			table.remove(holds, i)
			continue
		end
		for j = #h.list, 1, -1 do
			local inst = h.list[j]
			if inst.Parent then
				paint(inst)
			else
				table.remove(h.list, j)
			end
		end
	end
	if #painted == 0 and #holds == 0 and #conns == 0 and ticker then
		ticker:Disconnect()
		ticker = nil
	end
end

local function tick()
	if not ticker then
		ticker = RunService.Heartbeat:Connect(repaint)
	end
end

local function absorb(inst: Instance)
	paint(inst)
	table.insert(painted, inst)
	for _, d in inst:GetDescendants() do
		paint(d)
		table.insert(painted, d)
	end
	tick()
end

-- `roots` are the folders a preview spawns world VFX into, plus the kart itself (auras and mounted
-- props parent there); `tag` is the preview spawn tag, which catches anything spawned elsewhere. Only
-- instances that arrive AFTER this call are touched — sweeping the roots would blacken whatever else
-- already shares them (the kart's own bodywork) and never put it back. Callers start this once the
-- previous preview has been torn down, so the roots are ours.
function PreviewBlackout.start(roots: { Instance }, tag: string)
	PreviewBlackout.stop()
	for _, root in roots do
		table.insert(conns, root.DescendantAdded:Connect(absorb))
	end
	table.insert(conns, CollectionService:GetInstanceAddedSignal(tag):Connect(absorb))
	tick()
end

-- Is a clip currently running blacked out? Spawn paths ask before parenting, so what they build is
-- already flat by the time it renders — the watcher below is a frame late (instance signals are
-- deferred), which is long enough for a one-shot burst to fire in full colour.
function PreviewBlackout.active(): boolean
	return #conns > 0
end

-- A tree the CALLER owns and keeps past the clip (the resting showpiece): painted now, then held
-- black against its own colour tweens and anything it spawns later, until its root is destroyed.
function PreviewBlackout.hold(inst: Instance)
	PreviewBlackout.paintTree(inst)
	local list: { Instance } = { inst }
	for _, d in inst:GetDescendants() do
		table.insert(list, d)
	end
	-- The piece is not finished when it is handed over: DiscoFever's ball grows its rig over the next
	-- frames, and an authored pack enables emitters late.
	local conn = inst.DescendantAdded:Connect(function(d)
		paint(d)
		table.insert(list, d)
	end)
	table.insert(holds, { root = inst, list = list, conn = conn })
	tick()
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
