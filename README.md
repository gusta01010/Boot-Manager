# Windows Startup & Boot Manager

A lightweight, native Windows 11 startup and service manager built entirely with **PowerShell + WPF** (for configuration) and **Batch + PowerShell** (for fast boot-time selection) — no external dependencies, Python, or Node.js required.

## Features

- **Profile-Based Startup:** Automatically generates `Windows` (original snapshot), `Light`, `Moderate`, and `Aggressive` presets, plus unlimited custom profiles.
- **Lightweight Boot Selector:** At logon, displays a terminal menu with a configurable countdown (default 15s) to launch your chosen profile or enter **Clean Mode** (`0` / `Esc`) without loading extra apps or services.
- **Classic & Store/MSIX Apps:** Detects startup entries from Registry (`HKCU` / `HKLM` / `WOW6432Node`), Startup folders, Microsoft Store (`AppModel\SystemAppData`), and custom `.exe` / `.lnk` / `.bat` shortcuts.
- **Windows Services Control (Admin):** Lists third-party and optional services (while protecting core Windows security, network, audio, and input drivers) so you can switch them between `Manual` / `Automatic` or bind them to specific profiles.
- **Safe Backup & 1-Click Restore:** Uses Windows' native `StartupApproved` mechanism (never deletes Registry entries) and saves `backup_original.json` before applying changes. Clicking **Restore Original & Uninstall** reverts everything and removes the scheduled task.
- **Dark / Light Theme:** Instant theme switching persisted in `config.json`.

## Project Structure

| File | Purpose | When It Runs |
| --- | --- | --- |
| `abrir_configurador.bat` | Elevates via UAC and launches the GUI without leaving a console window behind | Only when configuring |
| `configurador_gui.ps1` | WPF configuration UI (profiles, startup apps, services, backup/restore, theme) | Only when configuring |
| `gerenciador_boot.bat` | Lightweight boot menu that reads `config.json`, runs the countdown, and launches the selected profile | At Windows logon |
| `config.json` *(auto-generated)* | Stores profiles, default profile, countdown, and theme (ignored by Git) | Managed by the GUI |
| `backup_original.json` *(auto-generated)* | Stores the original Registry and Service states for full restoration (ignored by Git) | Managed by the GUI |

## Getting Started

1. Clone or download this repository into a permanent folder (e.g., `C:\Scripts\BootManager\`).
2. Double-click **`abrir_configurador.bat`** and accept the Administrator (UAC) prompt.
3. Review or customize your startup profiles (`Windows`, `Light`, `Moderate`, `Aggressive`, or create your own).
4. Open the **Apply to Windows & Backup** tab and click **Apply and Install at Boot**.
   - This creates `backup_original.json`, locks the `Windows` profile as an intact snapshot, disables managed apps in Windows' native autorun, sets managed auto-start services to `Manual`, and registers `gerenciador_boot.bat` in Windows Task Scheduler (with highest privileges and battery support).
5. Use **Test gerenciador_boot.bat** to preview the boot menu right away, or restart/sign out to see it at logon.

## Restoring Original Settings

Open **`abrir_configurador.bat`**, go to **Apply to Windows & Backup**, and click **Restore Original & Uninstall**. All startup entries and service startup types are restored from `backup_original.json`, and the Task Scheduler entry is removed.
