-- The bag, the equipment and the loot of the phone screen: small panels in squares a
-- finger can hit, on top of the map. What lies in a body or a chest has a panel of its
-- own, so the bag stays where it is (loot.lua says which is which, and what a tap does).
-- They only show what the game already keeps; each square is an ordinary UIItem with the
-- place of its slot, so tapping, holding and dragging work as in the windows of a
-- computer. Sizes are the player's choice (OPTIONS in mobile.lua).

local SQUARES = { 36, 41, 48 }
local COLUMNS = { 4, 5, 6 }
local GAP = 2
local EDGE = 5
local HEAD = 34

local bag, gear, loot = nil
local room = nil -- the space on the screen, from placeBag

-- the container that is shown in each panel, and the page of it
local views = { bag = { page = 0 }, loot = { page = 0 } }
local visible = false
local byItself = nil -- a corpse opened the bag: it closes with the corpse
local since = 0 -- when this character came in
local waiting = false
local ground = nil -- the corpse or chest the player tapped: position, id, tries

-- how solid the plate of the bag is; the things in it always are
local PLATES = { "#ffffffff", "#ffffffb0", "#ffffff55" }
local LEAST_LOOT = 4 -- squares next to each other, so the keys at the top have room
local TIER_FROM = 36 -- on a smaller square the tier would cover the thing

-- slot on the body: column and row upright, column and row sideways, picture while empty
local BODY = {
	{ InventorySlotNeck, 0, 0, 1, 0, "neck" },
	{ InventorySlotHead, 1, 0, 0, 0, "head" },
	{ InventorySlotBack, 2, 0, 4, 0, "back" },
	{ InventorySlotLeft, 0, 1, 0, 1, "left-hand" },
	{ InventorySlotBody, 1, 1, 2, 0, "body" },
	{ InventorySlotRight, 2, 1, 1, 1, "right-hand" },
	{ InventorySlotFinger, 0, 2, 2, 1, "finger" },
	{ InventorySlotLeg, 1, 2, 3, 0, "legs" },
	{ InventorySlotAmmo, 2, 2, 3, 1, "ammo" },
	{ InventorySlotFeet, 1, 3, 4, 1, "feet" }
}

local EVENTS = {
	onOpen = function (container, previous) onBagOpen(container, previous) end,
	onClose = function (container) onBagClose(container) end,
	onSizeChange = function () bagChanged() end,
	onUpdateItem = function () bagChanged() end
}
local PLAYER_EVENTS = {
	onInventoryChange = function () bagChanged() end,
	onFreeCapacityChange = function () bagChanged() end,
	onSoulChange = function () bagChanged() end
}

local function put(widget, parent, x, y, width, height)
	widget:breakAnchors()
	widget:setPosition({ x = math.floor(parent:getX() + x), y = math.floor(parent:getY() + y) })
	widget:setSize({ width = math.floor(width), height = math.floor(height) })
end

-- the open containers of one panel: what the player carries, or what lies outside
local function containers(which)
	local list = {}

	for _, container in pairs(g_game.getContainers()) do
		if (outsideKind(container:getId()) ~= nil) == (which == "loot") then
			table.insert(list, container)
		end
	end

	table.sort(list, function (a, b)
		return a:getId() < b:getId()
	end)

	return list
end

local function shown(which)
	local id = views[which].id

	return id and g_game.getContainer(id) or containers(which)[1]
end

-- the server turns a request down that comes right after another one, so ask again
function openBackpack(tries)
	local player = g_game.getLocalPlayer()
	local item = player and player:getInventoryItem(InventorySlotBack)

	if not bag or #containers("bag") > 0 or not item or not item:isContainer() then
		return
	end

	g_game.open(item)

	if (tries or 0) < 3 then
		scheduleEvent(function ()
			openBackpack((tries or 0) + 1)
		end, 1200)
	end
end

-- ------------------------------------------------------------------ start, stop

function bagInit()
	connect(Container, EVENTS)
	connect(LocalPlayer, PLAYER_EVENTS)
end

