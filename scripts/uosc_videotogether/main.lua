local mp = require('mp')
local msg = require('mp.msg')
local utils = require('mp.utils')
local options_reader = require('mp.options')

local options = {
    server = 'https://vt.panghair.com:5000',
    language = 'zh-cn',
    agent_path = '',
    media_id = '',
    menu_key = 'Ctrl+Shift+v',
    sync_interval = 2,
    seek_threshold = 1,
    paused_seek_threshold = 0.1,
    show_chat = true,
    debug = false,
}
options_reader.read_options(options, 'uosc_videotogether')

local input_ok, input = pcall(require, 'mp.input')
local script_name = mp.get_script_name()
local script_dir = mp.get_script_directory()
if not script_dir then
    script_dir = mp.command_native({'expand-path', '~~/scripts/' .. script_name})
end
local is_windows = package.config:sub(1, 1) == '\\'
local pid = utils.getpid and utils.getpid() or math.floor(mp.get_time() * 1000)
local runtime_file = mp.command_native({
    'expand-path',
    '~~state/uosc_videotogether-' .. tostring(pid) .. '.json',
})

local state = {
    role = nil,
    room = nil,
    password = nil,
    remote_room = nil,
    phase = 'idle',
    last_error = nil,
    last_notified_error = nil,
    clock_offset = 0,
    event_cursor = 0,
    event_polling = false,
    command_inflight = false,
    agent_started = false,
    shutting_down = false,
    serve_handle = nil,
    retry_timer = nil,
}

local uosc_available = false
local refresh_uosc_button = function() end
local room_prompt = nil
local chat_prompt_query = nil

local function log_debug(text)
    if options.debug then
        msg.info(text)
    end
end

local function notify(text, duration)
    msg.info(text)
    mp.osd_message(text, duration or 3)
end

local function trim(text)
    return tostring(text or ''):match('^%s*(.-)%s*$')
end

local function role_label(role)
    if role == 'host' then return '主持人' end
    if role == 'member' then return '成员' end
    return '未加入'
end

local function phase_label(phase)
    local labels = {
        idle = '未加入房间',
        starting = '正在启动本地 agent',
        connecting = '正在连接同步服务器',
        negotiating = '已连接服务器，等待房间确认',
        joined = '同步已就绪',
        reconnecting = '连接中断，正在自动重试',
        leaving = '正在离开房间',
        error = '连接失败',
    }
    return labels[phase] or tostring(phase)
end

local function status_message()
    if not state.role then
        local text = 'VideoTogether：未加入房间'
        if state.last_error then text = text .. '\n错误：' .. tostring(state.last_error) end
        return text
    end
    local members = state.remote_room and state.remote_room.memberCount
    local text = string.format(
        'VideoTogether：%s「%s」\n身份：%s　状态：%s',
        state.role == 'host' and '正在主持房间 ' or '已选择房间 ',
        tostring(state.room or ''), role_label(state.role), phase_label(state.phase)
    )
    if members ~= nil then text = text .. '　成员：' .. tostring(members) end
    if state.last_error then text = text .. '\n错误：' .. tostring(state.last_error) end
    return text
end

local function clear_room_state()
    state.role, state.room, state.password, state.remote_room = nil, nil, nil, nil
    state.phase, state.last_error, state.last_notified_error = 'idle', nil, nil
    refresh_uosc_button()
end

local function apply_agent_status(agent_status)
    if type(agent_status) ~= 'table' then return end
    local active = type(agent_status.active) == 'table' and agent_status.active or {}
    local session = type(agent_status.session) == 'table' and agent_status.session or {}
    if active.role and active.role ~= '' then
        state.role = active.role
        state.room = active.room or state.room
        if session.lastError and session.lastError ~= '' and session.connected then
            state.last_error = session.lastError
            state.phase = 'error'
        elseif session.lastError and session.lastError ~= '' and session.running then
            state.last_error = session.lastError
            state.phase = 'reconnecting'
        elseif state.remote_room and session.connected then
            state.last_error = nil
            state.phase = 'joined'
        elseif session.connected then
            state.phase = 'negotiating'
        elseif session.running then
            state.phase = state.phase == 'starting' and 'connecting' or 'reconnecting'
        end
    elseif not session.running then
        clear_room_state()
        return
    end
    refresh_uosc_button()
