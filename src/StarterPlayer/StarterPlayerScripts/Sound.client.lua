-- Sound.client: wires game RemoteEvents to SoundManager.
-- UI sounds (buy, sell, etc.) live in Shop.lua / DragController / Client.client.

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Scripts      = ReplicatedStorage:WaitForChild("Scripts")
local Remotes      = require(Scripts:WaitForChild("Remotes"))
local SoundManager = require(Scripts:WaitForChild("SoundManager"))

-- ── Phase → music track ───────────────────────────────────────────────────────
-- Add an entry here to map a new phase string to a music track.
local PHASE_MUSIC = {
    planning   = "planning",
    combat     = "combat",
    carousel   = "carousel",
}

local selfSlot   = nil
local lastPhase  = nil
local prevStreak = 0

SoundManager.playMusic("planning")

-- ── Slot ──────────────────────────────────────────────────────────────────────
Remotes.Get("SlotAssigned").OnClientEvent:Connect(function(p)
    selfSlot = p.index
end)

-- ── Phase transitions → music + streak pings ──────────────────────────────────
Remotes.Get("StateChanged").OnClientEvent:Connect(function(state)
    local phase = state.phase
    if phase and phase ~= lastPhase then
        lastPhase = phase
        local track = PHASE_MUSIC[phase]
        if track then SoundManager.playMusic(track) end
    end

    local streak = state.streak
    if streak then
        local absNow  = math.abs(streak)
        local absPrev = math.abs(prevStreak)
        if absNow >= 2 and absNow > absPrev then
            SoundManager.play("streak")
        end
        prevStreak = streak
    end
end)

-- ── Round start ───────────────────────────────────────────────────────────────
Remotes.Get("RoundIntro").OnClientEvent:Connect(function()
    SoundManager.play("roundstart")
end)

-- ── Combat result ─────────────────────────────────────────────────────────────
Remotes.Get("CombatResultFX").OnClientEvent:Connect(function(p)
    if p then SoundManager.play(p.won and "win" or "loss") end
end)

-- ── Move rejected ─────────────────────────────────────────────────────────────
Remotes.Get("MoveRejected").OnClientEvent:Connect(function()
    SoundManager.play("error")
end)

-- ── Offer screens (open phase only) ──────────────────────────────────────────
Remotes.Get("AugmentOffer").OnClientEvent:Connect(function(p)
    if p and p.phase == "open" then SoundManager.play("augment") end
end)

Remotes.Get("CarouselOffer").OnClientEvent:Connect(function(p)
    if p and p.phase == "open" then SoundManager.play("carousel") end
end)

-- AnvilOffer reuses the augment sting (same "pick a power" feel)
Remotes.Get("AnvilOffer").OnClientEvent:Connect(function(p)
    if p and p.phase == "open" then SoundManager.play("augment") end
end)

-- ── Boon awakening ────────────────────────────────────────────────────────────
Remotes.Get("BoonAwakened").OnClientEvent:Connect(function()
    SoundManager.play("boon")
end)

-- ── God / trait offer reveals ─────────────────────────────────────────────────
for _, name in ipairs({
    "SpaceGodOffer", "PatronOffer",
    "GunGoddessOffer", "ArbiterOffer", "NovaStrikerOffer",
}) do
    Remotes.Get(name).OnClientEvent:Connect(function(p)
        if p and p.phase == "open" then SoundManager.play("boon") end
    end)
end

-- ── Altar music ───────────────────────────────────────────────────────────────
Remotes.Get("SpaceGodTeleportIn").OnClientEvent:Connect(function()
    SoundManager.playMusic("spacegod")
end)

Remotes.Get("SpaceGodTeleportOut").OnClientEvent:Connect(function()
    SoundManager.playMusic("planning")
end)

-- ── Match ended ───────────────────────────────────────────────────────────────
Remotes.Get("MatchEnded").OnClientEvent:Connect(function(p)
    if not p then return end
    local won = selfSlot ~= nil and p.winnerSlot == selfSlot
    -- Quick fade so the sting isn't buried under music.
    SoundManager.stopMusic(0.6)
    task.delay(0.5, function()
        SoundManager.play(won and "matchwin" or "matchloss")
    end)
end)
