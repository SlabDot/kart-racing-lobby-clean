--!nonstrict
-- UI/Icons: curated icon registry. Map semantic names to Roblox asset IDs so
-- callers say `Icons.get("close")` instead of hunting for arbitrary IDs.
--
-- Icons.get("close")          -> "rbxasset://textures/..."
-- Icons.register("myCustom",  "rbxassetid://12345678")
-- Icons.alias("dismiss", "close")
--
-- Defaults bias toward Roblox-shipped engine textures (rbxasset://) so they
-- always load. Override by registering your own asset IDs from a UI kit pack.

local Icons = {}

-- Engine-shipped textures (always available, no AssetService roundtrip).
local DEFAULTS = {
	-- generic
	close         = "rbxasset://textures/ui/Controls/close.png",
	check         = "rbxasset://textures/ui/Controls/checkmark.png",
	chevronDown   = "rbxasset://textures/AnimationEditor/button_control_smalldown.png",
	chevronRight  = "rbxasset://textures/AnimationEditor/button_control_smallright.png",
	chevronLeft   = "rbxasset://textures/AnimationEditor/button_control_smallleft.png",
	chevronUp     = "rbxasset://textures/AnimationEditor/button_control_smallup.png",
	plus          = "rbxasset://textures/AnimationEditor/button_zoomin.png",
	minus         = "rbxasset://textures/AnimationEditor/button_zoomout.png",
	dot           = "rbxasset://textures/whiteCircle.png",
	circle        = "rbxasset://textures/loading/robloxTilt.png",
	-- search / nav
	search        = "rbxasset://textures/ui/SearchBar/Search.png",
	settings      = "rbxasset://textures/ui/Settings/Help/HelpIcon.png",
	home          = "rbxasset://textures/Cursors/KeyboardMouse/ArrowFarCursor.png",
	-- feedback
	info          = "rbxasset://textures/AvatarEditorImages/about.png",
	warning       = "rbxasset://textures/ui/ErrorIcon.png",
	error         = "rbxasset://textures/ui/ErrorIcon.png",
	success       = "rbxasset://textures/ui/Controls/checkmark.png",
	-- player / social
	person        = "rbxasset://textures/ui/PurchasePromptApp/users_dark.png",
	chat          = "rbxasset://textures/ui/Chat3/Bubble/chat-bubble.png",
	-- audio
	speaker       = "rbxasset://textures/ui/Settings/Help/HelpIcon.png",
	mute          = "rbxasset://textures/ui/Settings/Help/HelpIcon.png",
	-- progress
	star          = "rbxasset://textures/ui/PurchasePrompt/RobuxIcon.png",
	heart         = "rbxasset://textures/ui/Controls/checkmark.png",
	lock          = "rbxasset://textures/ui/PurchasePromptApp/lock.png",
	-- arrows
	arrowUp       = "rbxasset://textures/AnimationEditor/button_control_smallup.png",
	arrowDown     = "rbxasset://textures/AnimationEditor/button_control_smalldown.png",
	arrowLeft     = "rbxasset://textures/AnimationEditor/button_control_smallleft.png",
	arrowRight    = "rbxasset://textures/AnimationEditor/button_control_smallright.png",
}

local registry = {}
for k, v in pairs(DEFAULTS) do registry[k] = v end

local aliases = {}

function Icons.get(name: string): string
	name = aliases[name] or name
	return registry[name] or ""
end

function Icons.has(name: string): boolean
	name = aliases[name] or name
	return registry[name] ~= nil
end

function Icons.register(name: string, assetId: string)
	registry[name] = assetId
end

function Icons.registerSet(map)
	for k, v in pairs(map) do registry[k] = v end
end

function Icons.alias(alias: string, target: string)
	aliases[alias] = target
end

function Icons.names()
	local out = {}
	for k in pairs(registry) do table.insert(out, k) end
	table.sort(out)
	return out
end

return Icons