end

local function apply_session_status(session)
    if type(session) ~= 'table' or not session.running then return end
    state.role = session.role or state.role
    state.room = session.room or state.room
    if session.lastError and session.lastError ~= '' and session.connected then
        state.last_error = session.lastError
        state.phase = 'error'
    elseif session.lastError and session.lastError ~= '' then
        state.last_error = session.lastError
        state.phase = 'reconnecting'
    elseif session.connected then
        state.last_error = nil
        state.phase = state.remote_room and 'joined' or 'negotiating'
    else
        state.phase = 'connecting'
    end
    refresh_uosc_button()
end

local function notify_connection_error(prefix, detail)
    detail = tostring(detail or '未知错误')
    state.last_error = detail
    state.phase = 'error'
    refresh_uosc_button()
    if state.last_notified_error ~= detail then
        state.last_notified_error = detail
        notify(prefix .. '：' .. detail, 7)
    end
end

local function auto_agent_path()
    if options.agent_path ~= '' then
        return mp.command_native({'expand-path', options.agent_path})
    end
    local filename
    if is_windows then
        filename = 'uosc-videotogether-agent-windows.exe'
    elseif jit and jit.os == 'Linux' then
        filename = 'uosc-videotogether-agent-linux'
    else
        filename = 'uosc-videotogether-agent-darwin'
    end
    return utils.join_path(utils.join_path(script_dir, 'bin'), filename)
end

local agent_path = auto_agent_path()

local function subprocess(args, callback, capture_stderr)
    return mp.command_native_async({
        name = 'subprocess',
        playback_only = false,
        capture_stdout = true,
        capture_stderr = capture_stderr ~= false,
        args = args,
    }, function(success, result, error)
        result = result or {}
        if not success or result.status ~= 0 then
            local detail = error or result.error_string or result.stderr or 'unknown error'
            callback(nil, detail)
            return
        end
        local data, parse_error = utils.parse_json(result.stdout or '')
        if not data then
            callback(nil, parse_error or ('invalid JSON: ' .. tostring(result.stdout)))
            return
        end
        callback(data, nil)
    end)
end

local poll_events

local function schedule_event_retry(delay)
    if state.shutting_down then return end
    if state.retry_timer then state.retry_timer:kill() end
    state.retry_timer = mp.add_timeout(delay or 0.5, poll_events)
end

local function apply_remote_room(event)
    local room = event.room
    if state.role ~= 'member' or not room or mp.get_property_number('time-pos') == nil then
        return
    end

    local speed = tonumber(room.playbackRate) or 1
    if math.abs(mp.get_property_number('speed', 1) - speed) > 0.001 then
        mp.set_property_number('speed', speed)
    end

    local paused = room.paused == true
    if mp.get_property_bool('pause', false) ~= paused then
        mp.set_property_bool('pause', paused)
    end

    local target = tonumber(event.targetTime) or tonumber(room.currentTime)
    local current = mp.get_property_number('time-pos')
    local threshold = paused and options.paused_seek_threshold or options.seek_threshold
    if target and current and math.abs(target - current) > threshold then
        log_debug(string.format('sync seek %.3f -> %.3f', current, target))
        mp.commandv('seek', target, 'absolute+exact')
    end
end

