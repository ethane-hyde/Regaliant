# Installe et enchaîne les tests de Regaliant sur la RX 6700S : réglages, préparation des shaders,
# lancement, mesure, comparaison. Tout reste dans le dossier du kit (Regaliant en mode portable).
# -Auto : sans question ni touche, pour l'essai du script lui-même.
param([switch]$Auto, [switch]$Teinte, [switch]$EnDirect, [string]$Jeu, [int]$Duree = 60, [int]$Calme = 10, [int]$Compilation = 300, [int]$Court = 10, [int]$Repos = 3, [int]$Tours = 2, [double]$MemoireMin = 12, [double]$VideoMax = 1)

$ErrorActionPreference = 'Stop'
$Kit = Split-Path -Parent $PSScriptRoot
$Dossier = Join-Path $Kit 'jeu'
$Exe = Join-Path $Dossier 'regaliant.exe'
$User = Join-Path $Dossier 'user'
$Res = Join-Path $Kit 'resultats'
$FichierEtat = Join-Path $Res 'etat.json'
$Inv = [Globalization.CultureInfo]::InvariantCulture
$SansBom = New-Object Text.UTF8Encoding($false)

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Kit -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern short GetAsyncKeyState(int k);
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);
'@

# Le mode rapide des shaders, base des tests 2 à 8 s'il donne une image correcte.
$Rapide = @('DS_NATIVE_PORTABLE=0', 'DS_NATIVE_MAX_RECONV=1', 'DS_NATIVE_NAN_PRESERVE=1')
# Ces réglages ne changent aucun shader : pas de nouvelle préparation (libprep.rs, OWN).
$SansPreparation = 'DS_NATIVE_DCC', 'DS_TRIM_EFFECTS', 'DS_TRIM_DISTANCE', 'DS_INDEX_CULLING', 'DS_JOB_NAP', 'DS_JOB_PUSH_WAKE'
$Tests = @(
    @{ id = '0'; nom = 'Référence'; version = 'v1'; plus = @(); ref = '' }
    @{ id = '1'; nom = 'Mode rapide des shaders'; version = 'v1'; plus = $Rapide; ref = '0' }
    @{ id = '2'; nom = 'Compression des couleurs'; version = 'v1'; plus = @('DS_NATIVE_DCC=1'); ref = 'base' }
    @{ id = '3'; nom = 'Effets coupés'; version = 'v1'; plus = @('DS_TRIM_EFFECTS=1'); ref = 'base' }
    @{ id = '4'; nom = 'Distance courte'; version = 'v1'; plus = @('DS_TRIM_DISTANCE=1'); ref = 'base' }
    @{ id = '5'; nom = 'Tri des triangles coupé'; version = 'v1'; plus = @('DS_INDEX_CULLING=0'); ref = 'base' }
    @{ id = '6'; nom = 'Vagues entières'; version = 'v1'; plus = @('DS_NATIVE_WAVESG=1'); ref = 'base' }
    @{ id = 'M'; nom = 'Tout ce qui a aidé'; version = 'v1'; plus = @(); ref = 'base'; marche = $true }
    @{ id = '7'; nom = 'Version 2'; version = 'v2'; plus = @(); ref = 'M'; marche = $true }
    @{ id = '8'; nom = 'Version 2, threads comme avant'; version = 'v2'; plus = @('DS_JOB_NAP=0', 'DS_JOB_PUSH_WAKE=0'); ref = 'M'; marche = $true }
)

function Dire($t, $c = 'Gray') { Write-Host $t -ForegroundColor $c }
function Demander($question, $defaut = $true) {
    if ($Auto) { return $defaut }
    $choix = if ($defaut) { '[O/n]' } else { '[o/N]' }
    while ($true) {
        $r = (Read-Host "$question $choix").Trim().ToLower()
        if ($r -eq '') { return $defaut }
        if ($r -in 'o', 'oui') { return $true }
        if ($r -in 'n', 'non') { return $false }
    }
}
function Bip($n) { for ($i = 0; $i -lt $n; $i++) { try { [Console]::Beep(880, 180) } catch { }; Start-Sleep -Milliseconds 120 } }
function Ecrire($fichier, $lignes) { [IO.File]::WriteAllText($fichier, (($lignes -join "`r`n") + "`r`n"), $SansBom) }
function Nombre($s) { [double]::Parse($s, $Inv) }

# --- L'état, gardé après chaque test : le script reprend où il s'est arrêté.
# (kit : les mesures d'un script plus ancien ne se comparent pas à celles-ci et sont refaites.)
$Etat = @{ kit = 3; jeu = ''; echelle = 3; prepare = ''; resultats = @() }
function Garder {
    # Écrit à côté puis remplacé : une coupure au mauvais moment ne perd pas les mesures.
    [IO.File]::WriteAllText("$FichierEtat.new", ($Etat | ConvertTo-Json -Depth 6), $SansBom)
    Move-Item -Force "$FichierEtat.new" $FichierEtat
}
function Lire-Etat {
    if (-not (Test-Path $FichierEtat)) { return }
    $e = [IO.File]::ReadAllText($FichierEtat) | ConvertFrom-Json
    $anciens = $e.kit -ne $Etat.kit
    if ($anciens -and @($e.resultats).Count) { Dire "Les mesures faites avec l'ancien script sont mises de côté : les tests reprennent au test 0." Yellow }
    $script:Etat = @{ kit = $Etat.kit; jeu = $e.jeu; echelle = [int]$e.echelle; prepare = $e.prepare; resultats = @(if (-not $anciens) { $e.resultats }) }
}
function Resultat($id) { @($Etat.resultats | Where-Object { $_.id -eq $id }) | Select-Object -Last 1 }
function Poser($r) { $Etat.resultats = @($Etat.resultats | Where-Object { $_.id -ne $r.id }) + $r; Garder }

