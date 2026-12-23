-- The game screen for phones and tablets (the browser client, and Android).
-- The desktop windows stay what they are: this module puts them in other places
-- and adds big controls on top. Nothing here runs on a computer.
--
-- Everything is laid out from the size of the screen in layout(). Sideways: walk
-- pad left, action buttons right, the attack button on top of them. Upright: the
-- same, with chat, bag and menu next to the attack button. The map always fills the
-- screen. The player picks the size of the walk pad and the action buttons.

local SCALE = webUiScale and webUiScale() or 2 -- screen pixels for each interface pixel
local SIZES = { "Small", "Normal", "Big" }
local PADS = { 116, 144, 172 }
local SLOT_SIZES = { 40, 48, 56 }
local PAD = PADS[2] -- set in layout()
local SLOT = SLOT_SIZES[2]
local ATTACK = 48
local BUTTONS = 142 -- the width of the row with chat, bag and menu
local SLOT_GAP = 5
local SLOTS = 9
local TARGETS = 4
local LINES = 3
local LINE_TIME = 8000
local WALK_EVENT = 30
local SCREEN_EVENT = 250
local LIGHT_FPS = 30

local overlay = nil
local walkEvent, screenEvent = nil
local walkTicks = 0
local open = nil -- "bag", "chat", "menu" or nil
local currentScale = 1
local usedPanels = 0
local targetRows = TARGETS
local windowPlaces = {}
local start = nil -- the widgets of the start screen
local idle = 0
local lines = {}
local targets = {}
local oldFunctions = {}
local held = nil -- the picture of an item that is being dragged
local attackX = 0 -- where the slots and the attack button stand when no bag is open
local aimed = nil -- the thing that waits for a tap on its target
local aimedType = nil -- and its subtype

-- Light Mode: the page (web/shell.html) decides and remembers it, and draws fewer
-- pixels. Here: plain sprites (a third less memory, no work to sharpen each new
-- one), half as many pictures, and a home screen that stands still.
light = false

function applyLight()
	if not webCall then
		return
	end

	local on = webCall("light", -1) == 1
	local options = modules.client_options
	local changed = on ~= light

	light = on

	if changed or on then
		-- again and again: the options set their own values when they load
		g_sprites.setScaleFactor((on or not options.getOption("hdmodeBox")) and 1 or 2)
		g_app.setMaxFps(on and LIGHT_FPS or options.getOption("backgroundFrameRate"))
	end

	if changed then
		SCALE = webUiScale()

		local background = modules.client_background and modules.client_background.getBackground()

		if background and background:getChildById("meadowLayer") then
			background.meadowLayer:setVisible(not on)
		end

		overlay.sheet.tiles:destroyChildren()

		if g_game.isOnline() then
			layout()
		end
	end

	if webCall("lightNews", 0) == 1 then
		modules.game_textmessage.displayGameMessage(tr("The game was slow on this phone, so Light Mode is on now. You can turn it off in the menu."))
	end

	if g_game.isOnline() then
		webCall("ping", g_game.getPing())
	end
end

if webCall then
	function toggleLight()
		webCall("light", light and 0 or 1)
	end

	function toggleSpeed()
		webCall("speed", 0)
	end
end

