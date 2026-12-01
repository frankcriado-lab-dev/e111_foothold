-- Plain-Lua 5.1 tests for the RedPicture core (red fog of war, slice 1).
-- Run from the repository root:  luajit tests/red_picture_test.lua
-- The test loads the exact shipped code: it extracts the marked blocks from
-- Common Scripts/zoneCommanderv2.lua and Common Scripts/Foothold Config*.lua.

local root = (arg and arg[1]) or '.'

local function readFile(path)
	local f = assert(io.open(path, 'rb'), 'cannot open ' .. path)
	local text = f:read('*a')
	f:close()
	return text
end

local function extract(path, beginMarker, endMarker)
	local text = readFile(path)
	local s = text:find(beginMarker, 1, true)
	local e = text:find(endMarker, 1, true)
	assert(s and e and e > s, 'markers not found in ' .. path)
	return text:sub(s, e - 1)
end

local function loadBlock(path, beginMarker, endMarker, env)
	local chunk = assert(loadstring(extract(path, beginMarker, endMarker), '@' .. path))
	setfenv(chunk, env)
	chunk()
	return env
end

local zcPath = root .. '/Common Scripts/zoneCommanderv2.lua'
local function freshCore(config)
	local env = setmetatable({ RedFogOfWar = config }, { __index = _G })
	loadBlock(zcPath, '-- RED_PICTURE_CORE_BEGIN', '-- RED_PICTURE_CORE_END', env)
	return env.RedPicture, env
end

local passed, failed = 0, 0
local function test(name, fn)
	local ok, err = pcall(fn)
	if ok then
		passed = passed + 1
	else
		failed = failed + 1
		print('FAIL ' .. name .. ': ' .. tostring(err))
	end
end

local function near(a, b, eps)
	return math.abs(a - b) <= (eps or 1e-9)
end

local SWITCHES = {
	'enabled', 'detectedPlayers', 'detectedSams', 'detectedStrength',
	'blurAienShooter', 'blurKillEvidence', 'debugMarkers', 'externalExport', 'externalImport',
}

-- S2: every switch defaults to false, in the code defaults and in both shipped configs.
test('code defaults keep every switch false', function()
	local RP = freshCore(nil)
	for _, key in ipairs(SWITCHES) do
		assert(RP.DEFAULTS[key] == false, key .. ' default must be false')
	end
end)

for _, cfgName in ipairs({ 'Foothold Config.lua', 'Foothold Config WW2.lua' }) do
	test('shipped ' .. cfgName .. ' keeps every switch false and lists every default', function()
		local env = loadBlock(root .. '/Common Scripts/' .. cfgName,
			'-- RED_FOG_OF_WAR_CONFIG_BEGIN', '-- RED_FOG_OF_WAR_CONFIG_END', {})
		local cfg = env.RedFogOfWar
		assert(type(cfg) == 'table', 'RedFogOfWar table missing')
		for _, key in ipairs(SWITCHES) do
			assert(cfg[key] == false, key .. ' must be false')
		end
		local RP = freshCore(nil)
		for key in pairs(RP.DEFAULTS) do
			assert(cfg[key] ~= nil, 'config is missing key ' .. key)
		end
	end)
end

test('isEnabled is false unless the table, master and switch are all true', function()
	assert(freshCore(nil).isEnabled() == false)
	assert(freshCore('yes').isEnabled() == false)
	assert(freshCore({}).isEnabled() == false)
	assert(freshCore({ enabled = 'true' }).isEnabled() == false)
	assert(freshCore({ enabled = 1 }).isEnabled() == false)
	assert(freshCore({ enabled = true }).isEnabled() == true)
	assert(freshCore({ enabled = true }).isEnabled('detectedPlayers') == false)
	assert(freshCore({ enabled = false, detectedPlayers = true }).isEnabled('detectedPlayers') == false)
	assert(freshCore({ enabled = true, detectedPlayers = true }).isEnabled('detectedPlayers') == true)
end)

