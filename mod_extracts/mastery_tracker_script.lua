owner = "Red"

printValues = true

min_value = 0
max_value = 9
button_background_color = Color(0, 0, 0, 0)
button_font_color_echo = {1, 0.2, 0.2, 255}
button_font_color_mastery = {1, 1, 1, 255}
left_echo_horizontal_position = -2.02
right_echo_horizontal_position = -1.58
left_mastery_horizontal_position = 1.58
right_mastery_horizontal_position = 2.02

waitingToPrint = false

function onLoad(saved_data)
    -- Load saved count value if save data is found
    if saved_data ~= "" then
        local loaded_data = JSON.decode(saved_data)
        count_left_echo = math.max(math.min(loaded_data.saved_count_left_echo or min_value, max_value), min_value)
        count_right_echo = math.max(math.min(loaded_data.saved_count_right_echo or min_value, max_value), min_value)
        count_left_mastery = math.max(math.min(loaded_data.saved_count_left_mastery or min_value, max_value), min_value)
        count_right_mastery = math.max(math.min(loaded_data.saved_count_right_mastery or min_value, max_value), min_value)
    else
        count_left_echo = min_value
        count_right_echo = min_value
        count_left_mastery = min_value
        count_right_mastery = min_value
    end

    generateButtonParams()
    createButtons()

end

function onSave()
    local data_to_save = {
        saved_count_left_echo = count_left_echo,
        saved_count_right_echo = count_right_echo,
        saved_count_left_mastery = count_left_mastery,
        saved_count_right_mastery = count_right_mastery
    }
    return JSON.encode(data_to_save)
end

function changeValueLeftEcho(obj, color, alt_click)

    if alt_click then
        decreaseLeftEcho(obj, color)
    else
        increaseLeftEcho(obj, color)
    end

    left_echo_params.label = tostring(count_left_echo)
    self.editButton(left_echo_params)
    
    if waitingToPrint then
            
    else
        waitingToPrint = true
        Wait.time(function() printEchoValue(object, color) end, 5)
    end

end

function changeValueRightEcho(obj, color, alt_click)

    if alt_click then
        decreaseRightEcho(obj, color)
    else
        increaseRightEcho(obj, color)
    end

    right_echo_params.label = tostring(count_right_echo)
    self.editButton(right_echo_params)

    left_echo_params.label = tostring(count_left_echo)
    self.editButton(left_echo_params)

    if waitingToPrint then
            
    else
        waitingToPrint = true
        Wait.time(function() printEchoValue(object, color) end, 5)
    end

end

function changeValueLeftMastery(obj, color, alt_click)
    if alt_click then
        if count_left_mastery == min_value then
            count_left_mastery = max_value
        else
            count_left_mastery = count_left_mastery - 1
        end
    else
        if count_left_mastery == max_value then
            count_left_mastery = min_value
        else
            count_left_mastery = count_left_mastery + 1
        end
    end

    left_mastery_params.label = tostring(count_left_mastery)
    self.editButton(left_mastery_params)

    if waitingToPrint then
            
    else
        waitingToPrint = true
        Wait.time(function() printMasteryValue(object, color) end, 5)
    end

end

function changeValueRightMastery(obj, color, alt_click)
    if alt_click then
        if count_right_mastery == min_value then
            count_right_mastery = max_value
            decreaseLeftMastery(obj, color)
        else
            count_right_mastery = count_right_mastery - 1
        end
    else
        if count_right_mastery == max_value then
            count_right_mastery = min_value
            increaseLeftMastery(obj, color)
        else
            count_right_mastery = count_right_mastery + 1
        end
    end

    left_mastery_params.label = tostring(count_left_mastery)
    self.editButton(left_mastery_params)

    right_mastery_params.label = tostring(count_right_mastery)
    self.editButton(right_mastery_params)

    if waitingToPrint then
            
    else
        waitingToPrint = true
        Wait.time(function() printMasteryValue(object, color) end, 5)
    end

end

function createButtons()
    left_echo_params.label = tostring(count_left_echo)
    right_echo_params.label = tostring(count_right_echo)
    left_mastery_params.label = tostring(count_left_mastery)
    right_mastery_params.label = tostring(count_right_mastery)

    self.createButton(left_echo_params)
    self.createButton(right_echo_params)
    self.createButton(left_mastery_params)
    self.createButton(right_mastery_params)
end

function generateButtonParams()
    left_echo_params = {
        index = 0, click_function = 'changeValueLeftEcho', function_owner = self, label = '',
        position = {left_echo_horizontal_position, 0.1, -0.1},
        width = 200, height = 200,
        color = button_background_color, hover_color = {0.1, 0.1, 0.1, 0.9}, font_color = button_font_color_echo,
        font_size = 160, tooltip = "Left-click (increase)\nRight-click (decrease)"
    }

    right_echo_params = {
        index = 1, click_function = 'changeValueRightEcho', function_owner = self, label = '',
        position = {right_echo_horizontal_position, 0.1, -0.1},
        width = 200, height = 200,
        color = button_background_color, hover_color = {0.1, 0.1, 0.1, 0.9}, font_color = button_font_color_echo,
        font_size = 160, tooltip = "Left-click (increase)\nRight-click (decrease)"
    }

    left_mastery_params = {
        index = 2, click_function = 'changeValueLeftMastery', function_owner = self, label = '',
        position = {left_mastery_horizontal_position, 0.1, -0.1},
        width = 200, height = 200,
        color = button_background_color, hover_color = {0.1, 0.1, 0.1, 0.9}, font_color = button_font_color_mastery,
        font_size = 160, tooltip = "Left-click (increase)\nRight-click (decrease)"
    }

    right_mastery_params = {
        index = 3, click_function = 'changeValueRightMastery', function_owner = self, label = '',
        position = {right_mastery_horizontal_position, 0.1, -0.1},
        width = 200, height = 200,
        color = button_background_color, hover_color = {0.1, 0.1, 0.1, 0.9}, font_color = button_font_color_mastery,
        font_size = 160, tooltip = "Left-click (increase)\nRight-click (decrease)"
    }
end

function decreaseLeftEcho(object, color)
    if count_left_echo == min_value then
            count_left_echo = max_value
        else
            count_left_echo = count_left_echo - 1
        end
end

function increaseLeftEcho(object, color)
    if count_left_echo == max_value then
            count_left_echo = min_value
        else
            count_left_echo = count_left_echo + 1
        end
end

function decreaseRightEcho(object, color)
    if count_right_echo == min_value then
            count_right_echo = max_value
            decreaseLeftEcho(object, color)
        else
            count_right_echo = count_right_echo - 1
        end
end

function increaseRightEcho(object, color)
    if count_right_echo == max_value then
            count_right_echo = min_value
            increaseLeftEcho(object, color)
        else
            count_right_echo = count_right_echo + 1
        end
end

function decreaseLeftMastery(object, color)
    if count_left_mastery == min_value then
            count_left_mastery = max_value
        else
            count_left_mastery = count_left_mastery - 1
        end
end

function increaseLeftMastery(object, color)
    if count_left_mastery == max_value then
            count_left_mastery = min_value
        else
            count_left_mastery = count_left_mastery + 1
        end
end

function printEchoValue(object, color)
    if color ~= nil then
        printToAll(color .. " has " ..count_left_echo .. "" .. count_right_echo .. " echo left.")
        waitingToPrint = false
    end
end

function printMasteryValue(object, color)
    if color ~= nil then
        printToAll(color .. " has " ..count_left_mastery .. "" .. count_right_mastery .. " mastery.")
        waitingToPrint = false
    end
end
