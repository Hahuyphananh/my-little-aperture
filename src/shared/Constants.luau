--!strict
-- Canonical game constants and the single source of truth for rank/grade maths.
--
-- The capacity formula lives here and nowhere else. Services ask this module for
-- numbers; they never restate a table of balances.

local Types = require(script.Parent.Types)

-- Ordered lowest to highest. Order is the contract: index is the rank tier.
local RANKS: { Types.ApertureRank } = {
	"Mortal",
	"QiCondensation",
	"FoundationEstablishment",
	"CoreFormation",
	"NascentSoul",
	"SoulTransformation",
	"VoidRefinement",
	"ImmortalAscension",
}

-- Ordered lowest to highest. `Unformed` is the pre-generation placeholder and is
-- intentionally excluded from the multiplied ladder.
local GRADES: { Types.BlessedLandGrade } = {
	"Unformed",
	"Mortal",
	"Earth",
	"Heaven",
	"Mystic",
	"Immortal",
}

local ELEMENTS = {
	"Fire",
	"Water",
	"Earth",
	"Wind",
	"Wood",
	"Metal",
	"Lightning",
	"Light",
	"Dark",
}

local RANK_INDEX: { [string]: number } = {}
for index, rank in RANKS do
	RANK_INDEX[rank] = index
end

local GRADE_INDEX: { [string]: number } = {}
for index, grade in GRADES do
	GRADE_INDEX[grade] = index
end

-- Base land capacity per rank tier.
local BASE_CAPACITY_BY_RANK: { number } = {
	10, -- Mortal
	25, -- Qi Condensation
	60, -- Foundation Establishment
	140, -- Core Formation
	320, -- Nascent Soul
	700, -- Soul Transformation
	1500, -- Void Refinement
	3200, -- Immortal Ascension
}

-- Grade multiplier. `Unformed` is 1: the land has no grade yet, so it holds only
-- its rank's base capacity.
local GRADE_MULTIPLIER: { [string]: number } = {
	Unformed = 1,
	Mortal = 1,
	Earth = 1.5,
	Heaven = 2.5,
	Mystic = 4,
	Immortal = 7,
}

local Constants = {}

Constants.Ranks = table.freeze(RANKS)
Constants.Grades = table.freeze(GRADES)
Constants.Elements = table.freeze(ELEMENTS)

function Constants.RankIndex(rank: string): number?
	return RANK_INDEX[rank]
end

function Constants.GradeIndex(grade: string): number?
	return GRADE_INDEX[grade]
end

function Constants.IsValidRank(rank: string): boolean
	return RANK_INDEX[rank] ~= nil
end

function Constants.IsValidGrade(grade: string): boolean
	return GRADE_INDEX[grade] ~= nil
end

-- Capacity for a rank/grade pair. Returns 0 for unknown input so callers fail
-- closed instead of silently granting capacity.
function Constants.CapacityFor(rank: string, grade: string): number
	local rankIndex = RANK_INDEX[rank]
	local multiplier = GRADE_MULTIPLIER[grade]
	if not rankIndex or not multiplier then
		return 0
	end
	return math.floor(BASE_CAPACITY_BY_RANK[rankIndex] * multiplier)
end

-- The next rank up, or nil at the ceiling. Progression uses this instead of
-- hardcoding a ladder of its own.
function Constants.NextRank(rank: string): Types.ApertureRank?
	local index = RANK_INDEX[rank]
	if not index or index >= #RANKS then
		return nil
	end
	return RANKS[index + 1]
end

return table.freeze(Constants)
