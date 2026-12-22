-- The game screen for phones and tablets (the browser client, and Android).
-- The desktop windows stay what they are: this module puts them in other places
-- and adds big controls on top. Nothing here runs on a computer.
--
-- Everything is laid out from the size of the screen in layout(). Sideways: walk
-- pad left, action buttons right, map behind. Upright: map on top, controls below.

local SCALE = 2 -- interface pixels on a phone: 1 = one page pixel
local PAD = 144
local SLOT = 48
local SLOT_GAP = 5
local SLOTS = 9
local TARGETS = 4
local LINES = 3
local LINE_TIME = 8000
local WALK_EVENT = 30
local SCREEN_EVENT = 250

local overlay = nil
local walkEvent, screenEvent = nil
local walkTicks = 0
local open = nil -- "bag", "chat", "menu" or nil
local currentScale = 1
local usedPanels = 0
local windowPlaces = {}
local lines = {}
local targets = {}
local oldFunctions = {}

local function inset(side)
	return webInset and math.floor(webInset(side) / currentScale) or 0
end

local function interface()
	return modules.game_interface
end

-- ------------------------------------------------------------------ start, stop

function init()
	if not g_app.isMobile() then
		return
	end

	overlay = g_ui.displayUI("mobile")

	for id, icon in pairs({ attack = "attack", chat = "chat", bag = "bag", menu = "menu" }) do
		overlay.buttons[id].icon:setImageSource("/images/game/mobile/phone_" .. icon)
	end

	overlay.buttons.attack.onClick = attackNext
	overlay.buttons.chat.onClick = function () toggle("chat") end
	overlay.buttons.bag.onClick = function () toggle("bag") end
	overlay.buttons.menu.onClick = function () toggle("menu") end
	overlay.status.health.fill:setBackgroundColor("#c03a3a")
	overlay.status.mana.fill:setBackgroundColor("#3f5fd0")
	overlay.status.experience.fill:setBackgroundColor("#d0a040")
	overlay.map.onMouseRelease = function ()
		modules.game_minimap.toggleFullMap()

		return true
	end
	overlay.onGeometryChange = function () addEvent(layout) end

	connect(g_game, {
		onGameStart = online,
		onGameEnd = offline,
		onTalk = onTalk,
		onTextMessage = onTextMessage,
		onAttackingCreatureChange = updateTargets
	})
	connect(LocalPlayer, {
		onHealthChange = updateStatus,
		onManaChange = updateStatus,
		onLevelChange = updateStatus,
		onPositionChange = updateMap
	})

	screenEvent = cycleEvent(watchScreen, SCREEN_EVENT)

	if g_game.isOnline() then
		online()
	end
end

function terminate()
	if not g_app.isMobile() then
		return
	end

	offline()
	removeEvent(screenEvent)
	disconnect(g_game, {
		onGameStart = online,
		onGameEnd = offline,
		onTalk = onTalk,
		onTextMessage = onTextMessage,
		onAttackingCreatureChange = updateTargets
	})
	disconnect(LocalPlayer, {
		onHealthChange = updateStatus,
		onManaChange = updateStatus,
		onLevelChange = updateStatus,
		onPositionChange = updateMap
	})
	overlay:destroy()

	overlay = nil
end

function online()
	replaceFunctions()

	for index = 1, 9 do
		g_settings.set("actionbar" .. index, false)
	end

	modules.client_options.setOption("showFps", false)
	modules.client_options.setOption("showPing", false)
	addEvent(function ()
		-- after the interface has built itself for this character
		scheduleEvent(function ()
			if not g_game.isOnline() then
				return
			end

			layout()
			updateStatus()
			updateMap(g_game.getLocalPlayer())
		end, 50)
	end)
	removeEvent(walkEvent)
	walkEvent = cycleEvent(walk, WALK_EVENT)
end

function offline()
	removeEvent(walkEvent)
	walkEvent = nil
	open = nil
	lines = {}

	if webSetPad then
		webSetPad(0, 0, 0)
	end

	if overlay then
		overlay:hide()
		overlay.sheet:hide()
		overlay.lines:destroyChildren()
		overlay.targets:destroyChildren()
	end

	targets = {}