function bagTerminate()
	disconnect(Container, EVENTS)
	disconnect(LocalPlayer, PLAYER_EVENTS)
	bagOffline()
end

local function blockTap()
	return true
end

function bagOnline()
	bagOffline()

	since = g_clock.millis()
	views = { bag = { page = 0 }, loot = { page = 0 } }
	byItself = nil

	-- not children of the overlay: a rune or a rope can be used on a thing in the bag
	local root = modules.game_interface.getRootPanel()

	bag = g_ui.createWidget("PhoneBag", root)
	gear = g_ui.createWidget("PhoneBag", root)
	loot = g_ui.createWidget("PhoneBag", root)

	for which, panel in pairs({ bag = bag, loot = loot, gear = gear }) do
		panel.onMousePress, panel.onMouseRelease = blockTap, blockTap

		-- let go between the squares: into what the panel shows
		if panel ~= gear then
			function panel:onDrop(dragged)
				return dropInto(shown(which), dragged)
			end
		end
	end

	-- the bag was open last time
	if g_settings.getNumber("phoneBagOpen", 0) == 1 then
		scheduleEvent(openBackpack, 1500)
	end
end

function bagOffline()
	for _, widget in pairs({ bag = bag, gear = gear, loot = loot }) do
		widget:destroy()
	end

	bag, gear, loot, room, ground = nil
end

function isBagOpen()
	return byItself ~= nil or g_settings.getNumber("phoneBagOpen", 0) == 1
end

-- a bag that only opened to choose from it goes away again
function hideBag()
	byItself = nil
end

-- the key under the thumb
function toggleBag()
	-- shown but empty, after a change of backpack: open the new one
	local open = not isBagOpen() or #containers("bag") == 0

	byItself = nil

	keep("phoneBagOpen", open and 1 or 0)

	if open then
		openBackpack()
	end

	showOpen()
end

-- a corpse or a chest next to the player
function openOnGround(thing, position)
	-- a second tap closes it
	local again = ground and ground.id and g_game.getContainer(ground.id) and ground.position.x == position.x and ground.position.y == position.y and ground.position.z == position.z

	ground = not again and { position = position } or nil

	g_game.open(thing)
end

-- A fresh corpse turns into an older one after a few seconds, and the server closes it
-- on the screen then. Open it again, so the loot stays under the thumb. The server may
-- still count it as open: then the first try only closes it, so there are two.
local openAgain

function openAgain(corpse)
	local player = g_game.getLocalPlayer()
	local from = player and player:getPosition()
	local at = corpse.position

	corpse.waiting = false

	if ground ~= corpse or corpse.id then
		return
	end

	corpse.tries = (corpse.tries or 0) + 1

	if not bag or not from or from.z ~= at.z or math.max(math.abs(from.x - at.x), math.abs(from.y - at.y)) > 1 then
		ground = nil

		return
	end

	local tile = g_map.getTile(at)
	local thing = tile and tile:getTopUseThing()

	if thing and thing:isContainer() then
		g_game.open(thing)
	end

	if corpse.tries < 2 then
		corpse.waiting = true

		scheduleEvent(function () openAgain(corpse) end, 500)
	end
end

-- A corpse, a chest or a bag the player opens shows itself. What the server opens again by
-- itself at the login does not.
function onBagOpen(container, previous)
	if not bag then
		return
	end

	local id = container:getId()

	if noteOpened(container, previous) then
		if ground and not ground.id then
			ground.id = id
		end

		views.loot = { id = id, page = 0 }
	elseif g_clock.millis() - since > 3000 then
		views.bag = { id = id, page = 0 }

		if not isBagOpen() then
			byItself = id
		end
	end

	bagChanged()
end

function onBagClose(container)
	-- a bag inside it opened in its place, or the one around it: nothing went away
	if g_game.getContainer(container:getId()) then
		return bagChanged()
	end

	if ground and ground.id == container:getId() then
		local corpse = ground

		corpse.id = nil

		if (corpse.tries or 0) >= 2 then
			ground = nil
		elseif not corpse.waiting then
			corpse.waiting = true

			scheduleEvent(function () openAgain(corpse) end, 200)
		end
	end

	for _, view in pairs(views) do
		if view.id == container:getId() then
			view.id, view.page, view.most = nil, 0, nil
		end
	end

	noteClosed(container:getId())

	if byItself == container:getId() then
		byItself = nil
	end

	bagChanged()
