--!strict
--@title: DriftTune
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	The drift block as live, tunable fields: one ladder of candidate values per stat, and the reader
	the sim calls instead of stats.Drift*.

	STUDIO ONLY. In a real server `num` hands back the config value and never touches an attribute,
	so a stray Kart_Drift* on workspace can't move anyone's handling. The admin panel's Drift section
	is the writer (AdminPageDrift); this file owns the ladders so the panel and the sim can't drift
	apart on what a field is called or what it may be set to.
]]

local RunService = game:GetService("RunService")

local LiveAttr = require(script.Parent.Parent.Util.LiveAttr)

local DriftTune = {}

-- `key` is the Stats field the ladder overrides, or "" for a switch that only ever lived as an
-- attribute. `deg` ladders are authored in radians and shown in degrees.
export type Field = {
	key: string,
	attr: string,
	label: string,
	values: { number },
	deg: boolean?,
	bool: boolean?,
}

local function rads(...: number): { number }
	local out = {}
	for _, d in { ... } do
		table.insert(out, math.rad(d))
	end
	return out
end

local FIELDS: { Field } = {
	{ key = "DriftYawMultiplier", attr = "Kart_DriftYawMul", label = "Yaw", values = { 0.8, 1.0, 1.2, 1.5, 1.85, 2.2, 2.6, 3.0 } },
	{ key = "DriftMaxSlipAngle", attr = "Kart_DriftSlipMax", label = "Slip", values = rads(10, 15, 20, 25, 30, 35, 45, 60), deg = true },
	{ key = "DriftMinSpeed", attr = "Kart_DriftMinSpeed", label = "Entry", values = { 2, 4, 8, 15, 25 } },
	{ key = "DriftReleaseTau", attr = "Kart_DriftReleaseTau", label = "Grip", values = { 0.03, 0.05, 0.07, 0.12, 0.2 } },
	{ key = "DriftExitTau", attr = "Kart_DriftExitTau", label = "Exit tau", values = { 0.06, 0.12, 0.2, 0.3 } },
	-- The one field players already own (Settings > Drift Exit), so it keeps that attribute rather
	-- than growing a second one the slider would not write.
	{ key = "DriftExitAlignBias", attr = "Kart_DriftExitBias", label = "Exit bias", values = { 0, 0.25, 0.5, 0.75, 1 } },
	{ key = "DriftExitAlignTime", attr = "Kart_DriftExitTime", label = "Exit time", values = { 0.1, 0.2, 0.35, 0.5 } },
	{ key = "DriftSteerInwardMul", attr = "Kart_DriftInward", label = "Inward", values = { 0.6, 0.8, 1.0, 1.25, 1.5, 1.8, 2.2 } },
	{ key = "DriftSteerNeutralMul", attr = "Kart_DriftNeutral", label = "Neutral", values = { 0, 0.2, 0.4, 0.55, 0.65, 0.8, 1.0 } },
	{ key = "DriftSteerOutwardMul", attr = "Kart_DriftOutward", label = "Outward", values = { 0, 0.15, 0.3, 0.5 } },
	{ key = "DriftAccelMult", attr = "Kart_DriftAccel", label = "Accel", values = { 1.0, 1.15, 1.25, 1.5, 1.8 } },
	{ key = "DriftTopSpeedBonus", attr = "Kart_DriftTopBonus", label = "Top +", values = { 0, 6, 12, 20, 30 } },
	{ key = "DriftTopSpeedBonusPerTier", attr = "Kart_DriftTopTier", label = "Top +/tier", values = { 0, 2, 4, 8 } },
	{ key = "DriftChargeRate", attr = "Kart_DriftChargeRate", label = "Charge/s", values = { 60, 100, 150, 220 } },
	{ key = "DriftChargeNeutralScale", attr = "Kart_DriftChargeNeutral", label = "Straight charge", values = { 0, 0.15, 0.3, 0.5, 0.75, 0.9, 1 } },
	{ key = "DriftTier1Charge", attr = "Kart_DriftTier1", label = "Tier 1", values = { 55, 90, 130, 180 } },
	{ key = "DriftTier2Charge", attr = "Kart_DriftTier2", label = "Tier 2", values = { 120, 200, 300, 420 } },
	{ key = "DriftTier3Charge", attr = "Kart_DriftTier3", label = "Tier 3", values = { 300, 420, 600, 900 } },
	{ key = "DriftTier4Charge", attr = "Kart_DriftTier4", label = "Tier 4", values = { 550, 700, 900, 1300 } },
	{ key = "DriftReleaseBoost1Magnitude", attr = "Kart_DriftBoost1Mag", label = "T1 boost", values = { 0, 10, 16, 18, 22, 30 } },
	{ key = "DriftReleaseBoost1Duration", attr = "Kart_DriftBoost1Dur", label = "T1 time", values = { 0.5, 0.7, 1.0, 1.5, 2.2 } },
	{ key = "DriftReleaseBoost2Magnitude", attr = "Kart_DriftBoost2Mag", label = "T2 boost", values = { 0, 18, 28, 32, 36, 46 } },
	{ key = "DriftReleaseBoost2Duration", attr = "Kart_DriftBoost2Dur", label = "T2 time", values = { 0.7, 1.0, 1.4, 2.0, 2.8 } },
	{ key = "DriftReleaseBoost3Magnitude", attr = "Kart_DriftBoost3Mag", label = "T3 boost", values = { 0, 28, 40, 46, 50, 62 } },
	{ key = "DriftReleaseBoost3Duration", attr = "Kart_DriftBoost3Dur", label = "T3 time", values = { 0.9, 1.4, 2.0, 2.8, 3.8 } },
	{ key = "DriftReleaseBoost4Magnitude", attr = "Kart_DriftBoost4Mag", label = "T4 boost", values = { 0, 40, 55, 63, 68, 85 } },
	{ key = "DriftReleaseBoost4Duration", attr = "Kart_DriftBoost4Dur", label = "T4 time", values = { 1.2, 1.8, 2.6, 3.5, 5.0 } },
	{ key = "DriftReleaseBoostAttack", attr = "Kart_DriftBoostAttack", label = "Boost ease", values = { 0, 0.15, 0.25, 0.45, 0.8 } },
	{ key = "DriftReleaseAccelBlend", attr = "Kart_DriftBoostPush", label = "Release push", values = { 0, 0.35, 0.65, 0.85, 1 } },
	{ key = "DriftChainWindow", attr = "Kart_DriftChainWin", label = "Chain window", values = { 0, 2, 4, 6, 9 } },
	{ key = "DriftChainBonusPerLink", attr = "Kart_DriftChainMag", label = "Chain +/link", values = { 0, 3, 5, 9, 14 } },
	{ key = "DriftChainMaxLinks", attr = "Kart_DriftChainMax", label = "Chain links", values = { 0, 2, 3, 5 } },
	{ key = "DriftChainMinTier", attr = "Kart_DriftChainMinTier", label = "Chain min tier", values = { 1, 2, 3 } },
	{ key = "DriftBoostMaxHold", attr = "Kart_DriftHoldMax", label = "Max hold", values = { 2, 3.5, 5, 8, 999 } },
	{ key = "DriftFlipSteerThreshold", attr = "Kart_DriftFlipSteer", label = "Flip steer", values = { 0.2, 0.4, 0.55, 0.8, 1 } },
	{ key = "DriftFlipHoldTime", attr = "Kart_DriftFlipHold", label = "Flip hold", values = { 0, 0.05, 0.1, 0.2, 0.4 } },
	{ key = "DriftFlipEaseTime", attr = "Kart_DriftFlipEase", label = "Flip ease", values = { 0, 0.06, 0.12, 0.2, 0.3 } },
	{ key = "", attr = "Kart_DriftFlip", label = "Mid-drift flip", values = { 0, 1 }, bool = true },
	-- Reverse pivot: the same slide, driven backwards, so it tunes here rather than in a block of
	-- its own an admin would have to know to look for.
	{ key = "ReversePivotExitAccel", attr = "Kart_RevPivotAccel", label = "Pivot out", values = { 120, 250, 400, 700 } },
	{ key = "ReversePivotExitTime", attr = "Kart_RevPivotTime", label = "Pivot window", values = { 0.3, 0.8, 1.5 } },
	{ key = "ReverseTopSpeed", attr = "Kart_RevTopSpeed", label = "Reverse top", values = { 65, 80, 100, 130 } },
}

DriftTune.FIELDS = FIELDS

local LIVE = RunService:IsStudio()

local ATTR: { [string]: string } = {}
for _, field in FIELDS do
	if field.key ~= "" then
		ATTR[field.key] = field.attr
	end
end

function DriftTune.num(stats: any, key: string): number
	local base = stats[key] :: number
	local attr = if LIVE then ATTR[key] else nil
	return if attr then LiveAttr.num(attr, base) else base
end

function DriftTune.enabled(): boolean
	return LIVE
end

return DriftTune
