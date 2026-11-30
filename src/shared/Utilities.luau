--!strict
-- Small pure helpers shared by server and client.
--
-- Everything here is deterministic and engine-free so it can be unit tested
-- without a DataStore, a Player or a running game.

local Utilities = {}

local function isArrayKey(key: any): boolean
	return type(key) == "number" and key >= 1 and key % 1 == 0
end

-- Deep copy of plain data. Deliberately rejects Instances: persisting or
-- replicating an Instance is always a bug, so we surface it loudly instead of
-- producing a corrupt record.
function Utilities.deepCopy<T>(value: T): T
	if type(value) ~= "table" then
		if typeof(value) == "Instance" then
			error("Utilities.deepCopy cannot copy an Instance; profile data must be serialisable", 2)
		end
		return value
	end

	local copy = {}
	for key, item in pairs(value :: any) do
		copy[key] = Utilities.deepCopy(item)
	end
	return copy :: T
end

-- Structural equality for plain data, used by the save path to skip writes when
-- nothing actually changed.
function Utilities.deepEquals(a: any, b: any): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	for key, value in pairs(a) do
		if not Utilities.deepEquals(value, b[key]) then
			return false
		end
	end
	for key in pairs(b) do
		if a[key] == nil then
			return false
		end
	end
	return true
end

function Utilities.clamp(value: number, minimum: number, maximum: number): number
	if value < minimum then
		return minimum
	elseif value > maximum then
		return maximum
	end
	return value
end

-- Coerces to a finite number, or returns the fallback. `NaN` and `inf` are
-- rejected because they poison arithmetic silently.
function Utilities.toFiniteNumber(value: any, fallback: number): number
	local numeric = tonumber(value)
	if numeric == nil or numeric ~= numeric or numeric == math.huge or numeric == -math.huge then
		return fallback
	end
	return numeric
end

function Utilities.toFiniteInteger(value: any, fallback: number): number
	return math.floor(Utilities.toFiniteNumber(value, fallback))
end

-- Strips control characters and bounds length. Used by the validation layer
-- before any client-supplied string reaches gameplay logic.
function Utilities.sanitizeString(value: any, maxLength: number): string?
	if type(value) ~= "string" then
		return nil
	end
	local stripped = value:gsub("%c", "")
	if #stripped == 0 or #stripped > maxLength then
		return nil
	end
	return stripped
end

-- Comma-separates an integer for display, e.g. 12345 -> "12,345".
function Utilities.formatNumber(value: number): string
	local integer = math.floor(math.abs(value))
	local text = tostring(integer)
	local formatted = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	formatted = formatted:gsub("^,", "")
	if value < 0 then
		return "-" .. formatted
	end
	return formatted
end

-- Seconds -> "1h 04m" / "12m 30s" / "45s".
function Utilities.formatDuration(seconds: number): string
	local total = math.max(0, math.floor(seconds))
	local hours = math.floor(total / 3600)
	local minutes = math.floor((total % 3600) / 60)
	local secs = total % 60
	if hours > 0 then
		return string.format("%dh %02dm", hours, minutes)
	elseif minutes > 0 then
		return string.format("%dm %02ds", minutes, secs)
	end
	return string.format("%ds", secs)
end

-- Deterministic ordered iteration over a string-keyed table, so snapshots and
-- logs are stable across calls (pairs order is not guaranteed).
function Utilities.sortedKeys(map: { [string]: any }): { string }
	local keys = {}
	for key in pairs(map) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	return keys
end

function Utilities.countArray(array: { any }): number
	local total = 0
	for _ in pairs(array) do
		total += 1
	end
	return total
end

-- Sums a numeric field across an array of records.
function Utilities.sumField(array: { any }, field: string): number
	local total = 0
	for _, entry in ipairs(array) do
		local value = if type(entry) == "table" then entry[field] else nil
		if type(value) == "number" then
			total += value
		end
	end
	return total
end

Utilities.isArrayKey = isArrayKey

return table.freeze(Utilities)
