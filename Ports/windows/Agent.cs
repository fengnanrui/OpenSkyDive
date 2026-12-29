using System;
using System.IO;
using System.Linq;
using System.Drawing;
using System.Collections.Generic;
using System.Speech.Recognition;
using System.Speech.Synthesis;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace OpenSkyDive {
    internal sealed class Practice : Form {
        internal readonly TextBox field=new TextBox { AccessibleName="Draft", Dock=DockStyle.Top };
        internal readonly Label result=new Label { Text="Waiting", Dock=DockStyle.Top, Height=55 };
        internal Practice() {
            Text="OpenSkyDive · Local practice"; ClientSize=new Size(360,170); Padding=new Padding(18);
            Font=new Font("Segoe UI",11);
            var apply=new Button { Text="Preview", AccessibleName="Preview", Dock=DockStyle.Top, Height=36 };
            apply.Click+=(s,e)=>result.Text="Preview: "+field.Text;
            Controls.AddRange(new Control[]{result,apply,field});
        }
    }
    internal sealed class Agent : Form {
        internal readonly TextBox goal=Box("Request","Try OpenSkyDive");
        readonly TextBox endpoint=Box("HTTPS endpoint","https://api.openai.com/v1/chat/completions");
        readonly TextBox model=Box("Model","gpt-4.1-mini"),key=Box("API 密钥","");
        readonly ComboBox targets=new ComboBox { DropDownStyle=ComboBoxStyle.DropDownList };
        readonly TextBox status=new TextBox { Multiline=true, ReadOnly=true, ScrollBars=ScrollBars.Vertical,
            BackColor=Color.White, BorderStyle=BorderStyle.None, AccessibleName="任务状态" };
        readonly Button run=Btn("执行"),pause=Btn("暂停"),stop=Btn("停止"),mic=Btn("语音"),approve=Btn("允许这一步");
        readonly Button refresh=Btn("刷新"),config=Btn("模型设置"),launch=Btn("打开应用");
        readonly CheckBox extended=new CheckBox {Text="长任务 · 100 步",AutoSize=true};
        Reading reading;
        readonly CheckBox draft=new CheckBox {Text="将答案写入本地记事本草稿",AutoSize=true,Enabled=false};
        readonly CheckBox pick=new CheckBox {Text="区域点选",AutoSize=true,Enabled=false};
        readonly CheckBox documents=new CheckBox {Text="跨页阅读",AutoSize=true};
        readonly CheckBox vision=new CheckBox {Text="窗口图像",AutoSize=true};
        readonly CheckBox talk=new CheckBox {Text="连续对讲",AutoSize=true};
        readonly Button picture=Btn("看图"),save=Btn("加密保存"),forget=Btn("清除");
        readonly Panel options=new Panel{Visible=false};
        CancellationTokenSource session;
        TaskCompletionSource<bool> decision;
        SpeechRecognitionEngine voice;
        TalkGrammar grammar;
        SpeechSynthesizer speaker;
        Visual pendingImage;
        int[] pendingPath;
        DateTime deadline;
        string previouslySpoken="",priorCue="";
        DateTime priorUntil;
        DateTime echoUntil;
        Prompt currentPrompt;
        internal static bool Echo(string text,string spoken) {
            if(String.IsNullOrWhiteSpace(text) || String.IsNullOrEmpty(spoken))return false;
            string phrase=Compact(text);
            return phrase.Length>0 && Compact(spoken).IndexOf(phrase,StringComparison.OrdinalIgnoreCase)>=0;
        }
        static string Compact(string text) {
            return System.Text.RegularExpressions.Regex.Replace(text,@"[\s\p{P}]","")
                .Replace("繼續","继续").Replace("執行","执行");
        }
        void Quiet() {
            if(speaker==null || currentPrompt==null)return;
            currentPrompt=null;
            echoUntil=DateTime.UtcNow.AddMilliseconds(650);
            speaker.SpeakAsyncCancelAll();
        }
        bool restoring;
        Target previous;
        string pausedGoal;
        internal Practice practice;
        bool suspended;
        internal string Status {get{return status.Text;}}
        internal bool Idle {get{return session==null;}}
        static Button Btn(string name) { return new Button { Text=name,FlatStyle=FlatStyle.System }; }
        static TextBox Box(string name,string value) {return new TextBox {AccessibleName=name,Text=value};}
        void Put(Control view,int x,int y,int w,int h) {view.SetBounds(x,y,w,h); Controls.Add(view);}
        internal Agent() {
            Text="OpenSkyDive"; Font=new Font("Segoe UI",10); BackColor=Color.White;
            StartPosition=FormStartPosition.CenterScreen; FormBorderStyle=FormBorderStyle.FixedDialog;
            MaximizeBox=false; AutoScaleMode=AutoScaleMode.Dpi; ClientSize=new Size(560,276);
            Put(targets,18,18,260,32);Put(refresh,284,15,57,32);Put(launch,348,15,93,32);Put(config,447,15,95,32);
            goal.Font=new Font("Segoe UI",13); Put(goal,18,61,432,35); Put(mic,457,58,85,36);
            Put(run,18,110,234,36); Put(pause,260,110,75,36); Put(stop,342,110,75,36); Put(approve,424,110,118,36);
            Put(status,18,160,450,105);Put(picture,472,157,70,34);picture.Visible=false;
            Put(options,18,276,524,262);
            picture.Click+=(s,e)=>{if(pendingImage!=null) pendingImage.Preview(pendingPath);};
            key.UseSystemPasswordChar=true;
            int y=0;
            foreach(var field in new[]{endpoint,model,key}) {
                var label=new Label {Text=field.AccessibleName}; label.SetBounds(0,y+4,160,30);
                field.SetBounds(162,y,355,30);
                options.Controls.AddRange(new Control[]{label,field}); y+=38;
            }
            var hint=new Label{Text="云端接收任务、所选窗口的控件名称及历史。窗口图像会在发送前预览。仅在本机保存密钥，修改地址后需重新输入。"};
            hint.SetBounds(0,115,518,60);options.Controls.Add(hint);
            extended.SetBounds(0,181,146,28);vision.SetBounds(157,181,110,28);talk.SetBounds(275,181,112,28);
            documents.SetBounds(391,181,119,28);
            draft.SetBounds(217,220,292,30);options.Controls.Add(draft);
            options.Controls.Add(documents);
            pick.SetBounds(410,148,110,28);
            hint.Text="云端接收任务、控件名与步骤。选区模式会持续分享局部图。";hint.Height=32;
            options.Controls.Add(pick);
            documents.CheckedChanged+=(s,e)=>{draft.Enabled=pick.Enabled=documents.Checked;Mode();};
            pick.CheckedChanged+=(s,e)=>Mode();
            vision.CheckedChanged+=(s,e)=>Mode();
            save.SetBounds(0,220,108,32);forget.SetBounds(119,220,86,32);
            options.Controls.AddRange(new Control[]{extended,vision,talk,save,forget});
            save.Click+=(s,e)=>{
                try {Profile.Save(endpoint.Text.Trim(),model.Text.Trim(),key.Text.Trim());status.Text="已用当前 Windows 账户加密保存。";}
                catch{status.Text="保存失败，请检查地址、密钥和模型。";}
            };
            forget.Click+=(s,e)=>{
                try{Profile.Clear();key.Clear();status.Text="已移除本机配置。";}catch{status.Text="无法清除配置。";}
            };
            config.Click+=(s,e)=>{options.Visible=!options.Visible;ClientSize=new Size(ClientSize.Width,options.Visible?options.Bottom+10:options.Top);};
            targets.SelectedIndexChanged+=(s,e)=>Mode();
            key.TextChanged+=(s,e)=>Mode();
            endpoint.TextChanged+=(s,e)=>{if(!restoring)key.Clear();Mode();};
            goal.KeyDown+=(s,e)=>{ if(e.KeyCode==Keys.Enter && run.Enabled) { e.SuppressKeyPress=true; run.PerformClick(); }};
            refresh.Click+=(s,e)=>Reload();
            launch.Click+=async(s,e)=>{
                if(session!=null || suspended)return;
                launch.Enabled=false;
                try {
                    Launch.ByName(goal.Text);
                    await Task.Delay(1200);
                    if(IsDisposed || session!=null || suspended)return;
                    Reload();status.Text="已请求打开应用，请从上方选择目标窗口。";
                }catch(Exception){status.Text="输入完整的开始菜单应用名，再点打开应用。重名应用请手动打开。";}
                finally{if(!IsDisposed)launch.Enabled=session==null && !suspended;}
            };
            run.Click+=(s,e)=>Start();
            pause.Click+=(s,e)=>{if(suspended) Start(); else Cancel(true);};
            stop.Click+=(s,e)=>Cancel(false);
            approve.Click+=(s,e)=>{ if(decision!=null) {approve.Visible=false;decision.TrySetResult(true);} };
            mic.Click+=(s,e)=>{if(voice!=null){EndVoice();Busy(session!=null || suspended);}else Listen();};
            FormClosing+=(s,e)=>Cancel(false);
            KeyPreview=true;
            KeyDown+=(s,e)=>{if(e.KeyCode==Keys.Escape)Cancel(false);};
            targets.Items.Add("本机练习 · 不联网"); targets.SelectedIndex=0;
            try{
                restoring=true;
                var profile=Profile.Load();
                if(profile!=null){endpoint.Text=profile[0];model.Text=profile[1];key.Text=profile[2];}
            }catch{status.Text="无法恢复加密配置。可在模型设置中重新保存。";}finally{restoring=false;}
            Shown+=(s,e)=>{foreach(var item in Target.Windows())targets.Items.Add(item);};
            goal.SelectAll();
            Busy(false);
        }
        void Reload() {
            targets.Items.Clear(); targets.Items.Add("本机练习 · 不联网");
            foreach(var t in Target.Windows()) targets.Items.Add(t);
            targets.SelectedIndex=0;
            status.Text="选择要操作的窗口。只读取所选窗口。";
        }
        void Mode() {
            bool cloud=targets.SelectedIndex>0 && key.TextLength>0;
            run.Text=cloud?"共享所选窗口控件并执行":"本机执行";
            if(documents.Checked){
                if(pick.Checked){
                    run.Text="预览点选区域";
                    status.Text="在指令中用引号标出可逆选项或图例。分享所选区域及后续画面，最多四次。";return;
                }
                if(vision.Checked){
                    run.Text="预览网页图";
                    status.Text="仅分析预览的单张网页图，包含可见的嵌入内容。请避开私人信息。";return;
                }
                run.Text="共享文档并阅读";
                try{status.Text="首页将填写并搜索指令中的关键词。分享标题、路径、正文摘录与笔记至 "+Planner.Endpoint(endpoint.Text.Trim()).Authority+"。自动打开同站文档链接，最多 48 页。";}
                catch{status.Text="请检查模型地址。";}
                return;
            }
            if(cloud) {
                try { status.Text="本次将任务、所选控件名称和步骤记录发往 "+Planner.Endpoint(endpoint.Text.Trim()).Authority+"。请确认收件方，避开私人窗口。"; }
                catch {status.Text="请在模型设置里检查 HTTPS 地址。";}
                return;
            }
            status.Text=targets.SelectedIndex==0 ? "本机练习 · 输入一句话，自动填写并预览。无需密钥。" :
                "本机指令 · 读取 名称 / 点击 名称 / 填写 名称=文本 / 下滚 名称。自由描述请在模型设置里填写密钥。";
        }
        void Busy(bool active) {
            if(grammar!=null)grammar.Request(session!=null || suspended);
            run.Enabled=mic.Enabled=refresh.Enabled=config.Enabled=targets.Enabled=goal.Enabled=options.Enabled=!active;
            launch.Enabled=!active;
            pause.Enabled=active && session!=null; stop.Enabled=active || voice!=null;
            approve.Visible=decision!=null && !decision.Task.IsCompleted;
            if(voice!=null) {mic.Enabled=true;mic.Text="结束语音";}
            else mic.Text="语音";
            if(suspended && session==null){pause.Enabled=true;targets.Enabled=refresh.Enabled=goal.Enabled=true;}
            if(!active || suspended){picture.Visible=false;pendingImage=null;pendingPath=null;}
            pause.Text=suspended?"继续":"暂停";
        }
        void EndVoice() {
            grammar=null;
            if(speaker!=null){speaker.SpeakAsyncCancelAll();speaker.Dispose();speaker=null;}
            previouslySpoken=priorCue="";priorUntil=DateTime.MinValue;currentPrompt=null;echoUntil=DateTime.MinValue;
            var old=voice; voice=null;
            if(old!=null) {
                try {old.RecognizeAsyncCancel();}catch(InvalidOperationException) {}
                old.Dispose();
            }
        }
        void Say(string text) {
            if(voice==null || speaker==null)return;
            try {
                Quiet();
                priorCue=previouslySpoken;priorUntil=echoUntil;
                previouslySpoken=text.Length>180?text.Substring(0,180):text;
                currentPrompt=new Prompt(previouslySpoken);
                speaker.SpeakAsync(currentPrompt);
            }catch(InvalidOperationException){}
        }
        internal static string Transport(string words,bool final) {
            var p=System.Text.RegularExpressions.Regex.Replace(
                words.Trim().TrimEnd('。','!','.','！',',','，','?','？').Trim().Replace("繼續","继续").Replace("暫停","暂停").Replace("執行","执行").ToLowerInvariant(),@"^(请|麻烦|please\s+)\s*","");
            if(new[]{"stop","stop now","cancel","停止","停一下","别动","取消","结束任务"}.Contains(p))return "stop";
            if(new[]{"pause","wait","暂停","等一下","等等","先暂停","稍等一下","hold on"}.Contains(p))return "pause";
            if(final && new[]{"resume","continue","继续","继续执行"}.Contains(p))return "resume";
            return "";
        }
        // Short controls competed with open dictation in the Windows speech
        // engine. Change modes at an audio boundary, never by opening a second
        // microphone. An explicit prefix still allows spoken corrections.
        internal sealed class TalkGrammar {
            readonly SpeechRecognitionEngine engine;
            readonly DictationGrammar dictation=new DictationGrammar();
            readonly Grammar controls,correction;
            bool requested;
            internal TalkGrammar(SpeechRecognitionEngine recognizer) {
                engine=recognizer;
                var culture=engine.RecognizerInfo.Culture;
                engine.LoadGrammar(dictation);
                var lang=culture.TwoLetterISOLanguageName;
                if(lang!="zh" && lang!="en")return;
                var words=new GrammarBuilder{Culture=culture};
                words.Append(lang=="zh"
                    ? new Choices("暂停","继续","停止","继续执行","请暂停","请停止","停一下","取消","等一下","等等","结束任务","别动","先暂停","稍等一下","确认")
                    : new Choices("pause","continue","resume","stop","please pause","please stop","stop now","cancel","wait","hold on","approve"));
                controls=new Grammar(words){Priority=100,Enabled=false};
                var edit=new GrammarBuilder{Culture=culture};
                edit.Append(lang=="zh"?"改成":"change to");
                edit.AppendDictation();
                correction=new Grammar(edit){Enabled=false};
                engine.LoadGrammar(controls);
                engine.LoadGrammar(correction);
                engine.RecognizerUpdateReached+=(s,e)=>SetMode((bool)e.UserToken);
            }
            internal void Request(bool active) {
                if(requested==active || controls==null)return;
                requested=active;
                try{engine.RequestRecognizerUpdate(active);}
                catch(InvalidOperationException){requested=!active;}
            }
            internal void SetMode(bool active) {
                if(controls==null)return;
                if(active){controls.Enabled=true;correction.Enabled=true;}
                dictation.Enabled=!active;
                if(!active){controls.Enabled=false;correction.Enabled=false;}
            }
        }
        bool interrupted;
        void Heard(string words,bool final) {
            string phrase=words.Trim().TrimEnd('。','!','.');
            string command=Transport(words,final);
            if(command=="stop"){Cancel(false);return;}
            if(interrupted){if(final)interrupted=false;return;}
            if(command=="pause"){
                Quiet();interrupted=!final;
                if(session!=null)Cancel(true);
                return;
            }
            if(phrase=="" || phrase=="确认" || phrase.Equals("approve",StringComparison.OrdinalIgnoreCase))return;
            if(((currentPrompt!=null || DateTime.UtcNow<echoUntil) && Echo(phrase,previouslySpoken)) ||
                (DateTime.UtcNow<priorUntil && Echo(phrase,priorCue)))return;
            bool correcting=phrase.StartsWith("改成") || phrase.StartsWith("change to",StringComparison.OrdinalIgnoreCase);
            if(!final) {
                if(correcting || (session==null && !suspended))Quiet();
                if(correcting && session!=null && !suspended)Cancel(true);
                return;
            }
            Quiet();
            if(command=="resume"){
                if(suspended && session==null)Start();return;
            }
            if(session!=null || suspended) {
                if(!correcting)return;
                phrase=System.Text.RegularExpressions.Regex.Replace(phrase,@"^(改成|change to\s+)\s*","",
                    System.Text.RegularExpressions.RegexOptions.IgnoreCase);
                if(phrase=="")return;
                if(!suspended)Cancel(true);
                goal.Text=phrase;status.Text="已暂停并收到新指令。说“继续”或点击继续以重新读取窗口。";return;
            }
            goal.Text=phrase;
            if(targets.SelectedIndex==0 || key.TextLength==0)Start();
            else status.Text="已转写 · 核对共享窗口和接收方后执行。";
        }
        void Listen() {
            try {
                var recognizer=new SpeechRecognitionEngine();
                voice=recognizer; Busy(true);
                if(talk.Checked)grammar=new TalkGrammar(recognizer);
                else recognizer.LoadGrammar(new DictationGrammar());
                recognizer.SetInputToDefaultAudioDevice();
                if(talk.Checked){
                    interrupted=false;
                    speaker=new SpeechSynthesizer();
                    speaker.SpeakCompleted+=(s,e)=>{
                        if(IsDisposed || voice!=recognizer)return;
                        BeginInvoke((Action)(()=>{
                            if(voice!=recognizer || e.Prompt!=currentPrompt)return;
                            currentPrompt=null;
                            echoUntil=DateTime.UtcNow.AddMilliseconds(650);
                        }));
                    };
                    recognizer.SpeechHypothesized+=(s,e)=>{
                        if(e.Result==null || voice!=recognizer || IsDisposed)return;
                        string words=e.Result.Text;
                        BeginInvoke((Action)(()=>{if(voice==recognizer)Heard(words,false);}));
                    };
                    recognizer.SpeechRecognitionRejected+=(s,e)=>{
                        if(voice==recognizer && !IsDisposed)
                            BeginInvoke((Action)(()=>{if(voice==recognizer)interrupted=false;}));
                    };
                    recognizer.SpeechRecognized+=(s,e)=>{
                        if(e.Result==null || voice!=recognizer || IsDisposed)return;
                        if(e.Result.Confidence<0.55){
                            BeginInvoke((Action)(()=>{if(voice==recognizer)interrupted=false;}));
                            return;
                        }
                        string words=e.Result.Text;
                        BeginInvoke((Action)(()=>{if(voice==recognizer)Heard(words,true);}));
                    };
                    recognizer.RecognizeCompleted+=(s,e)=>{
                        if(voice!=recognizer || IsDisposed)return;
                        BeginInvoke((Action)(()=>{if(voice==recognizer){EndVoice();Busy(session!=null || suspended);}}));
                    };
                    recognizer.RecognizeAsync(RecognizeMode.Multiple);
                    Busy(false);status.Text="对讲中 · 执行时说暂停、继续、停止，或用“改成…”修改指令。";return;
                }
                recognizer.RecognizeCompleted+=(s,e)=>{
                    if(IsDisposed || voice!=recognizer)return;
                    BeginInvoke((Action)(()=>{
                        if(voice!=recognizer)return;
                        bool ok=e.Error==null && !e.Cancelled && e.Result!=null && e.Result.Confidence>=0.55;
                        if(ok)goal.Text=e.Result.Text;
                        EndVoice(); Busy(false);
                        if(ok && (targets.SelectedIndex==0 || key.TextLength==0)) Start();
                        else status.Text=ok?"语音已转写。选择共享范围后执行。":"未识别，请再试或改用文字。";
                    }));
                };
                recognizer.InitialSilenceTimeout=TimeSpan.FromSeconds(7);
                recognizer.RecognizeAsync(RecognizeMode.Single);
                status.Text="正在听 · 单次本机识别，停止可取消";
            } catch(Exception) { EndVoice(); Busy(false); status.Text="语音不可用。检查 Windows 语音包、麦克风和语音权限。"; }
        }
        internal void Cancel(bool hold) {
            suspended=hold;
            if(session!=null)session.Cancel();
            if(decision!=null)decision.TrySetCanceled();
            if(!hold || !talk.Checked)EndVoice();
            if(hold)pausedGoal=goal.Text;
            if(!hold && session==null){reading=null;receipts.Clear();sent.Clear();dispatches.Clear();}
            Busy(hold);
            if(hold && session!=null)pause.Enabled=false;
            status.Text=hold?"已暂停 · 继续将重新读取窗口。切换目标可沿用最近三步，已提交的操作无法撤回。":"已停止 · 已提交的操作无法撤回。";
        }
        readonly List<string> receipts=new List<string>();
        readonly List<string> sent=new List<string>();
        readonly List<List<Node>> dispatches=new List<List<Node>>();
        internal static List<string> RecentResults(List<string> history) {
            return history.Skip(Math.Max(0,history.Count-3)).Select(r=>
                r.StartsWith("Prior window: ",StringComparison.Ordinal)?r:"Prior window: "+r).ToList();
        }
        async Task Review(CancellationToken token) {
            var pending=new TaskCompletionSource<bool>();
            decision=pending;
            approve.Visible=true;
            Say("请核对这一步。");
            try {
                using(token.Register(()=>pending.TrySetCanceled()))await pending.Task;
                token.ThrowIfCancellationRequested();
            } finally {
                decision=null;
                approve.Visible=false;
            }
        }
        int calls;
        internal async void Start() {
            if(session!=null) return;
            bool resume=suspended && pausedGoal==goal.Text && (targets.SelectedIndex==0?previous==null:previous==targets.SelectedItem);
            bool handoff=suspended && !resume && pausedGoal==goal.Text && previous!=null && targets.SelectedIndex>0;
            if(documents.Checked && suspended && !resume){status.Text="请停止后重新选择阅读范围。";return;}
            if(handoff) {
                var transfer=RecentResults(receipts);
                if(MessageBox.Show(this,"在所选窗口继续任务？"+Environment.NewLine+targets.SelectedItem+
                    Environment.NewLine+"沿用以下步骤记录，下一次规划会读取新窗口。"+Environment.NewLine+String.Join(Environment.NewLine,transfer),
                    "OpenSkyDive",MessageBoxButtons.OKCancel)!=DialogResult.OK)return;
                receipts.Clear();
                receipts.AddRange(transfer);
                resume=true;
            }
            if(!resume)deadline=DateTime.UtcNow.AddHours(1);
            previous=targets.SelectedIndex==0?null:targets.SelectedItem as Target;
            if(!resume) {receipts.Clear();sent.Clear();dispatches.Clear();calls=0;}
            suspended=false;
            var source=new CancellationTokenSource(); session=source;
            var token=source.Token;
            Busy(true);
            string task=goal.Text.Trim();
            try {
                bool demo=targets.SelectedIndex==0;
                if(task.Length==0 || task.Length>(demo?200:2000) || Planner.Private(task)) throw new InvalidDataException();
                var cloud=!demo && key.TextLength>0;
                var url=cloud? Planner.Endpoint(endpoint.Text.Trim()):null;
                if(cloud && String.IsNullOrWhiteSpace(model.Text)) throw new InvalidDataException();
                if(documents.Checked){
                    if(!cloud || previous==null || !previous.browser){status.Text="请先设置模型，选择已打开的浏览器文档。";return;}
                    if(!resume)reading=new Reading();
                    source.CancelAfter(TimeSpan.FromSeconds(Math.Max(1,(deadline-DateTime.UtcNow).TotalSeconds)));
                    status.Text="正在检查文档…";
                    var report=pick.Checked ? await reading.Select(previous,url,key.Text,model.Text,task,v=>status.Text=v,token) : vision.Checked ? await reading.Inspect(previous,url,key.Text,model.Text,task,v=>status.Text=v,token) : await reading.Run(previous,url,key.Text,model.Text,task,v=>{
                        status.Text=v;
                        if(v.StartsWith("阅读中"))Say(v.Split('·')[0]+v.Split('·')[1]+" 页");
                    },token,draft.Checked);
                    token.ThrowIfCancellationRequested();
                    status.Text=report;
                    if(draft.Checked && reading.Answer!=null){
                        if(Planner.Private(reading.Answer.Replace("\n"," ").Replace("\r"," ")))throw new InvalidDataException();
                        string file=Path.Combine(Path.GetTempPath(),"OpenSkyDive-"+Guid.NewGuid().ToString("N")+".txt");
                        using(var stream=new FileStream(file,FileMode.CreateNew,FileAccess.Write))
                        using(var writer=new StreamWriter(stream,System.Text.Encoding.UTF8))writer.Write(reading.Answer);
                        var app=Path.Combine(Environment.SystemDirectory,"notepad.exe");
                        System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(app,"\""+file+"\""){UseShellExecute=false});
                        status.AppendText(Environment.NewLine+"本地草稿 · "+file);
                        if(!vision.Checked && !String.IsNullOrEmpty(reading.Focus)){
                            bool found=await Task.Run(()=>Reading.Locate(file,reading.Answer,reading.Focus,token),token);
                            token.ThrowIfCancellationRequested();
                            status.AppendText(Environment.NewLine+(found?"已核对选区 · "+reading.Focus:"未能核对记事本选区"));
                        }
                    }
                    Say(report);
                    return;
                }
                Target target;
                if(demo) {
                    if(practice==null || practice.IsDisposed) {practice=new Practice();practice.Show(this);}
                    if(!resume){practice.field.Clear();practice.result.Text="Waiting";}
                    target=new Target(practice.Handle);
                    await Task.Delay(350,token);
                } else target=(Target)targets.SelectedItem;
                target.ImageScope=cloud && vision.Checked;
                int limit=extended.Checked && !demo?100:20;
                source.CancelAfter(TimeSpan.FromSeconds(Math.Max(1,(deadline-DateTime.UtcNow).TotalSeconds)));
                while(++calls<=limit+2 && DateTime.UtcNow<deadline) {
                    pendingImage=null;pendingPath=null;picture.Visible=false;
                    token.ThrowIfCancellationRequested();
                    status.Text="正在读取 · "+target;
                    var nodes=await Task.Run(()=>target.Observe(token),token);
                    token.ThrowIfCancellationRequested();
                    Step step;
                    if(demo) {
                        if(practice.result.Text=="Preview: "+task) {status.Text="已核对预览 · "+task;return;}
                        step=Planner.Local(practice.field.Text==task ? "press Preview" : "replace Draft="+task,nodes);
                    } else if(cloud) {
                        if(vision.Checked){
                            if(target.Protected){status.Text="窗口包含受保护内容，图像分享已取消。";return;}
                            pendingImage=await Task.Run(()=>new Visual(target.handle),token);
                            token.ThrowIfCancellationRequested();
                            if(!Target.Equal(nodes,await Task.Run(()=>target.Observe(token),token)) || target.Protected)
                                throw new InvalidOperationException("Window changed during capture");
                            picture.Visible=true;pendingImage.Preview(null);
                            token.ThrowIfCancellationRequested();
                            status.Text="共享本次窗口图像到 "+url.Authority+"？可点看图重新核对。";
                            await Review(token);
                        }
                        status.Text="规划中 · "+url.Host+" · 第 "+calls+" 步";
                        step=await Planner.Next(url,key.Text,model.Text,task,nodes,receipts.ToList(),token,pendingImage==null?null:pendingImage.jpeg);
                    } else step=Planner.Local(task,nodes);
                    token.ThrowIfCancellationRequested();
                    if(step.node==null) {status.Text=(step.op=="done"?"模型答复 · ":"需要协助 · ")+step.summary;Say(step.summary);return;}
                    if(step.op=="read") {status.Text="读取到 · "+step.node.name;Say(step.node.name);return;}
                    string action=step.Describe();
                    if(sent.Count>=limit || sent.Where((a,i)=>a==action && (step.Review || Target.Equal(dispatches[i],nodes))).Any()) {
                        status.Text="已阻止重复操作或超出步数。";return;
                    }
                    if(!demo && step.Review) {
                        if(step.op=="gesture"){pendingPath=step.path;pendingImage.Preview(pendingPath);token.ThrowIfCancellationRequested();}
                        status.Text="请核对目标和操作 · "+target+Environment.NewLine+"#"+step.node.id+"  "+action;
                        await Review(token);
                    }
                    token.ThrowIfCancellationRequested();
                    status.Text="正在执行 · "+action;
                    if(calls==1 || calls%5==0)Say("正在执行第 "+calls+" 步。");
                    await Task.Delay(260,token);
                    sent.Add(action);
                    dispatches.Add(nodes);
                    var image=pendingImage;
                    if(step.op=="gesture"){
                        await Task.Run(()=>{
                            if(!Target.Equal(nodes,target.Observe(token)) || target.Protected)throw new InvalidOperationException();
                            image.Dispatch(step.path,token);
                        },token);
                    }else await Task.Run(()=>target.Apply(nodes,step,token),token);
                    await Task.Delay(target.browser?1500:450,token);
                    var after=await Task.Run(()=>target.Observe(token),token);
                    if(target.browser && step.op=="press"){
                        for(int wait=0;wait<40 && Target.Equal(nodes,after);wait++){
                            status.Text="等待网页响应 · "+(wait+1)+" 秒，不重复点击";
                            await Task.Delay(1000,token);
                            after=await Task.Run(()=>target.Observe(token),token);
                        }
                    }
                    token.ThrowIfCancellationRequested();
                    bool verified=step.op=="replace" && after.Any(n=>n.identity==step.node.identity && n.value==step.text);
                    bool pixelsChanged=false;
                    if(step.op=="gesture" && Target.Equal(nodes,after) && !target.Protected) {
                        var readback=await Task.Run(()=>new Visual(target.handle),token);
                        token.ThrowIfCancellationRequested();
                        pixelsChanged=image.jpeg!=readback.jpeg;
                    }
                    if((step.op=="replace" && !verified) || (Target.Equal(nodes,after) && !pixelsChanged)) {
                        status.Text="未能核对变化，已停止。请检查目标，避免重复。";return;
                    }
                    string evidence=verified?"已回读核对输入":"窗口已变化，操作效果待核对";
                    if(target.browser && step.op=="press"){
                        string from=Planner.PageTitle(nodes),to=Planner.PageTitle(after);
                        if(from!="" && to!="" && from!=to)evidence+=" · "+from+" → "+to;
                    }
                    receipts.Add(step.op+" "+step.node.name+" · "+evidence+
                        (step.node.safePress ? " "+String.Join(" ",after.Where(n=>n.role=="ControlType.Text").Select(n=>n.name)) : ""));
                    status.Text=evidence;
                    if(!demo && !cloud)return;
                }
                status.Text="达到规划次数上限，已停止。";
            } catch(System.Net.WebException error) {
                using(var response=error.Response as System.Net.HttpWebResponse){
                    if(!token.IsCancellationRequested)status.Text=response==null?"模型连接失败 · "+error.Status+"。请检查网络与服务地址。":
                        "模型接口返回 HTTP "+(int)response.StatusCode+"，请检查访问密钥、模型、地址和额度。";
                }
            } catch(OperationCanceledException) {
                if(!token.IsCancellationRequested || DateTime.UtcNow>=deadline)status.Text="请求或任务超时，已停止。";
            }
              catch(Exception e) { if(!token.IsCancellationRequested)status.Text=pick.Checked && documents.Checked?"点选已停止 · "+status.Text+" · 检查区域、标签和浏览器焦点。":"已停止 · "+e.GetType().Name+" · 检查窗口是否变化、控件名、模型和网络。"; }
            finally {
                decision=null;session=null;source.Dispose();
                if(!suspended){reading=null;receipts.Clear();sent.Clear();dispatches.Clear();}
                if(!IsDisposed)Busy(suspended);
            }
        }
        [STAThread] public static void Main() {
            Application.EnableVisualStyles();
            Application.Run(new Agent());
        }
    }
}
