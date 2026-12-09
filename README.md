# FondDuJour

Script PowerShell pour Windows qui génère chaque matin un fond d'écran avec :

- la date et une couleur selon la saison ;
- la météo du jour (Open-Meteo, sans compte) ;
- l'emploi du temps du jour, lu dans Google Agenda (ou dans `emploi-du-temps.psd1`) ;
- un fait historique du jour (Wikipédia) et un fait de culture générale (`culture.txt`).

Le fond se met à jour à l'ouverture de session, au déverrouillage du PC et à 7h00.

## Installation

```powershell
.\FondDuJour.ps1 -Installer
```

Le script est copié dans `%USERPROFILE%\FondDuJour` et une tâche planifiée « FondDuJour » est créée.

## Réglages (dans `%USERPROFILE%\FondDuJour`)

| Fichier | Contenu |
|---|---|
| `agenda-url.txt` | l'« adresse secrète au format iCal » de Google Agenda (à ne jamais partager) |
| `meteo.txt` | le nom de ta ville |
| `emploi-du-temps.psd1` | emploi du temps de secours, utilisé sans agenda |
| `culture.txt` | un fait de culture générale par ligne |

## Tests

```powershell
.\FondDuJour.ps1 -Test
```

## Limites connues

- Les répétitions du type « 2e mardi du mois » ne sont pas gérées.
- Le fuseau horaire de l'agenda est supposé être celui du PC.