# --- L'installation.
function Choisir-Jeu {
    if ($Jeu) { return $Jeu }
    if ($Etat.jeu -and (Test-Path -LiteralPath $Etat.jeu)) { return $Etat.jeu }
    Dire "`nIndique le dossier de ta copie du jeu (celui qui contient eboot.bin, souvent PPSA01341-app0)." Cyan
    $d = New-Object Windows.Forms.FolderBrowserDialog
    $d.Description = "Dossier du jeu (PPSA01341-app0 ou PPSA01342-app0)"
    if ($d.ShowDialog() -ne 'OK') { throw "Aucun dossier de jeu choisi." }
    # (Le dossier du dessus et l'archive .zar du jeu conviennent aussi.)
    foreach ($n in 'PPSA01341-app0', 'PPSA01342-app0') {
        if (Test-Path -LiteralPath (Join-Path $d.SelectedPath $n)) { return (Join-Path $d.SelectedPath $n) }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $d.SelectedPath 'eboot.bin'))) {
        $zar = @(Get-ChildItem -LiteralPath $d.SelectedPath -Filter *.zar -File)
        if ($zar.Count -eq 1) { return $zar[0].FullName }
    }
    $d.SelectedPath
}
function Installer {
    New-Item -ItemType Directory -Force $User, $Res | Out-Null
    Ecrire (Join-Path $Dossier 'portable.txt') @('Regaliant garde ses fichiers dans le dossier user.')
    $Etat.jeu = Choisir-Jeu
    Ecrire (Join-Path $User 'game.txt') @($Etat.jeu)
    $anciennes = Join-Path $env:APPDATA 'Regaliant\saves'
    $ici = Join-Path $User 'saves'
    if ((Test-Path $anciennes) -and -not (Test-Path $ici)) {
        if (Demander "Des sauvegardes de Regaliant existent déjà sur ce PC. En copier une version pour les tests ? Les originales ne changent pas.") {
            Copy-Item -Recurse $anciennes $ici
        }
    }
    $libre = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Kit))).AvailableFreeSpace / 1GB
    if ($libre -lt 10) { Dire ("Attention : il reste {0:N0} Go sur ce disque. Prévois au moins 10 Go pour les shaders." -f $libre) Yellow }
    Garder
}
function Regler($version, $lignes) {
    Copy-Item -Force (Join-Path $Kit "$version\regaliant.exe") $Exe
    # Le préréglage Low (l'échelle de rendu à part), 1080p plein écran, overlay complet. La limite est à
    # 60 : dans les premières versions, les vidéos du début défilent trop vite sans elle. La touche F9 la retire.
    Ecrire (Join-Path $User 'pcsettings.txt') @(
        'Setting_PC_WindowMode = 2', "Setting_PC_RenderScale = $($Etat.echelle)", 'Setting_PC_GeometryDetail = 1',
        'Setting_PC_ShadowDistance = 3', 'Setting_PC_TextureFiltering = 0', 'Setting_PC_TextureDetail = 2',
        'Setting_PC_FrameRateLimit = 1', 'Setting_PC_PerfOverlay = 2')
    Ecrire (Join-Path $User 'display.txt') @('monitor=', 'resolution=1920x1080', 'refresh=0')
    Ecrire (Join-Path $User 'diagnostics.txt') (@('# Écrit par le kit de test') + $lignes)
}

