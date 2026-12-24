using System;
using System.IO;
using System.Linq;
using System.Drawing;
using System.Collections.Generic;
using System.Speech.Recognition;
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
        readonly TextBox model=Box("Model","gpt-4.1-mini"),key=Box("API key · in memory","");
        readonly ComboBox targets=new ComboBox { DropDownStyle=ComboBoxStyle.DropDownList };
        readonly TextBox status=new TextBox { Multiline=true, ReadOnly=true, ScrollBars=ScrollBars.Vertical,
            BackColor=Color.White, BorderStyle=BorderStyle.None, AccessibleName="任务状态" };
        readonly Button run=Btn("执行"),pause=Btn("暂停"),stop=Btn("停止"),mic=Btn("语音"),approve=Btn("允许这一步");
        readonly Button refresh=Btn("刷新窗口"),config=Btn("模型设置");
        readonly Panel options=new Panel{Visible=false};
        CancellationTokenSource session;
        TaskCompletionSource<bool> decision;
        SpeechRecognitionEngine voice;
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
            Put(targets,18,18,324,32); Put(refresh,349,15,92,32); Put(config,447,15,95,32);
            goal.Font=new Font("Segoe UI",13); Put(goal,18,61,432,35); Put(mic,457,58,85,36);
            Put(run,18,110,234,36); Put(pause,260,110,75,36); Put(stop,342,110,75,36); Put(approve,424,110,118,36);
            Put(status,18,160,524,105); Put(options,18,276,524,180);
            key.UseSystemPasswordChar=true;
            int y=0;
            foreach(var field in new[]{endpoint,model,key}) {
                var label=new Label {Text=field.AccessibleName}; label.SetBounds(0,y+4,160,30);
                field.SetBounds(162,y,355,30);
                options.Controls.AddRange(new Control[]{label,field}); y+=38;
            }
            var hint=new Label{Text="密钥只保存在本次进程。云端会收到任务、所选窗口的控件名称和操作记录。留空使用本地指令，例如「读取 Preview」「填写 Draft=示例」。"};
            hint.SetBounds(0,115,518,60);options.Controls.Add(hint);
            config.Click+=(s,e)=>{options.Visible=!options.Visible;ClientSize=new Size(ClientSize.Width,options.Visible?options.Bottom+10:options.Top);};
            targets.SelectedIndexChanged+=(s,e)=>Mode();
            key.TextChanged+=(s,e)=>Mode();
            endpoint.TextChanged+=(s,e)=>Mode();
            goal.KeyDown+=(s,e)=>{ if(e.KeyCode==Keys.Enter && run.Enabled) { e.SuppressKeyPress=true; run.PerformClick(); }};
            refresh.Click+=(s,e)=>Reload();
            run.Click+=(s,e)=>Start();
            pause.Click+=(s,e)=>{if(suspended) Start(); else Cancel(true);};
            stop.Click+=(s,e)=>Cancel(false);
            approve.Click+=(s,e)=>{ if(decision!=null) {approve.Visible=false;decision.TrySetResult(true);} };
            mic.Click+=(s,e)=>Listen();
            FormClosing+=(s,e)=>Cancel(false);
            KeyPreview=true;
            KeyDown+=(s,e)=>{if(e.KeyCode==Keys.Escape)Cancel(false);};
            targets.Items.Add("本机练习 · 不联网"); targets.SelectedIndex=0;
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
            if(cloud) {
                try { status.Text="本次将任务、所选控件名称和步骤记录发往 "+Planner.Endpoint(endpoint.Text.Trim()).Authority+"。请确认收件方，避开私人窗口。"; }
                catch {status.Text="请在模型设置里检查 HTTPS 地址。";}
                return;
            }
            status.Text=targets.SelectedIndex==0 ? "本机练习 · 输入一句话，自动填写并预览。无需密钥。" :
                "本机指令 · 读取 名称 / 点击 名称 / 填写 名称=文本 / 下滚 名称。自由描述请在模型设置里填写密钥。";
        }
        void Busy(bool active) {
            run.Enabled=mic.Enabled=refresh.Enabled=config.Enabled=targets.Enabled=goal.Enabled=options.Enabled=!active;
            pause.Enabled=active && voice==null; stop.Enabled=active; approve.Visible=false;
            pause.Text=suspended?"继续":"暂停";
        }
        void EndVoice() {
            var old=voice; voice=null;
            if(old!=null) {
                try {old.RecognizeAsyncCancel();}catch(InvalidOperationException) {}
                old.Dispose();
            }
        }
        void Listen() {
            try {
                var recognizer=new SpeechRecognitionEngine();
                voice=recognizer; Busy(true);
                recognizer.LoadGrammar(new DictationGrammar()); recognizer.SetInputToDefaultAudioDevice();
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
            EndVoice(); Busy(hold);
            if(hold && session!=null)pause.Enabled=false;
            status.Text=hold?"已暂停 · 继续将重新读取窗口。已提交的操作无法撤回。":"已停止 · 已提交的操作无法撤回。";
        }
        readonly List<string> receipts=new List<string>();
        readonly List<string> sent=new List<string>();
        readonly List<List<Node>> dispatches=new List<List<Node>>();
        int calls;
        internal async void Start() {
            if(session!=null) return;
            bool resume=suspended;
            if(!resume) {receipts.Clear();sent.Clear();dispatches.Clear();calls=0;}
            suspended=false;
            var source=new CancellationTokenSource(); session=source;
            var token=source.Token;
            Busy(true);
            string task=goal.Text.Trim();
            try {
                bool demo=targets.SelectedIndex==0;
                if(task.Length==0 || task.Length>(demo?200:400) || Planner.Private(task)) throw new InvalidDataException();
                var cloud=!demo && key.TextLength>0;
                var url=cloud? Planner.Endpoint(endpoint.Text.Trim()):null;
                if(cloud && String.IsNullOrWhiteSpace(model.Text)) throw new InvalidDataException();
                Target target;
                if(demo) {
                    if(practice==null || practice.IsDisposed) {practice=new Practice();practice.Show(this);}
                    if(!resume){practice.field.Clear();practice.result.Text="Waiting";}
                    target=new Target(practice.Handle);
                    await Task.Delay(350,token);
                } else target=(Target)targets.SelectedItem;
                while(++calls<=11) {
                    token.ThrowIfCancellationRequested();
                    status.Text="正在读取 · "+target;
                    var nodes=await Task.Run(()=>target.Observe(token),token);
                    token.ThrowIfCancellationRequested();
                    Step step;
                    if(demo) {
                        if(practice.result.Text=="Preview: "+task) {status.Text="已核对预览 · "+task;return;}
                        step=Planner.Local(practice.field.Text==task ? "press Preview" : "replace Draft="+task,nodes);
                    } else if(cloud) {
                        status.Text="规划中 · "+url.Host+" · 第 "+calls+" 步";
                        step=await Planner.Next(url,key.Text,model.Text,task,nodes,receipts.ToList(),token);
                    } else step=Planner.Local(task,nodes);
                    token.ThrowIfCancellationRequested();
                    if(step.node==null) {status.Text=(step.op=="done"?"模型答复 · ":"需要协助 · ")+step.summary;return;}
                    if(step.op=="read") {status.Text="读取到 · "+step.node.name;return;}
                    string action=step.Describe();
                    if(sent.Count>=10 || sent.Where((a,i)=>a==action && (step.Review || Target.Equal(dispatches[i],nodes))).Any()) {
                        status.Text="已阻止重复操作或超出步数。";return;
                    }
                    if(!demo && step.Review) {
                        status.Text="请核对目标和操作 · "+target+Environment.NewLine+"#"+step.node.id+"  "+action;
                        decision=new TaskCompletionSource<bool>();
                        approve.Visible=true;
                        await decision.Task;
                        decision=null;
                    }
                    token.ThrowIfCancellationRequested();
                    status.Text="正在执行 · "+action;
                    await Task.Delay(260,token);
                    sent.Add(action);
                    dispatches.Add(nodes);
                    await Task.Run(()=>target.Apply(nodes,step,token),token);
                    await Task.Delay(450,token);
                    var after=await Task.Run(()=>target.Observe(token),token);
                    token.ThrowIfCancellationRequested();
                    bool verified=step.op=="replace" && after.Any(n=>n.identity==step.node.identity && n.value==step.text);
                    if((step.op=="replace" && !verified) || Target.Equal(nodes,after)) {
                        status.Text="未能核对变化，已停止。请检查目标，避免重复。";return;
                    }
                    string evidence=verified?"已回读核对输入":"窗口已变化，操作效果待核对";
                    receipts.Add(step.op+" "+step.node.name+" · "+evidence);
                    status.Text=evidence;
                    if(!demo && !cloud)return;
                }
                status.Text="达到规划次数上限，已停止。";
            } catch(OperationCanceledException) { if(!token.IsCancellationRequested) status.Text="请求超时。"; }
              catch(Exception e) { if(!token.IsCancellationRequested)status.Text="已停止 · "+e.GetType().Name+" · 检查窗口是否变化、控件名、模型和网络。"; }
            finally {
                decision=null;session=null;source.Dispose();
                if(!suspended){receipts.Clear();sent.Clear();dispatches.Clear();}
                if(!IsDisposed)Busy(suspended);
            }
        }
        [STAThread] public static void Main() {
            Application.EnableVisualStyles();
            Application.Run(new Agent());
        }
    }
}
