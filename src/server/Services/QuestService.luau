--!strict
-- QuestService -- quest state transitions.
--
-- Quests are data-only in this phase: no quest catalogue exists yet, so this
-- service owns the *state machine* (start -> progress -> complete) and the
-- invariants around it. The catalogue arrives with gameplay; adding a quest
-- definition must not require touching this module.
--
-- Completion is server-decided. A client may report "I did the thing", but only a
-- server service calls `AddProgress` after validating that claim.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Types = require(Shared:WaitForChild("Types"))
local Utilities = require(Shared:WaitForChild("Utilities"))

local Infrastructure = script.Parent.Parent:WaitForChild("Infrastructure")
local Validation = require(Infrastructure:WaitForChild("Validation"))

local QuestService = {}
QuestService.Name = "QuestService"
QuestService.Dependencies = {}

function QuestService.Init(_registry: any) end

local function requireId(questId: any): string?
	return Validation.sanitizeId(questId)
end

function QuestService.IsActive(profile: Types.Profile, questId: string): boolean
	return profile.Quests.Active[questId] ~= nil
end

function QuestService.IsCompleted(profile: Types.Profile, questId: string): boolean
	return profile.Quests.Completed[questId] ~= nil
end

-- Starts a quest. Starting an already-active quest is a no-op (idempotent), and a
-- completed quest cannot be restarted: that would allow reward duplication.
function QuestService.Start(profile: Types.Profile, questId: any): (boolean, string?)
	local id = requireId(questId)
	if id == nil then
		return false, Validation.Codes.InvalidPayload
	end
	if QuestService.IsCompleted(profile, id) then
		return false, Validation.Codes.InvalidPayload
	end
	if QuestService.IsActive(profile, id) then
		return true, nil
	end

	profile.Quests.Active[id] = {
		Id = id,
		Progress = 0,
		StartedAt = os.time(),
	}
	return true, nil
end

-- Advances a quest. Returns (ok, completedNow, code).
function QuestService.AddProgress(
	profile: Types.Profile,
	questId: any,
	amount: number,
	target: number
): (boolean, boolean, string?)
	local id = requireId(questId)
	if id == nil then
		return false, false, Validation.Codes.InvalidPayload
	end
	if not Validation.isPositiveInteger(amount) or not Validation.isPositiveInteger(target) then
		return false, false, Validation.Codes.InvalidPayload
	end

	local quest = profile.Quests.Active[id]
	if quest == nil then
		return false, false, Validation.Codes.NotFound
	end

	quest.Progress = math.min(target, quest.Progress + amount)

	if quest.Progress >= target then
		profile.Quests.Active[id] = nil
		profile.Quests.Completed[id] = os.time()
		return true, true, nil
	end

	return true, false, nil
end

-- Abandons an active quest. Progress is discarded; the time is not refunded.
function QuestService.Abandon(profile: Types.Profile, questId: any): boolean
	local id = requireId(questId)
	if id == nil then
		return false
	end
	if profile.Quests.Active[id] == nil then
		return false
	end
	profile.Quests.Active[id] = nil
	return true
end

function QuestService.GetSummary(profile: Types.Profile)
	local activeIds = Utilities.sortedKeys(profile.Quests.Active)
	local completed = 0
	for _ in pairs(profile.Quests.Completed) do
		completed += 1
	end
	return {
		ActiveCount = #activeIds,
		ActiveIds = activeIds,
		CompletedCount = completed,
	}
end

return QuestService
