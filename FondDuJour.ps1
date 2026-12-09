# FondDuJour.ps1 : génère une image (date + emploi du temps + couleur de saison) et la met en fond d'écran.
#   .\FondDuJour.ps1            -> génère et applique le fond
#   .\FondDuJour.ps1 -Installer -> copie dans %USERPROFILE%\FondDuJour et crée la tâche planifiée
#   .\FondDuJour.ps1 -Test      -> vérifie la lecture du calendrier iCal sur un agenda factice
# Agenda : colle l'"adresse secrète au format iCal" de Google Agenda dans agenda-url.txt (à côté du script).
# Sans adresse (ni copie en cache), l'emploi du temps vient de emploi-du-temps.psd1.
# Météo : le nom de ta ville dans meteo.txt (à côté du script).
param([switch]$Installer, [switch]$Test)

# Code météo WMO (renvoyé par Open-Meteo) -> texte
function Ciel([int]$code) {
    $noms = @{ 0 = 'Ciel dégagé'; 1 = 'Plutôt dégagé'; 2 = 'Partiellement nuageux'; 3 = 'Couvert'
        45 = 'Brouillard'; 48 = 'Brouillard givrant'; 51 = 'Bruine faible'; 53 = 'Bruine'; 55 = 'Forte bruine'
        56 = 'Bruine verglaçante'; 57 = 'Bruine verglaçante'; 61 = 'Pluie faible'; 63 = 'Pluie'; 65 = 'Forte pluie'
        66 = 'Pluie verglaçante'; 67 = 'Pluie verglaçante'; 71 = 'Neige faible'; 73 = 'Neige'; 75 = 'Forte neige'
        77 = 'Grésil'; 80 = 'Averses'; 81 = 'Averses'; 82 = 'Fortes averses'; 85 = 'Averses de neige'; 86 = 'Averses de neige'
        95 = 'Orages'; 96 = 'Orages avec grêle'; 99 = 'Orages avec grêle' }
    if ($noms.ContainsKey($code)) { $noms[$code] } else { 'Temps variable' }
}

function Lire-Date($params, $val) {
    if ($val -match 'Z$') { return [datetime]::ParseExact($val, "yyyyMMdd'T'HHmmss'Z'", $null, 'AssumeUniversal') }  # -> heure locale
    if ($val.Length -eq 8) { return [datetime]::ParseExact($val, 'yyyyMMdd', $null) }
    # shortcut: TZID supposé = fuseau du PC, à convertir si l'agenda est dans un autre fuseau
    [datetime]::ParseExact($val, "yyyyMMdd'T'HHmmss", $null)
}

function Lire-Ics([string]$texte) {
    $evts = @(); $e = $null; $alarme = $false
    foreach ($ligne in ($texte -replace '\r?\n[ \t]', '') -split '\r?\n') {   # dépliage des lignes longues
        if ($ligne -eq 'BEGIN:VEVENT') { $e = @{ EXDATE = @() }; continue }
        if ($ligne -eq 'END:VEVENT')   { $evts += $e; $e = $null; continue }
        if ($ligne -eq 'BEGIN:VALARM') { $alarme = $true; continue }
        if ($ligne -eq 'END:VALARM')   { $alarme = $false; continue }
        if (-not $e -or $alarme -or $ligne -notmatch '^([A-Z-]+)((?:;[^:]*)?):(.*)$') { continue }
        $nom, $params, $val = $Matches[1], $Matches[2], $Matches[3]
        switch ($nom) {
            'DTSTART'       { $e.Debut = Lire-Date $params $val; $e.JourneeEntiere = $val.Length -eq 8 }
            'DTEND'         { $e.Fin = Lire-Date $params $val }
            'RECURRENCE-ID' { $e.RecId = (Lire-Date $params $val).Date }
            'EXDATE'        { $e.EXDATE += $val -split ',' | ForEach-Object { (Lire-Date $params $_).Date } }
            'SUMMARY'       { $e.Titre = $val -replace '\\n', ' ' -replace '\\([,;\\])', '$1' }
            default         { $e[$nom] = $val }   # UID, RRULE, STATUS...
        }
    }
    $evts
}

