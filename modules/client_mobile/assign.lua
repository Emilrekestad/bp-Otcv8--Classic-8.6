-- "Assign Object" on a phone. The window of a computer covers the bag it wants a thing
-- from, so here the bag and the equipment open, and a tap on a thing puts it on the key.

local slot = nil -- the key that waits
local hint = nil
local wasOpen = false -- the bag, before
local bars = nil
local openWindow = nil -- the window of a computer: still there for "Edit Object"

function isAssigning(which)
	return slot ~= nil and (which == nil or which == slot)
end

function stopAssigning()
	if not slot then
		return
	end

	slot = nil

	if hint then
		hint:destroy()

		hint = nil
	end

	if not wasOpen then
		hideBag()
	end

	if g_game.isOnline() then
		showOpen()
	end
end

local function startAssigning(widget)
	stopAssigning()
	close()

	slot, wasOpen = widget, isBagOpen()
	hint = g_ui.createWidget("PhoneHint", overlay)

	hint.text:setText(tr("Tap an object for this key, in the bag or on the body."))
	hint.cancel.icon:setImageSource("/images/game/mobile/phone_close")

	hint.cancel.onClick = stopAssigning

	hint:addAnchor(AnchorHorizontalCenter, "parent", AnchorHorizontalCenter)
	hint:addAnchor(AnchorVerticalCenter, "parent", AnchorVerticalCenter)

	openBackpack()
	showOpen()
end

-- what a key most likely does with a thing: wear it, aim it, or use it
local function likelyUse(thing)
	local position = thing:getPosition()
	local worn = position and position.x == 65535 and position.y < 64

	if ItemsDatabase.isHotkeyPotion(thing:getId()) then
		return "useSelf"
	elseif thing:isMultiUse() then
		return "useCross"
	elseif worn or not thing:isStackable() and not thing:isUsable() then
		return "equip"
	end

	return "use"
end

local DONE = {
	useSelf = "It is on the key. Tap the key to drink it.",
	useCross = "It is on the key. Tap the key, then the target.",
	equip = "It is on the key. Tap the key to put it on or take it off.",
	use = "It is on the key. Tap the key to use it."
}

function assignThing(thing)
	-- a bag in the bag: look inside
	if thing:isContainer() then
		g_game.open(thing, thing:getParentContainer())

		return
	end

	if ItemsDatabase.isPotionOrRune(thing:getId()) then
		hint.text:setText(tr("This cannot be on a key: use it from the bag. Tap another object."))

		return
	end

	local widget, use = slot, likelyUse(thing)

	stopAssigning()

	-- after the tap has ended: this makes the key anew
	addEvent(function ()
		if not overlay or widget:isDestroyed() then
			return
		end

		widget.item:setItem(Item.create(thing:getId()))

		local window = g_ui.getRootWidget():getChildById("assignItemWindow")

		if not window then
			return
		end

		local choice = window.checks:getChildById(use)

		if choice and choice:isEnabled() and choice.onClick then
			choice:onClick()
		end

		window.buttonOk.onClick()
		bars.save()

		if webCall then
			webCall("save", 0)
		end

		modules.game_textmessage.displayGameMessage(tr(DONE[use]))
	end)
end

function replaceAssign(module)
	bars = module
	openWindow = bars.assignItem

	function bars.assignItem(widget)
		-- an empty key, from its menu
		if widget.item:getItemId() == 0 and not widget.item:isOn() then
			return startAssigning(widget)
		end

		openWindow(widget)

		local window = g_ui.getRootWidget():getChildById("assignItemWindow")

		if window then
			function window.select.onClick()
				window.buttonClose.onClick()
				startAssigning(widget)
			end
		end
	end
end
