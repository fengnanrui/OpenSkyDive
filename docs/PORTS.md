# OpenSkyDive 开发与验证

三端使用各自的系统控件、授权机制和输入接口。macOS 使用 Swift，Windows 使用 C#，Android 使用 Java。Windows 与 Android 共用[模型操作协议](../Ports/shared/instructions.txt)，分别校验当前窗口和操作目标。运行安装包不需要开发工具或测试中继。

## macOS

在 Apple 芯片的 Mac 上，使用包含 Swift 和相应系统框架的近期 Xcode 工具链。从仓库根目录执行以下命令。

```bash
OPENSKYDIVE_SIGNING_IDENTITY=- ./build.sh
./test.sh
./test.sh --local-model
./advanced.sh voice-input
```

输出为 `.build/OpenSkyDive.app`。临时签名只用于开发。更新长期使用的本机版本时，用相同证书指纹替换 `-`，保留原有内部标识符。系统仍可能重新询问权限。最低运行版本为 macOS 14。本机语言模型需要 macOS 26 或更高版本及已可用的系统模型，本机图像推理还需对应的新系统能力。

`voice-input` 使用本机合成的音频文件。要测试公开网页，可在 Git 忽略的 `.env.local` 中配置 `OPENAI_API_KEY` 与 `OPENAI_MODEL`，再执行 `./research.sh stories`。此项访问公开网站并调用付费服务。不要把密钥写进源代码、测试输出或安装包。

## Windows

在 Windows 11 的交互式桌面使用系统 .NET Framework 4.8 和 64 位 C# 编译器。从仓库根目录运行以下命令。

```bat
Ports\windows\build.cmd test
.build\ports\OpenSkyDive.exe
```

省略 `test` 时只构建应用和安装器，并验证安装器包含的程序版本。安装器 `.build\ports\OpenSkyDive-Setup.exe` 经确认后写入当前用户的 `%LOCALAPPDATA%\Programs\OpenSkyDive` 并创建开始菜单快捷方式。发布文件名为 `OpenSkyDive-Windows-Setup.exe`。应用不申请管理员权限。语音依赖系统中可用的识别语言和语音包。

## Android

使用 JDK 17、Android SDK Platform 36、Build Tools 36.0.0、Bash 和 zip。构建机可通过 `ANDROID_HOME` 和 `JAVA_HOME` 指定已有工具。应用最低版本为 Android 12。窗口截图需要 Android 14 或更高版本。

```bash
Ports/android/build.sh test
adb -s "$SERIAL" install -r .build/ports/OpenSkyDive.apk
adb -s "$SERIAL" install -r .build/ports/OpenSkyDiveChecks.apk
adb -s "$SERIAL" shell am start -S -W -n app.openskydive.checks/app.openskydive.agent.Fixture
adb -s "$SERIAL" shell am instrument -w app.openskydive.checks/app.openskydive.agent.Checks
```

先把 `SERIAL` 设为独立测试设备的序列号。测试程序只接收指定测试窗口。验证真实跨应用操作时，单独安装应用，在系统设置中按需开启其无障碍服务。操作系统可能限制侧载应用的权限。

默认构建和 `test` 使用开发证书。发行构建执行 `Ports/android/build.sh release`，读取 `.build/signing/android-release.p12` 和 `.build/signing/android-release.pass`。缺少发行身份时会中止。请单独加密备份这两个文件，清理缓存时保留签名目录。切勿将它们提交或发布。开发签名和发行签名不能互相覆盖更新。

## 运行边界

Windows 和 Android 的无密钥指令使用“动作 控件名”，例如 `读取 Timer`、`填写 Draft=示例`、`点击 Preview`、`下滚 Scroll`。需目标控件提供对应动作。同名可操作控件会阻止执行。开启模型后，两端默认最多执行 20 步，长任务最多 100 步，一小时到期。每轮发送最近至多 12 条记录。换窗口前显示并沿用至多 3 条。页面标签与图像可能含有个人信息，请核对分享范围。

界面变化只能说明观察到响应。模型给出的结论、文字回读和业务是否成功应分别判断。网页地址无法读取、跨域嵌入、内容动态刷新、权限弹窗或窗口被遮挡都可能导致任务中止。Windows 和 Android 的读图、绘制路径和自动化范围受单个窗口限制。对不可识别的按钮和手势会保留确认。

## 0.9.0 验证记录

| 环境 | 自动检查与安装包 | 真实应用或公开网站 |
| --- | --- | --- |
| macOS · Apple 芯片 | 159 项检查，含本机模型读取大窗口第 80 个控件。合成语音另有 6 项通过。已检查应用签名和 DMG 完整性 | 在 Python 官网定位成功案例，4 步到达文章。网页独立回读确认标题为 Python on Arm: 2025 Update |
| Windows 11 虚拟机 | 23 项通过。已验证安装器内程序和独立 EXE 一致，启动 EXE 完成练习并回读 | 系统计算器分三段得到 8、31、93，再以 93 为起点得到 31、24、48。Edge 在 Python 标准库文档中导航和滚动，定位 abs() 的首句说明 |
| Android 16 临时模拟器 | 24 项通过。另用发行 APK 验证安装、同签更新、授权后的浮条、按名称启动应用、切换时钟标签和停止 | 系统时钟输入 2 分 45 秒并回读，未启动计时。系统 WebView 浏览 Python 教程，找到 for 循环示例并读出 cat 3 和 window 6 |

真实模型任务使用 `gpt-6.3-astra`。Mac 通过应用的会话和网页执行逻辑直连服务，网页检查另用文档内容核实答案。Windows 和 Android 使用受限测试中继调用模型，复用了产品的规划解析、窗口读取和操作逻辑。中继只处理选定的公开页面和测试数据，密钥留在宿主机。Android 网页点击由测试驱动发送触摸事件。早期测试对链接名称和读取操作限制过窄，调整后从现场状态继续验证。

上述测试不覆盖两端从正式设置页到云端服务的完整链路、Windows 实际写入开始菜单、真机麦克风、整小时连续运行、任意登录网站和所有绘图场景。请在非敏感窗口试用。
