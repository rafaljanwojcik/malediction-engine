--[[ Lua code. See documentation: http://berserk-games.com/knowledgebase/scripting/ --]] --[[ The onLoad event is called after the game save finishes loading. --]]
function onSave()
    --print('saving')
    local dataToSave = {
            saved_main_menu = UI.getAttribute("mainMenu","active"),
            saved_round_tracker_panel = UI.getAttribute("roundTrackerPanel","active"),
            saved_tooltip_window = UI.getAttribute("tooltipWindow","active"),
            saved_tooltip_text = UI.getAttribute("tooltipText","text"),
            saved_play_again_panel = UI.getAttribute("playAgainPanel","active"),
            --saved_import_deck_panel = UI.getAttribute("deckSpawnerPanel","active"),
            saved_current_round = currentRound,
            saved_red_tracker_guid = red_tracker_guid or nil,
            saved_blue_tracker_guid = blue_tracker_guid or nil,
        }
    return JSON.encode(dataToSave)
end

function onLoad(saved_data)
        
    playmat = getObjectFromGUID("0476b1")
    scriptingZone = getObjectFromGUID("fa3e78")

    local all_players = Player.getPlayers()

    for _, player in ipairs(all_players) do
        if player.host == false and player.promoted == false then
            player.promote()
        end
        
        if player.color == "Red" or player.color == "Blue" or player.color == "Black" then
            -- print(player .. "already seated")
        else
            if Player["Blue"].seated == false then
                player.changeColor("Blue")
            elseif Player["Red"].seated == false then
                player.changeColor("Red")
            elseif Player["Pink"].seated == false then
                player.changeColor("Pink")
            elseif Player["White"].seated == false then
                player.changeColor("White")
            elseif Player["Black"].seated == false then
                player.changeColor("Black")
            else
                player.changeColor("Grey")
            end
        end
    end

    if saved_data ~= "" then
        local loaded_data = JSON.decode(saved_data)
        UI.setAttribute("mainMenu", "active", loaded_data.saved_main_menu)
        UI.setAttribute("roundTrackerPanel", "active", loaded_data.saved_round_tracker_panel)
        UI.setAttribute("tooltipWindow", "active", loaded_data.saved_tooltip_window)
        UI.setAttribute("tooltipText", "text", loaded_data.saved_tooltip_text)
        UI.setAttribute("playAgainPanel", "active", loaded_data.saved_play_again_panel)
        --UI.setAttribute("deckSpawnerPanel", "active", loaded_data.saved_import_deck_panel)

        currentRound = loaded_data.saved_current_round
        red_tracker = getObjectFromGUID(loaded_data.saved_red_tracker_guid)
        blue_tracker = getObjectFromGUID(loaded_data.saved_blue_tracker_guid)
        if currentRound ~= nil then
            UI.setAttribute("roundNumber", "text", tostring(currentRound))
        else
            currentRound = 1
        end

    end
end

function onUpdate()
end

function onPlayerConnect(player)
    player.promote()

    local all_players = Player.getPlayers()

    for _, player in ipairs(all_players) do
        if player.host == false and player.promoted == false then
            player.promote()
        end
        
        if player.color == "Red" or player.color == "Blue" or player.color == "Pink" or player.color == "White" or player.color == "Black" then
            -- print(player .. "already seated")
        else
            if Player["Blue"].seated == false then
                player.changeColor("Blue")
            elseif Player["Red"].seated == false then
                player.changeColor("Red")
            elseif Player["Pink"].seated == false then
                player.changeColor("Pink")
            elseif Player["White"].seated == false then
                player.changeColor("White")
            elseif Player["Black"].seated == false then
                player.changeColor("Black")
            else
                player.changeColor("Grey")
            end
        end
    end
end

savedStates = {} 
terrains = {}
dialogBox = 0
dialogBoxVersion = nil
highlight_effect = false
text_updated = false

function showDeckSpawner(player)
    if dialogBoxVersion == "allegiance" then
	if player.color == "Blue" then
        	spawner = getObjectFromGUID("827dd4")
       	 	spawner.setPosition({16,1.69,28})
        	player.lookAt({
     	        	position = {16,3,26},
   	        	pitch = 50,
  	        	yaw = 180,
 	        	distance = 10
        	})
        	spawner.lock()
    	elseif player.color == "Red" then
        	spawner = getObjectFromGUID("ebd5b8")
     		spawner.setPosition({16,1.69,-28})
        	player.lookAt({
            		position = {16,3,-26},
            		pitch = 50,
            		yaw = 0,
            		distance = 10
       		})
        	spawner.lock()
    	elseif player.color == "Pink" then
        	spawner = getObjectFromGUID("b29f1e")
     		spawner.setPosition({-16,1.69,-28})
        	player.lookAt({
            		position = {-16,3,-26},
            		pitch = 50,
            		yaw = 0,
            		distance = 10
       		})
        	spawner.lock()
	elseif player.color == "White" then
        	spawner = getObjectFromGUID("bda071")
       	 	spawner.setPosition({-16,1.69,28})
        	player.lookAt({
     	        	position = {-16,3,26},
   	        	pitch = 50,
  	        	yaw = 180,
 	        	distance = 10
        	})
        	spawner.lock()
   	 end
    elseif dialogBoxVersion == "nemesis" then
	if player.color == "Blue" then
        	spawner = getObjectFromGUID("827dd4")
       	 	spawner.setPosition({0,1.69,28})
        	player.lookAt({
     	        	position = {0,3,26},
   	        	pitch = 50,
  	        	yaw = 180,
 	        	distance = 10
        	})
        	spawner.lock()
    	elseif player.color == "Red" then
        	spawner = getObjectFromGUID("ebd5b8")
     		spawner.setPosition({16,1.69,-28})
        	player.lookAt({
            		position = {16,3,-26},
            		pitch = 50,
            		yaw = 0,
            		distance = 10
       		})
        	spawner.lock()
    	elseif player.color == "Pink" then
        	spawner = getObjectFromGUID("b29f1e")
     		spawner.setPosition({-16,1.69,-28})
        	player.lookAt({
            		position = {-16,3,-26},
            		pitch = 50,
            		yaw = 0,
            		distance = 10
       		})
		spawner.lock()
	end
	elseif player.color == "Blue" then
        spawner = getObjectFromGUID("827dd4")
        spawner.setPosition({0,1.69,28})
        player.lookAt({
            position = {0,3,26},
            pitch = 50,
            yaw = 180,
            distance = 10
        })
        spawner.lock()
    elseif player.color == "Red" then
        spawner = getObjectFromGUID("ebd5b8")
        spawner.setPosition({0,1.69,-28})
        player.lookAt({
            position = {0,3,-26},
            pitch = 50,
            yaw = 0,
            distance = 10
        })
        spawner.lock()
    end
end

function showNewDeckSpawner(player)
    if dialogBoxVersion == "allegiance" then
	if player.color == "Blue" then
        	spawner = getObjectFromGUID("629d05")
       	 	spawner.setPosition({16,1.69,28})
        	player.lookAt({
     	        	position = {16,3,26},
   	        	pitch = 50,
  	        	yaw = 180,
 	        	distance = 10
        	})
        	spawner.lock()
    	elseif player.color == "Red" then
        	spawner = getObjectFromGUID("e1e9b1")
     		spawner.setPosition({16,1.69,-28})
        	player.lookAt({
            		position = {16,3,-26},
            		pitch = 50,
            		yaw = 0,
            		distance = 10
       		})
        	spawner.lock()
    	elseif player.color == "Pink" then
        	spawner = getObjectFromGUID("8dbe82")
     		spawner.setPosition({-16,1.69,-28})
        	player.lookAt({
            		position = {-16,3,-26},
            		pitch = 50,
            		yaw = 0,
            		distance = 10
       		})
        	spawner.lock()
	elseif player.color == "White" then
        	spawner = getObjectFromGUID("7ac00b")
       	 	spawner.setPosition({-16,1.69,28})
        	player.lookAt({
     	        	position = {-16,3,26},
   	        	pitch = 50,
  	        	yaw = 180,
 	        	distance = 10
        	})
        	spawner.lock()
   	 end
    elseif dialogBoxVersion == "nemesis" then
	if player.color == "Blue" then
        	spawner = getObjectFromGUID("629d05")
       	 	spawner.setPosition({0,1.69,28})
        	player.lookAt({
     	        	position = {0,3,26},
   	        	pitch = 50,
  	        	yaw = 180,
 	        	distance = 10
        	})
        	spawner.lock()
    	elseif player.color == "Red" then
        	spawner = getObjectFromGUID("e1e9b1")
     		spawner.setPosition({16,1.69,-28})
        	player.lookAt({
            		position = {16,3,-26},
            		pitch = 50,
            		yaw = 0,
            		distance = 10
       		})
        	spawner.lock()
    	elseif player.color == "Pink" then
        	spawner = getObjectFromGUID("8dbe82")
     		spawner.setPosition({-16,1.69,-28})
        	player.lookAt({
            		position = {-16,3,-26},
            		pitch = 50,
            		yaw = 0,
            		distance = 10
       		})
		spawner.lock()
	end
	elseif player.color == "Blue" then
        spawner = getObjectFromGUID("629d05")
        spawner.setPosition({0,1.69,28})
        player.lookAt({
            position = {0,3,26},
            pitch = 50,
            yaw = 180,
            distance = 10
        })
        spawner.lock()
    elseif player.color == "Red" then
        spawner = getObjectFromGUID("e1e9b1")
        spawner.setPosition({0,1.69,-28})
        player.lookAt({
            position = {0,3,-26},
            pitch = 50,
            yaw = 0,
            distance = 10
        })
        spawner.lock()
    end
end


function playAgain()
    UI.setAttribute("playAgainPanel", "active", "false")
    UI.setAttribute("playAgainConfirm", "active", "true")
end

function confirmPlayAgain()
    if dialogBoxVersion == "intro" then
        UI.setAttribute("chooseIntro", "interactable", "false")
    end
    UI.setAttribute("playAgainConfirm", "active", "false")
    --UI.setAttribute("deckSpawnerPanel", "active", "false")
    UI.setAttribute("deckNewSpawnerPanel", "active", "false")
    UI.setAttribute("instructions", "active", "false")
    UI.setAttribute("skipButton", "active", "false")
    UI.hide("tooltipWindow")
    UI.hide("roundTrackerPanel")
    currentRound = 1
    UI.setAttribute("roundNumber", "text", tostring(currentRound))
    dialogBoxVersion = nil
    dialogBox = 0
    destroyerZone = getObjectFromGUID("eeff9e")
    destroyerZone.setPosition({0, 3, 0})
    destroyerZone.setScale({115.00, 6.00, 60.00})

    scriptingZone = getObjectFromGUID("fa3e78")
    scriptingZone.setScale({30, 6, 30})
    blueUntapZone = getObjectFromGUID("c475ba")
    redUntapZone = getObjectFromGUID("87675a")
    blueUntapZone.setPosition({0.00, 2.50, 14.00})
    blueUntapZone.setScale({22.00, 5.00, 5.00})
    redUntapZone.setPosition({0.00, 2.50, -14.00})
    redUntapZone.setScale({22.00, 5.00, 5.00})

    playmat = getObjectFromGUID("0476b1")
    local playmat_params = {
        image = "https://steamusercontent-a.akamaihd.net/ugc/16424557062392504/0906E2682B980D5A1B6762DF7870D490D012B29B/"
    }
    playmat.setCustomObject(playmat_params)
    playmat.setScale({15, 1, 15})
    playmat.setRotation({0.00, 0.00, 0.00})
    playmat.reload()
    playmat.locked = true
    playmat.interactable = false
    UI.show("loading")
    updateLoadingBar(1, 100, 1)

    Wait.time(function()
        UI.setAttribute("mainMenu", "active", "true")
    end, 1)

    Wait.time(function()
        destroyer_zone_objects = destroyerZone.getObjects()

        for i, obj in ipairs(destroyer_zone_objects) do
            if obj then
                if obj.tag == "Card" or obj.tag == "Deck" or obj.getDescription() == "RSS_Model" or obj.getName() ==
                    "Terrain" or obj.tag == "Dice" or obj.tag == "Bag" then
                    obj.destruct()
                elseif obj.tag == "Tile" and obj.guid ~= "0476b1" then
                    obj.destruct()
                end
            end

        end

        Wait.time(function()
            clonedObjects = {}
        end, 1)
    end, 1)

end

function cancelPlayAgain()
    UI.setAttribute("playAgainPanel", "active", "true")
    UI.setAttribute("playAgainConfirm", "active", "false")
end

function updateLoadingBar(x, max, frameSpeed)
    if x > max then
        -- After reaching 100%, hide the UI and reset the percentage
        Wait.frames(function()
            UI.hide("loading")
        end, 5)
        Wait.frames(function()
            UI.setAttribute("loadingBar", "percentage", "0")
        end, 15)
        return
    end

    -- Update the UI
    UI.setAttribute("loadingBar", "percentage", tostring(x))

    -- Schedule the next update
    Wait.frames(function()
        updateLoadingBar(x + 1, max, frameSpeed)
    end, frameSpeed)
end

function createDeploymentButtons()
    redChoosesZone = false
    blueChoosesZone = true
    
    local battlefieldGUID = "0476b1" -- Replace with your battlefield's GUID
    local battlefield = getObjectFromGUID(battlefieldGUID)
    local battlefieldBounds = battlefield.getBounds()

    local buttonPositions = {{-0.85, 0.1, 0.85}, -- Top-left
    {0.85, 0.1, 0.85}, -- Top-right
    {-0.85, 0.1, -0.85}, -- Bottom-left
    {0.85, 0.1, -0.85} -- Bottom-right
    }

    local buttonRotation

    if redChoosesZone then
        buttonRotation = {0, 180, 0} -- Facing Red
    elseif blueChoosesZone then
        buttonRotation = {0, 0, 0} -- Facing Blue
    end

    for i, pos in ipairs(buttonPositions) do

        battlefield.createButton({
            id = "Zone " .. i,
            click_function = "chooseDeploymentZone_" .. i,
            function_owner = self,
            label = "x",
            position = {pos[1], pos[2], pos[3]},
            width = 80,
            height = 80,
            font_size = 36,
            font_color=Color(0,0,0,1),
            color=Color(0.7,0.7,0.7,0.7),
            hover_color=Color(1,1,1,0.8),
            tooltip = "Choose Deployment Zone " .. i,
            rotation = buttonRotation
        })

    end
end

function chooseDeploymentZone_1(obj, player_color)
    button_id = "Zone 1"
    chooseDeploymentZone(obj, player_color)
end

function chooseDeploymentZone_2(obj, player_color)
    button_id = "Zone 2"
    chooseDeploymentZone(obj, player_color)
end

function chooseDeploymentZone_3(obj, player_color)
    button_id = "Zone 3"
    chooseDeploymentZone(obj, player_color)
end

function chooseDeploymentZone_4(obj, player_color)
    button_id = "Zone 4"
    chooseDeploymentZone(obj, player_color)
end

function chooseDeploymentZone(obj, player_color, alt)
    local battlefieldGUID = "0476b1" -- Replace with your battlefield's GUID
    local battlefield = getObjectFromGUID(battlefieldGUID)
    local currentRotation = battlefield.getRotation()

    -- Determine the base rotation based on the player's color
    local baseRotation = {0, 180, 0} -- Default for Red
    if player_color == "Blue" then
        baseRotation = {0, 0, 0} -- Adjusted base rotation for Blue
    end

    -- Determine the target rotation based on the button category
    local targetRotation = {0, 0, 0}

    if button_id == "Zone 3" or button_id == "Zone 4" then
        -- Top buttons: Rotate battlefield 180 degrees
        targetRotation = {baseRotation[1], (baseRotation[2] + 180) % 360, baseRotation[3]}
    elseif button_id == "Zone 1" or button_id == "Zone 2" then
        -- Bottom buttons: Keep the base rotation
        targetRotation = {baseRotation[1], baseRotation[2], baseRotation[3]}
    end

    -- Rotate the battlefield
    if math.abs(currentRotation[2] - targetRotation[2]) > 1 then
        battlefield.setRotationSmooth(targetRotation)
        scriptingZone = getObjectFromGUID("fa3e78")
        terrains = scriptingZone.getObjects()

        for _, obj in pairs(terrains) do
            if obj.tag == "Tile" and obj.guid ~= battlefieldGUID or obj.getName() == "Husk" then
                local rot = obj.getRotation()
                local pos = obj.getPosition()
                obj.setRotationSmooth({rot.x, rot.y + 180, rot.z})
                obj.setPositionSmooth({-1 * pos.x, pos.y, -1 * pos.z})
                if obj.tag == "Tile" and obj.guid ~= battlefieldGUID then
                    obj.setLock(true)
                end
            end
        end
    else
        scriptingZone = getObjectFromGUID("fa3e78")
        terrains = scriptingZone.getObjects()
        for _, obj in pairs(terrains) do
            if obj.tag == "Tile" and obj.guid ~= battlefieldGUID then
                    obj.setLock(true)
            end
        end
    end
    -- Remove all buttons
    battlefield.clearButtons()
end

deployChosen = 0

function createDeploymentButtonsMultiplayer()
    redChoosesZone = false
    blueChoosesZone = true
    
    local battlefieldGUID = "0476b1" -- Replace with your battlefield's GUID
    local battlefield = getObjectFromGUID(battlefieldGUID)
    local battlefieldBounds = battlefield.getBounds()

    local buttonPositions = {{-0.85, 0.1, 0.85}, -- Top-left
    {0.85, 0.1, 0.85}, -- Top-right
    {-0.85, 0.1, -0.85}, -- Bottom-left
    {0.85, 0.1, -0.85} -- Bottom-right
    }

    local buttonRotation

    if redChoosesZone then
        buttonRotation = {0, 180, 0} -- Facing Red
    elseif blueChoosesZone then
        buttonRotation = {0, 0, 0} -- Facing Blue
    end

    for i, pos in ipairs(buttonPositions) do

        battlefield.createButton({
            id = "Zone " .. i,
            click_function = "chooseDeploymentZoneMulti_" .. i,
            function_owner = self,
            label = "x",
            position = {pos[1], pos[2], pos[3]},
            width = 80,
            height = 80,
            font_size = 36,
            font_color=Color(0,0,0,1),
            color=Color(0.7,0.7,0.7,0.7),
            hover_color=Color(1,1,1,0.8),
            tooltip = "Choose Deployment Zone " .. i,
            rotation = buttonRotation
        })

    end
end

function chooseDeploymentZoneMulti_1(obj, player_color)
    button_id = 0
    deployChosen = deployChosen + 1
    chooseDeploymentZoneMulti(obj, player_color)
    local cloneFlag = getObjectFromGUID("8a1873").clone({position = {15.7, 0.95, 15.7}})
    cloneFlag.setColorTint(player_color)
    cloneFlag.setName(player_color .. " Deploy Zone")
    cloneFlag.setLock(false)
end

function chooseDeploymentZoneMulti_2(obj, player_color)
    button_id = 1
    deployChosen = deployChosen + 1
    chooseDeploymentZoneMulti(obj, player_color)
    local cloneFlag = getObjectFromGUID("8a1873").clone({position = {-15.7, 0.95, 15.7}})
    cloneFlag.setColorTint(player_color)
    cloneFlag.setName(player_color .. " Deploy Zone")
    cloneFlag.setLock(false)
end

function chooseDeploymentZoneMulti_3(obj, player_color)
    button_id = 2
    deployChosen = deployChosen + 1
    chooseDeploymentZoneMulti(obj, player_color)
    local cloneFlag = getObjectFromGUID("8a1873").clone({position = {15.7, 0.95, -15.7}})
    cloneFlag.setColorTint(player_color)
    cloneFlag.setName(player_color .. " Deploy Zone")
    cloneFlag.setLock(false)
end

function chooseDeploymentZoneMulti_4(obj, player_color)
    button_id = 3
    deployChosen = deployChosen + 1
    chooseDeploymentZoneMulti(obj, player_color)
    local cloneFlag = getObjectFromGUID("8a1873").clone({position = {-15.7, 0.95, -15.7}})
    cloneFlag.setColorTint(player_color)
    cloneFlag.setName(player_color .. " Deploy Zone")
    cloneFlag.setLock(false)
end

function chooseDeploymentZoneMulti(obj, player_color, alt)

	local battlefield = getObjectFromGUID("0476b1")
	battlefield.editButton({index = button_id, width = 1, height = 1, font_size = 0})

	if deployChosen == 4 then
		scriptingZone = getObjectFromGUID("fa3e78")
        	terrains = scriptingZone.getObjects()
        	for _, obj in pairs(terrains) do
        	    if obj.tag == "Tile" and obj.guid ~= battlefieldGUID then
	                	    obj.setLock(true)
            	    end
        	end
		battlefield.clearButtons()
	end
end


function endRound()
    -- Increment the round number
    currentRound = currentRound + 1

    local totalEchoGain = math.min(currentRound * 2, 10)

    red_left_number = math.floor(totalEchoGain / 10) -- Red tracker tens digit
    red_right_number = totalEchoGain % 10 -- Red tracker units digit

    blue_left_number = math.floor(totalEchoGain / 10) -- Blue tracker tens digit
    blue_right_number = totalEchoGain % 10 -- Blue tracker units digit
    -- Update the UI to display the new round number
    UI.setAttribute("roundNumber", "text", tostring(currentRound))

    function updateEcho(tracker, echoGain)
        -- Update the left number
        for i = 1, echoGain do
            tracker.call("changeValueRightEcho", {nil, nil, true})
        end

        -- Update the right number
        -- for i = 1, right_number do
            -- if tracker.getVar("count_right_echo") == 9 then
               -- tracker.call("changeValueLeftEcho", {nil, nil, true})
            -- end
            -- tracker.call("changeValueRightEcho", {nil, nil, true})
        -- end

    end

    updateEcho(red_tracker, totalEchoGain)
    updateEcho(blue_tracker, totalEchoGain)

    if dialogBoxVersion == "nemesis" then
    	updateEcho(pink_tracker, totalEchoGain)
    end
    if dialogBoxVersion == "allegiance" then
	updateEcho(pink_tracker, totalEchoGain)
	updateEcho(white_tracker, totalEchoGain)
    end

    local function refreshCards(zoneGUID)
        local zone = getObjectFromGUID(zoneGUID)
        local objects = zone.getObjects()
        if zoneGUID == "87675a" then
            for _, obj in ipairs(objects) do
                if obj.tag == "Card" then
                    obj.setRotationSmooth({0, 180, 0}, false, false)
                end
            end
        elseif zoneGUID == "c475ba" then
            for _, obj in ipairs(objects) do
                if obj.tag == "Card" then
                    obj.setRotationSmooth({0, 0, 0}, false, false)
                end
            end
        end

    end

    refreshCards("87675a")
    refreshCards("c475ba")

    if dialogBoxVersion == "intro" and currentRound == 2 then
        -- logic for round 2, explaining the refresh step
        UI.setAttribute("nextButton", "active", "false")
        UI.setAttribute("instructions", "active", "true")
        -- Helper function to count cards for a player
        local function countCards(player)
            local count = 0
            local cards = Player[player].getHandObjects()
            for _, obj in ipairs(cards) do
                count = count + 1
            end
            return count
        end

        -- Main sequence function
        local function mainSequence()
            displayTextGradually(
                "Now that the end phase is over, the Refresh Phase marks the beginning of a new round.", "intro", 0.02)

            -- Wait for the first text to finish
            Wait.condition(function()
                Wait.time(function()
                    displayTextGradually(
                        "We've already refreshed all your cards in your play zone and advanced the round tracker to 2.",
                        "intro", 0.02)

                    -- Wait for the second text to finish
                    Wait.condition(function()
                        Wait.time(function()
                            displayTextGradually(
                                "We've also given you your extra echo (2x the current round). The only thing left for you to do is to draw 2 cards from your deck.",
                                "intro", 0.02)
                                
                                Wait.time(function()
                                    routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1), {primal_intro_deck, throne_intro_deck})
                                end, 1)
                            -- Set target card counts for each player
                            local target_cards_red = countCards("Red") + 2
                            local target_cards_blue = countCards("Blue") + 2

                            -- Wait for players to draw cards
                            Wait.condition(function()
                                Wait.time(function()
                                    toggleHighlight()
                                    displayTextGradually(
                                        "One last thing: the player without Initiative may now contest it by choosing to bid a new card from hand facedown.",
                                        "intro", 0.02)

                                    -- Wait for the bidding explanation
                                    Wait.condition(function()
                                        Wait.time(function()
                                            displayTextGradually(
                                                "The other player may then choose to fight for it or may give it up by opting in or out of the bid.",
                                                "intro", 0.02)
                                            -- Activate the Next button
                                            UI.setAttribute("nextButton", "text", "Next >")
                                            UI.setAttribute("nextButton", "active", "true")
                                        end, 2)
                                    end, function()
                                        return text_updated
                                    end)
                                end, 3)
                            end, function()
                                -- Check if players have drawn the required cards
                                return countCards("Red") == target_cards_red and countCards("Blue") == target_cards_blue
                            end)
                        end, 4)
                    end, function()
                        return text_updated
                    end)
                end, 3)
            end, function()
                return text_updated
            end)
        end

        -- Start the sequence
        mainSequence()

    elseif dialogBoxVersion == "intro" and currentRound == 4 then
        UI.setAttribute("nextButton", "active", "false")
        Wait.time(function()
            UI.setAttribute("instructions", "active", "true")
            displayTextGradually(
                "This tutorial is over, the winner is whoever has the most mastery. Try the full game now by pressing 'Play Again' then 'I'm a beginner' on the main menu.",
                "intro", 0.02)
            Wait.condition(function()
                UI.hide("roundTrackerPanel")
                -- UI.setAttribute("playAgainPanel", "offsetXY", "-30 100")
                UI.show("playAgainPanel")
            end, function()
                return text_updated
            end)
        end, 1)
    end