# --- Le programme.
function Lancer($arguments) {
    $i = New-Object Diagnostics.ProcessStartInfo $Exe, $arguments
    $i.UseShellExecute = $false
    $i.WorkingDirectory = $Dossier
    [Diagnostics.Process]::Start($i)
}
function Dernier-Journal($depuis) {
    Get-ChildItem (Join-Path $User 'logs') -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\d' -and $_.CreationTime -ge $depuis } | Sort-Object Name | Select-Object -Last 1 |
        ForEach-Object { Join-Path $_.FullName 'dsport.log' }
}
function Lire-Journal($f, [long]$position = 0) {
    if (-not $f -or -not (Test-Path $f)) { return '' }
    $s = New-Object IO.FileStream $f, 'Open', 'Read', 'ReadWrite'
    try {
        if ($position -gt 0) { [void]$s.Seek($position, 'Begin') }
        (New-Object IO.StreamReader $s, $SansBom).ReadToEnd()
    } finally { $s.Dispose() }
}
function Attendre-Secteur {
    while ([Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Offline' -and -not $Auto) {
        Read-Host "Le PC est sur batterie, ce qui fausserait les mesures. Branche-le puis appuie sur Entrée" | Out-Null
    }
}

# --- Les autres programmes : la carte a 8 Go et le PC 20, que le jeu prend presque en entier.
function Memoire-Video {
    # (Par CIM : les noms des compteurs de Get-Counter changent avec la langue de Windows.)
    $parPid = @{}
    Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.Name -match '^pid_(\d+)_') { $parPid[[int]$Matches[1]] += [double]$_.DedicatedUsage / 1GB }
    }
    foreach ($i in $parPid.Keys) {
        if ($parPid[$i] -ge $VideoMax) {
            $n = (Get-Process -Id $i -ErrorAction SilentlyContinue).ProcessName
            if ($n -and $n -ne 'dwm') { '{0} ({1:N1} Go)' -f $n, $parPid[$i] }
        }
    }
}
function Verifier-PC {
    $os = Get-CimInstance Win32_OperatingSystem
    if ($os.TotalVirtualMemorySize / 1MB -lt 45) {
        Dire ("Conseil : mémoire et fichier d'échange font {0:N0} Go en tout, le jeu en demande 35 à 40. Agrandis le fichier d'échange de Windows (voir le guide)." -f ($os.TotalVirtualMemorySize / 1MB)) Yellow
    }
    while ($true) {
        $libre = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB
        $video = @(Memoire-Video)
        if ($libre -ge $MemoireMin -and -not $video.Count) { return }
        if ($libre -lt $MemoireMin) {
            Dire ("`nIl reste {0:N1} Go de mémoire libre, il en faudrait {1:N0}. Les plus gros programmes :" -f $libre, $MemoireMin) Yellow
            Get-Process | Group-Object ProcessName | ForEach-Object { [pscustomobject]@{ n = $_.Name; go = ($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1GB } } |
                Sort-Object go -Descending | Select-Object -First 6 | ForEach-Object { Dire ('  {0,-28} {1:N1} Go' -f $_.n, $_.go) }
        }
        if ($video.Count) { Dire "`nCes programmes occupent la mémoire de la carte graphique : $($video -join ', ')." Yellow }
        if ($Auto) { return }
        if ((Get-Process vmmem* -ErrorAction SilentlyContinue) -and (Demander "Arrêter WSL ? Tout ce qui tourne dedans sera coupé." $false)) { wsl.exe --shutdown; Start-Sleep -Seconds 5 }
        if ((Read-Host "Ferme ces programmes puis appuie sur Entrée, ou tape C pour continuer quand même").Trim() -eq 'c') { return }
    }
}
$Codes = @{ 2 = "aucun fichier de shaders dans le dossier du jeu"; 3 = "les fichiers du jeu ne conviennent pas (il faut la version 01.007.000 déchiffrée)"; 5 = "la carte graphique a cessé de répondre"; 7 = "mémoire insuffisante"
    8 = "processeur non pris en charge"; 9 = "Regaliant est déjà ouvert"; 10 = "démarrage impossible, redémarre le PC"; 11 = "carte graphique inutilisable, mets à jour le pilote" }
function Raison($code) { if ($Codes.ContainsKey([int]$code)) { $Codes[[int]$code] } else { "code $code" } }

function Preparer($version, $lignes) {
    $cle = $version + '|' + ((@($lignes) | Where-Object { ($_ -split '=')[0] -notin $SansPreparation } | Sort-Object) -join ';')
    if ($Etat.prepare -eq $cle) { return }
    Dire "`nPréparation des shaders : 20 minutes ou plus la première fois. Tu peux laisser le PC seul." Cyan
    $suivi = Join-Path $User 'preparation.txt'
    foreach ($essai in 1..3) {
        Remove-Item -Force $suivi -ErrorAction SilentlyContinue
        $debut = Get-Date
        $p = Lancer "--native-prepare --progress `"$suivi`""
        while (-not $p.HasExited) {
            Start-Sleep -Milliseconds 1000
            try {
                $m = [regex]::Match((Lire-Journal $suivi), '^\s*(\d+)\s+(\d+)')
                if ($m.Success -and [int]$m.Groups[2].Value -gt 0) {
                    Write-Progress 'Préparation des shaders' -Status ("{0:N0} minutes écoulées" -f ((Get-Date) - $debut).TotalMinutes) -PercentComplete ([Math]::Min(100, 100 * [int]$m.Groups[1].Value / [int]$m.Groups[2].Value))
                }
            } catch [IO.IOException] { }
        }
        $p.WaitForExit()
        Write-Progress 'Préparation des shaders' -Completed
        if ($p.ExitCode -eq 0) { $Etat.prepare = $cle; Garder; return }
        Sauver-Journal "preparation-$essai" (Dernier-Journal $debut.AddSeconds(-2))
        if ($Codes.ContainsKey([int]$p.ExitCode)) { break }
        Dire "La préparation s'est arrêtée ($(Raison $p.ExitCode)). Elle reprend où elle en était." Yellow
    }
    if ($p.ExitCode -eq 3 -and (Lire-Journal (Dernier-Journal $debut.AddSeconds(-2))) -notmatch 'game files:') {
        throw "La préparation des shaders a échoué : carte graphique ou dossier des shaders inutilisable. Mets à jour le pilote."
    }
    if ($p.ExitCode -in 2, 3) { $Etat.jeu = ''; Garder }  # le dossier sera redemandé
    throw "La préparation des shaders a échoué : $(Raison $p.ExitCode)."
}
function Sauver-Journal($nom, $f) {
    if (-not $f -or -not (Test-Path $f)) { return }
    $d = Join-Path $Res 'journaux'
    New-Item -ItemType Directory -Force $d | Out-Null
    [IO.File]::WriteAllText((Join-Path $d "$nom.log"), (Lire-Journal $f), $SansBom)
}

# --- La mesure : les statistiques que le jeu écrit lui-même (commande frametimes), sur $Duree secondes.
function Attendre-Touche($p) {
    if ($Auto) { Start-Sleep -Seconds 2; return -not $p.HasExited }
    [void][Kit.Win]::GetAsyncKeyState(0x78)
    while (-not $p.HasExited) {
        if ([Kit.Win]::GetAsyncKeyState(0x78) -band 0x8000) { return $true }
        Start-Sleep -Milliseconds 50
    }
    $false
}
# Les shaders rencontrés pour la première fois se compilent en arrière-plan sur près de deux cœurs :
# un premier passage paraîtrait plus lent que les suivants. La mesure attend qu'ils soient faits.
function Attendre-Compilation($p, $journal) {
    $position = (Get-Item $journal).Length
    for ($t = 0; $t -lt $Compilation -and -not $p.HasExited; $t++) {
        Start-Sleep -Seconds 1
        $l = [regex]::Matches((Lire-Journal $journal $position), 'CPU by thread over .*\n')
        if (-not $l.Count) { if ($t -ge 25) { return } else { continue } }
        $m = [regex]::Match($l[$l.Count - 1].Value, 'native-prebuild# (\d+)')
        if (-not $m.Success -or [int]$m.Groups[1].Value -lt 150) { return }
    }
    if (-not $p.HasExited) { Dire "Des shaders se compilaient encore pendant la mesure : ce test est à refaire une fois." Yellow }
}
function Mesurer($p, $journal, $commandes, $calme) {
    Start-Sleep -Seconds $calme
    $position = (Get-Item $journal).Length
    [IO.File]::AppendAllText($commandes, "frametimes`n")
    for ($t = 0; $t -lt $Duree -and -not $p.HasExited; $t++) { Start-Sleep -Seconds 1 }
    if ($p.HasExited) { return $null }
    [IO.File]::AppendAllText($commandes, "frametimes`n")
    foreach ($essai in 1..40) {
        Start-Sleep -Milliseconds 500
        $texte = Lire-Journal $journal $position
        $temps = [regex]::Matches($texte, 'frame times at flip \d+: (.*)\n')
        if ($temps.Count -ge 2) { break }
    }
    if ($temps.Count -lt 2) { return $null }
    $l = $temps[$temps.Count - 1].Groups[1].Value
    $v = { param($motif) $m = [regex]::Match($l, $motif); if ($m.Success) { Nombre $m.Groups[1].Value } else { $null } }
    # (L'overlay couvre les 20 dernières secondes : ses premières lignes débordent sur ce qui précède.)
    $bas = @([regex]::Matches($texte, 'performance overlay: .*? 1% low (\d+)') | Select-Object -Skip $(if ($calme -lt 10) { 2 } else { 1 }) | ForEach-Object { Nombre $_.Groups[1].Value })
    $p99 = & $v 'p99 ([\d.]+)'
    @{
        fps = & $v '([\d.]+) flips/s'
        bas1 = if ($bas.Count) { [Math]::Round(($bas | Measure-Object -Average).Average, 1) } elseif ($p99) { [Math]::Round(1000 / $p99, 1) } else { $null }
        p99 = $p99
        saccades = & $v 'over ms: 25 \d+, 50 (\d+)'
        gpu = & $v 'ours GPU 3D (\d+)%'
        autres = & $v "others' CPU (\d+)%"
        vram = & $v 'ours GPU 3D \d+%, video memory ([\d.]+) GB'
    }
}
function Capturer($p, $journal, $commandes, $id, $d = (Join-Path $Res 'journaux')) {
    [IO.File]::AppendAllText($commandes, "shot $id`n")
    $png = Join-Path (Split-Path $journal) "$id-native.png"
    for ($n = 0; $n -lt 30 -and -not $p.HasExited -and -not (Test-Path $png); $n++) { Start-Sleep -Milliseconds 500 }
    if (-not (Test-Path $png)) { return }
    Start-Sleep -Seconds 3
    try {
        $i = [Drawing.Image]::FromFile($png)
        $petite = New-Object Drawing.Bitmap $i, 1920, ([int](1920 * $i.Height / $i.Width))
        New-Item -ItemType Directory -Force $d | Out-Null
        $petite.Save((Join-Path $d "$id.jpg"), [Drawing.Imaging.ImageFormat]::Jpeg)
        $petite.Dispose(); $i.Dispose()
    } catch { Dire "Capture d'écran impossible : $($_.Exception.Message)" Yellow }
}
function Fermer-Jeu($p, $commandes) {
    if (-not $p.HasExited) {
        # (Fermer la fenêtre laisse finir une sauvegarde en cours, « quit » non.)
        $fenetre = Get-Process regaliant -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
        if (-not $fenetre -or -not $fenetre.CloseMainWindow() -or -not $p.WaitForExit(20000)) { [IO.File]::AppendAllText($commandes, "quit`n") }
    }
    if (-not $p.WaitForExit(60000)) { Dire "Le jeu ne se ferme pas. Ferme-le toi-même pour continuer." Yellow; $p.WaitForExit() }
}

# --- Le diagnostic de la teinte : le jeu écrit toutes les images intermédiaires d'une frame, dont ce
# script ne garde qu'une réduction (un point sur quelques-uns, valeurs intactes) et le compte des
# valeurs invalides par canal. L'étape où le bleu disparaît désigne le programme fautif.
$CodeReduire = @'
using System; using System.Collections.Generic; using System.IO; using System.Globalization; using System.Text.RegularExpressions;
namespace Kit {
    public static class Reduire {
        static int Taille(string f) {
            Match m = Regex.Match(f, @"_PACK(\d+)$");
            if (m.Success) return int.Parse(m.Groups[1].Value) / 8;
            if (f.Contains("BLOCK")) return 0;
            int bits = 0;
            foreach (Match c in Regex.Matches(f, @"[RGBAXDS](\d+)")) bits += int.Parse(c.Groups[1].Value);
            return bits / 8;
        }
        static float Petit(uint v, int mantisse) {
            uint e = v >> mantisse, m = v & ((1u << mantisse) - 1); double k = 1 << mantisse;
            if (e == 31) return m == 0 ? float.PositiveInfinity : float.NaN;
            return (float)(e == 0 ? m / k * Math.Pow(2, -14) : (1 + m / k) * Math.Pow(2, (int)e - 15));
        }
        static float Demi(byte[] b, int i) { uint h = BitConverter.ToUInt16(b, i); float v = Petit(h & 0x7FFF, 10); return (h & 0x8000) != 0 ? -v : v; }
        static string Mesures(byte[] b, string f, int t) {
            bool demi = f == "R16G16B16A16_SFLOAT", petit = f == "B10G11R11_UFLOAT_PACK32";
            if (!demi && !petit) return "";
            double[] somme = new double[3]; float[] max = new float[3]; long[] bons = new long[3], nan = new long[3], inf = new long[3], nul = new long[3];
            for (int i = 0; i + t <= b.Length; i += t) {
                uint w = petit ? BitConverter.ToUInt32(b, i) : 0;
                for (int c = 0; c < 3; c++) {
                    float v = demi ? Demi(b, i + 2 * c) : c == 2 ? Petit(w >> 22, 5) : Petit((w >> (11 * c)) & 0x7FF, 6);
                    if (float.IsNaN(v)) nan[c]++; else if (float.IsInfinity(v)) inf[c]++;
                    else { bons[c]++; somme[c] += v; if (v > max[c]) max[c] = v; if (v <= 0) nul[c]++; }
                }
            }
            string s = "";
            for (int c = 0; c < 3; c++) s += string.Format(CultureInfo.InvariantCulture, " | {0} moyenne {1:G5} max {2:G5} nuls {3} NaN {4} inf {5}", "RVB"[c], bons[c] > 0 ? somme[c] / bons[c] : 0, max[c], nul[c], nan[c], inf[c]);
            return s;
        }
        public static int Dossier(string source, string cible) {
            Directory.CreateDirectory(cible); var lignes = new List<string>(); int faits = 0;
            string[] fichiers = Directory.GetFiles(source, "*.bin"); Array.Sort(fichiers, StringComparer.Ordinal);
            foreach (string chemin in fichiers) {
                string nom = Path.GetFileNameWithoutExtension(chemin);
                Match m = Regex.Match(nom, @"^\d+-[0-9a-f]+-(\w+)-(\d+)x(\d+)x(\d+)$");
                if (!m.Success) continue;
                try {
                    string f = m.Groups[1].Value; int l = int.Parse(m.Groups[2].Value), h = int.Parse(m.Groups[3].Value), t = Taille(f);
                    if (t == 0) { lignes.Add(nom + " : format compressé"); continue; }
                    byte[] b = File.ReadAllBytes(chemin);
                    int couches = (int)(b.LongLength / ((long)l * h * t));
                    if (couches == 0) { lignes.Add(nom + " : taille inattendue, " + b.Length); continue; }
                    int pas = Math.Max(1, (Math.Max(l, h) + 159) / 160), l2 = (l + pas - 1) / pas, h2 = (h + pas - 1) / pas;
                    int pc = Math.Max(1, (int)(((long)l2 * h2 * t * couches + 399999) / 400000)), c2 = (couches + pc - 1) / pc;
                    byte[] r = new byte[l2 * h2 * t * c2]; int o = 0;
                    for (int c = 0; c < couches; c += pc) for (int y = 0; y < h; y += pas) for (int x = 0; x < l; x += pas) {
                        Buffer.BlockCopy(b, (int)((((long)c * h + y) * l + x) * t), r, o, t); o += t;
                    }
                    File.WriteAllBytes(Path.Combine(cible, nom + ".bin"), r);
                    lignes.Add(string.Format("{0} : réduite {1}x{2}x{3}, {4} octets par point{5}", nom, l2, h2, c2, t, Mesures(b, f, t))); faits++;
                } catch (Exception e) { lignes.Add(nom + " : " + e.Message); }
            }
            File.WriteAllLines(Path.Combine(cible, "mesures.txt"), lignes.ToArray());
            return faits;
        }
    }
}
'@
# La part de bleu dans la scène, loin de l'interface : autour de 1 dans une image normale, presque 0 avec la teinte.
function Part-Bleu($jpg) {
    $i = New-Object Drawing.Bitmap $jpg
    try {
        $rv = 0; $b = 0
        for ($y = [int]($i.Height * 0.1); $y -lt $i.Height * 0.65; $y += 12) {
            for ($x = [int]($i.Width * 0.3); $x -lt $i.Width * 0.85; $x += 12) { $c = $i.GetPixel($x, $y); $rv += ($c.R + $c.G) / 2; $b += $c.B }
        }
        if ($rv) { $b / $rv } else { 0 }
    } finally { $i.Dispose() }
}
# (Avec les réglages de référence : le programme évite lui-même la perte du bleu sur les cartes AMD. Les
# images intermédiaires ne sont écrites que s'il manque encore.)
function Diagnostiquer {
    Dire "`n=== Vérification des couleurs ===" Green
    Regler 'v1' @()
    Preparer 'v1' @()
    Verifier-PC
    if (-not $Auto) {
        Dire "Le jeu va s'ouvrir :"
        Dire "  1. Charge ta sauvegarde et place-toi à un endroit où la teinte jaune se voyait bien."
        Dire "  2. Appuie sur F9 et ne bouge plus jusqu'aux deux bips, une à six minutes plus tard."
        Dire "Si la teinte est encore là, l'image se figera puis changera d'aspect : c'est voulu. Le jeu se ferme tout seul."
        Read-Host "Appuie sur Entrée pour l'ouvrir" | Out-Null
    }
    $d = Join-Path $Res 'teinte'
    if (Test-Path $d) { Remove-Item -Recurse -Force $d }
    New-Item -ItemType Directory -Force $d | Out-Null
    $commandes = Join-Path $User 'commandes.txt'
    [IO.File]::WriteAllText($commandes, '')
    $debut = Get-Date
    $p = Lancer "--control `"$commandes`""
    $images = $null; $fait = $false; $bleu = $null
    if (Attendre-Touche $p) {
        $journal = Dernier-Journal $debut.AddSeconds(-2)
        if (-not $journal) { throw "Le journal du jeu est introuvable dans $User\logs." }
        Bip 1
        $envoyer = { param($c) [IO.File]::AppendAllText($commandes, "$c`n") }
        Attendre-Compilation $p $journal
        Capturer $p $journal $commandes 'normal' $d
        $jpg = Join-Path $d 'normal.jpg'
        if (Test-Path $jpg) { $bleu = Part-Bleu $jpg }
        if ($null -eq $bleu -or $bleu -lt 0.2) {
            $position = (Get-Item $journal).Length
            & $envoyer 'native dumpframe'
            for ($n = 0; $n -lt 240 -and -not $p.HasExited -and -not $images; $n++) {
                Start-Sleep -Seconds 1
                $m = [regex]::Match((Lire-Journal $journal $position), 'frame dump at flip (\d+): \d+ images')
                if ($m.Success) { $images = Join-Path (Split-Path $journal) "frame-$($m.Groups[1].Value)" }
            }
            # Trois essais en direct : sans l'effet de halo, sans l'anticrénelage temporel, puis après avoir
            # vidé les images qui passent d'une frame à la suivante.
            foreach ($essai in @(
                    @{ nom = 'sans-halo'; avant = 'convar r_bloomEnable 0'; apres = 'convar r_bloomEnable title' }
                    @{ nom = 'sans-taa'; avant = 'convar r_aaMethod 0'; apres = 'convar r_aaMethod title' }
                    @{ nom = 'historique-vide'; avant = 'native clearimage 1288x724x1+2560x1440x1+108x61x72+214x120x72'; apres = $null })) {
                if ($p.HasExited) { break }
                & $envoyer $essai.avant
                Start-Sleep -Seconds 4
                Capturer $p $journal $commandes $essai.nom $d
                if ($essai.apres) { & $envoyer $essai.apres; Start-Sleep -Seconds 2 }
            }
        }
        $fait = -not $p.HasExited
        Bip 2
    }
    Fermer-Jeu $p $commandes
    $f = Dernier-Journal $debut.AddSeconds(-2)
    if ($f) { [IO.File]::WriteAllText((Join-Path $d 'jeu.log'), (Lire-Journal $f), $SansBom) }
    if ($images -and (Test-Path $images)) {
        Dire "Réduction des images (une minute environ)..."
        if (-not ('Kit.Reduire' -as [type])) { Add-Type -TypeDefinition $CodeReduire }
        $n = [Kit.Reduire]::Dossier($images, (Join-Path $d 'images'))
        foreach ($x in 'images.txt', 'programs.txt') { if (Test-Path (Join-Path $images $x)) { Copy-Item (Join-Path $images $x) $d } }
        Remove-Item -Recurse -Force $images  # plusieurs Go, écrits par ce diagnostic
        Dire "$n images gardées."
    }
    if ($null -ne $bleu) {
        [IO.File]::WriteAllText((Join-Path $d 'bleu.txt'), $bleu.ToString('0.000', $Inv), $SansBom)
        if ($bleu -ge 0.2) { Dire "Le bleu est revenu : la correction marche." Green } else { Dire "La teinte est encore là." Yellow }
    }
    if (-not $fait) { Dire "Le jeu s'est fermé avant la fin du diagnostic ($(Raison $p.ExitCode))." Yellow }
    $zip = Join-Path $Kit 'teinte.zip'
    Remove-Item -Force $zip -ErrorAction SilentlyContinue
    Compress-Archive -Path $d -DestinationPath $zip
    Dire ("`nÀ envoyer dans la conversation : {0} ({1:N0} Mo)" -f $zip, ((Get-Item $zip).Length / 1MB)) Cyan
}
function Tester($t, $lignes) {
    while ($true) {
        Dire "`n=== Test $($t.id) : $($t.nom) ===" Green
        Attendre-Secteur
        Regler $t.version $lignes
        Preparer $t.version $lignes
        Verifier-PC
        if (-not $Auto) {
            Dire "Le jeu va s'ouvrir :"
            Dire "  1. Charge ta sauvegarde, place-toi au même endroit que d'habitude et ne touche plus à la caméra."
            Dire "  2. Attends une minute, puis appuie sur F9. Un bip : ne bouge plus. Deux bips, au bout d'une à six minutes : c'est fini."
            if ($t.marche) { Dire "  3. Appuie encore sur F9, puis marche sur ton trajet habituel jusqu'aux deux bips suivants." }
            Dire "Le jeu se ferme ensuite tout seul. Regarde si l'image est correcte pendant ce temps."
            Read-Host "Appuie sur Entrée pour l'ouvrir" | Out-Null
        }
        $commandes = Join-Path $User 'commandes.txt'
        [IO.File]::WriteAllText($commandes, '')
        $debut = Get-Date
        $p = Lancer "--control `"$commandes`""
        $fixe = $null; $marche = $null
        if (Attendre-Touche $p) {
            $journal = Dernier-Journal $debut.AddSeconds(-2)
            if (-not $journal) { throw "Le journal du jeu est introuvable dans $User\logs." }
            Bip 1
            [IO.File]::AppendAllText($commandes, "pcset Setting_PC_FrameRateLimit 2`n")
            Attendre-Compilation $p $journal
            $fixe = Mesurer $p $journal $commandes $Calme
            if ($fixe) { Capturer $p $journal $commandes "test-$($t.id)"; Bip 2 }
            if ($fixe -and $t.marche -and (Attendre-Touche $p)) {
                Bip 1
                $marche = Mesurer $p $journal $commandes 1
                Bip 2
            }
            if (-not $p.HasExited) {
                # Le détail de quelques images dans le journal : où passe le temps de la carte et des threads.
                [IO.File]::AppendAllText($commandes, "native gpuprofile`nnative timeline 3`n")
                Start-Sleep -Seconds 4
            }
        }
        Fermer-Jeu $p $commandes
        Sauver-Journal "test-$($t.id)" (Dernier-Journal $debut.AddSeconds(-2))
        if ($fixe) { break }
        if ($p.ExitCode -eq 0 -and -not $Auto) {
            Dire "Aucune mesure : le jeu a été fermé avant la fin. C'est l'appui sur F9, une fois en jeu, qui la lance." Yellow
            if (Demander "Recommencer ce test ?") { continue }
            return  # rien de noté : le test sera reproposé
        }
        Dire "Aucune mesure : le jeu s'est arrêté avant la fin ($(Raison $p.ExitCode))." Yellow
        if ($Auto -or -not (Demander "Recommencer ce test ?")) {
            if ((Resultat $t.id).fps) { return }  # la mesure d'avant reste
            Poser ([pscustomobject]@{ id = $t.id; nom = $t.nom; lignes = @($lignes); fps = $null; bas1 = $null; p99 = $null; saccades = $null; gpu = $null; vram = $null; autres = $null; marche = $null; marcheBas1 = $null; image = $false; sansEffet = $false; code = $p.ExitCode })
            return
        }
    }
    $texte = Lire-Journal (Dernier-Journal $debut.AddSeconds(-2))
    if (($lignes -contains 'DS_NATIVE_WAVESG=1') -and $texte -notmatch 'the wave as one subgroup [^\r\n]*: on') {
        Dire "Ta carte ou ton pilote ne permet pas les vagues entières : ce test ne mesure rien." Yellow
        $sansEffet = $true
    } elseif (($lignes -contains 'DS_NATIVE_MAX_RECONV=1') -and $texte -match 'maximal reconvergence not declared') {
        Dire "Ton pilote ne permet pas le mode rapide des shaders sans risque : il ne sera pas gardé." Yellow
        $sansEffet = $true
    } else { $sansEffet = $false }
    $image = Demander "L'image était-elle correcte (pas de noir, de scintillement ni de couleurs étranges) ?"
    Poser ([pscustomobject]@{ id = $t.id; nom = $t.nom; lignes = @($lignes); fps = $fixe.fps; bas1 = $fixe.bas1; p99 = $fixe.p99; saccades = $fixe.saccades; gpu = $fixe.gpu; vram = $fixe.vram; autres = $fixe.autres
        marche = if ($marche) { $marche.fps } else { $null }; marcheBas1 = if ($marche) { $marche.bas1 } else { $null }; image = $image; sansEffet = $sansEffet; code = $p.ExitCode })
    Dire ("{0:N1} fps, 1% low {1:N0}, GPU {2} %" -f $fixe.fps, $fixe.bas1, $fixe.gpu) White
    if ($fixe.autres -gt 60) { Dire "D'autres programmes ont occupé le processeur à $($fixe.autres) % d'un cœur pendant la mesure, ce qui la fausse." Yellow }
}

