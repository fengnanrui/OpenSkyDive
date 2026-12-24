using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.IO;
using System.Windows.Automation;
using System.Web.Script.Serialization;

namespace OpenSkyDive {
    // Only link targets published by the selected browser's document are
    // available. Do not fall back to the address bar or mouse coordinates.
    internal sealed partial class Target {
        internal sealed class Page {
            internal string path,title,excerpt;
            internal List<Link> links=new List<Link>();
        }
        internal sealed class Link {
            internal AutomationElement element;
            public int id;
            public string name,path;
        }
        static readonly Regex Route=new Regex(Planner.Resource("route").Trim(),RegexOptions.CultureInvariant);
        static readonly Regex Restricted=new Regex(Planner.Resource("restricted").Trim(),RegexOptions.CultureInvariant|RegexOptions.IgnoreCase);
        internal static bool Article(string url,string origin,string name) {
            return !String.IsNullOrEmpty(url) && url.Length<=384 && Route.IsMatch(url) &&
                url.StartsWith(origin+"/",StringComparison.Ordinal) && !Planner.Private(url) &&
                !Planner.Private(name) && !Restricted.IsMatch(url.Substring(origin.Length)) && !Restricted.IsMatch(name);
        }
        internal Page ReadPage(string expected,HashSet<string> visited,CancellationToken token) {
            Validate();
            var doc=Document(AutomationElement.FromHandle(content),token);
            string url=CheckSite(doc);
            if(!Article(url,origin,"") || (expected!=null && origin+expected!=url) ||
                doc.Current.IsPassword || Planner.Private(doc.Current.Name))
                throw new InvalidDataException("Unexpected page");
            var title=doc.Current.Name;
            var page=new Page{path=url.Substring(origin.Length),title=title};
            var parts=doc.FindAll(TreeScope.Descendants,new OrCondition(
                new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Hyperlink),
                new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Edit),
                new PropertyCondition(AutomationElement.IsPasswordProperty,true)));
            if(parts.Count>600)throw new InvalidDataException("Large document");
            var lines=new List<string>();
            foreach(AutomationElement el in parts) {
                token.ThrowIfCancellationRequested();
                var info=el.Current;
                if(info.IsPassword)throw new InvalidDataException();
                if(info.ControlType==ControlType.Edit)continue;
                object value;
                if(!info.IsEnabled || info.ProcessId!=contentPid || info.Name.Length==0 || info.Name.Length>120 ||
                    !el.TryGetCurrentPattern(ValuePattern.Pattern,out value))continue;
                string address=((ValuePattern)value).Current.Value;
                if(address==url || !Article(address,origin,info.Name) || visited.Contains(address.Substring(origin.Length)))continue;
                if(!el.TryGetCurrentPattern(InvokePattern.Pattern,out value))continue;
                page.links.Add(new Link{id=page.links.Count+1,name=info.Name,path=address.Substring(origin.Length),element=el});
                if(page.links.Count==240)break;
            }
            // Static text only. TextPattern.DocumentRange can include form
            // inputs and account menus that are outside the article.
            var labels=doc.FindAll(TreeScope.Descendants,new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Text));
            int length=0;
            foreach(AutomationElement label in labels) {
                token.ThrowIfCancellationRequested();
                string line=Regex.Replace(label.Current.Name,@"\s+"," ").Trim();
                if(line.Length<2 || Planner.Private(line))continue;
                lines.Add(line.Substring(0,Math.Min(line.Length,1200)));
                length+=lines.Last().Length;
                if(length>=2800 || lines.Count>=60)break;
            }
            page.excerpt=String.Join("\n",lines);
            Validate();
            if(page.excerpt.Length==0 || CheckSite(Document(AutomationElement.FromHandle(content),token))!=url)
                throw new InvalidDataException("Empty or changing document");
            return page;
        }
        internal void Visit(Page before,Link link,HashSet<string> visited,CancellationToken token){
            var now=ReadPage(before.path,visited,token);
            if(now.title!=before.title || now.excerpt!=before.excerpt)throw new InvalidDataException();
            var current=now.links.Single(n=>n.id==link.id && n.name==link.name && n.path==link.path);
            var action=(InvokePattern)current.element.GetCurrentPattern(InvokePattern.Pattern);
            token.ThrowIfCancellationRequested();
            action.Invoke();
        }
    }

    internal sealed class Reading {
        readonly List<string> notes=new List<string>();
        readonly HashSet<string> visited=new HashSet<string>();
        string expected;
        internal async Task<string> Run(Target target,Uri url,string key,string model,string goal,Action<string> progress,CancellationToken token) {
            var json=new JavaScriptSerializer();
            while(notes.Count<48){
                token.ThrowIfCancellationRequested();
                Target.Page page=null;
                // Wait for UIA to publish the requested document. No retry
                // of Invoke, including when resuming a suspended operation.
                for(int attempt=0;attempt<40;attempt++){
                    try {page=await Task.Run(()=>target.ReadPage(expected,visited,token),token);break;}
                    catch(InvalidDataException){if(expected==null || attempt==39)throw;}
                    catch(ElementNotAvailableException){if(attempt==39)throw;}
                    await Task.Delay(400,token);
                }
                token.ThrowIfCancellationRequested();
                expected=page.path;
                progress("阅读中 · "+(notes.Count+1)+" · "+page.path+Environment.NewLine+notes.LastOrDefault());
                string data=json.Serialize(new {goal,notes,page.title,page.path,page.excerpt,page.links});
                string body=Planner.Messages(model,Planner.Resource("reader"),data,url);
                string result=await Planner.Ask(url,key,body,token);
                token.ThrowIfCancellationRequested();
                var obj=(Dictionary<string,object>)json.DeserializeObject(result);
                string op=obj["operation"] as string,note=obj["summary"] as string;
                if(String.IsNullOrWhiteSpace(note) || note.Length>2400)throw new InvalidDataException();
                if(op=="done" || op=="blocked"){
                    var fresh=await Task.Run(()=>target.ReadPage(expected,visited,token),token);
                    token.ThrowIfCancellationRequested();
                    if(fresh.excerpt!=page.excerpt)throw new InvalidDataException();
                    return op+" · "+(notes.Count+1)+" · "+page.path+Environment.NewLine+note+Environment.NewLine+
                        String.Join(Environment.NewLine,notes);
                }
                if(op!="visit" || note.Length>300 || !(obj["target"] is int) || notes.Count==47)
                    throw new InvalidDataException();
                var link=page.links.Single(n=>n.id==(int)obj["target"]);
                progress("打开 · "+link.path);
                await Task.Run(()=>target.Visit(page,link,visited,token),token);
                notes.Add(page.path+" · "+note);visited.Add(page.path);
                expected=link.path;
                await Task.Delay(450,token);
            }
            throw new InvalidDataException();
        }
    }
}