end

-- many things change at once: one look at them is enough
function bagChanged()
	if waiting or not bag then
		return
	end

	waiting = true

	addEvent(function ()
		waiting = false

		if bag and room then
			showOpen()
		end
	end)
end

-- ------------------------------------------------------------------ what it looks like

function placeBag(space)
	room = space
end

local function show(widget, item)
	widget:setItem(item)
	ItemsDatabase.setTier(widget, item)

	if widget:getWidth() < TIER_FROM then
		widget.tier:setVisible(false)
	end

	widget:setImageColor(PLATES[choice("phoneBagOpacity")])
	widget.ghost:setVisible(item == nil)
end

local function square(panel, position, column, row, size)
	local widget = g_ui.createWidget("PhoneThing", panel.things)

	widget.position = position

	put(widget, panel, EDGE + column * (size + GAP), HEAD + 4 + row * (size + GAP), size, size)

	return widget
end

local function headKey(panel, x, icon, onClick)
	local key = g_ui.createWidget("PhoneHeadKey", panel.head)

	put(key, panel, x, EDGE, HEAD - 4, HEAD - 4)

	key.onClick = onClick

	if icon then
		key.icon:setImageSource("/images/game/mobile/phone_" .. icon)
	end

	return key
end

local function capital(name)
	return name:sub(1, 1):upper() .. name:sub(2)
end

-- a big chest has more than fits: first the rest of what the server sent, then the
-- next part from the server, then the start again
local function nextPage(view, container, perPage, used)
	if (view.page + 1) * perPage < used then
		view.page = view.page + 1
	else
		view.page = 0

		if container:hasPages() then
			local next = container:getFirstIndex() + container:getCapacity()

			g_game.seekInContainer(container:getId(), next < container:getSize() and next or 0)
		end
	end

	bagChanged()
end

-- a panel at its own place, or where the player put it
local function settle(panel, id, x, y)
	x, y = placeOf(id, x, y, panel:getWidth(), panel:getHeight())

	panel:setPosition({ x = x, y = y })
	panel:setImageColor(PLATES[choice("phoneBagOpacity")])
end

