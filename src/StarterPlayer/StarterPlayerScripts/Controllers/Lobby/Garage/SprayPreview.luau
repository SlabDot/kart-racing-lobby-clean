--!nonstrict
--@title: SprayPreview
--[[@description:
	The spray can a wrap is sold in: a ViewportFrame of Assets.Templates.SprayCan wrapped by
	KartShopConfig.applySkin, so a paint tile shows the wrap's texture and finish rather than a
	flat colour swatch. The can's parts carry PaintRole attributes, so it wraps exactly like a kart.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local KartShopConfig = require(ReplicatedStorage.Config.KartShopConfig)

local SprayPreview = {}

local VIEWPORT = "SprayViewport"
local FOV = 26
local YAW = 0.62
local PITCH = 0.14
local FILL = 0.72 -- share of the viewport the can spans; the lean needs the headroom
-- Tipped like the Spray prop in the lobby leans (measured off it at 30) with a touch more, so the
-- tile and the world show the same object. Applied in world space (pre-multiplied), so the lean
-- holds while the can spins under it.
local LEAN = CFrame.Angles(0, 0, math.rad(35))
local REST_YAW = math.rad(24)
local SPIN = math.rad(65) -- per second, while this is the picked paint

local function pose(yaw: number): CFrame
	return LEAN * CFrame.Angles(0, yaw, 0)
end

local cached: Model? = nil
local function template(): Model?
	if cached and cached.Parent then
		return cached
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	cached = templates and templates:FindFirstChild("SprayCan") :: Model?
	return cached
end

function SprayPreview.mount(host: GuiObject, skinId: string): ViewportFrame?
	local tmpl = template()
	if not tmpl then
		return nil
	end
	local old = host:FindFirstChild(VIEWPORT)
	if old then
		old:Destroy()
	end

	local can = tmpl:Clone()
	KartShopConfig.applySkin(can, skinId)
	can:PivotTo(pose(REST_YAW))

	local vp = Instance.new("ViewportFrame")
	vp.Name = VIEWPORT
	vp.Size = UDim2.fromScale(1, 1)
	vp.BackgroundTransparency = 1
	-- Lit brighter than a scene would be: the can has to read as the wrap's colour on a small tile,
	-- and viewport shading was pulling the darker paints toward black.
	vp.Ambient = Color3.fromRGB(190, 190, 198)
	vp.LightColor = Color3.fromRGB(255, 252, 244)
	vp.LightDirection = Vector3.new(-0.6, -1, -0.5)
	vp.ZIndex = host.ZIndex + 1
	vp.Active = false

	local box, size = can:GetBoundingBox()
	local camera = Instance.new("Camera")
	camera.FieldOfView = FOV
	local span = math.max(size.X, size.Y, size.Z)
	local dist = (span / FILL) / (2 * math.tan(math.rad(FOV) / 2))
	local dir = (CFrame.Angles(0, YAW, 0) * CFrame.Angles(PITCH, 0, 0)).LookVector
	camera.CFrame = CFrame.lookAt(box.Position + dir * dist, box.Position)
	camera.Parent = vp
	vp.CurrentCamera = camera

	can.Parent = vp
	vp.Parent = host
	return vp
end

-- Only the PICKED paint turns, and only one is picked, so the whole rail shares a single connection.
local active: { vp: ViewportFrame, can: Model, yaw: number }? = nil
local conn: RBXScriptConnection? = nil

local function stop()
	if conn then
		conn:Disconnect()
		conn = nil
	end
	if active and active.can.Parent then
		active.can:PivotTo(pose(REST_YAW))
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
	local can = vp:FindFirstChildOfClass("Model")
	if not can then
		return
	end
	stop()
	local state = { vp = vp, can = can, yaw = REST_YAW }
	active = state
	conn = RunService.RenderStepped:Connect(function(dt)
		-- Rebuilding the rail destroys the tile under us; the turn is what notices and lets go.
		if active ~= state or not (vp.Parent and can.Parent) then
			stop()
			return
		end
		state.yaw += SPIN * dt
		can:PivotTo(pose(state.yaw))
	end)
end

return SprayPreview