local function process_event(event)
    if event.type == 'room' and event.data then
        local was_joined = state.phase == 'joined'
        state.remote_room = event.data.room
        state.clock_offset = event.data.clockOffset or state.clock_offset
        state.phase, state.last_error, state.last_notified_error = 'joined', nil, nil
        if event.data.room and event.data.room.name and event.data.room.name ~= '' then
            state.room = event.data.room.name
        end
        apply_remote_room(event.data)
        refresh_uosc_button()
        if not was_joined then
            notify(string.format(
                'VideoTogether：%s成功\n房间：%s',
                state.role == 'host' and '房间创建' or '加入房间', tostring(state.room or '')
            ), 6)
        end
    elseif event.type == 'clock' and event.data then
        state.clock_offset = event.data.offset or state.clock_offset
    elseif event.type == 'chat' and event.data and options.show_chat then
        notify('VideoTogether: ' .. tostring(event.data.msg or ''), 5)
    elseif event.type == 'server_error' and event.data then
        notify_connection_error('VideoTogether 服务端拒绝请求', event.data.message)
    elseif event.type == 'connected' then
        apply_session_status(event.data)
        state.phase, state.last_error, state.last_notified_error = 'negotiating', nil, nil
        refresh_uosc_button()
        notify('VideoTogether：已连接同步服务器，正在确认房间「' .. tostring(state.room or '') .. '」', 4)
    elseif event.type == 'disconnected' then
        state.phase = 'reconnecting'
        local detail = event.data and event.data.message or '连接已断开'
        state.last_error = detail
        refresh_uosc_button()
        if state.last_notified_error ~= detail then
            state.last_notified_error = detail
            notify('VideoTogether：连接已断开，正在自动重试\n' .. tostring(detail), 6)
        end
    elseif event.type == 'connection_error' and event.data then
        state.phase = 'reconnecting'
        local detail = tostring(event.data.message or '连接失败')
        state.last_error = detail
        refresh_uosc_button()
        if state.last_notified_error ~= detail then
            state.last_notified_error = detail
            notify('VideoTogether：无法连接同步服务器，将自动重试\n' .. detail, 7)
        end
    elseif event.type == 'protocol_error' and event.data then
        notify_connection_error('VideoTogether 协议错误', event.data.message)
    elseif event.type == 'session' and event.data then
        apply_session_status(event.data)
    elseif event.type == 'left' then
        clear_room_state()
    end
end

poll_events = function()
    if state.shutting_down or state.event_polling then return end
    if not utils.file_info(runtime_file) then
        schedule_event_retry(0.25)
        return
    end
    state.event_polling = true
    subprocess({
        agent_path, 'events', '--runtime', runtime_file,
        '--after', tostring(state.event_cursor), '--timeout', '25s',
    }, function(data, error)
        state.event_polling = false
        if state.shutting_down then return end
        if not data then
            log_debug('event poll failed: ' .. tostring(error))
            schedule_event_retry(0.75)
            return
        end
        for _, event in ipairs(data.events or {}) do
            process_event(event)
        end
        state.event_cursor = tonumber(data.next) or state.event_cursor
        schedule_event_retry(0.01)
    end)
end

local function start_agent()
    if state.agent_started or state.shutting_down then return true end
    if not utils.file_info(agent_path) then
        notify('找不到 VideoTogether agent: ' .. agent_path, 6)
        return false
    end
    os.remove(runtime_file)
    state.agent_started = true
    state.serve_handle = mp.command_native_async({
        name = 'subprocess',
        playback_only = false,
        capture_stdout = false,
        capture_stderr = true,
        args = {agent_path, 'serve', '--runtime', runtime_file},
    }, function(success, result, error)
        state.agent_started = false
        if not state.shutting_down then
            local detail = error or (result and result.stderr) or 'agent exited'
            notify('VideoTogether agent 已退出: ' .. tostring(detail), 6)
        end
    end)
    schedule_event_retry(0.1)
    return true
end

local function send_command(command, callback, quiet)
    if not start_agent() then
        if callback then callback(nil, 'agent failed to start') end
        return
    end
    local payload = utils.format_json(command)
    if not payload then
        notify('无法编码 VideoTogether 命令', 4)
        if callback then callback(nil, 'could not encode command') end
        return
    end
    local function attempt(remaining)
        if state.shutting_down then return end
        if not utils.file_info(runtime_file) then
            if remaining > 0 then
                mp.add_timeout(0.1, function() attempt(remaining - 1) end)
            elseif not quiet then
                notify('VideoTogether agent 启动超时', 5)
            end
            if remaining <= 0 and callback then callback(nil, 'agent startup timeout') end
            return
        end
        subprocess({
            agent_path, 'command', '--runtime', runtime_file, '--json', payload,
        }, function(data, error)
            if not data then
                if not quiet then notify('VideoTogether 命令失败: ' .. tostring(error), 5) end
                if callback then callback(nil, error) end
                return
            end
            if callback then callback(data, nil) end
        end)
    end
    attempt(30)
