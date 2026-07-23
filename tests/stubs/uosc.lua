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
        mp.commandv('script-message-to', 'uosc_videotogether', 'ui-open-room', 'join')
    elseif stage == 2 then
        if not expect(menu.type == 'videotogether-room', 'expected room input menu') then return end
        if not expect(menu.search_style == 'palette' and menu.search_debounce == 'submit', 'room input is not a uosc palette') then return end
        if not expect(menu.search_suggestion == nil, 'room input must start empty') then return end
        if not expect(type(menu.on_search) == 'table', 'room input has no submit handler') then return end
        mp.commandv('script-message-to', 'uosc_videotogether', 'ui-room-submit', 'join', 'smoke-room')
    elseif stage == 3 then
        if not expect(menu.type == 'videotogether-password', 'expected password input menu') then return end
        if not expect(menu.search_style == 'palette' and menu.search_debounce == 'submit', 'password input is not a uosc palette') then return end
        if not expect(menu.search_suggestion == nil, 'password input must start empty') then return end
        if not expect(type(menu.on_search) == 'table', 'password input has no submit handler') then return end
        if not expect(menu.items[1] and menu.items[1].title == '不使用密码', 'password menu has no empty-password action') then return end
        finished = true
        msg.info('UOSC_UI_SMOKE_PASS')
        mp.commandv('quit', '0')
    else
        fail('unexpected extra menu')
    end
end)

mp.add_timeout(0.2, function()
    mp.commandv('script-message', 'uosc-version', 'test')
    mp.commandv('script-message-to', 'uosc_videotogether', 'menu', 'uosc')
end)

mp.add_timeout(3, function()
    if not finished then fail('timed out waiting for menu flow') end
end)
