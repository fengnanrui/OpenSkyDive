using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Text;
using System.Runtime.InteropServices;
using System.Threading;
using System.Text.RegularExpressions;
using System.Windows.Automation;

namespace OpenSkyDive {
    internal sealed partial class Target {
        [DllImport("user32.dll")] static extern bool EnumWindows(Visitor visitor,IntPtr data);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h,StringBuilder title,int limit);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out int pid);
        [DllImport("user32.dll")] static extern IntPtr FindWindowEx(IntPtr parent,IntPtr child,string cls,string name);
        [DllImport("user32.dll")] static extern bool IsChild(IntPtr parent,IntPtr child);
        [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access,bool inherit,int pid);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
        [DllImport("kernel32.dll",CharSet=CharSet.Unicode,ExactSpelling=true)]
        static extern int GetPackageFamilyName(IntPtr process,ref uint length,StringBuilder name);
        static bool SystemCalculator(int id) {
            // Query the package identity without loading the target's
            // modules. This also works across 32/64-bit process boundaries.
            IntPtr handle=OpenProcess(0x1000,false,id);
            if(handle==IntPtr.Zero)return false;
            try {
                var name=new StringBuilder(128);
                uint length=(uint)name.Capacity;
                return GetPackageFamilyName(handle,ref length,name)==0 &&
                    name.ToString()=="Microsoft.WindowsCalculator_8wekyb3d8bbwe";
            } finally { CloseHandle(handle); }
        }
        delegate bool Visitor(IntPtr h,IntPtr data);
        internal readonly IntPtr handle;
        readonly IntPtr content;
        readonly int contentPid;
        readonly long contentStarted;
        readonly bool calculator;
        internal readonly bool browser;
        internal bool Protected {get;private set;}
        internal bool ImageScope {get;set;}
        string origin;
        readonly int pid;
        readonly long started;
        readonly string title;
        string observedTitle;
        public override string ToString() { return observedTitle ?? title; }
        static string Title(IntPtr h) {
            var text=new StringBuilder(256); GetWindowText(h,text,text.Capacity);
            return text.ToString();
        }
        internal Target(IntPtr h) {
            handle=h; title=Title(h); GetWindowThreadProcessId(h,out pid);
            content=h;
            using(var p=Process.GetProcessById(pid)) {
                started=p.StartTime.ToFileTimeUtc();
                string name=p.ProcessName.ToLowerInvariant();
                browser=name=="msedge" || name=="chrome" || name=="firefox";
                if(name=="applicationframehost") {
                    var hosted=FindWindowEx(h,IntPtr.Zero,"Windows.UI.Core.CoreWindow",null);
                    if(hosted!=IntPtr.Zero)content=hosted;
                }
                if(new[]{"systemsettings","credentialui","consent","logonui","keepass","1password","bitwarden","powershell","pwsh","cmd","windowsterminal","regedit","mmc","taskmgr","securityhealth"}.Any(name.Contains))
                    throw new InvalidOperationException("Protected application");
            }
            GetWindowThreadProcessId(content,out contentPid);
            using(var child=Process.GetProcessById(contentPid)) {
                contentStarted=child.StartTime.ToFileTimeUtc();
                calculator=child.ProcessName.Equals("CalculatorApp",StringComparison.OrdinalIgnoreCase) && SystemCalculator(contentPid);
                if(child.ProcessName.Equals("SystemSettings",StringComparison.OrdinalIgnoreCase))throw new InvalidOperationException();
            }
        }
        internal static List<Target> Windows() {
            var all=new List<Target>();
            int me=Process.GetCurrentProcess().Id;
            EnumWindows((h,d)=>{
                try {
                    if(IsWindowVisible(h) && !IsIconic(h) && Title(h).Length>0) {
                        var item=new Target(h);
                        if(item.pid!=me) all.Add(item);
                    }
                } catch(Exception) { /* Inaccessible and protected processes are omitted. */ }
                return true;
            },IntPtr.Zero);
            return all;
        }
        void Validate() {
            int owner; GetWindowThreadProcessId(handle,out owner);
            if(owner!=pid || !IsWindowVisible(handle) || IsIconic(handle) || (!browser && Title(handle)!=title))
                throw new InvalidOperationException("Target changed");
            using(var p=Process.GetProcessById(pid))
                if(p.StartTime.ToFileTimeUtc()!=started) throw new InvalidOperationException();
            GetWindowThreadProcessId(content,out owner);
            if(owner!=contentPid || (content!=handle && !IsChild(handle,content))) throw new InvalidOperationException();
            using(var p=Process.GetProcessById(contentPid))
                if(p.StartTime.ToFileTimeUtc()!=contentStarted)throw new InvalidOperationException();
        }
        static AutomationElement Document(AutomationElement window,CancellationToken token) {
            var match=new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Document);
            token.ThrowIfCancellationRequested();
            // Chromium may only expose its document after the first UIA query.
            // Do not fall back to sending the toolbar or unrelated tab names.
            for(int n=0;n<8;n++){
                token.ThrowIfCancellationRequested();
                var visible=window.FindAll(TreeScope.Descendants,match).Cast<AutomationElement>()
                    .Where(e=>!e.Current.IsOffscreen && !e.Current.IsPassword).Take(2).ToList();
                if(visible.Count==1)return visible[0];
                if(visible.Count>1)throw new InvalidOperationException("Ambiguous web document");
                if(token.WaitHandle.WaitOne(250))token.ThrowIfCancellationRequested();
            }
            throw new InvalidOperationException("Open an HTTPS document");
        }
        private string CheckSite(AutomationElement document) {
            object pattern;
            Uri site;
            if(!document.TryGetCurrentPattern(ValuePattern.Pattern,out pattern) ||
                !Uri.TryCreate(((ValuePattern)pattern).Current.Value,UriKind.Absolute,out site) ||
                site.Scheme!="https" || !String.IsNullOrEmpty(site.UserInfo))throw new InvalidOperationException("No verified site");
            string current=site.GetLeftPart(UriPartial.Authority);
            if(origin!=null && current!=origin)throw new InvalidOperationException("Site changed");
            origin=current;
            return site.AbsoluteUri;
        }
        internal List<Node> Observe(CancellationToken token) {
            Validate();
            var root=AutomationElement.FromHandle(content);
            string location=null;
            if(browser){root=Document(root,token);location=CheckSite(root);}
            var watch=Stopwatch.StartNew();
            Protected=false;
            int budget=browser?750:320;
            var nodes=new List<Node>();
            Walk(root,nodes,0,ref budget,watch,token);
            Validate();
            if(browser){
                // Report the page observed for this decision, even after
                // navigation. The window and origin remain pinned.
                string currentTitle=Title(handle);
                if(CheckSite(Document(AutomationElement.FromHandle(content),token))!=location)throw new InvalidOperationException();
                observedTitle=String.IsNullOrWhiteSpace(currentTitle)?Planner.PageTitle(nodes):currentTitle;
                foreach(var n in nodes)n.identity=location+"|"+n.identity;
            }
            if(nodes.Count==0 && !(ImageScope && !Protected)) throw new InvalidOperationException();
            return nodes;
        }
        internal static IEnumerable<string> ScrollActions(double percent) {
            if(percent>=0 && percent<100)yield return "scrollDown";
            if(percent>0 && percent<=100)yield return "scrollUp";
        }
        void Walk(AutomationElement e,List<Node> nodes,int depth,ref int budget,Stopwatch clock,CancellationToken token) {
            token.ThrowIfCancellationRequested();
            if(--budget<0 || nodes.Count>=60 || depth>18) return;
            if(clock.ElapsedMilliseconds>5000) throw new TimeoutException();
            var state=e.Current;
            if(state.ProcessId!=contentPid)return;
            if(state.IsPassword){Protected=true;return;}
            if(state.IsOffscreen && !browser)return;
            if(state.IsEnabled && !state.IsOffscreen && (depth>0 || browser)) {
                string name=Regex.Replace(state.Name.Trim(),@"[\r\n\t]+"," ");
                if(Planner.Private(name)){Protected=true;return;}
                var type=state.ControlType;
                if(type==ControlType.Document && name.Length==0)name="Web page";
                if(name.Length==0 && type==ControlType.Edit)name="Input";
                if(name.Length>0 && name.Length<=600 && type!=ControlType.Pane) {
                    var caps=new List<string>{"read"};
                    string value=null;
                    object pattern;
                    if((type==ControlType.Button || type==ControlType.Hyperlink || type==ControlType.MenuItem) &&
                         e.TryGetCurrentPattern(InvokePattern.Pattern,out pattern)) caps.Add("press");
                    bool nativeTab=false;
                    if(type==ControlType.TabItem && e.TryGetCurrentPattern(SelectionItemPattern.Pattern,out pattern)){
                        var tab=((SelectionItemPattern)pattern).Current;
                        if(!tab.IsSelected){
                            caps.Add("select");
                            var container=tab.SelectionContainer;
                            nativeTab=!browser && container!=null && container.Current.ProcessId==contentPid &&
                                container.Current.ControlType==ControlType.Tab;
                        }
                    }
                    if(type==ControlType.Edit) {
                        if(!Object.Equals(e.GetCurrentPropertyValue(AutomationElement.IsPasswordProperty,true),false) ||
                           !e.TryGetCurrentPattern(ValuePattern.Pattern,out pattern)) return;
                        var v=((ValuePattern)pattern).Current;
                        value=v.Value;
                        if(value.Length>200 || Planner.Private(value) || (value!="" && name.Contains(value))){Protected=true;return;}
                        if(!v.IsReadOnly) caps.Add("replace");
                    }
                    double? position=null;
                    if(e.TryGetCurrentPattern(ScrollPattern.Pattern,out pattern)){
                        var scroll=((ScrollPattern)pattern).Current;
                        if(scroll.VerticallyScrollable){
                            position=scroll.VerticalScrollPercent;
                            caps.AddRange(ScrollActions(position.Value));
                        }
                    }
                    bool arithmetic=calculator && type==ControlType.Button &&
                        Regex.IsMatch(state.AutomationId,@"^(num[0-9]|plus|minus|multiply|divide|equal|decimalSeparator|negate|percent|squareRoot|xpower2)Button$");
                    nodes.Add(new Node {id=nodes.Count+1,name=name,role=type.ProgrammaticName,empty=value=="",value=value,safePress=arithmetic,
                        nativeTab=nativeTab,scrollPosition=position,actions=caps.ToArray(),element=e,identity=String.Join(".",e.GetRuntimeId())});
                }
            }
            var walker=TreeWalker.ControlViewWalker;
            for(var child=walker.GetFirstChild(e);child!=null && budget>0 && nodes.Count<60;child=walker.GetNextSibling(child))
                Walk(child,nodes,depth+1,ref budget,clock,token);
        }
        internal static bool Equal(List<Node> a,List<Node> b) {
            return a.Count==b.Count && a.Zip(b,(x,y)=>x.Same(y)).All(v=>v);
        }
        internal void Apply(List<Node> before,Step step,CancellationToken token) {
            var current=Observe(token);
            if(!Equal(current,before)) throw new InvalidOperationException("Stale observation");
            var fresh=current.Single(x=>x.Same(step.node) && x.actions.Contains(step.op));
            var e=fresh.element;
            Validate();
            if(e.Current.IsPassword || !e.Current.IsEnabled || e.Current.IsOffscreen || e.Current.ProcessId!=contentPid)
                throw new InvalidOperationException();
            if(step.op=="replace") {
                var p=(ValuePattern)e.GetCurrentPattern(ValuePattern.Pattern);
                if(p.Current.Value!=fresh.value) throw new InvalidOperationException();
                token.ThrowIfCancellationRequested();
                p.SetValue(step.text);
            } else if(step.op=="press") {
                var p=(InvokePattern)e.GetCurrentPattern(InvokePattern.Pattern);
                token.ThrowIfCancellationRequested();
                p.Invoke();
            } else if(step.op=="select") {
                var p=(SelectionItemPattern)e.GetCurrentPattern(SelectionItemPattern.Pattern);
                token.ThrowIfCancellationRequested();
                p.Select();
            } else if(step.op=="scrollDown" || step.op=="scrollUp") {
                var p=(ScrollPattern)e.GetCurrentPattern(ScrollPattern.Pattern);
                token.ThrowIfCancellationRequested();
                p.Scroll(ScrollAmount.NoAmount,step.op=="scrollDown"?ScrollAmount.LargeIncrement:ScrollAmount.LargeDecrement);
            } else throw new InvalidOperationException();
        }
    }
}
