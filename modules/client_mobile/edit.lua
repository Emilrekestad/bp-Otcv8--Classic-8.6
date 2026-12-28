-- Edit Layout: the player moves and resizes what is on the phone screen with a finger.
-- The character stands still meanwhile. Upright and sideways are kept apart. A place is
-- the distance to the nearest edges, so it holds when the browser bar comes and goes.

local SETTING = "phonePlaces"
local CORNER = 34 -- the part of a frame that resizes
local LEAST, MOST = 0.6, 2

-- name on the frame, can be resized
local PARTS = {
	{ "status", "Health", true },
	{ "map", "Map", true },
	{ "menu", "Menu" },
	{ "targets", "Monsters" },
	{ "lines", "Chat lines" },
	{ "pad", "Walk pad", true },
	{ "keys", "Hotkeys", true },
	{ "side", "Buttons" },
	{ "bag", "Bag", true },
	{ "loot", "Loot", true },
	{ "gear", "Equipment", true }
}

local places = nil
local area = { left = 0, top = 0, right = 0, bottom = 0, upright = true }
local rects = {} -- where layout() put each part
local editor = nil
local before = nil -- what Cancel brings back
local grip = nil -- the part under the finger
local redraw = nil
local oldMove = nil
local wasOpen = false -- the bag, before

local function copy(from)
	local to = {}

	for key, value in pairs(from) do
		to[key] = type(value) == "table" and copy(value) or value
	end

	return to
end

local function spots()
	places = places or g_settings.getNode(SETTING) or {}

	local name = area.upright and "upright" or "sideways"

	places[name] = places[name] or {}

	return places[name]
end

function setArea(left, top, right, bottom, upright)
	area = { left = left, top = top, right = right, bottom = bottom, upright = upright }
end

function isEditing()
	return editor ~= nil
end

-- how much bigger or smaller the player made a part
function sizeOf(id)
	local spot = spots()[id]

	return math.max(LEAST, math.min(MOST, spot and tonumber(spot.size) or 1))
end

function isMoved(id)
	local spot = spots()[id]

	return spot ~= nil and spot.x ~= nil
end

-- the player's place for a part, or the one it has by itself; always on the screen
function placeOf(id, x, y, width, height)
	local spot = spots()[id]

	if spot and spot.x then
		x = spot.toRight == "yes" and area.right - tonumber(spot.x) - width or area.left + tonumber(spot.x)
		y = spot.toBottom == "yes" and area.bottom - tonumber(spot.y) - height or area.top + tonumber(spot.y)
		x = math.max(area.left, math.min(x, area.right - width))
		y = math.max(area.top, math.min(y, area.bottom - height))
	end

	rects[id] = { x = math.floor(x), y = math.floor(y), width = math.floor(width), height = math.floor(height) }

	return rects[id].x, rects[id].y
end

function forget(id)
	rects[id] = nil
end

function resetPlaces()
	places = {}

	g_settings.setNode(SETTING, places)
end

-- ------------------------------------------------------------------ the finger

local function setSpot(id, rect, size)
	local spot = spots()[id] or {}
	local toRight = rect.x + rect.width / 2 > (area.left + area.right) / 2
	local toBottom = rect.y + rect.height / 2 > (area.top + area.bottom) / 2

	spot.toRight, spot.toBottom = toRight and "yes" or "no", toBottom and "yes" or "no"
	spot.x = math.floor(math.max(0, toRight and area.right - rect.x - rect.width or rect.x - area.left))
	spot.y = math.floor(math.max(0, toBottom and area.bottom - rect.y - rect.height or rect.y - area.top))
	spot.size = size or spot.size

	spots()[id] = spot
end

local function placeFrames()
	-- nothing in the way of the finger
	editor.bar:setVisible(grip == nil)

	for _, part in ipairs(PARTS) do
		local frame, rect = editor.frames:getChildById(part[1]), rects[part[1]]

		frame:setVisible(rect ~= nil)

		if rect then
			frame:setPosition({ x = rect.x - 2, y = rect.y - 2 })
			frame:setSize({ width = rect.width + 4, height = rect.height + 4 })
			frame:setOn(grip ~= nil and grip.id == part[1])
		end
	end
