--!nonstrict
-- UI: single-require facade for the entire UI kit.
--
-- Layout (flat .luau files grouped by role):
--   UI/init.luau           single entry point (this file)
--   UI/_common.luau        shared imports for component files
--   UI/Theme.luau          3-tier design tokens (primitive→semantic→component)
--   UI/Core.luau           Instance builders: Frame, Text, Button, Image, ...
--   UI/Layout.luau         List/Grid/Page/SafeArea helpers
--   UI/Scaler.luau         viewport-relative UIScale
--   UI/State.luau          Vide-style reactive primitive (callable source)
--   UI/Variant.luau        interactive-state machine helper (rest/hover/...)
--   UI/Focus.luau          focus stack + Tab cycling for keyboard/gamepad nav
--   UI/Icons.luau          curated Roblox-asset icon registry
--   UI/Surface/            overlay layers
--     Modal Drawer Toast Banner Tooltip Dialog ContextMenu Snackbar
--   UI/Controls/           form controls
--     Button Input Slider RangeSlider NumberInput Toggle Checkbox Radio
--     Select SegmentedControl ColorPicker
--   UI/Containers/         grouping & lists
--     Card Stack Accordion List Tabs
--   UI/Display/            presentation
--     Badge Chip Avatar Divider Spinner Skeleton ProgressBar
--     KeyHint Currency Stepper
--   UI/Game/               game-specific widgets
--     Hotbar Prompts Cursor Minimap
--
-- Usage:
--   local UI = require(Packages.UI)
--
--   UI.Theme.override({ palette = { brand = { [500] = Color3.fromRGB(255,180,0) } } })
--
--   -- Build any component:
--   local btn = UI.Button.new(parent, { text = "Buy", variant = "solid", tone = "brand" })
--   local card = UI.Card.new(parent, { title = "Settings" })
--   local toggle = UI.Toggle.new(card:body(), { value = true })
--
--   -- Reactive (optional):
--   local cash = UI.State.new(0)
--   cash:bind(label, "Text")
--
--   -- Push a modal w/ focus trap:
--   UI.Modal.push{ parent = playerGui, build = function(root) ... end }
--
--   -- Persistent overlays:
--   UI.mountOverlays(playerGui)         -- Toast + Banner + Snackbar
--
-- Sub-modules can still be required directly (Packages.UI.Controls.Button).

-- ---- foundations ---------------------------------------------------------
local Theme   = require(script.Theme)
local Core    = require(script.Core)
local Layout  = require(script.Layout)
local Scaler  = require(script.Scaler)
local State   = require(script.State)
local Variant = require(script.Variant)
local Focus   = require(script.Focus)
local Icons   = require(script.Icons)

-- ---- surface (overlays) --------------------------------------------------
local Modal       = require(script.Surface.Modal)
local Drawer      = require(script.Surface.Drawer)
local Toast       = require(script.Surface.Toast)
local Banner      = require(script.Surface.Banner)
local Tooltip     = require(script.Surface.Tooltip)
local Dialog      = require(script.Surface.Dialog)
local ContextMenu = require(script.Surface.ContextMenu)
local Snackbar    = require(script.Surface.Snackbar)

-- ---- controls (form) -----------------------------------------------------
local Button           = require(script.Controls.Button)
local Input            = require(script.Controls.Input)
local Slider           = require(script.Controls.Slider)
local RangeSlider      = require(script.Controls.RangeSlider)
local NumberInput      = require(script.Controls.NumberInput)
local Toggle           = require(script.Controls.Toggle)
local Checkbox         = require(script.Controls.Checkbox)
local Radio            = require(script.Controls.Radio)
local Select           = require(script.Controls.Select)
local SegmentedControl = require(script.Controls.SegmentedControl)
local ColorPicker      = require(script.Controls.ColorPicker)

-- ---- containers ----------------------------------------------------------
local Card      = require(script.Containers.Card)
local Stack     = require(script.Containers.Stack)
local Accordion = require(script.Containers.Accordion)
local List      = require(script.Containers.List)
local Tabs      = require(script.Containers.Tabs)

-- ---- display -------------------------------------------------------------
local Badge       = require(script.Display.Badge)
local Chip        = require(script.Display.Chip)
local Avatar      = require(script.Display.Avatar)
local Divider     = require(script.Display.Divider)
local Spinner     = require(script.Display.Spinner)
local Skeleton    = require(script.Display.Skeleton)
local ProgressBar = require(script.Display.ProgressBar)
local KeyHint     = require(script.Display.KeyHint)
local Currency    = require(script.Display.Currency)
local Stepper     = require(script.Display.Stepper)

-- ---- game-specific widgets -----------------------------------------------
local Hotbar  = require(script.Game.Hotbar)
local Prompts = require(script.Game.Prompts)
local Cursor  = require(script.Game.Cursor)
local Minimap = require(script.Game.Minimap)

local UI = {
	-- foundations
	Theme   = Theme,
	Core    = Core,
	Layout  = Layout,
	Scaler  = Scaler,
	State   = State,
	Variant = Variant,
	Focus   = Focus,
	Icons   = Icons,

	-- surface
	Modal       = Modal,
	Drawer      = Drawer,
	Toast       = Toast,
	Banner      = Banner,
	Tooltip     = Tooltip,
	Dialog      = Dialog,
	ContextMenu = ContextMenu,
	Snackbar    = Snackbar,

	-- controls
	Button           = Button,
	Input            = Input,
	Slider           = Slider,
	RangeSlider      = RangeSlider,
	NumberInput      = NumberInput,
	Toggle           = Toggle,
	Checkbox         = Checkbox,
	Radio            = Radio,
	Select           = Select,
	SegmentedControl = SegmentedControl,
	ColorPicker      = ColorPicker,

	-- containers
	Card      = Card,
	Stack     = Stack,
	Accordion = Accordion,
	List      = List,
	Tabs      = Tabs,

	-- display
	Badge       = Badge,
	Chip        = Chip,
	Avatar      = Avatar,
	Divider     = Divider,
	Spinner     = Spinner,
	Skeleton    = Skeleton,
	ProgressBar = ProgressBar,
	KeyHint     = KeyHint,
	Currency    = Currency,
	Stepper     = Stepper,

	-- game
	Hotbar  = Hotbar,
	Prompts = Prompts,
	Cursor  = Cursor,
	Minimap = Minimap,
}

-- Convenience boot: mount persistent overlays in one call. Idempotent.
function UI.mountOverlays(playerGui: Instance, opts)
	opts = opts or {}
	Toast.mount(playerGui, opts.toast or { anchor = "BottomRight", max = 5 })
	Banner.mount(playerGui)
	Snackbar.mount(playerGui)
	if opts.cursor then Cursor.mount(playerGui) end
	Focus.start()
end

return UI
