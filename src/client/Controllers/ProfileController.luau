--!strict
-- ProfileController -- client-side source of truth for the player's own profile.
--
-- The client is a *view* of server state, never an authority over it. This module
-- requests a projection, caches it, and re-renders on push. It never mutates
-- currency, capacity or progression, and it holds no business rules.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Types = require(Shared:WaitForChild("Types"))

export type Status = "connecting" | "loading" | "ready" | "error"

export type State = {
	Status: Status,
	Profile: Types.ProfileView?,
	Message: string?,
	Attempts: number,
}

local ProfileController = {}

local state: State = {
	Status = "connecting",
	Profile = nil,
	Message = nil,
	Attempts = 0,
}

local listeners: { (State) -> () } = {}
local getProfileRemote: RemoteFunction? = nil
local updatedRemote: RemoteEvent? = nil
local started = false

-- Retry budget for the initial load. The server may still be loading the profile
-- when the client finishes replicating.
local MAX_ATTEMPTS = 20
local RETRY_DELAY = 0.75

local function notify()
	local snapshot = {
		Status = state.Status,
		Profile = state.Profile,
		Message = state.Message,
		Attempts = state.Attempts,
	}
	for _, listener in ipairs(listeners) do
		local ok, err = pcall(listener, snapshot)
		if not ok then
			warn("[MLA][ProfileController] listener error: " .. tostring(err))
		end
	end
end

local function setState(status: Status, message: string?)
	state.Status = status
	state.Message = message
	notify()
end

function ProfileController.OnChanged(listener: (State) -> ())
	table.insert(listeners, listener)
	if state.Status ~= "connecting" then
		task.spawn(listener, state)
	end
end

function ProfileController.GetState(): State
	return state
end

-- Applies a server projection. The server is always right: a push replaces the
-- cached view wholesale rather than merging, so a removed field disappears here
-- too instead of lingering as stale local state.
local function applyProfile(view: any)
	if type(view) ~= "table" then
		return
	end
	state.Profile = view :: Types.ProfileView
	setState("ready", nil)
end

function ProfileController.Start()
	if started then
		return
	end
	started = true

	local folder = Net.getClientFolder(20)
	if folder == nil then
		setState("error", "Could not reach the server.")
		return
	end

	local getRemote = folder:WaitForChild("GetProfile", 10)
	local pushRemote = folder:WaitForChild("ProfileUpdated", 10)

	if getRemote == nil or pushRemote == nil then
		setState("error", "Server interface is incomplete.")
		return
	end

	getProfileRemote = getRemote :: RemoteFunction
	updatedRemote = pushRemote :: RemoteEvent

	updatedRemote.OnClientEvent:Connect(applyProfile)

	setState("loading", "Opening your Blessed Land…")

	-- Announce readiness so the server can push even if it finished loading while
	-- our handlers were still connecting.
	local readyRemote = folder:FindFirstChild("ClientReady")
	if readyRemote ~= nil and readyRemote:IsA("RemoteEvent") then
		readyRemote:FireServer()
	end

	task.spawn(function()
		for attempt = 1, MAX_ATTEMPTS do
			state.Attempts = attempt
			local remote = getProfileRemote
			if remote == nil then
				break
			end

			local ok, result = pcall(function()
				return remote:InvokeServer()
			end)

			if ok and type(result) == "table" and result.ok == true and type(result.data) == "table" then
				applyProfile(result.data)
				return
			end

			if ok and type(result) == "table" and result.code == "RateLimited" then
				setState("error", "Too many requests. Please wait a moment.")
				return
			end

			if attempt < MAX_ATTEMPTS then
				task.wait(RETRY_DELAY)
			end
		end

		if state.Status ~= "ready" then
			setState("error", "Your profile is taking longer than expected. Please rejoin.")
		end
	end)
end

-- Manual refresh, used by the debug surface or a reconnect flow.
function ProfileController.Refresh()
	if getProfileRemote == nil then
		return
	end
	task.spawn(function()
		local ok, result = pcall(function()
			return (getProfileRemote :: RemoteFunction):InvokeServer()
		end)
		if ok and type(result) == "table" and result.ok == true then
			applyProfile(result.data)
		end
	end)
end

return ProfileController