# --- La comparaison en direct : le jeu reste ouvert au même endroit et chaque réglage est mis puis retiré,
# entre deux mesures sans lui. D'un lancement à l'autre, la place de la caméra et la chaleur de la carte
# changent plus les fps (10 % vus) que la plupart des réglages.
$Direct = @(
    @{ nom = "Image montrée dès qu'elle est prête"; avant = @('tune flip_grid 0'); apres = @('tune flip_grid 1') }
    @{ nom = 'Tri des triangles coupé'; avant = @('convar doIndexBufferCulling 0'); apres = @('convar doIndexBufferCulling title') }
    @{ nom = 'Sans ombres de contact'; avant = @('convar r_contactShadowsEnabled 0'); apres = @('convar r_contactShadowsEnabled title') }
    @{ nom = "Sans reflets d'écran"; avant = @('convar r_ssrMaxIterations 0'); apres = @('convar r_ssrMaxIterations title') }
    @{ nom = 'Sans relief des surfaces'; avant = @('convar r_virtualGeometryDisplacement_Enable 0'); apres = @('convar r_virtualGeometryDisplacement_Enable title') }
    @{ nom = 'Sans vent'; avant = @('convar r_windSimEnable 0'); apres = @('convar r_windSimEnable title') }
    @{ nom = 'Ombres simplifiées'; avant = @('convar r_forceShadowLOD 3'); apres = @('convar r_forceShadowLOD title') }
    @{ nom = 'Objets lointains effacés plus tôt'; avant = @('convar r_ModelFadeOutOverrideEnable 1', 'convar r_ModelFadeOutStartOverride 200'); apres = @('convar r_ModelFadeOutOverrideEnable title', 'convar r_ModelFadeOutStartOverride title') }
    @{ nom = 'Sans halo'; avant = @('convar r_bloomEnable 0'); apres = @('convar r_bloomEnable title') }
    @{ nom = 'Rendu à 50 %'; avant = @('pcset Setting_PC_RenderScale 1'); apres = @('pcset Setting_PC_RenderScale {0}') }
)
function Mesure-Courte($p, $journal, $commandes, $secondes) {
    Start-Sleep -Seconds $Repos
    $position = (Get-Item $journal).Length
    [IO.File]::AppendAllText($commandes, "frametimes`n")
    for ($t = 0; $t -lt $secondes -and -not $p.HasExited; $t++) { Start-Sleep -Seconds 1 }
    if ($p.HasExited) { return $null }
    [IO.File]::AppendAllText($commandes, "frametimes`n")
    foreach ($essai in 1..40) {
        Start-Sleep -Milliseconds 250
        $temps = [regex]::Matches((Lire-Journal $journal $position), 'frame times at flip \d+: (.*)\n')
        if ($temps.Count -ge 2) { break }
    }
    if ($temps.Count -lt 2) { return $null }
    $l = $temps[$temps.Count - 1].Groups[1].Value
    $fps = [regex]::Match($l, '([\d.]+) flips/s'); $gpu = [regex]::Match($l, 'ours GPU 3D (\d+)%')
    if (-not $fps.Success) { return $null }
    @{ fps = Nombre $fps.Groups[1].Value; gpu = if ($gpu.Success) { Nombre $gpu.Groups[1].Value } else { $null } }
}
function Comparer {
    Dire "`n=== Comparaison en direct ===" Green
    Attendre-Secteur
    Regler 'v1' @()
    Preparer 'v1' @()
    Verifier-PC
    $minutes = [Math]::Ceiling(((2 * $Direct.Count + 2) * $Tours) * ($Court + $Repos + 1) / 60)
    if (-not $Auto) {
        Dire "Le jeu va s'ouvrir :"
        Dire "  1. Charge ta sauvegarde et place-toi à ton endroit habituel, sans ennemi à portée."
        Dire "  2. Appuie sur F9 et ne touche plus à rien jusqu'aux deux bips, environ $($minutes + 3) minutes plus tard."
        Dire "L'aspect de l'image va changer par moments, c'est voulu. Le jeu se ferme ensuite tout seul."
        Read-Host "Appuie sur Entrée pour l'ouvrir" | Out-Null
    }
    $commandes = Join-Path $User 'commandes.txt'
    [IO.File]::WriteAllText($commandes, '')
    $debut = Get-Date
    $p = Lancer "--control `"$commandes`""
    $ecarts = @{}; $gpus = @{}; $references = @(); $refGpu = @(); $avecAttente = @()
    if (Attendre-Touche $p) {
        $journal = Dernier-Journal $debut.AddSeconds(-2)
        if (-not $journal) { throw "Le journal du jeu est introuvable dans $User\logs." }
        Bip 1
        $envoyer = { param($c) foreach ($x in $c) { [IO.File]::AppendAllText($commandes, ($x -f $Etat.echelle) + "`n") } }
        & $envoyer 'pcset Setting_PC_FrameRateLimit 2'
        Attendre-Compilation $p $journal
        $a = Mesure-Courte $p $journal $commandes $Court
        :tours foreach ($tour in 1..$Tours) {
            foreach ($d in $Direct) {
                # (L'attente de l'écran arrondit la durée de chaque image et cacherait les petits gains : les
                # réglages suivant le premier se comparent sans elle.)
                if ($d -eq $Direct[1]) { & $envoyer $Direct[0].avant; $a = Mesure-Courte $p $journal $commandes $Court }
                if ($d -eq $Direct[0] -and $tour -gt 1) { & $envoyer $d.apres; $a = Mesure-Courte $p $journal $commandes $Court }
                if (-not $a) { break tours }
                if ($d -eq $Direct[0]) { $avecAttente += $a.fps } else { $references += $a.fps; $refGpu += $a.gpu }
                & $envoyer $d.avant
                $b = Mesure-Courte $p $journal $commandes $Court
                & $envoyer $d.apres
                $c = Mesure-Courte $p $journal $commandes $Court
                if ($b -and $c) {
                    $ecarts[$d.nom] = @($ecarts[$d.nom] | Where-Object { $null -ne $_ }) + (100 * ($b.fps / (($a.fps + $c.fps) / 2) - 1))
                    $gpus[$d.nom] = $b.gpu
                    Write-Progress 'Comparaison en direct' -Status "tour $tour sur $Tours : $($d.nom)"
                }
                $a = $c
            }
        }
        Write-Progress 'Comparaison en direct' -Completed
        Bip 2
        if (-not $p.HasExited) { [IO.File]::AppendAllText($commandes, "native gpuprofile`n"); Start-Sleep -Seconds 3 }
    }
    Fermer-Jeu $p $commandes
    Sauver-Journal 'direct' (Dernier-Journal $debut.AddSeconds(-2))
    if (-not $references.Count) { Dire "Aucune mesure : le jeu a été fermé avant la fin, ou F9 n'a pas été pressé ($(Raison $p.ExitCode))." Yellow; Archiver; return }
    $fr = [Globalization.CultureInfo]::GetCultureInfo('fr-FR')
    $n = @($references).Count
    $l = @('# Comparaison en direct', '', "Référence, image montrée dès qu'elle est prête : $((($references | Measure-Object -Average).Average).ToString('N1', $fr)) fps, de $((($references | Measure-Object -Minimum).Minimum).ToString('N1', $fr)) à $((($references | Measure-Object -Maximum).Maximum).ToString('N1', $fr)) sur $n mesures de $Court s, GPU $((($refGpu | Measure-Object -Average).Average).ToString('N0', $fr)) %. Avec l'attente de l'écran, comme d'habitude : $((($avecAttente | Measure-Object -Average).Average).ToString('N1', $fr)) fps.", '',
        '| Réglage | écart de fps à chaque tour | GPU % |', '|---|---|---|')
    foreach ($d in $Direct) {
        if (-not $ecarts[$d.nom]) { continue }
        $l += "| $($d.nom) | $((@($ecarts[$d.nom]) | ForEach-Object { $_.ToString('+0.0;-0.0;0', $fr) + ' %' }) -join ' ; ') | $($gpus[$d.nom]) |"
    }
    Ecrire (Join-Path $Res 'direct.md') $l
    Dire ''
    $l | Select-Object -Skip 2 | ForEach-Object { Dire $_ White }
    if ($p.ExitCode -ne 0) { Dire "Le jeu s'est arrêté avant la fin ($(Raison $p.ExitCode))." Yellow }
    Archiver
}

