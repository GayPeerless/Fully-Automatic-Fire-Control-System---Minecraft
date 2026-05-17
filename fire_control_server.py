import asyncio
import json
import websockets
import time
import math
import os

HOST = "0.0.0.0"
PORT = 8765
ALLOWED_VEHICLES = ["vehicle_01"]

clients = {}
state = {}

# 弹道模型参数
POLY_COEFF = [
    -0.000000574633,
    0.000179978532,
    -0.020775636630,
    1.073513563729,
    -22.354647999028,
]
ELEVATION_BIAS = 0.0
V0 = 150.0
GRAVITY = 9.8
AIR_RESIST = 0.99
DT = 0.05
AZ_ERROR_THRESHOLD = 2.0
EL_ERROR_THRESHOLD = 2.0
SAFE_RANGE = 15
DETECT_RANGE = 170
LOG_FILE = r"C:\Users\HCY7757\Desktop\fire_control.log"
MAX_LOG_SIZE = 51200  # 50 KB
HEIGHT_DIFF_OFFSET = -0.5

# 优化参数
VEL_SMOOTH = 0.5
TURN_SMOOTH = 0.35
MIN_SEND_INTERVAL = 0.05
MIN_TURN_CHANGE = 0.3

# 持久状态
last_vx = 0.0
last_vy = 0.0
last_vz = 0.0
filteredTurn = 0.0
last_sent_turn = None
last_sent_time = 0.0

def norm360(a):
    return a % 360

def ms_to_sec(ms):
    return ms / 1000.0

def log(msg):
    try:
        # 日志大小限制
        if os.path.exists(LOG_FILE) and os.path.getsize(LOG_FILE) > MAX_LOG_SIZE:
            os.remove(LOG_FILE)
        with open(LOG_FILE, "a", encoding="utf-8") as f:
            f.write(f"[{int(time.time()*1000)}] server {msg}\n")
    except:
        pass

def polyVal(dist):
    res = 0.0
    for c in POLY_COEFF:
        res = res * dist + c
    return res + ELEVATION_BIAS

