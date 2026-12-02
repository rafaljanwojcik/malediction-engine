player = "Blue"
-- API Info
apiUrl = "https://op-api.carde.io/api/v1/decks/"
apiUrlEnd = "?formatResponse=tts&lookup=hash"

-- Default Settings
scriptName = "[1E87FF][CARDE.IO][-] [i]"

-- Temp Settings
storedID = ""
storedStarter = -1
storedDecks = {}
dropdownShown = false
importedAssetsBlue = {}
whichDeck = 0

debug = false

skip_deck = false

--[[----------------------------------------------------------------------------

    API Handling
    Gets information from the API and spawns 2 decks with that information

------------------------------------------------------------------------------]]


-- Function that takes a given code and spawns both the decks, then announces it to the given player
function spawnDecks(code, pColor)
    whichDeck = 0
    if pColor == nil then pColor = "White" end

    if skip_deck == false then
        if code == "" or code == nil then
            broadcastToColor(scriptName.."No deck has been selected.[/i]", pColor)
            return false
        end
        -- Makes sure that the code is formatted correctly
        code = apiUrl .. code .. apiUrlEnd
    else
        code = "https://op-api.carde.io/api/v1/decks/5597f0c74b6a484c1074380f7e6bc5d5e778463ae55ef8bea8a4ea2daed02992459e7420fafd1882ca370ebbe9a09517?formatResponse=tts&lookup=hash"
    end

    if importedAssetsBlue == nil then
        print("no assets imported yet")
    else
       for _, asset in ipairs(importedAssetsBlue) do
            if asset ~= nil then
                asset.destruct()
            else end
       end 
       importedAssetsBlue = {}
    end


    minisPool = getObjectFromGUID("9cd3b2").clone({
        position = {50,2,25}
    })
    -- Makes the GET request
    WebRequest.get(code, function(request)
        -- Waits for download to be done
        if not webReqError(request) then Wait.condition(function()
            local apiInfo = JSON.decode(request.text).data
            --local pos1 = self.positionToWorld({x= 0,    y= 0.75, z=-0.092})
            --local pos2 = self.positionToWorld({x=-1.83, y= 0.75, z=-0.092})
            local pos = vector(-0.126, 0.75, 0)

	    if Global.getVar("dialogBoxVersion") == "allegiance" then
 		spawn_positions = {
                --deck
                {30, 1.12, 16.5},
                --seeker
                {22.00, 0.96, 13.50},
                --legacy
                {26.00, 0.96, 13.50},
                --terrain
                {17, 0.96, 2.00},
                --sideboard
                {32.5, 1.01, 16.5}
            }
	    else
            spawn_positions = {
                --deck
                {-17, 1.05, 13.00},
                --seeker
                {-23.00, 0.96, 13.00},
                --legacy
                {-20.00, 0.96, 13.00},
                --terrain
                {17, 0.96, 2.00},
                --sideboard
                {-17, 0.77, 17.00}
            }
	    end

            local miniList = {}
            local xOffset = 4.75

            -- Spawns the decks
            local wait = 0
            pos.x = pos.x + xOffset

            for i, deckList in pairs(apiInfo.decks) do
                pos.x = pos.x - xOffset
                pos.y = pos.y + 1
    
                local spawnPos = spawn_positions[i]
     
                wait = generateDeck(deckList, spawnPos, wait, miniList)
                Wait.frames(function()
                    if i == 1 then
                        renameDeck(spawnPos, "Main Deck")
                    elseif i == 2 or i == 3 or i == 4 then
                        findCards(spawnPos) 
                    elseif i == 5 then
                        renameDeck(spawnPos, "Side Deck")
                    end

                end, 20 + wait*5)
            end
            for _, card in ipairs(miniList) do
                --print("minilist" .. card)
            end

            mini_xOffset = 0
            mini_zOffset = 0
            miniQuantity = 0
            local totalMinis = #miniList  -- Track the number of miniatures processed
            local minisProcessed = 0  -- Track how many minis have been processed
            print(totalMinis)
            for _, mini_name in ipairs(miniList) do

                if miniQuantity == 5 then
                    mini_zOffset = 2.5
                    mini_xOffset = 0
                elseif miniQuantity == 10 then
                    mini_zOffset = 5
                    mini_xOffset = 0
                elseif miniQuantity == 15 then
                    mini_zOffset = 7.5
                    mini_xOffset = 0
                end
		
		if Global.getVar("dialogBoxVersion") == "allegiance" then
			minisPosition={(45 + mini_xOffset),3,14 + mini_zOffset}
		else
			minisPosition={(-20 + mini_xOffset),3,17 + mini_zOffset}
		end

                for _, mini_obj in ipairs(minisPool.getObjects()) do
                    local cleanedName1 = mini_name:gsub("%s*[%d%s]*$", "")
                    local cleanedName2 = mini_obj.name:gsub("%s*[%d%s]*$", "")
                    if cleanedName1 == cleanedName2 then
                        --print(cleanedName1)
                        --print(cleanedName2)
                        current_mini = minisPool.takeObject({
                            index = mini_obj.index,
                             position = minisPosition
                        })
                        table.insert(importedAssetsBlue, current_mini)
                        mini_xOffset = mini_xOffset - 2.5
                        miniQuantity = miniQuantity + 1
                        minisProcessed = minisProcessed + 1
                        break 
                    end 
                end
                print(minisProcessed)
                -- Check if all minis are processed
                if minisProcessed == totalMinis then
                    -- Once all minis are processed, delete the pool
                    minisPool.destruct()
                end
            
            end

            self.setPosition({-190,1.69,4})
            Player["Blue"].lookAt({
                position = {14,3,9},
                pitch = 55,
                yaw = 180,
                distance = 35
            })

            -- Waits for decks to be spawned, then renames them and announces
            Wait.frames(function()
                broadcastToColor(scriptName.."Deck generation complete.[/i]", pColor)
                --getObjectFromGUID("827dd4")
            end, 20 + wait*5)
        end,
        -- Wait condition
        function()
            return request.download_progress == 1
        end) end
    end)
