# OpenSkyDive 三端使用和验收

## 当前支持

| 能力 | macOS | Windows | Android |
| --- | --- | --- | --- |
| 原生入口 | SwiftUI 与 AppKit | WinForms | Activity 和无障碍悬浮条 |
| 无密钥体验 | 内置演示和可用时的 Apple 本机模型 | 练习窗口、本机单条控件指令 | 练习页面、本机单条控件指令 |
| 模型自由规划 | Apple 本机模型、Chat Completions 和 Responses | HTTPS Chat Completions | HTTPS Chat Completions |
| 实际操作范围 | 授权窗口、跨应用切换、Edge、视觉与鼠标等 | 单一可见窗口的具名 UIA 控件 | 一个前台窗口中公开给无障碍服务的控件 |
| 语音 | 听写与 Live Talk | Windows 单次识别，需要语音包 | 设备支持时使用本机单次识别 |
| 暂停和停止 | 界面、快捷键与语音 | 界面，助手窗口有焦点时 Esc 停止 | 浮条按钮，切换目标窗口时结束 |
| 模型凭据 | 可选登录钥匙串 | 当前进程内存 | 当前页面和进行中的任务 |

Windows 和 Android 尚无全双工对话、视觉模型、坐标鼠标操作、跨窗口拖动、Edge 专用接口、自由绘图或小时级长任务。窗口标题变化、特殊渲染、网页跨进程控件、无名称按钮及安全输入界面都可能导致停止或读不到目标。尚未在 Windows 10、实体 Android 手机、不同厂商的无障碍服务或真实麦克风上验收新端。所有构建输出均在 `.build/` 下。源码公开不代表二进制已签发或已上架。

## macOS