# L'événement a-t-il lieu ce jour-là ? Gère DAILY/WEEKLY/MONTHLY/YEARLY, INTERVAL, BYDAY, UNTIL, COUNT, EXDATE.
function Ce-Jour($e, [datetime]$jour) {
    $d0 = $e.Debut.Date
    if (-not $e.RRULE) {
        if ($e.JourneeEntiere -and $e.Fin) { return $jour -ge $d0 -and $jour -lt $e.Fin.Date }
        return $jour -eq $d0
    }
    if ($jour -lt $d0 -or $e.EXDATE -contains $jour) { return $false }
    $r = @{}; foreach ($p in $e.RRULE -split ';') { $k, $v = $p -split '=', 2; $r[$k] = $v }
    if ($r.UNTIL -and $jour -gt (Lire-Date '' $r.UNTIL).Date) { return $false }
    $n = if ($r.INTERVAL) { [int]$r.INTERVAL } else { 1 }
    $codes = 'SU', 'MO', 'TU', 'WE', 'TH', 'FR', 'SA'
    $correspond = {
        param($d)
        switch ($r.FREQ) {
            'DAILY'   { ($d - $d0).Days % $n -eq 0 }
            'WEEKLY'  {
                $jours = if ($r.BYDAY) { $r.BYDAY -split ',' } else { $codes[$d0.DayOfWeek] }
                $semaine = [math]::Floor((($d - $d0).Days + ([int]$d0.DayOfWeek + 6) % 7) / 7)   # semaines depuis le lundi de départ
                ($jours -contains $codes[$d.DayOfWeek]) -and $semaine % $n -eq 0
            }
            # shortcut: MONTHLY ignore BYDAY ("2e mardi du mois"), à ajouter si un tel événement apparaît
            'MONTHLY' { $d.Day -eq $d0.Day -and (($d.Year - $d0.Year) * 12 + $d.Month - $d0.Month) % $n -eq 0 }
            'YEARLY'  { $d.Month -eq $d0.Month -and $d.Day -eq $d0.Day -and ($d.Year - $d0.Year) % $n -eq 0 }
            default   { $false }
        }
    }
    if (-not (& $correspond $jour)) { return $false }
    if ($r['COUNT']) {   # pas $r.COUNT : sur une hashtable, .Count = nombre de clés
        $c = 0; for ($d = $d0; $d -le $jour; $d = $d.AddDays(1)) { if (& $correspond $d) { $c++ } }
        return $c -le [int]$r['COUNT']
    }
    $true
}

function Agenda-Du-Jour([string]$ics, [datetime]$jour) {
    $tous = @(Lire-Ics $ics)
    # Une occurrence modifiée (RECURRENCE-ID) remplace l'occurrence d'origine de la série
    $remplaces = @($tous | Where-Object { $_.RecId } | ForEach-Object { "$($_.UID)|$($_.RecId.ToString('yyyyMMdd'))" })
    $cle = $jour.ToString('yyyyMMdd')
    $tous | Where-Object { $_.STATUS -ne 'CANCELLED' -and (Ce-Jour $_ $jour) -and ($_.RecId -or $remplaces -notcontains "$($_.UID)|$cle") } |
        Sort-Object { -not $_.JourneeEntiere }, { $_.Debut.TimeOfDay } |
        ForEach-Object {
            if ($_.JourneeEntiere) { "Toute la journée  $($_.Titre)" }
            elseif ($_.Fin) { '{0:HH\hmm} – {1:HH\hmm}  {2}' -f $_.Debut, $_.Fin, $_.Titre }
            else { '{0:HH\hmm}  {1}' -f $_.Debut, $_.Titre }
        }
}

