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
	assert(freshCore({ enabled = true, externalImport = true }).ingestNeeded() == false)
	for _, key in ipairs({ 'debugMarkers', 'detectedPlayers', 'detectedSams', 'detectedStrength', 'blurKillEvidence',
		'externalExport' }) do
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

-- Slice 4a (S6): detectedSams. Loads the real SEAD type tables/classifier and the two C2 Director sites.
local SAM_ATTRS = {
	['Hawk sr'] = { ['SAM SR'] = true, ['MR SAM'] = true },
	['Patriot str'] = { ['SAM SR'] = true, ['SAM TR'] = true, ['LR SAM'] = true },
}

local function samWorld(cfg, pvp, rngValue)
	local director, _, _, _, RP, env = directorWorld(cfg, pvp)
	env.BattleCommander = {}
	local chunk = assert(loadstring(extract(zcPath, 'BattleCommander.SAM_THREAT_RANGE_NM = {',
		'function BattleCommander.MergeSeadThreatFacts'), '@seadTables'))
	setfenv(chunk, env)
	chunk()
	loadBlock(zcPath, '-- RED_PICTURE_SEAD_SITES_BEGIN', '-- RED_PICTURE_SEAD_SITES_END', env)
	env.Unit = { getDescByName = function(t) return { attributes = SAM_ATTRS[t] or {} } end }
	local bc = director.battleCommander
	local byName = {}
	bc.zones = {
		{ zone = 'Alpha', side = 2, active = true, _cz = { point = { x = 0, z = 0 }, radius = 1000 } },
		{ zone = 'Bravo', side = 2, active = true, airbaseName = 'Bravo AB', _cz = { point = { x = 50000, z = 0 }, radius = 1000 } },
		{ zone = 'Red', side = 1, active = true, _cz = { point = { x = 90000, z = 0 }, radius = 1000 } },
	}
	for _, z in ipairs(bc.zones) do byName[z.zone] = z end
	bc.getZoneByName = function(_, name) return byName[name] end
	local calls, sentinels = {}, {}
	for _, fn in ipairs({ 'HasRedDirectorSeadTargets', 'HasRedDirectorLongRangeSeadTargets', 'HasSeadTargets',
		'HasLongRangeSeadTargets', 'GetSeadThreatCatalog' }) do
		sentinels[fn] = { fn = fn }
		bc[fn] = function(self, ...)
			calls[#calls + 1] = { fn = fn, self = self, args = { ... }, n = select('#', ...) }
			return sentinels[fn]
		end
	end
	director.redPicture = RP.new()
	director.redPictureRng = function() return rngValue or 0.99 end
	return director, RP, calls, sentinels, env
end

local SAM_ZONES = { { name = 'Alpha', x = 0, z = 0, radius = 1000 }, { name = 'Bravo', x = 50000, z = 0, radius = 1000 } }
local SAMS_ON = { enabled = true, detectedSams = true }

test('S6a: a remembered SEAD radar makes the zone a SEAD target; long range only for an LR SAM type', function()
	local d, RP, calls = samWorld(SAMS_ON)
	RP.observe(d.redPicture, { id = 1, category = 'sam', typeName = 'Hawk sr', pos = { x = 10, z = 0 } }, 1000)
	RP.rollupZones(d.redPicture, SAM_ZONES, 1000)
	assert(d:_redPictureDetectsSams() == true)
	assert(d:_hasSeadTargets('Alpha') == true)
	assert(d:_hasLongRangeSeadTargets('Alpha') == false) -- Hawk is not 'LR SAM' and RED knows what is there
	RP.observe(d.redPicture, { id = 2, category = 'sam', typeName = 'Patriot str', pos = { x = 20, z = 0 } }, 1000)
	RP.rollupZones(d.redPicture, SAM_ZONES, 1000)
	assert(d:_hasLongRangeSeadTargets('Alpha') == true)
	assert(#calls == 0, 'ground truth must not be read')
end)

test('S6a: a recently observed zone with no remembered radar is not a SEAD target', function()
	local d, RP, calls = samWorld(SAMS_ON, false, 0) -- rng 0 would make the prior true
	RP.observe(d.redPicture, { id = 1, category = 'ground', typeName = 'M-1 Abrams', pos = { x = 0, z = 0 } }, 1000)
	RP.rollupZones(d.redPicture, SAM_ZONES, 1000)
	assert(d:_hasSeadTargets('Alpha') == false and d:_hasLongRangeSeadTargets('Alpha') == false)
	assert(#calls == 0)
end)

test('S6a: a never-seen zone answers the samAssumed prior by zone kind (deterministic rng)', function()
	local d = samWorld(SAMS_ON, false, 0.5)
	assert(d:_hasSeadTargets('Alpha') == false)          -- default prior 0.3: 0.5 is not < 0.3
	assert(d:_hasSeadTargets('Bravo') == true)           -- airbase prior 0.6: 0.5 < 0.6
	assert(d:_hasLongRangeSeadTargets('Bravo') == true)  -- same prior decision, no flicker
	assert(d.redPicture.samAssumptions.Bravo.assumed == true)
end)

test('S6: radar classification works from a reloaded typeName (no DCS object)', function()
	local d, RP = samWorld(SAMS_ON)
	local pic = RP.new()
	RP.observe(pic, { id = 7, category = 'sam', typeName = 'Patriot str', pos = { x = 30, z = 40 }, object = {} }, 1000)
	RP.rollupZones(pic, SAM_ZONES, 1000)
	d.redPicture = RP.import(RP.export(pic, 1000), 1000)
	assert(d.redPicture.zoneIntel.Alpha.radars[1].object == nil)
	assert(d:_hasLongRangeSeadTargets('Alpha') == true)
	local row = d:_redPictureSeadThreatCatalog(2, true, true).rows[1]
	assert(row.zone == 'Alpha' and row.rangeNm == 45 and row.families.PATRIOT == 45)
end)

test('S6b: catalog has the remembered radar at its track position and a virtual prior threat', function()
	local d, RP, calls = samWorld(SAMS_ON, false, 0) -- Bravo (never seen) assumed defended
	RP.observe(d.redPicture, { id = 1, category = 'sam', typeName = 'Hawk sr', pos = { x = 10, z = 5 } }, 1000)
	RP.rollupZones(d.redPicture, SAM_ZONES, 1000)
	local cat = d:_redPictureSeadThreatCatalog(2, true, true)
	assert(#calls == 0 and #cat.rows == 2 and cat.generation == 0 and cat.expireAt == 1030)
	local a, b = cat.rows[1], cat.rows[2]
	assert(a.zone == 'Alpha' and a.zoneRef == d.battleCommander.zones[1] and a.rangeNm == 15)
	assert(a.point.x == 10 and a.point.z == 5 and a.families.HAWK == 15 and next(a.trackingFamilies) == nil)
	assert(b.zone == 'Bravo' and near(b.rangeNm, 25000 / 1852) and b.point == d.battleCommander.zones[2]._cz.point)
	assert(d:_redPictureSeadThreatCatalog(2, true, true) == cat) -- cached for 30 s like the original
	local d2 = samWorld(SAMS_ON, false, 0.99) -- prior false: no virtual threat
	assert(#d2:_redPictureSeadThreatCatalog(2, true, true).rows == 0)
end)

test('S2: C2/C3 return the original function result unless detectedSams is on for RED PvE', function()
	local cases = {
		{ cfg = { enabled = true, detectedPlayers = true } },  -- detectedSams off
		{ cfg = { enabled = false, detectedSams = true } },    -- master off
		{ cfg = SAMS_ON, pvp = true },
		{ cfg = SAMS_ON, side = 2 },                            -- BLUE Director
		{ cfg = SAMS_ON, noPicture = true },
	}
	for i, case in ipairs(cases) do
		local d, _, calls, s = samWorld(case.cfg, case.pvp, 0)
		if case.side then d.side = case.side end
		if case.noPicture then d.redPicture = nil end
		assert(d:_redPictureDetectsSams() == false, 'case ' .. i)
		local redPvE = not case.pvp and not case.side
		local r1 = d:_hasSeadTargets('Alpha', 'ff')
		local r2 = d:_hasLongRangeSeadTargets('Alpha', 'ff')
		local r3 = d:_redPictureSeadThreatCatalog(2, 'rdo', 'noaaa')
		assert(r1 == (redPvE and s.HasRedDirectorSeadTargets or s.HasSeadTargets), 'case ' .. i)
		assert(r2 == (redPvE and s.HasRedDirectorLongRangeSeadTargets or s.HasLongRangeSeadTargets), 'case ' .. i)
		assert(r3 == s.GetSeadThreatCatalog, 'case ' .. i)
		assert(#calls == 3 and calls[1].self == d.battleCommander and calls[1].args[1] == 'Alpha' and calls[1].args[2] == 'ff')
		if redPvE then
			assert(calls[1].n == 2 and calls[2].n == 2, 'case ' .. i)
		else
			assert(calls[1].n == 3 and calls[1].args[3] == true and calls[2].args[3] == true, 'case ' .. i)
		end
		local c = calls[3].args
		assert(calls[3].n == 3 and c[1] == 2 and c[2] == 'rdo' and c[3] == 'noaaa', 'case ' .. i)
	end
	-- gate on: non-BLUE targets and non-redDirectorOnly catalogs keep the original call
	local d, _, calls, s = samWorld(SAMS_ON)
	assert(d:_hasSeadTargets('Red') == s.HasSeadTargets and d:_redPictureSeadThreatCatalog(1, false, true) == s.GetSeadThreatCatalog)
	assert(d:_redPictureSeadThreatCatalog(2, false, true) == s.GetSeadThreatCatalog and #calls == 3)
end)

test('S6: the two Director C3 sites read the gated catalog (source pin)', function()
	local src = readFile(zcPath)
	assert(src:find('local catalog = threatCatalog or self:_redPictureSeadThreatCatalog(\n\t\t\tdefendingSide, redDirectorOnly, true)', 1, true))
	assert(src:find('self:_redPictureSeadThreatCatalog%(\n%s*coalition%.side%.BLUE, GlobalSettings%.pvpEnabled ~= true, true%)'))
	local _, directorCatalogCalls = src:gsub('self%.battleCommander:GetSeadThreatCatalog%(', '')
	assert(directorCatalogCalls == 1, 'only the gated fallback may call GetSeadThreatCatalog directly')
end)

test('S6a/F1 pin: known non-sensor radar answers false (Q1), never ground truth', function()
	local d, RP, calls = samWorld(SAMS_ON, false, 0)
	RP.observe(d.redPicture, { id = 9, category = 'sam', typeName = 'Roland Radar', pos = { x = 0, z = 0 } }, 1000)
	RP.rollupZones(d.redPicture, SAM_ZONES, 1000)
	assert(d:_hasSeadTargets('Alpha') == false and #calls == 0)
	assert(#d:_redPictureSeadThreatCatalog(2, true, true).rows == 1) -- only the Bravo prior row (rng 0)
end)

test('S6 crash: getDescByName error and nil typeName do not throw', function()
	local d, RP, _, _, env = samWorld(SAMS_ON)
	env.Unit = { getDescByName = function() error('unknown type') end }
	RP.observe(d.redPicture, { id = 1, category = 'sam', typeName = 'NASAMS_Radar_MPQ64F1', pos = { x = 0, z = 0 } }, 1000)
	RP.observe(d.redPicture, { id = 2, category = 'sam', pos = { x = 5, z = 0 } }, 1000)
	RP.rollupZones(d.redPicture, SAM_ZONES, 1000)
	assert(d:_hasSeadTargets('Alpha') == true and d:_hasLongRangeSeadTargets('Alpha') == false)
	assert(d:_redPictureSeadThreatCatalog(2, true, true).rows[1].rangeNm == 20)
end)

test('S2 cache: a gated RED catalog is never served to BLUE or to an ungated call', function()
	local d, _, calls, s, env = samWorld(SAMS_ON, false, 0)
	local gated = d:_redPictureSeadThreatCatalog(2, true, true)
	assert(#calls == 0 and gated ~= s.GetSeadThreatCatalog)
	d.side = 2
	assert(d:_redPictureSeadThreatCatalog(2, true, true) == s.GetSeadThreatCatalog)
	d.side = 1
	env.RedFogOfWar = { enabled = true }
	assert(d:_redPictureSeadThreatCatalog(2, true, true) == s.GetSeadThreatCatalog and #calls == 2)
end)

-- Slice 4b (S7): detectedStrength. The original C4 is a spy (_operationTargetReadinessTruth).
local STRENGTH_ON = { enabled = true, detectedStrength = true }

local function strengthWorld(cfg, pvp, truth)
	local director, _, _, _, RP, env = directorWorld(cfg, pvp)
	local bc = director.battleCommander
	local zones = { Alpha = bc.zones[1], Red = bc.zones[2],
		Bravo = { zone = 'Bravo', side = 2, active = true, _cz = { point = { x = 50000, z = 0 }, radius = 1000 } },
		Charlie = { zone = 'Charlie', side = 2, active = true, _cz = { point = { x = 90000, z = 0 }, radius = 1000 } } }
	bc.zones[#bc.zones + 1] = zones.Bravo
	bc.zones[#bc.zones + 1] = zones.Charlie
	local calls = {}
	truth = truth or { 0.4, 7, 10 }
	director._operationTargetReadinessTruth = function(self, zone, ratioOnly)
		calls[#calls + 1] = { self = self, zone = zone, ratioOnly = ratioOnly }
		return truth[1], truth[2], truth[3]
	end
	director.redPicture = RP.new()
	local clock = { now = 1000 }
	env.timer.getAbsTime = function() return clock.now end
	return director, RP, calls, zones, clock, truth
end

local function seeGround(RP, pic, id, x, t)
	RP.observe(pic, { id = id, category = 'ground', typeName = 'M-1 Abrams', pos = { x = x, z = 0 } }, t)
end

test('S7: consolidate records ground-truth readiness only for BLUE zones seen this tick', function()
	local d, RP, calls, zones = strengthWorld(STRENGTH_ON)
	seeGround(RP, d.redPicture, 1, 0, 1000) -- in Alpha only
	d:_redPictureConsolidate(1000)
	assert(#calls == 1 and calls[1].self == d and calls[1].zone == zones.Alpha and calls[1].ratioOnly == true)
	local intel = d.redPicture.zoneIntel
	assert(intel.Alpha.observedReadiness == 0.4 and intel.Bravo == nil and intel.Red == nil)
	d:_redPictureConsolidate(1030) -- nothing new seen: no recording
	assert(#calls == 1)
	seeGround(RP, d.redPicture, 2, 50000, 1060) -- Bravo seen; Alpha's track is old
	d:_redPictureConsolidate(1060)
	assert(#calls == 2 and calls[2].zone == zones.Bravo and intel.Bravo.observedReadiness == 0.4)
	local d2, RP2, calls2 = strengthWorld(STRENGTH_ON, false, { nil, nil, 0 }) -- zone without upgrade slots
	seeGround(RP2, d2.redPicture, 1, 0, 1000)
	d2:_redPictureConsolidate(1000)
	assert(#calls2 == 1 and d2.redPicture.zoneIntel.Alpha.observedReadiness == nil)
end)

test('S7: gated C4 blends observed readiness with the prior (fresh, decayed, never seen)', function()
	local d, RP, calls, zones, clock = strengthWorld(STRENGTH_ON)
	assert(d:_redPictureDetectsStrength() == true)
	local r, b, u = d:_operationTargetReadiness(zones.Charlie) -- nothing observed yet: readinessPrior
	assert(r == 0.6 and b == 7 and u == 10 and calls[1].ratioOnly == nil)
	seeGround(RP, d.redPicture, 1, 0, 1000)
	d:_redPictureConsolidate(1000)
	assert(d:_operationTargetReadiness(zones.Alpha, true) == 0.4) -- fresh: conf 1
	clock.now = 1900 -- ground half-life 900: conf 0.5
	RP.setZoneReadiness(d.redPicture, 'Bravo', 0.8, 1900)
	assert(near(d:_operationTargetReadiness(zones.Alpha, true), 0.5)) -- 0.5 * 0.4 + 0.5 * mean(0.4, 0.8)
	assert(near(d:_operationTargetReadiness(zones.Bravo, true), 0.8))
	assert(near(d:_operationTargetReadiness(zones.Charlie, true), 0.6)) -- never seen: prior = mean observed
	assert(near(d:_redPictureStrengthRatio(zones.Alpha, 0.99), 0.5))
	local d2, _, _, z2 = strengthWorld(STRENGTH_ON, false, { nil, 3, 0 })
	local r2, b2, u2 = d2:_operationTargetReadiness(z2.Alpha)
	assert(r2 == nil and b2 == 3 and u2 == 0) -- no upgrade slots: original nil kept
end)

test('S2: C4 returns the original result and records nothing unless detectedStrength is on for RED PvE', function()
	local cases = {
		{ cfg = { enabled = true, detectedSams = true } },     -- detectedStrength off
		{ cfg = { enabled = false, detectedStrength = true } }, -- master off
		{ cfg = STRENGTH_ON, pvp = true },
		{ cfg = STRENGTH_ON, side = 2 },                         -- BLUE Director
		{ cfg = STRENGTH_ON, noPicture = true },
		{ cfg = STRENGTH_ON, zone = 'Red', gate = true },        -- RED target zone
	}
	for i, case in ipairs(cases) do
		local s1, s3 = {}, {}
		local d, RP, calls, zones = strengthWorld(case.cfg, case.pvp, { s1, 'built', s3 })
		if case.side then d.side = case.side end
		local pic = d.redPicture
		seeGround(RP, pic, 1, 0, 1000)
		if case.noPicture then d.redPicture = nil end
		if not case.gate then
			d:_redPictureConsolidate(1000)
			local alpha = pic.zoneIntel.Alpha
			assert(#calls == 0 and (alpha == nil or alpha.observedReadiness == nil), 'no recording, case ' .. i)
		end
		assert(d:_redPictureDetectsStrength() == (case.gate == true), 'case ' .. i)
		local zone = zones[case.zone or 'Alpha']
		local n0 = #calls
		local r, b, u = d:_operationTargetReadiness(zone, 'ro')
		assert(r == s1 and b == 'built' and u == s3, 'case ' .. i)
		assert(#calls == n0 + 1 and calls[n0 + 1].self == d and calls[n0 + 1].zone == zone and calls[n0 + 1].ratioOnly == 'ro')
		assert(d:_redPictureStrengthRatio(zone, 0.33) == 0.33, 'case ' .. i)
		assert(d:_operationTargetReadiness(nil) == s1, 'case ' .. i)
	end
end)

test('S7: one gated C4 entry point; the original is renamed and the result check uses the gated ratio (source pin)', function()
	local src = readFile(zcPath)
	local _, wrappers = src:gsub('function Director:_operationTargetReadiness%(', '')
	local _, truths = src:gsub('function Director:_operationTargetReadinessTruth%(', '')
	assert(wrappers == 1 and truths == 1)
	assert(extract(zcPath, '-- RED_PICTURE_DIRECTOR_BEGIN', '-- RED_PICTURE_DIRECTOR_END')
		:find('function Director:_operationTargetReadiness(targetZone, ratioOnly)', 1, true))
	assert(src:find('math.min(1, self:_redPictureStrengthRatio(targetZone, strengthRatio)))', 1, true))
end)

-- Slice 5 (S8): position blur (blurKillEvidence, blurAienShooter).
local function seqRng(values)
	local i = 0
	return function() i = i + 1; return values[(i - 1) % #values + 1] end
end

local function dist2d(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) end

test('S8: blurPoint is deterministic with an rng, keeps y, stays in the disk and is uniform by area', function()
	local RP = freshCore(nil)
	local p = { x = 100, y = 7, z = -50 }
	local a = RP.blurPoint(p, 300, seqRng({ 1, 0 })) -- r = 300, angle 0
	assert(a ~= p and near(a.x, 400) and near(a.z, -50) and a.y == 7)
	local b = RP.blurPoint(p, 300, seqRng({ 0.25, 0.25 })) -- r = 300 * sqrt(0.25) = 150, angle 90 deg
	assert(near(b.x, 100, 1e-6) and near(b.z, 100) and b.y == 7)
	local c = RP.blurPoint(p, 300, seqRng({ 0, 0.7 }))
	assert(near(c.x, 100) and near(c.z, -50))
	assert(p.x == 100 and p.y == 7 and p.z == -50, 'input untouched')
	math.randomseed(42)
	local maxD, sumD2, n = 0, 0, 2000
	for _ = 1, n do
		local d = dist2d(RP.blurPoint(p, 2000), p)
		maxD = math.max(maxD, d)
		sumD2 = sumD2 + d * d
	end
	assert(maxD <= 2000 + 1e-6)
	assert(math.abs(sumD2 / n / (2000 * 2000) - 0.5) < 0.05) -- uniform disk: E[d^2] = R^2 / 2
end)

local BLUR_KILL_ON = { enabled = true, blurKillEvidence = true }

test('S8: kill evidence keeps RED and tracked BLUE victims exact, blurs untracked BLUE victims', function()
	local director, _, _, _, RP, env = directorWorld(BLUR_KILL_ON)
	director.redPicture = RP.new()
	RP.observe(director.redPicture, { id = 11, category = 'air', pos = { x = 0, z = 0 } }, 1000)
	local p = { x = 5000, y = 1000, z = -3000 }
	local f = env.redPictureKillEvidencePoint
	assert(f(1, 11, p, 1000) == p and f(1, 99, p, 1000) == p) -- RED victim: own knowledge
	assert(f(2, 11, p, 1000) == p and f(2, 11, p) == p)        -- tracked BLUE (timer default now)
	assert(f(2, 11, p, 1200) == p)                            -- conf 0.315 >= 0.3
	assert(f(2, 11, p, 1240) ~= p)                            -- conf 0.25 < 0.3: blurred
	local q = f(2, 99, p, 1000, seqRng({ 1, 0 }))
	assert(q ~= p and near(q.x, 7000) and near(q.z, -3000) and q.y == 1000)
	assert(f(2, nil, p, 1000) ~= p)
	math.randomseed(7)
	for _ = 1, 200 do assert(dist2d(f(2, 99, p, 1000), p) <= 2000 + 1e-6) end
	director.redPicture = nil
	assert(f(2, 11, p, 1000) ~= p) -- no picture: not known, blurred
	local d2, _, _, _, RP2, env2 = directorWorld({ enabled = true, blurKillEvidence = true, samKnownThreshold = 0.5 })
	d2.redPicture = RP2.new()
	RP2.observe(d2.redPicture, { id = 11, category = 'air', pos = { x = 0, z = 0 } }, 1000)
	assert(env2.redPictureKillEvidencePoint(2, 11, p, 1120) == p) -- threshold inclusive (conf 0.5)
	assert(env2.redPictureKillEvidencePoint(2, 11, p, 1121) ~= p)
end)

test('S2: kill evidence returns the same point unless blurKillEvidence is on for the RED Director in PvE', function()
	local cases = {
		{ cfg = { enabled = true, detectedPlayers = true } }, -- blurKillEvidence off
		{ cfg = { enabled = false, blurKillEvidence = true } }, -- master off
		{ cfg = { enabled = true, blurKillEvidence = 1 } },   -- not a strict boolean
		{ cfg = nil },
		{ cfg = BLUR_KILL_ON, pvp = true },
		{ cfg = BLUR_KILL_ON, noDirector = true },
	}
	for i, case in ipairs(cases) do
		local director, _, _, _, RP, env = directorWorld(case.cfg, case.pvp)
		director.redPicture = RP.new()
		if case.noDirector then env.Director.instancesBySide = {} end
		local p = { x = 1, y = 2, z = 3 }
		local r = env.redPictureKillEvidencePoint(2, 99, p, 1000, function() return 0.9 end)
		assert(r == p and p.x == 1 and p.y == 2 and p.z == 3, 'case ' .. i)
		assert(env.redPictureKillEvidencePoint(2, 99, nil, 1000) == nil, 'case ' .. i)
	end
end)

local AIEN_ON = { enabled = true, blurAienShooter = true }

test('S8: AIEN shooter point for a RED group is blurred by detection state', function()
	local _, _, _, _, _, env = directorWorld(AIEN_ON)
	local f = env.redPictureAienShooterPoint
	local p = { x = 10, y = 4, z = 20 }
	local d = f(1, true, p, seqRng({ 1, 0 }))
	assert(d ~= p and near(d.x, 310) and near(d.z, 20) and d.y == 4)
	assert(near(f(1, false, p, seqRng({ 1, 0 })).x, 2010))
	assert(near(f(1, nil, p, seqRng({ 1, 0 })).x, 2010))
	math.randomseed(3)
	for _ = 1, 200 do
		assert(dist2d(f(1, true, p), p) <= 300 + 1e-6)
		assert(dist2d(f(1, false, p), p) <= 2000 + 1e-6)
	end
	assert(p.x == 10 and p.z == 20)
end)

test('S2: AIEN shooter point is the same table when off, PvP, for BLUE or without a point', function()
	local cases = {
		{ cfg = { enabled = true, blurKillEvidence = true } },  -- blurAienShooter off
		{ cfg = { enabled = false, blurAienShooter = true } },  -- master off
		{ cfg = { enabled = true, blurAienShooter = 'true' } }, -- not a strict boolean
		{ cfg = AIEN_ON, pvp = true },
		{ cfg = AIEN_ON, side = 2 },                              -- BLUE reacting group
	}
	for i, case in ipairs(cases) do
		local _, _, _, _, _, env = directorWorld(case.cfg, case.pvp)
		local p = { x = 1, y = 2, z = 3 }
		assert(env.redPictureAienShooterPoint(case.side or 1, true, p, function() return 0.9 end) == p, 'case ' .. i)
		assert(p.x == 1 and p.y == 2 and p.z == 3, 'case ' .. i)
	end
	local _, _, _, _, _, env = directorWorld(AIEN_ON)
	assert(env.redPictureAienShooterPoint(1, true, nil) == nil)
end)

-- The real AIEN call site, run as a function: it must not assume zoneCommanderv2.lua (RedPicture) is loaded.
local aienPath = root .. '/Common Scripts/AIEN.lua'
local function aienSite(env)
	local body = extract(aienPath, '-- Red fog of war (blurAienShooter', 'o_cat, s_cat = shooter:getCategory()')
	local chunk = assert(loadstring('return function(groupCoalition, s_detected, a_pos)\n' .. body
		.. '\nreturn a_pos end', '@aienSite'))
	setfenv(chunk, env)
	return chunk()
end

test('S8/S2: the AIEN call site blurs only through the gated helper and tolerates a missing RedPicture', function()
	local p = { x = 1, y = 2, z = 3 }
	assert(aienSite({ type = type })(1, true, p) == p)                             -- zoneCommanderv2 not loaded
	assert(aienSite({ type = type, RedPicture = {} })(1, true, p) == p)             -- no isEnabled
	local calls = 0
	local spyEnv = { type = type, RedPicture = { isEnabled = function() return false end },
		redPictureAienShooterPoint = function() calls = calls + 1 end }
	assert(aienSite(spyEnv)(1, true, p) == p and calls == 0)                        -- off: helper never called
	local _, _, _, _, _, env = directorWorld({ enabled = true, blurAienShooter = true })
	local site = aienSite(env)
	local r = site(1, true, p)
	assert(r ~= p and dist2d(r, p) <= 300 + 1e-6)
	assert(site(2, true, p) == p)
	env.RedFogOfWar.blurAienShooter = false                                          -- evaluated at call time
	assert(site(1, true, p) == p)
end)

test('S8: both PvE kill-evidence sites pass the victim side and id to the gated helper (source pin)', function()
	local src = readFile(zcPath)
	assert(src:find('redPictureKillEvidencePoint(targetSide, target.id_, target:getPoint()),', 1, true))
	assert(src:find("RedPicture.isEnabled('blurKillEvidence')\n\t\t\t\t\t\tand redPictureKillEvidencePoint(target:getCoalition(), target.id_, targetPoint) or targetPoint,", 1, true))
end)

-- Slice 6 (S9): external export / import. RedPicture.io is replaced by spies; no real file is touched.
local ADJUST, CONSUMED, EXPORT = 'S\\redpicture_adjust.lua', 'S\\redpicture_adjust.consumed.lua', 'S\\redpicture.lua'

local function fileWorld(cfg, files, pvp)
	local director, _, _, _, RP, env = directorWorld(cfg, pvp)
	director.redPicture = RP.new()
	files = files or {}
	local spy = { saves = {}, reads = {}, renames = {}, removes = {}, logs = {} }
	RP.io = {
		savesDir = function() return 'S\\' end,
		readFile = function(p) spy.reads[#spy.reads + 1] = p; return files[p] end,
		rename = function(a, b)
			spy.renames[#spy.renames + 1] = { a, b }
			if spy.renameFails then return nil, 'denied' end
			files[b], files[a] = files[a], nil
			return true
		end,
		remove = function(p)
			spy.removes[#spy.removes + 1] = p
			if spy.removeFails then return nil, 'denied' end
			files[p] = nil
			return true
		end,
		saveTable = function(p, name, data) spy.saves[#spy.saves + 1] = { path = p, name = name, data = data } end,
		log = function(m) spy.logs[#spy.logs + 1] = m end,
	}
	return director, RP, env, spy, files
end

local function snapshotCfg(t)
	local out = {}
	for k, v in pairs(t) do out[k] = type(v) == 'table' and snapshotCfg(v) or v end
	return out
end

local function sameCfg(a, b)
	for k, v in pairs(a) do
		if type(v) == 'table' then
			if type(b[k]) ~= 'table' or not sameCfg(v, b[k]) then return false end
		elseif b[k] ~= v then return false end
	end
	for k in pairs(b) do if a[k] == nil then return false end end
	return true
end

test('S9: default io seam builds the Saves path and delegates to Utils.saveTable', function()
	local _, _, _, _, RP, env = directorWorld({ enabled = true })
	assert(RP.io.savesDir() == nil) -- no lfs
	env.lfs = { writedir = function() return 'C:\\DCS\\' end }
	assert(RP.io.savesDir() == 'C:\\DCS\\Missions\\Saves\\')
	local got
	env.Utils = { saveTable = function(...) got = { ... } end }
	local data = {}
	RP.io.saveTable('p', 'n', data)
	assert(got[1] == 'p' and got[2] == 'n' and got[3] == data)
	assert(RP.io.readFile(root .. '/tests/__no_such_redpicture_file__.lua') == nil)
end)

test('S9: externalExport writes the header and the exported picture once per consolidate', function()
	local d, RP, _, spy = fileWorld({ enabled = true, externalExport = true })
	RP.observe(d.redPicture, { id = 12, category = 'sam', typeName = 'Hawk sr', pos = { x = 10, z = 0 } }, 900)
	d:_redPictureConsolidate(1000)
	assert(#spy.saves == 1 and #spy.reads == 0)
	local s = spy.saves[1]
	assert(s.path == EXPORT and s.name == 'RedPictureExport')
	assert(s.data.version == 1 and s.data.exportedAt == 1000)
	assert(s.data.tracks[1].id == 12 and s.data.tracks[1].ageSec == 100 and s.data.zoneIntel.Alpha)
	assert(RP.import(s.data, 0).tracks[12], 'export round-trips through import')
	d:_redPictureConsolidate(1030)
	assert(#spy.saves == 2)
end)

test('S9: export failures are silent and never stop the consolidate', function()
	local d, RP, _, spy = fileWorld({ enabled = true, externalExport = true, externalImport = true })
	RP.io.saveTable = function() error('disk full') end
	RP.io.readFile = function() error('no io') end
	RP.observe(d.redPicture, { id = 1, category = 'ground', pos = { x = 0, z = 0 } }, 1000)
	d:_redPictureConsolidate(1000)
	assert(d.redPicture.zoneIntel.Alpha)
	RP.io.savesDir = function() return nil end
	d:_redPictureConsolidate(1010)
	assert(#spy.saves == 0)
end)

test('S9: applyAdjustments applies whitelisted numbers clamped; switches, unknown keys and non-numbers ignored', function()
	local RP = freshCore(nil)
	local cfg = { enabled = true, detectedPlayers = true, halfLifeSec = 5 }
	local keys = RP.applyAdjustments(cfg, {
		enabled = false, detectedPlayers = false, debugMarkers = true, externalImport = false, foo = 3,
		sensorsPerStep = 12.6, stepSec = 0.1, halfLifeSec = { air = 5, ground = 'x', sam = 1e9 },
		dropBelow = '0.1', samKnownThreshold = 0 / 0, playerKnownThreshold = 0.5,
		samPrior = { airbase = -1, default = 0.4 }, samPriorRange = 1e9, readinessPrior = true,
		shooterErrorDetectedM = 100, shooterErrorUndetectedM = 30000,
	})
	assert(table.concat(keys, ',') == 'sensorsPerStep,stepSec,halfLifeSec.air,halfLifeSec.sam,playerKnownThreshold,'
		.. 'samPrior.airbase,samPrior.default,samPriorRange,shooterErrorDetectedM,shooterErrorUndetectedM', table.concat(keys, ','))
	assert(cfg.enabled == true and cfg.detectedPlayers == true and cfg.debugMarkers == nil and cfg.foo == nil)
	assert(cfg.externalImport == nil and cfg.dropBelow == nil and cfg.samKnownThreshold == nil and cfg.readinessPrior == nil)
	assert(cfg.sensorsPerStep == 13 and cfg.stepSec == 0.5 and cfg.playerKnownThreshold == 0.5)
	assert(cfg.halfLifeSec.air == 10 and cfg.halfLifeSec.ground == nil and cfg.halfLifeSec.sam == 86400)
	assert(cfg.samPrior.airbase == 0 and cfg.samPrior.default == 0.4 and cfg.samPriorRange == 150000)
	assert(cfg.shooterErrorDetectedM == 100 and cfg.shooterErrorUndetectedM == 20000)
	assert(#RP.applyAdjustments(cfg, 'x') == 0 and #RP.applyAdjustments(nil, { stepSec = 1 }) == 0)
	for _, range in ipairs(RP.ADJUST_RANGES) do
		assert(RP.DEFAULTS[range[1]] ~= nil and type(RP.DEFAULTS[range[1]]) ~= 'boolean', range[1])
	end
end)

test('S9: loadAdjustText is sandboxed: no globals, os.remove fails safely, bad text yields nil', function()
	local RP = freshCore({ enabled = true })
	local t = RP.loadAdjustText('return { stepSec = (os or io or RedFogOfWar or print or getfenv) and 1 or 2 }')
	assert(t and t.stepSec == 2)
	t = RP.loadAdjustText('RedPictureAdjust = { stepSec = 3 }')
	assert(t and t.stepSec == 3)
	local realRemove, called = os.remove, false
	os.remove = function() called = true end
	local v, err = RP.loadAdjustText('os.remove("x") return { stepSec = 4 }')
	os.remove = realRemove
	assert(v == nil and type(err) == 'string' and called == false)
	for _, bad in ipairs({ 'return {', 'return 5', 'error("boom")', string.dump(function() return {} end) }) do
		assert(RP.loadAdjustText(bad) == nil, bad)
	end
	assert(RP.loadAdjustText(nil) == nil)
end)

test('S9: externalImport applies the file to the live RedFogOfWar, renames it, and logs the keys', function()
	local cfg = { enabled = true, externalImport = true, detectedPlayers = true }
	local d, RP, env, spy, files = fileWorld(cfg, { [ADJUST] =
		'return { halfLifeSec = { air = 90 }, samPrior = { default = 0.4 }, enabled = false, detectedPlayers = false }' })
	d:_redPictureImportAdjust(); d:_redPictureConsolidate(1000)
	local live = env.RedFogOfWar
	assert(live.enabled == true and live.detectedPlayers == true and live.halfLifeSec.air == 90)
	assert(RP.config('halfLifeSec').air == 90 and RP.config('halfLifeSec').ground == 900 and RP.config('samPrior').default == 0.4)
	assert(#spy.renames == 1 and spy.renames[1][1] == ADJUST and spy.renames[1][2] == CONSUMED)
	assert(files[ADJUST] == nil and files[CONSUMED] and #spy.saves == 0)
	assert(spy.logs[#spy.logs]:find('halfLifeSec.air, samPrior.default', 1, true))
	live.halfLifeSec.air = 200
	d:_redPictureImportAdjust(); d:_redPictureConsolidate(1030)
	assert(live.halfLifeSec.air == 200 and #spy.renames == 1)
end)

test('S9: a file that cannot be renamed is removed; if both fail it is still never applied twice', function()
	local d, _, env, spy, files = fileWorld({ enabled = true, externalImport = true }, { [ADJUST] = 'return { stepSec = 2 }' })
	spy.renameFails = true
	d:_redPictureImportAdjust(); d:_redPictureConsolidate(1000)
	assert(env.RedFogOfWar.stepSec == 2 and files[ADJUST] == nil and spy.removes[#spy.removes] == ADJUST)
	local d2, _, env2, spy2, files2 = fileWorld({ enabled = true, externalImport = true }, { [ADJUST] = 'return { stepSec = 2 }' })
	spy2.renameFails, spy2.removeFails = true, true
	d2:_redPictureImportAdjust(); d2:_redPictureConsolidate(1000)
	assert(env2.RedFogOfWar.stepSec == 2 and files2[ADJUST])
	env2.RedFogOfWar.stepSec = 7
	d2:_redPictureImportAdjust(); d2:_redPictureConsolidate(1030)
	assert(env2.RedFogOfWar.stepSec == 7)
end)

test('S9: a malformed adjust file changes nothing, stays in place and is logged once', function()
	for _, text in ipairs({ 'return {', 'os.remove("x")', 'return "nope"' }) do
		local d, _, env, spy, files = fileWorld({ enabled = true, externalImport = true, debugMarkers = true }, { [ADJUST] = text })
		local before = snapshotCfg(env.RedFogOfWar)
		d:_redPictureImportAdjust(); d:_redPictureConsolidate(1000)
		d:_redPictureImportAdjust(); d:_redPictureConsolidate(1030)
		assert(sameCfg(before, env.RedFogOfWar), text)
		assert(files[ADJUST] == text and #spy.renames == 0 and #spy.removes == 0 and #spy.logs == 1, text)
	end
end)

test('S2/S9: with a file switch off, master off, PvP or BLUE no file is read or written', function()
	local cases = {
		{ cfg = { enabled = true, detectedPlayers = true } },
		{ cfg = { enabled = false, externalExport = true, externalImport = true } },
		{ cfg = { enabled = true, externalExport = 1, externalImport = 'true', detectedPlayers = true } },
		{ cfg = { enabled = true, externalExport = true, externalImport = true }, pvp = true },
		{ cfg = { enabled = true, externalExport = true, externalImport = true }, side = 2 },
	}
	for i, case in ipairs(cases) do
		local d, _, env, spy = fileWorld(case.cfg, { [ADJUST] = 'return { stepSec = 2 }' }, case.pvp)
		if case.side then d.side = case.side end
		local before = snapshotCfg(env.RedFogOfWar)
		d:_redPictureImportAdjust(); d:_redPictureConsolidate(1000)
		assert(d:_redPictureExport(1000) == false and d:_redPictureImportAdjust() == nil, 'case ' .. i)
		assert(#spy.reads == 0 and #spy.saves == 0 and #spy.renames == 0 and #spy.removes == 0, 'case ' .. i)
		assert(sameCfg(before, env.RedFogOfWar), 'case ' .. i)
	end
end)

test('S9 B1: the RED tick imports adjustments before (and without) a picture', function()
	local src = readFile(zcPath)
	local i = src:find('self:_redPictureImportAdjust() -- no-op unless externalImport is on; needs no picture', 1, true)
	local j = src:find('if self.redPicture then self:_redPictureConsolidate(now) end', 1, true)
	assert(i and j and i < j, 'import must run in the tick before the picture check')
end)

test('S9 probe: sandbox exposes only string methods; no metatables, loaders or env', function()
	local RP = freshCore({ enabled = true })
	local t = RP.loadAdjustText('return { stepSec = (getmetatable or setmetatable or loadstring or load or getfenv or newproxy or debug or string) and 9 or 2, sensorsPerStep = ("x"):rep(2) == "xx" and 3 or 4 }')
	assert(t and t.stepSec == 2 and t.sensorsPerStep == 3)
	assert(RP.loadAdjustText('local b = ("").dump(function() end) return loadstring(b)()') == nil)
	assert(RP.loadAdjustText('return setmetatable({}, {__index=function() end})') == nil)
	assert(RP.loadAdjustText(string.rep(' ', 70000) .. 'return {}') == nil) -- size limit
	assert(RP.loadAdjustText('while true do end') == nil) -- instruction budget
	local v, err = RP.loadAdjustText('error({})')
	assert(v == nil and type(err) == 'string')
end)

test('S9 probe: +/-inf clamp to range ends, NaN ignored', function()
	local RP = freshCore(nil)
	local cfg = {}
	RP.applyAdjustments(cfg, RP.loadAdjustText('return { stepSec = 1/0, samPriorRange = -1/0, dropBelow = 0/0 }'))
	assert(cfg.stepSec == 30 and cfg.samPriorRange == 1000 and cfg.dropBelow == nil)
end)

print(string.format('%d passed, %d failed', passed, failed))
os.exit(failed == 0 and 0 or 1)