# --- Le choix : un réglage est gardé avec une image correcte, au moins 2 % de fps en plus et un 1% low
# qui ne perd pas plus de 5 %.
function Pareil($a, $b) { (@($a | Where-Object { $_ }) -join ';') -eq (@($b | Where-Object { $_ }) -join ';') }
# Le résultat d'un test, s'il a été fait avec les lignes que ce test aurait maintenant.
function Valable($t) { $r = Resultat $t.id; if ($r -and (Pareil $r.lignes (Lignes-Test $t))) { $r } }
function Aide($r, $ref) { $r -and $ref -and $r.image -and -not $r.sansEffet -and $r.fps -and $ref.fps -and $r.fps -ge 1.02 * $ref.fps -and $r.bas1 -ge 0.95 * $ref.bas1 }
function Base { if (Aide (Resultat '1') (Resultat '0')) { Resultat '1' } else { Resultat '0' } }
function Lignes-Base { @((Base).lignes) | Where-Object { $_ } }
function Lignes-Gagnantes {
    $l = @(Lignes-Base)
    foreach ($t in $Tests | Where-Object { $_.id -in '2', '3', '4', '5', '6' }) { if (Aide (Valable $t) (Base)) { $l += $t.plus } }
    $l
}
function Lignes-Test($t) {
    if ($t.id -in '0', '1') { return @($t.plus) }
    if ($t.id -in 'M', '7', '8') { return @(Lignes-Gagnantes) + @($t.plus) }
    @(Lignes-Base) + @($t.plus)
}
function Reference($t) { if ($t.ref -eq 'base') { Base } elseif ($t.ref) { Resultat $t.ref } }

