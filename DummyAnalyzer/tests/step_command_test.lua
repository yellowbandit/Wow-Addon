-- Harness: a step keeps the command it was written with, from the sequence text to the
-- step GRIP-EMS gets. The case it is about: "/use [combat] 13" (a trinket slot) used to
-- reach GRIP-EMS as "/cast [combat] 13".
-- Loads the real addon files in .toc order outside WoW, with plain luajit or Lua 5.1.
--
-- Usage, from any folder:
--   luajit step_command_test.lua

local DIR = (arg and arg[0] or ""):match("^(.*[/\\])") or ""
DIR = DIR .. "../"

local Addon = {}
local pushed -- the last sequence table handed to GRIP-EMS
local exportProvider

-- WoW: a spell is known by name, "Healthstone" is an item, and "Unseen Idol" is an item
-- whose data the client has not loaded yet.
local SPELLS = { ["Fireball"] = true, ["Scorch"] = true, ["Combustion"] = true, ["Blood Fury"] = true }
local ITEMS = { ["Healthstone"] = 5512 }

local function widget()
	local w = {}
	return setmetatable(w, { __index = function() return function() return widget() end end })
end

local env = setmetatable({}, { __index = _G })
env._G = env
env.print = function() end
env.time = function() return 0 end
env.date = os.date
env.GetTime = function() return 0 end
env.GetLocale = function() return "enUS" end
env.tinsert = table.insert
env.CreateFrame = function() return widget() end
env.UnitClass = function() return "Mage", "MAGE", 8 end
env.UnitGUID = function() return "Player-1" end
env.C_SpecializationInfo = {
	GetSpecialization = function() return 2 end,
	GetSpecializationInfo = function() return 63, "Fire" end,
}
env.GetInventoryItemLink = function() return nil end
env.C_Timer = { After = function() end }
env.C_ClassTalents = { GetActiveHeroTalentSpec = function() end, GetActiveConfigID = function() end }
env.C_Traits = {}
env.C_Item = {
	GetItemInfo = function(item) return ITEMS[item] and item or nil end,
	GetItemInfoInstant = function(item) return ITEMS[item] end,
}
env.C_Spell = {
	DoesSpellExist = function(name) return SPELLS[name] == true end,
	GetSpellInfo = function(_, name) return SPELLS[name] and { name = name } or nil end,
}
-- Enough of an encoder to read back what GenerateEMSImportString built.
local encoded = {}
env.C_EncodingUtil = {
	SerializeCBOR = function(t) encoded[#encoded + 1] = t; return "cbor" .. #encoded end,
	CompressString = function(s) return s end,
	EncodeBase64 = function(s) return s end,
}
local handle = {
	UpdateSequence = function(_, _, data) pushed = data; return true end,
	RegisterImportProvider = function() return true end,
	RegisterExportProvider = function(_, spec) exportProvider = spec; return true end,
	RegisterVariableProvider = function() end,
	RegisterStepFunction = function() end,
	RegisterCondition = function() end,
}
local plugin
env.GRIPEMS = { API = {
	RequireVersion = function() return true end,
	RegisterPlugin = function(_, _, spec) plugin = spec; return handle end,
	On = function() end,
} }

for line in io.lines(DIR .. "DummyAnalyzer.toc") do
	local file = line:gsub("\r", ""):match("^%s*([%w_]+%.lua)%s*$")
	if file and file ~= "MainUI.lua" and file ~= "TestControl.lua" and file ~= "SavedLogsBrowser.lua" then
		local chunk = assert(loadfile(DIR .. file))
		setfenv(chunk, env)
		chunk("DummyAnalyzer", Addon)
	end
end
assert(Addon.Ems_EnsureHandle())

local fails = 0
local function check(got, want, label)
	if got == want then print("PASS: " .. label)
	else fails = fails + 1; print(("FAIL: %s\n  got  %s\n  want %s"):format(label, tostring(got), tostring(want))) end
end
local function macrosOf(sequence)
	local out = {}
	for _, act in ipairs(sequence.versions[1].actions) do out[#out + 1] = act.macro end
	return table.concat(out, "; ")
end
local function push(text)
	pushed = nil
	local macros, ordered = Addon.ParseSequenceLines(text)
	assert(Addon.Ems_PushBestSequence(ordered))
	return macrosOf(pushed), table.concat(macros, "; ")
end

-- 1. Text -> window -> GRIP-EMS
local got, shown = push("1. /use [combat] 13\n2. /cast [combat] Fireball\n3. /use [combat] 14 (interval:3)")
check(got, "/use [combat] 13; /cast [combat] Fireball; /use [combat] 14", "trinket slots are pushed with /use")
check(shown, "/use [combat] 13; /cast [combat] Fireball; /use [combat] 14 (interval:3)", "the window shows the same commands")
check((push("1. 13\n2. Fireball")), "/use [combat] 13; /cast [combat] Fireball", "a log that saved a slot step as a bare number is repaired")
check((push("/cast [combat] 13")), "/use [combat] 13", "and so is a saved /cast 13")
check((push("/use [combat] Unseen Idol\n/cast [combat] Scorch")), "/use [combat] Unseen Idol; /cast [combat] Scorch", "an item the client has not loaded keeps /use")
check((push("/castsequence [combat] reset=target Scorch, Fireball")), "/castsequence [combat] reset=target Scorch, Fireball", "any other command is kept too")
check((push("/cast [combat] Unseen Idol")), "/cast [combat] Unseen Idol", "the text pushed last decides")
check((push("1. Healthstone\n2. Fireball")), "/use [combat] Healthstone; /cast [combat] Fireball", "a bare item name still gets /use")

-- 2. The optimizer: a slot step has no cast data, and stays where it was
local casts = { Fireball = 40, Scorch = 12, Combustion = 3 }
local damage = { Fireball = { total = 9e5 }, Scorch = { total = 2e5 }, Combustion = { total = 4e5 } }
local text = Addon.GenerateSuggestedSequence(casts, damage, {}, 120, {}, { "13", "Combustion", "Fireball", "Scorch" })
local _, slotLines = text:gsub("/use %[combat%] 13", "")
check(slotLines, 1, "the next sequence still holds the trinket step, once")
check(text:find("/cast [combat] 13", 1, true), nil, "and never as a /cast")
local simc = Addon.GetCharDB()
simc.logs = { { id = 1, isSimC = true, castCounts = { Fireball = 60, Scorch = 40 }, duration = 120 } }
simc.simcLogId = 1
text = Addon.IterateSequence("/use [combat] 13\n/cast [combat] Fireball\n/cast [combat] Scorch", { Fireball = 60, Scorch = 2 }, damage, 120)
check(text ~= nil and text:find("/use [combat] 13", 1, true) ~= nil, true, "the iterated sequence keeps it as well")
check(text ~= nil and text:find("/cast [combat] 13", 1, true), nil, "and writes no /cast in front of it")

-- 3. After a reload the saved best sequence is pushed again, from names alone
if Addon.NoteStepCommand then Addon.NoteStepCommand("Unseen Idol", "cast") end -- a new session has read no text yet
simc.bestSequence = {
	seqText = "/use [combat] Unseen Idol\n/use [combat] 13\n/cast [combat] Fireball",
	fullSteps = { "Unseen Idol", "13", "Fireball" },
}
pushed = nil
plugin.OnEnable(handle)
check(pushed and macrosOf(pushed), "/use [combat] Unseen Idol; /use [combat] 13; /cast [combat] Fireball", "the push at login keeps the commands")

-- 4. The export provider, which gets its steps from GRIP-EMS
local function export(version)
	encoded = {}
	exportProvider.Serialize(nil, { versions = { version }, defaultVersion = 1 })
	return encoded[1] and macrosOf(encoded[1])
end
local steps = { "/use 13", "/use [combat] 14", "/cast [combat] Fireball" }
check(export({ steps = steps }), "/use [combat] 13; /use [combat] 14; /cast [combat] Fireball", "exported steps keep /use")
local actions = {}
for i, macro in ipairs(steps) do actions[i] = { type = "action", macro = macro } end
local empty = {}
check(export({ steps = empty, actions = actions }), "/use [combat] 13; /use [combat] 14; /cast [combat] Fireball", "and so do exported actions")
check(#empty, 0, "the export leaves the sequence's own step list alone")

-- 5. A slot number is the only number that is no spell id
local stepCommand = Addon.StepCommand or function() end
check(stepCommand("19"), "/use", "19 is a slot")
check(stepCommand("20"), nil, "20 is not")
check(stepCommand("133"), nil, "a spell id is not")

if fails == 0 then
	print("ALL STEP COMMAND ASSERTIONS PASSED")
	os.exit(0)
else
	print(fails .. " FAILURES")
	os.exit(1)
end