end

function showTooltipThrone()
    UI.show("tooltipWindow")
    UI.setAttribute("tooltipText", "text", "Overview of Throne Faction")
end

function hideTooltipThrone()
    UI.hide("tooltipWindow")
end

function onPreconSelection(player, value, toggleId)
    local playerColor = player.color
    if playerColor == "Red" then
        imageColor = "#ff000033"
    elseif playerColor == "Blue" then
        imageColor = "#0008ff33"
    end
    if value == "True" and (playerColor == "Red" or playerColor == "Blue") then
        local previousSelection = playersPreconSelection[playerColor].selection
        if previousSelection and previousSelection ~= toggleId then
            UI.setAttribute(previousSelection, "isOn", "false")
            UI.setAttribute(previousSelection, "interactable", "true")
        end
        UI.setAttribute(toggleId, "interactable", "false")
        -- Update the player's selection to the new toggle
        playersPreconSelection[playerColor].selection = toggleId

        -- Update the image for the previous selection
        local previousImageId = ""
        local previousImagePath = ""

        if previousSelection == "button1" then
            previousImageId = "image1"
            previousImagePath = "notSelectedThrone"
            UI.setAttribute("imagePanel1", "color", "rgba(0,0,0,0)")
        elseif previousSelection == "button2" then
            previousImageId = "image2"
            previousImagePath = "notSelectedPrimal"
            UI.setAttribute("imagePanel2", "color", "rgba(0,0,0,0)")
        elseif previousSelection == "button3" then
            previousImageId = "image3"
            previousImagePath = "notSelectedFallen"
            UI.setAttribute("imagePanel3", "color", "rgba(0,0,0,0)")
        elseif previousSelection == "button4" then
            previousImageId = "image4"
            previousImagePath = "notSelectedSpheres"
            UI.setAttribute("imagePanel4", "color", "rgba(0,0,0,0)")
        end

        if previousImageId ~= "" and previousImagePath ~= "" then
            UI.setAttribute(previousImageId, "image", previousImagePath)
        end

        local currentImageId = ""
        local currentImagePath = ""

        if toggleId == "button1" then
            currentImageId = "image1"
            currentImagePath = "selectedThrone"
            UI.setAttribute("imagePanel1", "color", imageColor)
        elseif toggleId == "button2" then
            currentImageId = "image2"
            currentImagePath = "selectedPrimal"
            UI.setAttribute("imagePanel2", "color", imageColor)
        elseif toggleId == "button3" then
            currentImageId = "image3"
            currentImagePath = "selectedFallen"
            UI.setAttribute("imagePanel3", "color", imageColor)
        elseif toggleId == "button4" then
            currentImageId = "image4"
            currentImagePath = "selectedSpheres"
            UI.setAttribute("imagePanel4", "color", imageColor)
        end

        -- Set the image for the determined imageId
        if currentImageId ~= "" and currentImagePath ~= "" then
            UI.setAttribute(currentImageId, "image", currentImagePath)
        end
    else
        broadcastToAll("Please take a seat first", "Red")
    end
end

