tradeWindow = nil

function init()
	g_ui.importStyle("tradewindow")
	connect(g_game, {
		onOwnTrade = onGameOwnTrade,
		onCounterTrade = onGameCounterTrade,
		onCloseTrade = onGameCloseTrade,
		onGameEnd = onGameCloseTrade
	})
end

function terminate()
	disconnect(g_game, {
		onOwnTrade = onGameOwnTrade,
		onCounterTrade = onGameCounterTrade,
		onCloseTrade = onGameCloseTrade,
		onGameEnd = onGameCloseTrade
	})

	if tradeWindow then
		tradeWindow:destroy()
	end
end

-- A bag with many things in it is shown as it is, not two things at a time: the window
-- grows by whole rows as far as its side panel has room, and opens in the panel with the
-- most room when its own is full. The player can still move and resize it.
local ONE_ROW = 95
local ROW = 35
local MOST_ROWS = 5

local function roomIn(panel)
	local room = panel:getHeight() - panel:getPaddingTop() - panel:getPaddingBottom()

	for _, child in ipairs(panel:getChildren()) do
		if child ~= tradeWindow and child:isExplicitlyVisible() then
			room = room - child:getHeight()
		end
	end

	return room
end

-- The panel itself when it has the room that is wanted, else the one with the most.
local function bestPanel(panel, wanted)
	local best, most = panel, roomIn(panel)

	if most >= wanted then
		return best
	end

	local root = modules.game_interface.getRootPanel()

	for _, id in ipairs({ "gameRightPanels", "gameLeftPanels" }) do
		local panels = root:getChildById(id)

		for _, other in ipairs(panels and panels:isVisible() and panels:getChildren() or {}) do
			if other:getClassName() == "UIMiniWindowContainer" and other:isVisible() and roomIn(other) > most then
				best, most = other, roomIn(other)
			end
		end
	end

	return best
end

local function fitWindow()
	local parent = tradeWindow:getParent()

	-- Moved out on the screen by the player, or folded: leave it as it is.
	if not parent or parent:getClassName() ~= "UIMiniWindowContainer" or tradeWindow:isOn() then
		return
	end

	local rows = 1

	for _, id in ipairs({ "ownTradeContainer", "counterTradeContainer" }) do
		local container = tradeWindow:recursiveGetChildById(id)

		rows = math.max(rows, math.ceil(container:getChildCount() / 2))
	end

	local wanted = ONE_ROW + (math.min(rows, MOST_ROWS) - 1) * ROW
	local panel = bestPanel(parent, wanted)

	if panel ~= parent then
		tradeWindow:setParent(panel, true)
	end

	local room = roomIn(panel)

	while wanted > room and wanted > ONE_ROW do
		wanted = wanted - ROW
	end

	if wanted > tradeWindow:getHeight() then
		tradeWindow:setHeight(wanted)
	end
end

function createTrade()
	tradeWindow = g_ui.createWidget("TradeWindow", bestPanel(modules.game_interface.getRightPanel(), ONE_ROW))

	function tradeWindow.onClose()
		g_game.rejectTrade()
		tradeWindow:hide()
	end

	tradeWindow:setup()
end

function fillTrade(name, items, counter)
	if not tradeWindow then
		createTrade()
	end

	local tradeContainer, label = nil

	if counter then
		tradeContainer = tradeWindow:recursiveGetChildById("counterTradeContainer")
		label = tradeWindow:recursiveGetChildById("counterTradeLabel")

		tradeWindow:recursiveGetChildById("acceptButton"):show()
		tradeWindow:recursiveGetChildById("waitForCounter"):hide()
		tradeWindow:recursiveGetChildById("rejectButton"):setText("Reject")
	else
		tradeContainer = tradeWindow:recursiveGetChildById("ownTradeContainer")
		label = tradeWindow:recursiveGetChildById("ownTradeLabel")
	end

	label:setText(name)
	tradeWindow:setContentMinimumHeight(76)

	for index, item in ipairs(items) do
		local itemWidget = g_ui.createWidget("Item", tradeContainer)

		itemWidget:setItem(item)
		ItemsDatabase.setTier(itemWidget, item)

		-- No rarity logic

		itemWidget:setVirtual(true)
		itemWidget:setMargin(0)

		function itemWidget.onClick()
			g_game.inspectTrade(counter, index - 1)
		end
	end

	fitWindow()
end

function onGameOwnTrade(name, items)
	fillTrade(name, items, false)
end

function onGameCounterTrade(name, items)
	fillTrade(name, items, true)
end

function onGameCloseTrade()
	if tradeWindow then
		tradeWindow:destroy()

		tradeWindow = nil
	end
end