-- 1 to 3, kept in the settings of this phone
local function sizeOf(name)
	return math.max(1, math.min(#SIZES, g_settings.getNumber(name, 2)))
end

local function nextSize(name)
	g_settings.set(name, sizeOf(name) % #SIZES + 1)
	g_settings.save()

	if webCall then
		webCall("save", 0)
	end

	overlay.sheet.tiles:destroyChildren()
	layout()
end

function changeSlotSize()
	nextSize("phoneSlotSize")
end

function changePadSize()
	nextSize("phonePadSize")
end

local function inset(side)
	return webInset and math.floor(webInset(side) / currentScale) or 0
end

local function interface()
	return modules.game_interface
end

-- ------------------------------------------------------------------ start, stop

-- On a computer: letters go to the chat line at once, without a click on it first.
local function focusChat()
	scheduleEvent(function ()
		local field = g_ui.getRootWidget():recursiveGetChildById("consoleTextEdit")

		if g_game.isOnline() and field and field:isVisible() then
			field:recursiveFocus(ActiveFocusReason)
		end
	end, 700)
end

function init()
	if not g_app.isMobile() then
		connect(g_game, { onGameStart = focusChat })

		return
	end

	overlay = g_ui.displayUI("mobile")

	overlay.attack.icon:setImageSource("/images/game/mobile/phone_attack")

	for id, icon in pairs({ chat = "chat", bag = "bag", menu = "menu" }) do
		overlay.buttons[id].icon:setImageSource("/images/game/mobile/phone_" .. icon)
	end

	overlay.attack.onClick = function () attackNext() end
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

	-- when the other modules of the start screen have loaded
	addEvent(function ()
		addEvent(startScreen)
	end)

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

-- ------------------------------------------------------------------ before the game

local function big(button, width, height)
	button:setSize({ width = width, height = height })
	button:setFont("Verdana Bold-11px")
end

-- The login window is always there until the player is in: no menu to go through
-- first. Same fields and code as on a computer, made for fingers.
local START_BUTTONS = {
	["Watch Live"] = "Watch Live",
	["Access Account"] = "My Account",
	["Go to Site"] = "Website",
	["Options"] = "Options"
}

function startScreen()
	local root = g_ui.getRootWidget()
	local login = root:getChildById("enterGame")
	local background = modules.client_background and modules.client_background.getBackground()

	if not login or not background then
		return
	end

	local label1, account, label2, password, panel, remember, line, cancel, ok = unpack(login:getChildren())

	login:setSize({ width = 300, height = 226 })
	label1:setMarginTop(11)
	label1:setText(tr("Email or account:"))
	label2:setMarginTop(24)

	for _, field in ipairs({ account, password }) do
		field:setHeight(34)
		field:setMarginTop(-10)
		field:setFont("Verdana Bold-11px")
		field:setPaddingTop(9)
		field:setPaddingLeft(6)
	end

	-- typing blind on a small keyboard goes wrong too often
	account:setTextHidden(false)
	panel:setHeight(30)
	panel:setMarginTop(8)
	remember:setMarginTop(9)
	line:setMarginTop(14)
	cancel:hide()
	ok:breakAnchors()
	ok:addAnchor(AnchorLeft, "parent", AnchorLeft)
	ok:addAnchor(AnchorRight, "parent", AnchorRight)
	ok:addAnchor(AnchorBottom, "parent", AnchorBottom)
	ok:setMarginRight(0)
	ok:setText(tr("Enter Game"))
	big(ok, 100, 36)

	-- the rest of the old menu, in a row
	local bar = background.menu

	bar:setImageSource("")

	-- the home screen moves its logo by itself on a computer
	background.onGeometryChange = nil
	background:setMarginTop(0)

	local shown = 0

	for _, button in ipairs(bar:getChildren()) do
		local text = button:getText()

		-- the login window is always open, and a page cannot close itself
		if not START_BUTTONS[text] then
			button:hide()
		else
			button:breakAnchors()
			button:addAnchor(AnchorTop, "parent", AnchorTop)
			button:addAnchor(AnchorLeft, "parent", AnchorLeft)
			button:setMarginTop(0)
			button:setMarginLeft(shown * 106)
			big(button, 100, 34)

			button:setText(tr(START_BUTTONS[text]))

			shown = shown + 1
		end
	end

	bar:setSize({ width = shown * 106 - 6, height = 34 })

	start = { login = login, background = background, bar = bar }

	placeStart()
end

-- data/images/general/biglogo.png
local LOGO_WIDTH, LOGO_HEIGHT = 556, 209

function placeStart()
	if not start or g_game.isOnline() then
		return
	end

	local root = g_ui.getRootWidget()
	local width, height = root:getWidth(), root:getHeight()
	local key = width .. "x" .. height

	if start.key == key then
		return
	end

	start.key = key

	local logo = start.background.bigLogo
	local shape = LOGO_HEIGHT / LOGO_WIDTH
	local upright = height > width

	logo:breakAnchors()
	start.bar:breakAnchors()

	if upright then
		local logoWidth = math.min(300, width - 40)

		logo:setSize({ width = logoWidth, height = math.floor(logoWidth * shape) })
		logo:addAnchor(AnchorTop, "parent", AnchorTop)
		logo:addAnchor(AnchorHorizontalCenter, "parent", AnchorHorizontalCenter)
		logo:setMarginTop(math.max(inset(1) + 8, math.floor(height / 2 - 113 - logoWidth * shape - 24)))
		logo:setMarginLeft(0)
		start.login:setMarginLeft(0)
		start.bar:addAnchor(AnchorHorizontalCenter, "parent", AnchorHorizontalCenter)
		start.bar:addAnchor(AnchorTop, "parent", AnchorTop)
		start.bar:setMarginLeft(0)
		start.bar:setMarginTop(math.floor(height / 2) + 113 + 14)
	else
		-- logo and the row on the left, login on the right
		local left = inset(0)
		local half = math.floor((width - left - inset(2)) / 2)
		local logoWidth = math.min(330, half - 30)
		local logoHeight = math.floor(logoWidth * shape)
		local top = math.floor((height - logoHeight - 48) / 2)

		logo:setSize({ width = logoWidth, height = logoHeight })
		logo:addAnchor(AnchorTop, "parent", AnchorTop)
		logo:addAnchor(AnchorLeft, "parent", AnchorLeft)
		logo:setMarginTop(top)
		logo:setMarginLeft(left + math.floor((half - logoWidth) / 2))
		start.bar:addAnchor(AnchorTop, "parent", AnchorTop)
		start.bar:addAnchor(AnchorLeft, "parent", AnchorLeft)
		start.bar:setMarginTop(top + logoHeight + 10)
		start.bar:setMarginLeft(left + math.floor((half - start.bar:getWidth()) / 2))
		start.login:setMarginLeft(math.floor(width / 4))
	end
end

-- Bigger rows, and one tap on a character starts the game.
function improveCharacterList(window)
	local root = g_ui.getRootWidget()
	local height = math.min(400, root:getHeight() - 10)
	local list = window.characters

	if window:getHeight() ~= height then
		window:setHeight(height)
		list:setHeight(height - 118)
	end

	if window.phone then
		return
	end

	window.phone = true

	big(window.buttonOk, 90, 32)
	window.buttonOk:setText(tr("Play"))
	big(window.buttonCancel, 90, 32)
	window.autoReconnect:setMarginBottom(8)

	for _, row in ipairs(list:getChildren()) do
		if row.characterName then
			function row.onClick()
				list:focusChild(row, MouseFocusReason)
				CharacterList.doLogin()
			end
		end
	end
end

-- ------------------------------------------------------------------ the screen

-- A window larger than the phone makes the whole interface smaller until it is
-- closed. So every window of the game can be used, also those without a phone
-- version of their own.
local WINDOWS = { UIWindow = true, UIMessageBox = true }

function watchScreen()
	applyLight()

	-- the backpack can close or change in the middle of a drag
	if held and not g_ui.getDraggingWidget() then
		dropHeld()
	end

	local root = g_ui.getRootWidget()
	local width = root:getWidth() * currentScale
	local height = root:getHeight() * currentScale
	local wanted = SCALE

	local windowOpen = false
	local bossSign = false
	local characterList = root:getChildById("charactersWindow")

	if characterList and characterList:isVisible() then
		improveCharacterList(characterList)
	end

	for _, child in ipairs(root:getChildren()) do
		if child:isVisible() and WINDOWS[child:getClassName()] and child:getId() ~= "minimapMainBig" then
			windowOpen = true
			wanted = math.min(wanted, width / (child:getWidth() + 8), height / (child:getHeight() + 8))
		elseif child:getStyleName() == "BossToast" then
			bossSign = true
		end
	end

	wanted = math.max(0.75, math.floor(wanted * 20) / 20)

	if math.abs(wanted - currentScale) > 0.01 then
		currentScale = wanted

		g_app.scale(wanted)
	end

	if start and not g_game.isOnline() then
		placeStart()

		-- nothing to do on the screen: back to the login
		idle = (windowOpen or g_game.isLogging()) and 0 or idle + 1

		if idle > 1 then
			-- a login that is cut off halfway leaves the forest hidden
			start.background:show()
			EnterGame.show()
		end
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

		-- upright, the sign after a boss kill needs the place of the targets
		overlay.targets:setOpacity(bossSign and width < height and 0 or 1)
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

	-- the map, with squares a finger can hit; the server shows at most 23x17 of them
	local rows = upright and math.min(17, math.floor(height / 46)) or height > 600 and 11 or 9

	mapPanel:breakAnchors()
	mapPanel:setMarginTop(0)
	place(mapPanel, 0, 0, width, height)
	mapPanel:setKeepAspectRatio(false)
	mapPanel:setZoom(math.max(7, math.min(rows, math.floor(21 * height / width))))

	-- health, mana, targets
	place(overlay.status, left + side, top + 6)
	place(overlay.targets, left + side, top + 54)

	-- map and buttons, top right. Sideways the map is as wide as the bag, so that
	-- the button that opens the bag is still under the finger to close it.
	local mapWidth = upright and 84 or 192

	place(overlay.map, right - side - mapWidth, top + 6, mapWidth, 84)
	-- the sizes the player chose, or the largest that fit on this screen
	PAD = PADS[sizeOf("phonePadSize")]
	SLOT = SLOT_SIZES[sizeOf("phoneSlotSize")]
	SLOT = math.min(SLOT, math.floor((bottom - top - 6 - 84 - 6 - ATTACK - SLOT_GAP - 24 - SLOT_GAP * 2) / 3))

	while PAD + SLOT * 3 + SLOT_GAP * 2 + side * 2 + 14 > right - left do
		PAD = PAD - 4
		SLOT = SLOT - 1
	end

	overlay.pad.stick:setSize({ width = math.floor(PAD * 0.39), height = math.floor(PAD * 0.39) })

	-- walk pad
	local padX = left + side + 6
	local padY = bottom - PAD - (upright and 30 or 8)

	place(overlay.pad, padX, padY, PAD, PAD)

	-- action buttons
	local grid = SLOT * 3 + SLOT_GAP * 2
	local slotsX = right - side - grid
	local slotsY = bottom - grid - (upright and 24 or 6)

	place(overlay.slots, slotsX, slotsY, grid, grid)
	placeSlots()

	attackX = slotsX

	place(overlay.attack, slotsX, slotsY - SLOT_GAP - ATTACK, grid, ATTACK)

	if upright then
		place(overlay.buttons, slotsX - 8 - BUTTONS, slotsY - SLOT_GAP - ATTACK + 2)
	else
		place(overlay.buttons, right - side - mapWidth - BUTTONS - 8, top + 6)
	end

	-- as many targets as there is room for above the walk pad
	targetRows = math.max(1, math.min(TARGETS, math.floor((padY - top - 54) / 33)))

	-- last chat lines
	if upright then
		place(overlay.lines, 8, slotsY - 114, width - 16, 54)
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
	-- upright the character stands just above the buttons on top of it
	local panelsTop = upright and math.floor(height / 2) + 36 + ATTACK + SLOT_GAP or 0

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

	windowPlaces.console = { math.floor((width - chatWidth) / 2), top + 56, chatWidth, math.min(330, bottom - top - 64) }

	-- sideways the keyboard leaves a strip: chat to the left, the character and
	-- what happens around it to the right
	if not upright and height < 600 then
		windowPlaces.console = { left + side, top + 54, math.floor(width / 2) - 46 - left - side, 184 }
	end

	local columns = math.max(3, math.floor((math.min(right - left, 640) - 16) / 102))
	local tileRows = math.ceil(#menuEntries() / columns)
	local sheetWidth = columns * 102 + 10
	local sheetHeight = tileRows * 64 + 10

	place(overlay.sheet, math.floor((width - sheetWidth) / 2), math.max(top + 56, math.floor((height - sheetHeight) / 2)), sheetWidth, sheetHeight)
	showOpen()
end

-- These two get their old place back from the style file when their state changes,
-- for example on focus. onStyleApply puts them right before the next tap lands;
-- this also runs now and then for everything else that moves them.
function placeWindows()
	if not windowPlaces.console then
		return
	end

	for widget, at in pairs({ [interface().getBottomPanel()] = windowPlaces.console, [interface().getRootPanel():getChildById("gameRightPanels")] = windowPlaces.panels }) do
		widget.onStyleApply = function () place(widget, at[1], at[2], at[3], at[4]) end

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
	-- a rune or a rope from the bag can be let go on a slot
	local filling = bag and held ~= nil and held.forSlot

	overlay.slots:setVisible(filling or not bag and not menu and not chat)
	overlay.lines:setVisible(not open)
	overlay.pad:setVisible(not chat and not menu and not (filling and upright))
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

	-- with the bag open the buttons stay in reach next to it
	local attack, slots = overlay.attack, overlay.slots

	attack:setVisible(not menu and not chat and not filling)

	if filling then
		slots:setX(math.max(2, panels:getX() - 8 - slots:getWidth()))
	else
		slots:setX(attackX)
	end

	if bag then
		panels:raise()

		if upright then
			attack:setY(panels:getY() - SLOT_GAP - ATTACK)
		else
			attack:setX(panels:getX() - 8 - attack:getWidth())
			attack:setY(panels:getY() + panels:getHeight() - ATTACK - 8)
			overlay.buttons:setX(panels:getX() - BUTTONS - 8)
		end
	else
		attack:setPosition({ x = slots:getX(), y = slots:getY() - SLOT_GAP - ATTACK })

		if not upright then
			overlay.buttons:setX(overlay.map:getX() - BUTTONS - 8)
		end
	end

	if upright then
		overlay.buttons:setY(attack:getY() + 2)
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
		-- Enter on the phone's keyboard sends the line
		local field = g_ui.getRootWidget():recursiveGetChildById("consoleTextEdit")

		if field then
			field:setVisible(true)
			field:mergeStyle({ ["auto-submit"] = true })
			field:focus()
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

-- the actions of the action bar that have a picture on a phone
local ACTIONS = {
	attacknext = { "attack", function () attackNext() end },
	attackprevious = { "attack", function () attackNext(true) end },
	cancelattack = { "close", function () g_game.cancelAttack() end }
}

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

		grid:setCellSpacing(SLOT_GAP)
		grid:setNumColumns(3)
		bar.tabBar:setLayout(grid)
	end

	bar.tabBar:getLayout():setCellSize({ width = SLOT, height = SLOT })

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

		-- a picture instead of a sentence
		local action = ACTIONS[tostring(slot.specialAction):lower()]

		if action then
			slot.text:setText("")
			slot.text:setImageSource("/images/game/mobile/phone_" .. action[1])
			slot.text:setImageClip({ x = 0, y = 0, width = 48, height = 48 })

			slot.callback = action[2]
		end

		if not slot.phone then
			slot.phone = true

			-- a finger on it brings the picture of the style file back
			function slot.item.onStyleApply(self)
				if not slot.callback then
					self:setImageSource("")
				end
			end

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

	if offset.x * offset.x + offset.y * offset.y < (PAD / 10) ^ 2 then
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
	local reach = math.min(length, PAD * 0.32) / length

	overlay.pad.stick:setMarginLeft(math.floor(offset.x * reach))
	overlay.pad.stick:setMarginTop(math.floor(offset.y * reach))

	if direction then
		modules.game_walking.walk(direction, walkTicks)
	end

	walkTicks = 100
end

-- ------------------------------------------------------------------ tapping things

-- Runes on a hotkey are for phones and tablets only, and always aimed by hand
-- (Emil 2026-12-23). A computer drags them from the backpack. The page knows what it
-- runs on, the bridge checks it again, and the server believes only the bridge.
local AIM_OPCODE = 178
local USE_CROSS = 5 -- ACTION.USE_CROSS in game_actionbar
local RUNES = { { 3147, 3203 }, { 17112, 17113 }, { 17511, 17512 }, { 21351, 21352 } } -- as in gamelib/items.lua

local function isRune(itemId)
	for _, range in ipairs(RUNES) do
		if itemId >= range[1] and itemId <= range[2] then
			return true
		end
	end

	return false
end

local function runeOnSlot(itemId)
	return overlay ~= nil and webCall ~= nil and webCall("runeKeys", 0) == 1 and isRune(tonumber(itemId) or 0)
end

-- A thing from a slot has no place in a bag. The server refuses such a rune unless
-- it hears right before the use that a finger aimed it.
local function sayAimed(thing)
	local protocol = g_game.getProtocolGame()

	if protocol and thing and thing:isItem() and runeOnSlot(thing:getId()) and not thing:getPosition() then
		protocol:sendExtendedOpcode(AIM_OPCODE, tostring(thing:getId()))
	end
end

-- The crosshair is gone after this tap. A key does what it always does, so the same
-- rune key again only takes the crosshair out again; the pad keeps it.
function tapWhileAiming(control, thing)
	while control and control ~= overlay do
		local widget = control

		if widget == overlay.pad then
			addEvent(function ()
				modules.game_interface.startUseWith(thing, aimedType)
			end)

			return
		end

		local act = widget.phone and widget.callback or widget.onClick

		if act then
			addEvent(function ()
				if overlay and not widget:isDestroyed() then
					act(widget)
				end
			end)

			return
		end

		control = widget:getParent()
	end
end

-- the picture of the item follows the finger, a little above it so the thumb does
-- not hide it
local function follow(mousePos)
	if held then
		held:setPosition({ x = mousePos.x - 22, y = mousePos.y - 44 })
		held:raise()
	end
end

local function hold(itemId, mousePos)
	dropHeld()

	held = g_ui.createWidget("UIItem", g_ui.getRootWidget())
	held:setItemId(itemId)
	held:setSize({ width = 44, height = 44 })
	held:setPhantom(true)
	follow(mousePos)
end

-- From a slot onto the map: the same as tapping the slot and then the target.
local function dragFromSlot(slot)
	local item = slot.item
	local oldEnter = item.onDragEnter

	function item.onDragEnter(self, mousePos)
		local thing = self:getItem()

		if not overlay or slot.action ~= USE_CROSS or not thing or not thing:isMultiUse() then
			return oldEnter(self, mousePos)
		end

		self.fromSlot = true
		self.currentDragThing = Item.create(thing:getId())

		hold(thing:getId(), mousePos)

		return true
	end

	function item.onDragMove(self, mousePos)
		follow(mousePos)

		return true
	end

	function item.onDragLeave(self)
		self.fromSlot = nil
		self.currentDragThing = nil

		dropHeld()

		return true
	end
end

-- From the bag onto a slot. A rune is put there at once, anything else opens the
-- window where the player says what the slot does with it.
local function dropOnSlot(slot)
	function slot.item.onDrop(self, dragged)
		local thing = dragged and dragged.currentDragThing

		if not overlay or not thing or dragged.fromSlot or not thing:isItem() then
			return false
		end

		local itemId = thing:getId()

		-- after the drag has ended: this makes the slot anew
		addEvent(function ()
			if not overlay or slot:isDestroyed() then
				return
			end

			self:setItemId(itemId)

			local window = runeOnSlot(itemId) and g_ui.getRootWidget():getChildById("assignItemWindow")

			if window then
				window.buttonOk.onClick()
			end

			modules.game_actionbar.save()
			webCall("save", 0)
		end)

		return true
	end
end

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

	-- the pointer of a computer shows that a rune is chosen, a finger does not
	oldFunctions.startUseWith = game.startUseWith

	function game.startUseWith(thing, subType)
		oldFunctions.startUseWith(thing, subType)

		aimed = thing
		aimedType = subType

		if thing then
			modules.game_textmessage.displayGameMessage(tr("Tap where you want to use it."))
		end
	end

	oldFunctions.onUseWith = game.onUseWith

	function game.onUseWith(clickedWidget, mousePosition)
		local thing = aimed

		aimed = nil

		-- A tap on a key, the pad or a button is not a target. Without this it went
		-- to the ground behind it, and tapping a rune key again and again used runes.
		local control = overlay and overlay:recursiveGetChildByPos(mousePosition, false)

		if control then
			tapWhileAiming(control, thing)

			return
		end

		sayAimed(thing)

		return oldFunctions.onUseWith(clickedWidget, mousePosition)
	end

	oldFunctions.isPotionOrRune = ItemsDatabase.isPotionOrRune

	function ItemsDatabase.isPotionOrRune(itemId)
		return not runeOnSlot(itemId) and oldFunctions.isPotionOrRune(itemId)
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

		-- never on yourself or the target by itself, whatever was chosen in the window
		if runeOnSlot(widget.item:getItemId()) then
			widget.action = USE_CROSS
		end

		dragFromSlot(widget)
		dropOnSlot(widget)
		widget.item:removeTooltip() -- a finger does not hover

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

	-- a rune, a potion or a rope that is let go on a creature is
	-- used on it, the same way as tapping it and then the creature. It comes from
	-- the open backpack, so the server counts it as cast by hand (rune_hand.lua).
	-- Let go anywhere else it is moved, as before.
	local map = game.getMapPanel()

	oldFunctions.mapDrop = map.onDrop

	function map:onDrop(widget, mousePos)
		local thing = widget and widget.currentDragThing

		local fromSlot = widget and widget.fromSlot

		if overlay and thing and thing:isItem() and thing:isMultiUse() and (fromSlot or thing:getPosition().x == 65535) then
			local tile = self:getTile(mousePos)
			local player = g_game.getLocalPlayer()
			local creature = nil

			for _, one in ipairs(tile and tile:getCreatures() or {}) do
				creature = one == player and one or creature or one
			end

			-- a wall or a bomb goes on an empty square
			local target = creature or fromSlot and tile and tile:getTopUseThing()

			if target then
				sayAimed(thing)
				g_game.useWith(thing, target)

				return true
			end
		end

		return fromSlot or oldFunctions.mapDrop(self, widget, mousePos)
	end

	oldFunctions.itemDragEnter = UIItem.onDragEnter
	oldFunctions.itemDragMove = UIItem.onDragMove
	oldFunctions.itemDragLeave = UIItem.onDragLeave

	function UIItem:onDragEnter(mousePos)
		local started = oldFunctions.itemDragEnter(self, mousePos)

		if started and overlay then
			local thing = self:getItem()

			hold(thing:getId(), mousePos)

			held.forSlot = open == "bag" and thing:getPosition().x == 65535 and not ItemsDatabase.isPotionOrRune(thing:getId())

			if held.forSlot then
				showOpen()
			end
		end

		return started
	end

	function UIItem:onDragMove(mousePos, mouseMoved)
		follow(mousePos)

		return oldFunctions.itemDragMove and oldFunctions.itemDragMove(self, mousePos, mouseMoved)
	end

	function UIItem:onDragLeave(droppedWidget, mousePos)
		dropHeld()

		return oldFunctions.itemDragLeave(self, droppedWidget, mousePos)
	end
end

function dropHeld()
	if held then
		local forSlot = held.forSlot

		held:destroy()

		held = nil

		-- the slots leave the bag again
		if forSlot and overlay then
			showOpen()
		end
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

	overlay.attack:setOn(target ~= nil)
	overlay.attack:setOpacity((target or #found > 0) and 1 or 0.55)

	-- the creature under attack always has a place
	for index = targetRows + 1, #found do
		if found[index].creature == target then
			found[targetRows] = found[index]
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

		local entry = index <= targetRows and found[index] or nil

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

-- Each tap goes on to the nearest monster that did not have its turn yet. Monsters
-- walk, so "the next one in the list" would jump between the same two.
local turns = {}

function attackNext(previous)
	local found = nearestMonsters()
	local target = g_game.getAttackingCreature()

	if target then
		table.removevalue(turns, target:getId())
		table.insert(turns, target:getId())
	end

	if previous then
		-- back to the one before
		for index = #turns - (target and 1 or 0), 1, -1 do
			for _, entry in ipairs(found) do
				if entry.id == turns[index] and entry.creature ~= target then
					table.remove(turns)
					g_game.attack(entry.creature)

					return
				end
			end
		end
	end

	local oldest = nil

	for _, entry in ipairs(found) do
		if entry.creature ~= target then
			local turn = table.find(turns, entry.id) or 0

			if not oldest or turn < oldest.turn then
				oldest = { creature = entry.creature, turn = turn }
			end
		end
	end

	if oldest then
		g_game.attack(oldest.creature)
	end

	while #turns > 30 do
		table.remove(turns, 1)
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
			label:setMarginBottom(18) -- above the white status line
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
	{ "Hotkeys", "client_mobile", "changeSlotSize", "/images/topbuttons/hotkeys", stay = true, state = function () return SIZES[sizeOf("phoneSlotSize")] end },
	{ "Walk Pad", "client_mobile", "changePadSize", "/images/topbuttons/zoomin", stay = true, state = function () return SIZES[sizeOf("phonePadSize")] end },
	{ "Light Mode", "client_mobile", "toggleLight", "/images/topbuttons/particles", state = function () return light and "On" end },
	{ "Speed", "client_mobile", "toggleSpeed", "/images/topbuttons/analyzers" },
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

		local state = entry.state and entry.state()

		tile.name:setText(entry[1] .. (state and ": " .. state or ""))
		tile.icon:setImageSource(entry[4])

		if not entry.whole then
			tile.icon:setImageClip({ x = 0, y = 0, width = 20, height = 20 })
		end

		function tile.onClick()
			-- these live in the side panel next to the bag; a size can be tapped again
			open = entry.panel and "bag" or entry.stay and "menu" or nil

			showOpen()
			modules[entry[2]][entry[3]]()
		end
	end
end