end

local function media_identity()
    if options.media_id ~= '' then return options.media_id end
    local path = mp.get_property('path', '')
    if path:match('^https?://') then return path end
    local title = mp.get_property('media-title', '')
    if title == '' then title = 'local-media' end
    return 'uosc-videotogether://' .. title
end

local function playback_state()
    local position = mp.get_property_number('time-pos')
    if position == nil then return nil end
    return {
        playbackRate = mp.get_property_number('speed', 1),
        currentTime = position,
        paused = mp.get_property_bool('pause', false),
        url = media_identity(),
        duration = mp.get_property_number('duration', 0),
        videoTitle = mp.get_property('media-title', ''),
        m3u8Url = '',
    }
end

local function host_room(room, password)
    room = trim(room)
    if room == '' then
        notify('VideoTogether：房间名不能为空', 4)
        return
    end
    local playback = playback_state()
    if not playback then
        notify('请先加载媒体再创建房间', 4)
        return
    end
    state.role, state.room, state.password = 'host', room, password or ''
    state.remote_room, state.phase, state.last_error = nil, 'starting', nil
    refresh_uosc_button()
    notify('VideoTogether：正在创建房间「' .. room .. '」…', 4)
    send_command({
        action = 'host', server = options.server, language = options.language,
        room = room, password = password or '', protected = (password or '') ~= '',
        playback = playback,
    }, function(data, error)
        if not data then
            notify_connection_error('VideoTogether 创建房间失败', error)
            return
        end
        apply_agent_status(data.status)
        notify('VideoTogether：创建请求已发送，等待服务器确认…', 4)
    end, true)
end

local function join_room(room, password)
    room = trim(room)
    if room == '' then
        notify('VideoTogether：房间名不能为空', 4)
        return
    end
    state.role, state.room, state.password = 'member', room, password or ''
    state.remote_room, state.phase, state.last_error = nil, 'starting', nil
    refresh_uosc_button()
    notify('VideoTogether：正在加入房间「' .. room .. '」…', 4)
    send_command({
        action = 'join', server = options.server, language = options.language,
        room = room, password = password or '',
    }, function(data, error)
        if not data then
            notify_connection_error('VideoTogether 加入房间失败', error)
            return
        end
        apply_agent_status(data.status)
        notify('VideoTogether：加入请求已发送，等待服务器确认…', 4)
    end, true)
end

local function leave_room()
    state.phase = 'leaving'
    refresh_uosc_button()
    send_command({action = 'leave'}, function(data, error)
        if not data then
            notify_connection_error('VideoTogether 离开房间失败', error)
            return
        end
        clear_room_state()
        notify('已离开 VideoTogether 房间', 3)
    end, true)
end

local function send_chat(text)
    if not state.role then
        notify('尚未加入 VideoTogether 房间', 3)
        return
    end
    text = trim(text)
    if text == '' then
        notify('VideoTogether：消息不能为空', 3)
        return
    end
    send_command({action = 'chat', message = text}, function(data, error)
        if data then
            notify('VideoTogether：消息已提交', 2)
        else
            notify_connection_error('VideoTogether 消息发送失败', error)
        end
    end, true)
end

local function show_status()
    send_command({action = 'status'}, function(data, error)
        if not data then
            notify_connection_error('VideoTogether 状态查询失败', error)
            return
        end
        apply_agent_status(data.status)
        notify(status_message(), 7)
    end, true)
end

local function prompt_text_native(prompt, submit, default_text)
    if not input_ok then
        notify('当前 mpv 不支持交互输入，请使用 script-message', 5)
        return
    end
    input.get({
        prompt = prompt,
        default_text = default_text or '',
        submit = function(value)
            if value ~= nil then submit(value) end
        end,
    })
end

