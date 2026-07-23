local mp = require('mp')
local msg = require('mp.msg')
local utils = require('mp.utils')

local latest_button = nil
local finished = false

local function fail(reason)
    msg.error('ROOM_STATE_SMOKE_FAIL: ' .. tostring(reason))
    mp.commandv('quit', '2')
end

mp.register_script_message('set-button', function(name, json)
    if name == 'videotogether' then latest_button = utils.parse_json(json or '') end
end)
mp.register_script_message('open-menu', function() end)

mp.add_timeout(0.2, function()
    mp.commandv('script-message', 'uosc-version', 'test')
    mp.commandv('script-message-to', 'uosc_videotogether', 'join', 'smoke-room', 'secret')
end)

mp.add_timeout(1.2, function()
    if not latest_button or latest_button.active ~= true or tostring(latest_button.badge) ~= '2' then
        fail('confirmed room state was not reflected in the uosc button')
        return
    end
    mp.commandv('script-message-to', 'uosc_videotogether', 'status')
end)

mp.add_timeout(1.6, function()
    if not latest_button or latest_button.active ~= true then
        fail('status refresh cleared the confirmed room state')
        return
    end
    finished = true
    msg.info('ROOM_STATE_SMOKE_PASS')
    mp.commandv('quit', '0')
end)

mp.add_timeout(4, function()
    if not finished then fail('timed out waiting for room state') end
end)