if ($Test) {
    $ics = @"
BEGIN:VCALENDAR
BEGIN:VEVENT
UID:a
DTSTART;TZID=Europe/Paris:20261130T091500
DTEND;TZID=Europe/Paris:20261130T101000
RRULE:FREQ=WEEKLY;BYDAY=MO,TH
EXDATE;TZID=Europe/Paris:20261207T091500
SUMMARY:Cours
BEGIN:VALARM
SUMMARY:alarme
END:VALARM
END:VEVENT
BEGIN:VEVENT
UID:b
DTSTART;TZID=Europe/Paris:20261130T081500
DTEND;TZID=Europe/Paris:20261130T091000
RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO
SUMMARY:Cours (Semaine A)
END:VEVENT
BEGIN:VEVENT
UID:a
RECURRENCE-ID;TZID=Europe/Paris:20261203T091500
DTSTART;TZID=Europe/Paris:20261203T140000
DTEND;TZID=Europe/Paris:20261203T160000
SUMMARY:Cours d\, maths déplacé
END:VEVENT
BEGIN:VEVENT
UID:c
DTSTART;VALUE=DATE:20251202
DTEND;VALUE=DATE:20251203
RRULE:FREQ=YEARLY
SUMMARY:Anniversaire
END:VEVENT
BEGIN:VEVENT
UID:d
DTSTART;TZID=Europe/Paris:20261204T163000
DTEND;TZID=Europe/Paris:20261204T173000
RRULE:FREQ=DAILY;COUNT=2
SUMMARY:Stage
END:VEVENT
END:VCALENDAR
"@
    $attendus = [ordered]@{
        '2026-11-30' = '08h15 – 09h10  Cours (Semaine A) | 09h15 – 10h10  Cours'
        '2026-12-07' = ''                                              # semaine B + EXDATE
        '2026-12-14' = '08h15 – 09h10  Cours (Semaine A) | 09h15 – 10h10  Cours'
        '2026-12-03' = '14h00 – 16h00  Cours d, maths déplacé'         # occurrence déplacée
        '2026-12-10' = '09h15 – 10h10  Cours'
        '2026-12-02' = 'Toute la journée  Anniversaire'                # annuel, créé en 2025
        '2026-12-05' = '16h30 – 17h30  Stage'
        '2026-12-06' = ''                                              # COUNT=2 épuisé
    }
    foreach ($j in $attendus.Keys) {
        $obtenu = (Agenda-Du-Jour $ics ([datetime]$j)) -join ' | '
        if ($obtenu -ne $attendus[$j]) { throw "$j : attendu « $($attendus[$j]) », obtenu « $obtenu »" }
    }
    if ((Ciel 63) -ne 'Pluie' -or (Ciel 42) -ne 'Temps variable') { throw 'Ciel : traduction des codes météo incorrecte' }
    Write-Host 'Tests OK'
    return
}

# Pas dans AppData : les applis packagées (MSIX) y voient un dossier virtualisé, invisible du Planificateur
$dossier = Join-Path $HOME 'FondDuJour'

if ($Installer) {
    New-Item -ItemType Directory -Force $dossier | Out-Null
    Copy-Item $PSCommandPath, (Join-Path $PSScriptRoot 'emploi-du-temps.psd1'), (Join-Path $PSScriptRoot 'culture.txt') $dossier -Force
    if (-not (Test-Path "$dossier\meteo.txt")) { Copy-Item (Join-Path $PSScriptRoot 'meteo.txt') $dossier }   # ne pas écraser la ville choisie
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$dossier\FondDuJour.ps1`""
    # Déverrouillage de session : un PC mis en veille (jamais éteint) ne repasse pas par l'ouverture de session
    $deverrouillage = New-CimInstance -ClientOnly -CimClass (Get-CimClass MSFT_TaskSessionStateChangeTrigger root/Microsoft/Windows/TaskScheduler) `
        -Property @{ StateChange = 8; UserId = "$env:USERDOMAIN\$env:USERNAME"; Enabled = $true }   # 8 = SessionUnlock
    $declencheurs = @(
        New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
        $deverrouillage
        New-ScheduledTaskTrigger -Daily -At 7am   # si le PC reste allumé la nuit
    )
    $reglages = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 10)   # une exécution bloquée ne doit pas empêcher celle du lendemain
    Register-ScheduledTask -TaskName 'FondDuJour' -Action $action -Trigger $declencheurs -Settings $reglages -Force | Out-Null
    Write-Host "Tâche 'FondDuJour' installée (ouverture de session + déverrouillage + 7h00).Emploi du temps : $dossier\emploi-du-temps.psd1"
    & "$dossier\FondDuJour.ps1"
    return
}

Add-Type -AssemblyName System.Drawing, System.Windows.Forms
$fr = [Globalization.CultureInfo]'fr-FR'
$auj = Get-Date