function setupBasic()

    local objectsToSetup = {
        rulebook = {
            guid = "2b3542",
            position = {-28.00, 0.95, 0.00},
            rotation = {0.00, 90.00, 180.00},
            lock_state = false
        },
        relic_deck = {
            guid = "5a4326",
            position = {-17.00, 1.05, -7.00},
            rotation = {0.00, 90.00, 180.00},
            lock_state = false
        },
        initiative_token = {
            guid = "bb6351",
            position = {-22.00, 1.00, 0.00},
            rotation = {0.00, 90.01, 0.00},
            lock_state = false
        },
        red_tracker = {
            guid = "ed55e6",
            position = {11, 1.05, -16.5},
            rotation = {0, 180, 0},
            lock_state = false
        },
        blue_tracker = {
            guid = "bc4615",
            position = {-11, 1.05, 16.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_1 = {
            guid = "f47c55",
            position = {-20, 1.05, -2.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_2 = {
            guid = "191117",
            position = {-20, 1.05, 0},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_3 = {
            guid = "80dd5a",
            position = {-20, 1.05, 2.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_4 = {
            guid = "689cd5",
            position = {-20, 1.05, 5},
            rotation = {0, 0, 0},
            lock_state = false
        }
    }

    cloned_husk = {}

    for name, entry in pairs(objectsToSetup) do
        local object = getObjectFromGUID(entry.guid)
        if object then
            local clonedObject = object.clone({
                position = entry.position
            })
            table.insert(clonedObjects, clonedObject)
            clonedObject.setRotation(entry.rotation)
            clonedObject.setLock(entry.lock_state)
            if clonedObject.tag == "Deck" then
                relic_deck = clonedObject
            elseif clonedObject.getName() == "Initiave" then
                initiative_token = clonedObject
            elseif clonedObject.getName() == "Mastery Tracker (Red)" then
                red_tracker = clonedObject
                red_tracker_guid = red_tracker.guid
            elseif clonedObject.getName() == "Mastery Tracker (Blue)" then
                blue_tracker = clonedObject
                blue_tracker_guid = blue_tracker.guid
            elseif clonedObject.getName() == "Husk" then
                table.insert(cloned_husk, clonedObject)
            end
        else
            print("ERROR -> Object with GUID " .. entry.guid .. " not found.")
        end
    end

    relic_deck.shuffle()
    base_position = relic_deck.getPosition()
    relic_display = {}
    
    Wait.time(function() 
        blue_tracker.lock()
        red_tracker.lock()
    end, 3)
  
    offset_z = 3

    Wait.frames(function()
        for i = 1, 4 do
            local new_position = {base_position[1], base_position[2], base_position[3] + offset_z}

            relic_card = relic_deck.takeObject({
                position = new_position,
                rotation = {0, 90, 180}
            })

            table.insert(relic_display, relic_card)
            offset_z = offset_z + 3
        end
    end, 5)

end

function setupBasic3()

    local objectsToSetup = {
        rulebook = {
            guid = "2b3542",
            position = {-28.00, 0.95, 0.00},
            rotation = {0.00, 90.00, 180.00},
            lock_state = false
        },
        relic_deck = {
            guid = "5a4326",
            position = {-17.00, 1.05, -7.00},
            rotation = {0.00, 90.00, 180.00},
            lock_state = false
        },
        initiative_token = {
            guid = "bb6351",
            position = {-22.00, 1.00, 0.00},
            rotation = {0.00, 90.01, 0.00},
            lock_state = false
        },
        red_tracker = {
            guid = "ed55e6",
            position = {24, 1.05, -16.5},
            rotation = {0, 180, 0},
            lock_state = false
        },
        blue_tracker = {
            guid = "bc4615",
            position = {11, 1.05, 16.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        pink_tracker = {
            guid = "2b9000",
            position = {-24, 1.05, -16.5},
            rotation = {0, 180, 0},
            lock_state = false
        },
        husk_1 = {
            guid = "f47c55",
            position = {-20, 1.05, -2.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_2 = {
            guid = "191117",
            position = {-20, 1.05, 0},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_3 = {
            guid = "80dd5a",
            position = {-20, 1.05, 2.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_4 = {
            guid = "689cd5",
            position = {-20, 1.05, 5},
            rotation = {0, 0, 0},
            lock_state = false
        }
    }

    cloned_husk = {}

    for name, entry in pairs(objectsToSetup) do
        local object = getObjectFromGUID(entry.guid)
        if object then
            local clonedObject = object.clone({
                position = entry.position
            })
            table.insert(clonedObjects, clonedObject)
            clonedObject.setRotation(entry.rotation)
            clonedObject.setLock(entry.lock_state)
            if clonedObject.tag == "Deck" then
                relic_deck = clonedObject
            elseif clonedObject.getName() == "Initiave" then
                initiative_token = clonedObject
            elseif clonedObject.getName() == "Mastery Tracker (Red)" then
                red_tracker = clonedObject
                red_tracker_guid = red_tracker.guid
            elseif clonedObject.getName() == "Mastery Tracker (Blue)" then
                blue_tracker = clonedObject
                blue_tracker_guid = blue_tracker.guid
            elseif clonedObject.getName() == "Mastery Tracker (Pink)" then
                pink_tracker = clonedObject
                pink_tracker_guid = pink_tracker.guid
            elseif clonedObject.getName() == "Husk" then
                table.insert(cloned_husk, clonedObject)
            end
        else
            print("ERROR -> Object with GUID " .. entry.guid .. " not found.")
        end
    end

    relic_deck.shuffle()
    base_position = relic_deck.getPosition()
    relic_display = {}
    
    Wait.time(function() 
        blue_tracker.lock()
        red_tracker.lock()
	pink_tracker.lock()
    end, 3)
  
    offset_z = 3

    Wait.frames(function()
        for i = 1, 4 do
            local new_position = {base_position[1], base_position[2], base_position[3] + offset_z}

            relic_card = relic_deck.takeObject({
                position = new_position,
                rotation = {0, 90, 180}
            })

            table.insert(relic_display, relic_card)
            offset_z = offset_z + 3
        end
    end, 5)

end

function setupBasic4()

    local objectsToSetup = {
        rulebook = {
            guid = "2b3542",
            position = {-28.00, 0.95, 0.00},
            rotation = {0.00, 90.00, 180.00},
            lock_state = false
        },
        relic_deck = {
            guid = "5a4326",
            position = {-17.00, 1.05, -7.00},
            rotation = {0.00, 90.00, 180.00},
            lock_state = false
        },
        initiative_token = {
            guid = "bb6351",
            position = {-22.00, 1.00, 0.00},
            rotation = {0.00, 90.01, 0.00},
            lock_state = false
        },
        red_tracker = {
            guid = "ed55e6",
            position = {24, 1.05, -16.5},
            rotation = {0, 180, 0},
            lock_state = false
        },
        blue_tracker = {
            guid = "bc4615",
            position = {24, 1.05, 16.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        pink_tracker = {
            guid = "2b9000",
            position = {-24, 1.05, -16.5},
            rotation = {0, 180, 0},
            lock_state = false
        },
        white_tracker = {
            guid = "fa17f9",
            position = {-24, 1.05, 16.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_1 = {
            guid = "f47c55",
            position = {-20, 1.05, -2.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_2 = {
            guid = "191117",
            position = {-20, 1.05, 0},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_3 = {
            guid = "80dd5a",
            position = {-20, 1.05, 2.5},
            rotation = {0, 0, 0},
            lock_state = false
        },
        husk_4 = {
            guid = "689cd5",
            position = {-20, 1.05, 5},
            rotation = {0, 0, 0},
            lock_state = false
        }
    }

    cloned_husk = {}

    for name, entry in pairs(objectsToSetup) do
        local object = getObjectFromGUID(entry.guid)
        if object then
            local clonedObject = object.clone({
                position = entry.position
            })
            table.insert(clonedObjects, clonedObject)
            clonedObject.setRotation(entry.rotation)
            clonedObject.setLock(entry.lock_state)
            if clonedObject.tag == "Deck" then
                relic_deck = clonedObject
            elseif clonedObject.getName() == "Initiave" then
                initiative_token = clonedObject
            elseif clonedObject.getName() == "Mastery Tracker (Red)" then
                red_tracker = clonedObject
                red_tracker_guid = red_tracker.guid
            elseif clonedObject.getName() == "Mastery Tracker (Blue)" then
                blue_tracker = clonedObject
                blue_tracker_guid = blue_tracker.guid
            elseif clonedObject.getName() == "Mastery Tracker (Pink)" then
                pink_tracker = clonedObject
                pink_tracker_guid = pink_tracker.guid
            elseif clonedObject.getName() == "Mastery Tracker (White)" then
                white_tracker = clonedObject
                white_tracker_guid = white_tracker.guid
            elseif clonedObject.getName() == "Husk" then
                table.insert(cloned_husk, clonedObject)
            end
        else
            print("ERROR -> Object with GUID " .. entry.guid .. " not found.")
        end
    end

    relic_deck.shuffle()
    base_position = relic_deck.getPosition()
    relic_display = {}
    
    Wait.time(function() 
        blue_tracker.lock()
        red_tracker.lock()
	pink_tracker.lock()
	white_tracker.lock()
    end, 3)
  
    offset_z = 3

    Wait.frames(function()
        for i = 1, 4 do
            local new_position = {base_position[1], base_position[2], base_position[3] + offset_z}

            relic_card = relic_deck.takeObject({
                position = new_position,
                rotation = {0, 90, 180}
            })

            table.insert(relic_display, relic_card)
            offset_z = offset_z + 3
        end
    end, 5)

end


function setupIntroCheck()
    if Player["Blue"].seated and Player["Red"].seated then
        setupIntro()
    else
        UI.show("soloPlayConfirm")
        UI.hide("mainMenu")
    end
end

function confirmSoloPlay()
    setupIntro()
end

function cancelSoloPlay()
    UI.show("mainMenu")
    UI.hide("soloPlayConfirm")
end

function setupIntro()
    clonedObjects = {}
    updateLoadingBar(1, 100, 2)
    UI.show("loading")
    UI.hide("soloPlayConfirm")
    UI.hide("mainMenu")

    blueUntapZone = getObjectFromGUID("c475ba")
    redUntapZone = getObjectFromGUID("87675a")
    blueUntapZone.setPosition({0.00, 2.50, 14.00})
    blueUntapZone.setScale({22.00, 5.00, 5.00})
    redUntapZone.setPosition({0.00, 2.50, -14.00})
    redUntapZone.setScale({22.00, 5.00, 5.00})
    

    scriptingZone = getObjectFromGUID("fa3e78")
    scriptingZone.setScale({24, 6, 24})

    playmat = getObjectFromGUID("0476b1")
    local playmat_params = {
        image = "https://steamusercontent-a.akamaihd.net/ugc/16423272761458711/F9577E0022D3BC9E33FC27FA10A397AE104F1523/"
    }
    playmat.setCustomObject(playmat_params)
    playmat.setScale({12, 1, 12})
    playmat.locked = true
    playmat.interactable = false
    playmat.reload()

    local objectsToSetup = {
        relic_deck = {
            guid = "5a4326",
            position = {-14.00, 1.05, -4.00},
            rotation = {0.00, 90.00, 180.00},
            lock_state = false
        },
        initiative_token = {
            guid = "bb6351",
            position = {-20.00, 1.00, 0.00},
            rotation = {0.00, 90.01, 0.00},
            lock_state = false
        },
        red_tracker = {
            guid = "ed55e6",
            position = {8.5, 1.05, -13.5},
            rotation = {0, 180, 0},
            lock_state = false
        },
        blue_tracker = {
            guid = "bc4615",
            position = {-8.5, 1.05, 13.5},
            rotation = {0, 0, 0},
            lock_state = false
        }
    }

    for name, entry in pairs(objectsToSetup) do
        local object = getObjectFromGUID(entry.guid)
        if object then
            local clonedObject = object.clone({
                position = entry.position
            })
            table.insert(clonedObjects, clonedObject)
            clonedObject.setRotation(entry.rotation)
            clonedObject.setLock(entry.lock_state)
            if clonedObject.tag == "Deck" then
                relic_deck = clonedObject
            elseif clonedObject.getName() == "Initiave" then
                initiative_token = clonedObject
            elseif clonedObject.getName() == "Mastery Tracker (Red)" then
                red_tracker = clonedObject
                red_tracker_guid = red_tracker.guid
            elseif clonedObject.getName() == "Mastery Tracker (Blue)" then
                blue_tracker = clonedObject
                blue_tracker_guid = blue_tracker.guid
            end
        else
            print("Object with GUID " .. entry.guid .. " not found.")
        end
    end

    Wait.time(function() 
        blue_tracker.lock()
        red_tracker.lock()
    end, 4)

    simpleRulebookOriginal = getObjectFromGUID("94ec03")
    simpleRulebook = simpleRulebookOriginal.clone({
        position = {-25.00, 0.95, 0.00}
    })
    table.insert(clonedObjects, simpleRulebook)
    simpleRulebook.setLock(false)
    simpleRulebook.setRotation({0.00, 89.98, 0.00})

    husk = getObjectFromGUID("689cd5")
    husk_position = {{2.70, 1.05, 4.73}, {-2.75, 1.05, -4.00}}

    cloned_husk_1 = husk.clone({
        position = husk_position[1]
    })

    cloned_husk_2 = husk.clone({
        position = husk_position[2]
    })

    cloned_husk_1.setLock(false)
    cloned_husk_2.setLock(false)
    table.insert(clonedObjects, cloned_husk_1)
    table.insert(clonedObjects, cloned_husk_2)

    relic_deck.shuffle()
    base_position = relic_deck.getPosition()
    offset_z = 3

    Wait.frames(function()
        local targetLeftEcho = 0
        local targetRightEcho = 0

        local redCurrentLeftEcho = red_tracker.getVar("count_left_echo")
        local redCurrentRightEcho = red_tracker.getVar("count_right_echo")

        while redCurrentLeftEcho ~= targetLeftEcho do
            red_tracker.call("changeValueLeftEcho") -- Simulate Left click (increase)
            redCurrentLeftEcho = red_tracker.getVar("count_left_echo") -- Re-check after button press
        end

        -- Check and adjust Right Echo value
        while redCurrentRightEcho ~= targetRightEcho do
            red_tracker.call("changeValueRightEcho") -- Simulate Left click (increase)
            redCurrentRightEcho = red_tracker.getVar("count_right_echo") -- Re-check after button press
        end

        local blueCurrentLeftEcho = blue_tracker.getVar("count_left_echo")
        local blueCurrentRightEcho = blue_tracker.getVar("count_right_echo")

        while blueCurrentLeftEcho ~= targetLeftEcho do
            blue_tracker.call("changeValueLeftEcho") -- Simulate Left click (increase)
            blueCurrentLeftEcho = blue_tracker.getVar("count_left_echo") -- Re-check after button press
        end

        -- Check and adjust Right Echo value
        while blueCurrentRightEcho ~= targetRightEcho do
            blue_tracker.call("changeValueRightEcho") -- Simulate Left click (increase)
            blueCurrentRightEcho = blue_tracker.getVar("count_right_echo") -- Re-check after button press
        end

        for i = 1, 2 do
            local new_position = {base_position[1], base_position[2], base_position[3] + offset_z}

            relic_deck.takeObject({
                position = new_position,
                flip = true
            })
            offset_z = offset_z + 3
        end
    end, 5)

    throne_intro_bag_original = getObjectFromGUID("60f6d0")
    primal_intro_bag_original = getObjectFromGUID("826b33")

    blue_intro_bag = throne_intro_bag_original.clone({
        position = {-55, 2.69, 10.00}
    })
    red_intro_bag = primal_intro_bag_original.clone({
        position = {-55, 2.69, -10.00}
    })

    red_assets = {
        deck = {
            position = {14.00, 1.05, -10.00},
            rotation = {0.00, 180.00, 180.00},
            lock_state = false
        },
        seeker = {
            position = {17.00, 0.96, -10.00},
            rotation = {0.00, 180.00, 0.00},
            lock_state = false
        },
        terrain_card = {
            position = {13.50, 0.96, -2.00},
            rotation = {0.00, 180.00, 0.00},
            lock_state = false
        },
        big_terrain = {
            position = {3.59, 1.10, -3.65},
            rotation = {0.00, 120.00, 0.00},
            lock_state = false
        },
        small_terrain = {
            position = {-6.70, 1.10, -4.52},
            rotation = {0.00, 0.00, 0.00},
            lock_state = false
        },
        die = {
            position = {4.00, 1.37, -13.50},
            rotation = {10.81, 0.00, 198.00},
            lock_state = false
        }
    }

    blue_assets = {
        deck = {
            position = {-14.00, 1.05, 10.00},
            rotation = {0.00, 0.00, 180.00},
            lock_state = false
        },
        seeker = {
            position = {-17.00, 0.96, 10.00},
            rotation = {0.00, 0.00, 0.00},
            lock_state = false
        },
        terrain_card = {
            position = {13.50, 0.96, 2.00},
            rotation = {0.00, 180.00, 0.00},
            lock_state = false
        },
        big_terrain = {
            position = {-4.19, 1.10, 4.66},
            rotation = {0.00, 330.00, 0.00},
            lock_state = false
        },
        small_terrain = {
            position = {6.20, 1.10, 4.77},
            rotation = {0.00, 0.00, 0.00},
            lock_state = false
        },
        die = {
            position = {-4.00, 1.37, 13.50},
            rotation = {10.81, 180.00, 198.00},
            lock_state = false
        }
    }

    red_model_count = 0
    blue_model_count = 0

    for _, containedObject in ipairs(red_intro_bag.getObjects()) do
        if containedObject.description == "RSS_Model" then
            red_model_count = red_model_count + 1
        end
    end

    for _, containedObject in ipairs(blue_intro_bag.getObjects()) do
        if containedObject.description == "RSS_Model" then
            blue_model_count = blue_model_count + 1
        end
    end

    red_models = {}
    blue_models = {}

    z = 20

    for _, containedObject in ipairs(red_intro_bag.getObjects()) do
        z = z - 2
        red_intro_bag.takeObject({
            position = {-40, 1.5, z},
            callback_function = function(obj)
                table.insert(clonedObjects, obj)
                if obj.type == "Tile" and obj.getDescription() == "Big Terrain" then
                    obj.setPosition(red_assets.big_terrain.position)
                    obj.setRotation(red_assets.big_terrain.rotation)
                    big_terrain_red = obj
                    obj.lock()
                elseif obj.type == "Tile" and obj.getDescription() == "Small Terrain 1" then
                    obj.setPosition(red_assets.small_terrain.position)
                    obj.setRotation(red_assets.small_terrain.rotation)
                    small_terrain_red = obj
                    obj.lock()
                elseif obj.type == "Dice" then
                    obj.setPosition(red_assets.die.position)
                    obj.setRotation(red_assets.die.rotation)
                elseif obj.type == "Deck" then
                    obj.setPosition(red_assets.deck.position)
                    obj.setRotation(red_assets.deck.rotation)
                    primal_intro_deck = obj
                elseif obj.type == "Card" and obj.getName() == "Thundersteps" then
                    obj.setPosition(red_assets.seeker.position)
                    obj.setRotation(red_assets.seeker.rotation)
                elseif obj.type == "Card" and obj.getName() == "Noxious Fleshgardens" then
                    obj.setPosition(red_assets.terrain_card.position)
                    obj.setRotation(red_assets.terrain_card.rotation)
                elseif obj.getDescription() == "RSS_Model" then
                    table.insert(red_models, obj)
                    if obj.getName() == "Thundersteps" then
                        mini_thundersteps = obj
                    end
                end
            end
        })
    end
    z = 20
    for _, containedObject in ipairs(blue_intro_bag.getObjects()) do
        z = z - 2
        blue_intro_bag.takeObject({
            position = {40, 1.5, z},
            callback_function = function(obj)
                table.insert(clonedObjects, obj)
                if obj.type == "Tile" and obj.getDescription() == "Big Terrain" then
                    obj.setPosition(blue_assets.big_terrain.position)
                    obj.setRotation(blue_assets.big_terrain.rotation)
                    big_terrain_blue = obj
                    obj.lock()
                elseif obj.type == "Tile" and obj.getDescription() == "Small Terrain 1" then
                    obj.setPosition(blue_assets.small_terrain.position)
                    obj.setRotation(blue_assets.small_terrain.rotation)
                    small_terrain_blue = obj
                    obj.lock()
                elseif obj.type == "Dice" then
                    obj.setPosition(blue_assets.die.position)
                    obj.setRotation(blue_assets.die.rotation)
                elseif obj.type == "Deck" then
                    obj.setPosition(blue_assets.deck.position)
                    obj.setRotation(blue_assets.deck.rotation)
                    throne_intro_deck = obj
                elseif obj.type == "Card" and obj.getName() == "Sigrith Andravos" then
                    obj.setPosition(blue_assets.seeker.position)
                    obj.setRotation(blue_assets.seeker.rotation)
                elseif obj.type == "Card" and obj.getName() == "Astarian Pathways" then
                    obj.setPosition(blue_assets.terrain_card.position)
                    obj.setRotation(blue_assets.terrain_card.rotation)
                elseif obj.getDescription() == "RSS_Model" then
                    table.insert(blue_models, obj)
                    if obj.getName() == "Sigrith Andravos" then
                        mini_sigrith = obj
                    end
                end
            end
        })
    end

    local red_model_config = {
        start_pos = {14, 1.1, -15}, -- Starting position
        spacing = {
            x = 2.5,
            z = -2.5
        }, -- Spacing between objects
        columns = 3 -- Number of columns
    }

    function mirrorConfig(config) -- Function to mirror configuration for throne_mini_bag
        return {
            start_pos = {-config.start_pos[1], config.start_pos[2], -config.start_pos[3]},
            spacing = {
                x = -config.spacing.x,
                z = -config.spacing.z
            },
            columns = config.columns
        }
    end

    local blue_model_config = mirrorConfig(red_model_config)

    function generateRectanglePositions(count, config)
        local positions = {}
        for i = 1, count do
            local row = math.floor((i - 1) / config.columns)
            local col = (i - 1) % config.columns
            table.insert(positions, {config.start_pos[1] + col * config.spacing.x, config.start_pos[2],
                                     config.start_pos[3] + row * config.spacing.z})
        end
        return positions
    end

    function placeRedModels()
        for i, model in ipairs(red_models) do
            if red_model_positions then
                -- Correctly pass the position for each model
                model.setPosition(red_model_positions[i]) -- positions[i] is the individual position
                model.setRotation({0, 0, 0}) -- Reset rotation
            else
                print("Not enough positions for all models!")
            end
        end
    end

    function placeBlueModels()
        for i, model in ipairs(blue_models) do
            if blue_model_positions then
                -- Correctly pass the position for each model
                model.setPosition(blue_model_positions[i]) -- positions[i] is the individual position
                model.setRotation({0, 0, 0}) -- Reset rotation
            else
                print("Not enough positions for all models!")
            end
        end
    end

    red_model_positions = generateRectanglePositions(red_model_count, red_model_config)
    blue_model_positions = generateRectanglePositions(blue_model_count, blue_model_config)

    Wait.time(function()
        red_intro_bag.destruct()
        placeRedModels()
    end, 2)
    Wait.time(function()
        blue_intro_bag.destruct()
        placeBlueModels()
    end, 2)

    Wait.time(function()

        self.UI.setAttribute("instructions", "active", "true")
        self.UI.setAttribute("nextButton", "active", "false")
        displayTextGradually(
            "Our intro game is fully set up. When you're ready, click 'Next' and we'll walk you through the basics.",
            "intro", 0.02)
        Wait.condition(function()
            UI.setAttribute("nextButton", "active", "true")
        end, function()
            return text_updated
        end)
    end, 4)

    dialogBoxVersion = "intro"

end

function preconSelection()

    playersPreconSelection = {
        Blue = {
            selection = "button1"
        },
        Red = {
            selection = "button2"
        }
    }
    -- Step 1: Reset all images and panels to "notSelected" and set panel colors to transparent
    local images = {
        ["image1"] = "notSelectedThrone",
        ["image2"] = "notSelectedPrimal",
        ["image3"] = "notSelectedFallen",
        ["image4"] = "notSelectedSpheres"
    }

    for imageId, notSelectedImage in pairs(images) do
        UI.setAttribute(imageId, "image", notSelectedImage) -- Set image to "notSelected"
    end

    local panels = {"imagePanel1", "imagePanel2", "imagePanel3", "imagePanel4"}
    for _, panelId in ipairs(panels) do
        UI.setAttribute(panelId, "color", "rgba(0,0,0,0)") -- Set panel color to transparent
    end

    -- Step 2: Reset all buttons to "isOn=true" and "interactable=true"
    local buttons = {"button1", "button2", "button3", "button4"}
    for _, buttonId in ipairs(buttons) do
        UI.setAttribute(buttonId, "isOn", "false")
        UI.setAttribute(buttonId, "interactable", "true")
    end

    -- Step 3: Set default images, panel colors, and button attributes
    -- Blue (button1 -> throne selected)
    UI.setAttribute("image1", "image", "selectedThrone")
    UI.setAttribute("imagePanel1", "color", "#0008ff33") -- Blue color
    UI.setAttribute("button1", "isOn", "true")
    UI.setAttribute("button1", "interactable", "false")

    -- Red (button2 -> primal selected)
    UI.setAttribute("image2", "image", "selectedPrimal")
    UI.setAttribute("imagePanel2", "color", "#ff000033") -- Red color
    UI.setAttribute("button2", "isOn", "true")
    UI.setAttribute("button2", "interactable", "false")

    UI.hide("mainMenu")
    UI.setAttribute("nextButton", "active", "false")
    self.UI.setAttribute("instructions", "active", "true")

    if UI.getAttribute("chooseIntro", "interactable") == "false" then
        displayTextGradually(
            "Now that you've played a demo game of Malediction, here's a full game experience for you. First and foremost...",
            "intro", 0.01)
        Wait.condition(function()
            Wait.time(function()
                UI.setAttribute("intro", "alignment", "MiddleCenter")
                UI.setAttribute("intro", "text", "CHOOSE YOUR FACTION")
                Wait.time(function()
                    UI.setAttribute("preconSelectionScreen", "active", "true")
                    UI.setAttribute("startPrecon", "active", "true")
                    local text_color = UI.getAttribute("startPrecon", "textColor")
                    UI.setAttribute("startPrecon", "textColor", text_color)
                end, 1)
            end, 2)
        end, function()
            return text_updated
        end)   
    else
        UI.setAttribute("intro", "alignment", "MiddleCenter")
        UI.setAttribute("intro", "text", "CHOOSE YOUR FACTION")
        UI.setAttribute("preconSelectionScreen", "active", "true")
        UI.setAttribute("startPrecon", "active", "true")
        local text_color = UI.getAttribute("startPrecon", "textColor")
        UI.setAttribute("startPrecon", "textColor", text_color)
    end


end

function setupPrecon()

    clonedObjects = {}
    UI.hide("preconSelectionScreen")
    UI.hide("startPrecon")
    UI.hide("intro")
    UI.show("loading")
    updateLoadingBar(1, 100, 2)
    UI.hide("mainMenu")
    setupBasic()

    dialogBoxVersion = "precon"

    
    Wait.time(function()
        UI.setAttribute("intro", "alignment", "UpperLeft")
        UI.setAttribute("intro", "active", "true")
        UI.setAttribute("instructions", "active", "true")
        UI.setAttribute("nextButton", "active", "false")
        displayTextGradually(
            "Click 'Next' to go through some additional rules, or 'Skip' to jump straight into the game.",
            "intro", 0.01)
        Wait.condition(function()
            UI.setAttribute("nextButton", "text", "Next >")
            UI.setAttribute("nextButton", "active", "true")
            UI.setAttribute("skipButton", "active", "true")
        end, function()
            return text_updated
        end)
    end, 4)


    primal_precon_bag_original = getObjectFromGUID("236998")
    fallen_precon_bag_original = getObjectFromGUID("652cae")
    spheres_precon_bag_original = getObjectFromGUID("389a5a")
    throne_precon_bag_original = getObjectFromGUID("06b434")

    blue_precon_bag = nil
    red_precon_bag = nil

    if playersPreconSelection["Red"].selection == "button1" then
        red_precon_bag = throne_precon_bag_original.clone({
            position = {-45, 2.69, -10.00}
        })
    elseif playersPreconSelection["Red"].selection == "button2" then
        red_precon_bag = primal_precon_bag_original.clone({
            position = {-45, 2.69, -10.00}
        })
    elseif playersPreconSelection["Red"].selection == "button3" then
        red_precon_bag = fallen_precon_bag_original.clone({
            position = {-45, 2.69, -10.00}
        })
    elseif playersPreconSelection["Red"].selection == "button4" then
        red_precon_bag = spheres_precon_bag_original.clone({
            position = {-45, 2.69, -10.00}
        })
    else
        print("error")
    end

    if playersPreconSelection["Blue"].selection == "button1" then
        blue_precon_bag = throne_precon_bag_original.clone({
            position = {-45, 2.69, 10.00}
        })
    elseif playersPreconSelection["Blue"].selection == "button2" then
        blue_precon_bag = primal_precon_bag_original.clone({
            position = {-45, 2.69, 10.00}
        })
    elseif playersPreconSelection["Blue"].selection == "button3" then
        blue_precon_bag = fallen_precon_bag_original.clone({
            position = {-45, 2.69, 10.00}
        })
    elseif playersPreconSelection["Blue"].selection == "button4" then
        blue_precon_bag = spheres_precon_bag_original.clone({
            position = {-45, 2.69, 10.00}
        })
    else
        print("error")
    end

    red_assets = {
        deck = {
            position = {17, 1.05, -13.00},
            rotation = {0.00, 180.00, 180.00},
            lock_state = false
        },
        seeker = {
            position = {23.00, 0.96, -13.00},
            rotation = {0.00, 180.00, 0.00},
            lock_state = false
        },
        legacy = {
            position = {20.00, 0.96, -13.00},
            rotation = {0.00, 180.00, 0.00},
            lock_state = false
        },
        terrain = {
            position = {17, 0.96, -2.00},
            rotation = {0.00, 0.00, 0.00},
            lock_state = false
        },
        die = {
            position = {6.00, 1.37, -16.50},
            rotation = {10.81, 0.00, 198.00},
            lock_state = false
        },
        terrain_bag = {
            position = {11.00, 0.77, -19.50},
            rotation = {0.00, 0.00, 0.00},
            lock_state = false
        }
    }

    blue_assets = {
        deck = {
            position = {-17, 1.05, 13.00},
            rotation = {0.00, 0.00, 180.00},
            lock_state = false
        },
        seeker = {
            position = {-23.00, 0.96, 13.00},
            rotation = {0.00, 0.00, 0.00},
            lock_state = false
        },
        legacy = {
            position = {-20.00, 0.96, 13.00},
            rotation = {0.00, 0.00, 0.00},
            lock_state = false
        },
        terrain = {
            position = {17, 0.96, 2.00},
            rotation = {0.00, 0.00, 0.00},
            lock_state = false
        },
        die = {
            position = {-6.00, 1.37, 16.50},
            rotation = {10.81, 176.83, 198.00},
            lock_state = false
        },
        terrain_bag = {
            position = {-11.00, 0.77, 19.50},
            rotation = {0.00, 0.00, 0.00},
            lock_state = true
        }
    }

    red_model_count = 0
    blue_model_count = 0

    for _, containedObject in ipairs(red_precon_bag.getObjects()) do
        if containedObject.description == "RSS_Model" then
            red_model_count = red_model_count + 1
        end
    end

    for _, containedObject in ipairs(blue_precon_bag.getObjects()) do
        if containedObject.description == "RSS_Model" then
            blue_model_count = blue_model_count + 1
        end
    end

    red_models = {}
    blue_models = {}

    z = 20

    for _, containedObject in ipairs(red_precon_bag.getObjects()) do
        z = z - 2
        red_precon_bag.takeObject({
            position = {-40, 1.5, z},
            callback_function = function(obj)
                table.insert(clonedObjects, obj)
                if obj.type == "Bag" then
                    obj.setPosition(red_assets.terrain_bag.position)
                    obj.setRotation(red_assets.terrain_bag.rotation)
                    red_terrain_bag = obj
                elseif obj.type == "Dice" then
                    obj.setPosition(red_assets.die.position)
                    obj.setRotation(red_assets.die.rotation)
                elseif obj.type == "Deck" then
                    obj.setPosition(red_assets.deck.position)
                    obj.setRotation(red_assets.deck.rotation)
                    obj.shuffle()
                elseif obj.type == "Card" and obj.getDescription() == "Seeker" then
                    obj.setPosition(red_assets.seeker.position)
                    obj.setRotation(red_assets.seeker.rotation)
                elseif obj.type == "Card" and obj.getDescription() == "Legacy" then
                    obj.setPosition(red_assets.legacy.position)
                    obj.setRotation(red_assets.legacy.rotation)
                    red_legacy = obj
                elseif obj.type == "Card" and obj.getDescription() == "Terrain" then
                    obj.setPosition(red_assets.terrain.position)
                    obj.setRotation(red_assets.terrain.rotation)
                elseif obj.getDescription() == "RSS_Model" then
                    table.insert(red_models, obj)
                end
            end
        })
    end
    z = 20
    for _, containedObject in ipairs(blue_precon_bag.getObjects()) do
        z = z - 2
        blue_precon_bag.takeObject({
            position = {40, 1.5, z},
            callback_function = function(obj)
                table.insert(clonedObjects, obj)
                if obj.type == "Bag" then
                    obj.setPosition(blue_assets.terrain_bag.position)
                    obj.setRotation(blue_assets.terrain_bag.rotation)
                    blue_terrain_bag = obj
                elseif obj.type == "Dice" then
                    obj.setPosition(blue_assets.die.position)
                    obj.setRotation(blue_assets.die.rotation)
                elseif obj.type == "Deck" then
                    obj.setPosition(blue_assets.deck.position)
                    obj.setRotation(blue_assets.deck.rotation)
                    obj.shuffle()
                elseif obj.type == "Card" and obj.getDescription() == "Seeker" then
                    obj.setPosition(blue_assets.seeker.position)
                    obj.setRotation(blue_assets.seeker.rotation)
                elseif obj.type == "Card" and obj.getDescription() == "Legacy" then
                    obj.setPosition(blue_assets.legacy.position)
                    obj.setRotation(blue_assets.legacy.rotation)
                    blue_legacy = obj
                elseif obj.type == "Card" and obj.getDescription() == "Terrain" then
                    obj.setPosition(blue_assets.terrain.position)
                    obj.setRotation(blue_assets.terrain.rotation)
                elseif obj.getDescription() == "RSS_Model" then
                    table.insert(blue_models, obj)
                end
            end
        })
    end

    local red_model_config = {
        start_pos = {16.5, 1.1, -17}, -- Starting position
        spacing = {
            x = 2.5,
            z = -2.5
        }, -- Spacing between objects
        columns = 6 -- Number of columns
    }

    function mirrorConfig(config) -- Function to mirror configuration for throne_mini_bag
        return {
            start_pos = {-config.start_pos[1], config.start_pos[2], -config.start_pos[3]},
            spacing = {
                x = -config.spacing.x,
                z = -config.spacing.z
            },
            columns = config.columns
        }
    end

    local blue_model_config = mirrorConfig(red_model_config)

    function generateRectanglePositions(count, config)
        local positions = {}
        for i = 1, count do
            local row = math.floor((i - 1) / config.columns)
            local col = (i - 1) % config.columns
            table.insert(positions, {config.start_pos[1] + col * config.spacing.x, config.start_pos[2],
                                     config.start_pos[3] + row * config.spacing.z})
        end
        return positions
    end

    function placeRedModels()
        for i, model in ipairs(red_models) do
            if red_model_positions then
                -- Correctly pass the position for each model
                model.setPosition(red_model_positions[i]) -- positions[i] is the individual position
                model.setRotation({0, 0, 0}) -- Reset rotation
            else
                print("Not enough positions for all models!")
            end
        end
    end

    function placeBlueModels()
        for i, model in ipairs(blue_models) do
            if blue_model_positions then
                -- Correctly pass the position for each model
                model.setPosition(blue_model_positions[i]) -- positions[i] is the individual position
                model.setRotation({0, 0, 0}) -- Reset rotation
            else
                print("Not enough positions for all models!")
            end
        end
    end

    red_model_positions = generateRectanglePositions(red_model_count, red_model_config)
    blue_model_positions = generateRectanglePositions(blue_model_count, blue_model_config)

    Wait.time(function()
        red_precon_bag.destruct()
        placeRedModels()
    end, 2)
    Wait.time(function()
        blue_precon_bag.destruct()
        placeBlueModels()
    end, 2)

end

function setupVeteran()
    
    currentRound = 1 -- initialize current round value
    clonedObjects = {}
    dialogBoxVersion = "veteran"
    UI.show("loading")
    updateLoadingBar(1, 100, 1)
    UI.setAttribute("mainMenu", "active", "false")
    main_menu_status = "false"
    setupBasic()
    UI.setAttribute("tooltipWindow", "active", "true")
    --[[UI.setAttribute("tooltipText", "text", "To start build your own deck, click 'Place' on one of the boxes set aside to spread all of that faction's components on the table.\n\nAfter you're done building your deck, select all the needed components, right click one of them, then choose 'Save Object'.\n\nYou can later spawn the saved object by clicking 'Objects' on the main menu on top, followed by 'SAVED OBJECTS'.")]]
    UI.setAttribute("tooltipText", "text", "To start a game, you need a deck! You can choose one of the Seeker Decks, or build your own deck.\n \n To build your own deck, visit our our official deckbuilder at https://malediction.play.carde.io/.\n\nAfter you've built your deck, click on the on the button with three white dots, then click 'Copy TTS Code'.\n\nWith code in hands, click on 'DECK IMPORTER', then left-click the URL input, paste your code and press 'Import Deck'.")
    createDeploymentButtons()
Wait.time(function()
        hideTooltip()
        UI.setAttribute("roundTrackerPanel", "active", "true")
        UI.setAttribute("playAgainPanel", "active", "true")
        --UI.setAttribute("deckSpawnerPanel", "active", "true")
	UI.setAttribute("deckNewSpawnerPanel", "active", "true")
    end, 1)

    local objectsToSetup = {
        legion_full_box = {
            guid = "6543df",
            position = {55.00, 3.39, -7.50},
            rotation = {0, 90, 0}
        },
        spheres_full_box = {
            guid = "f1e2c7",
            position = {55.00, 3.39, -2.50},
            rotation = {0, 90, 0}
        },
        primal_full_box = {
            guid = "9c8cf0",
            position = {55.00, 3.39, 2.50},
            rotation = {0, 90, 0}
        },
        throne_full_box = {
            guid = "e1281a",
            position = {55.00, 3.39, 7.50},
            rotation = {0, 90, 0}
        },
        sigrith_deck_box = {
            guid = "a68ad4",
            position = {-57.50, 2.62, -13.5},
            rotation = {0, 90, 0}
        },
        auric_deck_box = {
            guid = "5d3247",
            position = {-51.50, 2.62, -13.5},
            rotation = {0, 90, 0}
        },
        thundersteps_deck_box = {
            guid = "16741c",
            position = {-57.50, 2.62, -9},
            rotation = {0, 90, 0}
        },
        ingor_deck_box = {
            guid = "7fc030",
            position = {-51.50, 2.62, -9},
            rotation = {0, 90, 0}
        },
        vorendal_deck_box = {
            guid = "fe4475",
            position = {-57.50, 2.62, -4.5},
            rotation = {0, 90, 0}
        },
        morrida_deck_box = {
            guid = "46ea36",
            position = {-51.50, 2.62, -4.5},
            rotation = {0, 90, 0}
        },
        polinore_deck_box = {
            guid = "57ae15",
            position = {-57.50, 2.62, 0},
            rotation = {0, 90, 0}
        },
        londriel_deck_box = {
            guid = "7b0cef",
            position = {-51.50, 2.62, 0},
            rotation = {0, 90, 0}
        },
        griza_deck_box = {
            guid = "0fe141",
            position = {-51.50, 2.62, 4.5},
            rotation = {0, 90, 0}
        },
        liena_deck_box = {
            guid = "4f1d07",
            position = {-57.50, 2.62, 4.5},
            rotation = {0, 90, 0}
        },
        nartak_deck_box = {
            guid = "c6c7e7",
            position = {-57.50, 2.62, 9},
            rotation = {0, 90, 0}
        },
        jonru_deck_box = {
            guid = "ec27f7",
            position = {-51.50, 2.62, 9},
            rotation = {0, 90, 0}
        },
        d20_blue= {
            guid = "ad829c",
            position = {-5.00, 1.05, 16.5},
            rotation = {0, 90, 0}
        },
        d20_red = {
            guid = "c3961f",
            position = {5.00, 1.05, -16.5},
            rotation = {0, 90, 0}
        },
        faqBook = {
            guid = "c73d38",
            position = {-35, 1.15, 0},
            rotation = {0, 90, 0}
        },
	order_rp1 = {
            guid = "667210",
            position = {-57.50, 1.70, 13.50},
            rotation = {0, 90, 0}
        },
	legion_rp1 = {
            guid = "57b675",
            position = {-57.50, 1.70, 18.00},
            rotation = {0, 90, 0}
        },
	primal_rp1 = {
            guid = "1e6aa2",
            position = {-51.50, 1.70, 13.50},
            rotation = {0, 90, 0}
        },
	conclave_rp1 = {
            guid = "ce7da5",
            position = {-51.50, 1.70, 18.00},
            rotation = {0, 90, 0}
        }
    }

    for _, entry in pairs(objectsToSetup) do
        local object = getObjectFromGUID(entry.guid)
        if object then
            local clonedObject = object.clone({
                position = entry.position
            })
            clonedObject.setLock(false)
            clonedObject.setRotation(entry.rotation)
            table.insert(clonedObjects, clonedObject)
        else
            print("Object with GUID " .. entry.guid .. " not found.")
        end
    end
end

function setupNemesis()
    
    currentRound = 1 -- initialize current round value
    clonedObjects = {}
    dialogBoxVersion = "nemesis"
    UI.show("loading")
    updateLoadingBar(1, 100, 1)
    UI.setAttribute("mainMenu", "active", "false")
    main_menu_status = "false"
    setupBasic3()
    UI.setAttribute("tooltipWindow", "active", "true")
    UI.setAttribute("tooltipText", "text", "Welcome to NEMESIS! In this game mode, players unite to defeat a stronger opponent in a 2v1 match.  \n \n Special rules: \n - 50 Mastery needed to win; \n - The Nemesis draws an extra card each refresh phase and may deploy a basic or elite unite for free each deploy phase; \n - When bidding, the Nemesis' bid value is doubled. If the Union wants to bid, both players of it must bid.  \n \n For more details, check the Rulebook! ")
    createDeploymentButtonsMultiplayer()
Wait.time(function()
        hideTooltip()
        UI.setAttribute("roundTrackerPanel", "active", "true")
        UI.setAttribute("playAgainPanel", "active", "true")
        --UI.setAttribute("deckSpawnerPanel", "active", "true")
	UI.setAttribute("deckNewSpawnerPanel", "active", "true")
    end, 1)

    handsBlue = getObjectFromGUID("0c1644")
	handsBlue.setPosition({0, 5, 28})
    handsRed = getObjectFromGUID("73058e")
	handsRed.setPosition({15, 5, -28})
    handsPink = getObjectFromGUID("715964")
	handsPink.setPosition({-15, 5, -28})
	handsPink.setScale({15,7,6})
    upkeepDual = getObjectFromGUID("87675a")
	upkeepDual.setPosition({0, 2.5, -20})
	upkeepDual.setScale({65, 5, 8}) 

    local objectsToSetup = {
        legion_full_box = {
            guid = "6543df",
            position = {55.00, 3.39, -7.50},
            rotation = {0, 90, 0}
        },
        spheres_full_box = {
            guid = "f1e2c7",
            position = {55.00, 3.39, -2.50},
            rotation = {0, 90, 0}
        },
        primal_full_box = {
            guid = "9c8cf0",
            position = {55.00, 3.39, 2.50},
            rotation = {0, 90, 0}
        },
        throne_full_box = {
            guid = "e1281a",
            position = {55.00, 3.39, 7.50},
            rotation = {0, 90, 0}
        },
        sigrith_deck_box = {
            guid = "a68ad4",
            position = {-57.50, 2.62, -13.5},
            rotation = {0, 90, 0}
        },
        auric_deck_box = {
            guid = "5d3247",
            position = {-51.50, 2.62, -13.5},
            rotation = {0, 90, 0}
        },
        thundersteps_deck_box = {
            guid = "16741c",
            position = {-57.50, 2.62, -9},
            rotation = {0, 90, 0}
        },
        ingor_deck_box = {
            guid = "7fc030",
            position = {-51.50, 2.62, -9},
            rotation = {0, 90, 0}
        },
        vorendal_deck_box = {
            guid = "fe4475",
            position = {-57.50, 2.62, -4.5},
            rotation = {0, 90, 0}
        },
        morrida_deck_box = {
            guid = "46ea36",
            position = {-51.50, 2.62, -4.5},
            rotation = {0, 90, 0}
        },
        polinore_deck_box = {
            guid = "57ae15",
            position = {-57.50, 2.62, 0},
            rotation = {0, 90, 0}
        },
        londriel_deck_box = {
            guid = "7b0cef",
            position = {-51.50, 2.62, 0},
            rotation = {0, 90, 0}
        },
        griza_deck_box = {
            guid = "0fe141",
            position = {-51.50, 2.62, 4.5},
            rotation = {0, 90, 0}
        },
        liena_deck_box = {
            guid = "4f1d07",
            position = {-57.50, 2.62, 4.5},
            rotation = {0, 90, 0}
        },
        nartak_deck_box = {
            guid = "c6c7e7",
            position = {-57.50, 2.62, 9},
            rotation = {0, 90, 0}
        },
        jonru_deck_box = {
            guid = "ec27f7",
            position = {-51.50, 2.62, 9},
            rotation = {0, 90, 0}
        },
        d20_blue= {
            guid = "ad829c",
            position = {6, 1.40, 16.5},
            rotation = {10.81, 180.00, 198.00}
        },
        d20_red = {
            guid = "c3961f",
            position = {19.00, 1.40, -16.5},
            rotation = {10.81, 0, 198.00}
        },
        d20_pink = {
            guid = "a6a444",
            position = {-19.00, 1.40, -16.5},
            rotation = {10.81, 0, 198.00}
        },
        faqBook = {
            guid = "c73d38",
            position = {-35, 1.15, 0},
            rotation = {0, 90, 0}
        },
	order_rp1 = {
            guid = "667210",
            position = {-57.50, 1.70, 13.50},
            rotation = {0, 90, 0}
        },
	legion_rp1 = {
            guid = "57b675",
            position = {-57.50, 1.70, 18.00},
            rotation = {0, 90, 0}
        },
	primal_rp1 = {
            guid = "1e6aa2",
            position = {-51.50, 1.70, 13.50},
            rotation = {0, 90, 0}
        },
	conclave_rp1 = {
            guid = "ce7da5",
            position = {-51.50, 1.70, 18.00},
            rotation = {0, 90, 0}
        }
    }

    for _, entry in pairs(objectsToSetup) do
        local object = getObjectFromGUID(entry.guid)
        if object then
            local clonedObject = object.clone({
                position = entry.position
            })
            clonedObject.setLock(false)
            clonedObject.setRotation(entry.rotation)
            table.insert(clonedObjects, clonedObject)
        else
            print("Object with GUID " .. entry.guid .. " not found.")
        end
    end
end


function setupAllegiance()
    
    currentRound = 1 -- initialize current round value
    clonedObjects = {}
    dialogBoxVersion = "allegiance"
    UI.show("loading")
    updateLoadingBar(1, 100, 1)
    UI.setAttribute("mainMenu", "active", "false")
    main_menu_status = "false"
    setupBasic4()
    UI.setAttribute("tooltipWindow", "active", "true")
    UI.setAttribute("tooltipText", "text", "Welcome to Allegiance! In this game mode, 4 players will fight in a 2v2-style match. \n \n The total amount of Mastery needed to win is 50. If a team would participate in bidding, all players from the team need to bid. \n \n For more details, check the Rulebook!")
    createDeploymentButtonsMultiplayer()
Wait.time(function()
        hideTooltip()
        UI.setAttribute("roundTrackerPanel", "active", "true")
        UI.setAttribute("playAgainPanel", "active", "true")
        --UI.setAttribute("deckSpawnerPanel", "active", "true")
	UI.setAttribute("deckNewSpawnerPanel", "active", "true")
    end, 1)

    handsBlue = getObjectFromGUID("0c1644")
	handsBlue.setPosition({15, 5, 28})
    handsRed = getObjectFromGUID("73058e")
	handsRed.setPosition({15, 5, -28})
    handsPink = getObjectFromGUID("715964")
	handsPink.setPosition({-15, 5, -28})
	handsPink.setScale({15,7,6})
    handsWhite = getObjectFromGUID("54181e")
	handsWhite.setPosition({-15, 5, 28})
	handsWhite.setScale({15,7,6})
    upkeepBW = getObjectFromGUID("c475ba")
	upkeepBW.setPosition({0, 2.5, 20})
	upkeepBW.setScale({65, 5, 8}) 	
    upkeepRG = getObjectFromGUID("87675a")
	upkeepRG.setPosition({0, 2.5, -20})
	upkeepRG.setScale({65, 5, 8}) 


    local objectsToSetup = {
        legion_full_box = {
            guid = "6543df",
            position = {55.00, 3.39, -7.50},
            rotation = {0, 90, 0}
        },
        spheres_full_box = {
            guid = "f1e2c7",
            position = {55.00, 3.39, -2.50},
            rotation = {0, 90, 0}
        },
        primal_full_box = {
            guid = "9c8cf0",
            position = {55.00, 3.39, 2.50},
            rotation = {0, 90, 0}
        },
        throne_full_box = {
            guid = "e1281a",
            position = {55.00, 3.39, 7.50},
            rotation = {0, 90, 0}
        },
        sigrith_deck_box = {
            guid = "a68ad4",
            position = {-57.50, 2.62, -13.5},
            rotation = {0, 90, 0}
        },
        auric_deck_box = {
            guid = "5d3247",
            position = {-51.50, 2.62, -13.5},
            rotation = {0, 90, 0}
        },
        thundersteps_deck_box = {
            guid = "16741c",
            position = {-57.50, 2.62, -9},
            rotation = {0, 90, 0}
        },
        ingor_deck_box = {
            guid = "7fc030",
            position = {-51.50, 2.62, -9},
            rotation = {0, 90, 0}
        },
        vorendal_deck_box = {
            guid = "fe4475",
            position = {-57.50, 2.62, -4.5},
            rotation = {0, 90, 0}
        },
        morrida_deck_box = {
            guid = "46ea36",
            position = {-51.50, 2.62, -4.5},
            rotation = {0, 90, 0}
        },
        polinore_deck_box = {
            guid = "57ae15",
            position = {-57.50, 2.62, 0},
            rotation = {0, 90, 0}
        },
        londriel_deck_box = {
            guid = "7b0cef",
            position = {-51.50, 2.62, 0},
            rotation = {0, 90, 0}
        },
        griza_deck_box = {
            guid = "0fe141",
            position = {-51.50, 2.62, 4.5},
            rotation = {0, 90, 0}
        },
        liena_deck_box = {
            guid = "4f1d07",
            position = {-57.50, 2.62, 4.5},
            rotation = {0, 90, 0}
        },
        nartak_deck_box = {
            guid = "c6c7e7",
            position = {-57.50, 2.62, 9},
            rotation = {0, 90, 0}
        },
        jonru_deck_box = {
            guid = "ec27f7",
            position = {-51.50, 2.62, 9},
            rotation = {0, 90, 0}
        },
        d20_blue= {
            guid = "ad829c",
            position = {19.00, 1.40, 16.5},
            rotation = {10.81, 180.00, 198.00}
        },
        d20_red = {
            guid = "c3961f",
            position = {19.00, 1.40, -16.5},
            rotation = {10.81, 0, 198.00}
        },
        d20_pink = {
            guid = "a6a444",
            position = {-19.00, 1.40, -16.5},
            rotation = {10.81, 0, 198.00}
        },
        d20_white = {
            guid = "de51df",
            position = {-19.00, 1.40, 16.5},
            rotation = {10.81, 180, 198.00}
        },
        faqBook = {
            guid = "c73d38",
            position = {-35, 1.15, 0},
            rotation = {0, 90, 0}
        },
	order_rp1 = {
            guid = "667210",
            position = {-57.50, 1.70, 13.50},
            rotation = {0, 90, 0}
        },
	legion_rp1 = {
            guid = "57b675",
            position = {-57.50, 1.70, 18.00},
            rotation = {0, 90, 0}
        },
	primal_rp1 = {
            guid = "1e6aa2",
            position = {-51.50, 1.70, 13.50},
            rotation = {0, 90, 0}
        },
	conclave_rp1 = {
            guid = "ce7da5",
            position = {-51.50, 1.70, 18.00},
            rotation = {0, 90, 0}
        }
    }

    for _, entry in pairs(objectsToSetup) do
        local object = getObjectFromGUID(entry.guid)
        if object then
            local clonedObject = object.clone({
                position = entry.position
            })
            clonedObject.setLock(false)
            clonedObject.setRotation(entry.rotation)
            table.insert(clonedObjects, clonedObject)
        else
            print("Object with GUID " .. entry.guid .. " not found.")
        end
    end
end

function setupDominion()
    
    currentRound = 1 -- initialize current round value
    clonedObjects = {}
    dialogBoxVersion = "allegiance"
    UI.show("loading")
    updateLoadingBar(1, 100, 1)
    UI.setAttribute("mainMenu", "active", "false")
    main_menu_status = "false"
    setupBasic4()
    UI.setAttribute("tooltipWindow", "active", "true")
    UI.setAttribute("tooltipText", "text", "Welcome to Dominion! In this game mode, 3 to 4 players will fight in a Free-for-All brawl. \n \n The total amount of Mastery needed to win is 40. \n \n For more details, check the Rulebook!")
    createDeploymentButtonsMultiplayer()
Wait.time(function()
        hideTooltip()
        UI.setAttribute("roundTrackerPanel", "active", "true")
        UI.setAttribute("playAgainPanel", "active", "true")
        --UI.setAttribute("deckSpawnerPanel", "active", "true")
	UI.setAttribute("deckNewSpawnerPanel", "active", "true")
    end, 1)
    handsBlue = getObjectFromGUID("0c1644")
        handsBlue.setPosition({15, 5, 28})
    handsRed = getObjectFromGUID("73058e")
        handsRed.setPosition({15, 5, -28})
    handsPink = getObjectFromGUID("715964")
        handsPink.setPosition({-15, 5, -28})
        handsPink.setScale({15,7,6})
    handsWhite = getObjectFromGUID("54181e")
        handsWhite.setPosition({-15, 5, 28})
        handsWhite.setScale({15,7,6})
    upkeepBW = getObjectFromGUID("c475ba")
        upkeepBW.setPosition({0, 2.5, 20})
        upkeepBW.setScale({65, 5, 8})        
    upkeepRG = getObjectFromGUID("87675a")
        upkeepRG.setPosition({0, 2.5, -20})
        upkeepRG.setScale({65, 5, 8})
    local objectsToSetup = {
        legion_full_box = {
            guid = "6543df",
            position = {55.00, 3.39, -7.50},
            rotation = {0, 90, 0}
        },
        spheres_full_box = {
            guid = "f1e2c7",
            position = {55.00, 3.39, -2.50},
            rotation = {0, 90, 0}
        },
        primal_full_box = {
            guid = "9c8cf0",
            position = {55.00, 3.39, 2.50},
            rotation = {0, 90, 0}
        },
        throne_full_box = {
            guid = "e1281a",
            position = {55.00, 3.39, 7.50},
            rotation = {0, 90, 0}
        },
        sigrith_deck_box = {
            guid = "a68ad4",
            position = {-57.50, 2.62, -13.5},
            rotation = {0, 90, 0}
        },
        auric_deck_box = {
            guid = "5d3247",
            position = {-51.50, 2.62, -13.5},
            rotation = {0, 90, 0}
        },
        thundersteps_deck_box = {
            guid = "16741c",
            position = {-57.50, 2.62, -9},
            rotation = {0, 90, 0}
        },
        ingor_deck_box = {
            guid = "7fc030",
            position = {-51.50, 2.62, -9},
            rotation = {0, 90, 0}
        },
        vorendal_deck_box = {
            guid = "fe4475",
            position = {-57.50, 2.62, -4.5},
            rotation = {0, 90, 0}
        },
        morrida_deck_box = {
            guid = "46ea36",
            position = {-51.50, 2.62, -4.5},
            rotation = {0, 90, 0}
        },
        polinore_deck_box = {
            guid = "57ae15",
            position = {-57.50, 2.62, 0},
            rotation = {0, 90, 0}
        },
        londriel_deck_box = {
            guid = "7b0cef",
            position = {-51.50, 2.62, 0},
            rotation = {0, 90, 0}
        },
        griza_deck_box = {
            guid = "0fe141",
            position = {-51.50, 2.62, 4.5},
            rotation = {0, 90, 0}
        },
        liena_deck_box = {
            guid = "4f1d07",
            position = {-57.50, 2.62, 4.5},
            rotation = {0, 90, 0}
        },
        nartak_deck_box = {
            guid = "c6c7e7",
            position = {-57.50, 2.62, 9},
            rotation = {0, 90, 0}
        },
        jonru_deck_box = {
            guid = "ec27f7",
            position = {-51.50, 2.62, 9},
            rotation = {0, 90, 0}
        },
        d20_blue= {
            guid = "ad829c",
            position = {19.00, 1.40, 16.5},
            rotation = {10.81, 180.00, 198.00}
        },
        d20_red = {
            guid = "c3961f",
            position = {19.00, 1.40, -16.5},
            rotation = {10.81, 0, 198.00}
        },
        d20_pink = {
            guid = "a6a444",
            position = {-19.00, 1.40, -16.5},
            rotation = {10.81, 0, 198.00}
        },
        d20_white = {
            guid = "de51df",
            position = {-19.00, 1.40, 16.5},
            rotation = {10.81, 180, 198.00}
        },
        faqBook = {
            guid = "c73d38",
            position = {-35, 1.15, 0},
            rotation = {0, 90, 0}
        },
	order_rp1 = {
            guid = "667210",
            position = {-57.50, 1.70, 13.50},
            rotation = {0, 90, 0}
        },
	legion_rp1 = {
            guid = "57b675",
            position = {-57.50, 1.70, 18.00},
            rotation = {0, 90, 0}
        },
	primal_rp1 = {
            guid = "1e6aa2",
            position = {-51.50, 1.70, 13.50},
            rotation = {0, 90, 0}
        },
	conclave_rp1 = {
            guid = "ce7da5",
            position = {-51.50, 1.70, 18.00},
            rotation = {0, 90, 0}
        }
    }
    for _, entry in pairs(objectsToSetup) do
        local object = getObjectFromGUID(entry.guid)
        if object then
            local clonedObject = object.clone({
                position = entry.position
            })
            clonedObject.setLock(false)
            clonedObject.setRotation(entry.rotation)
            table.insert(clonedObjects, clonedObject)
        else
            print("Object with GUID " .. entry.guid .. " not found.")
        end
    end
end


-- Tutorial Features
function moveCameraAll(yaw_value, distance_value)
    local allPlayers = Player.getPlayers()
    for i, player in ipairs(allPlayers) do
        player.lookAt({
            position = camera_position,
            pitch = 50,
            yaw = yaw_value,
            distance = distance_value
        })
    end
end

function moveCamera(player_color, camera_position, pitch_value, yaw_value, distance_value)
    Player[player_color].lookAt({
        position = camera_position,
        pitch = pitch_value,
        yaw = yaw_value,
        distance = distance_value
    })
end

function resetPlayerCamera()
    moveCamera("Red", {0, 0, 0}, 55, 0, 55)
    moveCamera("Blue", {0, 0, 0}, 55, 180, 55)
end

function routineColorChange(from_color, to_color, objects)
    local steps = 30
    local step_time = 0.03
    local color_steps = {}

    if highlight_effect == false then
        toggleHighlight()
    end

    -- Create the gradient of color transitions
    for x = 1, steps do
        table.insert(color_steps, from_color:lerp(to_color, (1 / steps) * x))
    end
    for x = 1, steps do
        table.insert(color_steps, to_color:lerp(from_color, (1 / steps) * x))
    end

    -- Function to apply colors sequentially in a loop
    local function applyColorsSequentially(index)
        if highlight_effect == true then
            if index > #color_steps then
                -- Restart the sequence
                applyColorsSequentially(1)
                return
            end
            local color = color_steps[index]
            for _, object in ipairs(objects) do
                object.highlightOn(color)
            end
            Wait.time(function()
                applyColorsSequentially(index + 1)
            end, step_time)
        else
            for _, object in ipairs(objects) do
                object.highlightOff()
            end
        end
    end

    -- Start the color cycling
    applyColorsSequentially(1)
end

function toggleHighlight()
    if highlight_effect == true then
        highlight_effect = false
    else
        highlight_effect = true
    end
end

-- Miniature Features (Save/Load State)

function onObjectEnterZone(zone, object)
    -- print("Object " .. object.guid .. " entered zone " .. zone.guid)
    local customObjectData = object.getCustomObject()
    if zone.guid == "fa3e78" and customObjectData.mesh then
        object.addContextMenuItem("Save State", saveMiniState, false)
    end
end

function onObjectLeaveZone(zone, object)
    -- print("Object " .. object.guid .. " entered zone " .. zone.guid)
    if zone.guid == "fa3e78" then
        savedStates[object.guid] = ""
        object.clearContextMenu()
    end
end

function saveMiniState(player_color, position, object)
    savedStates[object.guid] = position
    --print("Saved position for object: " .. object.guid)
    object.addContextMenuItem("Load State", loadMiniState, false)
end

function loadMiniState(player_color, position, object)
    local position = savedStates[object.guid]
    if position then
        --print("Loaded position for object: " .. object.guid .. " - " .. tostring(position))
        object.setPosition(position)
        object.clearContextMenu()
        object.addContextMenuItem("Save State", saveMiniState, false)
    else
        print("No saved position found for object: " .. object.guid)
    end
end

function displayTextGradually(text, elementId, delay)
    local currentText = ""
    local index = 1
    text_updated = false
    -- Define a function to add one letter at a time
    local function updateText()
        if index <= #text then
            currentText = currentText .. text:sub(index, index) -- Add the next letter
            UI.setAttribute(elementId, "Text", currentText)
            index = index + 1
            Wait.time(updateText, delay) -- Schedule the next letter
        else
            text_updated = true
        end
    end

    -- Start the loop
    updateText()
end

-- Example usage

-- UI Functions
function skipDialogBox()
    dialogBox = dialogBox + 5
    nextDialogBox()
end

function nextDialogBox()
-- intro tutorial
    if dialogBoxVersion == 'intro' then
        if dialogBox == 0 then
            camera_position = simpleRulebook.getPosition()
            Wait.frames(function()
                moveCameraAll(270, 15)
            end, 40)
            UI.setAttribute("nextButton", "active", "false")
            Wait.frames(function()
                displayTextGradually(
                    "Here's a simplified rulebook for both players. Feel free to take a look at it now or later when needed.",
                    "intro", 0.02)
                UI.setAttribute("tooltipWindow", "active", "true")
                UI.setAttribute("tooltipText", "text",
                    "You can hold 'Alt' while your mouse is over it to take a closer look at it, and you can turn the pages by scrolling up or down.")

                Wait.condition(function()
                    UI.setAttribute("nextButton", "active", "true")
                end, function()
                    return text_updated
                end)
            end, 30)

            routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1), {simpleRulebook})
        elseif dialogBox == 1 then
            UI.setAttribute("nextButton", "active", "false")
            UI.setAttribute("tooltipWindow", "active", "false")
            toggleHighlight()
            resetPlayerCamera()
            Wait.time(function()
                displayTextGradually("To your right you'll find your deck, Seeker zone, and your pool of miniatures.",
                    "intro", 0.02)
            end, 1)
            Wait.time(function()
                moveCamera("Red", {17.00, 1.00, -16.50}, 60, 0, 20)
            end, 3)
            Wait.time(function()
                moveCamera("Blue", {-17.00, 0.95, 16.50}, 60, 180, 20)
            end, 3)
            Wait.time(function()
                nextDialogBox()
            end, 5)
        elseif dialogBox == 2 then
            default_position_sigrith = mini_sigrith.getPosition()
            default_rotation_sigrith = mini_sigrith.getRotation()
            default_position_thundersteps = mini_thundersteps.getPosition()
            default_rotation_thundersteps = mini_thundersteps.getRotation()

            Wait.time(function()
                displayTextGradually("Each miniature has its own health bar to help you track that unit's health.",
                    "intro", 0.02)
            end, 1)
            Wait.time(function()
                routineColorChange(Color(0.3, 0.3, 0, 1), Color(1, 1, 0, 1), {mini_thundersteps, mini_sigrith})
                Wait.time(function()
                    mini_thundersteps.setPositionSmooth({16.50, 1.03, -21.00}, false, false)
                    mini_sigrith.setPositionSmooth({-16.50, 1.03, 21.00}, false, false)
                    displayTextGradually(
                        "Here's your Seeker's miniature. Try to reduce its health down to 15 before we continue.",
                        "intro", 0.02)
                    UI.setAttribute("tooltipWindow", "active", "true")
                    UI.setAttribute("tooltipText", "text",
                        "<b>Health Bar</b>\n - Left-click to decrease it.\n - Right-click to increase.")
                    Wait.condition(function()
                        Wait.time(function()
                            nextDialogBox()
                        end, 1)
                    end, function()
                        throne_health = mini_sigrith.getVar("sigrith_tutorial_health")
                        primal_health = mini_thundersteps.getVar("thundersteps_tutorial_health")
                        if (primal_health == 15 or not Player["Red"].seated) and (throne_health == 15 or not Player["Blue"].seated) then
                            return true
                        else
                            return false
                        end
                    end)
                end, 1)
            end, 5)

        elseif dialogBox == 3 then
            Wait.time(function()
                displayTextGradually(
                    "To the right of the health bar there's a range icon to track a miniature's distance from other targets.",
                    "intro", 0.02)
            end, 1)
            Wait.time(function()
                Wait.time(function()
                    displayTextGradually("Try to set your Seeker's range to 3 before we move on.", "intro", 0.02)
                    UI.setAttribute("tooltipText", "text",
                        "Left-click the range icon to increase it by 1.\nRight-click it to decrease it by 1.")
                    Wait.condition(function()
                        Wait.time(function()
                            nextDialogBox()
                        end, 1)
                    end, function()
                        primal_range = mini_thundersteps.getVar("thundersteps_tutorial_aura")
                        throne_range = mini_sigrith.getVar("sigrith_tutorial_aura")
                        if (primal_range == 3 or not Player["Red"].seated) and (throne_range == 3 or not Player["Blue"].seated) then
                            return true
                        else
                            return false
                        end
                    end)
                end, 1)
            end, 6)
        elseif dialogBox == 4 then
            toggleHighlight()
            Wait.time(function()
                displayTextGradually(
                    "Awesome. Now let's put that away and let's take a look at this. Use this to track your Echo and Mastery.",
                    "intro", 0.02)

                -- reset life and aura values from seekers
                local sigrithTargetHealth = 18
                local thunderstepsTargetHealth = 20
                local sigrithCurrentHealth = mini_sigrith.getVar("sigrith_tutorial_health")
                local sigrithHealthDifference = sigrithTargetHealth - sigrithCurrentHealth

                if sigrithHealthDifference > 0 then
                    for _ = 1, sigrithHealthDifference do
                        mini_sigrith.call("ModifyHealth", {
                            amount = 1
                        })
                    end
                elseif sigrithHealthDifference < 0 then
                    for _ = 1, math.abs(sigrithHealthDifference) do
                        mini_sigrith.call("ModifyHealth", {
                            amount = -1
                        })
                    end
                end
                -- Reset Thundersteps health
                local thunderstepsCurrentHealth = mini_thundersteps.getVar("thundersteps_tutorial_health")
                local thunderstepsHealthDifference = thunderstepsTargetHealth - thunderstepsCurrentHealth

                if thunderstepsHealthDifference > 0 then
                    for _ = 1, thunderstepsHealthDifference do
                        mini_thundersteps.call("ModifyHealth", {
                            amount = 1
                        })
                    end
                elseif thunderstepsHealthDifference < 0 then
                    for _ = 1, math.abs(thunderstepsHealthDifference) do
                        mini_thundersteps.call("ModifyHealth", {
                            amount = -1
                        })
                    end
                end
                -- Reset aura
                local sigrithCurrentAura = mini_sigrith.getVar("sigrith_tutorial_aura")
                local sigrithAuraDifference = sigrithCurrentAura
                local thunderstepsCurrentAura = mini_thundersteps.getVar("thundersteps_tutorial_aura")
                local thunderstepsAuraDifference = thunderstepsCurrentAura

                for _ = 1, sigrithCurrentAura do
                    mini_sigrith.call("ModifyAura", {
                        amount = -1
                    })
                end

                for _ = 1, thunderstepsCurrentAura do
                    mini_thundersteps.call("ModifyAura", {
                        amount = -1
                    })
                end

                mini_thundersteps.setPositionSmooth(default_position_thundersteps, false, false)
                mini_sigrith.setPositionSmooth(default_position_sigrith, false, false)
                Wait.frames(function()
                    moveCamera("Red", {8.50, 1.05, -13.50}, 60, 0, 10)
                    moveCamera("Blue", {-8.50, 1.05, 13.50}, 60, 180, 10)
                    routineColorChange(Color(0.3, 0.3, 0, 1), Color(1, 1, 0, 1), {red_tracker})
                    routineColorChange(Color(0.3, 0.3, 0, 1), Color(1, 1, 0, 1), {blue_tracker})
                end, 10)
            end, 1)
            Wait.time(function()
                Wait.time(function()
                    displayTextGradually("Try setting your Echo to its initial value of 25.", "intro", 0.02)
                    UI.setAttribute("tooltipText", "text",
                        "Left-click the number to increase it by 1, and right-click it to decrease it by 1. You must change each number individually.")
                    Wait.condition(function()
                        Wait.time(function()
                            nextDialogBox()
                        end, 1)
                    end, function()
                        blue_tracker_left_echo = blue_tracker.getVar("count_left_echo")
                        blue_tracker_right_echo = blue_tracker.getVar("count_right_echo")
                        red_tracker_left_echo = red_tracker.getVar("count_left_echo")
                        red_tracker_right_echo = red_tracker.getVar("count_right_echo")

                        if ((red_tracker_left_echo == 2 and red_tracker_right_echo == 5) or not Player["Red"].seated) and ((blue_tracker_left_echo == 2 and
                            blue_tracker_right_echo == 5) or not Player["Blue"].seated) then
                            return true
                        else
                            return false
                        end
                    end)
                end, 1)
            end, 6)
        elseif dialogBox == 5 then
            Wait.time(function()
                resetPlayerCamera()
                UI.setAttribute("tooltipWindow", "active", "false")
            end, 1)

            Wait.time(function()
                toggleHighlight()
                astarian_pathways_card = getObjectFromGUID("7dfeb1")
                noxious_fleshgardens_card = getObjectFromGUID("530308")
                displayTextGradually("All set!", "intro", 0.02)
                Wait.time(function()
                    routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1),
                        {astarian_pathways_card, noxious_fleshgardens_card})
                    displayTextGradually(
                        "Each player's terrain card should be placed somewhere accessible to both players.", "intro",
                        0.02)
                    camera_position = {13.50, 0.96, 0.00}
                    moveCameraAll(90, 15)
                end, 2)

                Wait.time(function()
                    camera_position = {-4, 0, 0.00}
                    moveCameraAll(90, 30)
                    displayTextGradually("They dictate the rules for each set of terrain placed on the battlefield.",
                        "intro", 0.02)
                    toggleHighlight()

                    Wait.time(function()
                        routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1),
                            {big_terrain_red, small_terrain_red, big_terrain_blue, small_terrain_blue})
                    end, 1)

                    Wait.time(function()
                        nextDialogBox()
                    end, 4)
                end, 5)
            end, 1)

        elseif dialogBox == 6 then
            toggleHighlight()
            Wait.time(function()
                routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1), {cloned_husk_1, cloned_husk_2})
                moveCamera("Red", {-2.75, 1.05, -4.00}, 40, 0, 15)
                moveCamera("Blue", {2.70, 1.05, 4.73}, 40, 180, 15)
                displayTextGradually(
                    "Husks hold powerful Relics which your nearby units may acquire, granting you 10 Mastery Points.",
                    "intro", 0.02)
                Wait.time(function()

                    mini_sigrith.lock()
                    mini_sigrith.setPositionSmooth({1.18, 1.13, 3.20}, false, false)
                    mini_thundersteps.lock()
                    mini_thundersteps.setPositionSmooth({-1.53, 1.13, -2.23}, false, false)
                    Wait.time(function()
                        default_position_husk_1 = cloned_husk_1.getPosition()
                        default_position_husk_2 = cloned_husk_2.getPosition()
                        cloned_husk_1.setLock(true)
                        cloned_husk_1.setPosition({-40, 1.1, 20})
                        cloned_husk_2.setLock(true)
                        cloned_husk_2.setPosition({40, 1.1, 20})

                        Wait.time(function()
                            toggleHighlight()
                            mini_sigrith.setPositionSmooth(default_position_husk_1, false, false)
                            mini_thundersteps.setPositionSmooth(default_position_husk_2, false, false)
                            displayTextGradually(
                                "If that unit is defeated however, their Relic and its points are both lost, and that unit becomes a Husk itself.",
                                "intro", 0.02)
                            Wait.time(function()
                                mini_sigrith.setRotationSmooth({325.45, 328.63, 18.24}, false, false)
                                mini_thundersteps.setRotationSmooth({324.36, 173.68, 358.35}, false, false)
                                Wait.time(function()
                                    mini_sigrith.setRotation(default_rotation_sigrith)
                                    mini_sigrith.setPosition(default_position_sigrith)
                                    mini_thundersteps.setRotation(default_rotation_thundersteps)
                                    mini_thundersteps.setPosition(default_position_thundersteps)
                                    Wait.time(function()
                                        mini_sigrith.setLock(false)
                                        mini_thundersteps.setLock(false)
                                        cloned_husk_1.setPositionSmooth(default_position_husk_1, false, false)
                                        cloned_husk_2.setPositionSmooth(default_position_husk_2, false, false)
                                        cloned_husk_1.setLock(false)
                                        cloned_husk_2.setLock(false)
                                        Wait.time(function()
                                            resetPlayerCamera()
                                            nextDialogBox()
                                        end, 3)
                                    end, 2)
                                end, 2)
                            end, 2)
                        end, 2)
                    end, 3)
                end, 3)
            end, 1)
        elseif dialogBox == 7 then
            Wait.time(function()
                displayTextGradually(
                    "Defeating enemy units is also another way to gain Mastery, as each gives you Mastery equal to their cost.",
                    "intro", 0.02)
                Wait.condition(function()
                    Wait.time(function()
                        displayTextGradually("For your first game, the first player to reach 25 Mastery wins!", "intro",
                            0.02)
                        Wait.time(function()
                            routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1),
                                {primal_intro_deck, throne_intro_deck})
                            displayTextGradually("Now shuffle your deck then draw your initial hand of 7 cards.",
                                "intro", 0.02)
                            UI.setAttribute("tooltipWindow", "active", "true")
                            UI.setAttribute("tooltipText", "text",
                                "While hovering the mouse over your deck, press 'R' to shuffle it, then '7' to draw seven cards from the top.")

                            Wait.condition(function()
                                Wait.time(function()
                                    nextDialogBox()
                                end, 1)
                            end, function()
                                local count_cards_red = 0
                                local count_cards_blue = 0

                                local cards_red = Player["Red"].getHandObjects()
                                local cards_blue = Player["Blue"].getHandObjects()

                                for _, obj in ipairs(cards_red) do
                                    count_cards_red = count_cards_red + 1
                                end

                                for _, obj in ipairs(cards_blue) do
                                    count_cards_blue = count_cards_blue + 1
                                end

                                if (count_cards_red == 7 or not Player["Red"].seated) and (count_cards_blue == 7 or not Player["Blue"].seated) then
                                    return true
                                else
                                    return false
                                end
                            end)
                        end, 5)
                    end, 4)
                end, function()
                    return text_updated
                end)
            end, 1)
        elseif dialogBox == 8 then
            toggleHighlight()
            UI.setAttribute("nextButton", "active", "false")
            UI.setAttribute("tooltipText", "text", "To place a card facedown from your hand, first hover over it with your mouse then press 'F' to flip it. Now, drag it from your hand to the table.")
            
            Wait.time(function()
                displayTextGradually(
                    "To determine who gets the Initiative token, each player must choose a card from their hand to place facedown on the table.",
                    "intro", 0.02)
                routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1), {initiative_token})
                Wait.condition(function()
                    Wait.time(function()
                        displayTextGradually(
                                "After both cards have been chosen, reveal them. The player who reveals a card with the highest cost gets the Initiative token.",
                                "intro", 0.02)

                        Wait.condition(function()
                            UI.setAttribute("nextButton", "active", "true")
                        end, function()
                            return text_updated
                        end)
                    end, 2)
                end, function()
                    return text_updated
                end)
            end, 1)

        elseif dialogBox == 9 then
            toggleHighlight()
            UI.hide("tooltipWindow")
            UI.setAttribute("nextButton", "active", "false")
            Wait.time(function()

                local targetLeftEcho = 1
                local targetRightEcho = 0

                local redCurrentLeftEcho = red_tracker.getVar("count_left_echo")
                local redCurrentRightEcho = red_tracker.getVar("count_right_echo")

                while redCurrentLeftEcho ~= targetLeftEcho do
                    red_tracker.call("changeValueLeftEcho") -- Simulate Left click (increase)
                    redCurrentLeftEcho = red_tracker.getVar("count_left_echo") -- Re-check after button press
                end

                -- Check and adjust Right Echo value
                while redCurrentRightEcho ~= targetRightEcho do
                    red_tracker.call("changeValueRightEcho") -- Simulate Left click (increase)
                    redCurrentRightEcho = red_tracker.getVar("count_right_echo") -- Re-check after button press
                end

                local blueCurrentLeftEcho = blue_tracker.getVar("count_left_echo")
                local blueCurrentRightEcho = blue_tracker.getVar("count_right_echo")

                while blueCurrentLeftEcho ~= targetLeftEcho do
                    blue_tracker.call("changeValueLeftEcho") -- Simulate Left click (increase)
                    blueCurrentLeftEcho = blue_tracker.getVar("count_left_echo") -- Re-check after button press
                end

                -- Check and adjust Right Echo value
                while blueCurrentRightEcho ~= targetRightEcho do
                    blue_tracker.call("changeValueRightEcho") -- Simulate Left click (increase)
                    blueCurrentRightEcho = blue_tracker.getVar("count_right_echo") -- Re-check after button press
                end

                displayTextGradually(
                    "For this game, your Seeker will start in your deployment zone and you'll start with only 10 Echo. Now it's up to you to decide which allies will join them in battle.",
                    "intro", 0.02)

                    Wait.condition(function()
                        UI.setAttribute("nextButton", "Text", "START")
                        UI.setAttribute("nextButton", "fontStyle", "Bold")
                        UI.setAttribute("nextButton", "active", "true")
                    end, function()
                        return text_updated
                    end)

                Wait.time(function()
                    card_sigrith = getObjectFromGUID("a1769d")
                    card_thundersteps = getObjectFromGUID("4b97bb")
                    card_thundersteps.setPositionSmooth({-10.50, 0.96, -14.00}, false, false)
                    card_sigrith.setPositionSmooth({10.50, 0.96, 14.00}, false, false)
                    mini_thundersteps.setPositionSmooth({-8.50, 1.13, -8.80}, false, false)
                    mini_sigrith.setPositionSmooth({8.50, 1.13, 8.80}, false, false)
                end, 2)
            end, 1)
        elseif dialogBox == 10 then
            UI.hide("instructions")
            UI.setAttribute("roundTrackerPanel", "active", "true")
        elseif dialogBox == 11 then
            UI.setAttribute("nextButton", "active", "false")
            Wait.time(function()
                displayTextGradually("I'll let you carry over from here. Good luck.", "intro", 0.02)
                Wait.condition(function()
                    Wait.time(function()
                        UI.hide("instructions")
                    end, 2)
                end, function()
                    return text_updated
                end)
            end, 1)
        elseif dialogBox == 12 then
        end

        dialogBox = dialogBox + 1
-- precon tutorial
    elseif dialogBoxVersion == 'precon' then
        if dialogBox == 0 then
            UI.setAttribute("skipButton", "active", "false")
            UI.setAttribute("nextButton", "active", "false")
            Wait.time(function() 
                displayTextGradually(
                    "Let's learn about Legacy Cards.",
                    "intro", 0.02)              
                routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1), {blue_legacy, red_legacy}) 
                Wait.condition(function()
                    moveCamera("Blue", blue_legacy.getPosition(), 60, 180, 10)
                    moveCamera("Red", red_legacy.getPosition(), 60, 0, 10)
                    Wait.time(function() 
                        displayTextGradually(
                        "Each Seeker holds a powerful Relic called a Legacy. Remember: Your Legacy effects are on even if your Seeker isn't on the battlefield.",
                        "intro", 0.02)
    
                            Wait.condition(function()
                                UI.setAttribute("nextButton", "active", "true")
                            end,
                            function()
                                return text_updated
                            end)
                    end, 1)
                end,
                function()
                    return text_updated
                end)
            end,1)

        elseif dialogBox == 1 then
            UI.setAttribute("nextButton", "active", "false")
            toggleHighlight()
            Wait.time(function()
                displayTextGradually(
                    "Before the game begins, players alternate placing four pieces of terrain, starting with their largest, then medium, then any two of their small pieces.",
                    "intro", 0.02)
                UI.setAttribute("tooltipWindow", "active", "true")
                UI.setAttribute("tooltipText", "text",
                    "Your Terrain pieces are inside your terrain bag, next to your tracker. You can drag the items from it by quickly holding your mouse's left button and dragging it away from the bag.")               
                routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1), {blue_terrain_bag, red_terrain_bag}) 
                resetPlayerCamera()

                Wait.condition(function()
                    Wait.time(function() 
                        displayTextGradually(
                        "Terrain pieces may not occupy any deployment zone, nor be closer than 3\" from each other.",
                        "intro", 0.02)
    
                        Wait.condition(function() 
                                UI.setAttribute("nextButton", "active", "true")
                            end,
                            function()
                                return text_updated
                            end)
                    end, 2)
                end,
                function()
                    return text_updated
                end)
            end,1)
        elseif dialogBox == 2 then
            UI.setAttribute("nextButton", "active", "false")
            toggleHighlight()
            Wait.time(function()
                displayTextGradually(
                    "Now, starting with the player who played the last terrain piece, you'll alternate placing husks until four have been placed.",
                    "intro", 0.02)
                routineColorChange(Color(1, 1, 0, 1), Color(0.3, 0.3, 0, 1), {cloned_husk[1], cloned_husk[2], cloned_husk[3], cloned_husk[4]}) 
                UI.setAttribute("tooltipWindow", "active", "true")
                UI.setAttribute("tooltipText", "text",
                    "You can place a husk anywhere outside deployment zones and obstacles, but they can't be closer than 10\" from each other.")               

                Wait.condition(function() 
                    UI.setAttribute("nextButton", "active", "true")
                end,
                function()
                    return text_updated
                end)
            end,1)
        elseif dialogBox == 3 then
            for i, obj in ipairs(relic_display) do
                relic_display[i].flip()
            end
            UI.setAttribute("nextButton", "active", "false")
            toggleHighlight()
            Wait.time(function()
                resetPlayerCamera()

                displayTextGradually(
                    "Now it's time to draw your starting hand then bid for initiative.",
                    "intro", 0.02)
        
                    Wait.condition(function() 
                        UI.setAttribute("nextButton", "active", "true")
                    end,
                    function()
                        return text_updated
                    end)
                UI.setAttribute("tooltipWindow", "active", "true")
                UI.setAttribute("tooltipText", "text", "Cards used on the bid are banished. You can put them sideways next to your discard pile.")               

            end,1)
        elseif dialogBox == 4 then
            UI.setAttribute("nextButton", "active", "false")
            Wait.time(function()
                displayTextGradually(
                    "The player who wins the bid decides whether to gain initiative or choose their deployment zone. The other player gets the remaining option.",
                    "intro", 0.02)

                    Wait.condition(function() 
                        UI.setAttribute("nextButton", "text", "Start")
                        UI.setAttribute("nextButton", "active", "true")
                    end,
                    function()
                        return text_updated
                    end)
                UI.setAttribute("tooltipWindow", "active", "true")
                UI.setAttribute("tooltipText", "text", "The other player's deployment zone is automatically assigned as the diagonally opposite corner of the battlefield.")               

            end,1)
        elseif dialogBox == 5 then
            createDeploymentButtons()
            UI.setAttribute("nextButton", "active", "false")
            UI.hide("instructions")
            UI.setAttribute("tooltipText", "text", "You may right click miniatures on the battlefield and click 'Save State' to save their current position. You may then later right click it again and select 'Save State' to save its new position or 'Load State' to move it back to the previously saved position, resetting it.")               
            UI.show("roundTrackerPanel")
            UI.show("playAgainPanel")
        end

        dialogBox = dialogBox +1

-- veteran tutorial
    elseif dialogBoxVersion == 'veteran' then
        --print('veteran')
    end
end

function learnRules()
    local tutorial_video = getObjectFromGUID("010ee5")
    camera_position = tutorial_video.getPosition()
    moveCameraAll(270)
end

function learnTTS()
    local tutorial_video = getObjectFromGUID("693397")
    camera_position = tutorial_video.getPosition()
    moveCameraAll(270)
end

function hideSplash()
    UI.hide("splash")
end

function closeMainMenuMenu()
    UI.setAttribute("mainMenu", "active", "false")
end

function hideTooltip()
    if UI.getAttribute("hideTooltip", "text") == "-" then
        UI.setAttribute("hideTooltip", "text", "+")
        UI.setAttribute("tooltipWindow", "height", "30")
        UI.setAttribute("tooltipWindow", "width", "180")
        UI.hide("tooltipTextScroll")
    elseif UI.getAttribute("hideTooltip", "text") == "+" then
        UI.setAttribute("tooltipWindow", "height", "180")
        UI.setAttribute("tooltipWindow", "width", "400")
        UI.setAttribute("hideTooltip", "text", "-")
        UI.show("tooltipTextScroll")
    end
end