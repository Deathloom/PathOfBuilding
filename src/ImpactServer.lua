-- Path of Building (Deathloom fork): headless "build impact" server.
-- cspell:ignore Deathloom RRGGBB
--
-- Loads one build and answers "what happens if I equip this item?" questions
-- for the overlay. It reuses PoB's own item comparison code (the same code that
-- fills the item tooltip), so slot choice, jewels, flasks and tinctures behave
-- exactly as in the PoB window.
--
-- Run from the src folder:
--   Windows:  ..\runtime\PoBHeadless.exe ImpactServer.lua
--   Linux:    LUA_PATH="../runtime/lua/?.lua;../runtime/lua/?/init.lua;;" luajit ImpactServer.lua
--
-- Protocol: one JSON object per line on stdin, one JSON reply per line on stdout.
-- Every reply line starts with "@pob " so stray prints can never be mistaken
-- for replies. All logging goes to stderr.
--
--   {"id":1,"cmd":"ping"}
--   {"id":2,"cmd":"load","path":"C:/.../MyBuild.xml"}      (or "xml":"<PathOfBuilding>...")
--   {"id":3,"cmd":"impact","item":"Item Class: Rings\nRarity: Rare\n..."}
--   {"id":4,"cmd":"info"}
--   {"id":5,"cmd":"equipped","items":[...],"passives":{...},"skills":true,"character":{...}}
--   {"id":6,"cmd":"clearEquipped"}
--   {"id":5,"cmd":"equipped","file":"<your character's build file>.xml"}
--                               (Deathloom fork: gear from the file PoB's own Import character saved)
--   {"id":7,"cmd":"gear"}       (the build's items: slot, mods, game-format text)
--   {"id":8,"cmd":"loadouts"}   (trees, item sets, skill sets, PoB's named loadouts)
--   {"id":9,"cmd":"setLoadout","named":"..."} or {...,"spec":n,"itemSet":n,"skillSet":n}
--   {"id":10,"cmd":"gems"}      (socket groups of the build and the live character)
--   {"id":12,"cmd":"tree"}      (keystones / notables / masteries / ascendancy of build and character)
--   {"id":13,"cmd":"treeMap","haveVersion":"3_28"}  (whole passive tree layout + allocated node ids;
--                               layout left out when haveVersion matches)
--   {"id":14,"cmd":"timeless","sockets":true} or {...,"jewel":"Lethal Pride","conqueror":"Kaom","seed":12345,"socket":26725}
--                               (timeless jewel explorer, scratch tree of the latest version)
--   {"id":15,"cmd":"craftBases"}   {"id":16,"cmd":"craftMods","base":"Vaal Regalia","ilvl":86,"influences":["shaper"]}
--                               (crafting simulator: mod pool with spawn weights + essences)
--   {"id":11,"cmd":"quit"}
--
-- At start: {"id":0,"ok":true,"ready":true,"version":"2.68.1","fork":"deathloom","protocol":1,
--            "caps":["craftBases",...,"equipped.file",...,"timeless.find","tree","treeMap"]}
--
-- Replies: {"id":n,"ok":true,...} or {"id":n,"ok":false,"error":"..."}
--
-- Live character: "equipped" takes what the public Characters tab returns:
-- "items" (get-items), optionally "passives" (get-passive-skills: tree +
-- tree jewels) and "skills":true (use the gems socketed in those items). They
-- go into a hidden loadout (item set, skill set, tree spec, level). After that,
-- "impact" answers twice: vs the build ("compares") and vs the live character
-- ("equipped.compares"). The build's config (enemy, buffs, bandit, pantheon)
-- is used for both. Main skill on the character: the build's main skill if
-- the character has it, otherwise PoB's guess. "load" drops the live
-- loadout, so send "equipped" again after loading a build.

local realStdout = io.stdout
local function logErr(...)
	local parts = { }
	for i = 1, select("#", ...) do
		parts[i] = tostring(select(i, ...))
	end
	io.stderr:write(table.concat(parts, "\t"), "\n")
	io.stderr:flush()
end
-- Keep stdout clean for the protocol: PoB prints progress messages during startup.
print = logErr

dofile("HeadlessWrapper.lua")

local dkjson = require("dkjson")

-- Deathloom fork (PoE2): the same server also runs inside the official Path of
-- Building for PoE2 (Orbhoarder puts this file next to it). That PoB is an older
-- upstream generation: new(class, args...) builds objects in one call and some
-- PoE1-only tables (influences, eldritch implicits) don't exist.
local NEW_TAKES_ARGS = debug.getinfo(new, "u").isvararg
local function construct(className, ...)
	if NEW_TAKES_ARGS then
		return new(className, ...)
	end
	local object = new(className)
	return object[className](object, ...)
end

-- The headless wrapper's Inflate is a stub (returns ""), which leaves the
-- timeless jewel tables empty. Inflate with zlib through LuaJIT's FFI instead
-- (runtime\zlib1.dll on Windows, libz elsewhere); the stub stays if that fails.
do
	local okFfi, ffi = pcall(require, "ffi")
	local zlib
	if okFfi then
		pcall(ffi.cdef, [[
			typedef struct pob_z_stream {
				const unsigned char *next_in; unsigned int avail_in; unsigned long total_in;
				unsigned char *next_out; unsigned int avail_out; unsigned long total_out;
				const char *msg; void *state; void *zalloc; void *zfree; void *opaque;
				int data_type; unsigned long adler; unsigned long reserved;
			} pob_z_stream;
			const char *zlibVersion(void);
			int inflateInit2_(pob_z_stream *strm, int windowBits, const char *version, int stream_size);
			int inflate(pob_z_stream *strm, int flush);
			int inflateEnd(pob_z_stream *strm);
		]])
		for _, name in ipairs({ "zlib1", "z", "libz.so.1" }) do
			local okLoad, lib = pcall(ffi.load, name)
			if okLoad then
				zlib = lib
				break
			end
		end
	end
	if zlib then
		local CHUNK = 4 * 1024 * 1024
		Inflate = function(data)
			if type(data) ~= "string" or data == "" then
				return nil
			end
			local strm = ffi.new("pob_z_stream[1]")
			-- 15 + 32: zlib or gzip header, detected automatically (as SimpleGraphic does)
			if zlib.inflateInit2_(strm, 15 + 32, zlib.zlibVersion(), ffi.sizeof("pob_z_stream")) ~= 0 then
				return nil
			end
			local input = ffi.cast("const unsigned char *", data)
			strm[0].next_in = input
			strm[0].avail_in = #data
			local out = ffi.new("unsigned char[?]", CHUNK)
			local parts = { }
			local ret
			repeat
				strm[0].next_out = out
				strm[0].avail_out = CHUNK
				ret = zlib.inflate(strm, 0)
				if ret ~= 0 and ret ~= 1 then
					zlib.inflateEnd(strm)
					return nil
				end
				table.insert(parts, ffi.string(out, CHUNK - strm[0].avail_out))
			until ret == 1 or strm[0].avail_in == 0 and strm[0].avail_out ~= 0
			zlib.inflateEnd(strm)
			return table.concat(parts)
		end
	else
		logErr("zlib not found: timeless jewel data can't be read")
	end
end

local function send(tbl)
	realStdout:write("@pob ", dkjson.encode(tbl), "\n")
	realStdout:flush()
end

-- Strip PoB colour codes (^7, ^xRRGGBB) from tooltip text
local function stripColours(text)
	return (text:gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", ""))
end

-- Stats summarised for the compact panel. Values are deltas (new - current).
local summaryStats = {
	{ key = "FullDPS", label = "Full DPS" },
	{ key = "CombinedDPS", label = "Combined DPS" },
	{ key = "TotalEHP", label = "eHP" },
	{ key = "Life", label = "Life" },
	{ key = "EnergyShield", label = "Energy Shield" },
	{ key = "Mana", label = "Mana" },
	{ key = "FireResist", label = "Fire Res" },
	{ key = "ColdResist", label = "Cold Res" },
	{ key = "LightningResist", label = "Lightning Res" },
	{ key = "ChaosResist", label = "Chaos Res" },
	{ key = "Str", label = "Str" },
	{ key = "Dex", label = "Dex" },
	{ key = "Int", label = "Int" },
}

-- Minion builds: the main skill's minion DPS (CombinedDPS includes DoTs)
local function minionDPS(output)
	local minion = output and output.Minion
	if type(minion) ~= "table" then
		return nil
	end
	local value = minion.CombinedDPS or minion.TotalDPS
	return type(value) == "number" and value or nil
end

local function addSummaryEntry(out, key, label, old, new)
	if type(new) == "number" and type(old) == "number" and math.abs(new - old) > 0.001 then
		local entry = { stat = key, label = label, old = old, new = new, diff = new - old }
		if old ~= 0 then
			entry.pct = (new / old - 1) * 100
		end
		table.insert(out, entry)
	end
end

local function summarise(baseOutput, compareOutput)
	local out = { }
	-- Minion DPS first: for minion builds it's the number that matters
	addSummaryEntry(out, "MinionDPS", "Minion DPS", minionDPS(baseOutput), minionDPS(compareOutput))
	for _, stat in ipairs(summaryStats) do
		addSummaryEntry(out, stat.key, stat.label, baseOutput[stat.key], compareOutput[stat.key])
	end
	return out
end

local function buildInfo()
	local output = build.calcsTab.mainOutput or { }
	local mainSkill = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
	return {
		name = build.buildName,
		className = build.spec and build.spec.curClassName,
		ascendancy = build.spec and build.spec.curAscendClassName,
		level = build.characterLevel,
		mainSkill = mainSkill and mainSkill.activeEffect and mainSkill.activeEffect.grantedEffect.name or nil,
		stats = {
			FullDPS = output.FullDPS,
			CombinedDPS = output.CombinedDPS,
			MinionDPS = minionDPS(output),
			TotalEHP = output.TotalEHP,
			Life = output.Life,
			EnergyShield = output.EnergyShield,
		},
	}
end

local loaded = false
-- A loadout is everything that differs between the build and the live
-- character: item set, skill set, tree spec, main skill and level. Config
-- (enemy, buffs, bandit, pantheon) always stays the build's.
local buildLoadout = nil
local liveLoadout = nil
local activeLoadout = nil
local liveInfo = nil
local buildMainSkill = nil
local LIVE_PREFIX = "live:"
-- buildMode keeps its methods on the object itself, so keep the original
local origSyncLoadouts = build.SyncLoadouts

local function recalculate()
	build.buildFlag = true
	runCallback("OnFrame")
end

local function captureLoadout()
	return {
		itemSet = build.itemsTab.activeItemSetId,
		skillSet = build.skillsTab.activeSkillSetId,
		spec = build.treeTab.activeSpec,
		mainSocketGroup = build.mainSocketGroup,
		level = build.characterLevel,
	}
end

-- Switch to a loadout without recalculating. Returns true if anything changed.
local function applyLoadout(l)
	if activeLoadout == l then
		return false
	end
	if activeLoadout then
		-- Remember the main skill choice of the loadout we leave
		activeLoadout.mainSocketGroup = build.mainSocketGroup
	end
	if build.itemsTab.activeItemSetId ~= l.itemSet then
		build.itemsTab:SetActiveItemSet(l.itemSet)
	end
	if build.skillsTab.activeSkillSetId ~= l.skillSet then
		build.skillsTab:SetActiveSkillSet(l.skillSet)
	end
	if build.treeTab.activeSpec ~= l.spec then
		build.treeTab:SetActiveSpec(l.spec)
	end
	build.mainSocketGroup = l.mainSocketGroup
	build.characterLevel = l.level
	build.configTab:UpdateLevel()
	activeLoadout = l
	return true
end

local function useLoadout(l)
	if applyLoadout(l) then
		recalculate()
	end
end

-- Snapshot of the numbers summarise() reads. (The output table has cycles,
-- so copyTable can't be used on it.)
local function copyOutput(output)
	local out = { }
	for key, value in pairs(output or { }) do
		if type(value) == "number" then
			out[key] = value
		end
	end
	local minion = output and output.Minion
	if type(minion) == "table" then
		out.Minion = { CombinedDPS = minion.CombinedDPS, TotalDPS = minion.TotalDPS }
	end
	return out
end

-- Build files are other players' data (friends' builds from sync). PoB's XML loader runs no code,
-- but a huge file could still hang the server, so cap the size.
local MAX_BUILD_BYTES = 32 * 1024 * 1024

local function readFile(path)
	local f, err = io.open(path, "rb")
	if not f then
		return nil, err
	end
	local size = f:seek("end")
	if size and size > MAX_BUILD_BYTES then
		f:close()
		return nil, "build file is bigger than 32 MB"
	end
	f:seek("set")
	local text = f:read("*a")
	f:close()
	return text
end

local handlers = { }

function handlers.ping()
	return { pong = true }
end

function handlers.load(req)
	local xml = req.xml
	if not xml and req.path then
		local err
		xml, err = readFile(req.path)
		if not xml then
			error("Can't read build file: " .. tostring(err))
		end
	end
	if type(xml) ~= "string" then
		error("load needs 'path' or 'xml'")
	end
	if #xml > MAX_BUILD_BYTES then
		error("Build is bigger than 32 MB")
	end
	local name = req.name or (req.path and req.path:match("([^/\\]+)%.xml$")) or "Build"
	loaded = false
	liveLoadout = nil
	liveInfo = nil
	-- Normal loadout syncing while PoB loads the build (see below)
	build.SyncLoadouts = origSyncLoadouts
	loadBuildFromXML(xml, name)
	-- A couple of extra frames so deferred rebuilds (sockets, calcs) settle
	runCallback("OnFrame")
	if not build.calcsTab.mainOutput then
		error("PoB could not calculate this build")
	end
	-- PoB's loadout dropdown re-selects a matching loadout whenever a set
	-- changes, which would switch item sets in the middle of our swaps. It
	-- only drives the UI, so turn it off for this build object.
	build.SyncLoadouts = function() end
	buildLoadout = captureLoadout()
	activeLoadout = buildLoadout
	local info = buildInfo()
	buildMainSkill = info.mainSkill
	loaded = true
	return { build = info }
end

function handlers.info()
	if not loaded then
		error("No build loaded")
	end
	useLoadout(buildLoadout)
	return { build = buildInfo(), equipped = liveInfo }
end

-- Inventories we leave alone: tree jewels come with the passive tree (and are
-- only used when the tree is imported), the rest isn't gear PoB calculates.
local skipInventory = {
	PassiveJewels = true,
	MainInventory = true,
	ExpandedMainInventory = true,
	Cursor = true,
}

local function isLiveItem(item)
	return type(item.uniqueID) == "string" and item.uniqueID:sub(1, #LIVE_PREFIX) == LIVE_PREFIX
end

local function prepareLiveItem(itemData, index, keepGems)
	local copy = copyTable(itemData)
	-- Prefix IDs so PoB's importer never overwrites the build's own copy of the
	-- same game item (it matches items by ID).
	copy.id = LIVE_PREFIX .. tostring(itemData.id or index)
	if copy.socketedItems then
		local kept = { }
		for i, socketed in ipairs(copy.socketedItems) do
			if socketed.abyssJewel then
				socketed.id = LIVE_PREFIX .. tostring(socketed.id or (index .. "-" .. i))
				table.insert(kept, socketed)
			elseif keepGems then
				table.insert(kept, socketed)
			end
		end
		copy.socketedItems = kept
	end
	return copy
end

-- Remove everything the live loadout added. The build loadout must be active.
local function removeLive()
	local itemsTab, skillsTab, treeTab = build.itemsTab, build.skillsTab, build.treeTab
	if liveLoadout then
		if liveLoadout.spec ~= buildLoadout.spec and treeTab.specList[liveLoadout.spec] then
			table.remove(treeTab.specList, liveLoadout.spec)
		end
		if liveLoadout.skillSet ~= buildLoadout.skillSet then
			skillsTab.skillSets[liveLoadout.skillSet] = nil
		end
		if liveLoadout.itemSet ~= buildLoadout.itemSet then
			itemsTab.itemSets[liveLoadout.itemSet] = nil
		end
	end
	local old = { }
	for _, item in pairs(itemsTab.items) do
		if isLiveItem(item) then
			table.insert(old, item)
		end
	end
	for _, item in ipairs(old) do
		itemsTab:DeleteItem(item, true)
	end
	liveLoadout = nil
	liveInfo = nil
end

-- Same tree-version choice as PoB's character import
local function liveTreeVersion(className, league)
	local inLatest = false
	for _, class in pairs(main.tree[latestTreeVersion].classes) do
		if class.name == className then
			inLatest = true
		end
		for i = 0, #class.classes do
			if class.classes[i] and class.classes[i].name == className then
				inLatest = true
			end
		end
	end
	local ruthless = type(league) == "string" and league:match("Ruthless") and "_ruthless" or ""
	return latestTreeVersion .. ruthless .. (inLatest and "" or "_alternate")
end

-- Import the passive tree into a new spec (the live loadout's). Only the tree
-- and its jewels: unlike PoB's character import, config and level are not
-- touched here.
local function importTree(passives, character, index)
	local treeTab, importTab = build.treeTab, build.importTab
	local spec = construct("PassiveSpec", build, liveTreeVersion(character.class, character.league))
	spec.title = "Live character"
	table.insert(treeTab.specList, spec)
	local specIndex = #treeTab.specList
	treeTab:SetActiveSpec(specIndex)

	local masteries = { }
	for key, value in pairs(passives.mastery_effects or { }) do
		masteries[tonumber(key)] = value
	end
	spec.jewel_data = { }
	for key, value in pairs(passives.jewel_data or { }) do
		spec.jewel_data[tonumber(key)] = value
	end
	local overrides = { }
	for nodeId, override in pairs(passives.skill_overrides or { }) do
		local tattoo = spec.tree.tattoo and spec.tree.tattoo.nodes[override.name]
		if tattoo then
			spec:ReplaceNode(override, tattoo)
			override.id = tonumber(nodeId)
			overrides[tonumber(nodeId)] = override
		end
	end
	spec.extended_hashes = copyTable(passives.hashes_ex or { })
	-- Jewels first, so cluster jewel nodes can be allocated
	local jewels, skippedJewels = 0, { }
	for i, itemData in ipairs(passives.items or { }) do
		local ok, err = pcall(importTab.ImportItem, importTab, prepareLiveItem(itemData, "j" .. i, false))
		if ok then
			jewels = jewels + 1
		else
			logErr("Live jewel failed: " .. tostring(err))
			table.insert(skippedJewels, tostring(itemData.name ~= "" and itemData.name or itemData.typeLine))
		end
	end
	local alternate = passives.alternate_ascendancy or 0
	if type(alternate) == "string" then
		local bloodline = build.latestTree.secondaryAscendNameMap[alternate]
		alternate = bloodline and bloodline.ascendClassId or 0
	end
	spec.clusterHashFormatVersion = 2
	spec:ImportFromNodeList(character.class, nil, nil, alternate, passives.hashes or { }, overrides, masteries, spec.treeVersion)
	-- Re-select the spec so the socketed jewels are stored in it
	treeTab:SetActiveSpec(specIndex)
	spec:BuildClusterJewelGraphs()
	local nodes = 0
	for _ in pairs(spec.allocNodes) do nodes = nodes + 1 end
	return specIndex, nodes, jewels, skippedJewels
end

-- Pick the live character's main skill: the build's main skill if the
-- character has it, otherwise PoB's guess (the largest socket group).
local function chooseLiveMainSkill()
	local skillsTab = build.skillsTab
	skillsTab:UpdateSocketGroups()
	local found
	for index, group in ipairs(skillsTab.socketGroupList) do
		for _, gem in ipairs(group.gemList) do
			local effect = gem.grantedEffect or (gem.gemData and gem.gemData.grantedEffect)
			if effect and not effect.support and effect.name == buildMainSkill then
				found = index
				break
			end
		end
		if found then break end
	end
	build.mainSocketGroup = found or build.importTab:GuessMainSocketGroup()
	recalculate()
	-- Point the group at the right active skill (groups can hold several)
	local group = skillsTab.socketGroupList[build.mainSocketGroup]
	if found and group and group.displaySkillList then
		for i, skill in ipairs(group.displaySkillList) do
			if skill.activeEffect and skill.activeEffect.grantedEffect.name == buildMainSkill then
				if group.mainActiveSkill ~= i then
					group.mainActiveSkill = i
					recalculate()
				end
				break
			end
		end
	end
	local mainSkill = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
	return mainSkill and mainSkill.activeEffect and mainSkill.activeEffect.grantedEffect.name or nil, found ~= nil
end

-- Deathloom fork (Orbhoarder, 19 Nov 2026): your character's gear from a build file that
-- PoB's own Import character filled ("My characters/<name>.xml"). Items of the file's
-- active item set; the build's tree, tree jewels and gems are used.
local function readGearFile(path)
	local text, err = readFile(path)
	if not text then
		error("Can't read your character file: " .. tostring(err), 0)
	end
	local root, perr = common.xml.ParseXML(text)
	local pob = root and root[1]
	if type(pob) ~= "table" or (pob.elem ~= "PathOfBuilding" and pob.elem ~= "PathOfBuilding2") then
		error("Your character file isn't a Path of Building build" .. (perr and (": " .. tostring(perr)) or ""), 0)
	end
	local itemsNode, buildNode
	for _, node in ipairs(pob) do
		if type(node) == "table" then
			if node.elem == "Items" then
				itemsNode = node
			elseif node.elem == "Build" then
				buildNode = node
			end
		end
	end
	local gear = { items = { }, slots = { }, attrib = { } }
	if buildNode then
		gear.level = tonumber(buildNode.attrib.level)
		gear.class = buildNode.attrib.className
		gear.ascendancy = buildNode.attrib.ascendClassName
	end
	if not itemsNode then
		return gear
	end
	local sets, firstSet = { }, nil
	for _, node in ipairs(itemsNode) do
		if type(node) == "table" then
			local id = tonumber(node.attrib.id)
			if node.elem == "Item" and id then
				for _, child in ipairs(node) do
					if type(child) == "string" then
						gear.items[id] = child
					end
				end
				gear.attrib[id] = node.attrib
			elseif node.elem == "ItemSet" and id then
				sets[id] = node
				firstSet = firstSet or node
			end
		end
	end
	local set = sets[tonumber(itemsNode.attrib.activeItemSet) or 1] or firstSet
	if set then
		gear.useSecondWeaponSet = set.attrib.useSecondWeaponSet == "true"
		for _, child in ipairs(set) do
			local itemId = type(child) == "table" and child.elem == "Slot" and tonumber(child.attrib.itemId)
			if itemId and itemId > 0 and gear.items[itemId] then
				table.insert(gear.slots, { name = child.attrib.name or "", id = itemId })
			end
		end
	end
	return gear
end

local function importFileGear(gear)
	local itemsTab = build.itemsTab
	local imported, skipped = 0, { }
	for index, slotInfo in ipairs(gear.slots) do
		local raw = gear.items[slotInfo.id]
		local slot = itemsTab.slots[slotInfo.name]
		local ok, err = pcall(function()
			if not slot then
				error("no slot " .. slotInfo.name)
			end
			local item = construct("Item", raw)
			local attrib = gear.attrib[slotInfo.id] or { }
			for _, key in ipairs({ "variant", "variantAlt", "variantAlt2", "variantAlt3", "variantAlt4", "variantAlt5" }) do
				if attrib[key] then
					item[key] = tonumber(attrib[key])
				end
			end
			if not item.base then
				error("unknown item base")
			end
			-- marks it as ours, so removeLive deletes it again
			item.uniqueID = LIVE_PREFIX .. "file:" .. index
			item:BuildModList()
			itemsTab:AddItem(item, true)
			slot:SetSelItemId(item.id)
		end)
		if ok then
			imported = imported + 1
		else
			logErr("Character file item in " .. tostring(slotInfo.name) .. " failed: " .. tostring(err))
			table.insert(skipped, slotInfo.name)
		end
	end
	if gear.useSecondWeaponSet then
		itemsTab.activeItemSet.useSecondWeaponSet = true
	end
	return imported, skipped
end

local function importEquipped(req)
	if not loaded then
		error("No build loaded")
	end
	local fileGear
	if type(req.file) == "string" then
		fileGear = readGearFile(req.file)
		if not fileGear.slots[1] then
			error("No gear in your character file yet: import your character's Items and Skills in Path of Building and save.", 0)
		end
		req = { items = { }, character = { name = req.name, class = fileGear.class, level = fileGear.level } }
	end
	if type(req.items) ~= "table" then
		error("equipped needs 'items' (the character's equipped items)")
	end
	local itemsTab, skillsTab, importTab = build.itemsTab, build.skillsTab, build.importTab
	local character = type(req.character) == "table" and req.character or { }
	local passives = type(req.passives) == "table" and req.passives or nil
	local useTree = passives ~= nil and type(character.class) == "string"
	local useSkills = req.skills == true

	useLoadout(buildLoadout)
	removeLive()

	local live = {
		itemSet = itemsTab:NewItemSet().id,
		skillSet = buildLoadout.skillSet,
		spec = buildLoadout.spec,
		mainSocketGroup = buildLoadout.mainSocketGroup,
		level = buildLoadout.level,
	}
	itemsTab.itemSets[live.itemSet].title = "Live character"
	if useSkills then
		live.skillSet = skillsTab:NewSkillSet().id
		skillsTab.skillSets[live.skillSet].title = "Live character"
	end
	if tonumber(character.level) then
		live.level = tonumber(character.level)
	end
	liveLoadout = live
	-- Import with the live loadout active, so items, abyss jewels and gems land in it
	applyLoadout(live)

	local info = {
		character = character.name,
		class = character.class,
		level = character.level,
		league = character.league,
		tree = false,
		skills = useSkills,
	}
	if useTree then
		local specIndex, nodes, jewels, skippedJewels = importTree(passives, character, #req.items + 1)
		live.spec = specIndex
		info.tree = true
		info.nodes = nodes
		info.jewels = jewels
		info.skippedJewels = skippedJewels
	end

	local imported, skipped = 0, { }
	if fileGear then
		imported, skipped = importFileGear(fileGear)
		info.fromFile = true
	end
	for index, itemData in ipairs(req.items) do
		if type(itemData) == "table" and not skipInventory[itemData.inventoryId] then
			local before = 0
			for _ in pairs(itemsTab.items) do before = before + 1 end
			local ok, err = pcall(importTab.ImportItem, importTab, prepareLiveItem(itemData, index, useSkills))
			local after = 0
			for _ in pairs(itemsTab.items) do after = after + 1 end
			if ok and after > before then
				imported = imported + 1
			else
				local label = tostring(itemData.name ~= "" and itemData.name or itemData.typeLine)
				if not ok then
					logErr("Live item " .. label .. " failed: " .. tostring(err))
				end
				table.insert(skipped, label)
			end
		end
	end
	info.items = imported
	info.skipped = skipped

	if useSkills then
		info.mainSkill, info.mainSkillMatched = chooseLiveMainSkill()
	else
		recalculate()
		info.mainSkill, info.mainSkillMatched = buildMainSkill, true
	end
	live.mainSocketGroup = build.mainSocketGroup
	local liveOutput = copyOutput(build.calcsTab.mainOutput)
	useLoadout(buildLoadout)
	-- How the live character compares to the build
	info.summary = summarise(build.calcsTab.mainOutput or { }, liveOutput)
	liveInfo = info
	return { equipped = info }
end

local function clearLive()
	if loaded then
		useLoadout(buildLoadout)
		removeLive()
		recalculate()
	end
	liveLoadout = nil
	liveInfo = nil
end

function handlers.equipped(req)
	local ok, result = pcall(importEquipped, req)
	if not ok then
		-- Never leave a half-imported loadout behind
		pcall(clearLive)
		error(result, 0)
	end
	return result
end

function handlers.clearEquipped()
	clearLive()
	return { cleared = true }
end

-- Parse the item text fresh for each comparison: anoints are copied from the
-- item currently equipped in the active set.
local function parseItem(itemText)
	local item = construct("Item", itemText)
	if not item.base then
		error("PoB doesn't recognise this item's base type")
	end
	if build.itemsTab.CopyAnointsAndEldritchImplicits then
		build.itemsTab:CopyAnointsAndEldritchImplicits(item, main.migrateEldritchImplicits, false)
	elseif build.itemsTab.CopyAnointsAndAugments then
		-- PoE2: anoint only; the checked item keeps its own runes
		build.itemsTab:CopyAnointsAndAugments(item, false, false)
	end
	item:NormaliseQuality()
	item:BuildModList()
	return item
end

-- Compare the item against the active item set, the same way PoB's tooltip does
local function compareItem(itemText)
	local itemsTab = build.itemsTab
	local item = parseItem(itemText)

	-- Collect what PoB would show in the tooltip. Capture the raw outputs as
	-- well so the panel can show a compact numeric summary.
	local lines = { }
	local tooltip = {
		AddLine = function(_, _, text)
			table.insert(lines, text)
		end,
		AddSeparator = function() end,
	}
	local compares = { }
	local origAddCompares = build.AddStatComparesToTooltip
	build.AddStatComparesToTooltip = function(self, tt, baseOutput, compareOutput, header, ...)
		local firstLine = #lines + 1
		local count = origAddCompares(self, tt, baseOutput, compareOutput, header, ...)
		local entry = {
			header = stripColours(header):gsub("^%s+", ""):gsub("%s+$", ""),
			summary = summarise(baseOutput, compareOutput),
			lines = { },
		}
		for i = firstLine, #lines do
			local text = lines[i]
			local colour = text:match("^%^x(%x%x%x%x%x%x)")
			table.insert(entry.lines, {
				text = stripColours(text),
				positive = colour == colorCodes.POSITIVE:sub(3) or nil,
				negative = colour == colorCodes.NEGATIVE:sub(3) or nil,
			})
		end
		-- The header line itself is included in lines by PoB; drop it from the list
		if count > 0 and entry.lines[1] and not entry.lines[1].positive and not entry.lines[1].negative then
			table.remove(entry.lines, 1)
		end
		table.insert(compares, entry)
		return count
	end
	local ok, err
	local wholeTooltip = not itemsTab.AddItemStatDifferences
	if wholeTooltip then
		-- PoE2's PoB has no separate stat-differences step: run its whole item
		-- tooltip (stat differences on) and keep only the compares it adds
		setmetatable(tooltip, { __index = function(_, key)
			if type(key) == "string" and key:match("^%u") then return function() end end
		end })
		local showDiff = itemsTab.showStatDifferences
		itemsTab.showStatDifferences = true
		ok, err = pcall(itemsTab.AddItemTooltip, itemsTab, tooltip, item, nil)
		itemsTab.showStatDifferences = showDiff
	else
		ok, err = pcall(itemsTab.AddItemStatDifferences, itemsTab, tooltip, item, item.base)
	end
	build.AddStatComparesToTooltip = origAddCompares
	if not ok then
		error(err)
	end

	-- Flasks don't go through AddStatComparesToTooltip; return their lines as-is
	local extraLines = { }
	if #compares == 0 and not wholeTooltip then
		for _, text in ipairs(lines) do
			table.insert(extraLines, { text = stripColours(text) })
		end
	end

	return item, compares, extraLines
end

function handlers.impact(req)
	if not loaded then
		error("No build loaded")
	end
	if type(req.item) ~= "string" or req.item == "" then
		error("impact needs 'item' (the item text copied from the game)")
	end
	local itemText = req.item:gsub("\r\n", "\n")

	-- Compare against whichever loadout is active first, so each request costs
	-- at most one switch (and one recalculation).
	local sets = { { key = "build", loadout = buildLoadout } }
	if liveLoadout then
		local live = { key = "live", loadout = liveLoadout }
		if activeLoadout == liveLoadout then
			table.insert(sets, 1, live)
		else
			table.insert(sets, live)
		end
	end

	local reply = { }
	for _, set in ipairs(sets) do
		local ok, item, compares, extraLines = pcall(function()
			useLoadout(set.loadout)
			return compareItem(itemText)
		end)
		if set.key == "build" then
			if not ok then
				error(item, 0)
			end
			reply.item = {
				name = item.name,
				rarity = item.rarity,
				baseName = item.baseName,
				type = item.base.type,
			}
			reply.compares = compares
			reply.lines = extraLines
		elseif ok then
			reply.equipped = { compares = compares, lines = extraLines, info = liveInfo }
		else
			reply.equippedError = tostring(item)
		end
	end
	return reply
end

-- Build gear panel: the build's own items (active item set), one entry per
-- filled slot, with the mod lines PoB shows and the item written out in the
-- game's Ctrl+C format so the overlay can price-check it or build a trade
-- search from it.

-- Game's "Rarity:" values; PoB calls foil uniques RELIC
local gameRarity = {
	NORMAL = "Normal",
	MAGIC = "Magic",
	RARE = "Rare",
	UNIQUE = "Unique",
	RELIC = "Unique",
}

-- Mod lines as PoB's tooltip shows them (ranges applied, variants honoured,
-- zero-value lines hidden). kind is used for the game-format suffix.
local function itemModLines(item)
	local out = { }
	local function add(list, kind)
		for _, modLine in ipairs(list or { }) do
			if item:GetModLineVariantCount(modLine) > 0 then
				local formatted = itemLib.formatModLine(modLine)
				if formatted then
					-- PoB wraps some long lines with \n; it reads them as one line (see getRangedModList)
					local text = stripColours(formatted):gsub("\n", " ")
					-- formatModLine may add "(Not supported in PoB yet)"; the game text must not have it
					local suffix = main.notSupportedTooltipText and stripColours(main.notSupportedTooltipText)
					if modLine.extra and suffix and suffix ~= "" and text:sub(-#suffix) == suffix then
						text = text:sub(1, -#suffix - 1)
					end
					table.insert(out, {
						text = text,
						kind = kind,
						crafted = modLine.crafted or nil,
						fractured = modLine.fractured or nil,
						prefix = modLine.prefix or nil,
						suffix = modLine.suffix or nil,
						unsupported = modLine.extra and true or nil,
					})
				end
			end
		end
	end
	add(item.enchantModLines, "enchant")
	add(item.scourgeModLines, "scourge")
	add(item.implicitModLines, "implicit")
	add(item.explicitModLines, "explicit")
	add(item.crucibleModLines, "crucible")
	return out
end

-- PoB tells some bases apart with a suffix the game doesn't use,
-- e.g. "Two-Toned Boots (Armour/Evasion)"
local function gameBaseName(item)
	return (item.baseName:gsub("%s+%b()$", ""))
end

-- The item in the game's Ctrl+C text format (what the overlay's parser and
-- PoB's own importer both read)
local function gameItemText(item, mods)
	local sections = { }
	local function section(lines)
		if #lines > 0 then
			table.insert(sections, table.concat(lines, "\n"))
		end
	end
	local rarity = gameRarity[item.rarity] or "Rare"
	local plate = { "Item Class: " .. tostring(item.base and item.base.type or item.type or ""), "Rarity: " .. rarity }
	if item.title and (rarity == "Rare" or rarity == "Unique") then
		table.insert(plate, item.title)
		table.insert(plate, gameBaseName(item))
	elseif rarity == "Magic" then
		table.insert(plate, (item.namePrefix or "") .. gameBaseName(item) .. (item.nameSuffix or ""))
	else
		table.insert(plate, gameBaseName(item))
	end
	section(plate)

	local props = { }
	if item.quality and item.quality > 0 then
		table.insert(props, "Quality: +" .. item.quality .. "% (augmented)")
	end
	-- Defences as the game shows them; PoB also uses them to tell Two-Toned Boots apart
	if item.armourData then
		for _, def in ipairs({ { "Armour", "Armour" }, { "Evasion", "Evasion Rating" }, { "EnergyShield", "Energy Shield" }, { "Ward", "Ward" } }) do
			local value = item.armourData[def[1]]
			if value and value > 0 then
				table.insert(props, def[2] .. ": " .. math.floor(value + 0.5))
			end
		end
	end
	section(props)
	if item.sockets and #item.sockets > 0 then
		local line = "Sockets: "
		for i, socket in ipairs(item.sockets) do
			line = line .. socket.color
			if item.sockets[i + 1] then
				line = line .. (socket.group == item.sockets[i + 1].group and "-" or " ")
			end
		end
		section({ line })
	end
	if item.itemLevel then
		section({ "Item Level: " .. item.itemLevel })
	end

	-- Advanced copy format (Ctrl+Alt+C): the overlay's parser needs a
	-- "{ ... }" header before each implicit/explicit, plain lines aren't read
	local byKind = { enchant = { }, scourge = { }, implicit = { }, explicit = { } }
	local isUnique = rarity == "Unique"
	for _, mod in ipairs(mods) do
		local list = byKind[mod.kind]
		if list then
			if mod.kind == "enchant" then
				table.insert(list, mod.text .. " (enchant)")
			elseif mod.kind == "scourge" then
				table.insert(list, mod.text .. " (scourge)")
			else
				local header
				if mod.kind == "implicit" then
					header = "Implicit Modifier"
				elseif mod.fractured then
					header = mod.suffix and "Fractured Suffix Modifier" or "Fractured Prefix Modifier"
				elseif mod.crafted then
					header = mod.suffix and "Master Crafted Suffix Modifier" or "Master Crafted Prefix Modifier"
				elseif isUnique then
					header = "Unique Modifier"
				elseif mod.prefix then
					header = "Prefix Modifier"
				elseif mod.suffix then
					header = "Suffix Modifier"
				else
					header = "Modifier"
				end
				table.insert(list, "{ " .. header .. " }")
				table.insert(list, mod.text)
			end
		end
	end
	section(byKind.enchant)
	section(byKind.scourge)
	section(byKind.implicit)
	section(byKind.explicit)

	local influences = { }
	for _, info in ipairs(itemLib.influenceInfo and itemLib.influenceInfo.all or { }) do
		if item[info.key] then
			table.insert(influences, info.display .. " Item")
		end
	end
	section(influences)
	if item.split then
		section({ "Split" })
	end
	if item.mirrored then
		section({ "Mirrored" })
	end
	if item.corrupted or item.scourge then
		section({ "Corrupted" })
	end
	return table.concat(sections, "\n--------\n") .. "\n"
end

local function slotGroup(slot)
	if slot.nodeId then
		return "jewel"
	elseif slot.slotName:match("Abyssal") then
		return "abyss"
	elseif slot.slotName:match("^Flask") then
		return "flask"
	elseif slot.weaponSet == 2 then
		return "swap"
	end
	return "gear"
end

function handlers.gear()
	if not loaded then
		error("No build loaded")
	end
	-- The build's own item set, never the live character's
	useLoadout(buildLoadout)
	local itemsTab = build.itemsTab
	local itemSet = itemsTab.activeItemSet
	local spec = build.spec
	local out = { }
	for _, slot in ipairs(itemsTab.orderedSlots) do
		local itemId
		if slot.nodeId then
			if spec and spec.allocNodes[slot.nodeId] then
				itemId = spec.jewels[slot.nodeId]
			end
		elseif not slot.inactive and itemSet[slot.slotName] then
			itemId = itemSet[slot.slotName].selItemId
		end
		local item = itemId and itemId ~= 0 and itemsTab.items[itemId]
		if item and item.base then
			local mods = itemModLines(item)
			local rarity = gameRarity[item.rarity] or item.rarity
			local isUnique = rarity == "Unique"
			table.insert(out, {
				slot = slot.slotName,
				label = slot.nodeId and "Jewel" or slot.label,
				group = slotGroup(slot),
				active = (slot.slotName:match("^Flask") and itemSet[slot.slotName] and itemSet[slot.slotName].active) or nil,
				name = item.name,
				title = item.title,
				baseName = item.baseName,
				rarity = rarity,
				type = item.base.type,
				itemLevel = item.itemLevel,
				quality = item.quality,
				corrupted = item.corrupted or nil,
				mods = mods,
				-- What GGG's in-game market search box accepts: names and base types only
				searchText = (isUnique and item.title) or gameBaseName(item),
				text = gameItemText(item, mods),
			})
		end
	end
	return {
		build = buildInfo(),
		itemSet = itemSet.title or "Default",
		items = out,
	}
end

-- Loadouts: which tree / item set / skill set of the build the overlay
-- compares against. PoB's named loadouts (the dropdown at the top of the PoB
-- window) are offered too. The live character's hidden sets are never listed.

local noSync = function() end

-- PoB's own loadout list, computed the same way as its dropdown
local function namedLoadouts()
	local names = { }
	local control = build.controls and build.controls.buildLoadouts
	if not control then
		return names
	end
	build.SyncLoadouts = origSyncLoadouts
	local ok, err = pcall(origSyncLoadouts, build)
	build.SyncLoadouts = noSync
	if not ok then
		logErr("SyncLoadouts failed: " .. tostring(err))
		return names
	end
	for _, value in ipairs(control.list or { }) do
		-- PoB marks its own menu entries (New Loadout, Sync, ...) with ^7^7
		if type(value) == "string" and not value:match("^%^7%^7") and value ~= "Live character" then
			table.insert(names, value)
		end
	end
	return names
end

local function loadoutInfo()
	local treeTab, itemsTab, skillsTab = build.treeTab, build.itemsTab, build.skillsTab
	local live = liveLoadout or { }
	local trees, itemSets, skillSets = { }, { }, { }
	for index, spec in ipairs(treeTab.specList) do
		if index ~= live.spec or index == buildLoadout.spec then
			table.insert(trees, { id = index, title = spec.title or "Default" })
		end
	end
	for _, id in ipairs(itemsTab.itemSetOrderList) do
		if itemsTab.itemSets[id] and (id ~= live.itemSet or id == buildLoadout.itemSet) then
			table.insert(itemSets, { id = id, title = itemsTab.itemSets[id].title or "Default" })
		end
	end
	for _, id in ipairs(skillsTab.skillSetOrderList) do
		if skillsTab.skillSets[id] and (id ~= live.skillSet or id == buildLoadout.skillSet) then
			table.insert(skillSets, { id = id, title = skillsTab.skillSets[id].title or "Default" })
		end
	end
	local named = namedLoadouts()
	-- The named loadout that matches the active sets (PoB names loadouts after the tree)
	local treeTitle = treeTab.specList[buildLoadout.spec] and treeTab.specList[buildLoadout.spec].title or "Default"
	local activeNamed
	for _, name in ipairs(named) do
		if name == treeTitle or (name:match("%{(%w+)%}") and treeTitle:find("{" .. name:match("%{(%w+)%}"), 1, true)) then
			activeNamed = name
			break
		end
	end
	return {
		trees = trees,
		itemSets = itemSets,
		skillSets = skillSets,
		named = named,
		active = {
			spec = buildLoadout.spec,
			itemSet = buildLoadout.itemSet,
			skillSet = buildLoadout.skillSet,
			named = activeNamed,
		},
	}
end

function handlers.loadouts()
	if not loaded then
		error("No build loaded")
	end
	useLoadout(buildLoadout)
	return { loadouts = loadoutInfo(), build = buildInfo() }
end

-- {"cmd":"setLoadout","named":"Mapping"} or {"cmd":"setLoadout","spec":2,"itemSet":3,"skillSet":1}
-- Only for this PoB process: the build file is never written. Drops the live
-- character's loadout (its sets were made next to the old ones), so send
-- "equipped" again afterwards.
function handlers.setLoadout(req)
	if not loaded then
		error("No build loaded")
	end
	clearLive()
	useLoadout(buildLoadout)
	local treeTab, itemsTab, skillsTab = build.treeTab, build.itemsTab, build.skillsTab
	if type(req.named) == "string" and req.named ~= "" then
		local found = false
		for _, name in ipairs(namedLoadouts()) do
			if name == req.named then
				found = true
			end
		end
		if not found then
			error("Loadout not found in this build: " .. req.named)
		end
		local ok, err = pcall(build.controls.buildLoadouts.selFunc, 1, req.named)
		build.SyncLoadouts = noSync
		if not ok then
			error(err, 0)
		end
	else
		local spec, itemSet, skillSet = tonumber(req.spec), tonumber(req.itemSet), tonumber(req.skillSet)
		if spec and treeTab.specList[spec] and spec ~= treeTab.activeSpec then
			treeTab:SetActiveSpec(spec)
		end
		if itemSet and itemsTab.itemSets[itemSet] and itemSet ~= itemsTab.activeItemSetId then
			itemsTab:SetActiveItemSet(itemSet)
		end
		if skillSet and skillsTab.skillSets[skillSet] and skillSet ~= skillsTab.activeSkillSetId then
			skillsTab:SetActiveSkillSet(skillSet)
		end
	end
	build.SyncLoadouts = noSync
	recalculate()
	if build.mainSocketGroup > #skillsTab.socketGroupList then
		build.mainSocketGroup = build.importTab:GuessMainSocketGroup()
		recalculate()
	end
	buildLoadout = captureLoadout()
	activeLoadout = buildLoadout
	local info = buildInfo()
	buildMainSkill = info.mainSkill
	return { loadouts = loadoutInfo(), build = info }
end

-- Gems menu: the build's socket groups (gems, levels, quality) and, when the
-- live character was sent with skills, the character's socket groups too.
-- Comparing them is left to the overlay.
local function socketGroups(loadout)
	useLoadout(loadout)
	local out = { }
	for index, group in ipairs(build.skillsTab.socketGroupList) do
		local gems = { }
		for gemIndex, gem in ipairs(group.gemList or { }) do
			local data = gem.gemData
			local name = (data and data.name) or gem.nameSpec
			if name and name ~= "" then
				local effect = gem.grantedEffect or (data and data.grantedEffect)
				table.insert(gems, {
					-- position in PoB's gem list (Loot Goblin's gem edits)
					index = gemIndex,
					name = name,
					level = gem.level,
					quality = gem.quality,
					enabled = gem.enabled ~= false,
					support = (effect and effect.support) and true or false,
					-- Gem tag colour: str / dex / int
					colour = data and data.grantedEffect and data.grantedEffect.color or nil,
				})
			end
		end
		if #gems > 0 then
			table.insert(out, {
				index = index,
				label = (group.label and group.label:match("%S")) and group.label or nil,
				slot = group.slot,
				-- Skills granted by items (e.g. a unique's skill) can't be socketed
				source = group.source,
				enabled = group.enabled ~= false,
				main = index == build.mainSocketGroup or nil,
				fullDPS = group.includeInFullDPS or nil,
				gems = gems,
			})
		end
	end
	return out
end

-- Gear in the loadout's item set (no flasks or jewels): slot, item name and sockets
-- in the game's notation ("R-G-B W": "-" = linked; "" = no sockets). Weapon swap included.
local function socketedItems(loadout)
	useLoadout(loadout)
	local itemsTab = build.itemsTab
	local itemSet = itemsTab.activeItemSet
	local out = { }
	for _, slot in ipairs(itemsTab.orderedSlots) do
		if not slot.nodeId and not slot.slotName:match("^Flask") and itemSet[slot.slotName] then
			local itemId = itemSet[slot.slotName].selItemId
			local item = itemId and itemId ~= 0 and itemsTab.items[itemId]
			if item and item.base then
				local parts = { }
				local sockets = item.sockets or { }
				for i, socket in ipairs(sockets) do
					parts[#parts + 1] = socket.color
					local nextSocket = sockets[i + 1]
					if nextSocket then
						parts[#parts + 1] = (nextSocket.group == socket.group) and "-" or " "
					end
				end
				table.insert(out, {
					slot = slot.slotName,
					name = (item.title and item.title ~= "" and item.title) or item.name or item.baseName,
					baseName = item.baseName,
					sockets = table.concat(parts),
				})
			end
		end
	end
	return out
end

-- Tree tab: the nodes that matter in the loadout's passive tree. Small passives
-- are only counted. Masteries carry the chosen effect.
local treeOrder = { Keystone = 1, Ascendancy = 2, Notable = 3, Mastery = 4, Socket = 5 }
local function treeSummary(loadout)
	useLoadout(loadout)
	local spec = build.spec
	local used, ascUsed = spec:CountAllocNodes()
	local nodes = { }
	for id, node in pairs(spec.allocNodes) do
		local t = node.type
		local kind
		if node.ascendancyName then
			kind = (t == "Notable") and "Ascendancy" or nil
		elseif t == "Keystone" or t == "Notable" or t == "Mastery" or t == "Socket" then
			kind = t
		end
		if kind then
			local entry = { id = id, name = node.dn, type = kind }
			if t == "Mastery" then
				local effectId = spec.masterySelections and spec.masterySelections[id]
				local effect = effectId and spec.tree.masteryEffects and spec.tree.masteryEffects[effectId]
				if effect and effect.sd then
					entry.effect = table.concat(effect.sd, " / ")
				end
			end
			-- Cluster jewel notables live on generated nodes
			if node.expansionJewel or (type(id) == "number" and id >= 65536) then
				entry.cluster = true
			end
			table.insert(nodes, entry)
		end
	end
	table.sort(nodes, function(a, b)
		if a.type ~= b.type then
			return (treeOrder[a.type] or 9) < (treeOrder[b.type] or 9)
		end
		return tostring(a.name) < tostring(b.name)
	end)
	return {
		points = used,
		ascendancyPoints = ascUsed,
		className = spec.curClassName,
		ascendancy = spec.curAscendClassName ~= "None" and spec.curAscendClassName or nil,
		nodes = nodes,
	}
end

function handlers.tree()
	if not loaded then
		error("No build loaded")
	end
	local reply = { build = buildInfo() }
	reply.tree = treeSummary(buildLoadout)
	if liveLoadout and liveInfo and liveInfo.tree then
		reply.live = treeSummary(liveLoadout)
		reply.live.level = liveInfo.level
		reply.character = liveInfo.character
	end
	useLoadout(buildLoadout)
	return reply
end

-- Tree map (Loot Goblin window): the whole passive tree as PoB lays it out,
-- plus which nodes the build's loadout and the live character allocate.
-- Layout per tree version (the overlay caches it); generated cluster jewel
-- nodes and proxy groups are left out.
local mapKind = { Normal = 0, Notable = 1, Keystone = 2, Mastery = 3, Socket = 4, ClassStart = 5, AscendClassStart = 6 }
local function treeLayout(tree)
	local nodes, groups, links = { }, { }, { }
	local usedGroups = { }
	for id, node in pairs(tree.nodes) do
		if type(id) == "number" and id < 65536 and node.group and node.x and not node.isProxy and not node.group.isProxy
			and not node.isBlighted then
			local stats = { }
			for _, line in ipairs(node.sd or { }) do
				table.insert(stats, line)
			end
			table.insert(nodes, {
				id, math.floor(node.x + 0.5), math.floor(node.y + 0.5),
				mapKind[node.type] or 0, node.g, node.o or 0,
				node.dn or "", node.ascendancyName or false, stats,
			})
			usedGroups[node.g] = node.group
		end
	end
	for g, group in pairs(usedGroups) do
		groups[tostring(g)] = { math.floor(group.x + 0.5), math.floor(group.y + 0.5) }
	end
	for id, node in pairs(tree.nodes) do
		if type(id) == "number" and id < 65536 and node.group and not node.isProxy and not node.group.isProxy then
			-- PoE2's tree lists links as connections = { { id = n, orbit = r }, ... }
			local outIds = node.out
			if not outIds and node.connections then
				outIds = { }
				for _, connection in pairs(node.connections) do
					table.insert(outIds, connection.id)
				end
			end
			for _, otherId in pairs(outIds or { }) do
				otherId = tonumber(otherId)
				local other = otherId and tree.nodes[otherId]
				if other and other.group and not other.isProxy and not other.group.isProxy
					and node.type ~= "ClassStart" and other.type ~= "ClassStart"
					and node.type ~= "Mastery" and other.type ~= "Mastery"
					and node.ascendancyName == other.ascendancyName then
					table.insert(links, { id, otherId })
				end
			end
		end
	end
	local radii = { }
	for i, r in ipairs(tree.orbitRadii or { }) do
		radii[i] = r
	end
	return { nodes = nodes, groups = groups, links = links, orbitRadii = radii }
end

local function allocated(loadout)
	useLoadout(loadout)
	local spec = build.spec
	local ids, masteries = { }, { }
	local generated = 0
	for id, node in pairs(spec.allocNodes) do
		if type(id) == "number" and id < 65536 then
			table.insert(ids, id)
			if node.type == "Mastery" then
				local effectId = spec.masterySelections and spec.masterySelections[id]
				local effect = effectId and spec.tree.masteryEffects and spec.tree.masteryEffects[effectId]
				if effect and effect.sd then
					masteries[tostring(id)] = table.concat(effect.sd, " / ")
				end
			end
		else
			generated = generated + 1
		end
	end
	table.sort(ids)
	local used, ascUsed = spec:CountAllocNodes()
	return {
		ids = ids, masteries = masteries, clusterNodes = generated,
		points = used, ascendancyPoints = ascUsed,
		className = spec.curClassName,
		ascendancy = spec.curAscendClassName ~= "None" and spec.curAscendClassName or nil,
		treeVersion = spec.treeVersion,
	}
end

function handlers.treeMap(req)
	if not loaded then
		error("No build loaded")
	end
	local reply = { build = buildInfo() }
	reply.alloc = allocated(buildLoadout)
	local version = reply.alloc.treeVersion
	reply.version = version
	if req.haveVersion ~= version then
		reply.layout = treeLayout(build.spec.tree)
	end
	if liveLoadout and liveInfo and liveInfo.tree then
		reply.live = allocated(liveLoadout)
		reply.live.level = liveInfo.level
		reply.character = liveInfo.character
	end
	useLoadout(buildLoadout)
	return reply
end

function handlers.gems()
	if not loaded then
		error("No build loaded")
	end
	local reply = { build = buildInfo() }
	reply.groups = socketGroups(buildLoadout)
	reply.items = socketedItems(buildLoadout)
	if liveLoadout and liveInfo and liveInfo.skills then
		reply.live = socketGroups(liveLoadout)
		reply.liveItems = socketedItems(liveLoadout)
		reply.character = liveInfo.character
	end
	useLoadout(buildLoadout)
	return reply
end

-- Levelling planner (Loot Goblin window, "Next" tab). No live character data:
-- the overlay sends the character level (Client.txt "is now level N") and the
-- quest passive points so far (campaign guide). Trees whose names carry a level
-- ("Level 30", "lvl 30", "Lv. 30") are the levelling steps; the step for the
-- character is the first one at or above its level. The order to take nodes is
-- worked out from the previous step's tree (or the class start): nearest
-- notable / keystone / jewel socket first, with the small passives on the way.
local function titleLevel(title)
	local t = tostring(title or ""):lower()
	local n = t:match("level%s*(%d+)") or t:match("lvl%.?%s*(%d+)") or t:match("lv%.?%s*(%d+)")
	n = tonumber(n)
	if n and n >= 1 and n <= 100 then
		return n
	end
end

local planKindRank = { Keystone = 1, Notable = 2, Socket = 3 }

local function isTreePoint(node)
	return not node.ascendancyName and node.type ~= "ClassStart" and node.type ~= "AscendClassStart"
end

-- Order to allocate the target spec's nodes, starting from haveIds (a set).
local function allocationOrder(spec, haveIds)
	local have, remaining = { }, { }
	local startId = spec.curClass and spec.curClass.startNodeId
	if startId then
		have[startId] = true
	end
	for id in pairs(haveIds) do
		if spec.allocNodes[id] then
			have[id] = true
		end
	end
	local masteries = { }
	local left = 0
	for id, node in pairs(spec.allocNodes) do
		if isTreePoint(node) and not have[id] then
			if node.type == "Mastery" then
				table.insert(masteries, node)
			else
				remaining[id] = node
				left = left + 1
			end
		end
	end
	local order = { }
	-- Deathloom fork (Gerhard 20 Nov 2026: the order hopped between branches): the last
	-- passive added; a next target that grows from near it costs less than one on the
	-- far side of the tree (up to 1.5 extra steps), so a branch is usually finished first
	local last
	local function linksOf(id)
		local node = spec.nodes[id] or spec.allocNodes[id]
		return node and node.linked or { }
	end
	while left > 0 do
		-- how far each passive we have is from the last one added (through passives we have)
		local near = { }
		if last then
			near[last] = 0
			local q, h = { last }, 1
			while q[h] do
				local id = q[h]
				h = h + 1
				for _, other in ipairs(linksOf(id)) do
					if have[other.id] and near[other.id] == nil then
						near[other.id] = near[id] + 1
						table.insert(q, other.id)
					end
				end
			end
		end
		-- BFS over the target tree from everything we have
		local dist, parent, root, queue, head = { }, { }, { }, { }, 1
		for id in pairs(have) do
			dist[id] = 0
			root[id] = id
			table.insert(queue, id)
		end
		local best, bestScore
		while queue[head] do
			local id = queue[head]
			head = head + 1
			for _, other in ipairs(linksOf(id)) do
				local oid = other.id
				if remaining[oid] and dist[oid] == nil then
					dist[oid] = dist[id] + 1
					parent[oid] = id
					root[oid] = root[id]
					table.insert(queue, oid)
					local rank = planKindRank[other.type] or 9
					local away = last and math.min(near[root[oid]] or 15, 15) or 0
					local score = dist[oid] * 10 + rank + away
					if rank < 9 and (not bestScore or score < bestScore) then
						best, bestScore = oid, score
					end
				end
			end
		end
		if not best then
			-- only small passives left: nearest first
			for id, d in pairs(dist) do
				if remaining[id] and (not bestScore or d < bestScore or (d == bestScore and id < best)) then
					best, bestScore = id, d
				end
			end
		end
		if not best then
			break -- the rest isn't connected (shouldn't happen in a valid tree)
		end
		local path = { }
		local id = best
		while id and not have[id] do
			table.insert(path, 1, id)
			id = parent[id]
		end
		for _, pid in ipairs(path) do
			have[pid] = true
			remaining[pid] = nil
			left = left - 1
			table.insert(order, spec.allocNodes[pid])
		end
		last = best
	end
	-- unreachable leftovers keep a stable order
	local rest = { }
	for _, node in pairs(remaining) do
		table.insert(rest, node)
	end
	table.sort(rest, function(a, b) return a.id < b.id end)
	for _, node in ipairs(rest) do
		table.insert(order, node)
	end
	-- a mastery can only be taken once a notable of its group is allocated
	-- (a small passive of the group isn't enough)
	for _, mastery in ipairs(masteries) do
		local at = #order
		for id in pairs(haveIds) do
			local node = spec.allocNodes[id]
			if node and node.g == mastery.g and node.type == "Notable" then
				at = 0
			end
		end
		for i, node in ipairs(at > 0 and order or { }) do
			if node.g == mastery.g and node.type == "Notable" then
				at = i
				break
			end
		end
		table.insert(order, at + 1, mastery)
	end
	return order
end

local function planNode(spec, node)
	local entry = { id = node.id, name = node.dn, type = node.type }
	if node.type == "Mastery" then
		local effectId = spec.masterySelections and spec.masterySelections[node.id]
		local effect = effectId and spec.tree.masteryEffects and spec.tree.masteryEffects[effectId]
		if effect and effect.sd then
			entry.effect = table.concat(effect.sd, " / ")
		end
	end
	if node.type == "Normal" or node.type == "Socket" then
		entry.stats = table.concat(node.sd or { }, " / ")
	end
	return entry
end

local function planGems(skillSet)
	local out = { }
	for groupIndex, group in ipairs(skillSet and skillSet.socketGroupList or { }) do
		if group.enabled ~= false and not group.source then
			for _, gem in ipairs(group.gemList or { }) do
				local data = gem.gemData
				local effect = gem.grantedEffect or (data and data.grantedEffect)
				local name = (data and data.name) or gem.nameSpec
				if name and name ~= "" and gem.enabled ~= false then
					local levels = effect and effect.levels
					-- the level the build has the gem at (e.g. Clarity 5 = keep it there)
					local gemLevel = tonumber(gem.level) or 1
					local maxLevel = (data and data.naturalMaxLevel) or 20
					table.insert(out, {
						name = name,
						reqLevel = (levels and levels[1] and levels[1].levelRequirement) or 1,
						level = gemLevel,
						maxLevel = maxLevel,
						-- character level needed for the gem at the build's level
						levelReq = (levels and levels[gemLevel] and levels[gemLevel].levelRequirement) or nil,
						support = (effect and effect.support) and true or false,
						colour = effect and effect.color or nil,
						group = (group.label and group.label:match("%S")) and group.label or nil,
						-- Deathloom fork: which link group (labels are often empty)
						groupId = groupIndex,
						slot = group.slot,
					})
				end
			end
		end
	end
	return out
end

-- the skill set that goes with a tree: same title, else same level in the title
local function skillSetFor(title, level)
	local skillsTab = build.skillsTab
	local byLevel
	for _, id in ipairs(skillsTab.skillSetOrderList) do
		local set = skillsTab.skillSets[id]
		if set then
			if (set.title or "Default") == title then
				return set, id
			end
			if level and not byLevel and titleLevel(set.title) == level then
				byLevel = id
			end
		end
	end
	if byLevel then
		return skillsTab.skillSets[byLevel], byLevel
	end
end

-- {"cmd":"plan","level":24,"questPoints":5}
function handlers.plan(req)
	if not loaded then
		error("No build loaded")
	end
	useLoadout(buildLoadout)
	local treeTab = build.treeTab
	local level = math.max(1, math.min(100, math.floor(tonumber(req.level) or 1)))
	local questPoints = math.max(0, math.min(30, math.floor(tonumber(req.questPoints) or 0)))
	local phases = { }
	for index, spec in ipairs(treeTab.specList) do
		local l = titleLevel(spec.title)
		if l and (not liveLoadout or index ~= liveLoadout.spec) then
			table.insert(phases, { spec = index, level = l, title = spec.title or "Default" })
		end
	end
	table.sort(phases, function(a, b)
		if a.level ~= b.level then return a.level < b.level end
		return a.spec < b.spec
	end)
	-- the loadout picked in the overlay is the end goal when its tree has no level
	local selected = buildLoadout.spec
	if not titleLevel(treeTab.specList[selected] and treeTab.specList[selected].title) then
		table.insert(phases, { spec = selected, title = treeTab.specList[selected].title or "Default" })
	end
	local current = #phases
	for i, phase in ipairs(phases) do
		if not phase.level or phase.level >= level then
			current = i
			break
		end
	end
	local phase = phases[current]
	local spec = treeTab.specList[phase.spec]
	local previous = phases[current - 1]
	local base = { }
	local refund = { }
	if previous then
		local prevSpec = treeTab.specList[previous.spec]
		for id, node in pairs(prevSpec.allocNodes) do
			if isTreePoint(node) then
				if spec.allocNodes[id] then
					base[id] = true
				else
					table.insert(refund, planNode(prevSpec, node))
				end
			end
		end
	end
	local kept = 0
	local keptIds = { }
	for id in pairs(base) do
		kept = kept + 1
		table.insert(keptIds, id)
	end
	table.sort(keptIds)
	local order = allocationOrder(spec, base)
	local available = level - 1 + questPoints
	local taken = math.max(0, math.min(#order, available - kept))
	local nodes = { }
	for _, node in ipairs(order) do
		table.insert(nodes, planNode(spec, node))
	end
	-- ascendancy: what this tree adds over the previous one
	local ascendancy = { }
	local prevAsc = previous and treeTab.specList[previous.spec].allocNodes or { }
	for id, node in pairs(spec.allocNodes) do
		if node.ascendancyName and node.type == "Notable" and not node.isMultipleChoiceOption and not prevAsc[id] then
			table.insert(ascendancy, { id = id, name = node.dn })
		end
	end
	table.sort(ascendancy, function(a, b) return a.name < b.name end)
	local skillSet, skillSetId = skillSetFor(phase.title, phase.level)
	local prevSkillSet = previous and skillSetFor(previous.title, previous.level)
	local nextPhase = phases[current + 1]
	local nextSkillSet = nextPhase and skillSetFor(nextPhase.title, nextPhase.level)
	if not skillSet then
		skillSetId = buildLoadout.skillSet
		skillSet = build.skillsTab.skillSets[skillSetId]
	end
	local list = { }
	for _, p in ipairs(phases) do
		table.insert(list, { title = p.title, level = p.level })
	end
	return {
		build = buildInfo(),
		level = level,
		questPoints = questPoints,
		available = available,
		phases = list,
		phase = current,
		className = spec.curClassName,
		ascendancyClass = spec.curAscendClassName ~= "None" and spec.curAscendClassName or nil,
		kept = kept,
		keptIds = keptIds,
		taken = taken,
		order = nodes,
		refund = refund,
		ascendancy = ascendancy,
		skillSet = skillSet and (skillSet.title or "Default") or nil,
		gems = planGems(skillSet),
		previousGems = prevSkillSet and prevSkillSet ~= skillSet and planGems(prevSkillSet) or nil,
		-- gems of the next levelling step (swap them in when the character passes this step's level)
		nextGems = nextSkillSet and nextSkillSet ~= skillSet and planGems(nextSkillSet) or nil,
		nextSkillSet = nextSkillSet and nextSkillSet ~= skillSet and (nextSkillSet.title or "Default") or nil,
		-- Configuration tab: "None" (kill all), "Oak", "Kraityn", "Alira"
		bandit = build.configTab.input.bandit or "None",
	}
end

---------------------------------------------------------------------------
-- Loot Goblin: edit loadouts from the Loot Goblin window.
-- {"cmd":"edit","path":"...xml","ops":[...]} loads the build file fresh,
-- applies the edits the same way PoB's own Copy / Rename / Delete buttons,
-- skill gem fields and tree clicks do, and returns the build as PoB would
-- save it ({ xml }). The overlay writes the file (keeping a backup) and loads
-- it again. Ops:
--   { op="renameSet", kind="tree"|"items"|"skills", id, title }
--   { op="copySet", kind, id, title }       -> copy added at the end
--   { op="deleteSet", kind, id }            (never the last one)
--   { op="newLoadout", spec, itemSet, skillSet, title }  -> copies of all three, same title
--   { op="gem", skillSet, group, gem, enabled?, level?, quality? }
--   { op="group", skillSet, group, enabled }
--   { op="node", spec, id, alloc=true|false }
---------------------------------------------------------------------------
local function cleanTitle(title)
	if type(title) ~= "string" then
		error("A name is needed")
	end
	title = title:gsub("[%c]", " "):gsub("^%s+", ""):gsub("%s+$", "")
	if title == "" then
		error("A name is needed")
	end
	return title:sub(1, 100)
end

local function indexOf(list, value)
	for i, v in ipairs(list) do
		if v == value then
			return i
		end
	end
end

local function editSpec(id)
	local spec = build.treeTab.specList[tonumber(id) or -1]
	if not spec then
		error("Passive tree not found in this build")
	end
	return spec
end

local function editItemSet(id)
	local set = build.itemsTab.itemSets[tonumber(id) or -1]
	if not set then
		error("Item set not found in this build")
	end
	return set
end

local function editSkillSet(id)
	local set = build.skillsTab.skillSets[tonumber(id) or -1]
	if not set then
		error("Skill set not found in this build")
	end
	return set
end

local function copySpec(src, title)
	local treeTab = build.treeTab
	local newSpec = construct("PassiveSpec", build, src.treeVersion)
	newSpec.title = title or src.title
	newSpec.jewels = copyTable(src.jewels)
	newSpec:RestoreUndoState(src:CreateUndoState())
	newSpec:BuildClusterJewelGraphs()
	table.insert(treeTab.specList, newSpec)
	return #treeTab.specList
end

local function copyItemSet(src, title)
	local itemsTab = build.itemsTab
	local newSet = copyTable(src)
	newSet.id = 1
	while itemsTab.itemSets[newSet.id] do
		newSet.id = newSet.id + 1
	end
	newSet.title = title or src.title
	itemsTab.itemSets[newSet.id] = newSet
	table.insert(itemsTab.itemSetOrderList, newSet.id)
	return newSet.id
end

local function copySkillSet(src, title)
	local skillsTab = build.skillsTab
	local newSet = copyTable(src, true)
	newSet.socketGroupList = { }
	for _, group in ipairs(src.socketGroupList) do
		local newGroup = copyTable(group, true)
		newGroup.gemList = { }
		for gemIndex, gem in ipairs(group.gemList) do
			newGroup.gemList[gemIndex] = copyTable(gem, true)
		end
		table.insert(newSet.socketGroupList, newGroup)
	end
	newSet.id = 1
	while skillsTab.skillSets[newSet.id] do
		newSet.id = newSet.id + 1
	end
	newSet.title = title or src.title
	skillsTab.skillSets[newSet.id] = newSet
	table.insert(skillsTab.skillSetOrderList, newSet.id)
	return newSet.id
end

local editOps = { }

function editOps.renameSet(op)
	local title = cleanTitle(op.title)
	if op.kind == "tree" then
		editSpec(op.id).title = title
	elseif op.kind == "items" then
		editItemSet(op.id).title = title
	elseif op.kind == "skills" then
		editSkillSet(op.id).title = title
	else
		error("Unknown set kind")
	end
end

function editOps.copySet(op)
	local title = op.title and cleanTitle(op.title) or nil
	if op.kind == "tree" then
		return copySpec(editSpec(op.id), title)
	elseif op.kind == "items" then
		return copyItemSet(editItemSet(op.id), title)
	elseif op.kind == "skills" then
		return copySkillSet(editSkillSet(op.id), title)
	end
	error("Unknown set kind")
end

function editOps.deleteSet(op)
	if op.kind == "tree" then
		local treeTab = build.treeTab
		local spec = editSpec(op.id)
		if #treeTab.specList < 2 then
			error("A build needs at least one passive tree")
		end
		local index = indexOf(treeTab.specList, spec)
		table.remove(treeTab.specList, index)
		if index == treeTab.activeSpec then
			treeTab:SetActiveSpec(math.max(1, index - 1))
		else
			treeTab.activeSpec = indexOf(treeTab.specList, build.spec) or 1
		end
	elseif op.kind == "items" then
		local itemsTab = build.itemsTab
		local id = editItemSet(op.id).id
		if #itemsTab.itemSetOrderList < 2 then
			error("A build needs at least one item set")
		end
		local index = indexOf(itemsTab.itemSetOrderList, id)
		table.remove(itemsTab.itemSetOrderList, index)
		itemsTab.itemSets[id] = nil
		if id == itemsTab.activeItemSetId then
			itemsTab:SetActiveItemSet(itemsTab.itemSetOrderList[math.max(1, index - 1)])
		end
	elseif op.kind == "skills" then
		local skillsTab = build.skillsTab
		local id = editSkillSet(op.id).id
		if #skillsTab.skillSetOrderList < 2 then
			error("A build needs at least one skill set")
		end
		local index = indexOf(skillsTab.skillSetOrderList, id)
		table.remove(skillsTab.skillSetOrderList, index)
		skillsTab.skillSets[id] = nil
		if id == skillsTab.activeSkillSetId then
			skillsTab:SetActiveSkillSet(skillsTab.skillSetOrderList[math.max(1, index - 1)])
		end
	else
		error("Unknown set kind")
	end
end

-- PoB groups a tree, an item set and a skill set with the same name into a loadout
function editOps.newLoadout(op)
	local title = cleanTitle(op.title)
	return {
		spec = copySpec(editSpec(op.spec), title),
		itemSet = copyItemSet(editItemSet(op.itemSet), title),
		skillSet = copySkillSet(editSkillSet(op.skillSet), title),
	}
end

local function editGroup(op)
	local set = editSkillSet(op.skillSet)
	local group = set.socketGroupList[tonumber(op.group) or -1]
	if not group then
		error("Skill group not found")
	end
	return group
end

function editOps.group(op)
	local group = editGroup(op)
	if op.enabled ~= nil then
		group.enabled = op.enabled and true or false
	end
end

function editOps.gem(op)
	local group = editGroup(op)
	local gem = group.gemList[tonumber(op.gem) or -1]
	if not gem then
		error("Gem not found")
	end
	if op.enabled ~= nil then
		gem.enabled = op.enabled and true or false
	end
	if op.level ~= nil then
		local level = math.floor(tonumber(op.level) or 0)
		if level < 1 or level > 40 then
			error("Gem level must be 1-40")
		end
		gem.level = level
	end
	if op.quality ~= nil then
		local quality = math.floor(tonumber(op.quality) or -1)
		if quality < 0 or quality > 100 then
			error("Gem quality must be 0-100")
		end
		gem.quality = quality
	end
end

function editOps.node(op)
	local spec = editSpec(op.spec)
	local node = spec.nodes[tonumber(op.id) or -1]
	if not node then
		error("Passive not found in this tree version")
	end
	if node.type == "ClassStart" or node.type == "AscendClassStart" then
		error("Start nodes can't be changed")
	end
	spec:BuildAllDependsAndPaths()
	if op.alloc then
		if node.alloc then
			return
		end
		if node.type == "Mastery" then
			error("Pick a mastery's effect in Path of Building")
		end
		if node.ascendancyName and node.ascendancyName ~= spec.curAscendClassName then
			error("That passive is another ascendancy's")
		end
		if not node.path then
			error("That passive can't be reached from this tree")
		end
		spec:AllocNode(node)
	elseif node.alloc then
		spec:DeallocNode(node)
	end
end

function handlers.edit(req)
	if type(req.path) ~= "string" then
		error("edit needs the build's path")
	end
	if type(req.ops) ~= "table" or #req.ops == 0 or #req.ops > 200 then
		error("edit needs 1-200 ops")
	end
	-- fresh copy of the file: none of this process's loadout choices end up in it
	handlers.load({ path = req.path })
	local results = { }
	for i, op in ipairs(req.ops) do
		local fn = type(op) == "table" and editOps[op.op]
		if not fn then
			error("Unknown edit: " .. tostring(type(op) == "table" and op.op))
		end
		results[i] = fn(op) or false
	end
	local xml = build:SaveDB(build.buildName or "Build")
	if not xml then
		error("PoB couldn't save the build")
	end
	return { xml = xml, results = results }
end

-- Timeless jewel explorer (Orbhoarder window): what a Timeless Jewel with a
-- given seed and conqueror does to the passives around a socket. Uses PoB's
-- own conquest code (PassiveSpec:BuildAllDependsAndPaths and the jewel LUTs)
-- on a scratch tree of the latest version, so the build is never touched.
-- Abyss jewels (no radius) are left out.
local timelessJewels = {
	["Glorious Vanity"] = { type = 1, line = "Bathed in the blood of %d sacrificed in the name of %s", by = "Vaal",
		conquerors = { "Doryani", "Xibaqua", "Ahuana" } },
	["Lethal Pride"] = { type = 2, line = "Commanded leadership over %d warriors under %s", by = "Karui",
		conquerors = { "Kaom", "Rakiata", "Akoya" } },
	["Brutal Restraint"] = { type = 3, line = "Denoted service of %d dekhara in the akhara of %s", by = "Maraketh",
		conquerors = { "Asenath", "Nasima", "Balbala" } },
	["Militant Faith"] = { type = 4, line = "Carved to glorify %d new faithful converted by High Templar %s", by = "Templars",
		conquerors = { "Avarius", "Dominus", "Maxarius" } },
	["Elegant Hubris"] = { type = 5, line = "Commissioned %d coins to commemorate %s", by = "Eternal Empire",
		conquerors = { "Cadiro", "Victario", "Caspiro" }, seedStep = 20 },
	["Heroic Tragedy"] = { type = 6, line = "Remembrancing %d songworthy deeds by the line of %s", by = "Kalguur",
		conquerors = { "Vorana", "Uhtred", "Medved" } },
}
local timelessOrder = { "Glorious Vanity", "Lethal Pride", "Brutal Restraint", "Militant Faith", "Elegant Hubris", "Heroic Tragedy" }
local TEMP_ITEM_ID = 999999
local timelessSpec

local function scratchSpec()
	if not timelessSpec or timelessSpec.treeVersion ~= latestTreeVersion then
		timelessSpec = construct("PassiveSpec", build, latestTreeVersion)
	end
	return timelessSpec
end

local function largeRadiusIndex()
	for i, r in ipairs(data.jewelRadius) do
		if r.label == "Large" and r.inner == 0 then
			return i
		end
	end
	return 3
end

local function radiusSockets(spec)
	local sockets = { }
	local large = largeRadiusIndex()
	for id, node in pairs(spec.nodes) do
		if node.type == "Socket" and not (node.expansionJewel and node.expansionJewel.parent) and type(id) == "number" and id < 65536 and node.nodesInRadius then
			local inRadius = node.nodesInRadius[large] or { }
			local keystone
			local notables = { }
			for _, other in pairs(inRadius) do
				if other.type == "Keystone" and not other.ascendancyName then
					keystone = other.dn
				elseif other.type == "Notable" and not other.ascendancyName then
					table.insert(notables, other.dn)
				end
			end
			table.sort(notables)
			table.insert(sockets, {
				id = id, keystone = keystone, notables = notables,
				alloc = (build.spec and build.spec.allocNodes[id]) and true or false,
				x = math.floor(node.x + 0.5), y = math.floor(node.y + 0.5),
			})
		end
	end
	table.sort(sockets, function(a, b) return a.id < b.id end)
	return sockets
end

local function nodeStats(node)
	local stats = { }
	for _, line in ipairs(node.sd or { }) do
		local clean = stripColours(line):gsub("^%s+", ""):gsub("%s+$", "")
		if clean ~= "" then
			table.insert(stats, clean)
		end
	end
	return stats
end

-- Timeless jewel seed search (Orbhoarder "Find seeds"): which seeds give the
-- notables you want around a socket. What a notable turns into depends only on
-- the jewel type and seed (the conqueror only picks the keystone), so this
-- reads the same LUTs PassiveSpec uses (data.readLUT) for every seed, without
-- rebuilding the tree. Outcomes are named by the legion passive's name
-- (replacements) or its stat lines (additions); rolled values are left out.
local function additionLabel(addition)
	local lines = { }
	for _, line in ipairs(addition.sd or { }) do
		local clean = stripColours(line):gsub("^%s+", ""):gsub("%s+$", "")
		if clean ~= "" then
			table.insert(lines, clean)
		end
	end
	return table.concat(lines, " / ")
end

local function lutOutcome(legion, jewelType, tbl)
	local labels = { }
	local function addNode(index)
		local ln = legion.nodes[index]
		if ln and ln.dn then
			table.insert(labels, ln.dn)
		end
	end
	local function addAddition(id, seen)
		if seen and seen[id] then
			return
		end
		if seen then
			seen[id] = true
		end
		local add = legion.additions[id + 1]
		if add then
			local label = additionLabel(add)
			if label ~= "" then
				table.insert(labels, label)
			end
		end
	end
	if jewelType == 1 then
		local n = #tbl
		if n == 2 or n == 3 then
			addNode(tbl[1] + 1 - data.timelessJewelAdditions)
		elseif n == 6 or n == 8 then
			-- same rule as PassiveSpec: might or legacy of the vaal, plus the added stats
			local bias = 0
			for i = 1, n / 2 do
				bias = bias + (tbl[i] <= 21 and 1 or -1)
			end
			addNode(bias >= 0 and 77 or 78)
			local seen = { }
			for i = 1, n / 2 do
				addAddition(tbl[i], seen)
			end
		end
	else
		for _, id in ipairs(tbl) do
			if id >= data.timelessJewelAdditions then
				addNode(id + 1 - data.timelessJewelAdditions)
			else
				addAddition(id)
			end
		end
	end
	return labels
end

local MAX_WANTS = 10
local MAX_FOUND = 100

local function timelessFind(req, spec, j, reply)
	local socketId = tonumber(req.socket)
	local socket = socketId and spec.nodes[socketId]
	if not socket or socket.type ~= "Socket" or not socket.nodesInRadius then
		error("Pick a jewel socket")
	end
	local legion = spec.tree.legion
	local liveAlloc = build.spec and build.spec.allocNodes or { }
	local notables = { }
	for id in pairs(socket.nodesInRadius[largeRadiusIndex()] or { }) do
		local orig = spec.tree.nodes[id]
		if orig and orig.type == "Notable" and not orig.ascendancyName and data.nodeIDList[id] then
			table.insert(notables, { id = id, name = orig.dn, alloc = liveAlloc[id] and true or false })
		end
	end
	table.sort(notables, function(a, b) return a.name < b.name end)
	if #notables == 0 then
		error("No notables in this socket's radius")
	end

	local step = j.seedStep or 1
	local seedMin, seedMax = data.timelessJewelSeedMin[j.type], data.timelessJewelSeedMax[j.type]
	-- outcome labels per notable per seed, cached by LUT entry
	local cache = { }
	local function outcomes(seed, nodeId)
		local tbl = data.readLUT(seed, nodeId, j.type)
		local key = table.concat(tbl, ",")
		local labels = cache[key]
		if not labels then
			labels = lutOutcome(legion, j.type, tbl)
			cache[key] = labels
		end
		return labels
	end

	if req.find == "options" then
		-- every outcome each notable can get, with how many seeds give it
		local nodes = { }
		local anywhere = { }
		for _, n in ipairs(notables) do
			local counts = { }
			for s = seedMin, seedMax do
				for _, label in ipairs(outcomes(s * step, n.id)) do
					counts[label] = (counts[label] or 0) + 1
				end
			end
			local options = { }
			for label, seeds in pairs(counts) do
				table.insert(options, { label = label, seeds = seeds })
				anywhere[label] = (anywhere[label] or 0) + 1
			end
			table.sort(options, function(a, b) return a.label < b.label end)
			table.insert(nodes, { id = n.id, name = n.name, alloc = n.alloc, options = options })
		end
		local labels = { }
		for label, count in pairs(anywhere) do
			table.insert(labels, { label = label, nodes = count })
		end
		table.sort(labels, function(a, b) return a.label < b.label end)
		reply.options = { jewel = req.jewel, socket = socketId, nodes = nodes, labels = labels }
		return reply
	end

	-- find == "search": wants = { { label, node? , min? } }; node = that notable
	-- must get it, no node = count the notables in radius that get it (min 1)
	local wants = { }
	local byId = { }
	for _, n in ipairs(notables) do
		byId[n.id] = n
	end
	for _, w in ipairs(type(req.wants) == "table" and req.wants or { }) do
		if #wants >= MAX_WANTS then
			break
		end
		local label = type(w) == "table" and type(w.label) == "string" and w.label or nil
		local node = type(w) == "table" and tonumber(w.node) or nil
		if label and label ~= "" and (not node or byId[node]) then
			local min = math.max(1, math.min(tonumber(w.min) or 1, #notables))
			table.insert(wants, { label = label, node = node, min = math.floor(min) })
		end
	end
	if #wants == 0 then
		error("Pick at least one passive or stat you want")
	end

	local found = { }
	local complete = 0
	for s = seedMin, seedMax do
		local seed = s * step
		local have = { }
		for _, n in ipairs(notables) do
			local labels = outcomes(seed, n.id)
			local set = { }
			for _, label in ipairs(labels) do
				set[label] = true
			end
			have[n.id] = set
		end
		local score, done = 0, 0
		for _, w in ipairs(wants) do
			if w.node then
				if have[w.node][w.label] then
					score = score + 1
					done = done + 1
				end
			else
				local count = 0
				for _, n in ipairs(notables) do
					if have[n.id][w.label] then
						count = count + 1
					end
				end
				score = score + count
				if count >= w.min then
					done = done + 1
				end
			end
		end
		if score > 0 then
			local all = done == #wants
			if all then
				complete = complete + 1
			end
			table.insert(found, { seed = seed, score = score, met = done, all = all })
		end
	end
	table.sort(found, function(a, b)
		if a.met ~= b.met then
			return a.met > b.met
		end
		if a.score ~= b.score then
			return a.score > b.score
		end
		return a.seed < b.seed
	end)
	local seeds = { }
	for i = 1, math.min(#found, MAX_FOUND) do
		local f = found[i]
		local hits = { }
		for _, n in ipairs(notables) do
			for _, label in ipairs(outcomes(f.seed, n.id)) do
				for _, w in ipairs(wants) do
					if w.label == label and (not w.node or w.node == n.id) then
						table.insert(hits, { node = n.id, name = n.name, label = label, alloc = n.alloc })
						break
					end
				end
			end
		end
		table.insert(seeds, { seed = f.seed, score = f.score, met = f.met, all = f.all, hits = hits })
	end
	reply.search = {
		jewel = req.jewel, socket = socketId, wants = #wants, complete = complete,
		total = seedMax - seedMin + 1, seeds = seeds,
	}
	return reply
end

function handlers.timeless(req)
	if not loaded then
		error("No build loaded")
	end
	local jewels = { }
	for _, name in ipairs(timelessOrder) do
		local j = timelessJewels[name]
		local step = j.seedStep or 1
		table.insert(jewels, {
			name = name, conquerors = j.conquerors, by = j.by,
			seedMin = data.timelessJewelSeedMin[j.type] * step,
			seedMax = data.timelessJewelSeedMax[j.type] * step,
			seedStep = step,
		})
	end
	local spec = scratchSpec()
	local reply = { jewels = jewels, treeVersion = latestTreeVersion }
	if req.sockets then
		reply.sockets = radiusSockets(spec)
	end
	if not req.jewel then
		return reply
	end

	local j = timelessJewels[req.jewel]
	if not j then
		error("Unknown timeless jewel: " .. tostring(req.jewel))
	end
	if req.find == "options" or req.find == "search" then
		return timelessFind(req, spec, j, reply)
	end
	local conqueror
	for _, c in ipairs(j.conquerors) do
		if c == req.conqueror then
			conqueror = c
		end
	end
	if not conqueror then
		error("Unknown conqueror for " .. req.jewel .. ": " .. tostring(req.conqueror))
	end
	local seed = tonumber(req.seed)
	local step = j.seedStep or 1
	if not seed or seed ~= math.floor(seed) or seed % step ~= 0
		or seed < data.timelessJewelSeedMin[j.type] * step or seed > data.timelessJewelSeedMax[j.type] * step then
		error(string.format("Seed must be a whole number from %d to %d%s", data.timelessJewelSeedMin[j.type] * step,
			data.timelessJewelSeedMax[j.type] * step, step > 1 and (" in steps of " .. step) or ""))
	end
	local socketId = tonumber(req.socket)
	local socket = socketId and spec.nodes[socketId]
	if not socket or socket.type ~= "Socket" then
		error("Pick a jewel socket")
	end

	local text = table.concat({
		"Rarity: Unique", req.jewel, "Timeless Jewel", "Radius: Large", "Implicits: 0",
		string.format(j.line, seed, conqueror),
		"Passives in radius are Conquered by the " .. j.by, "Historic",
	}, "\n")
	local item = construct("Item", text)
	item:BuildModList()
	if not (item.jewelData and item.jewelData.conqueredBy and item.jewelRadiusIndex) then
		error("PoB couldn't read the jewel")
	end
	item.id = TEMP_ITEM_ID

	-- fresh state on the scratch tree: only this socket allocated, only this jewel in it
	for id in pairs(spec.allocNodes) do
		spec.nodes[id].alloc = false
	end
	spec.allocNodes = { [socketId] = socket }
	socket.alloc = true
	spec.jewels = { [socketId] = TEMP_ITEM_ID }
	build.itemsTab.items[TEMP_ITEM_ID] = item
	local ok, err = pcall(function() spec:BuildAllDependsAndPaths() end)
	build.itemsTab.items[TEMP_ITEM_ID] = nil
	spec.jewels = { }
	if not ok then
		error(err)
	end

	local nodes = { }
	local liveAlloc = build.spec and build.spec.allocNodes or { }
	for id in pairs(socket.nodesInRadius[item.jewelRadiusIndex] or { }) do
		local node = spec.nodes[id]
		local orig = spec.tree.nodes[id]
		if node and orig and not node.ascendancyName and (node.type == "Normal" or node.type == "Notable" or node.type == "Keystone") then
			local stats = nodeStats(node)
			local before = nodeStats(orig)
			table.insert(nodes, {
				id = id, type = orig.type, name = orig.dn, newName = node.dn ~= orig.dn and node.dn or nil,
				stats = stats, before = before,
				alloc = liveAlloc[id] and true or false,
				attribute = (orig.dn == "Strength" or orig.dn == "Dexterity" or orig.dn == "Intelligence") or nil,
			})
		end
	end
	table.sort(nodes, function(a, b)
		local order = { Keystone = 1, Notable = 2, Normal = 3 }
		if a.type ~= b.type then
			return order[a.type] < order[b.type]
		end
		return a.name < b.name
	end)
	reply.result = { jewel = req.jewel, conqueror = conqueror, seed = seed, socket = socketId, nodes = nodes }
	return reply
end

-- Crafting simulator (Orbhoarder window): the explicit mod pool of a base at an
-- item level (spawn weights from PoB's mod data, which comes from the game
-- files) and the essences that can be used on it. The rolling itself is done
-- by the overlay.
local craftTypes = {
	["Amulet"] = true, ["Belt"] = true, ["Body Armour"] = true, ["Boots"] = true, ["Bow"] = true,
	["Claw"] = true, ["Dagger"] = true, ["Gloves"] = true, ["Helmet"] = true, ["Jewel"] = true,
	["One Handed Axe"] = true, ["One Handed Mace"] = true, ["One Handed Sword"] = true, ["Quiver"] = true,
	["Ring"] = true, ["Sceptre"] = true, ["Shield"] = true, ["Staff"] = true, ["Thrusting One Handed Sword"] = true,
	["Two Handed Axe"] = true, ["Two Handed Mace"] = true, ["Two Handed Sword"] = true, ["Wand"] = true,
}

function handlers.craftBases()
	local bases = { }
	for name, base in pairs(data.itemBases) do
		if craftTypes[base.type] and not base.hidden and base.tags and base.tags.default then
			table.insert(bases, {
				name = name, type = base.type, subType = base.subType,
				level = base.req and base.req.level or 1,
				influences = base.influenceTags and true or false,
			})
		end
	end
	table.sort(bases, function(a, b)
		if a.type ~= b.type then
			return a.type < b.type
		end
		return a.name < b.name
	end)
	return { bases = bases }
end

local influenceNames = { "shaper", "elder", "crusader", "eyrie", "basilisk", "adjudicator" }

function handlers.craftMods(req)
	local base = data.itemBases[req.base or ""]
	if not base or not craftTypes[base.type] then
		error("Pick a base type")
	end
	local ilvl = math.max(1, math.min(100, tonumber(req.ilvl) or 84))
	local tags = { }
	for k, v in pairs(base.tags or { }) do
		tags[k] = v
	end
	local influences = { }
	for _, inf in ipairs(type(req.influences) == "table" and req.influences or { }) do
		for _, known in ipairs(influenceNames) do
			if inf == known and base.influenceTags and base.influenceTags[inf] and #influences < 2 then
				tags[base.influenceTags[inf]] = true
				table.insert(influences, inf)
			end
		end
	end

	local mods = { }
	for id, mod in pairs(data.itemMods.Explicit) do
		if (mod.type == "Prefix" or mod.type == "Suffix") and (mod.level or 1) <= ilvl and mod.weightKey then
			local weight = 0
			for i, key in ipairs(mod.weightKey) do
				if tags[key] then
					weight = mod.weightVal[i] or 0
					break
				end
			end
			for i, key in ipairs(mod.weightMultiplierKey or { }) do
				if tags[key] then
					weight = weight * (mod.weightMultiplierVal[i] or 100) / 100
					break
				end
			end
			if weight > 0 then
				local lines = { }
				for _, line in ipairs(mod) do
					table.insert(lines, line)
				end
				table.insert(mods, {
					id = id, type = mod.type, affix = mod.affix or "", group = mod.group or id,
					level = mod.level or 1, weight = weight, text = lines, tags = mod.modTags or { },
				})
			end
		end
	end
	table.sort(mods, function(a, b) return a.id < b.id end)

	local essences = { }
	for _, essence in pairs(data.essences) do
		local modId = essence.mods and essence.mods[base.type]
		local mod = modId and data.itemMods.Item[modId]
		if mod and (mod.type == "Prefix" or mod.type == "Suffix") and (mod.level or 1) <= ilvl then
			local lines = { }
			for _, line in ipairs(mod) do
				table.insert(lines, line)
			end
			table.insert(essences, {
				name = essence.name, tier = essence.tier, modId = modId, type = mod.type,
				group = mod.group or modId, text = lines,
			})
		end
	end
	table.sort(essences, function(a, b)
		if a.tier ~= b.tier then
			return a.tier > b.tier
		end
		return a.name < b.name
	end)
	return {
		base = req.base, type = base.type, ilvl = ilvl, influences = influences,
		maxAffixes = base.type == "Jewel" and 2 or 3,
		mods = mods, essences = essences,
	}
end

function handlers.quit()
	return { bye = true }
end

-- Deathloom fork (Orbhoarder S6, 27 Nov 2026): tell the overlay what this copy can do, so it
-- can hide or explain a feature instead of sending a command this PoB doesn't know.
-- caps = every command name, plus "<cmd>.<feature>" for options a command gained later.
-- Older copies send no caps: the overlay then assumes what the Nov 2026 pin could do.
local CAP_FEATURES = {
	"equipped.file", -- equipped from a character build file (#42)
	"timeless.find", -- timeless seed search: find = "options" / "search"
}
local function capabilities()
	local caps = { }
	for name in pairs(handlers) do
		table.insert(caps, name)
	end
	for _, feature in ipairs(CAP_FEATURES) do
		table.insert(caps, feature)
	end
	table.sort(caps)
	return caps
end

send({ id = 0, ok = true, ready = true, version = launch.versionNumber, fork = "deathloom", protocol = 1, caps = capabilities() })

while true do
	local line = io.read("*l")
	if not line then
		break
	end
	if line:match("%S") then
		local req, _, decodeErr = dkjson.decode(line)
		if type(req) ~= "table" then
			send({ ok = false, error = "Bad JSON: " .. tostring(decodeErr) })
		else
			local handler = handlers[req.cmd]
			if not handler then
				send({ id = req.id, ok = false, error = "Unknown cmd: " .. tostring(req.cmd) })
			else
				local ok, result = pcall(handler, req)
				if ok then
					result.id = req.id
					result.ok = true
					send(result)
				else
					logErr("Error in " .. tostring(req.cmd) .. ": " .. tostring(result))
					send({ id = req.id, ok = false, error = tostring(result) })
				end
				if req.cmd == "quit" then
					break
				end
			end
		end
	end
end