# Saison météorologique : déc-fév hiver, mars-mai printemps, juin-août été, sept-nov automne
$saisons = @{
    Hiver     = @{ Haut = '#1E3A5F'; Bas = '#7FA7C9' }
    Printemps = @{ Haut = '#2E7D4F'; Bas = '#B5E3A1' }
    'Été'     = @{ Haut = '#E07A1F'; Bas = '#FFD56B' }
    Automne   = @{ Haut = '#7A2E12'; Bas = '#D9893B' }
}
$nomSaison = @('Hiver','Hiver','Printemps','Printemps','Printemps','Été','Été','Été','Automne','Automne','Automne','Hiver')[$auj.Month - 1]
$couleurs = $saisons[$nomSaison]

$urlFichier = Join-Path $PSScriptRoot 'agenda-url.txt'
$cache = Join-Path $PSScriptRoot 'agenda-cache.ics'
$url = if (Test-Path $urlFichier) { "$(Get-Content $urlFichier -TotalCount 1)".Trim() }
if ($url -like 'https://*') {
    for ($essai = 1; $essai -le 6; $essai++) {   # au démarrage, le réseau peut mettre un moment à arriver
        try {
            Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 30 -OutFile "$cache.tmp"
            Move-Item "$cache.tmp" $cache -Force; break
        } catch { Start-Sleep 10 }
    }
}
if (Test-Path $cache) {
    # Sans réseau, on garde la dernière copie : les cours réguliers restent justes
    $cours = @(Agenda-Du-Jour (Get-Content $cache -Raw -Encoding UTF8) $auj.Date)
} else {
    $edt = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'emploi-du-temps.psd1')
    $cours = @($edt[$auj.ToString('dddd', $fr)] | Where-Object { $_ })
}
if (-not $cours) { $cours = @('Rien de prévu aujourd''hui') }