-- space: the height there is for squares, place: says where a panel of this size stands
local function fillBag(which, columns, size, space, place)
	local panel, view, container = which == "loot" and loot or bag, views[which], shown(which)
	local capacity = container and container:getCapacity() or 0

	-- of a corpse or a chest only the part that is in use
	local short = which == "loot" and container and container:getSize() <= capacity
	local used = short and math.max(1, math.min(capacity, container:getItemsCount())) or capacity

	-- as many squares as it had at first, so they stay under the finger that empties them
	if short then
		view.most = math.max(view.most or 1, used)
		used = math.min(capacity, view.most)
	end

	if which == "loot" then
		columns = math.max(LEAST_LOOT, math.min(columns, used))
	end

	-- a little smaller rather than a second page, but only if that is enough
	local fitting = math.floor(space / math.max(1, math.ceil(used / columns))) - GAP

	if fitting >= 34 or isMoved(which) and fitting >= 24 then
		size = math.min(size, fitting)
	end

	local rows = math.max(1, math.min(math.ceil(used / columns), math.floor(space / (size + GAP))))
	local perPage = columns * rows

	if view.page * perPage >= math.max(1, used) then
		view.page = 0
	end

	local list = containers(which)
	local width = columns * (size + GAP) - GAP + EDGE * 2
	local height = HEAD + 4 + rows * (size + GAP) - GAP + EDGE

	put(panel, panel, 0, 0, width, height)
	settle(panel, which, place(width, height))

	panel.head:destroyChildren()

	-- close, next page and up on the right, the open containers on the left
	local step = HEAD - 2
	local right = width - EDGE - HEAD + 4

	headKey(panel, right, "close", function ()
		if which == "loot" then
			ground = nil

			if container then
				g_game.close(container)
			end

			return
		end

		byItself = nil

		keep("phoneBagOpen", 0)
		showOpen()
	end)

	if which == "loot" then
		right = right - step

		headKey(panel, right, "bag", function () openLootBags() end)
	end

	if container and (used > perPage or container:hasPages() and container:getSize() > capacity) then
		right = right - step

		headKey(panel, right, "next", function () nextPage(view, container, perPage, used) end)
	end

	if container and container:hasParent() then
		right = right - step

		headKey(panel, right, "up", function () g_game.openParent(container) end)
	end

	local fit = math.max(1, math.floor((right - EDGE) / step))

	while #list > fit do
		table.remove(list, list[1] == container and 2 or 1)
	end

	local x = EDGE

	-- one body needs no key to choose it
	if which == "loot" and #list < 2 then
		list = {}
	end

	for _, one in ipairs(list) do
		local id, picture = one:getId(), one:getContainerItem()
		local key = headKey(panel, x, nil, function ()
			views[which] = { id = id, page = 0 }

			bagChanged()
		end)

		key.picture:setItemId(picture and picture:getId() or 2854)
		key:setOn(one == container)

		-- a thing that is let go on it goes in, without opening it
		function key:onDrop(dragged)
			return dropInto(g_game.getContainer(id), dragged)
		end

		x = x + step
	end

	local free = container and container:getCapacity() - container:getItemsCount() or 0
	local text = container and (right - x > 120 and capital(container:getName()) .. "  " or "") .. (right - x > 40 and container:getItemsCount() .. "/" .. capacity or "") or tr("Nothing is open")

	if which == "loot" then
		text = container and lootTitle(container, right - x) or tr("Loot")
	end

	put(panel.title, panel, x + 4, EDGE + 8, right - x - 6, 16)
	panel.title:setText(text)
	panel.title:setColor(which == "bag" and container and free == 0 and "#ff8080" or "#dfdfdf")

	-- the squares are made anew only when there are others to show
	local look = table.concat({ container and container:getId() or -1, capacity, used, view.page, perPage, columns, size, panel:getX(), panel:getY() }, ":")

	if panel.view ~= look then
		panel.view = look

		panel.things:destroyChildren()

		for index = view.page * perPage, math.min(which == "loot" and used or capacity, (view.page + 1) * perPage) - 1 do
			local at = index - view.page * perPage

			square(panel, container:getSlotPosition(index), at % columns, math.floor(at / columns), size).slot = index
		end
	end

	for _, widget in ipairs(panel.things:getChildren()) do
		widget.position = container:getSlotPosition(widget.slot)

		show(widget, container:getItem(widget.slot))
	end
end

local function fillGear(size)
	local player = g_game.getLocalPlayer()
	local columns, rows = room.upright and 3 or 5, room.upright and 4 or 2
	local width = columns * (size + GAP) - GAP + EDGE * 2

	put(gear, gear, 0, 0, width, HEAD + 4 + rows * (size + GAP) - GAP + EDGE)
	settle(gear, "gear", room.right - width, room.gearY)

	local view = table.concat({ size, columns, gear:getX(), gear:getY() }, ":")

	if gear.view ~= view then
		gear.view = view

		gear.head:destroyChildren()
		gear.things:destroyChildren()
		put(gear.title, gear, EDGE + 4, EDGE + 8, width - HEAD - EDGE * 2, 16)
		headKey(gear, width - EDGE - HEAD + 4, "close", function ()
			keep("phoneGear", 1)
			showOpen()
		end)

		for _, slot in ipairs(BODY) do
			local widget = square(gear, { x = 65535, y = slot[1], z = 0 }, slot[room.upright and 2 or 4], slot[room.upright and 3 or 5], size)

			widget.slot = slot[1]

			widget.ghost:setImageSource("/images/game/slots/" .. slot[6])
		end
	end

	gear.title:setText(tr("Cap: %d", player:getFreeCapacity()))

	for _, widget in ipairs(gear.things:getChildren()) do
		show(widget, player:getInventoryItem(widget.slot))
	end
