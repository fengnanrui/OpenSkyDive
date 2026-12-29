using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Reflection;
using System.Windows.Automation;
using System.Speech.Synthesis;
using System.Speech.Recognition;

namespace OpenSkyDive {
    internal class Checks {
        static void Check(bool ok,string title) {
            if(!ok) throw new Exception(title);
            Console.WriteLine("PASS "+title);
        }
        static void Reject(Action fn,string title) {
            try {fn();} catch(Exception) {Check(true,title);return;}
            throw new Exception(title);
        }
        static void Live() {
            var token=CancellationToken.None;
            var exe=Assembly.GetExecutingAssembly().Location;
            using(var child=Process.Start(new ProcessStartInfo(exe,"fixture"){UseShellExecute=false})) {
                try {
                    for(int i=0;i<80 && child.MainWindowHandle==IntPtr.Zero;i++) {Thread.Sleep(100);child.Refresh();}
                    if(child.MainWindowHandle==IntPtr.Zero) throw new Exception("No fixture");
                    var target=new Target(child.MainWindowHandle);
                    Thread.Sleep(600);
                    var before=target.Observe(token);
                    Console.WriteLine(String.Join(" ",before.Select(n=>n.name+":"+String.Join(",",n.actions))));
                    Check(!before.Any(n=>n.name=="Protected"),"password control excluded");
                    var step=Planner.Local("replace Draft=Willow",before);
                    Check(step.Review,"write requires live review");
                    var stop=new CancellationTokenSource();stop.Cancel();
                    Reject(()=>target.Apply(before,step,stop.Token),"cancelled write");
                    target.Apply(before,step,token);
                    var filled=target.Observe(token);
                    Check(filled.Any(n=>n.name=="Draft" && n.value=="Willow"),"real separate-process edit readback");
                    Reject(()=>target.Apply(before,step,token),"stale approval rejected");
                    string data=Planner.Payload("example","test",filled,new List<string>());
                    Check(!data.Contains("Willow") && !data.Contains("identity") && data.Contains("Draft"),"values and identities stay local");
                    var press=Planner.Local("点击 Preview",filled);
                    Check(press.Review,"live button requires review");
                    target.Apply(filled,press,token);
                    Thread.Sleep(500);
                    var final=target.Observe(token);
                    Check(final.Any(n=>n.name=="Preview: Willow"),"real separate-process press and changed label");
                    Check(Planner.Local("读取 Preview: Willow",final).op=="read","literal Chinese read");
                    Reject(()=>Planner.Decode("{\"operation\":\"press\",\"target\":981,\"summary\":\"ok\"}",final),"unknown target");
                    Reject(()=>Planner.Local("replace Draft=密码",final),"secret refusal");
                    Reject(()=>Planner.Endpoint("http://example.org/v1/chat/completions"),"plaintext refused");
                    var twins=new List<Node>{
                        new Node{id=1,name="Timer",actions=new[]{"read","press"}},
                        new Node{id=2,name="TIMER",actions=new[]{"read","press"}}};
                    Check(Planner.Local("read TIMER",twins).node.id==2,"prefer exact read label");
                    Reject(()=>Planner.Local("press Timer",twins),"ambiguous press denied");
                    var moved=Agent.RecentResults(new List<string>{"A","B","C","D"});
                    moved.Add("E");
                    Check(Agent.RecentResults(moved).SequenceEqual(new[]{"Prior window: C","Prior window: D","Prior window: E"}),"bounded handoff after two window switches");
                    var tab=new Step{op="select",node=new Node()};
                    Check(tab.Review,"unknown tab requires review");
                    tab.node.nativeTab=true;
                    Check(!tab.Review,"native tab selection needs no review");
                    Check(Target.ScrollActions(0).SequenceEqual(new[]{"scrollDown"}) &&
                        Target.ScrollActions(100).SequenceEqual(new[]{"scrollUp"}) &&
                        Target.ScrollActions(45).Count()==2 && !Target.ScrollActions(-1).Any(),"scroll only away from viewport limits");
                    var former=new Node{actions=new[]{"read"},scrollPosition=30};
                    Check(!former.Same(new Node{actions=former.actions,scrollPosition=40}),"detect movement even if labels are unchanged");
                    string path="{\"operation\":\"gesture\",\"target\":0,\"path\":[100,200,480,500],\"summary\":\"line\"}";
                    Reject(()=>Planner.Decode(path,final),"gesture requires image scope");
                    Check(Planner.Decode(path,final,true).Review,"gesture requires review");
                    Reject(()=>Planner.Decode(path.Replace("480","1001"),final,true),"off-window gesture refused");
                    Check(target.Protected,"password blocks optional image");
                } finally { if(!child.HasExited) {child.CloseMainWindow(); if(!child.WaitForExit(3000)) child.Kill();} }
            }
        }
        // Explicit offline check. The recognizer only receives a memory WAV.
        static int SpeechFiles() {
            var culture=new System.Globalization.CultureInfo("zh-CN");
            var installed=SpeechRecognitionEngine.InstalledRecognizers().FirstOrDefault(r=>r.Culture.Equals(culture));
            if(installed==null){ Console.WriteLine("SKIP missing zh-CN recognizer");return 2; }
            using(var speech=new SpeechSynthesizer())
            using(var engine=new SpeechRecognitionEngine(installed)){
                speech.SelectVoice(speech.GetInstalledVoices(culture).First(v=>v.Enabled).VoiceInfo.Name);
                var grammar=new Agent.TalkGrammar(engine);
                using(var wave=new MemoryStream())
                using(var end=new ManualResetEventSlim()){
                    var prompt=new PromptBuilder(culture);
                    prompt.AppendBreak(TimeSpan.FromSeconds(1));
                    prompt.AppendText("暂停");
                    speech.SetOutputToWaveStream(wave);
                    speech.Speak(prompt);
                    speech.SetOutputToNull();
                    wave.Position=0;
                    engine.SetInputToWaveStream(wave);
                    RecognitionResult heard=null;
                    EventHandler<RecognizeCompletedEventArgs> finished=(sender,e)=>{heard=e.Result;end.Set();};
                    engine.RecognizeCompleted+=finished;
                    engine.RecognizeAsync(RecognizeMode.Single);
                    grammar.Request(true);
                    Check(end.Wait(12000) && heard!=null && heard.Confidence>=0.55 && Agent.Transport(heard.Text,true)=="pause",
                        "switch from dictation to controls during local WAV input");
                    engine.RecognizeCompleted-=finished;
                    engine.SetInputToNull();
                }
                foreach(var pair in new[]{new[]{"暂停","pause"},new[]{"继续","resume"},new[]{"停止","stop"}}){
                    using(var wave=new MemoryStream()){
                        speech.SetOutputToWaveStream(wave);
                        speech.Speak(pair[0]);
                        speech.SetOutputToNull();
                        wave.Position=0;
                        engine.SetInputToWaveStream(wave);
                        var result=engine.Recognize();
                        Check(result!=null && result.Confidence>=0.55 && Agent.Transport(result.Text,true)==pair[1],"local synthetic speech "+pair[1]);
                        engine.SetInputToNull();
                    }
                }
                using(var other=new SpeechSynthesizer())
                using(var sink=new MemoryStream())
                using(var input=new MemoryStream()){
                    other.SelectVoice(speech.Voice.Name);
                    other.SetOutputToWaveStream(sink);
                    speech.SetOutputToWaveStream(input);
                    speech.Speak("先暂停");
                    speech.SetOutputToNull();
                    input.Position=0;
                    engine.SetInputToWaveStream(input);
                    other.SpeakAsync(String.Concat(Enumerable.Repeat("正在阅读当前文档。",50)));
                    var signal=engine.Recognize();
                    other.SpeakAsyncCancelAll();
                    Check(signal!=null && Agent.Transport(signal.Text,true)=="pause" && sink.Length>44,
                        "synthetic interruption during independent output rendering");
                    engine.SetInputToNull();
                }
                grammar.SetMode(false);
                Check(engine.Grammars.Count(g=>g.Enabled)==1 && engine.Grammars.OfType<DictationGrammar>().Single().Enabled,
                    "open dictation restored after controls");
                return 0;
            }
        }
        [STAThread] public static int Main(string[] args) {
            Application.EnableVisualStyles();
            if(args.Length==1 && args[0]=="--voice-files")return SpeechFiles();
            if(args.Length>0 && args[0]=="fixture") {
                var form=new Practice();
                form.Controls.Add(new TextBox{AccessibleName="Protected",Text="fixture",UseSystemPasswordChar=true,Dock=DockStyle.Bottom});
                Application.Run(form);return 0;
            }
            int rc=1;
            var agent=new Agent();
            agent.Shown+=async delegate {
                try {
                    await Task.Run((Action)Live);
                    Check(Reading.Quoted("Select \"Beginner\"","Beginner") && !Reading.Quoted("Select Beginner","Beginner") &&
                        !Reading.Quoted("Select \"Send\"","Send"),"explicit non-consequential option");
                    Check(Agent.Echo("继续","稍后继续执行") && !Agent.Echo("改成","正在读取"),"echo tail filters a spoken resume");
                    string host="https://sample.org";
                    Check(Target.SearchWord("查找 Design-系统", "Design-系统") &&
                        !Target.SearchWord("查找 Design-系统", "Other") &&
                        !Target.SearchWord("查找 Design/系统", "Design/系统") &&
                        Planner.Private("123456") && !Target.SearchWord("Find 123456", "123456") &&
                        Target.SearchWord(new string('a',64), new string('a',64)) &&
                        !Target.SearchWord(new string('a',65), new string('a',65)), "literal multilingual search and length limit");
                    Check(Target.Article(host+"/docs/start",host,"Next page") &&
                        !Target.Article(host+".other.org/docs/start",host,"Next") &&
                        !Target.Article(host+"/docs/delete",host,"Next") &&
                        !Target.Article(host+"/docs/start?run=1",host,"Next") &&
                        !Target.Article(host+"/docs/start",host,"送出并确认"),"document route and origin check");
                    Check(Agent.Echo("繼續。","现在继续，执行") && Agent.Transport("暫停 。",false)=="pause" && Agent.Transport("繼續 。",true)=="resume","punctuation and traditional speech controls");
                    Check(Agent.Transport("请停止！",false)=="stop" && Agent.Transport("Please pause.",false)=="pause","partial speech can stop or pause");
                    Check(Agent.Transport("继续",false)=="" && Agent.Transport("确认",true)=="" && Agent.Transport("resume",true)=="resume","only final speech can resume, never approve");
                    Reject(()=>Planner.Response("{\"choices\":[{\"finish_reason\":\"length\",\"message\":{\"content\":\"{\\\"operation\\\":\\\"done\\\",\\\"summary\\\":\\\"ok\\\"}\"}}]}",new List<Node>()),"reject truncated provider reply");
                    Reject(()=>Planner.Response("{\"choices\":[{},{}]}",new List<Node>()),"reject multiple decisions");
                    var service=Planner.Endpoint("https://api.openai.com/v1/chat/completions");
                    var custom=Planner.Endpoint("https://example.org/v1/chat/completions");
                    Check(Planner.Payload("test","read",new List<Node>(),new List<string>(),null,service).Contains("\"store\":false") &&
                        !Planner.Payload("test","read",new List<Node>(),new List<string>(),null,custom).Contains("\"store\""),"provider-specific storage opt out");
                    var page=new List<Node>{new Node{role="ControlType.Document",name="Article",identity="private-address"}};
                    string web=Planner.Payload("test","read",page,new List<string>());
                    Check(Planner.PageTitle(page)=="Article" && web.Contains("viewport") && !web.Contains("private-address"),
                        "navigation context uses observed title without the URL");
                    agent.goal.Text="暂停测试";
                    agent.Start(); agent.Cancel(true);
                    await Task.Delay(600);
                    Check(agent.Idle && agent.practice.field.Text=="","pause blocks delayed dispatch");
                    agent.Start();
                    for(int i=0;i<100 && !agent.Idle;i++)await Task.Delay(150);
                    Console.WriteLine(agent.Status);
                    Check(agent.Idle && agent.practice.result.Text=="Preview: 暂停测试" && agent.Status.Contains("已核对"),"WinForms app end-to-end resume / edit / press / verify");
                    rc=0;
                } catch(Exception ex) {Console.WriteLine(ex.ToString());}
                finally {agent.Close();}
            };
            Application.Run(agent);
            return rc;
        }
    }
}