local function prompt_room_native(action)
    prompt_text_native(action == 'host' and '创建房间名称：' or '加入房间名称：', function(room)
        room = trim(room)
        if room == '' then
            notify('VideoTogether：房间名不能为空', 4)
            return
        end
        -- mp.input cannot reliably open a second input from inside the first
        -- input's submit callback. Defer it until the first overlay is closed.
        mp.add_timeout(0.05, function()
            prompt_text_native('房间密码（可留空）：', function(password)
                if action == 'host' then host_room(room, password) else join_room(room, password) end
            end)
        end)
    end, state.room or '')
end

local function send_uosc_menu(message, props)
    local encoded = utils.format_json(props)
    if not encoded then
        notify('VideoTogether：无法生成 uosc 菜单', 4)
        return false
    end
    mp.commandv('script-message-to', 'uosc', message, encoded)
    return true
end

local function open_uosc_menu(props)
    return send_uosc_menu('open-menu', props)
end

local function update_uosc_menu(props)
    return send_uosc_menu('update-menu', props)
end

local function close_uosc_menu(menu_type)
    mp.commandv('script-message-to', 'uosc', 'close-menu', menu_type)
end

local function parse_uosc_event(event_json)
    local event = utils.parse_json(event_json or '')
    if type(event) ~= 'table' or type(event.type) ~= 'string' then
        notify('VideoTogether：收到无效的 uosc 菜单事件', 4)
        return nil
    end
    return event
end

local function is_submit_event(event)
    if event.type == 'activate' then
        return event.value == 'submit'
    end
    return event.type == 'key'
        and (event.key == 'enter' or event.key == 'kp_enter')
        and not event.alt and not event.ctrl and not event.shift
end

local function execute_uosc_menu_value(value)
    if type(value) == 'table' then
        mp.command_native(value)
    elseif type(value) == 'string' and value ~= '' then
        mp.command(value)
    end
end

local function handle_uosc_menu_event(menu_type, event_json)
    local event = parse_uosc_event(event_json)
    if not event then return end

    local value, keep_open
    -- uosc currently reports keypad Enter as a key event instead of
    -- activating the selected item, so mirror its normal Enter behavior.
    if event.type == 'activate' then
        value, keep_open = event.value, event.keep_open
    elseif event.type == 'key'
        and event.key == 'kp_enter'
        and not event.alt and not event.ctrl and not event.shift
        and type(event.selected_item) == 'table' then
        value = event.selected_item.value
    end

    if value ~= nil then
        execute_uosc_menu_value(value)
        if not keep_open and not event.alt then close_uosc_menu(menu_type) end
    end
end

local function finish_room_prompt(action, room, password)
    if action == 'host' then
        host_room(room, password or '')
    else
        join_room(room, password or '')
    end
end

local room_prompt_type = 'videotogether-room-form'

local function room_prompt_menu()
    if not room_prompt then return nil end
    local entering_room = room_prompt.step == 'room'
    local verb = room_prompt.action == 'host' and '创建房间' or '加入房间'
    return {
        type = room_prompt_type,
        title = room_prompt.error or
            (entering_room and verb .. ' · 输入房间名称' or verb .. ' · 输入房间密码'),
        search_style = 'palette',
        -- Keep the draft current for keypad Enter, which arrives as a key event.
        search_debounce = 0,
        selected_index = 3,
        keep_open = true,
        footnote = room_prompt.error or (entering_room
            and '输入房间名称后按 Enter 继续'
            or '房间：' .. room_prompt.room .. '；密码留空即不使用密码，按 Enter 确认'),
        items = {
            {
                title = '房间名称',
                hint = entering_room and '正在输入' or room_prompt.room,
                icon = 'edit',
                active = entering_room,
                selectable = false,
            },
            {
                title = '房间密码',
                hint = entering_room and '下一步填写（可留空）' or '正在输入（可留空）',
                icon = entering_room and 'lock_open' or 'lock',
                active = not entering_room,
                selectable = false,
            },
            {
                title = entering_room and '继续' or verb,
                hint = entering_room and '下一步：输入房间密码' or '按 Enter 确认',
                icon = entering_room and 'arrow_forward' or 'check',
                value = 'submit',
                keep_open = true,
            },
        },
        on_search = 'callback',
        callback = {
            script_name, 'ui-room-form-event', room_prompt.action,
        },
    }
end

