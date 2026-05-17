# 全自动火控系统 v0.1.0

这是一个面向《你好，新蒸程！》整合包的 ComputerCraft 外置火控系统。系统通过游戏内多台 CC 电脑采集雷达、伺服与主控信息，再交给外部 Python WebSocket 服务器完成数据转发、弹道解算和开火判断。

作者：B 站 UP 主「蛋长 play」。如果这个项目帮到了你，欢迎给原作者三连和关注。

教程视频：[【你好！新蒸程】没有火控系统的高炮不是好高炮：全自动火控教程](https://www.bilibili.com/video/BV1rvLp6rENC/?share_source=copy_web&vd_source=87db0647cdc8092f8fb86bc714a235be)

## 适用环境

- 整合包：你好，新蒸程！
- 主要相关 Mod：机械动力、航空学、火炮、CC&A、雷达
- 运行环境：Windows + Python 3
- Python 依赖：`websockets`

## 工作原理

系统由外部 Python 服务端和游戏内 CC 电脑组成：

- Python 服务端监听 `0.0.0.0:8765`，负责注册各台电脑、转发消息、缓存最新状态、计算航向/俯仰解算结果。
- 主控电脑读取雷达锁定目标，向搜索雷达下发锁定目标 ID，并在显示器上显示目标、距离、速度、角度和系统状态。
- 搜索雷达获取自身坐标和锁定目标数据，并把目标位置、速度等数据上传给服务端。
- 跟踪雷达上传火炮/炮台参考坐标，用于服务端计算炮台朝向和炮口位置。
- 航向电脑接收服务端下发的转向量，使用 PID 控制航向伺服，并回传当前航向角。
- 俯仰电脑接收服务端下发的俯仰角，使用 PID 控制俯仰伺服，并回传当前俯仰角。

当距离处于安全范围内、航向和俯仰误差满足阈值时，主控电脑会按照距离自动选择停火、连续开火、点射或仅跟踪模式。

## 文件结构

```text
.
├── README.md
├── fire_control_server.py          # Python WebSocket 服务端和火控解算
├── run_server.bat                  # Windows 一键启动脚本
├── test_client.py                  # 简单 WebSocket 测试客户端
├── computercraft-server.toml       # CC HTTP/WebSocket 访问规则
├── 主控电脑/startup.lua             # 主控、显示和开火逻辑
├── 收索雷达/startup.lua             # 搜索雷达脚本，文件夹名保持原包命名
├── 跟踪雷达/startup.lua             # 火炮/炮台坐标上报脚本
├── 航向电脑/startup.lua             # 航向伺服 PID 控制
└── 俯仰电脑/startup.lua             # 俯仰伺服 PID 控制
```

## 安装依赖

在项目目录中打开终端，安装 Python WebSocket 依赖：

```powershell
python -m pip install websockets
```

如果系统里同时装了多个 Python 版本，也可以尝试：

```powershell
py -m pip install websockets
```

## 部署步骤

### 1. 搭建游戏内结构

先按照教程视频搭建炮台、雷达、显示器、伺服和 CC 电脑结构。每台游戏内电脑第一次放置后，先开机并输入：

```lua
id
```

记下电脑 ID。然后输入：

```lua
edit test
```

创建并保存一个临时文件，让存档目录中生成对应电脑文件夹。

### 2. 放置 CC 脚本

进入存档的 ComputerCraft 电脑目录，例如：

```text
你好，新蒸程！正式版 V1.1.0\saves\新的世界\computercraft\computer
```

里面的数字文件夹对应游戏内电脑 ID。删除刚才创建的临时文件，把本项目中对应文件夹里的 `startup.lua` 放入对应电脑目录即可。

建议对应关系如下：

| 游戏内电脑 | 放入脚本 |
| --- | --- |
| 主控电脑 | `主控电脑/startup.lua` |
| 搜索雷达电脑 | `收索雷达/startup.lua` |
| 跟踪雷达电脑 | `跟踪雷达/startup.lua` |
| 航向伺服电脑 | `航向电脑/startup.lua` |
| 俯仰伺服电脑 | `俯仰电脑/startup.lua` |

只需要放入 `startup.lua` 文件，不要把整个文件夹复制进去。

### 3. 配置 CC WebSocket 权限

把项目根目录的 `computercraft-server.toml` 放入存档的 `serverconfig` 目录，例如：

```text
你好，新蒸程！正式版 V1.1.0\saves\新的世界\serverconfig
```

当前配置允许 CC 电脑访问本机 `127.0.0.1:8765`：

```toml
[[http.rules]]
host = "127.0.0.1"
port = 8765
action = "allow"

[[http.rules]]
host = "*"
action = "deny"
```

如果进入存档后配置文件被整合包补全出 `max_websockets` 等选项，请把最大 WebSocket 数量调大，例如 `24`。这个值不是固定要求，只要高于同时运行的 CC Lua 程序数量即可。

### 4. 启动 Python 服务端

双击：

```text
run_server.bat
```

出现下面提示时，表示服务端已启动：

```text
正在运行 fire_control_server.py ...
```

也可以手动运行：

```powershell
python fire_control_server.py
```

### 5. 启动游戏内电脑

推荐启动顺序：

1. 两台雷达电脑
2. 航向电脑、俯仰电脑
3. 主控电脑

主控显示器出现 `FIRE CONTROL` 界面，并且 `SYS` 中的 `CALC`、`YAW`、`PIT` 陆续显示 `OK`，说明通信和解算基本正常。

## 关键参数

### 服务端参数

在 `fire_control_server.py` 中可以调整：

- `PORT`：WebSocket 端口，默认 `8765`
- `ALLOWED_VEHICLES`：允许注册的载具 ID，默认 `vehicle_01`
- `POLY_COEFF`：弹道俯仰多项式参数
- `ELEVATION_BIAS`：服务端俯仰补偿
- `V0`：炮弹初速估计
- `SAFE_RANGE`：最小安全距离
- `DETECT_RANGE`：最大允许开火/解算距离
- `AZ_ERROR_THRESHOLD`、`EL_ERROR_THRESHOLD`：航向和俯仰误差阈值

### 主控开火策略

在 `主控电脑/startup.lua` 中可以调整：

- `SAFE_RANGE`：小于该距离停火
- `FULL_RANGE`：连续开火距离上限
- `BURST_RANGE`：点射距离上限
- `MAX_RANGE`：超过该距离仅跟踪或停火
- `BURST_ON`、`BURST_OFF`：点射开启/间隔时间
- `YAW_THRESHOLD`、`PITCH_THRESHOLD`：允许开火的角度误差

### 伺服参数

在 `航向电脑/startup.lua` 和 `俯仰电脑/startup.lua` 中可以调整 PID 参数：

- `Kp`、`Ki`、`Kd`：PID 参数
- `DEADZONE`：伺服停止死区
- `MAX_RPM`：最大转速
- `ZERO_DEADZONE`、`ZERO_KP`、`ZERO_MAX_RPM`：待机归零参数
- `PITCH_BIAS`：俯仰固定偏置，正值抬炮，负值压炮

## 日志

- 游戏内 CC 电脑会在对应电脑目录写入 `diag_*.txt`，日志超过约 `50 KB` 会自动清空重写。
- Python 服务端默认日志路径为 `C:\Users\HCY7757\Desktop\fire_control.log`。如果你的 Windows 用户名不同，建议在 `fire_control_server.py` 中修改 `LOG_FILE`。

## 常见问题

### 电脑无法连接服务端

- 确认 `run_server.bat` 或 `python fire_control_server.py` 已经启动。
- 确认 CC 配置允许访问 `127.0.0.1:8765`。
- 如果 Python 服务端和 Minecraft 服务端不在同一台机器，请把各个 `startup.lua` 中的 `SERVER_URL` 改成 Python 服务端所在机器的 IP。
- 确认 Windows 防火墙没有拦截 Python。

### 主控没有解算结果

- 确认搜索雷达已经锁定目标。
- 确认搜索雷达和跟踪雷达都能获取 `getPosition()`。
- 确认服务端窗口没有报错。
- 确认各台电脑的 `VEHICLE_ID` 一致，默认都是 `vehicle_01`。

### 取消锁定后炮台乱转

当前版本在特定情况下取消锁定目标可能出现乱转。通常重新锁定目标，再取消锁定可以恢复。

### 提前量不明显

系统仍可能存在约 `100 ms` 延迟，这大概率受游戏和 CC 运行机制限制。高速目标下，提前量效果可能不明显或失效。

## 二次修改提示

如果要改炮台结构、坐标关系或弹道模型，请先确认理解服务端和各台电脑之间的数据流。弹道多项式可以用原作者提供的 `gun.py` 生成后填入 `fire_control_server.py` 的 `POLY_COEFF`。

## 致谢

感谢 B 站 UP 主「蛋长 play」制作本火控系统和教程。
