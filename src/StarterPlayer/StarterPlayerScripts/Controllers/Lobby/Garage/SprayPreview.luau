--!nonstrict
--@title: SprayPreview
--[[@description:
	The spray can a wrap is sold in: a ViewportFrame of Assets.Templates.SprayCan wrapped by
	KartShopConfig.applySkin, so a paint tile shows the wrap's texture and finish rather than a
	flat colour swatch. The can's parts carry PaintRole attributes, so it wraps exactly like a kart.

	Every framing dial is overridable per mount (Tune) so the world rig, SprayLab, can drive them from
	attributes; the defaults below are what the shop shows.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local KartShopConfig = require(ReplicatedStorage.Config.KartShopConfig)

local SprayPreview = {}

local VIEWPORT = "SprayViewport"

-- Every dial the can is framed by. `mount` takes overrides so a rig can drive them from outside
-- (SprayLab, the world stand that exists to tune these) -- the numbers below are what the shop uses.
export type Tune = {
	fov: number?,
	yawDeg: number?, -- where the lens sits relative to the can
	pitchDeg: number?,
	fill: number?,
	leanDeg: number?,
	restYawDeg: number?,
	spinDeg: number?, -- per second, while this is the picked paint
	bandHeight: number?,
	bandCentre: number?,
}

local DEFAULT = {
	fov = 26,
	yawDeg = 35.5,
	pitchDeg = 8,
	-- Share of the viewport's TIGHTER axis the can spans. Dial this, not the FOV: the FOV is the lens
	-- (how much the can foreshortens) and this is how far away it stands.
	--
	-- Measured on the real 341x197 slot, worst case across a full spin: 0.85 reaches 88% of the frame
	-- height, 0.95 reaches 99%, and 1.05 clips. The can is TALL and the slot is WIDE (1.73), so it can
	-- only ever fill the height — at 0.90 it spans 93% vertically and 44% across, and no fill will
	-- close that gap. Narrowing the slot is the only thing that would.
	--
	-- Past 1.0 the ends go outside the frame and the viewport cuts them. 1.15 is deliberately over that
	-- line — 0.90 read too small on the rail — but only just: with the band below it clears the cap and
	-- the base at every yaw of the spin.
	fill = 1.15,
	-- Tipped like the Spray prop in the lobby leans (measured off it at 30) with a touch more, so the
	-- tile and the world show the same object. Applied in world space (pre-multiplied), so the lean
	-- holds while the can spins under it.
	leanDeg = 35,
	restYawDeg = 24,
	spinDeg = 65,
	-- OUTLINE. A black copy of the can, grown a little and pushed away from the lens; what shows is the
	-- The slice of the icon the viewport takes. The tile's name plate covers its lower 28%, so this
	-- used to be measured off the plate and sat entirely above it; it is now a fixed band centred on
	-- the icon, which lets the can run behind the plate's top edge rather than stopping at it.
	bandHeight = 0.8,
	bandCentre = 0.5,
}

export type Dials = typeof(DEFAULT)

local function tuned(over: Tune?): Dials
	if not over then
		return DEFAULT
	end
	local out = table.clone(DEFAULT)
	for key, value in over :: any do
		if value ~= nil and out[key] ~= nil then
			out[key] = value
		end
	end
	return out
end

-- What each mounted viewport was framed with, so the spin can turn it the way it was built. Weak keys:
-- the rail destroys tiles freely and this must not be what keeps one alive.
local dials: { [ViewportFrame]: Dials } = setmetatable({}, { __mode = "k" }) :: any

local function pose(t: Dials, yaw: number): CFrame
	return CFrame.Angles(0, 0, math.rad(t.leanDeg)) * CFrame.Angles(0, yaw, 0)
end

-- Which way the lens is. The camera's own direction, and nothing else's now.
local function lens(t: Dials): Vector3
	return (CFrame.Angles(0, math.rad(t.yawDeg), 0) * CFrame.Angles(math.rad(t.pitchDeg), 0, 0)).LookVector
end

local OUTLINE_NAME = "_outline"
local CAN_NAME = "Can"
local CAN_TEMPLATE = "SprayCan"
local OUTLINE_TEMPLATE = "SprayOutlineMagic"

-- OUTLINE. Its own authored mesh (`SprayOutlineMagic`), a shell modelled around the can with its
-- normals flipped, so it stands at the CAN'S OWN pose and scale and what shows is the rim sticking
-- out past the can's silhouette. It replaced a grown, pushed-back copy of the can: that had to be
-- offset away from the lens to beat backface culling, which made the rim thicker on the far side than
-- the near one and coupled two dials that could not be tuned apart. Nothing here scales or offsets it
-- — the mesh is the outline, and its thickness is the artist's to change.
local cached: { [string]: Model } = {}
local function template(name: string): Model?
	local hit = cached[name]
	if hit and hit.Parent then
		return hit
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local found = templates and templates:FindFirstChild(name)
	if found and found:IsA("Model") then
		cached[name] = found
		return found
	end
	return nil
end

local function aspectOf(frame: GuiObject): number
	local size = frame.AbsoluteSize
	if size.X > 0 and size.Y > 0 then
		return size.X / size.Y
	end
	local ratio = frame:FindFirstChildOfClass("UIAspectRatioConstraint")
	return if ratio then ratio.AspectRatio else 1
end

function SprayPreview.mount(host: GuiObject, skinId: string, over: Tune?): ViewportFrame?
	local tmpl = template(CAN_TEMPLATE)
	if not tmpl then
		return nil
	end
	local old = host:FindFirstChild(VIEWPORT)
	if old then
		old:Destroy()
	end

	local t = tuned(over)
	local rest = math.rad(t.restYawDeg)
	local can = tmpl:Clone()
	can.Name = CAN_NAME
	KartShopConfig.dressSprayCan(can, skinId)
	can:PivotTo(pose(t, rest))

	local outline = template(OUTLINE_TEMPLATE)
	local shell = if outline then outline:Clone() else nil
	if shell then
		shell.Name = OUTLINE_NAME
		shell:PivotTo(pose(t, rest))
	end

	local vp = Instance.new("ViewportFrame")
	vp.Name = VIEWPORT
	vp.Size = UDim2.fromScale(1, t.bandHeight)
	vp.Position = UDim2.fromScale(0.5, t.bandCentre)
	vp.AnchorPoint = Vector2.new(0.5, 0.5)
	vp.BackgroundTransparency = 1
	-- Lit brighter than a scene would be: the can has to read as the wrap's colour on a small tile,
	-- and viewport shading was pulling the darker paints toward black.
	vp.Ambient = Color3.fromRGB(190, 190, 198)
	vp.LightColor = Color3.fromRGB(255, 252, 244)
	vp.LightDirection = Vector3.new(-0.6, -1, -0.5)
	vp.ZIndex = host.ZIndex + 1
	vp.Active = false

	local box, size = (shell or can):GetBoundingBox()
	local camera = Instance.new("Camera")
	camera.FieldOfView = t.fov
	-- Framed on the OUTLINE where there is one: it is the outer edge on screen, and fitting the can
	-- alone crops the rim off at exactly the angles it is widest.
	local span = math.max(size.X, size.Y, size.Z)
	-- FieldOfView is the VERTICAL angle, so a viewport narrower than it is tall shows LESS sideways
	-- than the maths above assumes and the can walks out of the sides. Frame against whichever half
	-- angle is actually tighter. On the garage's own tile (1.73 wide) that is still the vertical one,
	-- so this changes nothing there — it is what keeps a differently-shaped slot honest.
	--
	-- Measured off the VIEWPORT, not the host: it is only the clear band now, so the host's shape is
	-- no longer the shape the can is being fitted into.
	local function frame()
		local halfV = math.rad(t.fov) / 2
		local halfH = math.atan(math.tan(halfV) * math.max(0.01, aspectOf(vp)))
		local dist = (span / t.fill) / (2 * math.tan(math.min(halfV, halfH)))
		camera.CFrame = CFrame.lookAt(box.Position + lens(t) * dist, box.Position)
	end
	camera.Parent = vp
	vp.CurrentCamera = camera
	if shell then
		shell.Parent = vp
	end
	can.Parent = vp
	dials[vp] = t
	vp.Parent = host
	frame()
	-- Re-framed on resize, so a tile measured mid-open (the rail's tiles do change size while the
	-- garage animates in) does not leave the can standing at a distance computed for a box that has
	-- since changed shape.
	local resize = vp:GetPropertyChangedSignal("AbsoluteSize"):Connect(frame)
	vp.Destroying:Connect(function()
		resize:Disconnect()
	end)
	return vp
end

-- Only the PICKED paint turns, and only one is picked, so the whole rail shares a single connection.
local active: { vp: ViewportFrame, can: Model, shell: Model?, yaw: number, dials: Dials }? = nil
local conn: RBXScriptConnection? = nil

-- The outline is a separate model, so it has to be turned WITH the can — same pose, no offset.
local function turn(state: { can: Model, shell: Model?, yaw: number, dials: Dials })
	local at = pose(state.dials, state.yaw)
	state.can:PivotTo(at)
	local shell = state.shell
	if shell and shell.Parent then
		shell:PivotTo(at)
	end
end

local function stop()
	if conn then
		conn:Disconnect()
		conn = nil
	end
	if active and active.can.Parent then
		active.yaw = math.rad(active.dials.restYawDeg)
		turn(active)
	end
	active = nil
end

-- `host` is the tile icon a can was mounted on; a tile without one (kart / ability strips) no-ops.
function SprayPreview.setSpin(host: GuiObject, on: boolean)
	local vp = host:FindFirstChild(VIEWPORT) :: ViewportFrame?
	if not on then
		if active and active.vp == vp then
			stop()
		end
		return
	end
	if not vp or (active and active.vp == vp) then
		return
	end
	-- By NAME, not by class: the outline is a Model in here too, and FindFirstChildOfClass would
	-- happily spin that one and leave the can standing still.
	local can = vp:FindFirstChild(CAN_NAME) :: Model?
	if not can then
		return
	end
	stop()
	local t = dials[vp] or DEFAULT
	local state = {
		vp = vp,
		can = can,
		shell = vp:FindFirstChild(OUTLINE_NAME) :: Model?,
		yaw = math.rad(t.restYawDeg),
		dials = t,
	}
	active = state
	conn = RunService.RenderStepped:Connect(function(dt)
		-- Rebuilding the rail destroys the tile under us; the turn is what notices and lets go.
		if active ~= state or not (vp.Parent and can.Parent) then
			stop()
			return
		end
		state.yaw += math.rad(t.spinDeg) * dt
		turn(state)
	end)
end

return SprayPreview
