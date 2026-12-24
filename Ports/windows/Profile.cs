using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Web.Script.Serialization;

namespace OpenSkyDive {
    internal static class Profile {
        private static readonly string folder=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"OpenSkyDive");
        private static readonly string path=Path.Combine(folder,"profile.dpapi");
        internal static string[] Load() {
            if(!File.Exists(path))return null;
            byte[] raw=ProtectedData.Unprotect(File.ReadAllBytes(path),null,DataProtectionScope.CurrentUser);
            try {
                var result=new JavaScriptSerializer().Deserialize<string[]>(Encoding.UTF8.GetString(raw));
                if(result.Length!=3)throw new InvalidDataException();
                Planner.Endpoint(result[0]);return result;
            } finally {Array.Clear(raw,0,raw.Length);}
        }
        internal static void Save(string endpoint,string model,string key) {
            if(String.IsNullOrWhiteSpace(key)||String.IsNullOrWhiteSpace(model))throw new InvalidDataException();
            Planner.Endpoint(endpoint);
            byte[] raw=Encoding.UTF8.GetBytes(new JavaScriptSerializer().Serialize(new[]{endpoint,model,key}));
            try {
                var data=ProtectedData.Protect(raw,null,DataProtectionScope.CurrentUser);
                Directory.CreateDirectory(folder);
                File.WriteAllBytes(path+".new",data);
                if(File.Exists(path))File.Replace(path+".new",path,null);else File.Move(path+".new",path);
            }finally{Array.Clear(raw,0,raw.Length);}
        }
        internal static void Clear(){if(File.Exists(path))File.Delete(path);}
    }
}