async def handler(websocket):
    global last_vx, last_vy, last_vz, filteredTurn, last_sent_turn, last_sent_time
    client_info = None
    last_calc_time = 0

    try:
        msg = await asyncio.wait_for(websocket.recv(), timeout=5)
        data = json.loads(msg)
        if data.get("type") != "register":
            return
        vehicle_id = data.get("vehicle_id", "")
        computer_id = data.get("computer_id", "")
        if vehicle_id not in ALLOWED_VEHICLES:
            await websocket.send(json.dumps({"type": "register_reply", "status": "rejected"}))
            return
        if vehicle_id not in clients:
            clients[vehicle_id] = {}
        clients[vehicle_id][computer_id] = websocket
        client_info = (vehicle_id, computer_id)
        await websocket.send(json.dumps({"type": "register_reply", "status": "accepted"}))
        log(f"主动 REGISTER {vehicle_id}/{computer_id}")

        if vehicle_id not in state:
            state[vehicle_id] = {
                "searchPos": None, "searchTime": 0,
                "firePos": None, "fireTime": 0,
                "track": None, "trackTime": 0,
                "currentYaw": None, "yawTime": 0,
                "currentPitch": None, "pitchTime": 0
            }
        vs = state[vehicle_id]

        async for message in websocket:
            data = json.loads(message)
            msg_type = data.get("type", "")
            target = data.get("target_computer", "")

            # 转发
            if target:
                if target in clients[vehicle_id]:
                    await clients[vehicle_id][target].send(message)
                    log(f"转发 {msg_type} → {target}")
                else:
                    log(f"转发失败 {msg_type} → {target}")
            else:
                log(f"未转发 {msg_type} from {computer_id}")

            # 数据存储
            if msg_type == "target_data":
                ts = ms_to_sec(data.get("data", {}).get("timestamp", 0))
                if ts >= vs.get("searchTime", 0):
                    vs["searchPos"] = data.get("data", {}).get("position")
                    vs["track"] = data.get("data", {}).get("target")
                    vs["searchTime"] = ts
                    vs["trackTime"] = ts

            elif msg_type == "fire_pos":
                ts = ms_to_sec(data.get("data", {}).get("timestamp", 0))
                if ts >= vs.get("fireTime", 0):
                    vs["firePos"] = data.get("data", {})
                    vs["fireTime"] = ts

            elif msg_type == "servo_angle":
                comp = data.get("from_computer", "")
                ts = ms_to_sec(data.get("data", {}).get("timestamp", 0))
                if comp == "yaw" and ts >= vs["yawTime"]:
                    vs["currentYaw"] = data["data"]["angle"]
                    vs["yawTime"] = ts
                elif comp == "pitch" and ts >= vs["pitchTime"]:
                    vs["currentPitch"] = data["data"]["angle"]
                    vs["pitchTime"] = ts

            # 计算
            now = time.time()
            if (vs["searchPos"] and vs["firePos"] and vs["track"] and
                vs["searchTime"] > now - 0.5 and vs["fireTime"] > now - 0.5 and vs["trackTime"] > now - 0.5):
                if now - last_calc_time >= 0.01:
                    last_calc_time = now
                    searchPos = vs["searchPos"]
                    firePos = vs["firePos"]
                    track = vs["track"]
                    currentYaw = vs.get("currentYaw")
                    currentPitch = vs.get("currentPitch")

                    # 炮口指向
                    turretHeading = norm360(math.degrees(math.atan2(
                        firePos['x'] - searchPos['x'],
                        searchPos['z'] - firePos['z'])))

                    # 速度平滑
                    vx = track.get('velocity', {}).get('x', 0.0)
                    vy = track.get('velocity', {}).get('y', 0.0)
                    vz = track.get('velocity', {}).get('z', 0.0)
                    vx = last_vx + VEL_SMOOTH * (vx - last_vx)
                    vy = last_vy + VEL_SMOOTH * (vy - last_vy)
                    vz = last_vz + VEL_SMOOTH * (vz - last_vz)
                    last_vx, last_vy, last_vz = vx, vy, vz

                    # 炮口位置
                    heading_rad = math.radians(turretHeading)
                    dx = math.sin(heading_rad)
                    dz = -math.cos(heading_rad)
                    MUZZLE_OFFSET = 7.0
                    muzzleX = firePos['x'] + dx * MUZZLE_OFFSET
                    muzzleY = firePos['y']
                    muzzleZ = firePos['z'] + dz * MUZZLE_OFFSET

                    tx, ty, tz = track['position']['x'], track['position']['y'], track['position']['z']

                    dx_m = tx - muzzleX
                    dz_m = tz - muzzleZ
                    hDist_m = math.sqrt(dx_m**2 + dz_m**2)
                    tof = hDist_m / V0

                    tx += vx * tof
                    ty += vy * tof
                    tz += vz * tof

                    azWorld = norm360(math.degrees(math.atan2(tx - muzzleX, muzzleZ - tz)))
                    yawTarget = norm360(azWorld - turretHeading)
                    rawTurn = (yawTarget + 180) % 360 - 180

                    # turn 平滑
                    filteredTurn += TURN_SMOOTH * ((rawTurn - filteredTurn + 540) % 360 - 180)
                    turn = (filteredTurn + 180) % 360 - 180

                    # 俯仰
                    dx_h = tx - muzzleX
                    dz_h = tz - muzzleZ
                    hDist = math.sqrt(dx_h**2 + dz_h**2)
                    dy = ty - muzzleY
                    baseAngle = polyVal(hDist)
                    heightCorrection = math.degrees(math.atan2(dy, hDist))
                    elTarget = max(-5.0, min(45.0, baseAngle + heightCorrection))

                    height_diff = (ty - muzzleY) + HEIGHT_DIFF_OFFSET
                    speed = math.sqrt(vx**2 + vy**2 + vz**2)

                    fireCmd = False
                    if currentYaw is not None and currentPitch is not None:
                        yawErr = (yawTarget - currentYaw + 540) % 360 - 180
                        pitchErr = elTarget - currentPitch
                        onto = (abs(yawErr) < AZ_ERROR_THRESHOLD) and (abs(pitchErr) < EL_ERROR_THRESHOLD)
                        if SAFE_RANGE < hDist < DETECT_RANGE:
                            fireCmd = onto

                    if (last_sent_turn is None or
                        abs(turn - last_sent_turn) > MIN_TURN_CHANGE or
                        now - last_sent_time > MIN_SEND_INTERVAL):

                        result = {
                            "type": "solution",
                            "data": {
                                "yaw": yawTarget,
                                "targetYaw": azWorld,
                                "targetBearing": turn,  # 转发给6号机用于显示/计算
                                "pitch": elTarget,
                                "fire": fireCmd,
                                "dist": hDist,
                                "height_diff": height_diff,
                                "speed": speed,
                                "turn": turn
                            }
                        }
                        for comp in ("main", "yaw", "pitch"):
                            if comp in clients[vehicle_id]:
                                try:
                                    await clients[vehicle_id][comp].send(json.dumps(result))
                                except:
                                    pass
                        last_sent_turn = turn
                        last_sent_time = now
                        log(f"计算: yaw={yawTarget:.1f} turn={turn:.1f} pitch={elTarget:.1f} fire={fireCmd}")

    except websockets.exceptions.ConnectionClosed:
        pass
    finally:
        if client_info:
            v, c = client_info
            if v in clients and c in clients[v]:
                del clients[v][c]

async def main():
    async with websockets.serve(handler, HOST, PORT):
        await asyncio.Future()

asyncio.run(main())