local function update_uosc_room_prompt(clear_query)
    local menu = room_prompt_menu()
    if not menu then return end
    update_uosc_menu(menu)
    if clear_query then
        mp.commandv('script-message-to', 'uosc', 'menu-action', 'search-cancel')
    end
end

local function open_uosc_room_prompt(action, error_text)
    room_prompt = {
        action = action == 'host' and 'host' or 'join',
        step = 'room',
        room = '',
        query = '',
        error = error_text,
    }
    open_uosc_menu(room_prompt_menu())
end

local function handle_uosc_room_form_event(action, event_json)
    local event = parse_uosc_event(event_json)
    if not event or not room_prompt or room_prompt.action ~= action then return end

    if event.type == 'close' then
        room_prompt = nil
        return
    elseif event.type == 'search' then
        room_prompt.query = tostring(event.query or '')
        if trim(room_prompt.query) ~= '' then room_prompt.error = nil end
        return
    elseif not is_submit_event(event) then
        return
    end

    if room_prompt.step == 'room' then
        local room = trim(room_prompt.query)
        if room == '' then
            room_prompt.query = ''
            room_prompt.error = '房间名不能为空，请重新输入'
            notify('VideoTogether：房间名不能为空', 4)
            update_uosc_room_prompt(true)
            return
        end
        room_prompt.room = room
        room_prompt.query = ''
        room_prompt.error = nil
        room_prompt.step = 'password'
        update_uosc_room_prompt(true)
        return
    end

    local prompt = room_prompt
    room_prompt = nil
    close_uosc_menu(room_prompt_type)
    finish_room_prompt(prompt.action, prompt.room, prompt.query or '')
end

local function open_uosc_chat_prompt()
    chat_prompt_query = ''
    open_uosc_menu({
        type = 'videotogether-chat',
        title = '发送房间消息',
        search_style = 'palette',
        search_debounce = 0,
        selected_index = 1,
        keep_open = true,
        footnote = '输入消息后按 Enter 发送',
        items = {
            {
                title = '发送',
                icon = 'send',
                value = 'submit',
                keep_open = true,
            },
        },
        on_search = 'callback',
        callback = {script_name, 'ui-chat-menu-event'},
    })
end

local function handle_uosc_chat_menu_event(event_json)
    local event = parse_uosc_event(event_json)
    if not event or chat_prompt_query == nil then return end

    if event.type == 'close' then
        chat_prompt_query = nil
    elseif event.type == 'search' then
        chat_prompt_query = tostring(event.query or '')
    elseif is_submit_event(event) then
        local text = trim(chat_prompt_query)
        if text == '' then
            notify('VideoTogether：消息不能为空', 3)
            return
        end
        chat_prompt_query = nil
        close_uosc_menu('videotogether-chat')
        send_chat(text)
    end
end

local function open_uosc_main_menu()
    local items = {}
    if state.role then
        items[#items + 1] = {
            title = phase_label(state.phase),
            hint = role_label(state.role) .. ' · ' .. tostring(state.room or ''),
            icon = state.phase == 'joined' and 'check_circle' or
                (state.phase == 'error' and 'error' or 'sync'),
            bold = true,
            selectable = false,
        }
        if state.last_error then
            items[#items + 1] = {
                title = '错误：' .. tostring(state.last_error),
                icon = 'warning',
                muted = true,
                selectable = false,
            }
        end
    end
    items[#items + 1] = {
        title = '创建并主持房间', icon = 'add_circle',
        value = {'script-message-to', script_name, 'ui-open-room', 'host'},
    }
    items[#items + 1] = {
        title = '加入房间', icon = 'login',
        value = {'script-message-to', script_name, 'ui-open-room', 'join'},
    }
    items[#items + 1] = {
        title = '查看房间状态', icon = 'info',
        value = {'script-message-to', script_name, 'status'},
    }
    if state.role then
        items[#items + 1] = {
            title = '发送文字消息', icon = 'chat',
            value = {'script-message-to', script_name, 'ui-open-chat'},
        }
        items[#items + 1] = {
            title = '离开房间', icon = 'logout',
            value = {'script-message-to', script_name, 'leave'},
        }
    end
    open_uosc_menu({
        type = 'videotogether-main',
        title = 'VideoTogether 一起看',
        search_style = 'disabled',
        items = items,
        callback = {script_name, 'ui-menu-event', 'videotogether-main'},
    })