end

function webReqError(request)
    if request.is_error or (request.response_code >= 400 and request.response_code < 600) then
        log(request.error)
        printToAll(scriptName.."Error retrieving cards from API. ("..request.response_code..")[/i]", "Red")
        return true
    else
        return false
    end
end

-- Generates a given deck at a given position, returns amount of time necessary to wait
function generateDeck(deckJSON, pos, wait, miniList)
    whichDeck = whichDeck + 1
    if wait == nil then wait = 0 end
    local rot = {0,0,180}

    for _, card in pairs(deckJSON) do
        local name = card.name
        local imgUrl = card.imageUrl
        local backUrl = "https://storage.googleapis.com/cardeio-images/malediction/cards/BACK.png"
        if card.cardType[1] == "67781c20520ad5a766f92f0e" then
            --print("spell spawned")
        elseif card.cardType[1] == "67781c20520ad5a766f92f0c" then
            ---print("unit spawned")
            table.insert(miniList, name)
            if whichDeck == 2 then
                rot = {0,0,0}
            end
        elseif card.cardType[1] == "67781c20520ad5a766f92f0f" then
            --print("equipment spawned")
        elseif card.cardType[1] == "67781c20520ad5a766f92f0d" then
            --print("legacy spawned")
            rot = {0,0,0}
        elseif card.cardType[1] == "67781c20520ad5a766f92f10" then
            --print("terrain spawned")
            rot = {0,0,0}
            
	    if Global.getVar("dialogBoxVersion") == "allegiance" then
			terrainPosition={31.25, 0.77, 13}
            else
			terrainPosition={-11.00, 0.77, 19.50}
	    end

		
            for _, obj in ipairs(getObjects()) do
                if obj.type == "Bag" and obj.hasAnyTag() == false then
                    if obj.getName() == name then
                        clonedObject = obj.clone({
                            position = terrainPosition,
                        })
                        clonedObject.unlock()
                        clonedObject.addTag("Blue Terrain")
                        table.insert(importedAssetsBlue, clonedObject)
                        break
                    end
                end
            end
            
            backUrl = card.imageUrl
        end
        Wait.frames(function() spawnObject({
            type     = "Card",
            position = pos,
            rotation = rot,
            sound    = false,
            callback_function = function(obj)
                obj.setName(name)
                obj.setCustomObject({
                    face = imgUrl,
                    back = backUrl
                })
            end
        }) end, 5*wait)

        wait = wait + 1
    end

    return wait
end

-- Finds and renames a deck in a given position
function renameDeck(pos, name)
    for _, castInfo in pairs(Physics.cast({
        origin       = pos,
        direction    = {0, -1, 0},
        type         = 2,
        size         = {1, 1, 1},
        max_distance = 1,
        debug        = debug
    })) do
        local obj = castInfo.hit_object
        if obj.type == "Deck" then
            obj.setName(name)
            table.insert(importedAssetsBlue, obj)
        end
    end
end

function findCards(pos)
    for _, castInfo in pairs(Physics.cast({
        origin       = pos,
        direction    = {0, -1, 0},
        type         = 2,
        size         = {1, 1, 1},
        max_distance = 1
    })) do
        local obj = castInfo.hit_object
        if obj.type == "Card" then
            table.insert(importedAssetsBlue, obj)
        end
    end
end

--[[----------------------------------------------------------------------------

    Button Handling
    Determines what each UI button does

------------------------------------------------------------------------------]]

-- Handles the various UI elements
function handleUI(pColor, input, id)
    -- Saves the given URL
    if id == "URL" then
        storedID = input
    end

    -- Spawns decks based off which button was clicked
    if id:sub(1,6) == "Import" then
        spawnDecks(storedID, pColor.color)
    end
end


--[[----------------------------------------------------------------------------

    Helper Functions

------------------------------------------------------------------------------]]

-- Returns true if a given table contains the given value
function tableContains(tbl, val)
    for _, v in pairs(tbl) do
        if v == val then
            return true
        end
    end
    return false
end