end

-- ------------------------------------------------------------------ the screen

-- A window larger than the phone makes the whole interface smaller until it is
-- closed. So every window of the game can be used, also those without a phone
-- version of their own.
function watchScreen()
	local root = g_ui.getRootWidget()
	local width = root:getWidth() * currentScale
	local height = root:getHeight() * currentScale
	local wanted = SCALE

	local windowOpen = false

	for _, child in ipairs(root:getChildren()) do
		if child:isVisible() and child:getClassName() == "UIWindow" and child:getId() ~= "minimapMainBig" then
			windowOpen = true
			wanted = math.min(wanted, width / (child:getWidth() + 8), height / (child:getHeight() + 8))
		end
	end

	wanted = math.max(1, math.floor(wanted * 20) / 20)

	if math.abs(wanted - currentScale) > 0.01 then
		currentScale = wanted

		g_app.scale(wanted)
	end

	if g_game.isOnline() then
		if overlay:isVisible() == windowOpen then
			-- the buttons would lie on top of the window
			overlay:setVisible(not windowOpen)
			showOpen()
		end

		local panels = interface().getRootPanel():getChildById("gameRightPanels")
		local count = 0

		for index = 1, panels:getChildCount() - 1 do
			count = count + (panels:getChildByIndex(index):getChildCount() > 0 and 1 or 0)
		end

		if count ~= usedPanels then
			usedPanels = count

			layout()
		end

		if open then
			placeWindows()
		end

		updateTargets()
		updateLines()
	end
end

local function place(widget, x, y, width, height)
	widget:breakAnchors()
	widget:setPosition({ x = math.floor(x), y = math.floor(y) })

	if width then
		widget:setSize({ width = math.floor(width), height = math.floor(height) })
	end
end

local function blockTap()
	return true
end

local function hide(widget)
	if widget then
		widget:hide()
	end
end

