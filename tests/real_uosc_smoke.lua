local mp = require('mp')
local msg = require('mp.msg')

local finished = false

local function fail(reason)
    msg.error('REAL_UOSC_SMOKE_FAIL: ' .. tostring(reason))
    mp.commandv('quit', '2')
end

local function expect_menu(expected, next_step)
    local actual = mp.get_property_native('user-data/uosc/menu/type')
    if actual ~= expected then
        fail('expected menu ' .. expected .. ', got ' .. tostring(actual))
        return
    end
    next_step()
end

mp.add_timeout(0.6, function()
    mp.commandv('script-message-to', 'uosc_videotogether', 'menu', 'uosc')
end)

mp.add_timeout(1.0, function()
    expect_menu('videotogether-main', function()
        mp.commandv('script-message-to', 'uosc', 'select-menu-item', 'videotogether-main', '2')
        mp.commandv('keypress', 'KP_ENTER')
    end)
end)

mp.add_timeout(1.4, function()
    expect_menu('videotogether-room-form', function()
        mp.commandv(
            'script-message-to', 'uosc_videotogether', 'ui-room-form-event', 'join',
            '{"type":"search","query":"smoke-room","menu_id":"{root}"}'
        )
        mp.commandv('keypress', 'KP_ENTER')
    end)
end)

mp.add_timeout(1.8, function()
    expect_menu('videotogether-room-form', function()
        mp.commandv('keypress', 'ENTER')
    end)
end)

mp.add_timeout(2.3, function()
    local actual = mp.get_property_native('user-data/uosc/menu/type')
    if actual ~= nil then
        fail('room form did not close after empty-password submit: ' .. tostring(actual))
        return
    end
    finished = true
    msg.info('REAL_UOSC_SMOKE_PASS')
    mp.commandv('quit', '0')
end)

mp.add_timeout(6, function()
    if not finished then fail('timed out waiting for real uosc') end
end)