继续使用 `Tandem.app` 和 `local.tandem.mac`，以保留原有安装、签名和钥匙串的对应关系。详见[现有 macOS 说明](../README.md#启动)。可运行 `./test.sh --local-model` 验证本机模型，`./advanced.sh voice-input` 使用本机合成语音文件，不采集现场声音。常规构建用 `./build.sh` 和已有签名身份。`TANDEM_SIGNING_IDENTITY=- ./build.sh` 提供临时构建，会替换项目内的旧构建副本。临时签名不适合覆盖已授权的安装。

## Windows

需要 64 位 Windows 与 .NET Framework 4.8，使用系统的 C# 编译器、WinForms、UI Automation 和 System.Speech。从仓库根目录在命令提示符执行以下命令。

```bat
Ports\windows\build.cmd
.build\ports\OpenSkyDive.exe
```

1. 保持“本机练习”，输入短句，再按回车。第二个练习窗口会被填写、预览和回读，不访问网络。
2. 操作其他应用时，先打开目标窗口。点击“刷新窗口”，选择标题。保证目标窗口可见且保持原有权限级别。工具不会申请管理员权限。
3. 本机指令按控件名称精确匹配。自由描述可在“模型设置”里填写地址、模型和密钥。开启外部模型后，“共享所选窗口控件并执行”会将本次任务和该窗口的可用控件名称交给所选服务。
4. 语音按钮只在点击后调用本机识别。练习和本机指令识别后直接执行，云端请求仍需确认分享范围。未配置识别器时可以直接打字。

运行 `Ports\windows\build.cmd test` 可在交互式 Windows 会话构建并运行独立的测试窗口。需等窗口自动关闭。Windows 产物是未做发行签名的 .NET 程序。

## Android

需要 Android 12 或更新系统。使用 JDK 17、Android SDK Platform 36、Build Tools 36.0.0、Bash 和 zip。在 macOS 上已验证构建，无需 Gradle。其他构建机需设置 `JAVA_HOME` 和 `ANDROID_HOME`。

```bash
Ports/android/build.sh
```

输出 `.build/ports/OpenSkyDive.apk`。脚本在 `.build/android-home` 生成本机测试证书，证书使用公开的测试口令。该证书只用于开发构建，不要把它用于正式发行、上传到公共仓库或与他人共享。清除该目录后重新生成的证书无法覆盖原测试包。

1. 在授权测试设备安装 APK。选择“本机练习”可以在应用内填写并核对预览，无需任何特殊权限。
2. 操作其他应用前，在“模型与权限”阅读数据说明，再自行选择是否进入系统无障碍设置开启 OpenSkyDive。系统可能限制侧载应用使用此功能。应用不会自动开通或尝试绕过系统限制。
3. 输入任务，点击“选择应用”，再切换到要操作的应用。核对浮条里的包名和模型主机，按“开始”或“共享并开始”。如需结束，可按“停止”。服务关闭后无法操作其他应用。
4. 语音入口需要系统提供本机语音识别服务和麦克风授权。识别到最终文字后进入选定应用的流程。没有本机识别器的设备仍可打字。

### 模拟器验收

以下命令只对自己准备的独立测试模拟器执行。`SERIAL` 替换为它的 ADB 序列号。测试 APK 与应用分开，测试用例只接受指定测试包。测试通过 Android 的 UiAutomation 加载真实节点，复用产品的 Screen、Plan 和 Runner。它不打开系统无障碍开关，也没有验证正式服务的悬浮条、系统授权界面或厂商后台保活。

```bash
Ports/android/build.sh test
adb -s "$SERIAL" install -r .build/ports/OpenSkyDive.apk
adb -s "$SERIAL" install -r .build/ports/OpenSkyDiveChecks.apk
adb -s "$SERIAL" shell am start -S -W -n app.openskydive.checks/app.openskydive.agent.Fixture
adb -s "$SERIAL" shell am instrument -w app.openskydive.checks/app.openskydive.agent.Checks
```

## Windows 和 Android 的指令边界

- 留空密钥使用本地模式。可用 `读取 Preview`、`点击 Preview`、`填写 Draft=山间旅行`、`下滚 Scroll` 与 `上滚 Scroll`。也支持 `read`、`press`、`replace`、`scrollDown`、`scrollUp`。控件必须存在、唯一且支持该操作。普通文本和按钮读的是可见名称，不会返回编辑框内的原文。
- 配置完整的 HTTPS 地址，路径以 `/chat/completions` 结尾。模型需要返回单个 JSON 对象，协议见[共同提示词](../Ports/shared/instructions.txt)。最多调用 11 次，最多执行 10 步。每次仅执行当前可用的一项操作。暂停会使旧请求和待批准动作失效，恢复时重新读取。已经交给系统的动作无法撤销。
- 操作外部应用时，读取和滚动自动执行，点击与覆盖文本需要复核。应用拒绝对密码框操作，执行前复查窗口与控件，输入后回读本地字段。按钮引起的画面变化只算观察证据，模型答复和真实业务完成情况应分别判断。
- 默认不保存密钥，不跟随模型接口重定向。模型请求包含任务、可见标签、控件角色、能力、空值状态与历史摘要。编辑值、窗口运行时标识与截图不会作为独立字段发送。标签也可能包含私密内容，过滤规则无法识别所有敏感信息，请只在信任的模型和可分享的页面中使用。

## 真实模型复验

[测试中继](../Tools/fixture_model.py)只接受独立测试应用的三个已知控件和固定任务。它在宿主机向 OpenAI 发出三次 API 请求，可能产生费用。API 密钥和模型名通过宿主机环境变量 `OPENAI_API_KEY` 与 `OPENAI_MODEL` 提供。不要在命令参数、代码或测试机填写密钥。正常运行应用不需要中继。

1. Windows 先构建 `build.cmd test`，保证虚拟机和宿主机看到同一份项目目录，且 `.build/ports/fixture` 为空。宿主机运行 `python3 Tools/fixture_model.py`，再在 Windows 运行 `.build\ports\Checks.exe --model-fixture`。
2. Android 使用新的测试模拟器，完成上面的两个 APK 安装和 Fixture 启动，保证测试应用的外部文件目录无上一次的请求与回复。宿主机运行 `python3 Tools/fixture_model.py --emulator "$SERIAL"`，再从另一终端运行 `adb -s "$SERIAL" shell am instrument -w -e fixture yes app.openskydive.checks/app.openskydive.agent.Checks`。
3. 测试程序只对已知测试窗口执行“填写 Juniper”和“预览”，并逐步核对真实控件。每轮都将新的节点快照交给模型，最后检查模型答复与实际文本。两次复验应使用不同的空测试目录。测试不覆盖应用设置页到 HTTPS 服务的原生网络连接，不访问真实登录账号。

## 本轮结果

- macOS 的 159 项检查通过，包括 Apple 本机模型在大窗口中读取第 80 个控件。六项合成语音检查通过。项目内临时签名构建通过验证，未替换机器上已安装的应用。
- Windows 11 通过 14 项常规检查。另行启动实际 EXE，调用练习按钮并读取到最终预览。Android 16 模拟器通过 17 项常规检查，并完成安装、冷启动、英文及中文预览和未授权引导。
- 同一个云端模型分别完成两个系统的“填写、预览、回答”三步测试。Windows 输入框编号为 3，Android 为 1。中继没有将模型密钥复制到测试机。Windows 虚拟机已恢复挂起，Android 测试设备已移除。