function layout()
	if not overlay or not g_game.isOnline() then
		return
	end

	local root = interface().getRootPanel()
	local width, height = root:getWidth(), root:getHeight()
	local left, top = inset(0), inset(1)
	local right, bottom = width - inset(2), height - inset(3)
	local upright = height > width
	local side = left > 0 and 0 or 8 -- the camera already keeps a distance
	local mapPanel = interface().getMapPanel()

	for _, id in ipairs({ "gameLeftActions", "gameLeftPanels", "gameRightMinimapBar", "gameTopBar", "gameLeftActionPanel", "gameRightActionPanel", "bottomSplitter" }) do
		hide(root:getChildById(id))
	end

	-- the map
	local mapHeight = upright and math.floor(height * 0.52) or height

	mapPanel:breakAnchors()
	mapPanel:setMarginTop(0)
	place(mapPanel, 0, 0, width, mapHeight)
	mapPanel:setKeepAspectRatio(false)
	-- the server shows at most 23x17 squares: never ask for more
	local rows = math.min(height > 600 and not upright and 11 or 9, math.floor(21 * mapHeight / width))
	mapPanel:setZoom(math.max(7, rows))

	-- health, mana, targets
	place(overlay.status, left + side, top + 6)
	place(overlay.targets, left + side, top + 54)

	-- map and buttons, top right
	place(overlay.map, right - side - 84, top + 6)
	if upright then
		place(overlay.buttons, right - side - 191, mapHeight + 8)
	else
		place(overlay.buttons, right - side - 84 - 8 - 191, top + 6)
	end

	-- walk pad
	local padX = left + side + 6
	local padY = bottom - PAD - (upright and 30 or 8)

	place(overlay.pad, padX, padY)

	-- action buttons
	local grid = SLOT * 3 + SLOT_GAP * 2
	local slotsX = right - side - grid
	local slotsY = bottom - grid - (upright and 24 or 6)

	place(overlay.slots, slotsX, slotsY, grid, grid)
	placeSlots()

	-- last chat lines
	if upright then
		place(overlay.lines, 8, mapHeight - 58, width - 16, 54)
	else
		local x = padX + PAD + 8

		place(overlay.lines, x, bottom - 58, slotsX - 8 - x, 54)
	end

	-- windows that open on top
	local panels = root:getChildById("gameRightPanels")
	local panelWidth = 200
	local panelCount = 0

	-- an empty panel would only hide the map
	for index, panel in ipairs(panels:getChildren()) do
		local used = index == panels:getChildCount() or panel:getChildCount() > 0

		panel:setVisible(used)

		panelCount = panelCount + (used and 1 or 0)
	end

	local panelsWidth = panelWidth * panelCount
	local panelsTop = upright and mapHeight + 60 or 0

	windowPlaces.panels = { right - panelsWidth, panelsTop, panelsWidth, bottom - panelsTop }

	for _, panel in ipairs(panels:getChildren()) do
		panel:setWidth(panelWidth)
		panel:setImageColor("white")

		-- a tap between the windows is not a tap on the map behind them
		panel.onMousePress = blockTap
		panel.onMouseRelease = blockTap
	end

	-- the menu and the bars at the top left replace these
	hide(panels:recursiveGetChildById("sideButtonsWindow"))
	hide(panels:recursiveGetChildById("healthInfoWindow"))

	-- the phone's keyboard takes the lower half: chat stays on top
	local chatWidth = math.min(width - left - (width - right) - 16, 560)

	windowPlaces.console = { math.floor((width - chatWidth) / 2), top + 56, chatWidth, math.min(upright and mapHeight - 60 or 330, bottom - top - 64) }

	local columns = math.max(3, math.floor((math.min(right - left, 640) - 16) / 102))
	local tileRows = math.ceil(#menuEntries() / columns)
	local sheetWidth = columns * 102 + 10
	local sheetHeight = tileRows * 64 + 10

	place(overlay.sheet, math.floor((width - sheetWidth) / 2), math.max(top + 56, math.floor((height - sheetHeight) / 2)), sheetWidth, sheetHeight)
	showOpen()
end

-- These two get their old place back from the style file when their state changes,
-- for example on focus, so this runs again whenever they have moved.
function placeWindows()
	if not windowPlaces.console then
		return
	end

	for widget, at in pairs({ [interface().getBottomPanel()] = windowPlaces.console, [interface().getRootPanel():getChildById("gameRightPanels")] = windowPlaces.panels }) do
		if widget:getX() ~= math.floor(at[1]) or widget:getY() ~= math.floor(at[2]) or widget:getWidth() ~= math.floor(at[3]) or widget:getHeight() ~= math.floor(at[4]) then
			place(widget, at[1], at[2], at[3], at[4])
		end
	end
end

-- What is open decides what is shown. Only one thing at a time.
function showOpen()
	local root = interface().getRootPanel()
	local upright = root:getHeight() > root:getWidth()
	local panels = root:getChildById("gameRightPanels")
	local console = interface().getBottomPanel()
	local bag, chat, menu = open == "bag", open == "chat", open == "menu"

	panels:setVisible(bag)
	console:setVisible(chat)
	overlay.sheet:setVisible(menu)
	overlay.map:setVisible(upright and not chat or not upright and not bag)
	overlay.slots:setVisible(not bag and not menu and not chat)
	overlay.lines:setVisible(not open)
	overlay.pad:setVisible(not chat and not menu)
	overlay.targets:setVisible(not chat and not menu)

	for _, id in ipairs({ "chat", "bag", "menu" }) do
		overlay.buttons[id]:setOn(open == id)
		overlay.buttons[id].icon:setImageSource("/images/game/mobile/phone_" .. (open == id and "close" or id))
	end

	placeWindows()

	if webSetPad then
		local pad = overlay.pad

		if pad:isVisible() then
			webSetPad(pad:getX() + PAD / 2, pad:getY() + PAD / 2, PAD / 2 + 12)
		else
			webSetPad(0, 0, 0)
		end
	end

	if bag then
		panels:raise()
		-- keep the button that closes it in reach
		if not upright then
			overlay.buttons:setX(panels:getX() - 199)
		end
	elseif not upright then
		overlay.buttons:setX(overlay.map:getX() - 199)
	end

	if chat then
		console:raise()
	end

	if overlay.slots:isVisible() then
		placeSlots()
	end

	if menu then
		fillMenu()
	end

	overlay:raise()
end

function toggle(what)
	open = open ~= what and what or nil

	showOpen()

	if open == "chat" then
		-- one tap to write: the text goes out when the player presses OK
		local field = g_ui.getRootWidget():recursiveGetChildById("consoleTextEdit")

		if field then
			field:setVisible(true)
			field:focus()

			field.onTextChange = function (widget, text)
				if text ~= "" then
					addEvent(modules.game_console.sendCurrentMessage)
				end
			end
		end
	end
end

function close()
	open = nil

	if g_game.isOnline() then
		showOpen()
	end
end

-- ------------------------------------------------------------------ action buttons

-- The slots are the first nine of action bar 1, so spells, runes, cooldowns and
-- "hold to change" all work as on a computer and are saved in the same file.
function placeSlots()
	local bar = overlay and g_ui.getRootWidget():recursiveGetChildById("actionbar.1")

	if not bar then
		return
	end

	if bar:getParent() ~= overlay.slots then
		bar:setParent(overlay.slots)
		bar:breakAnchors()
		bar:setMarginTop(0)
		bar:setImageSource("")
		bar.prevPanel:hide()
		bar.nextPanel:hide()
		bar.actionScroll:hide()
		bar:setPhantom(true)
		bar.tabBar:setPhantom(true)
		bar.tabBar:breakAnchors()
		bar.tabBar:setPadding(0)
		bar.tabBar:setMargin(0)

		local grid = UIGridLayout.create(bar.tabBar)

		grid:setCellSize({ width = SLOT, height = SLOT })
		grid:setCellSpacing(SLOT_GAP)
		grid:setNumColumns(3)
		bar.tabBar:setLayout(grid)
	end

	bar:setOn(true)
	bar:show()

	-- the bar only has buttons if it was visible when it was made
	if bar.tabBar:getChildCount() == 0 and bar:isVisible() then
		modules.game_actionbar.setupActionBar(1)
	end

	place(bar, overlay.slots:getX(), overlay.slots:getY(), overlay.slots:getWidth(), overlay.slots:getHeight())
	place(bar.tabBar, overlay.slots:getX(), overlay.slots:getY(), overlay.slots:getWidth(), overlay.slots:getHeight())

	for index, slot in ipairs(bar.tabBar:getChildren()) do
		-- an empty slot stays quiet, so the map shows through
		if not slot.callback then
			slot.item:setImageSource("")
			slot:setBackgroundColor("#30303088")
			slot:setBorderWidth(1)
			slot:setBorderColor("#00000099")
		else
			slot:setBackgroundColor("alpha")
			slot:setBorderWidth(0)
		end

		slot:setVisible(index <= SLOTS)
		slot:setMargin(0)
		slot.item:setPadding(4)
		slot.hotkeyLabel:hide()

		if not slot.phone then
			slot.phone = true

			local release = slot.onMouseRelease

			-- an empty slot: a tap opens the same menu as holding it
			function slot.onMouseRelease(widget, position, button)
				if button == MouseLeftButton and not widget.callback then
					button = MouseRightButton
				end

				return release(widget, position, button)
			end
		end
	end
end

-- ------------------------------------------------------------------ walking

local PAD_DIRECTIONS = {
	[0] = "East", "SouthEast", "South", "SouthWest", "West", "NorthWest", "North", "NorthEast"
}

local function padDirection()
	local offset = webPadOffset()

	if offset.x * offset.x + offset.y * offset.y < 14 * 14 then
		return nil, offset
	end

	-- a diagonal step takes three times as long in Tibia, so its share of the
	-- pad is small: 26 degrees, against 64 for a straight step
	local angle = math.deg(math.atan2(offset.y, offset.x)) % 360
	local quarter = math.floor(angle / 90)
	local rest = angle - quarter * 90
	local index = quarter * 2

	if rest > 58 then
		index = index + 2
	elseif rest >= 32 then
		index = index + 1
	end

	return Directions[PAD_DIRECTIONS[index % 8]], offset
end

function walk()
	if not webPadPressed or not webPadPressed() then
		if walkTicks > 0 then
			walkTicks = 0

			overlay.pad.stick:setMarginLeft(0)
			overlay.pad.stick:setMarginTop(0)
		end

		return
	end

	local direction, offset = padDirection()
	local length = math.max(1, math.sqrt(offset.x * offset.x + offset.y * offset.y))
	local reach = math.min(length, 46) / length

	overlay.pad.stick:setMarginLeft(math.floor(offset.x * reach))
	overlay.pad.stick:setMarginTop(math.floor(offset.y * reach))

	if direction then
		modules.game_walking.walk(direction, walkTicks)
	end

	walkTicks = 100
end

-- ------------------------------------------------------------------ tapping things

-- A tap on a monster attacks it, a tap on a bag or a door uses it, a tap on the
-- ground walks there. Holding a finger on something opens the full menu.
function replaceFunctions()
	local game = interface()

	if oldFunctions.processMouseAction then
		return
	end

	oldFunctions.processMouseAction = game.processMouseAction

	function game.processMouseAction(menuPosition, button, autoWalkPos, lookThing, useThing, creatureThing, attackCreature, marking)
		if button == MouseLeftButton and not marking then
			local player = g_game.getLocalPlayer()
			local creature = attackCreature or creatureThing

			if open == "menu" or open == "chat" then
				close()

				return true
			end

			if autoWalkPos and creature and creature ~= player and creature:getPosition().z == autoWalkPos.z then
				if creature:isMonster() then
					g_game.attack(creature)
				elseif creature:isNpc() then
					greet(creature)
				else
					game.createThingMenu(menuPosition, lookThing, useThing, creatureThing)
				end

				return true
			end

			if not autoWalkPos and useThing and useThing:isContainer() then
				if useThing:getParentContainer() then
					g_game.open(useThing, useThing:getParentContainer())
				else
					g_game.open(useThing)
				end

				return true
			elseif not autoWalkPos and useThing and useThing:isMultiUse() then
				-- a potion, a rune, a rope: the next tap says on what
				game.startUseWith(useThing)

				return true
			end
		end

		return oldFunctions.processMouseAction(menuPosition, button, autoWalkPos, lookThing, useThing, creatureThing, attackCreature, marking)
	end

	-- bags open under the equipment, and next to it when that is full
	oldFunctions.getContainerPanel = game.getContainerPanel

	function game.getContainerPanel()
		local panels = game.getRootPanel():getChildById("gameRightPanels")
		local panel = panels:getChildByIndex(-1)
		local used = 0

		for _, child in ipairs(panel:getChildren()) do
			used = used + (child:isExplicitlyVisible() and child:getHeight() or 0)
		end

		return used + 110 <= panels:getHeight() and panel or panels:getChildByIndex(1)
	end

	local bars = modules.game_actionbar

	oldFunctions.setupActionBar = bars.setupActionBar

	function bars.setupActionBar(n)
		oldFunctions.setupActionBar(n)

		if n == 1 then
			addEvent(placeSlots)
		end
	end

	oldFunctions.setupButton = bars.setupButton

	function bars.setupButton(widget)
		oldFunctions.setupButton(widget)

		-- a slot was filled or emptied
		if widget.phone then
			widget.phone = nil

			addEvent(placeSlots)
		end
	end

	oldFunctions.refreshViewMode = game.refreshViewMode

	function game.refreshViewMode()
		oldFunctions.refreshViewMode()
		addEvent(layout)
	end
end

function greet(npc)
	local player = g_game.getLocalPlayer()
	local from, to = player:getPosition(), npc:getPosition()

	if math.max(math.abs(from.x - to.x), math.abs(from.y - to.y)) > 3 then
		player:autoWalk({ x = to.x + (from.x > to.x and 1 or from.x < to.x and -1 or 0), y = to.y + (from.y > to.y and 1 or from.y < to.y and -1 or 0), z = to.z })

		return
	end

	g_game.talk("hi")
end

-- ------------------------------------------------------------------ targets

local function healthColor(percent)
	return percent > 60 and "#30b030" or percent > 30 and "#d0b030" or "#d03030"
end

local function nearestMonsters()
	local player = g_game.getLocalPlayer()
	local position = player and player:getPosition()

	if not position then
		return {}
	end

	local found = {}

	for _, creature in ipairs(g_map.getSpectators(position, false)) do
		if creature:isMonster() and creature:getHealthPercent() > 0 and creature:canBeSeen() then
			local at = creature:getPosition()
			local distance = math.max(math.abs(at.x - position.x), math.abs(at.y - position.y))

			if distance <= 9 then
				table.insert(found, { creature = creature, distance = distance, id = creature:getId() })
			end
		end
	end

	table.sort(found, function (a, b)
		return a.distance < b.distance or a.distance == b.distance and a.id < b.id
	end)

	return found
end

function updateTargets()
	if not overlay or not overlay:isVisible() or not overlay.targets:isVisible() then
		return
	end

	local target = g_game.getAttackingCreature()
	local found = nearestMonsters()

	-- the creature under attack always has a place
	for index = TARGETS + 1, #found do
		if found[index].creature == target then
			found[TARGETS] = found[index]
		end
	end

	for index = 1, TARGETS do
		local row = targets[index]

		if not row then
			row = g_ui.createWidget("PhoneTarget", overlay.targets)
			targets[index] = row

			function row.onClick()
				if row.creature == g_game.getAttackingCreature() then
					g_game.cancelAttack()
				elseif row.creature then
					g_game.attack(row.creature)
				end
			end
		end

		local entry = found[index]

		row:setVisible(entry ~= nil)

		row.creature = entry and entry.creature

		if entry then
			local percent = entry.creature:getHealthPercent()

			row.name:setText(entry.creature:getName())
			row.health:setWidth(math.max(1, percent))
			row.health:setBackgroundColor(healthColor(percent))
			row:setOn(entry.creature == target)
		end
	end
end

function attackNext()
	local found = nearestMonsters()

	if #found == 0 then
		return
	end

	local target = g_game.getAttackingCreature()
	local nextIndex = 1

	for index, entry in ipairs(found) do
		if entry.creature == target then
			nextIndex = index % #found + 1
		end
	end

	if found[nextIndex].creature ~= target then
		g_game.attack(found[nextIndex].creature)
	end
end

-- ------------------------------------------------------------------ health, map, chat lines

local function setBar(bar, value, maximum, text)
	local part = maximum > 0 and math.min(1, value / maximum) or 0

	bar.fill:setWidth(math.floor((bar:getWidth() - 2) * part))
	bar.value:setText(text)
end

function updateStatus()
	local player = g_game.getLocalPlayer()

	if not overlay or not player then
		return
	end

	local status = overlay.status

	setBar(status.health, player:getHealth(), player:getMaxHealth(), player:getHealth() .. " / " .. player:getMaxHealth())
	setBar(status.mana, player:getMana(), player:getMaxMana(), player:getMana() .. " / " .. player:getMaxMana())
	setBar(status.experience, player:getLevelPercent(), 100, "")
end

function updateMap(player)
	local position = player and player:getPosition()

	if overlay and position and player:isLocalPlayer() then
		overlay.map:setCameraPosition(position)
		overlay.map:setCrossPosition(position)
	end
end

local function addLine(text, color)
	table.insert(lines, { text = text, color = color, time = g_clock.millis() })

	while #lines > LINES do
		table.remove(lines, 1)
	end

	lines.changed = true
end

function onTalk(name, level, mode, message)
	if mode == MessageModes.MonsterSay or mode == MessageModes.MonsterYell then
		return
	end

	addLine(name .. ": " .. message, (mode == MessageModes.NpcFrom or mode == MessageModes.NpcFromStartBlock) and "#5ff7f7" or "#ffff60")
end

function onTextMessage(mode, text)
	if mode == MessageModes.Loot then
		addLine(text, "#60e060")
	end
end

function updateLines()
	while lines[1] and lines[1].time + LINE_TIME < g_clock.millis() do
		table.remove(lines, 1)

		lines.changed = true
	end

	if not lines.changed then
		return
	end

	lines.changed = false

	overlay.lines:destroyChildren()

	local below = nil

	for index = #lines, 1, -1 do
		local label = g_ui.createWidget("PhoneChatLine", overlay.lines)

		label:addAnchor(AnchorLeft, "parent", AnchorLeft)
		label:addAnchor(AnchorRight, "parent", AnchorRight)

		if below then
			label:addAnchor(AnchorBottom, below, AnchorTop)
		else
			label:addAnchor(AnchorBottom, "parent", AnchorBottom)
		end

		label:setId("line" .. index)
		label:setColor(lines[index].color)
		label:setText(lines[index].text)

		below = "line" .. index
	end
end

-- ------------------------------------------------------------------ menu

-- name, module, function, picture. A module that is not in the client is left out.
local MENU = {
	{ "Skills", "game_skills", "toggle", "/modules/game_sidebuttons/buttons/skills", panel = true },
	{ "Battle", "game_battle", "toggle", "/modules/game_sidebuttons/buttons/battle", panel = true },
	{ "Friends", "game_viplist", "toggle", "/modules/game_sidebuttons/buttons/vip_list", panel = true },
	{ "Hunt Stats", "game_huntanalyzer", "toggle", "/modules/game_sidebuttons/buttons/analyzers", panel = true },
	{ "Quests", "game_questlog", "toggle", "/modules/game_sidebuttons/buttons/questlog" },
	{ "Spells", "game_spelllist", "toggle", "/images/topbuttons/spelllist" },
	{ "Bestiary", "game_ciclopedia", "toggle", "/modules/game_sidebuttons/buttons/ciclopedia" },
	{ "Old Man Bao", "game_bao", "toggle", "/modules/game_sidebuttons/buttons/bao_grey" },
	{ "Proficiency", "game_proficiency", "toggle", "/modules/game_sidebuttons/buttons/proficiency" },
	{ "Achievements", "game_achievements", "toggle", "/modules/game_sidebuttons/buttons/achievements" },
	{ "Order", "game_orderdie", "toggle", "/modules/game_sidebuttons/buttons/loyalty" },
	{ "Guild", "game_guild", "toggle", "/modules/game_sidebuttons/buttons/guild" },
	{ "Houses", "game_houses", "toggle", "/modules/game_sidebuttons/buttons/house" },
	{ "Live", "game_cast", "toggle", "/modules/game_sidebuttons/buttons/live" },
	{ "Store", "game_store", "toggle", "/images/store/icon-tibiastore", whole = true },
	{ "Item Bazaar", "game_bazaar", "toggle", "/images/store/icon-itembazaar", whole = true },
	{ "Char Bazaar", "game_characterbazaar", "toggle", "/images/store/icon-characterbazaar", whole = true },
	{ "Options", "client_options", "toggle", "/images/topbuttons/options" },
	{ "Log Out", "game_interface", "tryLogout", "/images/topbuttons/logout" }
}

function menuEntries()
	local entries = {}

	for _, entry in ipairs(MENU) do
		local module = modules[entry[2]]

		if module and module[entry[3]] then
			table.insert(entries, entry)
		end
	end

	return entries
end

function fillMenu()
	local tiles = overlay.sheet.tiles

	if tiles:getChildCount() > 0 then
		return
	end

	for _, entry in ipairs(menuEntries()) do
		local tile = g_ui.createWidget("PhoneTile", tiles)

		tile.name:setText(entry[1])
		tile.icon:setImageSource(entry[4])

		if not entry.whole then
			tile.icon:setImageClip({ x = 0, y = 0, width = 20, height = 20 })
		end

		function tile.onClick()
			-- these live in the side panel next to the bag
			open = entry.panel and "bag" or nil

			showOpen()
			modules[entry[2]][entry[3]]()
		end
	end
end
