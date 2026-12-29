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
        internal string View(CancellationToken token,out System.Drawing.Rectangle area){
            Validate();
            var root=AutomationElement.FromHandle(content);
            var docs=root.FindAll(TreeScope.Descendants,new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Document))
                .Cast<AutomationElement>().Where(d=>!d.Current.IsOffscreen).ToList();
            // Nested documents are pixels only. More than one top document
            // (for example a split tab) has no unambiguous sharing scope.
            var top=docs.Where(d=>{
                var parent=TreeWalker.ControlViewWalker.GetParent(d);
                while(parent!=null && !Automation.Compare(parent,root)){
                    if(parent.Current.ControlType==ControlType.Document)return false;
                    parent=TreeWalker.ControlViewWalker.GetParent(parent);
                }
                return parent!=null;
            }).Single();
            token.ThrowIfCancellationRequested();
            var address=CheckSite(top);
            var box=top.Current.BoundingRectangle;
            if(box.IsEmpty || Restricted.IsMatch(new Uri(address).AbsolutePath) || Planner.Private(address) ||
               top.Current.IsPassword || top.FindFirst(TreeScope.Descendants,
                new PropertyCondition(AutomationElement.IsPasswordProperty,true))!=null)throw new InvalidDataException();
            area=System.Drawing.Rectangle.FromLTRB((int)Math.Ceiling(box.Left),(int)Math.Ceiling(box.Top),(int)box.Right,(int)box.Bottom);
            return address;
        }
        internal sealed class Crop {
            internal string page,source;
            internal bool embedded;
            internal System.Drawing.Rectangle rect;
            internal Visual frame;
            internal AutomationElement element;
            internal void Tap(int x,int y,CancellationToken token){
                var point=new System.Windows.Point(rect.X+x*(rect.Width-1)/1000,rect.Y+y*(rect.Height-1)/1000);
                var hit=AutomationElement.FromPoint(point);
                while(hit!=null && !Automation.Compare(hit,element)){
                    var type=hit.Current.ControlType;
                    if(hit.Current.IsPassword || type==ControlType.Button || type==ControlType.Hyperlink ||
                       type==ControlType.Edit || type==ControlType.Document)throw new InvalidDataException();
                    hit=TreeWalker.RawViewWalker.GetParent(hit);
                }
                if(hit==null)throw new InvalidDataException();
                frame.Dispatch(new[]{x,y},token);
            }
            internal bool Same(Crop other){
                return page==other.page && source==other.source && embedded==other.embedded && rect==other.rect;
            }
        }
        internal Crop Capture(CancellationToken token){
            System.Drawing.Rectangle viewport;
            var page=View(token,out viewport);
            var root=AutomationElement.FromHandle(content);
            var candidates=new List<Crop>();
            var nodes=root.FindAll(TreeScope.Descendants,new OrCondition(
                new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Document),
                new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Image)));
            foreach(AutomationElement node in nodes){
                token.ThrowIfCancellationRequested();
                var box=node.Current.BoundingRectangle;
                if(node.Current.IsOffscreen || box.IsEmpty)continue;
                var rect=System.Drawing.Rectangle.Intersect(viewport,System.Drawing.Rectangle.FromLTRB(
                    (int)Math.Ceiling(box.Left),(int)Math.Ceiling(box.Top),(int)box.Right,(int)box.Bottom));
                if(rect.Width<100 || rect.Height<60)continue;
                bool embedded=node.Current.ControlType==ControlType.Document;
                string source=page;
                if(embedded){
                    object value;Uri site;
                    if(!node.TryGetCurrentPattern(ValuePattern.Pattern,out value))continue;
                    source=((ValuePattern)value).Current.Value;
                    if(source==page || !Uri.TryCreate(source,UriKind.Absolute,out site) || site.Scheme!="https" ||
                       site.UserInfo!="" || Restricted.IsMatch(site.AbsolutePath) || Planner.Private(source))continue;
                }
                var parent=TreeWalker.ControlViewWalker.GetParent(node);
                while(parent!=null && parent.Current.ControlType!=ControlType.Document &&
                      parent.Current.ControlType!=ControlType.Button && parent.Current.ControlType!=ControlType.Hyperlink)
                    parent=TreeWalker.ControlViewWalker.GetParent(parent);
                if(parent==null || parent.Current.ControlType!=ControlType.Document || CheckSite(parent)!=page)continue;
                candidates.Add(new Crop{element=node,page=page,source=source,embedded=embedded,rect=rect});
            }
            var chosen=candidates.OrderByDescending(c=>c.rect.Width*c.rect.Height).First();
            chosen.frame=new Visual(handle,chosen.rect);
            return chosen;
        }
        internal bool Home(CancellationToken token){
            Validate();
            var url=CheckSite(Document(AutomationElement.FromHandle(content),token));
            return url==origin+"/";
        }
        internal static bool SearchWord(string goal,string word){
            return word!=null && Regex.IsMatch(word,@"\A[\p{L}\p{N}][\p{L}\p{N} -]{0,63}\z") &&
                goal.Contains(word) && !Planner.Private(word);
        }
        internal void Search(string query,CancellationToken token,string article=null){
            string targetURL=article==null?origin+"/":origin+article;
            Validate();
            var doc=Document(AutomationElement.FromHandle(content),token);
            if(CheckSite(doc)!=targetURL || doc.FindFirst(TreeScope.Descendants,
                new PropertyCondition(AutomationElement.IsPasswordProperty,true))!=null)throw new InvalidDataException();
            var controls=doc.FindAll(TreeScope.Descendants,new OrCondition(
                new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Button),
                new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Edit)))
                .Cast<AutomationElement>().Where(x=>x.Current.ProcessId==contentPid && !x.Current.IsOffscreen &&
                x.Current.IsEnabled && Regex.IsMatch(x.Current.Name,@"^(Search|搜索|站内搜索|Site search)$",RegexOptions.IgnoreCase)).ToArray();
            var field=controls.Single(x=>x.Current.ControlType==ControlType.Edit);
            var button=controls.Single(x=>x.Current.ControlType==ControlType.Button);
            var value=(ValuePattern)field.GetCurrentPattern(ValuePattern.Pattern);
            var invoke=(InvokePattern)button.GetCurrentPattern(InvokePattern.Pattern);
            if(value.Current.IsReadOnly || value.Current.Value.Length!=0)throw new InvalidDataException();
            token.ThrowIfCancellationRequested();
            value.SetValue(query);
            Validate();
            if(CheckSite(Document(AutomationElement.FromHandle(content),token))!=targetURL ||
               value.Current.Value!=query || button.Current.IsOffscreen || !button.Current.IsEnabled)
                throw new InvalidDataException();
            token.ThrowIfCancellationRequested();
            if(article==null)invoke.Invoke();
        }
        internal Page ReadPage(string expected,HashSet<string> visited,CancellationToken token,string query=null,string include="") {
            Validate();
            var doc=Document(AutomationElement.FromHandle(content),token);
            string url=CheckSite(doc);
            bool results=query!=null && new[]{"term","q","query"}.Any(k=>
                url==origin+"/search?"+k+"="+Uri.EscapeDataString(query) ||
                url==origin+"/search?"+k+"="+Uri.EscapeDataString(query).Replace("%20","+"));
            if((!results && !Article(url,origin,"")) || (expected!=null && origin+expected!=url) ||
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
                if(!info.IsEnabled || info.ProcessId!=contentPid || info.Name.Length==0 || (!results && info.Name.Length>120) ||
                    !el.TryGetCurrentPattern(ValuePattern.Pattern,out value))continue;
                string address=((ValuePattern)value).Current.Value;
                if(String.IsNullOrEmpty(address) || !address.StartsWith(origin+"/",StringComparison.Ordinal))continue;
                // Chromium includes the entire snippet in a search card's name.
                // Resolve long labels from the validated path, never the snippet.
                string name=results && info.Name.Length>120 ? address.Substring(address.LastIndexOf('/')+1).Replace('-',' ') : info.Name;
                if(results && (name+" "+address.Substring(origin.Length)).IndexOf(include,StringComparison.OrdinalIgnoreCase)<0)continue;
                if(address==url || !Article(address,origin,name) || visited.Contains(address.Substring(origin.Length)))continue;
                if(!el.TryGetCurrentPattern(InvokePattern.Pattern,out value))continue;
                page.links.Add(new Link{id=page.links.Count+1,name=name,path=address.Substring(origin.Length),element=el});
                if(page.links.Count==240)break;
            }
            if(results){
                if(page.links.Count==0 || CheckSite(Document(AutomationElement.FromHandle(content),token))!=url)throw new InvalidDataException();
                page.excerpt="Filtered search results. Open a matching article.";
                return page;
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
        internal void Visit(Page before,Link link,HashSet<string> visited,CancellationToken token,string query,string include){
            var now=ReadPage(before.path,visited,token,query,include);
            if(now.title!=before.title || now.excerpt!=before.excerpt)throw new InvalidDataException();
            var current=now.links.Single(n=>n.id==link.id && n.name==link.name && n.path==link.path);
            var action=(InvokePattern)current.element.GetCurrentPattern(InvokePattern.Pattern);
            token.ThrowIfCancellationRequested();
            action.Invoke();
        }
    }

    internal sealed class Reading {
        internal string Answer { get; private set; }
        readonly List<string> notes=new List<string>();
        readonly HashSet<string> visited=new HashSet<string>();
        string expected,query,include="";
        internal string Focus {get;private set;}
        static readonly Regex Unsafe=new Regex(Planner.Resource("unsafe-pick").Trim(),RegexOptions.IgnoreCase|RegexOptions.CultureInvariant);
        internal static bool Quoted(string task,string word){
            return !String.IsNullOrWhiteSpace(word) && word.Length>=2 && word.Length<=64 &&
                !Planner.Private(word) && !Unsafe.IsMatch(word) &&
                (task.Contains("\""+word+"\"") || task.Contains("“"+word+"”") || task.Contains("「"+word+"」"));
        }
        internal async Task<string> Select(Target target,Uri url,string key,string model,string goal,Action<string> progress,CancellationToken token){
            Answer=null;
            var shot=await Task.Run(()=>target.Capture(token),token);
            token.ThrowIfCancellationRequested();
            if(!shot.frame.Preview(null,"仅在可信区域点选引号内的图例或选项（最多四次），连续分享至 "+url.Host))
                return "已取消。";
            token.ThrowIfCancellationRequested();
            progress("返回选中的浏览器…");
            shot.frame.Activate();
            await Task.Delay(500,token);
            var json=new JavaScriptSerializer();
            var attempted=new List<string>();
            int changes=0;
            while(true){
                string selected=null,op=null;
                int x=0,y=0;
                object candidate=null;
                progress("检查已选区域 · "+String.Join(" → ",attempted));
                for(int pass=0;pass<2;pass++){
                    string text=json.Serialize(new{goal,attempted,candidate});
                    object[] body={new {type="text",text},new {type="image_url",image_url=new {url="data:image/jpeg;base64,"+shot.frame.jpeg}}};
                    string raw=await Task.Run(()=>Planner.Ask(url,key,Planner.Messages(model,Planner.Resource("pick"),body,url),token),token);
                    token.ThrowIfCancellationRequested();
                    var obj=(Dictionary<string,object>)json.DeserializeObject(raw);
                    var action=obj["operation"] as string;
                    if(pass==0 && action=="done" && attempted.Count>0){
                        string summary=obj["summary"] as string;
                        if(String.IsNullOrWhiteSpace(summary) || summary.Length>600 || Planner.Private(summary))throw new InvalidDataException();
                        return "done · "+String.Join(" → ",attempted)+Environment.NewLine+summary;
                    }
                    if(action!="option" && action!="legend")throw new InvalidDataException();
                    var label=obj["label"] as string;
                    if((action=="option" && !shot.embedded) ||
                       !Quoted(goal,label) || attempted.Count>=4 || attempted.Contains(label) ||
                       !(obj["x"] is int) || !(obj["y"] is int))throw new InvalidDataException();
                    int a=(int)obj["x"],b=(int)obj["y"];
                    if(a<5 || a>995 || b<5 || b>995)throw new InvalidDataException();
                    if(pass==0){x=a;y=b;selected=label;op=action;candidate=obj;}
                    else if(action!=op || label!=selected || Math.Abs(a-x)>30 || Math.Abs(b-y)>30)throw new InvalidDataException();
                }
                progress("正在点选 · "+selected);
                var fresh=await Task.Run(()=>target.Capture(token),token);
                if(!shot.Same(fresh))throw new InvalidDataException();
                if(fresh.frame.jpeg!=shot.frame.jpeg){
                    if(++changes>2)throw new InvalidDataException();
                    shot=fresh;continue;
                }
                await Task.Run(()=>fresh.Tap(x,y,token),token);
                attempted.Add(selected);
                await Task.Delay(1700,token);
                var after=await Task.Run(()=>target.Capture(token),token);
                if(!shot.Same(after) || after.frame.jpeg==shot.frame.jpeg)throw new InvalidDataException();
                shot=after;
            }
        }
        internal static bool Locate(string file,string answer,string word,CancellationToken token){
            var root=AutomationElement.RootElement;
            for(int i=0;i<25;i++){
                if(token.WaitHandle.WaitOne(200))token.ThrowIfCancellationRequested();
                var windows=root.FindAll(TreeScope.Children,Condition.TrueCondition);
                foreach(AutomationElement window in windows){
                    try {
                        if(!window.Current.Name.Contains(Path.GetFileNameWithoutExtension(file)))continue;
                        using(var process=System.Diagnostics.Process.GetProcessById(window.Current.ProcessId))
                            if(!process.ProcessName.Equals("notepad",StringComparison.OrdinalIgnoreCase))continue;
                        var fields=window.FindAll(TreeScope.Descendants,new OrCondition(
                            new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Document),
                            new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Edit)));
                        foreach(AutomationElement edit in fields){
                            object pattern;
                            if(edit.Current.IsOffscreen || edit.Current.IsPassword || !edit.TryGetCurrentPattern(TextPattern.Pattern,out pattern))continue;
                            var text=(TextPattern)pattern;
                            var content=text.DocumentRange;
                            if(Regex.Replace(content.GetText(3000).TrimEnd('\r','\n'),@"\r\n?","\n")!=answer.Replace("\r\n","\n"))continue;
                            var range=content.FindText(word,false,false);
                            if(range==null)continue;
                            token.ThrowIfCancellationRequested();
                            range.Select();
                            if(text.GetSelection().Any(s=>s.GetText(-1)==word))return true;
                        }
                    }catch(ElementNotAvailableException){
                        // The modern Notepad replaces its startup window and tab while opening the file.
                    }
                }
            }
            return false;
        }
        internal async Task<string> Inspect(Target target,Uri url,string key,string model,string goal,Action<string> progress,CancellationToken token){
            Answer=null;
            System.Drawing.Rectangle area=System.Drawing.Rectangle.Empty;
            string address=await Task.Run(()=>target.View(token,out area),token);
            var frame=await Task.Run(()=>new Visual(target.handle,area),token);
            token.ThrowIfCancellationRequested();
            if(!frame.Preview(null,"分享这张网页图给 "+url.Host))return "已取消图像分享。";
            string evidence="";
            for(int phase=1;phase<=2;phase++){
                token.ThrowIfCancellationRequested();
                if(address!=await Task.Run(()=>target.View(token,out area),token))throw new InvalidDataException();
                progress(phase==1?"读取图表与嵌入内容…":"核对画面与数据…");
                string text=new JavaScriptSerializer().Serialize(new {phase,goal,observations=evidence});
                object[] body={new {type="text",text},new {type="image_url",image_url=new {url="data:image/jpeg;base64,"+frame.jpeg}}};
                string raw=await Task.Run(()=>Planner.Ask(url,key,Planner.Messages(model,Planner.Resource("inspect"),body,url),token),token);
                token.ThrowIfCancellationRequested();
                progress("已获取读图结果，核对网页来源…");
                var step=Planner.Decode(raw,new List<Node>());
                if(step.op!="done" || Planner.Private(step.summary.Replace("\n"," ").Replace("\r"," ")))throw new InvalidDataException();
                evidence=step.summary;
            }
            token.ThrowIfCancellationRequested();
            if(address!=await Task.Run(()=>target.View(token,out area),token))throw new InvalidDataException();
            Answer=evidence;
            return "done · snapshot"+Environment.NewLine+evidence;
        }
        internal async Task<string> Run(Target target,Uri url,string key,string model,string goal,Action<string> progress,CancellationToken token,bool draft) {
            var json=new JavaScriptSerializer();
            Answer=null;
            if(expected==null && await Task.Run(()=>target.Home(token),token)){
                progress("正在提取站内搜索词…");
                var response=await Planner.Ask(url,key,Planner.Messages(model,Planner.Resource("finder"),goal,url),token);
                var terms=(Dictionary<string,object>)json.DeserializeObject(response);
                query=terms["query"] as string;include=terms["include"] as string;
                if(!Target.SearchWord(goal,query) || (include!="" && !Target.SearchWord(goal,include)))throw new InvalidDataException();
                object word;
                Focus=terms.TryGetValue("focus",out word)?word as string:"";
                if(!String.IsNullOrEmpty(Focus) && (!Target.SearchWord(goal,Focus) || !Quoted(goal,Focus)))throw new InvalidDataException();
                progress("搜索 · "+query+" · "+include);
                token.ThrowIfCancellationRequested();
                await Task.Run(()=>target.Search(query,token),token);
                // Never replay a submitted query on resume.
                expected="";
                await Task.Delay(500,token);
            }
            while(notes.Count<48){
                token.ThrowIfCancellationRequested();
                Target.Page page=null;
                // Wait for UIA to publish the requested document. No retry
                // of Invoke, including when resuming a suspended operation.
                for(int attempt=0;attempt<40;attempt++){
                    try {
                        page=await Task.Run(()=>target.ReadPage(expected==""?null:expected,visited,token,query,include),token);
                        if(expected=="" && !page.path.StartsWith("/search?"))throw new InvalidDataException();
                        break;
                    }
                    catch(InvalidDataException){if(expected==null || attempt==39)throw;}
                    catch(ElementNotAvailableException){if(attempt==39)throw;}
                    await Task.Delay(400,token);
                }
                token.ThrowIfCancellationRequested();
                expected=page.path;
                bool matches=expected.StartsWith("/search?");
                progress("阅读中 · "+(notes.Count+1)+" · "+page.path+Environment.NewLine+notes.LastOrDefault());
                string data=json.Serialize(new {goal,notes,search=query==null?null:new {query,include},page.title,page.path,page.excerpt,page.links});
                string body=Planner.Messages(model,Planner.Resource("reader"),data,url);
                string result=await Planner.Ask(url,key,body,token);
                token.ThrowIfCancellationRequested();
                var obj=(Dictionary<string,object>)json.DeserializeObject(result);
                string op=obj["operation"] as string,note=obj["summary"] as string;
                if(String.IsNullOrWhiteSpace(note) || note.Length>2400)throw new InvalidDataException();
                if(op=="done" || op=="blocked"){
                    if(matches && op=="done")throw new InvalidDataException();
                    var fresh=await Task.Run(()=>target.ReadPage(expected,visited,token,query,include),token);
                    token.ThrowIfCancellationRequested();
                    if(fresh.excerpt!=page.excerpt)throw new InvalidDataException();
                    if(op=="done"){
                        if(draft && !String.IsNullOrEmpty(Focus)){
                            if(query==null || !note.Contains(Focus) || !Quoted(goal,Focus))throw new InvalidDataException();
                            await Task.Run(()=>target.Search(Focus,token,expected),token);
                            token.ThrowIfCancellationRequested();
                            progress("已填写，未提交 · "+Focus);
                        }
                        Answer=note;
                    }
                    return op+" · "+(notes.Count+1)+" · "+page.path+Environment.NewLine+note+Environment.NewLine+
                        String.Join(Environment.NewLine,notes);
                }
                if(op!="visit" || note.Length>300 || !(obj["target"] is int) || notes.Count==47)
                    throw new InvalidDataException();
                var link=page.links.Single(n=>n.id==(int)obj["target"]);
                progress("打开 · "+link.path);
                await Task.Run(()=>target.Visit(page,link,visited,token,query,include),token);
                notes.Add(page.path+" · "+(matches?page.links.Count+" matches · ":"")+note);visited.Add(page.path);
                expected=link.path;
                await Task.Delay(450,token);
            }
            throw new InvalidDataException();
        }
    }
}