end

-- the screen follows the finger, but not more often than a weak phone can draw it
local function draw()
	if redraw then
		return
	end

	redraw = scheduleEvent(function ()
		redraw = nil

		if editor then
			layout()
		end
	end, 50)
end

-- the smallest part under the finger, so nothing is out of reach behind a bigger one
local function partAt(point)
	local best = nil

	for _, part in ipairs(PARTS) do
		local rect = rects[part[1]]

		if rect and point.x >= rect.x - 6 and point.x <= rect.x + rect.width + 6 and point.y >= rect.y - 6 and point.y <= rect.y + rect.height + 6 then
			if not best or rect.width * rect.height < best.rect.width * best.rect.height then
				best = { id = part[1], rect = rect, resizes = part[3] }
			end
		end
	end

	return best
end

local function press(point)
	grip = partAt(point)

	if grip then
		local rect = grip.rect

		grip.from, grip.size = point, sizeOf(grip.id)
		grip.corner = grip.resizes and point.x > rect.x + rect.width - CORNER and point.y > rect.y + rect.height - CORNER
	end

	placeFrames()
end

local function move(point)
	if not grip then
		return
	end

	local rect = grip.rect
	local x, y = point.x - grip.from.x, point.y - grip.from.y

	if grip.corner then
		-- the opposite corner stays where it is
		local size = grip.size * math.max(0.3, 1 + (x / rect.width + y / rect.height) / 2)

		size = math.max(LEAST, math.min(MOST, size))

		setSpot(grip.id, rect, size)

		local spot = spots()[grip.id]

		spot.toRight, spot.toBottom, spot.x, spot.y = "no", "no", rect.x - area.left, rect.y - area.top
	else
		setSpot(grip.id, {
			x = math.max(area.left, math.min(rect.x + x, area.right - rect.width)),
			y = math.max(area.top, math.min(rect.y + y, area.bottom - rect.height)),
			width = rect.width,
			height = rect.height
		})
	end

	draw()
end

local function release()
	if not grip then
		return
	end

	-- after a resize the place counts from the nearest edges again
	if grip.corner and rects[grip.id] and isMoved(grip.id) then
		layout()
		setSpot(grip.id, rects[grip.id])
	end

	grip = nil

	draw()
end

-- ------------------------------------------------------------------ start, stop

function editChanged()
	if editor then
		placeFrames()
		editor:raise()
	end
end

function stopEditing(keepIt)
	if not editor then
		return
	end

	if not keepIt then
		places = before
	end

	editor:destroy()

	editor, before, grip = nil
	g_ui.onMouseMove = oldMove

	if not wasOpen then
		hideBag()
	end

	g_settings.setNode(SETTING, places or {})
	keep("phoneEdited", 1)

	if g_game.isOnline() then
		layout()
	end
end

function startEditing()
	if editor or not g_game.isOnline() then
		return
	end

	spots()

	before = copy(places)
	editor = g_ui.createWidget("PhoneEditor", g_ui.getRootWidget())

	for _, part in ipairs(PARTS) do
		local frame = g_ui.createWidget("PhoneFrame", editor.frames)

		frame:setId(part[1])
		frame.name:setText(tr(part[2]))
		frame.corner:setVisible(part[3] == true)
	end

	-- A finger that waits before it moves arrives as the right button, which is let go at
	-- once. So the end of a touch is read from the pointer, which then leaves the screen.
	editor.onMousePress = function (_, point)
		press(point)

		return true
	end
	editor.onMouseRelease = function () return true end

	oldMove = g_ui.onMouseMove

	g_ui.onMouseMove = function (point, moved)
		if point.x < 0 then
			release()
		else
			move(point)
		end

		return oldMove and oldMove(point, moved)
	end

	editor.bar.onMousePress = function () return true end
	editor.bar.ok.onClick = function () stopEditing(true) end
	editor.bar.cancel.onClick = function () stopEditing(false) end
	editor.bar.reset.onClick = function ()
		places[area.upright and "upright" or "sideways"] = {}

		layout()
	end

	wasOpen = isBagOpen()

	openBackpack()
	close()
	layout()
end
