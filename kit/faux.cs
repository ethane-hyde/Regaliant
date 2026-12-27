// Un faux regaliant.exe pour essayer tester.ps1 sans jeu ni carte : la préparation des shaders, le
// fichier de commandes et les lignes du journal, avec des fps qui dépendent de diagnostics.txt.
using System; using System.IO; using System.Linq; using System.Text; using System.Threading; using System.Globalization;
class Faux {
    static int Main(string[] a) {
        var ici = AppDomain.CurrentDomain.BaseDirectory; var user = Path.Combine(ici, "user");
        File.AppendAllText(Path.Combine(ici, "appels.txt"), string.Join(" ", a.Select(x => x.Contains("\\") ? "<f>" : x)) + "\n");
        if (!File.Exists(Path.Combine(ici, "portable.txt")) || !File.Exists(Path.Combine(user, "game.txt"))) return 3;
        var dir = Path.Combine(user, "logs", DateTime.UtcNow.ToString("yyyyMMdd-HHmmss")); Directory.CreateDirectory(dir);
        var log = new StreamWriter(new FileStream(Path.Combine(dir, "dsport.log"), FileMode.Create, FileAccess.Write, FileShare.ReadWrite)) { AutoFlush = true };
        var i = Array.IndexOf(a, "--progress");
        if (i >= 0) { for (int n = 0; n <= 1000; n += 500) { File.WriteAllText(a[i + 1], n + " 1000 " + n + " 1000\n"); Thread.Sleep(700); } return 0; }
        var d = File.ReadAllLines(Path.Combine(user, "diagnostics.txt")); Func<string, bool> on = l => d.Contains(l);
        var pleine = File.ReadAllText(Path.Combine(user, "pcsettings.txt")).Contains("Setting_PC_RenderScale = 6");
        var fps = pleine ? 40.0 : 60.0;
        if (on("DS_NATIVE_PORTABLE=0")) fps *= 1.10;
        if (on("DS_NATIVE_DCC=1")) fps *= 1.05;
        if (on("DS_TRIM_EFFECTS=1")) fps *= 1.01;
        if (on("DS_INDEX_CULLING=0")) fps *= 0.95;
        if (on("DS_NATIVE_WAVESG=1")) fps *= 1.2;
        log.WriteLine("the wave as one subgroup (NATIVE-DESIGN.md 10): off");
        var c = a[Array.IndexOf(a, "--control") + 1]; int lu = 0; var t = DateTime.Now;
        while (true) {
            Thread.Sleep(250);
            if (on("DS_TRIM_DISTANCE=1") && (DateTime.Now - t).TotalSeconds > 4) return 5;
            log.WriteLine(string.Format(CultureInfo.InvariantCulture, "performance overlay: FPS {0:F0}   1% low {1:F0}   0.1% low 30", fps, fps * 0.8));
            log.WriteLine("native exec: CPU by thread over 10 s, 900 ms a second in all: " + ((DateTime.Now - t).TotalSeconds < 5 ? "native-prebuild# 1800 (4), " : "") + "vblank 60 (1)");
            string[] l; try { l = File.ReadAllText(c).Split('\n'); } catch (IOException) { continue; }
            for (; lu < l.Length - 1; lu++) {
                if (l[lu] == "quit") return 0;
                if (l[lu].StartsWith("shot ")) using (var b = new System.Drawing.Bitmap(3840, 2160)) b.Save(Path.Combine(dir, l[lu].Substring(5) + "-native.png"));
                if (l[lu] == "frametimes" && (DateTime.Now - t).TotalSeconds < 5) File.AppendAllText(Path.Combine(ici, "appels.txt"), "trop tôt\n");
                if (l[lu] == "frametimes") log.WriteLine(string.Format(CultureInfo.InvariantCulture, "frame times at flip 900: 300 intervals, {0:F2} flips/s; ms mean 16.0, p50 16.0, p90 17.0, p99 {1:F1}, max 60.0; by vblanks 1:300; stalls (>2x median) 1 (60 ms); worst 60 ms (flip 3); over ms: 25 4, 50 1, 100 0, 250 0, 1000 0; ; host: others' GPU 3D 1.0%, video memory 0.5 GB; others' CPU 3% of a logical CPU; ours GPU 3D {2}%, video memory 5.2 GB (60 samples, 1.0 ms each)", fps, 1000 / fps * 1.3, pleine ? 98 : 80));
            }
        }
    }
}
