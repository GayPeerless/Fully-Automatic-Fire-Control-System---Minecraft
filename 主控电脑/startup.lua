-- 主控(6号) : 最终版（带日志限制）
local MONITOR_SIDE = "top"
local DISPLAY_SIDE = "left"
local FIRE_SIDE = "back"
local SERVER_URL = "ws://127.0.0.1:8765"
local VEHICLE_ID = "vehicle_01"
local COMPUTER_ID = "main"

local ws, mon, display

-- 开火策略
local BURST_ON = 3.0
local BURST_OFF = 5.0
local YAW_THRESHOLD = 2.0
local PITCH_THRESHOLD = 2.0
local SAFE_RANGE = 15
local FULL_RANGE = 80
local BURST_RANGE = 130
local MAX_RANGE = 170

-- 日志
local LOG_FILE = "diag_6.txt"
local MAX_LOG_SIZE = 51200
local function logMsg(tag, msg)
    if fs.exists(LOG_FILE) then
        if fs.getSize(LOG_FILE) > MAX_LOG_SIZE then
            fs.delete(LOG_FILE)
        end
    end
    local f = fs.open(LOG_FILE, "a")
    if f then
        f.writeLine(string.format("[%d] main %s %s", os.epoch("utc"), tag, msg))
        f.close()
    end
end

-- 连接
local function connect()
    while true do
        if ws then pcall(function() ws.close() end) ws = nil end
        local w = http.websocket(SERVER_URL)
        if w then
            w.send(textutils.serializeJSON({type="register", vehicle_id=VEHICLE_ID, computer_id=COMPUTER_ID}))
            local deadline = os.clock() + 5
            while os.clock() < deadline do
                local m = w.receive(0.5)
                if m then
                    local ok, r = pcall(textutils.unserializeJSON, m)
                    if ok and r and r.status == "accepted" then
                        ws = w
                        print("Main connected")
                        logMsg("主动", "CONNECTED")
                        return
                    end
                end
            end
            w.close()
        end
        sleep(2)
    end
end

while not mon do mon = peripheral.wrap(MONITOR_SIDE); if not mon then sleep(1) end end
display = peripheral.wrap(DISPLAY_SIDE)
connect()
logMsg("主动", "STARTED")

-- 变量
local lastTargetId = nil
local screenData = {}
local currentYaw, currentPitch
local yawTime, pitchTime = 0, 0
local calcTime = 0
local lastSendTime = 0
local HEARTBEAT_INTERVAL = 0.1
local pingSendTime = 0

-- 开火状态
local fireMode = "off"
local burstActive = false
local burstTimer = 0

-- 显示常量
local bar_width = 10
local COL_LABEL = 1
local COL_TGT_VAL = 7
local COL_DIR = 14
local COL_CUR_VAL = 16
local COL_BAR = 23

local function get_val(t, k)
    if t == nil or t[k] == nil then return nil end
    return t[k]
end

local function dir_char(target, current, dead)
    dead = dead or 1.5
    if target == nil or current == nil then return " " end
    local err = (target - current + 540) % 360 - 180
    if err > dead then return ">"
    elseif err < -dead then return "<"
    else return "="
    end
end

local function bar(ratio)
    ratio = math.min(1, math.max(0, ratio))
    local filled = math.floor(ratio * bar_width)
    local str = "["
    for i = 1, bar_width do
        if i < filled then str = str .. "="
        elseif i == filled then str = str .. ">"
        else str = str .. " "
        end
    end
    return str .. "]"
end

local function write_val(col, row, val, fmt, color_ok)
    term.setCursorPos(col, row)
    if val == nil then
        term.setTextColor(colors.red)
        term.write("--")
    else
        term.setTextColor(color_ok or colors.white)
        term.write(string.format(fmt, val))
    end
end

local function check_online(lastTime)
    if lastTime == nil or os.clock() - lastTime > 2.0 then return false end
    return true
end