function Archiver {
    $zip = Join-Path $Kit 'resultats.zip'
    Remove-Item -Force $zip -ErrorAction SilentlyContinue
    # (Sans etat.json : il contient le chemin du jeu.)
    Compress-Archive -Path @('resultats.md', 'direct.md', 'journaux' | ForEach-Object { Join-Path $Res $_ } | Where-Object { Test-Path $_ }) -DestinationPath $zip
    Dire "`nÀ envoyer dans la conversation : $zip" Cyan
}
function Bilan {
    $n = { param($x, $f = 'N1') if ($null -eq $x) { '-' } else { ([double]$x).ToString($f, [Globalization.CultureInfo]::GetCultureInfo('fr-FR')) } }
    $carte = (Get-CimInstance Win32_VideoController | ForEach-Object { "$($_.Name) (pilote $($_.DriverVersion))" }) -join ', '
    $l = @('# Résultats des tests de Regaliant', '', "Carte : $carte  ", "Processeur : $((Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim())  ",
        "Échelle de rendu : $(if ($Etat.echelle -eq 6) { '100 %' } else { '67 %' }), 1080p, mesures de $Duree s", '',
        '| Test | fps | écart | 1% low | images de plus de 50 ms | GPU % | mémoire vidéo (Go) | autres programmes (% d''un cœur) | en marchant : fps / 1% low | image correcte |', '|---|---|---|---|---|---|---|---|---|---|')
    foreach ($t in $Tests) {
        $r = Resultat $t.id
        if (-not $r) { continue }
        if (-not (Valable $t)) { $l += "| $($t.id). $($t.nom) | à refaire : les réglages gardés ont changé depuis | | | | | | | | |"; continue }
        $ref = Reference $t
        $e = if ($ref -and $ref.fps -and $r.fps) { (100 * ($r.fps / $ref.fps - 1)).ToString('+0.0;-0.0;0', $Inv).Replace('.', ',') + " % / test $($ref.id)" } else { '-' }
        $image = if (-not $r.fps) { "pas de mesure : $(Raison $r.code)" } elseif ($r.sansEffet) { 'réglage refusé par la carte' } elseif ($r.image) { 'oui' } else { 'non' }
        $l += "| $($t.id). $($t.nom) | $(& $n $r.fps) | $e | $(& $n $r.bas1 'N0') | $(& $n $r.saccades 'N0') | $(& $n $r.gpu 'N0') | $(& $n $r.vram) | $(& $n $r.autres 'N0') | $(& $n $r.marche) / $(& $n $r.marcheBas1 'N0') | $image |"
    }
    $m = Valable ($Tests | Where-Object { $_.id -eq 'M' })
    if ($m) { $l += @('', 'Réglages gardés :', '', '```') + $(if (@($m.lignes).Count) { @($m.lignes) } else { 'aucun' }) + '```' }
    $f = Join-Path $Res 'resultats.md'
    Ecrire $f $l
    Dire ''
    $l | Select-Object -Skip 6 | ForEach-Object { Dire $_ White }
    Archiver
}

