-- Loot on the phone screen. A tap on a thing in a body puts it in the bag the player
-- chose for its kind; the bags are chosen in "Loot Bags" in the menu. The server keeps
-- the choice and does the move (data/scripts/network/loot_bags), so it also works for a
-- bag that is closed. Dragging: a thing goes into every open bag, also through its key,
-- and a finger that rests on a thing first can still drag it.

local OPCODE = 187
local ROW = 46
local GAP = 5
local EDGE = 8
local HEAD = 36
local FAR_ENOUGH = 10 -- how far a finger moves before a rest becomes a drag

-- kind, name, picture; the order of the window
local KINDS = {
	{ "money", "Money", 3031 },
	{ "gear", "Equipment", 3264 },
	{ "product", "Creature products", 5877 },
	{ "potion", "Potions", 266 },
	{ "rune", "Runes", 3155 },
	{ "other", "Everything else", 3577 }
}

-- open containers that are not on the player: "loot", or "store" for the depot and the
-- like, where a tap keeps its old meaning
local outside = {}
local asked = nil -- what the player opened last, to know the answer by
local taken = {} -- containers a tap took something out of
local bags = nil -- what the server said; nil: it knows no loot bags
local picking = nil -- the kind that waits for a bag
local page = 0
local resting = nil -- a thing under a finger that rests
local lit = nil -- the key a dragged thing would go into
local oldOpen, oldUse, oldMove = nil

local function send(data)
	local protocol = g_game.getProtocolGame()

	if protocol then
		protocol:sendExtendedOpcode(OPCODE, json.encode(data))
	end
end

-- ------------------------------------------------------------------ what lies outside

function outsideKind(id)
	return outside[id]
end

local function holderOf(item)
	local position = item and item:getPosition()

	return position and position.x == 65535 and position.y >= 64 and position.y - 64 or nil
end

local function noteAsked(item)
	local position = item and item:isItem() and item:getPosition()

	if position then
		local holder = holderOf(item)

		asked = { id = item:getId(), kind = position.x ~= 65535 and "loot" or holder and outside[holder] or nil }
	end
end

local STORES = { "depot", "locker", "inbox", "stash", "mail" }

-- Returns whether a container that opened lies outside the player's own bags.
function noteOpened(container, previous)
	local id, item = container:getId(), container:getContainerItem()
	local name = container:getName():lower()
	local kind = nil

	if asked and item and asked.id == item:getId() then
		kind = asked.kind
		asked = nil
	elseif previous then
		kind = outside[previous:getId()]
	end

	-- nobody carries a body or a chest
	if not kind and item and not item:isPickupable() then
		kind = "loot"
	end

	for _, store in ipairs(STORES) do
		if kind and name:find(store, 1, true) then
			kind = "store"
		end
	end

	outside[id] = kind
	taken[id] = nil

	return kind ~= nil
end

function noteClosed(id)
	outside[id], taken[id] = nil, nil
end

function emptied(container)
	local was = taken[container:getId()]

	taken[container:getId()] = nil

	return was
end

function lootTitle(container, width)
	if container:getItemsCount() == 0 then
		return tr("Empty")
	end

	if outside[container:getId()] == "store" then
		return tr("Depot")
	end

	return width > 90 and tr("Tap to take") or tr("Loot")
end

-- ------------------------------------------------------------------ taking

function isLoot(item)
	local holder = holderOf(item)

	return holder ~= nil and outside[holder] == "loot"
end

function takeLoot(item)
	local position = item:getPosition()

	taken[position.y - 64] = true

	if bags then
		send({ action = "take", from = position.y - 64, slot = position.z, id = item:getId() })
	else
		-- a server without loot bags: to the backpack on the back
		g_game.move(item, { x = 65535, y = InventorySlotBack, z = 0 }, math.max(1, item:getCount()))
	end
end

-- Lets a dragged thing go into a container; 255 is the first free place in it.
function dropInto(container, dragged)
	local thing = dragged and dragged.currentDragThing

	if not container or not thing or dragged.fromSlot or not thing:isItem() then
		return false
	end

	local position = thing:getPosition()

	if position and position.x == 65535 and position.y == container:getId() + 64 then
		return false
	end

	return dropOn(thing, { x = 65535, y = container:getId() + 64, z = 255 })
end

function dropOn(thing, position)
	if thing:getCount() > 1 then
		modules.game_interface.moveStackableItem(thing, position)
	else
		g_game.move(thing, position, 1)
	end

	return true
end

