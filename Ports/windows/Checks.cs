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
        // Optional host relay is restricted to this child fixture. No API key
        // enters the VM. Every non-read operation must match the fixed test.
        static void ModelFixture(Target target) {
            var token=CancellationToken.None;
            var history=new List<string>();
            string dir=Path.Combine(Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location),"fixture");
            for(int i=0;i<3;i++) {
                var all=target.Observe(token);
                var controls=all.Where(n=>new[]{"Draft","Preview","Waiting","Preview: Juniper"}.Contains(n.name)).ToList();
                var payload=Planner.Payload("fixture","Fill Draft with Juniper, preview it, then report the confirmed preview.",controls,history);
                string query=Path.Combine(dir,"request"+i+".json"),reply=Path.Combine(dir,"reply"+i+".json");
                File.WriteAllText(query+".partial",payload);
                File.Move(query+".partial",query);
                for(int n=0;!File.Exists(reply) && n<600;n++)Thread.Sleep(200);
                var step=Planner.Response(File.ReadAllText(reply),controls);
                if(i==2) {
                    Check(step.op=="done" && step.summary.Contains("Juniper") && controls.Any(n=>n.name=="Preview: Juniper"),"model and UIA agree on result");
                    return;
                }
                Check(i==0 ? step.op=="replace" && step.node.name=="Draft" && step.text=="Juniper"
                    : step.op=="press" && step.node.name=="Preview","model target matches fixture");
                target.Apply(all,step,token);Thread.Sleep(550);
                var after=target.Observe(token);
                Check(i==0 ? after.Any(n=>n.name=="Draft" && n.value=="Juniper")
                      : after.Any(n=>n.name=="Preview: Juniper"),"model action readback");
                history.Add(step.op+" "+step.node.name+" verified");
            }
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
                    if(Environment.GetCommandLineArgs().Contains("--model-fixture")) {ModelFixture(target);return;}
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
                    string path="{\"operation\":\"gesture\",\"target\":0,\"path\":[100,200,480,500],\"summary\":\"line\"}";
                    Reject(()=>Planner.Decode(path,final),"gesture requires image scope");
                    Check(Planner.Decode(path,final,true).Review,"gesture requires review");
                    Reject(()=>Planner.Decode(path.Replace("480","1001"),final,true),"off-window gesture refused");
                    Check(target.Protected,"password blocks optional image");
                } finally { if(!child.HasExited) {child.CloseMainWindow(); if(!child.WaitForExit(3000)) child.Kill();} }
            }
        }
        [STAThread] public static int Main(string[] args) {
            Application.EnableVisualStyles();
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
