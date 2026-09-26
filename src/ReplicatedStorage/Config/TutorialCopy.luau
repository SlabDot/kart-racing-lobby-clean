--!strict
--@title: TutorialCopy
--[[@description:
	Every word the tutorial says to the player, in one place so the copy can be rewritten without
	touching the beats that fire it. TutorialConfig reads from here; nothing else should hold a string
	a first-timer can read.

	Three rules, all from docs/tutorial-design.md:
	  - NEVER NAME A KEY. The key cap is drawn per device and is not always a key at all (on touch it
	    is a pointer on the control itself), so "press E" is wrong on two devices out of three.
	  - A CUE READS ON FROM THAT CAP: "[W] to drive forward". Write the fragment, not the sentence.
	  - SHORT. This is a strip at the bottom of a screen being driven at.
	No em dashes (docs/notifications.md).
]]

local TutorialCopy = {}

-- Keyed by ABILITY, not by lesson number, so reordering the ladder never moves the words off the
-- thing they describe. A lesson names its ability once: a first-timer does not yet know that the card
-- and the key are one instruction.
TutorialCopy.Lessons = {
	NitroBoost = "Use NITRO for a burst of speed!",
	Shield = "Use your SHIELD to block it!",
	TNTDrop = "Throw your BOMB at them!",
}

-- Keyed by cue id. These are fragments: each one is drawn after the device's own key cap.
TutorialCopy.Cues = {
	launch = "to drive forward",
	launchGo = "to drive forward",
	stopped = "to drive forward",
}

-- Shown on its own, so this one IS a sentence.
TutorialCopy.Objective = "Most laps when the timer ends wins!"
TutorialCopy.ObjectiveSeconds = 6

-- Said the moment drift is handed over (TutorialConfig.DriftFromLapShare). Never shown on touch.
TutorialCopy.DriftUnlock = "DRIFT UNLOCKED! Hold it to slide the corners."
TutorialCopy.DriftUnlockSeconds = 5

return TutorialCopy