test('config falls back to defaults for missing or wrongly typed values', function()
	local RP = freshCore({ sensorsPerStep = 'many', dropBelow = 0.1, halfLifeSec = { air = 60, ground = 'x' } })
	assert(RP.config('sensorsPerStep') == 8)
	assert(RP.config('dropBelow') == 0.1)
	local hl = RP.config('halfLifeSec')
	assert(hl.air == 60 and hl.ground == 900 and hl.sam == 3600)
	assert(RP.config('samPrior').airbase == 0.6)
end)

-- Contact memory (design §3.3).
test('observe creates and refreshes a track, keeping firstSeen', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	assert(RP.observe(pic, { id = 7, category = 'air', pos = { x = 1, z = 2 } }, 100))
	RP.observe(pic, { id = 7, category = 'air', pos = { x = 5, z = 6 }, isPlayer = true }, 130)
	local t = pic.tracks[7]
	assert(t.firstSeen == 100 and t.lastSeen == 130 and t.x == 5 and t.z == 6 and t.isPlayer == true)
end)

test('observe rejects invalid input and leaves the picture unchanged', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	assert(RP.observe(pic, nil, 1) == nil)
	assert(RP.observe(pic, { id = 1, category = 'boat', pos = { x = 0, z = 0 } }, 1) == nil)
	assert(RP.observe(pic, { id = 1, category = 'air', pos = { x = 0 } }, 1) == nil)
	assert(RP.observe(pic, { category = 'air', pos = { x = 0, z = 0 } }, 1) == nil)
	assert(next(pic.tracks) == nil)
end)

test('confidence halves every half-life of the track category', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	RP.observe(pic, { id = 'a', category = 'air', pos = { x = 0, z = 0 } }, 0)
	RP.observe(pic, { id = 's', category = 'sam', pos = { x = 0, z = 0 } }, 0)
	assert(near(RP.confidence(pic.tracks.a, 0), 1))
	assert(near(RP.confidence(pic.tracks.a, 120), 0.5))
	assert(near(RP.confidence(pic.tracks.a, 240), 0.25))
	assert(near(RP.confidence(pic.tracks.s, 3600), 0.5))
end)

test('decay drops tracks below dropBelow only', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	RP.observe(pic, { id = 'a', category = 'air', pos = { x = 0, z = 0 } }, 0)
	RP.observe(pic, { id = 'g', category = 'ground', pos = { x = 0, z = 0 } }, 0)
	-- air: 0.5^(600/120) = 0.03125 < 0.05 ; ground: 0.5^(600/900) ~ 0.63
	assert(RP.decay(pic, 600) == 1)
	assert(pic.tracks.a == nil and pic.tracks.g ~= nil)
end)

-- Zone intelligence (design §3.4).
local ZONES = {
	{ name = 'Alpha', x = 0, z = 0, radius = 1000 },
	{ name = 'Bravo', x = 50000, z = 0, radius = 1000 },
}