end

-- Returns the place of the bag on the screen while it is shown.
function showBag(possible)
	if not bag or not room then
		return nil
	end

	-- both are needed to choose from, and to be moved
	local both = isAssigning() or isEditing()

	visible = possible and (both or isBagOpen())

	local withGear = visible and (both or choice("phoneGear") == 2)
	local columns = COLUMNS[choice("phoneBagWide")]
	local size = SQUARES[choice("phoneBagSize")]

	local gearColumns, gearRows = room.upright and 3 or 5, room.upright and 4 or 2

	-- both next to each other, and the whole body above the character
	while (columns + (withGear and gearColumns or 0)) * (size + GAP) + EDGE * 4 + 6 > room.right - room.x do
		size = size - 1
	end

	local gearSize = math.min(size, math.floor((room.gearBottom - room.gearY - HEAD - 4 - EDGE) / gearRows) - GAP)

	-- what the player made of them, as long as it is on the screen
	local across, down = room.edge - room.left - EDGE * 2, room.floor - room.top - HEAD - 4 - EDGE

	size = math.max(24, math.min(math.floor(size * sizeOf("bag")), math.floor(across / columns) - GAP))
	gearSize = math.max(24, math.min(math.floor(gearSize * sizeOf("gear")), math.floor(across / gearColumns) - GAP, math.floor(down / gearRows) - GAP))

	bag:setVisible(visible)
	gear:setVisible(withGear)
	overlay.bag:setOn(visible)

	local player = g_game.getLocalPlayer()
	local back = player and player:getInventoryItem(InventorySlotBack)

	overlay.bag.picture:setItemId(back and back:getId() or 2854)

	if not visible then
		forget("bag")
		forget("gear")

		return nil
	end

	fillBag("bag", columns, size, (isMoved("bag") and room.floor - room.top or room.bottom - room.y) - HEAD - 4 - EDGE, function ()
		return room.x, room.y
	end)
	bag:raise()

	if withGear then
		fillGear(gearSize)
		gear:raise()
	else
		forget("gear")
	end

	-- the monsters stand next to it only while it is where it was
	return not isMoved("bag") and bag:getRect() or nil
end

-- The loot stands under the character, in reach of both thumbs. It is there as long as
-- a body or a chest is open. Returns its place on the screen.
function showLoot(possible)
	if not loot or not room then
		return nil
	end

	local on = possible and (#containers("loot") > 0 or isEditing())

	loot:setVisible(on)

	if not on then
		forget("loot")

		return nil
	end

	-- the last thing is out: nothing more to see in this one
	local container = shown("loot")

	if container and container:getItemsCount() == 0 and emptied(container) then
		if container:hasParent() then
			-- a bag in the body: back to the rest of the body
			g_game.openParent(container)
		else
			ground = nil

			g_game.close(container)
		end
	end

	local at = room.loot
	local moved = isMoved("loot")
	local size = math.max(24, math.floor(SQUARES[choice("phoneBagSize")] * sizeOf("loot")))
	local wide = moved and room.edge - room.left or at.right - at.x
	local columns = math.max(LEAST_LOOT, math.min(8, math.floor((wide - EDGE * 2 + GAP) / (size + GAP))))

	fillBag("loot", columns, size, (moved and room.floor - room.top or at.bottom - at.y) - HEAD - 4 - EDGE, function (width)
		return at.middle and (at.x + at.right - width) / 2 or at.right - width, at.y
	end)
	loot:raise()

	return loot:getRect()
end

-- The key or panel a dragged thing would go into, for the light around it.
function dropKeyAt(point)
	for _, panel in pairs({ bag = bag, loot = loot }) do
		if panel:isVisible() and panel:containsPoint(point) then
			for _, key in ipairs(panel.head:getChildren()) do
				if key.onDrop and key:containsPoint(point) then
					return key
				end
			end

			return nil
		end
	end

	return overlay.bag:isVisible() and overlay.bag:containsPoint(point) and overlay.bag or nil
end
