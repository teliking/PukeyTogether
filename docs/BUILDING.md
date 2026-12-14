# 构建与发布

从仓库根目录执行命令。Windows 安装包和 Linux 服务端分别在对应平台构建。开发和自动化测试无需游戏本体，游戏内验证需要受支持的原版游戏。

## Windows 客户端与服务端

Windows x64，Python 3.12，包含 Tk 与 Windows PowerShell 5.1。构建工具按 SHA-256 校验 [UE4SS v4.0.0](https://github.com/UE4SS-RE/RE-UE4SS/releases/tag/v4.0.0)。离线时可将原始 `UE4SS_v4.0.0.zip` 放在 `vendor` 下。

```powershell
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements-build.txt
.\.venv\Scripts\python.exe -m unittest discover -s tests
.\.venv\Scripts\python.exe tools/build.py
.\.venv\Scripts\python.exe tools/smoke.py
```

产物在 `dist/`。给最后一条命令追加 `--game-exe "完整的游戏 Win64 Shipping EXE 路径"` 可在临时目录复制本机 EXE 并验证安装和还原。测试不会启动游戏或打包本体。

## Linux 独立服

构建独立服使用 Python 3.11 或 3.12、venv、对应的共享 libpython 和 binutils。产物仅打包服务端及通用说明文件，不打包本机配置或证书。

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements-server.txt pyinstaller==6.22.0
.venv/bin/python -m unittest discover -s tests -p test_dedicated.py
.venv/bin/python tools/build_linux.py
```

## 从源码运行服务端

只运行独立服可在 Python 3.11 或 3.12 环境中执行以下命令。默认在当前工作目录读取配置，也可以用 `--config` 指定路径。

```sh
python -m pip install -r requirements-server.txt
python src/Server.py --config server.json
```

## 代码结构

源码分布见 `mod/PukeyPvp/Scripts`（游戏逻辑与 UI）、`src/pukey_pvp`（联机协议及原版适配）、`src/Server.py`（托管入口）、`src/Installer.py` 与 `scripts/`（安装与还原）。

## GitHub Actions

在 [Build and release](https://github.com/teliking/PukeyTogether/actions/workflows/release.yml) 中选择 **Run workflow** 可手动构建。任务会保留两个平台的构建产物 14 天。手动运行不会创建 Release。

发布新版本时，在 [更新日志](../CHANGELOG.md) 顶部按已有格式增加当前版本的二级标题和说明。发布流程会把对应版本的小节写入 Release，找不到对应条目时会停止发布。再更新 `src/pukey_pvp/__init__.py` 的版本号、README 的下载链接和兼容性说明，确认两个平台的测试均通过。将代码推送至主分支后，给该提交创建并推送与版本号一致的标签。

```sh
version=$(python -c 'from src.pukey_pvp import VERSION; print(VERSION)')
git tag -a "v$version" -m "PukeyTogether v$version"
git push origin "v$version"
```

推送版本标签触发两个构建任务。只有两个任务都成功后，发布任务才会核对 SHA-256 并创建 GitHub Release。带连字符的版本号会标为预发布。请为修订版本使用新标签。

云端没有游戏本体。Windows 测试会从 Full 导出服务端，核对文件并连接三个测试客户端。Linux 测试会校验并解压发行包，运行其中的程序。真实游戏的安装、还原和联机操作需要另外验证。
