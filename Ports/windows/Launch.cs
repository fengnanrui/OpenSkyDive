using System;
using System.Collections.Generic;
using System.Text.RegularExpressions;

namespace OpenSkyDive {
    internal static class Launch {
        // Shell names are compared locally. Never pass user or model text to
        // a shell command, URL handler, executable path or argument list.
        internal static void ByName(string input) {
            var name=Regex.Replace(input.Trim(),@"^(打开|启动|open\s+|launch\s+)\s*","",RegexOptions.IgnoreCase);
            if(name.Length==0 || name.Length>90 || Planner.Private(name))throw new ArgumentException();
            dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application"));
            dynamic apps=shell.NameSpace("shell:AppsFolder");
            var found=new List<object>();
            foreach(dynamic app in apps.Items()){
                if(String.Equals((string)app.Name,name,StringComparison.OrdinalIgnoreCase))found.Add(app);
            }
            if(found.Count!=1)throw new ArgumentException();
            dynamic item=found[0];
            item.InvokeVerb();
        }
    }
}
