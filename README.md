# PukeyTogether

**《酒鬼女神的酒诡》非官方多人联机补丁**。在原版游戏里和朋友对战，两人上桌，最多六人观战。支持局域网开房和 Windows、Linux 独立服务器。

[下载预览版](https://github.com/teliking/PukeyTogether/releases/tag/v0.8.0-preview.1) · [更新日志](CHANGELOG.md) · [安装与联机](#快速开始) · [对战规则](#对战规则) · [开服指南](deploy/README.md) · [源码构建](docs/BUILDING.md) · [反馈问题](https://github.com/teliking/PukeyTogether/issues)

> [!IMPORTANT]
> 当前版本为 **v0.8.0-preview.1**，联机协议为 **10**。客户端仅适配 Windows x64 上的 Steam 版 **1.0.1**（构建 **27263398**）。旧版协议 9 无法加入新版房间。玩家、观众和服主请一起更新，或一起使用 [v0.7.0-preview.1](https://github.com/teliking/PukeyTogether/releases/tag/v0.7.0-preview.1)。

## 下载

**只想和朋友玩，下载 [Windows 客户端](https://github.com/teliking/PukeyTogether/releases/download/v0.8.0-preview.1/PukeyTogether-Client.exe) 即可。** 客户端也能创建临时局域网房间。独立服无需安装 Steam、游戏或 Python。

| 使用场景 | 下载文件 | 包含内容 |
| --- | --- | --- |
| 参加对战或观战 | [Client.exe](https://github.com/teliking/PukeyTogether/releases/download/v0.8.0-preview.1/PukeyTogether-Client.exe) | Windows 客户端安装、更新与还原 |
| 同一台电脑玩游戏和开服 | [Full.exe](https://github.com/teliking/PukeyTogether/releases/download/v0.8.0-preview.1/PukeyTogether-Full.exe) | 客户端和可导出的 Windows 独立服 |
| 用 Windows 托管 | [Server.exe](https://github.com/teliking/PukeyTogether/releases/download/v0.8.0-preview.1/PukeyTogether-Server.exe) | 独立服务端 |
| 用 Linux 托管 | [Server-linux-x86_64.tar.gz](https://github.com/teliking/PukeyTogether/releases/download/v0.8.0-preview.1/PukeyTogether-Server-linux-x86_64.tar.gz) | 独立服务端、配置示例和 systemd 服务 |

Windows 安装包未签名。请从本仓库的 [Releases](https://github.com/teliking/PukeyTogether/releases) 下载，可用 [SHA256SUMS.txt](https://github.com/teliking/PukeyTogether/releases/download/v0.8.0-preview.1/SHA256SUMS.txt) 核对文件。GitHub 自动生成的 Source code 压缩包仅供开发使用。

## 快速开始

### 1. 安装补丁

1. 关闭游戏。已安装其他 UE4SS 模组时，请先备份加载器和设置文件。
2. 双击 Client 或 Full，点击 **安装 / 更新客户端**。如未自动找到游戏，手动选择 Steam 游戏安装目录。
3. 从 Steam 启动游戏。在主菜单的 **新游戏** 下方选择 **多人游戏**。

### 2. 进入房间

| 连接方式 | 房主或服主 | 其他成员 |
| --- | --- | --- |
| 临时局域网房间 | 点击 **创建房间**，在房间信息里复制邀请地址 | 复制收到的 `pukey://` 地址，点击 **剪贴板加入房间** |
| 独立服务器 | 按[开服指南](deploy/README.md)启动服务，把地址和房间密码发给朋友 | 点击 **加入服务器**，输入地址及可选密码 |

独立服地址示例为 `192.168.1.10:38172` 或 `game.example.org:38172`。使用默认 TCP 端口 `38172` 时可省略端口号。跨网络联机需要玩家能直接访问服务器。本版不提供 Steam 中继或自动穿透。

### 3. 选人并开局

- **上桌**　房主在 **房间设置 → 选人** 中指定两人，或从在线成员中随机抽两人。房主也可以旁观。
- **准备**　两名玩家确认准备后，系统抽签决定首局第一轮谁先选杯。其他成员自动进入观战，也可以中途加入。
- **对战**　双方各自抽牌、出牌和选杯。已被拿走的酒杯不能再选。观众能看到公开牌桌和结算，看不到手牌与私人探查结果。
- **聊天**　按 `T` 或点击聊天按钮，消息显示在画面顶部。观众也能参与。
- **换人**　多人局结算后选择 **返回房间**，房主可重新指定玩家。探索与剧情仍为单人流程。

## 对战规则

**先出牌的人后选杯。** 例如甲方本轮先选杯，乙方就先出牌。下一轮双方交换，逆转效果只改变当前轮的选杯顺序。

| 阶段 | 操作 |
| --- | --- |
| 交替出牌 | 一次使用一张，每人每轮最多两张。完成查验、掷硬币等操作后再交给对方。取消使用不占次数。 |
| 跳过 | 点击原版 **对决** 跳过这次机会。连续两次跳过就开始选杯。对方出牌后你仍能回应。 |
| 强制结束 | 双杯双饮、错乱之钟、碎杯破局、呕吐之吻会结束使用者本轮的出牌机会。对方仍可以用完剩余次数。 |
| 轮流选杯 | 双方各选一杯后，再选额外的杯。例如甲方先手且有双杯，顺序为 **甲 → 乙 → 甲**。已选走的杯不能再选。 |
| 结算 | 双方同轮达到各自酒量上限时，比较各自超出上限的点数，超出较少者获胜。相同则平局，双方重新准备后加时。 |

加时从距酒量上限 1 点开始，禁用手牌。平局不计分。按 **T** 打开聊天，向上滚动可查看最近 24 次出牌和跳过记录。记录不包含查验目标或结果。

默认采用 **三局两胜**，同一系列赛每局的首轮先手轮换。修改酒量、手牌上限、赛制、擂台开关或更换上桌玩家会重置比分。单独调整房间容量不影响比分。

### 操作时间与断线

- 每次出牌有 **30 秒**，超时跳过。弃牌有 **30 秒**，超时补齐未选数量并确认。
- 正式选杯与技能选杯每次 **20 秒**。超时只会从可用目标中随机选择，双杯的第二次选择重新计时。
- 酒组、临时规则、硬币等选择有 **20 秒**。超时优先选择费用较低的选项，硬币停在当时的画面。聊天和打开房主管理不会暂停倒计时。
- 无法操作的动画、结算和检测到断线时暂停计时。短暂掉线请保持游戏开启，连回原房间后继续操作。甲方游戏进程退出后无法重建原版牌桌。

### 本地战绩

从 **多人游戏 → 本地战绩** 查看最近 30 局，选中一局后可逐轮查看最近 16 轮的出牌顺序、已公开的饮酒记录和醉酒度变化。观战不计入个人战绩。记录保存在游戏 Win64 目录下的 `ue4ss/Mods/PukeyPvp/bridge/battle-history.json`。

统计按首轮抽签或轮换指定的选杯顺序分组，展示胜率和局末平均醉酒度，平局计入局数，加时单独保留记录。出牌与未出牌轮分别计算「对方醉酒度增量减去你的增量」，正数表示本轮对方增量更大。这项统计也受酒组和规则影响，不能单独衡量卡牌强度。

## 房间设置

| 设置 | 默认值 | 可选范围 |
| --- | --- | --- |
| 房间人数（含房主和观众） | 4 | 2～8 |
| 擂台赛 | 关闭 | 开启后胜者留桌，按候场顺序换人 |
| 赛制 | 三局两胜 | 三局两胜、一局定胜负 |
| 酒量上限 | 19 | 15、19、25、30 |
| 基础手牌上限 | 4 | 3～6 |

开启 **擂台赛** 后，观众按候场顺序挑战。单局胜负或三局两胜的冠军确定后，胜者留桌，第一名候场者接替败方，败方排到队尾。平局、系列赛未结束或无人候场时不换人。返回房间后由上桌的两人重新准备，房主仍可手动指定人选。

在开局前或结算后修改设置，双方需重新准备。原版手牌加成和对局中的酒量变化仍然生效。

房主可在大厅或牌桌左下角打开 **房主管理**，执行禁言、解除禁言、移出成员、转让房主或提前结束本局。移出观众不影响对战。移出上桌玩家或结束本局时不计胜负。

## 常见问题

<details>
<summary>房主离开后，其他人还能继续玩吗？</summary>

独立服由第一位加入者管理。房主离开时由其他在线成员接管，服务器地址保持不变。对战玩家掉线后有约 45 秒重连时间，超时该局作废。

临时局域网房间需要房主保持在线。请先转让，再退出。交接成功后需要重新复制邀请地址。如果原房主仍在桌上，请先打完或结束本局。

</details>

<details>
<summary>连接超时或提示证书已更改怎么办？</summary>

确认各端版本一致、服务端已启动、填写的地址和 TCP 端口可达。朋友不能用你电脑上的 `127.0.0.1` 连接你的服务器。

独立服使用 TLS，客户端首次成功连接后按地址记录证书。如果证书变更，请先向服主核对新指纹。确认无误后，在游戏 Win64 目录的 `ue4ss/Mods/PukeyPvp/bridge/servers/` 下仅移除报错中指定的 `.sha256` 文件，再重新连接。

</details>

<details>
<summary>怎样卸载或回退？</summary>

退出游戏，在安装器中点击 **还原上次安装**。备份保存在游戏 Win64 目录的 `pukey-pvp-backups` 中。还原会恢复最近一次安装前的文件。若此前已有旧版补丁，还原后会回到旧版。

</details>

## 联机范围与隐私

请只与信任的玩家和服主联机。甲方客户端执行原版对战规则，服务端管理房间并转发数据，处理过程中可以接触乙方私有状态。客户端编号没有绑定 Steam 身份。临时局域网房间使用明文 TCP。

提交 [Issue](https://github.com/teliking/PukeyTogether/issues) 时请附上补丁版本、游戏构建号、连接方式、所在席位及复现步骤。请勿上传密码、邀请地址、`server.json`、`server.pem` 或完整的 `bridge` 目录。

## 开发与致谢

- [对战兼容性与实测范围](docs/COMPATIBILITY.md)
- [构建、测试和发布](docs/BUILDING.md) · [GitHub Actions](https://github.com/teliking/PukeyTogether/actions/workflows/release.yml)
- [游戏内 Lua 脚本](mod/PukeyPvp/Scripts) · [联机协议与适配](src/pukey_pvp) · [服务端入口](src/Server.py)
- [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) 和 [json.lua](https://github.com/rxi/json.lua) 保留各自的 MIT 许可声明。

本项目与游戏开发商和发行商无隶属关系。发行包不含游戏本体、游戏资源、存档或 Steamworks SDK。
