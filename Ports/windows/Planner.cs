using System;
using System.IO;
using System.Net;
using System.Text;
using System.Linq;
using System.Text.RegularExpressions;
using System.Collections.Generic;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace OpenSkyDive {
    internal sealed class Node {
        public int id;
        public string name, role;
        public string[] actions;
        public bool empty;
        internal string identity, value;
        internal double? scrollPosition;
        internal bool safePress, nativeTab;
        internal System.Windows.Automation.AutomationElement element;
        internal bool Same(Node n) {
            return n != null && id == n.id && identity == n.identity && name == n.name && scrollPosition==n.scrollPosition &&
                role == n.role && value == n.value && safePress==n.safePress && nativeTab==n.nativeTab && actions.SequenceEqual(n.actions);
        }
    }
    internal sealed class Step {
        public string op, text, summary;
        public Node node;
        public int[] path;
        public bool Review {
            get { return op=="gesture" || op=="replace" || (op=="select" && !node.nativeTab) || (op=="press" && !node.safePress); }
        }
        public string Describe() {
            if(op=="gesture")return (path.Length==2?"点击":"拖动")+" · "+String.Join(", ",path);
            return op + "  “" + node.name + "”" + (op=="replace" ? "  →  “" + text + "”" : "");
        }
    }
    internal static class Planner {
        static readonly Regex secrets = new Regex(@"password|passcode|secret|private key|api[ _-]?key|access token|one.time|verification code|security code|sk-[a-z0-9_-]{12}|[\w.+-]+@[\w.-]+\.\w+|\d{6,}|密码|口令|验证码|密钥|银行卡|信用卡|支付密码|seed phrase", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        internal static bool Private(string text) {
            return secrets.IsMatch(text ?? "") || (text ?? "").Any(c => Char.IsControl(c) || Char.GetUnicodeCategory(c)==System.Globalization.UnicodeCategory.Format);
        }
        static JavaScriptSerializer Json() { return new JavaScriptSerializer { MaxJsonLength=3145728, RecursionLimit=18 }; }
        internal static Step Decode(string raw, List<Node> nodes,bool visual=false) {
            var obj=Json().DeserializeObject(raw) as Dictionary<string,object>;
            if(obj==null || obj.Keys.Any(k=>k!="operation" && k!="target" && k!="text" && k!="summary" && k!="path"))
                throw new InvalidDataException();
            var s=new Step {op=obj["operation"] as string, summary=obj["summary"] as string};
            if(String.IsNullOrWhiteSpace(s.summary) || s.summary.Length>600) throw new InvalidDataException();
            if(s.op=="done" || s.op=="blocked") return s;
            if(!(obj["target"] is int)) throw new InvalidDataException();
            if(visual && s.op=="gesture" && (int)obj["target"]==0) {
                s.node=Visual.Surface();
                s.path=((object[])obj["path"]).Cast<int>().ToArray();
                if(s.path.Length<2 || s.path.Length>128 || s.path.Length%2!=0 || s.path.Any(p=>p<0||p>1000))throw new InvalidDataException();
                return s;
            }
            if(obj.ContainsKey("path"))throw new InvalidDataException();
            s.node=nodes.Single(n=>n.id==(int)obj["target"] && n.actions.Contains(s.op));
            if(s.op=="replace") {
                s.text=obj["text"] as string;
                if(String.IsNullOrWhiteSpace(s.text) || s.text.Length>200 || Private(s.text)) throw new InvalidDataException();
            } else if(obj.ContainsKey("text") && obj["text"] != null && !Object.Equals(obj["text"],"")) throw new InvalidDataException();
            return s;
        }
        internal static Step Local(string task, List<Node> nodes) {
            var m=Regex.Match(task,@"^(read|press|replace|scrollDown|scrollUp|读取|点击|填写|下滚|上滚)\s+([^=]+?)(?:=(.+))?$",RegexOptions.IgnoreCase);
            if(!m.Success) throw new InvalidDataException();
            var ops=new[]{"read","press","replace","scrollDown","scrollUp"};
            var names=new[]{"读取","点击","填写","下滚","上滚"};
            int ix=Array.FindIndex(ops,x=>String.Equals(x,m.Groups[1].Value,StringComparison.OrdinalIgnoreCase));
            string op=ops[ix<0 ? Array.IndexOf(names,m.Groups[1].Value) : ix];
            var label=m.Groups[2].Value.Trim();
            var matches=nodes.Where(n=>n.name.Equals(label,StringComparison.OrdinalIgnoreCase) && n.actions.Contains(op));
            var item=op=="read"?matches.OrderByDescending(n=>n.name==label).First():matches.Single();
            return Decode(Json().Serialize(new { operation=op,target=item.id,text=m.Groups[3].Value,summary="Local" }),nodes);
        }
        internal static string PageTitle(List<Node> nodes) {
            var page=nodes.FirstOrDefault(n=>n.role=="ControlType.Document");
            return page==null?"":page.name;
        }
        internal static string Payload(string model,string task,List<Node> nodes,List<string> receipts,string jpeg=null,Uri destination=null) {
            string prompt=Resource("instructions");
            if(PageTitle(nodes)!="")prompt+="\nOnly the current viewport is listed. When looking for an item within a section, "+
                "scroll the document to inspect more of the list before opening a differently named section. "+
                "Check page transitions in history. Avoid returning to the page you just left unless the task requires it.";
            var json=Json();
            var recent=receipts.Skip(Math.Max(0,receipts.Count-12)).ToList();
            if(receipts.Count>12)recent.Insert(0,(receipts.Count-12)+" earlier steps omitted. Verify current state.");
            var controls=nodes.ToList();
            if(jpeg!=null)controls.Add(Visual.Surface());
            var observed=json.Serialize(new {goal=task,controls=controls,history=recent});
            object body=observed;
            if(jpeg!=null)body=new object[]{new {type="text",text=observed},
                new {type="image_url",image_url=new {url="data:image/jpeg;base64,"+jpeg}}};
            return Messages(model,prompt,body,destination);
        }
        internal static string Resource(string name){
            using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
            using(var reader=new StreamReader(stream))return reader.ReadToEnd();
        }
        internal static string Messages(string model,string prompt,object body,Uri destination) {
            var json=Json();
            var request=new Dictionary<string,object>{
                {"model",model},{"messages",new object[]{
                    new{role="system",content=prompt}, new{role="user",content=body}}}};
            if(destination!=null && destination.Host=="api.openai.com")request["store"]=false;
            return json.Serialize(request);
        }
        internal static Uri Endpoint(string url) {
            var uri=new Uri(url,UriKind.Absolute);
            if(uri.Scheme!="https" || uri.UserInfo!="" || uri.Query!="" || uri.Fragment!="" || !uri.AbsolutePath.EndsWith("/chat/completions",StringComparison.Ordinal))
                throw new InvalidDataException();
            return uri;
        }
        internal static Step Response(string body,List<Node> nodes,bool visual=false) {
            return Decode(Content(body),nodes,visual);
        }
        static string Content(string body) {
            var obj=(Dictionary<string,object>)Json().DeserializeObject(body);
            var choice=(Dictionary<string,object>)((object[])obj["choices"]).Single();
            if(choice.ContainsKey("finish_reason") && !Object.Equals(choice["finish_reason"],"stop"))throw new InvalidDataException();
            return (string)((Dictionary<string,object>)choice["message"])["content"];
        }
        internal static async Task<Step> Next(Uri endpoint,string key,string model,string task,List<Node> nodes,List<string> receipts,CancellationToken token,string jpeg=null) {
            var result=await Ask(endpoint,key,Payload(model,task,nodes,receipts,jpeg,endpoint),token);
            return Decode(result,nodes,jpeg!=null);
        }
        internal static async Task<string> Ask(Uri endpoint,string key,string body,CancellationToken token) {
            // The standalone framework compiler still targets a legacy CLR
            // compatibility profile. Opt into TLS 1.2 for this process only.
            ServicePointManager.SecurityProtocol=SecurityProtocolType.Tls12;
            var req=(HttpWebRequest)WebRequest.Create(endpoint);
            req.AllowAutoRedirect=false;
            req.ServicePoint.Expect100Continue=false;
            req.Method="POST"; req.ContentType="application/json";
            req.Headers[HttpRequestHeader.Authorization]="Bearer "+key;
            byte[] data=Encoding.UTF8.GetBytes(body);
            req.ContentLength=data.Length;
            using(var timeout=CancellationTokenSource.CreateLinkedTokenSource(token)) {
                timeout.CancelAfter(75000);
                using(timeout.Token.Register(req.Abort)) {
                    using(var sink=await req.GetRequestStreamAsync()) await sink.WriteAsync(data,0,data.Length,timeout.Token);
                    using(var reply=(HttpWebResponse)await req.GetResponseAsync())
                    using(var reader=new StreamReader(reply.GetResponseStream(),Encoding.UTF8)) {
                        if(reply.StatusCode!=HttpStatusCode.OK) throw new InvalidDataException();
                        var chars=new char[131073];
                        int len=await reader.ReadBlockAsync(chars,0,chars.Length);
                        if(len==chars.Length) throw new InvalidDataException();
                        return Content(new string(chars,0,len));
                    }
                }
            }
        }
    }
}
