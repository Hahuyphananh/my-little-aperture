--!strict
-- My Little Aperture -- client entry point.
--
-- Ordered startup on purpose: the UI must be able to show a loading state before
-- the profile request goes out, otherwise a slow load looks like a frozen game.

local Controllers = script.Parent:WaitForChild("Controllers")

local UIController = require(Controllers:WaitForChild("UIController"))
local ProfileController = require(Controllers:WaitForChild("ProfileController"))

local started = false

local function boot()
	if started then
		return
	end
	started = true

	local ok, err = pcall(UIController.Start)
	if not ok then
		warn("[MLA][Client] UI failed to start: " .. tostring(err))
	end

	local profileOk, profileErr = pcall(ProfileController.Start)
	if not profileOk then
		warn("[MLA][Client] profile controller failed to start: " .. tostring(profileErr))
	end
end

boot()