# Fait historique du jour : sélection de Wikipédia « Éphéméride ». Sans réseau, le bloc n'apparaît pas.
$histoire = $null
for ($essai = 1; $essai -le 3 -and -not $histoire; $essai++) {
    try {
        $r = Invoke-RestMethod ('https://api.wikimedia.org/feed/v1/wikipedia/fr/onthisday/selected/{0:MM}/{0:dd}' -f $auj) `
            -UserAgent 'FondDuJour/1.0' -TimeoutSec 20
        $choix = @($r.selected | Where-Object { $_.text.Length -lt 220 })   # les plus courts tiennent sur l'écran
        if (-not $choix) { $choix = @($r.selected) }
        if ($choix) { $f = $choix | Get-Random -SetSeed $auj.DayOfYear;   # même fait toute la journée, à chaque déverrouillage
$histoire = "En $($f.year) : $($f.text -replace '\s*\(carte\)', '')" }   # "(carte)" = reste d'un lien Wikipédia
    } catch { Start-Sleep 10 }
}

# Météo du jour : Open-Meteo (gratuit, sans compte) pour la ville de meteo.txt. Sans réseau, rien ne s'affiche.
$meteo = $null
$ville = "$(Get-Content (Join-Path $PSScriptRoot 'meteo.txt') -TotalCount 1 -Encoding UTF8 -ErrorAction SilentlyContinue)".Trim()
if ($ville) {
    try {
        $lieu = @((Invoke-RestMethod "https://geocoding-api.open-meteo.com/v1/search?count=1&language=fr&name=$([uri]::EscapeDataString($ville))" -TimeoutSec 20).results)[0]
        # "$(...)" écrit les nombres avec un point quelle que soit la langue du PC
        $p = (Invoke-RestMethod "https://api.open-meteo.com/v1/forecast?latitude=$($lieu.latitude)&longitude=$($lieu.longitude)&daily=weather_code,temperature_2m_min,temperature_2m_max,precipitation_probability_max&timezone=auto&forecast_days=1" -TimeoutSec 20).daily
        $meteo = '{0}, {1:0}° à {2:0}°, risque de pluie {3} %' -f (Ciel $p.weather_code[0]), $p.temperature_2m_min[0], $p.temperature_2m_max[0], $p.precipitation_probability_max[0]
    } catch {}
}

# Fait de culture générale : une ligne de culture.txt, différente chaque jour de l'année
$faits = @(Get-Content (Join-Path $PSScriptRoot 'culture.txt') -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_.Trim() })
$culture = if ($faits) { $faits[$auj.DayOfYear % $faits.Count] }

$ecran = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$l = $ecran.Width; $h = $ecran.Height
$img = New-Object Drawing.Bitmap $l, $h
$g = [Drawing.Graphics]::FromImage($img)
$g.TextRenderingHint = 'AntiAlias'

$degrade = New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.Rectangle 0, 0, $l, $h),
    ([Drawing.ColorTranslator]::FromHtml($couleurs.Haut)), ([Drawing.ColorTranslator]::FromHtml($couleurs.Bas)), 90
$g.FillRectangle($degrade, 0, 0, $l, $h)

$blanc = [Drawing.Brushes]::White
$ombre = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(90, 0, 0, 0))
$pas = $h / 1080   # tailles pensées pour un écran 1080p, mises à l'échelle
# Écrit le texte (avec ombre) dans une zone de largeur donnée et renvoie la hauteur occupée.
# -UneLigne : pas de retour à la ligne, le texte trop long finit par « … »
function Ecrire($texte, $taille, $style, $x, $y, $largeur = $l, [switch]$UneLigne) {
    $police = New-Object Drawing.Font 'Segoe UI', ($taille * $pas), ([Drawing.FontStyle]$style), ([Drawing.GraphicsUnit]::Pixel)
    $format = New-Object Drawing.StringFormat
    if ($UneLigne) { $format.FormatFlags = 'NoWrap'; $format.Trimming = 'EllipsisCharacter' }
    $g.DrawString($texte, $police, $ombre, (New-Object Drawing.RectangleF ($x + 3), ($y + 3), $largeur, ($h - $y)), $format)
    $g.DrawString($texte, $police, $blanc, (New-Object Drawing.RectangleF $x, $y, $largeur, ($h - $y)), $format)
    $hauteur = $g.MeasureString($texte, $police, [int]$largeur, $format).Height
    $police.Dispose(); $format.Dispose()
    $hauteur
}

# Colonne gauche : date, saison, emploi du temps
$x = $l * 0.08; $y = $h * 0.12
$titre = $auj.ToString('dddd d MMMM yyyy', $fr)
$null = Ecrire ($titre.Substring(0,1).ToUpper() + $titre.Substring(1)) 90 'Bold' $x $y
$null = Ecrire ($nomSaison + $(if ($meteo) { "   ·   $meteo" })) 40 'Italic' $x ($y + 120 * $pas) ($l * 0.84) -UneLigne
$null = Ecrire 'Emploi du temps' 50 'Bold' $x ($y + 230 * $pas)
$i = 0
foreach ($c in $cours) {
    $null = Ecrire "•  $c" 38 'Regular' ($x + 20 * $pas) ($y + (310 + 60 * $i++) * $pas) ($l * 0.44 - 20 * $pas) -UneLigne
}

# Colonne droite : fait historique et culture générale
$xd = $l * 0.55; $ld = $l * 0.37; $yd = $y + 230 * $pas
if ($histoire) {
    $null = Ecrire 'Ce jour-là' 50 'Bold' $xd $yd
    $yd += 80 * $pas + (Ecrire $histoire 32 'Regular' $xd ($yd + 80 * $pas) $ld) + 50 * $pas
}
if ($culture) {
    $null = Ecrire 'Le savais-tu ?' 50 'Bold' $xd $yd
    $null = Ecrire $culture 32 'Regular' $xd ($yd + 80 * $pas) $ld
}

$fichier = Join-Path $PSScriptRoot 'fond-du-jour.png'
$img.Save($fichier, [Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $img.Dispose()

# Applique le fond (style "Remplir") via l'API Windows
Set-ItemProperty 'HKCU:\Control Panel\Desktop' WallpaperStyle 10
Set-ItemProperty 'HKCU:\Control Panel\Desktop' TileWallpaper 0
Add-Type -Namespace Win32 -Name Papier -MemberDefinition '[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool SystemParametersInfo(int a, int b, string c, int d);'
if (-not [Win32.Papier]::SystemParametersInfo(0x14, 0, $fichier, 3)) { throw "Impossible d'appliquer le fond d'écran" }
