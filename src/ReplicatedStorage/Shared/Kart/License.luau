--!strict
--@title: License
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Proprietary license notice embedded as a ModuleScript so it ships inside the
	Roblox place (the plain LICENSE files live only in the repo and don't sync in).
	A notice, not an enforcement mechanism. Removing or altering it to conceal
	unauthorized use is itself a violation (US: 17 U.S.C. § 1202). No side effects.
]]

local License = {
	holder = "Catalinz9",
	contact = "github.com/SlabDot",
	year = 2026,
	updated = "2026-06-03",
	type = "Proprietary — All Rights Reserved",
	notice = table.concat({
		"Copyright (c) 2026 Catalinz9 (github.com/SlabDot). All Rights Reserved.",
		"",
		"PROPRIETARY — NO LICENSE GRANTED.",
		"",
		"This kart system (simulation, controllers, camera, input, effects, config,",
		"and all related source) is the proprietary property of the copyright holder.",
		"No permission is granted to use, copy, modify, distribute, or incorporate it",
		"into any game, place, experience, or product WITHOUT the prior, explicit,",
		"WRITTEN permission of the holder.",
		"",
		"Any grant given is, unless stated otherwise, non-transferable, revocable, and",
		"limited to the single project it was granted for. You may not remove, alter,",
		"or obscure this notice or the --@copyright headers in the source files.",
		"",
		"See the LICENSE file in the repository root for full terms.",
		"To request permission, contact: github.com/SlabDot",
	}, "\n"),
}

return table.freeze(License)