-- Whole stacks out of a body or from the ground; between the player's own bags the
-- game asks how many, as before.
function takesAll(item, position)
	local from = item:getPosition()
	local holder = holderOf(item)
	local free = from and from.x ~= 65535 or holder ~= nil and outside[holder] ~= nil

	return free and position.x == 65535 and not (position.y >= 64 and outside[position.y - 64])
end

-- ------------------------------------------------------------------ a finger that drags

-- the key under the finger gets a light border
function lightKey(point)
	local key = point and dropKeyAt(point) or nil

	if key == lit then
		return
	end

	if lit and not lit:isDestroyed() then
		lit:setBorderWidth(0)
	end

	lit = key

	if lit then
		lit:setBorderColor("#ffb85c")
		lit:setBorderWidth(2)
	end
end

-- A finger that rests on a thing opens its menu. If it moves on after that, the player
-- wanted to drag: the menu goes, the thing comes along.
function restOn(thing, point)
	resting = thing and { thing = thing, from = point } or nil
end

function isResting()
	return resting ~= nil and resting.picture ~= nil
end

local function dropResting(point)
	local picture = resting.picture

	lightKey(nil)

	for _, widget in ipairs(g_ui.getRootWidget():recursiveGetChildrenByPos(point)) do
		if widget.onDrop and widget:onDrop(picture, point) then
			break
		end
	end

	resting = nil

	dropHeld()
end

local function onFinger(point, moved)
	if resting then
		if point.x < 0 then
			if resting.picture and resting.at then
				dropResting(resting.at)
			end

			resting = nil
		elseif resting.picture then
			resting.at = point

			followFinger(point)
		elseif math.max(math.abs(point.x - resting.from.x), math.abs(point.y - resting.from.y)) >= FAR_ENOUGH then
			for _, widget in ipairs(g_ui.getRootWidget():getChildren()) do
				if widget:getClassName() == "UIPopupMenu" then
					widget:destroy()
				end
			end

			resting.at = point
			resting.picture = holdThing(resting.thing, point)
			resting.picture.currentDragThing = resting.thing
		end
	end

	return oldMove and oldMove(point, moved)
end

-- ------------------------------------------------------------------ Loot Bags, the window

local function bagFor(kind)
	for index = 2, #bags do
		for _, one in ipairs(bags[index].kinds) do
			if one == kind then
				return bags[index]
			end
		end
	end

	return bags[1]
end

local function capital(name)
	return name:sub(1, 1):upper() .. name:sub(2)
end

local function row(sheet, index, height, onClick)
	local line = g_ui.createWidget("PhoneLootRow", sheet.rows)

	line:breakAnchors()
	line:setSize({ width = sheet:getWidth() - EDGE * 2, height = height })
	line:setPosition({ x = sheet:getX() + EDGE, y = sheet:getY() + EDGE + HEAD + (index - 1) * (height + GAP) })

	line.onClick = function ()
		addEvent(onClick)
	end

	return line
end

-- the space right of the words of a row; 46 is the picture and the gaps left of them
local function spaceLeft(line, ...)
	local left = line:getWidth() - 46

	for _, label in ipairs({ ... }) do
		left = left - label:getTextSize().width - 8
	end

	return left
end

local function choose(index)
	send({ action = "choose", kind = picking, bag = index, id = bags[index].id })

	picking, page = nil, 0
end

local function kindRows(sheet, height)
	local first = bagFor(KINDS[1][1])
	local same = true

	for _, kind in ipairs(KINDS) do
		same = same and bagFor(kind[1]) == first
	end

	local function add(index, kind, name, picture, bag)
		local line = row(sheet, index, height, function ()
			picking, page = kind, 0

			fillLootBags()
		end)

		line.picture:setItemId(picture)
		line.name:setText(tr(name))
		line.value:setText(bag and capital(bag.name) or tr("Several bags"))
		line.bag:setItemId(bag and bag.id or 0)

		-- no room for the name on a narrow screen: the picture says it
		if bag and spaceLeft(line, line.name, line.value) < 34 then
			line.value:setText("")
		end
	end

	add(1, "all", "All in one bag", 2854, same and first)

	for index, kind in ipairs(KINDS) do
		add(index + 1, kind[1], kind[2], kind[3], bagFor(kind[1]))
	end
end

