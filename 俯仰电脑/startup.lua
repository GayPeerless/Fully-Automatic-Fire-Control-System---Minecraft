-- 俯仰伺服 (3号) : 物理映射最终版 + 可调偏置
local MOTOR_SIDE = "left"
local BEARING_SIDE = "bottom"
local SERVER_URL = "ws://127.0.0.1:8765"
local VEHICLE_ID = "vehicle_01"
local COMPUTER_ID = "pitch"

-- ===== 可调偏置 =====
local PITCH_BIAS = 1.0      -- ★ 正值=抬炮，负值=压炮，补偿系统固定偏差

-- ===== 逻辑限位（上正下负）=====
local PITCH_MIN = -5.0
local PITCH_MAX = 90.0

-- ===== PID 参数 =====
local DEADZONE = 0.5
local MAX_RPM = 32
local MAX_INTEGRAL = 15
local Kp = 0.6
local Ki = 0.03
local Kd = 0.15
local KP_HIGH = 0.8
local KP_LOW = 0.35
local ERR_THRESHOLD = 10.0

-- 待机归零
local ZERO_DEADZONE = 0.3
local ZERO_KP = 0.3
local ZERO_MAX_RPM = 8

local motor, bearing, ws
local LOG_FILE = "diag_3.txt"
local MAX_LOG_SIZE = 51200

local function logMsg(tag, msg)
    if fs.exists(LOG_FILE) then
        if fs.getSize(LOG_FILE) > MAX_LOG_SIZE then fs.delete(LOG_FILE) end
    end
    local f = fs.open(LOG_FILE, "a")
    if f then
        f.writeLine(string.format("[%d] pitch %s %s", os.epoch("utc"), tag, msg))
        f.close()
    end
end

while not motor do motor = peripheral.wrap(MOTOR_SIDE); if not motor then sleep(1) end end
while not bearing do bearing = peripheral.wrap(BEARING_SIDE); if not bearing then sleep(1) end end

-- ===== 物理→逻辑映射（上抬=负，下压=正 → 上正下负）=====
local function getLogicalAngle()
    local raw = bearing.getTargetAngle()
    return -raw
end

-- ===== 限位保护（逻辑坐标系）=====
local function limitOk(err)
    local cur = getLogicalAngle()
    if cur >= PITCH_MAX and err > 0 then return false end
    if cur <= PITCH_MIN and err < 0 then return false end
    return true
end

-- ===== WebSocket =====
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
                        print("Pitch servo connected")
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

connect()
logMsg("主动", "STARTED")

local status = 0
local targetAngle = 0
local integral = 0
local lastErr = 0
local lastMotorActive = false
local lastLogTime = 0

local function resetPID()
    integral = 0
    lastErr = 0
end

local function setStatus(newStatus)
    if newStatus ~= status then
        logMsg("主动", string.format("STATUS %d -> %d", status, newStatus))
        status = newStatus
        resetPID()
    end
end

while true do
    -- 接收消息
    local ok, msg = pcall(ws.receive, 0.2)
    if ok and msg then
        local ok_json, data = pcall(textutils.unserializeJSON, msg)
        if ok_json and data then
            if data.type == "solution" and data.data and data.data.pitch ~= nil then
                -- P服下发的逻辑角度 + 可调偏置
                targetAngle = math.max(PITCH_MIN, math.min(PITCH_MAX, data.data.pitch + PITCH_BIAS))
                setStatus(100)
                logMsg("被动", string.format("RECV pitch=%.1f + bias=%.1f → target=%.1f", data.data.pitch, PITCH_BIAS, targetAngle))
            elseif data.type == "cease" then
                setStatus(0)
                targetAngle = 0
                logMsg("被动", "RECV cease, zeroing")
            end
        end
    elseif not ok then
        logMsg("主动", "WS receive error, reconnecting")
        ws = nil
    end

    local cur = getLogicalAngle()
    local err = 0
    local motorRunning = false
    local rpm = 0

    if status == 0 then
        -- 待机归零到逻辑 0°
        err = -cur
        if math.abs(err) < ZERO_DEADZONE then
            motor.stop()
        else
            if not limitOk(err) then
                motor.stop()
                logMsg("主动", "LIMIT REACHED at zeroing")
            else
                rpm = err * ZERO_KP
                if rpm > ZERO_MAX_RPM then rpm = ZERO_MAX_RPM
                elseif rpm < -ZERO_MAX_RPM then rpm = -ZERO_MAX_RPM
                elseif math.abs(rpm) < 1 then rpm = err > 0 and 1 or -1 end
                motor.setSpeed(-rpm)
                motorRunning = true
            end
        end
    else
        -- 工作：PID 跟踪逻辑目标角度
        err = targetAngle - cur
        if math.abs(err) < DEADZONE then
            motor.stop()
            integral = 0
            lastErr = 0
        else
            if not limitOk(err) then
                motor.stop()
                integral = 0
                lastErr = 0
                logMsg("主动", "LIMIT REACHED")
            else
                integral = integral + err
                if integral > MAX_INTEGRAL then integral = MAX_INTEGRAL
                elseif integral < -MAX_INTEGRAL then integral = -MAX_INTEGRAL end
                local derivative = err - lastErr
                local Kp_now = (math.abs(err) > ERR_THRESHOLD) and KP_HIGH or KP_LOW
                rpm = Kp_now * err + Ki * integral + Kd * derivative
                if rpm > MAX_RPM then rpm = MAX_RPM
                elseif rpm < -MAX_RPM then rpm = -MAX_RPM
                elseif math.abs(rpm) < 1 then rpm = err > 0 and 1 or -1 end
                motor.setSpeed(-rpm)
                motorRunning = true
                lastErr = err
            end
        end
    end

    -- 日志
    if motorRunning ~= lastMotorActive then
        if motorRunning then
            logMsg("主动", string.format("MOTOR START target=%.1f cur=%.1f err=%.1f", targetAngle, cur, err))
        else
            logMsg("主动", string.format("MOTOR STOP target=%.1f cur=%.1f err=%.1f", targetAngle, cur, err))
        end
        lastMotorActive = motorRunning
    end

    local now = os.clock()
    if (status == 100 or (status == 0 and math.abs(cur) > ZERO_DEADZONE)) and (now - lastLogTime) >= 0.5 then
        logMsg("主动", string.format("TRACK target=%.1f cur=%.1f err=%.1f rpm=%.1f", targetAngle, cur, err, rpm))
        lastLogTime = now
    end

    -- 发送逻辑角度给主控
    local send_ok, send_err = pcall(function()
        if ws then
            ws.send(textutils.serializeJSON({
                target_computer = "main",
                type = "servo_angle",
                from_computer = "pitch",
                data = { angle = cur, timestamp = os.epoch("utc") }
            }))
        end
    end)
    if not send_ok then
        logMsg("主动", "SEND error: " .. tostring(send_err))
        ws = nil
    end

    if not ws then connect() end
    sleep(0.02)
end