end

local function open_native_main_menu()
    if not input_ok then
        show_status()
        return
    end
    local entries = {
        {label = '创建并主持房间', action = 'host'},
        {label = '加入房间', action = 'join'},
        {label = '查看状态', action = 'status'},
    }
    if state.role then
        table.insert(entries, {label = '发送文字消息', action = 'chat'})
        table.insert(entries, {label = '离开房间', action = 'leave'})
    end
    local items = {}
    for index, entry in ipairs(entries) do items[index] = entry.label end
    input.select({
        prompt = 'VideoTogether',
        items = items,
        submit = function(index)
            local value = entries[index] and entries[index].action
            if value == 'host' or value == 'join' then
                prompt_room_native(value)
            elseif value == 'chat' then
                prompt_text_native('发送消息：', send_chat)
            elseif value == 'leave' then
                leave_room()
            elseif value == 'status' then
                show_status()
            end
        end,
    })
end

local function open_menu(source)
    if source == 'uosc' then uosc_available = true end
    if uosc_available then
        open_uosc_main_menu()
    else
        open_native_main_menu()
    end
end

local function periodic_update()
    if state.command_inflight or not state.role or state.phase ~= 'joined' then return end
    if state.role == 'host' then
        local playback = playback_state()
        if not playback then return end
        state.command_inflight = true
        send_command({action = 'update', playback = playback}, function()
            state.command_inflight = false
        end, true)
    elseif state.role == 'member' then
        local current_url = state.remote_room and state.remote_room.url or media_identity()
        state.command_inflight = true
        send_command({
            action = 'member', currentUrl = current_url,
            loading = mp.get_property_bool('paused-for-cache', false),
        }, function()
            state.command_inflight = false
        end, true)
    end
end

refresh_uosc_button = function()
    local members = state.remote_room and state.remote_room.memberCount
    local definition = utils.format_json({
        icon = 'groups',
        active = state.phase == 'joined',
        badge = members ~= nil and tostring(members) or nil,
        tooltip = 'VideoTogether · ' .. phase_label(state.phase),
        command = {'script-message-to', script_name, 'menu', 'uosc'},
    })
    mp.commandv('script-message-to', 'uosc', 'set-button', 'videotogether', definition)
end

mp.register_script_message('menu', function(source) open_menu(source) end)
mp.register_script_message('host', function(room, password) host_room(room, password or '') end)
mp.register_script_message('join', function(room, password) join_room(room, password or '') end)
mp.register_script_message('leave', leave_room)
mp.register_script_message('status', show_status)
mp.register_script_message('chat', send_chat)
mp.register_script_message('ui-open-room', function(action)
    open_uosc_room_prompt(action == 'host' and 'host' or 'join')
end)
mp.register_script_message('ui-menu-event', handle_uosc_menu_event)
mp.register_script_message('ui-room-form-event', handle_uosc_room_form_event)
mp.register_script_message('ui-open-chat', open_uosc_chat_prompt)
mp.register_script_message('ui-chat-menu-event', handle_uosc_chat_menu_event)
mp.register_script_message('uosc-version', function()
    uosc_available = true
    refresh_uosc_button()
end)

if options.menu_key ~= '' then
    mp.add_key_binding(options.menu_key, 'open-menu', open_menu)
end

mp.add_timeout(0.5, refresh_uosc_button)
mp.add_periodic_timer(math.max(0.5, options.sync_interval), periodic_update)
mp.register_event('file-loaded', refresh_uosc_button)
mp.register_event('shutdown', function()
    state.shutting_down = true
    if state.retry_timer then state.retry_timer:kill() end
    if utils.file_info(runtime_file) then
        mp.command_native_async({
            name = 'subprocess', playback_only = false,
            args = {agent_path, 'shutdown', '--runtime', runtime_file},
        })
    elseif state.serve_handle then
        mp.abort_async_command(state.serve_handle)
    end
end)

start_agent()