local function bagRows(sheet, height, most)
	-- the last row is for the next page
	local perPage = #bags > most and most - 1 or most

	if page * perPage >= #bags then
		page = 0
	end

	for index = page * perPage + 1, math.min(#bags, (page + 1) * perPage) do
		local bag = bags[index]
		local line = row(sheet, index - page * perPage, height, function () choose(index) end)

		line.picture:setItemId(bag.id)
		line.name:setText(capital(bag.name))
		line.count:setText(index == 1 and tr("On your back, %d/%d", bag.used, bag.size) or bag.used .. "/" .. bag.size)

		local room = spaceLeft(line, line.name, line.count) - 6

		-- what is in it tells bags of the same colour apart
		for place, id in ipairs(bag.inside) do
			local picture = line["thing" .. place]

			if picture and place * 28 <= room then
				picture:setItemId(id)
			end
		end

		if picking ~= "all" then
			line:setOn(bagFor(picking) == bag)
		end
	end

	if #bags > perPage then
		local line = row(sheet, most, height, function ()
			page = page + 1

			fillLootBags()
		end)

		line.name:setText(tr("More bags"))
	end
end

-- room for the window: left, top, right, bottom
local space = nil
local told = "" -- the last answer of the server
local drawn = nil -- what the rows show now

function placeLootBags(left, top, right, bottom)
	space = { left = left, top = top, right = right, bottom = bottom }
end

function fillLootBags()
	local sheet = overlay and overlay.loot

	if not sheet or not sheet:isVisible() or not space then
		return
	end

	local count = picking and bags and #bags or #KINDS + 1
	local high = space.bottom - space.top - EDGE * 2 - HEAD
	local height = math.min(ROW, math.max(34, math.floor(high / count) - GAP))
	local most = math.max(2, math.floor((high + GAP) / (height + GAP)))
	local rows = math.min(count, most)
	local width = math.min(380, space.right - space.left)
	local tall = EDGE * 2 + HEAD + rows * (height + GAP) - GAP

	-- the rows are made anew only when there is something else to show: a finger may
	-- be on one of them
	local look = table.concat({ tostring(picking), page, width, tall, space.left, space.top, space.bottom, told }, ":")

	if drawn == look and sheet.rows:getChildCount() > 0 then
		return
	end

	drawn = look

	sheet:breakAnchors()
	sheet:setSize({ width = width, height = tall })
	sheet:setPosition({ x = math.floor((space.left + space.right - width) / 2), y = math.floor(math.max(space.top, (space.top + space.bottom - tall) / 2)) })
	sheet.rows:destroyChildren()

	local title = tr("Loot Bags: tap to choose")

	for _, kind in ipairs(KINDS) do
		if picking == kind[1] then
			title = tr("%s: which bag?", tr(kind[2]))
		end
	end

	if picking == "all" then
		title = tr("All loot: which bag?")
	elseif not bags then
		title = tr("One moment.")
	elseif #bags == 0 then
		title = tr("Put on a backpack first.")
	end

	sheet.title:setText(title)
	sheet.back.icon:setImageSource("/images/game/mobile/phone_" .. (picking and "up" or "close"))

	sheet.back.onClick = function ()
		if picking then
			picking, page = nil, 0

			addEvent(fillLootBags)
		else
			close()
		end
	end

	if bags and #bags > 0 then
		if picking then
			bagRows(sheet, height, most)
		else
			kindRows(sheet, height)
		end
	end
end

function openLootBags()
	picking, page = nil, 0

	send({ action = "bags" })
	showSheet("loot")
	fillLootBags()
end

local function onAnswer(protocol, opcode, buffer)
	local ok, answer = pcall(json.decode, buffer)

	if ok and type(answer) == "table" and answer.type == "bags" and type(answer.bags) == "table" then
		bags, told = answer.bags, buffer

		fillLootBags()
	end
end

-- ------------------------------------------------------------------ start, stop

function lootInit()
	ProtocolGame.registerExtendedOpcode(OPCODE, onAnswer)

	oldOpen, oldUse, oldMove = g_game.open, g_game.use, g_ui.onMouseMove

	-- a body that is further away is opened by "use" after the walk
	function g_game.open(item, ...)
		noteAsked(item)

		return oldOpen(item, ...)
	end

	function g_game.use(item, ...)
		noteAsked(item)

		return oldUse(item, ...)
	end

	g_ui.onMouseMove = onFinger
end

function lootTerminate()
	ProtocolGame.unregisterExtendedOpcode(OPCODE)

	g_game.open, g_game.use, g_ui.onMouseMove = oldOpen, oldUse, oldMove
end

function lootOnline()
	outside, taken, asked, resting, bags, picking = {}, {}, nil

	send({ action = "bags" })
end
