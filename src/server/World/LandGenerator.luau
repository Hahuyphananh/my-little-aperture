--!strict
-- LandGenerator -- rolls and persists a player's starting Blessed Land.
--
-- Deterministic by construction: the roll is seeded from the UserId, so a land
-- regenerated from an un-generated record reproduces exactly what the player
-- already saw. Generation is idempotent for the same reason -- `Generate`
-- refuses a profile that already owns regions.
--
-- Produces *data only* (grade, elemental composition, regions, resource points).
-- Turning that into Instances is BlessedLandBuilder's job, so the roll can be
-- reasoned about without a running world.
--
-- Capacity discipline: the land may never reserve more than its rank allows.
-- The region budget is computed up front, resource points are costed in, and
-- the whole plan is validated BEFORE anything is written to the profile, so a
-- failure leaves the record untouched rather than half-formed.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")

local Constants = require(Shared:WaitForChild("Constants"))
local Types = require(Shared:WaitForChild("Types"))

local Services = script.Parent.Parent:WaitForChild("Services")
local ApertureService = require(Services:WaitForChild("ApertureService"))
local ResourceService = require(Services:WaitForChild("ResourceService"))

local LandGenerator = {}

-- Rules, not tunables: these define what a land *is*, so they live next to the
-- code enforcing them (same convention as ResourceService.CAPACITY_PER_POINT).
local GRADE_ROLLS: { { Grade: Types.BlessedLandGrade, Weight: number } } = {
	{ Grade = "Mortal", Weight = 55 },
	{ Grade = "Earth", Weight = 27 },
	{ Grade = "Heaven", Weight = 12 },
	{ Grade = "Mystic", Weight = 5 },
	{ Grade = "Immortal", Weight = 1 },
}

local REGION_COUNT_BY_GRADE: { [string]: number } = {
	Mortal = 1,
	Earth = 2,
	Heaven = 3,
	Mystic = 4,
	Immortal = 5,
}

local TERRAIN_BY_ELEMENT: { [string]: string } = {
	Fire = "Volcanic",
	Water = "Tidal",
	Earth = "Rocky",
	Wind = "Windswept",
	Wood = "Verdant",
	Metal = "Metallic",
	Lightning = "Storm",
	Light = "Radiant",
	Dark = "Umbral",
}

local REGION_NOUNS = { "Basin", "Terrace", "Hollow", "Ridge", "Vale" }

local RESOURCE_CAPACITY = 50
local POINTS_PER_REGION = 1

-- A formed land starts about half full. Reserving everything would leave no room
-- for the population and creatures later phases add, and would show 100%% used on
-- a brand new land.
local REGION_CAPACITY_SHARE = 0.5

-- Chance a land is single-element rather than a two-element blend.
local SINGLE_ELEMENT_CHANCE = 0.33

-- ---------------------------------------------------------------------------
-- Rolling
-- ---------------------------------------------------------------------------

local function rngFor(userId: number): Random
	-- Any stable odd multiplier works; the point is that it never changes, or
	-- existing lands would no longer be reproducible.
	return Random.new(userId * 7919 + 104729)
end

