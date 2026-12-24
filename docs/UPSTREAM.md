# 上游代码对照

本次以四个仓库的 `main` 快照为准。提交前又核对了四个远端分支的 HEAD。只读 Git 对象，未执行来自上游的安装器或代理。下表“源码行”包括测试、脚本、前端模板、注释与空行，不是生产逻辑的净行数。

| 仓库与固定提交 | 源码文件 | 源码行 | 其他文本行 | 重点 |
| --- | ---: | ---: | ---: | --- |
| [OpenSky](https://github.com/StoicEnso/opensky-computer-use/tree/3318dc3f524a0be303ec8a36352f60fb3176b80a) | 116 | 14,430 | 5,043 | 交还控制、操作取消、可访问性读取预算 |
| [Freefall](https://github.com/walidboulanouar/freefall/tree/75d63e7e1f99df2296146b94af78bedbc91690fe) | 685 | 160,884 | 198,436 | 重复动作、Windows UIA、密码边界、本机语音 |
| [Steelman Labs open-skydive](https://github.com/Steelman-Labs/open-skydive/tree/62e4c2442c878ee4d99da22e854316488d9fe279) | 66 | 22,162 | 1,027 | 早期对话压缩、语音断句与授权分离 |
| [openskydive/skydive](https://github.com/openskydive/skydive/tree/8050420ea75d7b5515e9187decbaf9e8e4dfdc2b) | 0 | 0 | 57 | 只有介绍、SVG 与 PNG，没有可移植的应用实现 |

共 867 个源码文件、197,476 行。其他文本包括文档、配置、锁文件和数据。所有 UTF-8 文本共 402,039 行，均生成逐行指纹和主题索引。人工细读范围是下述关键路径。自动扫描不代表逐行人工审计，无法确认所有上游功能和漏洞。Steelman Labs 的 `dexter` 是单独的子模块，主仓只记录指向 `12c36012` 的引用。OpenAI 的 [Skydive 公开说明](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows)用于交互比较。上述第三方仓库不代表 OpenAI 源码。

## 怎样迁移到本项目

| 上游实现 | 选择与落点 | 可以复现的检查 |
| --- | --- | --- |
| OpenSky [用户接管](https://github.com/StoicEnso/opensky-computer-use/blob/3318dc3f524a0be303ec8a36352f60fb3176b80a/Native/Sources/OpenSkyDaemon/CooperationController.swift#L24-L58)和[停止时废弃旧操作](https://github.com/StoicEnso/opensky-computer-use/blob/3318dc3f524a0be303ec8a36352f60fb3176b80a/Native/Sources/OpenSkyDaemon/SafetyController.swift#L16-L64) | Mac 沿用任务标识和人工接管。Windows 的 [Agent](../Ports/windows/Agent.cs) 取消旧请求，Android 的 [Runner](../Ports/android/java/Runner.java) 在暂停、停止和恢复时废弃旧回调。两端都先复查目标再执行。 | 停在已批准到执行之间，等待后核对字段未改变。修改字段后批准，操作应被取消。 |
| OpenSky [观察预算](https://github.com/StoicEnso/opensky-computer-use/blob/3318dc3f524a0be303ec8a36352f60fb3176b80a/Native/Sources/OpenSkyDaemon/AXObservationBudget.swift#L3-L13) | [Windows](../Ports/windows/Desktop.cs) 与 [Android](../Ports/android/java/Screen.java) 分别限制遍历节点数、深度和时间，最多向模型提供 60 个具名控件。预算在相邻节点间检查，无法强行结束一次阻塞的系统调用。 | 检查不同进程、不同窗口与密码字段的排除行为。 |
| Freefall [重复序列](https://github.com/walidboulanouar/freefall/blob/75d63e7e1f99df2296146b94af78bedbc91690fe/src/freefall/brain/loop.py#L2378-L2389) | Mac [Runtime](../Sources/Runtime.swift) 额外检测连续两轮没有验证结果的短序列。按应用、窗口、路径、控件标签和实际动作判定，忽略变化的编号。滚动例外。Windows 和 Android 只在画面改变时允许重试同方向滚动。 | 改变控件编号后重复 A、B 两轮，第三轮开始时停止。同名控件在其他窗口不被误拦。 |
| Freefall [UIA 动作选择](https://github.com/walidboulanouar/freefall/blob/75d63e7e1f99df2296146b94af78bedbc91690fe/clients/windows/src/uia.rs#L307-L349)、[密码保护](https://github.com/walidboulanouar/freefall/blob/75d63e7e1f99df2296146b94af78bedbc91690fe/src/freefall/safety/gate.py#L2097-L2114) | Windows 查找目标已声明的 Invoke、Value 和 Scroll 模式，Android 检查系统动作列表。拒绝密码框及其子树。原生操作失败即停止，不补发鼠标动作。 | 两端的独立测试窗口均有受保护输入框。执行后检查真实内容、不可见字段和外发数据。 |
| Steelman Labs [上下文前缀压缩](https://github.com/Steelman-Labs/open-skydive/blob/62e4c2442c878ee4d99da22e854316488d9fe279/src/open_skydive/agent/conversation.py#L102-L120)和[取消摘要任务](https://github.com/Steelman-Labs/open-skydive/blob/62e4c2442c878ee4d99da22e854316488d9fe279/src/open_skydive/agent/compression.py#L32-L53) | Mac 长任务本地统计较早操作，附上最近八步，完整记录仍供防重复检查。摘要不含历史字段值，也没有额外的模型调用。 | 16 步时检查计数、上下文大小和完整记录，达到 100 步时检查上限。 |
| Steelman Labs [语音与授权分开](https://github.com/Steelman-Labs/open-skydive/blob/62e4c2442c878ee4d99da22e854316488d9fe279/src/open_skydive/voice/endpoint.py#L66-L108) | 新端只处理最终转写，语音不能批准一个待复核动作。Mac 继续使用已有的合成输入回归。 | Mac 的轻声、静音、切换声道和停止测试。新端未实录验收。 |

## 复现索引

使用 Python 3 和 Git，在仓库根目录执行以下命令。每个副本要包含表中的固定提交，无需检出文件。运行脚本只读取本地 Git 数据。

```bash
mkdir -p .build/refs
for repo in StoicEnso/opensky-computer-use walidboulanouar/freefall Steelman-Labs/open-skydive openskydive/skydive; do
  git clone --no-checkout --single-branch --branch main "https://github.com/$repo.git" ".build/refs/${repo##*/}"
done
python3 Tools/inspect_main.py .build/refs
```

[脚本](../Tools/inspect_main.py) 输出 `files.tsv` 和 `lines.tsv`。用前者查路径、对象 ID、行数和主题计数，用后者查行号、行指纹和主题。主题基于关键词，可能遗漏同义表达或匹配注释。需要核对实际含义时，用 `git -C 目录 show 提交:路径` 回看上下文。仓库只提交复查工具和设计记录，不提交上游文件或索引缓存。
