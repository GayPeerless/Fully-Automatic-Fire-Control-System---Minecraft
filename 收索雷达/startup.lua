-- 搜索雷达 (4号) 带日志限制
local RADAR_SIDE = "back"
local SERVER_URL = "ws://127.0.0.1:8765"
local VEHICLE_ID = "vehicle_01"
local COMPUTER_ID = "search_radar"

local LOG_FILE = "diag_4.txt"
local MAX_LOG_SIZE = 51200   -- 50 KB

local radar, ws

local function logMsg(tag, msg)
    if fs.exists(LOG_FILE) then
        if fs.getSize(LOG_FILE) > MAX_LOG_SIZE then
            fs.delete(LOG_FILE)
        end
    end
    local f = fs.open(LOG_FILE, "a")
    if f then
        f.writeLine(string.format("[%d] search_radar %s %s", os.epoch("utc"), tag, msg))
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
                        print("Search radar connected")
                        logMsg("主动", "CONNECTED")
                        return true
                    end
                end
            end
            w.close()
        end
        print("Search: reconnecting in 2s...")
        sleep(2)
    end
end

connect()
logMsg("主动", "STARTED")

local locked_id = nil
local last_lock_time = 0
local last_matched_log = 0

while true do
    local ok, msg = pcall(ws.receive, 0.2)
    if ok and msg then
        local ok_json, data = pcall(textutils.unserializeJSON, msg)
        if ok_json and type(data) == "table" then
            if data.type == "target_lock" and data.data and data.data.target_id then
                locked_id = data.data.target_id
                last_lock_time = os.clock()
                logMsg("被动", "RECV target_lock: " .. locked_id)
            elseif data.type == "cease" then
                locked_id = nil
                logMsg("被动", "RECV cease, lock cleared")
            end
        end
    elseif not ok then
        ws = nil
    end

    if locked_id and (os.clock() - last_lock_time) > 5 then
        locked_id = nil
        logMsg("主动", "LOCK_EXPIRED")
    end

    local pos, target = nil, nil
    local ok_pos, p = pcall(radar.getPosition)
    if ok_pos then pos = p end

    if locked_id and pos then
        local ok_tracks, tracks = pcall(radar.getTracks)
        if ok_tracks and type(tracks) == "table" then
            if tracks.position then tracks = {tracks} end
            for _, t in ipairs(tracks) do
                if t.id == locked_id then
                    target = t
                    if os.clock() - last_matched_log > 5 then
                        if t.position then
                            logMsg("主动", string.format("MATCHED %s at (%.1f, %.1f, %.1f)", t.id, t.position.x, t.position.y, t.position.z))
                        else
                            logMsg("主动", "MATCHED target: " .. t.id .. " (no position)")
                        end
                        last_matched_log = os.clock()
                    end
                    break
                end
            end
        end
    end

    if ws then
        local send_ok, err = pcall(function()
            ws.send(textutils.serializeJSON({
                target_computer = "commander",
                type = "target_data",
                data = {
                    target = target,
                    position = pos,
                    timestamp = os.epoch("utc")
                }
            }))
        end)
        if not send_ok then
            logMsg("主动", "SEND ERROR: " .. tostring(err))
            ws = nil
        end
    end

    if not ws then connect() end
    sleep(0.01)
end