local function rollGrade(rng: Random): Types.BlessedLandGrade
	local total = 0
	for _, entry in ipairs(GRADE_ROLLS) do
		total += entry.Weight
	end

	local roll = rng:NextNumber(0, total)
	local cumulative = 0
	for _, entry in ipairs(GRADE_ROLLS) do
		cumulative += entry.Weight
		if roll <= cumulative then
			return entry.Grade
		end
	end
	return GRADE_ROLLS[#GRADE_ROLLS].Grade
end

local function rollElements(rng: Random): Types.ElementalComposition
	local pool = {}
	for index, element in ipairs(Constants.Elements) do
		pool[index] = element
	end

	local primaryIndex = rng:NextInteger(1, #pool)
	local primary = pool[primaryIndex]
	table.remove(pool, primaryIndex)

	if rng:NextNumber() < SINGLE_ELEMENT_CHANCE then
		return { [primary] = 1 }
	end

	local secondary = pool[rng:NextInteger(1, #pool)]
	return { [primary] = 0.65, [secondary] = 0.35 }
end

-- The element a land is named and coloured by: the heaviest weight.
local function primaryElement(composition: Types.ElementalComposition): string
	local best = "Earth"
	local bestWeight = -1
	for element, weight in pairs(composition) do
		if weight > bestWeight then
			best = element
			bestWeight = weight
		end
	end
	return best
end

-- ---------------------------------------------------------------------------
-- Generation
-- ----------------------------------------------------------------------------- Plans region capacities so the land stays well inside its capacity: the
-- regions plus one resource point each must fit, and every region needs at
-- least one unit. Returns the region count and total region budget, or nil when
-- the land is too small to form at all.
local function planCapacity(rank: string, grade: Types.BlessedLandGrade): (number?, number?)
	local capacity = Constants.CapacityFor(rank, grade)
	local pointCost = ResourceService.CAPACITY_PER_POINT

	local regionCount = REGION_COUNT_BY_GRADE[grade] or 1
	local budget = math.floor(capacity * REGION_CAPACITY_SHARE)

	-- A high grade on a low rank cannot always afford its full region count:
	-- shed regions until the land can actually hold what it forms.
	while regionCount > 1 and (budget < regionCount or budget + regionCount * pointCost > capacity) do
		regionCount -= 1
	end

	if budget < regionCount or budget + regionCount * pointCost > capacity then
		return nil, nil
	end

	return regionCount, budget
end

-- Forms the land if it has not been formed yet. Returns (ok, reason).
-- On failure the profile is left exactly as it was: every mutation happens after
-- the plan has been validated.
function LandGenerator.Generate(profile: Types.Profile): (boolean, string?)
	if ApertureService.IsGenerated(profile) then
		return false, "already generated"
	end

	local rng = rngFor(profile.Player.UserId)
	local grade = rollGrade(rng)
	local composition = rollElements(rng)

	local regionCount, budget = planCapacity(profile.Aperture.Rank, grade)
	if regionCount == nil or budget == nil then
		return false, "capacity too small to form a land"
	end

	-- Grade first: capacity derives from it, and SetGrade resyncs the ceiling.
	if not ApertureService.SetGrade(profile, grade) then
		return false, "grade rejected"
	end

	profile.Aperture.ElementalComposition = composition

	local theme = TERRAIN_BY_ELEMENT[primaryElement(composition)] or "Neutral"
	local perRegion = math.floor(budget / regionCount)
	local remainder = budget - perRegion * regionCount

	local regions: { Types.Region } = {}
	for index = 1, regionCount do
		table.insert(regions, {
			Id = string.format("rg_%d_%d", profile.Player.UserId, index),
			Name = string.format("%s %s", theme, REGION_NOUNS[index] or "Reach"),
			-- Remainder goes to the first region so the sum is exact.
			Capacity = perRegion + (if index == 1 then remainder else 0),
			TerrainTheme = theme,
		})
	end

	-- Reserve before committing: a partial reserve is rolled back, a partial
	-- region list is not.
	local reserved = 0
	for _, region in ipairs(regions) do
		local ok, code = ApertureService.Reserve(profile, region.Capacity)
		if not ok then
			ApertureService.Release(profile, reserved)
			return false, code or "capacity exceeded"
		end
		reserved += region.Capacity
	end

	for _, region in ipairs(regions) do
		table.insert(profile.Aperture.Regions, region)
	end

	-- One resource point per region. AddPoint reserves its own cost, which the
	-- plan already accounted for, so this cannot overshoot.
	local resourceId = string.lower(primaryElement(composition)) .. "_essence"
	for _, region in ipairs(regions) do
		for _ = 1, POINTS_PER_REGION do
			ResourceService.AddPoint(profile, region.Id, resourceId, RESOURCE_CAPACITY)
		end
	end

	table.insert(profile.Aperture.WorldHistory, {
		Id = string.format("we_%d_%d", profile.Player.UserId, os.time()),
		Kind = "Generation",
		Message = string.format("A %s-grade Blessed Land formed with %d region(s).", grade, #regions),
		At = os.time(),
	})

	return true, nil
end

LandGenerator._internal = {
	rollGrade = rollGrade,
	rollElements = rollElements,
	planCapacity = planCapacity,
	primaryElement = primaryElement,
}

return LandGenerator