test('rollupZones records ground count and radars inside the radius', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	RP.observe(pic, { id = 1, category = 'ground', pos = { x = 10, z = 10 } }, 100)
	RP.observe(pic, { id = 2, category = 'sam', typeName = 'SA-11', pos = { x = 20, z = 0 } }, 110)
	RP.observe(pic, { id = 3, category = 'ground', pos = { x = 5000, z = 0 } }, 100)
	RP.observe(pic, { id = 4, category = 'air', pos = { x = 0, z = 0 } }, 100)
	RP.rollupZones(pic, ZONES, 120)
	local a = pic.zoneIntel.Alpha
	assert(a and a.everSeen == true and a.lastSeen == 110 and a.groundCount == 1)
	assert(#a.radars == 1 and a.radars[1].typeName == 'SA-11')
	assert(pic.zoneIntel.Bravo == nil)
end)

test('rollupZones keeps old intel when nothing is seen now', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	RP.observe(pic, { id = 1, category = 'ground', pos = { x = 0, z = 0 } }, 100)
	RP.rollupZones(pic, ZONES, 100)
	pic.tracks = {}
	RP.rollupZones(pic, ZONES, 5000)
	assert(pic.zoneIntel.Alpha.lastSeen == 100 and pic.zoneIntel.Alpha.groundCount == 1)
end)

-- Unknown rules and priors (design §3.5).
test('samAssumed: known radar, observed clear, and prior', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	RP.observe(pic, { id = 2, category = 'sam', typeName = 'SA-6', pos = { x = 0, z = 0 } }, 0)
	RP.rollupZones(pic, ZONES, 0)
	local v, src = RP.samAssumed(pic, 'Alpha', 'default', 10, function() return 0.99 end)
	assert(v == true and src == 'known')

	local pic2 = RP.new()
	RP.observe(pic2, { id = 1, category = 'ground', pos = { x = 0, z = 0 } }, 0)
	RP.rollupZones(pic2, ZONES, 0)
	v, src = RP.samAssumed(pic2, 'Alpha', 'default', 10, function() return 0 end)
	assert(v == false and src == 'observed-clear')

	v, src = RP.samAssumed(pic2, 'Bravo', 'airbase', 10, function() return 0.5 end)
	assert(v == true and src == 'prior') -- 0.5 < 0.6
	v, src = RP.samAssumed(RP.new(), 'Bravo', 'default', 10, function() return 0.5 end)
	assert(v == false and src == 'prior') -- 0.5 >= 0.3
end)

test('samAssumed prior is decided once per window and does not flicker', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	local calls = 0
	local rng = function() calls = calls + 1; return calls == 1 and 0.1 or 0.9 end
	assert(RP.samAssumed(pic, 'Bravo', 'default', 0, rng) == true)
	assert(RP.samAssumed(pic, 'Bravo', 'default', 3599, rng) == true)
	assert(calls == 1)
	assert(RP.samAssumed(pic, 'Bravo', 'default', 3600, rng) == false)
	assert(calls == 2)
end)

test('readiness blends observation with the prior by zone confidence', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	assert(near(RP.readinessPrior(pic), 0.6))
	assert(near(RP.blendReadiness(pic, 'Bravo', 0), 0.6))
	RP.observe(pic, { id = 1, category = 'ground', pos = { x = 0, z = 0 } }, 0)
	RP.rollupZones(pic, ZONES, 0)
	RP.setZoneReadiness(pic, 'Alpha', 0.2, 0)
	assert(near(RP.readinessPrior(pic), 0.2))
	assert(near(RP.blendReadiness(pic, 'Alpha', 0), 0.2))
	-- after one ground half-life: 0.5*0.2 + 0.5*prior(0.2) = 0.2
	assert(near(RP.blendReadiness(pic, 'Alpha', 900), 0.2))
	-- unseen zone uses the prior of seen zones
	assert(near(RP.blendReadiness(pic, 'Bravo', 900), 0.2))
	assert(RP.setZoneReadiness(pic, 'Alpha', 'x', 0) == false)
end)

-- Persistence (design §4): ages survive a mission-time restart.
test('export/import round-trips with ages, not absolute times', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	RP.observe(pic, { id = 9, category = 'ground', typeName = 'T-72', pos = { x = 0, z = 0 }, object = {} }, 1000)
	RP.rollupZones(pic, ZONES, 1000)
	RP.setZoneReadiness(pic, 'Alpha', 0.4, 1000)
	RP.samAssumed(pic, 'Bravo', 'default', 1000, function() return 0.1 end)
	local saved = RP.export(pic, 1300)
	for _, t in pairs(saved.tracks) do assert(t.object == nil, 'object refs are not saved') end
	local restored = RP.import(saved, 50) -- mission clock restarted
	local t = restored.tracks[9]
	assert(t and t.lastSeen == -250 and t.firstSeen == -250 and t.typeName == 'T-72')
	assert(restored.zoneIntel.Alpha.lastSeen == -250 and near(restored.zoneIntel.Alpha.observedReadiness, 0.4))
	assert(restored.samAssumptions.Bravo.decidedAt == -250 and restored.samAssumptions.Bravo.assumed == true)
end)

test('import of missing or malformed data yields an empty picture', function()
	local RP = freshCore(nil)
	local bads = { 'x', {}, { tracks = 'x' }, { tracks = { { id = 1, category = 'air' } } } }
	bads[#bads + 1] = false
	for i = 0, #bads do
		local pic = RP.import(i == 0 and nil or bads[i], 0)
		assert(type(pic) == 'table' and next(pic.tracks) == nil)
	end
end)

-- Slice 2: sensor ingest helpers.
test('ingestNeeded only when enabled and a consuming switch is on', function()
	assert(freshCore(nil).ingestNeeded() == false)
	assert(freshCore({ enabled = true }).ingestNeeded() == false)
	assert(freshCore({ enabled = false, debugMarkers = true }).ingestNeeded() == false)
	assert(freshCore({ enabled = true, blurAienShooter = true }).ingestNeeded() == false)
	for _, key in ipairs({ 'debugMarkers', 'detectedPlayers', 'detectedSams', 'detectedStrength', 'blurKillEvidence' }) do
		assert(freshCore({ enabled = true, [key] = true }).ingestNeeded() == true, key)
	end
end)

test('categoryFor maps DCS unit categories and SAM radars', function()
	local RP = freshCore(nil)
	assert(RP.categoryFor(0, false) == 'air')   -- AIRPLANE
	assert(RP.categoryFor(1, true) == 'air')    -- HELICOPTER
	assert(RP.categoryFor(2, false) == 'ground') -- GROUND_UNIT
	assert(RP.categoryFor(2, true) == 'sam')
	assert(RP.categoryFor(3, false) == 'ground') -- SHIP
	assert(RP.categoryFor(4, false) == nil)      -- STRUCTURE
	assert(RP.categoryFor(nil, false) == nil)
end)

test('nextBatch walks the list round-robin in bounded steps', function()
	local RP = freshCore(nil)
	local list = { 'a', 'b', 'c', 'd', 'e' }
	local batch, cursor, wrapped = RP.nextBatch(list, 0, 2)
	assert(#batch == 2 and batch[1] == 'a' and batch[2] == 'b' and cursor == 2 and wrapped == false)
	batch, cursor, wrapped = RP.nextBatch(list, cursor, 2)
	assert(batch[1] == 'c' and batch[2] == 'd' and cursor == 4 and wrapped == false)
	batch, cursor, wrapped = RP.nextBatch(list, cursor, 2)
	assert(#batch == 1 and batch[1] == 'e' and cursor == 0 and wrapped == true)
	batch, cursor, wrapped = RP.nextBatch({}, 0, 2)
	assert(#batch == 0 and cursor == 0 and wrapped == true)
end)

-- Slice 2: Director wiring against minimal DCS stubs.
local function unitStub(o)
	o.isExist = function() return o.alive ~= false end
	o.getCoalition = function() return o.coalition end
	o.getDesc = function() return { category = o.unitCategory } end
	o.hasAttribute = function(_, attr) return (o.attrs or {})[attr] == true end
	o.getPlayerName = function() return o.player end
	o.getPoint = function() return { x = o.x, y = o.y or 0, z = o.z } end
	o.getTypeName = function() return o.typeName end
	return o
end

local function directorWorld(config, pvp)
	local RP, env = freshCore(config)
	local scheduled, marks, removed = {}, {}, {}
	local clock = 1000
	local blueF16 = unitStub({ id_ = 11, coalition = 2, unitCategory = 0, typeName = 'F-16C', player = 'Viper', x = 100, y = 3000, z = 100 })
	local blueSam = unitStub({ id_ = 12, coalition = 2, unitCategory = 2, typeName = 'Hawk sr', attrs = { ['SAM SR'] = true }, x = 10, z = 0 })
	local redTank = unitStub({ id_ = 13, coalition = 1, unitCategory = 2, typeName = 'T-72', x = 0, z = 0 })
	local deadTruck = unitStub({ id_ = 14, coalition = 2, unitCategory = 2, typeName = 'Truck', alive = false, x = 0, z = 0 })
	local group = { isExist = function() return true end, getController = function()
		return { getDetectedTargets = function()
			return { { object = blueF16 }, { object = blueSam }, { object = redTank }, { object = deadTruck }, {} }
		end }
	end }
	env.GlobalSettings = { pvpEnabled = pvp == true }
	env.coalition = {
		side = { NEUTRAL = 0, RED = 1, BLUE = 2 },
		getGroups = function(side, category) return (side == 1 and category == 2) and { group } or {} end,
	}
	env.Group = { Category = { AIRPLANE = 0, HELICOPTER = 1, GROUND = 2, SHIP = 3 } }
	env.timer = {
		getTime = function() return clock end,
		getAbsTime = function() return clock end,
		scheduleFunction = function(fn, arg, t) scheduled[#scheduled + 1] = { fn = fn, arg = arg, t = t } end,
	}
	env.trigger = { action = {
		markToAll = function(id, text) marks[#marks + 1] = { id = id, text = text } end,
		removeMark = function(id) removed[#removed + 1] = id end,
	} }
	local blueZone = { zone = 'Alpha', side = 2, active = true, _cz = { point = { x = 0, z = 0 }, radius = 1000 } }
	local redZone = { zone = 'Red', side = 1, active = true, _cz = { point = { x = 0, z = 0 }, radius = 1000 } }
	env.CustomZone = { getByName = function() return nil end }
	env.Director = { instancesBySide = {} }
	function env.Director:getForSide(side) return self.instancesBySide[side] end
	loadBlock(zcPath, '-- RED_PICTURE_DIRECTOR_BEGIN', '-- RED_PICTURE_DIRECTOR_END', env)
	local director = setmetatable({
		side = 1, config = { enabled = true }, battleCommander = { zones = { blueZone, redZone } },
		_log = function() end,
	}, { __index = env.Director })
	env.Director.instancesBySide[1] = director
	return director, scheduled, marks, removed, RP, env
end

test('S2: with switches off the Director starts no ingest and keeps no picture', function()
	for _, cfg in ipairs({ false, { enabled = false, debugMarkers = true, detectedPlayers = true }, { enabled = true } }) do
		local director, scheduled = directorWorld(cfg or nil)
		assert(director:_redPictureStartIngest() == false)
		assert(#scheduled == 0 and director.redPicture == nil)
	end
end)

test('ingest never starts for PvP or the BLUE Director', function()
	local director, scheduled = directorWorld({ enabled = true, detectedPlayers = true }, true)
	assert(director:_redPictureStartIngest() == false and #scheduled == 0)
	director, scheduled = directorWorld({ enabled = true, detectedPlayers = true })
	director.side = 2
	assert(director:_redPictureStartIngest() == false and #scheduled == 0)
end)

test('ingest step observes live BLUE contacts only and reschedules', function()
	local director, scheduled = directorWorld({ enabled = true, detectedPlayers = true })
	assert(director:_redPictureStartIngest() == true and #scheduled == 1)
	assert(director:_redPictureStartIngest() == false and #scheduled == 1) -- started once
	local nextAt = scheduled[1].fn(scheduled[1].arg, 1001)
	assert(nextAt == 1002)
	local tracks = director.redPicture.tracks
	assert(tracks[11] and tracks[11].category == 'air' and tracks[11].isPlayer == true)
	assert(tracks[12] and tracks[12].category == 'sam')
	assert(tracks[13] == nil and tracks[14] == nil)
end)

test('consolidate rolls up BLUE zones; markers only with debugMarkers', function()
	local director, scheduled, marks = directorWorld({ enabled = true, detectedPlayers = true })
	director:_redPictureStartIngest()
	scheduled[1].fn(scheduled[1].arg, 1001)
	director:_redPictureConsolidate(1000)
	local intel = director.redPicture.zoneIntel
	assert(intel.Alpha and #intel.Alpha.radars == 1 and intel.Red == nil)
	assert(#marks == 0)

	local d2, s2, marks2, removed2 = directorWorld({ enabled = true, debugMarkers = true })
	d2:_redPictureStartIngest()
	s2[1].fn(s2[1].arg, 1001)
	d2:_redPictureConsolidate(1000)
	assert(#marks2 == 2 and marks2[1].text:find('RED picture', 1, true))
	d2:_redPictureConsolidate(1000)
	assert(#removed2 == 2 and #marks2 == 4) -- previous markers removed before redraw
end)

test('ingest stops when the switches are turned off at runtime', function()
	local director, scheduled = directorWorld({ enabled = true, detectedPlayers = true })
	director:_redPictureStartIngest()
	local env = getfenv(scheduled[1].fn)
	env.RedFogOfWar.enabled = false
	assert(scheduled[1].fn(scheduled[1].arg, 1001) == nil)
end)

-- Slice 3 (S5): detectedPlayers.
test('playerSnapshot lists fresh player aircraft with live objects in the getPlayerSnapshot shape', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	local jet, helo = { id_ = 1 }, { id_ = 2 }
	RP.observe(pic, { id = 2, category = 'air', typeName = 'UH-1H', isPlayer = true, playerName = 'Huey',
		unitCategory = 1, pos = { x = 4, y = 5, z = 6 }, object = helo }, 100)
	RP.observe(pic, { id = 1, category = 'air', typeName = 'F-16C', isPlayer = true, playerName = 'Viper',
		unitCategory = 0, pos = { x = 1, y = 2, z = 3 }, object = jet }, 100)
	local snap = RP.playerSnapshot(pic, 2, 100)
	assert(snap.side == 2 and snap.builtAt == 100 and #snap.rows == 2)
	local r = snap.rows[1]
	assert(r.unit == jet and r.playerName == 'Viper' and r.unitType == 'F-16C' and r.category == 0)
	assert(r.isAirplane == true and r.isHelicopter == false and near(r.confidence, 1))
	assert(r.point.x == 1 and r.point.y == 2 and r.point.z == 3)
	assert(snap.rows[2].unit == helo and snap.rows[2].isHelicopter == true and snap.rows[2].isAirplane == false)
	assert(snap.byUnitId[1] == r and snap.byUnitId[2] == snap.rows[2])
	-- last known position: the row does not move until the track is observed again
	assert(RP.playerSnapshot(pic, 2, 130).rows[1].point.x == 1)
end)

test('playerSnapshot excludes stale, non-player, ground and object-less tracks', function()
	local RP = freshCore(nil)
	local pic = RP.new()
	RP.observe(pic, { id = 'ai', category = 'air', unitCategory = 0, pos = { x = 0, z = 0 }, object = {} }, 0)
	RP.observe(pic, { id = 'gnd', category = 'ground', isPlayer = true, unitCategory = 2, pos = { x = 0, z = 0 }, object = {} }, 0)
	RP.observe(pic, { id = 'noobj', category = 'air', isPlayer = true, unitCategory = 0, pos = { x = 0, z = 0 } }, 0)
	RP.observe(pic, { id = 'old', category = 'air', isPlayer = true, unitCategory = 0, pos = { x = 0, z = 0 }, object = {} }, 0)
	-- air half-life 120 s: conf(200) ~ 0.315 >= 0.3, conf(240) = 0.25 < 0.3
	local snap = RP.playerSnapshot(pic, 2, 200)
	assert(#snap.rows == 1 and snap.byUnitId.old == snap.rows[1])
	snap = RP.playerSnapshot(pic, 2, 240)
	assert(#snap.rows == 0 and next(snap.byUnitId) == nil)
	assert(#freshCore({ playerKnownThreshold = 0.2 }).playerSnapshot(pic, 2, 240).rows == 1)
	assert(#RP.playerSnapshot(nil, 2, 0).rows == 0)
end)

local function snapshotSpy()
	local sentinel, calls = {}, {}
	local bc = { getPlayerSnapshot = function(self, side, now)
		calls[#calls + 1] = { self = self, side = side, now = now }
		return sentinel
	end }
	return bc, sentinel, calls
end

test('S2: redPicturePlayerSnapshot returns getPlayerSnapshot unchanged unless the gate is on', function()
	local cases = {
		{ cfg = { enabled = true, debugMarkers = true } },                -- detectedPlayers off
		{ cfg = { enabled = false, detectedPlayers = true } },            -- master off
		{ cfg = { enabled = true, detectedPlayers = true }, pvp = true },
		{ cfg = { enabled = true, detectedPlayers = true }, noDirector = true },
		{ cfg = { enabled = true, detectedPlayers = true }, noPicture = true },
		{ cfg = { enabled = true, detectedPlayers = true }, side = 1 },   -- RED players are not fogged
	}
	for i, case in ipairs(cases) do
		local director, _, _, _, RP, env = directorWorld(case.cfg, case.pvp)
		if not case.noPicture then
			director.redPicture = RP.new()
			RP.observe(director.redPicture, { id = 11, category = 'air', isPlayer = true, unitCategory = 0,
				pos = { x = 0, z = 0 }, object = { isExist = function() return true end } }, 1000)
		end
		if case.noDirector then env.Director.instancesBySide = {} end
		local bc, sentinel, calls = snapshotSpy()
		local side = case.side or 2
		assert(env.redPicturePlayerSnapshot(bc, side, 1000) == sentinel, 'case ' .. i)
		assert(#calls == 1 and calls[1].self == bc and calls[1].side == side and calls[1].now == 1000, 'case ' .. i)
		assert(env.redPicturePlayerSnapshot(bc, side) == sentinel and calls[2].now == nil, 'case ' .. i)
	end
end)

test('redPicturePlayerSnapshot reads detected BLUE players when the gate is on', function()
	local director, scheduled, _, _, _, env = directorWorld({ enabled = true, detectedPlayers = true })
	director:_redPictureStartIngest()
	scheduled[1].fn(scheduled[1].arg, 1001)
	local bc, _, calls = snapshotSpy()
	local snap = env.redPicturePlayerSnapshot(bc, 2, 1000)
	assert(#calls == 0 and snap.side == 2 and #snap.rows == 1)
	local r = snap.rows[1]
	assert(r.unit == director.redPicture.tracks[11].object and r.playerName == 'Viper' and r.unitType == 'F-16C')
	assert(r.isAirplane == true and r.point.x == 100 and r.point.y == 3000 and r.point.z == 100)
	assert(snap.byUnitId[11] == r)
end)

test('redPicturePlayerSnapshot skips rows whose DCS object no longer exists', function()
	local director, scheduled, _, _, RP, env = directorWorld({ enabled = true, detectedPlayers = true })
	director:_redPictureStartIngest()
	scheduled[1].fn(scheduled[1].arg, 1001)
	RP.observe(director.redPicture, { id = 99, category = 'air', isPlayer = true, unitCategory = 0,
		pos = { x = 0, z = 0 }, object = { isExist = function() error('gone') end } }, 1000)
	director.redPicture.tracks[11].object.alive = false
	local bc = snapshotSpy()
	local snap = env.redPicturePlayerSnapshot(bc, 2, 1000)
	assert(#snap.rows == 0 and next(snap.byUnitId) == nil)
end)

-- T3 C1: frontline activity source and the PvE reader of frontline scores.
local function c1World(cfg, pvp, withPicture)
	local director, scheduled, _, _, RP, env = directorWorld(cfg, pvp)
	if withPicture then
		director.redPicture = RP.new()
		RP.observe(director.redPicture, { id = 11, category = 'air', isPlayer = true, unitCategory = 0,
			pos = { x = 0, z = 0 }, object = { isExist = function() return true end } }, 1000)
	end
	local bc, sentinel, calls = snapshotSpy()
	director.battleCommander.getPlayerSnapshot = bc.getPlayerSnapshot
	local blue = setmetatable({ side = 2, battleCommander = director.battleCommander }, { __index = env.Director })
	return director, blue, sentinel, calls, env
end

test('S2: C1 keeps ground truth and the RED pressure director unless RED reads detected players', function()
	local cases = {
		{ cfg = { enabled = true, debugMarkers = true }, pic = true },
		{ cfg = { enabled = false, detectedPlayers = true }, pic = true },
		{ cfg = { enabled = true, detectedPlayers = true }, pvp = true, pic = true },
		{ cfg = { enabled = true, detectedPlayers = true }, pic = false },
	}
	for i, case in ipairs(cases) do
		local red, blue, sentinel, calls = c1World(case.cfg, case.pvp, case.pic)
		assert(red:_redPictureFrontlineUsesPicture() == false and blue:_redPictureFrontlineUsesPicture() == false, 'case ' .. i)
		assert(red:_redPictureFrontlinePlayers(2, 1000, false) == sentinel and calls[1].side == 2 and calls[1].now == 1000)
		assert(red:_redPicturePressureDirector() == red and blue:_redPicturePressureDirector() == red, 'case ' .. i)
	end
	local _, blue, _, _, env = c1World({ enabled = true, detectedPlayers = true }, false, true)
	env.Director.instancesBySide = {}
	assert(blue:_redPicturePressureDirector() == blue) -- no RED Director: `or self`, as before
end)

test('C1: RED reads detected players; BLUE reads its own ground-truth scores', function()
	local red, blue, sentinel, calls = c1World({ enabled = true, detectedPlayers = true }, false, true)
	assert(red:_redPictureFrontlineUsesPicture() == true)
	assert(blue:_redPictureFrontlineUsesPicture() == false)
	local snap = red:_redPictureFrontlinePlayers(2, 1000, true)
	assert(snap ~= sentinel and #snap.rows == 1 and snap.byUnitId[11] == snap.rows[1] and #calls == 0)
	assert(blue:_redPictureFrontlinePlayers(2, 1000, false) == sentinel and #calls == 1)
	assert(red:_redPicturePressureDirector() == red)
	assert(blue:_redPicturePressureDirector() == blue)
end)

-- S2/S5: C1 cache rule is gated on the picture flag (source-pinned; the function is outside the test markers).
test('S2/S5: C1 cache hit requires matching picture flag and stores nil when off', function()
	local src = readFile(zcPath)
	assert(src:find('local usePicture = not ownGuidance and self:_redPictureFrontlineUsesPicture()', 1, true))
	assert(src:find('and (cached.redPicture == true) == usePicture', 1, true))
	assert(src:find('redPicture = usePicture or nil,', 1, true))
	assert(src:find('self:_redPictureFrontlinePlayers(friendlySide, now, usePicture).rows', 1, true))
end)

-- S2: gate helpers return strict booleans (no nil leaking into the cache comparison).
test('S2: gate helpers return strict booleans in every case', function()
	for _, c in ipairs({ { cfg = nil }, { cfg = { enabled = true } },
		{ cfg = { enabled = true, detectedPlayers = true }, pvp = true },
		{ cfg = { enabled = true, detectedPlayers = true }, pic = true } }) do
		local red, blue = c1World(c.cfg, c.pvp, c.pic)
		for _, d in ipairs({ red, blue }) do
			assert(type(d:_redPictureDetectsPlayers()) == 'boolean')
			assert(type(d:_redPictureFrontlineUsesPicture()) == 'boolean')
		end
	end
end)

-- S5: the threshold boundary is inclusive.
test('S5: a player track exactly at playerKnownThreshold is kept', function()
	local RP = freshCore({ enabled = true, detectedPlayers = true, playerKnownThreshold = 0.5 })
	local pic = RP.new()
	RP.observe(pic, { id = 1, category = 'air', isPlayer = true, unitCategory = 0, pos = { x = 0, z = 0 }, object = {} }, 0)
	assert(#RP.playerSnapshot(pic, 2, 120).rows == 1) -- conf = 0.5 exactly (air half-life 120)
	assert(#RP.playerSnapshot(pic, 2, 121).rows == 0)
end)

print(string.format('%d passed, %d failed', passed, failed))
os.exit(failed == 0 and 0 or 1)