local function draw()
    if not display then return end
    pcall(function()
        term.redirect(display)
        term.clear()
        term.setCursorPos(1,1)

        term.setTextColor(colors.yellow)
        term.setCursorPos(COL_LABEL, 1)
        term.write("========= FIRE CONTROL ========")

        term.setCursorPos(COL_LABEL, 2)
        if lastTargetId then
            term.setTextColor(colors.green)
            term.write("TGT: " .. lastTargetId:sub(1,8))
        else
            term.setTextColor(colors.red)
            term.write("TGT: --")
        end

        term.setCursorPos(COL_LABEL, 3)
        term.setTextColor(colors.gray)
        term.write("--------------------------------------------")

        local y_target = get_val(screenData, "yaw")
        local y_cur = currentYaw
        local y_dir = dir_char(y_target, y_cur)
        local y_ratio = y_target and y_cur and (1 - math.abs((y_target - y_cur + 540) % 360 - 180) / 30) or 0

        term.setCursorPos(COL_LABEL, 4)
        term.setTextColor(colors.white)
        term.write("YAW")
        write_val(COL_TGT_VAL, 4, y_target, "%5.1f", colors.cyan)
        term.setCursorPos(COL_DIR, 4)
        term.setTextColor(colors.yellow)
        term.write(y_dir)
        write_val(COL_CUR_VAL, 4, y_cur, "%5.1f", colors.lightGray)
        term.setCursorPos(COL_BAR, 4)
        if y_target ~= nil and y_cur ~= nil then
            term.setTextColor(colors.blue)
            term.write(bar(y_ratio))
        else
            term.setTextColor(colors.gray)
            term.write(bar(0))
        end

        local p_target = get_val(screenData, "pitch")
        local p_cur = currentPitch
        local p_dir = dir_char(p_target, p_cur)
        local p_ratio = p_target and p_cur and (1 - math.abs(p_target - p_cur) / 10) or 0

        term.setCursorPos(COL_LABEL, 5)
        term.setTextColor(colors.white)
        term.write("PIT")
        write_val(COL_TGT_VAL, 5, p_target, "%5.1f", colors.cyan)
        term.setCursorPos(COL_DIR, 5)
        term.setTextColor(colors.yellow)
        term.write(p_dir)
        write_val(COL_CUR_VAL, 5, p_cur, "%5.1f", colors.lightGray)
        term.setCursorPos(COL_BAR, 5)
        if p_target ~= nil and p_cur ~= nil then
            term.setTextColor(colors.blue)
            term.write(bar(p_ratio))
        else
            term.setTextColor(colors.gray)
            term.write(bar(0))
        end

        term.setCursorPos(COL_LABEL, 6)
        term.setTextColor(colors.gray)
        term.write("--------------------------------------------")

        term.setCursorPos(COL_LABEL, 7)
        term.setTextColor(colors.white)
        term.write("DIST:")
        write_val(7, 7, get_val(screenData, "dist"), "%6.1f m", colors.white)
        term.setCursorPos(18, 7)
        term.write("HDIF:")
        write_val(24, 7, get_val(screenData, "height_diff"), "%6.1f m", colors.white)

        term.setCursorPos(COL_LABEL, 8)
        term.setTextColor(colors.white)
        term.write("SPD:")
        write_val(7, 8, get_val(screenData, "speed"), "%6.1f m/s", colors.white)
        term.setCursorPos(18, 8)
        term.write("FIRE:")
        term.setCursorPos(24, 8)
        if fireMode == "off" then
            term.setTextColor(colors.red)
            term.write("   OFF")
        elseif fireMode == "track" then
            term.setTextColor(colors.yellow)
            term.write(" TRACK")
        else
            term.setTextColor(colors.green)
            term.write("   " .. (burstActive and "ON " or "WAIT"))
        end

        term.setCursorPos(COL_LABEL, 10)
        term.setTextColor(colors.gray)
        term.write("--------------------------------------------")

        term.setCursorPos(COL_LABEL, 11)
        term.setTextColor(colors.white)
        term.write("SYS:")
        term.setCursorPos(6, 11)
        local statuses = ""
        local function add_status(name, online)
            if online then
                statuses = statuses .. name .. "[OK] "
            else
                statuses = statuses .. name .. "[--] "
            end
        end
        add_status("CALC", check_online(calcTime))
        add_status("YAW", check_online(yawTime))
        add_status("PIT", check_online(pitchTime))
        term.write(statuses)

        term.redirect(term.native())
    end)
