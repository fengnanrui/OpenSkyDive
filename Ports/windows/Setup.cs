using System;
using System.IO;
using System.Reflection;
using System.Windows.Forms;
using System.Diagnostics;

namespace OpenSkyDive {
    // Per-user, portable files only. No elevation, startup entry or service.
    internal static class Installer {
        static void Extract(string output){
            using(var app=Assembly.GetExecutingAssembly().GetManifestResourceStream("application"))
            using(var file=new FileStream(output,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {
                if(app==null)throw new InvalidDataException();
                app.CopyTo(file);file.Flush(true);
            }
            AssemblyName built=AssemblyName.GetAssemblyName(output);
            if(built.Name!="OpenSkyDive" || built.Version!=Assembly.GetExecutingAssembly().GetName().Version)
                throw new InvalidDataException();
        }
        [STAThread] static int Main(string[] args) {
            Application.EnableVisualStyles();
            bool verify=args.Length==1 && args[0]=="--verify";
            string dir=verify?AppDomain.CurrentDomain.BaseDirectory:Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Programs","OpenSkyDive");
            string dest=Path.Combine(dir,"OpenSkyDive.exe");
            if(!verify && MessageBox.Show("安装 OpenSkyDive 到当前账户？\n\n"+dest+
                "\n\n将创建开始菜单快捷方式。已有的同名程序会更新，请先退出运行中的版本。",
                "安装 OpenSkyDive",MessageBoxButtons.OKCancel,MessageBoxIcon.Information)!=DialogResult.OK)return 0;
            string stage=Path.Combine(dir,"OpenSkyDive-"+Guid.NewGuid().ToString("N")+".tmp");
            try {
                Directory.CreateDirectory(dir);
                Extract(stage);
                if(verify)return 0;
                if(File.Exists(dest)){
                    if(AssemblyName.GetAssemblyName(dest).Name!="OpenSkyDive")throw new IOException();
                    File.Replace(stage,dest,null);
                } else File.Move(stage,dest);
                string link=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs),"OpenSkyDive.lnk");
                try {
                    dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
                    dynamic shortcut=shell.CreateShortcut(link);
                    shortcut.TargetPath=dest;shortcut.WorkingDirectory=dir;shortcut.Save();
                }catch(Exception){MessageBox.Show("已安装，无法创建快捷方式。请从这里打开应用\n"+dest);}
                Process.Start(dest);
                return 0;
            }catch(Exception) {
                if(!verify)MessageBox.Show("安装未完成。请先关闭正在运行的 OpenSkyDive，检查安装目录后重试。");
                return 1;
            }finally{if(File.Exists(stage))File.Delete(stage);}
        }
    }
}