function Enchainer {
    foreach ($t in $Tests) {
        $r = Valable $t
        if ($r -and ($r.fps -or $t.id -ne '0')) { continue }  # (sans le test 0, les autres n'ont pas de repère)
        Tester $t @(Lignes-Test $t)
        $r = Resultat $t.id
        if (-not $r) { return }
        if ($t.id -eq '0') {
            if (-not $r.fps) { throw "Le test de référence n'a pas abouti : les autres n'auraient rien à quoi se comparer." }
        }
        Bilan
        if ($t.id -ne $Tests[-1].id -and -not (Demander "`nPasser au test suivant maintenant ? (non : le script reprendra ici la prochaine fois)")) { return }
    }
    Dire "`nTous les tests sont faits." Green
}
function Jouer {
    $finis = @('M', '7', '8' | ForEach-Object { Resultat $_ } | Where-Object { $_ -and $_.image -and $_.fps })
    $r = $finis | Sort-Object { [double]$_.fps } | Select-Object -Last 1
    if (-not $r) {
        Dire "Les tests ne sont pas finis : le jeu s'ouvre avec les réglages de référence."
        $r = @{ id = '0'; lignes = @() }
    }
    $version = @($Tests | Where-Object { $_.id -eq $r.id })[0].version
    Regler $version @($r.lignes)
    Preparer $version @($r.lignes)
    Dire "Jeu ouvert avec les réglages du test $($r.id)."
    $debut = Get-Date
    (Lancer '').WaitForExit()
    # Les trois derniers journaux de jeu, pour comparer les saccades d'une partie à la suivante.
    $d = Join-Path $Res 'journaux'
    foreach ($i in 2, 1) { $a = Join-Path $d "jouer-$i.log"; if (Test-Path $a) { Move-Item -Force $a (Join-Path $d "jouer-$($i + 1).log") } }
    Sauver-Journal 'jouer-1' (Dernier-Journal $debut.AddSeconds(-2))
    Archiver
}

