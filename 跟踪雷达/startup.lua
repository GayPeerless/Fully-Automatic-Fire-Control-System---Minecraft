-- 跟踪雷达 (5号) 带日志限制
local RADAR_SIDE = "back"
local SERVER_URL = "ws://127.0.0.1:8765"
local VEHICLE_ID = "vehicle_01"
local COMPUTER_ID = "track_radar"

local LOG_FILE = "diag_5.txt"
local MAX_LOG_SIZE = 51200

local radar, ws

local function logMsg(tag, msg)
    if fs.exists(LOG_FILE) then
        if fs.getSize(LOG_FILE) > MAX_LOG_SIZE then
            fs.delete(LOG_FILE)
        end
    end
    local f = fs.open(LOG_FILE, "a")
    if f then
        f.writeLine(string.format("[%d] track_radar %s %s", os.epoch("utc"), tag, msg))
        f.close()
    end
end

while not radar do
    radar = peripheral.wrap(RADAR_SIDE)
    if not radar then sleep(1) end
end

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
                        print("Track radar connected")
                        logMsg("主动", "CONNECTED")
                        return true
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

while true do
    local ok_pos, pos = pcall(radar.getPosition)
    if ok_pos and pos and ws then
        local ok, err = pcall(function()
            ws.send(textutils.serializeJSON({
                target_computer = "commander",
                type = "fire_pos",
                data = {
                    x = pos.x,
                    y = pos.y,
                    z = pos.z,
                    timestamp = os.epoch("utc")
                }
            }))
        end)
        if ok then
            logMsg("主动", string.format("SENT fire_pos: x=%.1f y=%.1f z=%.1f", pos.x, pos.y, pos.z))
        else
            logMsg("主动", "SEND ERROR: " .. tostring(err))
            ws = nil
        end
    end

    if not ws then connect() end
    sleep(0.05)
end