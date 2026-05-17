import asyncio
import json
import websockets

async def test():
    uri = "ws://127.0.0.1:8765"
    async with websockets.connect(uri) as ws:
        # 注册
        register_msg = {
            "type": "register",
            "vehicle_id": "vehicle_01",
            "computer_id": "test_client"
        }
        await ws.send(json.dumps(register_msg))
        response = await ws.recv()
        print("注册回复:", response)

        # 发送火控计算请求
        fire_request = {
            "type": "fire_calc_request",
            "data": {
                "searchPos": {"x": -1991.5, "y": -59.5, "z": -984.5},
                "firePos": {"x": -1992.5, "y": -59.5, "z": -985.5},
                "target": {
                    "position": {"x": -1992, "y": -60, "z": -988},
                    "velocity": {"x": 0, "y": -0.078, "z": 0}
                },
                "currentAz": 126.0,
                "currentEl": 5.0,
                "mode": "auto"
            }
        }
        await ws.send(json.dumps(fire_request))
        response = await ws.recv()
        print("火控计算结果:", response)

asyncio.run(test())