try {
    [void][Kit.Win]::SetThreadExecutionState([uint32]2147483651)  # ni veille ni écran éteint pendant le script
    Dire "Tests de Regaliant sur RX 6700S" Green
    New-Item -ItemType Directory -Force $Res | Out-Null
    Lire-Etat
    Installer
    if ($Auto) { if ($Teinte) { Diagnostiquer } elseif ($EnDirect) { Comparer } else { Enchainer }; exit 0 }
    while ($true) {
        Dire "`n1. $(if (@($Etat.resultats).Count) { 'Continuer les tests' } else { 'Commencer les tests' })`n2. Refaire un test`n3. Jouer (avec les meilleurs réglages une fois les tests finis)`n4. Quitter`n5. Vérifier les couleurs (teinte jaune)`n6. Comparer les réglages en direct"
        switch ((Read-Host 'Ton choix').Trim()) {
            '1' { Enchainer }
            '2' {
                $id = (Read-Host "Quel test (0 à 8, ou M) ?").Trim().ToUpper()
                $t = @($Tests | Where-Object { $_.id -eq $id })[0]
                if (-not $t) { Dire "Test inconnu." Yellow } elseif ($t.id -ne '0' -and -not (Resultat '0')) { Dire "Fais d'abord le test 0." Yellow } else { Tester $t @(Lignes-Test $t); Bilan }
            }
            '3' { Jouer }
            '4' { exit 0 }
            '5' { Diagnostiquer }
            '6' { Comparer }
        }
    }
} catch {
    Dire "`n$($_.Exception.Message)" Red
    if ($Auto) { Dire $_.ScriptStackTrace; exit 1 }
    if (-not $Etat.jeu) { Dire "Relance Tester.bat : il redemandera le dossier du jeu." }
    Dire "Les journaux sont dans $(Join-Path $Res 'journaux'). Envoie-les si tu ne vois pas d'où vient le problème."
    Read-Host "Appuie sur Entrée pour fermer" | Out-Null
    exit 1
} finally {
    [void][Kit.Win]::SetThreadExecutionState([uint32]2147483648)
}
