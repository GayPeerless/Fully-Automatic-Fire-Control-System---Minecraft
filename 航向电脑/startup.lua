-- 航向伺服 (2号) 最终版：待机直接归零（机械零点），工作 PID 跟踪
local MOTOR_SIDE = "bottom"
local BEARING_SIDE = "right"
local SERVER_URL = "ws://127.0.0.1:8765"
local VEHICLE_ID = "vehicle_01"
local COMPUTER_ID = "yaw"

-- 控制参数
local DEADZONE = 1.5            -- 工作状态 PID 死区
local MAX_RPM = 32
local Kp = 0.3
local Ki = 0.03
local Kd = 0.2
local MAX_INTEGRAL = 15

-- 待机归零参数（来自 zero.lua）
local ZERO_DEADZONE = 0.3       -- 归零死区（更精细）
local ZERO_KP = 0.3             -- 归零比例系数
local ZERO_MAX_RPM = 8          -- 归零最大转速

local motor, bearing, ws
local LOG_FILE = "diag_2.txt"
local MAX_LOG_SIZE = 51200

local function logMsg(tag, msg)
    if fs.exists(LOG_FILE) then
        if fs.getSize(LOG_FILE) > MAX_LOG_SIZE then fs.delete(LOG_FILE) end
    end
    local f = fs.open(LOG_FILE, "a")
    if f then
        f.writeLine(string.format("[%d] yaw %s %s", os.epoch("utc"), tag, msg))
        f.close()
    end
end

-- 初始化外设
while not motor do motor = peripheral.wrap(MOTOR_SIDE); if not motor then sleep(1) end end
while not bearing do bearing = peripheral.wrap(BEARING_SIDE); if not bearing then sleep(1) end end

local function getAngle()
    return bearing.getTargetAngle()   -- 直接返回轴承原始角度，范围 -180~180
end

local function wrap180(angle)
    while angle > 180 do angle = angle - 360 end
    while angle <= -180 do angle = angle + 360 end
    return angle
end

-- WebSocket 连接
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
                        print("Yaw servo connected")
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
            if data.type == "solution" and data.data and data.data.turn ~= nil then
                local cur = getAngle()
                targetAngle = wrap180(cur + data.data.turn)
                setStatus(100)
                logMsg("被动", string.format("RECV turn=%.1f → target=%.1f (cur=%.1f)", data.data.turn, targetAngle, cur))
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

    local cur = getAngle()
    local err = 0
    local motorRunning = false
    local rpm = 0

    if status == 0 then
        -- 待机归零：完全采用 zero.lua 的比例控制，回到轴承机械零点 (raw = 0)
        local raw = cur
        err = -raw   -- 需要转动的角度

        if math.abs(err) < ZERO_DEADZONE then
            motor.stop()
        else
            rpm = err * ZERO_KP
            if rpm > ZERO_MAX_RPM then rpm = ZERO_MAX_RPM
            elseif rpm < -ZERO_MAX_RPM then rpm = -ZERO_MAX_RPM
            elseif math.abs(rpm) < 1 then rpm = err > 0 and 1 or -1 end
            motor.setSpeed(-rpm)   -- 方向与 zero.lua 保持一致
            motorRunning = true
        end
    else
        -- 工作状态：PID 跟踪目标角度
        err = wrap180(targetAngle - cur)
        if math.abs(err) < DEADZONE then
            motor.stop()
            integral = 0
            lastErr = 0
        else
            integral = integral + err
            if integral > MAX_INTEGRAL then integral = MAX_INTEGRAL
            elseif integral < -MAX_INTEGRAL then integral = -MAX_INTEGRAL end
            local derivative = err - lastErr
            rpm = Kp * err + Ki * integral + Kd * derivative
            if rpm > MAX_RPM then rpm = MAX_RPM
            elseif rpm < -MAX_RPM then rpm = -MAX_RPM
            elseif math.abs(rpm) < 1 then rpm = err > 0 and 1 or -1 end
            motor.setSpeed(rpm)   -- 工作状态的方向（已修正）
            motorRunning = true
            lastErr = err
        end
    end

    -- 电机状态变化日志
    if motorRunning ~= lastMotorActive then
        if motorRunning then
            logMsg("主动", string.format("MOTOR START target=%.1f cur=%.1f err=%.1f", targetAngle, cur, err))
        else
            logMsg("主动", string.format("MOTOR STOP target=%.1f cur=%.1f err=%.1f", targetAngle, cur, err))
        end
        lastMotorActive = motorRunning
    end

    -- 定期跟踪日志
    local now = os.clock()
    if (status == 100 or (status == 0 and math.abs(cur) > ZERO_DEADZONE)) and (now - lastLogTime) >= 0.5 then
        logMsg("主动", string.format("TRACK target=%.1f cur=%.1f err=%.1f rpm=%.1f", targetAngle, cur, err, rpm))
        lastLogTime = now
    end

    -- 发送原始角度给主控（轴承机械零点 = 车体正前方）
    local send_ok, send_err = pcall(function()
        if ws then
            ws.send(textutils.serializeJSON({
                target_computer = "main",
                type = "servo_angle",
                from_computer = "yaw",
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