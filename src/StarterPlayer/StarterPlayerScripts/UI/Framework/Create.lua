--[[
	Declarative Instance factory.

	    local e = require(...Create)
	    local frame = e("Frame", {
	        Size = UDim2.fromOffset(200, 80),
	        BackgroundColor3 = Theme.Colors.Panel,
	        Corner = UDim.new(0, 6),
	        Stroke = { Color = Color3.new(1,1,1), Thickness = 1 },
	        Padding = { PaddingLeft = UDim.new(0, 8) },
	        Layout = { Type = "UIListLayout", Padding = UDim.new(0, 4) },
	        Events = { MouseButton1Click = function() print("clicked") end },
	        Ref = function(inst) refs.myFrame = inst end,
	        Children = {
	            e("TextLabel", { Text = "Hello" }),
	        },
	    })

	Special prop keys (not assigned as instance properties):
	    Children, Layout, Padding, Corner, Stroke, Gradient,
	    AspectRatio, Events, Ref
--]]

local SPECIAL = {
	Children = true, Layout = true, Padding = true, Corner = true,
	Stroke = true, Gradient = true, AspectRatio = true,
	Events = true, Ref = true,
}

local function applySettings(inst, settings)
	if not settings then return end
	for k, v in pairs(settings) do
		inst[k] = v
	end
end

local function attach(className, settings, parent)
	local inst = Instance.new(className)
	applySettings(inst, settings)
	inst.Parent = parent
	return inst
end

local function e(className, props)
	local inst = Instance.new(className)
	props = props or {}

	for k, v in pairs(props) do
		if not SPECIAL[k] then
			inst[k] = v
		end
	end

	if props.Corner then
		attach("UICorner", { CornerRadius = props.Corner }, inst)
	end
	if props.Stroke then
		attach("UIStroke", props.Stroke, inst)
	end
	if props.Padding then
		attach("UIPadding", props.Padding, inst)
	end
	if props.Gradient then
		attach("UIGradient", props.Gradient, inst)
	end
	if props.AspectRatio then
		attach("UIAspectRatioConstraint", { AspectRatio = props.AspectRatio }, inst)
	end
	if props.Layout then
		local layoutClass = props.Layout.Type or "UIListLayout"
		local settings = {}
		for k, v in pairs(props.Layout) do
			if k ~= "Type" then settings[k] = v end
		end
		attach(layoutClass, settings, inst)
	end
	if props.Children then
		for _, child in ipairs(props.Children) do
			if typeof(child) == "Instance" then
				child.Parent = inst
			end
		end
	end
	if props.Events then
		for evName, fn in pairs(props.Events) do
			inst[evName]:Connect(fn)
		end
	end
	if props.Ref then
		props.Ref(inst)
	end

	return inst
end

return e
