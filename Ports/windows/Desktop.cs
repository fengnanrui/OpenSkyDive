using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Text;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Automation;

namespace OpenSkyDive {
    internal sealed class Target {
        [DllImport("user32.dll")] static extern bool EnumWindows(Visitor visitor,IntPtr data);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h,StringBuilder title,int limit);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out int pid);
        delegate bool Visitor(IntPtr h,IntPtr data);
        readonly IntPtr handle;
        readonly int pid;
        readonly long started;
        readonly string title;
        public override string ToString() { return title; }
        static string Title(IntPtr h) {
            var text=new StringBuilder(256); GetWindowText(h,text,text.Capacity);
            return text.ToString();
        }
        internal Target(IntPtr h) {
            handle=h; title=Title(h); GetWindowThreadProcessId(h,out pid);
            using(var p=Process.GetProcessById(pid)) {
                started=p.StartTime.ToFileTimeUtc();
                string name=p.ProcessName.ToLowerInvariant();
                if(new[]{"systemsettings","credentialui","consent","logonui","keepass","1password","bitwarden","powershell","pwsh","cmd","windowsterminal","regedit","mmc","taskmgr","securityhealth"}.Any(name.Contains))
                    throw new InvalidOperationException("Protected application");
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
            if(owner!=pid || !IsWindowVisible(handle) || IsIconic(handle) || Title(handle)!=title)
                throw new InvalidOperationException("Target changed");
            using(var p=Process.GetProcessById(pid))
                if(p.StartTime.ToFileTimeUtc()!=started) throw new InvalidOperationException();
        }
        internal List<Node> Observe(CancellationToken token) {
            Validate();
            var root=AutomationElement.FromHandle(handle);
            var watch=Stopwatch.StartNew();
            int budget=320;
            var nodes=new List<Node>();
            Walk(root,nodes,0,ref budget,watch,token);
            Validate();
            if(nodes.Count==0) throw new InvalidOperationException();
            return nodes;
        }
        void Walk(AutomationElement e,List<Node> nodes,int depth,ref int budget,Stopwatch clock,CancellationToken token) {
            token.ThrowIfCancellationRequested();
            if(--budget<0 || nodes.Count>=60 || depth>18) return;
            if(clock.ElapsedMilliseconds>5000) throw new TimeoutException();
            var state=e.Current;
            if(state.ProcessId!=pid || state.IsOffscreen || state.IsPassword || !state.IsEnabled) return;
            if(depth>0) {
                string name=state.Name.Trim();
                if(Planner.Private(name)) return;
                var type=state.ControlType;
                if(name.Length>0 && name.Length<=100 && type!=ControlType.Document && type!=ControlType.Pane) {
                    var caps=new List<string>{"read"};
                    string value=null;
                    object pattern;
                    if(type==ControlType.Button && e.TryGetCurrentPattern(InvokePattern.Pattern,out pattern)) caps.Add("press");
                    if(type==ControlType.Edit) {
                        if(!Object.Equals(e.GetCurrentPropertyValue(AutomationElement.IsPasswordProperty,true),false) ||
                           !e.TryGetCurrentPattern(ValuePattern.Pattern,out pattern)) return;
                        var v=((ValuePattern)pattern).Current;
                        value=v.Value;
                        if(value.Length>200 || Planner.Private(value) || (value!="" && name.Contains(value))) return;
                        if(!v.IsReadOnly) caps.Add("replace");
                    }
                    if(e.TryGetCurrentPattern(ScrollPattern.Pattern,out pattern) && ((ScrollPattern)pattern).Current.VerticallyScrollable)
                        caps.AddRange(new[]{"scrollDown","scrollUp"});
                    nodes.Add(new Node {id=nodes.Count+1,name=name,role=type.ProgrammaticName,empty=value=="",value=value,
                        actions=caps.ToArray(),element=e,identity=String.Join(".",e.GetRuntimeId())});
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
            if(e.Current.IsPassword || !e.Current.IsEnabled || e.Current.IsOffscreen || e.Current.ProcessId!=pid)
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
            } else if(step.op=="scrollDown" || step.op=="scrollUp") {
                var p=(ScrollPattern)e.GetCurrentPattern(ScrollPattern.Pattern);
                token.ThrowIfCancellationRequested();
                p.Scroll(ScrollAmount.NoAmount,step.op=="scrollDown"?ScrollAmount.LargeIncrement:ScrollAmount.LargeDecrement);
            } else throw new InvalidOperationException();
        }
    }
}
