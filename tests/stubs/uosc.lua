local mp = require('mp')
local msg = require('mp.msg')
local utils = require('mp.utils')

local stage = 0
local finished = false

local function fail(reason)
    msg.error('UOSC_UI_SMOKE_FAIL: ' .. tostring(reason))
    mp.commandv('quit', '2')
end

local function expect(condition, reason)
    if not condition then
        fail(reason)
        return false
    end
    return true
end

mp.register_script_message('set-button', function() end)
mp.register_script_message('open-menu', function(json)
    local menu = utils.parse_json(json or '')
    if not expect(type(menu) == 'table' and type(menu.items) == 'table', 'invalid menu JSON') then return end

    stage = stage + 1
    if stage == 1 then
        if not expect(menu.type == 'videotogether-main', 'expected main uosc menu') then return end
        if not expect(menu.search_style == 'disabled', 'main menu search must be disabled') then return end
        if not expect(type(menu.callback) == 'table', 'main menu has no keypad-enter callback') then return end
        mp.commandv(
            'script-message-to', 'uosc_videotogether', 'ui-menu-event', menu.type,
            utils.format_json({
                type = 'key',
                id = 'kp_enter',
                key = 'kp_enter',
                alt = false,
                ctrl = false,
                shift = false,
                selected_item = {index = 2, value = menu.items[2].value},
            })
        )
    elseif stage == 2 then
        if not expect(menu.type == 'videotogether-room-form', 'expected unified room form') then return end
        if not expect(menu.search_style == 'palette' and menu.search_debounce == 0, 'room form is not an immediate uosc palette') then return end
        if not expect(menu.search_suggestion == nil, 'room input must start empty') then return end
        if not expect(menu.on_search == 'callback' and type(menu.callback) == 'table', 'room form has no callback handler') then return end
        if not expect(menu.items[1] and menu.items[1].title == '房间名称', 'room form has no room row') then return end
        if not expect(menu.items[2] and menu.items[2].title == '房间密码', 'room form has no password row') then return end
        for _, item in ipairs(menu.items) do
            if not expect(item.title ~= '不使用密码', 'room form still exposes no-password button') then return end
        end
        mp.commandv(
            'script-message-to', 'uosc_videotogether', 'ui-room-form-event', 'join',
            utils.format_json({type = 'search', query = 'smoke-room', menu_id = '{root}'})
        )
        mp.commandv(
            'script-message-to', 'uosc_videotogether', 'ui-room-form-event', 'join',
            utils.format_json({
                type = 'activate',
                value = 'submit',
                keep_open = true,
                alt = false,
                ctrl = false,
                shift = false,
                menu_id = '{root}',
            })
        )
    else
        fail('unexpected extra menu')
    end
end)

mp.register_script_message('update-menu', function(json)
    local menu = utils.parse_json(json or '')
    if not expect(type(menu) == 'table' and menu.type == 'videotogether-room-form', 'invalid room form update') then return end
    if not expect(stage == 2, 'room form updated at unexpected stage') then return end
    if not expect(menu.items[1] and menu.items[1].hint == 'smoke-room', 'room name was not retained in form') then return end
    if not expect(menu.items[2] and menu.items[2].active == true, 'password row is not active') then return end
    for _, item in ipairs(menu.items) do
        if not expect(item.title ~= '不使用密码', 'password stage still exposes no-password button') then return end
    end

    mp.add_timeout(0.05, function()
        mp.commandv(
            'script-message-to', 'uosc_videotogether', 'ui-room-form-event', 'join',
            utils.format_json({
                type = 'key',
                id = 'kp_enter',
                key = 'kp_enter',
                alt = false,
                ctrl = false,
                shift = false,
                menu_id = '{root}',
                selected_item = {index = 3, value = 'submit'},
            })
        )
    end)
end)

mp.register_script_message('menu-action', function() end)
mp.register_script_message('close-menu', function(menu_type)
    if menu_type ~= 'videotogether-room-form' then return end
    finished = true
    msg.info('UOSC_UI_SMOKE_PASS')
    mp.commandv('quit', '0')
end)

mp.add_timeout(0.2, function()
    mp.commandv('script-message', 'uosc-version', 'test')
    mp.commandv('script-message-to', 'uosc_videotogether', 'menu', 'uosc')
end)

mp.add_timeout(3, function()
    if not finished then fail('timed out waiting for menu flow') end
end)