end

-- 主循环
while true do
    for _ = 1, 20 do
        local ok, msg = pcall(ws.receive, 0)
        if not ok then ws = nil break end
        if not msg then break end
        local ok_json, data = pcall(textutils.unserializeJSON, msg)
        if ok_json and data then
            if data.type == "solution" then
                screenData.yaw = data.data.yaw
                screenData.pitch = data.data.pitch
                screenData.dist = data.data.dist
                screenData.height_diff = data.data.height_diff
                screenData.speed = data.data.speed
                calcTime = os.clock()

                local dist = data.data.dist or 0
                if dist < SAFE_RANGE or dist > MAX_RANGE then
                    fireMode = "off"
                elseif dist <= FULL_RANGE then
                    fireMode = "full"
                elseif dist <= BURST_RANGE then
                    fireMode = "burst"
                else
                    fireMode = "track"
                end

                if fireMode == "burst" then
                    local now = os.clock()
                    if burstActive then
                        if now - burstTimer >= BURST_ON then
                            burstActive = false
                            burstTimer = now
                        end
                    else
                        if now - burstTimer >= BURST_OFF then
                            burstActive = true
                            burstTimer = now
                        end
                    end
                else
                    burstActive = false
                    burstTimer = 0
                end

                local onTarget = false
                if currentYaw and currentPitch and screenData.yaw and screenData.pitch then
                    local yawErr = (screenData.yaw + 180) % 360 - 180
                    local pitchErr = screenData.pitch - currentPitch
                    onTarget = math.abs(yawErr) < YAW_THRESHOLD and math.abs(pitchErr) < PITCH_THRESHOLD
                end

                local activate = false
                if onTarget then
                    if fireMode == "full" then
                        activate = true
                    elseif fireMode == "burst" and burstActive then
                        activate = true
                    end
                end
                redstone.setOutput(FIRE_SIDE, activate)

                if pingSendTime > 0 then
                    local delay = os.epoch("utc") - pingSendTime
                    logMsg("延迟", string.format("Ping: %d ms", delay))
                end
                logMsg("被动", string.format("RECV solution: yaw=%.1f err=%.1f fire=%s", screenData.yaw or 0, (screenData.yaw + 180) % 360 - 180, activate and "ON" or "OFF"))

            elseif data.type == "servo_angle" then
                if data.from_computer == "yaw" then
                    currentYaw = data.data.angle
                    yawTime = os.clock()
                elseif data.from_computer == "pitch" then
                    currentPitch = data.data.angle
                    pitchTime = os.clock()
                end
            end
        end
    end

    if not ws then connect() end

    local rawId = mon.getSelectedTrackId()
    local targetId = (rawId and rawId ~= "") and rawId or nil

    if targetId and targetId == lastTargetId and (os.clock() - lastSendTime) >= HEARTBEAT_INTERVAL then
        if ws then
            ws.send(textutils.serializeJSON({
                target_computer = "search_radar",
                type = "target_lock",
                data = { target_id = targetId }
            }))
            pingSendTime = os.epoch("utc")
            logMsg("主动", "SEND target_lock (heartbeat): " .. targetId)
        end
        lastSendTime = os.clock()
    end

    if targetId ~= lastTargetId then
        if targetId then
            if ws then
                ws.send(textutils.serializeJSON({
                    target_computer = "search_radar",
                    type = "target_lock",
                    data = { target_id = targetId }
                }))
                pingSendTime = os.epoch("utc")
                logMsg("主动", "SEND target_lock: " .. targetId)
            end
            lastSendTime = os.clock()
        else
            screenData = {}
            currentYaw = nil
            currentPitch = nil
            fireMode = "off"
            burstActive = false
            redstone.setOutput(FIRE_SIDE, false)
            if ws then
                ws.send(textutils.serializeJSON({ target_computer = "yaw", type = "cease" }))
                ws.send(textutils.serializeJSON({ target_computer = "pitch", type = "cease" }))
                ws.send(textutils.serializeJSON({ target_computer = "search_radar", type = "cease" }))
                logMsg("主动", "SEND cease to yaw/pitch/search_radar")
            end
        end
        lastTargetId = targetId
    end

    draw()
    sleep(0.02)
end